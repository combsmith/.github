#!/usr/bin/env bats
# combsmith/.github#1877: the domain model check as a reusable workflow plus a
# thin caller stub. The check itself is tested in test/domain-model/test_ci.py.
# This suite pins the workflow's contract: what it may read, which version of the
# tools it runs, and that nothing from a pull request reaches a shell as code.

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
REUSABLE="$REPO_ROOT/.github/workflows/domain-model-reusable.yml"
CALLER="$REPO_ROOT/.github/workflows/domain-model.yml"
SELF_TEST="$REPO_ROOT/.github/workflows/domain-model-reusable-tests.yml"
TEMPLATE="$REPO_ROOT/standards/workflows/domain-model.yml"
JOB='.jobs["domain-model"]'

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

@test "reusable: one job named domain-model, which cannot hide a failure" {
  [ "$(yq -r '.jobs | keys | join(",")' "$REUSABLE")" = "domain-model" ]
  [ "$(yq -r "$JOB.name" "$REUSABLE")" = "domain-model" ]
  run grep -nE '^[^#]*(continue-on-error|\|\| true)' "$REUSABLE"
  [ "$status" -eq 1 ]
}

@test "reusable: the caller and the tools are checked out side by side, without credentials" {
  run yq -r "$JOB.steps[] | select(.uses != null) | .with | [.repository // \"caller\", .path, .\"persist-credentials\"] | map(tostring) | join(\" \")" "$REUSABLE"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'caller caller false\ncombsmith/.github tooling false')" ]
}

@test "reusable: the tools come from this reusable's own commit" {
  # shellcheck disable=SC2016 # a literal GitHub expression, not a shell expansion
  [ "$(yq -r "$JOB.steps[] | select(.with.path == \"tooling\") | .with.ref" "$REUSABLE")" = '${{ job.workflow_sha }}' ]
  run grep -nE '^[^#]*github\.job_workflow_sha' "$REUSABLE"
  [ "$status" -eq 1 ]
}

@test "reusable: the SHA guard runs first and rejects anything but a 40-hex commit" {
  [ "$(yq -r "$JOB.steps[0].name" "$REUSABLE")" = "Refuse an unresolved reusable commit" ]
  # shellcheck disable=SC2016 # a literal GitHub expression, not a shell expansion
  [ "$(step "Refuse an unresolved reusable commit" .env.WORKFLOW_SHA)" = '${{ job.workflow_sha }}' ]
  local script sha
  script="$(step "Refuse an unresolved reusable commit" .run)"
  for sha in "" main 0123456789abcdef; do
    run env WORKFLOW_SHA="$sha" bash -e -c "$script"
    [ "$status" -ne 0 ]
  done
  run env WORKFLOW_SHA="0123456789abcdef0123456789abcdef01234567" bash -e -c "$script"
  [ "$status" -eq 0 ]
}

@test "reusable: every checked-out folder the tools need is in the sparse checkout" {
  local folders folder
  folders="$(yq -r "$JOB.steps[] | select(.with.path == \"tooling\") | .with.\"sparse-checkout\"" "$REUSABLE")"
  while IFS= read -r folder; do
    [ -d "$REPO_ROOT/$folder" ] || { echo "missing: $folder"; return 1; }
  done <<< "$folders"
  grep -qxF 'scripts/domain_model' <<< "$folders"
  grep -qxF 'scripts/domain_model_ci' <<< "$folders"
  grep -qxF 'standards/domain-model' <<< "$folders"
}

@test "reusable: no run block interpolates an expression" {
  run yq -r "$JOB.steps[] | select(.run != null) | .run" "$REUSABLE"
  [ "$status" -eq 0 ]
  # shellcheck disable=SC2016 # a literal GitHub expression, not a shell expansion
  ! grep -qF '${{' <<< "$output"
}

# The real check step, in a workspace laid out as on the runner.
run_check_step() {
  local work="$BATS_TEST_TMPDIR/work"
  mkdir -p "$work/temp/venv/bin" "$work/caller"
  ln -sfn "$REPO_ROOT" "$work/tooling"
  # Stands in for the interpreter: it prints where it runs and what it is given.
  cat > "$work/temp/venv/bin/python" <<'FAKE'
#!/usr/bin/env bash
pwd -P
printf '<%s>\n' "$@"
exit "${FAKE_EXIT:-0}"
FAKE
  chmod +x "$work/temp/venv/bin/python"
  step "Check the domain models" .run > "$work/step.sh"
  [ "$(step "Check the domain models" '."working-directory"')" = "caller" ]
  run env RUNNER_TEMP="$work/temp" GITHUB_WORKSPACE="$work" MODEL_PATH="$1" BLOCKING="$2" FAKE_EXIT="${3:-0}" \
    bash -c 'cd "$1/caller" && bash -e "$1/step.sh"' _ "$work"
}

@test "reusable: the check runs isolated, inside the caller, with its inputs as single arguments" {
  run_check_step '$(touch pwned) a b' false
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == */work/caller ]]
  [ "${lines[1]}" = "<-I>" ]
  [[ "${lines[2]}" == *"/tooling/scripts/check-domain-models.py>" ]]
  # shellcheck disable=SC2016 # the literal text of the input
  [ "${lines[3]}" = '<--path=$(touch pwned) a b>' ]
  [ "${lines[4]}" = "<--blocking=false>" ]
  [ ! -e "$BATS_TEST_TMPDIR/work/caller/pwned" ]
  [ -f "$REPO_ROOT/scripts/check-domain-models.py" ]
}

