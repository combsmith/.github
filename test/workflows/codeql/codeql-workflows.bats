#!/usr/bin/env bats
# combsmith/.github#1696: org-standard CodeQL advanced setup, as a reusable
# (.github/workflows/codeql-reusable.yml) plus a thin caller stub
# (standards/workflows/codeql.yml).
#
# Static guards on the contract the issue depends on:
#   - the reusable fetches its config, model pack and language map from
#     combsmith/.github at its own commit, so a caller runs what its channel pinned;
#   - it installs the first-party trusted-owner model pack before `codeql init`;
#   - it analyzes under the CodeQL tool with default setup's `/language:<id>`
#     categories, so the ruleset's `code_scanning` rule and alert history carry over;
#   - it ends in a gate that fails unless every analysis succeeded;
#   - the stub is a thin, channel-pinned caller that forwards no inputs;
#   - the reusable is registered on the canary rings like every other one;
#   - the live fixture workflow proves the exception against real CodeQL.

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
REUSABLE="$REPO_ROOT/.github/workflows/codeql-reusable.yml"
TEMPLATE="$REPO_ROOT/standards/workflows/codeql.yml"
FIXTURE_WF="$REPO_ROOT/.github/workflows/codeql-trusted-owner-tests.yml"
FIXTURE="$REPO_ROOT/test/workflows/codeql/fixtures/pins.yml.fixture"
RINGS="$REPO_ROOT/standards/canary-rings.json"
SHA_RE='@[0-9a-f]{40}([[:space:]]|$)'

steps_of() { yq -o=json -I=0 ".jobs[\"$1\"].steps" "$REUSABLE"; }

# ---------------------------------------------------------------------------
# Reusable
# ---------------------------------------------------------------------------

@test "reusable: workflow_call only, no default permissions" {
  [ -f "$REUSABLE" ]
  [ "$(yq -r '.on | keys | join(",")' "$REUSABLE")" = "workflow_call" ]
  [ "$(yq -o=json -I=0 '.permissions' "$REUSABLE")" = "{}" ]
}

@test "reusable: declares no workflow_call inputs (the stub forwards nothing)" {
  [ "$(yq -r '.on.workflow_call.inputs // {} | length' "$REUSABLE")" -eq 0 ]
}

@test "reusable: every action is pinned to a full commit SHA" {
  local bad
  bad="$(grep -E '^[[:space:]]*(-[[:space:]]+)?uses:' "$REUSABLE" | grep -vE "$SHA_RE" || true)"
  [ -z "$bad" ] || { echo "unpinned: $bad"; return 1; }
}

@test "reusable: every job has a timeout" {
  [ "$(yq -r '[.jobs[] | select(has("timeout-minutes") | not)] | length' "$REUSABLE")" -eq 0 ]
}

@test "reusable: only the analyze job may write security events" {
  [ "$(yq -r '.jobs.analyze.permissions["security-events"]' "$REUSABLE")" = "write" ]
  [ "$(yq -r '.jobs.analyze.permissions.contents' "$REUSABLE")" = "read" ]
  [ "$(yq -o=json -I=0 '.jobs' "$REUSABLE" | jq '[to_entries[] | select(.key != "analyze") | .value.permissions["security-events"] // empty] | length')" -eq 0 ]
}

@test "reusable: tooling is checked out from combsmith/.github at job.workflow_sha, never a moving ref" {
  local job n
  for job in detect analyze; do
    n="$(steps_of "$job" | jq '[.[] | select(.with.repository == "combsmith/.github")] | length')"
    [ "$n" -eq 1 ] || { echo "$job: $n tooling checkouts"; return 1; }
    steps_of "$job" | jq -e '.[] | select(.with.repository == "combsmith/.github")
      | .with.ref == "${{ job.workflow_sha }}" and .with.path == ".codeql-tooling"
        and .with["persist-credentials"] == false' > /dev/null \
      || { echo "$job: tooling checkout not at job.workflow_sha into .codeql-tooling"; return 1; }
  done
}

@test "reusable: refuses to run when job.workflow_sha is not a commit" {
  local job
  for job in detect analyze; do
    steps_of "$job" | jq -e '.[0].env.WORKFLOW_SHA == "${{ job.workflow_sha }}"
      and (.[0].run | test("\\[0-9a-f\\]\\{40\\}"))' > /dev/null \
      || { echo "$job: first step is not the workflow_sha guard"; return 1; }
  done
}

