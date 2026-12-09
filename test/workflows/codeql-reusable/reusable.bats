#!/usr/bin/env bats
# .github/workflows/codeql-reusable.yml — the org CodeQL reusable (#1689): runs
# the security-extended suite by default on auto-detected languages, filters
# every language's SARIF through scripts/codeql-filter-org-pins.sh fetched from
# combsmith/.github at the reusable's own commit, fails closed, and ends in a
# job named CodeQL. Also covers its caller stub template,
# standards/workflows/codeql.yml.
#
# The step tests run the reusable's own `run:` blocks, so they test exactly
# what CI runs.

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
WORKFLOW="$REPO_ROOT/.github/workflows/codeql-reusable.yml"
STUB="$REPO_ROOT/standards/workflows/codeql.yml"
ADVANCED="$REPO_ROOT/.github/workflows/codeql.yml"
FILTER="$REPO_ROOT/scripts/codeql-filter-org-pins.sh"
DETECT="$REPO_ROOT/scripts/codeql-detect-languages.sh"

ORG_MSG="Job [Job: dev-lead](1) in 'Dev-Lead Agent' uses reusable workflow 'combsmith/.github-private/.github/workflows/dev-lead-reusable.yml' with ref 'dev-lead/v139-ring0', not a pinned commit hash"
MAIN_MSG="Job [Job: x](1) in 'X' uses reusable workflow 'combsmith/.github/.github/workflows/x-reusable.yml' with ref 'main', not a pinned commit hash"
THIRD_MSG="Unpinned 3rd party Action 'CI' step [Uses Step](1) uses 'someone/setup-thing' with ref 'v2', not a pinned commit hash"

setup() {
  SANDBOX="$(mktemp -d)"
  SRC="$SANDBOX/src"
  mkdir -p "$SRC/.github/workflows"
  # Line 3: an org channel pin. Line 4: an org ref on @main. Line 7: a
  # third-party action pinned by tag.
  printf '%s\n' \
    'jobs:' \
    '  dev-lead:' \
    '    uses: combsmith/.github-private/.github/workflows/dev-lead-reusable.yml@dev-lead/v139-ring0' \
    '    uses: combsmith/.github/.github/workflows/x-reusable.yml@main' \
    '    runs-on: ubuntu-latest' \
    '    steps:' \
    '      - uses: someone/setup-thing@v2' \
    > "$SRC/.github/workflows/ci.yml"
  SARIF_DIR="$SANDBOX/codeql-sarif"
  mkdir -p "$SARIF_DIR" "$SANDBOX/codeql-sarif-filter"
  SARIF_IN="$SANDBOX/codeql-sarif-filter/in.sarif"
  SARIF_OUT="$SANDBOX/codeql-sarif-filter/out.sarif"
}

teardown() {
  rm -rf "$SANDBOX"
}

# _yq EXPR [FILE] — read the workflow (or FILE) with yq.
_yq() {
  yq -r "$1" "${2:-$WORKFLOW}"
}

# _result RULE URI LINE MESSAGE — one SARIF result as compact JSON.
_result() {
  jq -cn --arg rule "$1" --arg uri "$2" --argjson line "$3" --arg msg "$4" '{
    ruleId: $rule, message: {text: $msg},
    locations: [{physicalLocation: {
      artifactLocation: {uri: $uri, uriBaseId: "%SRCROOT%"},
      region: {startLine: $line}}}]}'
}

# _sarif FILE RESULT_JSON... — a one-run SARIF log holding the given results.
_sarif() {
  local file="$1"
  shift
  printf '%s\n' "$@" | jq -s '{version: "2.1.0", runs: [{
      tool: {driver: {name: "CodeQL"}},
      automationDetails: {id: "/language:actions/"},
      results: .}]}' > "$file"
}

# _step_script NAME — the `run: |` block of the reusable step called NAME.
_step_script() {
  NAME="$1" awk '
    index($0, "name: " ENVIRON["NAME"]) == 0 && !f { next }
    !f { f = 1; next }
    f && /^[[:space:]]+run: \|/ { r = 1; match($0, /^[[:space:]]+/); ind = RLENGTH; next }
    f && !r && /^[[:space:]]+- name:/ { exit }
    r {
      if ($0 ~ /^[[:space:]]*$/) { print ""; next }
      match($0, /^[[:space:]]+/); if (RLENGTH <= ind) exit
      print substr($0, ind + 3)
    }' "$WORKFLOW"
}

