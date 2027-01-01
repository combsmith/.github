#!/usr/bin/env bats
# Tests for check_merge_queue in scripts/compliance-audit.sh (merge-queue ADR §7,
# docs/initiatives/merge-queue-adr.md, #1836; severities ruled by sf-architect
# 2026-12-27 where §7 left them to the audit).
#
#   merge-queue-rule-missing        error    repo merge-queue.json targets, no live rule
#                                            (raised from warning on 2027-01-01, ring 1;
#                                            a repo it does not target gets nothing)
#   merge-queue-parameter-drift-*   error    a live merge_queue parameter differs
#   strict-off-without-merge-queue  error    strict off, no queue
#   strict-enabled-with-merge-queue warning  strict on where the queue is live
#   required-check-no-merge-group-* error where the queue is live, warning where
#                                   only targeted: a live or declared context
#                                   no merge_group workflow provides
#   unfiltered-push-trigger-*       warning  push fires on gh-readonly-queue/*
#
# The queue checks run only on a repo with a live queue or one merge-queue.json
# targets. With merge-queue.json absent (it is not on main before #1841), the
# rule-missing and drift checks skip; the strict checks still run.

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"

RSC_STRICT='{"type":"required_status_checks","ruleset_id":1,"parameters":{"strict_required_status_checks_policy":true,"required_status_checks":[{"context":"SonarCloud"}]}}'
RSC_LOOSE='{"type":"required_status_checks","ruleset_id":1,"parameters":{"strict_required_status_checks_policy":false,"required_status_checks":[{"context":"SonarCloud"}]}}'
MQ_PARAMS='{"merge_method":"SQUASH","grouping_strategy":"ALLGREEN","min_entries_to_merge":1,"min_entries_to_merge_wait_minutes":0,"max_entries_to_merge":5,"max_entries_to_build":5,"check_response_timeout_minutes":60}'
MQ_RULE="{\"type\":\"merge_queue\",\"ruleset_id\":9,\"parameters\":$MQ_PARAMS}"
SONAR_MG=$'on:\n  pull_request:\n  merge_group:\njobs:\n  sonarcloud:\n    name: SonarCloud\n    runs-on: ubuntu-latest'
SONAR_NO_MG=$'on:\n  pull_request:\njobs:\n  sonarcloud:\n    name: SonarCloud\n    runs-on: ubuntu-latest'

setup() {
  TEST_TMP="$(mktemp -d "$BATS_TEST_TMPDIR/mq.XXXXXX")"
  MOCK_BIN="$TEST_TMP/bin"
  mkdir -p "$MOCK_BIN" "$TEST_TMP/wf" "$TEST_TMP/src"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$MOCK_BIN/sleep"
  chmod +x "$MOCK_BIN/sleep"
  printf 'NONE' > "$TEST_TMP/declared"
  printf 'OK' > "$TEST_TMP/wflist"
  printf '%s' '{"total_count":0,"workflows":[]}' > "$TEST_TMP/wfstate"
}

teardown() { rm -rf "$TEST_TMP"; }

# codified [targets]: write merge-queue.json into the test source dir, with
# repository_name.include = [<targets>] (default demo-repo).
codified() {
  jq -n --arg t "${1:-demo-repo}" --argjson p "$MQ_PARAMS" '{name:"merge-queue",target:"branch",enforcement:"active",
    conditions:{repository_name:{include:[$t],exclude:[]},ref_name:{include:["~DEFAULT_BRANCH"],exclude:[]}},
    rules:[{type:"merge_queue",parameters:$p}]}' > "$TEST_TMP/src/merge-queue.json"
}

# workflow <file> <yaml>: serve a workflow file from the mock.
workflow() { printf '%s\n' "$2" > "$TEST_TMP/wf/$1"; }

# _run <rules_json|FAIL> [<rulesets_json>]: mock gh, run check_merge_queue
# ${MQ_REPO:-demo-repo} main [<rulesets_json>], print findings.
_run() {
  printf '%s' "$1" > "$TEST_TMP/rules"
  printf '%s' "${2:-}" > "$TEST_TMP/rulesets"
  cat > "$MOCK_BIN/gh" <<MOCK
#!/usr/bin/env bash
path="" jqexpr="" prev=""
for a in "\$@"; do
  if [ "\$prev" = "--jq" ]; then jqexpr="\$a"; prev=""; continue; fi
  case "\$a" in --jq) prev="--jq" ;; --*|-H|api|Accept:*) : ;; *) path="\$a" ;; esac
done
printf '%s\n' "\$path" >> "$TEST_TMP/gh-calls"
emit() { if [ -n "\$jqexpr" ]; then jq -r "\$jqexpr"; else cat; fi; }
case "\$path" in
  */rules/branches/main)
    [ "\$(cat "$TEST_TMP/rules")" = "FAIL" ] && { echo "gh: Server Error (HTTP 500)" >&2; exit 1; }
    cat "$TEST_TMP/rules" ;;
  */contents/.github/required-checks.json)
    d="\$(cat "$TEST_TMP/declared")"
    [ "\$d" = "NONE" ] && { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    [ "\$d" = "FAIL" ] && { echo "gh: Server Error (HTTP 500)" >&2; exit 1; }
    printf '%s' "\$d" ;;
  */actions/workflows*)
    [ "\$(cat "$TEST_TMP/wfstate")" = "FAIL" ] && { echo "gh: Server Error (HTTP 500)" >&2; exit 1; }
    cat "$TEST_TMP/wfstate" | emit ;;
  */contents/.github/workflows)
    [ "\$(cat "$TEST_TMP/wflist")" = "FAIL" ] && { echo "gh: Server Error (HTTP 500)" >&2; exit 1; }
    ls "$TEST_TMP/wf" | jq -Rn '[inputs | {name: .}]' | emit ;;
  */contents/.github/workflows/*)
    p="\${path%%\\?*}"; f="$TEST_TMP/wf/\${p##*/}"
    [ -f "\$f" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    [ "\$(cat "\$f")" = "FAIL" ] && { echo "gh: Server Error (HTTP 500)" >&2; exit 1; }
    cat "\$f" ;;
  *) echo "unexpected gh call: \$path" >&2; exit 1 ;;
