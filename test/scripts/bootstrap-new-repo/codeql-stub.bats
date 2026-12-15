#!/usr/bin/env bats
# A repo created from repo-template inherits the org codeql.yml stub (#1696).
# step_codeql_stub makes the new repo consistent before its first PR:
#
#   advanced (default, #1701) — open a PR on combsmith/.github adding the repo to
#     CODEQL_ADVANCED_EXCEPTIONS and the ci-standards.md §2 exception table, then
#     switch CodeQL default setup off (the attached code-security configuration
#     must allow advanced setup) and wait for it to report not-configured;
#   default (opt-out, --codeql default) — open a PR removing the inherited stub,
#     since the default setup bootstrap enables rejects the stub's upload (#1699).

setup() {
  REPO_ROOT="$(cd -- "${BATS_TEST_DIRNAME}/../../.." && pwd)"
  export REPO_ROOT
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  # Upstream copies of the two registry files the advanced path edits. Tests may
  # point these at a variant before running the step.
  export LIST_FIXTURE="$REPO_ROOT/scripts/lib/codeql-advanced.sh"
  export TABLE_FIXTURE="$REPO_ROOT/standards/ci-standards.md"
  cat > "$BATS_TEST_TMPDIR/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
case "$*" in
  *"--method PATCH"*"code-scanning/default-setup"*) [ "${PATCH_FAIL:-0}" = 1 ] && exit 1; exit 0 ;;
  *"code-scanning/default-setup"*) echo "${DS_STATE:-not-configured}" ;;
  *"code-security-configuration"*)
    echo "{\"status\":\"enforced\",\"configuration\":{\"id\":280881,\"name\":\"Org Custom Config\",\"code_scanning_options\":{\"allow_advanced\":${ALLOW_ADV:-true}}}}" ;;
  *"--method PUT"*)
    # Keep the request body (sent with --input) per target path for inspection.
    prev=""; for a in "$@"; do
      [ "$prev" = "--input" ] && cp "$a" "$GH_LOG.$(printf '%s' "$2" | sed 's#.*/contents/##; s#/#_#g').json"
      prev="$a"
    done; exit 0 ;;
  *"git/refs --method POST"*) exit 0 ;;
  # Raw reads of the list PR branch (rerun idempotence): 404 unless a test
  # supplies what the branch already holds.
  *"vnd.github.raw repos/combsmith/.github/contents/scripts/lib/codeql-advanced.sh?ref="*)
    if [ -n "${BRANCH_LIST_FIXTURE:-}" ]; then cat "$BRANCH_LIST_FIXTURE"; else echo "gh: Not Found (HTTP 404)" >&2; exit 1; fi ;;
  *"vnd.github.raw repos/combsmith/.github/contents/standards/ci-standards.md?ref="*)
    if [ -n "${BRANCH_TABLE_FIXTURE:-}" ]; then cat "$BRANCH_TABLE_FIXTURE"; else echo "gh: Not Found (HTTP 404)" >&2; exit 1; fi ;;
  # Raw reads of the upstream default branch.
  *"vnd.github.raw repos/combsmith/.github/contents/scripts/lib/codeql-advanced.sh")
    if [ "${LIST_UNREADABLE:-0}" = 1 ]; then echo "gh: HTTP 502 Bad Gateway" >&2; exit 1; fi
    cat "$LIST_FIXTURE" ;;
  *"vnd.github.raw repos/combsmith/.github/contents/standards/ci-standards.md") cat "$TABLE_FIXTURE" ;;
  *"contents/scripts/lib/codeql-advanced.sh?ref="*|*"contents/standards/ci-standards.md?ref="*) echo blob000 ;;
  *"/contents/.github/workflows/codeql.yml"*"--method DELETE"*) exit 0 ;;
  *"/contents/.github/workflows/codeql.yml"*)
    if [ "${HAS_STUB:-1}" = 1 ]; then echo "abc123"; else echo "gh: Not Found (HTTP 404)" >&2; exit 1; fi ;;
  *"--jq .id"*) echo 9001 ;;
  *"git/ref/heads/main"*) echo "base000" ;;
  *"default_branch"*) echo main ;;
  "pr list"*) ;;
