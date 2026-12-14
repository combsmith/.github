#!/usr/bin/env bash
# sync-agent-pointers.sh — bring org repos in line with the agent-instruction
# pointer rule (combsmith/.github#1738, Epic #1733).
#
# AGENTS.md (plus docs/) is the single shared source of agent instructions. This
# sweep makes each repo's harness files point at it:
#
#   CLAUDE.md                        exactly the one line `@AGENTS.md`
#   GEMINI.md                        exactly the one line `@AGENTS.md`
#   .github/copilot-instructions.md  the short canonical pointer (< 2 KB)
#
# The canonical bytes live in standards/agent-pointers/ (the same files
# scripts/emit-standard-file.sh seeds into repo-template).
#
# Safety: a CLAUDE.md or GEMINI.md that carries rules of its own is NEVER
# overwritten. That content must first move into the repo's AGENTS.md or docs/
# by hand. The sweep reports such a repo as NEEDS-MIGRATION, opens nothing for
# it, and lists it in the closing summary. Only a missing file, the exact
# pointer, or a file that does nothing but reference AGENTS.md (see
# scripts/lib/agent-pointers.sh) is replaced. A repo without an AGENTS.md is
# skipped: a pointer to nothing is worse than what is there.
#
# Each repo gets at most ONE PR carrying every drifted file, labeled
# `agent-pointers`. The label is deliberately not `standards-sync`, so the PR
# is not auto-merged: the reviewer must confirm that any repo-specific facts in
# the old copilot-instructions.md already live in AGENTS.md. The sweep never
# merges and never pushes to a default branch (sd_deploy_files_via_pr).
#
# Usage:
#   sync-agent-pointers.sh [options]
#
# Options:
#   --dry-run          Print planned actions without opening any PRs.
#   --repo <name>      Target a single repo instead of all org repos.
#
# Requirements:
#   GH_TOKEN (or gh auth login) with repo scope (branch + PR creation).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/standards-deploy.sh
source "$SCRIPT_DIR/lib/standards-deploy.sh"
# shellcheck source=scripts/lib/agent-pointers.sh
source "$SCRIPT_DIR/lib/agent-pointers.sh"
# shellcheck source=scripts/lib/pr-limit-gate.sh
source "$SCRIPT_DIR/lib/pr-limit-gate.sh"

for _cmd in gh jq base64; do
  command -v "$_cmd" >/dev/null 2>&1 || { echo "::error::${_cmd} is required but not installed." >&2; exit 1; }
done
unset _cmd

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
ORG="combsmith"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
POINTER_DIR="${POINTER_DIR:-$REPO_ROOT/standards/agent-pointers}"

SYNC_BRANCH_PREFIX="agent-pointers"
SYNC_LABEL="agent-pointers"