esac
MOCK
  chmod +x "$MOCK_BIN/gh"
  PATH="$MOCK_BIN:$PATH" REPORT_DIR="$TEST_TMP" RULESETS_SRC_DIR="$TEST_TMP/src" MQ_REPO="${MQ_REPO:-demo-repo}" bash -c '
    set -uo pipefail
    echo "[]" > "$REPORT_DIR/findings.json"
    # shellcheck disable=SC1090
    source "'"$REPO_ROOT"'/scripts/compliance-audit.sh"
    # Decouple from the live list: only variant-repo carries the CodeQL-reusable variant.
    CODEQL_REUSABLE_RULESET_REPOS=("variant-repo")
    check_merge_queue "$MQ_REPO" "main" "$(cat "$REPORT_DIR/rulesets")"
    cat "$REPORT_DIR/findings.json"
  ' 2>"$TEST_TMP/stderr"
}

checks() { jq -r '[.[].check] | sort | join(" ")' <<< "$1"; }
sev() { jq -r --arg c "$2" '.[] | select(.check == $c) | .severity' <<< "$1"; }
detail() { jq -r --arg c "$2" '.[] | select(.check == $c) | .detail' <<< "$1"; }

# --- strict, independent of merge-queue.json ---------------------------------

@test "no merge-queue.json, strict on, no queue -> nothing (the pre-flip fleet)" {
  run _run "[$RSC_STRICT]"
  [ "$status" -eq 0 ]
  [ "$(jq length <<< "$output")" -eq 0 ]
}

@test "strict off with no queue -> strict-off-without-merge-queue error" {
  run _run "[$RSC_LOOSE]"
  [ "$status" -eq 0 ]
  [ "$(checks "$output")" = "strict-off-without-merge-queue" ]
  [ "$(sev "$output" strict-off-without-merge-queue)" = "error" ]
  [ "$(jq -r '.[0].category' <<< "$output")" = "rulesets" ]
  # Since the strict flip (2026-12-30) the org JSON has strict false, so re-applying
  # code-quality is no remedy: the detail names the queue widening and the ADR §8
  # rollback instead.
  local d; d="$(detail "$output" strict-off-without-merge-queue)"
  [[ "$d" == *"apply-rulesets.sh --repo combsmith/demo-repo merge-queue"* ]]
  [[ "$d" == *"§8"* ]]
  [[ "$d" != *"--org code-quality"* ]]
}

@test "strict on one rule and off on another -> strict is on (most restrictive wins)" {
  run _run "[$RSC_LOOSE,$RSC_STRICT]"
  [ "$(jq length <<< "$output")" -eq 0 ]
}

@test "no required_status_checks rule -> no strict finding (missing-code-quality owns it)" {
  run _run '[{"type":"deletion"}]'
  [ "$(jq length <<< "$output")" -eq 0 ]
}

@test "queue live and strict still on -> strict-enabled-with-merge-queue warning" {
  workflow sonarcloud.yml "$SONAR_MG"
  run _run "[$RSC_STRICT,$MQ_RULE]"
  [ "$status" -eq 0 ]
  [ "$(checks "$output")" = "strict-enabled-with-merge-queue" ]
  [ "$(sev "$output" strict-enabled-with-merge-queue)" = "warning" ]
  # The org apply leaves repo-required-checks (strict copied from code-quality)
  # untouched: the detail must name the per-repository applier (ADR §6.1 step 4).
  [[ "$(detail "$output" strict-enabled-with-merge-queue)" == *"repo-required-checks"* ]]
  # After the flip the org rulesets are already off: the detail points at the
  # repo-level applier, not at a future org apply.
  [[ "$(detail "$output" strict-enabled-with-merge-queue)" == *"apply-rulesets.sh --repo combsmith/demo-repo"* ]]
  [[ "$(detail "$output" strict-enabled-with-merge-queue)" != *"once the queue is live on every repo"* ]]
}

@test "queue live and strict off -> no strict finding" {
  workflow sonarcloud.yml "$SONAR_MG"
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [ "$(jq length <<< "$output")" -eq 0 ]
}

@test "unreadable branch rules -> fail-closed error, repo inconclusive" {
  run _run FAIL
  [ "$status" -eq 0 ]
  [ "$(checks "$output")" = "merge-queue-rules-unreadable" ]
  [ "$(sev "$output" merge-queue-rules-unreadable)" = "error" ]
  grep -qxF demo-repo "$TEST_TMP/inconclusive-repos.txt"
}

# --- merge-queue.json: rule missing, parameter drift ---------------------------

