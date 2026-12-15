#!/usr/bin/env bash
set -euo pipefail
# bootstrap-new-repo.sh — one-shot, DRY_RUN-aware bootstrap that brings a newly
# created repo to full org compliance by ORCHESTRATING the existing apply-*
# scripts. It reimplements no policy (issue #967, epic #964):
#
#   • repo settings + security/GHAS + secret-scanning push protection come from
#     scripts/apply-repo-settings.sh (which sources scripts/lib/push-protection.sh)
#   • the two sanctioned fleet rulesets — pr-quality + code-quality, each carrying
#     the mandatory bypass actors combsmith-dependabot-automrg (Integration app) +
#     OrganizationAdmin, both bypass_mode "always" — come from
#     scripts/apply-rulesets.sh, which sources them from combsmith/.github
#     (standards/rulesets/*.json, relocated there under #575). Required status
#     checks are carried in those ruleset JSONs, not wired here. The repo-local
#     `release-channel-tags` ruleset is NOT applied to bootstrapped repos — it
#     protects .github-private's own pr-review/** + dev-lead/** release tags only.
#     No legacy/ad-hoc `main` ruleset is created.
#   • the standard label set + CODEOWNERS-team verification are bootstrap data,
#     applied/verified here.
#
# Steps run in sequence and FAIL FAST: if repo settings or rulesets fail, the
# remaining steps are skipped and the script exits non-zero with a FAIL summary.
#
# It also CONFIRMS the new repo's release ring (issue #968): the ring is a
# deliberate, auditable choice (default stable). The confirmation is always
# recorded (operator + value + timestamp). A non-stable ring is registered in
# BOTH central files — standards/canary-rings.json here AND scripts/lib/ring-pins.sh
# in combsmith/.github (cross-repo, via the aw-standards-sync.sh PR pattern,
# kept in sync) — and the shipped caller stub is repinned to the matching channel
# tag @<agent>/<ring>, so audit/fleet drift never sees the repo in two rings.
#
# Usage:
#   bash scripts/bootstrap-new-repo.sh owner/new-repo
#   bash scripts/bootstrap-new-repo.sh --ring ring1 owner/new-repo
#   bash scripts/bootstrap-new-repo.sh --codeql default owner/new-repo
#   DRY_RUN=true bash scripts/bootstrap-new-repo.sh owner/new-repo
#
# Env:
#   DRY_RUN          "true" → print intent, make no write calls. Bridged onto
#                    apply-repo-settings.sh's DEV_LEAD_DRY_RUN and
#                    apply-rulesets.sh's DRY_RUN from this single flag.
#   GH_TOKEN         classic PAT with repo + admin scope (apply-repo-settings.sh
#                    rejects OAuth app tokens for the check-suites API).
#   CODEOWNERS_TEAM  expected first CODEOWNERS owner (default @combsmith/org-leads).
#   (apply-repo-settings.sh gets the owner half of owner/new-repo as ORG and the
#   bare repo name as its argument — #1308.)
#   CANARY_RINGS     ring SoT path (default standards/canary-rings.json next to this repo).
#   STANDARDS_REPO   repo holding the cross-repo ring-pins.sh (default combsmith/.github).
#   RING_PINS_PATH   ring-pins.sh path within STANDARDS_REPO (default scripts/lib/ring-pins.sh).
#   CODEQL_SETUP     advanced | default — same as --codeql (default advanced).
#   CODEQL_DEFAULT_SETUP_POLL_TRIES / CODEQL_DEFAULT_SETUP_POLL_SLEEP
#                    bound the wait for default setup to report not-configured
#                    (default 30 tries, 5s apart).
#
# Args:
#   --ring <stable|ring1|ring0|next>   release ring to confirm (default stable).
#   --agent <name>                     agent whose rings/stub this repo joins (default dev-lead).
#   --codeql <advanced|default>        what to do with the codeql.yml stub inherited
#                                      from repo-template (default advanced, #1701):
#                                      advanced — PR adding the repo to the advanced
#                                      list in STANDARDS_REPO + switch CodeQL default
#                                      setup off (the attached code-security
#                                      configuration must allow advanced setup);
#                                      default  — opt out: PR removing the stub.
#
# Test seams: APPLY_REPO_SETTINGS / APPLY_RULESETS override the sub-script paths.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"

# Repos approved for CodeQL advanced setup (#1696). A new repo that inherits the codeql.yml stub
# from repo-template joins the list (#1701) unless it opts out with --codeql default.
# shellcheck source=scripts/lib/codeql-advanced.sh
source "$SCRIPT_DIR/lib/codeql-advanced.sh"

# Shared, idempotent .gitignore secrets-baseline upsert (issue #798). Sourced so
# the new repo auto-onboards the marker-wrapped L1 block; L2 stays per-repo.
# shellcheck source=scripts/lib/gitignore-baseline.sh
source "$SCRIPT_DIR/lib/gitignore-baseline.sh"

DRY_RUN="${DRY_RUN:-false}"
# Canonical source of the marker-wrapped L1 block: this repo's own /.gitignore
# (maintained under STORY1, #797). Overridable as a test seam.
GITIGNORE_CANONICAL="${GITIGNORE_CANONICAL:-${SCRIPT_DIR}/../.gitignore}"
CODEOWNERS_TEAM="${CODEOWNERS_TEAM:-@combsmith/org-leads}"
APPLY_REPO_SETTINGS="${APPLY_REPO_SETTINGS:-${SCRIPT_DIR}/apply-repo-settings.sh}"
APPLY_RULESETS="${APPLY_RULESETS:-${SCRIPT_DIR}/apply-rulesets.sh}"
CANARY_RINGS="${CANARY_RINGS:-${SCRIPT_DIR}/../standards/canary-rings.json}"
STANDARDS_REPO="${STANDARDS_REPO:-combsmith/.github}"
RING_PINS_PATH="${RING_PINS_PATH:-scripts/lib/ring-pins.sh}"
RING="${RING:-stable}"
RING_AGENT="${RING_AGENT:-dev-lead}"
CODEQL_SETUP="${CODEQL_SETUP:-advanced}"
# Registry files in STANDARDS_REPO that record an advanced-setup repo (#1701).
CODEQL_LIST_PATH="${CODEQL_LIST_PATH:-scripts/lib/codeql-advanced.sh}"
CODEQL_TABLE_PATH="${CODEQL_TABLE_PATH:-standards/ci-standards.md}"
# Set by _codeql_register_advanced when the repo is not yet on the upstream list
# (a list PR is, or in a dry run would be, open).
CODEQL_LIST_PR_PENDING=0

# Standard org label set every repo carries — the labels the shared automation
# keys on. Format: "name|hex-color|description". Applied idempotently (--force).
readonly -a BOOTSTRAP_LABELS=(
  "needs-human-review|d93f0b|Escalated by automation — a human owner must review"
  "ack-test-deletion|5319e7|Maintainer acknowledgement to allow deleting files under tests/"
  "dependencies|0366d6|Dependency updates (Dependabot)"
  "automerge|0e8a16|Eligible for auto-merge once required checks pass"
)

_is_dry() { [[ "$DRY_RUN" = "true" ]]; }

