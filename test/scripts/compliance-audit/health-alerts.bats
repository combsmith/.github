#!/usr/bin/env bats
# Unit tests for scripts/lib/health-alerts.sh — the open security-alert counts
# of the compliance workflow's `health-survey` job.
#
# A failed alert read must be UNKNOWN (null + *_read_error), never 0: until
# 2026-10-29 ORG_SCORECARD_TOKEN lacked code-scanning read and every repo was
# silently reported as clean. Only GitHub's "feature disabled" / "no analysis
# found" answers count as 0. health_alert_count is exercised against a stub `gh`.

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
LIB="$REPO_ROOT/scripts/lib/health-alerts.sh"

_ha() { bash -c "set -euo pipefail; source '$LIB'; $*"; }

setup() {
  STUB_DIR="$(mktemp -d)"
  # Stub gh: prints $GH_STDOUT to stdout and $GH_STDERR to stderr, logs its
  # arguments, and exits $GH_RC.
  cat > "$STUB_DIR/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
printf '%s' "${GH_STDOUT:-}"
printf '%s' "${GH_STDERR:-}" >&2
exit "${GH_RC:-0}"
EOF
  chmod +x "$STUB_DIR/gh"
  export GH_LOG="$STUB_DIR/gh.log"
}

teardown() {
  rm -rf "$STUB_DIR"
}

_count() {
  run --separate-stderr env PATH="$STUB_DIR:$PATH" bash -c "set -euo pipefail; source '$LIB'; health_alert_count $*"
}

# ── health_alert_error_kind ─────────────────────────────────────────────────
@test "error_kind: code-scanning 'no analysis found' → none (mirrors codeql-audit.sh)" {
  run _ha "health_alert_error_kind code-scanning 'gh: no analysis found (HTTP 404)'"
  [ "$output" = "none" ]
}

@test "error_kind: code-scanning 'No analysis found' is matched case-insensitively" {
  run _ha "health_alert_error_kind code-scanning 'gh: No analysis found (HTTP 404)'"
  [ "$output" = "none" ]
}

@test "error_kind: code-scanning without Advanced Security → none" {
  run _ha "health_alert_error_kind code-scanning 'gh: Advanced Security must be enabled for this repository to use code scanning. (HTTP 403)'"
  [ "$output" = "none" ]
}

@test "error_kind: Dependabot alerts disabled → none" {
  run _ha "health_alert_error_kind dependabot 'gh: Dependabot alerts are disabled for this repository. (HTTP 403)'"
  [ "$output" = "none" ]
}

@test "error_kind: secret scanning disabled → none" {
  run _ha "health_alert_error_kind secret-scanning 'gh: Secret scanning is disabled on this repository. (HTTP 404)'"
  [ "$output" = "none" ]
}

@test "error_kind: token without permission (403) → error" {
  run _ha "health_alert_error_kind code-scanning 'gh: Resource not accessible by personal access token (HTTP 403)'"
  [ "$output" = "error" ]
}

@test "error_kind: rate limit → error" {
  run _ha "health_alert_error_kind dependabot 'gh: API rate limit exceeded for user ID 1. (HTTP 403)'"
  [ "$output" = "error" ]
}

@test "error_kind: a disabled message is scoped to its own endpoint" {
  run _ha "health_alert_error_kind code-scanning 'gh: Dependabot alerts are disabled for this repository. (HTTP 403)'"
  [ "$output" = "error" ]
  run _ha "health_alert_error_kind dependabot 'gh: no analysis found (HTTP 404)'"
  [ "$output" = "error" ]
}

@test "error_kind: an unknown kind is always error" {
  run _ha "health_alert_error_kind other 'no analysis found'"
  [ "$output" = "error" ]
}

# ── health_alert_page_count ─────────────────────────────────────────────────
@test "page_count: sums every page of --paginate output (no 30-alert cap)" {
  run _ha "health_alert_page_count '[1,2,3][4,5][6]'"
  [ "$status" -eq 0 ]
  [ "$output" = "6" ]
}

