#!/usr/bin/env bats
# combsmith/.github#1887: the check for breaking model changes as a reusable
# workflow plus a thin caller stub. The verdicts are tested in
# test/domain-model/test_change_*.py. This suite pins the workflow's contract.

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
REUSABLE="$REPO_ROOT/.github/workflows/domain-model-breaking-reusable.yml"
CALLER="$REPO_ROOT/.github/workflows/domain-model-breaking.yml"
TEMPLATE="$REPO_ROOT/standards/workflows/domain-model-breaking.yml"
JOB='.jobs["domain-model-breaking"]'
COMPARE="Compare the domain models with their base"

step() { yq -r "$JOB.steps[] | select(.name == \"$1\") | $2" "$REUSABLE"; }

# --- The reusable ---

@test "reusable: workflow_call is its only trigger, and it takes no secrets" {
  [ "$(yq -r '.on | keys | join(",")' "$REUSABLE")" = "workflow_call" ]
  [ "$(yq -r '.on.workflow_call | has("secrets")' "$REUSABLE")" = "false" ]
  run grep -nE '^[^#]*(secrets\.|github\.token|pull_request_target)' "$REUSABLE"
  [ "$status" -eq 1 ]
}

@test "reusable: both inputs are optional and blocking is off by default" {
  [ "$(yq -r '.on.workflow_call.inputs | keys | sort | join(",")' "$REUSABLE")" = "blocking,path" ]
  [ "$(yq -r '.on.workflow_call.inputs[] | .required' "$REUSABLE" | sort -u)" = "false" ]
  [ "$(yq -r '.on.workflow_call.inputs.blocking | .type + "=" + (.default | tostring)' "$REUSABLE")" = "boolean=false" ]
  [ "$(yq -r '.on.workflow_call.inputs.path | .type + "=" + .default' "$REUSABLE")" = "string=" ]
}

