#!/usr/bin/env bats
# Unit tests for the pure Dependabot merge / approval gates
# (.github/scripts/dependabot/lib/gates.sh).
#
#   #1399 — the merger must not merge unless EVERY check on the head commit
#           concluded success / neutral / skipped (fail closed otherwise).
#   #1400 — approval / merge must not apply to commits that did not come from
#           Dependabot (or the merge App's own branch updates).

load 'helpers/setup'

setup() {
  # shellcheck source=/dev/null
  . "${TT_LIB_DIR}/gates.sh"
}

_ok_nodes() {
  printf '[%s,%s,%s]' \
    "$(tt_check_run "CodeQL" COMPLETED SUCCESS)" \
    "$(tt_check_run "dev-lead / push" COMPLETED SKIPPED)" \
    "$(tt_status "CodeRabbit" SUCCESS)"
}

# ── dependabot_checks_gate (#1399) ──────────────────────────────────────────

@test "checks: all success / skipped / status success passes" {
  run dependabot_checks_gate "$(tt_pr_state "$(_ok_nodes)")" '[]'
  [ "$status" -eq 0 ]
  [[ "$output" == *"all 2 check(s) succeeded"*"(1 agent job(s) not counted)"* ]]
}

@test "checks: neutral conclusion passes" {
  run dependabot_checks_gate "$(tt_pr_state "[$(tt_check_run lint COMPLETED NEUTRAL)]")" '[]'
  [ "$status" -eq 0 ]
}

@test "checks: lowercase REST-style values are accepted" {
  run dependabot_checks_gate "$(tt_pr_state "[$(tt_check_run lint completed success)]")" '[]'
  [ "$status" -eq 0 ]
}

@test "checks: accepts the whole GraphQL response envelope" {
  run dependabot_checks_gate "{\"data\":{\"repository\":{\"pullRequest\":$(tt_pr_state "$(_ok_nodes)")}}}" '[]'
  [ "$status" -eq 0 ]
}

@test "checks: a completed FAILURE blocks (regression #1399)" {
  nodes="[$(tt_check_run CodeQL COMPLETED SUCCESS),$(tt_check_run 'dependency-audit / npm audit' COMPLETED FAILURE)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 1 ]
  [[ "$output" == *"dependency-audit / npm audit (failure)"* ]]
}

@test "checks: every non-success conclusion blocks" {
  for c in FAILURE CANCELLED TIMED_OUT ACTION_REQUIRED STALE STARTUP_FAILURE SOMETHING_NEW; do
    run dependabot_checks_gate "$(tt_pr_state "[$(tt_check_run ci COMPLETED "$c")]")" '[]'
    [ "$status" -eq 1 ] || { echo "conclusion $c did not block"; return 1; }
  done
}

@test "checks: completed with a null conclusion blocks" {
  run dependabot_checks_gate "$(tt_pr_state "[$(tt_check_run ci COMPLETED "")]")" '[]'
  [ "$status" -eq 1 ]
}

@test "checks: pending / queued / in-progress check runs block" {
  for s in QUEUED IN_PROGRESS WAITING PENDING REQUESTED; do
    run dependabot_checks_gate "$(tt_pr_state "[$(tt_check_run ci "$s" "")]")" '[]'
    [ "$status" -eq 1 ] || { echo "status $s did not block"; return 1; }
  done
}

@test "checks: commit status pending / failure / error / expected blocks" {
  for s in PENDING FAILURE ERROR EXPECTED; do
    run dependabot_checks_gate "$(tt_pr_state "[$(tt_status ext "$s")]")" '[]'
    [ "$status" -eq 1 ] || { echo "status context $s did not block"; return 1; }
  done
}

@test "checks: an unknown context type blocks" {
  run dependabot_checks_gate "$(tt_pr_state '[{"__typename":"Mystery","name":"x"}]')" '[]'
  [ "$status" -eq 1 ]
}

@test "checks: no checks reported blocks" {
  run dependabot_checks_gate "$(tt_pr_state '[]')" '[]'
  [ "$status" -eq 1 ]
  [[ "$output" == *"no checks reported"* ]]
}

@test "checks: a second page of checks blocks (cannot verify them all)" {
  run dependabot_checks_gate "$(tt_pr_state "$(_ok_nodes)" MERGEABLE true "$HEAD_SHA" "$HEAD_SHA" true)" '[]'
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot verify"* ]]
}

@test "checks: a rollup for a commit other than the head blocks" {
  run dependabot_checks_gate "$(tt_pr_state "$(_ok_nodes)" MERGEABLE true "$HEAD_SHA" "$OTHER_SHA")" '[]'
  [ "$status" -eq 1 ]
}

@test "checks: head differing from the expected SHA blocks" {
  run dependabot_checks_gate "$(tt_pr_state "$(_ok_nodes)")" '[]' "$OTHER_SHA"
  [ "$status" -eq 1 ]
  [[ "$output" == *"head moved"* ]]
}

@test "checks: head matching the expected SHA passes" {
  run dependabot_checks_gate "$(tt_pr_state "$(_ok_nodes)")" '[]' "$HEAD_SHA"
  [ "$status" -eq 0 ]
}

@test "checks: a required check that never reported blocks" {
  run dependabot_checks_gate "$(tt_pr_state "$(_ok_nodes)")" '["CodeQL","SonarCloud"]'
  [ "$status" -eq 1 ]
  [[ "$output" == *"required check(s) not reported"*"SonarCloud"* ]]
}

@test "checks: a required check is satisfied by a GitHub Actions check run" {
  run dependabot_checks_gate "$(tt_pr_state "$(_ok_nodes)")" '["CodeQL"]'
  [ "$status" -eq 0 ]
}

