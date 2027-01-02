#!/usr/bin/env bats
# End-to-end tests for the merge step of dependabot-rebase-reusable.yml
# (issues #1399, #1400).
#
# The reusable merges Dependabot PRs with a GitHub App that bypasses the
# branch rulesets, so its own gate is the only thing standing between a PR and
# the default branch. It used to merge once checks were merely COMPLETE (a
# failed check passed) and never looked at who authored the commits. These
# tests run the workflow's real "Update and merge Dependabot PRs" run-block
# against a fixture-driven `gh` stub and assert on the merge call it makes.

load 'helpers/setup'

REUSABLE="${TT_REPO_ROOT}/.github/workflows/dependabot-rebase-reusable.yml"

setup() {
  tt_setup
  RUN_SCRIPT="${TT_TMP}/run.sh"
  tt_extract_run "$REUSABLE" update-and-merge "Update and merge Dependabot PRs" > "$RUN_SCRIPT"
}

teardown() {
  tt_teardown
}

_run_merge_step() {
  cd "$TT_WORK" || return 1
  GH_TOKEN="read-token" APP_TOKEN="app-token" APP_SLUG="$APP_SLUG_FIXTURE" \
    REPO="owner/repo" run bash -eo pipefail "$RUN_SCRIPT"
}

_green_nodes() {
  printf '[%s,%s,%s]' \
    "$(tt_check_run CodeQL COMPLETED SUCCESS)" \
    "$(tt_check_run 'dev-lead / push' COMPLETED SKIPPED)" \
    "$(tt_status CodeRabbit SUCCESS)"
}

_dependabot_only() { printf '[%s]' "$(tt_commit "$HEAD_SHA" 'dependabot[bot]' web-flow true 1)"; }

_rules_requiring() { # NAME...
  local ctx
  ctx=$(printf '%s\n' "$@" | jq -R '{context: .}' | jq -cs .)
  printf '[{"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":false,"required_status_checks":%s}}]' "$ctx"
}

@test "rebase: GITHUB_TOKEN asks for no checks or statuses scope, and writes nothing" {
  [ "$(yq -r '.jobs."update-and-merge".permissions | keys | sort | join(",")' "$REUSABLE")" = "contents,pull-requests" ]
  [ "$(yq -r '.jobs."update-and-merge".permissions.contents' "$REUSABLE")" = "read" ]
  [ "$(yq -r '.jobs."update-and-merge".permissions."pull-requests"' "$REUSABLE")" = "read" ]
}