@test "page_count: an empty array is 0" {
  run _ha "health_alert_page_count '[]'"
  [ "$output" = "0" ]
}

@test "page_count: empty output is 0" {
  run _ha "health_alert_page_count ''"
  [ "$output" = "0" ]
}

@test "page_count: an error object is not counted (returns 1)" {
  run _ha "health_alert_page_count '{\"message\":\"Bad credentials\"}'"
  [ "$status" -ne 0 ]
}

@test "page_count: truncated JSON returns 1" {
  run _ha "health_alert_page_count '[1,2'"
  [ "$status" -ne 0 ]
}

# ── health_alert_count (stub gh) ────────────────────────────────────────────
@test "count: success reads every page with per_page=100" {
  export GH_STDOUT='[{"n":1},{"n":2}][{"n":3}]'
  _count combsmith/repo dependabot
  [ "$status" -eq 0 ]
  [ "$output" = "3" ]
  grep -qF -- "api --paginate repos/combsmith/repo/dependabot/alerts?state=open&per_page=100" "$GH_LOG"
}

@test "count: permission failure → null with a workflow warning, exit 0" {
  export GH_RC=1 GH_STDOUT='{"message":"Resource not accessible by personal access token"}' \
    GH_STDERR='gh: Resource not accessible by personal access token (HTTP 403)'
  _count combsmith/repo code-scanning
  [ "$status" -eq 0 ]
  [ "$output" = "null" ]
  [[ "$stderr" == *"::warning::combsmith/repo: code-scanning alerts unreadable"* ]]
}

@test "count: no analysis found → 0, no warning" {
  export GH_RC=1 GH_STDOUT='{"message":"no analysis found"}' GH_STDERR='gh: no analysis found (HTTP 404)'
  _count combsmith/repo code-scanning
  [ "$status" -eq 0 ]
  [ "$output" = "0" ]
  [ -z "$stderr" ]
}

@test "count: secret scanning disabled → 0" {
  export GH_RC=1 GH_STDERR='gh: Secret scanning is disabled on this repository. (HTTP 404)'
  _count combsmith/repo secret-scanning
  [ "$output" = "0" ]
}

@test "count: a mid-pagination failure is unknown, not a partial count" {
  export GH_RC=1 GH_STDOUT='[1,2,3]' GH_STDERR='gh: API rate limit exceeded (HTTP 403)'
  _count combsmith/repo dependabot
  [ "$output" = "null" ]
}

@test "count: a successful but non-list response is unknown" {
  export GH_STDOUT='{"message":"weird"}'
  _count combsmith/repo dependabot
  [ "$output" = "null" ]
  [[ "$stderr" == *"not an alert list"* ]]
}

# ── health_security_json ────────────────────────────────────────────────────
@test "security_json: all known → counts, no read errors, empty unknown_counts" {
  run _ha "health_security_json 2 0 7"
  [ "$status" -eq 0 ]
  [ "$output" = '{"dependabot_open":2,"dependabot_read_error":false,"secret_scanning_open":0,"secret_scanning_read_error":false,"code_scanning_open":7,"code_scanning_read_error":false,"unknown_counts":[]}' ]
}

@test "security_json: an unknown count is null with its read_error flag set" {
  run _ha "health_security_json 2 0 null"
  [ "$(echo "$output" | jq -c '[.code_scanning_open, .code_scanning_read_error, .unknown_counts]')" = '[null,true,["code_scanning"]]' ]
}

@test "security_json: every count unknown lists all three" {
  run _ha "health_security_json null null null"
  [ "$(echo "$output" | jq -c '.unknown_counts')" = '["dependabot","secret_scanning","code_scanning"]' ]
}

# ── health_findings_score ───────────────────────────────────────────────────
@test "score: weights failures, Dependabot, 5×secrets, 3×code scanning, stale PRs" {
  sec=$(_ha "health_security_json 2 1 3")
  run _ha "health_findings_score 4 '$sec' 1 false"
  [ "$output" = "21" ]   # 4 + 2 + 5 + 9 + 1
}