esac
exit 0
GH
  chmod +x "$BATS_TEST_TMPDIR/bin/gh"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH" GH_LOG="$BATS_TEST_TMPDIR/gh.log"
  : > "$GH_LOG"
}

run_step() {
  run bash -c "source '$REPO_ROOT/scripts/bootstrap-new-repo.sh'; DRY_RUN=${DRY_RUN:-false}; CODEQL_SETUP=${CODEQL_SETUP:-advanced}; step_codeql_stub '$1'"
}

# _put_content <path> — decode the content the PUT for <path> would write.
_put_content() {
  jq -r '.content' "$GH_LOG.$(printf '%s' "$1" | tr '/' '_').json" | base64 -d
}

# ── advanced path (the default) ───────────────────────────────────────────────

@test "advanced: an unlisted repo with the inherited stub is registered on the advanced list by PR" {
  run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  grep -q "repos/combsmith/.github/contents/scripts/lib/codeql-advanced.sh --method PUT" "$GH_LOG"
  grep -q "repos/combsmith/.github/contents/standards/ci-standards.md --method PUT" "$GH_LOG"
  grep -q "pr create --repo combsmith/.github" "$GH_LOG"
  ! grep -q -- "DELETE" "$GH_LOG"
}

@test "advanced: the registration PR's list keeps every listed repo and adds the new one" {
  run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  _put_content scripts/lib/codeql-advanced.sh > "$BATS_TEST_TMPDIR/list.sh"
  run bash -c "source '$BATS_TEST_TMPDIR/list.sh'
    codeql_uses_org_stub new-thing || { echo 'new-thing not a stub consumer'; exit 1; }
    for r in .github .github-private worldchest broodminder-data repo-template incubator empower-personal-dashboard; do
      codeql_advanced_exception \"\$r\" || { echo \"lost \$r\"; exit 1; }
    done"
  [ "$status" -eq 0 ]
  bash -n "$BATS_TEST_TMPDIR/list.sh"
}

@test "advanced: the registration PR records the repo in the ci-standards.md exception table" {
  run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  _put_content standards/ci-standards.md > "$BATS_TEST_TMPDIR/table.md"
  grep -Eq '^\| `new-thing` \| security-extended' "$BATS_TEST_TMPDIR/table.md"
  # Exactly one line added, nothing else changed.
  [ "$(diff "$TABLE_FIXTURE" "$BATS_TEST_TMPDIR/table.md" | grep -c '^[<>]')" -eq 1 ]
}

@test "advanced: checks the attached configuration allows advanced setup, then switches default setup off" {
  run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  grep -q "repos/combsmith/new-thing/code-security-configuration" "$GH_LOG"
  grep -q -- "--method PATCH repos/combsmith/new-thing/code-scanning/default-setup -f state=not-configured" "$GH_LOG"
  # Polled default setup after the PATCH.
  [ "$(grep -c "repos/combsmith/new-thing/code-scanning/default-setup --jq .state" "$GH_LOG")" -ge 1 ]
  ! grep -q -- "/attach\|code-security/configurations" "$GH_LOG"
  [[ "$output" == *"default setup is off on combsmith/new-thing"* ]]
}

@test "advanced: a configuration that does not allow advanced setup fails the step without a PATCH" {
  ALLOW_ADV=false run_step combsmith/new-thing
  [ "$status" -ne 0 ]
  [[ "$output" == *"does not allow advanced setup"* ]]
  [[ "$output" == *"Org Custom Config"* ]]
  ! grep -q -- "--method PATCH" "$GH_LOG"
}

@test "advanced: a missing allow_advanced (no configuration attached) fails without a PATCH" {
  ALLOW_ADV=null run_step combsmith/new-thing
  [ "$status" -ne 0 ]
  [[ "$output" == *"does not allow advanced setup"* ]]
  ! grep -q -- "--method PATCH" "$GH_LOG"
}

