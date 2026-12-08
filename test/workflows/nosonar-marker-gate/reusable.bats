#!/usr/bin/env bats
# combsmith/.github#1669: the NOSONAR marker gate as a reusable workflow plus a
# thin caller stub, so every repo can run it without copying the scripts.
#
# Mirrors agent-shield's suite (test/workflows/agent-shield/severity-gate.bats):
# the reusable's real gate step runs against a fake caller checkout, and static
# guards pin the reusable's contract, the caller stub template, this repo's own
# caller, and the canary-ring registration.

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
REUSABLE="$REPO_ROOT/.github/workflows/nosonar-marker-gate-reusable.yml"
CALLER="$REPO_ROOT/.github/workflows/nosonar-marker-gate.yml"
TEMPLATE="$REPO_ROOT/standards/workflows/nosonar-marker-gate.yml"
RINGS="$REPO_ROOT/standards/canary-rings.json"
GATE_STEP="Reject invalid suppression markers"
TOOLING=".nosonar-marker-gate-tooling"

# --- The reusable's real gate step, against a fake caller checkout ---

setup() {
  WORK="$(mktemp -d "$BATS_TEST_TMPDIR/caller.XXXXXX")"
  cd "$WORK" || return 1
  git init -q
  git config user.email t@example.invalid
  git config user.name t
  # A pre-existing bad marker: diff mode must never flag it.
  printf 'x = 1  # NOSONAR\n' > old.py
  git add -A && git commit -qm base
  BASE="$(git rev-parse HEAD)"
  # The tooling checkout sits inside the caller's workspace, untracked, as on the runner.
  ln -sfn "$REPO_ROOT" "$WORK/$TOOLING"
  unset GITHUB_ACTIONS
}

commit() { git add -A && git commit -qm "${1:-change}"; }

# run_gate_step EVENT [PUSH_BEFORE] — runs the reusable's gate step the way the
# runner does (its own `bash -e`) in the fake caller checkout.
run_gate_step() {
  local event="$1" before="${2:-}" script
  script="$(yq -r ".jobs[\"nosonar-marker-gate\"].steps[] | select(.name == \"$GATE_STEP\") | .run" "$REUSABLE")"
  [ -n "$script" ] && [ "$script" != "null" ]
  printf '%s\n' "$script" > "$BATS_TEST_TMPDIR/gate.sh"
  run env GITHUB_EVENT_NAME="$event" PUSH_BEFORE="$before" \
    bash -c 'cd "$1" && bash -e "$2"' _ "$WORK" "$BATS_TEST_TMPDIR/gate.sh"
}

@test "job: a pull request that adds a valid marker passes (base HEAD^1)" {
  printf 'y = 2  # NOSONAR(S117) generated name\n' > a.py && commit
  run_gate_step pull_request
  [ "$status" -eq 0 ]
  [[ "$output" == *"NOSONAR markers OK"* ]]
}

@test "job: a pull request that adds a bare marker fails and names the line" {
  printf 'y = 2  # NOSONAR\n' > a.py && commit
  run_gate_step pull_request
  [ "$status" -eq 1 ]
  [[ "$output" == *"a.py:1: error: bare NOSONAR"* ]]
  [[ "$output" != *"old.py"* ]]
}

@test "job: a merge-queue run diffs against HEAD^1 too" {
  printf 'y = 2  # NOSONAR\n' > a.py && commit
  run_gate_step merge_group
  [ "$status" -eq 1 ]
  [[ "$output" == *"a.py:1: error: bare NOSONAR"* ]]
}

@test "job: a push is diffed from 'before', so an earlier commit in the push is caught" {
  printf 'y = 2  # NOSONAR\n' > a.py && commit first
  printf 'z = 3\n' > b.py && commit second
  # HEAD^1 alone would only see b.py and pass.
  run_gate_step push "$BASE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"a.py:1: error: bare NOSONAR"* ]]
}

@test "job: a push with a clean range passes" {
  printf 'z = 3\n' > b.py && commit
  run_gate_step push "$BASE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"NOSONAR markers OK"* ]]
}