@test "score: missing branch protection adds 5" {
  sec=$(_ha "health_security_json 0 0 0")
  run _ha "health_findings_score 0 '$sec' 0 true"
  [ "$output" = "5" ]
}

@test "score: unknown counts add nothing (lower bound, flagged elsewhere)" {
  sec=$(_ha "health_security_json null 1 null")
  run _ha "health_findings_score 0 '$sec' 0 false"
  [ "$output" = "5" ]
}

# ── health_dependabot_preflight (stub gh, #1616) ────────────────────────────
# One probe of one repository's Dependabot alerts before the survey loop. A
# permission 403 is reported against the repository probed, never the fleet.
_preflight() {
  run --separate-stderr env PATH="$STUB_DIR:$PATH" bash -c "set -euo pipefail; source '$LIB'; health_dependabot_preflight $*"
}

@test "preflight: a readable alert list → ok, one probe of the named repo, no message" {
  export GH_STDOUT='[{"number":1}]'
  _preflight combsmith/alpha
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
  [ -z "$stderr" ]
  [ "$(wc -l < "$GH_LOG")" -eq 1 ]
  grep -qF -- "api repos/combsmith/alpha/dependabot/alerts?state=open&per_page=1" "$GH_LOG"
}

@test "preflight: a permission 403 → forbidden, with an ::error:: that names the probed repo" {
  export GH_RC=1 GH_STDOUT='{"message":"Resource not accessible by integration","status":"403"}' \
    GH_STDERR='gh: Resource not accessible by integration (HTTP 403)'
  _preflight combsmith/alpha
  [ "$status" -eq 0 ]
  [ "$output" = "forbidden" ]
  [[ "$stderr" == "::error"*"combsmith/alpha"* ]]
  [[ "$stderr" == *"HTTP 403"* ]]
  [[ "$stderr" != *"every repo"* ]]
}

@test "preflight: a long 403 whose HTTP status is past 200 chars is still forbidden" {
  pad=$(printf 'x%.0s' $(seq 1 300))
  export GH_RC=1 GH_STDERR="gh: Forbidden: $pad (HTTP 403)"
  _preflight combsmith/alpha
  [ "$output" = "forbidden" ]
  [[ "$stderr" == "::error"*"combsmith/alpha"* ]]
}

@test "preflight: Dependabot alerts disabled (403) → none, not forbidden" {
  export GH_RC=1 GH_STDERR='gh: Dependabot alerts are disabled for this repository. (HTTP 403)'
  _preflight combsmith/alpha
  [ "$output" = "none" ]
  [ -z "$stderr" ]
}

@test "preflight: a rate-limit 403 is an error, not a permission gap" {
  export GH_RC=1 GH_STDERR='gh: API rate limit exceeded for user ID 1. (HTTP 403)'
  _preflight combsmith/alpha
  [ "$status" -eq 0 ]
  [ "$output" = "error" ]
  [[ "$stderr" == "::warning::"*"combsmith/alpha"* ]]
  [[ "$stderr" != *"::error"* ]]
}

@test "preflight: a 404 or 5xx is an error naming the repo" {
  export GH_RC=1 GH_STDERR='gh: Not Found (HTTP 404)'
  _preflight combsmith/alpha
  [ "$output" = "error" ]
  [[ "$stderr" == "::warning::"*"combsmith/alpha"* ]]
  export GH_STDERR='gh: Bad Gateway (HTTP 502)'
  _preflight combsmith/alpha
  [ "$output" = "error" ]
}

# ── health_dependabot_read_summary / health_preflight_failure_message ───────
# The fleet-wide figures come from the per-repository results collected, so a
# 403 on one repository cannot be reported as "every repo unknown".
_report() {
  # _report <full_name>=<dependabot count|null> ...
  local entries=() pair name count
  for pair in "$@"; do
    name="${pair%%=*}"; count="${pair#*=}"
    entries+=("$(jq -cn --arg n "$name" --argjson sec "$(_ha "health_security_json $count 0 0")" \
      '{full_name: $n, security: $sec}')")
  done
  printf '%s\n' "${entries[@]}" | jq -cs '{repos: .}'
}

