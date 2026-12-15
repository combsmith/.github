#!/usr/bin/env bash
# deploy-standard-workflows.sh — Deploy org-standard workflow stubs to all repos.
#
# Reads canonical stubs from standards/workflows/ and deploys them into every
# repo in the combsmith org by opening a pull request per repo (via the
# shared scripts/lib/standards-deploy.sh primitive). Only workflows that have a
# template in standards/workflows/ AND appear in the DEPLOYABLE_WORKFLOWS list
# below are eligible — tech-stack-specific workflows (ci.yml, sonarcloud.yml)
# must be set up manually.
#
# Deployment is PR-based, never a direct push to the default branch: a direct
# Contents-API push is rejected (HTTP 409) on repos whose ruleset enforces
# required status checks, and bypasses review/CI on the repos where it would
# succeed. Opening a PR works uniformly on protected and unprotected repos and
# leaves an auditable, CI-gated record. The PRs are labeled `standards-sync` and
# left for the normal review/auto-merge pipeline — this script never merges and
# never uses --admin. See combsmith/.github#478.
#
# Usage:
#   deploy-standard-workflows.sh [options]
#
# Options:
#   --dry-run              Print planned actions without opening any PRs.
#   --workflow <name.yml>  Deploy only this workflow (default: all deployable).
#   --repo <name>          Target a single repo instead of all org repos.
#   --force                Re-deploy even if the file looks correct (re-syncs).
#
# Requirements:
#   GH_TOKEN (or gh auth login) with repo scope (branch + PR creation).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/standards-deploy.sh
source "$SCRIPT_DIR/lib/standards-deploy.sh"
# Canary-ring pin model — shared with compliance-audit.sh so this sweep's notion
# of "drift" matches the audit's "non-compliant" and never reverts a repo's
# intentional ring/next pin back to the template's stable channel (#482).
# shellcheck source=scripts/lib/ring-pins.sh
source "$SCRIPT_DIR/lib/ring-pins.sh"
# ADR-0007 agent-ingress identity helpers — a role served by an agent-ingress.yml
# job must never have its per-role stub re-seeded (#1226).
# shellcheck source=scripts/lib/agent-ingress.sh
source "$SCRIPT_DIR/lib/agent-ingress.sh"
# Verbatim-managed stub detection + full-content compare — shared with
# compliance-audit.sh so the sweep and the audit agree on drift (#1277).
# shellcheck source=scripts/lib/stub-verbatim.sh
source "$SCRIPT_DIR/lib/stub-verbatim.sh"
# Caller-stub on:/permissions/concurrency surface-drift model — shared with
# compliance-audit.sh so a stub the audit flags `stub-surface-drift-*` is one this
# sweep re-syncs rather than skipping as "already compliant" (#1236).
# shellcheck source=scripts/lib/stub-surface.sh
source "$SCRIPT_DIR/lib/stub-surface.sh"
# Repos on CodeQL advanced setup — codeql_stub_applies() keeps the org CodeQL stub
# on the repos cut over to it, shared with compliance-audit.sh (#1696).
# shellcheck source=scripts/lib/codeql-advanced.sh
source "$SCRIPT_DIR/lib/codeql-advanced.sh"

# Global temp-file registry — cleaned up by EXIT trap even on premature exit.
declare -a _TMPFILES=()
trap 'rm -f "${_TMPFILES[@]+"${_TMPFILES[@]}"}"' EXIT

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
ORG="combsmith"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
STANDARDS_DIR="$REPO_ROOT/standards/workflows"

# Branch prefix + label for the PRs this script opens.
SYNC_BRANCH_PREFIX="standards-sync"
SYNC_LABEL="standards-sync"

# Engine-host repo (self-manages its workflow fleet and hosts reusable engines).
readonly ENGINE_HOST_REPO=".github-private"

# Repos exempt from blanket standard-workflow deployment.
#   .github         — self-host source of truth; its own callers use local refs
#                     (e.g. add-to-project.yml pins ./.github/...), which a
#                     channel-pinned stub must never overwrite.
#   .github-private — self-manages its workflow fleet (dev-lead runs inline, etc).
# A repo here may still opt into a *specific* workflow via SKIP_OVERRIDES below.
SKIP_REPOS=(".github" "$ENGINE_HOST_REPO")

# Repos the standard-workflow sweep does not serve at all (NOT_SERVED_REPOS,
# is_not_served_repo) — distinct from SKIP_REPOS above, and shared with
# compliance-audit.sh so the audit files nothing where the sweep deploys nothing
# (#1334, #1343).
# shellcheck source=scripts/lib/not-served-repos.sh
source "$SCRIPT_DIR/lib/not-served-repos.sh"

# Per-workflow opt-ins for otherwise-skipped repos. Keyed by workflow filename;
# value is a space-separated list of SKIP_REPOS that should still receive it.
# .github-private participates in the org Initiatives board, so it receives the
# add-to-project.yml caller (the org board is a single shared target — the stub
# is identical for every repo) while staying exempt from all other stubs.
#
# pr-auto-review.yml (#847): #844 made feature-ideation / pr-auto-review /
# initiative-driver universally required. The sweep landed them fleet-wide except
# on .github-private, which — as a SKIP_REPO — was exempted, leaving it missing
# pr-auto-review while the audit now flags it non-compliant. Opting it in here
# lets the sweep deploy the stub at .github-private's COMPUTED canary tier
# (`next`, via emit_ref_for) rather than a hand-pinned wrong tier — the other two
# are already present (feature-ideation re-pinned in place as a channel consumer,
# initiative-driver a verbatim self-managed stub), so only pr-auto-review opts in.
#
# nosonar-marker-gate.yml (#1670): the gate stub became universal-required when
# it rolled out to the fleet. .github-private has no caller of its own, so it
# opts in here and the sweep deploys the stub at its computed `next` tier.
declare -A SKIP_OVERRIDES=(
  ["add-to-project.yml"]="$ENGINE_HOST_REPO"
  ["pr-auto-review.yml"]="$ENGINE_HOST_REPO"
  ["nosonar-marker-gate.yml"]="$ENGINE_HOST_REPO"
)

# Required workflows a SKIP_REPO satisfies by SELF-MANAGING the file in its own
# tree (present verbatim / re-pinned in place as a channel consumer), rather than
# by opting into the blanket sweep via SKIP_OVERRIDES. Keyed by repo; value is a
# space-separated list of workflow filenames.
#
# #856 codifies why this declaration exists. The compliance audit requires every
# universal-required workflow (#844) on EVERY repo — including the SKIP_REPOS the
# sweep otherwise exempts. So for each SKIP_REPO, every workflow that is both
# universal-required AND deployable must be reconciled EITHER by a SKIP_OVERRIDES
# opt-in (sweep deploys it) OR by a SKIP_SELF_MANAGED entry here (the repo hosts
# it itself). A required+deployable workflow with neither is drift: the sweep
# skips it and the audit flags it required-but-missing forever — the exact gap
# #847 hit ad-hoc for .github-private / pr-auto-review. reconcile_skip_repo_required_workflows
# (bats-covered) fails if any such gap exists, keeping audit and deploy config in
# lockstep.
#
#   .github         self-hosts the full standard fleet (this repo is the source of
#                   truth; its callers use local ./ refs), so it self-manages ALL
#                   required+deployable workflows.
#   .github-private self-manages its fleet except pr-auto-review.yml (#847) and
#                   nosonar-marker-gate.yml (#1670), which it receives via the
#                   SKIP_OVERRIDES opt-ins above.
declare -A SKIP_SELF_MANAGED=(
  [".github"]="dev-lead.yml dependabot-automerge.yml dependency-audit.yml agent-shield.yml pr-review-mention.yml feature-ideation.yml pr-auto-review.yml initiative-driver.yml nosonar-marker-gate.yml"
  ["$ENGINE_HOST_REPO"]="dev-lead.yml dependabot-automerge.yml dependency-audit.yml agent-shield.yml pr-review-mention.yml feature-ideation.yml initiative-driver.yml"
)

