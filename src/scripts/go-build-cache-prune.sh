#!/bin/bash
# go-cache-save: delete the Go build cache entries that this job did not use,
# those that still have the time go-build-cache-age.sh gave them, and write the
# fingerprint of the cache key that the next job compares.
#
# Inputs:
#   GOCACHE                the build cache, exported by go-cache-restore
#   go.sum                 in the working directory
# For the tests:
#   GO_BUILD_CACHE_MARKER  the file that carries the reset time
#   GO_CACHE_VERSION_FILE  the Go version part of the cache key
set -euo pipefail

marker="${GO_BUILD_CACHE_MARKER:-/tmp/go-build-cache-marker}"
version_file="${GO_CACHE_VERSION_FILE:-/tmp/go-cache-version}"

# The inputs of the cache key. Change this together with the key in
# go-cache-restore, go-cache-save and the other script, and raise its version.
fingerprint() {
  { echo "v1"; sha256sum "${version_file}" go.sum; } 2>/dev/null
}

if [[ ! -d "${GOCACHE}" ]]; then
  echo "There is no Go build cache. Nothing deleted."
  exit 0
fi

# Also when nothing is deleted: a go.sum that changed during the job gives a new
# key, and the archive saved under it must carry the fingerprint of that key.
saved="${GOCACHE}/architect-cache-fingerprint.txt"
exact=false
if current="$(fingerprint)"; then
  if [[ -f "${saved}" && "$(cat "${saved}")" == "${current}" ]]; then
    exact=true
  fi
  # Remove it first: a write through a link would change the file it points to.
  rm -f "${saved}"
  echo "${current}" > "${saved}"
fi

if [[ ! -f "${marker}" ]]; then
  if [[ "${exact}" == "true" ]]; then
    echo "Exact hit: the job restored the cache of its own key, and CircleCI skips the save. Nothing deleted."
  else
    echo "go-cache-restore did not reset the entry times, so the unused entries are not known. Nothing deleted."
  fi
  exit 0
fi
cd "${GOCACHE}"

# The entries as Go's own trim defines them (see go-build-cache-age.sh).
entries() {
  find . -mindepth 2 -maxdepth 2 -path './[0-9a-f][0-9a-f]/*-[ad]' "$@"
}
count() {
  tr -dc '\0' | wc -c
}

size_before="$(du -sh . | cut -f1)"

# An `-a` entry names its output, a `-d` entry, in its third field. When Go
# stores an output that the cache already has, it writes a new `-a` entry and
# leaves the old time on the `-d` entry. Keep the output of every `-a` entry
# that stays.
entries -name '*-a' -newer "${marker}" -exec cat {} + \
  | awk '$3 ~ /^[0-9a-f]+$/ && !seen[$3]++ { printf "./%s/%s-d\n", substr($3, 1, 2), $3 }' \
  | xargs -r touch -c

# List first, then delete: find must not walk directories that lose entries.
unused="$(mktemp)"
entries ! -newer "${marker}" -print0 > "${unused}"
deleted="$(count < "${unused}")"
xargs -0 -r rm -rf < "${unused}"
rm -f "${unused}"

kept="$(entries -print0 | count)"
echo "Deleted ${deleted} Go build cache entries that this job did not use, kept ${kept}."
echo "Size of the Go build cache: ${size_before} before, $(du -sh . | cut -f1) after."