@test "advanced: fails visibly when default setup never reports not-configured after the PATCH" {
  DS_STATE=configured CODEQL_DEFAULT_SETUP_POLL_TRIES=2 CODEQL_DEFAULT_SETUP_POLL_SLEEP=0 run_step combsmith/new-thing
  [ "$status" -ne 0 ]
  grep -q -- "--method PATCH" "$GH_LOG"
  [[ "$output" == *"still reports 'configured'"* ]]
  [ "$(grep -c "code-scanning/default-setup --jq .state" "$GH_LOG")" -eq 2 ]
}

@test "advanced: a listed repo without a codeql.yml fails and default setup is not touched" {
  HAS_STUB=0 run_step combsmith/worldchest
  [ "$status" -ne 0 ]
  [[ "$output" == *"has no .github/workflows/codeql.yml"* ]]
  ! grep -q -- "--method PATCH\|code-security-configuration" "$GH_LOG"
}

@test "advanced: a repo already on the list keeps its stub and only gets default setup switched off" {
  run_step combsmith/worldchest
  [ "$status" -eq 0 ]
  grep -q -- "--method PATCH repos/combsmith/worldchest/code-scanning/default-setup" "$GH_LOG"
  ! grep -q -- "--method PUT\|DELETE\|pr create" "$GH_LOG"
}

@test "advanced: a repo already listed upstream (stale checkout) opens no list PR but default setup is switched off" {
  sed 's/^  "worldchest"$/  "worldchest"\n  "new-thing"/' "$REPO_ROOT/scripts/lib/codeql-advanced.sh" > "$BATS_TEST_TMPDIR/upstream-list.sh"
  printf '| `new-thing` | security-extended suite | org stub |\n' | cat "$REPO_ROOT/standards/ci-standards.md" - > "$BATS_TEST_TMPDIR/upstream-table.md"
  LIST_FIXTURE="$BATS_TEST_TMPDIR/upstream-list.sh" TABLE_FIXTURE="$BATS_TEST_TMPDIR/upstream-table.md" run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  ! grep -q -- "--method PUT\|pr create" "$GH_LOG"
  grep -q -- "--method PATCH repos/combsmith/new-thing/code-scanning/default-setup" "$GH_LOG"
}

@test "advanced: a list without the CODEQL_ADVANCED_EXCEPTIONS anchor fails instead of corrupting it" {
  printf '# no list here\n' > "$BATS_TEST_TMPDIR/broken.sh"
  LIST_FIXTURE="$BATS_TEST_TMPDIR/broken.sh" run_step combsmith/new-thing
  [ "$status" -ne 0 ]
  ! grep -q -- "--method PUT\|--method PATCH" "$GH_LOG"
}

@test "advanced: a repo without a codeql.yml stays on default setup untouched" {
  HAS_STUB=0 run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  ! grep -q -- "--method PUT\|--method POST\|--method PATCH\|DELETE\|pr create" "$GH_LOG"
}

@test "advanced: dry run prints the registration and the default-setup switch and writes nothing" {
  DRY_RUN=true run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  [[ "$output" == *"CODEQL_ADVANCED_EXCEPTIONS"* ]]
  [[ "$output" == *"would check that the code-security configuration attached to combsmith/new-thing allows advanced setup"* ]]
  [[ "$output" == *"not-configured"* ]]
  ! grep -q -- "--method PUT\|--method POST\|--method PATCH\|DELETE\|pr create" "$GH_LOG"
}

@test "advanced: upstream registry files are read with the raw media type (no 1 MB .content limit)" {
  run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  grep -q "Accept: application/vnd.github.raw repos/combsmith/.github/contents/scripts/lib/codeql-advanced.sh$" "$GH_LOG"
  grep -q "Accept: application/vnd.github.raw repos/combsmith/.github/contents/standards/ci-standards.md$" "$GH_LOG"
  ! grep -q -- "--jq .content" "$GH_LOG"
}

