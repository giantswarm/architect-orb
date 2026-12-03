#!/usr/bin/env bats

setup() {
  SCRIPT="${BATS_TEST_DIRNAME}/../scripts/integration-test-install-apptestctl.sh"
  export PARAM_APPTESTCTL_VERSION=v0.27.0
  export RAW_HTTP_STATUS=200 RAW_EXIT_STATUS=0 ARCHIVE_EXIT_STATUS=0
  export TEST_BIN="${BATS_TEST_TMPDIR}/bin"
  export CURL_CALLS="${BATS_TEST_TMPDIR}/curl.calls"
  export ARCHIVE="${BATS_TEST_TMPDIR}/archive.tar.gz"
  mkdir -p "${TEST_BIN}" "${BATS_TEST_TMPDIR}/work" "${BATS_TEST_TMPDIR}/apptestctl-v0.27.0-linux-amd64"
  printf '#!/usr/bin/env bash\necho apptestctl-fixture\n' > "${BATS_TEST_TMPDIR}/apptestctl-v0.27.0-linux-amd64/apptestctl"
  tar -czf "${ARCHIVE}" -C "${BATS_TEST_TMPDIR}" apptestctl-v0.27.0-linux-amd64
  cat > "${TEST_BIN}/curl" <<'CURL'
#!/usr/bin/env bash
set -euo pipefail
output_file=""
for ((index=1; index<=$#; index++)); do
  if [[ "${!index}" == --output ]]; then
    index=$((index + 1))
    output_file="${!index}"
  fi
done
url="${!#}"
echo "${url}" >> "${CURL_CALLS}"
if [[ "${url}" == *.tar.gz ]]; then
  [[ "${ARCHIVE_EXIT_STATUS}" -eq 0 ]] || exit "${ARCHIVE_EXIT_STATUS}"
  cp "${ARCHIVE}" "${output_file}"
else
  if [[ "${RAW_EXIT_STATUS}" -eq 0 ]]; then
    printf '#!/usr/bin/env bash\necho apptestctl-fixture\n' > "${output_file}"
  fi
  printf '%s' "${RAW_HTTP_STATUS}"
  exit "${RAW_EXIT_STATUS}"
fi
CURL
  cat > "${TEST_BIN}/sudo" <<'SUDO'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == install && "$2" == -m && "$3" == 0755 && "$5" == /usr/local/bin/apptestctl ]]
exec install -m 0755 "$4" "${TEST_BIN}/apptestctl"
SUDO
  chmod +x "${TEST_BIN}/curl" "${TEST_BIN}/sudo"
  export PATH="${TEST_BIN}:${PATH}"
  cd "${BATS_TEST_TMPDIR}/work" || exit 1
}

@test "installs and runs a plain binary release" {
  run bash "${SCRIPT}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *apptestctl-fixture* ]]
  [ "$(wc -l < "${CURL_CALLS}")" -eq 1 ]
  [ -z "$(find . -name '.build_apptestctl.*' -print)" ]
}

@test "installs a tarball when the plain binary asset is absent" {
  export RAW_HTTP_STATUS=404 RAW_EXIT_STATUS=22
  run bash "${SCRIPT}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *apptestctl-fixture* ]]
  [ "$(wc -l < "${CURL_CALLS}")" -eq 2 ]
  [ -z "$(find . -name '.build_apptestctl.*' -print)" ]
}

@test "does not fall back on a network failure" {
  export RAW_HTTP_STATUS=000 RAW_EXIT_STATUS=7
  run bash "${SCRIPT}"
  [ "${status}" -eq 7 ]
  [ "$(wc -l < "${CURL_CALLS}")" -eq 1 ]
  [ ! -e "${TEST_BIN}/apptestctl" ]
  [ -z "$(find . -name '.build_apptestctl.*' -print)" ]
}

@test "does not fall back on an HTTP error other than a missing asset" {
  export RAW_HTTP_STATUS=503 RAW_EXIT_STATUS=22
  run bash "${SCRIPT}"
  [ "${status}" -eq 22 ]
  [ "$(wc -l < "${CURL_CALLS}")" -eq 1 ]
  [ ! -e "${TEST_BIN}/apptestctl" ]
}

@test "fails when the tarball download fails" {
  export RAW_HTTP_STATUS=404 RAW_EXIT_STATUS=22 ARCHIVE_EXIT_STATUS=22
  run bash "${SCRIPT}"
  [ "${status}" -eq 22 ]
  [ ! -e "${TEST_BIN}/apptestctl" ]
  [ -z "$(find . -name '.build_apptestctl.*' -print)" ]
}