# A required check counts only as a CheckRun from GitHub Actions: a commit status
# or another app's check with the same name must not satisfy it (#1399 review).
@test "checks: a same-name commit status does not satisfy a required check" {
  nodes="[$(tt_check_run Lint COMPLETED SUCCESS),$(tt_status CodeQL SUCCESS)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '["CodeQL"]'
  [ "$status" -eq 1 ]
  [[ "$output" == *"required check(s) not reported by the required app"*"CodeQL"* ]]
}

@test "checks: a same-name check from another app does not satisfy a required check" {
  nodes="[$(tt_check_run Lint COMPLETED SUCCESS),$(tt_check_run CodeQL COMPLETED SUCCESS some-other-app)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '["CodeQL"]'
  [ "$status" -eq 1 ]
}

@test "checks: a required check run whose app cannot be read does not satisfy it" {
  node=$(jq -cn '{__typename:"CheckRun",name:"CodeQL",status:"COMPLETED",conclusion:"SUCCESS"}')
  nodes="[$(tt_check_run Lint COMPLETED SUCCESS),$node]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '["CodeQL"]'
  [ "$status" -eq 1 ]
}

# A rule that names an app (integration_id) is satisfied only by that app's run;
# a rule that names none falls back to GitHub Actions only (#1399 review).
@test "checks: a required check with an integration_id is satisfied by that app's run" {
  nodes="[$(tt_check_run Lint COMPLETED SUCCESS),$(tt_app_run CodeQL github-advanced-security 57789)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[{"context":"CodeQL","integration_id":57789}]'
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "checks: a required check with an integration_id is not satisfied by another app, Actions included" {
  nodes="[$(tt_check_run Lint COMPLETED SUCCESS),$(tt_app_run CodeQL github-actions 15368)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[{"context":"CodeQL","integration_id":57789}]'
  [ "$status" -eq 1 ]
  nodes="[$(tt_check_run Lint COMPLETED SUCCESS),$(tt_status CodeQL SUCCESS)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[{"context":"CodeQL","integration_id":57789}]'
  [ "$status" -eq 1 ]
}

@test "checks: a required check with an integration_id is not satisfied when the app id cannot be read" {
  nodes="[$(tt_check_run Lint COMPLETED SUCCESS),$(tt_check_run CodeQL COMPLETED SUCCESS github-advanced-security)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[{"context":"CodeQL","integration_id":57789}]'
  [ "$status" -eq 1 ]
}

@test "checks: a required check with no integration_id falls back to GitHub Actions only" {
  nodes="[$(tt_check_run Lint COMPLETED SUCCESS),$(tt_app_run SonarCloud sonarqubecloud 12345)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[{"context":"SonarCloud","integration_id":null}]'
  [ "$status" -eq 1 ]
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[{"context":"SonarCloud"}]'
  [ "$status" -eq 1 ]
}

# CodeQL default setup reports "CodeQL" from github-advanced-security (57789),
# never from Actions, so a rule naming no app is also satisfied by that app.
@test "checks: CodeQL required with no integration_id is satisfied by code scanning's app" {
  nodes="[$(tt_check_run Lint COMPLETED SUCCESS),$(tt_app_run CodeQL github-advanced-security 57789)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[{"context":"CodeQL","integration_id":null}]'
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '["CodeQL"]'
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "checks: CodeQL's default app does not count when the slug or the id differs" {
  nodes="[$(tt_check_run Lint COMPLETED SUCCESS),$(tt_app_run CodeQL github-advanced-security 99999)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '["CodeQL"]'
  [ "$status" -eq 1 ]
  nodes="[$(tt_check_run Lint COMPLETED SUCCESS),$(tt_app_run CodeQL some-other-app 57789)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '["CodeQL"]'
  [ "$status" -eq 1 ]
}

@test "checks: code scanning's app does not satisfy a required check other than CodeQL" {
  nodes="[$(tt_check_run Lint COMPLETED SUCCESS),$(tt_app_run SonarCloud github-advanced-security 57789)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '["SonarCloud"]'
  [ "$status" -eq 1 ]
}

@test "checks: a neutral CodeQL run from code scanning's app passes" {
  node=$(jq -cn '{__typename:"CheckRun",name:"CodeQL",status:"COMPLETED",conclusion:"NEUTRAL",checkSuite:{app:{slug:"github-advanced-security",databaseId:57789}}}')
  nodes="[$(tt_check_run Lint COMPLETED SUCCESS),$node]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '["CodeQL"]'
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "checks: the Actions run satisfies a required check beside a same-name run from another app" {
  nodes="[$(tt_check_run CodeQL COMPLETED SUCCESS),$(tt_check_run CodeQL COMPLETED SUCCESS github-advanced-security)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '["CodeQL"]'
  [ "$status" -eq 0 ]
}

@test "checks: malformed input blocks" {
  run dependabot_checks_gate 'not json' '[]'
  [ "$status" -eq 1 ]
  run dependabot_checks_gate "$(tt_pr_state "$(_ok_nodes)")" 'not json'
  [ "$status" -eq 1 ]
  run dependabot_checks_gate '' '[]'
  [ "$status" -eq 1 ]
}

# ── agent jobs: not counted, and only on an exact match from GitHub Actions ──

@test "checks: a cancelled or failed agent job does not block" {
  local job
  for job in 'dev-lead / dispatch' 'dev-lead / ci-relay' 'pr-auto-review / check-and-dispatch' \
             'pr-review / review' 'review / review'; do
    nodes="[$(tt_check_run CodeQL COMPLETED SUCCESS),$(tt_check_run "$job" COMPLETED CANCELLED),$(tt_check_run 'dev-lead / resume' COMPLETED FAILURE)]"
    run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
    [ "$status" -eq 0 ]
    [[ "$output" == *"all 1 check(s) succeeded"*"(2 agent job(s) not counted)"* ]]
  done
}

@test "checks: a pending agent job does not block" {
  nodes="[$(tt_check_run CodeQL COMPLETED SUCCESS),$(tt_check_run 'dev-lead / dispatch' IN_PROGRESS '')]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 0 ]
}

@test "checks: a similarly named check from GitHub Actions still blocks" {
  local job
  for job in 'dev-lead' 'dev-lead / ' 'dev-leads / dispatch' 'my dev-lead / dispatch' 'dev-lead/dispatch' \
             'pr-auto-review' 'pr-review / lint' 'review / lint' 'review' 'Dev-Lead / dispatch'; do
    nodes="[$(tt_check_run CodeQL COMPLETED SUCCESS),$(tt_check_run "$job" COMPLETED FAILURE)]"
    run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
    [ "$status" -eq 1 ]
  done
}

@test "checks: an agent job name from another app still blocks" {
  nodes="[$(tt_check_run CodeQL COMPLETED SUCCESS),$(tt_check_run 'dev-lead / dispatch' COMPLETED FAILURE some-other-app)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 1 ]
  [[ "$output" == *"dev-lead / dispatch (failure)"* ]]
}

@test "checks: an agent job with no app data still blocks" {
  node=$(jq -cn '{__typename:"CheckRun",name:"dev-lead / dispatch",status:"COMPLETED",conclusion:"FAILURE"}')
  nodes="[$(tt_check_run CodeQL COMPLETED SUCCESS),$node]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 1 ]
}

@test "checks: a commit status named like an agent job still blocks" {
  nodes="[$(tt_check_run CodeQL COMPLETED SUCCESS),$(tt_status 'dev-lead / dispatch' FAILURE)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 1 ]
}

@test "checks: an agent job the rules require is counted" {
  nodes="[$(tt_check_run CodeQL COMPLETED SUCCESS),$(tt_check_run 'dev-lead / dispatch' COMPLETED FAILURE)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '["dev-lead / dispatch"]'
  [ "$status" -eq 1 ]
}

@test "checks: agent jobs alone do not count as checks reported" {
  nodes="[$(tt_check_run 'dev-lead / dispatch' COMPLETED SUCCESS),$(tt_check_run 'pr-auto-review / check-and-dispatch' COMPLETED SKIPPED)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 1 ]
  [[ "$output" == *"no checks reported"* ]]
}

@test "checks: a failing non-agent check still blocks beside an exempt agent job" {
  nodes="[$(tt_check_run 'Secret scan (gitleaks)' COMPLETED FAILURE),$(tt_check_run CodeQL COMPLETED SUCCESS),$(tt_check_run 'dev-lead / dispatch' COMPLETED CANCELLED)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 1 ]
  [[ "$output" == *"1 check(s) not successful"*"gitleaks"* ]]
}

# ── superseded check runs (#1399 review) ─────────────────────────────────────

@test "checks: a cancelled run superseded by a later successful run of the same check passes" {
  nodes="[$(tt_run 101 guard COMPLETED CANCELLED),$(tt_run 102 guard COMPLETED SUCCESS),$(tt_run 103 CodeQL COMPLETED SUCCESS)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "checks: a later failing run of the same check still blocks" {
  nodes="[$(tt_run 101 guard COMPLETED SUCCESS),$(tt_run 102 guard COMPLETED FAILURE)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 1 ]
}

@test "checks: a later pending run of the same check still blocks" {
  nodes="[$(tt_run 101 guard COMPLETED SUCCESS),$(tt_run 102 guard IN_PROGRESS '')]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 1 ]
}

@test "checks: the newest run wins by databaseId, not by order in the response" {
  nodes="[$(tt_run 102 guard COMPLETED SUCCESS),$(tt_run 101 guard COMPLETED CANCELLED)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 0 ]
  nodes="[$(tt_run 102 guard COMPLETED FAILURE),$(tt_run 101 guard COMPLETED SUCCESS)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 1 ]
}

@test "checks: the same job name in two workflows is two checks" {
  nodes="[$(tt_run 101 'Lint and bats' COMPLETED FAILURE 1),$(tt_run 102 'Lint and bats' COMPLETED SUCCESS 2)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 1 ]
}

@test "checks: runs without a databaseId are never collapsed" {
  nodes="[$(tt_check_run guard COMPLETED CANCELLED),$(tt_check_run guard COMPLETED SUCCESS)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 1 ]
}

# A run is collapsed only when its whole key can be read: two runs whose app,
# workflow or event is missing could be different checks, so both count
# (#1421 review: the collapse must fail closed).
_run_with() { # ID NAME CONCLUSION JQ_EDIT
  tt_run "$1" "$2" COMPLETED "$3" | jq -c "$4"
}

@test "checks: runs whose workflow cannot be read are never collapsed" {
  nodes="[$(_run_with 101 build FAILURE '.checkSuite.workflowRun.workflow = null'),$(_run_with 102 build SUCCESS '.checkSuite.workflowRun.workflow = null')]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 1 ]
  [[ "$output" == *"build (failure)"* ]]
}

@test "checks: runs with no workflow run (another app's checks) are never collapsed" {
  nodes="[$(_run_with 101 scan FAILURE '.checkSuite = {app:{slug:"other-ci"}}'),$(_run_with 102 scan SUCCESS '.checkSuite = {app:{slug:"other-ci"}}')]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 1 ]
}

@test "checks: runs whose event or app cannot be read are never collapsed" {
  nodes="[$(_run_with 101 build FAILURE '.checkSuite.workflowRun.event = null'),$(_run_with 102 build SUCCESS '.checkSuite.workflowRun.event = null')]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 1 ]
  nodes="[$(_run_with 101 build FAILURE '.checkSuite.app = null'),$(_run_with 102 build SUCCESS '.checkSuite.app = null')]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 1 ]
}

@test "checks: a newer run that was skipped does not hide an older failure" {
  nodes="[$(tt_run 101 build COMPLETED FAILURE),$(tt_run 102 build COMPLETED SKIPPED)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 1 ]
  [[ "$output" == *"build (failure)"* ]]
  nodes="[$(tt_run 101 build COMPLETED FAILURE),$(tt_run 102 build COMPLETED NEUTRAL)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 1 ]
}

@test "checks: two runs sharing the newest databaseId both count" {
  nodes="[$(tt_run 102 build COMPLETED FAILURE),$(tt_run 102 build COMPLETED SUCCESS)]"
  run dependabot_checks_gate "$(tt_pr_state "$nodes")" '[]'
  [ "$status" -eq 1 ]
}

# ── dependabot_provenance_gate (#1400) ──────────────────────────────────────

_dep_commit() { tt_commit "$1" 'dependabot[bot]' web-flow true 1; }

@test "provenance: a single verified Dependabot commit passes" {
  commits="[$(_dep_commit "$HEAD_SHA")]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 1)" "$commits" ""
  [ "$status" -eq 0 ]
}

@test "provenance: committer dependabot[bot] is also accepted" {
  commits="[$(tt_commit "$HEAD_SHA" 'dependabot[bot]' 'dependabot[bot]' true 1)]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 1)" "$commits" ""
  [ "$status" -eq 0 ]
}

@test "provenance: Dependabot commit + the App's update-branch merge passes" {
  commits="[$(_dep_commit "$DEP_SHA"),$(tt_commit "$HEAD_SHA" "$APP_LOGIN_FIXTURE" web-flow true 2)]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 2)" "$commits" "$APP_LOGIN_FIXTURE" "$HEAD_SHA"
  [ "$status" -eq 0 ]
}

@test "provenance: paginated (slurped) commit pages are flattened" {
  pages="[[$(_dep_commit "$DEP_SHA")],[$(tt_commit "$HEAD_SHA" "$APP_LOGIN_FIXTURE" web-flow true 2)]]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 2)" "$pages" "$APP_LOGIN_FIXTURE"
  [ "$status" -eq 0 ]
}

@test "provenance: a later commit pushed by someone else blocks (regression #1400)" {
  commits="[$(_dep_commit "$DEP_SHA"),$(tt_commit "$HEAD_SHA" mallory mallory true 1)]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 2)" "$commits" "$APP_LOGIN_FIXTURE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not from Dependabot"*"author mallory"* ]]
}

@test "provenance: a web-UI commit by a person (committer web-flow) blocks" {
  commits="[$(_dep_commit "$DEP_SHA"),$(tt_commit "$HEAD_SHA" alice web-flow true 1)]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 2)" "$commits" "$APP_LOGIN_FIXTURE"
  [ "$status" -eq 1 ]
}

@test "provenance: a Dependabot-attributed commit without a verified signature blocks" {
  commits="[$(_dep_commit "$DEP_SHA"),$(tt_commit "$HEAD_SHA" 'dependabot[bot]' web-flow false 1)]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 2)" "$commits" ""
  [ "$status" -eq 1 ]
  [[ "$output" == *"unverified"* ]]
}

@test "provenance: a Dependabot-attributed commit committed by someone else blocks" {
  commits="[$(_dep_commit "$DEP_SHA"),$(tt_commit "$HEAD_SHA" 'dependabot[bot]' mallory true 1)]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 2)" "$commits" ""
  [ "$status" -eq 1 ]
}

@test "provenance: an App commit that is not a merge blocks" {
  commits="[$(_dep_commit "$DEP_SHA"),$(tt_commit "$HEAD_SHA" "$APP_LOGIN_FIXTURE" web-flow true 1)]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 2)" "$commits" "$APP_LOGIN_FIXTURE"
  [ "$status" -eq 1 ]
}

@test "provenance: an App merge commit blocks when no trusted login is given" {
  commits="[$(_dep_commit "$DEP_SHA"),$(tt_commit "$HEAD_SHA" "$APP_LOGIN_FIXTURE" web-flow true 2)]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 2)" "$commits" ""
  [ "$status" -eq 1 ]
}

@test "provenance: a merge commit by another bot blocks" {
  commits="[$(_dep_commit "$DEP_SHA"),$(tt_commit "$HEAD_SHA" 'other-app[bot]' web-flow true 2)]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 2)" "$commits" "$APP_LOGIN_FIXTURE"
  [ "$status" -eq 1 ]
}

@test "provenance: a commit with no linked author account blocks" {
  commits="[$(_dep_commit "$DEP_SHA"),$(tt_commit "$HEAD_SHA" '' web-flow true 1)]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 2)" "$commits" ""
  [ "$status" -eq 1 ]
}

@test "provenance: only App merge commits (no Dependabot commit) blocks" {
  commits="[$(tt_commit "$HEAD_SHA" "$APP_LOGIN_FIXTURE" web-flow true 2)]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 1)" "$commits" "$APP_LOGIN_FIXTURE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no Dependabot commit"* ]]
}