@test "reusable: the exit code of the check is the result of the step" {
  run_check_step "" true 2
  [ "$status" -eq 2 ]
  run_check_step "" true 70
  [ "$status" -eq 70 ]
}

# --- The caller stub template other repos adopt ---

@test "template: runs on pull requests, main and the merge queue, with no paths filter" {
  [ "$(yq -r '.on | keys | sort | join(",")' "$TEMPLATE")" = "merge_group,pull_request,push" ]
  [ "$(yq -r '.on.push.branches | join(",")' "$TEMPLATE")" = "main" ]
  [ "$(yq -r '[.on[] | select(. != null) | (has("paths") or has("paths-ignore"))] | any' "$TEMPLATE")" = "false" ]
}

@test "template: a merge queue run is never cancelled" {
  # shellcheck disable=SC2016 # a literal GitHub expression, not a shell expansion
  [ "$(yq -r '.concurrency."cancel-in-progress"' "$TEMPLATE")" = '${{ github.event_name != '"'merge_group'"' }}' ]
}

@test "template: pins the standards channel, which the language is released on" {
  run grep -cE '^    uses: combsmith/\.github/\.github/workflows/domain-model-reusable\.yml@standards/v1-stable  # NOSONAR\(githubactions:S7637\) first-party channel ref$' "$TEMPLATE"
  [ "$output" = "1" ]
}

@test "template: grants contents read, passes no secrets and turns nothing on" {
  [ "$(yq -r '.permissions | length' "$TEMPLATE")" = "0" ]
  [ "$(yq -r "$JOB | keys | sort | join(\",\")" "$TEMPLATE")" = "permissions,uses" ]
  [ "$(yq -r "$JOB.permissions | to_entries | map(.key + \"=\" + .value) | join(\",\")" "$TEMPLATE")" = "contents=read" ]
}

# --- This repo's own caller and self-test ---

@test "caller: the same triggers and concurrency as the template, by local ref, on the samples" {
  [ "$(yq -r "$JOB.uses" "$CALLER")" = "./.github/workflows/domain-model-reusable.yml" ]
  [ "$(yq -o=json -I0 '.on' "$CALLER")" = "$(yq -o=json -I0 '.on' "$TEMPLATE")" ]
  [ "$(yq -o=json -I0 '.concurrency' "$CALLER")" = "$(yq -o=json -I0 '.concurrency' "$TEMPLATE")" ]
  [ -d "$REPO_ROOT/$(yq -r "$JOB.with.path" "$CALLER")" ]
}

@test "self-test: real runs cover a broken model and a repo without models" {
  [ -d "$REPO_ROOT/$(yq -r '.jobs["broken-model"].with.path' "$SELF_TEST")" ]
  [ "$(yq -r '.jobs["no-models"] | has("with")' "$SELF_TEST")" = "false" ]
  [ "$(yq -r '.jobs.results.needs | sort | join(",")' "$SELF_TEST")" = "broken-model,no-models" ]
}

# --- Report only, until the pilot passes ---

@test "the check is required nowhere and is not rolled out" {
  run grep -rnE 'domain-model' "$REPO_ROOT/standards/rulesets" "$REPO_ROOT/scripts/deploy-standard-workflows.sh" "$REPO_ROOT/scripts/compliance-audit.sh"
  [ "$status" -eq 1 ]
}