@test "targeted with no live rule -> merge-queue-rule-missing error naming the approved apply" {
  codified
  workflow sonarcloud.yml "$SONAR_MG"
  run _run "[$RSC_STRICT]"
  [ "$status" -eq 0 ]
  [ "$(checks "$output")" = "merge-queue-rule-missing" ]
  [ "$(sev "$output" merge-queue-rule-missing)" = "error" ]
  [[ "$(detail "$output" merge-queue-rule-missing)" == *"apply-rulesets.sh --repo combsmith/demo-repo merge-queue"*"approved"* ]]
  [[ "$(detail "$output" merge-queue-rule-missing)" != *"--org"* ]]
}

@test "not targeted and no queue -> nothing, and no workflow is read" {
  codified other-repo
  printf 'FAIL' > "$TEST_TMP/wflist"
  run _run "[$RSC_STRICT]"
  [ "$(jq length <<< "$output")" -eq 0 ]
}

@test "not targeted, strict off, no queue -> strict error only, no merge-queue-rule-missing" {
  codified other-repo
  run _run "[$RSC_LOOSE]"
  [ "$status" -eq 0 ]
  [ "$(checks "$output")" = "strict-off-without-merge-queue" ]
}

@test "the codified include list: each listed repo without a rule -> error; an unlisted repo -> no rule-missing" {
  cp "$REPO_ROOT/standards/rulesets/merge-queue.json" "$TEST_TMP/src/merge-queue.json"
  workflow sonarcloud.yml "$SONAR_MG"
  local r listed
  listed=$(jq -r '.conditions.repository_name.include[]' "$TEST_TMP/src/merge-queue.json")
  [ -n "$listed" ]
  while IFS= read -r r; do
    MQ_REPO="$r" run _run "[$RSC_LOOSE]"
    [ "$status" -eq 0 ]
    [ "$(sev "$output" merge-queue-rule-missing)" = "error" ]
  done <<< "$listed"
  MQ_REPO="not-in-include-repo" run _run "[$RSC_LOOSE]"
  [ "$status" -eq 0 ]
  [ "$(checks "$output")" = "strict-off-without-merge-queue" ]
}

@test "live parameters equal to merge-queue.json -> no drift" {
  codified
  workflow sonarcloud.yml "$SONAR_MG"
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [ "$(jq length <<< "$output")" -eq 0 ]
}

@test "a drifted live parameter -> merge-queue-parameter-drift-<param> error" {
  codified
  workflow sonarcloud.yml "$SONAR_MG"
  local drifted
  drifted=$(jq -c '.parameters.check_response_timeout_minutes = 30 | .parameters.merge_method = "MERGE"' <<< "$MQ_RULE")
  run _run "[$RSC_LOOSE,$drifted]"
  [ "$status" -eq 0 ]
  [ "$(checks "$output")" = "merge-queue-parameter-drift-check_response_timeout_minutes merge-queue-parameter-drift-merge_method" ]
  [ "$(sev "$output" merge-queue-parameter-drift-merge_method)" = "error" ]
  [[ "$(detail "$output" merge-queue-parameter-drift-check_response_timeout_minutes)" == *'expected `60`, actual `30`'* ]]
  # merge_queue is repo-level only on Team (T1): the remedy is the repo mode.
  [[ "$(detail "$output" merge-queue-parameter-drift-merge_method)" == *"apply-rulesets.sh --repo combsmith/demo-repo merge-queue"* ]]
  [[ "$(detail "$output" merge-queue-parameter-drift-merge_method)" != *"--org"* ]]
}

@test "drift is checked on a live queue even where merge-queue.json does not target the repo" {
  codified other-repo
  workflow sonarcloud.yml "$SONAR_MG"
  run _run "[$RSC_LOOSE,$(jq -c '.parameters.max_entries_to_build = 2' <<< "$MQ_RULE")]"
  [ "$(checks "$output")" = "merge-queue-parameter-drift-max_entries_to_build" ]
  # The applier refuses `--repo` for a repo outside include, so the remedy must not
  # offer it bare: widen include first, or fix or delete the ruleset by hand.
  local d; d="$(detail "$output" merge-queue-parameter-drift-max_entries_to_build)"
  [[ "$d" == *"does not name this repo"* ]]
  [[ "$d" == *"include"*"--repo combsmith/demo-repo merge-queue"* ]]
  [[ "$d" == *"by hand"* ]]
}

@test "merge-queue.json absent -> rule-missing and drift skip (queue live, drifted)" {
  workflow sonarcloud.yml "$SONAR_MG"
  run _run "[$RSC_LOOSE,$(jq -c '.parameters.max_entries_to_build = 2' <<< "$MQ_RULE")]"
  [ "$status" -eq 0 ]
  [ "$(jq length <<< "$output")" -eq 0 ]
}

@test "merge-queue.json without a merge_queue rule -> fail-closed source-invalid error" {
  printf '{"name":"merge-queue","rules":[]}' > "$TEST_TMP/src/merge-queue.json"
  run _run "[$RSC_STRICT]"
  [ "$(checks "$output")" = "merge-queue-source-invalid" ]
  [ "$(sev "$output" merge-queue-source-invalid)" = "error" ]
  grep -qxF demo-repo "$TEST_TMP/inconclusive-repos.txt"
}

@test "merge-queue.json unparseable -> fail-closed source-invalid error" {
  printf 'not json' > "$TEST_TMP/src/merge-queue.json"
  run _run "[$RSC_STRICT]"
  [ "$(checks "$output")" = "merge-queue-source-invalid" ]
}