@test "rebase: the App token asks only for what update-branch, merge and the gate need" {
  local step='.jobs."update-and-merge".steps[] | select(.id == "app-token") | .with'
  [ "$(yq -r "$step | .\"permission-contents\"" "$REUSABLE")" = "write" ]
  [ "$(yq -r "$step | .\"permission-pull-requests\"" "$REUSABLE")" = "write" ]
  [ "$(yq -r "$step | .\"permission-checks\"" "$REUSABLE")" = "read" ]
  [ "$(yq -r "$step | .\"permission-statuses\"" "$REUSABLE")" = "read" ]
  [ "$(yq -r "$step | .\"permission-workflows\"" "$REUSABLE")" = "write" ]
  [ "$(yq -r "$step | keys | map(select(test(\"^permission-\"))) | length" "$REUSABLE")" = "5" ]
}

@test "rebase: a token that cannot be minted stops the job with the missing App permissions named" {
  local step='.jobs."update-and-merge".steps[] | select(.name == "Explain a failed app token")'
  [ "$(yq -r "$step | .if" "$REUSABLE")" = "\${{ failure() && steps.app-token.outcome == 'failure' }}" ]
  run yq -r "$step | .run" "$REUSABLE"
  [[ "$output" == *"checks:read and statuses:read"* ]]
  [[ "$output" == *"workflows:write"* ]]
  [[ "$output" == *"exit 1"* ]]
}

@test "rebase: no App token stops the run before any read" {
  cd "$TT_WORK" || return 1
  GH_TOKEN="read-token" APP_TOKEN="" APP_SLUG="$APP_SLUG_FIXTURE" \
    REPO="owner/repo" run bash -eo pipefail "$RUN_SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"No App token"* ]]
  [ ! -s "${FIX_DIR}/calls.log" ]
}

_merge_calls() { grep -F '/pulls/5/merge' "${FIX_DIR}/writes.log" 2>/dev/null || true; }

@test "rebase: run-block exists and sources the gate libraries" {
  [ -s "$RUN_SCRIPT" ]
  grep -F '.dependabot-tooling/.github/scripts/dependabot/lib/gates.sh' "$RUN_SCRIPT"
  grep -F '.dependabot-tooling/.github/scripts/dependabot/lib/gh-io.sh' "$RUN_SCRIPT"
}

@test "rebase: the job checks out the gate tooling at the reusable's own commit" {
  run yq -r '.jobs.update-and-merge.steps[] | select(.name == "Checkout Dependabot gate tooling") | .with.ref' "$REUSABLE"
  [ "$status" -eq 0 ]
  [ "$output" = '${{ job.workflow_sha }}' ]
  run yq -r '.jobs.update-and-merge.steps[] | select(.name == "Checkout Dependabot gate tooling") | .with.path' "$REUSABLE"
  [ "$output" = ".dependabot-tooling" ]
}

@test "rebase: all checks green + Dependabot-only commits merges, bound to the head SHA" {
  tt_seed_pr "$(tt_pr_state "$(_green_nodes)")" "$(_dependabot_only)" "$(_rules_requiring CodeQL)"
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"Merged PR #5"* ]]
  run _merge_calls
  [ "$(printf '%s\n' "$output" | grep -c .)" -eq 1 ]
  [[ "$output" == "TOKEN=app-token PUT repos/owner/repo/pulls/5/merge"* ]]
  [[ "$output" == *"merge_method=squash"* ]]
  [[ "$output" == *"sha=${HEAD_SHA}"* ]]
}

@test "rebase: the merge carries the fixed squash body, never the PR body (#1572)" {
  tt_seed_pr "$(tt_pr_state "$(_green_nodes)")" "$(_dependabot_only)" "$(_rules_requiring CodeQL)"
  tt_fixture "repos/owner/repo/pulls/5" "$(tt_pr_rest "$HEAD_SHA" 1 | jq -c '. + {title: "chore(deps): bump actions/checkout from 6.0.0 to 7.0.1", body: "Release notes from upstream"}')"
  _run_merge_step
  [ "$status" -eq 0 ]
  run _merge_calls
  [[ "$output" == *"commit_message=Bumps actions/checkout from 6.0.0 to 7.0.1."* ]]
  # The link sits on the body's last line, after a blank one.
  run cat "${FIX_DIR}/writes.log"
  [[ "$output" == *"commit_message=Bumps actions/checkout from 6.0.0 to 7.0.1."$'\n\n'"https://github.com/owner/repo/pull/5"* ]]
  [[ "$output" != *"Release notes"* ]]
}

@test "rebase: a pull request with no title merges with the generic body (#1572)" {
  tt_seed_pr "$(tt_pr_state "$(_green_nodes)")" "$(_dependabot_only)" "$(_rules_requiring CodeQL)"
  _run_merge_step
  [ "$status" -eq 0 ]
  run _merge_calls
  [[ "$output" == *"commit_message=Dependency update by Dependabot."* ]]
}

@test "rebase: an unreadable title still merges with the generic body (#1572)" {
  tt_seed_pr "$(tt_pr_state "$(_green_nodes)")" "$(_dependabot_only)" "$(_rules_requiring CodeQL)"
  # The gate's reads pass; only the title read (gh api …/pulls/5 --jq .title) fails.
  mv "${TT_BIN}/gh" "${TT_BIN}/gh-inner"
  cat > "${TT_BIN}/gh" <<WRAP
#!/usr/bin/env bash
case "\$*" in *"pulls/5 --jq .title"*) echo "gh: HTTP 502" >&2; exit 1 ;; esac
exec "${TT_BIN}/gh-inner" "\$@"
WRAP
  chmod +x "${TT_BIN}/gh"
  _run_merge_step
  [ "$status" -eq 0 ]
  run _merge_calls
  [[ "$output" == *"commit_message=Dependency update by Dependabot."* ]]
}

@test "rebase: a cancelled agent job does not hold an otherwise green PR" {
  nodes="[$(tt_check_run CodeQL COMPLETED SUCCESS),$(tt_check_run 'dev-lead / dispatch' COMPLETED CANCELLED)]"
  tt_seed_pr "$(tt_pr_state "$nodes")" "$(_dependabot_only)"
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 agent job(s) not counted"* ]]
  run _merge_calls
  [[ "$output" == *"sha=${HEAD_SHA}"* ]]
}