@test "provenance: an incomplete commit list (fewer than the PR's count) is unreadable, not a verdict" {
  commits="[$(_dep_commit "$HEAD_SHA")]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 251)" "$commits" ""
  [ "$status" -eq 2 ]
  [[ "$output" == *"cannot verify them all"* ]]
}

@test "provenance: head not in the commit list is unreadable, not a verdict" {
  commits="[$(_dep_commit "$DEP_SHA")]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 1)" "$commits" ""
  [ "$status" -eq 2 ]
}

@test "provenance: head differing from the expected SHA blocks" {
  commits="[$(_dep_commit "$HEAD_SHA")]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 1)" "$commits" "" "$OTHER_SHA"
  [ "$status" -eq 1 ]
  [[ "$output" == *"head moved"* ]]
}

@test "provenance: empty or malformed input is unreadable, not a verdict" {
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 0)" '[]' ""
  [ "$status" -eq 2 ]
  run dependabot_provenance_gate 'nope' '[]' ""
  [ "$status" -eq 2 ]
  run dependabot_provenance_gate "$(tt_pr_rest)" 'nope' ""
  [ "$status" -eq 2 ]
}

@test "provenance: a foreign commit is still a verdict (1)" {
  commits="[$(_dep_commit "$DEP_SHA"),$(tt_commit "$HEAD_SHA" mallory mallory true 1)]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 2)" "$commits" ""
  [ "$status" -eq 1 ]
}

