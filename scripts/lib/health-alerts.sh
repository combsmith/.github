# shellcheck shell=bash
# scripts/lib/health-alerts.sh — open security-alert counts for the health survey
#
# The `health-survey` job of compliance-audit-and-improvement.yml counts each
# repo's open Dependabot, secret-scanning and code-scanning alerts. Until
# 2026-10-29 it turned ANY read error into a count of 0, so a token without
# code-scanning read reported every repo as clean (#1411 dry run). A failed read
# is now UNKNOWN: the count is `null` and a `*_read_error` flag is set, so the
# report never reads a broken read as "no alerts".
#
# GitHub answers some reads with an error that genuinely means "0 open alerts":
# the feature is off for the repo, or CodeQL has never analysed it. Those stay 0.
# The code-scanning case mirrors alerts_error_kind() in scripts/codeql-audit.sh.
#
#   health_alert_error_kind  — pure: classify a failed read (none | error)
#   health_alert_page_count  — pure: count alerts in `gh api --paginate` output
#   health_alert_count       — the one gh call: echo a count, or `null`
#   health_read_warning      — log why a telemetry read failed
#   health_security_json     — pure: the per-repo `security` object
#   health_findings_score    — pure: the weighted finding score
#   health_dependabot_preflight      — one gh call: probe one repo's Dependabot alerts
#   health_dependabot_read_summary   — pure: fleet Dependabot read figures from the report
#   health_preflight_failure_message — pure: the survey's failure line after a 403 probe
#   health_survey_status             — pure: the report's `partial` / `errors` fields
#   health_branch_protection_json    — pure: classic protection + effective rules
#   health_branch_protection         — two gh calls: read both for one branch
#   health_branch_protection_missing — pure: `true` only for confirmed-absent protection
#
# This library is `set -euo pipefail`-safe and does not call `set` itself.

# health_alert_error_kind <kind> <message>
#   <kind>    — dependabot | secret-scanning | code-scanning
#   <message> — gh's stderr plus the response body of the failed read.
#   Echo `none` when the error means the repo has no alerts of that kind (the
#   feature is disabled, or code scanning has no analysis), else `error`. The
#   match is case-insensitive and scoped to the kind, so a disabled-feature
#   message from one endpoint can never zero another.
health_alert_error_kind() {
  local kind="$1" msg
  msg=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')
  case "$kind" in
    dependabot)
      case "$msg" in
        *"dependabot alerts are disabled"*) echo "none"; return ;;
      esac ;;
    secret-scanning)
      case "$msg" in
        *"secret scanning is disabled"*) echo "none"; return ;;
      esac ;;
    code-scanning)
      case "$msg" in
        *"no analysis found"*|*"advanced security must be enabled"*|*"code scanning is not enabled"*)
          echo "none"; return ;;
      esac ;;
  esac
  echo "error"
}

# health_alert_page_count <paginated_json>
#   `gh api --paginate` prints one JSON array per page. Echo the total number of
#   alerts across all pages (0 for empty output). Return 1 when any page is not
#   an array (an error object, truncated JSON), so the caller records unknown.
health_alert_page_count() {
  printf '%s' "$1" | jq -se 'if all(.[]; type == "array") then (map(length) | add // 0) else error("not an alert list") end' 2>/dev/null
}

# health_alert_count <owner/repo> <kind>
#   Read every page of the repo's open alerts of <kind> and echo the count, or
#   `null` when the read failed for any reason other than the "no alerts" errors
#   health_alert_error_kind accepts. A failure is logged as a workflow warning on
#   stderr. Always returns 0: an unknown count is data, not a job failure.
health_alert_count() {
  local repo="$1" kind="$2" out err rc=0 count
  err=$(mktemp)
  out=$(gh api --paginate "repos/$repo/$kind/alerts?state=open&per_page=100" 2>"$err") || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    rm -f "$err"
    if count=$(health_alert_page_count "$out"); then
      echo "$count"
    else
      echo "::warning::$repo: $kind alerts response is not an alert list — count unknown" >&2
      echo "null"
    fi
    return 0
  fi
  local msg
  msg="$(cat "$err") $out"
  rm -f "$err"
  if [[ "$(health_alert_error_kind "$kind" "$msg")" = "none" ]]; then
    echo "0"
    return 0
  fi
  echo "::warning::$repo: $kind alerts unreadable — count unknown: $(printf '%s' "$msg" | tr '\n' ' ' | cut -c1-200)" >&2
  echo "null"
}

# health_read_warning <owner/repo> <read> <stderr_file>
#   Log gh's error for a failed non-security read as one workflow warning on
#   stderr. The report's `read_errors` names the read; this line says why it
#   failed (token permission, 404, rate limit) (#1828). Always returns 0.
health_read_warning() {
  local msg=""
  [[ -r "$3" ]] && msg=$(tr '\r\n' '  ' < "$3" | cut -c1-200)
  echo "::warning::$1: $2 read failed: ${msg:-no error text from gh}" >&2
}

