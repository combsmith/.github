#!/usr/bin/env bats
# Tests for the advanced-CodeQL exception in check_codeql_default_setup
# (scripts/compliance-audit.sh) and its list in scripts/lib/codeql-advanced.sh.
#
# The org standard is CodeQL default setup with no codeql.yml. A repo with a
# merge queue cannot follow it: default setup never reports on `merge_group`, so
# the required `CodeQL` check would stall the queue. Such repos are listed in
# CODEQL_ADVANCED_EXCEPTIONS. Before this list was honoured the audit filed
# `stray-codeql-workflow` and `codeql-default-setup-not-configured` against them,
# and acting on either finding breaks the repo's merge queue.
bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"

setup() {
  TEST_TMP="$(mktemp -d "$BATS_TEST_TMPDIR/stub.XXXXXX")"
  MOCK_BIN="$TEST_TMP/bin"
  mkdir -p "$MOCK_BIN"
  # No-op sleep so gh_api's retry path runs instantly.
  printf '#!/usr/bin/env bash\nexit 0\n' > "$MOCK_BIN/sleep"
  chmod +x "$MOCK_BIN/sleep"
}

teardown() { rm -rf "$TEST_TMP"; }

# _run_check <repo> <gh-mock-body>: install a mock gh, source the audit, run
# check_codeql_default_setup on <repo>, and print findings.json.
_run_check() {
  printf '#!/usr/bin/env bash\nargs="$*"\n%s\n' "$2" > "$MOCK_BIN/gh"
  chmod +x "$MOCK_BIN/gh"
  PATH="$MOCK_BIN:$PATH" REPORT_DIR="$TEST_TMP" REPO="$1" OPT_DOWN="${OPT_DOWN:-}" bash -c '
    set -uo pipefail
    echo "[]" > "$REPORT_DIR/findings.json"
    # shellcheck disable=SC1090
    source "'"$REPO_ROOT"'/scripts/compliance-audit.sh"
    # OPT_DOWN="<repo>…" stands in for a documented opt-down (#1690).
    [[ -n "$OPT_DOWN" ]] && read -ra CODEQL_DEFAULT_SETUP_REPOS <<< "$OPT_DOWN"
    check_codeql_default_setup "$REPO"
    cat "$REPORT_DIR/findings.json"
    if repo_has_inconclusive_checks "$REPO"; then echo "INCONCLUSIVE=yes"; else echo "INCONCLUSIVE=no"; fi
    if check_is_inconclusive "$REPO" codeql-default-setup-enabled; then echo "SETUP_CHECK_INCONCLUSIVE=yes"; else echo "SETUP_CHECK_INCONCLUSIVE=no"; fi
    if check_is_inconclusive "$REPO" codeql-advanced-config-disallows-advanced; then echo "CONFIG_CHECK_INCONCLUSIVE=yes"; else echo "CONFIG_CHECK_INCONCLUSIVE=no"; fi
  '
}

# gh mock bodies. $args is the full argument string.
ADVANCED_STATE='case "$args" in
  *code-scanning/default-setup*) echo "{\"state\":\"not-configured\"}"; exit 0 ;;
  *code-security-configuration*) echo "{\"status\":\"enforced\",\"configuration\":{\"id\":280881,\"name\":\"Org Custom Config\",\"code_scanning_options\":{\"allow_advanced\":true}}}"; exit 0 ;;
  *workflows/codeql.yml*) echo "codeql.yml"; exit 0 ;;
esac
exit 0'

# _with_config <code-security-configuration mock line>: ADVANCED_STATE with the
# repo's attached configuration replaced.
_with_config() {
  printf 'case "$args" in\n  *code-scanning/default-setup*) echo "{\\"state\\":\\"not-configured\\"}"; exit 0 ;;\n  *code-security-configuration*) %s ;;\n  *workflows/codeql.yml*) echo "codeql.yml"; exit 0 ;;\nesac\nexit 0' "$1"
}

