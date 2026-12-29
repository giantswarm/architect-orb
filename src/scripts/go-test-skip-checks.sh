#!/bin/bash
# go-test: decide if this job skips its checks, because they already passed.
#
# An earlier step of the same job writes the file. The checks are skipped only
# when the first word of the file is the id of this job. The file alone is no
# proof: a cache or a workspace can bring a copy that another job wrote.
#
# The script exports the matched job id, and each check compares it with the id
# of the running job. A value that comes from another job or from a context
# therefore skips nothing.
#
# Inputs:
#   PARAM_SKIP_CHECKS_FILE  the file that names the job; words after the first
#                           one are ignored
#   CIRCLE_WORKFLOW_JOB_ID  the id of the running job, set by CircleCI
# Output, in BASH_ENV:
#   GO_TEST_SKIP_CHECKS_JOB the id of this job, only when the checks are skipped
set -euo pipefail

job="${CIRCLE_WORKFLOW_JOB_ID:-}"
first_word=""
# read returns 1 at the end of the file, also when it read the word.
{ read -r -d '' first_word _ < "${PARAM_SKIP_CHECKS_FILE}"; } 2>/dev/null || true

if [[ -n "${job}" && "${first_word}" == "${job}" ]]; then
  echo "export GO_TEST_SKIP_CHECKS_JOB='${job}'" >> "${BASH_ENV}"
  echo "The checks are skipped: ${PARAM_SKIP_CHECKS_FILE} names this job (${job})."
else
  echo "All checks run: ${PARAM_SKIP_CHECKS_FILE} does not name this job (${job:-no job id})."
fi