# Repos exempt from the sweep.
#   .github         — its AGENTS.md split and pointer land under #1737.
#   .github-private — self-manages its tree (combsmith/.github-private#2838).
SKIP_REPOS=(".github" ".github-private")

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------
DRY_RUN=false
TARGET_REPO=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=true; shift ;;
    --repo)
      [[ $# -ge 2 ]] || { echo "--repo needs a value" >&2; exit 1; }
      TARGET_REPO="$2"; shift 2 ;;
    -h|--help)
      sed -n '2,37p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
log()   { echo "[agent-pointers] $*"; }
skip()  { echo "[agent-pointers] SKIP  $*"; }
dry()   { echo "[agent-pointers] DRY   $*"; }
ok()    { echo "[agent-pointers] OK    $*"; }
err()   { echo "[agent-pointers] ERROR $*" >&2; }
needs() { echo "[agent-pointers] NEEDS-MIGRATION $*"; }

is_skipped_repo() {
  local repo="$1" s
  for s in "${SKIP_REPOS[@]}"; do
    [[ "$repo" == "$s" ]] && return 0
  done
  # GitHub security-advisory temporary private forks (<repo>-ghsa-xxxx-xxxx-xxxx)
  # are short-lived; their parent repo is the one to convert.
  [[ "$repo" =~ -ghsa-[a-z0-9]{4}-[a-z0-9]{4}-[a-z0-9]{4}$ ]] && return 0
  return 1
}

# fetch_file <repo> <path> <dest> — write the decoded file to <dest>.
# Returns 0 on success, 1 when the file is genuinely absent (HTTP 404 / empty),
# and 2 on any other failure (network, rate limit, decode) so callers can skip
# the repo rather than treat the file as absent and overwrite it.
fetch_file() {
  local repo="$1" path="$2" dest="$3" raw rc=0 encoded
  rm -f "$dest"
  raw=$(gh api "repos/$ORG/$repo/contents/$path" 2>&1) || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    if [[ "$raw" == *"HTTP 404"* || "$raw" == *"Not Found"* ]]; then
      return 1
    fi
    err "$repo — failed to fetch $path: $raw"
    return 2
  fi
  encoded=$(printf '%s' "$raw" | jq -r '.content // empty' 2>/dev/null || true)
  [[ -n "$encoded" ]] || return 1
  printf '%s' "$encoded" | { base64 -d 2>/dev/null || base64 -D 2>/dev/null; } > "$dest" || { rm -f "$dest"; return 2; }
}

# ---------------------------------------------------------------------------
# Sync a single repo.
# ---------------------------------------------------------------------------
declare -a NEEDS_MIGRATION=()

sync_repo() {
  local repo="$1"
  if is_skipped_repo "$repo"; then
    skip "$repo (exempt)"
    return 0
  fi

  local work
  work="$(mktemp -d)"
  tmpdirs+=("$work")

  local fetch_rc=0
  fetch_file "$repo" "AGENTS.md" "$work/AGENTS.md" || fetch_rc=$?
  if [[ "$fetch_rc" -eq 1 ]]; then
    skip "$repo has no AGENTS.md — add one before pointing CLAUDE.md / GEMINI.md at it"
    return 0
  elif [[ "$fetch_rc" -eq 2 ]]; then
    return 0
  fi

  # (repo path, canonical file) pairs; collect the ones that drift.
  local -a deploy_args=() changed=() blocked=()
  local path canon base cls
  for path in CLAUDE.md GEMINI.md .github/copilot-instructions.md; do
    base="${path##*/}"
    canon="$POINTER_DIR/$base"
    fetch_rc=0
    fetch_file "$repo" "$path" "$work/$base" || fetch_rc=$?
    if [[ "$fetch_rc" -eq 2 ]]; then
      skip "$repo — transient error fetching $path; leaving repo untouched"
      return 0
    fi

    if [[ "$path" == ".github/copilot-instructions.md" ]]; then
      if [[ -f "$work/$base" ]] && cmp -s "$work/$base" "$canon"; then
        continue
      fi
    else
      cls="$(ap_classify "$work/$base")"
      case "$cls" in
        POINTER) continue ;;
        HAS_CONTENT) blocked+=("$path"); continue ;;
        ABSENT|REFERENCE_ONLY) : ;;
        *) err "$repo — unexpected classification '$cls' for $path"; return 1 ;;
      esac
    fi
    changed+=("$path")
    deploy_args+=("$path" "$canon")
  done

  if [[ "${#blocked[@]}" -gt 0 ]]; then
    needs "$repo — ${blocked[*]} carries its own rules; move them into AGENTS.md or docs/, then re-run. No PR opened."
    NEEDS_MIGRATION+=("$repo")
    return 0
  fi

  if [[ "${#changed[@]}" -eq 0 ]]; then
    skip "$repo already carries the agent pointers"
    return 0
  fi

  local branch title body
  branch="${SYNC_BRANCH_PREFIX}/$(date -u +%Y%m%d)"
  title="chore: point agent instruction files at AGENTS.md"
  body="$(printf 'Brings this repo in line with the agent-instruction pointer rule (combsmith/.github#1738, Epic combsmith/.github#1733). `AGENTS.md` plus `docs/` is the single source of agent instructions.\n\nFiles set to the canonical form from `combsmith/.github` `standards/agent-pointers/`:\n\n%s\n\n- `CLAUDE.md` and `GEMINI.md` are exactly the one line `@AGENTS.md`.\n- `.github/copilot-instructions.md` is a short pointer to `AGENTS.md`, under 2 KB.\n\n**Reviewer:** before merging, confirm that any repo-specific facts in the old `.github/copilot-instructions.md` (stack, commands, env vars, test thresholds) already live in `AGENTS.md` or `docs/`, and move them there in this PR if not.\n\nOpened by `scripts/sync-agent-pointers.sh`. Labeled `%s`. The sweep never merges.\n' "$(printf -- '- `%s`\n' "${changed[@]}")" "$SYNC_LABEL")"

  if [[ "$DRY_RUN" == "true" ]]; then
    dry "Would open PR for $repo (branch $branch) — ${changed[*]}"
    return 0
  fi

  # Source-side PR admission gate (AGENTS.md "Pull Request Limits"): defer, never
  # fail, when the org-wide automation queue is at its cap.
  local gate_rc=0
  plg_admission_gate "$GATE_SOURCE" >/dev/null || gate_rc=$?
  if [[ "$gate_rc" -eq 1 ]]; then
    skip "$repo — PR admission gate deferred (automation queue at cap); re-run later"
    return 0
  elif [[ "$gate_rc" -ne 0 ]]; then
    err "$repo — PR admission gate error (rc=$gate_rc); deferring to be safe"
    return 0
  fi

  local outcome
  outcome=$(sd_deploy_files_via_pr "$ORG/$repo" "$branch" "$SYNC_LABEL" "$title" "$body" "${deploy_args[@]}") || true

  case "$outcome" in
    "OPENED "*)       ok   "$repo — opened ${outcome#OPENED } (${changed[*]})" ;;
    "SKIP_PR_OPEN "*) skip "$repo — agent-pointers PR #${outcome#SKIP_PR_OPEN } already open" ;;
    "FAILED "*)       err  "$repo — ${outcome#FAILED }" ;;
    *)                err  "$repo — unexpected outcome: ${outcome:-<none>}" ;;
  esac
}

