#!/usr/bin/env bats
# Tests for the pure merge-queue audit helpers in scripts/lib/merge-queue-audit.sh
# (merge-queue ADR §7, docs/initiatives/merge-queue-adr.md, #1836).
#
#   mq_branch_facts          one rules/branches read -> queue, strict, contexts
#   mq_repo_targeted         does merge-queue.json's repository_name target a repo
#   mq_workflow_facts        one workflow (as JSON) -> merge_group, push-on-queue, jobs
#   mq_contexts_no_merge_group  required contexts with no merge_group provider

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"

setup() {
  # shellcheck source=../../../scripts/lib/merge-queue-audit.sh
  . "$REPO_ROOT/scripts/lib/merge-queue-audit.sh"
}

# yaml <text> -> the workflow as compact JSON, the form the audit feeds the helpers.
yaml() { printf '%s\n' "$1" | yq -o=json -I=0 '.'; }

RSC_STRICT='{"type":"required_status_checks","ruleset_id":1,"parameters":{"strict_required_status_checks_policy":true,"required_status_checks":[{"context":"SonarCloud"},{"context":"CodeQL"}]}}'
RSC_LOOSE='{"type":"required_status_checks","ruleset_id":2,"parameters":{"strict_required_status_checks_policy":false,"required_status_checks":[{"context":"duplicate-decl-gate"},{"context":"CodeQL"}]}}'
MQ_RULE='{"type":"merge_queue","ruleset_id":9,"parameters":{"merge_method":"SQUASH","grouping_strategy":"ALLGREEN","min_entries_to_merge":1,"min_entries_to_merge_wait_minutes":0,"max_entries_to_merge":5,"max_entries_to_build":5,"check_response_timeout_minutes":60}}'

# --- mq_branch_facts --------------------------------------------------------

@test "branch facts: a merge_queue rule means a queue; contexts pooled and unique" {
  run mq_branch_facts "[$RSC_STRICT,$RSC_LOOSE,$MQ_RULE]"
  [ "$status" -eq 0 ]
  [ "$(jq -r .queue <<< "$output")" = "true" ]
  [ "$(jq -c .contexts <<< "$output")" = '["CodeQL","SonarCloud","duplicate-decl-gate"]' ]
  [ "$(jq -r '.queue_rules[0].ruleset_id' <<< "$output")" = "9" ]
}

@test "branch facts: strict is on when any required_status_checks rule is strict" {
  run mq_branch_facts "[$RSC_LOOSE,$RSC_STRICT]"
  [ "$(jq -r .strict <<< "$output")" = "true" ]
  [ "$(jq -r .queue <<< "$output")" = "false" ]
}

@test "branch facts: strict is off when every required_status_checks rule is loose" {
  run mq_branch_facts "[$RSC_LOOSE]"
  [ "$(jq -r .strict <<< "$output")" = "false" ]
}

@test "branch facts: no required_status_checks rule -> strict none" {
  run mq_branch_facts '[{"type":"deletion"}]'
  [ "$(jq -r .strict <<< "$output")" = "none" ]
  [ "$(jq -c .contexts <<< "$output")" = "[]" ]
}

@test "branch facts: a non-array input fails" {
  run mq_branch_facts '{"message":"Not Found"}'
  [ "$status" -ne 0 ]
}

# --- mq_repo_targeted -------------------------------------------------------

@test "targeted: a repo named in include" {
  run mq_repo_targeted '{"conditions":{"repository_name":{"include":[".github-private"],"exclude":[]}}}' .github-private
  [ "$status" -eq 0 ]
}

@test "targeted: a repo not named in include" {
  run mq_repo_targeted '{"conditions":{"repository_name":{"include":[".github-private"],"exclude":[]}}}' .github
  [ "$status" -eq 1 ]
}

@test "targeted: ~ALL minus an exclude" {
  local c='{"conditions":{"repository_name":{"include":["~ALL"],"exclude":["broodly"]}}}'
  run mq_repo_targeted "$c" markets
  [ "$status" -eq 0 ]
  run mq_repo_targeted "$c" broodly
  [ "$status" -eq 1 ]
}