@test "job: a new ref (zero 'before') checks the whole tree" {
  run_gate_step push 0000000000000000000000000000000000000000
  [ "$status" -eq 1 ]
  [[ "$output" == *"checking the whole tree"* ]]
  [[ "$output" == *"old.py:1: error: bare NOSONAR"* ]]
}

@test "job: an empty 'before' on a push checks the whole tree" {
  run_gate_step push ""
  [ "$status" -eq 1 ]
  [[ "$output" == *"checking the whole tree"* ]]
}

@test "job: an unreachable 'before' fails instead of checking only the last commit" {
  printf 'z = 3\n' > b.py && commit
  run_gate_step push 1234567890abcdef1234567890abcdef12345678
  [ "$status" -eq 1 ]
  [[ "$output" == *"is not reachable"* ]]
}

@test "job: a root commit with no parent checks the whole tree" {
  rm -rf "$WORK/.git" && git init -q && git config user.email t@example.invalid && git config user.name t
  printf 'y = 2\n' > a.py && git add a.py old.py && commit
  run_gate_step pull_request
  [ "$status" -eq 1 ]
  [[ "$output" == *"No parent commit"* ]]
}

@test "job: the untracked tooling checkout is never scanned as caller content" {
  run_gate_step push 0000000000000000000000000000000000000000
  [[ "$output" != *"$TOOLING"* ]]
}

# --- The reusable's contract ---

@test "reusable: workflow_call is its only trigger, with no inputs or secrets" {
  run yq -r '.on | keys | join(",")' "$REUSABLE"
  [ "$status" -eq 0 ]
  [ "$output" = "workflow_call" ]
  run yq -r '.on.workflow_call | (.inputs // {}) + (.secrets // {}) | length' "$REUSABLE"
  [ "$output" = "0" ]
}

@test "reusable: reads only, with no permission at the workflow level" {
  run yq -r '.permissions | length' "$REUSABLE"
  [ "$output" = "0" ]
  run yq -r '.jobs["nosonar-marker-gate"].permissions | to_entries | map(.key + "=" + .value) | join(",")' "$REUSABLE"
  [ "$output" = "contents=read" ]
}

@test "reusable: the job is named nosonar-marker-gate (right half of the required context)" {
  run yq -r '.jobs | keys | join(",")' "$REUSABLE"
  [ "$output" = "nosonar-marker-gate" ]
  run yq -r '.jobs["nosonar-marker-gate"].name' "$REUSABLE"
  [ "$output" = "nosonar-marker-gate" ]
}

@test "reusable: the caller repo is checked out with full history and no credentials" {
  local sel='.jobs["nosonar-marker-gate"].steps[] | select(.uses != null and (.uses | test("^actions/checkout@")) and .with.repository == null) | .with'
  run yq -r "$sel | [.\"fetch-depth\", .\"persist-credentials\"] | map(tostring) | join(\" \")" "$REUSABLE"
  [ "$status" -eq 0 ]
  [ "$output" = "0 false" ]
}

@test "reusable: the scripts come from combsmith/.github at its own commit, sparse, without credentials" {
  local sel=".jobs[\"nosonar-marker-gate\"].steps[] | select(.with.path == \"$TOOLING\") | .with"
  run yq -r "$sel | [.repository, .ref, .\"sparse-checkout\", .\"persist-credentials\"] | map(tostring) | join(\" \")" "$REUSABLE"
  [ "$status" -eq 0 ]
  # shellcheck disable=SC2016 # a literal GitHub expression, not a shell expansion
  [ "$output" = 'combsmith/.github ${{ job.workflow_sha }} scripts/lib false' ]
}

@test "reusable: never relies on github.job_workflow_sha, which is empty at step level (#839)" {
  run grep -nE '^[^#]*github\.job_workflow_sha' "$REUSABLE"
  [ "$status" -eq 1 ]
}