# --- required-check-no-merge-group --------------------------------------------

@test "queue live, provider lacks merge_group -> error naming the workflow" {
  workflow sonarcloud.yml "$SONAR_NO_MG"
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [ "$status" -eq 0 ]
  [ "$(checks "$output")" = "required-check-no-merge-group-sonarcloud" ]
  [ "$(sev "$output" required-check-no-merge-group-sonarcloud)" = "error" ]
  [ "$(jq -r '.[0].category' <<< "$output")" = "ci-workflows" ]
  [[ "$(detail "$output" required-check-no-merge-group-sonarcloud)" == *'`sonarcloud.yml`'*"merge_group"* ]]
}

@test "queue live, no workflow provides the context -> same id, detail says no provider" {
  workflow other.yml $'on:\n  merge_group:\njobs:\n  x:\n    runs-on: y'
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [ "$(checks "$output")" = "required-check-no-merge-group-sonarcloud" ]
  [[ "$(detail "$output" required-check-no-merge-group-sonarcloud)" == *"no workflow"* ]]
}

@test "targeted but not live -> required-check-no-merge-group is a warning" {
  codified
  workflow sonarcloud.yml "$SONAR_NO_MG"
  run _run "[$RSC_STRICT]"
  [ "$(checks "$output")" = "merge-queue-rule-missing required-check-no-merge-group-sonarcloud" ]
  [ "$(sev "$output" merge-queue-rule-missing)" = "error" ]
  [ "$(sev "$output" required-check-no-merge-group-sonarcloud)" = "warning" ]
}

@test "a declared check (.github/required-checks.json) is checked too" {
  workflow sonarcloud.yml "$SONAR_MG"
  workflow mutation.yml $'on:\n  pull_request:\njobs:\n  mutation:\n    runs-on: x\n    strategy:\n      matrix:\n        s: [all]'
  printf '%s' '{"version":1,"required_status_checks":[{"context":"mutation (all)","integration_id":15368}]}' > "$TEST_TMP/declared"
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [ "$(checks "$output")" = "required-check-no-merge-group-mutation-all" ]
  [[ "$(detail "$output" required-check-no-merge-group-mutation-all)" == *"mutation.yml"* ]]
}

@test "an unreadable declaration -> live contexts still checked, the check held inconclusive" {
  workflow sonarcloud.yml "$SONAR_MG"
  printf 'FAIL' > "$TEST_TMP/declared"
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [ "$(jq length <<< "$output")" -eq 0 ]
  grep -qF $'demo-repo\trequired-check-no-merge-group*' "$TEST_TMP/inconclusive-checks.tsv"
}

@test "an unreadable workflow list -> fail-closed error, queue checks held inconclusive" {
  printf 'FAIL' > "$TEST_TMP/wflist"
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [ "$(checks "$output")" = "merge-queue-workflows-unreadable" ]
  [ "$(sev "$output" merge-queue-workflows-unreadable)" = "error" ]
  grep -qF $'demo-repo\trequired-check-no-merge-group*' "$TEST_TMP/inconclusive-checks.tsv"
  grep -qF $'demo-repo\tunfiltered-push-trigger*' "$TEST_TMP/inconclusive-checks.tsv"
}

@test "an unparseable workflow file -> fail-closed error naming it, check held inconclusive" {
  workflow sonarcloud.yml "$SONAR_MG"
  workflow broken.yml $'on: [\n  :'
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [ "$(checks "$output")" = "merge-queue-workflows-unreadable" ]
  [ "$(sev "$output" merge-queue-workflows-unreadable)" = "error" ]
  [[ "$(detail "$output" merge-queue-workflows-unreadable)" == *'`broken.yml`'* ]]
  grep -qF $'demo-repo\trequired-check-no-merge-group*' "$TEST_TMP/inconclusive-checks.tsv"
}

@test "an unreadable workflow file (API error) -> the same fail-closed error" {
  workflow sonarcloud.yml "$SONAR_MG"
  printf 'FAIL' > "$TEST_TMP/wf/gone.yml"   # listed, but its read fails (HTTP 500)
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [[ "$(checks "$output")" == *"merge-queue-workflows-unreadable"* ]]
}

@test "a multi-document workflow file -> the first document is read, the audit keeps going" {
  workflow sonarcloud.yml "$SONAR_MG"$'\n---\n'
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [ "$status" -eq 0 ]
  [ "$(jq length <<< "$output")" -eq 0 ]
}

# --- unfiltered-push-trigger ----------------------------------------------------

@test "queue live, a push trigger with no branch filter -> unfiltered-push-trigger warning" {
  workflow sonarcloud.yml "$SONAR_MG"
  workflow build.yml $'on:\n  push:\njobs:\n  b:\n    runs-on: x'
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [ "$(checks "$output")" = "unfiltered-push-trigger-build.yml" ]
  [ "$(sev "$output" unfiltered-push-trigger-build.yml)" = "warning" ]
  [[ "$(detail "$output" unfiltered-push-trigger-build.yml)" == *"gh-readonly-queue/"* ]]
}

@test "queue live, push filtered to main -> no warning" {
  workflow sonarcloud.yml $'on:\n  push:\n    branches: [main]\n  pull_request:\n  merge_group:\njobs:\n  s:\n    name: SonarCloud\n    runs-on: x'
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [ "$(jq length <<< "$output")" -eq 0 ]
}