@test "read_summary: counts readable and unreadable repos from the collected results" {
  report=$(_report combsmith/alpha=null combsmith/beta=4 combsmith/gamma=0)
  run _ha "health_dependabot_read_summary '$report'"
  [ "$status" -eq 0 ]
  [ "$output" = '{"scanned":3,"unreadable":1,"readable":2,"unreadable_repos":["combsmith/alpha"]}' ]
}

@test "read_summary: an empty report is 0 of 0" {
  run _ha "health_dependabot_read_summary '{\"repos\":[]}'"
  [ "$output" = '{"scanned":0,"unreadable":0,"readable":0,"unreadable_repos":[]}' ]
}

@test "failure message: a 403 on one repo while another read a number says 1 of 2, never every repo" {
  report=$(_report combsmith/alpha=null combsmith/beta=4)
  summary=$(_ha "health_dependabot_read_summary '$report'")
  run _ha "health_preflight_failure_message combsmith/alpha '$summary'"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [[ "$output" == *"combsmith/alpha"* ]]
  [[ "$output" == *"unreadable in 1 of 2 scanned repos"* ]]
  [[ "$output" == *"readable in 1"* ]]
  [[ "$output" != *"combsmith/beta"* ]]
  [[ "$output" != *"every"* ]]
  [[ "$output" != *"all "* ]]
}

@test "failure message: the figures follow the collected results, not the probe" {
  # The probe was refused but the later per-repo read of the same repo worked:
  # the message must not claim any repo is unreadable.
  report=$(_report combsmith/alpha=2 combsmith/beta=4)
  summary=$(_ha "health_dependabot_read_summary '$report'")
  run _ha "health_preflight_failure_message combsmith/alpha '$summary'"
  [[ "$output" == *"combsmith/alpha"* ]]
  [[ "$output" == *"unreadable in 0 of 2 scanned repos"* ]]
}

@test "failure message: lists every unreadable repo when all reads failed" {
  report=$(_report combsmith/alpha=null combsmith/beta=null)
  summary=$(_ha "health_dependabot_read_summary '$report'")
  run _ha "health_preflight_failure_message combsmith/alpha '$summary'"
  [[ "$output" == *"unreadable in 2 of 2 scanned repos (combsmith/alpha, combsmith/beta)"* ]]
}

# ── health_survey_status (#1719) ────────────────────────────────────────────
# The report itself says whether it is complete and why, so the analysis never
# infers completeness from the job result alone.

@test "survey status: every read succeeded and the probe was ok → complete, no errors" {
  report=$(_report combsmith/alpha=1 combsmith/beta=0)
  run _ha "health_survey_status '$report' ok combsmith/alpha ''"
  [ "$status" -eq 0 ]
  [ "$output" = '{"partial":false,"errors":[]}' ]
}

@test "survey status: Dependabot disabled or no repos to probe is not an error" {
  report=$(_report combsmith/alpha=0)
  run _ha "health_survey_status '$report' none combsmith/alpha ''"
  [ "$output" = '{"partial":false,"errors":[]}' ]
  run _ha "health_survey_status '{\"repos\":[]}' skipped '' ''"
  [ "$output" = '{"partial":false,"errors":[]}' ]
}

@test "survey status: a failed non-security read marks the report partial" {
  report='{"repos":[{"full_name":"combsmith/alpha","security":{"unknown_counts":[]},"read_errors":["open_prs","issues"]}]}'
  run _ha "health_survey_status '$report' ok combsmith/alpha ''"
  [ "$status" -eq 0 ]
  [ "$(jq -r .partial <<< "$output")" = "true" ]
  [ "$(jq -r '.errors[0].source' <<< "$output")" = "telemetry_reads" ]
  [ "$(jq -r '.errors[0].repos[0].failed | length' <<< "$output")" = "2" ]
}

