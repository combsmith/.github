#!/usr/bin/env bats
# Tests that check_rulesets in scripts/compliance-audit.sh honours FLEET_EXCLUDE
# (issue #1703).
#
# The repos in FLEET_EXCLUDE are hand-managed and left out of the fleet rulesets
# by design: apply-rulesets.sh --all skips them, and each org ruleset's `exclude`
# list names them (docs/initiatives/org-rulesets-adr.md §5.2). Auditing their
# rulesets against the fleet standard only produces findings nobody can act on
# (missing-pr-quality, missing-code-quality, legacy-ruleset-*, ruleset-bypass-*,
# code-scanning-rule-missing). The audit must skip them, reading the SAME list
# the applier uses (scripts/lib/fleet-exclude.sh), never a second copy.

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"

setup() {
  TEST_TMP="$(mktemp -d "$BATS_TEST_TMPDIR/ruleset-fleet-exclude.XXXXXX")"
  MOCK_BIN="$TEST_TMP/bin"
  mkdir -p "$MOCK_BIN"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$MOCK_BIN/sleep"
  chmod +x "$MOCK_BIN/sleep"
  # A repo with no rulesets at all and no branch rules: the worst case, which
  # raises every "missing" ruleset finding on a fleet repo. Every gh call is
  # logged so the test can prove an excluded repo is not even read.
  cat > "$MOCK_BIN/gh" <<MOCK
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$TEST_TMP/gh-calls.log"
echo '[]'
MOCK
  chmod +x "$MOCK_BIN/gh"
}

teardown() {
  rm -rf "$TEST_TMP"
}

# _run_check_rulesets <repo> — source the audit, run check_rulesets on <repo>,
# and print findings.json.
_run_check_rulesets() {
  PATH="$MOCK_BIN:$PATH" REPORT_DIR="$TEST_TMP" bash -c '
    set -uo pipefail
    echo "[]" > "$REPORT_DIR/findings.json"
    # shellcheck disable=SC1090
    source "'"$REPO_ROOT"'/scripts/compliance-audit.sh"
    check_rulesets "$1" "{\"default_branch\":\"main\"}" >/dev/null 2>&1
    cat "$REPORT_DIR/findings.json"
  ' _ "$1"
}

# _fleet_exclude — the applier's list, one per line (sourced, not copied).
_fleet_exclude() {
  bash -c "source '$REPO_ROOT/scripts/apply-rulesets.sh' && printf '%s\n' \"\${FLEET_EXCLUDE[@]}\""
}

@test "control: a fleet repo with no rulesets gets ruleset findings" {
  run _run_check_rulesets "demo-repo"
  [ "$status" -eq 0 ]
  ids=$(jq -r '.[].check' <<< "$output")
  grep -qx "missing-pr-quality" <<< "$ids"
  grep -qx "missing-code-quality" <<< "$ids"
  grep -qx "code-scanning-rule-missing" <<< "$ids"
}

@test "an excluded repo (software-factory-control-room) produces no ruleset findings" {
  run _run_check_rulesets "software-factory-control-room"
  [ "$status" -eq 0 ]
  [ "$(jq 'length' <<< "$output")" -eq 0 ]
  # Not even read: no ruleset or branch-rules call is made for it.
  [ ! -s "$TEST_TMP/gh-calls.log" ]
}

@test "every FLEET_EXCLUDE repo produces no ruleset findings" {
  local list repo
  list=$(_fleet_exclude)
  [ -n "$list" ]
  while IFS= read -r repo; do
    run _run_check_rulesets "$repo"
    [ "$status" -eq 0 ]
    [ "$(jq 'length' <<< "$output")" -eq 0 ] || {
      echo "unexpected findings for $repo: $output"
      return 1
    }
  done <<< "$list"
}

@test "the audit reads the applier's FLEET_EXCLUDE, not a second copy" {
  # One definition, in the shared library, sourced by both scripts.
  run grep -rlE '^[[:space:]]*(readonly[[:space:]]+|declare[^=]*[[:space:]])?FLEET_EXCLUDE=' "$REPO_ROOT/scripts"
  [ "$status" -eq 0 ]
  [ "$output" = "$REPO_ROOT/scripts/lib/fleet-exclude.sh" ]
  grep -q 'lib/fleet-exclude.sh' "$REPO_ROOT/scripts/compliance-audit.sh"
  grep -q 'lib/fleet-exclude.sh' "$REPO_ROOT/scripts/apply-rulesets.sh"
  # And the audit sees the same list the applier does.
  audit_list=$(REPORT_DIR="$TEST_TMP" bash -c "source '$REPO_ROOT/scripts/compliance-audit.sh' >/dev/null 2>&1; printf '%s\n' \"\${FLEET_EXCLUDE[@]}\"")
  [ "$audit_list" = "$(_fleet_exclude)" ]
}
