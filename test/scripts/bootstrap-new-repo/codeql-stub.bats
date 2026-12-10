#!/usr/bin/env bats
# #1699 — a repo created from repo-template inherits the codeql.yml stub; bootstrap
# puts it on default setup, which GitHub rejects the stub's upload under. So
# step_codeql_stub removes the stub, unless the repo is on the advanced list.

setup() {
  REPO_ROOT="$(cd -- "${BATS_TEST_DIRNAME}/../../.." && pwd)"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cat > "$BATS_TEST_TMPDIR/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
case "$*" in
  *"/contents/.github/workflows/codeql.yml"*"--method DELETE"*) exit 0 ;;
  *"/contents/.github/workflows/codeql.yml"*) [ "${HAS_STUB:-1}" = 1 ] && echo "abc123" ;;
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

run_step() { run bash -c "source '$REPO_ROOT/scripts/bootstrap-new-repo.sh'; DRY_RUN=${DRY_RUN:-false}; step_codeql_stub '$1'"; }

@test "default-setup repo with an inherited stub gets a removal PR" {
  run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  grep -q -- "--method DELETE" "$GH_LOG"
  grep -q "pr create" "$GH_LOG"
}

@test "default-setup repo without a stub is left alone" {
  HAS_STUB=0 run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  ! grep -q -- "--method DELETE" "$GH_LOG"
}

@test "an advanced-list repo keeps its stub" {
  run_step combsmith/worldchest
  [ "$status" -eq 0 ]
  ! grep -q -- "DELETE" "$GH_LOG"
}

@test "dry run makes no write" {
  DRY_RUN=true run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  ! grep -q -- "DELETE\|pr create" "$GH_LOG"
}

@test "a rerun whose removal branch already lacks the stub skips the delete and still opens the PR" {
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
  run_step combsmith/new-thing
  [ "$status" -eq 0 ]
  ! grep -q -- "--method DELETE" "$GH_LOG"
  grep -q "pr create" "$GH_LOG"
}

@test "a failed (non-404) stub lookup fails the step instead of reporting nothing to remove" {
  cat > "$BATS_TEST_TMPDIR/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
case "$*" in
  *"/contents/.github/workflows/codeql.yml"*) echo "gh: HTTP 502 Bad Gateway" >&2; exit 1 ;;
  *"default_branch"*) echo main ;;
esac
exit 0
GH
  run_step combsmith/new-thing
  [ "$status" -ne 0 ]
  ! grep -q -- "DELETE\|pr create" "$GH_LOG"
}
