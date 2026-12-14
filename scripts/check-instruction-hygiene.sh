#!/usr/bin/env bash
set -euo pipefail
# check-instruction-hygiene.sh — the instruction-hygiene check (#1735).
#
# Usage: check-instruction-hygiene.sh [--mode warn|enforce] [--root DIR]
#
# Checks the agent instruction files at the root of DIR (default: the current
# directory) against standards/agent-standards.md (#1734):
#
#   - AGENTS.md must exist.                                  always fails
#   - CLAUDE.md and GEMINI.md, if present, must be exactly   always fails
#     `@AGENTS.md` with at most one trailing LF.
#   - AGENTS.md (warn 16 KB / error 32 KB) and               warn or fail,
#     .github/copilot-instructions.md (warn 2 KB / error     per --mode
#     4 KB) must stay within the size limits.
#
# --mode warn (the default) reports a size over the error line as a warning, so
# the check can roll out before existing files are trimmed. --mode enforce fails
# on it. Under GitHub Actions, findings are emitted as ::error/::warning
# annotations.
#
# Exit: 0 clean or warnings only, 1 a failing finding, 2 usage error.
# The rule lives in scripts/lib/instruction-hygiene.sh.
# Tests: test/scripts/instruction-hygiene/.

# shellcheck source=lib/instruction-hygiene.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/instruction-hygiene.sh"

usage() {
  echo "usage: $(basename "$0") [--mode warn|enforce] [--root DIR]" >&2
  exit 2
}

mode="warn"
root="."
while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --mode)
      [[ "$#" -ge 2 ]] || usage
      mode="$2"
      shift 2
      ;;
    --root)
      [[ "$#" -ge 2 ]] || usage
      root="$2"
      shift 2
      ;;
    -h | --help) usage ;;
    *) usage ;;
  esac
done

case "$mode" in
  warn | enforce) ;;
  *)
    echo "instruction-hygiene: --mode must be warn or enforce, got '${mode}'" >&2
    exit 2
    ;;
esac
# Anchor a relative root with ./ so cd cannot consult CDPATH (it would enter a
# different directory than the one validated) and a directory named "-" is not
# read as OLDPWD.
[[ "$root" == /* ]] || root="./${root}"
if [[ ! -d "$root" ]]; then
  echo "instruction-hygiene: --root '${root}' is not a directory" >&2
  exit 2
fi
cd -- "$root"

failures=0
warnings=0

# report LEVEL FILE MESSAGE — LEVEL is error or warning.
report() {
  local level="$1" file="$2" message="$3"
  if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
    echo "::${level} file=${file}::${file}: ${message}"
  elif [[ "$level" == "error" ]]; then
    echo "${level}: ${file}: ${message}" >&2
  else
    echo "${level}: ${file}: ${message}"
  fi
  if [[ "$level" = "error" ]]; then
    failures=$((failures + 1))
  else
    warnings=$((warnings + 1))
  fi
}

# AGENTS.md is the target of every pointer; without it the pointers load nothing.
if [[ ! -f AGENTS.md ]]; then
  report error AGENTS.md "AGENTS.md is missing; it is the single shared source of agent instructions"
fi

for pointer in CLAUDE.md GEMINI.md; do
  # -e, not -f: a directory or other non-file at the name is also a finding.
  [[ -e "$pointer" ]] || [[ -L "$pointer" ]] || continue
  if ! reason="$(instruction_hygiene_pointer_verdict "$pointer")"; then
    report error "$pointer" "$reason"
  fi
done

# check_size FILE WARN_AT ERROR_AT — applies the size limits to FILE if present.
check_size() {
  local file="$1" warn_at="$2" error_at="$3" bytes verdict
  [[ -f "$file" ]] || return 0
  bytes="$(wc -c < "$file" | tr -d '[:space:]')"
  verdict="$(instruction_hygiene_size_verdict "$bytes" "$warn_at" "$error_at")"
  case "$verdict" in
    ok) ;;
    warn)
      report warning "$file" "${bytes} bytes is at or above the ${warn_at}-byte warn line (error at ${error_at}); move detail to docs/"
      ;;
    error)
      if [[ "$mode" = "enforce" ]]; then
        report error "$file" "${bytes} bytes is at or above the ${error_at}-byte limit; move detail to docs/"
      else
        report warning "$file" "${bytes} bytes is at or above the ${error_at}-byte limit and will fail once this check runs in enforce mode; move detail to docs/"
      fi
      ;;
    *)
      echo "instruction-hygiene: unexpected size verdict for ${file}: ${verdict}" >&2
      exit 2
      ;;
  esac
}

check_size AGENTS.md "$INSTRUCTION_HYGIENE_AGENTS_WARN" "$INSTRUCTION_HYGIENE_AGENTS_ERROR"
check_size .github/copilot-instructions.md "$INSTRUCTION_HYGIENE_COPILOT_WARN" "$INSTRUCTION_HYGIENE_COPILOT_ERROR"

if [[ "$failures" -gt 0 ]]; then
  echo "instruction-hygiene: FAILED (${failures} error(s), ${warnings} warning(s), mode=${mode}). Standard: combsmith/.github standards/agent-standards.md" >&2
  exit 1
fi
echo "instruction-hygiene: OK (${warnings} warning(s), mode=${mode})"