@test "survey status: a preflight 403 is partial and records why the job fails" {
  report=$(_report combsmith/alpha=null combsmith/beta=null)
  run _ha "health_survey_status '$report' forbidden combsmith/alpha 'grant the token'"
  [ "$status" -eq 0 ]
  [ "$(jq -r .partial <<< "$output")" = "true" ]
  pre=$(jq -c '.errors[] | select(.source == "dependabot_preflight")' <<< "$output")
  [ "$(jq -r .repo <<< "$pre")" = "combsmith/alpha" ]
  [ "$(jq -r .result <<< "$pre")" = "forbidden" ]
  [ "$(jq -r .fails_job <<< "$pre")" = "true" ]
  [ "$(jq -r .step <<< "$pre")" = "Fail on Dependabot alerts preflight 403" ]
  [ "$(jq -r .message <<< "$pre")" = "grant the token" ]
  reads=$(jq -c '.errors[] | select(.source == "security_alert_reads")' <<< "$output")
  [ "$(jq -r .fails_job <<< "$reads")" = "false" ]
  [ "$(jq -c .repos <<< "$reads")" = '[{"repo":"combsmith/alpha","unknown":["dependabot"]},{"repo":"combsmith/beta","unknown":["dependabot"]}]' ]
}

@test "survey status: a preflight error (not 403) is partial but does not fail the job" {
  report=$(_report combsmith/alpha=2)
  run _ha "health_survey_status '$report' error combsmith/alpha ''"
  [ "$(jq -r .partial <<< "$output")" = "true" ]
  [ "$(jq -c '[.errors[] | {source, result, fails_job}]' <<< "$output")" = '[{"source":"dependabot_preflight","result":"error","fails_job":false}]' ]
  [ "$(jq -r '.errors[0].message | length > 0' <<< "$output")" = "true" ]
}

@test "survey status: unknown per-repo counts alone are partial, naming each repo and count" {
  report=$(jq -cn --argjson a "$(_ha 'health_security_json 1 0 null')" --argjson b "$(_ha 'health_security_json 1 0 0')" \
    '{repos: [{full_name: "combsmith/alpha", security: $a}, {full_name: "combsmith/beta", security: $b}]}')
  run _ha "health_survey_status '$report' ok combsmith/alpha ''"
  [ "$(jq -r .partial <<< "$output")" = "true" ]
  [ "$(jq -r '.errors | length' <<< "$output")" = "1" ]
  [ "$(jq -c '.errors[0].repos' <<< "$output")" = '[{"repo":"combsmith/alpha","unknown":["code_scanning"]}]' ]
  [ "$(jq -r '.errors[0].fails_job' <<< "$output")" = "false" ]
}

# ── Branch protection: classic + effective rules (#1720) ────────────────────
# The survey read classic protection only, so a branch protected by an org
# ruleset (e.g. .github main) was reported "not configured" and scored +5.
# Effective rules come from GET /repos/{repo}/rules/branches/{branch}.

RULES_ORG='[{"type":"deletion","ruleset_source_type":"Organization","ruleset_id":1},
{"type":"non_fast_forward","ruleset_source_type":"Organization","ruleset_id":1},
{"type":"pull_request","parameters":{"required_approving_review_count":1},"ruleset_id":1},
{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"CI"},{"context":"CodeQL / CodeQL"}]},"ruleset_id":1},
{"type":"code_scanning","ruleset_id":1}]'
CLASSIC='{"required_status_checks":{"contexts":["CI","lint"]},"enforce_admins":{"url":"u","enabled":true},"required_pull_request_reviews":{"required_approving_review_count":1}}'

_bp() { _ha "health_branch_protection_json '$1' '$2'"; }