@test "reusable: languages come from scripts/codeql-languages.sh into a matrix" {
  [ "$(yq -r '.jobs.detect.outputs.matrix' "$REUSABLE")" = '${{ steps.languages.outputs.matrix }}' ]
  steps_of detect | jq -e '.[] | select(.id == "languages") | .run | test("codeql-languages\\.sh")' > /dev/null
  [ "$(yq -r '.jobs.analyze.strategy.matrix.include' "$REUSABLE")" = '${{ fromJSON(needs.detect.outputs.matrix) }}' ]
  [ "$(yq -r '.jobs.analyze.strategy["fail-fast"]' "$REUSABLE")" = "false" ]
}

@test "reusable: the model pack is installed before codeql init, with the shared installer" {
  local steps install_idx init_idx
  steps="$(steps_of analyze)"
  install_idx="$(jq '[.[] | (.run // "") | test("codeql-install-model-pack\\.sh")] | index(true)' <<< "$steps")"
  init_idx="$(jq '[.[] | (.uses // "") | startswith("github/codeql-action/init@")] | index(true)' <<< "$steps")"
  [ "$install_idx" != "null" ] && [ "$init_idx" != "null" ]
  [ "$install_idx" -lt "$init_idx" ]
}

@test "reusable: init uses the central config and the matrix language and build mode" {
  steps_of analyze | jq -e '.[] | select((.uses // "") | startswith("github/codeql-action/init@")) | .with
    | .languages == "${{ matrix.language }}"
      and .["build-mode"] == "${{ matrix.build-mode }}"
      and .["config-file"] == "./.codeql-tooling/standards/codeql/codeql-config.yml"
      and (has("queries") | not)' > /dev/null
}

@test "reusable: analyze uploads under default setup's /language:<id> category" {
  steps_of analyze | jq -e '.[] | select((.uses // "") | startswith("github/codeql-action/analyze@")) | .with
    | .category == "/language:${{ matrix.language }}"' > /dev/null
}

@test "reusable: a CodeQL gate job fails unless detect and analyze both succeeded" {
  [ "$(yq -r '.jobs.CodeQL.name' "$REUSABLE")" = "CodeQL" ]
  [ "$(yq -r '.jobs.CodeQL.if' "$REUSABLE")" = "always()" ]
  [ "$(yq -r '.jobs.CodeQL.needs | join(",")' "$REUSABLE")" = "detect,analyze" ]
  # The verdict is a sourceable function; the step sources it and passes the facts.
  local run
  run="$(yq -o=json -I=0 '.jobs.CodeQL.steps[]' "$REPO_ROOT/.github/workflows/codeql-reusable.yml" | jq -r 'select(.id == "gate") | .run')"
  [[ "$run" == *"source .codeql-tooling/scripts/lib/codeql-gate.sh"* ]]
  [[ "$run" == *'codeql_gate_verdict "${DETECT_RESULT}" "${ANALYZE_RESULT}"'* ]]
  local work="$BATS_TEST_TMPDIR/gate" d a want got
  mkdir -p "$work"
  ln -s "$REPO_ROOT" "$work/.codeql-tooling"
  for d in success failure cancelled skipped; do
    for a in success failure cancelled skipped; do
      want=1; [ "$d" = success ] && [ "$a" = success ] && want=0
      (cd "$work" && DETECT_RESULT="$d" ANALYZE_RESULT="$a" bash -e -c "$run" > /dev/null 2>&1) && got=0 || got=1
      [ "$got" -eq "$want" ] || { echo "detect=$d analyze=$a → $got (want $want)"; return 1; }
    done
  done
}

