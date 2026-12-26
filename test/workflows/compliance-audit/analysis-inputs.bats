#!/usr/bin/env bats
# Inputs of the `analyze` job of compliance-audit-and-improvement.yml (#1616).
#
# The 2026-11-27 run analysed without the compliance report and with every
# Dependabot count unknown, and nothing failed. This suite pins the wiring that
# keeps an input from going missing silently:
#   - the compliance-report download is a required step (no continue-on-error);
#   - the health survey report is written whenever the survey produced one,
#     even when the survey job then failed on its Dependabot preflight;
#   - the survey fails, after its outputs are set, when the preflight got a 403.
#   - the survey report carries `partial` / `errors`, so the analysis can name
#     why it is partial without inferring it from the job result (#1719).
# The `analyze` `if:` itself is covered by fleet-pause.bats.
#
# STATIC: it parses the workflow file; it does not prove what a live run does.
#
# Run: bats test/workflows/compliance-audit/analysis-inputs.bats   (needs python3 + PyYAML)

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
WF="${REPO_ROOT}/.github/workflows/compliance-audit-and-improvement.yml"

setup() {
  python3 -c 'import yaml' 2>/dev/null || {
    echo "PyYAML is required: python3 -m pip install -r scripts/feature-ideation-tests-requirements.txt" >&2
    return 1
  }
}

# step <job> <step name> <field> — print a step's field as JSON (`null` when the
# field is absent). Exit 1 when the job or the step does not exist, so a test
# that checks `$status` first fails when the step is deleted or renamed.
step() {
  run python3 - "$WF" "$@" <<'PY'
import json, sys, yaml
wf, job_id, name, field = sys.argv[1:5]
job = (yaml.safe_load(open(wf, encoding="utf-8")).get("jobs") or {}).get(job_id)
if not isinstance(job, dict):
    print(f"no job {job_id}"); sys.exit(1)
match = [s for s in job.get("steps") or [] if s.get("name") == name]
if len(match) != 1:
    print(f"job {job_id} has {len(match)} steps named {name!r}"); sys.exit(1)
print(json.dumps(match[0].get(field)))
PY
}

# step_index <job> <step id> — the 0-based position of the step with that id.
step_index() {
  run python3 - "$WF" "$@" <<'PY'
import sys, yaml
wf, job_id, step_id = sys.argv[1:4]
steps = yaml.safe_load(open(wf, encoding="utf-8"))["jobs"][job_id].get("steps") or []
idx = [i for i, s in enumerate(steps) if s.get("id") == step_id]
if len(idx) != 1:
    print(f"job {job_id} has {len(idx)} steps with id {step_id!r}"); sys.exit(1)
print(idx[0])
PY
}

DOWNLOAD="Download compliance audit report"
SURVEY_REPORT="Write health survey report"
PREFLIGHT_FAIL="Fail on Dependabot alerts preflight 403"

# ── compliance report: a required download ───────────────────────────────────

@test "compliance report: the download step exists and has no continue-on-error" {
  step analyze "$DOWNLOAD" continue-on-error
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "null" ] || { echo "continue-on-error: $output"; return 1; }
}

@test "compliance report: the download fetches the artifact the audit uploads, where the prompt reads it" {
  step analyze "$DOWNLOAD" uses
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == '"actions/download-artifact@'* ]]
  step analyze "$DOWNLOAD" with
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(jq -r .name <<< "$output")" = "compliance-report" ]
  [ "$(jq -r .path <<< "$output")" = '${{ runner.temp }}/compliance-report' ]
  step audit "Upload audit report" with
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(jq -r .name <<< "$output")" = "compliance-report" ]
}

@test "compliance report: the download runs whenever the audit succeeded" {
  step analyze "$DOWNLOAD" if
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "\"needs.audit.result == 'success'\"" ]
}

# ── health survey report: written whenever the survey produced one ───────────

@test "survey report: written when the survey produced a report, even if the job then failed" {
  step analyze "$SURVEY_REPORT" if
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "\"needs.health-survey.outputs.report != ''\"" ]
  step analyze "$SURVEY_REPORT" continue-on-error
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "null" ]
}

# ── Dependabot preflight: the survey fails after its outputs are set ─────────

@test "preflight: collect runs the probe and builds the fleet figures from the per-repo results" {
  step health-survey "Collect runtime health telemetry" run
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  local script
  script="$(jq -r . <<< "$output")"
  grep -q 'health_dependabot_preflight ' <<< "$script"
  grep -q 'health_dependabot_read_summary ' <<< "$script"
  grep -q 'health_preflight_failure_message ' <<< "$script"
  grep -q 'preflight_failure=' <<< "$script"
}

@test "preflight: a separate step after collect fails the survey on a 403" {
  step health-survey "$PREFLIGHT_FAIL" if
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "\"steps.collect.outputs.preflight_failure != ''\"" ]
  step health-survey "$PREFLIGHT_FAIL" continue-on-error
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "null" ]
  step health-survey "$PREFLIGHT_FAIL" run
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  local script
  script="$(jq -r . <<< "$output")"
  grep -q 'exit 1' <<< "$script"
  # The message reaches the script as data, never as ${{ }} inside run:.
  [[ "$script" != *'${{'* ]]
  step health-survey "$PREFLIGHT_FAIL" env
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(jq -r .PREFLIGHT_FAILURE <<< "$output")" = '${{ steps.collect.outputs.preflight_failure }}' ]
  # After collect, so the report output is already set when the job fails.
  step_index health-survey collect
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  local collect_at="$output"
  run python3 -c '