@test "bp_json: a ruleset-only branch is configured, not 'not configured'" {
  run _bp "" "$RULES_ORG"
  [ "$status" -eq 0 ]
  [ "$(jq -c .configured <<< "$output")" = "true" ]
  [ "$(jq -c .sources <<< "$output")" = '["ruleset"]' ]
  [ "$(jq -c .required_status_checks <<< "$output")" = '["CI","CodeQL / CodeQL"]' ]
  [ "$(jq -c .required_reviews <<< "$output")" = "true" ]
  [ "$(jq -c .rule_types <<< "$output")" = '["code_scanning","deletion","non_fast_forward","pull_request","required_status_checks"]' ]
  [ "$(jq -c 'has("error")' <<< "$output")" = "false" ]
}

@test "bp_json: classic-only keeps its checks, admins flag and reviews" {
  run _bp "$CLASSIC" "[]"
  [ "$(jq -c .configured <<< "$output")" = "true" ]
  [ "$(jq -c .sources <<< "$output")" = '["classic"]' ]
  [ "$(jq -c .required_status_checks <<< "$output")" = '["CI","lint"]' ]
  [ "$(jq -c .enforce_admins <<< "$output")" = "true" ]
  [ "$(jq -c .required_reviews <<< "$output")" = "true" ]
  [ "$(jq -c .rule_types <<< "$output")" = '[]' ]
}

@test "bp_json: classic with enforce_admins false preserves false (not null)" {
  CLASSIC_NO_ADMIN='{"enforce_admins":{"enabled":false},"required_pull_request_reviews":{"required_approving_review_count":1}}'
  run _bp "$CLASSIC_NO_ADMIN" "[]"
  [ "$(jq -c .configured <<< "$output")" = "true" ]
  [ "$(jq -c .enforce_admins <<< "$output")" = "false" ]
}

@test "bp_json: classic + ruleset merges the required checks without duplicates" {
  run _bp "$CLASSIC" "$RULES_ORG"
  [ "$(jq -c .sources <<< "$output")" = '["classic","ruleset"]' ]
  [ "$(jq -c .required_status_checks <<< "$output")" = '["CI","CodeQL / CodeQL","lint"]' ]
}

@test "bp_json: neither classic nor rules → configured false with the 'not configured' error" {
  run _bp "" "[]"
  [ "$(jq -c .configured <<< "$output")" = "false" ]
  [ "$(jq -r .error <<< "$output")" = "not configured" ]
}

@test "bp_json: rules unreadable and no classic → unknown (null), never 'not configured'" {
  run _bp "" ""
  [ "$(jq -c .configured <<< "$output")" = "null" ]
  [ "$(jq -r .error <<< "$output")" = "unreadable" ]
}

@test "bp_json: rules unreadable but classic present → configured from classic" {
  run _bp "$CLASSIC" ""
  [ "$(jq -c .configured <<< "$output")" = "true" ]
  [ "$(jq -c .sources <<< "$output")" = '["classic"]' ]
  [ "$(jq -c .rules_unreadable <<< "$output")" = "true" ]
}

@test "bp_json: classic read error + no rules → unknown, never 'not configured'" {
  run _ha "health_branch_protection_json '' '[]' error"
  [ "$(jq -c .configured <<< "$output")" = "null" ]
  [ "$(jq -c .classic_unreadable <<< "$output")" = "true" ]
}

@test "bp_json: malformed classic body + empty rules → unknown, never 'not configured'" {
  run _ha "health_branch_protection_json '<html>oops' '[]'"
  [ "$(jq -c .configured <<< "$output")" = "null" ]
  [ "$(jq -c .classic_unreadable <<< "$output")" = "true" ]
}

@test "bp_json: classic read error + rules present → configured but classic_unreadable" {
  run _ha "health_branch_protection_json '' '$RULES_ORG' error"
  [ "$(jq -c .configured <<< "$output")" = "true" ]
  [ "$(jq -c .classic_unreadable <<< "$output")" = "true" ]
}

