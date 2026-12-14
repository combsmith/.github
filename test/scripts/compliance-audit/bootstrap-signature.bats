#!/usr/bin/env bats
# Tests for check_bootstrap_signature in scripts/compliance-audit.sh (issue #1724).
#
# A repo created or moved outside repo-template + scripts/bootstrap-new-repo.sh
# shows up as a dozen unrelated per-check findings with one shared cause. The
# audit now names that cause: when a repo carries the full "never bootstrapped"
# signature — the settings bootstrap always applies (allow_auto_merge,
# delete_branch_on_merge) are unset AND the CODEOWNERS the template seeds is
# absent — it raises one `bootstrap/not-bootstrapped` error. Running the bootstrap
# needs an org-admin PAT, so the finding routes to dev-lead:hands-off.

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"

setup() {
  TEST_TMP="$(mktemp -d "$BATS_TEST_TMPDIR/bss.XXXXXX")"
  MOCK_BIN="$TEST_TMP/bin"
  mkdir -p "$MOCK_BIN"
  # The check is pure (reads findings.json only); any gh call is a bug.
  printf '#!/usr/bin/env bash\necho "unexpected gh call: $*" >&2\nexit 99\n' > "$MOCK_BIN/gh"
  chmod +x "$MOCK_BIN/gh"
}

teardown() { rm -rf "$TEST_TMP"; }

# _run <findings-json> [repo]: seed findings.json, run check_bootstrap_signature
# on <repo> (default demo-repo), print the resulting findings.json.
_run() {
  printf '%s\n' "$1" > "$TEST_TMP/seed.json"
  PATH="$MOCK_BIN:$PATH" REPORT_DIR="$TEST_TMP" TARGET="${2:-demo-repo}" bash -c '
    set -uo pipefail
    # shellcheck disable=SC1090
    source "'"$REPO_ROOT"'/scripts/compliance-audit.sh"
    cp "$REPORT_DIR/seed.json" "$FINDINGS_FILE"
    check_bootstrap_signature "$TARGET"
    cat "$FINDINGS_FILE"
  '
}

_f() { printf '{"repo":"%s","category":"%s","check":"%s","severity":"error","detail":"x","standard_ref":"x"}' "$1" "$2" "$3"; }

FULL_SIGNATURE() {
  printf '[%s,%s,%s,%s]' \
    "$(_f demo-repo settings allow_auto_merge)" \
    "$(_f demo-repo settings delete_branch_on_merge)" \
    "$(_f demo-repo settings missing-codeowners)" \
    "$(_f demo-repo ci-workflows missing-ci.yml)"
}

@test "full signature → exactly one bootstrap/not-bootstrapped error" {
  run _run "$(FULL_SIGNATURE)"
  [ "$status" -eq 0 ]
  count=$(jq '[.[] | select(.repo == "demo-repo" and .check == "not-bootstrapped")] | length' <<< "$output")
  [ "$count" -eq 1 ]
  jq -e '.[] | select(.check == "not-bootstrapped")
         | .category == "bootstrap" and .severity == "error"
           and (.standard_ref | test("AGENTS.md#creating-a-new-repository"))
           and (.detail | test("bootstrap-new-repo.sh"))' <<< "$output"
}

@test "existing findings are preserved alongside the new one" {
  run _run "$(FULL_SIGNATURE)"
  [ "$status" -eq 0 ]
  [ "$(jq length <<< "$output")" -eq 5 ]
}

@test "settings unset but CODEOWNERS present → no not-bootstrapped finding" {
  run _run "[$(_f demo-repo settings allow_auto_merge),$(_f demo-repo settings delete_branch_on_merge)]"
  [ "$status" -eq 0 ]
  [[ "$output" != *"not-bootstrapped"* ]]
}

@test "CODEOWNERS missing but bootstrap settings applied → no not-bootstrapped finding" {
  run _run "[$(_f demo-repo settings missing-codeowners),$(_f demo-repo settings allow_auto_merge)]"
  [ "$status" -eq 0 ]
  [[ "$output" != *"not-bootstrapped"* ]]
}

@test "another repo's signature does not leak onto this repo" {
  sig="[$(_f other settings allow_auto_merge),$(_f other settings delete_branch_on_merge),$(_f other settings missing-codeowners)]"
  run _run "$sig" demo-repo
  [ "$status" -eq 0 ]
  [[ "$output" != *"not-bootstrapped"* ]]
}

@test "clean repo → no not-bootstrapped finding" {
  run _run '[]'
  [ "$status" -eq 0 ]
  [ "$(jq length <<< "$output")" -eq 0 ]
}

@test "routing: bootstrap category → dev-lead:hands-off (needs an org-admin PAT)" {
  run bash -c 'REPORT_DIR=$(mktemp -d); trap '"'"'rm -rf -- "$REPORT_DIR"'"'"' EXIT; source "'"$REPO_ROOT"'/scripts/compliance-audit.sh"; category_actor_label bootstrap'
  [ "$status" -eq 0 ]
  [ "$output" = "dev-lead:hands-off" ]
}

@test "main runs check_bootstrap_signature after the per-repo checks" {
  # Must follow check_codeowners and check_repo_settings, whose findings it reads.
  body=$(sed -n '/^main() {/,/^}/p' "$REPO_ROOT/scripts/compliance-audit.sh")
  sig_line=$(grep -n 'check_bootstrap_signature "\$repo"' <<< "$body" | cut -d: -f1)
  co_line=$(grep -n 'check_codeowners "\$repo"' <<< "$body" | cut -d: -f1)
  st_line=$(grep -n 'check_repo_settings "\$repo"' <<< "$body" | cut -d: -f1)
  [ -n "$sig_line" ]
  [ "$sig_line" -gt "$co_line" ]
  [ "$sig_line" -gt "$st_line" ]
}

@test "unreadable CODEOWNERS → no finding, and not-bootstrapped is held inconclusive (never auto-closed)" {
  seed="[$(_f demo-repo settings allow_auto_merge),$(_f demo-repo settings delete_branch_on_merge),$(_f demo-repo settings codeowners-unreadable)]"
  printf '%s\n' "$seed" > "$TEST_TMP/seed.json"
  run env PATH="$MOCK_BIN:$PATH" REPORT_DIR="$TEST_TMP" bash -c '
    set -uo pipefail
    # shellcheck disable=SC1090
    source "'"$REPO_ROOT"'/scripts/compliance-audit.sh"
    : > "$INCONCLUSIVE_CHECKS_FILE"
    cp "$REPORT_DIR/seed.json" "$FINDINGS_FILE"
    check_bootstrap_signature demo-repo
    check_is_inconclusive demo-repo not-bootstrapped && echo HELD
    cat "$FINDINGS_FILE"
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"HELD"* ]]
  [[ "$output" != *'"not-bootstrapped"'* ]]
}
