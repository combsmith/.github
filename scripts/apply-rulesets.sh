#!/usr/bin/env bash
set -euo pipefail
# apply-rulesets.sh — codified, idempotent application of the org compliance rulesets.
#
# CANONICAL org tooling (combsmith/.github#580 / #575). Reads the codified source
# of truth in standards/rulesets/*.json (code-quality.json, pr-quality.json) and
# creates/updates the named ruleset on the target repo(s). Re-running converges to the
# file's desired state (a no-op when already in sync). One exception: code-quality's
# code_scanning thresholds are a floor, so an update keeps a stricter live threshold
# instead of lowering it (scripts/lib/code-scanning.sh).
#
# This REPLACES the retired detection-based builder, which dynamically probed each
# repo's workflow files and *generated* the ruleset in-code. That approach DIVERGED
# from the codified set — e.g. it injected `Dev-Lead Agent / dev-lead` as a required
# context, which standards/github-settings.md#code-quality deliberately excludes
# (per-PR review, not a merge gate). The codified JSON is now the single source of
# truth; there is no in-code generation.
#
# Detection items → codified mapping (nothing org-wide is lost by the retirement):
#   SonarCloud, CodeQL, agent-shield/AgentShield, dependency-audit/Audit gate
#     → carried statically in standards/rulesets/code-quality.json.
#   Dev-Lead Agent → intentionally NOT required (the divergence this retires).
#   CI Pipeline (build-and-test) → repo-specific job name → required per-repo via
#     branch protection, not a fixed org context (see github-settings.md §code-quality).
#   Secret scan (gitleaks) + coverage → produced by the template ci.yml; added to the
#     ruleset fleet-wide only after the coverage backfill (#581), not here. The
#     backfill + gate: scripts/backfill-ci-quality-jobs.sh (--all, then --verify --all).
#
# Rulesets live ON each repo: editing a JSON here changes the desired state, not any
# live ruleset, until this applier runs.
#
# Org mode (--org, #1667): applies each JSON once at /orgs/$ORG/rulesets instead of
# copying it onto every repo. Which repos an org ruleset covers is part of the JSON:
# conditions.repository_name (or repository_property / repository_id), following the
# name patterns in docs/initiatives/org-rulesets-adr.md §6 — fleet-wide for
# pr-quality and code-quality, meta-repos only for release-channel-tags and
# duplicate-decl-gate. A JSON without targeting is refused.
# Repo-level rulesets only take ref_name, so the repo modes strip those org-only
# conditions (repo_payload) and send exactly what they sent before.
#
# Cutover (#1668): once a ruleset is an org ruleset, the repo modes leave it to the
# org. When GET repos/<repo>/rulesets?includes_parents=true lists an org-sourced
# ruleset of the same name (a branch one only when it enforces on the default
# branch), a missing repo copy is NOT recreated (a copy that is
# still there keeps being converged until it is deleted). A disabled org ruleset
# does not count, which is what makes the rollback work. So the weekly self-heal
# in apply-repo-settings-reusable.yml does not undo the deletion of the per-repo
# copies. An org ruleset is one payload for every repo, so it cannot carry a repo's
# declared checks (.github/required-checks.json, #1410). While code-quality is org-owned,
# those checks live in a repo-level add-on ruleset, ADDON_RULESET
# (`repo-required-checks`). It is created or updated from the declaration, and
# deleted once the repo declares nothing beyond the codified contexts.
#
# CodeQL reusable variant (#1706): a repo on the org CodeQL reusable workflow
# reports its CodeQL gate as `CodeQL / CodeQL`, not `CodeQL`. The repos listed in
# CODEQL_REUSABLE_RULESET_REPOS (scripts/lib/codeql-advanced.sh) get
# code-quality-codeql-reusable.json (CQ_VARIANT) in place of code-quality, and
# every other repo gets code-quality. No repo gets both:
#   - repo modes: either name selects the right one of the pair for each repo
#     (select_repo_files). Once that one is written, or an org ruleset of its
#     name applies, a leftover repo-level copy of the other is deleted.
#   - --org: the listed repos are added to code-quality's repository_name.exclude
#     and become the variant's repository_name.include (org_cq_targeting). With an
#     empty list, the variant is skipped and code-quality is sent as the file.
# The variant handles declared checks and the add-on exactly like code-quality.
#
# Default set: with NO ruleset name, only the FLEET_RULESETS allowlist (code-quality,
# pr-quality) is applied — NOT every *.json in the dir. standards/rulesets/ also holds
# release-channel-tags.json (a tag ruleset protecting the reusable-hosting meta-repos'
# channel/version tags); it is targeted, not fleet-wide, so it is applied ONLY when
# named explicitly:  ./scripts/apply-rulesets.sh --repo combsmith/.github release-channel-tags
#
# Usage:
#   GH_TOKEN=<admin> ./scripts/apply-rulesets.sh --repo owner/repo [--dry-run] [<name>...]
#   GH_TOKEN=<admin> ./scripts/apply-rulesets.sh <repo-name>       [--dry-run]   # bare name → $ORG/<name>
#   GH_TOKEN=<admin> ./scripts/apply-rulesets.sh --all             [--dry-run]   # every non-archived org repo,
#                                                                                 # minus GHSA forks and FLEET_EXCLUDE
#   GH_TOKEN=<owner> ./scripts/apply-rulesets.sh --org             [--dry-run] [<name>...]
#                                                                  # once at /orgs/$ORG/rulesets; no name →
#                                                                  # every JSON in RULESETS_DIR except
#                                                                  # REPO_LEVEL_ONLY (merge-queue), which
#                                                                  # --org refuses: use --repo <r> merge-queue
#
# Env:
#   GH_TOKEN       token with administration:write on the target repo(s) (required for writes);
#                  --org needs an org owner token (admin:org)
#   ORG            org for --all, --org and bare repo names (default: combsmith)
#   RULESETS_DIR   directory of ruleset JSONs (default: <repo-root>/standards/rulesets)
#   DRY_RUN        "true" → print intent, make no write calls

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
ORG="${ORG:-combsmith}"
RULESETS_DIR="${RULESETS_DIR:-$(cd "${SCRIPT_DIR}/.." && pwd)/standards/rulesets}"
DRY_RUN="${DRY_RUN:-false}"

# The fleet-wide compliance rulesets applied by DEFAULT (when no ruleset name is
# given), on --repo and --all alike. This is an ALLOWLIST, not "every *.json in the
# dir": standards/rulesets/ also holds release-channel-tags.json, which is a targeted
# tag ruleset for the reusable-hosting meta-repos only and must NOT be swept fleet-
# wide — it is applied only when named explicitly (e.g. `--repo <meta> release-channel-tags`).
readonly FLEET_RULESETS=(code-quality pr-quality)
# REPO_LEVEL_ONLY — rulesets applied one repo at a time, never at the org. On Team
# the org rulesets API rejects a merge_queue rule (422 "Invalid property /rules/0",
# merge-queue ADR §6.2 T1, 2026-12-27), so a bare `--org` skips merge-queue,
# `--org merge-queue` refuses it, and it is delivered as
# `--repo <owner/repo> merge-queue`. Its file's
# repository_name.include is the ring list: the repo modes strip repository_name,
# so --all refuses it and --repo writes it only to a repo the include names
# (explicit_only_repo_allowed). Each apply, and each widening of the include, is a
# separate, approved step (merge-queue ADR §5, §6.1).
readonly REPO_LEVEL_ONLY=(merge-queue)

# FLEET_EXCLUDE — repos --all leaves alone, because a code-quality required check
# would never report there and would block every merge (reasons per repo in the
# library). An explicit --repo still applies to them. Shared with
# compliance-audit.sh, whose ruleset checks skip the same repos (#1703).
# shellcheck source=lib/fleet-exclude.sh
. "${SCRIPT_DIR}/lib/fleet-exclude.sh"

# The repo-level ruleset that holds a repo's declared required checks while
# code-quality is an org ruleset (#1668). Sanctioned by the compliance audit
# (SANCTIONED_RULESETS) and standards/github-settings.md#repository-rulesets.
readonly ADDON_RULESET="repo-required-checks"

# The code-scanning threshold floor (cs_floor_payload): code-quality.json's
# code_scanning rule is a minimum, so an update keeps any stricter live threshold.
# shellcheck source=lib/code-scanning.sh
. "${SCRIPT_DIR}/lib/code-scanning.sh"