# Workflows deployable from standards/workflows/<name>.
# Excludes only ci.yml and sonarcloud.yml (tech-stack-specific — set up manually).
# Most deploy verbatim (thin caller stubs, identical fleet-wide). feature-ideation
# is the exception: it carries a per-repo `project_context` edit, so it deploys
# SEED-IF-ABSENT and otherwise re-pins its OWN body in place — never overwriting
# the tuned body from the template. See BODY_PRESERVING_WORKFLOWS below.
DEPLOYABLE_WORKFLOWS=(
  pr-review-mention.yml
  persona-mention.yml
  dev-lead.yml
  agent-shield.yml
  auto-rebase.yml
  dependabot-automerge.yml
  dependabot-rebase.yml
  dependency-audit.yml
  nosonar-marker-gate.yml
  codeql.yml
  add-to-project.yml
  initiative-driver.yml
  pr-auto-review.yml
  feature-ideation.yml
  pr-review.yml
  dismiss-stale-bot-reviews.yml
)

# codeql.yml (#1696) is deployable but NOT universal: it goes only to the repos
# scripts/lib/codeql-advanced.sh lists as stub consumers (codeql_stub_applies).
# A repo still on default setup must never get it — GitHub rejects the stub's
# upload while default setup is on, so its required CodeQL check would fail.

# Deployable workflows whose stub BODY carries a documented per-repo edit the
# sweep must never clobber. feature-ideation's `project_context` (its only
# required per-repo customisation) is such an edit: re-syncing the body from the
# template would revert every repo's tuned context to the template default on
# every sweep — the config-loss footgun that forced #813's manual per-repo adds.
# A workflow listed here deploys SEED-IF-ABSENT: seeded from the template only
# when the stub is missing, and otherwise re-pinned in place from its OWN body
# (preserving project_context). Non-listed workflows keep the verbatim-overwrite
# re-sync (correct where the body is identical fleet-wide).
readonly BODY_PRESERVING_WORKFLOWS=(
  feature-ideation.yml
)

# is_body_preserving_workflow <name.yml> -> 0 if the workflow's body must be
# preserved on re-deploy (seed-if-absent + re-pin-in-place).
is_body_preserving_workflow() {
  local w="$1" p
  for p in "${BODY_PRESERVING_WORKFLOWS[@]}"; do
    [[ "$w" == "$p" ]] && return 0
  done
  return 1
}

# Repos whose stubs are compared by FULL BODY, not pin-only (#1285). repo-template
# is byte-compared against the standards channel by .github-private's
# template_stub_drift.sh, and new repos are created from it, so a pin-correct stub
# with a stale body must be drift here too — else the sweep reports `already
# compliant` while `Lint / template-drift` fails. Every other repo keeps the
# pin-only rule (no fleet-wide wave of comment-only sync PRs).
# BODY_PRESERVING_WORKFLOWS are exempt: their per-repo body is never re-synced.
readonly FULL_BODY_COMPARE_REPOS=(
  repo-template
)

# is_full_body_compare_repo <repo> -> 0 if <repo> (bare or org-qualified) has its
# stubs compared by full body.
is_full_body_compare_repo() {
  local repo="${1##*/}" r
  for r in "${FULL_BODY_COMPARE_REPOS[@]}"; do
    [[ "$repo" == "$r" ]] && return 0
  done
  return 1
}

# Deployable workflows the sweep only REPLACES where a caller already exists
# (#1125). pr-review.yml is not universal: only some repos run the reviewer, so the
# sweep never adds it to a repo that has no caller. Where one exists, it is replaced
# with the template body re-pinned to the repo's tier channel, and compliance
# compares the whole body (not just the pin), so a leftover per-repo edit such as a
# stub-level `concurrency:` block is drift.
readonly REPLACE_IF_PRESENT_WORKFLOWS=(
  pr-review.yml
)

# Repos whose copy of a workflow is the reusable ENGINE itself, not a caller, keyed
# by workflow filename (#1125). .github-private's pr-review.yml IS the pr-review
# engine (grandfathered name, #1127; its own caller is pr-review-trigger.yml), so
# the sweep must never read, replace or re-pin it.
declare -A ENGINE_HOST_REPOS=(
  ["pr-review.yml"]="$ENGINE_HOST_REPO"
)

# is_replace_if_present_workflow <name.yml> -> 0 if the workflow deploys only over
# an existing caller and is compared by full body.
is_replace_if_present_workflow() {
  local w="$1" p
  for p in "${REPLACE_IF_PRESENT_WORKFLOWS[@]}"; do
    [[ "$w" == "$p" ]] && return 0
  done
  return 1
}

# is_engine_host_target <name.yml> <repo> -> 0 if <repo>'s <name.yml> is the engine
# the workflow's callers invoke, so the sweep must never target it.
is_engine_host_target() {
  local w="$1" repo="${2##*/}" h
  local -a hosts
  read -r -a hosts <<< "${ENGINE_HOST_REPOS[$w]:-}"
  for h in "${hosts[@]+"${hosts[@]}"}"; do
    [[ "$repo" == "$h" ]] && return 0
  done
  return 1
}

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------
DRY_RUN=false
TARGET_WORKFLOW=""
TARGET_REPO=""
FORCE=false

# parse_args populates the DRY_RUN/TARGET_*/FORCE globals from the CLI. Called by
# main() (not at top level) so sourcing the script for tests defines functions
# without treating the sourcing harness's args as deploy options.
parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dry-run)   DRY_RUN=true; shift ;;
      --force)     FORCE=true;   shift ;;
      --workflow)  TARGET_WORKFLOW="$2"; shift 2 ;;
      --repo)      TARGET_REPO="$2";     shift 2 ;;
      -h|--help)
        sed -n '2,29p' "$0" | sed 's/^# \{0,1\}//'
        exit 0
        ;;
      *) echo "Unknown option: $1" >&2; exit 1 ;;
    esac
  done
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
# Log a message to stdout with [deploy] prefix.
log()  { echo "[deploy] $*"; }
# Log a skip message (informational, nothing done).
skip() { echo "[deploy] SKIP  $*"; }
# Log a dry-run action (would happen with --dry-run flag).
dry()  { echo "[deploy] DRY   $*"; }
# Log a successful action.
ok()   { echo "[deploy] OK    $*"; }
# Log an error message to stderr.
err()  { echo "[deploy] ERROR $*" >&2; }

# True if <repo> is in the SKIP_REPOS list (exempt from standard-workflow deployment).
is_skipped_repo() {
  local repo="$1" s
  for s in "${SKIP_REPOS[@]}"; do
    [[ "$repo" == "$s" ]] && return 0
  done
  return 1
}

# True if a normally-skipped repo has opted into this specific workflow via
# SKIP_OVERRIDES — lets a self-managed repo receive one stub while staying
# exempt from the rest.
repo_opts_into() {
  local repo="$1" workflow="$2"
  local opt_in="${SKIP_OVERRIDES[$workflow]:-}"
  [[ -z "$opt_in" ]] && return 1

  # Split the space-separated opt-in list into an array (read -r -a avoids the
  # pathname expansion an unquoted expansion would be subject to).
  local -a allowed_repos
  read -r -a allowed_repos <<< "$opt_in"
  local r
  for r in "${allowed_repos[@]}"; do
    [[ "$repo" == "$r" ]] && return 0
  done
  return 1
}