@test "no queue and not targeted -> an unfiltered push is not reported" {
  workflow build.yml $'on:\n  push:\njobs:\n  b:\n    runs-on: x'
  run _run "[$RSC_STRICT]"
  [ "$(jq length <<< "$output")" -eq 0 ]
}

@test "an unparseable workflow file -> a context with no provider is not reported (it may be in that file)" {
  workflow broken.yml $'on: [\n  :'
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [ "$(checks "$output")" = "merge-queue-workflows-unreadable" ]
  grep -qF $'demo-repo\trequired-check-no-merge-group*' "$TEST_TMP/inconclusive-checks.tsv"
}

@test "an unparseable workflow file -> no merge_group finding at all (that file may provide it)" {
  workflow sonarcloud.yml "$SONAR_NO_MG"
  workflow broken.yml $'on: [\n  :'
  workflow build.yml $'on:\n  push:\njobs:\n  b:\n    runs-on: x'
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  # The push warning is per file and still definite; the provider verdict is not.
  [ "$(checks "$output")" = "merge-queue-workflows-unreadable unfiltered-push-trigger-build.yml" ]
}

@test "yq unusable (missing, or not mikefarah v4) -> one fail-closed error, nothing else" {
  workflow sonarcloud.yml "$SONAR_NO_MG"
  printf '#!/usr/bin/env bash\necho "yq 3.4.3"\n' > "$MOCK_BIN/yq"; chmod +x "$MOCK_BIN/yq"
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [ "$(checks "$output")" = "merge-queue-workflows-unreadable" ]
  [[ "$(detail "$output" merge-queue-workflows-unreadable)" == *"yq"* ]]
  grep -qF $'demo-repo\trequired-check-no-merge-group*' "$TEST_TMP/inconclusive-checks.tsv"
  grep -qF $'demo-repo\tunfiltered-push-trigger*' "$TEST_TMP/inconclusive-checks.tsv"
}

@test "a job named only by an expression -> reported, and the detail names that file" {
  workflow sonarcloud.yml "$SONAR_MG"
  workflow mutation.yml $'on:\n  pull_request:\n  merge_group:\njobs:\n  mutation:\n    name: ${{ github.event_name == \'x\' && \'a\' || \'mutation (all)\' }}\n    runs-on: x'
  printf '%s' '{"version":1,"required_status_checks":[{"context":"mutation (all)","integration_id":15368}]}' > "$TEST_TMP/declared"
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [ "$(checks "$output")" = "required-check-no-merge-group-mutation-all" ]
  [[ "$(detail "$output" required-check-no-merge-group-mutation-all)" == *'`mutation.yml`'*"expression"* ]]
}

@test "two live merge_queue rules drifting on one parameter -> one finding" {
  codified
  workflow sonarcloud.yml "$SONAR_MG"
  local d; d=$(jq -c '.parameters.max_entries_to_build = 2' <<< "$MQ_RULE")
  run _run "[$RSC_LOOSE,$d,$d]"
  [ "$(checks "$output")" = "merge-queue-parameter-drift-max_entries_to_build" ]
}

# --- review findings on #1842 (lane MQ3b) ------------------------------------

@test "a merge_group caller whose called workflow cannot be read -> fail-closed error naming it" {
  workflow sonarcloud.yml $'on:\n  pull_request:\n  merge_group:\njobs:\n  scan:\n    uses: ./.github/workflows/missing-reusable.yml'
  printf '%s' "[$RSC_LOOSE,$MQ_RULE]" | jq -c '.[0].parameters.required_status_checks = [{"context":"scan / anything"}]' > "$TEST_TMP/r.json"
  run _run "$(cat "$TEST_TMP/r.json")"
  [ "$(checks "$output")" = "merge-queue-workflows-unreadable" ]
  [[ "$(detail "$output" merge-queue-workflows-unreadable)" == *'missing-reusable.yml'*'sonarcloud.yml'* ]]
  grep -qF $'demo-repo\trequired-check-no-merge-group-scan-anything' "$TEST_TMP/inconclusive-checks.tsv"
}

@test "a resolved reusable caller with a matrix inner job provides '<caller> / <inner> (<values>)'" {
  workflow ci.yml $'on:\n  pull_request:\n  merge_group:\njobs:\n  ci:\n    uses: ./.github/workflows/tests-reusable.yml'
  workflow tests-reusable.yml $'on:\n  workflow_call:\njobs:\n  test:\n    runs-on: x\n    strategy:\n      matrix:\n        os: [ubuntu-latest]'
  printf '%s' "[$RSC_LOOSE,$MQ_RULE]" | jq -c '.[0].parameters.required_status_checks = [{"context":"ci / test (ubuntu-latest)"}]' > "$TEST_TMP/r.json"
  run _run "$(cat "$TEST_TMP/r.json")"
  [ "$(jq length <<< "$output")" -eq 0 ]
}

@test "a context pinned to a non-Actions app is reported even when a merge_group job has its name" {
  workflow sonarcloud.yml "$SONAR_MG"
  printf '%s' "[$RSC_LOOSE,$MQ_RULE]" | jq -c '.[0].parameters.required_status_checks = [{"context":"SonarCloud","integration_id":57789}]' > "$TEST_TMP/r.json"
  run _run "$(cat "$TEST_TMP/r.json")"
  [ "$(checks "$output")" = "required-check-no-merge-group-sonarcloud" ]
  [ "$(sev "$output" required-check-no-merge-group-sonarcloud)" = "error" ]
  [[ "$(detail "$output" required-check-no-merge-group-sonarcloud)" == *"57789"* ]]
}