@test "advanced: a registry file over 1 MB is still read and edited" {
  { cat "$REPO_ROOT/standards/ci-standards.md"
    head -c 1200000 /dev/zero | tr '\0' 'x' | fold -w 100 | sed 's/^/<!-- /; s/$/ -->/'
    echo
  } > "$BATS_TEST_TMPDIR/big-table.md"
  [ "$(wc -c < "$BATS_TEST_TMPDIR/big-table.md")" -gt 1048576 ]
  TABLE_FIXTURE="$BATS_TEST_TMPDIR/big-table.md" run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  _put_content standards/ci-standards.md > "$BATS_TEST_TMPDIR/table.md"
  [ "$(diff "$BATS_TEST_TMPDIR/big-table.md" "$BATS_TEST_TMPDIR/table.md" | grep -c '^[<>]')" -eq 1 ]
}

@test "advanced: an unreadable upstream list warns loudly and falls through to registration, which fails without writes" {
  LIST_UNREADABLE=1 run_step combsmith/new-thing
  [ "$status" -ne 0 ]
  [[ "$output" == *"::warning::cannot read combsmith/.github:scripts/lib/codeql-advanced.sh"* ]]
  [[ "$output" == *"cannot fetch"* ]]
  ! grep -q -- "--method PUT\|--method PATCH\|pr create" "$GH_LOG"
}

@test "advanced: a quoted name outside the CODEQL_ADVANCED_EXCEPTIONS block does not count as listed" {
  { cat "$REPO_ROOT/scripts/lib/codeql-advanced.sh"; printf 'SOMETHING_ELSE=(\n  "new-thing"\n)\n'; } > "$BATS_TEST_TMPDIR/upstream-list.sh"
  LIST_FIXTURE="$BATS_TEST_TMPDIR/upstream-list.sh" run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  grep -q "contents/scripts/lib/codeql-advanced.sh --method PUT" "$GH_LOG"
  grep -q "pr create --repo combsmith/.github" "$GH_LOG"
}

@test "advanced: after switching default setup off before the list PR merges, prints the merge-and-promote notice" {
  run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  [[ "$output" == *"::warning::ACTION REQUIRED: CodeQL default setup is off on combsmith/new-thing"* ]]
  [[ "$output" == *"Merge the list PR (branch codeql-advanced/new-thing)"* ]]
  [[ "$output" == *"apply-repo-settings/v1-stable"* ]]
  [[ "$output" == *"self-heal"* ]]
}

@test "advanced: a repo already on the list gets no merge-and-promote notice" {
  run_step combsmith/worldchest
  [ "$status" -eq 0 ]
  [[ "$output" != *"ACTION REQUIRED"* ]]
}

@test "advanced: a rerun whose list PR branch already holds the same content writes nothing" {
  bash -c "source '$REPO_ROOT/scripts/bootstrap-new-repo.sh'
    _codeql_list_add new-thing < '$LIST_FIXTURE' > '$BATS_TEST_TMPDIR/branch-list.sh'
    _codeql_table_add new-thing < '$TABLE_FIXTURE' > '$BATS_TEST_TMPDIR/branch-table.md'"
  BRANCH_LIST_FIXTURE="$BATS_TEST_TMPDIR/branch-list.sh" BRANCH_TABLE_FIXTURE="$BATS_TEST_TMPDIR/branch-table.md" run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  ! grep -q -- "--method PUT" "$GH_LOG"
  [[ "$output" == *"skipping the write"* ]]
  # The PR is still opened (or found) and default setup still switched off.
  grep -q "pr list --repo combsmith/.github --head codeql-advanced/new-thing" "$GH_LOG"
  grep -q -- "--method PATCH repos/combsmith/new-thing/code-scanning/default-setup" "$GH_LOG"
}

@test "advanced: a rerun whose branch holds only the list writes only the table" {
  bash -c "source '$REPO_ROOT/scripts/bootstrap-new-repo.sh'
    _codeql_list_add new-thing < '$LIST_FIXTURE' > '$BATS_TEST_TMPDIR/branch-list.sh'"
  BRANCH_LIST_FIXTURE="$BATS_TEST_TMPDIR/branch-list.sh" run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  ! grep -q "contents/scripts/lib/codeql-advanced.sh --method PUT" "$GH_LOG"
  grep -q "contents/standards/ci-standards.md --method PUT" "$GH_LOG"
}