# ── Release-ring confirmation & registration (issue #968, epic #964) ──────────
# The default ring `stable` is record-only: a new repo is already covered by the
# `*` catch-all member token, so no central-file edit is needed — but the choice
# is still recorded. A non-stable ring is registered explicitly in both central
# files (canary-rings.json here + ring-pins.sh cross-repo) and the caller stub is
# repinned to @<agent>/<ring> so the audit / fleet drift check sees one ring.

_ring_operator()  { printf '%s' "${GITHUB_ACTOR:-${USER:-unknown}}"; }
_ring_timestamp() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# _ring_channels <agent> — the agent's known channels, one per line.
_ring_channels() {
  jq -r --arg a "$1" '.agents[$a].rings[].channel' "$CANARY_RINGS" 2>/dev/null
}

# _ring_is_valid <agent> <ring> — true when <ring> is a known channel for <agent>.
_ring_is_valid() {
  local agent="$1" ring="$2" c
  while IFS= read -r c; do
    [[ "$c" = "$ring" ]] && return 0
  done < <(_ring_channels "$agent")
  return 1
}

# _record_ring_decision <repo> <agent> <ring> — emit the auditable record
# (operator + value + timestamp), always — even when the answer is stable.
_record_ring_decision() {
  local repo="$1" agent="$2" ring="$3" op ts decision line
  op="$(_ring_operator)"
  ts="$(_ring_timestamp)"
  decision="recorded"
  [[ "$ring" != "stable" ]] && decision="registered"
  line="[ring-audit] repo=${repo} agent=${agent} ring=${ring} operator=${op} at=${ts} decision=${decision}"
  echo "  $line"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    printf '%s\n' "$line" >> "$GITHUB_STEP_SUMMARY" 2>/dev/null || true
  fi
}

# _canary_add_member_json <repo> <agent> <ring> — print canary-rings.json with
# <repo> added to <ring>'s members (idempotent — no-op if already present).
_canary_add_member_json() {
  local repo="$1" agent="$2" ring="$3"
  jq --arg a "$agent" --arg c "$ring" --arg r "$repo" '
    .agents[$a].rings |= map(
      if .channel == $c and ((.members | index($r)) | not)
      then .members += [$r] else . end
    )
  ' "$CANARY_RINGS"
}

# _assert_ring_consistency <repo> <agent> <ring> — read a proposed canary-rings
# JSON on stdin; succeed iff <repo> is an explicit member of <ring> and of NO
# other ring (the no-drift invariant the audit/fleet check enforces).
_assert_ring_consistency() {
  local repo="$1" agent="$2" ring="$3"
  jq -e --arg a "$agent" --arg c "$ring" --arg r "$repo" '
    ((.agents[$a].rings[] | select(.channel==$c) | (.members | index($r))) != null)
    and (([.agents[$a].rings[] | select(.channel!=$c) | .members[] | select(.==$r)] | length) == 0)
  ' >/dev/null 2>&1
}

# _register_ring_pins <repo> <agent> <ring> — keep the cross-repo central file
# scripts/lib/ring-pins.sh (in $STANDARDS_REPO) in sync with canary-rings.json by
# registering <repo> in the <agent>/<ring> mapping. ring-pins.sh is NOT present in
# this repo, so this is a cross-repo edit done via the aw-standards-sync.sh PR
# pattern. DRY_RUN prints the intent.
_register_ring_pins() {
  local repo="$1" agent="$2" ring="$3"
  echo "  [ring] would register ${repo} in ${STANDARDS_REPO}:${RING_PINS_PATH} for channel ${agent}/${ring} (cross-repo PR, keeps central files in sync)"
  if _is_dry; then
    return 0
  fi
  _cross_repo_ring_pins_pr "$repo" "$agent" "$ring"
}

# _repin_stub <repo> <agent> <ring> — a non-stable repo's caller stub must pin
# the channel tag @<agent>/<ring> (and agent_ref) matching its ring, or the audit
# / fleet stub-drift check flags it. DRY_RUN prints the intent.
_repin_stub() {
  local repo="$1" agent="$2" ring="$3"
  echo "  [ring] would repin ${repo} caller stub .github/workflows/${agent}.yml to @${agent}/${ring}"
  if _is_dry; then
    return 0
  fi
  _cross_repo_repin_stub_pr "$repo" "$agent" "$ring"
}

# _cross_repo_file_pr <repo> <path> <new_content> <branch> <commit_msg> <title> <body>
# Opens a PR on <repo> setting <path> to <new_content> via the contents API +
# gh pr create (mirrors scripts/aw-standards-sync.sh). Returns non-zero on failure.
_cross_repo_file_pr() {
  local repo="$1" path="$2" content="$3" branch="$4" msg="$5" title="$6" body="$7"
  _cross_repo_ensure_branch "$repo" "$branch" || return 1
  _cross_repo_write_file "$repo" "$path" "$content" "$branch" "$msg" || return 1
  _cross_repo_open_pr "$repo" "$branch" "$(_cross_repo_default_branch "$repo")" "$title" "$body" "$path"
}

_cross_repo_default_branch() {
  gh api "repos/$1" --jq '.default_branch' 2>/dev/null || echo main
}

# _cross_repo_ensure_branch <repo> <branch> — create <branch> off the default
# branch head (reuse it if it already exists).
_cross_repo_ensure_branch() {
  local repo="$1" branch="$2" default_branch base_sha
  default_branch="$(_cross_repo_default_branch "$repo")"
  base_sha="$(gh api "repos/${repo}/git/ref/heads/${default_branch}" --jq '.object.sha' 2>/dev/null || true)"
  [[ -n "$base_sha" ]] || { echo "  [warn] ${repo}: cannot read ${default_branch} head" >&2; return 1; }
  gh api "repos/${repo}/git/refs" --method POST \
    --field "ref=refs/heads/${branch}" --field "sha=${base_sha}" --silent 2>/dev/null \
    || gh api "repos/${repo}/git/ref/heads/${branch}" --silent 2>/dev/null \
    || { echo "  [warn] ${repo}: cannot create branch ${branch}" >&2; return 1; }
}

# _cross_repo_write_file <repo> <path> <new_content> <branch> <commit_msg>
# Writes <path> on an existing <branch> via the contents API.
_cross_repo_write_file() {
  local repo="$1" path="$2" content="$3" branch="$4" msg="$5" sha encfile bodyfile rc=0
  sha="$(gh api "repos/${repo}/contents/${path}?ref=${branch}" --jq '.sha' 2>/dev/null || true)"
  # Portable unwrapped base64: GNU wraps at 76 cols and BSD has no -w0, so strip
  # newlines explicitly — the Contents API rejects a wrapped payload. The request
  # body goes through a file (--input), not --field: a large file such as
  # standards/ci-standards.md encodes past the kernel's per-argument limit
  # (MAX_ARG_STRLEN, 128 KiB) and the exec would fail with E2BIG (#1701).
  encfile="$(mktemp)"; bodyfile="$(mktemp)"
  printf '%s' "$content" | base64 | tr -d '\n' > "$encfile"
  jq -n --rawfile content "$encfile" --arg message "$msg" --arg branch "$branch" --arg sha "$sha" \
    '{message: $message, content: $content, branch: $branch} + (if $sha == "" then {} else {sha: $sha} end)' \
    > "$bodyfile" || rc=$?
  [[ "$rc" -eq 0 ]] && { gh api "repos/${repo}/contents/${path}" --method PUT --input "$bodyfile" --silent >/dev/null 2>&1 || rc=$?; }
  rm -f "$encfile" "$bodyfile"
  [[ "$rc" -eq 0 ]] || { echo "  [warn] ${repo}: cannot write ${path}" >&2; return 1; }
}