@test "targeted: a glob pattern matches as fnmatch" {
  local c='{"conditions":{"repository_name":{"include":["bmad-*"]}}}'
  run mq_repo_targeted "$c" bmad-bgreat-suite
  [ "$status" -eq 0 ]
  run mq_repo_targeted "$c" xbmad-x
  [ "$status" -eq 1 ]
  run mq_repo_targeted '{"conditions":{"repository_name":{"include":[".github"]}}}' xgithub
  [ "$status" -eq 1 ]
}

@test "targeted: no repository_name condition -> undecidable (2)" {
  run mq_repo_targeted '{"conditions":{"repository_property":{"include":[]}}}' markets
  [ "$status" -eq 2 ]
}

# --- mq_workflow_facts ------------------------------------------------------

@test "workflow facts: merge_group in the on: map" {
  run mq_workflow_facts "$(yaml $'on:\n  pull_request:\n  merge_group:\njobs:\n  scan:\n    name: SonarCloud\n    runs-on: x')" main
  [ "$status" -eq 0 ]
  [ "$(jq -r .merge_group <<< "$output")" = "true" ]
  [ "$(jq -c .jobs <<< "$output")" = '[{"name":"SonarCloud","reusable":false,"uses":null,"matrix":false}]' ]
}

@test "workflow facts: on as a string or a list" {
  run mq_workflow_facts "$(yaml 'on: merge_group')" main
  [ "$(jq -r .merge_group <<< "$output")" = "true" ]
  run mq_workflow_facts "$(yaml 'on: [push, pull_request]')" main
  [ "$(jq -r .merge_group <<< "$output")" = "false" ]
  [ "$(jq -r .push_on_queue <<< "$output")" = "true" ]
}

@test "workflow facts: job name falls back to the id; a uses: job is a reusable caller" {
  run mq_workflow_facts "$(yaml $'on: pull_request\njobs:\n  agent-shield:\n    uses: combsmith/.github/.github/workflows/agent-shield-reusable.yml@stable')" main
  [ "$(jq -c .jobs <<< "$output")" = '[{"name":"agent-shield","reusable":true,"uses":"combsmith/.github/.github/workflows/agent-shield-reusable.yml@stable","matrix":false}]' ]
}

@test "push on queue: bare push and push with only paths fire on gh-readonly-queue" {
  run mq_workflow_facts "$(yaml $'on:\n  push:')" main
  [ "$(jq -r .push_on_queue <<< "$output")" = "true" ]
  run mq_workflow_facts "$(yaml $'on:\n  push:\n    paths: [\"src/**\"]')" main
  [ "$(jq -r .push_on_queue <<< "$output")" = "true" ]
}

@test "push on queue: branches: [main] or tags only do not fire" {
  run mq_workflow_facts "$(yaml $'on:\n  push:\n    branches: [main]')" main
  [ "$(jq -r .push_on_queue <<< "$output")" = "false" ]
  run mq_workflow_facts "$(yaml $'on:\n  push:\n    tags: [\"v*\"]')" main
  [ "$(jq -r .push_on_queue <<< "$output")" = "false" ]
}

@test "push on queue: branches: ['**'] fires; ['*'] does not (no slash)" {
  run mq_workflow_facts "$(yaml $'on:\n  push:\n    branches: [\"**\"]')" main
  [ "$(jq -r .push_on_queue <<< "$output")" = "true" ]
  run mq_workflow_facts "$(yaml $'on:\n  push:\n    branches: [\"*\"]')" main
  [ "$(jq -r .push_on_queue <<< "$output")" = "false" ]
}

@test "push on queue: a negated pattern after ** stops it" {
  run mq_workflow_facts "$(yaml $'on:\n  push:\n    branches: [\"**\", \"!gh-readonly-queue/**\"]')" main
  [ "$(jq -r .push_on_queue <<< "$output")" = "false" ]
}