# ── _codeql_table_add against the real ci-standards.md ───────────────────────

@test "_codeql_table_add inserts exactly one row, right after the last exception-table row of the real ci-standards.md" {
  run bash -c "source '$REPO_ROOT/scripts/bootstrap-new-repo.sh'; _codeql_table_add new-thing < '$REPO_ROOT/standards/ci-standards.md'"
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" > "$BATS_TEST_TMPDIR/out.md"
  [ "$(diff "$REPO_ROOT/standards/ci-standards.md" "$BATS_TEST_TMPDIR/out.md" | grep -c '^>')" -eq 1 ]
  [ "$(diff "$REPO_ROOT/standards/ci-standards.md" "$BATS_TEST_TMPDIR/out.md" | grep -c '^<')" -eq 0 ]
  [ "$(grep -c '^| `new-thing` |' "$BATS_TEST_TMPDIR/out.md")" -eq 1 ]
  # The new row directly follows the last row of the table.
  last="$(grep -E '^\| `[^`]+` \| (Merge queue|security-extended)' "$REPO_ROOT/standards/ci-standards.md" | tail -1)"
  grep -A1 -xF -- "$last" "$BATS_TEST_TMPDIR/out.md" | tail -1 | grep -q '^| `new-thing` | security-extended'
}

@test "_codeql_table_add leaves the file unchanged for a repo already in the table" {
  run bash -c "source '$REPO_ROOT/scripts/bootstrap-new-repo.sh'; _codeql_table_add worldchest < '$REPO_ROOT/standards/ci-standards.md'"
  [ "$status" -eq 0 ]
  diff <(printf '%s\n' "$output") "$REPO_ROOT/standards/ci-standards.md"
}

@test "_codeql_table_add treats an exception-table row with any reason whose first cell is the repo as a duplicate" {
  awk '{ print } /^\| `incubator` \|/ { print "| `new-thing` | some other reason | org stub |" }' \
    "$REPO_ROOT/standards/ci-standards.md" > "$BATS_TEST_TMPDIR/in.md"
  grep -q '^| `new-thing` | some other reason' "$BATS_TEST_TMPDIR/in.md"
  run bash -c "source '$REPO_ROOT/scripts/bootstrap-new-repo.sh'; _codeql_table_add new-thing < '$BATS_TEST_TMPDIR/in.md'"
  [ "$status" -eq 0 ]
  diff <(printf '%s\n' "$output") "$BATS_TEST_TMPDIR/in.md"
}

@test "_codeql_table_add ignores a same-named row in an unrelated table (build-and-test job-name row)" {
  grep -q '^| `build-and-test` |' "$REPO_ROOT/standards/ci-standards.md"
  run bash -c "source '$REPO_ROOT/scripts/bootstrap-new-repo.sh'; _codeql_table_add build-and-test < '$REPO_ROOT/standards/ci-standards.md'"
  [ "$status" -eq 0 ]
  added="$(diff "$REPO_ROOT/standards/ci-standards.md" <(printf '%s\n' "$output") | grep -c '^> ')"
  [ "$added" -eq 1 ]
  printf '%s\n' "$output" | grep -q '^| `build-and-test` | security-extended suite'
}

# ── default path (opt-out) ────────────────────────────────────────────────────

@test "opt-out: a repo with an inherited stub gets default setup enabled and a removal PR" {
  CODEQL_SETUP=default run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  [ "$(grep -c -- "--method PATCH" "$GH_LOG")" -eq 1 ]
  grep -q -- "--method PATCH repos/combsmith/new-thing/code-scanning/default-setup -f state=configured -f query_suite=default" "$GH_LOG"
  grep -q -- "--method DELETE" "$GH_LOG"
  grep -q "pr create --repo combsmith/new-thing" "$GH_LOG"
  ! grep -q -- "--method PUT\|code-security-configuration" "$GH_LOG"
  # Default setup is enabled before the stub is removed.
  [ "$(grep -n -- "--method PATCH" "$GH_LOG" | head -1 | cut -d: -f1)" -lt "$(grep -n -- "--method DELETE" "$GH_LOG" | head -1 | cut -d: -f1)" ]
}

