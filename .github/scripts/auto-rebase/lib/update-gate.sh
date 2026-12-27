#!/usr/bin/env bash
# Update gate for the auto-rebase reusable workflow (issue #1272).
#
# Pure decision (no external calls, no sleeps): decides whether a PR that is
# BEHIND its base should actually be updated.
# Being merely behind blocks nothing unless the base branch's effective rules
# require branches to be up to date (strict required status checks — from
# rulesets or classic protection). A PR's own merge-queue membership and
# auto-merge are deliberately NOT conditions: with the strict policy off, being
# behind does not stop a PR entering the queue, and the queue builds its own
# merge commit.
#
# A conflicting PR is still attempted so the reusable's existing conflict
# notice → dev-lead recovery path fires.
#
# Fail safe. Anything that cannot be read fails safe to the pre-gate behaviour
# (update) and says so — EXCEPT when the base branch requires a merge queue
# (merge-queue ADR §4.4). There the queue, not this workflow, tests each PR
# against the latest base, so an update is only churn: unreadable strict rules
# are decided as strict-off, and mergeability still unknown after polling skips
# with a warning instead of updating. A conflicting PR is still attempted.
# Whether the base requires a queue is consulted only on those two paths.
#
# Facts are gathered by lib/gate-facts.sh (the I/O glue).
#
# Tested by test/workflows/auto-rebase/update-gate.bats.
# Contract: see .github/scripts/auto-rebase/README.md

# auto_rebase_gate_decide STRICT MERGEABLE [QUEUE]
#   Pure decision. STRICT is true|false|unknown; QUEUE (default unknown) is
#   true when the base branch requires a merge queue. Prints the reason and
#   returns:
#     0  update (strict is required, the PR conflicts, or the gate could not be
#        evaluated and the base has no known queue — fail safe to the pre-gate
#        behaviour). While the queue is still unknown and mergeability is not
#        computed, the verdict is 3 so later polls can read the queue.
#     1  skip (strict up-to-date not required)
#     2  skip and warn (strict unreadable, but the base requires a merge queue)
#     3  undecided: mergeability is not yet computed
auto_rebase_gate_decide() {
  local strict="$1" mergeable="$2" queue="${3:-unknown}"

  if [[ "$strict" == "true" ]]; then
    echo "base branch rules require branches to be up to date"
    return 0
  fi
  if [[ "$strict" != "false" && "$queue" != "true" ]]; then
    # Queue unknown: a later poll may still read it, so keep polling while
    # mergeability is uncomputed; the exhausted verdict then updates as before.
    if [[ "$queue" == "unknown" && "$mergeable" != "MERGEABLE" && "$mergeable" != "CONFLICTING" ]]; then
      echo "mergeability not yet computed"
      return 3
    fi
    echo "could not evaluate (base branch rules unreadable) — updating as before"
    return 0
  fi
  case "$mergeable" in
    CONFLICTING)
      echo "merge conflict — attempting so the conflict notice is posted"
      return 0
      ;;
    MERGEABLE)
      if [[ "$strict" == "false" ]]; then
        echo "none applied (strict up-to-date not required)"
        return 1
      fi
      echo "could not evaluate (base branch rules unreadable); the base requires a merge queue — skipping"
      return 2
      ;;
    *)
      echo "mergeability not yet computed"
      return 3
      ;;
  esac
}

# auto_rebase_queue_combine A B
#   Pure. Combines two readings of "the base requires a merge queue"
#   (true|false|unknown): true if either is true, false if both are false,
#   otherwise unknown.
auto_rebase_queue_combine() {
  if [[ "$1" == "true" || "$2" == "true" ]]; then
    echo true
  elif [[ "$1" == "false" && "$2" == "false" ]]; then
    echo false
  else
    echo unknown
  fi
}

# auto_rebase_gate_polls_exhausted QUEUE POLLS
#   Pure. The verdict once mergeability is still unknown after POLLS checks:
#   skip and warn (2) when the base requires a merge queue, otherwise update as
#   before (0). Prints the reason.
auto_rebase_gate_polls_exhausted() {
  local queue="$1" polls="$2"
  if [[ "$queue" == "true" ]]; then
    echo "could not evaluate (mergeability still unknown after ${polls} checks); the base requires a merge queue — skipping"
    return 2
  fi
  echo "could not evaluate (mergeability still unknown after ${polls} checks) — updating as before"
  return 0
}