# _cross_repo_open_pr <repo> <branch> <base> <title> <body> <path-for-errors>
_cross_repo_open_pr() {
  local repo="$1" branch="$2" default_branch="$3" title="$4" body="$5" path="$6"
  # gh/jq availability is checked once in main(); no need to re-check here.
  local existing_pr
  existing_pr="$(gh pr list --repo "$repo" --head "$branch" --state open --json number --jq '.[0].number' 2>/dev/null || true)"
  if [[ -n "$existing_pr" ]]; then
    echo "  PR #$existing_pr already open for branch $branch on $repo"
  else
    gh pr create --repo "$repo" --head "$branch" --base "$default_branch" \
      --title "$title" --body "$body" 2>/dev/null \
      || { echo "  [warn] ${repo}: cannot open PR for ${path}" >&2; return 1; }
  fi
}

# _cross_repo_ring_pins_pr <repo> <agent> <ring> — fetch ring-pins.sh from
# $STANDARDS_REPO, register <repo> in the <ring> bash array, and open a PR. The
# assumed format is a per-ring indexed array `<ring>=( "owner/repo" … )` on one
# line (mirrors canary-rings.json per-channel members). If <repo> is already
# present it is a no-op; if the anchor is absent it errors rather than corrupt.
_cross_repo_ring_pins_pr() {
  local repo="$1" agent="$2" ring="$3" content new branch
  content="$(gh api "repos/${STANDARDS_REPO}/contents/${RING_PINS_PATH}" --jq '.content' 2>/dev/null | { base64 -d 2>/dev/null || base64 -D 2>/dev/null; } || true)"
  [[ -n "$content" ]] || { echo "::error::cannot fetch ${STANDARDS_REPO}:${RING_PINS_PATH} for ring-pins registration" >&2; return 1; }
  # Ring-specific: only treat as in-sync if the repo is already in THIS ring's array
  # line (`<ring>=( … )`). A bare repo-wide match would false-positive when the repo is
  # registered in a *different* ring, leaving canary-rings.json and ring-pins.sh divergent.
  if printf '%s' "$content" | grep -F "${ring}=(" | grep -qF "\"$repo\""; then
    echo "  [ring] ${repo} already present in ${RING_PINS_PATH} for ${ring} — in sync"
    return 0
  fi
  new="$(printf '%s' "$content" | awk -v repo="$repo" -v ring="$ring" '
    { line=$0
      if (!done && line !~ /^[[:space:]]*#/ && index(line, ring "=(") > 0 && match(line, /\)[[:space:]]*$/)) {
        pre=substr(line, 1, RSTART-1); post=substr(line, RSTART)
        sub(/[[:space:]]*$/, "", pre)
        line = pre " \"" repo "\"" post; done=1
      }
      print line }
    END { if (!done) exit 3 }')" \
    || { echo "::error::could not locate a '${ring}=( … )' anchor in ${RING_PINS_PATH} — register manually" >&2; return 1; }
  branch="ring-pins/${agent}-${ring}-$(printf '%s' "$repo" | tr '/' '-')"
  _cross_repo_file_pr "$STANDARDS_REPO" "$RING_PINS_PATH" "$new" "$branch" \
    "chore: register ${repo} in ${agent}/${ring} ring-pins" \
    "chore: register ${repo} in ${agent}/${ring}" \
    "Registers \`${repo}\` in the \`${ring}\` ring, syncing ring-pins.sh with canary-rings.json (bootstrap, #968)."
}

# _cross_repo_repin_stub_pr <repo> <agent> <ring> — fetch the target repo's caller
# stub and repin its channel tag + agent_ref to @<agent>/<ring>, then open a PR.
_cross_repo_repin_stub_pr() {
  local repo="$1" agent="$2" ring="$3" path content new branch
  path=".github/workflows/${agent}.yml"
  content="$(gh api "repos/${repo}/contents/${path}" --jq '.content' 2>/dev/null | { base64 -d 2>/dev/null || base64 -D 2>/dev/null; } || true)"
  [[ -n "$content" ]] || { echo "  [warn] ${repo}: no ${path} stub to repin" >&2; return 0; }
  new="$(printf '%s' "$content" \
    | sed -E "s#@${agent}/[A-Za-z0-9_-]+#@${agent}/${ring}#g; s#(agent_ref:[[:space:]]*[\"']?)${agent}/[A-Za-z0-9_-]+#\\1${agent}/${ring}#g")"
  if [[ "$new" = "$content" ]]; then
    echo "  [ring] ${repo} stub already pins @${agent}/${ring}"
    return 0
  fi
  branch="ring-repin/${agent}-${ring}"
  _cross_repo_file_pr "$repo" "$path" "$new" "$branch" \
    "chore: repin ${agent} stub to @${agent}/${ring}" \
    "chore: repin ${agent} stub to @${agent}/${ring}" \
    "Repins the \`${agent}\` caller stub to the \`${ring}\` channel to match this repo's ring (bootstrap, #968)."
}

# step_ring <repo> — confirm + record the release ring; register a non-stable ring.
step_ring() {
  local repo="${1:-}" proposed
  echo "[bootstrap] (1/6) release ring confirmation (${RING_AGENT}/${RING})"
  if [[ ! -f "$CANARY_RINGS" ]]; then
    echo "::error::ring SoT not found at $CANARY_RINGS" >&2
    return 1
  fi
  if ! _ring_is_valid "$RING_AGENT" "$RING"; then
    echo "::error::unknown ring '${RING}' for agent '${RING_AGENT}' (valid: $(_ring_channels "$RING_AGENT" | paste -sd, -))" >&2
    return 1
  fi
  _record_ring_decision "$repo" "$RING_AGENT" "$RING"

  if [[ "$RING" = "stable" ]]; then
    echo "  ring=stable — record-only; no central-file change required (covered by the '*' catch-all)"
    return 0
  fi

  # Non-stable: register in canary-rings.json (this repo) and assert no drift on
  # the proposed post-state before writing.
  proposed="$(_canary_add_member_json "$repo" "$RING_AGENT" "$RING")" \
    || { echo "::error::failed to compute canary-rings update for ${repo}" >&2; return 1; }
  if ! _assert_ring_consistency "$repo" "$RING_AGENT" "$RING" <<< "$proposed"; then
    echo "::error::ring drift: ${repo} would not sit solely in '${RING}' — refusing to register" >&2
    return 1
  fi
  if _is_dry; then
    echo "  [dry-run] would add ${repo} to ${RING_AGENT} '${RING}' members in $(basename "$CANARY_RINGS")"
  else
    printf '%s\n' "$proposed" > "$CANARY_RINGS"
    echo "  registered ${repo} in ${RING_AGENT} '${RING}' (canary-rings.json)"
  fi

  _register_ring_pins "$repo" "$RING_AGENT" "$RING" || return 1
  _repin_stub "$repo" "$RING_AGENT" "$RING" || return 1
  echo "  ring consistency OK — ${repo} sits in '${RING}' across both central files and its stub pins @${RING_AGENT}/${RING}"
}