@test "opt-out: a failed default-setup PATCH warns with the manual command and still opens the removal PR" {
  PATCH_FAIL=1 CODEQL_SETUP=default run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  [[ "$output" == *"::warning::cannot enable CodeQL default setup on combsmith/new-thing"* ]]
  [[ "$output" == *"gh api -X PATCH repos/combsmith/new-thing/code-scanning/default-setup -f state=configured -f query_suite=default"* ]]
  grep -q -- "--method DELETE" "$GH_LOG"
  grep -q "pr create --repo combsmith/new-thing" "$GH_LOG"
}

@test "opt-out: a repo without a stub is left alone" {
  CODEQL_SETUP=default HAS_STUB=0 run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  ! grep -q -- "--method DELETE" "$GH_LOG"
}

@test "opt-out: a repo on the advanced list cannot opt out (fails, no writes)" {
  CODEQL_SETUP=default run_step combsmith/worldchest
  [ "$status" -ne 0 ]
  [[ "$output" == *"advanced list"* ]]
  ! grep -q -- "DELETE\|--method PUT\|--method PATCH\|pr create" "$GH_LOG"
}

@test "opt-out: an unreadable upstream list fails closed (no stub-removal PR)" {
  LIST_UNREADABLE=1 CODEQL_SETUP=default run_step combsmith/new-thing
  [ "$status" -ne 0 ]
  [[ "$output" == *"refusing --codeql default"* ]]
  ! grep -q -- "DELETE\|pr create\|git/refs" "$GH_LOG"
}

@test "opt-out: a repo listed only upstream (stale checkout) cannot opt out" {
  sed 's/^  "worldchest"$/  "worldchest"\n  "new-thing"/' "$REPO_ROOT/scripts/lib/codeql-advanced.sh" > "$BATS_TEST_TMPDIR/upstream-list.sh"
  LIST_FIXTURE="$BATS_TEST_TMPDIR/upstream-list.sh" CODEQL_SETUP=default run_step combsmith/new-thing
  [ "$status" -ne 0 ]
  [[ "$output" == *"advanced list"* ]]
  ! grep -q -- "DELETE\|pr create" "$GH_LOG"
}

@test "opt-out: dry run makes no write" {
  CODEQL_SETUP=default DRY_RUN=true run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  [[ "$output" == *"would enable CodeQL default setup"* ]]
  ! grep -q -- "--method PATCH" "$GH_LOG"
  ! grep -q -- "DELETE\|pr create" "$GH_LOG"
}

@test "opt-out: a rerun whose removal branch already lacks the stub skips the delete and still opens the PR" {
  cat > "$BATS_TEST_TMPDIR/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
case "$*" in
  *"vnd.github.raw"*"codeql-advanced.sh") cat "$REPO_ROOT/scripts/lib/codeql-advanced.sh" ;;
  *"contents/.github/workflows/codeql.yml?ref="*) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
  *"--method DELETE"*) exit 1 ;;
  *"/contents/.github/workflows/codeql.yml"*) echo abc123 ;;
  *"git/ref/heads/main"*) echo base000 ;;
  *"default_branch"*) echo main ;;
esac
exit 0
GH
  CODEQL_SETUP=default run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  ! grep -q -- "--method DELETE" "$GH_LOG"
  grep -q "pr create" "$GH_LOG"
}

@test "a failed (non-404) stub lookup fails the step on either path" {
  cat > "$BATS_TEST_TMPDIR/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
case "$*" in
  *"vnd.github.raw"*"codeql-advanced.sh") cat "$REPO_ROOT/scripts/lib/codeql-advanced.sh" ;;
  *"/contents/.github/workflows/codeql.yml"*) echo "gh: HTTP 502 Bad Gateway" >&2; exit 1 ;;
  *"default_branch"*) echo main ;;
