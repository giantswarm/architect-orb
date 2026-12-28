#!/usr/bin/env bats
# Tests of src/scripts/go-build-cache-age.sh and go-build-cache-prune.sh, the
# two halves of prune_build_cache. The first two tests run the real go command,
# the rest use hand-made entries. They need the architect executor's go.

setup() {
  AGE="${BATS_TEST_DIRNAME}/../scripts/go-build-cache-age.sh"
  PRUNE="${BATS_TEST_DIRNAME}/../scripts/go-build-cache-prune.sh"
  export GOCACHE="${BATS_TEST_TMPDIR}/go-build"
  export GO_BUILD_CACHE_MARKER="${BATS_TEST_TMPDIR}/marker"
  # The two inputs of the cache key.
  export GO_CACHE_VERSION_FILE="${BATS_TEST_TMPDIR}/go-cache-version"
  echo "go version go1.27.4 linux/amd64" > "${GO_CACHE_VERSION_FILE}"
  mkdir "${BATS_TEST_TMPDIR}/project"
  cd "${BATS_TEST_TMPDIR}/project"
  echo "example.test/dep v1.0.0 h1:one" > go.sum
}

# A cache as the job that has the current key saves it, with one entry that is
# older than any reset time.
saved_cache() {
  output aa11 old
  bash "${AGE}"
  bash "${PRUNE}"
  output aa11 old
  touch -d "2020-01-01 00:00:00" "${GOCACHE}/aa/aa11-d"
}

# An output entry: output <hash> <content>
output() {
  mkdir -p "${GOCACHE}/${1:0:2}"
  echo "$2" > "${GOCACHE}/${1:0:2}/$1-d"
}

# An action entry in Go's format: action <hash> <output hash>
action() {
  mkdir -p "${GOCACHE}/${1:0:2}"
  printf 'v1 %s %s %20d %20d\n' "$1" "$2" 1 1 > "${GOCACHE}/${1:0:2}/$1-a"
}

entry_count() {
  find "${GOCACHE}" -name '*-[ad]' | wc -l
}

# Run a command that must succeed and print how many compile commands it traced.
compiles() {
  local trace
  trace="$("$@" 2>&1)" || { echo "${trace}" >&2; return 1; }
  grep -c '/compile ' <<< "${trace}" || true
}

# The job's work on package a.
work_on_a() {
  go test -x ./a \
    && go list -x -export -compiled ./a \
    && GOOS=darwin GOARCH=arm64 go build -x -o /dev/null ./a
}

# A module with two programs, a and b, for the real go command.
real_module() {
  export CGO_ENABLED=0 GOTOOLCHAIN=local GOFLAGS=-p=2 GOMEMLIMIT=2GiB
  mkdir -p "${BATS_TEST_TMPDIR}/module/a" "${BATS_TEST_TMPDIR}/module/b"
  cd "${BATS_TEST_TMPDIR}/module"
  printf 'module example.test/prune\n\ngo 1.24\n' > go.mod
  : > go.sum
  printf 'package main\n\nimport "strings"\n\nfunc up(s string) string { return strings.ToUpper(s) }\n\nfunc main() { println(up("a")) }\n' > a/main.go
  printf 'package main\n\nimport "testing"\n\nfunc TestUp(t *testing.T) {\n\tif up("a") != "A" {\n\t\tt.Fatal("not upper case")\n\t}\n}\n' > a/main_test.go
  printf 'package main\n\nimport (\n\t"encoding/json"\n\t"os"\n)\n\nfunc main() { _ = json.NewEncoder(os.Stdout).Encode("b") }\n' > b/main.go
}

@test "the go command finds all that the job used, and only that, after the prune" {
  real_module

  # The job that saved the archive.
  mkdir "${GOCACHE}"
  work_on_a
  go build -o /dev/null ./b
  # Without trim.txt the next go command runs Go's own trim.
  rm "${GOCACHE}/trim.txt"
  # The fingerprint of an earlier key, older than the limit of that trim.
  local fingerprint="${GOCACHE}/architect-cache-fingerprint.txt"
  echo "an earlier key" > "${fingerprint}"
  touch -d "2020-01-01 00:00:00" "${fingerprint}"

  bash "${AGE}"
  restored="$(entry_count)"
  # A comment gives new actions with outputs that the cache already has.
  echo '// changed' >> a/main.go
  work_on_a
  [ -f "${GOCACHE}/trim.txt" ]
  [ "$(entry_count)" -ge "${restored}" ]
  before="$(entry_count)"
  [ "$(cat "${fingerprint}")" = "an earlier key" ]

  run bash "${PRUNE}"
  echo "${output}"
  [ "${status}" -eq 0 ]
  [ "$(entry_count)" -lt "${before}" ]

  [ "$(compiles work_on_a)" -eq 0 ]
  [ "$(compiles go build -x -o /dev/null ./b)" -gt 0 ]

  # The next job has only the cache folder that CircleCI saved.
  grep -q "$(sha256sum < go.sum | cut -d' ' -f1)" "${fingerprint}"
  rm "${GO_BUILD_CACHE_MARKER}"
  run bash "${AGE}"
  [[ "${output}" == "Exact hit: "* ]]
}