@test "reusable: reads only, with no permission at the workflow level" {
  [ "$(yq -r '.permissions | length' "$REUSABLE")" = "0" ]
  [ "$(yq -r "$JOB.permissions | to_entries | map(.key + \"=\" + .value) | join(\",\")" "$REUSABLE")" = "contents=read" ]
}

@test "reusable: one job, which cannot hide a failure" {
  [ "$(yq -r '.jobs | keys | join(",")' "$REUSABLE")" = "domain-model-breaking" ]
  [ "$(yq -r "$JOB.name" "$REUSABLE")" = "domain-model-breaking" ]
  run grep -nE '^[^#]*(continue-on-error|\|\| true)' "$REUSABLE"
  [ "$status" -eq 1 ]
}

@test "reusable: takes nothing an agent could write for an approval" {
  # No environment, and nothing read from labels, comments, reviews, authors or pull request text.
  [ "$(yq -r "$JOB | has(\"environment\")" "$REUSABLE")" = "false" ]
  run grep -nE '^[^#]*github\.(actor|triggering_actor|event\.(pull_request|label|comment|review|sender))' "$REUSABLE"
  [ "$status" -eq 1 ]
}

@test "reusable: the caller and the tools are checked out side by side, without credentials" {
  run yq -r "$JOB.steps[] | select(.uses != null) | .with | [.repository // \"caller\", .path, .\"persist-credentials\"] | map(tostring) | join(\" \")" "$REUSABLE"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'caller caller false\ncombsmith/.github tooling false')" ]
}

@test "reusable: the caller is checked out with the history that holds its base" {
  [ "$(yq -r "$JOB.steps[] | select(.with.path == \"caller\") | .with.\"fetch-depth\"" "$REUSABLE")" = "0" ]
  [ "$(yq -r "$JOB.steps[] | select(.with.path == \"caller\") | .with | has(\"ref\")" "$REUSABLE")" = "false" ]
}

@test "reusable: the tools come from this reusable's own commit" {
  # shellcheck disable=SC2016 # a literal GitHub expression, not a shell expansion
  [ "$(yq -r "$JOB.steps[] | select(.with.path == \"tooling\") | .with.ref" "$REUSABLE")" = '${{ job.workflow_sha }}' ]
}

@test "reusable: the SHA guard runs first and rejects anything but a 40-hex commit" {
  [ "$(yq -r "$JOB.steps[0].name" "$REUSABLE")" = "Refuse an unresolved reusable commit" ]
  local script sha
  script="$(step "Refuse an unresolved reusable commit" .run)"
  for sha in "" main 0123456789abcdef; do
    run env WORKFLOW_SHA="$sha" bash -e -c "$script"
    [ "$status" -ne 0 ]
  done
  run env WORKFLOW_SHA="0123456789abcdef0123456789abcdef01234567" bash -e -c "$script"
  [ "$status" -eq 0 ]
}

@test "reusable: the sparse checkout holds the folders the script needs" {
  run yq -r "$JOB.steps[] | select(.with.path == \"tooling\") | .with.\"sparse-checkout\"" "$REUSABLE"
  [ "$output" = "$(printf 'scripts/domain_model\nscripts/domain_model_changes\nstandards/domain-model')" ]
  [ -d "$REPO_ROOT/scripts/domain_model" ]
  [ -d "$REPO_ROOT/scripts/domain_model_changes" ]
  [ -d "$REPO_ROOT/standards/domain-model" ]
}

@test "reusable: no run block interpolates an expression" {
  run yq -r "$JOB.steps[] | select(.run != null) | .run" "$REUSABLE"
  [ "$status" -eq 0 ]
  # shellcheck disable=SC2016 # a literal GitHub expression, not a shell expansion
  [[ "$output" != *'${{'* ]]
}

# The real step, in a workspace laid out as on the runner, with a stand-in for the interpreter.
run_compare_step() {
  local work="$BATS_TEST_TMPDIR/work"
  mkdir -p "$work/temp/venv/bin" "$work/caller"
  cat > "$work/temp/venv/bin/python" <<'FAKE'
#!/usr/bin/env bash
pwd -P
printf '<%s>\n' "$@"
exit "${FAKE_EXIT:-0}"
FAKE
  chmod +x "$work/temp/venv/bin/python"
  step "$COMPARE" .run > "$work/step.sh"
  [ "$(step "$COMPARE" '."working-directory"')" = "caller" ]
  # shellcheck disable=SC2016 # expanded by the inner shell
  run env RUNNER_TEMP="$work/temp" GITHUB_WORKSPACE="$work" GITHUB_STEP_SUMMARY="$work/summary" GITHUB_EVENT_NAME=pull_request \
    EVENT_BASE="" MODEL_PATH="$1" BLOCKING=false FAKE_EXIT="${2:-0}" bash -c 'cd "$1/caller" && bash -e "$1/step.sh"' _ "$work"
}

@test "reusable: the script runs isolated, inside the caller, with its inputs as single arguments" {
  # shellcheck disable=SC2016 # the literal text of the input
  run_compare_step '--blocking=$(touch pwned) a'
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == */work/caller ]]
  [ "${lines[1]}" = "<-I>" ]
  [[ "${lines[2]}" == *"/tooling/scripts/compare-domain-models.py>" ]]
  [ "${lines[3]}" = "<--event=pull_request>" ]
  [ "${lines[4]}" = "<--event-base=>" ]
  [ "${lines[5]}" = "<--head=HEAD>" ]
  [ "${lines[6]}" = "<--blocking=false>" ]
  [ "${lines[7]}" = "<--annotations>" ]
  [ "${lines[8]}" = "<--summary>" ]
  [ "${lines[9]}" = "<-->" ]
  # shellcheck disable=SC2016 # the literal text of the input
  [ "${lines[10]}" = '<--blocking=$(touch pwned) a>' ]
  [ ! -e "$BATS_TEST_TMPDIR/work/caller/pwned" ]
  [ -x "$REPO_ROOT/scripts/compare-domain-models.py" ]
}

@test "reusable: the exit code of the script is the result of the step" {
  run_compare_step "" 1
  [ "$status" -eq 1 ]
  run_compare_step "" 70
  [ "$status" -eq 70 ]
}

# --- The caller stub template other repos adopt ---

@test "template: runs on pull requests and the merge queue, with no paths filter" {
  [ "$(yq -r '.on | keys | sort | join(",")' "$TEMPLATE")" = "merge_group,pull_request" ]
  [ "$(yq -r '[.on[] | select(. != null)] | length' "$TEMPLATE")" = "0" ]
}

@test "template: a merge queue run is never cancelled" {
  # shellcheck disable=SC2016 # a literal GitHub expression, not a shell expansion
  [ "$(yq -r '.concurrency."cancel-in-progress"' "$TEMPLATE")" = '${{ github.event_name != '"'merge_group'"' }}' ]
}

@test "template: pins the standards channel, which the language is released on" {
  run grep -cE '^    uses: combsmith/\.github/\.github/workflows/domain-model-breaking-reusable\.yml@standards/v1-stable  # NOSONAR\(githubactions:S7637\) first-party channel ref$' "$TEMPLATE"
  [ "$output" = "1" ]
}

@test "template: grants contents read, passes no secrets and turns nothing on" {
  [ "$(yq -r '.permissions | length' "$TEMPLATE")" = "0" ]
  [ "$(yq -r "$JOB | keys | sort | join(\",\")" "$TEMPLATE")" = "permissions,uses" ]
  [ "$(yq -r "$JOB.permissions | to_entries | map(.key + \"=\" + .value) | join(\",\")" "$TEMPLATE")" = "contents=read" ]
}

@test "caller: the same triggers and concurrency as the template, by local ref, on the samples" {
  [ "$(yq -r "$JOB.uses" "$CALLER")" = "./.github/workflows/domain-model-breaking-reusable.yml" ]
  [ "$(yq -o=json -I0 '.on' "$CALLER")" = "$(yq -o=json -I0 '.on' "$TEMPLATE")" ]
  [ "$(yq -o=json -I0 '.concurrency' "$CALLER")" = "$(yq -o=json -I0 '.concurrency' "$TEMPLATE")" ]
  [ -d "$REPO_ROOT/$(yq -r "$JOB.with.path" "$CALLER")" ]
  [ "$(yq -r "$JOB.with | has(\"blocking\")" "$CALLER")" = "false" ]
}

@test "the check is required nowhere and is not rolled out" {
  run grep -rnE 'domain-model-breaking' "$REPO_ROOT/standards/rulesets" "$REPO_ROOT/scripts/deploy-standard-workflows.sh" "$REPO_ROOT/scripts/compliance-audit.sh"
  [ "$status" -eq 1 ]
}
