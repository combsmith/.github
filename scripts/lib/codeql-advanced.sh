# shellcheck shell=bash
# scripts/lib/codeql-advanced.sh — repos approved for advanced CodeQL setup
#
# The org standard is GitHub-managed CodeQL default setup, with no per-repo
# workflow file (standards/ci-standards.md §2). This library holds the list of
# repos approved to run a `.github/workflows/codeql.yml` instead, and the
# predicates its consumers use to read it:
#
#   scripts/apply-repo-settings.sh       — must NOT re-enable default setup on a
#                                          listed repo (GitHub rejects the advanced
#                                          upload while default setup is enabled).
#   scripts/compliance-audit.sh          — must NOT flag a listed repo's codeql.yml
#                                          as drift, and instead checks the workflow
#                                          is present and, for a stub consumer,
#                                          that it pins the org stub's channel.
#   scripts/deploy-standard-workflows.sh — deploys the org-standard stub
#                                          (standards/workflows/codeql.yml) to the
#                                          stub consumers only (#1696).
#   scripts/bootstrap-new-repo.sh        — opens a PR adding a new repo that
#                                          inherits the stub from repo-template to
#                                          this list, and switches its CodeQL
#                                          default setup off (#1701).
#   scripts/apply-rulesets.sh            — applies code-quality-codeql-reusable
#                                          instead of code-quality to the repos in
#                                          CODEQL_REUSABLE_RULESET_REPOS (#1706).
#
# One list, so the applier, the sweep and the audit cannot disagree about a repo.
#
# Two kinds of listed repo:
#   - stub consumers run the org-standard caller stub, which calls
#     .github/workflows/codeql-reusable.yml (security-extended, with the
#     first-party `actions/unpinned-tag` exception);
#   - CODEQL_INLINE_WORKFLOW_REPOS keep a workflow of their own (the merge-queue
#     meta-repos), and are never sent the stub.
#
# Adding a repo: each entry needs a reason default setup cannot serve, recorded
# in the "Escape hatch" table of standards/ci-standards.md §2 (and, for an
# inline repo, in the header of its codeql.yml). A stub consumer is cut over in
# this order: list it here, disable its default setup, then let the sweep open
# the stub PR (standards/ci-standards.md §2, "Cutover order matters").
#
# This library is `set -euo pipefail`-safe and does not call `set` itself.

# Bare repo names (no org prefix), matching how the consumers name repos.
#   .github          — adopting a merge queue; `CodeQL` is a required check and
#                      default setup cannot report on `merge_group`.
#   .github-private  — merge queue enabled 2026-10-09, same reason.
#   worldchest, broodminder-data, repo-template, incubator,
#   empower-personal-dashboard
#                    — security-extended suite (#1696). Default setup cannot
#                      take the first-party `actions/unpinned-tag` exception,
#                      so every PR that adds or changes a channel-pinned stub
#                      is blocked by the code_scanning rule.
CODEQL_ADVANCED_EXCEPTIONS=(
  ".github"
  ".github-private"
  "worldchest"
  "broodminder-data"
  "repo-template"
  "incubator"
  "empower-personal-dashboard"
)

# Listed repos that keep their own inline codeql.yml (the merge-queue
# meta-repos: they self-manage their workflows and are skipped by the sweep).
CODEQL_INLINE_WORKFLOW_REPOS=(".github" ".github-private")

# The org-standard stub, as named in standards/workflows/.
CODEQL_STUB_WORKFLOW="codeql.yml"

# There is no separate code-security configuration for listed repos: the org
# default configuration allows advanced setup
# (code_scanning_options.allow_advanced), and each listed repo has default setup
# switched off per repo (standards/advanced-security.md § CodeQL advanced-setup
# repos). compliance-audit.sh flags a listed repo whose attached configuration
# does not allow advanced setup.

# Stub consumers whose required CodeQL check is `CodeQL / CodeQL` (#1706).
# The stub runs the gate inside a reusable workflow, so GitHub reports it as
# `<caller job> / <reusable job>`, not as the `CodeQL` that code-quality
# requires. A listed repo gets the ruleset CODEQL_REUSABLE_RULESET_NAME
# (standards/rulesets/code-quality-codeql-reusable.json) instead of
# code-quality. apply-rulesets.sh applies one or the other, never both, and
# --org excludes these repos from the org code-quality ruleset.
#
# Every entry must also be a stub consumer (codeql_uses_org_stub). Add a repo in
# this order (standards/ci-standards.md §2, "Adopting the reusable"): list it
# here, apply the rulesets, then set its default setup to `not-configured` and
# merge the stub PR. Listing a repo that does not run the stub would block
# every merge there: nothing reports `CodeQL / CodeQL`.
CODEQL_REUSABLE_RULESET_REPOS=()

# The ruleset name those repos get, in place of code-quality. Read by the
# sourcing scripts (apply-rulesets.sh, compliance-audit.sh).
# shellcheck disable=SC2034
CODEQL_REUSABLE_RULESET_NAME="code-quality-codeql-reusable"

# codeql_advanced_exception <repo>
#   Returns 0 when <repo> is approved for advanced CodeQL setup, 1 otherwise.
codeql_advanced_exception() {
  local repo="$1" exception
  for exception in "${CODEQL_ADVANCED_EXCEPTIONS[@]}"; do
    [[ "$repo" == "$exception" ]] && return 0
  done
  return 1
}

# codeql_uses_org_stub <repo>
#   Returns 0 when <repo> (bare or org-qualified) is listed and runs the
#   org-standard stub, i.e. is not one of CODEQL_INLINE_WORKFLOW_REPOS.
codeql_uses_org_stub() {
  local repo="${1##*/}" inline
  codeql_advanced_exception "$repo" || return 1
  for inline in "${CODEQL_INLINE_WORKFLOW_REPOS[@]}"; do
    [[ "$repo" == "$inline" ]] && return 1
  done
  return 0
}

# codeql_stub_applies <workflow> <repo>
#   Returns 1 only when <workflow> is the org CodeQL stub and <repo> does not
#   consume it; 0 for every other workflow. The sweep and the audit use it to
#   keep the stub off repos still on default setup and off the inline repos.
codeql_stub_applies() {
  [[ "$1" != "$CODEQL_STUB_WORKFLOW" ]] && return 0
  codeql_uses_org_stub "$2"
}

# codeql_reusable_ruleset <repo>
#   Returns 0 when <repo> (bare, or qualified with the policy org $ORG) is in
#   CODEQL_REUSABLE_RULESET_REPOS, i.e. gets CODEQL_REUSABLE_RULESET_NAME
#   instead of code-quality; 1 otherwise.
codeql_reusable_ruleset() {
  local full="${1,,}" repo owner listed policy_org="${ORG:-combsmith}"
  repo="${full##*/}"
  [[ -n "$repo" ]] || return 1
  # An owner-qualified name only counts when the owner is the policy org: a
  # same-named repo under another owner is not on the list. GitHub treats owner
  # and repo names case-insensitively, so both sides are lower-cased.
  if [[ "$full" == */* ]]; then
    owner="${full%%/*}"
    [[ "$owner" == "${policy_org,,}" ]] || return 1
  fi
  for listed in "${CODEQL_REUSABLE_RULESET_REPOS[@]}"; do
    [[ "$repo" == "${listed,,}" ]] && return 0
  done
  return 1
}