@test "a declared context pinned to a non-Actions app is reported too; one pinned to Actions is matched" {
  workflow sonarcloud.yml "$SONAR_MG"
  workflow lint.yml $'on:\n  pull_request:\n  merge_group:\njobs:\n  lint:\n    runs-on: x\n  ext:\n    runs-on: x'
  printf '%s' '{"version":1,"required_status_checks":[{"context":"lint","integration_id":15368},{"context":"ext","integration_id":4242}]}' > "$TEST_TMP/declared"
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [ "$(checks "$output")" = "required-check-no-merge-group-ext" ]
  [[ "$(detail "$output" required-check-no-merge-group-ext)" == *"4242"* ]]
}

@test "an unreadable callee that provides no required context -> no failure" {
  workflow sonarcloud.yml "$SONAR_MG"
  workflow other.yml $'on:\n  pull_request:\n  merge_group:\njobs:\n  extra:\n    uses: ./.github/workflows/missing-reusable.yml'
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [ "$(jq length <<< "$output")" -eq 0 ]
}

@test "a nested reusable behind a required caller context -> fail closed, never a pass" {
  workflow ci.yml $'on:\n  pull_request:\n  merge_group:\njobs:\n  caller:\n    uses: ./.github/workflows/mid-reusable.yml'
  workflow mid-reusable.yml $'on:\n  workflow_call:\njobs:\n  inner:\n    uses: ./.github/workflows/leaf-reusable.yml'
  printf '%s' "[$RSC_LOOSE,$MQ_RULE]" | jq -c '.[0].parameters.required_status_checks = [{"context":"caller / inner / typo"}]' > "$TEST_TMP/r.json"
  run _run "$(cat "$TEST_TMP/r.json")"
  [ "$(checks "$output")" = "merge-queue-workflows-unreadable" ]
  [[ "$(detail "$output" merge-queue-workflows-unreadable)" == *'mid-reusable.yml'*'ci.yml'* ]]
}

@test "fleet shape: a caller of combsmith/.github/...@standards/v1-stable is resolved through the ref" {
  workflow agent-shield.yml $'on:\n  pull_request:\n  merge_group:\njobs:\n  agent-shield:\n    uses: combsmith/.github/.github/workflows/agent-shield-reusable.yml@standards/v1-stable'
  workflow agent-shield-reusable.yml $'on:\n  workflow_call:\njobs:\n  scan:\n    name: AgentShield\n    runs-on: x'
  printf '%s' "[$RSC_LOOSE,$MQ_RULE]" | jq -c '.[0].parameters.required_status_checks = [{"context":"agent-shield / AgentShield"},{"context":"agent-shield / Typo"}]' > "$TEST_TMP/r.json"
  run _run "$(cat "$TEST_TMP/r.json")"
  [ "$(checks "$output")" = "required-check-no-merge-group-agent-shield-typo" ]
  grep -qF 'agent-shield-reusable.yml?ref=standards%2Fv1-stable' "$TEST_TMP/gh-calls"
}

@test "a pinned-app context is reported even when a workflow file is unreadable" {
  workflow sonarcloud.yml "$SONAR_MG"
  printf 'FAIL' > "$TEST_TMP/wf/broken.yml"
  printf '%s' "[$RSC_LOOSE,$MQ_RULE]" | jq -c '.[0].parameters.required_status_checks += [{"context":"ext","integration_id":4242}]' > "$TEST_TMP/r.json"
  run _run "$(cat "$TEST_TMP/r.json")"
  [ "$(checks "$output")" = "merge-queue-workflows-unreadable required-check-no-merge-group-ext" ]
}

@test "a provider workflow disabled in Actions does not count; its push trigger is not reported" {
  workflow sonarcloud.yml $'on:\n  push:\n  pull_request:\n  merge_group:\njobs:\n  s:\n    name: SonarCloud\n    runs-on: x'
  printf '%s' '{"total_count":1,"workflows":[{"path":".github/workflows/sonarcloud.yml","state":"disabled_manually"}]}' > "$TEST_TMP/wfstate"
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [ "$(checks "$output")" = "required-check-no-merge-group-sonarcloud" ]
  [[ "$(detail "$output" required-check-no-merge-group-sonarcloud)" == *'`sonarcloud.yml`'*"disabled"* ]]
}

@test "an active provider is unaffected by the workflow-state read" {
  workflow sonarcloud.yml "$SONAR_MG"
  printf '%s' '{"total_count":1,"workflows":[{"path":".github/workflows/sonarcloud.yml","state":"active"}]}' > "$TEST_TMP/wfstate"
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [ "$(jq length <<< "$output")" -eq 0 ]
}

@test "unreadable workflow states -> fail-closed error, provider check held open" {
  workflow sonarcloud.yml "$SONAR_MG"
  printf 'FAIL' > "$TEST_TMP/wfstate"
  run _run "[$RSC_LOOSE,$MQ_RULE]"
  [ "$(checks "$output")" = "merge-queue-workflows-unreadable" ]
  grep -qF $'demo-repo\trequired-check-no-merge-group*' "$TEST_TMP/inconclusive-checks.tsv"
}