NOTHING_CONFIGURED='case "$args" in
  *code-scanning/default-setup*) echo "{\"state\":\"not-configured\"}"; exit 0 ;;
  *workflows/codeql.yml*) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
esac
exit 0'

UNREADABLE_WORKFLOW='case "$args" in
  *code-scanning/default-setup*) echo "{\"state\":\"not-configured\"}"; exit 0 ;;
  *workflows/codeql.yml*) echo "gh: Resource not accessible by integration (HTTP 403)" >&2; exit 1 ;;
esac
exit 0'

DEFAULT_SETUP_STILL_ON='case "$args" in
  *code-scanning/default-setup*) echo "{\"state\":\"configured\"}"; exit 0 ;;
  *workflows/codeql.yml*) echo "codeql.yml"; exit 0 ;;
esac
exit 0'

DEFAULT_SETUP_FORBIDDEN='case "$args" in
  *code-scanning/default-setup*) echo "{\"message\":\"Resource not accessible by personal access token\",\"status\":\"403\"}"; exit 1 ;;
  *workflows/codeql.yml*) echo "codeql.yml"; exit 0 ;;
esac
exit 0'

DEFAULT_SETUP_UNREACHABLE='case "$args" in
  *code-scanning/default-setup*) echo "error connecting to api.github.com" >&2; exit 1 ;;
  *workflows/codeql.yml*) echo "codeql.yml"; exit 0 ;;
esac
exit 0'

@test "listed repo with codeql.yml and default setup off → no finding" {
  run _run_check ".github" "$ADVANCED_STATE"
  [ "$status" -eq 0 ]
  [[ "$output" != *"stray-codeql-workflow"* ]]
  [[ "$output" != *"codeql-default-setup-not-configured"* ]]
  [[ "$output" != *"codeql-advanced-workflow-missing"* ]]
}

@test "the same state on an opted-down repo still files both default-setup findings" {
  OPT_DOWN="demo-repo" run _run_check "demo-repo" "$ADVANCED_STATE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"stray-codeql-workflow"* ]]
  [[ "$output" == *"codeql-default-setup-not-configured"* ]]
}

# ── the stub is the standard: an unlisted repo is pending cutover (#1690) ─────
# A repo neither cut over (CODEQL_ADVANCED_EXCEPTIONS) nor opted down
# (CODEQL_DEFAULT_SETUP_REPOS) is off the standard until its ring is cut over.
# A missing stub and default setup still on are each a finding with a
# remediation, and a codeql.yml it already ships is not drift.

PENDING_ON_DEFAULT_SETUP='case "$args" in
  *code-scanning/default-setup*) echo "{\"state\":\"configured\"}"; exit 0 ;;
  *workflows/codeql.yml*) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
esac
exit 0'

PENDING_WITH_STUB='case "$args" in
  *code-scanning/default-setup*) echo "{\"state\":\"not-configured\"}"; exit 0 ;;
  *workflows/codeql.yml*) echo "codeql.yml"; exit 0 ;;
esac
exit 0'

@test "unlisted repo still on default setup → codeql-stub-missing and codeql-default-setup-enabled, with remediations" {
  run _run_check "demo-repo" "$PENDING_ON_DEFAULT_SETUP"
  [ "$status" -eq 0 ]
  [[ "$output" == *"codeql-stub-missing"* ]]
  [[ "$output" == *"codeql-default-setup-enabled"* ]]
  [[ "$output" == *"standards/workflows/codeql.yml"* ]]
  [[ "$output" == *"state=not-configured"* ]]
  [[ "$output" == *"CODEQL_DEFAULT_SETUP_REPOS"* ]]
  [[ "$output" != *"stray-codeql-workflow"* ]]
  [[ "$output" != *"codeql-default-setup-not-configured"* ]]
  # Still scanned by default setup: a rollout gap, not an outage.
  [ "$(jq -r '.[] | select(.check == "codeql-stub-missing") | .severity' <<< "$(sed '/^[A-Z_]*=/d' <<< "$output")")" = "warning" ]
}

