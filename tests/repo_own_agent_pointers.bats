#!/usr/bin/env bats
# Regression guard: combsmith/.github's own agent instruction files use the
# pointer form (#1746, part of #1733).
#
# This repository publishes the pointer standard (standards/agent-standards.md)
# and the instruction-hygiene check (#1735), so it must pass both itself:
#   - CLAUDE.md and GEMINI.md are exactly `@AGENTS.md`.
#   - .github/copilot-instructions.md is the canonical pointer from
#     standards/agent-pointers/, under 2 KB.
#   - The rules the old CLAUDE.md held now live in AGENTS.md.
#
# Pure: reads files in the checkout only.

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
}

@test "repo-own-pointers: CLAUDE.md is exactly @AGENTS.md" {
  [ "$(cat "$REPO_ROOT/CLAUDE.md")" = "@AGENTS.md" ]
  cmp -s "$REPO_ROOT/CLAUDE.md" "$REPO_ROOT/standards/agent-pointers/CLAUDE.md"
}

@test "repo-own-pointers: GEMINI.md is exactly @AGENTS.md" {
  [ -f "$REPO_ROOT/GEMINI.md" ]
  cmp -s "$REPO_ROOT/GEMINI.md" "$REPO_ROOT/standards/agent-pointers/GEMINI.md"
}

@test "repo-own-pointers: copilot-instructions.md is the canonical pointer under 2 KB" {
  local file="$REPO_ROOT/.github/copilot-instructions.md"
  cmp -s "$file" "$REPO_ROOT/standards/agent-pointers/copilot-instructions.md"
  [ "$(wc -c < "$file")" -lt 2048 ]
}

@test "repo-own-pointers: instruction-hygiene passes in enforce mode with no warnings" {
  run bash "$REPO_ROOT/scripts/check-instruction-hygiene.sh" --mode enforce --root "$REPO_ROOT"
  echo "$output"
  [ "$status" -eq 0 ]
  grep -qF 'instruction-hygiene: OK (0 warning(s), mode=enforce)' <<<"$output"
}

@test "repo-own-pointers: AGENTS.md keeps the rules the old CLAUDE.md held" {
  local agents="$REPO_ROOT/AGENTS.md"
  grep -qF '## This repository (`combsmith/.github`)' "$agents"
  grep -qF 'standards/workflows/' "$agents"
  grep -qiF 'verbatim' "$agents"
  grep -qF 'never guess' "$agents"
  grep -qF 'standards/ci-standards.md' "$agents"
  grep -qF '`profile/`' "$agents"
  grep -qF '`scripts/`' "$agents"
}
