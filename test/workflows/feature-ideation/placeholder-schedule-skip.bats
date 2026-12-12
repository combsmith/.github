#!/usr/bin/env bats
# Scheduled runs skip, not fail, on the seed placeholder project_context (#1721).
#
# The caller stub ships with a `TODO: Replace this…` project_context that each
# repo must customise. repo-template keeps it on purpose (it is the seed), and
# a new repo has it until bootstrap, so every scheduled run went red at the
# analyze job's "Validate project_context is customised" step. Now an early
# step of `gather-signals` checks the context and, on a `schedule` run with the
# placeholder, prints a notice and sets `skip_placeholder=true`. The rest of
# gather-signals and `analyze` (and with it `publish`) are skipped, so no model
# runs and the run ends green. A manual dispatch still fails fast at the
# validate step, so whoever started it sees the error.
#
# The step's script is EXECUTED here with the env it gets in the workflow.

load 'helpers/setup'

WF="${TT_REPO_ROOT}/.github/workflows/feature-ideation-reusable.yml"
SEED="${TT_REPO_ROOT}/standards/workflows/feature-ideation.yml"
STEP_ID="context"

setup() {
  tt_make_tmpdir
  SCRIPT="${TT_TMP}/context-step.sh"
  yq -r ".jobs.gather-signals.steps[] | select(.id == \"${STEP_ID}\") | .run" "$WF" > "$SCRIPT"
  # The step sources the verdict from the tooling checkout.
  ln -s "$TT_REPO_ROOT" "${TT_TMP}/.feature-ideation-tooling"
}

teardown() { tt_cleanup_tmpdir; }

CUSTOMISED='TalkTerm is a terminal-native AI chat client for developers.
Competitors include Warp and iTerm2.'

# run_step <event_name> <project_context> — run the context step's script.
run_step() {
  : > "${TT_TMP}/output"
  : > "${TT_TMP}/summary"
  run env -i PATH="$PATH" \
    EVENT_NAME="$1" PROJECT_CONTEXT="$2" \
    GITHUB_OUTPUT="${TT_TMP}/output" GITHUB_STEP_SUMMARY="${TT_TMP}/summary" \
    bash -c 'cd "$1" && bash "$2"' _ "$TT_TMP" "$SCRIPT"
}

seed_context() {
  yq -r '.jobs.ideate.with.project_context' "$SEED"
}

# ── the step's script ────────────────────────────────────────────────────────

@test "context step: exists in gather-signals, after the two checkouts it depends on" {
  run yq -r '.jobs.gather-signals.steps[2].id' "$WF"
  [ "$status" -eq 0 ]
  [ "$output" = "$STEP_ID" ]
  [ -s "$SCRIPT" ]
  run yq -r '.jobs.gather-signals.steps[1].name' "$WF"
  [ "$output" = "Checkout feature-ideation tooling" ]
}

@test "context step: gets the event name and project_context through env, not inline" {
  run yq -r ".jobs.gather-signals.steps[] | select(.id == \"${STEP_ID}\") | .env.EVENT_NAME" "$WF"
  [ "$output" = '${{ github.event_name }}' ]
  run yq -r ".jobs.gather-signals.steps[] | select(.id == \"${STEP_ID}\") | .env.PROJECT_CONTEXT" "$WF"
  [ "$output" = '${{ inputs.project_context }}' ]
  ! grep -q '\${{' "$SCRIPT"
}

@test "schedule + the shipped seed placeholder: skips with a notice and exits 0" {
  local ctx
  ctx="$(seed_context)"
  [[ "$ctx" == *"TODO: Replace this"* ]]
  run_step schedule "$ctx"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qx "skip=true" "${TT_TMP}/output"
  [[ "$output" == *"::notice title=Feature ideation skipped::"* ]]
  [[ "$output" == *"project_context"* ]]
  grep -q "project_context" "${TT_TMP}/summary"
}

@test "schedule + a customised context: does not skip" {
  run_step schedule "$CUSTOMISED"
  [ "$status" -eq 0 ]
  grep -qx "skip=false" "${TT_TMP}/output"
  [[ "$output" != *"::notice"* ]]
}

@test "workflow_dispatch + the placeholder: does not skip, so the validate step still fails it" {
  run_step workflow_dispatch "$(seed_context)"
  [ "$status" -eq 0 ]
  grep -qx "skip=false" "${TT_TMP}/output"
}

@test "context step: a placeholder line in a customised context still counts as placeholder" {
  run_step schedule "Some text.
TODO: Replace this with a description of the project and its market."
  [ "$status" -eq 0 ]
  grep -qx "skip=true" "${TT_TMP}/output"
}

# ── the wiring ───────────────────────────────────────────────────────────────

@test "gather-signals exposes the skip as a job output" {
  run yq -r '.jobs.gather-signals.outputs.skip_placeholder' "$WF"
  [ "$output" = '${{ steps.context.outputs.skip }}' ]
}

@test "every other gather-signals step is skipped on a placeholder schedule run" {
  local n i cond
  n="$(yq -r '.jobs.gather-signals.steps | length' "$WF")"
  [ "$n" -gt 3 ]
  for ((i = 3; i < n; i++)); do
    cond="$(yq -r ".jobs.gather-signals.steps[$i].if // \"\"" "$WF")"
    [ "$cond" = "steps.context.outputs.skip != 'true'" ] || {
      echo "step $i has if: '$cond'"; return 1; }
  done
}

@test "analyze keeps the pause gate first and is skipped on a placeholder schedule run" {
  run yq -r '.jobs.analyze.if' "$WF"
  [ "$output" = "vars.AGENTS_PAUSED != 'true' && needs.gather-signals.outputs.skip_placeholder != 'true'" ]
}

@test "publish waits on analyze, so it is skipped with it" {
  run yq -r '.jobs.publish.needs[]' "$WF"
  [ "$output" = "analyze" ]
}

@test "analyze still fails fast on the placeholder (manual dispatch)" {
  run yq -r '.jobs.analyze.steps[] | select(.name == "Validate project_context is customised") | .run' "$WF"
  [ "$status" -eq 0 ]
  [[ "$output" == *"TODO: Replace this"* ]]
  [[ "$output" == *"exit 1"* ]]
}