@test "unlisted repo with neither the stub nor default setup → codeql-stub-missing error" {
  run _run_check "demo-repo" "$NOTHING_CONFIGURED"
  [ "$status" -eq 0 ]
  [[ "$output" == *"codeql-stub-missing"* ]]
  [[ "$output" != *"codeql-default-setup-enabled"* ]]
  [[ "$output" != *"codeql-default-setup-not-configured"* ]]
  [ "$(jq -r '.[] | select(.check == "codeql-stub-missing") | .severity' <<< "$(sed '/^[A-Z_]*=/d' <<< "$output")")" = "error" ]
}

@test "unlisted repo that already ships codeql.yml → not drift; told to list it" {
  run _run_check "demo-repo" "$PENDING_WITH_STUB"
  [ "$status" -eq 0 ]
  [[ "$output" != *"stray-codeql-workflow"* ]]
  [[ "$output" != *"codeql-stub-missing"* ]]
  [[ "$output" != *"codeql-default-setup-not-configured"* ]]
  [[ "$output" == *"codeql-stub-unlisted"* ]]
  [[ "$output" == *"CODEQL_ADVANCED_EXCEPTIONS"* ]]
  [[ "$output" == *"INCONCLUSIVE=no"* ]]
}

@test "unlisted repo whose codeql.yml cannot be read (403) → no stub finding, repo inconclusive" {
  run _run_check "demo-repo" "$UNREADABLE_WORKFLOW"
  [ "$status" -eq 0 ]
  [[ "$output" != *"codeql-stub-missing"* ]]
  [[ "$output" != *"codeql-stub-unlisted"* ]]
  [[ "$output" == *"INCONCLUSIVE=yes"* ]]
}

@test "unlisted repo, default-setup state forbidden (403) → only the stub is judged" {
  run _run_check "demo-repo" "$DEFAULT_SETUP_FORBIDDEN"
  [ "$status" -eq 0 ]
  [[ "$output" != *"codeql-default-setup-enabled"* ]]
  [[ "$output" == *"codeql-stub-unlisted"* ]]
}

@test "unlisted repo, default-setup state forbidden (403) → the setup check is held inconclusive, the repo is not" {
  run _run_check "demo-repo" "$DEFAULT_SETUP_FORBIDDEN"
  [ "$status" -eq 0 ]
  [[ "$output" == *"SETUP_CHECK_INCONCLUSIVE=yes"* ]]
  [[ "$output" == *"INCONCLUSIVE=no"* ]]
}

@test "opted-down repo on default setup with no codeql.yml → no finding" {
  OPT_DOWN="demo-repo" run _run_check "demo-repo" "$PENDING_ON_DEFAULT_SETUP"
  [ "$status" -eq 0 ]
  [[ "$output" != *"codeql-stub-missing"* ]]
  [[ "$output" != *"codeql-default-setup-enabled"* ]]
  [[ "$output" != *"codeql-default-setup-not-configured"* ]]
  [[ "$output" != *"stray-codeql-workflow"* ]]
}