# _step JOB NAME — the yq object of the step called NAME in JOB.
_step() {
  JOB="$1" NAME="$2" yq -o=json '.jobs[env(JOB)].steps[] | select(.name == env(NAME))' "$WORKFLOW"
}

# _filter_step [FILTER] — run the reusable's filter step from $SRC.
_filter_step() {
  local script
  script="$(_step_script 'Drop unpinned-tag results on org channel refs')"
  [ -n "$script" ] || { echo "filter step not found"; return 1; }
  ORG=combsmith SARIF_DIR="$SARIF_DIR" SARIF_IN="$SARIF_IN" SARIF_OUT="$SARIF_OUT" \
    FILTER="${1:-$FILTER}" GITHUB_WORKSPACE="$SRC" run bash -c "$script"
}

# _guard OUT — the acceptance script the reusable runs: only org channel-ref
# unpinned-tag results may have gone missing between $SARIF_IN and OUT.
_guard() {
  run bash "$REPO_ROOT/scripts/codeql-check-sarif-filter.sh" "$SARIF_IN" "$1"
}

# _guard_fn OUT — the same decision, by calling the sourced function.
_guard_fn() {
  run bash -c 'source "$1"; codeql_sarif_filter_acceptable "$2" "$3"' _ \
    "$REPO_ROOT/scripts/codeql-check-sarif-filter.sh" "$SARIF_IN" "$1"
}

_mixed() {
  _sarif "$1" \
    "$(_result actions/unpinned-tag .github/workflows/ci.yml 3 "$ORG_MSG")" \
    "$(_result actions/unpinned-tag .github/workflows/ci.yml 4 "$MAIN_MSG")" \
    "$(_result actions/unpinned-tag .github/workflows/ci.yml 7 "$THIRD_MSG")" \
    "$(_result actions/untrusted-checkout/medium .github/workflows/ci.yml 5 "Potential unsafe checkout")"
}

# ── interface ───────────────────────────────────────────────────────────────

@test "is a workflow_call reusable with languages and query_suite inputs" {
  [ "$(_yq '.on | keys | join(",")')" = "workflow_call" ]
  [ "$(_yq '.on.workflow_call.inputs.languages.type')" = "string" ]
  [ "$(_yq '.on.workflow_call.inputs.languages.required')" = "false" ]
  [ "$(_yq '.on.workflow_call.inputs.languages.default')" = "" ]
  [ "$(_yq '.on.workflow_call.inputs.query_suite.type')" = "string" ]
  [ "$(_yq '.on.workflow_call.inputs.query_suite.required')" = "false" ]
}

@test "the default query suite is security-extended" {
  [ "$(_yq '.on.workflow_call.inputs.query_suite.default')" = "security-extended" ]
  [ "$(_step analyze 'Initialize CodeQL' | jq -r '.with.queries')" = "\${{ inputs.query_suite }}" ]
}

@test "init analyzes the matrix language with its build mode" {
  local init
  init="$(_step analyze 'Initialize CodeQL')"
  [ "$(jq -r '.with.languages' <<< "$init")" = "\${{ matrix.language }}" ]
  [ "$(jq -r '.with."build-mode"' <<< "$init")" = "\${{ matrix.build_mode }}" ]
  [ "$(_yq '.jobs.analyze.strategy.matrix')" = "\${{ fromJSON(needs.detect.outputs.matrix) }}" ]
  [ "$(_yq '.jobs.analyze.strategy."fail-fast"')" = "false" ]
  [ "$(_yq '.jobs.analyze.needs')" = "detect" ]
}

@test "permissions: none at the top, least privilege per job" {
  [ "$(_yq '.permissions | length')" = "0" ]
  [ "$(_yq '.jobs.detect.permissions | to_entries | map(.key + "=" + .value) | join(",")')" = "contents=read" ]
  [ "$(_yq '.jobs.analyze.permissions | to_entries | map(.key + "=" + .value) | sort | join(",")')" = "actions=read,contents=read,security-events=write" ]
  [ "$(_yq '.jobs.CodeQL.permissions | length')" = "0" ]
}

# ── pinning ─────────────────────────────────────────────────────────────────

@test "every action is pinned to a commit SHA" {
  [ -f "$WORKFLOW" ]
  [ "$(grep -cE '^[[:space:]]*(-[[:space:]]+)?uses:' "$WORKFLOW")" -gt 0 ]
  run bash -c "grep -E '^[[:space:]]*(-[[:space:]]+)?uses:' '$WORKFLOW' | grep -vE '@[0-9a-f]{40}([[:space:]]|$)'"
  [ "$status" -eq 1 ]
}

