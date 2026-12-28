#!/bin/bash
# go-cache-restore: give every restored Go build cache entry a time of 2 days
# ago, so that go-build-cache-prune.sh can tell which entries the job used.
#
# Inputs:
#   GOCACHE                the build cache, exported by go-cache-restore
# For the tests:
#   GO_BUILD_CACHE_MARKER  the file that carries the reset time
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
