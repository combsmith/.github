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
  *"--method PATCH"*"code-scanning/default-setup"*) exit 0 ;;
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
  *"contents/scripts/lib/codeql-advanced.sh?ref="*|*"contents/standards/ci-standards.md?ref="*) echo blob000 ;;
  *"contents/scripts/lib/codeql-advanced.sh --jq .content"*) base64 < "$LIST_FIXTURE" ;;
  *"contents/standards/ci-standards.md --jq .content"*) base64 < "$TABLE_FIXTURE" ;;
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

# ── default path (opt-out) ────────────────────────────────────────────────────

@test "opt-out: a repo with an inherited stub gets a removal PR and default setup is left on" {
  CODEQL_SETUP=default run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  grep -q -- "--method DELETE" "$GH_LOG"
  grep -q "pr create --repo combsmith/new-thing" "$GH_LOG"
  ! grep -q -- "--method PATCH\|--method PUT\|code-security-configuration" "$GH_LOG"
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

@test "opt-out: dry run makes no write" {
  CODEQL_SETUP=default DRY_RUN=true run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  ! grep -q -- "DELETE\|pr create" "$GH_LOG"
}

@test "opt-out: a rerun whose removal branch already lacks the stub skips the delete and still opens the PR" {
  cat > "$BATS_TEST_TMPDIR/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
case "$*" in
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
