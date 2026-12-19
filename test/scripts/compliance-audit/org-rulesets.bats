#!/usr/bin/env bats
# Tests for the compliance audit's ruleset checks once the rulesets live at the
# org (combsmith/.github#1668, epic #1672).
#
# After the cutover, pr-quality / code-quality / duplicate-decl-gate are org
# rulesets (the targeted nosonar-marker-gate ruleset was folded into
# code-quality by #1671). GET repos/{o}/{r}/rulesets lists them with
# `source_type: Organization` (parent rulesets are included by default), and the
# per-repo copies are deleted. The audit must then:
#   - not report a repo as missing pr-quality / code-quality (check_rulesets);
#   - audit the org copy's contents when a repo copy of the same name is still
#     there, and point remediation at `apply-rulesets.sh --org`
#     (check_ruleset_contents);
#   - not report org rulesets, or the repo-level `repo-required-checks` add-on
#     that holds a repo's declared checks, as legacy (check_legacy_rulesets /
#     SANCTIONED_RULESETS);
#   - accept a declared check enforced by the add-on (check_declared_required_checks);
#   - not invent a missing bypass actor when the token cannot see an org
#     ruleset's bypass list (check_ruleset_bypass_actors).

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
SRC="$REPO_ROOT/standards/rulesets"
MUT='{"version":1,"required_status_checks":[{"context":"mutation (all)","integration_id":15368}]}'

setup() {
  TEST_TMP="$(mktemp -d "$BATS_TEST_TMPDIR/org-rulesets.XXXXXX")"
  MOCK_BIN="$TEST_TMP/bin"
  RS_DIR="$TEST_TMP/rs"
  mkdir -p "$MOCK_BIN" "$RS_DIR"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$MOCK_BIN/sleep"
  chmod +x "$MOCK_BIN/sleep"
  printf 'NONE' > "$TEST_TMP/declared"
  cat > "$MOCK_BIN/gh" <<MOCK
#!/usr/bin/env bash
path=""
for a in "\$@"; do
  case "\$a" in --*|-H|api|Accept:*) : ;; *) path="\$a" ;; esac