@test "rebase: a completed but FAILED check is not merged (regression #1399)" {
  nodes="[$(tt_check_run CodeQL COMPLETED SUCCESS),$(tt_check_run 'dependency-audit / npm audit' COMPLETED FAILURE)]"
  tt_seed_pr "$(tt_pr_state "$nodes")" "$(_dependabot_only)"
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipping"*"dependency-audit / npm audit (failure)"* ]]
  run _merge_calls
  [ -z "$output" ]
}

@test "rebase: cancelled / timed-out / action-required / stale checks are not merged" {
  for c in CANCELLED TIMED_OUT ACTION_REQUIRED STALE STARTUP_FAILURE; do
    rm -f "${FIX_DIR}/writes.log"
    tt_seed_pr "$(tt_pr_state "[$(tt_check_run ci COMPLETED "$c")]")" "$(_dependabot_only)"
    _run_merge_step
    [ "$status" -eq 0 ]
    [ -z "$(_merge_calls)" ] || { echo "merged despite $c"; return 1; }
  done
}

@test "rebase: a failing commit status is not merged" {
  tt_seed_pr "$(tt_pr_state "[$(tt_check_run CodeQL COMPLETED SUCCESS),$(tt_status ext FAILURE)]")" "$(_dependabot_only)"
  _run_merge_step
  [ "$status" -eq 0 ]
  [ -z "$(_merge_calls)" ]
}

@test "rebase: a pending check is not merged" {
  tt_seed_pr "$(tt_pr_state "[$(tt_check_run ci IN_PROGRESS "")]")" "$(_dependabot_only)"
  _run_merge_step
  [ "$status" -eq 0 ]
  [ -z "$(_merge_calls)" ]
}

@test "rebase: a required check that never reported is not merged" {
  tt_seed_pr "$(tt_pr_state "$(_green_nodes)")" "$(_dependabot_only)" "$(_rules_requiring CodeQL SonarCloud)"
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"required check(s) not reported"*"SonarCloud"* ]]
  [ -z "$(_merge_calls)" ]
}

@test "rebase: unreadable base-branch rules fail closed" {
  tt_seed_pr "$(tt_pr_state "$(_green_nodes)")" "$(_dependabot_only)"
  tt_fixture "repos/owner/repo/rules/branches/main?per_page=100" '{"message":"Server Error","status":"500"}' 1
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"could not read the required checks"* ]]
  [ -z "$(_merge_calls)" ]
}

@test "rebase: a non-Dependabot commit on the branch is not merged (#1400)" {
  commits="[$(tt_commit "$DEP_SHA" 'dependabot[bot]' web-flow true 1),$(tt_commit "$HEAD_SHA" mallory mallory true 1)]"
  tt_seed_pr "$(tt_pr_state "$(_green_nodes)")" "$commits"
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"not from Dependabot"* ]]
  [ -z "$(_merge_calls)" ]
}

@test "rebase: the App's own update-branch merge commit does not block" {
  commits="[$(tt_commit "$DEP_SHA" 'dependabot[bot]' web-flow true 1),$(tt_commit "$HEAD_SHA" "$APP_LOGIN_FIXTURE" web-flow true 2)]"
  tt_seed_pr "$(tt_pr_state "$(_green_nodes)")" "$commits"
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$(_merge_calls)" == *"sha=${HEAD_SHA}"* ]]
}

@test "rebase: auto-merge not requested is not merged" {
  tt_seed_pr "$(tt_pr_state "$(_green_nodes)" MERGEABLE false)" "$(_dependabot_only)"
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"auto-merge not enabled"* ]]
  [ -z "$(_merge_calls)" ]
}

@test "rebase: a conflicting PR is not merged" {
  tt_seed_pr "$(tt_pr_state "$(_green_nodes)" CONFLICTING)" "$(_dependabot_only)"
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"not mergeable (CONFLICTING)"* ]]
  [ -z "$(_merge_calls)" ]
}

