# shellcheck shell=bash
# scripts/lib/codeql-advanced.sh — which repos run the org CodeQL stub
#
# The org standard is the thin caller stub standards/workflows/codeql.yml, which
# calls .github/workflows/codeql-reusable.yml (security-extended, the owner-wide
# `combsmith` model-pack exception to `actions/unpinned-tag`, merge_group), with
# code-scanning default setup `not-configured` (standards/ci-standards.md §2,
# #1690). This library holds the lists and the predicates that read them:
#
#   CODEQL_ADVANCED_EXCEPTIONS — repos CUT OVER to a codeql.yml (the stub, or
#       an inline workflow for the merge-queue meta-repos). The name dates from
#       when advanced setup was the exception; it is kept because
#       bootstrap-new-repo.sh edits this array by name. Repos are added ring by
#       ring as they are cut over (ci-standards.md §2, "Rollout rings").
#   Any other repo is PENDING the stub (codeql_pending_stub): off the standard
#       until it is cut over.
#
# There is no opt-down to default setup (#1795). The required `CodeQL` check
# in the org code-quality rulesets is bound to the GitHub Actions app
# (integration_id 15368, #1793); default setup posts `CodeQL` from GitHub
# Advanced Security, so a repo on default setup alone cannot merge.
#
# Consumers:
#   scripts/apply-repo-settings.sh       — never enables default setup on a
#                                          cut-over repo, nor on a pending repo
#                                          that already ships codeql.yml (GitHub
#                                          rejects the stub's upload while default
#                                          setup is enabled); keeps it as the
#                                          interim floor on a pending repo without
#                                          one and says how to cut over.
#   scripts/compliance-audit.sh          — cut-over repo: codeql.yml present,
#                                          default setup off, stub pinned to its
#                                          ring channel. Pending repo: a missing
#                                          stub and default setup still on are
#                                          findings (a missing stub is an error:
#                                          the repo cannot merge); a codeql.yml is
#                                          not drift.
#   scripts/deploy-standard-workflows.sh — deploys the stub to cut-over stub
#                                          consumers only (#1696).
#   scripts/bootstrap-new-repo.sh        — opens a PR adding a new repo that
#                                          inherits the stub from repo-template to
#                                          CODEQL_ADVANCED_EXCEPTIONS, and switches
#                                          its default setup off (#1701).
#   scripts/apply-rulesets.sh            — applies code-quality-codeql-reusable
#                                          instead of code-quality to the repos in
#                                          CODEQL_REUSABLE_RULESET_REPOS (#1706).
#
# One set of lists, so the applier, the sweep and the audit cannot disagree
# about a repo.
#
# Two kinds of cut-over repo:
#   - stub consumers run the org-standard caller stub;
#   - CODEQL_INLINE_WORKFLOW_REPOS keep a workflow of their own (the merge-queue
#     meta-repos), and are never sent the stub.
#
# Cutting a repo over: list it here and in the "Cut-over repos" table of
# standards/ci-standards.md §2, then disable its default setup, then let the
# sweep open the stub PR (ci-standards.md §2, "Cutover order matters").
#
# This library is `set -euo pipefail`-safe and does not call `set` itself.

# Bare repo names (no org prefix), matching how the consumers name repos.
#   .github          — merge queue; inline codeql.yml (reports on merge_group).
#   .github-private  — merge queue enabled 2026-10-09, same reason.
#   worldchest, broodminder-data, repo-template, incubator,
#   empower-personal-dashboard
#                    — ring 1 of the rollout: the repos already on the
#                      security-extended suite (#1696). broodminder-data ran
#                      the pilot (broodminder-data#272).
#   broodly, TalkTerm, organizerbot (renamed from google-app-scripts)
#                    — ring 2: the `default`-suite repos with JS/TS (#1758).
#                      Listed so the sweep deploys the stub; not yet in
#                      CODEQL_REUSABLE_RULESET_REPOS (see below).
#   bmad-bgreat-suite, ContentTwin, markets
#                    — ring 3 (final): the remaining repos (#1766). Listed so
#                      the sweep deploys the stub; also in
#                      CODEQL_REUSABLE_RULESET_REPOS (#1769). The `*-ghsa-*` advisory
#                      forks and the `software-factory*` repos are out of scope.
#   prettypleaseprint
#                    — public fork, cut over when it joined the org; its stub PR is
#                      prettypleaseprint#2.
#   prettypleaseprint-next
#                    — the new working repository for prettypleaseprint; carries
#                      the stub on `main` since it was created.
CODEQL_ADVANCED_EXCEPTIONS=(
  ".github"
  ".github-private"
  "worldchest"
  "broodminder-data"
  "repo-template"
  "incubator"
  "empower-personal-dashboard"
  "broodly"
  "TalkTerm"
  "organizerbot"
  "bmad-bgreat-suite"
  "ContentTwin"
  "markets"
  "spendcomb"
  "cloudalbumsync"
  "ledgercomb"
  "prettypleaseprint"
  "prettypleaseprint-next"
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
#   broodminder-data — the pilot (broodminder-data#272, closed 2026-12-14); its
#                      stub already reports `CodeQL / CodeQL` (#1690).
#   worldchest, incubator, empower-personal-dashboard, repo-template — the rest
#                      of ring 1 (#1752). On 2026-12-15 their default-branch
#                      stubs named the caller job `CodeQL` and their runs
#                      reported `CodeQL / CodeQL`.
#   broodly, TalkTerm, organizerbot (formerly google-app-scripts) — ring 2 (#1762). On 2026-12-16
#                      default setup was `not-configured`, their named stubs
#                      were merged (broodly#724, TalkTerm#622,
#                      google-app-scripts#753) and their default-branch runs
#                      reported `CodeQL / CodeQL`.
#   bmad-bgreat-suite, ContentTwin, markets — ring 3, the final ring (#1769).
#                      On 2026-12-16 default setup was `not-configured`, their
#                      named stubs were merged (bmad-bgreat-suite#553,
#                      ContentTwin#546, markets#579) and their default-branch
#                      runs reported `CodeQL / CodeQL`.
#   prettypleaseprint — on 2026-12-28 default setup was `not-configured` and its
#                      stub PR (prettypleaseprint#2) reported `CodeQL / CodeQL`.
#                      Listed before that PR merges, which is the order above.
#   prettypleaseprint-next — the new working repository. On 2027-01-01 default
#                      setup was `not-configured`, the stub was on `main`, and
#                      its first pull requests (prettypleaseprint-next#1,
#                      prettypleaseprint-next#2) reported `CodeQL / CodeQL`.
CODEQL_REUSABLE_RULESET_REPOS=(
  "broodminder-data"
  "worldchest"
  "incubator"
  "empower-personal-dashboard"
  "repo-template"
  "broodly"
  "TalkTerm"
  "organizerbot"
  "bmad-bgreat-suite"
  "ContentTwin"
  "markets"
  "cloudalbumsync"
  "ledgercomb"
  "prettypleaseprint"
  "prettypleaseprint-next"
)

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

# codeql_pending_stub <repo>
#   Returns 0 when <repo> (bare or org-qualified) is not cut over
#   (CODEQL_ADVANCED_EXCEPTIONS): the standard says it runs the stub, and it is
#   waiting for its cutover. There is no other state (#1795).
codeql_pending_stub() {
  local repo="${1##*/}"
  [[ -n "$repo" ]] || return 1
  codeql_advanced_exception "$repo" && return 1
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