@test "reusable: the detect step's script runs the language map on the API response" {
  # Run the real step against a fake gh and a tooling dir pointing at this repo.
  local work="$BATS_TEST_TMPDIR/detect" bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$work" "$bin"
  ln -s "$REPO_ROOT" "$work/.codeql-tooling"
  touch "$work/app.py"  # the analyzed tree holds Python, as the API says
  cat > "$bin/gh" <<'GH'
#!/usr/bin/env bash
[ "$1 $2" = "api repos/combsmith/worldchest/languages" ] || { echo "unexpected: $*" >&2; exit 1; }
echo '{"Python": 10, "Shell": 2}'
GH
  chmod +x "$bin/gh"
  local script
  script="$(steps_of detect | jq -r '.[] | select(.id == "languages") | .run')"
  : > "$work/out"
  (cd "$work" && PATH="$bin:$PATH" REPO=combsmith/worldchest RUNNER_TEMP="$work" GITHUB_OUTPUT="$work/out" bash -e -c "$script")
  grep -qx 'matrix=\[{"language":"actions","build-mode":"none"},{"language":"python","build-mode":"none"}\]' "$work/out"
}

# ---------------------------------------------------------------------------
# Caller stub template
# ---------------------------------------------------------------------------

@test "stub: calls the reusable at the codeql/v1-stable channel with the first-party marker" {
  [ -f "$TEMPLATE" ]
  grep -qE '^    uses: combsmith/\.github/\.github/workflows/codeql-reusable\.yml@codeql/v1-stable  # NOSONAR\(githubactions:S7637\) first-party channel ref$' "$TEMPLATE"
  [ "$(grep -cE '^[[:space:]]*(-[[:space:]]+)?uses:' "$TEMPLATE")" -eq 1 ]
}

@test "stub: forwards no inputs and no secrets (channel-skew guardrail)" {
  [ "$(yq -r '.jobs.codeql | has("with")' "$TEMPLATE")" = "false" ]
  [ "$(yq -r '.jobs.codeql | has("secrets")' "$TEMPLATE")" = "false" ]
}

@test "stub: triggers on push to main, pull_request, merge_group and a weekly schedule" {
  [ "$(yq -r '.on | keys | sort | join(",")' "$TEMPLATE")" = "merge_group,pull_request,push,schedule" ]
  [ "$(yq -r '.on.push.branches | join(",")' "$TEMPLATE")" = "main" ]
  [ "$(yq -r '.on.schedule | length' "$TEMPLATE")" -eq 1 ]
  # No paths filter: the required CodeQL context must always report.
  [ "$(yq -r '[.on[] | select(type == "!!map") | has("paths")] | any' "$TEMPLATE")" = "false" ]
}

@test "stub: top-level permissions {} and job permissions that cover the reusable" {
  [ "$(yq -o=json -I=0 '.permissions' "$TEMPLATE")" = "{}" ]
  [ "$(yq -o=json -I=0 '.jobs.codeql.permissions' "$TEMPLATE")" = '{"actions":"read","contents":"read","security-events":"write"}' ]
}

@test "stub: the schedule minute is not on the hour" {
  local cron
  cron="$(yq -r '.on.schedule[0].cron' "$TEMPLATE")"
  [ "${cron%% *}" != "0" ]
}

# ---------------------------------------------------------------------------
# Canary-ring registration
# ---------------------------------------------------------------------------

@test "rings: codeql is a registered agent hosted in combsmith/.github" {
  [ "$(jq -r '.agents.codeql.host' "$RINGS")" = "combsmith/.github" ]
  [ "$(jq -r '.agents.codeql.reusable' "$RINGS")" = ".github/workflows/codeql-reusable.yml" ]
  [ "$(jq -r '.agents.codeql.rings | map(.channel) | join(",")' "$RINGS")" = "next,ring0,ring1,stable" ]
  # Everything the reusable fetches at job.workflow_sha is part of the agent ref.
  local p
  for p in scripts/codeql-languages.sh scripts/codeql-install-model-pack.sh standards/codeql/; do
    jq -e --arg p "$p" '.agents.codeql.agent_ref_paths | index($p) != null' "$RINGS" > /dev/null \
      || { echo "missing agent_ref_path $p"; return 1; }
  done
}

@test "rings: every named codeql ring member is a stub consumer (no inline-workflow repos)" {
  # A member that does not run the stub (an inline meta-repo, or a repo still on
  # default setup) never executes the candidate. The inline repos' workflow is
  # also named `CodeQL`, so it would give the gate a baseline the candidate can
  # never sample, and promotion would stall.
  local members m
  members="$(jq -r '.agents.codeql.rings[].members[] | select(. != "*")' "$RINGS")"
  [ -n "$members" ]
  while IFS= read -r m; do
    bash -c 'source "$1"; codeql_uses_org_stub "$2"' _ "$REPO_ROOT/scripts/lib/codeql-advanced.sh" "$m" \
      || { echo "ring member $m is not a CodeQL stub consumer"; return 1; }
  done <<< "$members"
}