@test "bp read: a classic 403 is unreadable, not 'not configured'" {
  GH_RC=1 GH_STDOUT='[]' GH_STDERR='gh: Forbidden (HTTP 403)' run --separate-stderr env PATH="$STUB_DIR:$PATH" bash -c \
    "set -euo pipefail; source '$LIB'; health_branch_protection combsmith/alpha main"
  [ "$(jq -c .classic_unreadable <<< "$output")" = "true" ]
  [ "$(jq -c .configured <<< "$output")" != "false" ]
}

@test "bp_json: a non-array rules body is treated as unreadable" {
  run _bp "" '{"message":"Not Found"}'
  [ "$(jq -c .configured <<< "$output")" = "null" ]
}

@test "bp_missing: only a confirmed-absent protection scores as missing" {
  run _ha "health_branch_protection_missing '{\"configured\":false,\"error\":\"not configured\"}'"
  [ "$output" = "true" ]
  run _ha "health_branch_protection_missing '{\"configured\":null,\"error\":\"unreadable\"}'"
  [ "$output" = "false" ]
  run _ha "health_branch_protection_missing '{\"configured\":true}'"
  [ "$output" = "false" ]
}

@test "bp read: reads classic protection and effective rules of the named branch" {
  GH_STDOUT='[]' run --separate-stderr env PATH="$STUB_DIR:$PATH" bash -c \
    "set -euo pipefail; source '$LIB'; health_branch_protection combsmith/alpha trunk"
  [ "$status" -eq 0 ]
  grep -q 'repos/combsmith/alpha/branches/trunk/protection' "$GH_LOG"
  grep -q 'repos/combsmith/alpha/rules/branches/trunk' "$GH_LOG"
  [ "$(jq -c .configured <<< "$output")" = "false" ]
}

@test "bp read: a slash in the branch name is percent-encoded in both endpoint paths" {
  GH_STDOUT='[]' run --separate-stderr env PATH="$STUB_DIR:$PATH" bash -c \
    "set -euo pipefail; source '$LIB'; health_branch_protection combsmith/alpha release/v1"
  [ "$status" -eq 0 ]
  grep -q 'repos/combsmith/alpha/branches/release%2Fv1/protection' "$GH_LOG"
  grep -q 'repos/combsmith/alpha/rules/branches/release%2Fv1' "$GH_LOG"
}

@test "bp read: every read failing → unknown, exit 0" {
  GH_RC=1 GH_STDERR='gh: Server Error (HTTP 500)' run --separate-stderr env PATH="$STUB_DIR:$PATH" bash -c \
    "set -euo pipefail; source '$LIB'; health_branch_protection combsmith/alpha main"
  [ "$status" -eq 0 ]
  [ "$(jq -c .configured <<< "$output")" = "null" ]
}

# ── Repo discovery: empty repos are not surveyed (#1898) ────────────────────
# A repo with no commits has no default branch, so its code-scanning read answers
# 404 "no default branch found" and its counts are never readable.

REPO_LIST='[{"name":"alpha","isEmpty":false},{"name":"blank","isEmpty":true},{"name":"beta","isEmpty":false}]'

@test "survey repos: empty repos are left out, the order of the rest is kept" {
  run _ha "health_survey_repos '$REPO_LIST'"
  [ "$status" -eq 0 ]
  [ "$output" = $'alpha\nbeta' ]
}

@test "survey repos: the repos left out are named, as a JSON array" {
  run _ha "health_empty_repos '$REPO_LIST'"
  [ "$status" -eq 0 ]
  [ "$output" = '["blank"]' ]
  run _ha "health_empty_repos '[{\"name\":\"alpha\",\"isEmpty\":false}]'"
  [ "$output" = '[]' ]
}

@test "survey repos: a repo whose isEmpty is unknown is surveyed, not dropped" {
  run _ha "health_survey_repos '[{\"name\":\"alpha\"},{\"name\":\"beta\",\"isEmpty\":null}]'"
  [ "$output" = $'alpha\nbeta' ]
}

@test "survey repos: a list that is not JSON fails instead of surveying nothing" {
  run _ha "health_survey_repos 'oops'"
  [ "$status" -ne 0 ]
}