@test "reusable: refuses an unresolved job.workflow_sha before the tooling checkout" {
  local names guard checkout
  names="$(yq -r '.jobs["nosonar-marker-gate"].steps[].name // "unnamed"' "$REUSABLE")"
  guard="$(grep -n '^Refuse an unresolved reusable commit$' <<< "$names" | cut -d: -f1)"
  checkout="$(grep -n '^Check out the gate scripts at this reusable.s commit$' <<< "$names" | cut -d: -f1)"
  [ -n "$guard" ] && [ -n "$checkout" ] && [ "$guard" -lt "$checkout" ]
  run yq -r '.jobs["nosonar-marker-gate"].steps[] | select(.name == "Refuse an unresolved reusable commit") | .env.WORKFLOW_SHA' "$REUSABLE"
  # shellcheck disable=SC2016 # a literal GitHub expression, not a shell expansion
  [ "$output" = '${{ job.workflow_sha }}' ]
}

@test "reusable: the SHA guard rejects anything but a 40-hex commit" {
  local script
  script="$(yq -r '.jobs["nosonar-marker-gate"].steps[] | select(.name == "Refuse an unresolved reusable commit") | .run' "$REUSABLE")"
  run env WORKFLOW_SHA="" bash -e -c "$script"
  [ "$status" -ne 0 ]
  run env WORKFLOW_SHA="main" bash -e -c "$script"
  [ "$status" -ne 0 ]
  run env WORKFLOW_SHA="0123456789abcdef0123456789abcdef01234567" bash -e -c "$script"
  [ "$status" -eq 0 ]
}

@test "reusable: every tooling path it runs exists in this commit" {
  run grep -oE "\\${TOOLING}/[A-Za-z0-9._/-]+\\.sh" "$REUSABLE"
  [ "$status" -eq 0 ]
  while IFS= read -r p; do
    [ -f "$REPO_ROOT/${p#"$TOOLING"/}" ] || { echo "missing: $p"; return 1; }
  done <<< "$(sort -u <<< "$output")"
}

@test "reusable: the push 'before' SHA reaches the run block only through the environment" {
  run yq -r ".jobs[\"nosonar-marker-gate\"].steps[] | select(.name == \"$GATE_STEP\") | .run" "$REUSABLE"
  [ "$status" -eq 0 ]
  # shellcheck disable=SC2016 # a literal GitHub expression, not a shell expansion
  if grep -qF '${{' <<< "$output"; then
    echo "the gate step interpolates an expression into its run block"
    return 1
  fi
  run yq -r ".jobs[\"nosonar-marker-gate\"].steps[] | select(.name == \"$GATE_STEP\") | .env.PUSH_BEFORE" "$REUSABLE"
  # shellcheck disable=SC2016 # a literal GitHub expression, not a shell expansion
  [ "$output" = '${{ github.event.before }}' ]
}

# --- The caller stub template other repos adopt ---

@test "template: triggers on pull_request, push to main and merge_group, with no paths filter" {
  run yq -r '.on | keys | sort | join(",")' "$TEMPLATE"
  [ "$output" = "merge_group,pull_request,push" ]
  run yq -r '.on.push.branches | join(",")' "$TEMPLATE"
  [ "$output" = "main" ]
  run yq -r '[.on[] | select(. != null) | (has("paths") or has("paths-ignore"))] | any' "$TEMPLATE"
  [ "$output" = "false" ]
}

@test "template: calls the reusable at the v1-stable channel with the inline S7637 marker" {
  run grep -cE '^    uses: combsmith/\.github/\.github/workflows/nosonar-marker-gate-reusable\.yml@nosonar-marker-gate/v1-stable  # NOSONAR\(githubactions:S7637\) first-party channel ref$' "$TEMPLATE"
  [ "$output" = "1" ]
}

@test "template: job id nosonar-marker-gate makes the check 'nosonar-marker-gate / nosonar-marker-gate'" {
  run yq -r '.jobs | keys | join(",")' "$TEMPLATE"
  [ "$output" = "nosonar-marker-gate" ]
  run yq -r '.jobs["nosonar-marker-gate"].name // ""' "$TEMPLATE"
  [ -z "$output" ]
}