# Repo-declared additional required checks (rc_declared_checks / rc_merge_payload):
# code-quality's codified contexts are a floor; a repo may require more by
# declaring them in .github/required-checks.json (#1410). The full-replace PUT
# merges exactly those declared entries, so they survive the weekly self-heal.
# shellcheck source=lib/required-checks.sh
. "${SCRIPT_DIR}/lib/required-checks.sh"

# The repos on the org CodeQL reusable workflow (CODEQL_REUSABLE_RULESET_REPOS,
# codeql_reusable_ruleset) and the name of the ruleset they get (#1706).
# shellcheck source=lib/codeql-advanced.sh
. "${SCRIPT_DIR}/lib/codeql-advanced.sh"

# code-quality for the repos in CODEQL_REUSABLE_RULESET_REPOS: the same ruleset,
# except that it requires `CodeQL / CodeQL` instead of `CodeQL`.
readonly CQ_VARIANT="$CODEQL_REUSABLE_RULESET_NAME"

# is_code_quality <name> — succeed for code-quality and its variant, the two
# rulesets that carry a repo's declared checks.
is_code_quality() {
  [[ "$1" = "code-quality" || "$1" = "$CQ_VARIANT" ]]
}

# cq_sibling <name> — echo the other ruleset of the code-quality pair; fail for
# any other name.
cq_sibling() {
  case "$1" in
    code-quality)   printf '%s' "$CQ_VARIANT" ;;
    "$CQ_VARIANT")  printf 'code-quality' ;;
    *) return 1 ;;
  esac
}

# select_repo_files <repo> <file...> — print the ruleset files to apply to <repo>,
# one per line. code-quality.json and the variant's file both stand for "the
# code-quality ruleset": a repo in CODEQL_REUSABLE_RULESET_REPOS gets the
# variant, any other repo gets code-quality. Duplicates are dropped.
select_repo_files() {
  local repo="$1" want drop f seen=$'\n'
  shift
  if codeql_reusable_ruleset "$repo"; then
    want="$CQ_VARIANT"; drop="code-quality"
  else
    want="code-quality"; drop="$CQ_VARIANT"
  fi
  for f in "$@"; do
    [[ "$(basename "$f" .json)" = "$drop" ]] && f="$(dirname "$f")/${want}.json"
    [[ "$seen" == *$'\n'"$f"$'\n'* ]] && continue
    seen+="$f"$'\n'
    printf '%s\n' "$f"
  done
}

# read_declared_checks <repo> — echo the repo's declared extra required checks
# (compact JSON array, `[]` when the repo declares none). Fail closed: an
# unreadable or invalid declaration is an error, never "no extra checks", because
# applying code-quality without them would drop gates the repo relies on.
read_declared_checks() {
  local repo="$1" raw err rc=0
  err="$(mktemp)"
  raw="$(gh api -H "Accept: application/vnd.github.raw+json" \
    "repos/${repo}/contents/${RC_DECLARED_PATH}" 2>"$err")" && rc=0 || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    if grep -q 'HTTP 404' "$err"; then rm -f "$err"; echo '[]'; return 0; fi
    echo "::error::failed to read ${RC_DECLARED_PATH} on ${repo}: $(head -c 200 "$err")" >&2
    rm -f "$err"
    return 1
  fi
  rm -f "$err"
  rc_declared_checks "$raw" 2> >(sed "s|^|::error::invalid ${RC_DECLARED_PATH} on ${repo}: |" >&2) || return 1
}

# ruleset_id_by_name <repo> <name> — echo the id of an existing ruleset, or empty.
ruleset_id_by_name() {
  local repo="$1" name="$2"
  local output rc=0
  output=$(gh api --paginate "repos/${repo}/rulesets?includes_parents=false" 2>/dev/null) && rc=0 || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    echo "::error::failed to fetch rulesets for ${repo} (exit code ${rc})" >&2
    return "$rc"
  fi
  echo "$output" | jq -r --arg n "$name" 'if type=="array" then .[] else . end | select(.name==$n and (.source_type // "Repository") == "Repository") | .id'
}

# org_owns_ruleset <repo> <name> — succeed when an active org ruleset of that name
# applies to the repo: GET repos/<repo>/rulesets?includes_parents=true lists it with
# source_type Organization. A disabled org ruleset does not count, so rolling back
# (disable the org ruleset, re-run the repo apply) recreates the repo copy. Return
# A branch ruleset only counts when it enforces on the default branch: one of its
# ids appears in GET repos/<repo>/rules/branches/<default> (org_live_rules). A
# same-name org ruleset scoped to another branch leaves the default branch to the
# repo copy. Return 1 when none does, 2 when a list cannot be read or parsed.
# Fail closed: a guess either way would recreate a deleted copy or skip a ruleset
# the repo needs.
org_owns_ruleset() {
  local repo="$1" name="$2" output ids live rc=0
  output=$(gh api --paginate "repos/${repo}/rulesets?includes_parents=true" 2>/dev/null) && rc=0 || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    echo "::error::failed to fetch the rulesets that apply to ${repo}, org rulesets included (exit code ${rc})" >&2
    return 2
  fi
  ids="$(jq -c -s --arg n "$name" '[.[] | if type=="array" then .[] else . end
    | select(.name == $n and .source_type == "Organization" and (.enforcement // "active") == "active")
    | {id, target: (.target // "branch")}]' <<< "$output")" || {
    echo "::error::failed to parse the rulesets that apply to ${repo}" >&2
    return 2
  }
  [[ "$ids" != "[]" ]] || return 1
  # A tag (or push) ruleset has no default-branch rules to look for.
  jq -e 'any(.target != "branch")' >/dev/null <<< "$ids" && return 0
  live="$(org_live_rules "$repo")" || {
    echo "::error::failed to read the default-branch rules of ${repo}" >&2
    return 2
  }
  jq -e --argjson ids "$ids" '[.rules[].ruleset_id] as $live
    | any($ids[]; .id as $i | any($live[]; . == $i))' >/dev/null <<< "$live"
}

# apply_one <repo> <json_file> — create or update the ruleset described by json_file
# on the repo. When an org ruleset of the same name applies to the repo (#1668), a
# missing repo copy is not recreated. For code-quality, the repo's declared checks
# then go to the ADDON_RULESET instead.
apply_one() {
  local repo="$1" file="$2"
  local name id id_rc=0 own_rc=0 owned=false
  name="$(jq -r '.name' "$file")"
  [[ -n "$name" && "$name" != "null" ]] || { echo "::error::$file has no .name" >&2; return 1; }
  id="$(ruleset_id_by_name "$repo" "$name")" && id_rc=0 || id_rc=$?
  if [[ "$id_rc" -ne 0 ]]; then
    echo "::error::failed to resolve ruleset ID for '${name}' on ${repo}" >&2
    return "$id_rc"
  fi
  org_owns_ruleset "$repo" "$name" && own_rc=0 || own_rc=$?
  case "$own_rc" in
    0) owned=true ;;
    1) ;;
    *) echo "::error::cannot tell whether an org ruleset '${name}' applies to ${repo}; not applying it" >&2; return 1 ;;
  esac

  # code-quality carries the repo's declared extra checks (#1410); read them before
  # any write so an unreadable declaration stops the update instead of dropping them.
  local declared='[]'
  if is_code_quality "$name"; then
    declared="$(read_declared_checks "$repo")" || {
      echo "::error::not applying ruleset '${name}' on ${repo}, so its declared required checks are not dropped" >&2
      return 1
    }
  fi

  if [[ "$owned" = true ]] && [[ -z "$id" ]]; then
    echo "  skip ruleset '${name}' on ${repo}: the ${ORG} org ruleset '${name}' applies, so no repo copy is recreated"
  else
    write_repo_ruleset "$repo" "$file" "$name" "$id" "$declared" || return 1
  fi
  if is_code_quality "$name"; then
    if [[ "$owned" = true ]]; then
      apply_addon "$repo" "$file" "$declared" || return 1
    else
      # The org ruleset no longer owns code-quality (e.g. rollback): a leftover
      # add-on would keep stale required checks blocking PRs, so remove it.
      delete_repo_ruleset "$repo" "$ADDON_RULESET" "the org no longer owns ${name}" || return 1
    fi
    # The right one of the pair is now in place and the declared checks are
    # migrated, so a repo-level copy of the other one goes (#1706). Last, so a
    # failed migration never drops the only ruleset enforcing those checks.
    local sibling listed="is not"
    sibling="$(cq_sibling "$name")"
    codeql_reusable_ruleset "$repo" && listed="is"
    if [[ "$owned" = true ]]; then
      guard_sibling_floor "$repo" "$sibling" || return 1
    fi
    delete_repo_ruleset "$repo" "$sibling" \
      "${repo} ${listed} in CODEQL_REUSABLE_RULESET_REPOS, so '${name}' replaces it" || return 1
  fi
  return 0
}