# ── health_preflight_issue (#1898) ──────────────────────────────────────────
# Stub gh for the issue calls: `issue list` prints $LIST_OUT and exits $LIST_RC;
# `issue create` / `issue comment` exit $WRITE_RC and save the body they got.
_issue() {
  cat > "$STUB_DIR/gh" <<'EOS'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
if [ "$1 $2" = "issue list" ]; then
  printf '%s' "${LIST_OUT:-[]}"
  exit "${LIST_RC:-0}"
fi
while [ $# -gt 0 ]; do
  [ "$1" = "--body" ] && printf '%s' "$2" > "$GH_LOG.body"
  shift
done
[ "${WRITE_RC:-0}" -eq 0 ] || { echo "gh: Forbidden (HTTP 403)" >&2; exit "$WRITE_RC"; }
echo "https://github.com/combsmith/.github/issues/7"
EOS
  run --separate-stderr env PATH="$STUB_DIR:$PATH" bash -c \
    "set -euo pipefail; source '$LIB'; health_preflight_issue combsmith/.github combsmith/alpha https://example.test/run/1 ${1:-false}"
}

@test "preflight issue: none open → one is created, naming the probed repo and the run" {
  export LIST_OUT='[{"number":3,"title":"fix: something else"}]'
  _issue
  [ "$status" -eq 0 ]
  [ "$(grep -c '^issue create ' "$GH_LOG")" -eq 1 ]
  run ! grep -q '^issue comment ' "$GH_LOG"
  grep -q -- '--repo combsmith/.github' "$GH_LOG"
  grep -q 'combsmith/alpha' "$GH_LOG.body"
  grep -q 'https://example.test/run/1' "$GH_LOG.body"
  grep -q 'Dependabot alerts: Read-only' "$GH_LOG.body"
  # One probe says nothing about the other repos (#1616).
  run ! grep -qiE 'every repo|any repo|(in|of|for) all repo' "$GH_LOG.body"
}

@test "preflight issue: the title it creates is one it finds again" {
  _issue
  local title
  title=$(_ha 'printf %s "$HEALTH_PREFLIGHT_ISSUE_TITLE"')
  grep -qF -- "--title $title" "$GH_LOG"
  : > "$GH_LOG"
  LIST_OUT=$(jq -cn --arg t "$title" '[{number: 7, title: $t}]')
  export LIST_OUT
  _issue
  grep -q '^issue comment 7 ' "$GH_LOG"
  run ! grep -q '^issue create ' "$GH_LOG"
}

@test "preflight issue: #1898, filed by the analysis, is refreshed; the oldest match wins" {
  export LIST_OUT='[{"number":1999,"title":"fix: health survey cannot read Dependabot alerts (again)"},{"number":1898,"title":"fix: health survey cannot read Dependabot alerts in any repo (ORG_SCORECARD_TOKEN 403)"}]'
  _issue
  [ "$status" -eq 0 ]
  [ "$(grep -c '^issue comment 1898 ' "$GH_LOG")" -eq 1 ]
  [ "$(grep -cE '^issue (create|comment) ' "$GH_LOG")" -eq 1 ]
}

@test "preflight issue: a dry run makes no gh call and says so" {
  _issue true
  [ "$status" -eq 0 ]
  [ ! -s "$GH_LOG" ]
  [[ "$stderr" == *"dry run"* ]]
}

@test "preflight issue: an unreadable issue list warns and never creates a duplicate" {
  export LIST_RC=1
  _issue
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"::warning::"* ]]
  run ! grep -qE '^issue (create|comment) ' "$GH_LOG"
}

@test "preflight issue: a failed create or comment is a warning, so the survey still runs" {
  export WRITE_RC=1
  _issue
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"::warning::"*"HTTP 403"* ]]
  export LIST_OUT='[{"number":1898,"title":"fix: health survey cannot read Dependabot alerts"}]'
  _issue
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"::warning::"*"HTTP 403"* ]]
}
