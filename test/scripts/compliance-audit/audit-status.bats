#!/usr/bin/env bats
# audit-status.json — how far an audit run got (#1828).
#
# A cancelled audit job still uploads its report. The status file is what tells
# a reader whether findings.json covers every repo or stops part-way.
bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"

setup() {
  TEST_TMP="$(mktemp -d "$BATS_TEST_TMPDIR/stub.XXXXXX")"
  STATUS_FILE="$TEST_TMP/audit-status.json"
}

# _main <overrides>: run main with the per-repo checks and gh stubbed.
_main() {
  run env GH_TOKEN=x REPORT_DIR="$TEST_TMP" COMPLIANCE_AUDIT_APPLY="${APPLY_ENV:-false}" bash -c '
    source "'"$REPO_ROOT"'/scripts/compliance-audit.sh"
    for fn in $(declare -F | cut -d" " -f3 | grep "^check_"); do eval "$fn() { :; }"; done
    pp_run_all_checks() { :; }
    detect_ecosystems() { ECOSYSTEMS=(); }
    gh_api() { echo "{\"name\":\"x\"}"; }
    gh() { case "$1 $2" in "repo list") echo demo ;; esac; return 0; }
    ensure_audit_label() { :; }; ensure_required_labels() { :; }
    close_resolved_issues() { :; }; create_umbrella_issue() { :; }; append_issue_pr_links() { :; }
    '"$1"'
    main
  '
}

@test "status: a scan that stops part-way leaves scan_complete false" {
  _main 'check_labels() { exit 9; }'
  [ "$status" -eq 9 ] || { echo "$output"; return 1; }
  [ "$(jq -c . "$STATUS_FILE")" = '{"scan_complete":false,"issue_management":"not_started"}' ]
}

@test "status: stopped during issue management, the scan is complete and issue management is not" {
  APPLY_ENV=true _main 'ensure_audit_label() { exit 9; }'
  [ "$status" -eq 9 ] || { echo "$output"; return 1; }
  [ "$(jq -c . "$STATUS_FILE")" = '{"scan_complete":true,"issue_management":"incomplete"}' ]
}

@test "status: a finished apply run is complete" {
  APPLY_ENV=true _main ':'
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(jq -c . "$STATUS_FILE")" = '{"scan_complete":true,"issue_management":"complete"}' ]
}

@test "status: a finished read-only run records issue management as skipped" {
  _main ':'
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(jq -c . "$STATUS_FILE")" = '{"scan_complete":true,"issue_management":"skipped"}' ]
}

@test "status: a repo with a skipped check is listed in inconclusive_repos and the summary" {
  _main 'check_labels() { mark_repo_inconclusive demo; }'
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(jq -c .inconclusive_repos "$STATUS_FILE")" = '["demo"]' ]
  grep -q 'Unknown coverage' "$TEST_TMP/summary.md"
}

@test "status: an inconclusive repo recorded by an earlier run in the same REPORT_DIR is cleared" {
  printf 'stale\n' > "$TEST_TMP/inconclusive-repos.txt"
  _main ':'
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(jq -c 'has("inconclusive_repos")' "$STATUS_FILE")" = false ]
  ! grep -q 'Unknown coverage' "$TEST_TMP/summary.md"
}

@test "summary: zero findings with an inconclusive repo is not reported as fully compliant" {
  _main 'check_labels() { mark_repo_inconclusive demo; }'
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q 'coverage is incomplete' "$TEST_TMP/summary.md"
  ! grep -q 'fully compliant' "$TEST_TMP/summary.md"
}

@test "summary: zero findings and no inconclusive repos is fully compliant" {
  _main ':'
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q 'fully compliant' "$TEST_TMP/summary.md"
}

@test "status: a failed issue write records issue management as incomplete" {
  APPLY_ENV=true _main 'ISSUE_WRITE_FAILURES=1'
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(jq -r .issue_management "$STATUS_FILE")" = "incomplete" ]
}