# guard_sibling_floor <repo> <sibling> — succeed when deleting the repo-level
# <sibling> ruleset cannot lower a code_scanning threshold. When the org owns the
# replacement, apply_one writes no repo copy, so nothing carries the sibling's
# floor over (cs_floor_payload only runs on repo-to-repo writes). Compare the
# sibling's thresholds with the org rules on the default branch; when the org
# rule is weaker, stop with an error and delete nothing. Succeeds when there is
# no repo copy. Fails closed when either side cannot be read.
guard_sibling_floor() {
  local repo="$1" sibling="$2" sid sl floor org_rules short
  sid="$(ruleset_id_by_name "$repo" "$sibling")" || {
    echo "::error::failed to resolve ruleset ID for '${sibling}' on ${repo}" >&2
    return 1
  }
  [[ -n "$sid" ]] || return 0
  sl="$(gh api "repos/${repo}/rulesets/${sid}" 2>/dev/null)" && jq -e 'type == "object"' >/dev/null 2>&1 <<< "$sl" || {
    echo "::error::failed to read ruleset '${sibling}' (id ${sid}) on ${repo}; not deleting it, so no stricter setting is lost" >&2
    return 1
  }
  floor="$(cs_floor_tools <(printf '%s' "$sl"))"
  [[ -n "$floor" ]] || return 0
  org_rules="$(org_live_rules "$repo" | jq -c '.rules')" && [[ -n "$org_rules" ]] || {
    echo "::error::failed to read the org rules that apply to ${repo}; not deleting '${sibling}', so no stricter setting is lost" >&2
    return 1
  }
  short="$(cs_floor_shortfall "$floor" "$org_rules")" || {
    echo "::error::could not compare the code_scanning thresholds of '${sibling}' with the org rules on ${repo}; not deleting it" >&2
    return 1
  }
  if [[ -n "$short" ]]; then
    echo "::error::the org ruleset is weaker than the repo-level '${sibling}' on ${repo} for code_scanning (tool, field, repo value, org value): $(tr '\t\n' ' ;' <<< "$short"). Deleting '${sibling}' would lower the gate. Raise the org ruleset in standards/rulesets/ first, or keep the repo copy and delete it by hand once the thresholds match" >&2
    return 1
  fi
}

# delete_repo_ruleset <repo> <name> <reason> — delete the repo-level ruleset of
# that name, if there is one. Fails when the list cannot be read.
delete_repo_ruleset() {
  local repo="$1" name="$2" reason="$3" id rc=0
  id="$(ruleset_id_by_name "$repo" "$name")" && rc=0 || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    echo "::error::failed to resolve ruleset ID for '${name}' on ${repo}" >&2
    return "$rc"
  fi
  [[ -n "$id" ]] || return 0
  echo "  delete ruleset '${name}' (id ${id}) on ${repo}: ${reason}"
  if [[ "$DRY_RUN" = "true" ]]; then
    echo "    [dry-run] DELETE repos/${repo}/rulesets/${id}"
    return 0
  fi
  gh api --method DELETE "repos/${repo}/rulesets/${id}" >/dev/null || {
    echo "::error::failed to delete ruleset '${name}' (id ${id}) on ${repo}" >&2
    return 1
  }
}

# repo_floor_from_sibling <repo> <name> <payload_json> — echo <payload_json> with its
# code_scanning thresholds raised to this repo's own copy of the code-quality
# sibling, where that is stricter, so replacing the sibling never lowers one
# (#1706). Echoes <payload_json> unchanged when there is no sibling copy or <name>
# is not in the pair. Fails when the sibling copy cannot be read.
repo_floor_from_sibling() {
  local repo="$1" name="$2" payload="$3" sib sid sl
  sib="$(cq_sibling "$name")" || { printf '%s\n' "$payload"; return 0; }
  sid="$(ruleset_id_by_name "$repo" "$sib")" || return 1
  [[ -n "$sid" ]] || { printf '%s\n' "$payload"; return 0; }
  sl="$(gh api "repos/${repo}/rulesets/${sid}" 2>/dev/null)" && jq -e 'type == "object"' >/dev/null 2>&1 <<< "$sl" || return 1
  cs_floor_payload <(printf '%s' "$payload") "$sl"
}

# write_repo_ruleset <repo> <json_file> <name> <id|""> <declared_checks_json> —
# PUT the repo ruleset <id>, or POST a new one when <id> is empty.
write_repo_ruleset() {
  local repo="$1" file="$2" name="$3" id="$4" declared="$5"
  if [[ -n "$id" ]]; then
    echo "  update ruleset '${name}' (id ${id}) on ${repo}"
    # A full-replace PUT of the file would lower a stricter live code_scanning
    # threshold (e.g. security_alerts_threshold `all` → `medium_or_higher`). Read
    # the live ruleset and keep the stricter value; if it cannot be read, do not
    # PUT at all rather than risk lowering it.
    local live payload
    live="$(gh api "repos/${repo}/rulesets/${id}" 2>/dev/null)" && jq -e 'type == "object"' >/dev/null 2>&1 <<< "$live" || {
      echo "::error::failed to read ruleset '${name}' (id ${id}) on ${repo}; not updating it, so no stricter setting is lowered" >&2
      return 1
    }
    payload="$(mktemp)"
    { cs_floor_payload "$file" "$live" | { read -r p; repo_floor_from_sibling "$repo" "$name" "$p" | { read -r q; rc_merge_payload "$q" "$declared"; }; }; } > "$payload" || {
      rm -f "$payload"
      echo "::error::failed to build the payload for ruleset '${name}' on ${repo}" >&2
      return 1
    }
    if [[ "$DRY_RUN" = "true" ]]; then
      echo "    [dry-run] PUT repos/${repo}/rulesets/${id}"
      # Compare only the code_scanning rule: the payload also differs from the
      # file by any declared checks, which _dry_run_declared reports below.
      if ! cmp -s <(jq -cS '[.rules[] | select(.type == "code_scanning")]' "$file") \
                  <(jq -cS '[.rules[] | select(.type == "code_scanning")]' "$payload"); then
        echo "    [dry-run] keeps the live, stricter code_scanning thresholds: $(jq -c '[.rules[] | select(.type == "code_scanning") | .parameters.code_scanning_tools[]]' "$payload")"
      fi
      _dry_run_declared "$declared"
      rm -f "$payload"
      return 0
    fi
    gh api --method PUT "repos/${repo}/rulesets/${id}" --input "$payload" >/dev/null || {
      rm -f "$payload"
      echo "::error::failed to update ruleset '${name}' on ${repo}" >&2
      return 1
    }
    rm -f "$payload"
  else
    echo "  create ruleset '${name}' on ${repo}"
    if [[ "$DRY_RUN" = "true" ]]; then
      echo "    [dry-run] POST repos/${repo}/rulesets"
      _dry_run_declared "$declared"
      return 0
    fi
    local create_payload
    create_payload="$(mktemp)"
    { repo_floor_from_sibling "$repo" "$name" "$(jq -c . "$file")" | { read -r p; rc_merge_payload "$p" "$declared"; }; } > "$create_payload" || {
      rm -f "$create_payload"
      echo "::error::failed to build the payload for ruleset '${name}' on ${repo}" >&2
      return 1
    }
    gh api --method POST "repos/${repo}/rulesets" --input "$create_payload" >/dev/null || {
      rm -f "$create_payload"
      echo "::error::failed to create ruleset '${name}' on ${repo}" >&2
      return 1
    }
    rm -f "$create_payload"
  fi
  return 0
}