@test "an exact hit on a cache older than Go's trim limit still needs no compile" {
  real_module
  build_all() { work_on_a && go build -x -o /dev/null ./b; }
  local trim="${GOCACHE}/trim.txt" six_days_ago=$(( $(date +%s) - 6 * 24 * 60 * 60 ))

  # The archive of the job's own key, saved 6 days ago.
  mkdir "${GOCACHE}"
  build_all
  bash "${PRUNE}"
  find "${GOCACHE}" -name '*-[ad]' -exec touch -c -d "@${six_days_ago}" {} +
  echo "${six_days_ago}" > "${trim}"
  cp -a "${GOCACHE}" "${BATS_TEST_TMPDIR}/unprotected"
  times="$(find "${GOCACHE}" -name '*-[ad]' -exec stat -c '%n %Y' {} + | sort)"

  local start="$(date +%s)"
  run bash "${AGE}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == "Exact hit: "*"Go's own cleanup is off for this job."* ]]
  [ "$(find "${GOCACHE}" -name '*-[ad]' -exec stat -c '%n %Y' {} + | sort)" = "${times}" ]
  [ "$(cat "${trim}")" -ge "${start}" ]
  [ "$(cat "${trim}")" -le "$(date +%s)" ]

  # A go command that uses a part of the cache, then all of the job's work.
  go build strings
  [ "$(compiles build_all)" -eq 0 ]

  # Without the protection the first command loses what it does not use.
  export GOCACHE="${BATS_TEST_TMPDIR}/unprotected"
  go build strings
  [ "$(compiles build_all)" -gt 0 ]
}

@test "entries that keep the reset time go, used and new entries stay" {
  output aa11 unused
  action aa22 aa11
  output bb11 used
  bash "${AGE}"
  touch "${GOCACHE}/bb/bb11-d"
  output cc11 new

  run bash "${PRUNE}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Deleted 2 Go build cache entries that this job did not use, kept 2."* ]]
  [[ "${output}" =~ "Size of the Go build cache: "[0-9.]+[KMG]?" before, "[0-9.]+[KMG]?" after." ]]
  [ ! -e "${GOCACHE}/aa/aa11-d" ]
  [ ! -e "${GOCACHE}/aa/aa22-a" ]
  [ -e "${GOCACHE}/bb/bb11-d" ]
  [ -e "${GOCACHE}/cc/cc11-d" ]
}

@test "an old output that a new action names stays" {
  output aa11 same
  bash "${AGE}"
  action bb22 aa11

  run bash "${PRUNE}"
  [ "${status}" -eq 0 ]
  [ "$(cat "${GOCACHE}/aa/aa11-d")" = "same" ]
}

@test "an executable entry, a directory, goes or stays whole" {
  mkdir -p "${GOCACHE}/aa/aa11-d" "${GOCACHE}/bb/bb11-d"
  # The names inside the directories look like entries themselves.
  echo unused > "${GOCACHE}/aa/aa11-d/tool-d"
  echo used > "${GOCACHE}/bb/bb11-d/tool-d"
  # The job that saved the archive wrote this file long ago.
  touch -d "2020-01-01 00:00:00" "${GOCACHE}/bb/bb11-d/tool-d"
  bash "${AGE}"
  touch "${GOCACHE}/bb/bb11-d"

  run bash "${PRUNE}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Deleted 1 "*"kept 1."* ]]
  [ ! -e "${GOCACHE}/aa/aa11-d" ]
  [ -e "${GOCACHE}/bb/bb11-d/tool-d" ]
}