@test "rebase: a rejected merge (head moved) is logged and the run continues" {
  tt_seed_pr "$(tt_pr_state "$(_green_nodes)")" "$(_dependabot_only)"
  tt_fixture "repos/owner/repo/pulls/5/merge" '{"message":"Head branch was modified"}' 1
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"Warning: failed to merge PR #5"* ]]
}

@test "rebase: the merge gate reads with the App token (checks, statuses, rules, commits)" {
  tt_seed_pr "$(tt_pr_state "$(_green_nodes)")" "$(_dependabot_only)"
  _run_merge_step
  [ "$status" -eq 0 ]
  run grep -E 'graphql|/rules/|/commits' "${FIX_DIR}/calls.log"
  [ "$status" -eq 0 ]
  [ -z "$(printf '%s\n' "$output" | grep -v '^TOKEN=app-token ')" ]
  # Listing the PRs and comparing branches stay on GITHUB_TOKEN.
  grep -E '^TOKEN=read-token .*pr list' "${FIX_DIR}/calls.log"
}

# ── what automation may merge: eligibility and a person's hold ──────────────

# _seed_update FROM TO [HEAD_REF] — a green PR, auto-merge on, updating foo.
_seed_update() {
  tt_seed_pr "$(tt_pr_state "$(_green_nodes)")" \
    "[$(tt_commit "$HEAD_SHA" 'dependabot[bot]' web-flow true 1 "$(tt_dep_message "$1" "$2" foo indirect)")]" \
    "$(_rules_requiring CodeQL)"
  tt_fixture "repos/owner/repo/pulls/5" "$(tt_pr_rest "$HEAD_SHA" 1 true "${3:-dependabot/npm_and_yarn/foo}")"
}

# _edit_state JQ — change the GraphQL state the merger reads.
_edit_state() {
  jq -c ".data.repository.pullRequest |= ($1)" "${FIX_DIR}/graphql_5.json" > "${FIX_DIR}/g.tmp"
  mv "${FIX_DIR}/g.tmp" "${FIX_DIR}/graphql_5.json"
}

@test "rebase: a major app update is not merged, even with auto-merge on" {
  _seed_update 1.2.3 2.0.0
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipping"*"major update of foo"* ]]
  [ -z "$(_merge_calls)" ]
}

@test "rebase: a major GitHub Actions update is merged" {
  _seed_update 1.2.3 2.0.0 dependabot/github_actions/foo
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$(_merge_calls)" == *"sha=${HEAD_SHA}"* ]]
}

@test "rebase: a Dependabot commit without metadata is not merged" {
  tt_seed_pr "$(tt_pr_state "$(_green_nodes)")" "[$(tt_commit "$HEAD_SHA" 'dependabot[bot]' web-flow true 1 "Update foo")]"
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipping"* ]]
  [ -z "$(_merge_calls)" ]
}

@test "rebase: a PR with requested changes is not merged" {
  _seed_update 1.2.3 1.2.4
  _edit_state '.latestOpinionatedReviews.nodes = [{state:"CHANGES_REQUESTED",author:{login:"alice"}}]'
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipping"*"changes requested"* ]]
  [ -z "$(_merge_calls)" ]
}

@test "rebase: a PR labelled needs-human-review is not merged" {
  _seed_update 1.2.3 1.2.4
  _edit_state '.labels.nodes += [{name:"needs-human-review"}]'
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipping"*"needs-human-review"* ]]
  [ -z "$(_merge_calls)" ]
}

@test "rebase: a hold that arrives while the gate runs still stops the merge" {
  local edit
  for edit in '.labels.nodes += [{name:"needs-human-review"}]' '.reviewDecision = "CHANGES_REQUESTED"' 'del(.labels)' '.autoMergeRequest = null' '.mergeable = "CONFLICTING"' '.headRefOid = "3333333333333333333333333333333333333333"'; do
    _seed_update 1.2.3 1.2.4
    jq -c ".data.repository.pullRequest |= (${edit})" "${FIX_DIR}/graphql_5.json" > "${FIX_DIR}/held.json"
    # The hold lands right after the second read of the commits, the one for
    # eligibility. The first is for provenance, so a hold check that ran between
    # the two would miss it. Count only matching REST API calls to /pulls/5/commits
    # and inject the held state only after the second read.
    echo 0 > "${FIX_DIR}/commit_reads"
    [ -e "${TT_BIN}/gh-inner" ] || mv "${TT_BIN}/gh" "${TT_BIN}/gh-inner"
    cat > "${TT_BIN}/gh" <<WRAP
#!/usr/bin/env bash
case "\$*" in
  *"pulls/5/commits"*)
    read -r n < "${FIX_DIR}/commit_reads" 2>/dev/null || n=0
    n=\$((n + 1))
    echo "\$n" > "${FIX_DIR}/commit_reads"
    ;;
  *"graphql"*)
    read -r n < "${FIX_DIR}/commit_reads" 2>/dev/null || n=0
    if [ "\$n" -eq 2 ]; then
      cp "${FIX_DIR}/held.json" "${FIX_DIR}/graphql_5.json"
    fi
    ;;