# ---------------------------------------------------------------------------
# Entrypoint
# ---------------------------------------------------------------------------
declare -a tmpdirs=()
trap '[ "${#tmpdirs[@]}" -eq 0 ] || rm -rf "${tmpdirs[@]}"' EXIT

# Fail loud if the canonical files are missing or malformed.
for _f in CLAUDE.md GEMINI.md; do
  ap_is_pointer "$POINTER_DIR/$_f" || { err "canonical $POINTER_DIR/$_f is not exactly '@AGENTS.md'"; exit 1; }
done
[[ -f "$POINTER_DIR/copilot-instructions.md" ]] || { err "missing canonical $POINTER_DIR/copilot-instructions.md"; exit 1; }
unset _f

[[ "$DRY_RUN" == "true" ]] && log "DRY RUN — no PRs will be opened"

GATE_SOURCE="${PR_LIMIT_SOURCE:-}"
if [[ -z "$GATE_SOURCE" && "$DRY_RUN" != "true" ]]; then
  GATE_SOURCE="$(gh api user -q .login 2>/dev/null || true)"
fi
GATE_SOURCE="${GATE_SOURCE:-agent-pointers}"

declare -a REPOS
if [[ -n "$TARGET_REPO" ]]; then
  REPOS=("$TARGET_REPO")
else
  # Capture first so a `gh repo list` failure aborts instead of yielding an
  # empty list that the sweep would report as a clean success.
  repo_list="$(gh repo list "$ORG" --limit 500 --no-archived --json name -q '.[].name')" \
    || { err "failed to list repos for $ORG"; exit 1; }
  mapfile -t REPOS <<< "$repo_list"
fi

log "Checking agent pointers in ${#REPOS[@]} repo(s)"

for repo in "${REPOS[@]}"; do
  [[ -n "$repo" ]] || continue
  sync_repo "$repo" || true
done

if [[ "${#NEEDS_MIGRATION[@]}" -gt 0 ]]; then
  log "Repos needing manual migration (${#NEEDS_MIGRATION[@]}): ${NEEDS_MIGRATION[*]}"
fi
log "Done."