# pass_summary <repo>
pass_summary() {
  local repo="${1:-}"
  local mode="${2:-}"
  echo ""
  echo "[bootstrap] ====================================================="
  echo "[bootstrap] PASS — ${repo} bootstrapped to org compliance${mode:+ (${mode})}"
  _codeql_print_pending_notice
  echo "[bootstrap] ====================================================="
}

# fail_summary <repo> <stage>
fail_summary() {
  local repo="${1:-}"
  local stage="${2:-}"
  echo ""
  echo "[bootstrap] ====================================================="
  echo "[bootstrap] FAIL — ${repo}: '${stage}' step failed; remaining steps skipped"
  _codeql_print_pending_notice
  echo "[bootstrap] ====================================================="
}

# step_repo_settings <repo> — repo settings + security/GHAS + push protection.
step_repo_settings() {
  local repo="${1:-}" settings_dry=false
  _is_dry && settings_dry=true
  echo "[bootstrap] (2/6) repo settings + security/GHAS + push protection"
  # Canonical apply-repo-settings.sh (combsmith/.github) reads DRY_RUN; bridge
  # onto it. DEV_LEAD_DRY_RUN is kept for backward-compat with any older copy.
  # apply-repo-settings.sh takes a bare repo name and prefixes $ORG itself, so
  # split owner/repo here. Passing it whole sent every call in this step to
  # repos/<owner>/<owner>/<repo> and 404'd (#1308).
  DRY_RUN="$settings_dry" DEV_LEAD_DRY_RUN="$settings_dry" ORG="${repo%%/*}" \
    bash "$APPLY_REPO_SETTINGS" "${repo#*/}"
}

# _contents_sha <repo> <path> [ref] — print the blob sha of <path> (empty when the
# file is confirmed absent, i.e. HTTP 404). Any other failure returns non-zero so a
# transient API error is never mistaken for "no stub".
_contents_sha() {
  local repo="$1" path="$2" ref="${3:-}" out err rc=0 q=""
  [[ -n "$ref" ]] && q="?ref=${ref}"
  err="$(mktemp)"
  out="$(gh api "repos/${repo}/contents/${path}${q}" --jq '.sha' 2>"$err")" || rc=$?
  if [[ $rc -ne 0 ]]; then
    if grep -qE '404|Not Found' "$err"; then
      rm -f "$err"; return 0
    fi
    echo "  [warn] ${repo}: lookup of ${path}${q} failed: $(head -1 "$err")" >&2
    rm -f "$err"; return 1
  fi
  rm -f "$err"
  printf '%s' "$out"
}

# _repo_file <repo> <path> [ref] — print <path> from <repo> (its default branch,
# or <ref>). Reads the raw media type, so files over the Contents API's 1 MB
# `.content` limit work too. Non-zero (and no output) on any failure.
_repo_file() {
  local q=""
  [[ -n "${3:-}" ]] && q="?ref=$3"
  gh api -H "Accept: application/vnd.github.raw" "repos/$1/contents/$2${q}" 2>/dev/null
}

# _codeql_listed <repo-name> — whether the repo is on the advanced list, in this
# checkout or in STANDARDS_REPO's default branch. A stale checkout must not miss an
# upstream entry and then remove the stub of a repo still approved for advanced
# setup. Returns 0 listed, 1 not listed, 2 not listed in this checkout and the
# upstream list could not be read (callers decide: the opt-out fails closed).
_codeql_listed() {
  local name="$1" list=""
  codeql_advanced_exception "$name" && return 0
  list="$(_repo_file "$STANDARDS_REPO" "$CODEQL_LIST_PATH")" || list=""
  [[ -n "$list" ]] || return 2
  # Only entries inside the CODEQL_ADVANCED_EXCEPTIONS=( … ) block count (the
  # same scoping as _codeql_list_add). Literal comparison (awk -v, not a
  # regex): names may contain `.`.
  printf '%s\n' "$list" | awk -v repo="$name" '
    /^CODEQL_ADVANCED_EXCEPTIONS=\($/ { inblk = 1; next }
    !inblk { next }
    /^[[:space:]]*\)/ { inblk = 0; next }
    { sub(/[[:space:]]*#.*$/, ""); sub(/^[[:space:]]+/, ""); sub(/[[:space:]]+$/, "") }
    $0 == "\"" repo "\"" { found = 1 }
    END { exit !found }'
}

# _codeql_optout_preflight <repo> — refuse --codeql default for a repo on the
# advanced list, and fail closed when the upstream list cannot be read: a stale
# checkout must not open a PR removing the stub of a repo listed upstream.
_codeql_optout_preflight() {
  local repo="$1" rc=0
  _codeql_listed "${repo#*/}" || rc=$?
  case "$rc" in
    0) echo "::error::${repo} is on the advanced list (${CODEQL_LIST_PATH}); remove it from the list before opting out with --codeql default" >&2
       return 1 ;;
    2) echo "::error::cannot read ${STANDARDS_REPO}:${CODEQL_LIST_PATH} to confirm ${repo#*/} is not on the advanced list; refusing --codeql default (no stub-removal PR). Check token scope / retry" >&2
       return 1 ;;
  esac
  return 0
}

# CODEQL_PENDING_NOTICE — set when default setup was (or, in a dry run, would be)
# switched off before the list PR merged; printed again in the final summary.
CODEQL_PENDING_NOTICE=""

# _codeql_pending_notice <repo> — tell the operator what must happen before
# apply-repo-settings.sh / the settings self-heal next runs.
_codeql_pending_notice() {
  local repo="$1" name="${1#*/}"
  local state="is off" pre=""
  _is_dry && { state="would be off"; pre="[dry-run] "; }
  CODEQL_PENDING_NOTICE="${pre}ACTION REQUIRED: CodeQL default setup ${state} on ${repo}, but ${name} is not yet on the advanced list in ${STANDARDS_REPO}'s default branch. Merge the list PR (branch codeql-advanced/${name}) and promote the apply-repo-settings/v1-stable channel to include it (cut-release.sh) before apply-repo-settings.sh or the settings self-heal workflow next runs on ${repo}; otherwise default setup is switched back on and the CodeQL check fails."
  echo "::warning::${CODEQL_PENDING_NOTICE}" >&2
}

# _codeql_print_pending_notice — repeat the notice (if any) in the final summary.
_codeql_print_pending_notice() {
  [[ -n "$CODEQL_PENDING_NOTICE" ]] || return 0
  echo "[bootstrap] ${CODEQL_PENDING_NOTICE}"
}

# _codeql_list_add <repo-name> — read codeql-advanced.sh on stdin and print it with
# <repo-name> appended to CODEQL_ADVANCED_EXCEPTIONS (unchanged if already listed).
# Exits 3 when the multi-line `CODEQL_ADVANCED_EXCEPTIONS=(` … `)` block is absent,
# so a reshaped list fails loudly instead of being corrupted.
_codeql_list_add() {
  awk -v repo="$1" '
    /^CODEQL_ADVANCED_EXCEPTIONS=\($/ { inblk = 1; print; next }
    inblk && $1 == ("\"" repo "\"") { have = 1 }
    inblk && /^[[:space:]]*\)/ { if (!have) print "  \"" repo "\""; inblk = 0; done = 1 }
    { print }
    END { if (!done) exit 3 }'
}