@test "push on queue: branches-ignore fires unless it ignores the queue ref" {
  run mq_workflow_facts "$(yaml $'on:\n  push:\n    branches-ignore: [\"dependabot/**\"]')" main
  [ "$(jq -r .push_on_queue <<< "$output")" = "true" ]
  run mq_workflow_facts "$(yaml $'on:\n  push:\n    branches-ignore: [\"gh-readonly-queue/**\"]')" main
  [ "$(jq -r .push_on_queue <<< "$output")" = "false" ]
}

@test "push on queue: no push trigger" {
  run mq_workflow_facts "$(yaml $'on:\n  workflow_call:')" main
  [ "$(jq -r .push_on_queue <<< "$output")" = "false" ]
}

# --- mq_contexts_no_merge_group --------------------------------------------

_wfs() {
  # file|merge_group|job-name|reusable ...
  local out='[]' spec f mg n r
  for spec in "$@"; do
    IFS='|' read -r f mg n r <<< "$spec"
    out=$(jq -c --arg f "$f" --argjson mg "$mg" --arg n "$n" --argjson r "$r" \
      '. + [{file:$f, facts:{merge_group:$mg, push_on_queue:false, jobs:[{name:$n, reusable:$r}]}}]' <<< "$out")
  done
  printf '%s' "$out"
}