done
echo "\$path" >> "$TEST_TMP/gh.log"
case "\$path" in
  */contents/.github/required-checks.json)
    d="\$(cat "$TEST_TMP/declared")"
    [ "\$d" = "NONE" ] && { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    printf '%s' "\$d" ;;
  */rules/branches/*) echo '[]' ;;
  */rulesets/*)
    id="\${path##*/}"
    [ -f "$RS_DIR/\$id.json" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    cat "$RS_DIR/\$id.json" ;;
  */rulesets|*/rulesets\?*)
    [ -f "$TEST_TMP/list_fail" ] && { echo "gh: Server Error (HTTP 502)" >&2; exit 1; }
    jq -c '[.[] | {id, name, source_type, source, enforcement}]' < <(cat "$RS_DIR"/*.json 2>/dev/null | jq -s .) ;;
  *) echo '[]' ;;
esac
MOCK
  chmod +x "$MOCK_BIN/gh"
}

teardown() { rm -rf "$TEST_TMP"; }

# _rs <id> <source_type> <codified-file|-> [jq-filter] — write one live ruleset
# into the mock. With a codified file, the live ruleset is that file plus id,
# source and source_type; the optional jq filter then edits it.
_rs() {
  local id="$1" src="$2" file="$3" filter="${4:-.}"
  local base='{}'
  [ "$file" != "-" ] && base="$(cat "$file")"
  jq -c --argjson id "$id" --arg s "$src" \
    ".id = \$id | .source_type = \$s | .source = (if \$s == \"Organization\" then \"combsmith\" else \"combsmith/demo-repo\" end) | $filter" \
    <<< "$base" > "$RS_DIR/$id.json"
}

# _audit — run check_rulesets on demo-repo (default branch main), print findings.json.
_audit() {
  PATH="$MOCK_BIN:$PATH" REPORT_DIR="$TEST_TMP" RULESETS_SRC_DIR="$SRC" bash -c '
    set -uo pipefail
    echo "[]" > "$REPORT_DIR/findings.json"
    # shellcheck disable=SC1090
    source "'"$REPO_ROOT"'/scripts/compliance-audit.sh"
    check_rulesets "demo-repo" "{\"default_branch\":\"main\"}"
    cat "$REPORT_DIR/findings.json"
  '
}

# _checks — the finding ids, one per line, minus the code-scanning check (its
# branch-rules read is mocked as empty and is covered by code-scanning-rule.bats).
_checks() { jq -r '.[].check | select(startswith("code-scanning-rule") | not)' <<< "$1"; }

_addon() {
  # The repo-level add-on apply-rulesets.sh maintains for declared checks.
  jq -cn --slurpfile cq "$SRC/code-quality.json" '{
    name: "repo-required-checks", target: "branch", enforcement: "active",
    bypass_actors: $cq[0].bypass_actors,
    conditions: {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}},
    rules: [{type: "required_status_checks", parameters: {
      strict_required_status_checks_policy: true,
      required_status_checks: [{context: "mutation (all)", integration_id: 15368}]}}]}' \
    > "$TEST_TMP/addon.json"
  echo "$TEST_TMP/addon.json"
}

@test "org-sourced pr-quality + code-quality and no repo copies → no ruleset finding" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 901 Organization "$SRC/code-quality.json"
  run _audit
  [ "$status" -eq 0 ]
  [ -z "$(_checks "$output")" ] || { _checks "$output"; return 1; }
}

@test "org rulesets present: missing-pr-quality / missing-code-quality are not reported" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 901 Organization "$SRC/code-quality.json"
  run _audit
  ! grep -qx 'missing-pr-quality' <<< "$(_checks "$output")"
  ! grep -qx 'missing-code-quality' <<< "$(_checks "$output")"
}

@test "no pr-quality anywhere → still missing-pr-quality (the check is not loosened)" {
  _rs 901 Organization "$SRC/code-quality.json"
  run _audit
  grep -qx 'missing-pr-quality' <<< "$(_checks "$output")"
}

@test "a disabled org pr-quality does not count (rollback state) → missing-pr-quality" {
  _rs 900 Organization "$SRC/pr-quality.json" '.enforcement = "disabled"'
  _rs 901 Organization "$SRC/code-quality.json"
  run _audit
  grep -qx 'missing-pr-quality' <<< "$(_checks "$output")"
}

@test "repo copy drifted but org copy clean → no drift finding (the org copy is audited)" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 901 Organization "$SRC/code-quality.json"
  _rs 102 Repository "$SRC/pr-quality.json" \
    '.rules |= map(if .type == "pull_request" then .parameters.required_approving_review_count = 0 else . end)'
  run _audit
  [ "$status" -eq 0 ]
  ! grep -q '^ruleset-drift-pr-quality' <<< "$(_checks "$output")"
  # The id lookup must resolve to one ruleset: a two-line id would make the
  # detail fetch fail and read as unfetchable.
  ! grep -q '^ruleset-contents-unfetchable' <<< "$(_checks "$output")"
}

@test "org copy drifted → drift finding whose remediation is apply-rulesets.sh --org" {
  _rs 900 Organization "$SRC/pr-quality.json" \
    '.rules |= map(if .type == "pull_request" then .parameters.required_approving_review_count = 0 else . end)'
  _rs 901 Organization "$SRC/code-quality.json"
  run _audit
  local d
  d="$(jq -r '.[] | select(.check == "ruleset-drift-pr-quality-required_approving_review_count") | .detail' <<< "$output")"
  [ -n "$d" ]
  [[ "$d" == *"apply-rulesets.sh --org pr-quality"* ]]
}

@test "repo copy drifted and no org copy → remediation is still the repo command" {
  _rs 102 Repository "$SRC/pr-quality.json" \
    '.rules |= map(if .type == "pull_request" then .parameters.required_approving_review_count = 0 else . end)'
  _rs 103 Repository "$SRC/code-quality.json"
  run _audit
  local d
  d="$(jq -r '.[] | select(.check == "ruleset-drift-pr-quality-required_approving_review_count") | .detail' <<< "$output")"
  [[ "$d" == *"apply-rulesets.sh --repo combsmith/demo-repo"* ]]
}

@test "duplicate-decl-gate (org) and the repo-required-checks add-on are sanctioned, not legacy" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 901 Organization "$SRC/code-quality.json"
  _rs 902 Organization "$SRC/duplicate-decl-gate.json"
  _rs 120 Repository "$(_addon)"
  printf '%s' "$MUT" > "$TEST_TMP/declared"
  run _audit
  [ "$status" -eq 0 ]
  ! grep -q '^legacy-ruleset' <<< "$(_checks "$output")" || { _checks "$output"; return 1; }
}

@test "an org-sourced ruleset outside the codified set is not flagged legacy on each repo" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 901 Organization "$SRC/code-quality.json"
  _rs 903 Organization - '.name = "org-extra" | .target = "branch" | .enforcement = "active"
    | .conditions = {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}}
    | .bypass_actors = [{actor_type: "OrganizationAdmin", bypass_mode: "always"}, {actor_type: "Integration", actor_id: 3167543, bypass_mode: "always"}]
    | .rules = [{type: "deletion"}]'
  run _audit
  ! grep -q '^legacy-ruleset' <<< "$(_checks "$output")"
}

@test "a repo-level legacy ruleset is still flagged, and checks the org code-quality covers count as covered" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 901 Organization "$SRC/code-quality.json"
  _rs 130 Repository - '.name = "main" | .target = "branch" | .enforcement = "active"
    | .conditions = {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}}
    | .bypass_actors = [{actor_type: "OrganizationAdmin", bypass_mode: "always"}, {actor_type: "Integration", actor_id: 3167543, bypass_mode: "always"}]
    | .rules = [{type: "required_status_checks", parameters: {required_status_checks: [{context: "CodeQL"}]}}]'
  run _audit
  local d
  d="$(jq -r '.[] | select(.check == "legacy-ruleset-main") | .detail' <<< "$output")"
  [ -n "$d" ]
  [[ "$d" == *"safe to delete"* ]]
}

@test "declared check enforced by the repo-required-checks add-on (org code-quality) → no finding" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 901 Organization "$SRC/code-quality.json"
  _rs 120 Repository "$(_addon)"
  printf '%s' "$MUT" > "$TEST_TMP/declared"
  run _audit
  [ "$status" -eq 0 ]
  ! grep -q '^declared-required-check' <<< "$(_checks "$output")" || { _checks "$output"; return 1; }
}

@test "a disabled repo-required-checks add-on does not enforce the declared check → finding" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 901 Organization "$SRC/code-quality.json"
  _rs 120 Repository "$(_addon)" '.enforcement = "disabled"'
  printf '%s' "$MUT" > "$TEST_TMP/declared"
  run _audit
  grep -qx 'declared-required-check-missing-mutation-all' <<< "$(_checks "$output")"
}

@test "declared check in neither code-quality nor the add-on → finding" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 901 Organization "$SRC/code-quality.json"
  printf '%s' "$MUT" > "$TEST_TMP/declared"
  run _audit
  grep -qx 'declared-required-check-missing-mutation-all' <<< "$(_checks "$output")"
}

@test "an org ruleset whose bypass list the token cannot see → no bypass finding" {
  _rs 900 Organization "$SRC/pr-quality.json" 'del(.bypass_actors)'
  _rs 901 Organization "$SRC/code-quality.json" 'del(.bypass_actors)'
  run _audit
  ! grep -q '^ruleset-bypass' <<< "$(_checks "$output")" || { _checks "$output"; return 1; }
  # Only those rulesets' bypass checks are held open, not the whole repo.
  grep -qxF "demo-repo	ruleset-bypass-*-pr-quality" "$TEST_TMP/inconclusive-checks.tsv"
  grep -qxF "demo-repo	ruleset-bypass-*-code-quality" "$TEST_TMP/inconclusive-checks.tsv"
  ! grep -qx 'demo-repo' "$TEST_TMP/inconclusive-repos.txt" 2>/dev/null
}

@test "an org ruleset whose visible bypass list lacks an actor → still a bypass finding" {
  _rs 900 Organization "$SRC/pr-quality.json" '.bypass_actors = [{actor_type: "OrganizationAdmin", bypass_mode: "always"}]'
  _rs 901 Organization "$SRC/code-quality.json"
  run _audit
  grep -qx 'ruleset-bypass-dependabot-pr-quality' <<< "$(_checks "$output")"
}

@test "a repo ruleset with no bypass list → still a bypass finding (only org rulesets are skipped)" {
  _rs 102 Repository "$SRC/pr-quality.json" 'del(.bypass_actors)'
  _rs 103 Repository "$SRC/code-quality.json"
  run _audit
  grep -qx 'ruleset-bypass-orgadmin-pr-quality' <<< "$(_checks "$output")"
}

@test "an org ruleset whose exclude pattern matches the default branch is not replacement coverage" {
  # include ~ALL, exclude refs/heads/m*: it does not enforce on main, so the legacy
  # ruleset's mutation (all) is not covered and the legacy one is not safe to delete.
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 901 Organization "$SRC/code-quality.json"
  _rs 904 Organization - '.name = "org-extra" | .target = "branch" | .enforcement = "active"
    | .conditions = {ref_name: {include: ["~ALL"], exclude: ["refs/heads/m*"]}}
    | .rules = [{type: "required_status_checks", parameters: {required_status_checks: [{context: "mutation (all)", integration_id: 15368}]}}]'
  _rs 130 Repository - '.name = "main" | .target = "branch" | .enforcement = "active"
    | .conditions = {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}}
    | .bypass_actors = [{actor_type: "OrganizationAdmin", bypass_mode: "always"}, {actor_type: "Integration", actor_id: 3167543, bypass_mode: "always"}]
    | .rules = [{type: "required_status_checks", parameters: {required_status_checks: [{context: "mutation (all)", integration_id: 15368}]}}]'
  run _audit
  local d
  d="$(jq -r '.[] | select(.check == "legacy-ruleset-main") | .detail' <<< "$output")"
  [[ "$d" == *"Migrate before deleting"*"mutation (all)"* ]]
}

@test "a declared check enforced only by a ruleset whose exclude pattern matches the default branch → finding" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 901 Organization "$SRC/code-quality.json"
  _rs 120 Repository "$(_addon)" '.conditions = {ref_name: {include: ["~ALL"], exclude: ["refs/heads/**"]}}'
  printf '%s' "$MUT" > "$TEST_TMP/declared"
  run _audit
  grep -qx 'declared-required-check-missing-mutation-all' <<< "$(_checks "$output")"
}

@test "an exclude pattern that does not match the default branch leaves coverage in place" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 901 Organization "$SRC/code-quality.json"
  _rs 120 Repository "$(_addon)" '.conditions = {ref_name: {include: ["~ALL"], exclude: ["refs/heads/release/*"]}}'
  printf '%s' "$MUT" > "$TEST_TMP/declared"
  run _audit
  ! grep -q '^declared-required-check' <<< "$(_checks "$output")" || { _checks "$output"; return 1; }
}

@test "org code-quality: a declared app pin on a codified context must be live (no add-on → finding)" {
  # A live org code-quality that requires CodeQL unpinned (as before #1793 is
  # applied). apply_addon (strict) puts the declared CodeQL/15368 in the add-on,
  # so a missing add-on is a missing gate.
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 901 Organization "$SRC/code-quality.json" '(.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | select(.context == "CodeQL")) |= del(.integration_id)'
  printf '%s' '{"version":1,"required_status_checks":[{"context":"CodeQL","integration_id":15368}]}' > "$TEST_TMP/declared"
  run _audit
  grep -qx 'declared-required-check-missing-codeql' <<< "$(_checks "$output")"
}

@test "org code-quality as codified: CodeQL bound to 15368 covers the same declared pin (#1793)" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 901 Organization "$SRC/code-quality.json"
  printf '%s' '{"version":1,"required_status_checks":[{"context":"CodeQL","integration_id":15368}]}' > "$TEST_TMP/declared"
  run _audit
  ! grep -q '^declared-required-check' <<< "$(_checks "$output")" || { _checks "$output"; return 1; }
}

@test "org code-quality: the declared app pin on a codified context carried by the add-on → no finding" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 901 Organization "$SRC/code-quality.json"
  _rs 120 Repository "$(_addon)" '.rules[0].parameters.required_status_checks = [{context: "CodeQL", integration_id: 15368}]'
  printf '%s' '{"version":1,"required_status_checks":[{"context":"CodeQL","integration_id":15368}]}' > "$TEST_TMP/declared"
  run _audit
  ! grep -q '^declared-required-check' <<< "$(_checks "$output")" || { _checks "$output"; return 1; }
}

@test "repo code-quality only: a declaration on a codified context is still exempt (the applier keeps the codified entry)" {
  _rs 102 Repository "$SRC/pr-quality.json"
  _rs 103 Repository "$SRC/code-quality.json"
  printf '%s' '{"version":1,"required_status_checks":[{"context":"CodeQL","integration_id":15368}]}' > "$TEST_TMP/declared"
  run _audit
  ! grep -q '^declared-required-check' <<< "$(_checks "$output")" || { _checks "$output"; return 1; }
}

@test "an unreadable rulesets list → rulesets-unfetchable, repo inconclusive, no other ruleset finding" {
  _rs 900 Organization "$SRC/pr-quality.json"
  touch "$TEST_TMP/list_fail"
  run _audit
  [ "$status" -eq 0 ]
  [ "$(_checks "$output")" = "rulesets-unfetchable" ] || { _checks "$output"; return 1; }
  grep -qx 'demo-repo' "$TEST_TMP/inconclusive-repos.txt"
}

@test "the rulesets list is read with includes_parents=true" {
  _rs 900 Organization "$SRC/pr-quality.json"
  run _audit
  grep -q 'repos/combsmith/demo-repo/rulesets?includes_parents=true' "$TEST_TMP/gh.log"
}

@test "overlap: declared check still in the repo code-quality copy, add-on not yet created → no finding" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 901 Organization "$SRC/code-quality.json"
  _rs 103 Repository "$SRC/code-quality.json" \
    '.rules |= map(if .type == "required_status_checks" then .parameters.required_status_checks += [{context: "mutation (all)", integration_id: 15368}] else . end)'
  printf '%s' "$MUT" > "$TEST_TMP/declared"
  run _audit
  ! grep -q '^declared-required-check' <<< "$(_checks "$output")" || { _checks "$output"; return 1; }
}

# ── code-quality-codeql-reusable (#1706) ──────────────────────────────────────
# A repo listed in CODEQL_REUSABLE_RULESET_REPOS (scripts/lib/codeql-advanced.sh)
# carries the variant instead of code-quality: it requires `CodeQL / CodeQL`.

# _audit_listed "<list>" — _audit with CODEQL_REUSABLE_RULESET_REPOS set.
_audit_listed() {
  PATH="$MOCK_BIN:$PATH" REPORT_DIR="$TEST_TMP" RULESETS_SRC_DIR="$SRC" LISTED="$1" bash -c '
    set -uo pipefail
    echo "[]" > "$REPORT_DIR/findings.json"
    # shellcheck disable=SC1090
    source "'"$REPO_ROOT"'/scripts/compliance-audit.sh"
    read -ra CODEQL_REUSABLE_RULESET_REPOS <<< "$LISTED"
    check_rulesets "demo-repo" "{\"default_branch\":\"main\"}"
    cat "$REPORT_DIR/findings.json"
  '
}

@test "listed repo with the org variant → no missing-code-quality" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 902 Organization "$SRC/code-quality-codeql-reusable.json"
  run _audit_listed "demo-repo"
  [ "$status" -eq 0 ]
  [ "$(grep -cx 'missing-code-quality' <<< "$(_checks "$output")")" -eq 0 ] || { _checks "$output"; return 1; }
}

@test "unlisted repo with only the variant → still missing-code-quality" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 902 Organization "$SRC/code-quality-codeql-reusable.json"
  run _audit_listed "other-repo"
  [ "$status" -eq 0 ]
  grep -qx 'missing-code-quality' <<< "$(_checks "$output")"
}

@test "listed repo with only code-quality → missing-code-quality" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 901 Organization "$SRC/code-quality.json"
  run _audit_listed "demo-repo"
  [ "$status" -eq 0 ]
  grep -qx 'missing-code-quality' <<< "$(_checks "$output")"
}

@test "listed repo with neither ruleset → missing-code-quality" {
  _rs 900 Organization "$SRC/pr-quality.json"
  run _audit_listed "demo-repo"
  [ "$status" -eq 0 ]
  grep -qx 'missing-code-quality' <<< "$(_checks "$output")"
}

@test "a repo-level variant copy is sanctioned, not legacy" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 104 Repository "$SRC/code-quality-codeql-reusable.json" 'del(.conditions.repository_name)'
  run _audit_listed "demo-repo"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^legacy-ruleset' <<< "$(_checks "$output")")" -eq 0 ] || { _checks "$output"; return 1; }
  [ "$(grep -cx 'missing-code-quality' <<< "$(_checks "$output")")" -eq 0 ] || { _checks "$output"; return 1; }
}

@test "a stale repo-level variant on an unlisted repo is not replacement coverage for a legacy ruleset" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 104 Repository "$SRC/code-quality-codeql-reusable.json" 'del(.conditions.repository_name)'
  _rs 130 Repository - '.name = "main" | .target = "branch" | .enforcement = "active"
    | .conditions = {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}}
    | .rules = [{type: "required_status_checks", parameters: {required_status_checks: [{context: "CodeQL / CodeQL"}]}}]'
  run _audit_listed "other-repo"
  [ "$status" -eq 0 ]
  d="$(jq -r '.[] | select(.check == "legacy-ruleset-main") | .detail' <<< "$output")"
  [[ "$d" == *"Migrate before deleting"* ]]
}

@test "an active repo-level variant on a listed repo is replacement coverage for a legacy ruleset" {
  _rs 900 Organization "$SRC/pr-quality.json"
  _rs 104 Repository "$SRC/code-quality-codeql-reusable.json" 'del(.conditions.repository_name)'
  _rs 130 Repository - '.name = "main" | .target = "branch" | .enforcement = "active"
    | .conditions = {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}}
    | .rules = [{type: "required_status_checks", parameters: {required_status_checks: [{context: "CodeQL / CodeQL"}]}}]'
  run _audit_listed "demo-repo"
  [ "$status" -eq 0 ]
  d="$(jq -r '.[] | select(.check == "legacy-ruleset-main") | .detail' <<< "$output")"
  [[ "$d" == *"safe to delete"* ]]
}
