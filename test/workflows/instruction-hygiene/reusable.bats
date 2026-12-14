#!/usr/bin/env bats
# combsmith/.github#1735: the instruction-hygiene check as a reusable workflow an
# org ruleset can require. Runs the reusable's real check step against a fake
# caller checkout, and pins the reusable's contract (workflow_call only, a `mode`
# input, no secrets, read-only, short timeout, stable job name).

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
REUSABLE="$REPO_ROOT/.github/workflows/instruction-hygiene-reusable.yml"
JOB="instruction-hygiene"
CHECK_STEP="Check agent instruction files"
TOOLING=".instruction-hygiene-tooling"

setup() {
  WORK="$(mktemp -d "$BATS_TEST_TMPDIR/caller.XXXXXX")"
  printf '# AGENTS.md\n' > "$WORK/AGENTS.md"
  printf '@AGENTS.md\n' > "$WORK/CLAUDE.md"
  # The tooling checkout sits inside the caller's workspace, as on the runner.
  ln -sfn "$REPO_ROOT" "$WORK/$TOOLING"
  unset GITHUB_ACTIONS
}

# run_check_step MODE — runs the reusable's check step the way the runner does.
run_check_step() {
  local script
  script="$(yq -r ".jobs[\"$JOB\"].steps[] | select(.name == \"$CHECK_STEP\") | .run" "$REUSABLE")"
  [ -n "$script" ] && [ "$script" != "null" ]
  printf '%s\n' "$script" > "$BATS_TEST_TMPDIR/check.sh"
  run env MODE="$1" bash -c 'cd "$1" && bash -e "$2"' _ "$WORK" "$BATS_TEST_TMPDIR/check.sh"
}

@test "job: a compliant caller passes" {
  run_check_step warn
  [ "$status" -eq 0 ]
  [[ "$output" == *"instruction-hygiene: OK"* ]]
}

@test "job: a bad CLAUDE.md pointer fails" {
  printf '@AGENTS.md\n\nmore\n' > "$WORK/CLAUDE.md"
  run_check_step warn
  [ "$status" -eq 1 ]
  [[ "$output" == *"CLAUDE.md"* ]]
}

@test "job: the tooling checkout is never mistaken for caller content" {
  rm "$WORK/AGENTS.md"
  run_check_step warn
  [ "$status" -eq 1 ]
  [[ "$output" == *"AGENTS.md is missing"* ]]
}

@test "job: mode is forwarded — enforce fails an oversize AGENTS.md, warn does not" {
  head -c 40000 /dev/zero | tr '\0' 'a' > "$WORK/AGENTS.md"
  run_check_step warn
  [ "$status" -eq 0 ]
  run_check_step enforce
  [ "$status" -eq 1 ]
}

@test "job: an invalid mode fails" {
  run_check_step strict
  [ "$status" -ne 0 ]
}

# --- Contract ---

@test "contract: triggered only by workflow_call" {
  run yq -r '.on | keys | join(",")' "$REUSABLE"
  [ "$output" = "workflow_call" ]
}

@test "contract: mode input is an optional string defaulting to warn" {
  [ "$(yq -r '.on.workflow_call.inputs.mode.type' "$REUSABLE")" = "string" ]
  [ "$(yq -r '.on.workflow_call.inputs.mode.required' "$REUSABLE")" = "false" ]
  [ "$(yq -r '.on.workflow_call.inputs.mode.default' "$REUSABLE")" = "warn" ]
}

@test "contract: needs no secrets" {
  [ "$(yq -r '.on.workflow_call.secrets // "none"' "$REUSABLE")" = "none" ]
  ! grep -q 'secrets\.' "$REUSABLE"
}

@test "contract: read-only permissions" {
  [ "$(yq -r '.permissions | length' "$REUSABLE")" = "0" ]
  [ "$(yq -r ".jobs[\"$JOB\"].permissions | to_entries | map(.key + \"=\" + .value) | join(\",\")" "$REUSABLE")" = "contents=read" ]
}

@test "contract: the job name is the required-check name" {
  [ "$(yq -r ".jobs | keys | join(\",\")" "$REUSABLE")" = "$JOB" ]
  [ "$(yq -r ".jobs[\"$JOB\"].name" "$REUSABLE")" = "$JOB" ]
}

@test "contract: a short timeout keeps the check well under a few minutes" {
  t="$(yq -r ".jobs[\"$JOB\"].timeout-minutes" "$REUSABLE")"
  [ "$t" -ge 1 ] && [ "$t" -le 3 ]
}

@test "contract: mode reaches the step via env, never interpolated into run" {
  [ "$(yq -r ".jobs[\"$JOB\"].steps[] | select(.name == \"$CHECK_STEP\") | .env.MODE" "$REUSABLE")" = '${{ inputs.mode }}' ]
  ! yq -r ".jobs[\"$JOB\"].steps[].run // \"\"" "$REUSABLE" | grep -q '\${{'
}

@test "contract: tooling is checked out at the reusable's own commit, without credentials" {
  run yq -r ".jobs[\"$JOB\"].steps[] | select(.with.repository == \"combsmith/.github\") | .with.ref" "$REUSABLE"
  [ "$output" = '${{ job.workflow_sha }}' ]
  [ "$(yq -r ".jobs[\"$JOB\"].steps[] | select(.uses != null) | .with.\"persist-credentials\"" "$REUSABLE" | sort -u)" = "false" ]
}

@test "contract: every action is pinned to a full commit SHA" {
  while IFS= read -r uses; do
    [[ "$uses" =~ @[0-9a-f]{40}$ ]] || { echo "unpinned: $uses"; return 1; }
  done < <(yq -r ".jobs[\"$JOB\"].steps[] | select(.uses != null) | .uses" "$REUSABLE")
}
