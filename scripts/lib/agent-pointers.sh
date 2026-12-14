#!/usr/bin/env bash
# scripts/lib/agent-pointers.sh — pure classifier for harness pointer files
# (CLAUDE.md, GEMINI.md) under the one-line `@AGENTS.md` pointer rule
# (combsmith/.github#1738, Epic #1733).
#
# AGENTS.md (plus docs/) is the single shared source of agent instructions.
# CLAUDE.md and GEMINI.md must each be exactly the single line `@AGENTS.md`.
# The sweep (scripts/sync-agent-pointers.sh) uses ap_classify to decide whether
# a repo's existing file may be overwritten without losing rules:
#
#   ABSENT          missing, empty or whitespace-only     → safe to write
#   POINTER         exactly `@AGENTS.md` (one line; a     → already compliant
#                   trailing newline / CRLF is tolerated)
#   REFERENCE_ONLY  only Markdown headings and lines that → safe to replace: it
#                   reference AGENTS.md                     says nothing AGENTS.md
#                                                           does not
#   HAS_CONTENT     anything else                         → NOT safe: move the
#                                                           content into AGENTS.md
#                                                           or docs/ by hand first
#
# A line counts as a reference only when it names AGENTS.md, is not itself
# an `@` import of some other file, and adds nothing else: a second file or
# path, a conjunction, a comma/semicolon or a second sentence makes it content. A second `@…` import is content: replacing
# it would silently drop whatever that file loaded.
#
# No network, no side effects — sourceable from scripts and bats tests.
#
# shellcheck shell=bash

if [[ -n "${_AGENT_POINTERS_SOURCED:-}" ]]; then
  return 0 2>/dev/null || true
fi
_AGENT_POINTERS_SOURCED=1

AP_POINTER_LINE='@AGENTS.md'

# _ap_normalized <file> — print the file with CRs stripped and blank lines
# (including whitespace-only lines) removed.
_ap_normalized() {
  sed 's/\r$//' "$1" | grep -v '^[[:space:]]*$' || true
}

# ap_is_pointer <file> — exit 0 when <file> is exactly the one-line pointer.
# Tolerates a trailing newline and a CRLF line ending; nothing else (no leading
# whitespace, no blank lines, no second line).
ap_is_pointer() {
  local file="$1" lines
  [[ -f "$file" ]] || return 1
  # Strip only a line-ending CR (CRLF); an interior CR is malformed content.
  mapfile -t lines < <(sed 's/\r$//' "$file")
  [[ "${#lines[@]}" -eq 1 && "${lines[0]}" == "$AP_POINTER_LINE" ]]
}

# ap_classify <file> — print ABSENT | POINTER | REFERENCE_ONLY | HAS_CONTENT.
ap_classify() {
  local file="$1" lines line rest heading
  if [[ ! -f "$file" ]]; then
    echo "ABSENT"; return 0
  fi
  lines="$(_ap_normalized "$file")"
  if [[ -z "$lines" ]]; then
    echo "ABSENT"; return 0
  fi
  if ap_is_pointer "$file"; then
    echo "POINTER"; return 0
  fi
  while IFS= read -r line; do
    # Markdown heading — a plain title carries no rule, but a heading phrased
    # as a directive (e.g. "# Never deploy without approval") is content.
    if [[ "$line" =~ ^[[:space:]]*#{1,6}([[:space:]]|$) ]]; then
      heading="${line,,}"; heading="${heading//use of/}"
      if [[ "$heading" =~ (^|[^a-z])(never|always|must|should|shall|do[[:space:]]+not|don\'t|dont|require[sd]?|without|only|avoid|ensure|forbidden|prohibited|mandatory|no|use|run|prefer|before|after)([^a-z]|$) ]]; then
        echo "HAS_CONTENT"; return 0
      fi
      continue
    fi
    # The bare pointer import (e.g. a pointer under a heading).
    [[ "$line" == "$AP_POINTER_LINE" ]] && continue
    # Any other @-import is content.
    [[ "$line" =~ ^[[:space:]]*@ ]] && { echo "HAS_CONTENT"; return 0; }
    # Prose that points at AGENTS.md — but only when it is nothing more. A line
    # that also names another file/path, chains clauses, or holds several
    # sentences may carry an instruction AGENTS.md lacks, so it is content.
    if [[ "$line" == *"AGENTS.md"* ]]; then
      rest="${line//AGENTS.md/}"
      if [[ "$rest" =~ [A-Za-z0-9_-]+\.[A-Za-z]{2,5}([^A-Za-z]|$) \
         || "$rest" == */* || "$rest" == *@* || "$rest" == *\;* \
         || "$rest" == *" and "* || "$rest" == *","* \
         || "$rest" =~ [.!?][[:space:]]+[A-Za-z] ]]; then
        echo "HAS_CONTENT"; return 0
      fi
      continue
    fi
    echo "HAS_CONTENT"; return 0
  done <<< "$lines"
  echo "REFERENCE_ONLY"
}
