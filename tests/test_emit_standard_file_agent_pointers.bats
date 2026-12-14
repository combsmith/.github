#!/usr/bin/env bats
# Tests for the agent-instruction pointer files emitted by
# scripts/emit-standard-file.sh for repo-template (#1738, Epic #1733).
#
# New repos must start compliant with the pointer rule: CLAUDE.md and GEMINI.md
# are exactly the single line `@AGENTS.md`, and .github/copilot-instructions.md
# is a short pointer to AGENTS.md under 2 KB.

setup() {
  REPO_ROOT="$(cd -- "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
  SEED="${REPO_ROOT}/scripts/emit-standard-file.sh"
}

emit() { STANDARDS_DIR="$REPO_ROOT" bash "$SEED" --emit-baseline "$1"; }

@test "CLAUDE.md is exactly the one-line @AGENTS.md pointer" {
  emit CLAUDE.md > "$BATS_TEST_TMPDIR/out"
  [ "$(od -An -c "$BATS_TEST_TMPDIR/out" | tr -s ' ')" = "$(printf '@AGENTS.md\n' | od -An -c | tr -s ' ')" ]
}

@test "GEMINI.md is exactly the one-line @AGENTS.md pointer" {
  emit GEMINI.md > "$BATS_TEST_TMPDIR/out"
  [ "$(od -An -c "$BATS_TEST_TMPDIR/out" | tr -s ' ')" = "$(printf '@AGENTS.md\n' | od -An -c | tr -s ' ')" ]
}

@test ".github/copilot-instructions.md is a pointer to AGENTS.md under 2 KB" {
  run emit .github/copilot-instructions.md
  [ "$status" -eq 0 ]
  echo "$output" | grep -q 'AGENTS\.md'
  emit .github/copilot-instructions.md > "$BATS_TEST_TMPDIR/out"
  [ "$(wc -c < "$BATS_TEST_TMPDIR/out")" -lt 2048 ]
}

@test "copilot pointer carries no CRLF and ends with a newline" {
  emit .github/copilot-instructions.md > "$BATS_TEST_TMPDIR/out"
  ! grep -q $'\r' "$BATS_TEST_TMPDIR/out"
  [ "$(tail -c 1 "$BATS_TEST_TMPDIR/out" | od -An -c | tr -d ' ')" = '\n' ]
}

@test "emitted pointers are byte-identical to the canonical standards/agent-pointers files" {
  diff <(emit CLAUDE.md) "$REPO_ROOT/standards/agent-pointers/CLAUDE.md"
  diff <(emit GEMINI.md) "$REPO_ROOT/standards/agent-pointers/GEMINI.md"
  diff <(emit .github/copilot-instructions.md) "$REPO_ROOT/standards/agent-pointers/copilot-instructions.md"
}

@test "unknown baseline file is still rejected" {
  run emit NOTES.md
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown file"* ]]
}