@test "init, analyze and upload-sarif share one pinned commit, the same as codeql.yml's" {
  local ours theirs
  ours="$(grep -Eo 'github/codeql-action/(init|analyze|upload-sarif)@[0-9a-f]{40}' "$WORKFLOW" | sed 's/.*@//' | sort -u)"
  theirs="$(grep -Eo 'github/codeql-action/(init|analyze|upload-sarif)@[0-9a-f]{40}' "$ADVANCED" | sed 's/.*@//' | sort -u)"
  [ "$(printf '%s\n' "$ours" | wc -l | tr -d ' ')" -eq 1 ]
  [ "$(grep -Ec 'github/codeql-action/(init|analyze|upload-sarif)@[0-9a-f]{40}' "$WORKFLOW")" -eq 3 ]
  [ "$ours" = "$theirs" ]
}

@test "Dependabot's github-actions updates cover .github/workflows, where the reusable lives" {
  [ "$(yq -r '[.updates[] | select(.package-ecosystem == "github-actions" and .directory == "/")] | length' "$REPO_ROOT/.github/dependabot.yml")" -eq 1 ]
  run yq -r '[.updates[] | select(.package-ecosystem == "github-actions" and .directory == "/") | .ignore[]?.dependency-name] | join(",")' "$REPO_ROOT/.github/dependabot.yml"
  [[ "$output" != *"github/codeql-action"* ]]
}

# ── the org tooling is the reusable's own commit, never the caller's ──────

@test "both tooling checkouts read combsmith/.github at job.workflow_sha, without credentials" {
  local job name step
  for job in detect analyze; do
    name="$(_yq ".jobs.$job.steps[] | select(.with.repository == \"combsmith/.github\") | .name")"
    [ -n "$name" ] || { echo "$job: no tooling checkout"; return 1; }
    step="$(_step "$job" "$name")"
    [ "$(jq -r '.with.ref' <<< "$step")" = "\${{ job.workflow_sha }}" ]
    [ "$(jq -r '.with."persist-credentials"' <<< "$step")" = "false" ]
    [ "$(jq -r '.with.path' <<< "$step")" = ".codeql-org-tooling" ]
  done
  run grep -nE 'pull_request\.head|head_ref|bash +"?(\./)?scripts/codeql-' "$WORKFLOW"
  [ "$status" -eq 1 ]
}

@test "the tooling checkouts fetch only the script each job runs" {
  [ "$(_step detect "$(_yq '.jobs.detect.steps[] | select(.with.repository == "combsmith/.github") | .name')" | jq -r '.with."sparse-checkout"')" = "scripts/codeql-detect-languages.sh" ]
  [ "$(_step analyze "$(_yq '.jobs.analyze.steps[] | select(.with.repository == "combsmith/.github") | .name')" | jq -r '.with."sparse-checkout"')" = "$(printf 'scripts/codeql-filter-org-pins.sh\nscripts/codeql-check-sarif-filter.sh\n')" ]
}

@test "each job that fetches tooling first refuses an unresolved reusable commit" {
  local job first
  for job in detect analyze; do
    first="$(_yq ".jobs.$job.steps[0].name")"
    [ "$first" = "Refuse an unresolved reusable commit" ] || { echo "$job: first step is '$first'"; return 1; }
  done
  [ "$(_yq '.jobs.detect.steps[0] | tojson')" = "$(_yq '.jobs.analyze.steps[0] | tojson')" ]
  [ "$(_yq '.jobs.detect.steps[0].env.WORKFLOW_SHA')" = "\${{ job.workflow_sha }}" ]
  local script
  script="$(_step_script 'Refuse an unresolved reusable commit')"
  WORKFLOW_SHA="" run bash -c "$script"
  [ "$status" -ne 0 ]
  WORKFLOW_SHA="main" run bash -c "$script"
  [ "$status" -ne 0 ]
  WORKFLOW_SHA="0123456789abcdef0123456789abcdef01234567" run bash -c "$script"
  [ "$status" -eq 0 ]
}

# ── step order ──────────────────────────────────────────────────────────────

