#!/usr/bin/env bats
# Dry-run tests for scripts/sync-agent-pointers.sh (#1738, Epic #1733).
#
# The sweep sets CLAUDE.md and GEMINI.md to the one-line `@AGENTS.md` pointer and
# .github/copilot-instructions.md to the short canonical pointer, one PR per
# repo. It must NEVER overwrite a CLAUDE.md / GEMINI.md that carries rules of its
# own — that content has to move into AGENTS.md or docs/ by hand first, so the
# repo is reported NEEDS-MIGRATION and left untouched.
#
# A fake `gh` serves each file from an env var (base64); unset → 404.
# --dry-run guarantees no mutating gh calls.

setup() {
  TT_TMP="$(mktemp -d "$BATS_TEST_TMPDIR/stub.XXXXXX")"
  REPO_ROOT="$(cd -- "${BATS_TEST_DIRNAME}/../../.." && pwd)"
  SCRIPT="${REPO_ROOT}/scripts/sync-agent-pointers.sh"
  GH_CALLS="${TT_TMP}/gh-calls.log"; export GH_CALLS
  : > "$GH_CALLS"
  unset GH_CLAUDE_B64 GH_GEMINI_B64 GH_COPILOT_B64 GH_AGENTS_B64 GH_REPO_LIST
  # Default: the repo has an AGENTS.md.
  GH_AGENTS_B64="$(printf '# AGENTS.md\n' | b64)"; export GH_AGENTS_B64
}

teardown() { rm -rf "$TT_TMP"; }

b64() { base64 -w 0 2>/dev/null || base64 -b 0; }

install_gh_stub() {
  local bin="${TT_TMP}/bin"
  mkdir -p "$bin"
  cat > "$bin/gh" <<'STUB'
#!/usr/bin/env bash
{ printf 'gh'; for a in "$@"; do printf ' %s' "$a"; done; printf '\n'; } >> "$GH_CALLS"
serve() {
  if [ -n "${1:-}" ]; then printf '{"sha":"abc123","content":"%s"}' "$1"; exit 0; fi
  echo 'gh: Not Found (HTTP 404)' >&2; exit 1
}
if [ "${1:-}" = "api" ]; then
  case "$2" in
    */contents/CLAUDE.md)                       serve "${GH_CLAUDE_B64:-}" ;;
    */contents/GEMINI.md)                       serve "${GH_GEMINI_B64:-}" ;;
    */contents/.github/copilot-instructions.md) serve "${GH_COPILOT_B64:-}" ;;
    */contents/AGENTS.md)                       serve "${GH_AGENTS_B64:-}" ;;
  esac
fi
if [ "${1:-}" = "repo" ] && [ "${2:-}" = "list" ]; then
  printf '%s\n' ${GH_REPO_LIST:-}
  exit 0
fi
exit 0
STUB
  chmod +x "$bin/gh"
  PATH="${bin}:${PATH}"; export PATH
}

canon_b64() { b64 < "${REPO_ROOT}/standards/agent-pointers/$1"; }

@test "dry-run plans one PR writing all three pointers for a repo that has none" {
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo worldchest
  [ "$status" -eq 0 ]
  echo "$output" | grep -q 'DRY RUN'
  echo "$output" | grep -E 'Would open PR for worldchest' | grep -q 'CLAUDE.md'
  echo "$output" | grep -E 'Would open PR for worldchest' | grep -q 'GEMINI.md'
  echo "$output" | grep -E 'Would open PR for worldchest' | grep -q '.github/copilot-instructions.md'
  [ "$(echo "$output" | grep -c 'Would open PR')" -eq 1 ]
  ! grep -q -- '--method' "$GH_CALLS"
  ! grep -q 'pr create' "$GH_CALLS"
}

@test "dry-run replaces a reference-only CLAUDE.md / GEMINI.md" {
  GH_CLAUDE_B64="$(printf '# CLAUDE.md\n\nSee [AGENTS.md](AGENTS.md) for the rules.\n' | b64)"; export GH_CLAUDE_B64
  GH_GEMINI_B64="$(printf '# GEMINI.md\n\nRead [AGENTS.md](AGENTS.md) for full context.\n' | b64)"; export GH_GEMINI_B64
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo incubator
  [ "$status" -eq 0 ]
  echo "$output" | grep -E 'Would open PR for incubator' | grep -q 'CLAUDE.md'
  echo "$output" | grep -E 'Would open PR for incubator' | grep -q 'GEMINI.md'
  ! echo "$output" | grep -q 'NEEDS-MIGRATION'
}