# True if <name.yml> is one of the workflows the sweep is responsible for
# deploying (DEPLOYABLE_WORKFLOWS). ci.yml / sonarcloud.yml are required org-wide
# but set up manually per tech stack, so the sweep never owns them.
is_deployable_workflow() {
  local w="$1" d
  for d in "${DEPLOYABLE_WORKFLOWS[@]}"; do
    [[ "$w" == "$d" ]] && return 0
  done
  return 1
}

# True if a SKIP_REPO satisfies <workflow> by self-managing it (declared in
# SKIP_SELF_MANAGED) rather than via a SKIP_OVERRIDES opt-in.
skip_repo_self_manages() {
  local repo="$1" workflow="$2"
  local managed="${SKIP_SELF_MANAGED[$repo]:-}"
  [[ -z "$managed" ]] && return 1

  local -a arr
  read -r -a arr <<< "$managed"
  local m
  for m in "${arr[@]}"; do
    [[ "$workflow" == "$m" ]] && return 0
  done
  return 1
}

# reconcile_skip_repo_required_workflows <required_wf...> — consistency guard
# (#856). Given the audit's REQUIRED_WORKFLOWS, print one line ("<repo> <wf>") per
# UNRECONCILED pair: a workflow that is both universal-required AND deployable,
# targeted at a SKIP_REPO, with NO reconciliation path — neither a SKIP_OVERRIDES
# opt-in nor a SKIP_SELF_MANAGED declaration. Returns 0 (no output) when the
# deploy config fully accounts for every required+deployable workflow on every
# SKIP_REPO; non-zero (listing the gaps) otherwise. Pure — no I/O beyond stdout.
reconcile_skip_repo_required_workflows() {
  local -a required=("$@")
  local gaps=0 repo wf
  for repo in "${SKIP_REPOS[@]}"; do
    for wf in "${required[@]}"; do
      is_deployable_workflow "$wf" || continue
      repo_opts_into "$repo" "$wf" && continue
      skip_repo_self_manages "$repo" "$wf" && continue
      echo "$repo $wf"
      gaps=$((gaps + 1))
    done
  done
  [[ "$gaps" -eq 0 ]]
}

# Fetch a file from the repo API in one call; outputs "sha<TAB>decoded-content".
# Returns empty string on 404.
fetch_existing() {
  local repo="$1" path="$2"
  local raw
  raw=$(gh api "repos/$ORG/$repo/contents/$path" 2>/dev/null) || { echo ""; return; }
  local sha encoded decoded
  sha=$(echo "$raw" | jq -r '.sha // empty')
  encoded=$(echo "$raw" | jq -r '.content // empty')
  decoded=$(echo "$encoded" | base64 -d 2>/dev/null || echo "")
  printf '%s\t%s' "$sha" "$decoded"
}

# probe_agent_ingress <repo> — read the repo's ADR-0007 agent-ingress.yml (#1226).
# Prints the decoded content and returns 0 when present; returns 1 when absent
# (HTTP 404 — the repo is not collapsed); returns 2 when the read is INCONCLUSIVE
# (any other error). Unlike fetch_existing, a transient error is NOT read as
# "absent": doing so would re-seed every collapsed stub on an API blip.
#
# A transient failure is retried (3 attempts, bounded backoff of
# AGENT_INGRESS_PROBE_BACKOFF seconds x attempt, default 2) before it is declared
# inconclusive; a 404 is returned as absent immediately. A success without a file
# payload (type=file, base64, non-empty content) is inconclusive, never "absent".
probe_agent_ingress() {
  local repo="$1" raw err errfile rc attempt=1 attempts=3 encoded
  errfile="$(mktemp)"
  while :; do
    rc=0
    raw=$(gh api "repos/$ORG/$repo/contents/.github/workflows/$AGENT_INGRESS_WORKFLOW" 2>"$errfile") || rc=$?
    [[ "$rc" -eq 0 ]] && break
    err="$(cat "$errfile")"
    if [[ "$(agent_ingress_gh_error_kind "$err")" == "missing" ]]; then
      rm -f "$errfile"
      # A 404 also means an inaccessible/unknown repo: confirm access before
      # accepting absence, else fail closed (inconclusive).
      gh api "repos/$ORG/$repo" --jq '.name' >/dev/null 2>&1 || return 2
      return 1
    fi
    if [[ "$attempt" -ge "$attempts" ]]; then
      rm -f "$errfile"
      return 2
    fi
    sleep "$(( attempt * ${AGENT_INGRESS_PROBE_BACKOFF:-2} ))"
    attempt=$(( attempt + 1 ))
  done
  rm -f "$errfile"
  encoded="$(jq -er 'select(.type == "file" and .encoding == "base64" and (.content | type) == "string" and (.content | length) > 0) | .content' <<<"$raw" 2>/dev/null)" || return 2
  printf '%s' "$encoded" | base64 -d 2>/dev/null || return 2
}

# template_requires_s7635_marker <template> -> 0 if the template carries a REAL
# `secrets: inherit` YAML line (indented key, not a `#`-comment/prose mention). Such
# stubs hand the reusable every org secret and must carry the inline
# `# NOSONAR(githubactions:S7635)` marker, else SonarCloud re-flags any consumer that
# copied the marker-less stub (#875/#876). Anchors `secrets:` to start-of-line-after-
# indent — mirrors the s7635-secrets-inherit.bats template guard.
template_requires_s7635_marker() {
  grep -qE '^[[:space:]]*secrets:[[:space:]]+inherit([[:space:]]|$)' "$1"
}

# stub_has_s7635_marker — 0 if the stub content on stdin carries the
# `# NOSONAR(githubactions:S7635)` marker on a real `secrets: inherit` line.
stub_has_s7635_marker() {
  grep -qE '^[[:space:]]*secrets:[[:space:]]+inherit[[:space:]].*NOSONAR\(githubactions:S7635\)'
}

# stub_has_only_surface_drift <workflow> <template> <existing_content> <repo> -> 0 if
# the stub is pin-correct, marker-correct, but has surface drift; non-zero otherwise.
# This distinguishes surface-drift-only failures from pin/marker issues (#1236).
stub_has_only_surface_drift() {
  local workflow="$1" template="$2" existing_content="$3" repo="$4"
  # If pin is wrong, this is not a surface-drift-only case.
  is_pin_compliant "$existing_content" "$template" "$repo" || return 1
  # If marker is missing, this is not a surface-drift-only case.
  if template_requires_s7635_marker "$template" \
     && ! stub_has_s7635_marker <<< "$existing_content"; then
    return 1
  fi
  # Only if both pin and marker are correct, check for surface drift.
  stub_any_surface_drift "$workflow" "$(< "$template")" "$existing_content"
}