@test "analyze does not upload; the filter, then the guard, then upload-sarif send the filtered file" {
  [ "$(_step analyze 'Perform CodeQL Analysis' | jq -r '.with.upload')" = "failure-only" ]
  local names
  names="$(_yq '.jobs.analyze.steps[].name' | tr '\n' '|')"
  [[ "$names" == *"Perform CodeQL Analysis|"*"Drop unpinned-tag results on org channel refs|Check that only org channel-ref unpinned-tag results were dropped|Upload CodeQL results|"* ]]
  local upload
  upload="$(_step analyze 'Upload CodeQL results')"
  [[ "$(jq -r '.uses' <<< "$upload")" == github/codeql-action/upload-sarif@* ]]
  [ "$(jq -r '.with.sarif_file' <<< "$upload")" = "\${{ runner.temp }}/codeql-sarif-filter/out.sarif" ]
  [ "$(jq -r '.with.category' <<< "$upload")" = "/language:\${{ matrix.language }}" ]
  [ "$(_step analyze 'Perform CodeQL Analysis' | jq -r '.with.category')" = "/language:\${{ matrix.language }}" ]
}

@test "the filter and guard steps read analyze's output and write the file upload-sarif sends" {
  [ "$(_step analyze 'Perform CodeQL Analysis' | jq -r '.with.output')" = "\${{ runner.temp }}/codeql-sarif" ]
  local f
  f="$(_step analyze 'Drop unpinned-tag results on org channel refs')"
  [ "$(jq -r '.env.SARIF_DIR' <<< "$f")" = "\${{ runner.temp }}/codeql-sarif" ]
  [ "$(jq -r '.env.SARIF_OUT' <<< "$f")" = "\${{ runner.temp }}/codeql-sarif-filter/out.sarif" ]
  [ "$(jq -r '.env.FILTER' <<< "$f")" = ".codeql-org-tooling/scripts/codeql-filter-org-pins.sh" ]
  [ "$(jq -r '.env.ORG' <<< "$f")" = "combsmith" ]
  local g
  g="$(_step analyze 'Check that only org channel-ref unpinned-tag results were dropped')"
  [ "$(jq -r '.env.SARIF_IN' <<< "$g")" = "$(jq -r '.env.SARIF_IN' <<< "$f")" ]
  [ "$(jq -r '.env.SARIF_OUT' <<< "$g")" = "$(jq -r '.env.SARIF_OUT' <<< "$f")" ]
  [ "$(jq -r '.env.CHECK' <<< "$g")" = ".codeql-org-tooling/scripts/codeql-check-sarif-filter.sh" ]
}

@test "the acceptance policy is in the pure script, not the workflow" {
  [ -x "$REPO_ROOT/scripts/codeql-check-sarif-filter.sh" ]
  run grep -n 'slurpfile\|unpinned-tag"' "$WORKFLOW"
  [ "$status" -eq 1 ]
}

# ── the filter step ─────────────────────────────────────────────────────────

@test "filter step: drops the org channel pin, keeps the @main org ref, the third-party pin and other rules" {
  _mixed "$SARIF_DIR/actions.sarif"
  _filter_step
  [ "$status" -eq 0 ]
  [ "$(jq -r '[.runs[0].results[].message.text] | join("\n")' "$SARIF_OUT")" = "$(printf '%s\n%s\n%s' "$MAIN_MSG" "$THIRD_MSG" "Potential unsafe checkout")" ]
  cmp "$SARIF_DIR/actions.sarif" "$SARIF_IN"
}

@test "filter step: the SARIF file name need not match the language id (javascript.sarif for javascript-typescript)" {
  _mixed "$SARIF_DIR/javascript.sarif"
  _filter_step
  [ "$status" -eq 0 ]
  [ "$(jq '.runs[0].results | length' "$SARIF_OUT")" -eq 3 ]
}

@test "filter step fails closed: no SARIF from analyze" {
  _filter_step
  [ "$status" -ne 0 ]
  [[ "$output" == *"exactly one SARIF"* ]]
  [ ! -e "$SARIF_OUT" ]
}

@test "filter step fails closed: more than one SARIF from analyze" {
  _mixed "$SARIF_DIR/a.sarif"
  _mixed "$SARIF_DIR/b.sarif"
  _filter_step
  [ "$status" -ne 0 ]
  [ ! -e "$SARIF_OUT" ]
}

@test "filter step fails closed: a SARIF the filter cannot read" {
  printf 'not json\n' > "$SARIF_DIR/actions.sarif"
  _filter_step
  [ "$status" -ne 0 ]
  [ ! -e "$SARIF_OUT" ]
}

@test "filter step fails closed: no filter script (never uploads unfiltered results)" {
  _mixed "$SARIF_DIR/actions.sarif"
  _filter_step "$SANDBOX/none/codeql-filter-org-pins.sh"
  [ "$status" -ne 0 ]
  [ ! -e "$SARIF_OUT" ]
}