# Sandbox evidence (combsmith/software-factory-canary, 2026-11-03): commits made
# through the Contents or Git Data API with Dependabot's noreply email are
# attributed to dependabot[bot] by GitHub, but are unsigned. Only the
# verified-signature requirement refuses them. The same holds for a workflow
# GITHUB_TOKEN (run 41754805617): GitHub signs its commits only when the author
# is not overridden, and then attributes them to github-actions[bot].
@test "provenance: forged Dependabot author via the Contents API (committer is the pusher, unsigned) blocks" {
  commits="[$(tt_commit "$HEAD_SHA" 'dependabot[bot]' don-petry false 1)]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 1)" "$commits" ""
  [ "$status" -eq 1 ]
  [[ "$output" == *"not from Dependabot"*"unverified"* ]]
}

@test "provenance: forged Dependabot author and committer via the Git Data API (unsigned) blocks" {
  commits="[$(tt_commit "$HEAD_SHA" 'dependabot[bot]' 'dependabot[bot]' false 1)]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 1)" "$commits" ""
  [ "$status" -eq 1 ]
  [[ "$output" == *"not from Dependabot"*"unverified"* ]]
}

@test "provenance: forged Dependabot author via the Contents API with GITHUB_TOKEN (committer github-actions[bot], unsigned) blocks" {
  commits="[$(tt_commit "$HEAD_SHA" 'dependabot[bot]' 'github-actions[bot]' false 1)]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 1)" "$commits" ""
  [ "$status" -eq 1 ]
  [[ "$output" == *"not from Dependabot"*"unverified"* ]]
}

