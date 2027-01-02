#!/usr/bin/env bats
# Tests of src/scripts/go-test-skip-checks.sh: only a file whose first word is
# the id of the running job makes the job skip its checks. The effect is read
# through go-mod-tidy-check.sh, one of the checks, which runs as a later step:
# it reads the BASH_ENV that the decision wrote. go and git are stubs on the
# PATH that record that the check ran.

setup() {
  DECIDE="${BATS_TEST_DIRNAME}/../scripts/go-test-skip-checks.sh"
  CHECK="${BATS_TEST_DIRNAME}/../scripts/go-mod-tidy-check.sh"
  export PARAM_SKIP_CHECKS_FILE="${BATS_TEST_TMPDIR}/skip-checks"
  export CIRCLE_WORKFLOW_JOB_ID="0f7c1a52-9d1e-4c58-8a55-3f1f6d1b2c3d"
  unset GO_TEST_SKIP_CHECKS_JOB
  export BASH_ENV="${BATS_TEST_TMPDIR}/bash_env"
  : > "${BASH_ENV}"

  export CALLS="${BATS_TEST_TMPDIR}/calls"
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  printf '#!/bin/sh\necho "$0" >> "${CALLS}"\n' > "${BATS_TEST_TMPDIR}/bin/go"
  cp "${BATS_TEST_TMPDIR}/bin/go" "${BATS_TEST_TMPDIR}/bin/git"
  chmod +x "${BATS_TEST_TMPDIR}/bin/go" "${BATS_TEST_TMPDIR}/bin/git"
  export PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
}

# The decision and then the check, as two steps of one job.
run_job() {
  run bash -eo pipefail "${DECIDE}"
  [ "${status}" -eq 0 ]
  decision="${output}"
  rm -f "${CALLS}"
  run bash -eo pipefail "${CHECK}"
  [ "${status}" -eq 0 ]
}

checks_are_skipped() {
  run_job
  [[ "${decision}" == "The checks are skipped: "* ]]
  [[ "${output}" == "Skipped "* ]]
  [ ! -e "${CALLS}" ]
}

checks_run() {
  run_job
  [[ "${decision}" == "All checks run: "* ]]
  [[ "${output}" != *"Skipped"* ]]
  [ -s "${CALLS}" ]
}

@test "a file with the id of this job skips the checks" {
  echo "${CIRCLE_WORKFLOW_JOB_ID}" > "${PARAM_SKIP_CHECKS_FILE}"
  checks_are_skipped
}

@test "words after the id are ignored, with and without a final newline" {
  echo "${CIRCLE_WORKFLOW_JOB_ID} 4b825dc642cb6eb9a060e54bf8d69288fbee4904" > "${PARAM_SKIP_CHECKS_FILE}"
  checks_are_skipped
  : > "${BASH_ENV}"
  printf '%s tree' "${CIRCLE_WORKFLOW_JOB_ID}" > "${PARAM_SKIP_CHECKS_FILE}"
  checks_are_skipped
}

@test "no file: the checks run" {
  checks_run
}

@test "an empty file: the checks run" {
  : > "${PARAM_SKIP_CHECKS_FILE}"
  checks_run
}

@test "the id of another job: the checks run, also when this id comes later or is a prefix" {
  for content in "another-job" "another-job ${CIRCLE_WORKFLOW_JOB_ID}" "${CIRCLE_WORKFLOW_JOB_ID}0"; do
    echo "${content}" > "${PARAM_SKIP_CHECKS_FILE}"
    checks_run
  done
}

@test "no job id: the checks run, also with a file whose first word is empty" {
  for id in unset empty; do
    if [ "${id}" = unset ]; then unset CIRCLE_WORKFLOW_JOB_ID; else export CIRCLE_WORKFLOW_JOB_ID=""; fi
    for content in "" " 4b825dc642cb6eb9a060e54bf8d69288fbee4904"; do
      echo "${content}" > "${PARAM_SKIP_CHECKS_FILE}"
      checks_run
    done
  done
}

# A directory, because the executor's root user can read a file of any mode.
@test "a file that cannot be read: the checks run" {
  mkdir "${PARAM_SKIP_CHECKS_FILE}"
  checks_run
}

@test "a value from another job or a context does not skip the checks" {
  export GO_TEST_SKIP_CHECKS_JOB="another-job"
  checks_run
  export GO_TEST_SKIP_CHECKS_JOB="" CIRCLE_WORKFLOW_JOB_ID=""
  checks_run
}