# ── the guard ───────────────────────────────────────────────────────────────

@test "guard: passes the filter's own output and an unfiltered copy" {
  _mixed "$SARIF_DIR/actions.sarif"
  _filter_step
  [ "$status" -eq 0 ]
  _guard "$SARIF_OUT"
  [ "$status" -eq 0 ]
  _guard "$SARIF_IN"
  [ "$status" -eq 0 ]
}

@test "guard: the sourced function decides the same as the script" {
  _mixed "$SARIF_DIR/actions.sarif"
  _filter_step
  [ "$status" -eq 0 ]
  _guard_fn "$SARIF_OUT"
  [ "$status" -eq 0 ]
  _sarif "$SANDBOX/t.sarif"
  _guard_fn "$SANDBOX/t.sarif"
  [ "$status" -ne 0 ]
}

@test "guard script: refuses a wrong argument count" {
  run bash "$REPO_ROOT/scripts/codeql-check-sarif-filter.sh" onlyone
  [ "$status" -eq 2 ]
}

@test "guard: fails when an org ref that is not a channel tag (@main) is dropped" {
  _mixed "$SARIF_IN"
  jq 'del(.runs[0].results[1])' "$SARIF_IN" > "$SANDBOX/t.sarif"
  _guard "$SANDBOX/t.sarif"
  [ "$status" -ne 0 ]
}

@test "guard: fails when a third-party unpinned-tag result or another rule's result is dropped" {
  _mixed "$SARIF_IN"
  jq 'del(.runs[0].results[2])' "$SARIF_IN" > "$SANDBOX/t.sarif"
  _guard "$SANDBOX/t.sarif"
  [ "$status" -ne 0 ]
  jq 'del(.runs[0].results[3])' "$SARIF_IN" > "$SANDBOX/t.sarif"
  _guard "$SANDBOX/t.sarif"
  [ "$status" -ne 0 ]
}

@test "guard: fails when results are reordered, added, or the run metadata changes, or the output is not JSON" {
  _mixed "$SARIF_IN"
  jq '.runs[0].results |= reverse' "$SARIF_IN" > "$SANDBOX/t.sarif"
  _guard "$SANDBOX/t.sarif"
  [ "$status" -ne 0 ]
  jq '.runs[0].results += [.runs[0].results[2]]' "$SARIF_IN" > "$SANDBOX/t.sarif"
  _guard "$SANDBOX/t.sarif"
  [ "$status" -ne 0 ]
  jq '.runs[0].automationDetails.id = "/language:other/"' "$SARIF_IN" > "$SANDBOX/t.sarif"
  _guard "$SANDBOX/t.sarif"
  [ "$status" -ne 0 ]
  printf 'x\n' > "$SANDBOX/t.sarif"
  _guard "$SANDBOX/t.sarif"
  [ "$status" -ne 0 ]
}

# ── language detection ──────────────────────────────────────────────────────

# _detect_step OVERRIDE [GH_BEHAVIOUR] — run the reusable's detect step from $SRC
# with a stub `gh` that prints a languages object (or fails).
_detect_step() {
  local script
  script="$(_step_script 'Detect languages')"
  [ -n "$script" ] || { echo "detect step not found"; return 1; }
  mkdir -p "$SANDBOX/bin" "$SRC/.codeql-org-tooling/scripts"
  cp "$DETECT" "$SRC/.codeql-org-tooling/scripts/"
  if [[ "${2:-ok}" == fail ]]; then
    printf '#!/usr/bin/env bash\necho "gh: HTTP 403" >&2\nexit 1\n' > "$SANDBOX/bin/gh"
  else
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" > "%s/gh-args"\nprintf "%%s\\n" "{\\"Python\\": 10, \\"Shell\\": 2}"\n' "$SANDBOX" > "$SANDBOX/bin/gh"
  fi
  chmod +x "$SANDBOX/bin/gh"
  : > "$SANDBOX/github-output"
  (cd "$SRC" && LANGUAGES_OVERRIDE="$1" GH_TOKEN=x GITHUB_REPOSITORY=combsmith/example \
    GITHUB_OUTPUT="$SANDBOX/github-output" RUNNER_TEMP="$SANDBOX" PATH="$SANDBOX/bin:$PATH" \
    bash -c "$script") > "$SANDBOX/step-out" 2>&1
}