@test "provenance: a signed GITHUB_TOKEN commit (author github-actions[bot], committer web-flow) blocks" {
  commits="[$(tt_commit "$HEAD_SHA" 'github-actions[bot]' web-flow true 1)]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 1)" "$commits" ""
  [ "$status" -eq 1 ]
  [[ "$output" == *"not from Dependabot"* ]]
}

@test "provenance: a forged unsigned commit on top of a genuine one blocks" {
  commits="[$(tt_commit "$DEP_SHA" 'dependabot[bot]' web-flow true 1),$(tt_commit "$HEAD_SHA" 'dependabot[bot]' 'dependabot[bot]' false 1)]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 2)" "$commits" ""
  [ "$status" -eq 1 ]
}

@test "provenance: a long commit list (beyond the argv size limit) is evaluated" {
  local i commits="" pad
  pad=$(printf 'x%.0s' $(seq 1 3000))
  for i in $(seq 1 99); do
    commits+="$(tt_commit "$(printf '%040d' "$i")" 'dependabot[bot]' web-flow true 1 | jq -c --arg p "$pad" '.commit.message = $p'),"
  done
  commits="[${commits}$(_dep_commit "$HEAD_SHA")]"
  run dependabot_provenance_gate "$(tt_pr_rest "$HEAD_SHA" 100)" "$commits" ""
  [ "$status" -eq 0 ]
}

# ── dependabot_required_contexts ────────────────────────────────────────────

@test "required: collects unique required check names across rulesets and pages" {
  rules='[[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"CodeQL"},{"context":"SonarCloud"}]}},{"type":"pull_request","parameters":{}}],[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"CodeQL","integration_id":1}]}}]]'
  run dependabot_required_contexts "$rules"
  [ "$status" -eq 0 ]
  [ "$output" = '[{"context":"CodeQL","integration_id":null},{"context":"CodeQL","integration_id":1},{"context":"SonarCloud","integration_id":null}]' ]
}

@test "required: no rules yields an empty list" {
  run dependabot_required_contexts '[]'
  [ "$status" -eq 0 ]
  [ "$output" = '[]' ]
}

@test "required: a non-array response fails" {
  run dependabot_required_contexts '{"message":"Not Found"}'
  [ "$status" -eq 1 ]
  run dependabot_required_contexts 'garbage'
  [ "$status" -eq 1 ]
}

# ── dependabot_squash_body (#1572) ──────────────────────────────────────────
# Once a repo squashes with the pull request body (#1568), a Dependabot merge
# would copy upstream release notes into main. The body is fixed instead.

@test "squash body: a bump title gives package, versions and the link (#1572)" {
  run dependabot_squash_body 'chore(deps): Bump SonarSource/sonarqube-scan-action from 8.4.1 to 8.5.0' 'https://github.com/combsmith/.github/pull/1554'
  [ "$status" -eq 0 ]
  [ "$output" = $'Bumps SonarSource/sonarqube-scan-action from 8.4.1 to 8.5.0.\n\nhttps://github.com/combsmith/.github/pull/1554' ]
}

