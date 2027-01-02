#!/usr/bin/env bash
# compliance-audit.sh — Weekly org-wide compliance audit
#
# Checks every combsmith repository against the standards defined in:
#   standards/ci-standards.md
#   standards/dependabot-policy.md
#   standards/github-settings.md
#   standards/push-protection.md
#
# Outputs:
#   $REPORT_DIR/findings.json      — machine-readable findings
#   $REPORT_DIR/summary.md         — human-readable report
#   $REPORT_DIR/issue-counts.json  — issue management counts (added/existing/removed)
#
# Environment variables:
#   GH_TOKEN               — GitHub token with repo/org scope (required)
#   REPORT_DIR             — directory for output files (default: mktemp -d)
#   DRY_RUN                — set to "true" to skip issue creation (default: false)
#   CREATE_ISSUES          — set to "false" to skip issue creation (default: true)
#   COMPLIANCE_AUDIT_APPLY — set to "true" (or pass --apply) to actually mutate
#                            issue/label state (default: false → read-only)
#
# READ-ONLY BY DEFAULT (issue #1036, Defect 3): auditing is always safe to run,
# but this script also creates, comments on, and CLOSES issues across every repo
# in the org. Those mutations happen ONLY when explicitly enabled with the
# `--apply` flag or `COMPLIANCE_AUDIT_APPLY=true` (the value the compliance-audit
# workflow sets). Without it the script performs the read-only audit, prints the
# issue actions it WOULD take, and exits 0 — so an agent working on this code, or
# a maintainer inspecting output locally, cannot silently mutate production issue
# state. `DRY_RUN=true` additionally suppresses mutation even when apply is on.

set -euo pipefail

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
ORG="combsmith"
AUDIT_LABEL="compliance-audit"
AUDIT_LABEL_COLOR="7057ff"
AUDIT_LABEL_DESC="Automated compliance audit finding"
# Machine-owned label (issue #1036, AC1c). The audit CREATES and CLOSES only
# issues carrying this label; close_resolved_issues() keys on it, never on
# AUDIT_LABEL. This leaves `compliance-audit` free for people to apply for triage
# without arming the auto-closer. Do NOT hand-apply `compliance-finding`.
FINDING_LABEL="compliance-finding"
FINDING_LABEL_COLOR="5319e7"
FINDING_LABEL_DESC="Machine-owned: created and auto-closed by the compliance audit. Do not hand-apply."
# Stable machine-written marker embedded in every issue body this audit creates.
# close_resolved_issues() requires it (or the legacy generated-by footer) as
# evidence THIS TOOL created an issue before closing it (issue #1036, AC1b).
AUDIT_GENERATED_MARKER="<!-- compliance-audit:generated -->"
# dev-lead actor routing (issue #1093, decision #1037). Compliance findings about
# GitHub *configuration* — the `rulesets` category — are labelled
# DEV_LEAD_HANDS_OFF_LABEL instead of DEV_LEAD_LABEL: dev-lead cannot read or write
# ruleset state, so every dispatch against such a finding is wasted or harmful.
# hands-off removes the actor WITHOUT resolving the finding; the audit keeps
# creating, updating, and re-reporting it so it stays visible until
# apply-rulesets.sh reaches the fleet (#1045). Every other category keeps
# DEV_LEAD_LABEL. See category_actor_label().
DEV_LEAD_LABEL="dev-lead"
DEV_LEAD_LABEL_DESC="For dev-lead agent pickup"
DEV_LEAD_LABEL_COLOR="8B5CF6"
DEV_LEAD_HANDS_OFF_LABEL="dev-lead:hands-off"
DEV_LEAD_HANDS_OFF_DESC="Exclude from dev-lead agent automation"
# Grey — the persona opt-out label family colour (standards/github-settings.md
# "Derived family — persona opt-out labels"). apply-repo-settings.sh provisions
# this label from the persona manifest; the audit ensures it locally too so a
# finding issue can carry it on a repo the applier has not yet reconciled.
DEV_LEAD_HANDS_OFF_COLOR="ededed"
REPORT_DIR="${REPORT_DIR:-$(mktemp -d)}"
DRY_RUN="${DRY_RUN:-false}"
CREATE_ISSUES="${CREATE_ISSUES:-true}"
# Read-only by default (issue #1036, Defect 3 / AC4). Enabled by --apply (parsed
# in main) or COMPLIANCE_AUDIT_APPLY=true. See the script header.
APPLY="${COMPLIANCE_AUDIT_APPLY:-false}"

FINDINGS_FILE="$REPORT_DIR/findings.json"
SUMMARY_FILE="$REPORT_DIR/summary.md"
ISSUES_FILE="$REPORT_DIR/issues.json"
ISSUE_COUNTS_FILE="$REPORT_DIR/issue-counts.json"
# Repos whose checks actually RAN this execution (issue #1036, AC2). A repo not
# recorded here was skipped/unscanned, so close_resolved_issues() must not treat
# its empty findings set as "everything fixed".
AUDITED_REPOS_FILE="$REPORT_DIR/audited-repos.txt"
# Repos where closure-relevant checks could not complete (issue #1036, AC2 extension).
# If a repo had an inconclusive check (e.g. workflow list unreadable), it's recorded
# here and NOT marked audited, so close_resolved_issues() skips it.
INCONCLUSIVE_REPOS_FILE="$REPORT_DIR/inconclusive-repos.txt"
# Per-check variant: "<repo>\t<check-id glob>" lines (mark_checks_inconclusive).
# close_resolved_issues() keeps a matching issue open but still closes the rest.
INCONCLUSIVE_CHECKS_FILE="$REPORT_DIR/inconclusive-checks.tsv"
# Informational AGENTS.md structural-linter findings (issue #645, epic #642).
# These are kept OUT of FINDINGS_FILE on purpose: they open no issues, never
# join the umbrella, and never fail the run — Phase 3 ships structural
# validation informational-only (see docs/initiatives/agents-md-validation.md).
STRUCTURAL_FINDINGS_FILE="$REPORT_DIR/agents-md-structural.tsv"
# A non-empty marker file here means the structural linter did NOT complete for
# one or more repos this cycle (issue #647, AC #1). An incomplete linter leaves
# the findings accumulator empty, which would otherwise read as a CLEAN
# zero-finding cycle; this marker makes the summary mark the cycle INDETERMINATE
# instead, so a suppressed linter failure can never be recorded as clean.
STRUCTURAL_LINT_ERROR_FILE="$REPORT_DIR/agents-md-structural.err"
# Rule-set / promotion-gate reference the informational summary section links to.
AGENTS_MD_RULESET_DOC="docs/initiatives/agents-md-validation.md"
# Append-only, committed per-cycle log (issue #647, Phase 4). The audit summary
# records THIS cycle's structural finding count and points a maintainer here to
# log the false-positive determination durably — an editable summary issue alone
# could be silently rewritten to fake a "two clean cycles" claim.
AGENTS_MD_CYCLE_LOG="docs/initiatives/agents-md-validation-cycle-log.md"

# Issue management counters (incremented by create_issue_for_finding / close_resolved_issues)
ISSUES_ADDED=0
ISSUES_EXISTING=0
ISSUES_REMOVED=0
ISSUES_RETRIGGERED=0

REQUIRED_WORKFLOWS=(ci.yml sonarcloud.yml dev-lead.yml dependabot-automerge.yml dependency-audit.yml agent-shield.yml pr-review-mention.yml feature-ideation.yml pr-auto-review.yml initiative-driver.yml nosonar-marker-gate.yml)
# nosonar-marker-gate.yml became required org-wide when it rolled out to the
# fleet (#1670). It is a RING-pinned thin caller of the #1669 reusable.
# feature-ideation.yml, pr-auto-review.yml, and initiative-driver.yml were
# promoted to required org-wide in #844 (previously feature-ideation was
# bmad-method-conditional and the other two were optional/pin-checked-if-present).
# feature-ideation additionally carries a project_context invariant enforced by
# check_required_workflows: presence alone is necessary but not sufficient — a
# stub still on the seed TODO:/Example: placeholder is flagged separately.
# Note: codeql.yml is intentionally NOT in REQUIRED_WORKFLOWS. Whether a repo
# must ship it depends on its CodeQL list (scripts/lib/codeql-advanced.sh, #1690),
# so check_codeql_default_setup judges it: required on every repo, cut over or
# pending (there is no opt-down to default setup, #1795). See
# standards/ci-standards.md#2-codeql-analysis-org-reusable-workflow.

# Engine-host repo (self-manages its workflow fleet and hosts reusable engines).
readonly ENGINE_HOST_REPO=".github-private"

# Per-workflow opt-ins for otherwise-skipped repos. Keyed by workflow filename;
# value is the SKIP_REPO that should still receive it. Workflows in SKIP_OVERRIDES
# must still pass surface-drift checks in the audit and be re-synced by the deploy
# sweep if their triggers/permissions/concurrency have drifted.
declare -A SKIP_OVERRIDES=(
  ["add-to-project.yml"]="$ENGINE_HOST_REPO"
  ["pr-auto-review.yml"]="$ENGINE_HOST_REPO"
  ["nosonar-marker-gate.yml"]="$ENGINE_HOST_REPO"
)

# The fixed label set (STANDARD_LABEL_SPECS) and the derived <id>:hands-off
# persona opt-out family (persona_opt_out_label_configs) live in
# scripts/lib/labels.sh, the single source of truth shared with
# apply-repo-settings.sh and compliance-remediate.sh (issue #1139). Sourced below,
# after warn() is defined. check_labels() consumes both.

# App IDs whose auto_trigger_checks must be disabled org-wide.
# 1236702 = Claude (anthropics/claude-code-action)
# 347564  = CodeRabbit
CHECK_SUITE_APP_IDS=(1236702 347564)

REQUIRED_SETTINGS_BOOL=(
  "allow_auto_merge:true:warning:Allow auto-merge must be enabled for Dependabot workflow"
  "delete_branch_on_merge:true:warning:Automatically delete head branches must be enabled"
  "has_wiki:false:warning:Wiki should be disabled — documentation lives in the repo"
  "has_issues:true:error:Issue tracking must be enabled"
  "has_discussions:true:error:Discussions must be enabled for ideation and community engagement"
)

# Finding categories (used across add_finding calls)
CI_WORKFLOWS_CATEGORY="ci-workflows"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
findings_count=0

# Add a finding to the audit findings.json file.
add_finding() {
  local repo="$1" category="$2" check="$3" severity="$4" detail="$5" standard_ref="${6:-}"

  findings_count=$((findings_count + 1))
  local finding
  finding=$(jq -n \
    --arg repo "$repo" \
    --arg category "$category" \
    --arg check "$check" \
    --arg severity "$severity" \
    --arg detail "$detail" \
    --arg standard_ref "$standard_ref" \
    '{repo:$repo,category:$category,check:$check,severity:$severity,detail:$detail,standard_ref:$standard_ref}')

  jq --argjson f "$finding" '. += [$f]' "$FINDINGS_FILE" > "$FINDINGS_FILE.tmp"
  mv "$FINDINGS_FILE.tmp" "$FINDINGS_FILE"
}

# Start a grouped log section on stderr (GitHub Actions group).
log() { echo "::group::$*" >&2; }
# End a grouped log section on stderr.
log_end() { echo "::endgroup::" >&2; }
# Log an informational message to stderr.
info() { echo "[INFO] $*" >&2; }
# Log a warning message to stderr (GitHub Actions warning).
warn() { echo "::warning::$*" >&2; }

# mutations_enabled: issue/label mutation is allowed only when explicitly applied
# and not in dry-run (issue #1036, AC4). Everything gated behind this is a no-op
# in the read-only default.
mutations_enabled() {
  [[ "$APPLY" = "true" ]] && [[ "$DRY_RUN" != "true" ]]
}

# mark_repo_audited <repo>: record that <repo>'s checks ran this execution.
mark_repo_audited() {
  printf '%s\n' "$1" >> "$AUDITED_REPOS_FILE"
}

# repo_was_audited <repo>: return 0 if <repo>'s checks ran this execution (AC2).
repo_was_audited() {
  [[ -f "$AUDITED_REPOS_FILE" ]] || return 1
  grep -qxF "$1" "$AUDITED_REPOS_FILE"
}

# response_is_http_404 <captured gh output>: return 0 when a failed `gh api` call
# was a definite "not there". Matches gh's stderr "(HTTP 404)" and the API's JSON
# {"status":"404"}. Anything else (403, 5xx, rate limit, network) is not an
# answer about the resource and must not be read as absence.
response_is_http_404() {
  local response="$1"
  [[ "$response" == *"HTTP 404"* || "$response" == *'"status":"404"'* ]]
}

# mark_repo_inconclusive <repo>: record that a closure-relevant check failed for <repo>.
mark_repo_inconclusive() {
  printf '%s\n' "$1" >> "$INCONCLUSIVE_REPOS_FILE"
}

# repo_has_inconclusive_checks <repo>: return 0 if <repo> had a failed collection check.
repo_has_inconclusive_checks() {
  [[ -f "$INCONCLUSIVE_REPOS_FILE" ]] || return 1
  grep -qxF "$1" "$INCONCLUSIVE_REPOS_FILE"
}

# mark_checks_inconclusive <repo> <glob>: record that the checks whose ids match
# <glob> could not be verified for <repo>. Narrower than mark_repo_inconclusive:
# only issues for matching checks are held open; the repo's others still close.
mark_checks_inconclusive() {
  printf '%s\t%s\n' "$1" "$2" >> "$INCONCLUSIVE_CHECKS_FILE"
}

# check_is_inconclusive <repo> <check>: return 0 if <check> on <repo> matches a
# glob recorded by mark_checks_inconclusive.
check_is_inconclusive() {
  [[ -f "$INCONCLUSIVE_CHECKS_FILE" ]] || return 1
  local r g
  while IFS=$'\t' read -r r g; do
    [[ "$r" == "$1" && -n "$g" ]] || continue
    # shellcheck disable=SC2053  # $g is a glob on purpose
    [[ "$2" == $g ]] && return 0
  done < "$INCONCLUSIVE_CHECKS_FILE"
  return 1
}

# issue_has_generated_marker <body>: return 0 if the issue body carries evidence
# THIS TOOL created it — the explicit machine marker on issues created after
# #1036, or the legacy generated-by footer on issues created before it. A
# hand-filed issue carries neither and is therefore never closable (AC1b).
issue_has_generated_marker() {
  local body="$1"
  case "$body" in
    *"$AUDIT_GENERATED_MARKER"*) return 0 ;;
    *"automatically created by the [weekly compliance audit]"*) return 0 ;;
  esac
  return 1
}

# category_actor_label <category>: the dev-lead actor label a finding of this
# category should carry (issue #1093, decision #1037). A `rulesets` finding routes
# to `dev-lead:hands-off` because dev-lead cannot read or write ruleset
# configuration — the reconciler (apply-rulesets.sh, #1045) converges it, not a
# code-change agent. A `bootstrap` finding (#1724) is hands-off too: re-running
# bootstrap-new-repo.sh needs an org-admin PAT dev-lead does not hold. Every other
# category routes to `dev-lead` as before. Pure: input in, label out, no side
# effects.
category_actor_label() {
  case "$1" in
    rulesets|bootstrap) printf '%s\n' "$DEV_LEAD_HANDS_OFF_LABEL" ;;
    *)        printf '%s\n' "$DEV_LEAD_LABEL" ;;
  esac
}

# escape_ere escapes ERE metacharacters in a string for literal matching in grep -E.
# This ensures that version tags (e.g. v2.1) and reusable basenames are treated
# as literal strings even if they contain regex metacharacters.
escape_ere() {
  printf '%s' "$1" | sed 's/[][\.^$*+?(){}|\\/{}]/\\&/g'
}

# Retry wrapper for gh api calls (handles rate limits)
gh_api() {
  local retries=3
  local output
  for i in $(seq 1 $retries); do
    if output=$(gh api "$@" 2>/dev/null); then
      echo "$output"
      return 0
    fi
    if [[ "$i" -lt "$retries" ]]; then
      sleep $((i * 2))
    else
      info "gh api $1 failed after $retries retries" >&2
    fi
  done
  return 1
}

# Source the shared push-protection library — provides pp_run_all_checks()
# and the PP_REQUIRED_SA_SETTINGS list. Sourced AFTER gh_api() and
# add_finding() are defined, since the lib's check functions call them.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Directory holding the codified ruleset source of truth
# (pr-quality.json / code-quality.json). check_ruleset_contents diffs each live
# ruleset against these files. Overridable for tests.
RULESETS_SRC_DIR="${RULESETS_SRC_DIR:-$SCRIPT_DIR/../standards/rulesets}"

# shellcheck source=lib/push-protection.sh
. "$SCRIPT_DIR/lib/push-protection.sh"

# Shared label source of truth — STANDARD_LABEL_SPECS (fixed set) and
# persona_opt_out_label_configs (derived <id>:hands-off family). Sourced after
# warn() is defined so the library uses this script's logging helper (issue #1139).
# shellcheck source=lib/labels.sh
. "$SCRIPT_DIR/lib/labels.sh"

# Shared dev-lead retrigger helpers — dl_dev_lead_active() and
# dl_cycle_trigger_label(). Used to re-engage dev-lead on persistent findings.
# shellcheck source=lib/dev-lead-retrigger.sh
. "$SCRIPT_DIR/lib/dev-lead-retrigger.sh"

# Canary-ring pin model — ring_tier_for_repo(), ring_canonical_ref(),
# ring_legacy_csv(). Shared with deploy-standard-workflows.sh so the audit's
# "non-compliant" and the deploy sweep's "drift" stay in lockstep (#482).
# shellcheck source=lib/ring-pins.sh
. "$SCRIPT_DIR/lib/ring-pins.sh"

# Inline SonarCloud suppression-marker rule (#1613) — nosonar_scan_content() and
# nosonar_issue_ignore_lines(). Shared with the PR-time gate
# scripts/check-nosonar-markers.sh so the sweep and the gate apply one rule.
# shellcheck source=lib/nosonar-markers.sh
. "$SCRIPT_DIR/lib/nosonar-markers.sh"

# Repos outside the org standard by the Maintainer's decision — NOT_SERVED_REPOS
# and is_not_served_repo(). Shared with deploy-standard-workflows.sh: the audit
# files no findings or issues where the sweep deploys nothing (#1343, #1352).
# shellcheck source=lib/not-served-repos.sh
. "$SCRIPT_DIR/lib/not-served-repos.sh"

# ADR-0007 agent-ingress identity helpers: a required per-role workflow whose role
# an agent-ingress.yml job serves is present, not missing (#1226) — the same rule
# deploy-standard-workflows.sh uses to never re-seed a collapsed stub.
# shellcheck source=lib/agent-ingress.sh
. "$SCRIPT_DIR/lib/agent-ingress.sh"

# Verbatim-managed stub detection + full-content compare (VERBATIM_STUB_WORKFLOWS,
# stub_verbatim_matches). Shared with deploy-standard-workflows.sh so the audit
# and the sweep agree on whether such a stub has drifted (#1277).
# shellcheck source=lib/stub-verbatim.sh
. "$SCRIPT_DIR/lib/stub-verbatim.sh"

# Repos approved for advanced CodeQL setup — codeql_advanced_exception(). Shared
# with apply-repo-settings.sh so the audit never flags as drift a codeql.yml the
# applier is deliberately leaving in place.
# shellcheck source=lib/codeql-advanced.sh
. "$SCRIPT_DIR/lib/codeql-advanced.sh"

# Code-scanning merge-protection floor — cs_floor_tools(), cs_floor_shortfall().
# Shared with apply-rulesets.sh so the audit's "short of the floor" and the
# applier's "keep the stricter live value" use one threshold ordering.
# shellcheck source=lib/code-scanning.sh
. "$SCRIPT_DIR/lib/code-scanning.sh"

# Repos left out of the fleet rulesets — FLEET_EXCLUDE, is_fleet_excluded(). The
# applier's own list, so check_rulesets skips exactly the repos apply-rulesets.sh
# --all and the org rulesets' `exclude` lists leave alone (#1703).
# shellcheck source=lib/fleet-exclude.sh
. "$SCRIPT_DIR/lib/fleet-exclude.sh"

# Repo-declared additional required checks (.github/required-checks.json, #1410):
# rc_declared_checks validates a declaration, rc_missing_from_live finds declared
# checks the live code-quality ruleset does not enforce. Shared with the applier.
# shellcheck source=lib/required-checks.sh
. "$SCRIPT_DIR/lib/required-checks.sh"

# Merge-queue audit decisions (merge-queue ADR §7, #1836) — mq_branch_facts,
# mq_repo_targeted, mq_workflow_facts, mq_contexts_no_merge_group. Pure; the
# reads are done by check_merge_queue below.
# shellcheck source=lib/merge-queue-audit.sh
. "$SCRIPT_DIR/lib/merge-queue-audit.sh"

# AGENTS.md structural linter — the pure, data-driven driver (amdl_lint) and its
# default rule-set path (AMDL_DEFAULT_RULES). Sourced, not exec'd: agents-md-lint.sh
# guards its CLI behind a BASH_SOURCE check, so sourcing only defines functions.
# Phase 3 (#645) runs it over each scanned repo's AGENTS.md, informational-only.
# shellcheck source=agents-md-lint.sh
. "$SCRIPT_DIR/agents-md-lint.sh"

# Canonical workflow-stub templates — the source of truth the caller-stub
# surface-drift guard (check_stub_surface_drift) compares deployed stubs against.
STANDARDS_WF_DIR="$SCRIPT_DIR/../standards/workflows"

# Supply-chain exemptions (standards/supply-chain.md#exemptions): the
# `supply_chain_exemptions` array in workflow-exemptions.json. Overridable for tests.
SUPPLY_CHAIN_EXEMPTIONS_FILE="${SUPPLY_CHAIN_EXEMPTIONS_FILE:-$SCRIPT_DIR/../standards/workflow-exemptions.json}"

# Caller-stub surface-drift helpers + enrolled-shim map. Shared with
# deploy-standard-workflows.sh so the audit's surface-drift findings and the deploy
# sweep's re-sync agree (#1236).
# shellcheck source=lib/stub-surface.sh
. "$SCRIPT_DIR/lib/stub-surface.sh"

# ---------------------------------------------------------------------------
# Ecosystem detection
# ---------------------------------------------------------------------------
detect_ecosystems() {
  local repo="$1"
  ECOSYSTEMS=()

  # Check for common ecosystem markers via the repo tree
  local tree
  tree=$(gh_api "repos/$ORG/$repo/git/trees/HEAD?recursive=1" --jq '.tree[].path' 2>/dev/null || echo "")

  if grep -qE '(^|/)package\.json$' <<< "$tree"; then
    ECOSYSTEMS+=("npm")
  fi
  if grep -qE '(^|/)pnpm-lock\.yaml$' <<< "$tree"; then
    # Override npm with pnpm if lock file present, or add pnpm directly
    if [[ " ${ECOSYSTEMS[*]} " == *" npm "* ]]; then
      ECOSYSTEMS=("${ECOSYSTEMS[@]/npm/pnpm}")
    else
      ECOSYSTEMS+=("pnpm")
    fi
  fi
  if grep -qE '(^|/)go\.mod$' <<< "$tree"; then
    ECOSYSTEMS+=("go")
  fi
  if grep -qE '(^|/)Cargo\.toml$' <<< "$tree"; then
    ECOSYSTEMS+=("rust")
  fi
  if grep -qE '(^|/)(pyproject\.toml|requirements\.txt)$' <<< "$tree"; then
    ECOSYSTEMS+=("python")
  fi
  if grep -qE '\.tf$' <<< "$tree"; then
    ECOSYSTEMS+=("terraform")
  fi
  if grep -qE '\.github/workflows/.*\.ya?ml$' <<< "$tree"; then
    ECOSYSTEMS+=("github-actions")
  fi
  # BMAD Method: detected via either the active install dir (`_bmad/`) or
  # the planning artifacts output dir (`_bmad-output/`). Repos may have one,
  # the other, or both depending on the BMAD workflow stage.
  if grep -qE '(^|/)_bmad(-output)?/' <<< "$tree"; then
    ECOSYSTEMS+=("bmad-method")
  fi
}

# ---------------------------------------------------------------------------
# Check: Required workflows exist
# ---------------------------------------------------------------------------
# list_workflow_files <repo> — print the names under .github/workflows.
# Returns 0 on success, 2 when the directory does not exist (HTTP 404), 1 on any
# other failure (transient/unknown). Captures stderr, which gh_api discards.
list_workflow_files() {
  local repo="$1" errfile out rc=0 kind="" attempt
  errfile=$(mktemp)
  # Bounded retry (3 attempts) so a transient rate-limit/network blip does not
  # mark the repo inconclusive; a definitive 404 is not retried.
  for attempt in 1 2 3; do
    rc=0
    out=$(gh api "repos/$ORG/$repo/contents/.github/workflows" --jq '.[].name' 2>"$errfile") || rc=$?
    [[ "$rc" -eq 0 ]] && break
    kind=$(agent_ingress_gh_error_kind "$(cat "$errfile")")
    [[ "$kind" = "missing" ]] && break
    [[ "$attempt" -lt 3 ]] && sleep $((attempt * 2))
  done
  if [[ "$rc" -eq 0 ]]; then
    rm -f "$errfile"
    printf '%s\n' "$out"
    return 0
  fi
  rm -f "$errfile"
  [[ "$kind" = "missing" ]] && return 2
  return 1
}

# check_required_workflows <repo> — verify that <repo> has all org-required
# CI workflows in .github/workflows/, accounting for agent-ingress.yml collapse.
check_required_workflows() {
  local repo="$1"

  # ADR-0007 collapse (#1226): a repo that serves a role from an agent-ingress.yml
  # job has deliberately deleted that role's per-role stub. Read the ingress lazily
  # (only once a required file is missing) and count a role it serves as present.
  local ingress_b64="" ingress_decoded="" ingress_read=false ingress_unreadable=false wf
  for wf in "${REQUIRED_WORKFLOWS[@]}"; do
    if ! gh_api "repos/$ORG/$repo/contents/.github/workflows/$wf" --jq '.name' > /dev/null 2>&1; then
      if [[ "$ingress_read" = false ]]; then
        ingress_read=true
        # Failing read + readable listing WITHOUT the exact ingress filename =
        # genuinely absent. Listing unreadable (incl. a missing workflows dir), or
        # listing it while the file read failed = inconclusive: do not report
        # missing workflows we could not actually evaluate.
        if ! ingress_b64=$(gh_api "repos/$ORG/$repo/contents/.github/workflows/$AGENT_INGRESS_WORKFLOW" --jq '.content' 2>/dev/null); then
          ingress_b64=""
          local listing list_rc=0
          listing=$(list_workflow_files "$repo") || list_rc=$?
          # rc 2 = the workflows directory itself is absent (404): genuinely
          # nothing there, so report missing workflows. Any other failure, or the
          # ingress being listed while its read failed, is inconclusive.
          if [[ "$list_rc" -eq 1 ]] || { [[ "$list_rc" -eq 0 ]] && grep -qxF "$AGENT_INGRESS_WORKFLOW" <<< "$listing"; }; then
            ingress_unreadable=true
            info "could not read $AGENT_INGRESS_WORKFLOW in $repo (inconclusive) — not reporting missing workflows"
          fi
        fi
        [[ -n "$ingress_b64" ]] && ingress_decoded=$(echo "$ingress_b64" | base64 -d 2>/dev/null || echo "")
      fi
      if [[ "$ingress_unreadable" = true ]]; then
        mark_repo_inconclusive "$repo"
        continue
      fi
      if [[ "$wf" != "feature-ideation.yml" ]] && [[ -n "$ingress_decoded" ]] \
         && agent_ingress_has_role_job "$(agent_ingress_role_for_workflow "$wf")" <<< "$ingress_decoded"; then
        continue
      fi
      add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "missing-$wf" "error" \
        "Required workflow \`$wf\` is missing" \
        "standards/ci-standards.md#required-workflows"
    fi
  done

  # feature-ideation project_context invariant (#844): the file being *present*
  # is necessary but not sufficient. The seed stub ships a TODO:/Example:
  # placeholder project_context (the one required per-repo edit), so a repo that
  # merely has the workflow but never customised it would run weekly ideation on
  # "TODO". Flag a still-placeholder context — a warning, not an error: the file
  # is present and correctly pinned; it only needs its one required per-repo edit.
  local fi_content fi_decoded
  fi_content=$(gh_api "repos/$ORG/$repo/contents/.github/workflows/feature-ideation.yml" --jq '.content' 2>/dev/null || echo "")
  if [[ -n "$fi_content" ]]; then
    fi_decoded=$(echo "$fi_content" | base64 -d 2>/dev/null || echo "")
    if [[ -n "$fi_decoded" ]] && feature_ideation_should_flag_placeholder "$repo" "$fi_decoded"; then
      add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "feature-ideation-placeholder-context" "warning" \
        "\`feature-ideation.yml\` is present but its \`project_context\` is still the seed template placeholder (\`TODO:\`/\`Example:\`) — replace it with a real per-repo project description so weekly ideation runs on real context" \
        "standards/ci-standards.md#required-workflows"
    fi
  fi
}

# Pure: the audit's decision on whether to raise feature-ideation-placeholder-context
# for a given repo. Fires only when the context is still the seed placeholder AND the
# repo is not exempt from the finding.
feature_ideation_should_flag_placeholder() {
  local repo="$1" decoded="$2"
  feature_ideation_context_is_placeholder "$decoded" || return 1
  feature_ideation_placeholder_exempt "$repo" && return 1
  return 0
}

# Pure: return 0 if the repo is exempt from the feature-ideation-placeholder-context
# finding. repo-template is the seed for new repos (#856): its feature-ideation.yml
# legitimately KEEPS the TODO:/Example: placeholder project_context — new repos
# customise it on adoption — so flagging it would be a permanent false positive.
feature_ideation_placeholder_exempt() {
  local repo="$1"
  [[ "$repo" == "repo-template" ]]
}

# Pure: given a decoded feature-ideation.yml caller stub, return 0 if its
# `project_context` is still the seed template placeholder (the TODO:/Example:
# sentinel shipped by standards/workflows/feature-ideation.yml), non-zero once a
# real per-repo description has replaced it. Anchored to start-of-line (after
# indentation) so a `# ...` comment mentioning TODO can never satisfy the match.
feature_ideation_context_is_placeholder() {
  local decoded="$1"
  grep -qE '^[[:space:]]*(TODO: Replace this with a description of the project|Example: "ProjectX)' <<< "$decoded"
}

# ---------------------------------------------------------------------------
# Check: Action SHA pinning
# ---------------------------------------------------------------------------
check_action_pinning() {
  local repo="$1"

  # List workflow files. Detect collection failure to avoid false closures (issue #1036).
  local workflows
  if ! workflows=$(gh_api "repos/$ORG/$repo/contents/.github/workflows" --jq '.[].name' 2>/dev/null); then
    # Workflow list fetch failed — collection was inconclusive, don't mark repo audited
    mark_repo_inconclusive "$repo"
    return 0
  fi

  for wf in $workflows; do
    [[ "$wf" != *.yml && "$wf" != *.yaml ]] && continue

    local content
    content=$(gh_api "repos/$ORG/$repo/contents/.github/workflows/$wf" --jq '.content' 2>/dev/null || echo "")
    [[ -z "$content" ]] && continue

    local decoded
    decoded=$(echo "$content" | base64 -d 2>/dev/null || echo "")
    [[ -z "$decoded" ]] && continue

    # Find uses: directives that are NOT SHA-pinned
    # SHA-pinned: uses: owner/action@<40+ hex chars>
    # Exclude docker:// and ./ references
    # Exclude $ORG/.github reusable workflow refs — these use tag refs
    # (@v1, @v2, @main) by design per ci-standards.md#action-pinning-policy
    local unpinned
    unpinned=$(grep -E '^[[:space:]]*-?[[:space:]]*uses:[[:space:]]+[^#]*@' <<< "$decoded" | grep -vE '@[0-9a-f]{40}' | grep -vE '(docker://|\.\/)' | grep -vE "uses:[[:space:]]+$ORG/\\.github(-private)?/\\.github/workflows/" || true)

    if [[ -n "$unpinned" ]]; then
      local count
      count=$(echo "$unpinned" | wc -l | tr -d ' ')
      local examples
      examples=$(echo "$unpinned" | sed -n '1,3p' | sed 's/^[[:space:]]*//' | paste -sd ', ' -)
      add_finding "$repo" "action-pinning" "unpinned-actions-$wf" "error" \
        "Workflow \`$wf\` has $count action(s) not pinned to SHA: $examples" \
        "standards/ci-standards.md#action-pinning-policy"
    fi
  done
}

# ---------------------------------------------------------------------------
# Check: Reusable workflow path syntax
# ---------------------------------------------------------------------------
# NOTE: The correct pattern IS combsmith/.github/.github/workflows/...
# because the first .github is the repository name, and the second .github
# is the directory path within that repository. This check is disabled as
# a known false positive per combsmith/.github standards.
#
# Reference: https://docs.github.com/en/actions/using-workflows/reusing-workflows
# Example: uses: combsmith/.github/.github/workflows/claude-code-reusable.yml@v1
check_reusable_workflow_paths() {
  local repo="$1"
  # This check is intentionally disabled — the double .github/ pattern is correct
  return 0
}