esac
"${TT_BIN}/gh-inner" "\$@"; rc=\$?
exit \$rc
WRAP
    chmod +x "${TT_BIN}/gh"
    _run_merge_step
    [ "$status" -eq 0 ]
    [[ "$output" == *"Skipping"* ]] || { echo "$edit: $output"; return 1; }
    [ -z "$(_merge_calls)" ] || { echo "merged: $edit"; return 1; }
    [ "$(cat "${FIX_DIR}/commit_reads")" -eq 2 ] || { echo "the hold was not injected: $edit"; return 1; }
  done
}

@test "rebase: the state query reads the review decision, the reviews and the labels" {
  _seed_update 1.2.3 1.2.4
  _run_merge_step
  [ "$status" -eq 0 ]
  grep -E 'graphql.*reviewDecision.*latestOpinionatedReviews.*labels' "${FIX_DIR}/calls.log"
}

@test "queue: an ineligible or held PR is not enqueued" {
  local case
  for case in major label review; do
    if [ "$case" = major ]; then _seed_update 1.2.3 2.0.0; else _seed_update 1.2.3 1.2.4; fi
    _edit_state '.isMergeQueueEnabled = true'
    if [ "$case" = label ]; then _edit_state '.labels.nodes += [{name:"needs-human-review"}]'; fi
    if [ "$case" = review ]; then _edit_state '.reviewDecision = "CHANGES_REQUESTED"'; fi
    _enqueue_ok
    _run_merge_step
    [ "$status" -eq 0 ]
    [[ "$output" == *"Skipping"* ]] || { echo "$case: $output"; return 1; }
    [ -z "$(_enqueue_calls)" ] || { echo "enqueued: $case"; return 1; }
    [ -z "$(_merge_calls)" ]
  done
}

# ── merge queue (merge-queue ADR §4.3) ──────────────────────────────────────
#
# Where the base requires a merge queue, the App has no bypass on it: no
# update-branch (the queue tests against the latest base), no direct PUT
# /merge, not even as the update-failed fallback. A PR that passes the merge
# gate is enqueued instead, bound to the verified head SHA.

_enqueue_calls() { grep -F 'enqueuePullRequest' "${FIX_DIR}/calls.log" 2>/dev/null || true; }
_update_calls() { grep -F '/update-branch' "${FIX_DIR}/writes.log" 2>/dev/null || true; }

# The enqueue mutation has no PR number, so the stub serves graphql_.json.
_enqueue_ok() {
  printf '%s\n' '{"data":{"enqueuePullRequest":{"mergeQueueEntry":{"state":"QUEUED"}}}}' > "${FIX_DIR}/graphql_.json"
}

@test "queue: a green PR is enqueued at the verified head, never merged directly" {
  tt_seed_pr "$(tt_with_queue "$(tt_pr_state "$(_green_nodes)")")" "$(_dependabot_only)" "$(_rules_requiring CodeQL)"
  _enqueue_ok
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"Enqueued PR #5"* ]]
  [ -z "$(_merge_calls)" ]
  run _enqueue_calls
  [ "$(printf '%s\n' "$output" | grep -c .)" -eq 1 ]
  [[ "$output" == "TOKEN=app-token "* ]]
  [[ "$output" == *"id=PR_node5"* ]]
  [[ "$output" == *"sha=${HEAD_SHA}"* ]]
}