@test "squash body: a lower-case bump with a directory suffix keeps only the package and versions (#1572)" {
  run dependabot_squash_body 'build(deps-dev): bump @types/node from 22.1.0 to 22.2.0 in /web' 'https://github.com/o/r/pull/9'
  [ "$output" = $'Bumps @types/node from 22.1.0 to 22.2.0.\n\nhttps://github.com/o/r/pull/9' ]
}

@test "squash body: backticked digests are read without the backticks (#1572)" {
  run dependabot_squash_body 'Bump python from `f6fe8f2` to `7ac9a3b` in /docker' 'https://github.com/o/r/pull/9'
  [ "$output" = $'Bumps python from f6fe8f2 to 7ac9a3b.\n\nhttps://github.com/o/r/pull/9' ]
}

@test "squash body: a Maven group:artifact name is kept (#1572)" {
  run dependabot_squash_body 'Bump org.slf4j:slf4j-api from 2.0.16 to 2.0.17' 'https://github.com/o/r/pull/9'
  [ "$output" = $'Bumps org.slf4j:slf4j-api from 2.0.16 to 2.0.17.\n\nhttps://github.com/o/r/pull/9' ]
}

@test "squash body: a grouped update gives the generic line (#1572)" {
  run dependabot_squash_body 'Bump the npm_and_yarn group across 1 directory with 3 updates' 'https://github.com/o/r/pull/9'
  [ "$output" = $'Dependency update by Dependabot.\n\nhttps://github.com/o/r/pull/9' ]
}

@test "squash body: tokens with shell or markdown characters are not copied (#1572)" {
  run dependabot_squash_body 'Bump $(id) from 1.0 to 2.0' 'https://github.com/o/r/pull/9'
  [[ "$output" == "Dependency update by Dependabot."* ]]
  run dependabot_squash_body 'Bump lib from 1.0 to 2.0<!--x-->' 'https://github.com/o/r/pull/9'
  [[ "$output" == "Dependency update by Dependabot."* ]]
  [[ "$output" != *'$(id)'* && "$output" != *'<!--'* ]]
}

@test "squash body: a link that is not a github.com pull request is dropped (#1572)" {
  run dependabot_squash_body 'Bump lib from 1.0 to 2.0' 'https://evil.example/pull/9'
  [ "$output" = 'Bumps lib from 1.0 to 2.0.' ]
  run dependabot_squash_body 'Bump lib from 1.0 to 2.0' ''
  [ "$output" = 'Bumps lib from 1.0 to 2.0.' ]
}

@test "squash body: an empty title still prints a body (#1572)" {
  run dependabot_squash_body '' ''
  [ "$status" -eq 0 ]
  [ "$output" = 'Dependency update by Dependabot.' ]
}

# ── dependabot_rebase_plan (merge-queue ADR §4.3) ───────────────────────────

@test "plan: a queue and not yet queued → enqueue, behind or not" {
  run dependabot_rebase_plan true false 0
  [ "$output" = "enqueue" ]
  run dependabot_rebase_plan true false 7
  [ "$output" = "enqueue" ]
}

@test "plan: already in the queue → queued" {
  run dependabot_rebase_plan true true 3
  [ "$output" = "queued" ]
}

@test "plan: no queue → update when behind, merge when up to date (unchanged)" {
  run dependabot_rebase_plan false false 2
  [ "$output" = "update" ]
  run dependabot_rebase_plan false false 0
  [ "$output" = "merge" ]
}

@test "plan: unreadable queue state or a malformed count → unknown (fail closed)" {
  run dependabot_rebase_plan unknown false 0
  [ "$output" = "unknown" ]
  run dependabot_rebase_plan "" "" 0
  [ "$output" = "unknown" ]
  run dependabot_rebase_plan false false "x"
  [ "$output" = "unknown" ]
  run dependabot_rebase_plan true maybe 0
  [ "$output" = "unknown" ]
}

# ── dependabot_update_gate (which updates automation may merge) ─────────────

NPM_REF="dependabot/npm_and_yarn/foo-2.0.0"
ACTIONS_REF="dependabot/github_actions/actions/checkout-8"

# _update_gate REF MESSAGE — the gate on a PR with one Dependabot commit.
_update_gate() {
  run dependabot_update_gate "$1" "[$(tt_commit "$HEAD_SHA" 'dependabot[bot]' web-flow true 1 "$2")]"
}

# _group_message ENTRY... — a grouped update; ENTRY is "NAME FROM TO [UPDATE_TYPE]".
#   FROM "-" leaves the old version out, as Dependabot does for an added package.
_group_message() {
  local e name from to type lines="" yaml=""
  for e in "$@"; do
    read -r name from to type <<<"$e"
    if [ "$from" = "-" ]; then lines+="Updates \`${name}\` to ${to}"$'\n\n'
    else lines+="Updates \`${name}\` from ${from} to ${to}"$'\n\n'; fi
    yaml+="- dependency-name: \"${name}\""$'\n'"  dependency-version: ${to}"$'\n'"  dependency-type: indirect"$'\n'
    if [ -n "$type" ]; then yaml+="  update-type: version-update:semver-${type}"$'\n'; fi
    yaml+="  dependency-group: all"$'\n'
  done
  printf 'chore(deps): bump the all group\n\nBumps the all group with %s updates:\n\n%s---\nupdated-dependencies:\n%s...\n\nSigned-off-by: x' "$#" "$lines" "$yaml"
}