# _codeql_table_add <repo-name> — read ci-standards.md on stdin and print it with a
# row for <repo-name> after the last row of the §2 exception table (unchanged if
# a row of that table already names the repo in its first cell, whatever its
# reason). Only the contiguous table holding the exception rows is checked, so a
# same-named row in an unrelated table (e.g. the build-and-test job-name row)
# does not suppress the insert. Exits 3 when the table is absent.
_codeql_table_add() {
  awk -v repo="$1" '
    { line[NR] = $0 }
    /^[[:space:]]*\| `[^`]+` \| (Merge queue|security-extended)/ { last = NR }
    END {
      if (!last) exit 3
      lo = last; while (lo > 1 && line[lo - 1] ~ /^[[:space:]]*\|/) lo--
      hi = last; while (hi < NR && line[hi + 1] ~ /^[[:space:]]*\|/) hi++
      for (i = lo; i <= hi; i++) {
        n = split(line[i], cell, "|")
        first = (n >= 2) ? cell[2] : ""
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", first)
        if (first == "`" repo "`" || first == repo) have = 1
      }
      for (i = 1; i <= NR; i++) {
        print line[i]
        if (i == last && !have)
          print "| `" repo "` | security-extended suite, needs the first-party `actions/unpinned-tag` exception; created from `repo-template` (#1701) | org stub |"
      }
    }'
}

# _codeql_register_advanced <repo> — open a PR on STANDARDS_REPO that lists the
# repo in CODEQL_ADVANCED_EXCEPTIONS and records it in the ci-standards.md §2
# exception table (the audit test requires both). Reads the upstream files, not
# this checkout, so a stale checkout neither reverts other entries nor re-adds
# a repo already listed upstream.
_codeql_register_advanced() {
  local repo="$1" name="${1#*/}" list table new_list new_table branch changed=0
  if _is_dry; then
    echo "  [dry-run] would open a PR on ${STANDARDS_REPO} adding ${name} to CODEQL_ADVANCED_EXCEPTIONS (${CODEQL_LIST_PATH}) and the exception table (${CODEQL_TABLE_PATH})"
    CODEQL_LIST_PR_PENDING=1
    return 0
  fi
  list="$(_repo_file "$STANDARDS_REPO" "$CODEQL_LIST_PATH")" || list=""
  table="$(_repo_file "$STANDARDS_REPO" "$CODEQL_TABLE_PATH")" || table=""
  [[ -n "$list" && -n "$table" ]] \
    || { echo "::error::cannot fetch ${STANDARDS_REPO}:${CODEQL_LIST_PATH} / ${CODEQL_TABLE_PATH} to register ${name}" >&2; return 1; }
  new_list="$(printf '%s\n' "$list" | _codeql_list_add "$name")" \
    || { echo "::error::no 'CODEQL_ADVANCED_EXCEPTIONS=(' block in ${CODEQL_LIST_PATH} — register ${name} by hand" >&2; return 1; }
  new_table="$(printf '%s\n' "$table" | _codeql_table_add "$name")" \
    || { echo "::error::no CodeQL exception table in ${CODEQL_TABLE_PATH} — register ${name} by hand" >&2; return 1; }
  # $(...) above dropped each file's final newline; it is restored on write.
  branch="codeql-advanced/${name}"
  local title="chore: list ${name} for CodeQL advanced setup"
  local body="Adds \`${name}\` to \`CODEQL_ADVANCED_EXCEPTIONS\` and the ci-standards.md §2 exception table. It was created from repo-template, which carries the org CodeQL stub. Bootstrap then switches the repo's CodeQL default setup off (its attached code-security configuration must allow advanced setup) and waits for it to report not-configured; if bootstrap reported an error there, finish that step by hand (standards/advanced-security.md § CodeQL advanced-setup repos). Merge before the next apply-repo-settings.sh run (bootstrap, #1701)."
  # Write both files to the branch first and open the PR only after both
  # landed, so a failed write never leaves a list-only PR that a rerun (which
  # then sees the repo listed) could not complete. A rerun whose branch already
  # holds the same content skips the write (no no-op commits).
  local on_branch=""
  if [[ "$new_list" != "$list" || "$new_table" != "$table" ]]; then
    _cross_repo_ensure_branch "$STANDARDS_REPO" "$branch" || return 1
    changed=1
  fi
  if [[ "$new_list" != "$list" ]]; then
    on_branch="$(_repo_file "$STANDARDS_REPO" "$CODEQL_LIST_PATH" "$branch")" || on_branch=""
    if [[ "$on_branch" == "$new_list" ]]; then
      echo "  [codeql] ${branch} already lists ${name} in ${CODEQL_LIST_PATH} — skipping the write"
    else
      _cross_repo_write_file "$STANDARDS_REPO" "$CODEQL_LIST_PATH" "${new_list}"$'\n' "$branch" "$title" || return 1
    fi
  fi
  if [[ "$new_table" != "$table" ]]; then
    on_branch="$(_repo_file "$STANDARDS_REPO" "$CODEQL_TABLE_PATH" "$branch")" || on_branch=""
    if [[ "$on_branch" == "$new_table" ]]; then
      echo "  [codeql] ${branch} already records ${name} in ${CODEQL_TABLE_PATH} — skipping the write"
    else
      _cross_repo_write_file "$STANDARDS_REPO" "$CODEQL_TABLE_PATH" "${new_table}"$'\n' "$branch" \
        "docs: record ${name} in the CodeQL exception table" || return 1
    fi
  fi
  if [[ "$changed" -eq 1 ]]; then
    _cross_repo_open_pr "$STANDARDS_REPO" "$branch" "$(_cross_repo_default_branch "$STANDARDS_REPO")" \
      "$title" "$body" "$CODEQL_LIST_PATH" || return 1
    echo "  [codeql] opened PR on ${STANDARDS_REPO} listing ${name} for advanced setup"
    CODEQL_LIST_PR_PENDING=1
  else
    echo "  [codeql] ${name} is already listed in ${STANDARDS_REPO} — no list PR needed"
  fi
}

# _codeql_disable_default_setup <repo> — switch CodeQL default setup off on
# <repo> so its codeql.yml upload is accepted. There is no separate advanced
# code-security configuration: the org default configuration allows advanced
# setup (code_scanning_options.allow_advanced), and on such a configuration a
# per-repo PATCH of default setup to not-configured sticks. Refuses (without
# touching default setup) when the attached configuration does not allow
# advanced setup — the PATCH would not stick, or the configuration would put
# default setup back. Needs repo admin.
_codeql_disable_default_setup() {
  local repo="$1" cfg="" allow=""
  if _is_dry; then
    echo "  [dry-run] would check that the code-security configuration attached to ${repo} allows advanced setup, then switch CodeQL default setup to not-configured and confirm it"
    return 0
  fi
  if ! cfg="$(gh api "repos/${repo}/code-security-configuration" 2>/dev/null)"; then
    echo "::error::cannot read the code-security configuration attached to ${repo} (API call failed); not touching default setup. Check token scope / retry — this does not mean the configuration disallows advanced setup" >&2
    return 1
  fi
  allow="$(printf '%s' "$cfg" | jq -r '.configuration.code_scanning_options.allow_advanced // false' 2>/dev/null || true)"
  if [[ "$allow" != "true" ]]; then
    local cfg_name
    cfg_name="$(printf '%s' "$cfg" | jq -r '.configuration.name // "none"' 2>/dev/null || echo none)"
    echo "::error::the code-security configuration attached to ${repo} (\"${cfg_name:-none}\") does not allow advanced setup (code_scanning_options.allow_advanced is not true); not touching default setup. An org owner must attach a configuration that allows advanced setup (the org default does) and re-run — standards/advanced-security.md § CodeQL advanced-setup repos" >&2
    return 1
  fi
  gh api --method PATCH "repos/${repo}/code-scanning/default-setup" -f state=not-configured --silent 2>/dev/null \
    || { echo "::error::cannot switch CodeQL default setup off on ${repo}" >&2; return 1; }
  # The PATCH is asynchronous: wait, bounded, until default setup reports
  # not-configured, and fail visibly otherwise.
  local tries="${CODEQL_DEFAULT_SETUP_POLL_TRIES:-30}" delay="${CODEQL_DEFAULT_SETUP_POLL_SLEEP:-5}" i state=""
  for ((i = 1; i <= tries; i++)); do
    state="$(gh api "repos/${repo}/code-scanning/default-setup" --jq '.state' 2>/dev/null || true)"
    [[ "$state" == "not-configured" ]] && break
    sleep "$delay"
  done
  if [[ "$state" != "not-configured" ]]; then
    echo "::error::switched CodeQL default setup off on ${repo} but after $((tries * delay))s it still reports '${state:-unknown}' (want not-configured)" >&2
    return 1
  fi
  echo "  [codeql] CodeQL default setup is off on ${repo} (advanced setup)"
}

# _codeql_enable_default_setup <repo> — opt-out: turn default setup on (default
# suite) before the inherited stub is removed. apply-repo-settings.sh no longer
# enables it on a repo that ships the stub, so without this the opted-down repo
# would have no CodeQL and the required CodeQL check would never report. A
# failure returns non-zero (naming the manual command) so the caller stops
# before the stub is removed.
_codeql_enable_default_setup() {
  local repo="$1"
  if _is_dry; then
    echo "  [dry-run] would enable CodeQL default setup (query_suite=default) on ${repo} before removing the inherited stub"
    return 0
  fi
  if gh api --method PATCH "repos/${repo}/code-scanning/default-setup" \
    -f state=configured -f query_suite=default --silent 2>/dev/null; then
    echo "  [codeql] CodeQL default setup enabled on ${repo} (opted out of advanced setup)"
  else
    echo "::error::cannot enable CodeQL default setup on ${repo}; not removing the inherited stub (that would leave no CodeQL analysis). Enable it manually: gh api -X PATCH repos/${repo}/code-scanning/default-setup -f state=configured -f query_suite=default" >&2
    return 1
  fi
}

# _codeql_remove_stub <repo> — open a PR deleting the inherited stub (opt-out).
_codeql_remove_stub() {
  local repo="$1" path=".github/workflows/codeql.yml" default_branch base_sha branch branch_sha existing_pr
  default_branch="$(gh api "repos/${repo}" --jq '.default_branch' 2>/dev/null || echo main)"
  base_sha="$(gh api "repos/${repo}/git/ref/heads/${default_branch}" --jq '.object.sha' 2>/dev/null || true)"
  [[ -n "$base_sha" ]] || { echo "  [warn] ${repo}: cannot read ${default_branch} head" >&2; return 1; }
  branch="codeql-stub-removal/$(date -u +%Y-%m-%d)"
  gh api "repos/${repo}/git/refs" --method POST \
    --field "ref=refs/heads/${branch}" --field "sha=${base_sha}" --silent 2>/dev/null \
    || gh api "repos/${repo}/git/ref/heads/${branch}" --silent 2>/dev/null \
    || { echo "  [warn] ${repo}: cannot create branch ${branch}" >&2; return 1; }
  # A rerun reuses today's branch, which may already lack the stub (deleted by an
  # earlier run whose PR step failed). Delete only while the branch still has it.
  branch_sha="$(_contents_sha "$repo" "$path" "$branch")" || return 1
  if [[ -n "$branch_sha" ]]; then
    gh api "repos/${repo}/contents/${path}" --method DELETE \
      --field "message=chore: remove inherited CodeQL stub (default setup)" \
      --field "sha=${branch_sha}" --field "branch=${branch}" --silent 2>/dev/null \
      || { echo "  [warn] ${repo}: cannot delete ${path}" >&2; return 1; }
  else
    echo "  [codeql] ${branch} already lacks ${path} — skipping the delete"
  fi
  existing_pr="$(gh pr list --repo "$repo" --head "$branch" --state open --json number --jq '.[0].number' 2>/dev/null || true)"
  if [[ -n "$existing_pr" ]]; then
    echo "  [codeql] PR #$existing_pr already open for branch $branch on $repo"
    return 0
  fi
  gh pr create --repo "$repo" --head "$branch" --base "$default_branch" \
    --title "chore: remove inherited CodeQL stub (default setup)" \
    --body "This repo opted out of CodeQL advanced setup and runs GitHub-managed default setup. GitHub rejects an advanced-setup upload while default setup is on, so the \`codeql.yml\` stub inherited from repo-template would fail every run. Removes it (bootstrap, #1696, #1701)." \
    >/dev/null 2>&1 \
    || { echo "  [warn] ${repo}: cannot open the stub-removal PR" >&2; return 1; }
  echo "  [codeql] opened PR removing the inherited stub from ${repo}"
}

# step_codeql_stub <repo> — a repo created from repo-template inherits the org
# CodeQL stub (standards/workflows/codeql.yml), but step_repo_settings just put it
# on default setup, and GitHub rejects an advanced upload while default setup is
# on, so its CodeQL check would fail. Make the stub, the list and default setup
# agree before the first PR (#1701):
#   - repo already listed       → keep the stub, switch default setup off;
#   - no stub                   → default setup, nothing to do;
#   - CODEQL_SETUP=advanced     → PR listing the repo in STANDARDS_REPO, then
#                                 switch default setup off;
#   - CODEQL_SETUP=default      → opt out: enable default setup, then PR
#                                 removing the stub.
step_codeql_stub() {
  local repo="${1:-}" path=".github/workflows/codeql.yml" sha listed=0
  echo "  [codeql] setup=${CODEQL_SETUP}: checking ${repo} for an inherited ${path}"
  case "$CODEQL_SETUP" in
    advanced|default) ;;
    *) echo "::error::CODEQL_SETUP must be 'advanced' or 'default', got '${CODEQL_SETUP}'" >&2; return 1 ;;
  esac
  if [[ "$CODEQL_SETUP" = "default" ]]; then
    _codeql_optout_preflight "$repo" || return 1
  else
    _codeql_listed "${repo#*/}" || listed=$?
    if [[ "$listed" -eq 2 ]]; then
      echo "::warning::cannot read ${STANDARDS_REPO}:${CODEQL_LIST_PATH}; ${repo#*/} is not on the advanced list in this checkout, which may be stale. Treating it as unlisted — registering it needs that file, so check token scope / retry if the next step fails" >&2
    fi
  fi
  if [[ "$listed" -eq 0 && "$CODEQL_SETUP" = "advanced" ]]; then
    # With default setup off and no stub there would be no CodeQL analysis at
    # all. Verify the workflow first and leave default setup alone.
    sha="$(_contents_sha "$repo" "$path")" || return 1
    if [[ -z "$sha" ]]; then
      echo "::error::${repo} is on the advanced list but has no ${path}; not switching default setup off (that would leave no CodeQL analysis) — add the stub first" >&2
      return 1
    fi
    echo "  [codeql] ${repo} is on the advanced list — keeping its stub"
    _codeql_disable_default_setup "$repo"
    return
  fi
  sha="$(_contents_sha "$repo" "$path")" || return 1
  if [[ -z "$sha" ]]; then
    echo "  [codeql] no ${path} on ${repo} — it stays on default setup"
    return 0
  fi
  if [[ "$CODEQL_SETUP" = "advanced" ]]; then
    CODEQL_LIST_PR_PENDING=0
    _codeql_register_advanced "$repo" || return 1
    _codeql_disable_default_setup "$repo" || return 1
    # Default setup is now off, but apply-repo-settings.sh only learns of the
    # repo once the list PR merges and the settings channel includes it.
    [[ "$CODEQL_LIST_PR_PENDING" -eq 1 ]] && _codeql_pending_notice "$repo"
    return 0
  fi
  _codeql_enable_default_setup "$repo" || return 1
  if _is_dry; then
    echo "  [dry-run] would open a PR removing the inherited ${path} from ${repo} (opted out: default setup)"
    return 0
  fi
  _codeql_remove_stub "$repo"
}

# step_rulesets <repo> — apply the sanctioned fleet rulesets (pr-quality +
# code-quality), which apply-rulesets.sh sources from combsmith/.github. With
# no explicit RULESETS_DIR the applier is in fleet mode, so exactly those two are
# applied; release-channel-tags is applied by name only (org tag standard) and not
# part of the bootstrap fleet set.
step_rulesets() {
  local repo="${1:-}" rulesets_dry=false
  _is_dry && rulesets_dry=true
  echo "[bootstrap] (3/6) sanctioned fleet rulesets (pr-quality + code-quality)"
  DRY_RUN="$rulesets_dry" RULESETS_DIR="" bash "$APPLY_RULESETS" --repo "$repo"
}

# step_labels <repo> — apply the standard label set (best-effort, idempotent).
step_labels() {
  local repo="${1:-}" spec name color desc
  echo "[bootstrap] (4/6) standard label set"
  for spec in "${BOOTSTRAP_LABELS[@]}"; do
    IFS='|' read -r name color desc <<<"$spec"
    if _is_dry; then
      echo "  [dry-run] would ensure label '${name}' on ${repo}"
      continue
    fi
    if gh label create "$name" --color "$color" --description "$desc" --force --repo "$repo" >/dev/null 2>&1; then
      echo "  ensured label '${name}'"
    else
      echo "  [warn] could not ensure label '${name}' on ${repo}" >&2
    fi
  done
}

# step_codeowners <repo> — verify CODEOWNERS lists $CODEOWNERS_TEAM first. Best-effort.
step_codeowners() {
  local repo="${1:-}" encoded decoded first_owner
  echo "[bootstrap] (5/6) verify CODEOWNERS team (${CODEOWNERS_TEAM} first owner)"
  if _is_dry; then
    echo "  [dry-run] would verify ${CODEOWNERS_TEAM} is the first CODEOWNERS owner on ${repo}"
    return 0
  fi
  encoded=""
  local path
  for path in .github/CODEOWNERS CODEOWNERS docs/CODEOWNERS; do
    encoded="$(gh api "repos/${repo}/contents/${path}" --jq '.content' 2>/dev/null || true)"
    [[ -n "$encoded" && "$encoded" != "null" ]] && break
    encoded=""
  done
  if [[ -z "$encoded" ]]; then
    echo "  [warn] CODEOWNERS not found on ${repo} — cannot verify team ownership" >&2
    return 0
  fi
  decoded="$(printf '%s' "$encoded" | { base64 -d 2>/dev/null || base64 -D 2>/dev/null; } || true)"
  # First owner on the first non-comment, non-blank rule line.
  first_owner="$(printf '%s\n' "$decoded" \
    | sed 's/#.*//' \
    | awk 'NF >= 2 {print $2; exit}')"
  if [[ "$first_owner" = "$CODEOWNERS_TEAM" ]]; then
    echo "  verified: ${CODEOWNERS_TEAM} is the first CODEOWNERS owner"
  else
    echo "  [warn] CODEOWNERS first owner is '${first_owner:-<none>}', expected ${CODEOWNERS_TEAM}" >&2
  fi
}

# _gitignore_l2_lines <content> — print the non-blank per-repo L2 lines of a
# .gitignore: everything below the END marker when the markers are present, the
# whole file when they are not (upsert turns a marker-less file into L2).
_gitignore_l2_lines() {
  local content="$1"
  if printf '%s\n' "$content" | grep -qxF -- "$GIB_END_MARKER"; then
    printf '%s\n' "$content" | tr -d '\r' | awk -v e="$GIB_END_MARKER" 'seen && !/^[ \t]*$/ { print } $0 == e { seen = 1 }'
  else
    printf '%s\n' "$content" | tr -d '\r' | awk '!/^[ \t]*$/ { print }'
  fi
}

# _gitignore_l2_lost <existing> <upserted> <block> — print every non-blank L2 line
# of <existing> that is absent from <upserted>'s L2 and is not itself a line of the
# L1 <block>. The lib may legitimately fold away L2 lines that duplicate the block
# (a stale unmarkered baseline, a bare re-hider); anything else that disappears is
# per-repo content the bootstrap has no business deleting. Empty output = no loss.
#
# Why this exists (combsmith/worldchest#1): under BSD awk the lib's L2 pass used to
# fail silently and return an empty L2, so the bootstrap opened a PR that deleted
# the template's whole L2 section while its body said L2 was preserved. The lib is
# fixed; this is the belt-and-braces check that a future regression of the same
# shape aborts the step instead of shipping a destructive PR.
#
# One awk pass over the three line sets (#1403) — not a grep pipeline per line,
# which was quadratic and could misreport under pipefail. Inputs reach awk as
# files, never `awk -v` (BSD awk rejects newlines in -v; worldchest#1). An awk
# failure returns non-zero (fail closed) instead of an empty "no loss".
_gitignore_l2_lost() {
  local existing="$1" upserted="$2" block="$3"
  local before
  before="$(_gitignore_l2_lines "$existing")"
  [[ -n "$before" ]] || return 0
  awk '
    FILENAME == ARGV[1] { after[$0] = 1; next }
    FILENAME == ARGV[2] { blk[$0] = 1; next }
    $0 == "" || ($0 in after) { next }
    { key = $0; sub(/[[:space:]]+$/, "", key)   # rstrip, as the lib does
      if (!(key in blk)) print }
  ' <(_gitignore_l2_lines "$upserted") <(printf '%s\n' "$block") <(printf '%s\n' "$before") || {
    echo "::error::gitignore L2-preservation check failed (awk error) — cannot verify per-repo L2 is preserved" >&2
    return 1
  }
}

# step_gitignore <repo> — seed/refresh the org secrets baseline (L1) in the repo's
# .gitignore so a new repo auto-onboards to the .gitignore standard (#798). Uses the
# shared upsert_gitignore_baseline(): inserts the marker-wrapped block on a fresh
# repo, refreshes it in place on an existing one, and never touches L2 below END.
# The write is PR-based (never a direct default-branch push), like the ring steps.
step_gitignore() {
  local repo="${1:-}" block
  echo "[bootstrap] (6/6) .gitignore secrets baseline"
  if [[ ! -f "$GITIGNORE_CANONICAL" ]]; then
    echo "::error::canonical .gitignore baseline not found at $GITIGNORE_CANONICAL" >&2
    return 1
  fi
  block="$(gib_extract_baseline_block "$GITIGNORE_CANONICAL")" || {
    echo "::error::could not extract the marker-wrapped baseline block from $GITIGNORE_CANONICAL" >&2
    return 1
  }

  if _is_dry; then
    echo "  [dry-run] would upsert the marker-wrapped secrets baseline into ${repo}:.gitignore"
    echo "  (insert if absent, refresh in place if present; L2 below END preserved)"
    printf '%s\n' "$block" | sed 's/^/    /'
    return 0
  fi

  local blockfile existfile existing upserted current branch
  local -a tmpfiles=()
  trap '[ "${#tmpfiles[@]}" -eq 0 ] || rm -f "${tmpfiles[@]}"' EXIT

  blockfile="$(mktemp)"
  tmpfiles+=("$blockfile")
  printf '%s\n' "$block" > "$blockfile"

  existfile="$(mktemp)"
  tmpfiles+=("$existfile")

  existing="$(gh api "repos/${repo}/contents/.gitignore" --jq '.content? // empty' 2>/dev/null \
    | { base64 -d 2>/dev/null || base64 -D 2>/dev/null; } || true)"
  printf '%s' "$existing" > "$existfile"

  upserted="$(upsert_gitignore_baseline "$blockfile" "$existfile")" || {
    echo "::error::gitignore upsert failed for ${repo}" >&2
    rm -f "${tmpfiles[@]}"
    trap - EXIT
    return 1
  }
  rm -f "${tmpfiles[@]}"
  trap - EXIT

  current="$(printf '%s' "$existing")"
  if [[ "$current" = "$upserted" ]]; then
    echo "  ${repo}:.gitignore already carries the current baseline — nothing to do"
    return 0
  fi

  # Defensive guard: never open a PR that drops per-repo L2 content. See
  # _gitignore_l2_lost for why (worldchest#1). An unchanged file cannot lose L2,
  # so the no-change shortcut above runs first (#1403).
  local lost
  lost="$(_gitignore_l2_lost "$existing" "$upserted" "$block")" || return 1
  if [[ -n "$lost" ]]; then
    echo "::error::gitignore upsert for ${repo} would drop $(printf '%s\n' "$lost" | grep -c '') per-repo L2 line(s) that are not part of the baseline block — refusing to open a PR (first: $(printf '%s\n' "$lost" | head -1))" >&2
    printf '%s\n' "$lost" | sed 's/^/    would drop: /' >&2
    return 1
  fi

  branch="gitignore-baseline/$(date -u +%Y-%m-%d)"
  _cross_repo_file_pr "$repo" ".gitignore" "$upserted" "$branch" \
    "chore: seed org secrets baseline in .gitignore" \
    "chore: seed org secrets baseline in .gitignore" \
    "Seeds the marker-wrapped org secrets baseline (L1) into \`.gitignore\`, preserving any existing L2 entries below the END marker. Auto-onboards this repo to the .gitignore standard (bootstrap, #798)." \
    || { echo "  [warn] ${repo}: could not open .gitignore baseline PR" >&2; return 1; }
  echo "  opened .gitignore baseline PR on ${repo}"
}

main() {
  local repo=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --ring)    [[ $# -ge 2 ]] || { echo "::error::--ring requires a value" >&2; return 2; }; RING="$2"; shift 2 ;;
      --ring=*)  RING="${1#--ring=}"; shift ;;
      --agent)   [[ $# -ge 2 ]] || { echo "::error::--agent requires a value" >&2; return 2; }; RING_AGENT="$2"; shift 2 ;;
      --agent=*) RING_AGENT="${1#--agent=}"; shift ;;
      --codeql)  [[ $# -ge 2 ]] || { echo "::error::--codeql requires a value" >&2; return 2; }; CODEQL_SETUP="$2"; shift 2 ;;
      --codeql=*) CODEQL_SETUP="${1#--codeql=}"; shift ;;
      --)        shift; break ;;
      -*)        echo "::error::unknown flag: $1" >&2; return 2 ;;
      *)         if [[ -z "$repo" ]]; then repo="$1"; else echo "::error::unexpected argument: $1" >&2; return 2; fi; shift ;;
    esac
  done
  if [[ -z "$repo" ]] && [[ $# -gt 0 ]]; then repo="$1"; fi
  if [[ -z "$repo" ]] || [[ "$repo" != ?*/?* || "$repo" == */*/* ]]; then
    echo "::error::usage: $0 [--ring <ring>] [--agent <agent>] [--codeql advanced|default] owner/new-repo   (DRY_RUN=true for a no-write preview)" >&2
    return 2
  fi
  if [[ "$CODEQL_SETUP" != "advanced" && "$CODEQL_SETUP" != "default" ]]; then
    echo "::error::--codeql must be 'advanced' or 'default', got '${CODEQL_SETUP}'" >&2
    return 2
  fi

  local cmd
  for cmd in gh jq; do
    if ! command -v "$cmd" > /dev/null 2>&1; then
      echo "::error::${cmd} is required but not installed." >&2
      return 1
    fi
  done

  if [[ ! -f "$APPLY_REPO_SETTINGS" ]]; then
    echo "::error::apply-repo-settings.sh not found at $APPLY_REPO_SETTINGS" >&2
    return 1
  fi

  if [[ ! -f "$APPLY_RULESETS" ]]; then
    echo "::error::apply-rulesets.sh not found at $APPLY_RULESETS" >&2
    return 1
  fi

  echo "[bootstrap] repo=${repo} dry_run=${DRY_RUN} ring=${RING_AGENT}/${RING} codeql=${CODEQL_SETUP}"

  # Refuse an impossible --codeql default before any step writes anything (the
  # ring step may open a cross-repo PR; repo settings turn default setup on),
  # using the same upstream-aware list check as step_codeql_stub. Fails closed
  # when the upstream list cannot be read.
  if [[ "$CODEQL_SETUP" = "default" ]] && ! _codeql_optout_preflight "$repo"; then
    fail_summary "$repo" "codeql-preflight"; return 1
  fi
  if ! step_ring "$repo"; then fail_summary "$repo" "ring"; return 1; fi
  if ! step_repo_settings "$repo"; then fail_summary "$repo" "repo-settings"; return 1; fi
  if ! step_rulesets "$repo"; then fail_summary "$repo" "rulesets"; return 1; fi
  if ! step_codeql_stub "$repo"; then fail_summary "$repo" "codeql-stub"; return 1; fi
  if ! step_labels "$repo"; then fail_summary "$repo" "labels"; return 1; fi
  if ! step_codeowners "$repo"; then fail_summary "$repo" "codeowners"; return 1; fi
  if ! step_gitignore "$repo"; then fail_summary "$repo" "gitignore"; return 1; fi

  pass_summary "$repo" "$([[ "$DRY_RUN" = "true" ]] && echo "dry-run")"
}

# Source-guard: tests source this to exercise individual step_* helpers.
if [[ "${BASH_SOURCE[0]:-$0}" = "$0" ]]; then
  main "$@"
fi
