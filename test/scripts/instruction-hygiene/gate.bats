#!/usr/bin/env bats
# Tests for scripts/check-instruction-hygiene.sh (#1735), the instruction-hygiene
# gate. Pointer and missing-AGENTS.md failures always fail; size limits warn in
# `warn` mode and fail at the error line in `enforce` mode.
bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
GATE="$REPO_ROOT/scripts/check-instruction-hygiene.sh"

setup() {
  WORK="$(mktemp -d "$BATS_TEST_TMPDIR/repo.XXXXXX")"
  cd "$WORK"
  printf '# AGENTS.md\n\nSee combsmith/.github/AGENTS.md.\n' > AGENTS.md
  printf '@AGENTS.md\n' > CLAUDE.md
  unset GITHUB_ACTIONS
}

# fill FILE BYTES — writes a file of exactly BYTES bytes.
fill() { head -c "$2" /dev/zero | tr '\0' 'a' > "$1"; }

@test "pass: AGENTS.md plus a one-line CLAUDE.md" {
  run bash "$GATE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"instruction-hygiene: OK"* ]]
}

@test "pass: CLAUDE.md, GEMINI.md and copilot instructions all within limits" {
  printf '@AGENTS.md' > GEMINI.md
  mkdir -p .github && printf 'Read AGENTS.md.\n' > .github/copilot-instructions.md
  run bash "$GATE" --mode enforce
  [ "$status" -eq 0 ]
}

@test "pass: CLAUDE.md and GEMINI.md are optional for this check" {
  rm CLAUDE.md
  run bash "$GATE" --mode enforce
  [ "$status" -eq 0 ]
}

@test "--root checks another directory" {
  cd "$BATS_TEST_TMPDIR"
  run bash "$GATE" --root "$WORK"
  [ "$status" -eq 0 ]
}

@test "fail: CLAUDE.md with extra content, in warn mode too" {
  printf '@AGENTS.md\n\nUse pnpm.\n' > CLAUDE.md
  run bash "$GATE" --mode warn
  [ "$status" -eq 1 ]
  [[ "$output" == *"CLAUDE.md"*"one line"* ]]
}

@test "fail: GEMINI.md that is not the pointer" {
  printf '# Gemini\nRead AGENTS.md\n' > GEMINI.md
  run bash "$GATE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"GEMINI.md"* ]]
  [[ "$output" != *"CLAUDE.md:"* ]]
}

@test "fail: CRLF pointer line" {
  printf '@AGENTS.md\r\n' > CLAUDE.md
  run bash "$GATE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"CLAUDE.md"*"CRLF"* ]]
}

@test "fail: both pointers bad reports both" {
  printf 'x\n' > CLAUDE.md
  printf 'y\n' > GEMINI.md
  run bash "$GATE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"CLAUDE.md"* ]]
  [[ "$output" == *"GEMINI.md"* ]]
}

@test "fail: AGENTS.md missing" {
  rm AGENTS.md
  run bash "$GATE" --mode warn
  [ "$status" -eq 1 ]
  [[ "$output" == *"AGENTS.md is missing"* ]]
}

@test "fail: AGENTS.md is a directory" {
  rm AGENTS.md && mkdir AGENTS.md
  run bash "$GATE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"AGENTS.md is missing"* ]]
}

@test "fail: CLAUDE.md is a directory" {
  rm CLAUDE.md && mkdir CLAUDE.md
  run bash "$GATE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"CLAUDE.md"* ]]
}

@test "default mode is warn: oversize AGENTS.md warns, exit 0" {
  fill AGENTS.md 32768
  run bash "$GATE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning"*"AGENTS.md"*"32768"* ]]
  [[ "$output" == *"enforce"* ]]
}

@test "enforce: AGENTS.md at the error line fails" {
  fill AGENTS.md 32768
  run bash "$GATE" --mode enforce
  [ "$status" -eq 1 ]
  [[ "$output" == *"error"*"AGENTS.md"*"32768"* ]]
}

@test "enforce: AGENTS.md between warn and error lines warns, exit 0" {
  fill AGENTS.md 16384
  run bash "$GATE" --mode enforce
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning"*"AGENTS.md"*"16384"* ]]
}

@test "enforce: AGENTS.md just under the warn line is clean" {
  fill AGENTS.md 16383
  run bash "$GATE" --mode enforce
  [ "$status" -eq 0 ]
  [[ "$output" == *"OK (0 warning(s)"* ]]
  [[ "$output" != *"warning: AGENTS.md"* ]]
}

@test "enforce: copilot instructions at the error line fail" {
  mkdir -p .github && fill .github/copilot-instructions.md 4096
  run bash "$GATE" --mode enforce
  [ "$status" -eq 1 ]
  [[ "$output" == *".github/copilot-instructions.md"*"4096"* ]]
}

@test "warn: copilot instructions at the error line only warn" {
  mkdir -p .github && fill .github/copilot-instructions.md 4096
  run bash "$GATE" --mode warn
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning"*".github/copilot-instructions.md"* ]]
}

@test "enforce: copilot instructions at the warn line warn, exit 0" {
  mkdir -p .github && fill .github/copilot-instructions.md 2048
  run bash "$GATE" --mode enforce
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning"*".github/copilot-instructions.md"*"2048"* ]]
}

@test "GitHub Actions mode emits annotations" {
  printf 'x\n' > CLAUDE.md
  fill AGENTS.md 20000
  GITHUB_ACTIONS=true run bash "$GATE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"::error file=CLAUDE.md::"* ]]
  [[ "$output" == *"::warning file=AGENTS.md::"* ]]
}

@test "an unknown mode is a usage error" {
  run bash "$GATE" --mode strict
  [ "$status" -eq 2 ]
  [[ "$output" == *"warn or enforce"* ]]
}

@test "--mode with no value is a usage error" {
  run bash "$GATE" --mode
  [ "$status" -eq 2 ]
}

@test "an unknown argument is a usage error" {
  run bash "$GATE" --bogus
  [ "$status" -eq 2 ]
}

@test "a missing --root is a usage error" {
  run bash "$GATE" --root "$BATS_TEST_TMPDIR/nope"
  [ "$status" -eq 2 ]
}