@test "update: patch and minor app updates are eligible, direct or indirect" {
  local type
  for type in direct:production direct:development indirect; do
    _update_gate "$NPM_REF" "$(tt_dep_message 1.2.3 1.2.4 foo "$type")"
    [ "$status" -eq 0 ] || { echo "patch $type: $output"; return 1; }
    _update_gate "$NPM_REF" "$(tt_dep_message 1.2.3 1.3.0 foo "$type")"
    [ "$status" -eq 0 ] || { echo "minor $type: $output"; return 1; }
    _update_gate "$NPM_REF" "$(tt_dep_message 1.2.3 1.3.0 foo "$type" minor)"
    [ "$status" -eq 0 ] || { echo "typed minor $type: $output"; return 1; }
  done
}

@test "update: a major app update needs a person, direct or indirect" {
  local type
  for type in direct:production direct:development indirect; do
    _update_gate "$NPM_REF" "$(tt_dep_message 1.2.3 2.0.0 foo "$type")"
    [ "$status" -eq 1 ] || { echo "$type: $output"; return 1; }
    [[ "$output" == *"major update of foo"* ]]
    _update_gate "$NPM_REF" "$(tt_dep_message 1.2.3 2.0.0 foo "$type" major)"
    [ "$status" -eq 1 ] || { echo "typed $type: $output"; return 1; }
  done
}

@test "update: every ecosystem except GitHub Actions holds a major" {
  local eco
  for eco in npm_and_yarn pip go_modules cargo docker terraform bundler some_new_one; do
    _update_gate "dependabot/${eco}/foo-2.0.0" "$(tt_dep_message 1.2.3 2.0.0 foo indirect)"
    [ "$status" -eq 1 ] || { echo "$eco: $output"; return 1; }
  done
}

@test "update: GitHub Actions updates of any size are eligible" {
  _update_gate "$ACTIONS_REF" "$(tt_dep_message 7 8 actions/checkout direct:production major)"
  [ "$status" -eq 0 ]
  _update_gate "$ACTIONS_REF" "$(tt_dep_message 7.0.0 7.0.1 actions/checkout direct:production patch)"
  [ "$status" -eq 0 ]
  _update_gate "$ACTIONS_REF" "$(_group_message "a/b 1.0.0 2.0.0 major" "c/d 1.0.0 1.0.1 patch")"
  [ "$status" -eq 0 ]
  # A custom branch separator.
  _update_gate "dependabot-github_actions-actions-checkout-8" "$(tt_dep_message 7 8 actions/checkout)"
  [ "$status" -eq 0 ]
}

@test "update: the ecosystem comes from the branch's own segment, not from a package name" {
  _update_gate "dependabot/npm_and_yarn/github_actions/x-2.0.0" "$(tt_dep_message 1.0.0 2.0.0 github_actions/x)"
  [ "$status" -eq 1 ]
  _update_gate "dependabot/github_actions_tools/x-2.0.0" "$(tt_dep_message 1.0.0 2.0.0 x)"
  [ "$status" -eq 1 ]
  _update_gate "" "$(tt_dep_message 1.0.0 2.0.0 x)"
  [ "$status" -eq 1 ]
}

@test "update: one major in a group makes the whole PR ineligible" {
  _update_gate "$NPM_REF" "$(_group_message "a 1.0.0 1.0.1" "@b/c 1.9.0 2.0.0" "d 3.1.0 3.2.0")"
  [ "$status" -eq 1 ]
  [[ "$output" == *"@b/c"* ]]
  _update_gate "$NPM_REF" "$(_group_message "a 1.0.0 1.0.1 patch" "b 1.9.0 2.0.0 major")"
  [ "$status" -eq 1 ]
  # The versions decide even when the metadata calls it minor.
  _update_gate "$NPM_REF" "$(_group_message "a 1.0.0 1.0.1 patch" "b 1.9.0 2.0.0 minor")"
  [ "$status" -eq 1 ]
}

@test "update: a group of patches and minors is eligible" {
  _update_gate "$NPM_REF" "$(_group_message "a 1.0.0 1.0.1" "@b/c 1.9.0 1.10.0" "d 3.1.0 3.2.0 minor")"
  [ "$status" -eq 0 ]
}

@test "update: one dependency of unknown size makes the whole group ineligible" {
  _update_gate "$NPM_REF" "$(_group_message "a 1.0.0 1.0.1 patch" "b - 2.0.0")"
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot tell"*"b"* ]]
  # The same package twice, with only one old version given.
  _update_gate "$NPM_REF" "$(_group_message "b 1.0.0 1.0.1" "b - 1.0.1")"
  [ "$status" -eq 1 ]
}