@test "queue: a behind PR is not updated; it is enqueued once it passes the gate" {
  tt_seed_pr "$(tt_with_queue "$(tt_pr_state "$(_green_nodes)")")" "$(_dependabot_only)" "$(_rules_requiring CodeQL)"
  tt_fixture "repos/owner/repo/compare/main...dependabot/npm/foo" '{"behind_by":4}'
  _enqueue_ok
  _run_merge_step
  [ "$status" -eq 0 ]
  [ -z "$(_update_calls)" ]
  [ -z "$(_merge_calls)" ]
  [[ "$(_enqueue_calls)" == *"sha=${HEAD_SHA}"* ]]
}

@test "queue: a PR that fails the merge gate is neither enqueued nor merged" {
  nodes="[$(tt_check_run CodeQL COMPLETED SUCCESS),$(tt_check_run 'dependency-audit / npm audit' COMPLETED FAILURE)]"
  tt_seed_pr "$(tt_with_queue "$(tt_pr_state "$nodes")")" "$(_dependabot_only)"
  _enqueue_ok
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipping"*"npm audit (failure)"* ]]
  [ -z "$(_enqueue_calls)" ]
  [ -z "$(_merge_calls)" ]
}

@test "queue: a non-Dependabot commit is not enqueued (#1400)" {
  commits="[$(tt_commit "$DEP_SHA" 'dependabot[bot]' web-flow true 1),$(tt_commit "$HEAD_SHA" mallory mallory true 1)]"
  tt_seed_pr "$(tt_with_queue "$(tt_pr_state "$(_green_nodes)")")" "$commits"
  _enqueue_ok
  _run_merge_step
  [ "$status" -eq 0 ]
  [ -z "$(_enqueue_calls)" ]
}

@test "queue: a PR already in the merge queue is left alone" {
  tt_seed_pr "$(tt_with_queue "$(tt_pr_state "$(_green_nodes)")" true)" "$(_dependabot_only)"
  tt_fixture "repos/owner/repo/compare/main...dependabot/npm/foo" '{"behind_by":2}'
  _enqueue_ok
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"already in the merge queue"* ]]
  [ -z "$(_enqueue_calls)" ]
  [ -z "$(_update_calls)" ]
  [ -z "$(_merge_calls)" ]
}

@test "queue: several green PRs are all enqueued, each with its own node id" {
  tt_seed_pr "$(tt_with_queue "$(tt_pr_state "$(_green_nodes)")")" "$(_dependabot_only)" "$(_rules_requiring CodeQL)"
  # A second PR #6 on branch dependabot/npm/bar, same green state, own node id.
  printf '%s\n' '[{"number":5,"headRefName":"dependabot/npm/foo"},{"number":6,"headRefName":"dependabot/npm/bar"}]' > "${FIX_DIR}/pr_list.json"
  tt_fixture "repos/owner/repo/compare/main...dependabot/npm/bar" '{"behind_by":1}'
  jq -c '.data.repository.pullRequest.id = "PR_node6"' "${FIX_DIR}/graphql_5.json" > "${FIX_DIR}/graphql_6.json"
  tt_fixture "repos/owner/repo/pulls/6" "$(tt_pr_rest "$HEAD_SHA" 1)"
  tt_fixture "repos/owner/repo/pulls/6/commits?per_page=100" "$(_dependabot_only)"
  _enqueue_ok
  _run_merge_step
  [ "$status" -eq 0 ]
  [ "$(_enqueue_calls | grep -c .)" -eq 2 ]
  _enqueue_calls | grep -q 'id=PR_node5'
  _enqueue_calls | grep -q 'id=PR_node6'
  [[ "$output" != *"already merged a PR this run"* ]]
}

@test "queue: malformed queue state fields skip the PR (fail closed): no write of any kind" {
  local bad state
  for bad in \
    '.isMergeQueueEnabled = null' \
    '.isMergeQueueEnabled = "true"' \
    'del(.isMergeQueueEnabled)' \
    '.id = ""' \
    'del(.id)'; do
    rm -f "${FIX_DIR}/writes.log" "${FIX_DIR}/calls.log"
    state=$(jq -c "$bad" <<<"$(tt_with_queue "$(tt_pr_state "$(_green_nodes)")")")
    tt_seed_pr "$state" "$(_dependabot_only)"
    tt_fixture "repos/owner/repo/compare/main...dependabot/npm/foo" '{"behind_by":3}'
    _enqueue_ok
    _run_merge_step
    [ "$status" -eq 0 ] || { echo "$bad: status $status"; return 1; }
    [[ "$output" == *"::warning::Skipping PR #5"* ]] || { echo "$bad: no skip warning"; return 1; }
    [ -z "$(_update_calls)" ] && [ -z "$(_merge_calls)" ] && [ -z "$(_enqueue_calls)" ] \
      || { echo "$bad: wrote anyway"; return 1; }
  done
}