# --- Effective declarations (Codex PRRT_kwDORyesfc7JVSmq) ---------------------
# A repo-level code-quality: apply-rulesets.sh keeps the codified entry over a
# same-context declaration (rc_merge_payload), so its app pin does not apply.
CQ_SRC='{"name":"code-quality","rules":[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"SonarCloud","integration_id":15368}]}}]}'
RSC_LIVE_PINNED='{"type":"required_status_checks","ruleset_id":1,"parameters":{"strict_required_status_checks_policy":false,"required_status_checks":[{"context":"SonarCloud","integration_id":15368}]}}'

@test "repo-level code-quality: a declaration of a codified context does not override its app pin" {
  workflow sonarcloud.yml "$SONAR_MG"
  printf '%s' "$CQ_SRC" > "$TEST_TMP/src/code-quality.json"
  printf '%s' '{"version":1,"required_status_checks":[{"context":"SonarCloud","integration_id":4242}]}' > "$TEST_TMP/declared"
  run _run "[$RSC_LIVE_PINNED,$MQ_RULE]" '[{"id":1,"name":"code-quality","source_type":"Repository"}]'
  [ "$(jq length <<< "$output")" -eq 0 ]
}

@test "repo-level code-quality: an uncodified declared context keeps its app pin" {
  workflow sonarcloud.yml "$SONAR_MG"
  workflow lint.yml $'on:\n  pull_request:\n  merge_group:\njobs:\n  ext:\n    runs-on: x'
  printf '%s' "$CQ_SRC" > "$TEST_TMP/src/code-quality.json"
  printf '%s' '{"version":1,"required_status_checks":[{"context":"SonarCloud","integration_id":4242},{"context":"ext","integration_id":4242}]}' > "$TEST_TMP/declared"
  run _run "[$RSC_LIVE_PINNED,$MQ_RULE]" '[{"id":1,"name":"code-quality","source_type":"Repository"}]'
  [ "$(checks "$output")" = "required-check-no-merge-group-ext" ]
}

@test "org code-quality: the add-on keeps a declaration pinned to another app, so its pin is reported" {
  workflow sonarcloud.yml "$SONAR_MG"
  printf '%s' "$CQ_SRC" > "$TEST_TMP/src/code-quality.json"
  printf '%s' '{"version":1,"required_status_checks":[{"context":"SonarCloud","integration_id":4242}]}' > "$TEST_TMP/declared"
  run _run "[$RSC_LIVE_PINNED,$MQ_RULE]" '[{"id":7,"name":"code-quality","source_type":"Organization"}]'
  [ "$(checks "$output")" = "required-check-no-merge-group-sonarcloud" ]
}

@test "repo-level code-quality with an unusable codified source -> declarations kept, check held inconclusive" {
  workflow sonarcloud.yml "$SONAR_MG"
  printf 'not json' > "$TEST_TMP/src/code-quality.json"
  printf '%s' '{"version":1,"required_status_checks":[{"context":"SonarCloud","integration_id":4242}]}' > "$TEST_TMP/declared"
  run _run "[$RSC_LIVE_PINNED,$MQ_RULE]" '[{"id":1,"name":"code-quality","source_type":"Repository"}]'
  [ "$(checks "$output")" = "required-check-no-merge-group-sonarcloud" ]
  grep -qF $'demo-repo\trequired-check-no-merge-group*' "$TEST_TMP/inconclusive-checks.tsv"
}

@test "a dropped declaration never hides the live pin it shadows" {
  workflow sonarcloud.yml "$SONAR_MG"
  printf '%s' "$CQ_SRC" > "$TEST_TMP/src/code-quality.json"
  printf '%s' '{"version":1,"required_status_checks":[{"context":"SonarCloud","integration_id":4242}]}' > "$TEST_TMP/declared"
  live='{"type":"required_status_checks","ruleset_id":1,"parameters":{"strict_required_status_checks_policy":false,"required_status_checks":[{"context":"SonarCloud","integration_id":4242}]}}'
  run _run "[$live,$MQ_RULE]" '[{"id":1,"name":"code-quality","source_type":"Repository"}]'
  [ "$(checks "$output")" = "required-check-no-merge-group-sonarcloud" ]
  [[ "$(detail "$output" required-check-no-merge-group-sonarcloud)" == *"4242"* ]]
}

@test "cutover (org and repo code-quality both apply): every declaration is kept" {
  workflow sonarcloud.yml "$SONAR_MG"
  printf '%s' "$CQ_SRC" > "$TEST_TMP/src/code-quality.json"
  printf '%s' '{"version":1,"required_status_checks":[{"context":"SonarCloud","integration_id":4242}]}' > "$TEST_TMP/declared"
  run _run "[$RSC_LIVE_PINNED,$MQ_RULE]" '[{"id":1,"name":"code-quality","source_type":"Repository"},{"id":7,"name":"code-quality","source_type":"Organization"}]'
  [ "$(checks "$output")" = "required-check-no-merge-group-sonarcloud" ]
}

# variant-repo is the only repo in CODEQL_REUSABLE_RULESET_REPOS (set in _run): its code-quality is the variant.
CQV_SRC='{"name":"code-quality-codeql-reusable","rules":[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"SonarCloud","integration_id":15368},{"context":"CodeQL / CodeQL","integration_id":15368}]}}]}'