@test "rings: canary-rollout.yml offers codeql in its agent enum" {
  yq -r '.on.workflow_dispatch.inputs.agent.options[]' "$REPO_ROOT/.github/workflows/canary-rollout.yml" | grep -qx codeql
}

# ---------------------------------------------------------------------------
# Live fixture proof (AC 2)
# ---------------------------------------------------------------------------

@test "fixture: holds first-party and third-party tag pins, as steps and reusable jobs" {
  [ -f "$FIXTURE" ]
  grep -qE 'uses: combsmith/[^@]+\.yml@' "$FIXTURE"
  grep -qE 'uses: combsmith/[^/@]+@v' "$FIXTURE"
  grep -qE 'uses: octo-third-party/[^@]+\.yml@' "$FIXTURE"
  grep -qE 'uses: octo-third-party/[^/@]+@v' "$FIXTURE"
}

@test "fixture workflow: runs with and without the pack and installs it with the shared installer" {
  [ -f "$FIXTURE_WF" ]
  [ "$(yq -r '.jobs.prove.strategy.matrix.pack | join(",")' "$FIXTURE_WF")" = "with,without" ]
  yq -o=json -I=0 '.jobs.prove.steps' "$FIXTURE_WF" \
    | jq -e '.[] | select((.run // "") | test("codeql-install-model-pack\\.sh")) | .if == "matrix.pack == '"'"'with'"'"'"' > /dev/null
  yq -o=json -I=0 '.jobs.prove.steps' "$FIXTURE_WF" \
    | jq -e '.[] | select((.uses // "") | startswith("github/codeql-action/init@")) | .with["config-file"] == "./.codeql-tooling/standards/codeql/codeql-config.yml"' > /dev/null
}

@test "fixture workflow: diff-informed analysis is off, so the PR diff cannot drop fixture results" {
  # The fixture is copied into the workspace and is never in a PR's diff. With
  # diff-informed analysis on, the CodeQL Action could filter out every result.
  [ "$(yq -r '.jobs.prove.env.CODEQL_ACTION_DIFF_INFORMED_QUERIES' "$FIXTURE_WF")" = "false" ]
}

@test "fixture workflow: the assertion step accepts the expected SARIF and rejects the rest" {
  local script
  script="$(yq -r '.jobs.prove.steps[] | select(.name == "Assert which unpinned-tag results fired") | .run' "$FIXTURE_WF")"
  [ -n "$script" ] && [ "$script" != "null" ]
  sarif() {  # <file> <owner>...
    local f="$1"; shift
    jq -n --args '{runs: [{results: [$ARGS.positional[] | {ruleId: "actions/unpinned-tag",
      message: {text: ("Unpinned 3rd party Action '"'"'f'"'"' step [Uses Step](1) uses '"'"'" + . + "/x'"'"' with ref '"'"'v1'"'"', not a pinned commit hash")}}]}]}' "$@" > "$f"
  }
  local s="$BATS_TEST_TMPDIR/s.sarif"
  check() {  # <pack> <want-status> <owner>...
    local pack="$1" want="$2"; shift 2
    sarif "$s" "$@"
    run env PACK="$pack" SARIF="$s" bash -e -c "$script"
    if [ "$want" = pass ]; then [ "$status" -eq 0 ]; else [ "$status" -ne 0 ]; fi \
      || { echo "pack=$pack owners=[$*] → status $status (want $want): $output"; return 1; }
  }
  # with: both third-party pins fire and no first-party one → pass.
  check with pass octo-third-party octo-third-party
  check with fail octo-third-party octo-third-party combsmith
  check with fail octo-third-party
  check with fail
  # A case-variant owner is the same GitHub owner and must not slip through.
  check with fail octo-third-party octo-third-party CombSmith
  # without: both kinds fire (the control proves the fixture triggers the query).
  check without pass octo-third-party octo-third-party combsmith combsmith
  check without fail octo-third-party octo-third-party combsmith
  check without fail octo-third-party octo-third-party
  check bogus fail octo-third-party octo-third-party
}
