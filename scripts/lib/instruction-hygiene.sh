#!/usr/bin/env bash
# instruction-hygiene.sh — the pure rule behind the instruction-hygiene check
# (#1735). Source this file; it defines functions and constants only.
#
# Standard: standards/agent-standards.md → "CLAUDE.md and GEMINI.md: One-Line
# Pointers" and "Instruction Size Limits" (#1734).
#
# Deliberately no `set -euo pipefail`: a sourced library must not change the
# caller's shell options (the entrypoint sets them).
#
# Functions read only the file they are given; they make no network calls, write
# nothing, and never exit the caller. Tests: test/scripts/instruction-hygiene/.

# Size limits in bytes (1 KB = 1,024 bytes). Thresholds are inclusive: a file
# at or above a line gets that verdict.
# shellcheck disable=SC2034 # read by check-instruction-hygiene.sh and the tests
readonly INSTRUCTION_HYGIENE_AGENTS_WARN=16384
# shellcheck disable=SC2034
readonly INSTRUCTION_HYGIENE_AGENTS_ERROR=32768
# shellcheck disable=SC2034
readonly INSTRUCTION_HYGIENE_COPILOT_WARN=2048
# shellcheck disable=SC2034
readonly INSTRUCTION_HYGIENE_COPILOT_ERROR=4096

# _instruction_hygiene_equals FILE ESCAPED — true when FILE's bytes equal
# ESCAPED with its backslash escapes expanded (printf %b). Compared with cmp so
# NUL bytes count.
_instruction_hygiene_equals() {
  cmp -s -- "$1" <(printf '%b' "$2")
}

# _instruction_hygiene_inner_newlines FILE — prints how many LFs FILE has,
# not counting a single final LF.
_instruction_hygiene_inner_newlines() {
  local n
  n="$(tr -cd '\n' < "$1" | wc -c | tr -d '[:space:]')"
  if [[ "$n" -gt 0 ]] && [[ "$(tail -c 1 -- "$1" | od -An -tx1 | tr -d ' \n')" = "0a" ]]; then
    n=$((n - 1))
  fi
  echo "$n"
}

# instruction_hygiene_pointer_verdict FILE
# Prints `ok` and returns 0 when FILE is exactly `@AGENTS.md`, optionally
# followed by one LF. Otherwise prints the reason and returns 1. A CRLF line
# ending, a byte-order mark, and surrounding whitespace all fail, as the
# standard requires. Returns 2 when FILE is not a readable regular file.
instruction_hygiene_pointer_verdict() {
  local file="$1" size
  if [[ ! -f "$file" ]] || [[ ! -r "$file" ]]; then
    echo "not a readable file"
    return 2
  fi
  if _instruction_hygiene_equals "$file" '@AGENTS.md' \
    || _instruction_hygiene_equals "$file" '@AGENTS.md\n'; then
    echo "ok"
    return 0
  fi

  size="$(wc -c < "$file" | tr -d '[:space:]')"
  if [[ "$size" -eq 0 ]]; then
    echo "file is empty; it must be exactly '@AGENTS.md'"
  elif _instruction_hygiene_equals "$file" '@AGENTS.md\r\n'; then
    echo "has a CRLF line ending; it must be exactly '@AGENTS.md' with an optional LF"
  elif _instruction_hygiene_equals "$file" '@AGENTS.md\r'; then
    echo "has a trailing CR; it must be exactly '@AGENTS.md' with an optional LF"
  elif [[ "$(head -c 3 -- "$file" | od -An -tx1 | tr -d ' \n')" = "efbbbf" ]]; then
    echo "starts with a byte-order mark; it must be exactly '@AGENTS.md'"
  elif [[ "$(_instruction_hygiene_inner_newlines "$file")" -gt 0 ]]; then
    echo "must be one line, exactly '@AGENTS.md'; move other content to AGENTS.md or docs/"
  else
    echo "must be exactly '@AGENTS.md' on one line"
  fi
  return 1
}

# instruction_hygiene_size_verdict BYTES WARN_AT ERROR_AT
# Prints `ok`, `warn` or `error`. Returns 2 (and prints a reason) when any
# argument is not a non-negative integer.
instruction_hygiene_size_verdict() {
  local bytes="$1" warn_at="$2" error_at="$3" n
  for n in "$bytes" "$warn_at" "$error_at"; do
    case "$n" in
      '' | *[!0-9]*)
        echo "not a byte count: '${n}'"
        return 2
        ;;
    esac
  done
  if [[ "$bytes" -ge "$error_at" ]]; then
    echo "error"
  elif [[ "$bytes" -ge "$warn_at" ]]; then
    echo "warn"
  else
    echo "ok"
  fi
}
