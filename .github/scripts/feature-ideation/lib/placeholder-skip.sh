#!/usr/bin/env bash
# placeholder-skip.sh — pure decision: should a feature-ideation run skip
# because project_context is still the seed placeholder (#1721)?
#
# Source this file; it has no side effects and makes no external calls.
#
#   fi_placeholder_skip <event_name> <project_context>
#     prints "true" for a `schedule` run whose project_context still holds the
#     `TODO: Replace this` seed placeholder, otherwise "false". A manual
#     dispatch never skips, so the analyze validate step still fails it fast.

fi_placeholder_skip() {
  local event="${1:-}" context="${2:-}"
  # A here-string, not `printf | grep -q`: under pipefail an early grep exit
  # can SIGPIPE printf and turn a match into a miss.
  if [ "$event" = "schedule" ] && grep -q 'TODO: Replace this' <<< "$context"; then
    echo true
  else
    echo false
  fi
}