# _dry_run_declared <declared_checks_json> — say which declared checks a dry run keeps.
_dry_run_declared() {
  [[ "$1" = "[]" ]] && return 0
  echo "    [dry-run] adds the repo's declared required checks (${RC_DECLARED_PATH}): $(jq -r 'map("\(.context) (app \(.integration_id))") | join(", ")' <<< "$1")"
}

# addon_payload <code_quality_json_file> <checks_json> — echo the ADDON_RULESET
# payload (compact JSON): the default branch, code-quality's bypass actors and
# required-status-check settings, and only the given checks.
addon_payload() {
  jq -c --arg n "$ADDON_RULESET" --argjson c "$2" '{
      name: $n, target: "branch", enforcement: "active",
      bypass_actors: (.bypass_actors // []),
      conditions: {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}},
      rules: [{type: "required_status_checks", parameters: (
        ([.rules[]? | select(.type == "required_status_checks") | .parameters][0] // {})
        | .required_status_checks = $c)}]
    }' "$1"
}

# org_live_rules <repo> — echo {"rules":[...]}: the rules on <repo>'s default branch
# that come from an Organization ruleset, as GET repos/<repo>/rules/branches/<b>
# reports them (readable without org-owner scope). Fails when the read fails.
org_live_rules() {
  local repo="$1" branch out rc=0
  branch="$(gh api "repos/${repo}" --jq .default_branch 2>/dev/null)" || return 1
  [[ -n "$branch" && "$branch" != "null" ]] || branch="main"
  # Percent-encode the branch so a name like release/v1 stays one path segment.
  branch="$(jq -rn --arg b "$branch" '$b | @uri')" || return 1
  out="$(gh api --paginate "repos/${repo}/rules/branches/${branch}" 2>/dev/null)" && rc=0 || rc=$?
  [[ "$rc" -eq 0 ]] || return 1
  jq -c -s '{rules: ([.[] | if type == "array" then .[] else empty end]
    | map(select(.ruleset_source_type == "Organization")))}' <<< "$out"
}

# apply_addon <repo> <code_quality_json_file> <declared_checks_json> — converge the
# repo's ADDON_RULESET to its declared checks (minus those code-quality already
# requires): create or update it, or delete it when nothing is left to carry.
apply_addon() {
  local repo="$1" file="$2" declared="$3" checks id id_rc=0 body live_org
  # Drop a declared check only when the LIVE org ruleset enforces it. The local
  # code-quality.json may be ahead of what the org owner has applied; pruning
  # against it would remove the add-on's gate before the org one exists.
  live_org="$(org_live_rules "$repo")" || {
    echo "::error::failed to read the org rules that apply to ${repo}; not changing '${ADDON_RULESET}', so no declared check is dropped" >&2
    return 1
  }
  checks="$(rc_drop_codified "$live_org" "$declared" strict)" && [[ -n "$checks" ]] || {
    echo "::error::failed to work out the declared required checks for '${ADDON_RULESET}' on ${repo}" >&2
    return 1
  }
  id="$(ruleset_id_by_name "$repo" "$ADDON_RULESET")" && id_rc=0 || id_rc=$?
  if [[ "$id_rc" -ne 0 ]]; then
    echo "::error::failed to resolve ruleset ID for '${ADDON_RULESET}' on ${repo}" >&2
    return "$id_rc"
  fi

  if [[ "$checks" = "[]" ]]; then
    [[ -z "$id" ]] && return 0
    echo "  delete ruleset '${ADDON_RULESET}' (id ${id}) on ${repo}: the repo declares no required checks beyond code-quality"
    if [[ "$DRY_RUN" = "true" ]]; then echo "    [dry-run] DELETE repos/${repo}/rulesets/${id}"; return 0; fi
    gh api --method DELETE "repos/${repo}/rulesets/${id}" >/dev/null || {
      echo "::error::failed to delete ruleset '${ADDON_RULESET}' (id ${id}) on ${repo}" >&2
      return 1
    }
    return 0
  fi

  local list method path
  list="$(jq -r 'map("\(.context) (app \(.integration_id))") | join(", ")' <<< "$checks")"
  if [[ -n "$id" ]]; then
    method=PUT; path="repos/${repo}/rulesets/${id}"
    echo "  update ruleset '${ADDON_RULESET}' (id ${id}) on ${repo}: declared required checks ${list}"
  else
    method=POST; path="repos/${repo}/rulesets"
    echo "  create ruleset '${ADDON_RULESET}' on ${repo}: declared required checks ${list}"
  fi
  if [[ "$DRY_RUN" = "true" ]]; then echo "    [dry-run] ${method} ${path}"; return 0; fi
  body="$(mktemp)"
  addon_payload "$file" "$checks" > "$body" || {
    rm -f "$body"
    echo "::error::failed to build the payload for ruleset '${ADDON_RULESET}' on ${repo}" >&2
    return 1
  }
  gh api --method "$method" "$path" --input "$body" >/dev/null || {
    rm -f "$body"
    echo "::error::failed to ${method} ruleset '${ADDON_RULESET}' on ${repo}" >&2
    return 1
  }
  rm -f "$body"
}

# The conditions that pick repositories. They only exist on org rulesets; the
# repo-level rulesets API takes ref_name alone.
readonly REPO_TARGETING_KEYS='["repository_name","repository_property","repository_id"]'

# repo_payload <json_file> — echo the ruleset (compact JSON) without the org-only
# repository conditions, i.e. the payload for a repo-level ruleset.
repo_payload() {
  jq -c --argjson k "$REPO_TARGETING_KEYS" \
    'if (.conditions | type) == "object" then .conditions |= with_entries(select(.key as $x | $k | index($x) | not)) else . end' "$1"
}

# apply_repo <repo> <file...> — apply each ruleset file to one repo, with the
# code-quality pair resolved for that repo (select_repo_files).
apply_repo() {
  local repo="$1"; shift
  echo "[apply-rulesets] repo=${repo} dir=${RULESETS_DIR} dry_run=${DRY_RUN}"
  local file rc=0 tmp selected=()
  mapfile -t selected < <(select_repo_files "$repo" "$@")
  if codeql_reusable_ruleset "$repo" && [[ " ${selected[*]##*/} " == *" ${CQ_VARIANT}.json "* ]]; then
    echo "  ${repo} is in CODEQL_REUSABLE_RULESET_REPOS: applying '${CQ_VARIANT}' instead of 'code-quality'"
  fi
  tmp="$(mktemp -d)"
  for file in "${selected[@]}"; do
    # apply_one works from the repo-level form of the file (repository targeting
    # stripped), so the repo modes send what they sent before #1667.
    repo_payload "$file" > "${tmp}/$(basename "$file")" || {
      echo "::error::failed to read ruleset file ${file}" >&2; rc=1; continue
    }
    apply_one "$repo" "${tmp}/$(basename "$file")" || rc=$?
  done
  rm -rf "$tmp"
  return "$rc"
}

# ── org mode (--org, #1667) ───────────────────────────────────────────────────

# org_payload <json_file> — echo the org ruleset payload: the file as is (compact
# JSON). Fail when it carries no repository targeting: GitHub requires one on an
# org ruleset, and a guess (e.g. all repos) could brick repos that do not produce
# a required check.
org_payload() {
  local file="$1"
  jq empty "$file" >/dev/null || return 1
  jq -ce --argjson k "$REPO_TARGETING_KEYS" \
    'select((.conditions | type) == "object" and (.conditions | keys | any(. as $x | $k | index($x))))' "$file" 2>/dev/null || {
    echo "::error::${file} has no repository targeting (conditions.repository_name, repository_property or repository_id); not applying it as an org ruleset" >&2
    return 1
  }
}

# org_cq_targeting <name> <payload> — echo the org payload (compact JSON) with the
# repos in CODEQL_REUSABLE_RULESET_REPOS moved from code-quality to its variant
# (#1706): added to code-quality's repository_name.exclude, and set as the
# variant's repository_name.include. Any other ruleset is echoed unchanged.
org_cq_targeting() {
  local name="$1" payload="$2" listed
  if [[ ${#CODEQL_REUSABLE_RULESET_REPOS[@]} -eq 0 ]]; then
    listed="[]"
  else
    listed="$(jq -cn '$ARGS.positional' --args "${CODEQL_REUSABLE_RULESET_REPOS[@]}")" || return 1
  fi
  case "$name" in
    code-quality)
      jq -c --argjson l "$listed" \
        '.conditions.repository_name.exclude |= ((. // []) as $e | $e + ($l - $e))' <<< "$payload" ;;
    "$CQ_VARIANT")
      # CQ_VARIANT_KEEP: repos still on the live variant that have left the list;
      # apply_org keeps them until code-quality covers them again.
      jq -c --argjson l "$listed" --argjson k "${CQ_VARIANT_KEEP:-[]}" \
        '.conditions.repository_name.include = ($l + ($k - $l))' <<< "$payload" ;;
    *) printf '%s\n' "$payload" ;;
  esac
}

