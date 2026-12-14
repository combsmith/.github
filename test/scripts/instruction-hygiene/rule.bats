#!/usr/bin/env bats
# Tests for scripts/lib/instruction-hygiene.sh (#1735), the pure rule behind the
# instruction-hygiene check (standards/agent-standards.md, #1734).
bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"

setup() {
  # shellcheck source=../../../scripts/lib/instruction-hygiene.sh
  . "$REPO_ROOT/scripts/lib/instruction-hygiene.sh"
  F="$BATS_TEST_TMPDIR/CLAUDE.md"
}

# --- Pointer verdicts ---

@test "pointer: exactly @AGENTS.md with no newline is ok" {
  printf '@AGENTS.md' > "$F"
  run instruction_hygiene_pointer_verdict "$F"
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

@test "pointer: @AGENTS.md with one trailing LF is ok" {
  printf '@AGENTS.md\n' > "$F"
  run instruction_hygiene_pointer_verdict "$F"
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

@test "pointer: a CRLF line ending fails and says so" {
  printf '@AGENTS.md\r\n' > "$F"
  run instruction_hygiene_pointer_verdict "$F"
  [ "$status" -eq 1 ]
  [[ "$output" == *"CRLF"* ]]
}

@test "pointer: a lone trailing CR fails" {
  printf '@AGENTS.md\r' > "$F"
  run instruction_hygiene_pointer_verdict "$F"
  [ "$status" -eq 1 ]
  [[ "$output" == *"CR"* ]]
}

@test "pointer: two trailing newlines fail" {
  printf '@AGENTS.md\n\n' > "$F"
  run instruction_hygiene_pointer_verdict "$F"
  [ "$status" -eq 1 ]
  [[ "$output" == *"one line"* ]]
}

@test "pointer: trailing whitespace fails" {
  printf '@AGENTS.md \n' > "$F"
  run instruction_hygiene_pointer_verdict "$F"
  [ "$status" -eq 1 ]
}

@test "pointer: leading whitespace fails" {
  printf ' @AGENTS.md\n' > "$F"
  run instruction_hygiene_pointer_verdict "$F"
  [ "$status" -eq 1 ]
}

@test "pointer: a byte-order mark fails and says so" {
  printf '\357\273\277@AGENTS.md\n' > "$F"
  run instruction_hygiene_pointer_verdict "$F"
  [ "$status" -eq 1 ]
  [[ "$output" == *"byte-order mark"* ]]
}

@test "pointer: an empty file fails and says so" {
  : > "$F"
  run instruction_hygiene_pointer_verdict "$F"
  [ "$status" -eq 1 ]
  [[ "$output" == *"empty"* ]]
}

@test "pointer: extra content after the pointer fails" {
  printf '@AGENTS.md\n\n## Project notes\nUse pnpm.\n' > "$F"
  run instruction_hygiene_pointer_verdict "$F"
  [ "$status" -eq 1 ]
  [[ "$output" == *"one line"* ]]
}

@test "pointer: a file that only mentions AGENTS.md fails" {
  printf 'See AGENTS.md for all instructions.\n' > "$F"
  run instruction_hygiene_pointer_verdict "$F"
  [ "$status" -eq 1 ]
}

@test "pointer: a different import target fails" {
  printf '@docs/AGENTS.md\n' > "$F"
  run instruction_hygiene_pointer_verdict "$F"
  [ "$status" -eq 1 ]
}

@test "pointer: lowercase target fails" {
  printf '@agents.md\n' > "$F"
  run instruction_hygiene_pointer_verdict "$F"
  [ "$status" -eq 1 ]
}

@test "pointer: a NUL byte after the pointer fails" {
  printf '@AGENTS.md\000' > "$F"
  run instruction_hygiene_pointer_verdict "$F"
  [ "$status" -eq 1 ]
}

@test "pointer: a missing file is an error, not ok" {
  run instruction_hygiene_pointer_verdict "$BATS_TEST_TMPDIR/nope.md"
  [ "$status" -eq 2 ]
  [[ "$output" == *"not a readable file"* ]]
}

@test "pointer: a directory is an error, not ok" {
  mkdir "$BATS_TEST_TMPDIR/dir.md"
  run instruction_hygiene_pointer_verdict "$BATS_TEST_TMPDIR/dir.md"
  [ "$status" -eq 2 ]
}

# --- Size verdicts (thresholds are inclusive: "at or above") ---

@test "size: below the warn line is ok" {
  run instruction_hygiene_size_verdict 16383 16384 32768
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

@test "size: exactly the warn line warns" {
  run instruction_hygiene_size_verdict 16384 16384 32768
  [ "$output" = "warn" ]
}

@test "size: one byte under the error line warns" {
  run instruction_hygiene_size_verdict 32767 16384 32768
  [ "$output" = "warn" ]
}

@test "size: exactly the error line is an error" {
  run instruction_hygiene_size_verdict 32768 16384 32768
  [ "$output" = "error" ]
}

@test "size: zero bytes is ok" {
  run instruction_hygiene_size_verdict 0 2048 4096
  [ "$output" = "ok" ]
}

@test "size: a non-numeric size is rejected" {
  run instruction_hygiene_size_verdict abc 2048 4096
  [ "$status" -eq 2 ]
}

@test "size: limits match the standard" {
  [ "$INSTRUCTION_HYGIENE_AGENTS_WARN" -eq 16384 ]
  [ "$INSTRUCTION_HYGIENE_AGENTS_ERROR" -eq 32768 ]
  [ "$INSTRUCTION_HYGIENE_COPILOT_WARN" -eq 2048 ]
  [ "$INSTRUCTION_HYGIENE_COPILOT_ERROR" -eq 4096 ]
}