# ---------------------------------------------------------------------------
# Check: Pure reusable workflows must be disabled
# ---------------------------------------------------------------------------
# A "pure reusable" is a workflow whose `on:` block declares workflow_call and
# NOTHING else — it has no independent event triggers and can never run on its
# own, only when invoked via `uses:`. Per ci-standards.md such workflows must be
# disabled in the Actions UI. GitHub ignores a reusable's enabled/disabled state
# when it is called via workflow_call, so disabling has zero effect on callers.
# Hybrid workflows that ALSO declare a real trigger (schedule/workflow_dispatch/
# push/pull_request/...) are exempt and must stay active.
#
# Three YAML forms of `on:` are handled: block form, inline scalar
# (`on: workflow_call`), and inline sequence (`on: [workflow_call]`).
check_reusable_workflows_disabled() {
  local repo="$1"

  local workflows
  workflows=$(gh_api "repos/$ORG/$repo/contents/.github/workflows" --jq '.[].name' 2>/dev/null || echo "")

  for wf in $workflows; do
    [[ "$wf" != *.yml && "$wf" != *.yaml ]] && continue

    local content decoded
    content=$(gh_api "repos/$ORG/$repo/contents/.github/workflows/$wf" --jq '.content' 2>/dev/null || echo "")
    [[ -z "$content" ]] && continue
    decoded=$(printf '%s' "$content" | base64 -d 2>/dev/null) || continue
    [[ -z "$decoded" ]] && continue

    # Extract the top-level trigger keys from the `on:` declaration.
    # Handles block form, inline scalar (`on: workflow_call`), and
    # inline sequence (`on: [workflow_call, push]`).
    local triggers on_line
    # Here-strings, not an echo-into-pipe of the decoded text: grep -m1 and the awk `exit`
    # below stop reading early, and the writer's next chunk then fails with
    # EPIPE ("echo: write error: Broken pipe"). Under `set -euo pipefail` that
    # aborted the whole audit (#1343). `|| true`: a workflow with no bare
    # top-level `on:` line (e.g. `"on":`) must not abort it either.
    # Normalise a quoted trigger key ("on": / 'on':) to bare `on:` for the parsing below.
    local decoded_on
    decoded_on=$(sed -E "s/^([\"']on[\"'])[[:space:]]*:/on:/" <<< "$decoded")
    on_line=$(grep -m1 '^on:' <<< "$decoded_on" || true)
    if grep -qE '^on:[[:space:]]+["'"'"']?[a-zA-Z_]+["'"'"']?[[:space:]]*(#.*)?$' <<< "$on_line"; then
      # Inline scalar: on: workflow_call (bare or quoted)
      triggers=$(echo "$on_line" | sed 's/^on:[[:space:]]*//' | sed 's/[[:space:]]*#.*//' | tr -d "[:space:]\"'")
    elif grep -qE '^on:[[:space:]]*\[' <<< "$on_line"; then
      # Inline sequence: on: [workflow_call, push]
      triggers=$(echo "$on_line" | sed 's/^on:[[:space:]]*//' | tr -d '[]"'"'"' ' | tr ',' '\n' | tr -d '[:space:]')
    else
      # Block form: on:\n  key:\n  ...
      triggers=$(awk '
        /^on:/                     { inblock=1; next }
        inblock && /^[^[:space:]#]/ { exit }          # dedent -> left the on: block
        inblock && /^[[:space:]]+["'"'"'a-zA-Z_]/ {      # indented key (bare or quoted)
          match($0, /^[[:space:]]+/); ind=RLENGTH
          if (base == 0) base=ind                       # event-key indent = first key (any width)
          if (ind != base) next                         # deeper nested keys are not events
          key=$1; sub(/:.*/,"",key); gsub(/[[:space:]"'"'"']/,"",key); print key
        }
      ' <<< "$decoded_on")
    fi

    # Pure reusable = workflow_call present AND no other trigger key.
    grep -qx "workflow_call" <<< "$triggers" || continue
    if [[ "$(grep -vx "workflow_call" <<< "$triggers" | grep -c .)" -ne 0 ]]; then
      continue   # hybrid (workflow_call + real trigger) — exempt, must stay active
    fi

    # Naming lint — a pure reusable must carry the `-reusable.yml` suffix so its
    # "library, safe to disable, never runnable" nature is legible from the
    # filename. Detection above is by triggers, never by name (a name can lie);
    # this is a separate readability finding. Grandfathered: the legacy
    # `pr-review.yml` engine is tracked for rename in .github-private#1127 —
    # suppress its naming finding until the rename lands.
    if [[ "$wf" != *-reusable.yml && "$repo/$wf" != ".github-private/pr-review.yml" ]]; then
      add_finding "$repo" "reusable-workflows" "reusable-naming-$wf" "warning" \
        "Pure reusable workflow \`$wf\` (workflow_call-only) does not use the required \`-reusable.yml\` name suffix; rename it to \`<purpose>-reusable.yml\` so its reusable nature is legible from the filename" \
        "standards/ci-standards.md#pure-reusable-workflows-must-be-disabled"
    fi

    # Pure reusable — check its enabled/disabled state.
    local state
    state=$(gh_api "repos/$ORG/$repo/actions/workflows/$wf" --jq '.state' 2>/dev/null || echo "")
    [[ -z "$state" ]] && continue   # not registered (e.g. absent from default branch)

    if [[ "$state" != "disabled_manually" ]]; then
      add_finding "$repo" "reusable-workflows" "reusable-not-disabled-manually-$wf" "warning" \
        "Pure reusable workflow \`$wf\` (workflow_call-only) is in state \`$state\` (expected \`disabled_manually\`); it must be intentionally disabled in the Actions UI. Disable with: \`gh workflow disable $wf -R $ORG/$repo\`" \
        "standards/ci-standards.md#pure-reusable-workflows-must-be-disabled"
    fi
  done
}

# ---------------------------------------------------------------------------
# Check: Dependabot configuration
# ---------------------------------------------------------------------------
check_dependabot_config() {
  local repo="$1"

  local content
  content=$(gh_api "repos/$ORG/$repo/contents/.github/dependabot.yml" --jq '.content' 2>/dev/null || echo "")

  if [[ -z "$content" ]]; then
    add_finding "$repo" "dependabot" "missing-config" "error" \
      "Missing \`.github/dependabot.yml\` configuration file" \
      "standards/dependabot-policy.md"
    return 0
  fi

  local decoded
  decoded=$(echo "$content" | base64 -d 2>/dev/null || echo "")

  # Check github-actions ecosystem entry exists
  # Accept both double-quoted ("github-actions") and single-quoted ('github-actions') YAML values.
  if ! grep -qE "package-ecosystem:[[:space:]]*(\"github-actions\"|'github-actions')" <<< "$decoded"; then
    add_finding "$repo" "dependabot" "missing-github-actions-ecosystem" "error" \
      "Dependabot config missing \`github-actions\` ecosystem entry" \
      "standards/dependabot-policy.md#github-actions-all-repos"
  fi

  # Check that app ecosystem entries use open-pull-requests-limit: 0
  # Extract ecosystem blocks and check limits.
  # Accept both double-quoted and single-quoted YAML string values.
  for eco in npm pip gomod cargo terraform; do
    if grep -qE "package-ecosystem:[[:space:]]*(\"$eco\"|'$eco')" <<< "$decoded"; then
      # Check if this ecosystem has limit: 0
      # Simple heuristic: find the ecosystem line and look for limit in the next ~10 lines
      local block
      # Here-string + in-awk 15-line cap (was `| head -15`): both early exits
      # would otherwise EPIPE the upstream writer under pipefail (#1343).
      block=$(awk "/package-ecosystem:.*(\"$eco\"|'$eco')/{found=1} found{print; if(++n>=15 || (/package-ecosystem:/ && NR>1 && !/(\"$eco\"|'$eco')/)) exit}" <<< "$decoded")
      local limit
      limit=$(grep 'open-pull-requests-limit:' <<< "$block" | sed -n '1p' | grep -oE '[0-9]+' || echo "")
      if [[ -n "$limit" ]] && [[ "$limit" != "0" ]]; then
        add_finding "$repo" "dependabot" "wrong-limit-$eco" "warning" \
          "Dependabot \`$eco\` ecosystem has \`open-pull-requests-limit: $limit\` (should be \`0\` for security-only policy)" \
          "standards/dependabot-policy.md#policy"
      fi
    fi
  done

  # Check for required labels in dependabot config.
  # Accept both double-quoted and single-quoted YAML string values.
  if ! grep -qE '("security"|'"'"'security'"'"')' <<< "$decoded"; then
    add_finding "$repo" "dependabot" "missing-security-label" "warning" \
      "Dependabot config missing \`security\` label on updates" \
      "standards/dependabot-policy.md#policy"
  fi
  if ! grep -qE '("dependencies"|'"'"'dependencies'"'"')' <<< "$decoded"; then
    add_finding "$repo" "dependabot" "missing-dependencies-label" "warning" \
      "Dependabot config missing \`dependencies\` label on updates" \
      "standards/dependabot-policy.md#policy"
  fi
}

# ---------------------------------------------------------------------------
# Check: Repository settings
# ---------------------------------------------------------------------------
check_repo_settings() {
  local repo="$1"
  local repo_json="$2"

  local settings
  settings=$(echo "$repo_json" | jq '{
    allow_auto_merge: .allow_auto_merge,
    delete_branch_on_merge: .delete_branch_on_merge,
    has_wiki: .has_wiki,
    has_discussions: .has_discussions,
    default_branch: .default_branch,
    has_issues: .has_issues
  }' 2>/dev/null || echo "{}")

  [[ "$settings" = "{}" ]] && return

  # Boolean settings checks
  for entry in "${REQUIRED_SETTINGS_BOOL[@]}"; do
    IFS=':' read -r key expected severity detail <<< "$entry"
    local actual
    actual=$(printf '%s' "$settings" | jq -r --arg key "$key" '.[$key] | if . == null then "null" else tostring end')
    if [[ "$actual" != "$expected" ]]; then
      add_finding "$repo" "settings" "$key" "$severity" \
        "$detail (current: \`$actual\`, expected: \`$expected\`)" \
        "standards/github-settings.md#repository-settings--standard-defaults"
    fi
  done

  # Default branch
  local default_branch
  default_branch=$(printf '%s' "$settings" | jq -r '.default_branch')
  if [[ "$default_branch" != "main" ]]; then
    add_finding "$repo" "settings" "default-branch" "error" \
      "Default branch is \`$default_branch\`, should be \`main\`" \
      "standards/github-settings.md#general"
  fi

}

# ---------------------------------------------------------------------------
# Check: Required labels
# ---------------------------------------------------------------------------
check_labels() {
  local repo="$1"

  local existing_labels
  existing_labels=$(gh_api "repos/$ORG/$repo/labels" --jq '.[].name' --paginate 2>/dev/null || echo "")

  # --- Fixed set (STANDARD_LABEL_SPECS, from scripts/lib/labels.sh) -----------
  local spec label color description rest
  for spec in "${STANDARD_LABEL_SPECS[@]}"; do
    label="${spec%%|*}"
    rest="${spec#*|}"
    color="${rest%%|*}"
    description="${rest#*|}"
    _check_or_create_label "$repo" "$label" "$color" "$description" "$existing_labels"
  done

  # --- Derived <id>:hands-off persona opt-out family --------------------------
  # Derived from the persona manifests EXACTLY as apply-repo-settings.sh's
  # apply_labels does (persona_opt_out_label_configs), so adding a persona
  # requires no edit to any label list here (#756, issue #1139 AC#1).
  #
  # Fail closed (#755, AC#3): if the family cannot be derived faithfully — the
  # manifest listing is unreadable, or a manifest could not be read and its label
  # had to be guessed — emit a finding. An unreadable manifest list must NEVER be
  # read as "no persona labels required"; that is the systemic bug the applier
  # already guards against, mirrored here.
  local persona_out persona_rc=0
  persona_out=$(persona_opt_out_label_configs) || persona_rc=$?
  if [[ "$persona_rc" -ne 0 ]]; then
    add_finding "$repo" "labels" "persona-opt-out-derivation-failed" "error" \
      "Could not derive the \`<id>:hands-off\` persona opt-out label family from the persona manifests (\`$PERSONA_MANIFEST_REPO\`). Failing closed: an unreadable or incomplete manifest list is NOT treated as \"no persona labels required\" — run \`scripts/apply-repo-settings.sh $repo\` once the manifests are readable to provision the family." \
      "standards/github-settings.md#derived-family--persona-opt-out-labels-idhands-off"
  fi
  # Still check whatever WAS derived: a partial derivation emits its best guess,
  # and even on the happy path this is the per-persona missing-label check.
  while IFS='|' read -r label color description; do
    [[ -z "$label" ]] && continue
    _check_or_create_label "$repo" "$label" "$color" "$description" "$existing_labels"
  done <<< "$persona_out"
}

# _check_or_create_label <repo> <label> <color> <description> <existing_labels>
# If <label> is absent from the newline-separated <existing_labels>: file a
# missing-label finding in the read-only default, or (when mutations are enabled)
# create it idempotently and file a finding only if creation fails. Shared by the
# fixed set and the derived persona family so both honour the read-only default
# (issue #1036, AC4) and both auto-create under --apply.
_check_or_create_label() {
  local repo="$1" label="$2" color="$3" description="$4" existing_labels="$5"

  grep -qxF -- "$label" <<< "$existing_labels" && return 0

  if ! mutations_enabled; then
    add_finding "$repo" "labels" "missing-label-$label" "warning" \
      "Required label \`$label\` is missing" \
      "standards/github-settings.md#labels--standard-set"
    return 0
  fi

  info "Auto-creating missing label '$label' on $repo"
  if gh label create "$label" \
      --repo "$ORG/$repo" \
      --color "$color" \
      --description "$description" \
      --force 2>/dev/null; then
    info "Label '$label' created successfully on $repo"
  else
    warn "Failed to create label '$label' on $repo — filing finding for manual remediation"
    add_finding "$repo" "labels" "missing-label-$label" "warning" \
      "Required label \`$label\` is missing and could not be auto-created" \
      "standards/github-settings.md#labels--standard-set"
  fi
}

# ---------------------------------------------------------------------------
# Check: Repository rulesets
# ---------------------------------------------------------------------------
check_rulesets() {
  local repo="$1"
  local repo_json="${2:-}"

  # A FLEET_EXCLUDE repo is hand-managed and outside the fleet rulesets by design
  # (docs/initiatives/org-rulesets-adr.md §5.2), so none of the checks below —
  # existence, bypass, legacy, contents, declared checks, code-scanning rule —
  # apply to it. Skip it entirely rather than report findings no one can act on.
  if is_fleet_excluded "$repo"; then
    info "Rulesets: skipped — $repo is in FLEET_EXCLUDE (hand-managed, outside the fleet rulesets)"
    return 0
  fi

  # Default branch drives which rulesets are "targeting main" below.
  local default_branch
  default_branch=$(echo "$repo_json" | jq -r '.default_branch // "main"' 2>/dev/null || echo "main")
  if [[ -z "$default_branch" ]] || [[ "$default_branch" = "null" ]]; then
    default_branch="main"
  fi

  # Fetch the full ruleset list once (ids are needed for bypass_actors below),
  # all pages, flattened with jq -s. includes_parents=true also lists the org
  # rulesets that apply (source_type Organization; pr-quality / code-quality after
  # the #1668 cutover). A disabled org ruleset enforces nothing (the rollback
  # state), so it is dropped and cannot hide a missing repo ruleset.
  # A failed or unparseable read is not an empty list: every ruleset check below
  # would then pass silently and their open issues would auto-close. Report it,
  # keep the repo's issues open, and skip the checks that need the list (fail
  # closed). The code-scanning check reads the branch rules itself, so it still runs.
  local rulesets_raw rulesets_json
  if ! rulesets_raw=$(gh_api --paginate "repos/$ORG/$repo/rulesets?includes_parents=true" 2>/dev/null) \
    || ! rulesets_json=$(jq -s '[.[][] | select(.source_type != "Organization" or (.enforcement // "active") == "active")]' 2>/dev/null <<< "$rulesets_raw") \
    || [[ -z "$rulesets_json" ]]; then
    mark_repo_inconclusive "$repo"
    add_finding "$repo" "rulesets" "rulesets-unfetchable" "error" \
      "Could not list or parse the rulesets that apply to this repo (\`repos/$ORG/$repo/rulesets?includes_parents=true\`), so no ruleset check ran. Treating as unknown, not a pass (fail closed)." \
      "standards/github-settings.md#repository-rulesets"
    check_code_scanning_rule "$repo" "$default_branch"
    check_merge_queue "$repo" "$default_branch"
    return 0
  fi

  local names
  names=$(echo "$rulesets_json" | jq -r '.[].name' 2>/dev/null || echo "")

  if ! grep -qx "pr-quality" <<< "$names"; then
    add_finding "$repo" "rulesets" "missing-pr-quality" "error" \
      "Missing \`pr-quality\` ruleset: neither the org ruleset nor a repository ruleset of that name applies to this repo" \
      "standards/github-settings.md#pr-quality--standard-ruleset-all-repositories"
  fi

  # A repo in CODEQL_REUSABLE_RULESET_REPOS carries the variant instead
  # (scripts/lib/codeql-advanced.sh, #1706): it requires `CodeQL / CodeQL`.
  local cq_wanted="code-quality"
  codeql_reusable_ruleset "$repo" && cq_wanted="$CODEQL_REUSABLE_RULESET_NAME"
  if ! grep -qxF "$cq_wanted" <<< "$names"; then
    add_finding "$repo" "rulesets" "missing-code-quality" "error" \
      "Missing \`code-quality\` ruleset (required status checks): neither the org ruleset nor a repository ruleset of that name applies to this repo" \
      "standards/github-settings.md#code-quality--required-checks-ruleset-all-repositories"
  fi

  check_ruleset_bypass_actors "$repo" "$default_branch" "$rulesets_json"
  check_legacy_rulesets "$repo" "$default_branch" "$rulesets_json"
  check_ruleset_contents "$repo" "$rulesets_json"
  check_declared_required_checks "$repo" "$rulesets_json" "$default_branch"
  check_code_scanning_rule "$repo" "$default_branch"
  check_merge_queue "$repo" "$default_branch" "$rulesets_json"
}

# ---------------------------------------------------------------------------
# Check: Ruleset CONTENTS match the codified source of truth
# ---------------------------------------------------------------------------
# check_rulesets above only verifies a ruleset EXISTS BY NAME. That is the whole
# of the pre-#766 check: a repo could flip `required_review_thread_resolution`
# to false, drop `require_code_owner_review`, lower the approving-review count,
# or widen `allowed_merge_methods`, and compliance still passed because a
# ruleset named `pr-quality` still existed. The codified standard and live
# reality could diverge arbitrarily and silently (issue #766).
#
# This check compares each live ruleset against its codified source in
# standards/rulesets/*.json and raises a finding per drifted PARAMETER, naming
# the parameter, the expected value, and the actual value.
#
# Design constraints (issue #766):
#   - The codified JSON is the source of truth (#575/#580). Intent is NEVER
#     inferred from the live ruleset — that is the detection-based builder
#     apply-rulesets.sh retired for diverging from the standard.
#   - Normalisation: only the parameters WE CODIFY are compared. The API returns
#     fields the codified JSON does not carry (id, source, source_type,
#     _links, required_reviewers, dismissal_restriction, actor ids) and in a
#     different key order; iterating only codified keys and comparing values (not
#     serialised blobs) ignores that noise so a clean fleet stays clean.
#   - required_status_checks uses SUBSET semantics: the codified contexts are the
#     unconditional fleet-wide minimum (github-settings.md#code-quality); a repo
#     may ADD repo-specific checks (build-and-test, Go, coverage, …) — those are
#     not drift. A MISSING codified context IS drift. Every other parameter
#     (pull_request scalars + allowed_merge_methods) is matched exactly, with
#     arrays compared order-insensitively.
#   - Fail closed: if a ruleset cannot be fetched or parsed, or the codified
#     source is missing, that is a finding — never a silent pass. An error must
#     never read as "no drift" (the systemic bug in #755).
#
# Missing-by-name is already reported by check_rulesets (missing-pr-quality /
# missing-code-quality); this check stays silent in that case to avoid double
# reporting, and instead audits the contents of the rulesets that DO exist.

# _fetch_ruleset <repo> <rs_id> <rulesets_json> — print the full ruleset. The repo
# endpoint serves inherited (Organization) rulesets too (includes_parents, default
# true) and needs only repository read access; the org endpoint needs org admin
# scope the audit token lacks. For an inherited ruleset GitHub omits bypass_actors
# there; check_ruleset_bypass_actors handles that case.
_fetch_ruleset() {
  local repo="$1" rs_id="$2"
  gh_api "repos/$ORG/$repo/rulesets/$rs_id" 2>/dev/null || echo ""
}

# _ruleset_pick <rulesets_json> <name> — echo "<id> <source_type>" for the
# ruleset of that name the audit checks, or nothing when none applies. While a
# repo copy and the org ruleset of the same name both exist (the cutover overlap,
# #1668), the org one is picked: it is the copy that remains, and the stricter of
# the two is enforced anyway. Picking one keeps the id a single value.
_ruleset_pick() {
  jq -r --arg n "$2" '
    [.[]? | select(.name == $n)]
    | (map(select(.source_type == "Organization")) + map(select(.source_type != "Organization")))[0]
    // empty
    | "\(.id) \(.source_type // "Repository")"' <<< "$1" 2>/dev/null || true
}

# _ruleset_remedy <repo> <name> <source_type> — the apply-rulesets.sh command that
# converges the ruleset: --org for an org ruleset (org owner token), else --repo.
_ruleset_remedy() {
  if [[ "$3" = "Organization" ]]; then
    printf 'scripts/apply-rulesets.sh --org %s' "$2"
  else
    printf 'scripts/apply-rulesets.sh --repo %s/%s' "$ORG" "$1"
  fi
}

# Codified ruleset name → the rule `type` whose parameters we audit.
RULESET_CONTENT_SPECS=(
  "pr-quality:pull_request:standards/github-settings.md#pr-quality--standard-ruleset-all-repositories"
  "code-quality:required_status_checks:standards/github-settings.md#code-quality--required-checks-ruleset-all-repositories"
)

# jq program: given codified params ($exp) and live params ($act), emit one
# TSV line (param<TAB>expected<TAB>actual) per drifted codified parameter.
#   - required_status_checks: subset check on the set of `.context` values;
#     drift only when a codified context is absent from the live set. `actual`
#     is rendered as the missing contexts so the finding is directly actionable.
#   - all other params: exact compare (arrays sorted so order never matters).
RULESET_DRIFT_JQ='
  def ctxset($v): (if ($v | type) == "array" then [ $v[]? | .context? ] | unique else [] end);
  ($act // {}) as $a
  | $exp | to_entries[]
  | .key as $k
  | .value as $ev
  | ($a[$k]) as $av
  | if $k == "required_status_checks" then
      (ctxset($ev)) as $e
      | (ctxset($av)) as $c
      | ($e - $c) as $missing
      | select(($missing | length) > 0)
      | [ $k, ($e | join(", ")), ("missing: " + ($missing | join(", "))) ]
    else
      (if ($ev | type) == "array" then ($ev | sort) else $ev end) as $e
      | (if ($av | type) == "array" then ($av | sort) else $av end) as $c
      | select($e != $c)
      | [ $k,
          ($e | if type == "array" then map(tostring) | join(", ") else tostring end),
          ($c | if type == "array" then map(tostring) | join(", ") else tostring end) ]
    end
  | @tsv
'

# check_ruleset_contents <repo> <rulesets_json> — audit a repo's rulesets for
# compliance with content specifications, checking all codified parameters.
check_ruleset_contents() {
  local repo="$1" rulesets_json="$2"

  local spec name rtype std_ref
  for spec in "${RULESET_CONTENT_SPECS[@]}"; do
    IFS=':' read -r name rtype std_ref <<< "$spec"
    _ruleset_contents_one "$repo" "$rulesets_json" "$name" "$rtype" "$std_ref"
  done
}

# _ruleset_contents_one <repo> <rulesets_json> <name> <rule_type> <std_ref>
# Audit one named ruleset's codified parameters against its live counterpart.
_ruleset_contents_one() {
  local repo="$1" rulesets_json="$2" name="$3" rtype="$4" std_ref="$5"

  # --- Codified source of truth (fail closed if missing/unparseable) --------
  local codified_file="$RULESETS_SRC_DIR/$name.json"
  if [[ ! -f "$codified_file" ]]; then
    add_finding "$repo" "rulesets" "ruleset-contents-source-missing-$name" "error" \
      "Cannot audit \`$name\` ruleset contents: codified source of truth \`standards/rulesets/$name.json\` was not found. Treating as a finding rather than a pass (fail closed) — an audit that cannot read the standard must never read as \"no drift\"." \
      "$std_ref"
    return 0
  fi
  local exp_params
  exp_params=$(jq -c --arg t "$rtype" '[.rules[]? | select(.type==$t) | .parameters][0] // empty' "$codified_file" 2>/dev/null || echo "")
  if [[ -z "$exp_params" ]]; then
    add_finding "$repo" "rulesets" "ruleset-contents-source-invalid-$name" "error" \
      "Cannot audit \`$name\` ruleset contents: codified source \`standards/rulesets/$name.json\` has no \`$rtype\` rule parameters to compare against (unparseable or malformed). Fail closed." \
      "$std_ref"
    return 0
  fi

  # --- Resolve the live ruleset id by name ----------------------------------
  # Absence-by-name is already reported by check_rulesets; stay silent here.
  local rs_id rs_source remedy
  read -r rs_id rs_source <<< "$(_ruleset_pick "$rulesets_json" "$name")"
  [[ -z "$rs_id" ]] && return 0
  remedy=$(_ruleset_remedy "$repo" "$name" "$rs_source")

  # --- Fetch the full live ruleset (fail closed on error/invalid JSON) ------
  local rs
  rs=$(_fetch_ruleset "$repo" "$rs_id" "$rulesets_json")
  if [[ -z "$rs" ]] || ! echo "$rs" | jq empty >/dev/null 2>&1; then
    add_finding "$repo" "rulesets" "ruleset-contents-unfetchable-$name" "error" \
      "Could not fetch or parse the \`$name\` ruleset (id $rs_id) to audit its contents against \`standards/rulesets/$name.json\`. Treating as drift, not a pass (fail closed): an error must never be conflated with \"no drift\"." \
      "$std_ref"
    return 0
  fi

  # --- Check parameterless rule types codified in the source of truth --------
  # Rules like `deletion` and `non_fast_forward` in pr-quality.json carry no
  # `.parameters` block, so the parameter-level diff below does not inspect
  # them. Run this before the `$rtype` early return so that a live ruleset
  # missing both `$rtype` and a parameterless rule reports all missing rules in
  # a single audit run.
  local req_types req_type has_req_type
  req_types=$(jq -r '.rules[]? | select((has("parameters") | not) or .parameters == null) | .type // empty' "$codified_file" 2>/dev/null || echo "")
  while IFS= read -r req_type; do
    [[ -z "$req_type" ]] && continue
    has_req_type=$(echo "$rs" | jq --arg t "$req_type" 'any(.rules[]?; .type==$t)' 2>/dev/null || echo "false")
    if [[ "$has_req_type" != "true" ]]; then
      add_finding "$repo" "rulesets" "ruleset-drift-$name-missing-rule-$req_type" "error" \
        "Ruleset \`$name\` is missing required \`$req_type\` rule codified in \`standards/rulesets/$name.json\`; run \`$remedy\` to converge." \
        "$std_ref"
    fi
  done <<< "$req_types"

  # A ruleset that exists but has lost the codified rule type entirely is drift.
  local has_rule
  has_rule=$(echo "$rs" | jq --arg t "$rtype" 'any(.rules[]?; .type==$t)' 2>/dev/null || echo "false")
  if [[ "$has_rule" != "true" ]]; then
    add_finding "$repo" "rulesets" "ruleset-drift-$name-missing-rule" "error" \
      "Ruleset \`$name\` exists but no longer carries a \`$rtype\` rule, so every codified parameter is unenforced. The codified standard (\`standards/rulesets/$name.json\`) requires it; run \`$remedy\` to converge." \
      "$std_ref"
    return 0
  fi

  local act_params
  act_params=$(echo "$rs" | jq -c --arg t "$rtype" '[.rules[]? | select(.type==$t) | .parameters][0] // {}' 2>/dev/null || echo "")
  [[ -z "$act_params" ]] && act_params="{}"

  # --- Diff codified vs live and emit one finding per drifted parameter ------
  local drift
  if ! drift=$(jq -rn --argjson exp "$exp_params" --argjson act "$act_params" "$RULESET_DRIFT_JQ" 2>/dev/null); then
    add_finding "$repo" "rulesets" "ruleset-contents-uncomparable-$name" "error" \
      "Could not compare the \`$name\` ruleset (id $rs_id) against \`standards/rulesets/$name.json\` (parameter comparison failed). Fail closed." \
      "$std_ref"
    return 0
  fi

  local param expected actual slug
  while IFS=$'\t' read -r param expected actual || [[ -n "$param" ]]; do
    [[ -z "$param" ]] && continue
    slug=$(printf '%s' "$param" | tr '[:upper:]' '[:lower:]' | tr ' /' '--' | tr -cd 'a-z0-9_-')
    [[ -z "$slug" ]] && slug="param"
    add_finding "$repo" "rulesets" "ruleset-drift-$name-$slug" "error" \
      "Ruleset \`$name\` parameter \`$param\` has drifted from the codified standard: expected \`$expected\`, actual \`$actual\`. The codified JSON (\`standards/rulesets/$name.json\`) is the source of truth (#575/#580); run \`$remedy\` to converge." \
      "$std_ref"
  done <<< "$drift"
}

# ---------------------------------------------------------------------------
# Check: Code-scanning merge protection on the default branch
# ---------------------------------------------------------------------------
# The standard (github-settings.md § "Code scanning merge protection") requires
# that the default branch be protected by a `code_scanning` rule at or above the
# floor codified in standards/rulesets/code-quality.json: CodeQL,
# security_alerts_threshold `medium_or_higher`, alerts_threshold `errors`.
# GitHub's own default only blocks on `high_or_higher`, so without the rule a
# medium-severity security alert merges silently.
#
# Design constraints:
#   - It reads the rules that APPLY to the branch
#     (GET repos/{o}/{r}/rules/branches/{branch}), across every active ruleset,
#     not the `code-quality` ruleset alone. A repo that carries the rule in a
#     ruleset of its own (a recorded departure) is compliant.
#   - The floor is a minimum, never an exact match. A stricter threshold
#     (`all`) passes; the remediation (apply-rulesets.sh) keeps it. Only a
#     missing rule or a weaker threshold is a finding (cs_floor_shortfall).
#   - Fail closed: an unreadable codified floor or branch-rules read is a
#     finding, never a pass, and the repo is marked inconclusive so an open
#     finding is not closed on a check that did not run.
CODE_SCANNING_STANDARD_REF="standards/github-settings.md#code-scanning-merge-protection-all-repositories"

# The repo-level ruleset apply-rulesets.sh keeps a repo's declared checks in once
# code-quality is an org ruleset (#1668; ADDON_RULESET there).
ADDON_RULESET="repo-required-checks"

# jq definitions shared by every "does this ruleset (full JSON on stdin) target the
# default branch?" decision, so the bypass, legacy and declared-check audits agree.
# targets_default($db): some ref_name include matches $db (refs/heads/<default>)
# and no exclude does. A pattern matches as GitHub's fnmatch does: `~ALL` and
# `~DEFAULT_BRANCH` always match $db, `**` matches across `/`, `*` and `?` do not,
# and anything else is literal (so `refs/heads/m*` excludes refs/heads/main).
# shellcheck disable=SC2016  # jq source: $db / $p are jq variables
RULESET_REF_JQ='
  def _ref_glob_re:
    gsub("(?<c>[.+^$(){}|\\[\\]\\\\])"; "\\\(.c)")
    | gsub("\\*\\*"; "\u0001") | gsub("\\*"; "[^/]*") | gsub("\\?"; "[^/]")
    | gsub("\u0001"; ".*") | "^" + . + "$";
  def _ref_matches($db):
    . as $p | ($p == "~ALL") or ($p == "~DEFAULT_BRANCH") or ($db | test($p | _ref_glob_re));
  def targets_default($db):
    (((.conditions.ref_name.include) // []) | any(_ref_matches($db)))
    and ((((.conditions.ref_name.exclude) // []) | any(_ref_matches($db))) | not);
'

# effective_declared_checks <repo> <rulesets_json> <declared_checks_json>
#   Echo the declared checks apply-rulesets.sh actually puts live with their own
#   app pin. The repo's code-quality is the variant CODEQL_REUSABLE_RULESET_NAME
#   for a repo in CODEQL_REUSABLE_RULESET_REPOS (#1706), else code-quality.
#   - Org-owned (an Organization ruleset of that same name in <rulesets_json>,
#     #1668; apply_one checks the name it applies, not its sibling): apply_addon drops a declaration only when the live org rules carry
#     the same context AND app (rc_drop_codified strict), so keep every one.
#   - Repo-level: rc_merge_payload keeps the codified entry of that ruleset's
#     file over a same-context declaration, so drop those (rc_drop_codified).
#   Fail (status 1) when the codified source is missing or unparseable.
effective_declared_checks() {
  local repo="$1" rulesets_json="$2" declared="$3" cq_name="code-quality" src out
  codeql_reusable_ruleset "$repo" && cq_name="$CODEQL_REUSABLE_RULESET_NAME"
  if jq -e --arg n "$cq_name" 'any(.[]?; .name == $n and .source_type == "Organization")' \
    >/dev/null 2>&1 <<< "$rulesets_json"; then
    printf '%s\n' "$declared"
    return 0
  fi
  src=$(jq -c . "$RULESETS_SRC_DIR/$cq_name.json" 2>/dev/null) && [[ -n "$src" ]] || return 1
  out=$(rc_drop_codified "$src" "$declared" 2>/dev/null) && [[ -n "$out" ]] || return 1
  printf '%s\n' "$out"
}

# check_declared_required_checks <repo> <rulesets_json> <default_branch>
# A repo may declare extra required status checks in .github/required-checks.json
# (standards/github-settings.md#repo-declared-required-checks, #1410), which
# apply-rulesets.sh merges into a repo-level `code-quality`, or, once code-quality
# is an org ruleset, into the repo-level `repo-required-checks` add-on. Enforce the
# declaration in reverse: every declared check must be live in one of the two,
# pinned to its declared app.
# No declaration (HTTP 404) is the common case and produces nothing. Fail closed:
# an unreadable or invalid declaration is a finding, never a pass.
check_declared_required_checks() {
  local repo="$1" rulesets_json="$2" default_branch="${3:-main}"
  local std_ref="standards/github-settings.md#repo-declared-required-checks"

  # Read the declaration directly (not gh_api, which hides the 404 that means
  # "declares nothing" behind the same failure as an outage).
  local raw err rc=0
  err=$(mktemp)
  raw=$(gh api -H "Accept: application/vnd.github.raw+json" \
    "repos/$ORG/$repo/contents/$RC_DECLARED_PATH" 2>"$err") && rc=0 || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    if grep -q 'HTTP 404' "$err"; then rm -f "$err"; return 0; fi
    rm -f "$err"
    # Keep any open declared-required-check-missing-* finding open: its check
    # could not run, so it must not be auto-closed as passing.
    mark_repo_inconclusive "$repo"
    add_finding "$repo" "rulesets" "declared-required-checks-unreadable" "error" \
      "Could not read \`$RC_DECLARED_PATH\` to verify the repo's declared required checks against \`code-quality\`. Treating as a finding, not a pass (fail closed)." \
      "$std_ref"
    return 0
  fi
  rm -f "$err"

  local declared reason
  err=$(mktemp)
  if ! declared=$(rc_declared_checks "$raw" 2>"$err"); then
    reason=$(head -c 300 "$err" 2>/dev/null || echo "unparseable")
    rm -f "$err"
    # The comparison did not run; keep any open missing-check finding open.
    mark_repo_inconclusive "$repo"
    add_finding "$repo" "rulesets" "declared-required-checks-invalid" "error" \
      "\`$RC_DECLARED_PATH\` is not a valid declaration ($reason), so apply-rulesets.sh refuses to update \`code-quality\` on this repo. Fix the file; see the standard for its format." \
      "$std_ref"
    return 0
  fi
  rm -f "$err"
  # Only audit the declarations the applier actually puts live with their own
  # pin (effective_declared_checks); under an org code-quality that is every
  # one, verified against the live rules below.
  local effective cq_file="code-quality"
  codeql_reusable_ruleset "$repo" && cq_file="$CODEQL_REUSABLE_RULESET_NAME"
  if ! effective=$(effective_declared_checks "$repo" "$rulesets_json" "$declared"); then
    mark_repo_inconclusive "$repo"
    add_finding "$repo" "rulesets" "declared-required-checks-source-invalid" "error" \
      "Cannot compare declared required checks: the codified source \`standards/rulesets/$cq_file.json\` is missing or unparseable. Fail closed." \
      "$std_ref"
    return 0
  fi
  declared="$effective"
  [[ "$declared" = "[]" ]] && return 0

  # Absence of code-quality is reported by check_rulesets (missing-code-quality).
  # The declared checks cannot be verified without it (or the add-on), so keep any open
  # declared-required-check-missing-* issue open. Only a repo that declares
  # checks is marked: marking every repo without code-quality would hold back
  # issue auto-closure fleet-wide.
  # Every code-quality (org and repo copy, during the cutover overlap), its
  # CodeQL-reusable variant (which carries the declared checks on a listed repo)
  # and the add-on: their rules are pooled, so a declared check enforced by any passes.
  local ids rs_id rs live='{"rules":[]}'
  ids=$(jq -r --arg a "$ADDON_RULESET" --arg v "$CODEQL_REUSABLE_RULESET_NAME" '.[]? | select(.name == "code-quality" or .name == $v or .name == $a or .source_type == "Organization") | .id' <<< "$rulesets_json" 2>/dev/null || echo "")
  if [[ -z "$ids" ]]; then
    mark_repo_inconclusive "$repo"
    return 0
  fi

  for rs_id in $ids; do
    rs=$(_fetch_ruleset "$repo" "$rs_id" "$rulesets_json")
    # An unfetchable code-quality ruleset is already a finding from
    # check_ruleset_contents; do not report it twice.
    if [[ -z "$rs" ]] || ! echo "$rs" | jq empty >/dev/null 2>&1; then
      mark_repo_inconclusive "$repo"
      return 0
    fi
    # A disabled (or evaluate-only) ruleset gates nothing: its checks do not count.
    if ! jq -e '(.enforcement // "active") == "active"' >/dev/null 2>&1 <<< "$rs"; then
      continue
    fi
    # Every pooled ruleset (repo or org copy, the add-on, other org rulesets) only
    # counts when it is a branch ruleset that targets the default branch
    # (included, and not excluded): a copy scoped to another branch enforces nothing here.
    if ! jq -e --arg b "refs/heads/$default_branch" "$RULESET_REF_JQ"'
        (.target // "branch") == "branch"
        and (.conditions == null or targets_default($b))' \
        >/dev/null 2>&1 <<< "$rs"; then
      continue
    fi
    live=$(jq -c --argjson rs "$rs" '.rules += ($rs.rules // [])' <<< "$live")
  done

  local context want have slug
  while IFS=$'\t' read -r context want have; do
    [[ -z "$context" ]] && continue
    slug=$(printf '%s' "$context" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')
    if [[ "$have" = "missing" ]]; then
      have="it is not required at all"
    else
      have="it is pinned to app \`$have\`"
    fi
    add_finding "$repo" "rulesets" "declared-required-check-missing-$slug" "error" \
      "\`$RC_DECLARED_PATH\` requires \`$context\` from app \`$want\`, but in the live \`code-quality\` / \`$ADDON_RULESET\` rulesets $have. Run \`scripts/apply-rulesets.sh --repo $ORG/$repo\` to converge." \
      "$std_ref"
  done < <(rc_missing_from_live "$declared" "$live")
}

# check_code_scanning_rule <repo> <default_branch>
check_code_scanning_rule() {
  local repo="$1" default_branch="$2"

  local floor
  floor=$(cs_floor_tools "$RULESETS_SRC_DIR/code-quality.json")
  if [[ -z "$floor" ]]; then
    add_finding "$repo" "rulesets" "code-scanning-rule-source-invalid" "error" \
      "Cannot audit code-scanning merge protection: the codified source \`standards/rulesets/code-quality.json\` has no \`code_scanning\` rule to compare against (missing, unparseable or malformed). Fail closed." \
      "$CODE_SCANNING_STANDARD_REF"
    return 0
  fi

  # Not gh_api(): on failure it retries and concatenates error bodies, and a
  # paginated array of pages must be flattened (jq -s 'add').
  local rules="" api_ok=0
  rules=$(gh api --paginate "repos/$ORG/$repo/rules/branches/$default_branch" 2>/dev/null | jq -cs 'add // []' 2>/dev/null) || api_ok=$?
  if [[ "$api_ok" -ne 0 ]] || ! jq -e 'type == "array"' >/dev/null 2>&1 <<< "$rules"; then
    add_finding "$repo" "rulesets" "code-scanning-rule-unreadable" "error" \
      "Could not read the rules that apply to \`$default_branch\` (\`GET repos/$ORG/$repo/rules/branches/$default_branch\`), so code-scanning merge protection could not be checked. Treating as a finding, not a pass (fail closed)." \
      "$CODE_SCANNING_STANDARD_REF"
    mark_repo_inconclusive "$repo"
    return 0
  fi

  local shortfall
  if ! shortfall=$(cs_floor_shortfall "$floor" "$rules" 2>/dev/null); then
    add_finding "$repo" "rulesets" "code-scanning-rule-uncomparable" "error" \
      "Could not compare the code-scanning rules on \`$default_branch\` against \`standards/rulesets/code-quality.json\`. Fail closed." \
      "$CODE_SCANNING_STANDARD_REF"
    mark_repo_inconclusive "$repo"
    return 0
  fi

  local remedy="Run \`scripts/apply-rulesets.sh --org code-quality\` for the org ruleset, or \`scripts/apply-rulesets.sh --repo $ORG/$repo code-quality\` where the repo still has its own copy (either adds the rule to \`code-quality\` and never lowers a stricter threshold); a repo that sets its own rulesets adds it to one of them at this floor or stricter."
  local tool field want have
  while IFS=$'\t' read -r tool field want have || [[ -n "$tool" ]]; do
    [[ -z "$tool" ]] && continue
    if [[ "$field" = "missing" ]]; then
      add_finding "$repo" "rulesets" "code-scanning-rule-missing" "error" \
        "No \`code_scanning\` rule for \`$tool\` applies to \`$default_branch\`, so a pull request can merge with open code-scanning alerts (GitHub's default blocks only \`high_or_higher\` security alerts, and only where a rule asks it to). The standard requires \`$tool\` with \`security_alerts_threshold\` \`medium_or_higher\` or stricter and \`alerts_threshold\` \`errors\` or stricter. $remedy" \
        "$CODE_SCANNING_STANDARD_REF"
    else
      add_finding "$repo" "rulesets" "code-scanning-rule-weak-$field" "error" \
        "The \`code_scanning\` rule for \`$tool\` on \`$default_branch\` sets \`$field\` to \`$have\`, weaker than the standard's floor \`$want\`. A stricter value passes; a weaker one lets alerts merge. $remedy" \
        "$CODE_SCANNING_STANDARD_REF"
    fi
  done <<< "$shortfall"
}

# ---------------------------------------------------------------------------
# Check: merge queue and strict (merge-queue ADR §7, docs/initiatives/merge-queue-adr.md)
# ---------------------------------------------------------------------------
# One read of the rules that apply to the default branch decides whether a queue
# is live (a merge_queue rule; classic-protection queues are not sanctioned) and
# whether strict ("require branches to be up to date") is on (any
# required_status_checks rule strict: the most restrictive wins). Severities the
# ADR left to the audit were ruled by sf-architect (2026-12-27):
#
#   strict-off-without-merge-queue   error    every repo: strict off, no queue
#   strict-enabled-with-merge-queue  warning  every repo: strict still on where
#                                             the queue is live (after the flip of
#                                             2026-12-30, only a repo-level ruleset
#                                             not yet re-applied)
#   merge-queue-rule-missing         error    merge-queue.json targets the repo,
#                                             no live rule (raised from warning on
#                                             2027-01-01, when include widened past
#                                             ring 0, ADR §6.1 step 3 and §7; the
#                                             per-repo apply stays a gated,
#                                             Maintainer-approved step). A repo
#                                             include does not name gets nothing.
#   merge-queue-parameter-drift-<p>  error    a live merge_queue parameter differs
#                                             from merge-queue.json (exact compare)
#   required-check-no-merge-group-<c>         a live or declared required context no
#                                    error where the queue is live,
#                                    warning where only targeted:
#                                             workflow triggering on merge_group
#                                             provides (or none provides at all)
#   unfiltered-push-trigger-<wf>     warning  a push trigger that also fires on the
#                                             queue's gh-readonly-queue/* branches
#
# The last two run only on a repo with a live queue or one merge-queue.json
# targets. merge-queue.json is absent until it is codified (#1841): then the
# targeted set is empty and rule-missing / drift skip, while the strict checks
# still run. A file that is present but unusable fails closed.
MERGE_QUEUE_STANDARD_REF="docs/initiatives/merge-queue-adr.md#7-compliance-checks"
MERGE_QUEUE_PROVIDER_REF="standards/ci-standards.md#centralization-tiers"

check_merge_queue() {
  local repo="$1" default_branch="${2:-main}" rulesets_json="${3:-}"

  local rules="" api_ok=0 facts
  rules=$(gh api --paginate "repos/$ORG/$repo/rules/branches/$default_branch" 2>/dev/null | jq -cs 'add // []' 2>/dev/null) || api_ok=$?
  if [[ "$api_ok" -ne 0 ]] || ! facts=$(mq_branch_facts "$rules"); then
    mark_repo_inconclusive "$repo"
    add_finding "$repo" "rulesets" "merge-queue-rules-unreadable" "error" \
      "Could not read the rules that apply to \`$default_branch\` (\`GET repos/$ORG/$repo/rules/branches/$default_branch\`), so the merge-queue and strict checks did not run. Treating as unknown, not as \"no queue\" or \"strict off\" (fail closed)." \
      "$MERGE_QUEUE_STANDARD_REF"
    return 0
  fi

  local queue strict
  queue=$(jq -r '.queue' <<< "$facts")
  strict=$(jq -r '.strict' <<< "$facts")

  if [[ "$strict" = "false" && "$queue" != "true" ]]; then
    add_finding "$repo" "rulesets" "strict-off-without-merge-queue" "error" \
      "No required-status-checks ruleset on \`$default_branch\` requires branches to be up to date (\`strict_required_status_checks_policy\` is false on every one) and no merge queue is live, so two pull requests that each passed alone can merge untested together. Strict has been off in the org rulesets since the strict flip (2026-12-30, merge-queue ADR §6.1 step 4), so re-applying \`code-quality\` does not restore it. Put the repo under the queue: add it to \`merge-queue.json\`'s \`include\` (an approved widening), then run \`scripts/apply-rulesets.sh --repo $ORG/$repo merge-queue\` (ADR §5, §6.1 step 3). Restoring strict is the fleet-wide rollback in ADR §8." \
      "$MERGE_QUEUE_STANDARD_REF"
  elif [[ "$strict" = "true" && "$queue" = "true" ]]; then
    add_finding "$repo" "rulesets" "strict-enabled-with-merge-queue" "warning" \
      "A merge queue is live on \`$default_branch\` but a required-status-checks ruleset still requires branches to be up to date (strict). Strict has been off in \`code-quality\`, \`code-quality-codeql-reusable\` and \`duplicate-decl-gate\` since the strict flip (2026-12-30, merge-queue ADR §6.1 step 4), but that org apply left repo-level rulesets untouched: the \`$ADDON_RULESET\` add-on (strict copied from \`code-quality\`) and any repo-level \`code-quality\` or \`code-quality-codeql-reusable\` copy on a repo no org ruleset covers. Run \`scripts/apply-rulesets.sh --repo $ORG/$repo\` (the weekly \`apply-repo-settings\` self-heal does the same) and verify strict is off." \
      "$MERGE_QUEUE_STANDARD_REF"
  fi

  # --- The codified merge-queue ruleset ------------------------------------
  local codified_file="$RULESETS_SRC_DIR/merge-queue.json" codified="" exp_params="" targeted=false trc=0
  if [[ ! -f "$codified_file" ]]; then
    : # Not codified yet: nothing targets the repo (logged once, in main).
  elif ! codified=$(jq -c . "$codified_file" 2>/dev/null) \
    || ! exp_params=$(jq -c '[.rules[]? | select(.type == "merge_queue") | .parameters][0]
        # Every parameter GitHub requires on a merge_queue rule, or the drift
        # compare would pass over a list or a partial object (fail closed).
        | select(type == "object" and (["merge_method", "grouping_strategy",
            "min_entries_to_merge", "min_entries_to_merge_wait_minutes",
            "max_entries_to_merge", "max_entries_to_build",
            "check_response_timeout_minutes"] - keys | length) == 0)' <<< "$codified" 2>/dev/null) \
    || [[ -z "$exp_params" ]]; then
    mark_repo_inconclusive "$repo"
    add_finding "$repo" "rulesets" "merge-queue-source-invalid" "error" \
      "Cannot audit the merge queue: the codified source \`standards/rulesets/merge-queue.json\` is unparseable or has no \`merge_queue\` rule parameters. Fail closed." \
      "$MERGE_QUEUE_STANDARD_REF"
    codified=""
  else
    mq_repo_targeted "$codified" "$repo" || trc=$?
    case "$trc" in
      0) targeted=true ;;
      1) ;;
      *)
        mark_repo_inconclusive "$repo"
        add_finding "$repo" "rulesets" "merge-queue-source-invalid" "error" \
          "Cannot tell whether \`standards/rulesets/merge-queue.json\` targets this repo: it has no \`conditions.repository_name\`. Fail closed." \
          "$MERGE_QUEUE_STANDARD_REF"
        codified="" ;;
    esac
  fi

  if [[ "$targeted" = true && "$queue" != "true" ]]; then
    add_finding "$repo" "rulesets" "merge-queue-rule-missing" "error" \
      "\`standards/rulesets/merge-queue.json\` targets this repo, but no \`merge_queue\` rule applies to \`$default_branch\`. Applying it (\`scripts/apply-rulesets.sh --repo $ORG/$repo merge-queue\`; \`merge_queue\` is repo-level only on Team, merge-queue ADR §5) is a separate, Maintainer-approved rollout step (merge-queue ADR §6.1); do not run it without that approval." \
      "$MERGE_QUEUE_STANDARD_REF"
  fi

  if [[ -n "$codified" && "$queue" = "true" ]]; then
    local live drift param expected actual slug seen=" " converge
    # The applier writes merge-queue only to a repo its include names, so a
    # remedy for a repo outside it cannot be the bare --repo apply.
    if [[ "$targeted" = true ]]; then
      converge="converge with \`scripts/apply-rulesets.sh --repo $ORG/$repo merge-queue\` (repo-level only on Team, merge-queue ADR §5)."
    else
      converge="note that \`merge-queue.json\`'s \`repository_name.include\` does not name this repo, so the applier refuses it: add the repo to \`include\` (an approved widening, merge-queue ADR §6.1) and then run \`scripts/apply-rulesets.sh --repo $ORG/$repo merge-queue\`, or fix or delete this repo's \`merge_queue\` ruleset by hand (merge-queue ADR §8)."
    fi
    while IFS= read -r live; do
      [[ -z "$live" ]] && continue
      if ! drift=$(jq -rn --argjson exp "$exp_params" --argjson act "$live" "$RULESET_DRIFT_JQ" 2>/dev/null); then
        mark_repo_inconclusive "$repo"
        add_finding "$repo" "rulesets" "merge-queue-parameter-uncomparable" "error" \
          "Could not compare the live \`merge_queue\` rule on \`$default_branch\` against \`standards/rulesets/merge-queue.json\`. Fail closed." \
          "$MERGE_QUEUE_STANDARD_REF"
        continue
      fi
      while IFS=$'\t' read -r param expected actual || [[ -n "$param" ]]; do
        [[ -z "$param" ]] && continue
        slug=$(printf '%s' "$param" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9_-')
        # Two live merge_queue rules drifting alike: report the parameter once.
        [[ "$seen" == *" $slug "* ]] && continue
        seen+="$slug "
        add_finding "$repo" "rulesets" "merge-queue-parameter-drift-$slug" "error" \
          "The live \`merge_queue\` rule on \`$default_branch\` has drifted on \`$param\` from \`standards/rulesets/merge-queue.json\`: expected \`$expected\`, actual \`$actual\`. Change the JSON first if the value should move (merge-queue ADR §3.1); otherwise $converge" \
          "$MERGE_QUEUE_STANDARD_REF"
      done <<< "$drift"
    done < <(jq -c '.queue_rules[].parameters' <<< "$facts")
  fi

  # --- Workflows: merge_group providers and push triggers -------------------
  [[ "$queue" = "true" || "$targeted" = true ]] || return 0
  check_merge_queue_workflows "$repo" "$default_branch" "$queue" "$(jq -c '.contexts' <<< "$facts")" \
    "$(jq -c '.app_pinned' <<< "$facts")" "$rulesets_json"
}

# check_merge_queue_workflows <repo> <default_branch> <queue_live> <live_contexts_json> [<app_pinned_json>] [<rulesets_json>]
# The required-check-no-merge-group and unfiltered-push-trigger halves of
# check_merge_queue: read every workflow once, then decide with the pure helpers.
# <app_pinned_json> is mq_branch_facts' app_pinned: requirements pinned to an
# app other than GitHub Actions, which no workflow job can satisfy.
# <rulesets_json> is the repo's ruleset list (check_rulesets); empty when it
# could not be read, and then every declaration is kept (the repo is already
# inconclusive for rulesets-unfetchable).
check_merge_queue_workflows() {
  local repo="$1" default_branch="$2" queue="$3" contexts="$4" pinned="${5:-[]}" rulesets_json="${6:-}"
  local no_mg_sev="warning"
  [[ "$queue" = "true" ]] && no_mg_sev="error"

  # Declared contexts (.github/required-checks.json). A 404 declares nothing;
  # an unreadable or invalid file is reported by check_declared_required_checks,
  # so here it only holds this check's open issues open.
  local raw err rc=0 declared
  err=$(mktemp)
  raw=$(gh api -H "Accept: application/vnd.github.raw+json" \
    "repos/$ORG/$repo/contents/$RC_DECLARED_PATH" 2>"$err") || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    response_is_http_404 "$(cat "$err")" || mark_checks_inconclusive "$repo" "required-check-no-merge-group*"
  elif declared=$(rc_declared_checks "$raw" 2>/dev/null); then
    # Audit only the effective declarations (effective_declared_checks), as
    # check_declared_required_checks does: under a repo-level code-quality the
    # applier keeps a codified entry over a same-context declaration, so that
    # declaration's app pin is never live. With the ruleset list unknown
    # (rulesets-unfetchable, repo already inconclusive) keep every declaration.
    local effective
    if [[ -n "$rulesets_json" ]]; then
      if effective=$(effective_declared_checks "$repo" "$rulesets_json" "$declared"); then
        declared="$effective"
      else
        # check_declared_required_checks reports the unusable source; keep every
        # declaration (never drop one unverified) and hold this check open.
        mark_checks_inconclusive "$repo" "required-check-no-merge-group*"
      fi
    fi
    contexts=$(jq -c --argjson d "$declared" '(. + [$d[].context]) | unique' <<< "$contexts")
    pinned=$(jq -c --argjson d "$declared" --argjson a "$MQ_ACTIONS_APP_ID" \
      '(. + [$d[] | select(.integration_id != $a) | {context, integration_id}]) | unique' <<< "$pinned")
  else
    mark_checks_inconclusive "$repo" "required-check-no-merge-group*"
  fi
  rm -f "$err"

  # A context pinned to another app cannot come from a workflow job (Actions
  # posts those): report it now, whatever the workflow reads below decide.
  local context apps slug
  while IFS=$'\t' read -r context apps; do
    [[ -z "$context" ]] && continue
    slug=$(printf '%s' "$context" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')
    add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "required-check-no-merge-group-$slug" "$no_mg_sev" \
      "Required check \`$context\` is pinned to app \`integration_id\` $apps, not GitHub Actions ($MQ_ACTIONS_APP_ID), so no workflow job can satisfy it and the audit cannot tell whether that app reports on merge groups. An app-posted context cannot be relied on to report on a merge queue ref (ci-standards.md, Required-check stubs must support \`merge_group\`): bind it to GitHub Actions and provide it from a workflow that triggers on \`merge_group\`, or stop requiring it. Under a queue the entry waits out \`check_response_timeout_minutes\` and is ejected (merge-queue ADR §3.3)." \
      "$MERGE_QUEUE_PROVIDER_REF"
  done < <(jq -r 'group_by(.context)[] | [.[0].context, ([.[].integration_id | tostring] | unique | join(", "))] | @tsv' <<< "$pinned")

  local names list_rc=0
  names=$(list_workflow_files "$repo") || list_rc=$?
  if [[ "$list_rc" -eq 1 ]]; then
    mark_checks_inconclusive "$repo" "required-check-no-merge-group*"
    mark_checks_inconclusive "$repo" "unfiltered-push-trigger*"
    add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "merge-queue-workflows-unreadable" "error" \
      "Could not list \`.github/workflows\`, so the merge-queue workflow checks (required checks reporting on \`merge_group\`, push triggers on queue branches) did not run. Fail closed." \
      "$MERGE_QUEUE_STANDARD_REF"
    return 0
  fi

  # Workflows are parsed with mikefarah yq v4 (preinstalled on GitHub's
  # ubuntu runners). Without it nothing can be decided: fail closed.
  if ! yq --version 2>/dev/null | grep -q 'mikefarah'; then
    mark_checks_inconclusive "$repo" "required-check-no-merge-group*"
    mark_checks_inconclusive "$repo" "unfiltered-push-trigger*"
    add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "merge-queue-workflows-unreadable" "error" \
      "The audit could not parse workflows (mikefarah \`yq\` v4 is not available where it ran), so the merge-queue workflow checks did not run for this repo. Fail closed: this is an audit-environment fault, not a repo change." \
      "$MERGE_QUEUE_STANDARD_REF"
    return 0
  fi

  # A workflow disabled in Actions never runs, so it provides nothing on a
  # merge group (its callees are read by path and run whatever their own
  # state). Unreadable states leave every provider verdict open: fail closed.
  local disabled
  # gh_api: the bounded retry the other audit reads use.
  if ! disabled=$(gh_api --paginate "repos/$ORG/$repo/actions/workflows?per_page=100" \
      --jq '.workflows[] | select(.state != "active") | .path' 2>/dev/null); then
    mark_checks_inconclusive "$repo" "required-check-no-merge-group*"
    mark_checks_inconclusive "$repo" "unfiltered-push-trigger*"
    add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "merge-queue-workflows-unreadable" "error" \
      "Could not read the Actions workflow states, so whether each required check's provider workflow is enabled could not be decided. Fail closed: re-run." \
      "$MERGE_QUEUE_STANDARD_REF"
    return 0
  fi

  local wfs='[]' wf body json wfacts unread="" entry callee ujob via held='[]' unresolved=""
  while IFS= read -r wf; do
    [[ "$wf" == *.yml || "$wf" == *.yaml ]] || continue
    # Only the first YAML document counts (GitHub reads one), so a stray
    # trailing `---` cannot turn the facts into two JSON values.
    if ! body=$(gh api -H "Accept: application/vnd.github.raw+json" \
        "repos/$ORG/$repo/contents/.github/workflows/$wf" 2>/dev/null) \
      || ! json=$(yq -o=json -I=0 'select(document_index == 0)' <<< "$body" 2>/dev/null) \
      || ! wfacts=$(mq_workflow_facts "$json" "$default_branch") || [[ -z "$wfacts" ]] \
      || ! entry=$(jq -c --arg f "$wf" --argjson x "$wfacts" '[{file: $f, facts: $x}]' 2>/dev/null <<< 'null'); then
      unread+="${unread:+, }\`$wf\`"
      continue
    fi
    if grep -qxF ".github/workflows/$wf" <<< "$disabled"; then
      wfacts=$(jq -c '.merge_group = false | .push_on_queue = false | .disabled = true' <<< "$wfacts")
      entry=$(jq -c --argjson x "$wfacts" '.[0].facts = $x' <<< "$entry")
    fi
    # An unresolved callee may define any inner job, so a required context
    # under its caller's prefix is undecided: hold those contexts open and
    # report the callee, but keep deciding the others. A caller no required
    # context runs through is moot.
    if ! entry=$(mq_resolve_inner_jobs "$repo" "$entry"); then
      while IFS= read -r ujob; do
        [[ -z "$ujob" ]] && continue
        callee=$(jq -r '.uses' <<< "$ujob")
        if via=$(mq_contexts_via_unresolved "$contexts" "[{\"file\":\"\",\"facts\":{\"jobs\":[$ujob]}}]" 2>/dev/null) \
          && via=$(jq -Rsc 'split("\n") | map(select(length > 0))' <<< "$via" 2>/dev/null); then
          [[ "$via" != "[]" ]] || continue
          held=$(jq -c --argjson v "$via" '(. + $v) | unique' <<< "$held")
          unresolved+="${unresolved:+, }\`$callee\` (called by \`$wf\`)"
        else
          # A helper failure counts as "may provide any": fail closed for all.
          unread+="${unread:+, }\`$callee\` (called by \`$wf\`)"
        fi
      done < <(jq -c '.[0].facts.jobs[] | select(.reusable and (has("inner") | not))' <<< "$entry")
    fi
    wfs=$(jq -c --argjson e "$entry" '. + $e' <<< "$wfs")
    if [[ "$(jq -r '.push_on_queue' <<< "$wfacts")" = "true" ]]; then
      add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "unfiltered-push-trigger-$wf" "warning" \
        "Workflow \`$wf\` has a \`push\` trigger that also fires on the merge queue's \`gh-readonly-queue/$default_branch/*\` branches (no branch filter, or one that matches them), so every queued group runs it twice. Filter it, e.g. \`branches: [$default_branch]\`." \
        "$MERGE_QUEUE_STANDARD_REF"
    fi
  done <<< "$names"

  # A workflow that could not be read or parsed may be the provider (with
  # merge_group) of any context, so no provider verdict is definite: report the
  # unreadable files instead, and hold the provider check open.
  if [[ -n "$unread" ]]; then
    mark_checks_inconclusive "$repo" "required-check-no-merge-group*"
    mark_checks_inconclusive "$repo" "unfiltered-push-trigger*"
    add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "merge-queue-workflows-unreadable" "error" \
      "Could not read or parse $unread (in \`.github/workflows\` unless named otherwise), so whether each required check reports on \`merge_group\` could not be decided (that file may be the provider). Fail closed: fix the file (one YAML document GitHub can parse) or re-run." \
      "$MERGE_QUEUE_STANDARD_REF"
    return 0
  fi

  # Contexts behind an unresolved callee: report the callee, hold each of
  # those contexts open, and decide the rest below.
  if [[ "$held" != "[]" ]]; then
    local hctx
    while IFS= read -r hctx; do
      [[ -z "$hctx" ]] && continue
      mark_checks_inconclusive "$repo" "required-check-no-merge-group-$(printf '%s' "$hctx" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
    done < <(jq -r '.[]' <<< "$held")
    add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "merge-queue-workflows-unreadable" "error" \
      "Could not resolve $unresolved, so whether \`$(jq -r 'join("`, `")' <<< "$held")\` reports on \`merge_group\` could not be decided (the callee defines those jobs). Fail closed for those checks: make the callee readable (and not itself a caller of another reusable) or re-run." \
      "$MERGE_QUEUE_STANDARD_REF"
    contexts=$(jq -c --argjson h "$held" '. - $h' <<< "$contexts")
  fi

  # A context pinned to another app cannot come from a workflow job (Actions
  # posts those), so it is reported below and never matched to a job.
  local missing
  contexts=$(jq -c --argjson p "$pinned" '. - [$p[].context]' <<< "$contexts")
  if ! missing=$(mq_contexts_no_merge_group "$contexts" "$wfs" 2>/dev/null); then
    mark_checks_inconclusive "$repo" "required-check-no-merge-group*"
    warn "Merge queue: could not compare the required contexts of $repo against its workflows"
    return 0
  fi

  local line rest context files exprs slug why

  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    # Split by hand: with IFS=$'\t' read, an empty middle field collapses
    # (tab is IFS whitespace) and the third column would land in the second.
    context=${line%%$'\t'*}; rest=${line#*$'\t'}
    files=${rest%%$'\t'*}; exprs=${rest#*$'\t'}
    slug=$(printf '%s' "$context" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')
    local dis="" pf ndis=0 nprov=0 verb="is" rest_note=""
    for pf in ${files//,/ }; do
      nprov=$((nprov + 1))
      grep -qxF ".github/workflows/$pf" <<< "$disabled" && { dis+="${dis:+, }\`$pf\`"; ndis=$((ndis + 1)); }
    done
    [[ "$ndis" -gt 1 ]] && verb="are"
    [[ "$ndis" -lt "$nprov" ]] && rest_note=" and the rest do not trigger on \`merge_group\`"
    if [[ -n "$dis" ]]; then
      why="it comes from \`${files//,/\`, \`}\`, where $dis $verb disabled in Actions (a disabled workflow never runs)$rest_note. Enable the provider and make sure it triggers on \`merge_group\`"
    elif [[ -n "$files" ]]; then
      why="it comes from \`${files//,/\`, \`}\`, which does not trigger on \`merge_group\`. Add a top-level \`merge_group:\` alongside \`pull_request\` (a caller stub's template carries it; reusables need nothing)"
    elif [[ -n "$exprs" ]]; then
      why="no workflow job in \`.github/workflows\` has it as a literal name, and \`${exprs//,/\`, \`}\` names a job only by a \`\${{ }}\` expression the audit cannot evaluate. Give that job a literal name (or a literal prefix) so the provider can be verified, and make sure its workflow triggers on \`merge_group\`"
    else
      why="no workflow in \`.github/workflows\` provides it (an app-posted context, CodeQL default setup, or a renamed job), so it can never report on a merge group. Provide it from a workflow that triggers on \`merge_group\`, or stop requiring it"
    fi
    add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "required-check-no-merge-group-$slug" "$no_mg_sev" \
      "Required check \`$context\` cannot report on a merge group: $why. Under a queue the entry waits out \`check_response_timeout_minutes\` and is ejected (merge-queue ADR §3.3)." \
      "$MERGE_QUEUE_PROVIDER_REF"
  done <<< "$missing"
}

# Add `inner` (the called workflow's jobs as [{name, matrix}]) to each
# reusable-caller job of a one-element [{file, facts}] entry, so a required
# "<caller> / <inner>" context is only matched by a job the called workflow
# really defines. A callee that could not be read or parsed, or that itself
# calls a reusable (nested, not resolved here), leaves its caller job without
# `inner`. Prints the entry; returns 1 when any callee was unresolved, so the
# caller fails closed for the contexts such a job could provide.
mq_resolve_inner_jobs() {
  local repo="$1" entry="$2" rc=0 u path ref owner_repo raw names
  while IFS= read -r u; do
    [[ -z "$u" ]] && continue
    if [[ "$u" == ./* ]]; then
      owner_repo="$ORG/$repo"; path=${u#./}; ref=""
    else
      ref=${u##*@}; path=${u%@*}
      owner_repo=$(cut -d/ -f1-2 <<< "$path"); path=${path#*/*/}
    fi
    if raw=$(gh api -H "Accept: application/vnd.github.raw+json" \
          "repos/$owner_repo/contents/$path${ref:+?ref=$(jq -rn --arg r "$ref" '$r | @uri')}" 2>/dev/null) \
      && names=$(yq -o=json -I=0 'select(document_index == 0)' <<< "$raw" 2>/dev/null \
        | jq -ce 'if (.jobs // {}) | any(.[]; .uses != null) then error("nested")
                  else [(.jobs // {}) | to_entries[]
                        | {name: ((.value.name // .key) | tostring),
                           matrix: ((.value.strategy | if type == "object" then .matrix else null end) != null)}] end' 2>/dev/null); then
      entry=$(jq -c --arg u "$u" --argjson n "$names" \
        '.[0].facts.jobs |= map(if .uses == $u then . + {inner: $n} else . end)' <<< "$entry")
    else
      rc=1
    fi
  done < <(jq -r '.[0].facts.jobs[] | select(.reusable) | .uses // empty' <<< "$entry" | sort -u)
  printf '%s\n' "$entry"
  return "$rc"
}

# ---------------------------------------------------------------------------
# Check: Ruleset bypass actors (every ruleset targeting the default branch)
# ---------------------------------------------------------------------------
# The standard (github-settings.md § "Bypass Actors — Required on Every Ruleset
# Targeting main") requires that EVERY ruleset whose conditions include the
# default branch grant always-bypass to BOTH:
#   1. the `combsmith-dependabot-automrg` GitHub App (Integration, actor_id 3167543)
#   2. the `OrganizationAdmin` role
# GitHub evaluates bypass eligibility independently per ruleset, so a missing
# actor on code-quality (or a legacy protect-branches / main ruleset) silently
# blocks Dependabot auto-merge or removes the emergency admin override even when
# pr-quality is correct. This logic previously lived only as a copy-paste shell
# snippet in the standard and was never enforced by the audit.
#
# Two correctness nuances the simple snippet missed:
#   - bypass_mode MUST be `always`. `pull_request` mode only applies when the
#     bypass actor opens the PR; Dependabot opens its own PRs, so a
#     `pull_request`-mode app bypass is rejected at merge time.
#   - The `Repository admin` role (RepositoryRole, actor_id 5) is NOT the
#     `OrganizationAdmin` role. It renders similarly in the UI but is repo-scoped
#     and does not satisfy the org-wide emergency-override requirement.
DEPENDABOT_APP_ACTOR_ID=3167543
# The one ruleset the Dependabot App must NOT bypass: under a merge queue the App
# goes through the queue (merge-queue ADR §3.1, §4.3, #1836), and a bypass would
# let it merge directly around it. OrganizationAdmin is still required there.
# Keep in lockstep with NO_APP_BYPASS_RULESETS in scripts/fix-ruleset-bypass.sh.
NO_APP_BYPASS_RULESETS=("merge-queue")

check_ruleset_bypass_actors() {
  local repo="$1" default_branch="$2" rulesets_json="$3"

  local std_ref="standards/github-settings.md#bypass-actors--required-on-every-ruleset-targeting-main"

  local ids
  ids=$(echo "$rulesets_json" | jq -r '.[].id' 2>/dev/null || echo "")
  [[ -z "$ids" ]] && return 0

  local rs_id
  for rs_id in $ids; do
    local rs
    rs=$(_fetch_ruleset "$repo" "$rs_id" "$rulesets_json")
    [[ -z "$rs" ]] && continue

    # Does this ruleset target the default branch? (RULESET_REF_JQ: the GitHub
    # aliases, a literal refs/heads/<default>, or an fnmatch pattern.)
    local targets_default
    targets_default=$(echo "$rs" | jq --arg db "refs/heads/$default_branch" "$RULESET_REF_JQ"' targets_default($db)' \
      2>/dev/null || echo "false")
    [[ "$targets_default" != "true" ]] && continue

    local rs_name
    rs_name=$(echo "$rs" | jq -r '.name' 2>/dev/null || echo "ruleset-$rs_id")
    # Stable, filesystem/label-safe slug for the finding id so findings don't
    # churn across runs. Ruleset names (pr-quality, code-quality, …) are stable.
    local slug
    slug=$(printf '%s' "$rs_name" | tr '[:upper:] /' '[:lower:]--' | tr -cd 'a-z0-9_-')
    [[ -z "$slug" ]] && slug="$rs_id"

    # GitHub returns bypass_actors only to a caller with write access to the
    # ruleset; for an org ruleset that is an org owner. Without the field the
    # list is unknown, not empty, so do not report a missing actor (#1668).
    # apply-rulesets.sh --org applies the codified bypass list.
    if jq -e '.source_type == "Organization" and (has("bypass_actors") | not)' >/dev/null 2>&1 <<< "$rs"; then
      # Unverified, so keep this ruleset's open ruleset-bypass-* issues from
      # auto-closing. Only those: the rest of the repo's findings were checked.
      mark_checks_inconclusive "$repo" "ruleset-bypass-*-$slug"
      continue
    fi

    # --- Bypass actor check (single jq invocation) ------------------------
    local oa_always oa_any repo_admin dep_always dep_any
    local bypass_info
    bypass_info=$(jq -r --argjson id "$DEPENDABOT_APP_ACTOR_ID" '
      [
        ([.bypass_actors[]? | select(.actor_type=="OrganizationAdmin" and .bypass_mode=="always")] | length > 0),
        ([.bypass_actors[]? | select(.actor_type=="OrganizationAdmin")] | length > 0),
        ([.bypass_actors[]? | select(.actor_type=="RepositoryRole" and .actor_id==5)] | length > 0),
        ([.bypass_actors[]? | select(.actor_type=="Integration" and .actor_id==$id and .bypass_mode=="always")] | length > 0),
        ([.bypass_actors[]? | select(.actor_type=="Integration" and .actor_id==$id)] | length > 0)
      ] | map(tostring) | join(" ")
    ' <<< "$rs" 2>/dev/null || echo "false false false false false")
    [[ -z "$bypass_info" ]] && bypass_info="false false false false false"
    read -r oa_always oa_any repo_admin dep_always dep_any <<< "$bypass_info"

    if [[ "$oa_always" != "true" ]]; then
      if [[ "$oa_any" = "true" ]]; then
        add_finding "$repo" "rulesets" "ruleset-bypass-orgadmin-mode-$slug" "error" \
          "Ruleset \`$rs_name\` (targets \`$default_branch\`) grants \`OrganizationAdmin\` bypass but not with \`bypass_mode: always\`. The standard requires \`always\` for emergency admin override on every ruleset targeting the default branch." \
          "$std_ref"
      elif [[ "$repo_admin" = "true" ]]; then
        add_finding "$repo" "rulesets" "ruleset-bypass-orgadmin-$slug" "error" \
          "Ruleset \`$rs_name\` (targets \`$default_branch\`) grants bypass to the **Repository admin** role (RepositoryRole id 5), not the **OrganizationAdmin** role required by the standard. Repository admin is repo-scoped and does not satisfy the org-wide emergency-override requirement. Add \`OrganizationAdmin\` with \`bypass_mode: always\`." \
          "$std_ref"
      else
        add_finding "$repo" "rulesets" "ruleset-bypass-orgadmin-$slug" "error" \
          "Ruleset \`$rs_name\` (targets \`$default_branch\`) is missing the required \`OrganizationAdmin\` bypass actor (\`bypass_mode: always\`) for emergency admin override." \
          "$std_ref"
      fi
    fi

    # --- combsmith-dependabot-automrg app ---------------------------------
    if [[ " ${NO_APP_BYPASS_RULESETS[*]} " == *" $rs_name "* ]]; then
      if [[ "$dep_any" = "true" ]]; then
        add_finding "$repo" "rulesets" "ruleset-bypass-dependabot-forbidden-$slug" "error" \
          "Ruleset \`$rs_name\` (targets \`$default_branch\`) grants the \`combsmith-dependabot-automrg\` app (id $DEPENDABOT_APP_ACTOR_ID) bypass. Dependabot PRs go through the merge queue (merge-queue ADR §4.3); a bypass here lets the App merge directly around it. Remove the App from this ruleset's bypass actors: \`scripts/apply-rulesets.sh --repo $ORG/$repo $rs_name\` applies the codified list when \`$rs_name.json\`'s \`repository_name.include\` names this repo (\`$rs_name\` is repo-level only on Team, merge-queue ADR §5); otherwise remove it by hand." \
          "$std_ref"
      fi
      continue
    fi
    if [[ "$dep_always" != "true" ]]; then
      if [[ "$dep_any" = "true" ]]; then
        add_finding "$repo" "rulesets" "ruleset-bypass-dependabot-mode-$slug" "error" \
          "Ruleset \`$rs_name\` (targets \`$default_branch\`) grants the \`combsmith-dependabot-automrg\` app (id $DEPENDABOT_APP_ACTOR_ID) bypass but with the wrong mode. \`pull_request\` mode only applies when the bypass actor opens the PR; Dependabot opens its own PRs, so its merge API calls are rejected. Set \`bypass_mode: always\`." \
          "$std_ref"
      else
        add_finding "$repo" "rulesets" "ruleset-bypass-dependabot-$slug" "error" \
          "Ruleset \`$rs_name\` (targets \`$default_branch\`) is missing the required \`combsmith-dependabot-automrg\` app (id $DEPENDABOT_APP_ACTOR_ID) bypass actor (\`bypass_mode: always\`). Without it, Dependabot auto-merge API calls are rejected by this ruleset — GitHub evaluates bypass per-ruleset, so it must be present on every ruleset targeting the default branch, not only \`pr-quality\`." \
          "$std_ref"
      fi
    fi
  done
}

# ---------------------------------------------------------------------------
# Check: Legacy / non-sanctioned rulesets on the default branch
# ---------------------------------------------------------------------------
# The sanctioned rulesets are the codified ones that target a default branch
# (`pr-quality`, `code-quality`, `duplicate-decl-gate`, `merge-queue`) and
# the `repo-required-checks` add-on that apply-rulesets.sh keeps a repo's declared
# checks in once code-quality is an org ruleset (#1668), and
# `code-quality-codeql-reusable`, which replaces code-quality on the repos in
# CODEQL_REUSABLE_RULESET_REPOS (#1706)
# (standards/github-settings.md § Repository Rulesets). Org rulesets are never
# reported here: a repo admin cannot delete them, and their required checks count
# as covered. Classic
# `protect-branches` rules and ad-hoc `main` rulesets are deprecated and MUST be
# migrated into the sanctioned rulesets and deleted. A leftover legacy
# ruleset is drift: it duplicates protections, and — because GitHub evaluates
# bypass per-ruleset — it is a second place every bypass actor must be kept in
# sync (the exact trap that produced the inconsistent OrganizationAdmin /
# RepositoryAdmin bypass state across the fleet).
#
# Deleting a legacy ruleset is only safe once every required status check it
# carries is ALSO required by a sanctioned ruleset; otherwise deletion silently
# drops a merge gate. This check computes that migration delta and reports it so
# remediation is deterministic: "safe to delete" vs the exact checks to migrate
# first.
SANCTIONED_RULESETS=("pr-quality" "code-quality" "$CODEQL_REUSABLE_RULESET_NAME" "duplicate-decl-gate" "merge-queue" "$ADDON_RULESET")

check_legacy_rulesets() {
  local repo="$1" default_branch="$2" rulesets_json="$3"

  local std_ref="standards/github-settings.md#repository-rulesets"

  local ids
  ids=$(echo "$rulesets_json" | jq -r '.[].id' 2>/dev/null || echo "")
  [[ -z "$ids" ]] && return 0

  # jq snippet: does a ruleset (full JSON on stdin) target the default branch?
  # The shared RULESET_REF_JQ, so it agrees with check_ruleset_bypass_actors.
  local targets_jq="$RULESET_REF_JQ"' targets_default($db)'

  # Pass 1: fetch every default-branch ruleset once, caching name + JSON, and
  # accumulate the set of status-check contexts required by the SANCTIONED
  # rulesets (the coverage that will remain after a legacy ruleset is deleted).
  local sanctioned_ctx=""        # newline-separated contexts
  declare -A rs_cache=()         # rs_id -> full JSON (only default-branch ones)
  declare -A rs_name_cache=()    # rs_id -> name
  declare -A rs_org_cache=()     # rs_id -> "true" for an org ruleset
  local rs_id rs targets rs_name cq_outgoing="$CODEQL_REUSABLE_RULESET_NAME"
  codeql_reusable_ruleset "$repo" && cq_outgoing="code-quality"
  for rs_id in $ids; do
    rs=$(_fetch_ruleset "$repo" "$rs_id" "$rulesets_json")
    [[ -z "$rs" ]] && continue
    targets=$(echo "$rs" | jq --arg db "refs/heads/$default_branch" "$targets_jq" 2>/dev/null || echo "false")
    [[ "$targets" != "true" ]] && continue

    rs_name=$(echo "$rs" | jq -r '.name' 2>/dev/null || echo "ruleset-$rs_id")
    rs_cache["$rs_id"]="$rs"
    rs_name_cache["$rs_id"]="$rs_name"
    rs_org_cache["$rs_id"]=$(echo "$rs" | jq -r '.source_type == "Organization"' 2>/dev/null || echo "false")

    # Only an actively enforced ruleset counts as replacement coverage: a
    # disabled or evaluate-only one gates nothing, so deleting a legacy ruleset
    # on its strength would drop the only real enforcement.
    # The repo's other code-quality ruleset (the variant on an unlisted repo,
    # code-quality on a listed one) is outgoing: the next apply deletes it, so
    # it is never replacement coverage (#1706). An org ruleset of that name is.
    if [[ "$rs_name" = "$cq_outgoing" && "${rs_org_cache[$rs_id]}" != "true" ]]; then
      continue
    fi
    if { [[ " ${SANCTIONED_RULESETS[*]} " == *" $rs_name "* ]] || [[ "${rs_org_cache[$rs_id]}" = "true" ]]; } \
      && jq -e '(.enforcement // "active") == "active"' >/dev/null 2>&1 <<< "$rs"; then
      local ctx
      ctx=$(echo "$rs" | jq -r '[.rules[]? | select(.type=="required_status_checks") | .parameters.required_status_checks[]? | "\(.context)\t\(.integration_id // "")"] | .[]' 2>/dev/null || echo "")
      [[ -n "$ctx" ]] && sanctioned_ctx+="$ctx"$'\n'
    fi
  done

  # Pass 2: flag every non-sanctioned default-branch ruleset and compute the
  # set of required checks it carries that are NOT covered by the sanctioned
  # rulesets — the checks that must be migrated before it is safe to delete.
  for rs_id in "${!rs_cache[@]}"; do
    rs_name="${rs_name_cache[$rs_id]}"
    [[ " ${SANCTIONED_RULESETS[*]} " == *" $rs_name "* ]] && continue
    [[ "${rs_org_cache[$rs_id]}" = "true" ]] && continue

    rs="${rs_cache[$rs_id]}"
    local slug
    slug=$(printf '%s' "$rs_name" | tr '[:upper:] /' '[:lower:]--' | tr -cd 'a-z0-9_-')
    [[ -z "$slug" ]] && slug="$rs_id"

    local legacy_ctx uncovered=""
    legacy_ctx=$(echo "$rs" | jq -r '[.rules[]? | select(.type=="required_status_checks") | .parameters.required_status_checks[]? | "\(.context)\t\(.integration_id // "")"] | .[]' 2>/dev/null || echo "")
    local c lctx lapp
    while IFS=$'\t' read -r lctx lapp; do
      [[ -z "$lctx" ]] && continue
      # Covered by the same context and, when the legacy entry is app-pinned,
      # the same app (an unpinned legacy entry accepts any app).
      if [[ -n "$lapp" ]]; then
        c="$lctx"$'\t'"$lapp"
        grep -qxF "$c" <<< "$sanctioned_ctx" && continue
      else
        awk -F'\t' -v k="$lctx" '$1 == k { f = 1 } END { exit !f }' <<< "$sanctioned_ctx" && continue
      fi
      uncovered+="\`$lctx\`${lapp:+ (app $lapp)} "
    done <<< "$legacy_ctx"

    local migrate_note
    if [[ -n "$uncovered" ]]; then
      migrate_note="**Migrate before deleting** — these required checks are not yet required by a sanctioned or org ruleset, so deleting this ruleset would drop them as merge gates: ${uncovered}Declare them in \`$RC_DECLARED_PATH\` (each with its \`integration_id\`) so \`scripts/apply-rulesets.sh\` merges them into \`code-quality\` (or the \`$ADDON_RULESET\` add-on once code-quality is an org ruleset), then delete this ruleset."
    else
      migrate_note="Every required check it carries is already required by a sanctioned ruleset, so it is **safe to delete** (e.g. \`gh api -X DELETE repos/$ORG/$repo/rulesets/$rs_id\`)."
    fi

    add_finding "$repo" "rulesets" "legacy-ruleset-$slug" "error" \
      "Legacy ruleset \`$rs_name\` (id $rs_id) targets the default branch. Only the sanctioned rulesets (${SANCTIONED_RULESETS[*]}) and org rulesets belong there; classic \`protect-branches\` / ad-hoc \`main\` rulesets are deprecated and must be migrated into the two sanctioned rulesets and removed (a duplicate ruleset is a second place every bypass actor must be kept in sync). $migrate_note" \
      "$std_ref"
  done
}

# ---------------------------------------------------------------------------
# Check: CODEOWNERS
# ---------------------------------------------------------------------------
check_codeowners() {
  local repo="$1"

  # CODEOWNERS can be in .github/, root, or docs/ (probed in GitHub's actual
  # precedence order: .github/CODEOWNERS → CODEOWNERS → docs/CODEOWNERS).
  local found=false
  local codeowners_content=""
  # #437: distinguish a genuinely-absent file (a deterministic HTTP 404 on every
  # candidate path) from a transient/auth read error (non-404), so a blip never
  # becomes a false `missing-codeowners` finding that spends a whole dev-lead run
  # confirming a file that was there all along. Mirrors check_check_suite_prefs
  # (#487): capture the raw response + status that gh_api's `--jq` masks, retry
  # non-deterministic failures, and treat any non-404 failure as inconclusive.
  local any_unreadable=false
  for path in .github/CODEOWNERS CODEOWNERS docs/CODEOWNERS; do
    local raw="" rc=1 i
    for i in 1 2 3; do
      raw=$(gh api "repos/$ORG/$repo/contents/$path" 2>&1) && rc=0 || rc=$?
      [[ "$rc" -eq 0 ]] && break
      # 404 is deterministic — the file is not at this path; stop retrying it.
      response_is_http_404 "$raw" && break
      [[ "$i" -lt 3 ]] && sleep $((i * 2))
    done
    if [[ "$rc" -ne 0 ]]; then
      # Non-404 failure (auth/scope/network/5xx/rate-limit) → inconclusive path.
      response_is_http_404 "$raw" || any_unreadable=true
      continue
    fi
    local content decoded
    # An empty CODEOWNERS file comes back as `"content": ""`, which is still a
    # present file (reported as codeowners-empty, not missing). Require a string
    # `.content` field rather than a non-empty value.
    printf '%s' "$raw" | jq -e 'type == "object" and (.content | type) == "string"' >/dev/null 2>&1 || continue
    content=$(printf '%s' "$raw" | jq -r '.content')
    # The contents API returns the body as base64. Reject anything that does not
    # cleanly decode so an error body can never leak in as owner lines (#370).
    decoded=$(printf '%s' "$content" | base64 -d 2>/dev/null) || continue
    found=true
    codeowners_content="$decoded"
    break
  done

  if [[ "$found" = false ]]; then
    if [[ "$any_unreadable" = true ]]; then
      # Could not determine presence — do NOT file a `missing` finding (#437).
      add_finding "$repo" "settings" "codeowners-unreadable" "warning" \
        "Could not read CODEOWNERS (transient/auth error, not a 404) — verify GH_TOKEN scope and repo access. CODEOWNERS presence was not evaluated this run; NOT filed as missing to avoid a false finding." \
        "standards/codeowners-standard.md"
      return 0
    fi
    add_finding "$repo" "settings" "missing-codeowners" "error" \
      "No \`CODEOWNERS\` file found — required for code owner review enforcement (pr-quality ruleset)" \
      "standards/codeowners-standard.md"
    return 0
  fi

  # Extract non-comment, non-blank owner lines (stripping carriage returns and
  # inline `#` comments) for accurate matching. Each such line has the form:
  #   <pattern> <owner1> [<owner2> ...]
  # Standard (codeowners-standard.md):
  #   1. @combsmith/org-leads MUST be the FIRST owner on every line.
  #   2. Additional teams (@combsmith/<slug>) are allowed on path-specific rules;
  #      the default `*` catch-all rule MUST list only `@combsmith/org-leads`.
  #   3. Individual users and non-org owners are forbidden — every owner token
  #      must be a team in the form `@combsmith/<slug>`.
  local owner_lines
  owner_lines=$(printf '%s\n' "$codeowners_content" \
    | tr -d '\r' \
    | grep -v '^[[:space:]]*#' \
    | sed -E 's/[[:space:]]+#.*$//' \
    | grep -v '^[[:space:]]*$' || true)

  if [[ -z "$owner_lines" ]]; then
    add_finding "$repo" "settings" "codeowners-empty" "error" \
      "CODEOWNERS file has no owner lines (only comments/blank)" \
      "standards/codeowners-standard.md"
    return 0
  fi

  # Rule 1: @combsmith/org-leads MUST be the first owner on every line
  # (the first whitespace-separated token after the pattern, normalizing any
  # `\ ` escaped spaces inside the path pattern first).
  local bad_first_owner=""
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    # Collapse `\ ` escaped spaces in the pattern so awk $2 is the first owner token
    local first_owner
    first_owner=$(printf '%s\n' "$line" | sed 's/\\ /\\x20/g' | awk '{print $2}')
    if [[ "$first_owner" != "@${ORG}/org-leads" ]]; then
      bad_first_owner="$line"
      break
    fi
  done <<< "$owner_lines"
  if [[ -n "$bad_first_owner" ]]; then
    add_finding "$repo" "settings" "codeowners-org-leads-not-first" "error" \
      "CODEOWNERS owner lines must list \`@${ORG}/org-leads\` as the FIRST owner. Offending line: \`$bad_first_owner\`" \
      "standards/codeowners-standard.md"
  fi

  # Rule 3: no individual users, non-org owners, or malformed team slugs —
  # every owner token (fields 2..NF on each owner line after normalizing `\ `
  # escaped spaces in the pattern) must match `@combsmith/<team-slug>` where
  # GitHub team slugs are lowercase alphanumeric and hyphens (`[a-z0-9-]+`).
  local individual_owners
  individual_owners=$(printf '%s\n' "$owner_lines" \
    | sed 's/\\ /\\x20/g' \
    | awk -v org="$ORG" '{
        for (i = 2; i <= NF; i++) {
          if ($i ~ /^#/) break
          if ($i !~ ("^@" org "/[a-z0-9-]+$")) print $i
        }
      }' \
    | sort -u || true)
  if [[ -n "$individual_owners" ]]; then
    local joined
    joined=$(echo "$individual_owners" | tr '\n' ' ')
    add_finding "$repo" "settings" "codeowners-individual-users" "error" \
      "CODEOWNERS contains forbidden individual user, non-org, or invalid-slug owners: ${joined% } — only teams (@${ORG}/<slug>) are allowed; manage membership via teams" \
      "standards/codeowners-standard.md"
  fi

  # Catch-all `*` rule: a default `*` pattern should exist so files unmatched by
  # any path-specific rule still have an owner, and it must list ONLY
  # `@combsmith/org-leads` (additional teams belong on path-specific rules only,
  # otherwise they can satisfy `require_code_owner_review` repo-wide).
  if ! sed 's/\\ /\\x20/g' <<< "$owner_lines" | awk '{print $1}' | grep -xF '*' > /dev/null; then
    add_finding "$repo" "settings" "codeowners-no-catchall" "warning" \
      "CODEOWNERS has no default \`*\` catch-all pattern — files not matched by a path rule will have no owner and \`require_code_owner_review\` will not apply to them" \
      "standards/codeowners-standard.md"
  else
    local bad_catchall=""
    # Read the whole stream (no early `exit`) so printf never hits EPIPE under
    # ignored SIGPIPE + pipefail; print only the first offending line.
    bad_catchall=$(awk '$1 == "*" && NF > 2 && !seen { print; seen=1 }' <<< "$owner_lines")
    if [[ -n "$bad_catchall" ]]; then
      add_finding "$repo" "settings" "codeowners-catchall-extra-owners" "error" \
        "Default \`*\` catch-all line in CODEOWNERS must list ONLY \`@${ORG}/org-leads\` (\`* @${ORG}/org-leads\`); assign additional teams on path-specific rules instead. Offending line: \`$bad_catchall\`" \
        "standards/codeowners-standard.md"
    fi
  fi
}

# ---------------------------------------------------------------------------
# Check: SonarCloud project properties
# ---------------------------------------------------------------------------
check_sonarcloud() {
  local repo="$1"

  # Only check if sonarcloud.yml exists
  if gh_api "repos/$ORG/$repo/contents/.github/workflows/sonarcloud.yml" --jq '.name' > /dev/null 2>&1; then
    if ! gh_api "repos/$ORG/$repo/contents/sonar-project.properties" --jq '.name' > /dev/null 2>&1; then
      add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "missing-sonar-properties" "warning" \
        "SonarCloud workflow exists but \`sonar-project.properties\` is missing" \
        "standards/ci-standards.md#3-sonarcloud-analysis-sonarcloudyml"
    fi
  fi
}

# ---------------------------------------------------------------------------
# Check: SonarCloud S7637 first-party reusable-ref exemption (#498)
#
# SonarCloud's githubactions:S7637 ("pin actions to a full-length commit SHA")
# fires on first-party combsmith/.github(-private) reusable-ref caller
# stubs that the org standard intentionally pins by moving channel/tag rather
# than SHA (see check_action_pinning's exemption and the Action Pinning Policy).
# The two policies are otherwise mutually exclusive on a single pin, so each
# SonarCloud-gated repo must carry a NARROW sonar.issue.ignore that suppresses
# S7637 only on the thin caller-stub workflow files — never a blanket
# workflows/*.yml exclusion, which would also drop SHA-pin enforcement on the
# third-party actions in ci.yml/sonarcloud.yml.
#
# classify_sonar_s7637_exemption echoes exactly one verdict for a given
# sonar-project.properties body:
#   present   — at least one issue-ignore criterion suppresses
#               githubactions:S7637 and every such criterion targets specific
#               caller-stub files (no blanket workflow glob).
#   too-broad — an S7637 criterion uses a blanket resourceKey (the filename
#               segment carries a wildcard, e.g. workflows/*.yml or *.yml, or
#               the pattern is a bare **). This also exempts third-party actions
#               and violates the org policy.
#   missing   — no criterion suppresses githubactions:S7637.
# ---------------------------------------------------------------------------
classify_sonar_s7637_exemption() {
  local content="$1"

  # Criterion keys whose ruleKey assigns githubactions:S7637 (whitespace around
  # the key/`=`/value is tolerated; properties keys are [A-Za-z0-9_]).
  local keys
  keys=$(printf '%s\n' "$content" \
    | grep -E '^[[:space:]]*sonar\.issue\.ignore\.multicriteria\.[A-Za-z0-9_]+\.ruleKey[[:space:]]*=[[:space:]]*githubactions:S7637[[:space:]]*$' \
    | sed -E 's/^[[:space:]]*sonar\.issue\.ignore\.multicriteria\.([A-Za-z0-9_]+)\.ruleKey.*/\1/' || true)

  if [[ -z "$keys" ]]; then
    echo "missing"
    return 0
  fi

  local key resourcekey base broad=0
  while IFS= read -r key; do
    [[ -z "$key" ]] && continue
    resourcekey=$(printf '%s\n' "$content" \
      | grep -E "^[[:space:]]*sonar\\.issue\\.ignore\\.multicriteria\\.${key}\\.resourceKey[[:space:]]*=" \
      | sed -E 's/^[^=]*=[[:space:]]*//; s/[[:space:]]*$//' | sed -n '1p' || true)
    # A criterion is blanket (too broad) when the filename segment carries a
    # wildcard — e.g. **/.github/workflows/*.yml, *.yml — or the whole pattern
    # is a bare **. Such a pattern also matches ci.yml and would drop S7637 on
    # the third-party actions there.
    base="${resourcekey##*/}"
    if [[ "$resourcekey" = "**" ]] || case "$base" in *'*'* | *'?'*) true ;; *) false ;; esac; then
      broad=1
    fi
  done <<< "$keys"

  if [[ "$broad" -eq 1 ]]; then
    echo "too-broad"
  else
    echo "present"
  fi
}

# ---------------------------------------------------------------------------
# Inline S7637 suppression marker on first-party caller stubs (#549)
#
# Canonical mechanism (supersedes the per-file sonar-project.properties approach):
# the inline `# NOSONAR(githubactions:S7637)` marker on the channel-pinned
# first-party reusable-ref `uses:` line travels WITH the caller-stub file, so
# adopters inherit the exemption on copy with zero per-repo properties entries.
#
# classify_inline_s7637_marker echoes exactly one verdict for a single workflow
# file's decoded content:
#   present — every channel-pinned first-party reusable-ref `uses:` line carries
#             the inline `NOSONAR(githubactions:S7637)` marker.
#   missing — at least one channel-pinned first-party reusable-ref line lacks the
#             marker; SonarCloud's githubactions:S7637 would fire on it.
#   n/a     — the file has no channel-pinned first-party reusable ref (it is
#             SHA-pinned — which already satisfies S7637 — or carries no
#             first-party reusable ref at all), so no inline marker is required.
# ---------------------------------------------------------------------------
classify_inline_s7637_marker() {
  local content="$1"

  # First-party reusable-workflow `uses:` lines (channel- or SHA-pinned).
  local uses_lines
  uses_lines=$(printf '%s\n' "$content" \
    | grep -E '^[[:space:]]*uses:[[:space:]]*combsmith/\.github(-private)?/\.github/workflows/[^@[:space:]]+@' || true)

  if [[ -z "$uses_lines" ]]; then
    echo "n/a"
    return 0
  fi

  local line ref channel_seen=0 missing=0
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    # The pinned ref is the token after the first '@', up to whitespace/comment.
    ref=$(printf '%s\n' "$line" | sed -E 's/^[^@]*@([^[:space:]#]+).*/\1/')
    # A 40-char hex SHA pin already satisfies S7637 — no inline marker needed.
    if grep -qE '^[0-9a-f]{40}$' <<< "$ref"; then
      continue
    fi
    channel_seen=1
    if ! grep -qF 'NOSONAR(githubactions:S7637)' <<< "$line"; then
      missing=1
    fi
  done <<< "$uses_lines"

  if [[ "$channel_seen" -eq 0 ]]; then
    echo "n/a"
  elif [[ "$missing" -eq 1 ]]; then
    echo "missing"
  else
    echo "present"
  fi
}

# check_sonar_s7637_exemption <repo> — verify that repos running SonarCloud
# carry the required NOSONAR(githubactions:S7637) marker on secrets:inherit lines.
check_sonar_s7637_exemption() {
  local repo="$1"

  # Only relevant when the repo actually runs SonarCloud analysis.
  gh_api "repos/$ORG/$repo/contents/.github/workflows/sonarcloud.yml" --jq '.name' > /dev/null 2>&1 || return 0

  # Canonical (#549): scan the repo's caller-stub workflows for the inline
  # `# NOSONAR(githubactions:S7637)` marker. If every channel-pinned first-party
  # reusable-ref stub carries it, the repo is exempt with no per-file
  # sonar-project.properties entries needed.
  local workflows wf wf_content wf_decoded inline_verdict
  local inline_seen=0 inline_missing=0
  workflows=$(gh_api "repos/$ORG/$repo/contents/.github/workflows" --jq '.[].name' 2>/dev/null || echo "")
  for wf in $workflows; do
    case "$wf" in *.yml | *.yaml) ;; *) continue ;; esac
    wf_content=$(gh_api "repos/$ORG/$repo/contents/.github/workflows/$wf" --jq '.content' 2>/dev/null || echo "")
    [[ -z "$wf_content" ]] && continue
    wf_decoded=$(echo "$wf_content" | base64 -d 2>/dev/null || echo "")
    [[ -z "$wf_decoded" ]] && continue
    inline_verdict=$(classify_inline_s7637_marker "$wf_decoded")
    case "$inline_verdict" in
      present) inline_seen=1 ;;
      missing) inline_seen=1; inline_missing=1 ;;
    esac
  done

  # Every channel-pinned first-party stub carries the inline marker → exempt.
  if [[ "$inline_seen" -eq 1 ]] && [[ "$inline_missing" -eq 0 ]]; then
    return 0
  fi

  # Legacy per-file mechanism — accepted during the transition (#549). A repo
  # whose stubs are not yet inline-marked is still compliant if its
  # sonar-project.properties carries the narrow per-stub exemption.
  local content decoded
  content=$(gh_api "repos/$ORG/$repo/contents/sonar-project.properties" --jq '.content' 2>/dev/null || echo "")
  if [[ -z "$content" ]]; then
    # No properties file. Flag only when a stub needs but lacks the inline marker
    # (a missing properties file itself is reported by check_sonarcloud).
    if [[ "$inline_missing" -eq 1 ]]; then
      add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "sonar-s7637-exemption-missing" "warning" \
        "First-party caller stub(s) carry a channel-pinned reusable ref (\`@<name>/stable\`, \`@v1\`/\`@v2\`) without the inline \`# NOSONAR(githubactions:S7637)\` marker, and there is no legacy \`sonar-project.properties\` exemption. SonarCloud will flag them as unpinned actions even though the org exempts them from SHA-pinning. Add the inline marker to each channel-pinned first-party \`uses:\` line (canonical), or the legacy per-stub \`sonar.issue.ignore\` entry." \
        "standards/ci-standards.md#sonarcloud-exemption-first-party-reusable-ref-s7637"
    fi
    return 0
  fi
  decoded=$(echo "$content" | base64 -d 2>/dev/null || echo "")
  [[ -z "$decoded" ]] && return 0

  local verdict
  verdict=$(classify_sonar_s7637_exemption "$decoded")

  case "$verdict" in
    missing)
      # Only a real gap when a channel-pinned first-party stub actually lacks the
      # inline marker; with no such stub there is nothing for S7637 to fire on.
      if [[ "$inline_missing" -eq 1 ]]; then
        add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "sonar-s7637-exemption-missing" "warning" \
          "No \`githubactions:S7637\` exemption found. SonarCloud will flag first-party reusable-ref caller stubs (\`@<name>/stable\`, \`@v1\`/\`@v2\`) as unpinned actions even though the org exempts them from SHA-pinning. Add the inline \`# NOSONAR(githubactions:S7637)\` marker to each channel-pinned first-party \`uses:\` line (canonical), or the legacy per-stub \`sonar.issue.ignore\` exemption in \`sonar-project.properties\`." \
          "standards/ci-standards.md#sonarcloud-exemption-first-party-reusable-ref-s7637"
      fi
      ;;
    too-broad)
      add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "sonar-s7637-exemption-too-broad" "error" \
        "\`sonar-project.properties\` suppresses \`githubactions:S7637\` with a blanket workflow-path \`resourceKey\` (e.g. \`workflows/*.yml\` or \`**\`). This also exempts third-party actions in \`ci.yml\`/\`sonarcloud.yml\` from SHA-pin enforcement. Scope the exemption to the individual caller-stub files instead, or migrate to the inline \`# NOSONAR(githubactions:S7637)\` marker." \
        "standards/ci-standards.md#sonarcloud-exemption-first-party-reusable-ref-s7637"
      ;;
  esac
}

# ---------------------------------------------------------------------------
# Check: inline SonarCloud suppression markers (#1613)
#
# The SonarCloud suppression ADR (docs/initiatives/sonarcloud-suppression-adr.md)
# allows suppressions only as inline markers that name the rule in the
# analyzer's syntax and give a reason. Two findings, both warnings:
#
#   nosonar-marker-invalid        a comment marker is bare, uses the wrong
#                                 rule-key syntax for its analyzer (e.g. a
#                                 python:S1234 key, which sonar-python
#                                 silently ignores), or has no reason.
#   sonar-issue-ignore-deprecated sonar-project.properties carries
#                                 sonar.issue.ignore.* keys (deprecated; the
#                                 legacy S7637 entries are migrated to markers).
#
# Candidate files come from one code-search call per repo (only files that
# mention the keyword), then each hit is fetched and checked with the shared
# nosonar_scan_content. Code search allows ~10 requests a minute, so each call
# is paced by SONAR_MARKER_SEARCH_DELAY seconds. A failed search marks the repo
# inconclusive rather than reporting it clean.
# ---------------------------------------------------------------------------
SONAR_MARKER_SEARCH_DELAY="${SONAR_MARKER_SEARCH_DELAY:-7}"
NOSONAR_STANDARD_REF="standards/ci-standards.md#sonarcloud-suppression-policy"

# nosonar_gh_read <api-path> <jq>: print the jq result. Returns 0 on success,
# 44 on a confirmed 404 (absent), 1 on any other failure (403, rate limit, 5xx).
# Non-404 failures are retried a few times before giving up.
nosonar_gh_read() {
  local out attempt
  for attempt in 1 2 3; do
    if out=$(timeout 120 gh api "$1" --jq "$2" 2>&1); then
      printf '%s\n' "$out"
      return 0
    fi
    if response_is_http_404 "$out"; then
      return 44
    fi
    [[ "$attempt" -lt 3 ]] && sleep $((attempt * 2))
  done
  return 1
}

check_nosonar_markers() {
  local repo="$1"

  # Only relevant when the repo actually runs SonarCloud analysis. A confirmed
  # 404 means it does not; any other failure leaves the repo unaudited.
  local rc=0
  nosonar_gh_read "repos/$ORG/$repo/contents/.github/workflows/sonarcloud.yml" '.name' > /dev/null || rc=$?
  if [[ "$rc" -eq 44 ]]; then
    return 0
  elif [[ "$rc" -ne 0 ]]; then
    warn "check_nosonar_markers: cannot read sonarcloud.yml for $repo; marking inconclusive"
    mark_repo_inconclusive "$repo"
    return 0
  fi

  local props props_decoded ignore_hits
  rc=0
  props=$(nosonar_gh_read "repos/$ORG/$repo/contents/sonar-project.properties" '.content') || rc=$?
  if [[ "$rc" -ne 0 && "$rc" -ne 44 ]]; then
    warn "check_nosonar_markers: cannot read sonar-project.properties for $repo; marking inconclusive"
    mark_repo_inconclusive "$repo"
    return 0
  fi
  [[ "$rc" -eq 0 ]] || props=""
  if [[ -n "$props" ]]; then
    props_decoded=$(echo "$props" | base64 -d 2>/dev/null || echo "")
    ignore_hits=$(nosonar_issue_ignore_lines "$props_decoded")
    if [[ -n "$ignore_hits" ]]; then
      add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "sonar-issue-ignore-deprecated" "warning" \
        "\`sonar-project.properties\` carries $(wc -l <<< "$ignore_hits" | tr -d ' ') \`sonar.issue.ignore.*\` key(s). These are deprecated: suppress each finding with an inline \`NOSONAR(<rule>) <reason>\` marker on its line and delete the keys." \
        "$NOSONAR_STANDARD_REF"
    fi
  fi

  [[ "$SONAR_MARKER_SEARCH_DELAY" == "0" ]] || sleep "$SONAR_MARKER_SEARCH_DELAY"
  local paths="" found spath
  if ! found=$(gh_api "search/code?q=NOSONAR+repo:$ORG/$repo&per_page=100" --paginate --jq '.items[].path | @base64'); then
    warn "check_nosonar_markers: code search failed for $repo; marking inconclusive"
    mark_repo_inconclusive "$repo"
    return 0
  fi
  # Paths arrive base64-encoded so a legal filename holding a newline cannot
  # split the record; such a path cannot be queued line by line: inconclusive.
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    spath=$(printf '%s' "$line" | base64 -d 2>/dev/null) || spath=""
    if [[ -z "$spath" || "$spath" == *$'\n'* ]]; then
      warn "check_nosonar_markers: unparseable or newline-bearing path in $repo; marking inconclusive"
      mark_repo_inconclusive "$repo"
      return 0
    fi
    paths+="${paths:+$'\n'}$spath"
  done <<< "$found"

  # Code search never returns files of 384 KB or more, so list those from the
  # git tree and scan them too. A truncated or unreadable tree, or a file past
  # the 1 MB contents-API ceiling, leaves coverage incomplete: inconclusive.
  local big line
  if ! big=$(gh_api "repos/$ORG/$repo/git/trees/HEAD?recursive=1" --jq \
    'if .truncated then "TRUNCATED" else (.tree[] | select(.type == "blob" and .size >= 393216) | "\(.size) \(.path | @base64)") end'); then
    warn "check_nosonar_markers: cannot list the tree for $repo; marking inconclusive"
    mark_repo_inconclusive "$repo"
    return 0
  fi
  local bsize bpath
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    if [[ "$line" == "TRUNCATED" ]]; then
      warn "check_nosonar_markers: tree of $repo is truncated; marking inconclusive"
      mark_repo_inconclusive "$repo"
      return 0
    fi
    bsize="${line%% *}"
    # Paths arrive base64-encoded so a legal filename holding a newline cannot
    # split the record; such a path cannot be queued line by line: inconclusive.
    bpath=$(printf '%s' "${line#* }" | base64 -d 2>/dev/null) || bpath=""
    if [[ -z "$bpath" || "$bpath" == *$'\n'* ]]; then
      warn "check_nosonar_markers: unparseable or newline-bearing path in $repo; marking inconclusive"
      mark_repo_inconclusive "$repo"
      return 0
    fi
    [[ -n "$(nosonar_comment_style "$bpath")" ]] || continue
    case "$bpath" in node_modules/* | */node_modules/* | vendor/* | */vendor/*) continue ;; esac
    if [[ "$bsize" -ge 1000000 ]]; then
      warn "check_nosonar_markers: $bpath in $repo exceeds the contents API limit; marking inconclusive"
      mark_repo_inconclusive "$repo"
      return 0
    fi
    paths+=$'\n'"$bpath"
  done <<< "$big"

  local path epath content decoded violations="" count=0 v
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    [[ -n "$(nosonar_comment_style "$path")" ]] || continue
    case "$path" in node_modules/* | */node_modules/* | vendor/* | */vendor/*) continue ;; esac
    rc=0
    # URL-encode each segment so `?`, `#` and `%` in a filename stay path data.
    epath=$(printf '%s' "$path" | jq -sRr 'rtrimstr("\n") | split("/") | map(@uri) | join("/")')
    content=$(nosonar_gh_read "repos/$ORG/$repo/contents/$epath" '.content') || rc=$?
    if [[ "$rc" -eq 44 ]]; then continue; fi  # file removed since indexed
    if [[ "$rc" -ne 0 ]]; then
      warn "check_nosonar_markers: cannot read $path in $repo; marking inconclusive"
      mark_repo_inconclusive "$repo"
      return 0
    fi
    [[ -n "$content" ]] || continue
    decoded=$(echo "$content" | base64 -d 2>/dev/null || echo "")
    [[ -n "$decoded" ]] || continue
    while IFS= read -r v; do
      [[ -n "$v" ]] || continue
      count=$((count + 1))
      [[ "$count" -le 10 ]] && violations+=$'\n'"- \`${v%%: *}\`: ${v#*: }"
    done < <(nosonar_scan_content "$path" "$decoded")
  done <<< "$paths"

  if [[ "$count" -gt 0 ]]; then
    local more=""
    [[ "$count" -gt 10 ]] && more=$'\n'"- …and $((count - 10)) more"
    add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "nosonar-marker-invalid" "warning" \
      "$count inline NOSONAR marker(s) do not follow the suppression policy. Each marker must name the rule in the analyzer's syntax (YAML \`NOSONAR(githubactions:S1234)\`, Python \`NOSONAR(S1234)\`) and give a reason after it. Run \`scripts/check-nosonar-markers.sh\` from combsmith/.github locally to list them all.${violations}${more}" \
      "$NOSONAR_STANDARD_REF"
  fi
}

# Standard section every CodeQL finding below points at.
CODEQL_STANDARD_REF="standards/ci-standards.md#2-codeql-analysis-org-reusable-workflow"

# ---------------------------------------------------------------------------
# Check: each repo is in the CodeQL state its list says (#1690)
#
# The org standard is the thin caller stub standards/workflows/codeql.yml (it
# calls the org reusable, security-extended) with default setup
# `not-configured`. scripts/lib/codeql-advanced.sh sorts every repo into one of
# two states, each with its own findings. There is no opt-down to default setup
# (#1795): the required `CodeQL` check is bound to the GitHub Actions app
# (#1793), and default setup posts `CodeQL` from GitHub Advanced Security, so a
# repo whose CodeQL comes only from default setup cannot merge.
#
# Cut over (CODEQL_ADVANCED_EXCEPTIONS: stub consumers, whose pin is checked by
# check_centralized_workflow_stubs, and the inline merge-queue meta-repos) —
# see check_codeql_advanced_workflow and check_codeql_security_configuration:
#
#   1. codeql-advanced-workflow-missing (error): no codeql.yml, so nothing
#      produces the required CodeQL check.
#   2. codeql-default-setup-conflicts-advanced (error): default setup enabled.
#      GitHub then rejects the workflow's upload, so CodeQL fails on every PR.
#   3. codeql-advanced-config-disallows-advanced (error): the attached
#      configuration does not have code_scanning_options.allow_advanced (#1701).
#
# Pending the stub (every other repo; codeql_pending_stub) —
# check_codeql_pending_stub:
#
#   4. codeql-stub-missing (error): no codeql.yml, so nothing posts the required
#      CodeQL check from GitHub Actions and the repo cannot merge — whether or
#      not default setup still scans it.
#   5. codeql-default-setup-enabled (warning): default setup is still on.
#   6. codeql-stub-unlisted (warning): the repo ships codeql.yml but is not
#      listed, so the sweep does not keep its pin current. A codeql.yml is the
#      standard here, never drift.
# ---------------------------------------------------------------------------
check_codeql_default_setup() {
  local repo="$1"

  if codeql_advanced_exception "$repo"; then
    check_codeql_security_configuration "$repo"
    check_codeql_advanced_workflow "$repo"
    return 0
  fi

  check_codeql_pending_stub "$repo"
}

# ---------------------------------------------------------------------------
# Check: a repo pending the org CodeQL stub (#1690)
#
# Called by check_codeql_default_setup for a repo that is not cut over. Its
# standard state is the stub with default setup off; until it is cut over, each
# gap is a finding with the cutover remediation.
#
# Same read rules as check_codeql_advanced_workflow: only a definite answer files
# a finding. A 403 on the default-setup read is the known audit-token gap (no
# finding, not inconclusive); any other failed read marks the repo inconclusive.
# ---------------------------------------------------------------------------
check_codeql_pending_stub() {
  local repo="$1" raw_response="" api_ok=0 state="" known=0 stub=""
  local cutover="Cut the repo over (standards/ci-standards.md §2, \"Cutover order matters\"): list it in \`CODEQL_ADVANCED_EXCEPTIONS\` (\`scripts/lib/codeql-advanced.sh\`) and the cut-over table, disable default setup (\`gh api -X PATCH repos/$ORG/$repo/code-scanning/default-setup -f state=not-configured\`) and merge the stub PR the standards sweep opens. Keeping default setup instead is not an option: that path is retired (#1795)."

  # Not gh_api(): on failure it retries and concatenates the error bodies.
  raw_response=$(gh api "repos/$ORG/$repo/code-scanning/default-setup" 2>/dev/null) || api_ok=$?
  if [[ "$api_ok" -eq 0 ]]; then
    state=$(echo "$raw_response" | jq -r '.state // ""' 2>/dev/null || echo "")
    known=1
  elif echo "$raw_response" | jq -e '.status == "403"' > /dev/null 2>&1; then
    info "  CodeQL default setup state not readable for $repo — audit token lacks required permissions (403)"
    # No finding, but an already-open codeql-default-setup-enabled issue must not be
    # closed as passing on a state we could not read. Narrow hold: stub findings and
    # unrelated closures still proceed.
    mark_checks_inconclusive "$repo" "codeql-default-setup-enabled"
  else
    info "  CodeQL default setup state not readable for $repo — marking the repo inconclusive"
    mark_repo_inconclusive "$repo"
  fi

  api_ok=0
  raw_response=$(gh api "repos/$ORG/$repo/contents/.github/workflows/codeql.yml" --jq '.name' 2>&1) || api_ok=$?
  if [[ "$api_ok" -eq 0 ]]; then
    stub="present"
  elif response_is_http_404 "$raw_response"; then
    stub="missing"
  else
    info "  CodeQL workflow not readable for $repo (not a 404) — marking the repo inconclusive"
    mark_repo_inconclusive "$repo"
  fi

  if [[ "$state" == "configured" ]]; then
    local conflict=""
    [[ "$stub" == "present" ]] && conflict=" GitHub rejects the repo's \`codeql.yml\` upload while default setup is enabled, so its CodeQL check fails."
    add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "codeql-default-setup-enabled" "warning" \
      "CodeQL default setup is \`configured\`, but the org standard is the \`codeql.yml\` stub with default setup \`not-configured\`.${conflict} $cutover" \
      "$CODEQL_STANDARD_REF"
  fi

  case "$stub" in
    missing)
      # Always an error: the required CodeQL check is bound to the GitHub
      # Actions app (#1793), and without codeql.yml nothing on Actions posts it.
      # Default setup posts CodeQL from GitHub Advanced Security, which does not
      # satisfy the check, so a repo on default setup alone cannot merge (#1795).
      local scanned="Default setup's state could not be read."
      if [[ "$known" -eq 1 ]]; then
        if [[ "$state" == "configured" ]]; then
          scanned="Its CodeQL comes only from default setup, which posts \`CodeQL\` from GitHub Advanced Security — not the GitHub Actions app the required check is bound to."
        else
          scanned="Default setup is \`${state:-unknown}\` too, so nothing scans the repo."
        fi
      fi
      add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "codeql-stub-missing" "error" \
        "Repo does not run the org CodeQL stub \`standards/workflows/codeql.yml\` (calls \`codeql-reusable.yml\`, security-extended), so nothing posts the required \`CodeQL\` check from GitHub Actions and the repo cannot merge (#1795). $scanned $cutover" \
        "$CODEQL_STANDARD_REF"
      ;;
    present)
      add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "codeql-stub-unlisted" "warning" \
        "Repo ships \`.github/workflows/codeql.yml\` — the org standard — but is not listed in \`CODEQL_ADVANCED_EXCEPTIONS\` (\`scripts/lib/codeql-advanced.sh\`), so the standards sweep does not keep its stub on the ring channel and the audit does not pin-check it. Add it to the list and the cut-over table in standards/ci-standards.md §2." \
        "$CODEQL_STANDARD_REF"
      ;;
  esac
}

# ---------------------------------------------------------------------------
# Check: a listed repo's code-security configuration allows advanced setup
#
# Called by check_codeql_default_setup for repos in CODEQL_ADVANCED_EXCEPTIONS.
# There is no separate "advanced" configuration: listed repos stay on the org
# default configuration, which allows advanced setup
# (code_scanning_options.allow_advanced), and have default setup switched off
# per repo. On a configuration without allow_advanced (or with none attached)
# that per-repo switch does not hold, default setup comes back on and GitHub
# rejects the repo's codeql.yml upload. "Listed but default setup on" is
# check_codeql_advanced_workflow's codeql-default-setup-conflicts-advanced (#1701).
#
# Same rules as the other CodeQL reads: a 403 (the audit token lacks the scope)
# files nothing and holds this check's open finding open; any other failed read
# files nothing and marks the repo inconclusive. A 404 or an empty body (204)
# means no configuration is attached.
# ---------------------------------------------------------------------------
check_codeql_security_configuration() {
  local repo="$1" raw_response="" api_ok=0 name="" allow="" err_file="" err="" failure=""

  # stdout and stderr are kept apart: on success only stdout is parsed, so a
  # warning on stderr cannot blank allow_advanced and file a false finding. On
  # failure the classification reads both (gh prints the error body on stdout
  # and "HTTP <code>" on stderr).
  err_file="$(mktemp)"
  raw_response=$(gh api "repos/$ORG/$repo/code-security-configuration" 2>"$err_file") || api_ok=$?
  err="$(cat "$err_file" 2>/dev/null || true)"
  rm -f "$err_file"
  if [[ "$api_ok" -ne 0 ]]; then
    failure="${err}"$'\n'"${raw_response}"
    if [[ "$failure" == *"HTTP 403"* || "$failure" == *'"status":"403"'* ]]; then
      info "  Code security configuration not readable for $repo — audit token lacks required permissions (403)"
      # Keep any open finding open: the check did not run.
      mark_checks_inconclusive "$repo" "codeql-advanced-config-*"
      return 0
    elif ! response_is_http_404 "$failure"; then
      info "  Code security configuration not readable for $repo — marking the repo inconclusive"
      mark_repo_inconclusive "$repo"
      return 0
    fi
  elif [[ -n "$raw_response" ]]; then
    name=$(echo "$raw_response" | jq -r '.configuration.name // ""' 2>/dev/null || echo "")
    allow=$(echo "$raw_response" | jq -r '.configuration.code_scanning_options.allow_advanced // false' 2>/dev/null || echo "")
  fi

  if [[ "$allow" != "true" ]]; then
    add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "codeql-advanced-config-disallows-advanced" "error" \
      "Repo is approved for advanced CodeQL setup (\`scripts/lib/codeql-advanced.sh\`) but its code-security configuration (\`${name:-none}\`) does not allow advanced setup (\`code_scanning_options.allow_advanced\` is not true). Default setup cannot stay off on it, and GitHub rejects the \`codeql.yml\` upload while default setup is on. Attach a configuration that allows advanced setup (the org default does), then \`gh api -X PATCH repos/$ORG/$repo/code-scanning/default-setup -f state=not-configured\` (standards/advanced-security.md § CodeQL advanced-setup repos)." \
      "$CODEQL_STANDARD_REF"
  fi
}

# ---------------------------------------------------------------------------
# Check: a repo approved for advanced CodeQL setup is actually in that state
#
# Called by check_codeql_default_setup for repos in CODEQL_ADVANCED_EXCEPTIONS.
# The approved state is: codeql.yml present, default setup off. Either half
# missing breaks the required `CodeQL` check, so each is a finding.
#
# Only a definite answer files a finding. A read that fails for any other reason
# (403, 5xx, rate limit, network) says nothing about the repo, so it files
# nothing and marks the repo inconclusive: close_resolved_issues must not close
# an open finding on the strength of a check that did not run.
# ---------------------------------------------------------------------------
check_codeql_advanced_workflow() {
  local repo="$1"

  # Not gh_api() for either read: on failure it retries and concatenates the
  # error bodies, which makes the status unreadable (same reason as the
  # default-setup query in check_codeql_default_setup).
  local raw_response="" api_ok=0

  # ── Half 1: default setup must be off ──────────────────────────────────────
  raw_response=$(gh api "repos/$ORG/$repo/code-scanning/default-setup" 2>/dev/null) || api_ok=$?
  if [[ "$api_ok" -eq 0 ]]; then
    local state
    state=$(echo "$raw_response" | jq -r '.state // ""' 2>/dev/null || echo "")
    if [[ "$state" = "configured" ]]; then
      add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "codeql-default-setup-conflicts-advanced" "error" \
        "Repo is approved for advanced CodeQL setup (\`scripts/lib/codeql-advanced.sh\`) but default setup is \`configured\`. GitHub rejects the \`codeql.yml\` upload while default setup is enabled, so the required \`CodeQL\` check fails. Disable it: \`gh api -X PATCH repos/$ORG/$repo/code-scanning/default-setup -f state=not-configured\`." \
        "$CODEQL_STANDARD_REF"
    fi
  elif echo "$raw_response" | jq -e '.status == "403"' > /dev/null 2>&1; then
    # Same known gap as the standard path: the audit token lacks the scope this
    # endpoint needs. Not a finding, and not a reason to hold issue closure on
    # every run, so the repo is not marked inconclusive for it.
    info "  CodeQL default setup state not readable for $repo — audit token lacks required permissions (403)"
  else
    info "  CodeQL default setup state not readable for $repo — marking the repo inconclusive"
    mark_repo_inconclusive "$repo"
  fi

  # ── Half 2: the workflow must exist ────────────────────────────────────────
  api_ok=0
  raw_response=$(gh api "repos/$ORG/$repo/contents/.github/workflows/codeql.yml" --jq '.name' 2>&1) || api_ok=$?
  if [[ "$api_ok" -eq 0 ]]; then
    return 0
  fi

  if response_is_http_404 "$raw_response"; then
    local restore="Restore the workflow (it must trigger on \`push\`, \`pull_request\` and \`merge_group\`)"
    if codeql_uses_org_stub "$repo"; then
      restore="Add the org-standard stub \`standards/workflows/codeql.yml\` (the standards sweep deploys it at the repo's \`codeql\` ring channel)"
    fi
    add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "codeql-advanced-workflow-missing" "error" \
      "Repo is approved for advanced CodeQL setup (\`scripts/lib/codeql-advanced.sh\`) but ships no \`.github/workflows/codeql.yml\`, so nothing produces its required \`CodeQL\` check. $restore." \
      "$CODEQL_STANDARD_REF"
  else
    info "  CodeQL advanced workflow not readable for $repo (not a 404) — marking the repo inconclusive"
    mark_repo_inconclusive "$repo"
  fi
}

# ---------------------------------------------------------------------------
# Check: Workflow permissions follow least-privilege
# ---------------------------------------------------------------------------
check_workflow_permissions() {
  local repo="$1"

  local workflows
  workflows=$(gh_api "repos/$ORG/$repo/contents/.github/workflows" --jq '.[].name' 2>/dev/null || echo "")

  for wf in $workflows; do
    [[ "$wf" != *.yml && "$wf" != *.yaml ]] && continue

    local content
    content=$(gh_api "repos/$ORG/$repo/contents/.github/workflows/$wf" --jq '.content' 2>/dev/null || echo "")
    [[ -z "$content" ]] && continue

    local decoded
    decoded=$(echo "$content" | base64 -d 2>/dev/null || echo "")
    [[ -z "$decoded" ]] && continue

    # Skip reusable workflows (workflow_call-only triggers).
    # Their permissions are controlled entirely by the caller workflow, so
    # requiring a top-level permissions: block here would be redundant and
    # would generate false positives for every *-reusable.yml in the org.
    # All reusable workflows follow the -reusable.yml naming convention.
    if [[ "$wf" == *-reusable.yml || "$wf" == *-reusable.yaml ]]; then
      continue
    fi

    # Check if the workflow has a top-level permissions key
    # Single-job workflows may define permissions at job level instead
    if ! grep -qE '^permissions:' <<< "$decoded"; then
      # Count jobs and check if the single job has job-level permissions
      local job_count
      # grep -c already prints 0 on no match; it only exits 1, so `|| true` (not
      # `|| echo 0`, which would yield "0\n0" and break the -gt/-eq tests below).
      job_count=$(grep -cE '^  [a-zA-Z_-]+:$' <<< "$decoded") || true
      local has_job_perms
      has_job_perms=$(grep -cE '^    permissions:' <<< "$decoded") || true
      if [[ "$job_count" -gt 1 ]] || [[ "$has_job_perms" -eq 0 ]]; then
        add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "missing-permissions-$wf" "warning" \
          "Workflow \`$wf\` missing top-level \`permissions:\` declaration (least-privilege policy)" \
          "standards/ci-standards.md#permissions-policy"
      fi
    fi
  done
}

# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
# Check: ci.yml uses SHA-scoped concurrency group
#
# Per-ref concurrency groups (`ci-${{ github.ref }}`) with cancel-in-progress
# can leave the HEAD commit without CI results when a rapid push arrives while
# the previous cancellation is in flight. The standard requires the group to
# include github.sha so every commit gets its own slot.
#
# See standards/ci-standards.md#1-ci-pipeline-ciyml for the rationale.
# ---------------------------------------------------------------------------
check_ci_concurrency() {
  local repo="$1"

  local content
  content=$(gh_api "repos/$ORG/$repo/contents/.github/workflows/ci.yml" --jq '.content' 2>/dev/null || echo "")
  [[ -z "$content" ]] && return  # missing ci.yml is caught by check_required_workflows

  local decoded
  decoded=$(echo "$content" | base64 -d 2>/dev/null || echo "")
  [[ -z "$decoded" ]] && return

  # Only flag workflows that have a concurrency block but are missing github.sha.
  # Workflows with no concurrency block at all are not flagged here (they may be
  # intentionally unbounded for reasons outside this check's scope).
  if grep -qE '^concurrency:' <<< "$decoded"; then
    if ! grep -qE 'group:.*github\.sha' <<< "$decoded"; then
      add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "ci-concurrency-missing-sha" "warning" \
        "The \`ci.yml\` concurrency group does not include \`github.sha\`. A per-ref group with \`cancel-in-progress: true\` can leave the HEAD commit with no CI results when pushes arrive in quick succession. Update to: \`group: ci-\${{ github.ref }}-\${{ github.sha }}\`." \
        "standards/ci-standards.md#1-ci-pipeline-ciyml"
    fi
  fi
}

# ---------------------------------------------------------------------------
# Check: Tier 1 centralized workflows must be thin caller stubs pinned to the
# canonical version tag for their reusable.
#
# For each workflow that the org has centralized into a reusable workflow,
# verify the downstream repo's copy is a stub that delegates via:
#   uses: combsmith/.github/.github/workflows/<reusable>.yml@<version>
#
# This prevents drift: a repo that copies the inline pre-centralization
# version (or pins to @main, or pins to a non-canonical tag) is flagged so
# it can be re-synced from the standard. The central .github repo itself is
# exempt because it owns the reusables and may legitimately reference
# its own workflows by @main during release prep.
#
# Array format: "workflow-filename:reusable-basename:canonical-pin:legacy-csv"
# ---------------------------------------------------------------------------

# stub_pin_acceptable <decoded> <reusable-basename> <canonical-ref> <legacy-csv>
# True if a non-comment `uses:` line pins combsmith/.github's <reusable> at
# the canonical ref OR one of the comma-separated transitional legacy refs. The
# legacy grace keeps a stub on its old @vN pin compliant while the fleet migrates
# to the <name>/stable channel, so the audit neither flags nor reverts it
# mid-migration (#482). Anchored to start-of-line so a `# uses: …` comment never
# counts.
stub_pin_acceptable() {
  local decoded="$1" reusable="$2" canonical="$3" legacy_csv="$4"
  local esc_reusable; esc_reusable=$(escape_ere "$reusable")

  local -a legacy_arr=()
  [[ -n "$legacy_csv" ]] && IFS=',' read -r -a legacy_arr <<< "$legacy_csv"

  local alt="" r
  for r in "$canonical" "${legacy_arr[@]}"; do
    [[ -z "$r" ]] && continue
    alt+="${alt:+|}$(escape_ere "$r")"
  done

  local expected="combsmith/\\.github/\\.github/workflows/${esc_reusable}\\.yml@(${alt})"
  grep -qE "^[[:space:]]*uses:[[:space:]]*${expected}([[:space:]]|$)" <<< "$decoded"
}

# ring_major_form_acceptable <decoded> <reusable-basename> <channel-base> <repo>
# True if a non-comment `uses:` line pins combsmith/.github's <reusable> at
# the MAJOR-SCOPED channel form `<channel-base>/v<M>-<tier-for-repo>` for any
# major M, where the tier matches <repo>'s ring tier (major-scoped-channels epic
# #657, Phase F3). This is a backward-compatible ADD alongside stub_pin_acceptable's
# bare-tier grace: it teaches the audit to also accept the `v<M>-` form the fleet
# migrates onto in F5, without yet requiring it. A v-form pinned to the WRONG
# tier (e.g. `…/v1-ring0` on a stable-tier repo) is NOT accepted here and falls
# through to the drift finding. Anchored to start-of-line so a `# uses: …` comment
# never counts. Pure — extracts the pinned ref, reads its major with
# ring_pinned_major(), and checks it against ring_canonical_ref(…, major).
# FORM gate only: whether M is the CURRENT major for the tier is decided by
# ring_pin_current (lib/ring-pins.sh), which check_centralized_workflow_stubs
# also requires (#1267).
ring_major_form_acceptable() {
  local decoded="$1" reusable="$2" chan="$3" repo="$4"
  local esc_reusable; esc_reusable=$(escape_ere "$reusable")

  local pinned_ref
  pinned_ref=$(printf '%s\n' "$decoded" \
    | sed -nE "s#^[[:space:]]*uses:[[:space:]]*combsmith/\\.github/\\.github/workflows/${esc_reusable}\\.yml@([^[:space:]]+).*#\\1#p" \
    | sed -n '1p')
  [[ -n "$pinned_ref" ]] || return 1

  local pinned_major; pinned_major=$(ring_pinned_major "$pinned_ref")
  [[ -n "$pinned_major" ]] || return 1

  [[ "$pinned_ref" = "$(ring_canonical_ref "$chan" "$repo" "$pinned_major")" ]]
}

# ring_tier_for_repo(), ring_canonical_ref() and ring_legacy_csv() are provided by
# lib/ring-pins.sh (sourced above) — the single source of truth shared with the
# deploy sweep so the audit and the deploy never disagree on a stub's pin (#482).
check_centralized_workflow_stubs() {
  local repo="$1"

  # The .github repo is the source of truth and is allowed to reference its
  # own reusables by @main; skip the stub check for it.
  [[ "$repo" = ".github" ]] && return

  # workflow-filename:reusable-basename:canonical-pin:legacy-accepted-csv
  #   canonical-pin       — the org-standard ref a stub should pin. The sentinel
  #                         `RING` means "this reusable is on the canary-ring
  #                         model": the expected channel is the repo's RING TIER
  #                         (next/ring0/ring1/stable — see ring_tier_for_repo),
  #                         e.g. `agent-shield/ring1` on a ring1 repo. Any other
  #                         value would be a fixed pin (e.g. `foo → v1`); every
  #                         reusable below is now on the ring model (#606).
  #   legacy-accepted-csv — additional refs still accepted *during* migration so
  #                         the audit neither flags nor reverts a stub mid-move.
  #                         For RING reusables the per-repo legacy set (the other
  #                         ring channels — higher tiers) is computed below.
  # NOTE: dev-lead.yml is intentionally NOT listed here — its reusable lives in
  # the private combsmith/.github-private repo and is pinned to the
  # dev-lead/stable channel, validated by check_dev_lead_stub() below.
  local centralized=(
    "auto-rebase.yml:auto-rebase-reusable:RING"
    "dependency-audit.yml:dependency-audit-reusable:RING"
    "nosonar-marker-gate.yml:nosonar-marker-gate-reusable:RING"
    "codeql.yml:codeql-reusable:RING"
    "dependabot-automerge.yml:dependabot-automerge-reusable:RING"
    "dependabot-rebase.yml:dependabot-rebase-reusable:RING"
    "agent-shield.yml:agent-shield-reusable:RING"
    "feature-ideation.yml:feature-ideation-reusable:RING"
    "pr-review-mention.yml:pr-review-mention-reusable:RING"
    "pr-auto-review.yml:pr-auto-review-reusable:RING"
  )

  # List the repo's workflow directory once instead of probing each file.
  # If the listing fails (no workflows dir), there's nothing to check.
  local workflow_list
  workflow_list=$(gh_api "repos/$ORG/$repo/contents/.github/workflows" --jq '.[].name' 2>/dev/null || echo "")
  [[ -z "$workflow_list" ]] && return

  local entry wf reusable canonical legacy chan is_ring
  for entry in "${centralized[@]}"; do
    IFS=':' read -r wf reusable canonical legacy <<< "$entry"
    [[ -z "$canonical" ]] && { echo "::error::centralized entry '$entry' missing canonical pin — expected format 'wf:reusable:canonical:legacy-csv'" >&2; exit 1; }
    is_ring=0
    chan=""

    # RING sentinel: this reusable is on the canary-ring model. The canonical
    # ref is the channel for THIS repo's ring tier (next/ring0/ring1/stable),
    # and the per-repo legacy grace accepts the `<name>/stable` channel plus the
    # pre-ring @v1/@v2 pins so the audit neither flags nor reverts a stub while
    # the fleet migrates onto the rings (#870, same revert-collision lesson as
    # #482). Higher tiers are also acceptable so a repo pinned ahead of its tier
    # (e.g. a ring1 repo still on /stable, or .github-private's /next promoted to
    # /stable) is never flagged — only @main / inline / off-channel pins are.
    if [[ "$canonical" = "RING" ]]; then
      is_ring=1
      chan="${reusable%-reusable}"
      canonical="$(ring_canonical_ref "$chan" "$repo")"
      legacy="$(ring_legacy_csv "$chan" "$repo")"
    fi

    # Skip workflows that don't exist in this repo. Required workflows are
    # checked separately by check_required_workflows; conditional ones
    # (dependabot-rebase, feature-ideation) are intentionally optional.
    if ! grep -qxF "$wf" <<< "$workflow_list"; then
      continue
    fi

    # codeql.yml is pin-checked only on a CodeQL stub consumer (#1696). An
    # inline meta-repo keeps its own workflow; an unlisted repo's codeql.yml is
    # already `codeql-stub-unlisted` (check_codeql_default_setup).
    codeql_stub_applies "$wf" "$repo" || continue

    local content
    content=$(gh_api "repos/$ORG/$repo/contents/.github/workflows/$wf" --jq '.content' 2>/dev/null || echo "")
    [[ -z "$content" ]] && continue

    local decoded
    decoded=$(echo "$content" | base64 -d 2>/dev/null || echo "")
    [[ -z "$decoded" ]] && continue

    # Compliance rule (major-scoped-channels epic #657 F5, #861):
    #   RING reusables MUST pin the major-scoped `<name>/v<M>-<tier>` form whose
    #     tier matches the repo (ring_major_form_acceptable). A bare
    #     `<name>/<tier>` pin is now drift: the fleet has migrated onto the v-form,
    #     so the bare grace (stub_pin_acceptable) no longer applies to the rings.
    #   Non-RING reusables (fixed-pin entries) keep the exact/legacy match via
    #     stub_pin_acceptable.
    # Both helpers anchor to start-of-line so a `# uses: …` comment never counts;
    # a v-form pinned to the WRONG tier stays drift.
    #   #1267: the RING v-form must also be on the CURRENT channel major for the
    #     repo's tier (ring_pin_current — the same verdict the deploy sweep uses).
    #     A tier-correct pin on a superseded major is drift; a failed tag probe
    #     fails closed (the stub is not declared compliant).
    local esc_reusable pinned_ref="" pin_rc=0
    esc_reusable=$(escape_ere "$reusable")
    if [[ "$is_ring" = 1 ]]; then
      pinned_ref=$(printf '%s\n' "$decoded" \
        | sed -nE "s#^[[:space:]]*uses:[[:space:]]*combsmith/\\.github/\\.github/workflows/${esc_reusable}\\.yml@([^[:space:]]+).*#\\1#p" \
        | sed -n '1p')
      ring_pin_current "$ORG/.github" "$chan" "$repo" "$pinned_ref" || pin_rc=$?
    fi
    # With no channel tag cut yet, ring_pin_current expects (and accepts) the bare
    # `<base>/<tier>`; follow its verdict rather than also demanding the v-form.
    local bare_ok=0
    [[ "$is_ring" = 1 ]] && [[ "$pin_rc" -eq 0 ]] && [[ "$RING_EXPECTED_REF" != */v[0-9]* ]] && bare_ok=1
    if { [[ "$is_ring" = 1 ]] && [[ "$pin_rc" -eq 0 ]] && { [[ "$bare_ok" = 1 ]] || ring_major_form_acceptable "$decoded" "$reusable" "$chan" "$repo"; }; } \
      || { [[ "$is_ring" != 1 ]] && stub_pin_acceptable "$decoded" "$reusable" "$canonical" "$legacy"; }; then
      continue
    fi

    if [[ "$pin_rc" -eq 2 ]]; then
      add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "non-stub-$wf" "warning" \
        "Could not verify that centralized workflow \`$wf\` pins the current \`${chan}\` channel: the channel-tag listing on \`$ORG/.github\` could not be read. Failing closed — the stub is not treated as compliant. Re-run the audit once the tag listing is readable." \
        "standards/ci-standards.md#reusable-workflow-versioning--the-stable-channel"
      continue
    fi

    # Determine why it's non-compliant for a more actionable message. For RING
    # reusables the expected pin is the repo tier's current major-scoped channel
    # (RING_EXPECTED_REF from ring_pin_current, #1267); non-ring keeps the fixed
    # canonical ref.
    local why expected_pin="$canonical"
    [[ "$is_ring" = 1 ]] && expected_pin="$RING_EXPECTED_REF"
    if [[ "$is_ring" = 1 ]] && [[ "${RING_EXPECTED_RESOLVABLE:-1}" = 0 ]]; then
      why="pins \`${pinned_ref}\`, but no \`${chan}\` channel tag has been cut for this repo's ring tier yet, so there is no resolvable ref to pin"
      add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "non-stub-$wf" "error" \
        "Centralized workflow \`$wf\` $why. Wait for a channel tag to be cut for this tier (or re-tier the repo); do not re-pin to another tier's channel." \
        "standards/ci-standards.md#centralization-tiers"
      continue
    fi
    if [[ "$is_ring" = 1 ]] && ring_vform_tier_aligned "$pinned_ref" "$chan" "$repo"; then
      why="pins \`${pinned_ref}\`; expected \`${expected_pin}\` — a superseded channel major is drift (promotion no longer moves it)"
    elif [[ "$bare_ok" = 0 ]] && grep -qE "^[[:space:]]*uses:[[:space:]]*combsmith/\\.github/\\.github/workflows/${esc_reusable}\\.yml@" <<< "$decoded"; then
      why="references the reusable but is not pinned to the major-scoped channel \`@${expected_pin}\` (org standard — a bare \`@${canonical}\` tier pin is drift)"
    elif grep -qF "combsmith/.github/.github/workflows/${reusable}" <<< "$decoded"; then
      why="references the reusable but the \`uses:\` line does not match the canonical stub"
    else
      why="is an inline copy instead of a thin caller stub — re-sync from \`standards/workflows/${wf}\`"
    fi

    add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "non-stub-$wf" "error" \
      "Centralized workflow \`$wf\` $why. Replace with the canonical stub from \`standards/workflows/${wf}\` which delegates to \`combsmith/.github/.github/workflows/${reusable}.yml@${expected_pin}\`." \
      "standards/ci-standards.md#centralization-tiers"
  done
}

# ---------------------------------------------------------------------------
# Check: dev-lead.yml caller stub conforms to the centralized contract
#
# Unlike the other reusables, dev-lead lives in the PRIVATE repo and is pinned
# to the moving `dev-lead/stable` channel tag (not @main, not a frozen @vN — see
# standards/ci-standards.md#dev-lead-agent for the self-host channel model), and
# its concurrency + permissions are owned centrally. A stub drifts — and breaks —
# in three ways this check catches (all root causes of combsmith/.github#402):
#
#   1. Wrong pin: not combsmith/.github-private/.../dev-lead-reusable.yml@dev-lead/stable.
#   2. Local concurrency block: per-stub concurrency drifts and cancels issue
#      pickups; concurrency is owned by the reusable (per-issue/per-PR lanes).
#   3. Missing `statuses: read`: the reusable requests it since #435, so without
#      it every run fails at startup (startup_failure) with no runtime error.
# ---------------------------------------------------------------------------
check_dev_lead_stub() {
  local repo="$1"
  local check_id="dev-lead-stub-pin"

  # .github holds the template (exercised by the reusable's own CI) and
  # .github-private runs the workflow inline rather than as a caller stub.
  [[ "$repo" = ".github" ]] && return
  [[ "$repo" = ".github-private" ]] && return

  local content decoded
  content=$(gh_api "repos/$ORG/$repo/contents/.github/workflows/dev-lead.yml" --jq '.content' 2>/dev/null || echo "")
  [[ -z "$content" ]] && return  # repo hasn't adopted dev-lead — nothing to check
  decoded=$(echo "$content" | base64 -d 2>/dev/null || echo "")
  [[ -z "$decoded" ]] && return

  # 1) Canonical pin (non-comment `uses:` line) — a moving dev-lead channel tag
  #    (self-host channel model). The production default is `stable`; the staged
  #    canary model (versioning.md Phase 2, #499/#500) also permits the candidate
  #    channel `next` and per-ring channels `ring0`, `ring1`, … A frozen `@vX.Y.Z`
  #    or `@<sha>` is NOT a channel and is intentionally rejected — callers pin the
  #    moving channel so rollout/rollback is a single central tag move.
  #    Major-scoped channels (#657 F5, #861): the channel MUST carry the `v<M>-`
  #    major prefix — a bare `dev-lead/stable` is now drift.
  #    #1267: the v-form must also be the CURRENT channel for the repo's tier —
  #    `dev-lead/v<M>-<tier>` with M the highest major tagged for that tier
  #    (ring_pin_current, the same verdict the deploy sweep uses). A pin on a
  #    superseded major (e.g. `dev-lead/v1-stable` once `dev-lead/v139-stable`
  #    exists) or on another repo's tier is drift; a failed tag probe fails closed.
  if ! grep -qE "^[[:space:]]*uses:[[:space:]]*combsmith/\\.github-private/\\.github/workflows/dev-lead-reusable\\.yml@dev-lead/(v[0-9]+-)?(stable|next|ring[0-9]+)([[:space:]]|$)" <<< "$decoded"; then
    add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "$check_id" "error" \
      "The \`dev-lead.yml\` caller stub must pin a \`dev-lead\` channel tag — \`combsmith/.github-private/.github/workflows/dev-lead-reusable.yml@dev-lead/v<M>-<channel>\` where <channel> is \`stable\` (default), \`next\`, or \`ring<N>\`. A bare \`dev-lead/<channel>\` tier pin is allowed when the agent has no channel tags. Re-sync from \`standards/workflows/dev-lead.yml\`." \
      "standards/ci-standards.md#dev-lead-agent"
  else
    local dl_pinned dl_rc=0
    dl_pinned=$(printf '%s\n' "$decoded" | sed -nE 's#^[[:space:]]*uses:[[:space:]]*combsmith/\.github-private/\.github/workflows/dev-lead-reusable\.yml@(dev-lead/[^[:space:]]+).*#\1#p' | sed -n '1p')
    ring_pin_current "$ORG/.github-private" "dev-lead" "$repo" "$dl_pinned" || dl_rc=$?
    if [[ "$dl_rc" -eq 1 ]] && [[ "${RING_EXPECTED_RESOLVABLE:-1}" = 0 ]]; then
      add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "$check_id" "error" \
        "The \`dev-lead.yml\` caller stub pins \`${dl_pinned}\`, but no \`dev-lead\` channel tag has been cut for this repo's ring tier yet, so there is no resolvable ref to pin. Wait for a tag to be cut for this tier (or re-tier the repo); do not re-pin to another tier's channel." \
        "standards/ci-standards.md#dev-lead-agent"
    elif [[ "$dl_rc" -eq 1 ]]; then
      add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "$check_id" "error" \
        "The \`dev-lead.yml\` caller stub pins \`${dl_pinned}\`; expected \`${RING_EXPECTED_REF}\` — the current \`dev-lead\` channel for this repo's ring tier. A superseded channel major (or another tier's channel) is drift: promotion no longer moves it, so the repo never receives a release. Re-sync from \`standards/workflows/dev-lead.yml\` (the standards sweep re-pins it in place)." \
        "standards/ci-standards.md#dev-lead-agent"
    elif [[ "$dl_rc" -eq 2 ]]; then
      add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "$check_id" "warning" \
        "Could not verify that the \`dev-lead.yml\` caller stub (\`${dl_pinned}\`) pins the current \`dev-lead\` channel: the channel-tag listing on \`$ORG/.github-private\` could not be read. Failing closed — the stub is not treated as compliant. Re-run the audit once the tag listing is readable." \
        "standards/ci-standards.md#dev-lead-agent"
    fi
  fi

  # 2) agent_ref must be threaded through to pin the same channel inside the
  #    reusable's own script/prompt checkout (prevents split-brain on promotion).
  #    Must match the uses: channel exactly — including its major (if present).
  #    When uses is a v-form (e.g. v3-stable), agent_ref must match it.
  #    When uses is bare (e.g. stable), agent_ref must also be bare.
  uses_channel=$(sed -nE 's#^[[:space:]]*uses:[[:space:]]*combsmith/\.github-private/\.github/workflows/dev-lead-reusable\.yml@dev-lead/(v[0-9]+-(stable|next|ring[0-9]+))([[:space:]]|$).*#\1#p' <<<"$decoded" | sed -n '1p')
  if [[ -n "$uses_channel" ]]; then
    if ! grep -qE "^[[:space:]]*agent_ref:[[:space:]]*dev-lead/$uses_channel([[:space:]]|$)" <<< "$decoded"; then
      add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "dev-lead-stub-agent-ref" "error" \
        "The \`dev-lead.yml\` caller stub must pass \`with: agent_ref: dev-lead/$uses_channel\` to match the pinned channel \`$uses_channel\`. Re-sync from \`standards/workflows/dev-lead.yml\`." \
        "standards/ci-standards.md#dev-lead-agent"
    fi
  else
    local bare_channel
    bare_channel=$(sed -nE 's#^[[:space:]]*uses:[[:space:]]*combsmith/\.github-private/\.github/workflows/dev-lead-reusable\.yml@dev-lead/(stable|next|ring[0-9]+)([[:space:]]|$).*#\1#p' <<<"$decoded" | sed -n '1p')
    if [[ -n "$bare_channel" ]] \
      && ! grep -qE "^[[:space:]]*agent_ref:[[:space:]]*dev-lead/$bare_channel([[:space:]]|$)" <<< "$decoded"; then
      add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "dev-lead-stub-agent-ref" "error" \
        "The \`dev-lead.yml\` caller stub must pass \`with: agent_ref: dev-lead/$bare_channel\` to match the pinned channel \`$bare_channel\`. Re-sync from \`standards/workflows/dev-lead.yml\`." \
        "standards/ci-standards.md#dev-lead-agent"
    fi
  fi

  # 3) No per-stub concurrency block — concurrency is owned by the reusable.
  if grep -qE "^concurrency:" <<< "$decoded"; then
    add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "dev-lead-stub-concurrency" "warning" \
      "The \`dev-lead.yml\` stub defines its own \`concurrency:\` block. Concurrency is centralized in the reusable (per-issue/per-PR lanes); a per-stub block drifts and can cancel issue pickups. Remove it — see combsmith/.github#402." \
      "standards/ci-standards.md#dev-lead-agent"
  fi

  # 4) Caller permissions must grant `statuses: read`.
  if ! grep -qE "^[[:space:]]*statuses:[[:space:]]*read([[:space:]]|$)" <<< "$decoded"; then
    add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "dev-lead-stub-statuses-perm" "error" \
      "The \`dev-lead.yml\` stub is missing \`statuses: read\` in \`jobs.dev-lead.permissions\`. The reusable requests it (since #435), so without it every run fails at startup (\`startup_failure\`). Add \`statuses: read\`." \
      "standards/ci-standards.md#dev-lead-agent"
  fi
}

# ---------------------------------------------------------------------------
# Caller-stub surface-drift guard (#607)
#
# The pure helpers (stub_extract_blocks / stub_normalize_surface /
# stub_surface_drift) and the enrolled-shim map (STUB_SURFACE_SHIMS) live in
# lib/stub-surface.sh (sourced above), shared with the deploy sweep so a stub the
# audit flags for surface drift is one the sweep re-syncs (#1236).
#
# Check: caller-stub on:/permissions/concurrency surfaces match the canonical
#
# For each enrolled shim, compares the deployed stub's guarded surfaces against
# the on-disk canonical in standards/workflows/. dev-lead's `permissions`
# (statuses: read) and `concurrency` surfaces already have dedicated, higher-signal
# checks in check_dev_lead_stub() (specific #402 / startup_failure remediation), so
# this check owns dev-lead's previously-unguarded `on:` surface only, plus all
# three surfaces for the RING shims (whose permissions/concurrency were unguarded).
# ---------------------------------------------------------------------------
# workflow_is_skip_override <workflow> <repo> — return 0 if <workflow> is opt-in
# deployed to <repo> via SKIP_OVERRIDES.
workflow_is_skip_override() {
  local wf="$1" repo="$2"
  [[ "${SKIP_OVERRIDES[$wf]:-}" == "$repo" ]]
}

check_stub_surface_drift() {
  local repo="$1"

  # .github is the source of truth for the templates; its own callers use local refs.
  [[ "$repo" = ".github" ]] && return 0

  # .github-private self-manages most workflows inline; check only those opt-in
  # deployed via SKIP_OVERRIDES, which must pass surface-drift guards like any
  # other caller stub.
  local check_all_workflows=true
  if [[ "$repo" = ".github-private" ]]; then
    check_all_workflows=false
  fi

  # Enrolled shims ("workflow.yml:comma-separated-surfaces") come from
  # STUB_SURFACE_SHIMS in lib/stub-surface.sh, shared with the deploy sweep.
  local entry wf surfaces template canonical content deployed surface severity
  local -a surface_list
  for entry in "${STUB_SURFACE_SHIMS[@]}"; do
    IFS=':' read -r wf surfaces <<< "$entry"

    # Skip .github-private workflows unless they're opt-in deployed via SKIP_OVERRIDES
    if [[ "$check_all_workflows" = false ]] && ! workflow_is_skip_override "$wf" "$repo"; then
      continue
    fi
    # The CodeQL stub's surfaces matter only where it is the stub (#1696).
    codeql_stub_applies "$wf" "$repo" || continue

    template="$STANDARDS_WF_DIR/$wf"
    if [[ ! -f "$template" ]]; then
      warn "No canonical template at $template — skipping surface-drift check for $wf"
      continue
    fi
    canonical="$(< "$template")"

    content=$(gh_api "repos/$ORG/$repo/contents/.github/workflows/$wf" --jq '.content' 2>/dev/null || echo "")
    [[ -z "$content" ]] && continue  # repo hasn't adopted this stub — nothing to check
    deployed=$(echo "$content" | base64 -d 2>/dev/null || echo "")
    [[ -z "$deployed" ]] && continue

    IFS=',' read -r -a surface_list <<< "$surfaces"
    for surface in "${surface_list[@]}"; do
      stub_surface_drift "$canonical" "$deployed" "$surface" || continue
      # An injected/removed concurrency block degrades but does not hard-break the
      # run (it can cancel lanes — #402); a trimmed trigger or altered permission
      # breaks functionality, so those are errors.
      severity="error"
      [[ "$surface" = "concurrency" ]] && severity="warning"
      add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "stub-surface-drift-$wf-$surface" "$severity" \
        "The \`$wf\` caller stub's \`$surface:\` surface has drifted from the canonical \`standards/workflows/$wf\`. These stubs are thin callers — the \`on:\` triggers, \`permissions:\` grants, and \`concurrency:\` block are owned centrally and are not repo-adjustable (only the documented \`with:\` inputs and the tier channel pin may differ per repo). Re-sync \`$surface:\` from \`standards/workflows/$wf\`." \
        "standards/ci-standards.md#centralization-tiers"
    done
  done
}

# ---------------------------------------------------------------------------
# Check: verbatim-managed stubs match their template in full
#
# A stub that calls no reusable (initiative-driver.yml) has no pin to check: the
# whole file is owned centrally and deployed verbatim. Compare it with the same
# helper the deploy sweep uses (stub_verbatim_matches, CR-insensitive), so a stub
# the sweep re-syncs is exactly a stub the audit flags (#1277). An absent stub is
# left to check_required_workflows.
# ---------------------------------------------------------------------------
check_verbatim_stubs() {
  local repo="$1"

  # Both meta-repos self-manage these stubs (SKIP_SELF_MANAGED in
  # deploy-standard-workflows.sh); the sweep never re-syncs them.
  [[ "$repo" == ".github" ]] && return 0
  [[ "$repo" == ".github-private" ]] && return 0

  local workflow_list
  if ! workflow_list=$(gh_api "repos/$ORG/$repo/contents/.github/workflows" --jq '.[].name' 2>/dev/null); then
    echo "Error: failed to list workflows for $repo" >&2
    mark_repo_inconclusive "$repo"
    return 0
  fi
  [[ -z "$workflow_list" ]] && return 0

  local wf template content deployed
  for wf in "${VERBATIM_STUB_WORKFLOWS[@]}"; do
    grep -qxF "$wf" <<< "$workflow_list" || continue
    template="$STANDARDS_WF_DIR/$wf"
    if [[ ! -f "$template" ]]; then
      warn "No canonical template at $template — skipping verbatim check for $wf"
      continue
    fi
    if ! content=$(gh_api "repos/$ORG/$repo/contents/.github/workflows/$wf" --jq '.content' 2>/dev/null); then
      echo "Error: failed to fetch $wf for $repo" >&2
      mark_repo_inconclusive "$repo"
      return 0
    fi
    # An empty body is a zero-byte stub: it falls through to the comparison and
    # is reported as drift rather than skipped.
    if ! deployed=$(printf '%s' "$content" | base64 -d 2>/dev/null); then
      echo "Error: failed to decode $wf for $repo" >&2
      mark_repo_inconclusive "$repo"
      return 0
    fi

    stub_verbatim_matches "$deployed" "$template" && continue
    add_finding "$repo" "$CI_WORKFLOWS_CATEGORY" "verbatim-stub-drift-$wf" "error" \
      "The \`$wf\` stub differs from the canonical \`standards/workflows/$wf\`. It calls no reusable, so the whole file is owned centrally and must match the template byte for byte (line endings aside). Re-sync it from \`standards/workflows/$wf\` (the standards sweep re-deploys it)." \
      "standards/ci-standards.md#centralization-tiers"
  done
}

# ---------------------------------------------------------------------------
# Check: required-status-check rulesets reference current names
#
# After centralizing workflows into reusables (#87, #88), GitHub composes
# check names as `<caller-job-id> / <reusable-job-id-or-name>`. Repos
# that updated their workflow files but didn't update their rulesets
# are silently broken — the merge gate references a name that no
# longer exists, so it can never be satisfied.
#
# Inspects both the new ruleset system and classic branch protection.
# Flags two distinct problems:
#   1. Stale pre-centralization name (e.g. `claude`, `AgentShield`)
#      → emit "stale-required-check-<old-name>"
#   2. `claude-code / claude` listed as required
#      → emit "required-claude-code-check-broken" because that check
#        is structurally incompatible with workflow-modifying PRs
#        (claude-code-action's app-token validation refuses to mint
#        a token whenever the PR diff includes any workflow file)
# ---------------------------------------------------------------------------
check_centralized_check_names() {
  local repo="$1"

  # The .github repo owns the reusables; its own ruleset is allowed to
  # reference whatever check names it likes.
  [[ "$repo" = ".github" ]] && return

  # Map from stale name → current canonical name. Used for the rename
  # remediation message. The remediation here is "rename in the
  # ruleset" because both the old and new names refer to a check that
  # CAN be required (it runs on PRs and reports a definitive result).
  #
  # NOTE: `claude` and `claude-issue` are deliberately NOT in this map.
  # The post-centralization equivalents are `claude-code / claude` and
  # `claude-code / claude-issue`, but those checks are themselves
  # incompatible with workflow-modifying PRs (claude-code-action's app
  # token validation refuses to mint a token for any PR whose diff
  # includes a workflow file, so the check fails on every workflow PR
  # and the merge gate becomes a deadlock). The remediation for the
  # `claude*` cases is therefore "remove from required checks", not
  # "rename" — handled below as a separate finding so the message
  # never recommends a name that creates a new deadlock.
  local renames=(
    "AgentShield:agent-shield / AgentShield"
    "Detect ecosystems:dependency-audit / Audit gate"
  )

  # Patterns for required checks that are structurally broken and
  # should be removed (not renamed). Matched as either:
  #   - the bare legacy name ("claude" / "claude-issue"), or
  #   - any reusable-workflow check whose suffix is "/ claude" or
  #     "/ claude-issue", regardless of caller-job-id prefix
  #     (so a custom caller named e.g. "Claude Code / claude" is
  #     also caught, not just the canonical "claude-code / claude").
  #
  # The match is computed against each context line below.

  # Collect every required-status-check context from every source.
  # Sources: (1) every active ruleset, (2) classic branch protection.
  local contexts=""

  # Source 1: rulesets that apply to main
  local ruleset_contexts
  ruleset_contexts=$(gh_api "repos/$ORG/$repo/rules/branches/main" \
    --jq '.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context' 2>/dev/null || echo "")
  contexts+="$ruleset_contexts"$'\n'

  # Source 2: classic branch protection (may not exist)
  local classic_contexts
  classic_contexts=$(gh_api "repos/$ORG/$repo/branches/main/protection/required_status_checks" \
    --jq '.contexts[]' 2>/dev/null || echo "")
  contexts+="$classic_contexts"

  [[ -z "$(echo "$contexts" | tr -d '[:space:]')" ]] && return

  # Check 1: stale pre-centralization names that have a safe rename
  local entry old new
  for entry in "${renames[@]}"; do
    IFS=':' read -r old new <<< "$entry"
    if grep -qxF "$old" <<< "$contexts"; then
      add_finding "$repo" "rulesets" "stale-required-check-${old// /-}" "error" \
        "Required-status-check ruleset references the stale check name \`$old\`. After workflow centralization (combsmith/.github#87) this check is published as \`$new\`. Update the ruleset (and any classic branch protection) to use the new name." \
        "standards/ci-standards.md#centralization-tiers"
    fi
  done

  # Check 2: claude-* checks (legacy or post-centralization) listed as
  # required. These cannot be made compliant by renaming because the
  # post-centralization name is itself broken — the only safe action
  # is to remove the check from required-status-checks entirely.
  #
  # We classify each context line by suffix so any caller-job-id prefix
  # is caught (e.g. "claude-code / claude", "Claude Code / claude",
  # "review-claude / claude" all match).
  local context match_type
  while IFS= read -r context; do
    [[ -z "$context" ]] && continue
    match_type=""
    case "$context" in
      "claude")              match_type="claude" ;;
      "claude-issue")        match_type="claude-issue" ;;
      *"/ claude")           match_type="claude" ;;
      *"/ claude-issue")     match_type="claude-issue" ;;
      *) continue ;;
    esac

    # Stable check id per match type so findings don't churn across
    # audit runs from variations in caller-job-id prefixes.
    local check_id
    if [[ "$match_type" = "claude-issue" ]]; then
      check_id="required-claude-issue-check-broken"
    else
      check_id="required-claude-check-broken"
    fi

    add_finding "$repo" "rulesets" "$check_id" "error" \
      "Required-status-check ruleset includes \`$context\`, which is incompatible with workflow-modifying PRs. claude-code-action's GitHub App refuses to mint an OAuth token for any PR whose diff includes a workflow file, so the check fails on every workflow PR and the merge gate becomes a deadlock. **Remove \`$context\` from required status checks** — do NOT rename it. The Claude review check still runs on normal PRs and surfaces feedback without being a merge gate. See the codified \`standards/rulesets/code-quality.json\` for the canonical required-checks list." \
      "standards/ci-standards.md#centralization-tiers"
  done <<< "$contexts"
}


# ---------------------------------------------------------------------------
# Check: CLAUDE.md exists and references AGENTS.md
# ---------------------------------------------------------------------------
check_claude_md() {
  local repo="$1"

  local content
  content=$(gh_api "repos/$ORG/$repo/contents/CLAUDE.md" --jq '.content' 2>/dev/null || echo "")

  if [[ -z "$content" ]]; then
    add_finding "$repo" "standards" "missing-claude-md" "error" \
      "Missing \`CLAUDE.md\` — every repo must have a CLAUDE.md that references AGENTS.md" \
      "AGENTS.md"
    return
  fi

  local decoded
  decoded=$(echo "$content" | base64 -d 2>/dev/null || echo "")

  if ! grep -qi 'AGENTS\.md' <<< "$decoded"; then
    add_finding "$repo" "standards" "claude-md-missing-agents-ref" "error" \
      "\`CLAUDE.md\` does not reference \`AGENTS.md\`" \
      "AGENTS.md"
  fi
}

# ---------------------------------------------------------------------------
# Check: AGENTS.md exists and references org .github/AGENTS.md
# ---------------------------------------------------------------------------
# agents_md_lint_scope_for_repo <repo> — which structural rule scope to lint
# under. The canonical file (this .github repo's own AGENTS.md) is exempt from
# downstream-only rules (org-repo-import-consistency, which requires a back-link
# to itself); every other repo is a downstream consumer and gets the full rule
# set. Pure.
agents_md_lint_scope_for_repo() {
  local repo="$1"
  if [[ "$repo" = ".github" ]]; then
    printf 'canonical'
  else
    printf 'downstream'
  fi
}

# record_agents_md_structural_findings <repo> <decoded_content> — run the
# structural linter (amdl_lint, from scripts/agents-md-lint.sh) over an AGENTS.md
# whose contents were already fetched + base64-decoded, and append its findings
# to the INFORMATIONAL structural accumulator as
# "<repo>\t<severity>\t<rule_id>\t<line>\t<message>". A no-op on empty content,
# so the linter runs only when the file actually exists (a 404 stays on the
# missing-agents-md presence path). These findings never enter FINDINGS_FILE, so
# they open no issues, never join the umbrella, and never fail the run — Phase 3
# ships structural validation informational-only (docs/initiatives/agents-md-validation.md).
record_agents_md_structural_findings() {
  local repo="$1" decoded="$2"
  [[ -n "$decoded" ]] || return 0

  local scope tmp
  scope="$(agents_md_lint_scope_for_repo "$repo")"
  tmp="$(mktemp)"
  printf '%s' "$decoded" > "$tmp"
  # Capture the linter's OWN exit status (PIPESTATUS[0], not the pipeline's). A
  # non-zero amdl_lint means it did NOT complete (e.g. an invalid/unreadable rule
  # set) — the old `2>/dev/null | … || true` swallowed that, leaving the
  # accumulator empty so the cycle read as a clean zero-finding cycle. Record the
  # failure so append_structural_findings_summary marks the cycle INDETERMINATE,
  # never clean (issue #647, AC #1).
  local lint_rc=0
  amdl_lint "$tmp" "$AMDL_DEFAULT_RULES" "$scope" 2>/dev/null \
    | awk -v repo="$repo" -F'\t' 'BEGIN {OFS=FS} $2 != "" {print repo, $0}' \
    >> "$STRUCTURAL_FINDINGS_FILE" || lint_rc="${PIPESTATUS[0]}"
  if [[ "$lint_rc" -ne 0 ]]; then
    printf '%s\tamdl_lint exited %s\n' "$repo" "$lint_rc" >> "$STRUCTURAL_LINT_ERROR_FILE"
  fi
  rm -f "$tmp"
  return 0
}

# check_agents_md <repo> — verify that <repo> has an AGENTS.md that references
# org-level standards, or flag it as non-compliant.
check_agents_md() {
  local repo="$1"

  local content
  content=$(gh_api "repos/$ORG/$repo/contents/AGENTS.md" --jq '.content' 2>/dev/null || echo "")

  if [[ -z "$content" ]]; then
    add_finding "$repo" "standards" "missing-agents-md" "error" \
      "Missing \`AGENTS.md\` — every repo must have an AGENTS.md that references the org-level standards" \
      "AGENTS.md"
    return
  fi

  local decoded
  decoded=$(echo "$content" | base64 -d 2>/dev/null || echo "")

  # For repos other than .github, AGENTS.md should reference the org-level .github/AGENTS.md
  if [[ "$repo" != ".github" ]]; then
    # Accept two forms of reference:
    #   1. Any path containing .github/AGENTS.md (relative link text or path reference)
    #   2. GitHub blob URL format: /combsmith/.github/blob/<ref>/AGENTS.md (in href)
    # Both are treated as references to the org-level standards file.
    if ! grep -qE '(\.github/AGENTS\.md|combsmith/\.github/blob/.+/AGENTS\.md)' <<< "$decoded"; then
      add_finding "$repo" "standards" "agents-md-missing-org-ref" "error" \
        "\`AGENTS.md\` does not reference the org-level \`.github/AGENTS.md\` standards" \
        "AGENTS.md"
    fi
  fi

  # Phase 3 (#645): run the structural linter over the fetched file, INFORMATIONAL
  # and non-blocking. Runs only when content is present (the 404 path returned
  # above), so the presence check does not regress. This also covers the
  # cross-repo import-consistency rule (org-repo-import-consistency) under the
  # downstream scope for non-.github repos.
  record_agents_md_structural_findings "$repo" "$decoded"
}

# ---------------------------------------------------------------------------
# Check: copilot-setup-steps.yml exists
# ---------------------------------------------------------------------------
# Every repo should have a copilot-setup-steps.yml to pre-install tools and
# dependencies in the Copilot cloud agent environment before it starts work.
# Without it the agent discovers dependencies via trial and error, which is
# slow, non-deterministic, and impossible for repos with private packages.
# See standards/ci-standards.md §11 Copilot Cloud Agent Setup.
# ---------------------------------------------------------------------------
check_copilot_setup_steps() {
  local repo="$1"

  local content
  content=$(gh_api "repos/$ORG/$repo/contents/.github/workflows/copilot-setup-steps.yml" \
    --jq '.content' 2>/dev/null || echo "")

  if [[ -z "$content" ]]; then
    add_finding "$repo" "standards" "missing-copilot-setup-steps" "warning" \
      "Missing \`.github/workflows/copilot-setup-steps.yml\` — every repo should pre-install tools and dependencies for the Copilot cloud agent. Copy the template from the org standards and uncomment the stack block(s) for this repo." \
      "standards/ci-standards.md"
    return
  fi

  # Verify the workflow contains jobs.copilot-setup-steps specifically.
  # Use a small indentation-based parser (not a loose grep) so comments or similarly
  # named keys elsewhere cannot falsely satisfy this compliance check.
  local decoded
  decoded=$(echo "$content" | base64 -d 2>/dev/null || echo "")
  if ! echo "$decoded" | python3 -c '
import re
import sys

lines = sys.stdin.read().splitlines()
jobs_indent = None
child_indent = None
in_jobs = False
found = False

for raw in lines:
    # Skip empty lines and comments
    if re.match(r"^[ \t]*(#.*)?$", raw):
        continue

    indent = len(raw) - len(raw.lstrip(" \t"))
    line = raw.strip()

    if not in_jobs:
        if re.match(r"^jobs:[ \t]*(#.*)?$", line):
            in_jobs = True
            jobs_indent = indent
        continue

    # Left jobs section
    if indent <= jobs_indent:
        break

    # Determine direct-child indentation under jobs (first mapping key)
    if child_indent is None and re.match(r"^[^:#][^:]*:[ \t]*(#.*)?$", line):
        child_indent = indent

    # Match the exact required direct child key (quoted or unquoted YAML key)
    if child_indent is not None and indent == child_indent and re.match(r"^[\"\x27]?copilot-setup-steps[\"\x27]?:[ ]*(#.*)?$", line):
        found = True
        break

sys.exit(0 if found else 1)
'; then
    add_finding "$repo" "standards" "copilot-setup-steps-invalid-job-name" "error" \
      "\`.github/workflows/copilot-setup-steps.yml\` exists but does not contain a job named \`copilot-setup-steps\` — GitHub requires this exact job name to pick up the file." \
      "standards/ci-standards.md"
  fi
}

# ---------------------------------------------------------------------------
# Check: .github/copilot-instructions.md exists with required sections
#
# Every repo SHOULD have a repo-level Copilot instructions file to give
# Copilot specific context it cannot derive from code alone: the active
# tech stack versions, project structure, exact local dev commands, required
# environment variables, and testing thresholds. The org-level baseline in
# combsmith/.github supplies org-wide rules (SOLID, TDD, logging, CI
# gates, PR workflow); repo-level files extend it with repo-specific detail.
# Copilot prioritises repository instructions over org instructions, so the
# repo-level file is the primary surface for per-project customisation.
#
# Checks:
#   1. File present at .github/copilot-instructions.md (warning if missing)
#   2. Required sections present: "## Tech Stack" and "## Local Dev Commands"
#      (warning per missing section)
#
# Pointer form (#1738, Epic #1733): a file that references AGENTS.md and is
# under 2 KB is the short pointer the agent-instruction rule asks for
# (standards/agent-pointers/copilot-instructions.md). Its stack and commands
# live in AGENTS.md, so the section checks are skipped. Requiring the sections
# would file remediation issues that re-bloat every converted repo.
#
# The .github repo itself is exempt — it holds the canonical template, not
# a per-repo extension.
#
# See standards/copilot-instructions-standard.md for the required sections
# and fill-in template.
# ---------------------------------------------------------------------------
check_copilot_instructions() {
  local repo="$1"

  # The .github repo holds the canonical template — exempt from the
  # per-repo requirement.
  [[ "$repo" = ".github" ]] && return

  local content
  content=$(gh_api "repos/$ORG/$repo/contents/.github/copilot-instructions.md" \
    --jq '.content' 2>/dev/null || echo "")

  if [[ -z "$content" ]]; then
    add_finding "$repo" "standards" "missing-copilot-instructions" "error" \
      "Missing \`.github/copilot-instructions.md\`. Every repo must have its own Copilot instructions file — Copilot instruction files are repository-scoped and do not propagate from the \`combsmith/.github\` repo. Copy the short pointer from \`standards/agent-pointers/copilot-instructions.md\` in \`combsmith/.github\` (or run \`scripts/sync-agent-pointers.sh --repo <name>\`), and keep the repo's stack, commands and testing configuration in \`AGENTS.md\`." \
      "standards/copilot-instructions-standard.md"
    return
  fi

  local decoded
  decoded=$(echo "$content" | base64 -d 2>/dev/null || echo "")

  # Pointer form — defer to AGENTS.md; no section requirements.
  if [[ "${#decoded}" -lt 2048 ]] && [[ "$decoded" == *"AGENTS.md"* ]]; then
    return
  fi

  # Strip fenced code blocks before checking for required section headers so
  # that ## headings inside code examples (e.g. template snippets) cannot
  # falsely satisfy the check.
  local prose
  prose=$(echo "$decoded" | awk '/^```/{in_block=!in_block; next} !in_block{print}')

  # Verify required section headers (level-2, case-insensitive)
  local required_sections=("Tech Stack" "Local Dev Commands")
  for section in "${required_sections[@]}"; do
    local slug
    slug=$(echo "$section" | tr '[:upper:]' '[:lower:]' | tr ' ' '-')
    if ! grep -qiE "^##[[:space:]]+${section}" <<< "$prose"; then
      add_finding "$repo" "standards" "copilot-instructions-missing-${slug}" "warning" \
        "\`.github/copilot-instructions.md\` is missing the required \`## $section\` section. See \`standards/copilot-instructions-standard.md\` for the required template and guidance on what to include." \
        "standards/copilot-instructions-standard.md"
    fi
  done
}

# ---------------------------------------------------------------------------
# Check: supply-chain controls in artifact-publishing repos (WARN MODE)
#
# standards/supply-chain.md (#1618): a repo that publishes a build artifact must
# run a PR-time dependency review, generate an SBOM, and attest build
# provenance. The check reads every workflow in the repo as one text blob,
# ignoring full-line comments, and decides:
#   1. scope:   supply_chain_publishes_artifacts (release trigger or publish step)
#   2. gaps:    supply_chain_missing_controls (dependency-review / sbom / provenance)
#   3. waivers: supply_chain_exempt_controls (workflow-exemptions.json)
# Each remaining gap is a `warning` finding. Rollout phase 1 is warn mode: the
# standard's timeline raises the severity to `error` at enforcement.
# ---------------------------------------------------------------------------
SUPPLY_CHAIN_CATEGORY="supply-chain"

# supply_chain_strip_comments <text>: drop full-line YAML comments so a signal
# that only appears in a comment (a commented-out step) never counts.
supply_chain_strip_comments() {
  printf '%s\n' "$1" | grep -vE '^[[:space:]]*#' || true
}

# supply_chain_publishes_artifacts <workflows-text>: return 0 when the workflows
# publish a build artifact. Signals: a `release` trigger, a known
# release/publish action, or a publish command in a run step. Consuming a
# release (`gh release download`) does not count.
supply_chain_publishes_artifacts() {
  local body
  body=$(supply_chain_strip_comments "$1")
  [[ -z "$body" ]] && return 1
  # A `release:` key counts only inside the top-level `on:` block (not a job
  # named `release`); display-only `name:` lines never count as publish steps.
  if printf '%s\n' "$body" | awk '
      /^on:/ { inon = 1; next }
      /^[^[:space:]]/ { inon = 0 }
      inon && /^[[:space:]]+release:/ { found = 1 }
      END { exit !found }'; then
    return 0
  fi
  body=$(printf '%s\n' "$body" | grep -vE '^[[:space:]]*-?[[:space:]]*name:' || true)
  printf '%s\n' "$body" | grep -qE \
    -e '^on:.*[^A-Za-z0-9_-]release([^A-Za-z0-9_-]|$)' \
    -e 'uses:[[:space:]]*(softprops/action-gh-release|ncipollo/release-action|goreleaser/goreleaser-action|docker/build-push-action|pypa/gh-action-pypi-publish|JS-DevTools/npm-publish)@' \
    -e '(^|[^A-Za-z0-9_-])(npm|pnpm|yarn([[:space:]]+npm)?|cargo)[[:space:]]+publish([^A-Za-z0-9_-]|$)' \
    -e '(^|[^A-Za-z0-9_-])(twine[[:space:]]+upload|docker[[:space:]]+push|goreleaser[[:space:]]+release|gh[[:space:]]+release[[:space:]]+(create|upload))([^A-Za-z0-9_-]|$)'
}

# supply_chain_missing_controls <workflows-text>: print each absent control, one
# per line, in the fixed order dependency-review, sbom, provenance.
supply_chain_missing_controls() {
  local body
  body=$(supply_chain_strip_comments "$1")
  # The action and a `pull_request` trigger must sit in the SAME workflow file.
  # check_supply_chain separates files with a form-feed line, so test each
  # file (awk record) on its own rather than the merged blob.
  printf '%s\n' "$body" | awk -v RS='\f' '
      /uses:[[:space:]]*actions\/dependency-review-action@/ &&
      /(^|[^A-Za-z0-9_-])pull_request([^A-Za-z0-9_-]|$)/ { found = 1 }
      END { exit !found }' \
    || echo "dependency-review"
  printf '%s\n' "$body" | grep -vE '^[[:space:]]*-[[:space:]]*name:' | grep -E \
    -e 'uses:[[:space:]]*(anchore/sbom-action|actions/attest-sbom|CycloneDX/[A-Za-z0-9_.-]+)@' \
    -e '(^|[^A-Za-z0-9_-])(syft|cdxgen|cyclonedx-[a-z]+)([^A-Za-z0-9_-]|$)' >/dev/null \
    || echo "sbom"
  printf '%s\n' "$body" | grep -qE \
    -e 'uses:[[:space:]]*(actions/attest-build-provenance|actions/attest)@' \
    -e 'uses:[[:space:]]*slsa-framework/slsa-github-generator/' \
    || echo "provenance"
}

# supply_chain_exempt_controls <exemptions-file> <repo>: print the controls
# exempted for <repo>. An entry with no `reason` is not honoured. A missing or
# unparsable file yields no exemptions (the gap is reported, never hidden).
supply_chain_exempt_controls() {
  local file="$1" repo="$2"
  [[ -r "$file" ]] || return 0
  jq -r --arg r "$repo" '
    (.supply_chain_exemptions // []) | select(type == "array") | .[]
    | select(type == "object" and .repo == $r and ((.reason // "") | type == "string" and length > 0))
    | (.controls // []) | select(type == "array") | .[] | select(type == "string")' "$file" 2>/dev/null \
    || warn "Could not parse supply-chain exemptions in $file — none applied"
}

check_supply_chain() {
  local repo="$1" names rc=0 wf content decoded all="" exempted control detail
  # A missing or unreadable workflows dir is already reported (and marked
  # inconclusive) by check_required_workflows.
  names=$(list_workflow_files "$repo") || rc=$?
  [[ "$rc" -ne 0 ]] && return 0

  while IFS= read -r wf; do
    [[ "$wf" == *.yml || "$wf" == *.yaml ]] || continue
    content=$(gh_api "repos/$ORG/$repo/contents/.github/workflows/$wf" --jq '.content' 2>/dev/null || echo "")
    decoded=$(printf '%s' "$content" | base64 -d 2>/dev/null || echo "")
    if [[ -z "$decoded" ]]; then
      # An unread workflow could hold the missing control: don't guess, and keep
      # any existing finding open rather than letting it auto-close.
      warn "Could not read $repo/.github/workflows/$wf — supply-chain check inconclusive"
      mark_repo_inconclusive "$repo"
      return 0
    fi
    all+="$decoded"$'\n\f\n'   # form-feed line separates files (per-file checks)
  done <<< "$names"

  supply_chain_publishes_artifacts "$all" || return 0

  exempted=$(supply_chain_exempt_controls "$SUPPLY_CHAIN_EXEMPTIONS_FILE" "$repo")
  while IFS= read -r control; do
    [[ -z "$control" ]] && continue
    grep -qxF "$control" <<< "$exempted" && continue
    case "$control" in
      dependency-review) detail="This repo publishes build artifacts but no workflow runs \`actions/dependency-review-action\` on pull requests. Adopt the \`dependency-review\` job from \`standards/workflows/ci.yml\`." ;;
      sbom)              detail="This repo publishes build artifacts but no workflow generates an SBOM (SPDX or CycloneDX). Adopt \`standards/workflows/release-attest.yml\`." ;;
      provenance)        detail="This repo publishes build artifacts but no workflow attests build provenance (\`actions/attest-build-provenance\`). Adopt \`standards/workflows/release-attest.yml\`." ;;
    esac
    add_finding "$repo" "$SUPPLY_CHAIN_CATEGORY" "supply-chain-missing-$control" "warning" \
      "$detail Warn mode: see the rollout timeline. To exempt the repo, add an entry with a reason to \`supply_chain_exemptions\` in \`standards/workflow-exemptions.json\`." \
      "standards/supply-chain.md"
  done < <(supply_chain_missing_controls "$all")
}

# ---------------------------------------------------------------------------
# Check: check-suite auto-trigger disabled for Claude and CodeRabbit
# ---------------------------------------------------------------------------
check_check_suite_prefs() {
  local repo="$1"

  # The GET endpoint returns 404 when check-suite preferences have never been
  # set for this repo — i.e. no app (Claude/CodeRabbit) has created a check run
  # yet, so no orphaned "queued" suite can exist. That is the compliant
  # "missing" state (mirrors the per-app handling below), not a read failure, so
  # it must not raise a finding. Only a genuine unreadable error (auth/scope/
  # network) warrants the warning. apply-repo-settings.sh and
  # fix-check-suite-prefs.sh tolerate this same 404. Capture the GET's combined
  # output and exit status (gh_api swallows both) so the cases can be told apart.
  local prefs="" rc=1 i
  for i in 1 2 3; do
    prefs=$(gh api "repos/$ORG/$repo/check-suites/preferences" 2>&1) && rc=0 || rc=$?
    if [[ "$rc" -eq 0 ]]; then
      break
    fi
    # 404 is deterministic and benign — stop retrying and report nothing.
    if grep -q 'HTTP 404' <<< "$prefs"; then
      return 0
    fi
    if [[ "$i" -lt 3 ]]; then
      sleep $((i * 2))
    fi
  done

  if [[ "$rc" -ne 0 ]]; then
    add_finding "$repo" "settings" "check-suite-prefs-unreadable" "warning" \
      "Could not read check-suite preferences — verify GH_TOKEN has repo scope and the repo is accessible. Check-suite auto-trigger compliance was not evaluated." \
      "standards/github-settings.md"
    return
  fi

  for app_id in "${CHECK_SUITE_APP_IDS[@]}"; do
    local setting
    setting=$(echo "$prefs" | jq -r --argjson id "$app_id" \
      '.preferences.auto_trigger_checks // [] | map(select(.app_id == $id)) | first | .setting // "missing"')

    # "missing" means the app has never run in this repo — no orphaned suite possible
    [[ "$setting" = "missing" ]] && continue
    [[ "$setting" = "false"   ]] && continue

    local app_label="app_id=$app_id"
    [[ "$app_id" = "1236702" ]] && app_label="Claude (1236702)"
    [[ "$app_id" = "347564"  ]] && app_label="CodeRabbit (347564)"

    add_finding "$repo" "settings" "check-suite-auto-trigger-${app_id}" "error" \
      "$app_label auto-trigger is enabled: GitHub creates a queued check suite on every push that is never completed, permanently blocking auto-merge. Run: \`bash scripts/apply-repo-settings.sh $repo\`" \
      "standards/github-settings.md"
  done
}

# ---------------------------------------------------------------------------
# Check: Repo never went through the bootstrap path (issue #1724)
# ---------------------------------------------------------------------------
# A repo created or moved outside repo-template + scripts/bootstrap-new-repo.sh
# surfaces as many unrelated per-check findings with one shared cause. Name that
# cause with a single root-cause finding when the repo carries the full signature,
# i.e. every one of these was reported for it this run:
#   allow_auto_merge, delete_branch_on_merge — always applied by the bootstrap
#                                              (via apply-repo-settings.sh)
#   missing-codeowners                       — seeded by the template, verified
#                                              by the bootstrap
# Requiring all three keeps a repo that only drifted on one setting from being
# told to re-bootstrap. Pure: reads this run's findings for <repo>, no API calls.
# Must run after check_repo_settings and check_codeowners. An unreadable CODEOWNERS
# leaves the signature undecidable: hold an open not-bootstrapped issue open rather
# than let the closer read "not reported" as "resolved".
BOOTSTRAP_SIGNATURE_CHECKS=(allow_auto_merge delete_branch_on_merge missing-codeowners)

check_bootstrap_signature() {
  local repo="$1"
  if jq -e --arg repo "$repo" 'any(.[]; .repo == $repo and .check == "codeowners-unreadable")' \
      "$FINDINGS_FILE" >/dev/null 2>&1; then
    mark_checks_inconclusive "$repo" "not-bootstrapped"
    return 0
  fi
  if ! jq -e --arg repo "$repo" --arg sig "${BOOTSTRAP_SIGNATURE_CHECKS[*]}" \
      '[.[] | select(.repo == $repo) | .check] as $have | all(($sig | split(" "))[]; . as $c | $have | index($c))' \
      "$FINDINGS_FILE" >/dev/null 2>&1; then
    return 0
  fi
  add_finding "$repo" "bootstrap" "not-bootstrapped" "error" \
    "Repository appears never to have gone through the new-repo bootstrap: the settings \`bootstrap-new-repo.sh\` always applies (\`allow_auto_merge\`, \`delete_branch_on_merge\`) are unset and the template-seeded CODEOWNERS is missing. The other findings for this repo most likely share this cause. Confirm the repo is live (archive it otherwise), then have an org admin run \`DRY_RUN=true bash scripts/bootstrap-new-repo.sh $ORG/$repo\` followed by the real run, and land the baseline files through the standards sync." \
    "AGENTS.md#creating-a-new-repository"
}

# ---------------------------------------------------------------------------
# Issue management
# ---------------------------------------------------------------------------
ensure_audit_label() {
  local repo="$1"
  gh label create "$AUDIT_LABEL" \
    --repo "$ORG/$repo" \
    --description "$AUDIT_LABEL_DESC" \
    --color "$AUDIT_LABEL_COLOR" \
    --force 2>/dev/null || true
  # Machine-owned finding label — the sole label the auto-closer keys on (AC1c).
  gh label create "$FINDING_LABEL" \
    --repo "$ORG/$repo" \
    --description "$FINDING_LABEL_DESC" \
    --color "$FINDING_LABEL_COLOR" \
    --force 2>/dev/null || true
  gh label create "$DEV_LEAD_LABEL" \
    --repo "$ORG/$repo" \
    --description "$DEV_LEAD_LABEL_DESC" \
    --color "$DEV_LEAD_LABEL_COLOR" \
    --force 2>/dev/null || true
  # dev-lead:hands-off — the actor label `rulesets` findings carry instead of
  # dev-lead (issue #1093 / #1037). Ensure it exists so create_issue_for_finding
  # can attach it even on a repo apply-repo-settings.sh has not yet reconciled.
  gh label create "$DEV_LEAD_HANDS_OFF_LABEL" \
    --repo "$ORG/$repo" \
    --description "$DEV_LEAD_HANDS_OFF_DESC" \
    --color "$DEV_LEAD_HANDS_OFF_COLOR" \
    --force 2>/dev/null || true
}

# Create all required labels (idempotent — uses --force to update if present)
ensure_required_labels() {
  local repo="$1"
  # Format: "name|color|description" (pipe-delimited to avoid colon conflicts)
  local label_configs=("${STANDARD_LABEL_SPECS[@]}")

  for config in "${label_configs[@]}"; do
    IFS='|' read -r name color description <<< "$config"
    gh label create "$name" \
      --repo "$ORG/$repo" \
      --description "$description" \
      --color "$color" \
      --force 2>/dev/null || true
  done
}

# swap_rulesets_finding_to_hands_off <repo> <issue>: on an existing open
# `rulesets` finding, remove the `dev-lead` actor label (if present) and add
# `dev-lead:hands-off` (issue #1093, decision #1037). Idempotent and safe to
# repeat: the add and remove are independent gh calls so a remove of an
# already-absent label never blocks the add. Honours DRY_RUN. This removes the
# actor only — it neither closes nor resolves the finding (AC3).
swap_rulesets_finding_to_hands_off() {
  local repo="$1" issue="$2"

  if [[ "$DRY_RUN" = "true" ]]; then
    info "[dry-run] would swap \`dev-lead\` -> \`dev-lead:hands-off\` on $ORG/$repo#$issue (ruleset finding)"
    return 0
  fi

  # Add hands-off first so the issue is never momentarily without an actor label,
  # then drop dev-lead. Track both edits: a genuine API failure on either must be
  # surfaced rather than silently reported as success, or the issue is left
  # incorrectly routed with no signal. `gh issue edit` computes the label set, so
  # removing an already-absent dev-lead label (idempotent rerun) still succeeds.
  local swap_ok=true
  # Only drop dev-lead once the add succeeded, so a failed add never leaves the
  # issue with neither actor label; a later audit retries.
  if gh issue edit "$issue" --repo "$ORG/$repo" --add-label "$DEV_LEAD_HANDS_OFF_LABEL" 2>/dev/null; then
    gh issue edit "$issue" --repo "$ORG/$repo" --remove-label "$DEV_LEAD_LABEL" 2>/dev/null || swap_ok=false
  else
    swap_ok=false
  fi
  if [[ "$swap_ok" != "true" ]]; then
    warn "Failed to fully route ruleset finding #$issue in $repo to \`dev-lead:hands-off\` (label add/remove failed — issue may be incorrectly routed)"
    return 1
  fi
  info "Routed ruleset finding #$issue in $repo to \`dev-lead:hands-off\` (dev-lead removed; finding kept open)"
}

# create_issue_for_finding <repo> <category> <check> <severity> <detail> <standard_ref>
# — create or update a GitHub issue for a compliance finding in <repo>.
create_issue_for_finding() {
  local repo="$1" category="$2" check="$3" severity="$4" detail="$5" standard_ref="$6"

  local title="Compliance: ${check}"
  # Normalize title for search
  local search_title="${title}"

  # Check for existing open issue with same title. The title can carry
  # repository-controlled text (a workflow filename), so it is bound to jq as
  # data, never spliced into the program (#1385).
  local existing
  existing=$(gh issue list --repo "$ORG/$repo" \
    --label "$AUDIT_LABEL" \
    --state open \
    --search "\"$search_title\" in:title" \
    --json number,title \
    2>/dev/null \
    | jq -r --arg t "$search_title" '.[] | select(.title == $t) | .number' 2>/dev/null \
    | sed -n '1p' || echo "")

  # Only a plain issue number may reach `gh issue edit/comment` below.
  if [[ -n "$existing" ]] && ! [[ "$existing" =~ ^[0-9]+$ ]]; then
    warn "Ignoring non-numeric existing-issue lookup result in $repo for: $check — not updating or creating an issue"
    return 0
  fi

  if [[ -n "$existing" ]]; then
    # Migrate the machine-owned finding label onto pre-existing issues so the
    # auto-closer (which keys on FINDING_LABEL) can retire them once resolved
    # (issue #1036, AC1c). Idempotent; a no-op if already present.
    gh issue edit "$existing" --repo "$ORG/$repo" --add-label "$FINDING_LABEL" 2>/dev/null || true

    # Update existing issue with a comment; only count as existing if the update succeeds
    local update_ok=true
    gh issue comment "$existing" --repo "$ORG/$repo" \
      --body "**Weekly Compliance Audit** ($(date -u +%Y-%m-%d))

This finding is still open.

**Detail:** $detail

**Standard:** [$standard_ref](https://github.com/$ORG/.github/blob/main/$standard_ref)" 2>/dev/null || update_ok=false
    if [[ "$update_ok" = "true" ]]; then
      info "Updated existing issue #$existing in $repo for: $check"
      ISSUES_EXISTING=$((ISSUES_EXISTING + 1))
    else
      warn "Failed to update existing issue #$existing in $repo for: $check"
    fi

    # Route `rulesets` findings away from dev-lead (issue #1093, decision #1037).
    # dev-lead cannot read or write ruleset state, so instead of re-triggering it
    # we swap the actor label to dev-lead:hands-off. The comment update above
    # already re-reported the finding (AC3) — hands-off removes the actor without
    # resolving the finding; convergence happens via apply-rulesets.sh (#1045).
    # Any other hands-off category (bootstrap, #1724) is routed the same way.
    if [[ "$(category_actor_label "$category")" = "$DEV_LEAD_HANDS_OFF_LABEL" ]]; then
      # Only drop the active dev-lead route once the re-report comment above
      # actually landed. If the update failed (update_ok=false), swapping to
      # hands-off would remove dev-lead without a successful re-report, leaving
      # the finding with no active route; keep dev-lead in place so the next
      # audit retries.
      if [[ "$update_ok" = "true" ]]; then
        swap_rulesets_finding_to_hands_off "$repo" "$existing"
      else
        warn "Skipped routing ruleset finding #$existing in $repo to hands-off — re-report comment failed; leaving dev-lead in place for retry"
      fi
    # Re-engage dev-lead on non-rulesets findings that PERSIST across audits.
    #
    # dev-lead listens on issues:labeled and fires only once per label
    # application. The `dev-lead` label is already present on a pre-existing
    # issue, so a plain --add-label is a no-op that emits no event and dev-lead
    # is never re-triggered. To give it a fresh chance to produce a fix PR we
    # cycle the label (remove + re-add) — UNLESS dev-lead is already working
    # this issue (open dev-lead PR or `in-progress` label), in which case we
    # leave it alone (the label is already present, so no action is needed).
    elif dl_dev_lead_active "$ORG" "$repo" "$existing"; then
      info "Existing issue #$existing in $repo — dev-lead already active, not re-triggering"
    elif dl_cycle_trigger_label "$ORG" "$repo" "$existing" "dev-lead" "$DRY_RUN"; then
      info "Re-triggered dev-lead on persistent issue #$existing in $repo for: $check"
      ISSUES_RETRIGGERED=$((ISSUES_RETRIGGERED + 1))
    else
      # Cycle failed mid-way — ensure the label is at least present so the issue
      # is not left without its trigger label.
      gh issue edit "$existing" --repo "$ORG/$repo" --add-label "dev-lead" 2>/dev/null || true
      warn "Failed to re-trigger dev-lead on issue #$existing in $repo for: $check"
    fi
    # Record existing issue for umbrella
    jq --null-input \
      --arg repo "$repo" \
      --arg category "$category" \
      --arg check "$check" \
      --arg severity "$severity" \
      --arg number "$existing" \
      --arg url "https://github.com/$ORG/$repo/issues/$existing" \
      '{repo:$repo,category:$category,check:$check,severity:$severity,number:$number,url:$url}' \
      >> "$ISSUES_FILE"
    return
  fi

  # Category-specific remediation instructions
  local remediation_steps
  case "$category" in
    settings)
      remediation_steps="Run \`scripts/apply-repo-settings.sh ${repo}\` with a token that has admin access to the repository (requires a classic PAT with \`repo\` scope or equivalent):

\`\`\`bash
GH_TOKEN=<admin-pat> bash scripts/apply-repo-settings.sh ${repo}
\`\`\`

This script applies all standard settings defined in \`standards/github-settings.md\` in one pass.
For a dry run to preview changes without applying: \`DRY_RUN=true GH_TOKEN=<admin-pat> bash scripts/apply-repo-settings.sh ${repo}\`"
      ;;
    ci-workflows|workflows)
      remediation_steps="Copy the relevant workflow template from \`standards/workflows/\` verbatim — do not generate from scratch:

\`\`\`bash
gh api repos/${ORG}/.github/contents/standards/workflows/<template>.yml --jq '.content' | base64 -d > .github/workflows/<template>.yml
\`\`\`

Available templates: \`agent-shield.yml\`, \`dev-lead.yml\`, \`dependabot-automerge.yml\`, \`dependabot-rebase.yml\`, \`dependency-audit.yml\`, \`feature-ideation.yml\`, \`nosonar-marker-gate.yml\`"
      ;;
    bootstrap)
      remediation_steps="This repo skipped the new-repo path in [AGENTS.md → Creating a new repository](https://github.com/${ORG}/.github/blob/main/AGENTS.md#creating-a-new-repository). First confirm it is live; archive it instead if it is not.

An org admin (classic PAT with \`repo\` + \`admin:org\`) then runs, in a checkout of \`${ORG}/.github\`:

\`\`\`bash
GH_TOKEN=<token> DRY_RUN=true bash scripts/bootstrap-new-repo.sh ${ORG}/${repo}
GH_TOKEN=<token> bash scripts/bootstrap-new-repo.sh ${ORG}/${repo}
\`\`\`

Then the manual steps: grant the repo access to the \`INITIATIVES_APP_ID\` / \`INITIATIVES_APP_PRIVATE_KEY\` org secrets, enable Discussions with the **Ideas** and **General** categories, and set the description and topics.

For missing baseline files:
- **CODEOWNERS:** Copy \`https://raw.githubusercontent.com/combsmith/repo-template/main/.github/CODEOWNERS\` into \`.github/CODEOWNERS\` via a PR on the target repo. This baseline file is verified by bootstrap (step 5) and is the trigger for \`missing-codeowners\` findings; it cannot be repaired by a standards workflow sync.
- **Workflow files:** Land standard workflow templates through the standards sync by running \`scripts/deploy-standard-workflows.sh --repo ${repo} --dry-run\` to preview, then without \`--dry-run\` to open the \`standards-sync\` PR (templates are copied verbatim from \`standards/workflows/\`), then merge the resulting PR."
      ;;
    labels)
      remediation_steps="Run \`scripts/apply-repo-settings.sh ${repo}\` — it applies standard labels alongside settings:

\`\`\`bash
GH_TOKEN=<admin-pat> bash scripts/apply-repo-settings.sh ${repo}
\`\`\`"
      ;;
    *)
      remediation_steps="Please review the linked standard and bring this repository into compliance.

See the [full standards documentation](https://github.com/${ORG}/.github/tree/main/standards) for implementation guidance."
      ;;
  esac

  # Build issue body — variable values are safe (from our own check logic + GitHub API)
  local body="## Compliance Finding

**Category:** \`${category}\`
**Severity:** \`${severity}\`
**Check:** \`${check}\`

## Detail

${detail}

## Standard Reference

[${standard_ref}](https://github.com/${ORG}/.github/blob/main/${standard_ref})

## Remediation

${remediation_steps}

---
*This issue was automatically created by the [weekly compliance audit](https://github.com/${ORG}/.github/blob/main/.github/workflows/compliance-audit.yml).*
${AUDIT_GENERATED_MARKER}"

  local issue_url
  # Finding issues carry: compliance-finding (machine-owned closer key, AC1c),
  # compliance-audit (human-facing triage label), and the dev-lead actor label
  # for this category (issue #1093 / #1037): dev-lead for code-change findings,
  # dev-lead:hands-off for `rulesets` findings dev-lead cannot act on.
  local actor_label
  actor_label=$(category_actor_label "$category")
  issue_url=$(gh issue create --repo "$ORG/$repo" \
    --title "$search_title" \
    --label "$FINDING_LABEL" \
    --label "$AUDIT_LABEL" \
    --label "$actor_label" \
    --body "$body" 2>/dev/null || echo "")

  if [[ -n "$issue_url" ]]; then
    local new_issue
    new_issue=$(grep -oE '[0-9]+$' <<< "$issue_url" || echo "")
    info "Created issue #$new_issue in $repo for: $check ($issue_url)"
    ISSUES_ADDED=$((ISSUES_ADDED + 1))

    # Record created issue for umbrella
    if [[ -n "$new_issue" ]]; then
      jq --null-input \
        --arg repo "$repo" \
        --arg category "$category" \
        --arg check "$check" \
        --arg severity "$severity" \
        --arg number "$new_issue" \
        --arg url "$issue_url" \
        '{repo:$repo,category:$category,check:$check,severity:$severity,number:$number,url:$url}' \
        >> "$ISSUES_FILE"
    fi
  else
    warn "Failed to create issue in $repo for: $check"
  fi
}

# create_umbrella_issue — create a summary GitHub issue for all compliance findings
# from the current audit run, organizing findings by category and repo.
create_umbrella_issue() {
  local audit_date
  audit_date=$(date -u +%Y-%m-%d)
  local title="Compliance audit — $audit_date"

  # Skip if no findings
  local total_findings
  total_findings=$(jq length "$FINDINGS_FILE")
  if [[ "$total_findings" -eq 0 ]]; then
    info "No findings — skipping umbrella issue"
    return
  fi

  # Check for existing open umbrella issue for today
  local existing_umbrella
  existing_umbrella=$(gh issue list --repo "$ORG/.github" \
    --label "$AUDIT_LABEL" \
    --state open \
    --search "\"$title\" in:title" \
    --json number,title \
    -q ".[] | select(.title == \"$title\") | .number" \
    2>/dev/null | sed -n '1p' || echo "")

  if [[ -n "$existing_umbrella" ]]; then
    info "Umbrella issue #$existing_umbrella already exists for $audit_date — skipping"
    return
  fi

  # Map finding categories to remediation groups
  # Each group: category_keys|display_name|remediation_script
  local groups=(
    "bootstrap|Never Bootstrapped (root cause)|bootstrap-new-repo.sh (org admin) — see AGENTS.md#creating-a-new-repository"
    "settings|Repository Settings|apply-repo-settings.sh"
    "push-protection|Push Protection & Secret Scanning|apply-repo-settings.sh (security_and_analysis) + per-repo ci.yml and .gitignore"
    "labels|Labels|apply_labels() in apply-repo-settings.sh"
    "rulesets|Repository Rulesets|apply-rulesets.sh"
    "ci-workflows|Workflows|per-repo workflow additions"
    "reusable-workflows|Reusable Workflows (disabled_manually)|gh workflow disable <workflow> -R <repo>"
    "action-pinning|Action SHA Pinning|pin actions to SHA in each workflow file"
    "dependabot|Dependabot Configuration|per-repo .github/dependabot.yml"
    "standards|Agent Standards (CLAUDE.md / AGENTS.md / copilot-setup-steps.yml)|per-repo doc and workflow additions"
  )

  local body
  body="## Compliance Audit — $audit_date

This umbrella issue tracks all findings from the automated compliance audit run on **$audit_date**.
Findings are grouped by remediation category. Address each category together to avoid duplicate agent PRs.

**Total findings:** $total_findings across $(jq -r '[.[].repo] | unique | length' "$FINDINGS_FILE") repositories

---

## Remediation Work Breakdown
"

  for group_entry in "${groups[@]}"; do
    IFS='|' read -r cat_key display_name remediation_script <<< "$group_entry"

    local cat_findings
    cat_findings=$(jq -c --arg cat "$cat_key" '[.[] | select(.category == $cat)]' "$FINDINGS_FILE")
    local cat_count
    cat_count=$(echo "$cat_findings" | jq 'length')

    [[ "$cat_count" -eq 0 ]] && continue

    local affected_repos
    affected_repos=$(echo "$cat_findings" | jq -r '[.[].repo] | unique | join(", ")')

    body+="
### $display_name ($cat_count finding(s))

**Remediation:** \`$remediation_script\`
**Affected repos:** $affected_repos

| Repo | Check | Severity |
|------|-------|----------|
"
    # Add per-finding rows with issue links where available
    while IFS= read -r finding; do
      local f_repo f_check f_severity f_number f_url
      f_repo=$(echo "$finding" | jq -r '.repo')
      f_check=$(echo "$finding" | jq -r '.check')
      f_severity=$(echo "$finding" | jq -r '.severity')

      # Look up issue link if we tracked it
      local issue_link=""
      if [[ -s "$ISSUES_FILE" ]]; then
        local issue_entry
        issue_entry=$(grep -F "\"repo\":\"$f_repo\"" "$ISSUES_FILE" 2>/dev/null | \
          jq -c --arg repo "$f_repo" --arg check "$f_check" \
          'select(.repo == $repo and .check == $check)' 2>/dev/null | sed -n '1p' || echo "")
        if [[ -n "$issue_entry" ]]; then
          f_number=$(echo "$issue_entry" | jq -r '.number')
          f_url=$(echo "$issue_entry" | jq -r '.url')
          issue_link=" ([#$f_number]($f_url))"
        fi
      fi

      body+="| \`$f_repo\` | \`$f_check\`$issue_link | \`$f_severity\` |
"
    done < <(echo "$cat_findings" | jq -c '.[]')

  done

  body+="
---
*Generated by the [weekly compliance audit](https://github.com/${ORG}/.github/blob/main/.github/workflows/compliance-audit.yml) on $(date -u "+%Y-%m-%d %H:%M UTC").*
*Address each remediation category as a single coordinated PR to avoid duplicate agent work.*"

  ensure_audit_label ".github"

  local umbrella_url
  umbrella_url=$(gh issue create --repo "$ORG/.github" \
    --title "$title" \
    --label "$AUDIT_LABEL" \
    --label "dev-lead" \
    --body "$body" 2>/dev/null || echo "")

  if [[ -n "$umbrella_url" ]]; then
    info "Created umbrella issue: $umbrella_url"
  else
    warn "Failed to create umbrella issue in $ORG/.github"
  fi
}

# close_resolved_issues <repo>: retire finding issues whose check is no longer
# present. Fail-CLOSED to match the detection paths (issue #1036):
#   AC2  — only for a repo actually scanned this run; a repo that was skipped,
#          scoped out, or aborted mid-collection has an empty findings set that
#          must NOT be read as "everything fixed".
#   AC3  — never when total findings across all repos is zero; that is a failed
#          scan, not a compliant org.
#   AC1c — enumerate ONLY the machine-owned FINDING_LABEL, never AUDIT_LABEL.
#   AC1  — close ONLY issues titled exactly `Compliance: <check>`.
#   AC1b — close ONLY issues whose body carries this tool's generated-by marker.
close_resolved_issues() {
  local repo="$1"

  # AC2: a repo that was not actually scanned this run must not have its findings
  # closed — its empty findings set is "not scanned", not "clean".
  if ! repo_was_audited "$repo"; then
    info "Skipping issue closure for $repo — not scanned this run (avoids closing live findings on a skipped/scoped-out repo)"
    return
  fi

  # AC2 (extended): skip repos with inconclusive checks (e.g. failed workflow-list
  # request in check_action_pinning). Collection was incomplete, so don't close.
  if repo_has_inconclusive_checks "$repo"; then
    info "Skipping issue closure for $repo — collection was inconclusive (closure-relevant check failed)"
    return
  fi

  # AC3: refuse to close anything on a zero-finding run. Detection is fail-closed
  # (an unreadable ruleset is drift, not a pass), so a total of zero across every
  # repo is a failed scan, not a compliant org.
  local total_findings
  total_findings=$(jq 'length' "$FINDINGS_FILE" 2>/dev/null || echo "")
  if [[ -z "$total_findings" ]]; then
    warn "Could not read total finding count from $FINDINGS_FILE — skipping issue closure (fail closed)"
    return
  fi
  if [[ "$total_findings" -eq 0 ]]; then
    warn "Total finding count is zero across all repos — treating as a failed scan and refusing to close any issue (issue #1036, AC3)"
    return
  fi

  # AC1c: enumerate ONLY machine-owned finding issues. `compliance-audit` is
  # deliberately NOT queried — hand-filed issues anyone labels it stay untouched.
  local open_issues_json
  open_issues_json=$(gh issue list --repo "$ORG/$repo" \
    --label "$FINDING_LABEL" \
    --state open \
    --limit 1000 \
    --json number,title,body 2>/dev/null || echo "[]")
  [[ -z "$open_issues_json" ]] && open_issues_json="[]"

  # Get current findings for this repo (bail if jq fails to avoid false closures)
  local current_checks
  if ! current_checks=$(jq -r --arg repo "$repo" '.[] | select(.repo == $repo) | .check' "$FINDINGS_FILE" 2>/dev/null); then
    warn "Failed to read findings for $repo — skipping issue closure to avoid false positives"
    return
  fi

  # Iterate one compact JSON object per line (jq escapes any newlines inside the
  # body, so a multi-line body cannot corrupt the loop).
  local obj
  while IFS= read -r obj; do
    [[ -z "$obj" ]] && continue
    local issue_num issue_title issue_body
    issue_num=$(jq -r '.number' <<< "$obj")
    issue_title=$(jq -r '.title' <<< "$obj")
    issue_body=$(jq -r '.body // ""' <<< "$obj")

    # AC1: only per-finding issues titled exactly `Compliance: <check>`. The
    # umbrella (`Compliance audit — <date>`) and hand-filed issues never match.
    case "$issue_title" in
      "Compliance: "*) : ;;
      *)
        info "Skipping #$issue_num in $repo — not a per-finding \`Compliance: <check>\` title: $issue_title"
        continue
        ;;
    esac

    # AC1b: only issues THIS TOOL created (evidenced by the generated-by marker),
    # never on the title or label alone.
    if ! issue_has_generated_marker "$issue_body"; then
      info "Skipping #$issue_num in $repo — no compliance-audit generated-by marker (not machine-created)"
      continue
    fi

    local check_name="${issue_title#Compliance: }"

    # If this check is no longer in findings, close the issue. The check id is
    # repository-derived, so compare it as a fixed whole-line string, and only a
    # definite no-match (exit 1) means resolved; an evaluation error (>1) must
    # never close a possibly-live finding (#1401).
    local match_rc=0
    grep -Fxq -- "$check_name" <<< "$current_checks" || match_rc=$?
    if [[ "$match_rc" -gt 1 ]]; then
      warn "Could not evaluate whether check '$check_name' is still present in $repo (grep exit $match_rc) — not closing #$issue_num"
      continue
    fi
    if [[ "$match_rc" -eq 1 ]] && check_is_inconclusive "$repo" "$check_name"; then
      info "Skipping #$issue_num in $repo — check '$check_name' could not be verified this run"
      continue
    fi
    if [[ "$match_rc" -eq 1 ]]; then
      if gh issue close "$issue_num" --repo "$ORG/$repo" \
          --comment "Resolved! This check is now passing as of $(date -u +%Y-%m-%d). Closing automatically." \
          2>/dev/null; then
        info "Closed resolved issue #$issue_num in $repo: $issue_title"
        ISSUES_REMOVED=$((ISSUES_REMOVED + 1))
      else
        warn "Failed to close resolved issue #$issue_num in $repo: $issue_title"
      fi
    fi
  done < <(echo "$open_issues_json" | jq -c '.[]' 2>/dev/null)
}

# print_planned_issue_actions: in read-only mode, report the issue mutations the
# script WOULD perform if run with --apply, so a maintainer can preview intent
# without touching production issue state (issue #1036, AC4). Read-only: prints
# the per-finding create/update plan and appends a note to the summary. Closures
# are not enumerated here (that would require querying every repo's open issues);
# the note makes clear they are gated behind --apply too.
print_planned_issue_actions() {
  local total
  total=$(jq 'length' "$FINDINGS_FILE" 2>/dev/null || echo 0)
  info "Would ensure org labels and file/update $total finding issue(s) (and close resolved ones) — suppressed in read-only mode."

  # Pre-parse findings into tab-separated format to avoid spawning jq inside the loop.
  local planned_actions
  planned_actions=$(jq -r '.[] | [.repo, .check] | @tsv' "$FINDINGS_FILE" 2>/dev/null || echo "")

  local p_repo p_check
  while IFS=$'\t' read -r p_repo p_check; do
    [[ -z "$p_repo" ]] && continue
    info "  would file/update: $ORG/$p_repo — Compliance: $p_check"
  done <<< "$planned_actions"
}

# ---------------------------------------------------------------------------
# Summary generation
# ---------------------------------------------------------------------------
generate_summary() {
  local total_repos="$1"
  local total_findings
  total_findings=$(jq length "$FINDINGS_FILE")

  local error_count
  error_count=$(jq '[.[] | select(.severity == "error")] | length' "$FINDINGS_FILE")
  local warning_count
  warning_count=$(jq '[.[] | select(.severity == "warning")] | length' "$FINDINGS_FILE")

  cat > "$SUMMARY_FILE" <<HEREDOC
# Org Compliance Audit Report — $(date -u +%Y-%m-%d)

## Summary

| Metric | Count |
|--------|-------|
| Repositories audited | $total_repos |
| Total findings | $total_findings |
| Errors (must fix) | $error_count |
| Warnings (should fix) | $warning_count |

HEREDOC

  if [[ "$total_findings" -eq 0 ]]; then
    echo "All repositories are fully compliant! No findings." >> "$SUMMARY_FILE"
    return
  fi

  # ── Findings by Check Type ──────────────────────────────────────────────────
  # Group by check name (not repo) to surface cross-repo patterns at a glance.
  # Errors first, then warnings; within each severity sorted by category then check.
  cat >> "$SUMMARY_FILE" <<'HEREDOC'
## Findings by Check Type

| Check | Severity | Category | Repos Affected |
|-------|----------|----------|----------------|
HEREDOC

  jq -r --arg org "$ORG" '
    group_by(.check)
    | map({
        check:      .[0].check,
        category:   .[0].category,
        severity:   .[0].severity,
        repos:      [.[].repo]
      })
    | sort_by([(if .severity == "error" then 0 else 1 end), .category, .check])
    | .[]
    | "| `\(.check)` | `\(.severity)` | \(.category) | \(.repos | map("[`" + . + "`](https://github.com/" + $org + "/" + . + ")") | join(", ")) |"
  ' "$FINDINGS_FILE" >> "$SUMMARY_FILE"

  # ── Per-Repo Scorecard ───────────────────────────────────────────────────────
  cat >> "$SUMMARY_FILE" <<'HEREDOC'

## Per-Repo Scorecard

| Repo | Errors | Warnings | Total |
|------|--------|----------|-------|
HEREDOC

  jq -r --arg org "$ORG" '
    group_by(.repo)
    | map({
        repo:     .[0].repo,
        errors:   ([.[] | select(.severity == "error")]   | length),
        warnings: ([.[] | select(.severity == "warning")] | length),
        total:    length
      })
    | sort_by(-.total)
    | .[]
    | "| [**\(.repo)**](https://github.com/" + $org + "/" + .repo + ") | \(.errors) | \(.warnings) | **\(.total)** |"
  ' "$FINDINGS_FILE" >> "$SUMMARY_FILE"

  # ── Category breakdown ───────────────────────────────────────────────────────
  cat >> "$SUMMARY_FILE" <<'HEREDOC'

## Findings by Category

HEREDOC

  for category in bootstrap ci-workflows reusable-workflows action-pinning dependabot settings push-protection labels rulesets standards; do
    local cat_count
    cat_count=$(jq --arg cat "$category" '[.[] | select(.category == $cat)] | length' "$FINDINGS_FILE")
    if [[ "$cat_count" -gt 0 ]]; then
      echo "- **$category:** $cat_count finding(s)" >> "$SUMMARY_FILE"
    fi
  done
  # Footer appended by main() after issue links are added
}

# ---------------------------------------------------------------------------
# Issue & PR link summary (appended after issue creation)
# ---------------------------------------------------------------------------
append_issue_pr_links() {
  [[ -s "$ISSUES_FILE" ]] || return

  # Collect open PRs per affected repo (one GraphQL call per repo) to find
  # those whose closingIssuesReferences include one of our compliance issues.
  local pr_data_file
  pr_data_file=$(mktemp)
  echo '[]' > "$pr_data_file"

  local repos_in_issues
  repos_in_issues=$(jq -rn '[inputs | .repo] | unique[]' "$ISSUES_FILE" 2>/dev/null || echo "")

  for repo in $repos_in_issues; do
    local repo_prs
    repo_prs=$(gh api graphql \
      -f owner="$ORG" -f name="$repo" \
      -f query='query($owner:String!,$name:String!){
        repository(owner:$owner,name:$name){
          pullRequests(states:OPEN,first:100){
            nodes{
              number url
              closingIssuesReferences(first:10){nodes{number}}
            }
          }
        }
      }' 2>/dev/null \
      | jq --arg repo "$repo" '[
          .data.repository.pullRequests.nodes[] | {
            repo:      $repo,
            pr_number: .number,
            pr_url:    .url,
            closes:    [.closingIssuesReferences.nodes[].number]
          }
        ]' 2>/dev/null || echo '[]')

    jq -n \
      --argjson existing "$(cat "$pr_data_file")" \
      --argjson new_prs "$repo_prs" \
      '$existing + $new_prs' > "$pr_data_file.tmp" \
      && mv "$pr_data_file.tmp" "$pr_data_file"
  done

  cat >> "$SUMMARY_FILE" <<'HEREDOC'

## Issues & Related PRs

Grouped by compliance check type. Each entry links to the GitHub Issue for the
finding in each affected repo; **Related PRs** shows open pull requests that
close that issue.

HEREDOC

  # Iterate checks in severity then alphabetical order
  local checks_ordered
  checks_ordered=$(jq -rn '[inputs]
    | group_by(.check)
    | map({check: .[0].check, severity: .[0].severity})
    | sort_by([(if .severity == "error" then 0 else 1 end), .check])
    | .[].check
  ' "$ISSUES_FILE" 2>/dev/null || echo "")

  while IFS= read -r check; do
    [[ -z "$check" ]] && continue

    local check_issues severity category issue_count
    check_issues=$(jq -cn --arg c "$check" '[inputs | select(.check == $c)] | sort_by(.repo)' "$ISSUES_FILE")
    severity=$(jq -r '.[0].severity' <<< "$check_issues")
    category=$(jq -r '.[0].category' <<< "$check_issues")
    issue_count=$(jq 'length' <<< "$check_issues")

    printf '\n### `%s`\n' "$check" >> "$SUMMARY_FILE"
    printf '**Severity:** `%s` | **Category:** %s | **%d repo(s) affected**\n\n' \
      "$severity" "$category" "$issue_count" >> "$SUMMARY_FILE"
    printf '| Repo | Issue | Related PRs |\n' >> "$SUMMARY_FILE"
    printf '|------|-------|-------------|\n' >> "$SUMMARY_FILE"

    while IFS= read -r issue_entry; do
      local repo issue_num issue_url pr_links
      repo=$(jq -r '.repo'    <<< "$issue_entry")
      issue_num=$(jq -r '.number' <<< "$issue_entry")
      issue_url=$(jq -r '.url'    <<< "$issue_entry")

      pr_links=$(jq -r \
        --arg repo "$repo" \
        --argjson inum "$issue_num" \
        '[.[] | select(.repo == $repo and (.closes | map(. == $inum) | any))
          | "[#\(.pr_number)](\(.pr_url))"]
        | if length > 0 then join(", ") else "—" end' \
        "$pr_data_file")

      printf '| [%s](https://github.com/%s/%s) | [#%s](%s) | %s |\n' \
        "$repo" "$ORG" "$repo" "$issue_num" "$issue_url" "$pr_links" \
        >> "$SUMMARY_FILE"
    done < <(jq -c '.[]' <<< "$check_issues")
  done <<< "$checks_ordered"

  rm -f "$pr_data_file"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
# Informational AGENTS.md structural-findings summary section
# ---------------------------------------------------------------------------
# structural_finding_count <tsv-file> — number of recorded structural findings
# (one per line) in the informational accumulator; 0 for an empty/missing file.
# Pure. This per-cycle count is what makes "two consecutive clean cycles"
# observable from the audit issue history (issue #647, AC #1).
structural_finding_count() {
  local file="$1"
  [[ -s "$file" ]] || { printf '0'; return 0; }
  # Branch on grep's exit status instead of discarding it. grep exits 1 on zero
  # matches (a genuine finding-free cycle → 0) but exits >=2 on an actual error
  # (e.g. a non-empty file that cannot be read). Swallowing the latter would
  # report "0 findings" — a CLEAN cycle — because we could not read the evidence,
  # which is the one failure mode this promotion-precondition counter must never
  # have (issue #647, AC #1). Propagate it as a hard failure instead so the cycle
  # is recorded as indeterminate, never clean.
  # Guard the assignment so the rc-based branching is deterministic in BOTH call
  # contexts. `grep -c` exits 1 on zero matches; under this script's own
  # `set -euo pipefail` a bare `n="$(grep …)"; rc=$?` exits the shell at the
  # assignment BEFORE `rc` is read when the function is called DIRECTLY (a `$( )`
  # caller suspends errexit and hides the bug). The `if` captures the status
  # without tripping errexit, so the error branches below are reachable however
  # the function is invoked — including from the bats tests that call it directly.
  local n rc
  if n="$(grep -c . "$file" 2>/dev/null)"; then rc=0; else rc=$?; fi
  if [[ "$rc" -eq 0 ]]; then printf '%s' "$n"; return 0; fi
  if [[ "$rc" -eq 1 ]]; then printf '0'; return 0; fi
  printf '::error::structural_finding_count: cannot read %s (grep exit %s)\n' "$file" "$rc" >&2
  return 1
}

# Append the structural-linter findings collected in STRUCTURAL_FINDINGS_FILE to
# the run summary as a clearly-labelled INFORMATIONAL (non-blocking) section that
# links to the rule-set / promotion-gate doc. These findings never opened issues
# and never affected the exit code — this section is their only surface.
append_structural_findings_summary() {
  local doc_link="https://github.com/$ORG/.github/blob/main/$AGENTS_MD_RULESET_DOC"
  local cycle_log_link="https://github.com/$ORG/.github/blob/main/$AGENTS_MD_CYCLE_LOG"
  local count
  count="$(structural_finding_count "$STRUCTURAL_FINDINGS_FILE")"
  # If the linter did not complete for one or more repos this cycle, the finding
  # count is not trustworthy (a suppressed failure leaves the accumulator empty).
  # Mark the cycle INDETERMINATE so it can never be recorded as a clean
  # zero-finding cycle (issue #647, AC #1).
  local lint_incomplete=""
  if [[ -f "$STRUCTURAL_LINT_ERROR_FILE" ]] && [[ -s "$STRUCTURAL_LINT_ERROR_FILE" ]]; then
    lint_incomplete="yes"
  fi
  {
    printf '\n## AGENTS.md Structural Findings (informational)\n\n'
    printf '_Non-blocking: these structural-linter findings are advisory only — they open no issues and never fail the audit. Rule set and informational → blocking promotion gate: [%s](%s)._\n\n' \
      "$AGENTS_MD_RULESET_DOC" "$doc_link"
    # Per-cycle record (issue #647, AC #1): the machine-counted number of
    # structural findings this cycle, plus the durable, tamper-evident home for
    # the maintainer's confirmed-false-positive determination. The audit cannot
    # itself confirm false positives (that is a human review), so it records the
    # count and points at the append-only committed cycle log.
    if [[ -n "$lint_incomplete" ]]; then
      printf '**Structural findings this cycle: INDETERMINATE.** The structural linter did not complete for one or more repositories this cycle, so the finding count is not trustworthy. **This cycle MUST NOT be recorded as clean** in the append-only [cycle log](%s) — investigate the linter failure and re-run before recording any determination. Promotion is never automatic.\n\n' \
        "$cycle_log_link"
    else
      printf '**Structural findings this cycle: %s.** Confirmed false positives are a maintainer determination — record this cycle'\''s count and any confirmed false positive (naming the maintainer) in the append-only [cycle log](%s). Two consecutive cycles with zero confirmed false positives **and** explicit maintainer sign-off are required before the check may be promoted to blocking; promotion is never automatic.\n\n' \
        "$count" "$cycle_log_link"
    fi
  } >> "$SUMMARY_FILE"

  if [[ ! -s "$STRUCTURAL_FINDINGS_FILE" ]]; then
    if [[ -n "$lint_incomplete" ]]; then
      printf 'No findings were recorded, but the structural linter did not complete for every scanned repo this cycle — see the INDETERMINATE note above. This is **not** a clean cycle.\n' >> "$SUMMARY_FILE"
    else
      printf 'No structural findings — every scanned `AGENTS.md` is structurally valid.\n' >> "$SUMMARY_FILE"
    fi
    return 0
  fi

  {
    printf '| Repo | Severity | Rule | Line | Finding |\n'
    printf '|------|----------|------|------|---------|\n'
  } >> "$SUMMARY_FILE"

  local repo sev rule line msg
  while IFS=$'\t' read -r repo sev rule line msg; do
    [[ -n "$repo" ]] || continue
    # A finding message can contain a literal '|' (e.g. a rule's alternation
    # regex like /standard|development standards/); escape it so it stays inside
    # the cell instead of splitting the markdown table column.
    msg="${msg//|/\\|}"
    printf '| `%s` | %s | `%s` | %s | %s |\n' "$repo" "$sev" "$rule" "$line" "$msg" \
      >> "$SUMMARY_FILE"
  done < "$STRUCTURAL_FINDINGS_FILE"
  return 0
}

main() {
  # Explicit apply flag (issue #1036, AC4). --apply enables mutation; it can also
  # be enabled via COMPLIANCE_AUDIT_APPLY=true (see APPLY default above).
  while [[ "$#" -gt 0 ]]; do
    case "$1" in
      --apply) APPLY="true"; shift ;;
      --) shift; break ;;
      *) shift ;;
    esac
  done

  # Preflight: verify GH_TOKEN is set and gh CLI is authenticated
  if [[ -z "${GH_TOKEN:-}" ]]; then
    echo "::error::GH_TOKEN is not set. Ensure ORG_SCORECARD_TOKEN secret is configured and passed as an env var to this step." \
      "Job-level env vars should be inherited, but add GH_TOKEN explicitly to the step env block as a workaround." >&2
    exit 1
  fi
  if ! gh auth status >/dev/null 2>&1; then
    echo "::error::gh auth failed — GH_TOKEN is set but authentication did not succeed." \
      "Check that ORG_SCORECARD_TOKEN is valid. If using a Fine-Grained token, ensure it has repository permissions: 'Administration: Read-only', 'Metadata: Read-only', 'Contents: Read-only', 'Issues: Read and write'; and organization permission: 'Metadata: Read-only' (required to list repositories)." >&2
    exit 1
  fi

  info "Starting compliance audit for $ORG"
  info "Report directory: $REPORT_DIR"
  info "Dry run: $DRY_RUN"
  info "Apply (mutate issues/labels): $APPLY"
  mutations_enabled || info "Read-only mode — no issues or labels will be created, commented on, or closed. Pass --apply or set COMPLIANCE_AUDIT_APPLY=true to enable mutation."

  # Initialize findings and issues tracking files
  echo "[]" > "$FINDINGS_FILE"
  : > "$ISSUES_FILE"
  # Record of repos actually scanned this run (issue #1036, AC2).
  : > "$AUDITED_REPOS_FILE"
  : > "$INCONCLUSIVE_CHECKS_FILE"
  # Informational AGENTS.md structural findings accumulate here (never in
  # FINDINGS_FILE) so they stay non-blocking (#645).
  : > "$STRUCTURAL_FINDINGS_FILE"
  : > "$STRUCTURAL_LINT_ERROR_FILE"

  # Get all non-archived repos in the org
  local repos
  repos=$(gh repo list "$ORG" --no-archived --json name -q '.[].name' --limit 500)

  # Drop repos outside the standard (NOT_SERVED_REPOS) before both the audit loop
  # and the issue-management loop, so no finding, issue or label lands there.
  local listed served="" all_repos_before_filter=""
  [[ -n "$repos" ]] && all_repos_before_filter="yes"
  for listed in $repos; do
    if is_not_served_repo "$listed" "$ORG"; then
      info "Skipping $ORG/$listed (not served — NOT_SERVED_REPOS)"
      continue
    fi
    served+="$listed"$'\n'
  done
  repos="$served"

  if [[ -z "$repos" ]]; then
    if [[ -z "$all_repos_before_filter" ]]; then
      warn "No repositories found in $ORG — check GH_TOKEN permissions"
      echo "[]" > "$FINDINGS_FILE"
      return 1
    else
      # Fall through: the zero-repo tail still writes summary.md and issue-counts.json.
      info "All repositories in $ORG are excluded (not-served); audit completes with no findings"
    fi
  fi

  if [[ ! -f "$RULESETS_SRC_DIR/merge-queue.json" ]]; then
    info "Merge queue: standards/rulesets/merge-queue.json is not codified yet; merge-queue-rule-missing and parameter-drift are skipped (the strict checks still run)"
  fi

  local repo_count=0

  for repo in $repos; do
    repo_count=$((repo_count + 1))
    log "Auditing $ORG/$repo"

    detect_ecosystems "$repo"
    if [[ ${#ECOSYSTEMS[@]} -eq 0 ]]; then
      info "Detected ecosystems: none"
    else
      info "Detected ecosystems: ${ECOSYSTEMS[*]}"
    fi

    # Fetch full repo JSON once and share with settings/push-protection checks
    local repo_json
    repo_json=$(gh_api "repos/$ORG/$repo" 2>/dev/null || echo "{}")
    if [[ "$repo_json" = "{}" ]]; then
      add_finding "$repo" "settings" "repo_metadata_unavailable" "error" \
        "Could not fetch repository metadata; settings and push-protection checks were skipped" \
        "standards/github-settings.md#repository-settings--standard-defaults"
      log_end
      continue
    fi

    check_required_workflows "$repo"
    check_action_pinning "$repo"
    check_reusable_workflow_paths "$repo"
    check_reusable_workflows_disabled "$repo"
    check_dependabot_config "$repo"
    check_repo_settings "$repo" "$repo_json"
    check_labels "$repo"
    check_rulesets "$repo" "$repo_json"
    check_codeowners "$repo"
    check_sonarcloud "$repo"
    check_sonar_s7637_exemption "$repo"
    check_nosonar_markers "$repo"
    check_codeql_default_setup "$repo"
    check_workflow_permissions "$repo"
    check_ci_concurrency "$repo"
    check_centralized_workflow_stubs "$repo"
    check_dev_lead_stub "$repo"
    check_stub_surface_drift "$repo"
    check_verbatim_stubs "$repo"
    check_centralized_check_names "$repo"
    check_claude_md "$repo"
    check_agents_md "$repo"
    check_copilot_setup_steps "$repo"
    check_copilot_instructions "$repo"
    check_check_suite_prefs "$repo"
    check_supply_chain "$repo"
    pp_run_all_checks "$repo"
    # Root-cause roll-up over the findings above — keep it last (#1724).
    check_bootstrap_signature "$repo"

    # Record that this repo's checks actually ran (AC2). Reached only past the
    # repo_json guard above — a repo whose metadata could not be fetched hits the
    # `continue` and is deliberately NOT recorded, so its issues are never closed.
    # Also skip if any closure-relevant check was inconclusive (issue #1036).
    if ! repo_has_inconclusive_checks "$repo"; then
      mark_repo_audited "$repo"
    fi

    log_end
  done

  info "Audit complete: $findings_count findings across $repo_count repositories"

  # Generate summary report
  generate_summary "$repo_count"

  # Append the informational (non-blocking) AGENTS.md structural-findings section
  # (#645). Ordered before issue management so it is part of the summary body.
  append_structural_findings_summary

  # Create/update/close issues — only when mutation is explicitly enabled (AC4).
  if mutations_enabled && [[ "$CREATE_ISSUES" = "true" ]]; then
    info "Managing issues..."

    for repo in $repos; do
      # Repos the org standard does not serve are never managed (#1343).
      if is_not_served_repo "$repo" "$ORG"; then
        info "Skipping issue management for $repo — repo is not served by the org standard"
        continue
      fi

      ensure_audit_label "$repo"
      ensure_required_labels "$repo"

      # Create issues for new findings (process substitution avoids subshell)
      while IFS= read -r finding; do
        [[ -z "$finding" ]] && continue
        local f_check f_severity f_detail f_standard_ref f_category
        f_category=$(echo "$finding" | jq -r '.category')
        f_check=$(echo "$finding" | jq -r '.check')
        f_severity=$(echo "$finding" | jq -r '.severity')
        f_detail=$(echo "$finding" | jq -r '.detail')
        f_standard_ref=$(echo "$finding" | jq -r '.standard_ref')

        create_issue_for_finding "$repo" "$f_category" "$f_check" "$f_severity" "$f_detail" "$f_standard_ref"
      done < <(jq -c --arg repo "$repo" '.[] | select(.repo == $repo)' "$FINDINGS_FILE")

      # Close issues for resolved findings
      close_resolved_issues "$repo"
    done

    # Create one umbrella issue per audit run grouping all findings by remediation category.
    # Both individual issues and the umbrella get the `dev-lead` label for agent pickup.
    create_umbrella_issue

    # Append per-check issue links and related open PRs to the step summary
    info "Fetching linked PRs for issue summary..."
    append_issue_pr_links
  elif [[ "$CREATE_ISSUES" = "true" ]]; then
    # Read-only (or dry-run): report what issue management WOULD do, mutate nothing (AC4).
    info "Read-only — issue management skipped (APPLY=$APPLY, DRY_RUN=$DRY_RUN). Planned actions:"
    print_planned_issue_actions
  else
    info "Skipping issue creation (CREATE_ISSUES=$CREATE_ISSUES)"
  fi

  # Write issue-management counts and append to summary (conditional on issue management running)
  if mutations_enabled && [[ "$CREATE_ISSUES" = "true" ]]; then
    printf '{"added":%d,"existing":%d,"removed":%d,"retriggered":%d}\n' \
      "$ISSUES_ADDED" "$ISSUES_EXISTING" "$ISSUES_REMOVED" "$ISSUES_RETRIGGERED" > "$ISSUE_COUNTS_FILE"
    cat >> "$SUMMARY_FILE" <<HEREDOC

## Issue Management

| Action | Count |
|--------|-------|
| Added (new) | $ISSUES_ADDED |
| Existing (updated) | $ISSUES_EXISTING |
| Re-triggered (dev-lead re-engaged) | $ISSUES_RETRIGGERED |
| Removed (resolved) | $ISSUES_REMOVED |
HEREDOC
  else
    printf '{"added":0,"existing":0,"removed":0,"retriggered":0}\n' > "$ISSUE_COUNTS_FILE"
    cat >> "$SUMMARY_FILE" <<HEREDOC

## Issue Management

_Issue management was skipped — read-only (APPLY=$APPLY, DRY\_RUN=$DRY_RUN, CREATE\_ISSUES=$CREATE_ISSUES)._
HEREDOC
  fi

  # Append footer (always last)
  cat >> "$SUMMARY_FILE" <<HEREDOC

---
*Generated by the [weekly compliance audit](https://github.com/$ORG/.github/blob/main/.github/workflows/compliance-audit.yml) on $(date -u "+%Y-%m-%d %H:%M UTC").*
HEREDOC

  # Output report paths
  echo "findings=$FINDINGS_FILE"
  echo "summary=$SUMMARY_FILE"

  info "Summary written to $SUMMARY_FILE"
  info "Findings written to $FINDINGS_FILE"

  cat "$SUMMARY_FILE"
}

# Run main only when executed directly, not when sourced (e.g. by bats tests
# that exercise individual helper functions).
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