@test "template: grants only what the reusable job needs, and forwards no input" {
  run yq -r '.permissions | length' "$TEMPLATE"
  [ "$output" = "0" ]
  run yq -r '.jobs["nosonar-marker-gate"].permissions | to_entries | map(.key + "=" + .value) | join(",")' "$TEMPLATE"
  [ "$output" = "contents=read" ]
  run yq -r '.jobs["nosonar-marker-gate"] | has("with")' "$TEMPLATE"
  [ "$output" = "false" ]
}

# --- This repo's own caller (ring0 dogfood) ---

@test "caller: calls the reusable by local ref with the same triggers as the template" {
  run yq -r '.jobs["nosonar-marker-gate"].uses' "$CALLER"
  [ "$output" = "./.github/workflows/nosonar-marker-gate-reusable.yml" ]
  [ "$(yq -o=json -I0 '.on' "$CALLER")" = "$(yq -o=json -I0 '.on' "$TEMPLATE")" ]
  run yq -r '.jobs["nosonar-marker-gate"].permissions | to_entries | map(.key + "=" + .value) | join(",")' "$CALLER"
  [ "$output" = "contents=read" ]
}

@test "caller: no longer carries its own copy of the gate logic" {
  run grep -nE '^[^#]*scripts/check-nosonar-markers\.sh' "$CALLER"
  [ "$status" -eq 1 ]
}

@test "caller: a transitional job keeps the legacy 'nosonar-marker-gate' context reporting" {
  # Until the re-applied ruleset requires the new context, the old bare context
  # must still report, and only pass when the reusable job passed.
  local legacy
  legacy="$(yq -r '.jobs | to_entries[] | select(.value.name == "nosonar-marker-gate") | .key' "$CALLER")"
  [ -n "$legacy" ]
  [ "$(yq -r ".jobs[\"$legacy\"].needs" "$CALLER")" = "nosonar-marker-gate" ]
  # shellcheck disable=SC2016 # a literal GitHub expression, not a shell expansion
  [ "$(yq -r ".jobs[\"$legacy\"].if" "$CALLER")" = '${{ always() }}' ]
  local script
  script="$(yq -r ".jobs[\"$legacy\"].steps[0].run" "$CALLER")"
  run env RESULT=success bash -e -c "$script"
  [ "$status" -eq 0 ]
  for r in failure cancelled skipped; do
    run env RESULT="$r" bash -e -c "$script"
    [ "$status" -ne 0 ] || { echo "result '$r' passed the legacy context"; return 1; }
  done
}

@test "ruleset: requires the new 'nosonar-marker-gate / nosonar-marker-gate' context" {
  run jq -r '.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context' \
    "$REPO_ROOT/standards/rulesets/nosonar-marker-gate.json"
  [ "$output" = "nosonar-marker-gate / nosonar-marker-gate" ]
}

# --- Canary-ring registration ---

@test "registry: nosonar-marker-gate is registered with its reusable and run workflow name" {
  run jq -r '.agents["nosonar-marker-gate"] | [.host, .reusable, .run_workflow] | join(" ")' "$RINGS"
  [ "$output" = "combsmith/.github .github/workflows/nosonar-marker-gate-reusable.yml nosonar-marker-gate" ]
  [ "$(yq -r '.name' "$TEMPLATE")" = "nosonar-marker-gate" ]
}

@test "registry: the rings mirror agent-shield's" {
  [ "$(jq -c '.agents["nosonar-marker-gate"].rings' "$RINGS")" = "$(jq -c '.agents["agent-shield"].rings' "$RINGS")" ]
}

@test "registry: the agent watches exactly the three gate scripts, and all exist" {
  run jq -r '.agents["nosonar-marker-gate"] | (.agent_ref_paths + .autocut.watched_paths) | unique | join(",")' "$RINGS"
  [ "$output" = "scripts/check-nosonar-markers.sh,scripts/lib/nosonar-gate-base.sh,scripts/lib/nosonar-markers.sh" ]
  local p
  while IFS= read -r p; do
    [ -f "$REPO_ROOT/$p" ] || { echo "missing: $p"; return 1; }
  done < <(jq -r '.agents["nosonar-marker-gate"].agent_ref_paths[]' "$RINGS")
}
