#!/bin/bash
# go-cache-restore: give every restored Go build cache entry a time of 2 days
# ago, so that go-build-cache-prune.sh can tell which entries the job used.
#
# Not when the restored cache is the one of the job's own key: CircleCI writes
# each key one time, so the job's save is skipped and a prune has no effect.
# CircleCI does not tell which key matched. go-build-cache-prune.sh therefore
# saves a fingerprint of the key's inputs in the cache, and this script compares.
#
# Inputs:
#   GOCACHE                the build cache, exported by go-cache-restore
#   go.sum                 in the working directory
# For the tests:
#   GO_BUILD_CACHE_MARKER  the file that carries the reset time
#   GO_CACHE_VERSION_FILE  the Go version part of the cache key
#
# Go gives an entry that it uses the current time, but only when the entry is at
# least 1 hour old. At the end of a go command it also deletes the entries older
# than 5 days, when it has not done so for a day. The reset time must stay
# between the two: a younger one marks nothing as used, an older one lets the
# job's first go command delete every entry that it did not use itself.
#
# The archive's own times are not used: they are those of the save, or of the
# extraction, and neither says what this job used.
set -euo pipefail

marker="${GO_BUILD_CACHE_MARKER:-/tmp/go-build-cache-marker}"
version_file="${GO_CACHE_VERSION_FILE:-/tmp/go-cache-version}"

# The inputs of the cache key. Change this together with the key in
# go-cache-restore, go-cache-save and the other script, and raise its version.
fingerprint() {
  { echo "v1"; sha256sum "${version_file}" go.sum; } 2>/dev/null
}

# Without a marker the prune deletes nothing.
rm -f "${marker}"
saved="${GOCACHE}/architect-cache-fingerprint.txt"
if [[ -f "${saved}" ]] && current="$(fingerprint)" && [[ "$(cat "${saved}")" == "${current}" ]]; then
  echo "Exact hit: this is the cache of the job's own key, and CircleCI skips its save. The entry times stay as they are."
  # The restored files have the times they had at the save (observed in CircleCI
  # jobs), and this key gets no new archive while this one exists. Once it is
  # older than about 5 days, an early go command of the job would delete all that
  # it did not use itself. Go cleans up at most once a day and keeps the time of
  # the last cleanup in trim.txt, so a current time there prevents it.
  # Remove the file first: a write through a link would change another file.
  trim="${GOCACHE}/trim.txt"
  if { rm -f "${trim}" && date +%s > "${trim}"; } 2>/dev/null; then
    echo "Go's own cleanup is off for this job."
  else
    echo "Could not write ${trim}: Go can delete the entries that are older than 5 days."
  fi
  exit 0
fi

touch -d "@$(( $(date +%s) - 2 * 24 * 60 * 60 ))" "${marker}"

if [[ ! -d "${GOCACHE}" ]]; then
  echo "No Go build cache was restored."
  exit 0
fi

# The entries as Go's own trim defines them: `-a` and `-d` names in the
# two-hex-character directories. An executable is a directory named `-d`.
cd "${GOCACHE}"
find . -mindepth 2 -maxdepth 2 -path './[0-9a-f][0-9a-f]/*-[ad]' -exec touch -c -r "${marker}" {} +
echo "Set the restored Go build cache entries to 2 days ago."