# org_ruleset_id_by_name <name> — echo the id of the org's own ruleset of that name,
# or empty. Fails when the list cannot be read or more than one matches.
org_ruleset_id_by_name() {
  local name="$1" output ids rc=0
  output=$(gh api --paginate "orgs/${ORG}/rulesets") && rc=0 || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    echo "::error::failed to fetch org rulesets for ${ORG} (exit code ${rc})" >&2
    return "$rc"
  fi
  ids="$(jq -r --arg n "$name" 'if type=="array" then .[] else . end
    | select(.name == $n and (.source_type // "Organization") == "Organization") | .id' <<< "$output")" || {
    echo "::error::failed to parse org rulesets for ${ORG}" >&2
    return 1
  }
  if [[ "$(grep -c . <<< "$ids")" -gt 1 ]]; then
    echo "::error::found $(grep -c . <<< "$ids") org rulesets named '${name}' in ${ORG} (ids $(paste -sd, <<< "$ids")); resolve the duplicate by hand" >&2
    return 1
  fi
  printf '%s' "$ids"
}

# org_floor_from_sibling <name> <payload> — echo <payload> with its code_scanning
# thresholds raised to the live org ruleset of the code-quality sibling, where that
# is stricter: repos move between the pair, and a move must not lower a stricter
# threshold (#1706). Only the variant takes from code-quality; any other name, or
# no live sibling, echoes <payload> unchanged.
# Fails when the sibling cannot be read.
org_floor_from_sibling() {
  local name="$1" payload="$2" sib sid sl
  # Only the variant takes from code-quality: the base covers the whole fleet, so
  # raising it to a variant's value would tighten every repo.
  [[ "$name" = "$CQ_VARIANT" ]] || { printf '%s\n' "$payload"; return 0; }
  sib="$(cq_sibling "$name")" || { printf '%s\n' "$payload"; return 0; }
  sid="$(org_ruleset_id_by_name "$sib")" || return 1
  [[ -n "$sid" ]] || { printf '%s\n' "$payload"; return 0; }
  sl="$(gh api "orgs/${ORG}/rulesets/${sid}" 2>/dev/null)" && jq -e 'type == "object"' >/dev/null 2>&1 <<< "$sl" || return 1
  cs_floor_payload <(printf '%s' "$payload") "$sl"
}

# org_guard_leaving <name> <payload> <live_id> — refuse the code-quality write
# when repos are leaving the live variant (CQ_LEAVING) and the payload's
# code_scanning thresholds are weaker than the variant's: those repos would drop
# to the weaker base threshold. The base covers the whole fleet, so it is never
# raised for them; the error names the repos. Any other ruleset, or no leaving
# repo, passes. <live_id> is the id of the live ruleset <name> (empty on create).
org_guard_leaving() {
  local name="$1" payload="$2" keep="${CQ_LEAVING:-[]}" vid vl floor rules short
  [[ "$name" = "code-quality" && "$keep" != "[]" ]] || return 0
  vid="$(org_ruleset_id_by_name "$CQ_VARIANT")" || return 1
  [[ -n "$vid" ]] || return 0
  vl="$(gh api "orgs/${ORG}/rulesets/${vid}" 2>/dev/null)" && jq -e 'type == "object"' >/dev/null 2>&1 <<< "$vl" || {
    echo "::error::cannot read the live '${CQ_VARIANT}' org ruleset (id ${vid}); not writing '${name}', so no leaving repo loses a stricter threshold" >&2
    return 1
  }
  floor="$(cs_floor_tools <(printf '%s' "$vl"))"
  [[ -n "$floor" ]] || return 0
  rules="$(jq -c '.rules' <<< "$payload")" || return 1
  short="$(cs_floor_shortfall "$floor" "$rules")" || return 1
  if [[ -n "$short" ]]; then
    echo "::error::not writing org ruleset '${name}': repos leaving '${CQ_VARIANT}' ($(jq -r 'join(", ")' <<< "$keep")) would drop to a weaker code_scanning threshold (tool, field, variant value, ${name} value: $(tr '\t\n' ' ;' <<< "$short")). Raise ${name} or keep those repos on the variant" >&2
    return 1
  fi
}

# apply_org_one <json_file> — create or update the org ruleset described by json_file.
apply_org_one() {
  local file="$1" name id payload targeting id_rc=0
  name="$(jq -r '.name' "$file")"
  [[ -n "$name" && "$name" != "null" ]] || { echo "::error::$file has no .name" >&2; return 1; }
  payload="$(org_payload "$file")" || return 1
  payload="$(org_cq_targeting "$name" "$payload")" || {
    echo "::error::failed to set the repository targeting of org ruleset '${name}'" >&2
    return 1
  }
  id="$(org_ruleset_id_by_name "$name")" && id_rc=0 || id_rc=$?
  if [[ "$id_rc" -ne 0 ]]; then
    echo "::error::failed to resolve org ruleset ID for '${name}' in ${ORG}" >&2
    return "$id_rc"
  fi
  # The leaving-repo guard runs on the payload that will actually be written
  # (after the live floor is applied), so a stricter live base is not mistaken
  # for a weaker one. Creates are guarded on the file's payload below.
  targeting="$(jq -r --argjson k "$REPO_TARGETING_KEYS" \
    '.conditions | to_entries | map(select(.key as $x | $k | index($x)) | "\(.key) \(.value | tojson)") | join("; ")' <<< "$payload")"

  local body
  body="$(mktemp)"
  if [[ -n "$id" ]]; then
    echo "  update org ruleset '${name}' (id ${id}) in ${ORG}"
    # Same floor as the repo mode: keep a stricter live code_scanning threshold.
    local live
    live="$(gh api "orgs/${ORG}/rulesets/${id}" 2>/dev/null)" && jq -e 'type == "object"' >/dev/null 2>&1 <<< "$live" || {
      rm -f "$body"
      echo "::error::failed to read org ruleset '${name}' (id ${id}) in ${ORG}; not updating it, so no stricter setting is lowered" >&2
      return 1
    }
    local floored
    floored="$(cs_floor_payload <(printf '%s' "$payload") "$live")" \
      && floored="$(org_floor_from_sibling "$name" "$floored")" || {
      rm -f "$body"
      echo "::error::failed to build the payload for org ruleset '${name}' in ${ORG}" >&2
      return 1
    }
    org_guard_leaving "$name" "$floored" "$id" || { rm -f "$body"; return 1; }
    printf '%s\n' "$floored" > "$body" || {
      rm -f "$body"
      echo "::error::failed to build the payload for org ruleset '${name}' in ${ORG}" >&2
      return 1
    }
    if [[ "$DRY_RUN" = "true" ]]; then
      echo "    [dry-run] PUT orgs/${ORG}/rulesets/${id}"
      echo "    [dry-run] targets ${targeting}"
      if ! cmp -s <(jq -cS '[.rules[] | select(.type == "code_scanning")]' <<< "$payload") \
                  <(jq -cS '[.rules[] | select(.type == "code_scanning")]' "$body"); then
        echo "    [dry-run] keeps the live, stricter code_scanning thresholds: $(jq -c '[.rules[] | select(.type == "code_scanning") | .parameters.code_scanning_tools[]]' "$body")"
      fi
      rm -f "$body"
      return 0
    fi
    gh api --method PUT "orgs/${ORG}/rulesets/${id}" --input "$body" >/dev/null || {
      rm -f "$body"
      echo "::error::failed to update org ruleset '${name}' in ${ORG}" >&2
      return 1
    }
  else
    org_guard_leaving "$name" "$payload" "" || { rm -f "$body"; return 1; }
    echo "  create org ruleset '${name}' in ${ORG}"
    if [[ "$DRY_RUN" = "true" ]]; then
      echo "    [dry-run] POST orgs/${ORG}/rulesets"
      echo "    [dry-run] targets ${targeting}"
      rm -f "$body"
      return 0
    fi
    local created
    created="$(org_floor_from_sibling "$name" "$payload")" || {
      rm -f "$body"
      echo "::error::failed to build the payload for org ruleset '${name}' in ${ORG}" >&2
      return 1
    }
    printf '%s\n' "$created" > "$body"
    gh api --method POST "orgs/${ORG}/rulesets" --input "$body" >/dev/null || {
      rm -f "$body"
      echo "::error::failed to create org ruleset '${name}' in ${ORG}" >&2
      return 1
    }
  fi
  rm -f "$body"
  return 0
}

# org_guard_variant_delete <variant_id> — succeed when deleting the live variant
# cannot lower a code_scanning threshold: the variant's former members fall back to
# the live code-quality org ruleset, so its thresholds must meet the variant's.
# Otherwise refuse (nothing deleted; the variant keeps covering them). Fails closed
# when either ruleset cannot be read.
org_guard_variant_delete() {
  local vid="$1" cid vl cl floor short
  vl="$(gh api "orgs/${ORG}/rulesets/${vid}" 2>/dev/null)" && jq -e 'type == "object"' >/dev/null 2>&1 <<< "$vl" || {
    echo "::error::cannot read the live '${CQ_VARIANT}' org ruleset (id ${vid}); not deleting it, so no stricter threshold is lost" >&2
    return 1
  }
  floor="$(cs_floor_tools <(printf '%s' "$vl"))"
  [[ -n "$floor" ]] || return 0
  cid="$(org_ruleset_id_by_name "code-quality")" || return 1
  local cq_rules
  if [[ -z "$cid" ]]; then
    # A dry run does not write the base ruleset it planned to create, so there is
    # no live copy yet: validate against the planned payload (the file). A real
    # run has already created it, so a missing one is an error.
    if [[ "$DRY_RUN" = "true" && -f "${RULESETS_DIR}/code-quality.json" ]]; then
      cq_rules="$(jq -c '.rules' "${RULESETS_DIR}/code-quality.json")" || return 1
    else
      echo "::error::no live 'code-quality' org ruleset to take over from '${CQ_VARIANT}'; not deleting it" >&2
      return 1
    fi
  else
    cl="$(gh api "orgs/${ORG}/rulesets/${cid}" 2>/dev/null)" && jq -e 'type == "object"' >/dev/null 2>&1 <<< "$cl" || {
      echo "::error::cannot read the live 'code-quality' org ruleset (id ${cid}); not deleting '${CQ_VARIANT}'" >&2
      return 1
    }
    cq_rules="$(jq -c '.rules' <<< "$cl")"
  fi
  short="$(cs_floor_shortfall "$floor" "$cq_rules")" || {
    echo "::error::could not compare the code_scanning thresholds of '${CQ_VARIANT}' with 'code-quality'; not deleting it" >&2
    return 1
  }
  if [[ -n "$short" ]]; then
    echo "::error::not deleting org ruleset '${CQ_VARIANT}': its former members would drop to a weaker code_scanning threshold in code-quality (tool, field, variant value, code-quality value: $(tr '\t\n' ' ;' <<< "$short")). Raise code-quality in standards/rulesets/ first, or keep the variant" >&2
    return 1
  fi
}

# delete_org_ruleset <name> — delete the org's own ruleset of that name, if any.
delete_org_ruleset() {
  local name="$1" id id_rc=0
  id="$(org_ruleset_id_by_name "$name")" && id_rc=0 || id_rc=$?
  [[ "$id_rc" -eq 0 ]] || return "$id_rc"
  [[ -n "$id" ]] || return 0
  if [[ "$name" = "$CQ_VARIANT" ]]; then
    org_guard_variant_delete "$id" || return 1
  fi
  echo "  delete org ruleset '${name}' (id ${id}) in ${ORG}: no repo is on it"
  if [[ "$DRY_RUN" = "true" ]]; then
    echo "    [dry-run] DELETE orgs/${ORG}/rulesets/${id}"
    return 0
  fi
  gh api --method DELETE "orgs/${ORG}/rulesets/${id}" >/dev/null
}

# org_restore_coverage <listed_json> <leaving_json> — after the org writes, re-read
# both live rulesets. A listed or outgoing repo that code-quality excludes but the
# variant does not include has neither gate (an overlapping run interleaved the
# writes): put it back on the variant, then fail so the run is not reported clean.
org_restore_coverage() {
  local want vid cid vl cl missing body
  want="$(jq -c -n --argjson a "$1" --argjson b "$2" '$a + ($b - $a)')" || return 1
  [[ "$want" != "[]" ]] || return 0
  vid="$(org_ruleset_id_by_name "$CQ_VARIANT")" || return 1
  cid="$(org_ruleset_id_by_name "code-quality")" || return 1
  [[ -n "$vid" && -n "$cid" ]] || return 0
  vl="$(gh api "orgs/${ORG}/rulesets/${vid}" 2>/dev/null)" && cl="$(gh api "orgs/${ORG}/rulesets/${cid}" 2>/dev/null)" || {
    echo "::error::cannot re-read the org rulesets to check coverage of the CODEQL_REUSABLE_RULESET_REPOS repos" >&2
    return 1
  }
  missing="$(jq -c -n --argjson w "$want" --argjson v "$vl" --argjson c "$cl" \
    '[$w[] | select(. as $r | ($c.conditions.repository_name.exclude // []) | index($r))
       | select(. as $r | ($v.conditions.repository_name.include // []) | index($r) | not)]')" || return 1
  [[ "$missing" != "[]" ]] || return 0
  echo "::error::repos left on neither '${CQ_VARIANT}' nor 'code-quality' ($(jq -r 'join(", ")' <<< "$missing")): another apply run interleaved its writes. Putting them back on '${CQ_VARIANT}'; re-run the org apply" >&2
  body="$(mktemp)"
  jq -c --argjson m "$missing" '{name, target, enforcement, bypass_actors, conditions, rules}
    | .conditions.repository_name.include += $m' <<< "$vl" > "$body" || { rm -f "$body"; return 1; }
  gh api --method PUT "orgs/${ORG}/rulesets/${vid}" --input "$body" >/dev/null || {
    rm -f "$body"
    echo "::error::failed to restore coverage on org ruleset '${CQ_VARIANT}'" >&2
    return 1
  }
  rm -f "$body"
  return 1
}

# apply_org <file...> — apply each ruleset file once at the org level.
apply_org() {
  echo "[apply-rulesets] org=${ORG} dir=${RULESETS_DIR} dry_run=${DRY_RUN}"
  local file rc=0 variant_failed=false cq_ok=false ordered=() name vfile="" vid live listed leaving="[]"
  # The variant goes first: it must cover the listed repos before code-quality
  # stops covering them. If the variant write fails, code-quality keeps its old
  # targeting (no coverage gap, so the all-repo code-scanning rule stays enforced).
  for file in "$@"; do
    [[ "$(basename "$file" .json)" = "$CQ_VARIANT" ]] && { ordered+=("$file"); vfile="$file"; }
  done
  for file in "$@"; do
    [[ "$(basename "$file" .json)" = "$CQ_VARIANT" ]] || ordered+=("$file")
  done
  # Repos leaving the list stay on the variant until code-quality covers them
  # again; only then is the variant narrowed (second write below).
  if [[ -n "$vfile" ]]; then
    if [[ ${#CODEQL_REUSABLE_RULESET_REPOS[@]} -eq 0 ]]; then listed="[]"
    else listed="$(jq -cn '$ARGS.positional' --args "${CODEQL_REUSABLE_RULESET_REPOS[@]}")" || return 1; fi
    # Fail closed: if the live variant's membership cannot be read, nothing is
    # written, since a guess of "no outgoing repos" could uncover one.
    vid="$(org_ruleset_id_by_name "$CQ_VARIANT")" || {
      echo "::error::cannot look up the live '${CQ_VARIANT}' org ruleset; not applying, so no outgoing repo is left uncovered" >&2
      return 1
    }
    if [[ -n "$vid" ]]; then
      live="$(gh api "orgs/${ORG}/rulesets/${vid}" 2>/dev/null)" || {
        echo "::error::cannot read the live '${CQ_VARIANT}' org ruleset (id ${vid}); not applying, so no outgoing repo is left uncovered" >&2
        return 1
      }
      leaving="$(jq -c --argjson l "$listed" '((.conditions.repository_name.include // []) - $l)' <<< "$live" 2>/dev/null)" || {
        echo "::error::cannot parse the live '${CQ_VARIANT}' org ruleset targeting; not applying, so no outgoing repo is left uncovered" >&2
        return 1
      }
    fi
  fi
  CQ_LEAVING="$leaving"
  for file in "${ordered[@]}"; do
    name="$(basename "$file" .json)"
    if [[ "$name" = "code-quality" && "$variant_failed" = true ]]; then
      echo "::error::not updating org ruleset 'code-quality': the '${CQ_VARIANT}' write failed, so excluding the CODEQL_REUSABLE_RULESET_REPOS repos would leave them uncovered" >&2
      rc=1
      continue
    fi
    if [[ "$name" = "$CQ_VARIANT" ]]; then CQ_VARIANT_KEEP="$leaving"; else CQ_VARIANT_KEEP="[]"; fi
    if apply_org_one "$file"; then
      [[ "$name" = "code-quality" ]] && cq_ok=true
    else
      rc=1
      [[ "$name" = "$CQ_VARIANT" ]] && variant_failed=true
    fi
  done
  CQ_VARIANT_KEEP="[]"; CQ_LEAVING="[]"
  # Two overlapping owner runs can interleave the variant and base writes; no
  # cross-host lock is available, so check the end state and repair it.
  if [[ -n "$vfile" && "$DRY_RUN" != "true" ]]; then
    org_restore_coverage "$listed" "$leaving" || rc=1
  fi
  # Narrow the variant once code-quality covers the outgoing repos; if the
  # code-quality write failed they stay on the variant (still covered).
  if [[ -n "$vfile" && "$leaving" != "[]" && "$variant_failed" = false && "$cq_ok" = true ]]; then
    if apply_org_one "$vfile"; then
      # The narrowing write can itself interleave with another owner run, so the
      # coverage check runs again on the end state (outgoing repos included).
      if [[ "$DRY_RUN" != "true" ]]; then
        org_restore_coverage "$listed" "$leaving" || rc=1
      fi
    else
      rc=1
    fi
  fi
  return "$rc"
}

# classify_fleet_repos — read `gh repo list --json name,isArchived,isPrivate,hasIssuesEnabled`
# (archived repos included) on stdin and print one `<action>\t<name>` line per
# repo, action being apply, archived, ghsa (a GHSA temporary private fork) or
# excluded (in FLEET_EXCLUDE). Archived repos are listed only so that a fork
# whose parent was archived after the advisory opened is still recognised.
# GitHub creates a private fork named <repo>-ghsa-<id> for each security advisory,
# without the fork flag and with issues disabled; its rulesets can't be read, so
# applying to it always fails. A GHSA-shaped name alone is not enough: the repo
# must also be private, have issues off, and have its parent repo in the org
# (same check as dev-lead-retry.sh in combsmith/.github-private#2462).
classify_fleet_repos() {
  jq -r --args '"-ghsa(-[23456789cfghjmpqrvwx]{4}){3}$" as $ghsa
    | $ARGS.positional as $exclude
    | [.[].name] as $names
    | .[]
    | (if .isArchived == true then "archived"
       elif (.isPrivate == true and .hasIssuesEnabled == false
           and (.name | test($ghsa))
           and ((.name | sub($ghsa; "")) as $p | any($names[]; . == $p)))
       then "ghsa"
       elif (.name as $n | any($exclude[]; . == $n)) then "excluded"
       else "apply" end) + "\t" + .name' "${FLEET_EXCLUDE[@]}"
}

# is_repo_level_only <file> — true when the file is a REPO_LEVEL_ONLY ruleset.
# Decided from its content as well as its name: its `name`, or any merge_queue
# rule (the rule the org API rejects on Team). The token alone is not enough: on a
# case-insensitive filesystem `MERGE-QUEUE` opens merge-queue.json, and a renamed
# copy carries the same rule. The basename is compared case-insensitively too, so
# an unreadable file of that name still counts.
is_repo_level_only() {
  local f="$1" n elem
  n="$(basename "$f" .json | tr '[:upper:]' '[:lower:]')"
  for elem in "${REPO_LEVEL_ONLY[@]}"; do
    [[ "$n" = "$elem" ]] && return 0
  done
  jq -e --arg l "${REPO_LEVEL_ONLY[*]}" 'any(.rules[]?; .type == "merge_queue")
      or ((.name // "" | tostring | ascii_downcase) as $n
          | ($l | split(" ") | index($n)) != null)' "$f" >/dev/null 2>&1
}

# explicit_only_repo_allowed <owner/repo> <file>... — a repo mode strips
# repository_name, so a REPO_LEVEL_ONLY ruleset may be written to a repo only
# when that repo is in $ORG and its file's repository_name.include names it.
# Names match case-insensitively, as GitHub repo names and the audit's
# mq_repo_targeted do. Fails (with an error) otherwise; other rulesets always pass.
explicit_only_repo_allowed() {
  local repo="$1" f n; shift
  local name="${repo##*/}"  # repository_name.include lists unqualified names
  local owner="${repo%/*}"
  for f in "$@"; do
    n="$(basename "$f" .json)"
    is_repo_level_only "$f" || continue
    if [[ "$(tr '[:upper:]' '[:lower:]' <<< "$owner")" != "$(tr '[:upper:]' '[:lower:]' <<< "$ORG")" ]] \
      || ! jq -e --arg r "$name" '(.conditions.repository_name.include // []) | map(ascii_downcase == ($r | ascii_downcase)) | any' "$f" >/dev/null 2>&1; then
      echo "::error::'${n}' does not target ${repo} (repository_name.include in ${n}.json); add it to the include (an approved ring widening, merge-queue ADR §6.1), then apply with --repo ${repo} ${n}" >&2
      return 1
    fi
  done
}

# resolve_repo <arg> — echo owner/repo: pass through an owner/repo, else prefix $ORG.
resolve_repo() {
  case "$1" in */*) printf '%s' "$1" ;; *) printf '%s/%s' "$ORG" "$1" ;; esac
}

# main — parse arguments (--repo, --all, --org, --dry-run) and apply rulesets to
# the target repo(s) or, with --org, once at the org level.
main() {
  local target="" all=false org=false
  local names=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --repo)
        [[ "$#" -ge 2 ]] || { echo "::error::--repo requires a value" >&2; return 2; }
        target="$2"; shift 2 ;;
      --all)     all=true; shift ;;
      --org)     org=true; shift ;;
      --dry-run) DRY_RUN=true; shift ;;
      --*)       echo "::error::unknown flag: $1" >&2; return 2 ;;
      *)
        # A bare token is the target repo (back-compat with the retired applier's
        # positional <repo-name>) unless --repo/--all already set it, in which case
        # remaining bare tokens filter which ruleset names to apply.
        # --org takes no repo, so its bare tokens are always ruleset names.
        if [[ -z "$target" ]] && [[ "$all" = false ]] && [[ "$org" = false ]]; then target="$1"; else names+=("$1"); fi
        shift ;;
    esac
  done

  if [[ "$org" = true ]] && { [[ -n "$target" ]] || [[ "$all" = true ]]; }; then
    echo "::error::--org and --repo/--all/a repo argument are mutually exclusive" >&2
    return 2
  fi

  gh auth status >/dev/null 2>&1 || { echo "::error::GitHub authentication failed — set GH_TOKEN or run 'gh auth login'" >&2; return 1; }
  [[ -d "$RULESETS_DIR" ]] || { echo "::error::rulesets dir not found: $RULESETS_DIR" >&2; return 1; }

  # Select the ruleset files: the named ones, else the fleet allowlist (NOT every
  # *.json — that would sweep release-channel-tags fleet-wide; see FLEET_RULESETS).
  local files=()
  if [[ "$org" = true ]] && [[ "${#names[@]}" -eq 0 ]]; then
    # Org mode: every JSON, since each carries its own repository targeting,
    # except the REPO_LEVEL_ONLY ones, which are applied per repo.
    local f n
    for f in "${RULESETS_DIR}"/*.json; do
      [[ -f "$f" ]] || continue
      n="$(basename "$f" .json)"
      if is_repo_level_only "$f"; then
        echo "  skip '${n}': repo-level only, applied per repo (scripts/apply-rulesets.sh --repo <owner/repo> ${n})"
        continue
      fi
      names+=("$n")
    done
    [[ "${#names[@]}" -gt 0 ]] || { echo "  no ruleset files to apply"; return 0; }
  fi
  if [[ "${#names[@]}" -eq 0 ]]; then names=("${FLEET_RULESETS[@]}"); fi
  local n
  for n in "${names[@]}"; do
    [[ -f "${RULESETS_DIR}/${n}.json" ]] && files+=("${RULESETS_DIR}/${n}.json") \
      || { echo "::error::no ruleset file ${n}.json in ${RULESETS_DIR}" >&2; return 1; }
  done
  [[ "${#files[@]}" -gt 0 ]] || { echo "  no ruleset files to apply"; return 0; }

  if [[ "$org" = true ]]; then
    # A named REPO_LEVEL_ONLY ruleset is refused before any write: the org API
    # rejects it on Team (T1). Compare the resolved basename (`./merge-queue`).
    local rf rn
    for rf in "${files[@]}"; do
      rn="$(basename "$rf" .json)"
      if is_repo_level_only "$rf"; then
        echo "::error::'${rn}' is repo-level only: the org rulesets API rejects a merge_queue rule on Team (merge-queue ADR §6.2, T1). Apply it with --repo <owner/repo> ${rn}, for each repo its repository_name.include names" >&2
        return 2
      fi
    done
    # The variant targets exactly the listed repos (org_cq_targeting): with none
    # listed it would target nothing, so it is not applied (#1706).
    local kept=() f has_cq=false has_variant=false drop_variant=false
    for f in "${files[@]}"; do
      case "$(basename "$f" .json)" in
        "$CQ_VARIANT")
          if [[ "${#CODEQL_REUSABLE_RULESET_REPOS[@]}" -eq 0 ]]; then
            echo "  skip org ruleset '${CQ_VARIANT}': CODEQL_REUSABLE_RULESET_REPOS (scripts/lib/codeql-advanced.sh) is empty, so no repo is on it"
            drop_variant=true
            continue
          fi
          has_variant=true ;;
        code-quality) has_cq=true ;;
      esac
      kept+=("$f")
    done
    # With no repo listed, a live variant is stale even when only code-quality was
    # selected: both gates would stay active. Remove it once code-quality is written.
    if [[ "${#CODEQL_REUSABLE_RULESET_REPOS[@]}" -eq 0 && "$has_cq" = true ]]; then
      drop_variant=true
    fi
    # One of the pair alone would move the CODEQL_REUSABLE_RULESET_REPOS repos out
    # of (or into) a ruleset with no counterpart, leaving them with neither (or
    # both). Select both, so the move is complete (and ordered) in one run.
    if [[ "${#CODEQL_REUSABLE_RULESET_REPOS[@]}" -gt 0 ]] && [[ "$has_cq" != "$has_variant" ]]; then
      local other="code-quality"
      [[ "$has_cq" = true ]] && other="$CQ_VARIANT"
      [[ -f "${RULESETS_DIR}/${other}.json" ]] || { echo "::error::no ruleset file ${other}.json in ${RULESETS_DIR}, needed alongside the selected ruleset" >&2; return 1; }
      echo "  also applying '${other}': it moves the CODEQL_REUSABLE_RULESET_REPOS repos together with the selected ruleset"
      kept+=("${RULESETS_DIR}/${other}.json")
    fi
    # Deleting the variant (empty list) is only safe once code-quality covers its
    # former members again, so code-quality is applied first and a failed write
    # aborts before the delete.
    if [[ "$drop_variant" = true ]] && [[ "$has_cq" != true ]]; then
      [[ -f "${RULESETS_DIR}/code-quality.json" ]] || { echo "::error::no ruleset file code-quality.json in ${RULESETS_DIR}, needed before removing '${CQ_VARIANT}'" >&2; return 1; }
      echo "  also applying 'code-quality': it must cover the former '${CQ_VARIANT}' repos before that ruleset is removed"
      kept+=("${RULESETS_DIR}/code-quality.json")
    fi
    if [[ "${#kept[@]}" -gt 0 ]]; then
      files=("${kept[@]}")
      apply_org "${files[@]}" || { echo "::error::failed to apply one or more org rulesets in ${ORG}" >&2; return 1; }
    else
      files=()
    fi
    # With no repo listed, a live variant would keep requiring `CodeQL / CodeQL`
    # of its former members, so it goes once code-quality covers them again.
    if [[ "$drop_variant" = true ]]; then
      delete_org_ruleset "$CQ_VARIANT" || { echo "::error::failed to remove the stale org ruleset '${CQ_VARIANT}' in ${ORG}" >&2; return 1; }
    fi
    [[ "${#files[@]}" -gt 0 || "$drop_variant" = true ]] || { echo "  no ruleset files to apply"; return 0; }
    echo "[apply-rulesets] done (${#files[@]} org ruleset(s))"
    return 0
  fi

  if [[ "$all" = true ]]; then
    [[ -z "$target" ]] || { echo "::error::--all and a repo argument are mutually exclusive" >&2; return 2; }
    # Repo modes strip repository_name, so --all would copy a REPO_LEVEL_ONLY
    # ruleset onto every repo; it is never fleet-wide by accident.
    # is_repo_level_only reads the resolved file, not the raw token, so
    # `./merge-queue`, `MERGE-QUEUE` and a renamed copy are all caught.
    local af
    for af in "${files[@]}"; do
      n="$(basename "$af" .json)"
      if is_repo_level_only "$af"; then
        echo "::error::'${n}' is never applied with --all; apply it with --repo <owner/repo> ${n}, one repo at a time, for each repo its repository_name.include names" >&2
        return 2
      fi
    done
    echo "[apply-rulesets] fetching non-archived repos in ${ORG} ..."
    local repos_json classified action repo failed=0 repos_rc=0
    local repos=()
    repos_json="$(gh repo list "$ORG" --json name,isArchived,isPrivate,hasIssuesEnabled --limit 1000)" && repos_rc=0 || repos_rc=$?
    if [[ "$repos_rc" -ne 0 ]]; then
      echo "::error::failed to list repositories for organization ${ORG} (exit code ${repos_rc})" >&2
      return "$repos_rc"
    fi
    classified="$(classify_fleet_repos <<< "$repos_json")" \
      || { echo "::error::failed to parse the repository list for ${ORG}" >&2; return 1; }
    while IFS=$'\t' read -r action repo; do
      case "$action" in
        apply)    repos+=("$repo") ;;
        archived) ;;
        ghsa)     echo "[apply-rulesets] skip ${ORG}/${repo}: GHSA temporary private fork" ;;
        excluded) echo "[apply-rulesets] skip ${ORG}/${repo}: in FLEET_EXCLUDE (a code-quality required check would never report)" ;;
      esac
    done <<< "$classified"
    [[ "${#repos[@]}" -gt 0 ]] || { echo "::error::no repositories found in ${ORG} — check GH_TOKEN" >&2; return 1; }
    for repo in "${repos[@]}"; do
      apply_repo "${ORG}/${repo}" "${files[@]}" || { failed=$((failed + 1)); echo "::warning::failed on ${ORG}/${repo}"; }
    done
    [[ "$failed" -eq 0 ]] || { echo "::error::${failed} repo(s) failed" >&2; return 1; }
    echo "[apply-rulesets] done (${#files[@]} ruleset(s) across the fleet)"
    return 0
  fi

  [[ -n "$target" ]] || { echo "::error::usage: $0 --repo owner/repo | <repo-name> | --all | --org  [--dry-run] [<name>...]" >&2; return 2; }
  explicit_only_repo_allowed "$(resolve_repo "$target")" "${files[@]}" || return 2
  apply_repo "$(resolve_repo "$target")" "${files[@]}"
  echo "[apply-rulesets] done (${#files[@]} ruleset(s))"
}

# Source-guard: tests source this to exercise ruleset_id_by_name / apply_one /
# repo_payload / org_payload / org_ruleset_id_by_name / org_owns_ruleset.
if [[ "${BASH_SOURCE[0]:-$0}" = "$0" ]]; then
  main "$@"
fi