@test "contexts: a provider with merge_group -> nothing reported" {
  run mq_contexts_no_merge_group '["SonarCloud"]' "$(_wfs 'sonarcloud.yml|true|SonarCloud|false')"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "contexts: a provider without merge_group -> context and file" {
  run mq_contexts_no_merge_group '["SonarCloud"]' "$(_wfs 'sonarcloud.yml|false|SonarCloud|false')"
  [ "$output" = $'SonarCloud\tsonarcloud.yml\t' ]
}

@test "contexts: no provider at all -> none" {
  run mq_contexts_no_merge_group '["CodeQL"]' "$(_wfs 'sonarcloud.yml|true|SonarCloud|false')"
  [ "$output" = $'CodeQL\t\t' ]
}

@test "contexts: a reusable caller provides '<job> / <inner>'; a plain job does not" {
  run mq_contexts_no_merge_group '["agent-shield / AgentShield"]' "$(_wfs 'agent-shield.yml|true|agent-shield|true')"
  [ -z "$output" ]
  run mq_contexts_no_merge_group '["agent-shield / AgentShield"]' "$(_wfs 'agent-shield.yml|true|agent-shield|false')"
  [ "$output" = $'agent-shield / AgentShield\t\t' ]
}

@test "contexts: a bare reusable-caller name is not a provider; a plain job's bare name is" {
  run mq_contexts_no_merge_group '["agent-shield"]' "$(_wfs 'agent-shield.yml|true|agent-shield|true')"
  [ "$output" = $'agent-shield\t\t' ]
  run mq_contexts_no_merge_group '["agent-shield"]' "$(_wfs 'agent-shield.yml|true|agent-shield|false')"
  [ -z "$output" ]
}

@test "contexts: a matrix job provides 'name (values)'" {
  run mq_contexts_no_merge_group '["mutation (all)"]' "$(_wfs 'mutation.yml|false|mutation|false')"
  [ "$output" = $'mutation (all)\tmutation.yml\t' ]
}

@test "contexts: a suffixed context needs a matrix job (matrix metadata)" {
  local wf='[{"file":"ci.yml","facts":{"merge_group":true,"jobs":[{"name":"test","reusable":false,"matrix":false}]}}]'
  run mq_contexts_no_merge_group '["test (windows)"]' "$wf"
  [ "$output" = $'test (windows)\t\t' ]
  wf='[{"file":"ci.yml","facts":{"merge_group":true,"jobs":[{"name":"test","reusable":false,"matrix":true}]}}]'
  run mq_contexts_no_merge_group '["test (windows)"]' "$wf"
  [ -z "$output" ]
}

@test "contexts: slashes in reusable matrix values are accepted" {
  run mq_contexts_no_merge_group '["build (a/b) / test"]' "$(_wfs 'b.yml|true|build|true')"
  [ -z "$output" ]
}

@test "contexts: one provider with merge_group is enough" {
  run mq_contexts_no_merge_group '["CodeQL"]' "$(_wfs 'a.yml|false|CodeQL|false' 'codeql.yml|true|CodeQL|false')"
  [ -z "$output" ]
}

@test "contexts: an expression in the job name matches as a wildcard" {
  run mq_contexts_no_merge_group '["test (ubuntu)"]' "$(_wfs 'ci.yml|false|test (${{ matrix.os }})|false')"
  [ "$output" = $'test (ubuntu)\tci.yml\t' ]
}

@test "contexts: regex metacharacters in a job name are literal" {
  run mq_contexts_no_merge_group '["build+test"]' "$(_wfs 'ci.yml|true|build.test|false')"
  [ "$output" = $'build+test\t\t' ]
}

@test "contexts: a job name that is only an expression provides nothing (never passes silently)" {
  run mq_contexts_no_merge_group '["SonarCloud"]' "$(_wfs 'x.yml|true|${{ inputs.name }}|false')"
  # Third column: the files whose expression-only job names could not be matched.
  [ "$output" = $'SonarCloud\t\tx.yml' ]
}

@test "contexts: a reusable caller with a matrix provides '<job> (<values>) / <inner>'" {
  run mq_contexts_no_merge_group '["build (linux) / test"]' "$(_wfs 'b.yml|true|build|true')"
  [ -z "$output" ]
  # A plain matrix job does not get the ' / ' suffix.
  run mq_contexts_no_merge_group '["build (linux) / test"]' "$(_wfs 'b.yml|true|build|false')"
  [ "$output" = $'build (linux) / test\t\t' ]
}

@test "contexts: an expression containing braces is still an expression" {
  run mq_contexts_no_merge_group '["lint py"]' "$(_wfs "l.yml|true|lint \${{ format('{0}', matrix.x) }}|false")"
  [ -z "$output" ]
}

@test "push on queue: ? + and [] are GitHub filter operators, not literals" {
  run mq_workflow_facts "$(yaml $'on:\n  push:\n    branches: [\"gh-readonly-queue/mai?n/**\"]')" main
  [ "$(jq -r .push_on_queue <<< "$output")" = "true" ]
  run mq_workflow_facts "$(yaml $'on:\n  push:\n    branches: [\"gh-readonly-queu[ae]/**\"]')" main
  [ "$(jq -r .push_on_queue <<< "$output")" = "true" ]
  run mq_workflow_facts "$(yaml $'on:\n  push:\n    branches: [\"gh-readonly-queue/ma+in/**\"]')" main
  [ "$(jq -r .push_on_queue <<< "$output")" = "true" ]
  run mq_workflow_facts "$(yaml $'on:\n  push:\n    branches: [\"gh-readonly-queue/x+/**\"]')" main
  [ "$(jq -r .push_on_queue <<< "$output")" = "false" ]
}

@test "targeted: repository names match case-insensitively" {
  run mq_repo_targeted '{"conditions":{"repository_name":{"include":[".GitHub-Private"]}}}' .github-private
  [ "$status" -eq 0 ]
}

@test "contexts: reusable caller with resolved inner jobs only provides those" {
  local wf='[{"file":"a.yml","facts":{"merge_group":true,"push_on_queue":false,"jobs":[{"name":"agent-shield","reusable":true,"matrix":false,"inner":["AgentShield"]}]}}]'
  run mq_contexts_no_merge_group '["agent-shield / AgentShield"]' "$wf"
  [ -z "$output" ]
  run mq_contexts_no_merge_group '["agent-shield / nonexistent"]' "$wf"
  [ "$output" = $'agent-shield / nonexistent\t\t' ]
}

# --- review findings on #1842 (lane MQ3b) ------------------------------------

@test "workflow facts: merge_group branch filters are evaluated against the default branch" {
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    branches: [\"release/*\"]')" main
  [ "$(jq -r .merge_group <<< "$output")" = "false" ]
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    branches-ignore: [main]')" main
  [ "$(jq -r .merge_group <<< "$output")" = "false" ]
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    branches: [main]')" main
  [ "$(jq -r .merge_group <<< "$output")" = "true" ]
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    branches: [\"**\", \"!main\"]')" main
  [ "$(jq -r .merge_group <<< "$output")" = "false" ]
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    branches-ignore: [\"release/**\"]')" main
  [ "$(jq -r .merge_group <<< "$output")" = "true" ]
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    types: [checks_requested]')" main
  [ "$(jq -r .merge_group <<< "$output")" = "true" ]
}

@test "push on queue: a push with only tags-ignore does not run on branches" {
  # GitHub: with only tags/tags-ignore defined, the workflow does not run for
  # branch pushes (workflow-syntax, on.push.<branches|tags>).
  run mq_workflow_facts "$(yaml $'on:\n  push:\n    tags-ignore: [\"v*\"]')" main
  [ "$(jq -r .push_on_queue <<< "$output")" = "false" ]
}

@test "contexts: a matrix inner job of a resolved caller provides '<caller> / <inner> (<values>)'" {
  local wf='[{"file":"ci.yml","facts":{"merge_group":true,"jobs":[{"name":"ci","reusable":true,"matrix":false,"inner":[{"name":"test","matrix":true,"reusable":false}]}]}}]'
  run mq_contexts_no_merge_group '["ci / test (ubuntu-latest)"]' "$wf"
  [ -z "$output" ]
  run mq_contexts_no_merge_group '["ci / test"]' "$wf"
  [ -z "$output" ]
  # Not a matrix inner job: no suffix.
  wf='[{"file":"ci.yml","facts":{"merge_group":true,"jobs":[{"name":"ci","reusable":true,"matrix":false,"inner":[{"name":"test","matrix":false,"reusable":false}]}]}}]'
  run mq_contexts_no_merge_group '["ci / test (ubuntu-latest)"]' "$wf"
  [ "$output" = $'ci / test (ubuntu-latest)\t\t' ]
}

@test "contexts: a resolved inner name without matrix metadata may carry a matrix suffix" {
  local wf='[{"file":"ci.yml","facts":{"merge_group":true,"jobs":[{"name":"ci","reusable":true,"matrix":false,"inner":["test"]}]}}]'
  run mq_contexts_no_merge_group '["ci / test (ubuntu-latest)"]' "$wf"
  [ -z "$output" ]
}

@test "contexts: an inner job named only by an expression provides nothing, and its file is named" {
  local wf='[{"file":"ci.yml","facts":{"merge_group":true,"jobs":[{"name":"CI","reusable":true,"matrix":false,"inner":[{"name":"${{ inputs.label }}","matrix":false}]}]}}]'
  run mq_contexts_no_merge_group '["CI / Lint"]' "$wf"
  [ "$output" = $'CI / Lint\t\tci.yml' ]
  run mq_contexts_no_merge_group '["CI / typo","CI / a / b"]' "$wf"
  [ "$output" = $'CI / typo\t\tci.yml\nCI / a / b\t\tci.yml' ]
}

@test "contexts: a resolved inner job provides only its own name, never a deeper level" {
  local wf='[{"file":"ci.yml","facts":{"merge_group":true,"jobs":[{"name":"caller","reusable":true,"matrix":false,"inner":[{"name":"inner","matrix":false,"reusable":true}]}]}}]'
  run mq_contexts_no_merge_group '["caller / inner / typo"]' "$wf"
  [ "$output" = $'caller / inner / typo\t\t' ]
}

@test "unresolved callers: only contexts under an unresolved caller's prefix are returned" {
  local e='[{"file":"ci.yml","facts":{"merge_group":true,"jobs":[{"name":"scan","reusable":true,"matrix":false,"uses":"./x.yml"},{"name":"ok","reusable":true,"matrix":false,"uses":"./y.yml","inner":["a"]},{"name":"build","reusable":true,"matrix":true,"uses":"./z.yml"}]}}]'
  run mq_contexts_via_unresolved '["scan / a","scanner / a","ok / a","SonarCloud","build (linux) / t","build / t"]' "$e"
  [ "$status" -eq 0 ]
  [ "$output" = $'build (linux) / t\nbuild / t\nscan / a' ]
  run mq_contexts_via_unresolved '["SonarCloud"]' "$e"
  [ -z "$output" ]
}

@test "workflow facts: merge_group with both branches and branches-ignore is invalid, no provider" {
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    branches: [main]\n    branches-ignore: [x]')" main
  [ "$(jq -r .merge_group <<< "$output")" = "false" ]
}

@test "workflow facts: merge_group types without checks_requested never run for the queue, no provider" {
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    types: [other]\n    branches: [main]')" main
  [ "$(jq -r .merge_group <<< "$output")" = "false" ]
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    types: other')" main
  [ "$(jq -r .merge_group <<< "$output")" = "false" ]
}

@test "workflow facts: merge_group types null or empty -> no provider (fail closed)" {
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    types:')" main
  [ "$(jq -r .merge_group <<< "$output")" = "false" ]
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    types: []')" main
  [ "$(jq -r .merge_group <<< "$output")" = "false" ]
}

@test "workflow facts: merge_group types including checks_requested (list or string) is a provider" {
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    types: [checks_requested]')" main
  [ "$(jq -r .merge_group <<< "$output")" = "true" ]
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    types: checks_requested')" main
  [ "$(jq -r .merge_group <<< "$output")" = "true" ]
}

@test "branch facts: contexts pinned to an app other than GitHub Actions are listed" {
  local r='[{"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":false,"required_status_checks":[{"context":"test","integration_id":57789},{"context":"SonarCloud","integration_id":15368},{"context":"lint"}]}}]'
  run mq_branch_facts "$r"
  [ "$status" -eq 0 ]
  [ "$(jq -c .contexts <<< "$output")" = '["SonarCloud","lint","test"]' ]
  [ "$(jq -c .app_pinned <<< "$output")" = '[{"context":"test","integration_id":57789}]' ]
}

@test "facts: merge_group branch filters are evaluated against the default branch" {
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    branches: [release/*]\njobs:\n  t: {}')" main
  [ "$(jq -r .merge_group <<< "$output")" = "false" ]
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    branches-ignore: [main]\njobs:\n  t: {}')" main
  [ "$(jq -r .merge_group <<< "$output")" = "false" ]
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    branches: [main]\njobs:\n  t: {}')" main
  [ "$(jq -r .merge_group <<< "$output")" = "true" ]
}

# --- CodeRabbit review of 5052df3 --------------------------------------------

@test "workflow facts: a push filter excluding one queue PR still fires on the others" {
  run mq_workflow_facts "$(yaml $'on:\n  push:\n    branches: [\'**\', \'!gh-readonly-queue/main/pr-1-*\']')" main
  [ "$(jq -r .push_on_queue <<< "$output")" = "true" ]
  run mq_workflow_facts "$(yaml $'on:\n  push:\n    branches: [\'**\', \'!gh-readonly-queue/**\']')" main
  [ "$(jq -r .push_on_queue <<< "$output")" = "false" ]
  run mq_workflow_facts "$(yaml $'on:\n  push:\n    branches-ignore: [\'gh-readonly-queue/main/pr-1-*\']')" main
  [ "$(jq -r .push_on_queue <<< "$output")" = "true" ]
}

@test "workflow facts: an escaped filter operator matches literally" {
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    branches: [\'release\\+1\']')" 'release+1'
  [ "$(jq -r .merge_group <<< "$output")" = "true" ]
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    branches: [\'release+1\']')" 'release+1'
  [ "$(jq -r .merge_group <<< "$output")" = "false" ]
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    branches: [\'a\\*b\']')" 'a*b'
  [ "$(jq -r .merge_group <<< "$output")" = "true" ]
  run mq_workflow_facts "$(yaml $'on:\n  merge_group:\n    branches: [\'a\\*b\']')" 'axb'
  [ "$(jq -r .merge_group <<< "$output")" = "false" ]
}
