#!/usr/bin/env bats
# Tests for scripts/lib/agent-pointers.sh (#1738, Epic #1733).
#
# ap_classify decides whether the agent-pointer sweep may overwrite a repo's
# CLAUDE.md / GEMINI.md with the one-line `@AGENTS.md` pointer:
#   ABSENT          file missing or empty                   → safe to write
#   POINTER         exactly `@AGENTS.md` (CRLF / trailing   → already compliant
#                   newline tolerated)
#   REFERENCE_ONLY  only headings + lines that reference    → safe to replace
#                   AGENTS.md (no rules of its own)
#   HAS_CONTENT     anything else                           → must be migrated
#                                                             into AGENTS.md by hand

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"

setup() {
  # shellcheck source=../../../scripts/lib/agent-pointers.sh
  source "$REPO_ROOT/scripts/lib/agent-pointers.sh"
  F="$BATS_TEST_TMPDIR/file.md"
}

@test "missing file → ABSENT" {
  run ap_classify "$BATS_TEST_TMPDIR/nope.md"
  [ "$status" -eq 0 ]
  [ "$output" = "ABSENT" ]
}

@test "empty / whitespace-only file → ABSENT" {
  printf '\n  \n' > "$F"
  run ap_classify "$F"
  [ "$output" = "ABSENT" ]
}

@test "exact pointer with trailing newline → POINTER" {
  printf '@AGENTS.md\n' > "$F"
  run ap_classify "$F"
  [ "$output" = "POINTER" ]
}

@test "exact pointer without trailing newline → POINTER" {
  printf '@AGENTS.md' > "$F"
  run ap_classify "$F"
  [ "$output" = "POINTER" ]
}

@test "pointer with CRLF line ending → POINTER" {
  printf '@AGENTS.md\r\n' > "$F"
  run ap_classify "$F"
  [ "$output" = "POINTER" ]
}

@test "pointer plus a heading is not the bare pointer → REFERENCE_ONLY" {
  printf '# CLAUDE.md\n\n@AGENTS.md\n' > "$F"
  run ap_classify "$F"
  [ "$output" = "REFERENCE_ONLY" ]
}

@test "heading + 'See AGENTS.md' prose → REFERENCE_ONLY" {
  printf '# CLAUDE.md\n\nSee [AGENTS.md](AGENTS.md) for the rules that apply to all agents in this repository.\n' > "$F"
  run ap_classify "$F"
  [ "$output" = "REFERENCE_ONLY" ]
}

@test "wrapped reference sentence where every line names AGENTS.md → REFERENCE_ONLY" {
  printf '# Suite\n\nFollow the standards in [AGENTS.md](AGENTS.md) for\nevery rule that applies as set out in [AGENTS.md](AGENTS.md)\n' > "$F"
  run ap_classify "$F"
  [ "$output" = "REFERENCE_ONLY" ]
}

@test "a rule line without an AGENTS.md reference → HAS_CONTENT" {
  printf '@AGENTS.md\n\n## Key Rules\n\n1. TDD is mandatory\n' > "$F"
  run ap_classify "$F"
  [ "$output" = "HAS_CONTENT" ]
}

@test "a second import line → HAS_CONTENT (the import itself is content)" {
  printf '@AGENTS.md\n@docs/extra.md\n' > "$F"
  run ap_classify "$F"
  [ "$output" = "HAS_CONTENT" ]
}

@test "lower-case near miss @agents.md is not the pointer → HAS_CONTENT" {
  printf '@agents.md\n' > "$F"
  run ap_classify "$F"
  [ "$output" = "HAS_CONTENT" ]
}

@test "ap_is_pointer accepts only the exact pointer" {
  printf '@AGENTS.md\r\n' > "$F"
  run ap_is_pointer "$F"
  [ "$status" -eq 0 ]
  printf ' @AGENTS.md\n' > "$F"
  run ap_is_pointer "$F"
  [ "$status" -ne 0 ]
  printf '@AGENTS.md\n@AGENTS.md\n' > "$F"
  run ap_is_pointer "$F"
  [ "$status" -ne 0 ]
}

@test "a directive heading above the pointer → HAS_CONTENT" {
  printf '# Never deploy to production without approval\n@AGENTS.md\n' > "$F"
  run ap_classify "$F"
  [ "$output" = "HAS_CONTENT" ]
}