# stub_set_job_names <template> <existing_content> — print <existing_content> with
# each caller job's `name:` set to the template's (#1753). A job the template names
# gets its existing `name:` line rewritten in place, or a new one inserted right
# after the job id line; a job the template leaves unnamed loses its `name:`. Jobs
# the template does not have, and every other line (the pin included), are left
# untouched, so a ring-pinned stub keeps its channel. Pure.
stub_set_job_names() {
  local template="$1" existing_content="$2"
  local wanted; wanted="$(stub_job_names "$template")"
  # Two passes over the stub: the first records, per job id, whether it already
  # has a direct-child `name:` and the indent of its children; the second edits.
  # shellcheck disable=SC2016  # awk program, no shell expansion intended
  WANTED="$wanted" awk '
    function indent(s,   n) { n = match(s, /[^ ]/); return n == 0 ? 0 : n - 1 }
    BEGIN {
      n = split(ENVIRON["WANTED"], w, "\n")
      for (i = 1; i <= n; i++) {
        if (w[i] == "") continue
        k = w[i]; sub(/: .*$/, "", k); sub(/:$/, "", k)
        v = w[i]; if (!sub(/^[^:]*: /, "", v)) v = ""
        want[k] = 1; wname[k] = v
      }
    }
    # Track the current job (cur) while inside the top-level jobs: block. Returns
    # 1 job id, 2 the job own name: line, 3 other child line, 4 continuation of
    # a name scalar, 5 blank line inside a name scalar, 0 blank/comment/other.
    function track(line,   blank, cmt, v) {
      blank = (line ~ /^[[:space:]]*$/)
      cmt = (line ~ /^[[:space:]]*#/)
      # A name scalar owns every deeper-indented line: blank and `#`-looking lines
      # inside a block scalar, deeper non-comment lines of a plain/quoted one.
      if (injobs && sc) {
        if (blank) return 5
        ind = indent(line)
        if (ind > nind && (blk || !cmt)) return 4
        sc = 0
      }
      if (blank || cmt) return 0
      if (line ~ /^jobs:/) { injobs = 1; jind = -1; cur = ""; sc = 0; return 0 }
      if (!injobs) return 0
      if (indent(line) == 0) { injobs = 0; cur = ""; sc = 0; return 0 }
      ind = indent(line)
      if (jind < 0) jind = ind
      if (ind <= jind) {
        cur = line; sub(/^[[:space:]]*/, "", cur); sub(/:.*$/, "", cur)
        cind = -1; return 1
      }
      if (cind < 0) cind = ind
      if (ind == cind && line ~ /^[[:space:]]*name:/) {
        v = line; sub(/^[[:space:]]*name:[[:space:]]*/, "", v)
        sub(/[[:space:]]+#.*$/, "", v); sub(/[[:space:]]+$/, "", v)
        sc = 1; nind = ind; blk = (v ~ /^[|>][-+0-9]*$/)
        # An unterminated multiline quoted scalar also owns deeper `#` lines.
        if (v ~ /^"/ && v !~ /^".*[^\\]"$/ && v != "\"\"") blk = 1
        if (v ~ /^\047/ && v !~ /^\047.*\047$/) blk = 1
        return 2
      }
      return 3
    }
    FNR == NR {
      t = track($0)
      if (t == 1) jobind[cur] = jind
      else if (t == 2) hasname[cur] = 1
      else if (t == 3 && !(cur in childind)) childind[cur] = cind
      next
    }
    FNR == 1 { injobs = 0; cur = ""; sc = 0; blk = 0; drop = 0; held = "" }
    {
      t = track($0)
      # Blank lines inside a dropped scalar are held: they belong to it if more
      # content follows, and are emitted if the scalar ended.
      if (drop && t == 5) { held = held $0 "\n"; next }
      if (drop && t == 4) { held = ""; next }
      if (held != "") { printf "%s", held; held = "" }
      drop = 0
      if (t == 2 && (cur in want)) {
        drop = 1
        if (wname[cur] != "") printf "%sname: %s\n", substr($0, 1, cind), wname[cur]
        next
      }
      print
      if (t == 1 && (cur in want) && wname[cur] != "" && !(cur in hasname)) {
        ci = (cur in childind) ? childind[cur] : jobind[cur] + 2
        printf "%" ci "sname: %s\n", "", wname[cur]
      }
    }
    END { if (held != "") printf "%s", held }
  ' <(printf '%s\n' "$existing_content") <(printf '%s\n' "$existing_content")
}

# merge_guarded_surfaces <workflow> <template> <existing_content> — merge the
# template's guarded surfaces (on:/permissions/concurrency) into the existing stub
# while preserving repo-specific customizations. Ensures missing surfaces are added
# and drift-induced removals are restored without losing documented liberties like
# pr-auto-review's workflow_run.workflows list (#1242). Outputs merged content.
merge_guarded_surfaces() {
  local workflow="$1" template="$2" existing_content="$3"
  local surfaces surface result extracted_surface
  local -a surface_list

  # Start with the existing content
  result="$existing_content"

  # Get guarded surfaces for this workflow
  surfaces="$(stub_guarded_surfaces "$workflow")" || return 0

  local old_ifs="$IFS"
  IFS=,
  # shellcheck disable=SC2206  # intentional comma split of a fixed internal list
  surface_list=($surfaces)
  IFS="$old_ifs"

  # For each DRIFTED guarded surface, replace its TOP-LEVEL block with the
  # template's. Unchanged surfaces are left alone (keeps permitted per-repo values
  # such as pr-auto-review's workflow_run.workflows), and indented job-level
  # `permissions:`/`concurrency:` blocks stay in their original `jobs.<id>` scope —
  # only column-0 keys are removed or appended, so the result stays valid YAML.
  # shellcheck disable=SC2016  # awk program, no shell expansion intended
  local extract_prog='
    function indent(s,   n) { n = match(s, /[^ ]/); return n == 0 ? 0 : n - 1 }
    {
      if (capturing) {
        if ($0 ~ /^[[:space:]]*$/ || $0 ~ /^[[:space:]]*#/) { print; next }
        if (indent($0) > keyindent) { print; next }
        capturing = 0
      }
      if ($0 ~ ("^" key ":")) {
        capturing = 1; keyindent = 0; print; next
      }
    }
  '
  local existing_surface merged_surface candidate preserved existing_line
  for surface in "${surface_list[@]}"; do
    stub_surface_drift "$template" "$result" "$surface" || continue
    if [[ "$surface" = "job-name" ]]; then
      # Not a top-level block: set each caller job's `name:` in place (#1753).
      candidate="$(stub_set_job_names "$template" "$result")"
      if stub_surface_drift "$template" "$candidate" "$surface"; then
        echo "Skipping '$surface': job-name repair does not clear drift (job ids differ from the template)" >&2
        continue
      fi
      result="$candidate"
      continue
    fi
    extracted_surface=$(printf '%s\n' "$template" | awk -v key="$surface" "$extract_prog")
    if [[ -z "$extracted_surface" ]]; then
      # No top-level block in the template, so a top-level repair cannot clear
      # the drift; skip instead of looping forever.
      echo "Skipping '$surface': no top-level block in template to repair from" >&2
      continue
    fi
    existing_surface=$(printf '%s\n' "$result" | awk -v key="$surface" "$extract_prog")
    # Keep repo-adjustable values (cron schedules, inline workflow_run.workflows)
    # from the existing stub instead of overwriting them with template defaults.
    merged_surface=$(printf '%s\n' "$extracted_surface" | EXISTING="$existing_surface" awk '
      function indent(s,   n) { n = match(s, /[^ ]/); return n == 0 ? 0 : n - 1 }
      BEGIN {
        n = split(ENVIRON["EXISTING"], lines, "\n")
        for (i = 1; i <= n; i++) {
          if (lines[i] ~ /^[[:space:]]*(-[[:space:]]*)?cron:/) cron[++nc] = lines[i]
          else if (lines[i] ~ /^[[:space:]]*workflows:[[:space:]]*\[/) wf[++nw] = lines[i]
          else if (lines[i] ~ /^[[:space:]]*workflows:[[:space:]]*(#.*)?$/) {
            # block-form list: capture the key line plus its deeper-indented entries
            ki = indent(lines[i]); ent = lines[i]; i++
            while (i <= n) {
              if (lines[i] ~ /^[[:space:]]*$/ || lines[i] ~ /^[[:space:]]*#/) { ent = ent "\n" lines[i]; i++ }
              else if (indent(lines[i]) > ki) { ent = ent "\n" lines[i]; i++ }
              else break
            }
            i--
            wf[++nw] = ent
          }
        }
      }
      {
        if (skipping) {
          if ($0 ~ /^[[:space:]]*$/ || $0 ~ /^[[:space:]]*#/ || indent($0) > ski) next
          skipping = 0
        }
        if ($0 ~ /^[[:space:]]*(-[[:space:]]*)?cron:/) { if (++ic <= nc) { print cron[ic]; next } }
        else if ($0 ~ /^[[:space:]]*workflows:[[:space:]]*(\[|(#.*)?$)/) {
          if (++iw <= nw) {
            print wf[iw]
            # a block-form template list is replaced wholesale: drop its entries
            if ($0 !~ /\[/) { skipping = 1; ski = indent($0) }
            next
          }
        }
        print
      }
    ')
    # If a per-repo value from the existing stub could not be preserved, do not repin
    preserved=1
    while IFS= read -r existing_line; do
      if [[ "$existing_line" =~ ^[[:space:]]*(-[[:space:]]*)?cron: ]] || [[ "$existing_line" =~ ^[[:space:]]*workflows:[[:space:]]*\[ ]]; then
        if ! printf '%s\n' "$merged_surface" | grep -qxF -- "$existing_line"; then
          preserved=0
          break
        fi
      fi
    done <<< "$existing_surface"
    if [[ "$preserved" -eq 1 ]]; then
      # Block-form workflow_run.workflows entries must also survive the merge.
      while IFS= read -r existing_line; do
        if ! printf '%s\n' "$merged_surface" | grep -qxF -- "$existing_line"; then
          preserved=0
          break
        fi
      done < <(printf '%s\n' "$existing_surface" | awk '
        /^[[:space:]]*workflows:[[:space:]]*(#.*)?$/ { inwf = 1; next }
        inwf && /^[[:space:]]*-[[:space:]]/ { print; next }
        inwf && !/^[[:space:]]*(#.*)?$/ { inwf = 0 }
      ')
    fi
    if [[ "$preserved" -ne 1 ]]; then
      echo "Skipping '$surface': cannot preserve repo-specific values while repairing" >&2
      continue
    fi
    # Replace the top-level block of this key IN PLACE with the merged version, so
    # its position relative to job-level blocks of the same key is preserved (the
    # drift comparator reads same-named blocks in file order). Append only when the
    # stub has no top-level block for the key at all.
    candidate=$(printf '%s\n' "$result" | MERGED="$merged_surface" awk -v key="$surface" '
      function indent(s,   n) { n = match(s, /[^ ]/); return n == 0 ? 0 : n - 1 }
      {
        if (skipping) {
          if ($0 ~ /^[[:space:]]*$/ || $0 ~ /^[[:space:]]*#/) next
          if (indent($0) > 0) next
          skipping = 0
        }
        if ($0 ~ ("^" key ":")) {
          if (!placed) { print ENVIRON["MERGED"]; print ""; placed = 1 }
          skipping = 1; next
        }
        print
      }
      END { if (!placed) { print ""; print ENVIRON["MERGED"] } }
    ')
    # Only accept the repair if it actually clears the drift; otherwise the stub
    # would stay drifted and every sweep would open a new PR
    if stub_surface_drift "$template" "$candidate" "$surface"; then
      echo "Skipping '$surface': top-level repair does not clear drift (likely nested drift)" >&2
      continue
    fi
    result="$candidate"
  done

  printf '%s' "$result"
  return 0
}

# is_already_compliant <existing_content> <template> <repo> -> 0 if the deployed
# stub needs no re-deploy. A stub is compliant only when it is BOTH pin-compliant
# (is_pin_compliant, below) AND — when its template carries a real `secrets: inherit`
# line — still carries the S7635 suppression marker on that line. A pin-correct stub that
# dropped the marker is DRIFT (#877): #875/#876 restored the marker in the templates
# but not the driver, so a re-sweep skipped already-pinned consumers (broodminder-
# export, bmad-bgreat-suite, …) whose stubs merged marker-less during #857. Flagging
# the missing marker as drift re-deploys and restores it. Kept targeted (pin + marker
# presence), NOT a byte-compare, to avoid churn on cosmetic diffs.
#
# A replace-if-present workflow (#1125) must additionally match the template body
# rendered at the repo's tier channel (stub_body_matches_template): its callers
# predate the template and carry per-repo edits, which are drift. So must every stub
# in a FULL_BODY_COMPARE_REPOS repo (repo-template, #1285) other than a
# BODY_PRESERVING_WORKFLOWS one, whose per-repo body is never re-synced.
#
# A pin-correct stub whose guarded `on:` / `permissions:` / `concurrency:` surface
# differs from the template is ALSO drift (#1236): the audit flags it
# `stub-surface-drift-*`, and skipping it here left the finding open every cycle
# (e.g. stubs missing the `merge_group:` trigger the templates gained). The check
# uses the audit's own comparison (lib/stub-surface.sh), so documented per-repo
# liberties (`with:` inputs, cron values, pr-auto-review's workflow list) are not
# drift. It is applied only where a redeploy actually rewrites the surface from the
# template — never to a SKIP_REPO or a body-preserving workflow, which are re-pinned
# from their OWN body (a surface diff there would re-flag forever, cf. #878; the
# audit likewise exempts the meta-repos).
is_already_compliant() {
  local existing_content="$1" template="$2" repo="$3" workflow="${2##*/}"
  is_pin_compliant "$existing_content" "$template" "$repo" || return 1
  if template_requires_s7635_marker "$template" \
     && ! stub_has_s7635_marker <<< "$existing_content"; then
    return 1
  fi
  if is_replace_if_present_workflow "$workflow" \
     || { is_full_body_compare_repo "$repo" && ! is_body_preserving_workflow "$workflow"; }; then
    stub_body_matches_template "$existing_content" "$template" "$repo" || return 1
  fi
  if { ! is_skipped_repo "$repo" || repo_opts_into "$repo" "$workflow"; } \
     && stub_any_surface_drift "$workflow" "$(< "$template")" "$existing_content"; then
    return 1
  fi
  return 0
}

# stub_body_matches_template <existing_content> <template> <repo> -> 0 iff the
# existing stub equals the template with its pin lines (`uses:` and `agent_ref:`)
# re-pinned to the channel emit_ref_for computes for <repo> — i.e. exactly what the
# sweep would deploy. CRLF- and trailing-newline-insensitive. A failed channel
# probe is never compliant.
stub_body_matches_template() {
  local existing_content="$1" template="$2" repo="$3" emit base rendered
  emit="$(emit_ref_for "$template" "$repo")" || return 1
  if [[ -n "$emit" ]]; then
    base="$(reusable_base_of "$template")"
    rendered="$(ring_repin_uses "$base" "$emit" < "$template" | tr -d '\r')"
  else
    rendered="$(tr -d '\r' < "$template")"
  fi
  [[ "$(printf '%s' "$existing_content" | tr -d '\r')" == "$rendered" ]]
}

# True if the existing decoded content already has the canonical uses: reference
# for this workflow (extracted from the template itself, so it tracks version bumps).
#
# Ring-aware (#482): templates pin a moving channel tag `<base>/stable`, but a
# repo on a non-stable ring tier legitimately pins `<base>/<tier>` (e.g.
# `<base>/ring1`). For those reusables the stub is compliant when it pins ANY ref
# the shared ring model accepts for THIS repo (its tier channel + the transitional
# legacy grace) — so the sweep never reverts an intentional ring/next pin. A non-ring
# template — one whose reusable is not registered in canary-rings.json, hence absent
# from RING_REUSABLES — keeps the exact-match rule.
is_pin_compliant() {
  local existing_content="$1" template="$2" repo="$3"
  local expected_uses
  expected_uses="$(stub_reusable_uses "$template")"
  # Verbatim-managed template (no REUSABLE uses: line — e.g. initiative-driver which
  # dispatches directly via gh CLI). Its action-step uses: lines (the gate tooling
  # checkout) are not a pin, so compare full content (CRLF-normalized): any other
  # difference is drift (#1277), and a correctly-deployed stub is never flagged.
  if [[ -z "$expected_uses" ]]; then
    stub_verbatim_matches "$existing_content" "$template" && return 0 || return 1
  fi

  local prefix="${expected_uses%@*}" ref_after="${expected_uses##*@}" base file
  # The base comes from the reusable filename: `<base>-reusable.yml`, or a
  # grandfathered registry name such as the pr-review engine `pr-review.yml` (#1125).
  # Without the latter, a pr-review caller would fall through to the substring match
  # below and a stale pin would read as compliant (the #1277 blind spot).
  base="$(reusable_base_of "$template")"
  if [[ -n "$base" ]]; then
    file="$(ring_reusable_file "$base")"
    file="${file//./\\.}"
    # Only treat it as ring-managed if the reusable is on the ring model AND the
    # template pins a channel tag (not a frozen @vX / SHA). The template ref may be
    # the bare `<base>/<tier>` OR the major-scoped `<base>/v<M>-<tier>` form (#657
    # F5) — post-migration the templates pin the v-form, so both must enter here.
    if ring_is_ring_reusable "$base" && [[ "$ref_after" =~ ^${base}/(v[0-9]+-)?(stable|next|ring[0-9]+)$ ]]; then
      # Major-scoped channels (#657 F5, #861, #870, #1267): the stub is compliant
      # only when it pins the CURRENT channel for its tier — `<base>/v<M>-<tier>`
      # where M is the highest major with a channel tag for THAT tier (not the
      # release major, and not "any major"). A stub left on a superseded major
      # (e.g. `dev-lead/v1-stable` once `dev-lead/v139-stable` exists), a wrong-tier
      # v-form, or a bare `<base>/<tier>` once a channel tag exists is drift and is
      # re-pinned to the ref emit_ref_for computes from the same helper. While the
      # agent has NO channel tag the bare-tier grace still applies. A failed tag
      # probe fails closed (never compliant). ring_pin_current is shared with the
      # audit so the sweep and the audit cannot disagree.
      local host existing_ref
      host="$(cut -d/ -f1-2 <<< "$prefix")"
      # Only a `uses:` line counts: a comment or `agent_ref:` carrying the current
      # tag must not mask a stale `uses:` pin.
      # Strip inline YAML comments first and require the reusable's `<file>@` ref,
      # so a ref written in a comment or on an unrelated job's `uses:` is ignored.
      # `sed -n 1p` (not `head -1`) reads the whole stream, so no writer sees a closed pipe.
      existing_ref=$(sed -E 's/[[:space:]]+#.*$//' <<< "$existing_content" \
        | grep -E "^[[:space:]]*(-[[:space:]]+)?uses:.*/${file}@${base}/" \
        | grep -oE "@${base}/[^[:space:]\"']+" | sed -n 1p || true)
      existing_ref="${existing_ref#@}"
      ring_pin_current "$host" "$base" "$repo" "$existing_ref" && return 0
      return 1
    fi
  fi

  grep -qF "$expected_uses" <<< "$existing_content" && return 0 || return 1
}

# reusable_uses_of <template> -> the template's first reusable `uses:` value
# (org/repo/…/<base>-reusable.yml@<ref>), comment/CR stripped, or empty.
reusable_uses_of() {
  local template="$1"
  stub_reusable_uses "$template"
  return 0
}

# reusable_base_of <template> -> the ring channel base (e.g. `auto-rebase`) of the
# template's reusable, or empty if the template does not call one. Recognises the
# `<base>-reusable.yml` convention and a ring agent whose registry `reusable` keeps a
# grandfathered name (the pr-review engine `pr-review.yml`, #1127/#1125).
reusable_base_of() {
  local prefix file stem; prefix="$(reusable_uses_of "$1")"; prefix="${prefix%@*}"
  if [[ "$prefix" =~ /([a-z0-9-]+)-reusable\.yml$ ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
    return 0
  fi
  file="${prefix##*/}"; stem="${file%.yml}"
  if [[ "$prefix" == */* && "$file" == *.yml && "$stem" =~ ^[a-z0-9-]+$ ]] \
     && ring_is_ring_reusable "$stem" \
     && [[ "$(ring_reusable_file "$stem")" == "$file" ]]; then
    printf '%s' "$stem"
  fi
  return 0
}

# reusable_host_of <template> -> the org/repo that HOSTS the reusable (and thus
# carries its release tags), e.g. `combsmith/.github-private` for dev-lead.
reusable_host_of() {
  local prefix; prefix="$(reusable_uses_of "$1")"; prefix="${prefix%@*}"
  cut -d/ -f1-2 <<< "$prefix"
  return 0
}

# emit_ref_for <template> <repo> -> the channel ref a (re)deployed stub in <repo>
# should pin (#657 F5). For a ring-managed reusable it is the repo's tier channel,
# major-scoped `v<M>-<tier>` when the agent has a CHANNEL tag, else the bare `<tier>`
# form. M is the CURRENT channel major for the repo's tier (highest existing
# `<base>/v<M>-<tier>` tag for that tier, #1267) — never the release major (#870),
# and never a major only cut on other tiers. It is RING_EXPECTED_REF from
# ring_pin_current, the same helper is_pin_compliant uses, so the sweep never emits
# a ref its own compliance check would reject. Empty for a non-ring template
# (deployed verbatim). Returns 1 on a failed tag probe. Requires GH_TOKEN.
emit_ref_for() {
  local template="$1" repo="$2" base host rc=0
  base="$(reusable_base_of "$template")"
  [[ -z "$base" ]] && return 0
  ring_is_ring_reusable "$base" || return 0
  host="$(reusable_host_of "$template")"
  ring_pin_current "$host" "$base" "$repo" "" || rc=$?
  [[ "$rc" -eq 2 ]] && return 1
  printf '%s' "$RING_EXPECTED_REF"
  return 0
}

# batch_pr_body <target_path>...
# Generate the PR body text for a batched workflow stub deployment from the
# repo-relative paths the PR changes (`.github/workflows/<name>.yml`). Formats the
# workflow names as a bullet list, includes standard boilerplate, and appends the
# declared-paths manifest (#1704): an HTML-comment block, one changed path per
# line, that the sync-scope guard (combsmith/.github-private
# scripts/lib/sync-scope-check.sh, #1700) parses to bound the PR's diff. Without
# it the guard fails closed on every sync PR. The closing `-->` sits on its own
# line because the guard drops the line that ends the block.
batch_pr_body() {
  local p lines="" manifest=""
  for p in "$@"; do
    lines+="- \`${p##*/}\`"$'\n'
    manifest+="${p}"$'\n'
  done
  printf 'Syncs the following org-standard workflow stub(s) from `%s/.github` (`standards/workflows/`), deployed verbatim:\n\n%s\nOpened by `scripts/deploy-standard-workflows.sh`. Stubs are thin callers; all behaviour lives in the reusables. See `standards/ci-standards.md`. Labeled `%s` and left for the normal review/auto-merge pipeline — the deploy script never merges directly.\n\n<!-- standards-sync:declared-paths\n%s-->\n' \
    "$ORG" "$lines" "$SYNC_LABEL" "$manifest"
}

# ---------------------------------------------------------------------------
# Deploy all drifted stubs for a single repo as ONE batched standards-sync PR.
# ---------------------------------------------------------------------------
deploy_repo() {
  local repo="$1"

  # NOTE: a skipped meta-repo (.github / .github-private) is NOT short-circuited
  # here — the per-workflow loop below fetches each stub to tell a self-host `./`
  # ref (stays exempt) from a channel-pinned consumer ref (re-pinned by the F5
  # sweep, #704). Each exempt workflow still logs its own `(exempt)` line.

  # ADR-0007 collapse (#1226). A collapsed repo serves a role from ONE job of
  # agent-ingress.yml and has deleted the per-role stub; re-seeding it would leave
  # both subscribed to the same events — every event double-dispatched. So read the
  # repo's ACTUAL ingress state once (never a hardcoded repo list — fan-out is
  # incremental) and skip any workflow whose role an ingress job serves. An
  # inconclusive read fails closed for the whole repo: a transient error must not
  # resurrect a collapsed stub.
  local ingress_content="" ingress_rc=0
  ingress_content="$(probe_agent_ingress "$repo")" || ingress_rc=$?
  if [[ "$ingress_rc" -eq 2 ]]; then
    err "$repo — could not read .github/workflows/$AGENT_INGRESS_WORKFLOW (ingress/repo state could not be verified); skipping the repo rather than risk re-seeding a collapsed stub"
    _OVERALL_FAILED=1
    return
  fi

  # Collect the drifted stubs for this repo (path/template pairs + names). For
  # ring-managed reusables the deployed template is REWRITTEN to pin the repo's
  # tier channel (major-scoped `v<M>-<tier>` when the agent has a release) — the
  # emit ref (#657 F5). Rewritten templates land in temp files cleaned up below.
  local -a paths=() templates=() names=() emits=() modes=()
  local workflow template target_path raw existing_sha existing_content emit deploy_template base repin_source mode role
  for workflow in "${WORKFLOWS[@]}"; do
    base=""; repin_source=""; emit=""; deploy_template=""; mode=""
    template="$STANDARDS_DIR/$workflow"
    target_path=".github/workflows/$workflow"
    if [[ ! -f "$template" ]]; then
      err "No template at $template — skipping $workflow for $repo"
      continue
    fi
    # Engine-host guard (#1125): the repo's copy is the reusable itself, not a
    # caller. Checked before any read, and --force does not lift it.
    if is_engine_host_target "$workflow" "$repo"; then
      skip "$repo/$workflow (engine host — this file is the reusable itself, never a caller)"
      continue
    fi
    # Audience guard (#1696): the CodeQL stub goes only to repos cut over to
    # advanced setup, never to a default-setup repo or an inline meta-repo.
    # Checked before any read, and --force does not lift it.
    if ! codeql_stub_applies "$workflow" "$repo"; then
      skip "$repo/$workflow (not a CodeQL stub consumer — scripts/lib/codeql-advanced.sh)"
      continue
    fi
    # Cutover guard (#1696): being listed is not proof of cutover. GitHub rejects
    # an advanced upload while default setup is on, so a stub merged then would
    # fail every CodeQL run. Deploy only when default setup is live-confirmed off;
    # an unreadable state fails closed (skip), and --force does not lift it.
    if [[ "$workflow" == "$CODEQL_STUB_WORKFLOW" ]]; then
      local cq_state
      cq_state="$(gh api "repos/$ORG/$repo/code-scanning/default-setup" --jq '.state' 2>/dev/null || echo "")"
      if [[ "$cq_state" != "not-configured" ]]; then
        skip "$repo/$workflow (CodeQL default setup state is '${cq_state:-unknown}', not 'not-configured' — disable it first: gh api -X PATCH repos/$ORG/$repo/code-scanning/default-setup -f state=not-configured)"
        continue
      fi
    fi
    # feature-ideation.yml is outside the collapse (schedule-driven, per-repo project_context).
    if [[ "$ingress_rc" -eq 0 && "$workflow" != "feature-ideation.yml" ]]; then
      role="$(agent_ingress_role_for_workflow "$workflow")"
      if agent_ingress_has_role_job "$role" <<< "$ingress_content"; then
        skip "$repo/$workflow (served by $AGENT_INGRESS_WORKFLOW job '$role')"
        continue
      fi
    fi
    raw=$(fetch_existing "$repo" "$target_path")
    existing_sha="${raw%%$'\t'*}"
    existing_content="${raw#*$'\t'}"

    # Meta-repo handling (#704). A skipped repo is exempt from blanket stub
    # deployment because it self-hosts most reusables via local `./` refs — a
    # channel-pinned template must never overwrite those. But a meta-repo also
    # CONSUMES the reusables it does not host (e.g. .github consumes dev-lead from
    # .github-private), and those channel-pinned consumer stubs must be re-pinned
    # by the F5 sweep or the major-scope migration skips them (freezing the inner
    # canary rings) and --retire-bare stays blocked. So process a skipped repo's
    # workflow only when its existing stub is a ring-managed channel CONSUMER; a
    # missing stub, a non-ring reusable, or a local `./` self-host ref stays exempt
    # (opt-ins via SKIP_OVERRIDES keep their verbatim-template path unchanged).
    repin_source="$template"
    if is_replace_if_present_workflow "$workflow"; then
      # Replace-if-present (#1125): never seed a repo that has no caller (an
      # unreadable file reads as absent here, which fails safe — nothing is added),
      # and leave a SKIP_REPO's own copy alone unless it opts in.
      if [[ -z "$existing_sha" ]]; then
        skip "$repo/$workflow (replace-if-present: no existing caller — never seeded)"
        continue
      fi
      if is_skipped_repo "$repo" && ! repo_opts_into "$repo" "$workflow"; then
        skip "$repo/$workflow (exempt)"
        continue
      fi
      mode="replace"
    elif is_skipped_repo "$repo" && ! repo_opts_into "$repo" "$workflow"; then
      base="$(reusable_base_of "$template")"
      if [[ -z "$existing_sha" ]] || [[ -z "$base" ]] || ! ring_is_ring_reusable "$base" \
         || ring_stub_selfhosts "$base" <<< "$existing_content"; then
        skip "$repo/$workflow (exempt)"
        continue
      fi
      # A channel consumer stub: re-pin the meta-repo's OWN stub body in place —
      # never overwrite its bespoke content with the generic template.
      if [[ "$DRY_RUN" != "true" ]]; then
        repin_source="$(mktemp)"; _TMPFILES+=("$repin_source")
        printf '%s\n' "$existing_content" > "$repin_source"
      fi
    elif is_body_preserving_workflow "$workflow"; then
      # feature-ideation carries a per-repo project_context the sweep must never
      # clobber. Seed the generic template ONLY when the stub is absent; when it
      # already exists, re-pin its OWN body in place (preserving project_context)
      # — the same "re-pin OWN body" mechanism the meta-repo branch above uses,
      # extended to regular target repos.
      if [[ -z "$existing_sha" ]]; then
        mode="seed"
      else
        mode="repin-in-place"
        if [[ "$DRY_RUN" != "true" ]]; then
          # Merge the canonical guarded surfaces (on:/permissions/concurrency) into the
          # repo's OWN body so fleet copies pick up surface fixes (e.g. #1576's bridge
          # concurrency group) while project_context is preserved. No-op when no drift.
          local merged_body
          merged_body="$(merge_guarded_surfaces "$workflow" "$(< "$template")" "$existing_content")"
          # Refuse drift that survives the merge (e.g. job-level permissions), as the
          # surface-drift-repin branch does; otherwise the stub is re-queued every sweep.
          if stub_any_surface_drift "$workflow" "$(< "$template")" "$merged_body"; then
            skip "$repo/$target_path surface drift not repairable by merge (e.g. job-level block); not queuing an unchanged stub"
            continue
          fi
          repin_source="$(mktemp)"; _TMPFILES+=("$repin_source")
          printf '%s\n' "$merged_body" > "$repin_source"
        fi
      fi
    elif [[ -n "$existing_sha" ]] && (! is_skipped_repo "$repo" || repo_opts_into "$repo" "$workflow") && ! is_body_preserving_workflow "$workflow" \
         && stub_has_only_surface_drift "$workflow" "$template" "$existing_content" "$repo"; then
      # Surface drift detected but pin and marker are correct (#1236): merge the
      # template's canonical guarded surfaces (on:/permissions/concurrency) into the
      # existing stub to fix the drift while preserving repo-specific customizations
      # like pr-auto-review's workflow_run.workflows list (#1242). This ensures
      # missing triggers/permissions/concurrency fields are added and drift-induced
      # removals are restored without losing documented per-repo liberties.
      mode="surface-drift-repin"
      local merged_stub
      merged_stub="$(merge_guarded_surfaces "$workflow" "$(< "$template")" "$existing_content")"
      # Refuse the re-pin when drift survives the merge (e.g. job-level permissions
      # the top-level repair cannot reach): queuing the unchanged stub would open a
      # no-op PR every sweep.
      if stub_any_surface_drift "$workflow" "$(< "$template")" "$merged_stub"; then
        skip "$repo/$target_path surface drift not repairable by merge (e.g. job-level block); not queuing an unchanged stub"
        continue
      fi
      if [[ "$DRY_RUN" != "true" ]]; then
        repin_source="$(mktemp)"; _TMPFILES+=("$repin_source")
        printf '%s\n' "$merged_stub" > "$repin_source"
      else
        repin_source="$template"
      fi
    fi

    # When repin_source is a copy of existing_content (meta-repo consumer or body-
    # preserving repin-in-place) and the template requires the S7635 marker but the
    # copy lacks it, inject the marker now. Without this, the deployed stub would
    # still be marker-less after the PR lands and is_already_compliant would flag it
    # as drift again on every subsequent sweep — an infinite redeployment loop (#878).
    if [[ "$repin_source" != "$template" ]] && [[ "$DRY_RUN" != "true" ]]; then
      if template_requires_s7635_marker "$template" && ! stub_has_s7635_marker < "$repin_source"; then
        local patched; patched="$(mktemp)"; _TMPFILES+=("$patched")
        sed -E 's/^([[:space:]]*secrets:[[:space:]]+inherit)([[:space:]]*#.*)?$/\1  # NOSONAR(githubactions:S7635) first-party trusted reusable/' "$repin_source" > "$patched"
        repin_source="$patched"
      fi
    fi

    if [[ -n "$existing_sha" ]] && [[ "$FORCE" == "false" ]] && is_already_compliant "$existing_content" "$template" "$repo"; then
      skip "$repo/$target_path already compliant"
      continue
    fi
    if ! emit="$(emit_ref_for "$template" "$repo")"; then
      err "$repo/$workflow — channel-major probe failed; skipping"
      _OVERALL_FAILED=1
      continue
    fi
    # assert-exists (#870): never pin a stub to a channel ref that has no tag. A
    # computed `v<M>-<tier>` (or bare tier) that does not resolve on the host would
    # break the caller's workflow on the next run, so refuse it here rather than
    # open a PR carrying a non-resolving pin.
    if [[ -n "$emit" ]]; then
      local emit_host
      emit_host="$(reusable_host_of "$template")"
      if ! ring_tag_exists "$emit_host" "$emit"; then
        err "$repo/$workflow — computed channel ref @${emit} does not resolve to a tag on ${emit_host}; refusing to deploy a non-resolving pin"
        _OVERALL_FAILED=1
        continue
      fi
    fi
    deploy_template="$repin_source"
    if [[ -n "$emit" ]] && [[ "$DRY_RUN" != "true" ]]; then
      base="$(reusable_base_of "$template")"
      deploy_template="$(mktemp)"
      ring_repin_uses "$base" "$emit" < "$repin_source" > "$deploy_template"
      _TMPFILES+=("$deploy_template")
    fi
    paths+=("$target_path"); templates+=("$deploy_template"); names+=("$workflow"); emits+=("$emit"); modes+=("$mode")
  done

  if [[ "${#names[@]}" -eq 0 ]]; then
    rm -f "${_TMPFILES[@]+"${_TMPFILES[@]}"}"; _TMPFILES=(); return  # nothing drifted for this repo
  fi

  local n="${#names[@]}" list branch
  list=$(IFS=', '; echo "${names[*]}")
  branch="${SYNC_BRANCH_PREFIX}/workflows-$(date -u +%Y%m%d)"
  local title="chore: sync ${n} org-standard workflow stub(s) from ${ORG}/.github"

  if [[ "$DRY_RUN" == "true" ]]; then
    local i
    for (( i = 0; i < n; i++ )); do
      [[ -n "${emits[i]}" ]] && dry "$repo/${names[i]} would pin @${emits[i]}"
      case "${modes[i]}" in
        seed)                dry "$repo/${names[i]} seed-if-absent: seeding fresh from template" ;;
        repin-in-place)      dry "$repo/${names[i]} re-pin uses in place — existing body/project_context preserved" ;;
        replace)             dry "$repo/${names[i]} replace-if-present: replacing existing caller with the template body" ;;
        surface-drift-repin) dry "$repo/${names[i]} surface drift detected: re-pin existing stub to preserve repo-specific values" ;;
      esac
    done
    dry "Would open PR for $repo (branch $branch) — ${n} stub(s): $list"
    rm -f "${_TMPFILES[@]+"${_TMPFILES[@]}"}"; _TMPFILES=(); return
  fi

  # Interleave (path, template) into the variadic file-pair args.
  local -a filepairs=() k
  for (( k = 0; k < n; k++ )); do filepairs+=("${paths[k]}" "${templates[k]}"); done

  local body outcome
  # Built from the same paths[] as filepairs, so the declared-paths manifest is
  # exactly the set of files this PR changes (#1704).
  body=$(batch_pr_body "${paths[@]}")
  outcome=$(sd_deploy_files_via_pr "$ORG/$repo" "$branch" "$SYNC_LABEL" "$title" "$body" "${filepairs[@]}") || true

  [[ "${#_TMPFILES[@]}" -gt 0 ]] && rm -f "${_TMPFILES[@]}"; _TMPFILES=()

  case "$outcome" in
    "OPENED "*)       ok   "$repo — opened ${outcome#OPENED } (${n} stub(s): $list)" ;;
    "SKIP_PR_OPEN "*) skip "$repo — sync PR #${outcome#SKIP_PR_OPEN } already open" ;;
    "FAILED "*)       err  "$repo — ${outcome#FAILED }" ;;
    *)                err  "$repo — unexpected outcome: ${outcome:-<none>}" ;;
  esac
}

# ---------------------------------------------------------------------------
# Entrypoint
# ---------------------------------------------------------------------------
# Main entry point — orchestrates workflow deployment to all repos in the org.
main() {
  parse_args "$@"

  [[ "$DRY_RUN" == "true" ]] && log "DRY RUN — no PRs will be opened"

  # Resolve target repos using pagination (handles orgs with >100 repos).
  declare -a REPOS
  if [[ -n "$TARGET_REPO" ]]; then
    REPOS=("$TARGET_REPO")
  else
    mapfile -t REPOS < <(gh repo list "$ORG" --limit 500 --no-archived --json name -q '.[].name')
  fi

  # Resolve target workflows
  declare -a WORKFLOWS
  if [[ -n "$TARGET_WORKFLOW" ]]; then
    WORKFLOWS=("$TARGET_WORKFLOW")
  else
    WORKFLOWS=("${DEPLOYABLE_WORKFLOWS[@]}")
  fi

  log "Deploying ${#WORKFLOWS[@]} workflow(s) to ${#REPOS[@]} repo(s)"

  _OVERALL_FAILED=0
  local repo
  for repo in "${REPOS[@]}"; do
    # Not served: holds for the org-wide sweep and for an explicit --repo alike,
    # so a targeted run cannot deploy into a repo the Maintainer has kept out.
    if is_not_served_repo "$repo"; then
      skip "$repo (not served — NOT_SERVED_REPOS)"
      continue
    fi
    deploy_repo "$repo"
  done

  if [[ "$_OVERALL_FAILED" -ne 0 ]]; then
    err "Completed with errors — one or more workflows were refused or failed; see above"
    exit 1
  fi
  log "Done."
}

# Run main only when executed directly, not when sourced (e.g. by bats tests
# that exercise individual helper functions like reconcile_skip_repo_required_workflows).
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
