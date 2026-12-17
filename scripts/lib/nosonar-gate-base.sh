#!/usr/bin/env bash
# nosonar-gate-base.sh — pure base-selection policy for the suppression-marker gate
# (#1669). Sourced by .github/workflows/nosonar-marker-gate-reusable.yml, which
# gathers the git facts and acts on the verdict; this function does no I/O.
#
# nosonar_gate_select_base EVENT PUSH_BEFORE BEFORE_REACHABLE HEAD1_REACHABLE
#   EVENT             github event name (push, pull_request, merge_group, ...)
#   PUSH_BEFORE       the push event's `before` SHA (may be empty)
#   BEFORE_REACHABLE  "true" when PUSH_BEFORE resolves to a commit in the checkout
#   HEAD1_REACHABLE   "true" when HEAD^1 resolves to a commit
# Prints one line: "<mode>|<detail>"
#   tree|<note>   check the whole tree
#   diff|<base>   check only lines added since <base>
#   fail|<error>  refuse to run
nosonar_gate_select_base() {
  local event="${1:-}" before="${2:-}" before_ok="${3:-false}" head1_ok="${4:-false}"
  local base="HEAD^1"
  if [[ "${event}" = "push" ]]; then
    if [[ -z "${before}" ]] || [[ "${before}" = "0000000000000000000000000000000000000000" ]]; then
      printf 'tree|Push has no previous tip; checking the whole tree.\n'
      return 0
    fi
    if [[ "${before_ok}" != "true" ]]; then
      # Falling back to HEAD^1 would check only the last commit of the push and
      # could report OK while an earlier commit added a bad marker.
      printf "fail|push 'before' SHA %s is not reachable; cannot check every commit in the pushed range.\n" "${before}"
      return 0
    fi
    base="${before}"
    printf 'diff|%s\n' "${base}"
    return 0
  fi
  if [[ "${head1_ok}" = "true" ]]; then
    printf 'diff|%s\n' "${base}"
  else
    printf 'tree|No parent commit to diff against; checking the whole tree.\n'
  fi
}