@test "files that Go's trim does not treat as entries stay" {
  output aa11 unused
  mkdir -p "${GOCACHE}/fuzz/aa"
  local others=(trim.txt README fuzz/corpus-a fuzz/aa/corpus-d aa/other)
  for file in "${others[@]}"; do
    touch -d "2020-01-01 00:00:00" "${GOCACHE}/${file}"
  done
  bash "${AGE}"

  run bash "${PRUNE}"
  [ "${status}" -eq 0 ]
  [ ! -e "${GOCACHE}/aa/aa11-d" ]
  for file in "${others[@]}"; do
    [ -e "${GOCACHE}/${file}" ]
  done
}

@test "a job that restored nothing deletes nothing" {
  run bash "${AGE}"
  [ "${status}" -eq 0 ]
  output aa11 new

  run bash "${PRUNE}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Deleted 0 "*"kept 1."* ]]
  [ -e "${GOCACHE}/aa/aa11-d" ]
}

@test "a missing or an empty cache directory is not an error" {
  bash "${AGE}"
  run bash "${PRUNE}"
  [ "${status}" -eq 0 ]

  mkdir "${GOCACHE}"
  bash "${AGE}"
  run bash "${PRUNE}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"Deleted 0 "*"kept 0."* ]]
}

@test "without a reset the prune deletes nothing, however old the entries are" {
  output aa11 old
  touch -d "2020-01-01 00:00:00" "${GOCACHE}/aa/aa11-d"
  run bash "${PRUNE}"
  [ "${status}" -eq 0 ]
  [ -e "${GOCACHE}/aa/aa11-d" ]
}

@test "an exact hit leaves the entry times as they are and deletes nothing" {
  saved_cache
  local times
  times="$(stat -c '%n %Y' "${GOCACHE}"/aa/*)"

  run bash "${AGE}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == "Exact hit: "*"CircleCI skips its save"* ]]
  [ "$(stat -c '%n %Y' "${GOCACHE}"/aa/*)" = "${times}" ]
  # The archive had no trim.txt.
  [[ "$(cat "${GOCACHE}/trim.txt")" =~ ^[0-9]+$ ]]

  run bash "${PRUNE}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == "Exact hit: "*"CircleCI skips the save. Nothing deleted."* ]]
  [ -e "${GOCACHE}/aa/aa11-d" ]
}

@test "an exact hit replaces a trim.txt that is a link, not the file it points to" {
  saved_cache
  local other="${GOCACHE}/README"
  for link in -s -f; do
    echo "not a time" > "${other}"
    ln -f "${link}" "${other}" "${GOCACHE}/trim.txt"

    run bash "${AGE}"
    [ "${status}" -eq 0 ]
    [ "$(cat "${other}")" = "not a time" ]
    [[ "$(cat "${GOCACHE}/trim.txt")" =~ ^[0-9]+$ ]]
  done
}

@test "a trim.txt that cannot be written does not fail the job" {
  saved_cache
  mkdir "${GOCACHE}/trim.txt"

  run bash "${AGE}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == "Exact hit: "* ]]
  [[ "${output}" == *"Could not write ${GOCACHE}/trim.txt"* ]]
}

@test "a cache from the fallback key is pruned and then is an exact hit for the new key" {
  for input in go.sum "${GO_CACHE_VERSION_FILE}"; do
    saved_cache
    output bb11 recent
    echo "changed" >> "${input}"

    bash "${AGE}"
    for entry in aa/aa11-d bb/bb11-d; do
      [ "$(stat -c %Y "${GOCACHE}/${entry}")" = "$(stat -c %Y "${GO_BUILD_CACHE_MARKER}")" ]
    done
    run bash "${PRUNE}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Deleted 2 "*"kept 0."* ]]

    run bash "${AGE}"
    [[ "${output}" == "Exact hit: "* ]]
  done
}

@test "a go.sum that changes after an exact hit gives the archive the new fingerprint" {
  saved_cache
  bash "${AGE}"
  echo "changed" >> go.sum

  run bash "${PRUNE}"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"Exact hit"* ]]
  [ -e "${GOCACHE}/aa/aa11-d" ]

  run bash "${AGE}"
  [[ "${output}" == "Exact hit: "* ]]
}

@test "without go.sum or the Go version file the cache is pruned and is no exact hit" {
  for input in go.sum "${GO_CACHE_VERSION_FILE}"; do
    saved_cache
    mv "${input}" "${BATS_TEST_TMPDIR}/away"

    run bash "${AGE}"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"Exact hit"* ]]
    run bash "${PRUNE}"
    [ "${status}" -eq 0 ]
    [ ! -e "${GOCACHE}/aa/aa11-d" ]

    mv "${BATS_TEST_TMPDIR}/away" "${input}"
  done
}