@test "queue: a null pullRequest, or errors beside data, skip the PR" {
  local body
  for body in '{"data":{"repository":{"pullRequest":null}}}' \
              '{"data":null,"errors":[{"message":"rate limited"}]}'; do
    rm -f "${FIX_DIR}/writes.log" "${FIX_DIR}/calls.log"
    tt_seed_pr "$(tt_pr_state "$(_green_nodes)")" "$(_dependabot_only)"
    tt_fixture "repos/owner/repo/compare/main...dependabot/npm/foo" '{"behind_by":3}'
    printf '%s\n' "$body" > "${FIX_DIR}/graphql_5.json"
    _run_merge_step
    [ "$status" -eq 0 ]
    [[ "$output" == *"::warning::Skipping PR #5"* ]] || { echo "$body: no skip warning"; return 1; }
    [ -z "$(_update_calls)" ] || { echo "$body: updated anyway"; return 1; }
  done
}

@test "queue: a non-numeric behind count skips the PR" {
  tt_seed_pr "$(tt_pr_state "$(_green_nodes)")" "$(_dependabot_only)"
  tt_fixture "repos/owner/repo/compare/main...dependabot/npm/foo" '{"behind_by":null}'
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"::warning::Skipping PR #5"* ]]
  [ -z "$(_merge_calls)" ]
}

@test "queue: a refused enqueue is logged, never followed by a direct merge" {
  tt_seed_pr "$(tt_with_queue "$(tt_pr_state "$(_green_nodes)")")" "$(_dependabot_only)"
  printf '%s\n' '{"errors":[{"message":"Pull request is not mergeable"}]}' > "${FIX_DIR}/graphql_.json"
  printf '1\n' > "${FIX_DIR}/graphql_.rc"
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"::warning::Failed to enqueue PR #5"* ]]
  [ -z "$(_merge_calls)" ]
}

@test "queue: an enqueue answered without a queue entry counts as refused" {
  tt_seed_pr "$(tt_with_queue "$(tt_pr_state "$(_green_nodes)")")" "$(_dependabot_only)"
  printf '%s\n' '{"data":{"enqueuePullRequest":null}}' > "${FIX_DIR}/graphql_.json"
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"::warning::Failed to enqueue PR #5"* ]]
  [ -z "$(_merge_calls)" ]
}

@test "queue: an unreadable queue state skips the PR (fail closed): no update, no merge" {
  tt_seed_pr "$(tt_pr_state "$(_green_nodes)")" "$(_dependabot_only)"
  tt_fixture "repos/owner/repo/compare/main...dependabot/npm/foo" '{"behind_by":3}'
  rm -f "${FIX_DIR}/graphql_5.json"
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$output" == *"could not read whether main requires a merge queue"* ]]
  [ -z "$(_update_calls)" ]
  [ -z "$(_merge_calls)" ]
  [ -z "$(_enqueue_calls)" ]
}

@test "queue: without a queue a behind PR is still updated (unchanged)" {
  tt_seed_pr "$(tt_pr_state "$(_green_nodes)")" "$(_dependabot_only)"
  tt_fixture "repos/owner/repo/compare/main...dependabot/npm/foo" '{"behind_by":3}'
  _run_merge_step
  [ "$status" -eq 0 ]
  [[ "$(_update_calls)" == "TOKEN=app-token PUT repos/owner/repo/pulls/5/update-branch"* ]]
  [ -z "$(_enqueue_calls)" ]
}

@test "queue: the queue state is read with the App token" {
  tt_seed_pr "$(tt_with_queue "$(tt_pr_state "$(_green_nodes)")")" "$(_dependabot_only)"
  _enqueue_ok
  _run_merge_step
  [ "$status" -eq 0 ]
  run grep -F 'isMergeQueueEnabled' "${FIX_DIR}/calls.log"
  [ "$status" -eq 0 ]
  [ -z "$(printf '%s\n' "$output" | grep -v '^TOKEN=app-token ')" ]
}
