#!/usr/bin/env bats
# combsmith/.github#1736: instruction-hygiene is required on every repository
# through an org ruleset. A ruleset can only require a workflow with a
# pull_request, pull_request_target or merge_queue trigger, so it requires the
# thin caller .github/workflows/instruction-hygiene.yml, which calls the
# workflow_call reusable. Pins the caller's contract and the codified ruleset in
# standards/rulesets/instruction-hygiene.json.

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
CALLER_PATH=".github/workflows/instruction-hygiene.yml"
CALLER="$REPO_ROOT/$CALLER_PATH"
RULESET="$REPO_ROOT/standards/rulesets/instruction-hygiene.json"
FLEET_CQ="$REPO_ROOT/standards/rulesets/code-quality.json"
# combsmith/.github's repository id (GET repos/combsmith/.github → .id).
DOTGITHUB_REPO_ID=1193782397

# ── the caller ────────────────────────────────────────────────────────────────

@test "caller: exists" {
  [ -f "$CALLER" ]
}

@test "caller: triggers on pull_request and merge_group (a ruleset can require it)" {
  run yq -r '.on | keys | sort | join(",")' "$CALLER"
  [ "$status" -eq 0 ]
  [ "$output" = "merge_group,pull_request" ]
}

@test "caller: no paths or branches filter (a required workflow that is skipped never reports)" {
  run yq -r '.on.pull_request // {} | keys | length' "$CALLER"
  [ "$status" -eq 0 ]
  [ "$output" = "0" ]
}

@test "caller: calls the instruction-hygiene reusable with mode: enforce (#1781)" {
  run yq -r '.jobs[].uses' "$CALLER"
  [ "$status" -eq 0 ]
  [ "$output" = "combsmith/.github/.github/workflows/instruction-hygiene-reusable.yml@main" ]
  run yq -r '.jobs[].with.mode' "$CALLER"
  [ "$output" = "enforce" ]
}

@test "caller: one job, no secrets, read-only" {
  run yq -r '.jobs | length' "$CALLER"
  [ "$output" = "1" ]
  run yq -r '.jobs[] | has("secrets")' "$CALLER"
  [ "$output" = "false" ]
  run yq -o=json -I=0 '.permissions' "$CALLER"
  [ "$output" = "{}" ]
  run yq -o=json -I=0 '.jobs[].permissions' "$CALLER"
  [ "$output" = '{"contents":"read"}' ]
}

# ── the ruleset ───────────────────────────────────────────────────────────────

@test "ruleset: is valid JSON named instruction-hygiene, a branch ruleset" {
  run jq -r '[.name, .target] | join(" ")' "$RULESET"
  [ "$status" -eq 0 ]
  [ "$output" = "instruction-hygiene branch" ]
}

@test "ruleset: is active (evaluate never runs a workflows rule on this Team org, #1765)" {
  run jq -r '.enforcement' "$RULESET"
  [ "$status" -eq 0 ]
  [ "$output" = "active" ]
}

@test "ruleset: targets every repository's default branch" {
  run jq -c '.conditions.repository_name.include' "$RULESET"
  [ "$output" = '["~ALL"]' ]
  run jq -cS '.conditions.ref_name' "$RULESET"
  [ "$output" = '{"exclude":[],"include":["~DEFAULT_BRANCH"]}' ]
}

@test "ruleset: excludes the GHSA forks, the software-factory-owned repos and the empty repo" {
  run jq -c '.conditions.repository_name.exclude | sort' "$RULESET"
  [ "$output" = '["*-ghsa-????-????-????","software-factory","software-factory-canary","software-factory-canary-moved","software-factory-control-room"]' ]
}

@test "ruleset: the GHSA exclusion uses the same pattern as the fleet rulesets" {
  run jq -r '.conditions.repository_name.exclude[] | select(test("ghsa"))' "$RULESET"
  [ "$output" = "$(jq -r '.conditions.repository_name.exclude[] | select(test("ghsa"))' "$FLEET_CQ")" ]
}

@test "ruleset: one rule, a workflows rule requiring the caller in combsmith/.github at main" {
  run jq -r '.rules | map(.type) | join(",")' "$RULESET"
  [ "$output" = "workflows" ]
  run jq -cS '.rules[0].parameters.workflows' "$RULESET"
  [ "$output" = "$(jq -cnS --arg p "$CALLER_PATH" --argjson id "$DOTGITHUB_REPO_ID" \
    '[{path: $p, repository_id: $id, ref: "refs/heads/main"}]')" ]
}

@test "ruleset: the required workflow path is the caller in this repo" {
  run jq -r '.rules[0].parameters.workflows[0].path' "$RULESET"
  [ -f "$REPO_ROOT/$output" ]
}

@test "ruleset: carries the mandatory bypass actors (org admins, the automerge app)" {
  run jq -cS '.bypass_actors | sort_by(.actor_type)' "$RULESET"
  [ "$output" = "$(jq -cS '.bypass_actors | sort_by(.actor_type)' "$FLEET_CQ")" ]
}