# health_security_json <dependabot> <secret_scanning> <code_scanning>
#   Each argument is a count or `null` (health_alert_count). Echo the per-repo
#   `security` object (compact): the three counts, a `*_read_error` flag per
#   count, and `unknown_counts` — the names of the counts that are unknown, so a
#   consumer can tell "0 alerts" from "could not read" at a glance.
health_security_json() {
  jq -cn --argjson d "$1" --argjson s "$2" --argjson c "$3" '
    {
      dependabot_open: $d,           dependabot_read_error: ($d == null),
      secret_scanning_open: $s,      secret_scanning_read_error: ($s == null),
      code_scanning_open: $c,        code_scanning_read_error: ($c == null),
      unknown_counts: ([["dependabot", $d], ["secret_scanning", $s], ["code_scanning", $c]]
                       | map(select(.[1] == null) | .[0]))
    }'
}

# health_findings_score <failed_runs> <security_json> <stale_prs> <no_branch_protection>
#   Echo the weighted finding score: failed runs + Dependabot + 5 × secret
#   scanning + 3 × code scanning + stale PRs + 5 when branch protection is
#   missing (<no_branch_protection> is `true` or `false`). An unknown (null)
#   alert count adds nothing here — it is reported through `unknown_counts`
#   instead, never as a clean 0.
health_findings_score() {
  jq -n --argjson failed "$1" --argjson sec "$2" --argjson stale "$3" --argjson nobp "$4" '
    $failed + ($sec.dependabot_open // 0) + 5 * ($sec.secret_scanning_open // 0)
      + 3 * ($sec.code_scanning_open // 0) + $stale + (if $nobp then 5 else 0 end)'
}

# ── Dependabot alerts preflight (#1616) ─────────────────────────────────────
# On 2026-11-27 every repo's Dependabot count was unknown and nothing failed.
# The survey now probes ONE repository's Dependabot alerts before its loop. A
# permission 403 fails the survey, but only after every repo has been read, and
# the failure line reports the per-repository results actually collected — so
# a 403 on the probed repository is never reported as "every repo unknown", and
# can never contradict a count read from another repository.

# health_dependabot_preflight <owner/repo>
#   One read of the repo's open Dependabot alerts. Echo:
#     ok        — the alert list was readable
#     none      — GitHub says Dependabot alerts are disabled for the repo
#     forbidden — HTTP 403 that is not a rate limit: the token lacks
#                 Dependabot alerts read for this repo (an ::error:: naming it
#                 goes to stderr)
#     error     — anything else: rate limit, 404, 5xx (a ::warning:: naming it)
#   Always returns 0: the caller decides whether the job fails.
health_dependabot_preflight() {
  local repo="$1" out err rc=0 msg lower
  err=$(mktemp)
  out=$(gh api "repos/$repo/dependabot/alerts?state=open&per_page=1" 2>"$err") || rc=$?
  msg="$(cat "$err") $out"
  rm -f "$err"
  if [[ "$rc" -eq 0 ]]; then
    echo "ok"
    return 0
  fi
  if [[ "$(health_alert_error_kind dependabot "$msg")" = "none" ]]; then
    echo "none"
    return 0
  fi
  msg=$(printf '%s' "$msg" | tr '\r\n' '  ')
  lower=$(printf '%s' "$msg" | tr '[:upper:]' '[:lower:]')
  # Classify on the full message; truncate only the printed diagnostic.
  local short
  short=$(printf '%s' "$msg" | cut -c1-200)
  if [[ "$lower" == *"http 403"* && "$lower" != *"rate limit"* ]]; then
    echo "::error title=Dependabot alerts preflight::$repo: HTTP 403 reading repos/$repo/dependabot/alerts — the survey token lacks Dependabot alerts read for $repo: $short" >&2
    echo "forbidden"
    return 0
  fi
  echo "::warning::Dependabot alerts preflight: $repo: probe failed (not a permission 403): $short" >&2
  echo "error"
}

# health_dependabot_read_summary <report_json>
#   <report_json> — the survey report ({repos: [{full_name, security}, ...]}).
#   Echo (compact) {scanned, unreadable, readable, unreadable_repos}: the fleet
#   Dependabot read figures, computed from the per-repository results only.
health_dependabot_read_summary() {
  printf '%s' "$1" | jq -c '
    (.repos // []) as $r
    | ($r | map(select(.security.dependabot_read_error == true) | .full_name)) as $bad
    | {scanned: ($r | length), unreadable: ($bad | length),
       readable: (($r | length) - ($bad | length)), unreadable_repos: $bad}'
}

# health_preflight_failure_message <probed_repo> <summary_json>
#   One line for the survey's failure after the preflight got a 403 on
#   <probed_repo>. Every figure in it comes from <summary_json>
#   (health_dependabot_read_summary).
health_preflight_failure_message() {
  jq -rn --arg repo "$1" --argjson s "$2" '
    "Dependabot alerts preflight got HTTP 403 on \($repo): grant the survey token (ORG_SCORECARD_TOKEN) "
    + "Dependabot alerts read and re-run. Collected results: Dependabot counts unreadable in "
    + "\($s.unreadable) of \($s.scanned) scanned repos"
    + (if $s.unreadable > 0 then " (\($s.unreadable_repos | join(", ")))" else "" end)
    + ", readable in \($s.readable)."'
}

# ── Report completeness (#1719) ─────────────────────────────────────────────
# On 2026-12-12 the survey job failed on the preflight 403 but its report did
# not say so: `analyze` saw a failed job and a report with no reason in it. The
# report now carries `partial` and `errors` itself.
#
# A preflight 403 still fails the job (#1616): a token that cannot read
# Dependabot alerts is a configuration error, not noise. Every other read
# failure (rate limit, 404/5xx, one repo's unreadable count) only marks the
# report partial.

# The step that fails the survey on a preflight 403. Keep in sync with the step
# name in compliance-audit-and-improvement.yml (analysis-inputs.bats checks it).
HEALTH_PREFLIGHT_FAIL_STEP="Fail on Dependabot alerts preflight 403"

# health_survey_status <report_json> <preflight> <probed_repo> <failure_message>
#   <preflight>       — health_dependabot_preflight result (ok | none | forbidden
#                       | error), or `skipped` when there was no repo to probe.
#   <failure_message> — health_preflight_failure_message output ('' if none).
#   Echo (compact) {partial, errors}. `partial` is true when any error was
#   recorded. Each error has `source`, `fails_job` and `message`:
#     dependabot_preflight — the probe got `forbidden` (fails_job: true, with
#                            the failing `step`) or `error`; has repo, result.
#     security_alert_reads — repos whose alert counts are unknown (null), with
#                            the unknown counts per repo.
#     telemetry_reads      — repos where a non-security read (workflow runs,
#                            open PRs, branch protection other than 404,
#                            workflow inventory, issues) failed; per-repo
#                            `read_errors` lists which.
health_survey_status() {
  printf '%s' "$1" | jq -c --arg probe "$2" --arg repo "$3" --arg msg "$4" \
    --arg step "$HEALTH_PREFLIGHT_FAIL_STEP" '
    ([(.repos // [])[]
      | select((.security.unknown_counts // []) | length > 0)
      | {repo: .full_name, unknown: .security.unknown_counts}]) as $unknown
    | ([(.repos // [])[]
      | select((.read_errors // []) | length > 0)
      | {repo: .full_name, failed: .read_errors}]) as $reads
    | ([ if $probe == "forbidden" then
           {source: "dependabot_preflight", repo: $repo, result: $probe,
            fails_job: true, step: $step,
            message: (if $msg != "" then $msg
                      else "Dependabot alerts preflight got HTTP 403 on \($repo)" end)}
         elif $probe == "error" then
           {source: "dependabot_preflight", repo: $repo, result: $probe,
            fails_job: false,
            message: "Dependabot alerts preflight on \($repo) failed (not a permission 403; cause not determined — e.g. rate limit, 404, 5xx or a transport/TLS failure); see the job log"}
         else empty end,
         if ($unknown | length) > 0 then
           {source: "security_alert_reads", fails_job: false,
            message: "Security alert counts unreadable (null, not 0) in \($unknown | length) of \((.repos // []) | length) scanned repos",
            repos: $unknown}
         else empty end,
         if ($reads | length) > 0 then
           {source: "telemetry_reads", fails_job: false,
            message: "Telemetry reads failed (reported as empty/zero/not configured, not as clean) in \($reads | length) of \((.repos // []) | length) scanned repos",
            repos: $reads}
         else empty end ]) as $errors
    | {partial: (($errors | length) > 0), errors: $errors}'
}

# ── Branch protection: classic + effective rules (#1720) ────────────────────
# The survey read classic protection on `main` only, so a default branch
# protected by an org or repo ruleset was reported "not configured" and scored
# +5. It now also reads the branch's effective rules
# (GET /repos/{repo}/rules/branches/{branch}). A rules read that fails while no
# classic protection is found is UNKNOWN, never "not configured".

# health_branch_protection_json <classic_json> <rules_json>
#   <classic_json> — the classic protection object, or "" when the read failed
#                    (404 "Branch not protected" included).
#   <rules_json>   — the effective-rules array, or "" when the read failed.
#   <classic_status> — optional: `error` when the classic read failed for any
#                    reason other than 404; anything else means absent/ok.
#   Echo (compact) one object:
#     configured             — true | false | null (unknown)
#     sources                — subset of ["classic","ruleset"]
#     required_status_checks — union of classic contexts and ruleset checks
#     required_reviews       — classic PR reviews or a `pull_request` rule
#     enforce_admins         — classic `enforce_admins.enabled` (false kept),
#                              or null when classic is absent
#     rules_unreadable       — true when the effective-rules read failed, so the
#                              ruleset requirements shown are incomplete
#     classic_unreadable     — true when the classic read failed with anything
#                              other than a confirmed 404 (<classic_status>
#                              `error`); only confirmed absence may yield
#                              configured:false
#     rule_types             — sorted unique ruleset rule types
#   plus `error` — "not configured" when configured is false, "unreadable"
#   when it is null.
health_branch_protection_json() {
  local classic="${1:-null}" rules="${2:-null}" cstatus="${3:-}"
  # Classic read outcome: absent (confirmed 404 or no body), error (any other
  # failure). Default: an empty body is confirmed absence.
  [[ "$cstatus" == "error" ]] || cstatus=absent
  # A body that is not JSON (truncated, HTML) is treated as a failed read.
  # A malformed classic body is an unreadable read, not confirmed absence.
  jq . >/dev/null 2>&1 <<< "$classic" || { classic=null; cstatus=error; }
  jq . >/dev/null 2>&1 <<< "$rules" || rules=null
  jq -cn --argjson c "$classic" --argjson r "$rules" --arg cs "$cstatus" '
    (if ($c | type) == "object" and ($c | has("message") | not) then $c else null end) as $c
    | (if ($r | type) == "array" then $r else null end) as $r
    | (($r // []) | length > 0) as $has_rules
    | ($c == null and $cs == "error") as $classic_unreadable
    | ([if $c != null then "classic" else empty end,
        if $has_rules then "ruleset" else empty end]) as $sources
    | if ($sources | length) > 0 then
        {configured: true, sources: $sources,
         required_status_checks: ((($c.required_status_checks.contexts // [])
            + [($r // [])[] | select(.type == "required_status_checks")
               | .parameters.required_status_checks[]?.context])
            | unique),
         required_reviews: (($c.required_pull_request_reviews != null)
            or any(($r // [])[]; .type == "pull_request")),
         enforce_admins: (($c.enforce_admins) as $e
            | if ($e | type) == "object" then
                (if ($e.enabled | type) == "boolean" then $e.enabled else null end)
              elif ($e | type) == "boolean" then $e
              else null end),
         rules_unreadable: ($r == null),
         classic_unreadable: $classic_unreadable,
         rule_types: ([($r // [])[].type] | unique)}
      elif $classic_unreadable then {configured: null, error: "unreadable", classic_unreadable: true}
      elif ($c == null and $r == null) then {configured: null, error: "unreadable"}
      elif ($c != null and $r == null) then {configured: null, error: "unreadable"}
      else {configured: false, error: "not configured"}
      end'
}

# health_branch_protection <owner/repo> <branch>
#   Read the branch's classic protection and effective rules and echo
#   health_branch_protection_json. Always returns 0.
health_branch_protection() {
  local repo="$1" branch="$2" classic="" rules="" cerr cstatus=absent enc
  # Percent-encode the branch so names with slashes (e.g. release/v1) form a valid path.
  enc=$(jq -rn --arg b "$branch" '$b | @uri')
  cerr=$(mktemp)
  if ! classic=$(gh api "repos/$repo/branches/$enc/protection" 2>"$cerr"); then
    # Only a confirmed 404 ("Branch not protected") is absence; 403/5xx/other is unknown.
    if ! grep -qi 'http 404' "$cerr" && ! grep -qi '"status": *"404"' <<< "$classic"; then
      cstatus=error
    fi
    classic=""
  fi
  rm -f "$cerr"
  # --paginate prints one JSON array per page; merge them so rules past page 1 count.
  rules=$(gh api --paginate "repos/$repo/rules/branches/$enc?per_page=100" 2>/dev/null) || rules=""
  if [[ -n "$rules" ]]; then
    rules=$(jq -se 'if all(.[]; type == "array") then add // [] else error("not a rules list") end' <<< "$rules" 2>/dev/null) || rules=""
  fi
  health_branch_protection_json "$classic" "$rules" "$cstatus"
}

# health_branch_protection_missing <bp_json>
#   Echo `true` only when protection is confirmed absent (configured == false);
#   an unknown (null) result is not scored as missing.
health_branch_protection_missing() {
  printf '%s' "$1" | jq -r '.configured == false'
}
