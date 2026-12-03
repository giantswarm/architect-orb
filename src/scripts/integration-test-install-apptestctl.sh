#!/usr/bin/env bash
set -euo pipefail

version="${PARAM_APPTESTCTL_VERSION}"
release_url="https://github.com/giantswarm/apptestctl/releases/download/${version}"
download_directory="$(mktemp -d .build_apptestctl.XXXXXX)"
trap 'rm -rf "${download_directory}"' EXIT

download_status=0
http_status="$(curl --fail --location --silent --show-error --retry 3 --retry-all-errors \
  --output "${download_directory}/apptestctl" --write-out '%{http_code}' \
  "${release_url}/apptestctl-linux-amd64")" || download_status=$?

if [[ "${download_status}" -eq 22 && "${http_status}" == 404 ]]; then
  curl --fail --location --silent --show-error --retry 3 --retry-all-errors \
    --output "${download_directory}/apptestctl.tar.gz" \
    "${release_url}/apptestctl-${version}-linux-amd64.tar.gz"
  tar --extract --gzip --file "${download_directory}/apptestctl.tar.gz" \
    --directory "${download_directory}" --strip-components=1 \
    "apptestctl-${version}-linux-amd64/apptestctl"
elif [[ "${download_status}" -ne 0 ]]; then
  exit "${download_status}"
fi

sudo install -m 0755 "${download_directory}/apptestctl" /usr/local/bin/apptestctl
apptestctl version