import sys, yaml
steps = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))["jobs"]["health-survey"]["steps"]
print([s.get("name") for s in steps].index(sys.argv[2]))' "$WF" "$PREFLIGHT_FAIL"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" -gt "$collect_at" ]
}

@test "preflight: the survey's outputs come from collect" {
  run python3 -c '
import sys, yaml
print(yaml.safe_load(open(sys.argv[1], encoding="utf-8"))["jobs"]["health-survey"]["outputs"]["report"])' "$WF"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = '${{ steps.collect.outputs.report }}' ]
}

# ── Report completeness: partial / errors in the report itself (#1719) ──────

@test "survey report: collect writes partial and errors into the report" {
  step health-survey "Collect runtime health telemetry" run
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  local script
  script="$(jq -r . <<< "$output")"
  grep -q 'health_survey_status ' <<< "$script"
  grep -q '\.partial' <<< "$script"
  grep -q '\.errors' <<< "$script"
  # The status is merged before the report output is emitted.
  local status_line report_line
  status_line="$(grep -n 'health_survey_status ' <<< "$script" | head -1 | cut -d: -f1)"
  report_line="$(grep -n 'echo "report<<REPORT_EOF"' <<< "$script" | head -1 | cut -d: -f1)"
  [ -n "$status_line" ] && [ -n "$report_line" ] && [ "$status_line" -lt "$report_line" ]
}

@test "survey report: the failing step name recorded in errors matches the workflow" {
  local name
  name="$(bash -c "source '$REPO_ROOT/scripts/lib/health-alerts.sh'; printf '%s' \"\$HEALTH_PREFLIGHT_FAIL_STEP\"")"
  [ "$name" = "$PREFLIGHT_FAIL" ]
  # …and a health-survey step by that name exists.
  step health-survey "$name" run
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "analyze prompt: reads partial and errors from the survey report" {
  step analyze "Run Claude Code for combined analysis" with
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  local prompt
  prompt="$(jq -r .prompt <<< "$output")"
  grep -q '`partial`' <<< "$prompt"
  grep -q '`errors`' <<< "$prompt"
}

# ── branch protection: rulesets count, default branch (#1720) ────────────────

@test "branch protection: collect reads effective rules on the default branch, not classic main only" {
  step health-survey "Collect runtime health telemetry" run
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  local script
  script="$(jq -r . <<< "$output")"
  grep -q 'health_branch_protection "' <<< "$script"
  grep -q 'health_branch_protection_missing ' <<< "$script"
  grep -q 'default_branch' <<< "$script"
  [[ "$script" != *'branches/main/protection'* ]]
}

# ── audit that did not succeed: its report is still read (#1828) ─────────────
# On 2026-12-25 the audit job timed out after its scan had finished. It uploaded
# findings.json, and analyze skipped the download and reported it as missing.

PARTIAL_DOWNLOAD="Download report of an audit that did not succeed"

@test "partial report: downloaded after a failed or cancelled audit, to the path the prompt reads" {
  step analyze "$PARTIAL_DOWNLOAD" if
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "\"needs.audit.result == 'failure' || needs.audit.result == 'cancelled'\"" ]
  # There may be no artifact when the audit died early; the survey is still analysed.
  step analyze "$PARTIAL_DOWNLOAD" continue-on-error
  [ "$output" = "true" ]
  local required
  step analyze "$DOWNLOAD" with
  required="$output"
  step analyze "$PARTIAL_DOWNLOAD" with
  [ "$output" = "$required" ]
}

@test "partial report: the prompt judges completeness by audit-status.json" {
  step analyze "Run Claude Code for combined analysis" with
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  local prompt
  prompt="$(jq -r .prompt <<< "$output")"
  grep -q 'compliance-report/audit-status.json' <<< "$prompt"
  grep -q '`scan_complete: true`' <<< "$prompt"
  grep -q '`scan_complete: false`' <<< "$prompt"
  grep -q '`issue_management`' <<< "$prompt"
}

@test "audit job: the timeout leaves room above the 26-minute runs seen in December 2026" {
  run python3 -c '
import sys, yaml
print(yaml.safe_load(open(sys.argv[1], encoding="utf-8"))["jobs"]["audit"]["timeout-minutes"])' "$WF"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" -ge 45 ]
}

@test "survey: every failed telemetry read logs its error" {
  step health-survey "Collect runtime health telemetry" run
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  local script read
  script="$(jq -r . <<< "$output")"
  for read in workflow_runs open_prs default_branch workflow_inventory open_issues; do
    grep -q "health_read_warning \"\$FULL_REPO\" $read " <<< "$script" || { echo "$read: error not logged"; return 1; }
  done
}