@test "only drifted files are listed in the planned PR" {
  GH_CLAUDE_B64="$(canon_b64 CLAUDE.md)"; export GH_CLAUDE_B64
  GH_COPILOT_B64="$(canon_b64 copilot-instructions.md)"; export GH_COPILOT_B64
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo worldchest
  [ "$status" -eq 0 ]
  line="$(echo "$output" | grep -E 'Would open PR for worldchest')"
  [[ "$line" == *"GEMINI.md"* ]]
  [[ "$line" != *"CLAUDE.md"* ]]
  [[ "$line" != *"copilot-instructions.md"* ]]
}

@test "a CRLF pointer CLAUDE.md counts as compliant (not rewritten)" {
  GH_CLAUDE_B64="$(printf '@AGENTS.md\r\n' | b64)"; export GH_CLAUDE_B64
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo worldchest
  [ "$status" -eq 0 ]
  line="$(echo "$output" | grep -E 'Would open PR for worldchest')"
  [[ "$line" != *"CLAUDE.md"* ]]
}

@test "dry-run skips a repo already carrying all three pointers" {
  GH_CLAUDE_B64="$(canon_b64 CLAUDE.md)"; export GH_CLAUDE_B64
  GH_GEMINI_B64="$(canon_b64 GEMINI.md)"; export GH_GEMINI_B64
  GH_COPILOT_B64="$(canon_b64 copilot-instructions.md)"; export GH_COPILOT_B64
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo worldchest
  [ "$status" -eq 0 ]
  echo "$output" | grep -q 'already carries the agent pointers'
  ! echo "$output" | grep -q 'Would open PR'
}

@test "a CLAUDE.md with its own rules is NEEDS-MIGRATION and gets no PR" {
  GH_CLAUDE_B64="$(printf '@AGENTS.md\n\n## Key Rules\n\n1. TDD is mandatory\n' | b64)"; export GH_CLAUDE_B64
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo broodly
  [ "$status" -eq 0 ]
  echo "$output" | grep -q 'NEEDS-MIGRATION'
  echo "$output" | grep 'NEEDS-MIGRATION' | grep -q 'broodly'
  echo "$output" | grep 'NEEDS-MIGRATION' | grep -q 'CLAUDE.md'
  ! echo "$output" | grep -q 'Would open PR'
}

@test "a GEMINI.md with its own rules is NEEDS-MIGRATION and gets no PR" {
  GH_GEMINI_B64="$(printf 'Use Gemini 3 for everything.\n' | b64)"; export GH_GEMINI_B64
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo incubator
  [ "$status" -eq 0 ]
  echo "$output" | grep 'NEEDS-MIGRATION' | grep -q 'GEMINI.md'
  ! echo "$output" | grep -q 'Would open PR'
}

@test "a repo without AGENTS.md is skipped (a pointer to nothing is worse)" {
  unset GH_AGENTS_B64
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo worldchest
  [ "$status" -eq 0 ]
  echo "$output" | grep -q 'no AGENTS.md'
  ! echo "$output" | grep -q 'Would open PR'
}

@test "fleet sweep skips .github, .github-private and ghsa advisory forks" {
  GH_REPO_LIST=".github .github-private TalkTerm-ghsa-pc5f-cw67-7cmm worldchest"; export GH_REPO_LIST
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run
  [ "$status" -eq 0 ]
  echo "$output" | grep -q 'SKIP  .github (exempt)'
  echo "$output" | grep -q 'SKIP  .github-private (exempt)'
  echo "$output" | grep -q 'SKIP  TalkTerm-ghsa-pc5f-cw67-7cmm (exempt)'
  [ "$(echo "$output" | grep -c 'Would open PR')" -eq 1 ]
  echo "$output" | grep -q 'Would open PR for worldchest'
}

@test "fleet sweep prints a NEEDS-MIGRATION summary" {
  GH_REPO_LIST="broodly"; export GH_REPO_LIST
  GH_CLAUDE_B64="$(printf '# Broodly\n\nUse pnpm.\n' | b64)"; export GH_CLAUDE_B64
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run
  [ "$status" -eq 0 ]
  echo "$output" | grep -qE 'Repos needing manual migration.*: broodly'
}

@test "unknown option fails" {
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --bogus
  [ "$status" -ne 0 ]
}