_matrix_output() {
  sed -n 's/^matrix=//p' "$SANDBOX/github-output"
}

@test "detect step: detects from the repository languages API and the caller's .github/workflows" {
  run _detect_step ''
  [ "$status" -eq 0 ]
  [ "$(cat "$SANDBOX/gh-args")" = "api repos/combsmith/example/languages" ]
  [ "$(_matrix_output | jq -r '[.include[].language] | join(",")')" = "actions,python" ]
}

@test "detect step: the languages input overrides detection without calling the API" {
  run _detect_step 'go'
  [ "$status" -eq 0 ]
  [ ! -e "$SANDBOX/gh-args" ]
  [ "$(_matrix_output | jq -r '[.include[].language] | join(",")')" = "go" ]
}

@test "detect step fails closed: the languages API fails" {
  run _detect_step '' fail
  [ "$status" -ne 0 ]
  [ -z "$(_matrix_output)" ]
}

@test "detect step fails closed: an unknown override language" {
  run _detect_step 'cobol'
  [ "$status" -ne 0 ]
  [ -z "$(_matrix_output)" ]
}

@test "detect job exposes the matrix as an output" {
  [ "$(_yq '.jobs.detect.outputs.matrix')" = "\${{ steps.detect.outputs.matrix }}" ]
  [ "$(_step detect 'Detect languages' | jq -r '.id')" = "detect" ]
  [ "$(_step detect 'Detect languages' | jq -r '.env.LANGUAGES_OVERRIDE')" = "\${{ inputs.languages }}" ]
}

# ── the CodeQL job ──────────────────────────────────────────────────────────

@test "the last job is named CodeQL, always runs, and needs detect and analyze" {
  [ "$(_yq '.jobs | keys | .[-1]')" = "CodeQL" ]
  [ "$(_yq '.jobs.CodeQL.name')" = "CodeQL" ]
  [ "$(_yq '.jobs.CodeQL.if')" = "always()" ]
  [ "$(_yq '.jobs.CodeQL.needs | sort | join(",")')" = "analyze,detect" ]
}

@test "the CodeQL job passes only when detect and every analysis succeeded" {
  local script
  script="$(_step_script 'Require detection and every language analysis to succeed')"
  [ -n "$script" ]
  DETECT_RESULT=success ANALYZE_RESULT=success run bash -c "$script"
  [ "$status" -eq 0 ]
  local d a
  for d in success failure cancelled skipped; do
    for a in success failure cancelled skipped; do
      [[ "$d" == success && "$a" == success ]] && continue
      DETECT_RESULT="$d" ANALYZE_RESULT="$a" run bash -c "$script"
      [ "$status" -ne 0 ] || { echo "passed with detect=$d analyze=$a"; return 1; }
    done
  done
}

# ── the caller stub template ────────────────────────────────────────────────

@test "stub: calls the reusable at the codeql/v1-stable channel" {
  [ -f "$STUB" ]
  grep -Eq '^[[:space:]]+uses: combsmith/\.github/\.github/workflows/codeql-reusable\.yml@codeql/v1-stable  # NOSONAR\(githubactions:S7637\) first-party channel ref$' "$STUB"
}

@test "stub: triggers on push, pull_request, merge_group and a weekly schedule" {
  [ "$(_yq '.on | keys | sort | join(",")' "$STUB")" = "merge_group,pull_request,push,schedule" ]
  [ "$(_yq '.on.schedule | length' "$STUB")" -eq 1 ]
  [ "$(_yq '.on.push.branches | join(",")' "$STUB")" = "main" ]
}

@test "stub: grants the reusable's permissions and forwards no inputs" {
  [ "$(_yq '.permissions | length' "$STUB")" = "0" ]
  local job
  job="$(_yq '.jobs | keys | .[0]' "$STUB")"
  [ "$(_yq '.jobs | length' "$STUB")" -eq 1 ]
  [ "$(_yq ".jobs.$job.permissions | to_entries | map(.key + \"=\" + .value) | sort | join(\",\")" "$STUB")" = "actions=read,contents=read,security-events=write" ]
  [ "$(_yq ".jobs.$job.with" "$STUB")" = "null" ]
  [ "$(_yq ".jobs.$job.secrets" "$STUB")" = "null" ]
}

@test "stub: not yet deployed fleet-wide (the standard changes in a later step)" {
  run grep -nE '^[[:space:]]+codeql\.yml$' "$REPO_ROOT/scripts/deploy-standard-workflows.sh"
  [ "$status" -eq 1 ]
}