esac
exit 0
GH
  CODEQL_SETUP=default run_step combsmith/new-thing
  [ "$status" -ne 0 ]
  run_step combsmith/new-thing
  [ "$status" -ne 0 ]
  ! grep -q -- "DELETE\|pr create\|--method PUT\|--method PATCH" "$GH_LOG"
}

# ── the --codeql flag ─────────────────────────────────────────────────────────

@test "--codeql rejects a value other than advanced or default" {
  run bash "$REPO_ROOT/scripts/bootstrap-new-repo.sh" --codeql bogus combsmith/new-thing
  [ "$status" -eq 2 ]
  [[ "$output" == *"--codeql"* ]]
  [ ! -s "$GH_LOG" ]
}

@test "--codeql default selects the opt-out path" {
  run bash -c "source '$REPO_ROOT/scripts/bootstrap-new-repo.sh'
    step_ring() { :; }; step_repo_settings() { :; }; step_rulesets() { :; }
    step_labels() { :; }; step_codeowners() { :; }; step_gitignore() { :; }
    DRY_RUN=true main --codeql default combsmith/new-thing"
  [ "$status" -eq 0 ]
  [[ "$output" == *"would open a PR removing"* ]]
}

# _main_with <ring-marker-file> <args…> — run main() with every step but the
# CodeQL one stubbed; step_ring records that it ran by touching the marker.
_main_with() {
  local marker="$1"; shift
  run bash -c "source '$REPO_ROOT/scripts/bootstrap-new-repo.sh'
    step_ring() { touch '$marker'; }; step_repo_settings() { :; }; step_rulesets() { :; }
    step_labels() { \${LABELS_FAIL:-false} && return 1; :; }; step_codeowners() { :; }; step_gitignore() { :; }
    DRY_RUN=${DRY_RUN:-true} main $*"
}

@test "--codeql default for a listed repo is refused before the ring step runs" {
  _main_with "$BATS_TEST_TMPDIR/ring-ran" --codeql default combsmith/worldchest
  [ "$status" -ne 0 ]
  [[ "$output" == *"codeql-preflight"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/ring-ran" ]
}

@test "--codeql default with an unreadable upstream list is refused before the ring step runs" {
  LIST_UNREADABLE=1 _main_with "$BATS_TEST_TMPDIR/ring-ran" --codeql default combsmith/new-thing
  [ "$status" -ne 0 ]
  [[ "$output" == *"refusing --codeql default"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/ring-ran" ]
}

@test "the merge-and-promote notice is repeated in the final PASS summary" {
  _main_with "$BATS_TEST_TMPDIR/ring-ran" combsmith/new-thing
  [ "$status" -eq 0 ]
  summary="$(printf '%s\n' "$output" | sed -n '/PASS/,$p')"
  [[ "$summary" == *"[bootstrap] [dry-run] ACTION REQUIRED"* ]]
  [[ "$summary" == *"apply-repo-settings/v1-stable"* ]]
}

@test "the merge-and-promote notice is repeated in the FAIL summary of a later step" {
  DRY_RUN=false LABELS_FAIL=true _main_with "$BATS_TEST_TMPDIR/ring-ran" combsmith/new-thing
  [ "$status" -ne 0 ]
  summary="$(printf '%s\n' "$output" | sed -n '/FAIL/,$p')"
  [[ "$summary" == *"'labels' step failed"* ]]
  [[ "$summary" == *"[bootstrap] ACTION REQUIRED: CodeQL default setup is off on combsmith/new-thing"* ]]
}

@test "no merge-and-promote notice in the summary for a repo already listed" {
  _main_with "$BATS_TEST_TMPDIR/ring-ran" combsmith/worldchest
  [ "$status" -eq 0 ]
  [[ "$output" != *"ACTION REQUIRED"* ]]
}