@test "the opt-down list and the cutover list do not overlap, and every opt-down has a written reason" {
  run bash -c '
    source "'"$REPO_ROOT"'/scripts/lib/codeql-advanced.sh"
    declare -p CODEQL_DEFAULT_SETUP_REPOS > /dev/null || { echo "no opt-down list"; exit 1; }
    for r in "${CODEQL_DEFAULT_SETUP_REPOS[@]}"; do
      codeql_advanced_exception "$r" && { echo "$r is on both lists"; exit 1; }
      grep -Eq "^\| \`${r//./\\.}\` \| Opt-down:" "'"$REPO_ROOT"'/standards/ci-standards.md" \
        || { echo "$r has no opt-down reason in ci-standards.md §2"; exit 1; }
    done
    exit 0
  '
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "codeql_pending_stub: unlisted and not opted down only" {
  run bash -c '
    source "'"$REPO_ROOT"'/scripts/lib/codeql-advanced.sh"
    codeql_pending_stub "demo-repo"            || { echo "unlisted not pending"; exit 1; }
    codeql_pending_stub "combsmith/demo-repo"  || { echo "qualified unlisted not pending"; exit 1; }
    codeql_pending_stub "worldchest"           && { echo "cut-over repo pending"; exit 1; }
    codeql_pending_stub ".github"              && { echo "inline repo pending"; exit 1; }
    CODEQL_DEFAULT_SETUP_REPOS=(demo-repo)
    codeql_pending_stub "demo-repo"            && { echo "opted-down repo pending"; exit 1; }
    codeql_default_setup_opt_down "demo-repo"  || { echo "opt-down not matched"; exit 1; }
    codeql_default_setup_opt_down "demo"       && { echo "prefix matched"; exit 1; }
    exit 0
  '
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "the pilot repo broodminder-data is on the code-quality-codeql-reusable ruleset (#1690 AC4)" {
  run bash -c 'source "'"$REPO_ROOT"'/scripts/lib/codeql-advanced.sh"; codeql_reusable_ruleset broodminder-data'
  [ "$status" -eq 0 ]
}

@test "listed repo with no codeql.yml → codeql-advanced-workflow-missing error" {
  run _run_check ".github" "$NOTHING_CONFIGURED"
  [ "$status" -eq 0 ]
  [[ "$output" == *"codeql-advanced-workflow-missing"* ]]
  [[ "$output" == *"error"* ]]
  [[ "$output" != *"codeql-default-setup-not-configured"* ]]
}

@test "listed repo whose codeql.yml cannot be read (403) → no finding, repo inconclusive" {
  # Not filed as missing, and not treated as present either: an open
  # codeql-advanced-workflow-missing issue must not be closed on this run.
  run _run_check ".github" "$UNREADABLE_WORKFLOW"
  [ "$status" -eq 0 ]
  [[ "$output" != *"codeql-advanced-workflow-missing"* ]]
  [[ "$output" != *"stray-codeql-workflow"* ]]
  [[ "$output" == *"INCONCLUSIVE=yes"* ]]
}

@test "listed repo in the approved state is not marked inconclusive" {
  run _run_check ".github" "$ADVANCED_STATE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"INCONCLUSIVE=no"* ]]
}

@test "listed repo with default setup still on → codeql-default-setup-conflicts-advanced error" {
  run _run_check ".github" "$DEFAULT_SETUP_STILL_ON"
  [ "$status" -eq 0 ]
  [[ "$output" == *"codeql-default-setup-conflicts-advanced"* ]]
  [[ "$output" == *"error"* ]]
  [[ "$output" != *"stray-codeql-workflow"* ]]
}

@test "listed repo, default-setup state forbidden to the audit token (403) → no finding, not inconclusive" {
  # The audit token routinely lacks this scope; holding issue closure on every
  # run for it would never clear.
  run _run_check ".github" "$DEFAULT_SETUP_FORBIDDEN"
  [ "$status" -eq 0 ]
  [[ "$output" != *"codeql-default-setup-conflicts-advanced"* ]]
  [[ "$output" == *"INCONCLUSIVE=no"* ]]
}

@test "listed repo, default-setup state unreachable → no finding, repo inconclusive" {
  run _run_check ".github" "$DEFAULT_SETUP_UNREACHABLE"
  [ "$status" -eq 0 ]
  [[ "$output" != *"codeql-default-setup-conflicts-advanced"* ]]
  [[ "$output" == *"INCONCLUSIVE=yes"* ]]
}

@test "the list holds both merge-queue repos and matches whole names only" {
  run bash -c '
    source "'"$REPO_ROOT"'/scripts/lib/codeql-advanced.sh"
    codeql_advanced_exception ".github"         || { echo "missing .github"; exit 1; }
    codeql_advanced_exception ".github-private" || { echo "missing .github-private"; exit 1; }
    codeql_advanced_exception ".github-priv"    && { echo "prefix matched"; exit 1; }
    codeql_advanced_exception "github"          && { echo "substring matched"; exit 1; }
    codeql_advanced_exception ""                && { echo "empty matched"; exit 1; }
    exit 0
  '
  [ "$status" -eq 0 ]
}

@test "every listed repo is recorded in the standard's exception table" {
  # The reason column depends on the repo: "Merge queue" for the inline
  # meta-repos, "security-extended" for the stub consumers (#1696).
  local repo
  while IFS= read -r repo; do
    grep -Eq "^\| \`${repo//./\\.}\` \| (Merge queue|security-extended)" "$REPO_ROOT/standards/ci-standards.md" \
      || { echo "${repo} is listed but not recorded in ci-standards.md §2"; return 1; }
  done < <(bash -c 'source "'"$REPO_ROOT"'/scripts/lib/codeql-advanced.sh"; printf "%s\n" "${CODEQL_ADVANCED_EXCEPTIONS[@]}"')
}

@test "a listed stub consumer with no codeql.yml is told to add the org-standard stub" {
  run _run_check "worldchest" "$NOTHING_CONFIGURED"
  [ "$status" -eq 0 ]
  [[ "$output" == *"codeql-advanced-workflow-missing"* ]]
  [[ "$output" == *"standards/workflows/codeql.yml"* ]]
}

# ── a listed repo's code-security configuration allows advanced setup (#1701) ─
# Listed repos stay on the org default configuration, which allows advanced
# setup (code_scanning_options.allow_advanced), and have default setup switched
# off per repo. On a configuration without allow_advanced that switch does not
# hold, so the audit flags it. There is no separate "advanced" configuration.

@test "listed repo whose configuration allows advanced setup → no configuration finding" {
  run _run_check "worldchest" "$ADVANCED_STATE"
  [ "$status" -eq 0 ]
  [[ "$output" != *"codeql-advanced-config"* ]]
  [[ "$output" == *"INCONCLUSIVE=no"* ]]
  [[ "$output" == *"CONFIG_CHECK_INCONCLUSIVE=no"* ]]
}

@test "listed repo whose configuration has allow_advanced false → codeql-advanced-config-disallows-advanced error" {
  run _run_check "worldchest" "$(_with_config 'echo "{\"status\":\"enforced\",\"configuration\":{\"id\":17,\"name\":\"GitHub recommended\",\"code_scanning_options\":{\"allow_advanced\":false}}}"; exit 0')"
  [ "$status" -eq 0 ]
  [[ "$output" == *"codeql-advanced-config-disallows-advanced"* ]]
  [[ "$output" == *"GitHub recommended"* ]]
  [[ "$output" == *"allow_advanced"* ]]
}

@test "listed repo whose configuration has no code_scanning_options → codeql-advanced-config-disallows-advanced" {
  run _run_check "worldchest" "$(_with_config 'echo "{\"status\":\"enforced\",\"configuration\":{\"id\":17,\"name\":\"GitHub recommended\",\"code_scanning_options\":null}}"; exit 0')"
  [ "$status" -eq 0 ]
  [[ "$output" == *"codeql-advanced-config-disallows-advanced"* ]]
}

@test "listed repo with no configuration attached (empty body) → codeql-advanced-config-disallows-advanced" {
  run _run_check "worldchest" "$(_with_config 'exit 0')"
  [ "$status" -eq 0 ]
  [[ "$output" == *"codeql-advanced-config-disallows-advanced"* ]]
}

@test "listed repo with no configuration attached (404) → codeql-advanced-config-disallows-advanced" {
  run _run_check "worldchest" "$(_with_config 'echo "gh: Not Found (HTTP 404)" >&2; exit 1')"
  [ "$status" -eq 0 ]
  [[ "$output" == *"codeql-advanced-config-disallows-advanced"* ]]
  [[ "$output" == *"INCONCLUSIVE=no"* ]]
}

@test "opted-down repo: the configuration is not checked (default setup off is codeql-default-setup-not-configured)" {
  OPT_DOWN="demo-repo" run _run_check "demo-repo" "$(_with_config 'echo "{\"status\":\"enforced\",\"configuration\":{\"id\":17,\"name\":\"GitHub recommended\",\"code_scanning_options\":{\"allow_advanced\":false}}}"; exit 0')"
  [ "$status" -eq 0 ]
  [[ "$output" != *"codeql-advanced-config"* ]]
  [[ "$output" == *"codeql-default-setup-not-configured"* ]]
}

@test "listed repo with default setup on → codeql-default-setup-conflicts-advanced, even when the configuration allows advanced" {
  run _run_check "worldchest" "$(printf 'case "$args" in\n  *code-scanning/default-setup*) echo "{\\"state\\":\\"configured\\"}"; exit 0 ;;\n  *code-security-configuration*) echo "{\\"configuration\\":{\\"name\\":\\"Org Custom Config\\",\\"code_scanning_options\\":{\\"allow_advanced\\":true}}}"; exit 0 ;;\n  *workflows/codeql.yml*) echo "codeql.yml"; exit 0 ;;\nesac\nexit 0')"
  [ "$status" -eq 0 ]
  [[ "$output" == *"codeql-default-setup-conflicts-advanced"* ]]
  [[ "$output" != *"codeql-advanced-config"* ]]
}

@test "configuration forbidden to the audit token (403) → no finding, the config check held inconclusive" {
  run _run_check "worldchest" "$(_with_config 'echo "{\"message\":\"Must have admin rights\",\"status\":\"403\"}"; echo "gh: Must have admin rights (HTTP 403)" >&2; exit 1')"
  [ "$status" -eq 0 ]
  [[ "$output" != *"codeql-advanced-config"* ]]
  [[ "$output" == *"CONFIG_CHECK_INCONCLUSIVE=yes"* ]]
}

@test "configuration unreadable (not 403/404) → no finding, repo inconclusive" {
  run _run_check "worldchest" "$(_with_config 'echo "error connecting to api.github.com" >&2; exit 1')"
  [ "$status" -eq 0 ]
  [[ "$output" != *"codeql-advanced-config"* ]]
  [[ "$output" == *"INCONCLUSIVE=yes"* ]]
}

@test "configuration read succeeds with noise on stderr → parsed from stdout only, no finding" {
  run _run_check "worldchest" "$(_with_config 'echo "warning: gh is out of date" >&2; echo "{\"status\":\"enforced\",\"configuration\":{\"id\":280881,\"name\":\"Org Custom Config\",\"code_scanning_options\":{\"allow_advanced\":true}}}"; echo "A new release of gh is available" >&2; exit 0')"
  [ "$status" -eq 0 ]
  [[ "$output" != *"codeql-advanced-config"* ]]
  [[ "$output" == *"INCONCLUSIVE=no"* ]]
}

@test "configuration forbidden with HTTP 403 on stderr only → no finding, the config check held inconclusive" {
  run _run_check "worldchest" "$(_with_config 'echo "gh: Must have admin rights (HTTP 403)" >&2; exit 1')"
  [ "$status" -eq 0 ]
  [[ "$output" != *"codeql-advanced-config"* ]]
  [[ "$output" == *"CONFIG_CHECK_INCONCLUSIVE=yes"* ]]
}

@test "configuration forbidden with the 403 body on stdout only → no finding, the config check held inconclusive" {
  run _run_check "worldchest" "$(_with_config 'echo "{\"message\":\"Must have admin rights\",\"status\":\"403\"}"; exit 1')"
  [ "$status" -eq 0 ]
  [[ "$output" != *"codeql-advanced-config"* ]]
  [[ "$output" == *"CONFIG_CHECK_INCONCLUSIVE=yes"* ]]
}