@test "update: versions that do not compare are ineligible" {
  local pair
  for pair in "1.2.3 1.2.3" "9c346e4 d75cdd7" "\`1234567\` \`1234568\`" "latest 2.0.0" "1.2.3 main"; do
    _update_gate "$NPM_REF" "$(tt_dep_message "${pair% *}" "${pair#* }")"
    [ "$status" -eq 1 ] || { echo "$pair: $output"; return 1; }
  done
  # Forms Dependabot does use and that do compare.
  for pair in "1.24-alpine 1.27-alpine" "v1.2.3 v1.3.0" "2026.6.17 2026.10.19" "0.23 0.23.1" "9.1 9.10"; do
    _update_gate "$NPM_REF" "$(tt_dep_message "${pair% *}" "${pair#* }")"
    [ "$status" -eq 0 ] || { echo "$pair: $output"; return 1; }
  done
}

@test "update: a version that disagrees with the metadata is ineligible" {
  _update_gate "$NPM_REF" "$(tt_dep_message 1.2.3 1.2.4 | sed 's/dependency-version: 1.2.4/dependency-version: 2.0.0/')"
  [ "$status" -eq 1 ]
}

@test "update: an update type it does not know is ineligible" {
  _update_gate "$NPM_REF" "$(tt_dep_message 1.2.3 1.2.4 foo indirect enormous)"
  [ "$status" -eq 1 ]
}

@test "update: missing or unparseable metadata is ineligible, GitHub Actions too" {
  local ref msg
  for ref in "$NPM_REF" "$ACTIONS_REF"; do
    for msg in "" "Bumps foo from 1.0.0 to 1.0.1." \
      $'Bumps foo from 1.0.0 to 1.0.1.\n\n---\nupdated-dependencies:\n...' \
      $'Bumps foo from 1.0.0 to 1.0.1.\n\n---\nupdated-dependencies:\n- dependency-name: foo\n' \
      $'Bumps foo from 1.0.0 to 1.0.1.\n\n---\nupdated-dependencies:\n- dependency-name:\n...' \
      $'Bumps foo from 1.0.0 to 1.0.1.\n\n---\nupdated-dependencies:\n  dependency-name: foo\n...' \
      $'Bumps foo from 1.0.0 to 1.0.1.\n\n---\nupdated-dependencies: [{{\n...' \
      $'Bumps foo from 1.0.0 to 1.0.1.\n\n---\nsomething-else:\n- dependency-name: foo\n...'; do
      _update_gate "$ref" "$msg"
      [ "$status" -eq 1 ] || { echo "$ref accepted: $msg"; return 1; }
    done
  done
}

@test "update: malformed or empty commit input is ineligible" {
  local input
  for input in "" "not json" "{}" "[]" "[null]" '[{"author":{"login":"dependabot[bot]"}}]'; do
    run dependabot_update_gate "$ACTIONS_REF" "$input"
    [ "$status" -eq 1 ] || { echo "accepted: $input"; return 1; }
    [ -n "$output" ]
  done
}

@test "update: every Dependabot commit must be eligible; branch updates are not judged" {
  local patch major merge
  patch=$(tt_commit "$DEP_SHA" 'dependabot[bot]' web-flow true 1)
  major=$(tt_commit "$HEAD_SHA" 'dependabot[bot]' web-flow true 1 "$(tt_dep_message 1.0.0 2.0.0)")
  merge=$(tt_commit "$HEAD_SHA" "$APP_LOGIN_FIXTURE" web-flow true 2 "Merge branch 'main' into x")
  run dependabot_update_gate "$NPM_REF" "[[${patch}],[${merge}]]"
  [ "$status" -eq 0 ]
  run dependabot_update_gate "$NPM_REF" "[[${patch}],[${major}]]"
  [ "$status" -eq 1 ]
  run dependabot_update_gate "$NPM_REF" "[${merge}]"
  [ "$status" -eq 1 ]
}

# ── dependabot_hold_gate (a person's hold) ──────────────────────────────────

_hold_state() { tt_pr_state "$(_ok_nodes)" | jq -c "$1"; }

@test "hold: no requested changes and no hold label passes" {
  run dependabot_hold_gate "$(_hold_state .)"
  [ "$status" -eq 0 ]
  run dependabot_hold_gate "$(_hold_state '.reviewDecision = null | .labels.nodes = []')"
  [ "$status" -eq 0 ]
  run dependabot_hold_gate "$(_hold_state '.latestOpinionatedReviews.nodes = [{state:"APPROVED",author:{login:"alice"}},{state:"DISMISSED",author:{login:"bob"}}]')"
  [ "$status" -eq 0 ]
}

@test "hold: requested changes block, by decision or by any one review" {
  run dependabot_hold_gate "$(_hold_state '.reviewDecision = "CHANGES_REQUESTED"')"
  [ "$status" -eq 1 ]
  [[ "$output" == *"changes requested"* ]]
  run dependabot_hold_gate "$(_hold_state '.reviewDecision = "APPROVED" | .latestOpinionatedReviews.nodes = [{state:"APPROVED",author:{login:"alice"}},{state:"CHANGES_REQUESTED",author:{login:"bob"}}]')"
  [ "$status" -eq 1 ]
  [[ "$output" == *"bob"* ]]
  # A deleted account's review still counts.
  run dependabot_hold_gate "$(_hold_state '.latestOpinionatedReviews.nodes = [{state:"CHANGES_REQUESTED",author:null}]')"
  [ "$status" -eq 1 ]
}

@test "hold: the label matches case-insensitively" {
  run dependabot_hold_gate "$(_hold_state '.labels.nodes += [{name:"Needs-Human-Review"}]')"
  [ "$status" -eq 1 ]
  [[ "$output" == *"needs-human-review"* ]]
}

@test "hold: the needs-human-review label blocks" {
  run dependabot_hold_gate "$(_hold_state '.labels.nodes += [{name:"needs-human-review"}]')"
  [ "$status" -eq 1 ]
  [[ "$output" == *"needs-human-review"* ]]
}

@test "hold: reviews or labels that were not fully read block" {
  local edit
  for edit in 'del(.reviewDecision)' 'del(.latestOpinionatedReviews)' 'del(.labels)' \
    '.latestOpinionatedReviews = null' '.labels.nodes = null' \
    '.latestOpinionatedReviews.pageInfo.hasNextPage = true' '.labels.pageInfo.hasNextPage = true' \
    'del(.labels.pageInfo)' '.labels.nodes = [null]'; do
    run dependabot_hold_gate "$(_hold_state "$edit")"
    [ "$status" -eq 1 ] || { echo "passed: $edit"; return 1; }
    [ -n "$output" ]
  done
  run dependabot_hold_gate ""
  [ "$status" -eq 1 ]
  run dependabot_hold_gate "not json"
  [ "$status" -eq 1 ]
}