@test "variant repo, org-owned variant: a declaration with another app is kept, so its pin is reported" {
  workflow sonarcloud.yml "$SONAR_MG"
  printf '%s' "$CQ_SRC" > "$TEST_TMP/src/code-quality.json"
  printf '%s' "$CQV_SRC" > "$TEST_TMP/src/code-quality-codeql-reusable.json"
  printf '%s' '{"version":1,"required_status_checks":[{"context":"SonarCloud","integration_id":4242}]}' > "$TEST_TMP/declared"
  MQ_REPO=variant-repo run _run "[$RSC_LIVE_PINNED,$MQ_RULE]" '[{"id":7,"name":"code-quality-codeql-reusable","source_type":"Organization"}]'
  [ "$(checks "$output")" = "required-check-no-merge-group-sonarcloud" ]
}

@test "variant repo, repo-level variant: the drop uses the variant's codified contexts" {
  workflow sonarcloud.yml "$SONAR_MG"
  workflow codeql.yml $'on:\n  pull_request:\n  merge_group:\njobs:\n  analyze:\n    name: CodeQL\n    runs-on: x'
  # code-quality.json codifies CodeQL; the variant does not, so a declared CodeQL goes live.
  printf '%s' '{"name":"code-quality","rules":[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"SonarCloud","integration_id":15368},{"context":"CodeQL","integration_id":15368}]}}]}' > "$TEST_TMP/src/code-quality.json"
  printf '%s' "$CQV_SRC" > "$TEST_TMP/src/code-quality-codeql-reusable.json"
  printf '%s' '{"version":1,"required_status_checks":[{"context":"SonarCloud","integration_id":4242},{"context":"CodeQL","integration_id":4242}]}' > "$TEST_TMP/declared"
  MQ_REPO=variant-repo run _run "[$RSC_LIVE_PINNED,$MQ_RULE]" '[{"id":1,"name":"code-quality-codeql-reusable","source_type":"Repository"}]'
  [ "$(checks "$output")" = "required-check-no-merge-group-codeql" ]
}

# --- CodeRabbit review of 5052df3 --------------------------------------------

@test "ownership follows the repo's own ruleset name: an org variant does not own a non-variant repo's code-quality" {
  workflow sonarcloud.yml "$SONAR_MG"
  printf '%s' "$CQ_SRC" > "$TEST_TMP/src/code-quality.json"
  printf '%s' '{"version":1,"required_status_checks":[{"context":"SonarCloud","integration_id":4242}]}' > "$TEST_TMP/declared"
  run _run "[$RSC_LIVE_PINNED,$MQ_RULE]" '[{"id":1,"name":"code-quality","source_type":"Repository"},{"id":7,"name":"code-quality-codeql-reusable","source_type":"Organization"}]'
  [ "$(jq length <<< "$output")" -eq 0 ]
}

@test "merge-queue.json with empty or incomplete merge_queue parameters -> fail-closed source-invalid error" {
  local params
  for params in '[]' '{}' '{"merge_method":"SQUASH"}'; do
    jq -n --argjson p "$params" '{name:"merge-queue",conditions:{repository_name:{include:["demo-repo"],exclude:[]}},rules:[{type:"merge_queue",parameters:$p}]}' > "$TEST_TMP/src/merge-queue.json"
    rm -f "$TEST_TMP/inconclusive-repos.txt"
    run _run "[$RSC_LOOSE,$MQ_RULE]"
    [[ " $(checks "$output") " == *" merge-queue-source-invalid "* ]]
    grep -qxF demo-repo "$TEST_TMP/inconclusive-repos.txt"
  done
}

@test "an unresolved callee holds only its own contexts; an unrelated context is still reported" {
  workflow scan.yml $'on:\n  pull_request:\n  merge_group:\njobs:\n  scan:\n    uses: ./.github/workflows/missing-reusable.yml'
  printf '%s' "[$RSC_LOOSE,$MQ_RULE]" | jq -c '.[0].parameters.required_status_checks = [{"context":"scan / Result"},{"context":"SonarCloud"}]' > "$TEST_TMP/r.json"
  run _run "$(cat "$TEST_TMP/r.json")"
  [ "$(checks "$output")" = "merge-queue-workflows-unreadable required-check-no-merge-group-sonarcloud" ]
  [[ "$(detail "$output" merge-queue-workflows-unreadable)" == *'missing-reusable.yml'* ]]
  grep -qF $'demo-repo\trequired-check-no-merge-group-scan-result' "$TEST_TMP/inconclusive-checks.tsv"
  ! grep -qF $'demo-repo\trequired-check-no-merge-group*' "$TEST_TMP/inconclusive-checks.tsv"
}

@test "a reusable ref is URL-encoded in the contents query" {
  workflow agent-shield.yml $'on:\n  pull_request:\n  merge_group:\njobs:\n  agent-shield:\n    uses: combsmith/.github/.github/workflows/agent-shield-reusable.yml@v1&x=y#z'
  workflow agent-shield-reusable.yml $'on:\n  workflow_call:\njobs:\n  scan:\n    name: AgentShield\n    runs-on: x'
  printf '%s' "[$RSC_LOOSE,$MQ_RULE]" | jq -c '.[0].parameters.required_status_checks = [{"context":"agent-shield / AgentShield"}]' > "$TEST_TMP/r.json"
  run _run "$(cat "$TEST_TMP/r.json")"
  grep -qF 'agent-shield-reusable.yml?ref=v1%26x%3Dy%23z' "$TEST_TMP/gh-calls"
}
