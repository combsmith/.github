#!/usr/bin/env bats
# Template-guard for `merge_group` on the org-standard required-check caller-stub
# templates under standards/workflows/ (#1157).
#
# A GitHub merge queue only merges a PR once its required status checks report on
# the queue's temporary `gh-readonly-queue/*` ref, which means every workflow that
# provides a required check MUST trigger on the `merge_group` event. These org
# required-check templates are owned here:
#
#   - agent-shield.yml       → required check `agent-shield / AgentShield`
#   - dependency-audit.yml   → required check `dependency-audit / Audit gate`
#   - nosonar-marker-gate.yml → required check
#                              `nosonar-marker-gate / nosonar-marker-gate` (#1669),
#                              required org-wide by code-quality (#1671)
#   - codeql.yml             → required check `CodeQL / CodeQL` in the repos
#                              code-quality-codeql-reusable targets (#1706)
#   - sonarcloud.yml         → required check `SonarCloud` (merge-queue ADR §3.3;
#                              not a thin caller, but adopters copy it verbatim)
#
# Every context the FLEET rulesets require (code-quality.json and
# code-quality-codeql-reusable.json) must map to one of these templates or to a
# recorded exception below, so a context added to a fleet ruleset without a
# merge_group-ready template fails here before a queue can stall on it.
# Repo-declared checks (.github/required-checks.json) live in each repo and are
# checked by the compliance audit, not here.
#
# Consumer repos may NOT add `merge_group` themselves (the stubs forbid editing
# trigger events), so the trigger belongs in the template. This guard fails in CI
# the moment any required-check stub loses its `merge_group` trigger or renames
# the job that provides the required-status-check context.

REPO_ROOT="$(cd -- "${BATS_TEST_DIRNAME}/../../.." && pwd)"
WF_DIR="${REPO_ROOT}/standards/workflows"

# workflow-file : required-check job id (the job name is the required-status-check
# context and MUST NOT change — see each stub's header).
REQUIRED_CHECK_STUBS=(
  "agent-shield.yml:agent-shield"
  "dependency-audit.yml:dependency-audit"
  "nosonar-marker-gate.yml:nosonar-marker-gate"
  "codeql.yml:codeql"
  "sonarcloud.yml:sonarcloud"
)

RULESETS_DIR="${REPO_ROOT}/standards/rulesets"
# The org rulesets that require checks across the fleet (not only the meta-repos).
FLEET_RULESETS=(code-quality.json code-quality-codeql-reusable.json)
# Rulesets that require checks only on the meta-repos, whose own workflows are
# guarded by test/workflows/required-checks/merge-group.bats instead.
META_REPO_RULESETS=(duplicate-decl-gate.json)

# required-check context | template that provides it
TEMPLATE_PROVIDERS=(
  "SonarCloud|sonarcloud.yml"
  "CodeQL / CodeQL|codeql.yml"
  "agent-shield / AgentShield|agent-shield.yml"
  "dependency-audit / Audit gate|dependency-audit.yml"
  "nosonar-marker-gate / nosonar-marker-gate|nosonar-marker-gate.yml"
)

# required-check context | why no template provides it
NO_TEMPLATE=(
  "CodeQL|CodeQL default setup (no workflow file). It cannot report on merge_group, so such a repo moves to the codeql.yml stub (code-quality-codeql-reusable) before it joins a queue"
)

# Print the top-level `merge_group` trigger key line ONLY when it is a direct
# child of the top-level `on:` block (at that block's own child indentation) —
# never a key nested under another trigger, a `#` comment, or a prose mention.
# A bare `grep` for `merge_group:` at any indentation/location would falsely
# pass on such a nested key even when `on:` lacks the event (#1157).
merge_group_lines() {
  awk '
    /^on:[[:space:]]*$/       { in_on = 1; child = 0; next }
    /^[^[:space:]#]/          { in_on = 0 }
    in_on && /^[[:space:]]*#/ { next }
    in_on && /^[ ]+[^[:space:]]/ {
      match($0, /^[ ]+/); ind = RLENGTH
      if (child == 0) child = ind
      if (ind == child && $0 ~ /^[ ]+merge_group:[[:space:]]*$/)
        print FNR ":" $0
    }
  ' "$1"
}

# Print `jobs.<id>:` header lines for the given job id at jobs-child indentation.
job_header_lines() {
  local file="$1" job="$2"
  grep -E "^[[:space:]]+${job}:[[:space:]]*$" "$file" || true
}

@test "every required-check stub template triggers on merge_group" {
  local violations=()
  local entry wf f
  for entry in "${REQUIRED_CHECK_STUBS[@]}"; do
    wf="${entry%%:*}"
    f="${WF_DIR}/${wf}"
    [ -f "$f" ] || { violations+=("${wf}: template missing"); continue; }
    if [ -z "$(merge_group_lines "$f")" ]; then
      violations+=("${wf}: no top-level 'merge_group:' trigger in on: block")
    fi
  done
  if [ "${#violations[@]}" -ne 0 ]; then
    printf 'missing merge_group trigger -> %s\n' "${violations[@]}"
    return 1
  fi
}

@test "required-check stub job names are unchanged (required-status-check contexts)" {
  # The job id is the left half of `<job-id> / <reusable-job-name>` in the
  # required-status-check context, so renaming it silently breaks branch
  # protection / the merge queue. Adding merge_group must not touch it.
  local violations=()
  local entry wf job f
  for entry in "${REQUIRED_CHECK_STUBS[@]}"; do
    wf="${entry%%:*}"
    job="${entry#*:}"
    f="${WF_DIR}/${wf}"
    [ -f "$f" ] || { violations+=("${wf}: template missing"); continue; }
    if [ -z "$(job_header_lines "$f" "$job")" ]; then
      violations+=("${wf}: required-check job '${job}:' not found")
    fi
  done
  if [ "${#violations[@]}" -ne 0 ]; then
    printf 'required-check job name drift -> %s\n' "${violations[@]}"
    return 1
  fi
}

@test "merge_group_lines ignores a nested merge_group and requires a real on: child" {
  # Negative control: a `merge_group:` nested under another trigger (not a direct
  # child of the top-level `on:` block) must NOT count as the required trigger.
  local nested pos
  nested="$(mktemp)"
  pos="$(mktemp)"
  printf 'on:\n  push:\n    branches: [main]\n    merge_group:\njobs:\n  x:\n    runs-on: ubuntu-latest\n' > "$nested"
  printf 'on:\n  push:\n    branches: [main]\n  merge_group:\njobs:\n  x:\n    runs-on: ubuntu-latest\n' > "$pos"
  [ -z "$(merge_group_lines "$nested")" ] || { echo "nested merge_group wrongly matched"; rm -f "$nested" "$pos"; return 1; }
  [ -n "$(merge_group_lines "$pos")" ]    || { echo "top-level merge_group not matched"; rm -f "$nested" "$pos"; return 1; }
  rm -f "$nested" "$pos"
}

@test "the guard actually inspects the required-check stub templates" {
  # Positive control: fail loudly if the stub list or the WF_DIR path is wrong,
  # so the checks above can never pass vacuously.
  [ "${#REQUIRED_CHECK_STUBS[@]}" -ge 2 ] || { echo "expected >=2 required-check stubs"; return 1; }
  local entry wf
  for entry in "${REQUIRED_CHECK_STUBS[@]}"; do
    wf="${entry%%:*}"
    [ -f "${WF_DIR}/${wf}" ] || { echo "required-check stub template not found: ${wf}"; return 1; }
  done
}

# Fails (no output) when a listed ruleset is missing or unreadable, so a renamed
# file cannot silently drop its contexts from the check.
fleet_required_contexts() {
  local f files=() out
  for f in "${FLEET_RULESETS[@]}"; do
    [ -f "${RULESETS_DIR}/${f}" ] || { echo "fleet ruleset missing: ${f}" >&2; return 1; }
    files+=("${RULESETS_DIR}/${f}")
  done
  out="$(jq -r '.rules[]? | select(.type == "required_status_checks")
         | .parameters.required_status_checks[].context' "${files[@]}")" || return 1
  sort -u <<< "$out"
}

@test "every ruleset that requires checks is classed as fleet or meta-repo" {
  # A new ruleset with required contexts must be added to FLEET_RULESETS (so its
  # contexts need a template) or to META_REPO_RULESETS, never neither.
  local unclassed=() f base listed n l
  for f in "${RULESETS_DIR}"/*.json; do
    base="$(basename "$f")"
    n="$(jq '[.rules[]? | select(.type == "required_status_checks")
              | .parameters.required_status_checks[]] | length' "$f")"
    [ "$n" -gt 0 ] || continue
    listed=0
    for l in "${FLEET_RULESETS[@]}" "${META_REPO_RULESETS[@]}"; do
      [ "$l" = "$base" ] && listed=1
    done
    [ "$listed" -eq 1 ] || unclassed+=("$base")
  done
  if [ "${#unclassed[@]}" -ne 0 ]; then
    printf 'ruleset with required checks in neither list -> %s\n' "${unclassed[@]}"
    return 1
  fi
  # A meta-repo ruleset must really be scoped to the meta-repos.
  for base in "${META_REPO_RULESETS[@]}"; do
    jq -e '.conditions.repository_name.include
           | length > 0 and all(. == ".github" or . == ".github-private")' \
      "${RULESETS_DIR}/${base}" >/dev/null \
      || { echo "${base} is listed as meta-repo-only but targets other repos"; return 1; }
  done
}

@test "every context the fleet rulesets require has a template or a recorded exception" {
  local missing=() ctx entry found contexts
  contexts="$(fleet_required_contexts)" || { echo "cannot read the fleet rulesets"; return 1; }
  while IFS= read -r ctx; do
    found=0
    for entry in "${TEMPLATE_PROVIDERS[@]}" "${NO_TEMPLATE[@]}"; do
      [ "${entry%%|*}" = "$ctx" ] && found=1
    done
    [ "$found" -eq 1 ] || missing+=("$ctx")
  done <<< "$contexts"
  if [ "${#missing[@]}" -ne 0 ]; then
    printf 'fleet required context with no template -> %s\n' "${missing[@]}"
    return 1
  fi
  [ "$(wc -l <<< "$contexts")" -ge 5 ] || { echo "expected >=5 fleet contexts"; return 1; }
}

@test "fleet_required_contexts fails when a fleet ruleset is missing" {
  # Assign the array on its own line: a command-prefix assignment
  # (`FLEET_RULESETS=(a b) run ...`) sets one string, parentheses included.
  FLEET_RULESETS=(code-quality.json no-such-ruleset.json)
  run fleet_required_contexts
  [ "$status" -ne 0 ]
  [[ "$output" == *"fleet ruleset missing: no-such-ruleset.json"* ]]
  # Positive control: the same two-element form with real files succeeds.
  FLEET_RULESETS=(code-quality.json code-quality-codeql-reusable.json)
  run fleet_required_contexts
  [ "$status" -eq 0 ]
  [ -n "$output" ]
}

# Succeeds when the `merge_group:` key under `on:` has any non-blank, non-comment
# line indented deeper than itself, whatever the indentation width.
merge_group_has_nested_keys() {
  awk '
    /^[ ]+merge_group:[[:space:]]*$/ { match($0, /^[ ]+/); base = RLENGTH; seen = 1; next }
    seen && /^[[:space:]]*(#.*)?$/   { next }
    seen { match($0, /^[ ]*/); if (RLENGTH > base) bad = 1; seen = 0 }
    END { exit bad ? 0 : 1 }
  ' "$1"
}

# Print every concurrency group in a workflow, at workflow or job scope, in block
# (`group:` child), flow-map (`{group: x}`, on one line or spread over several)
# or scalar (`concurrency: x`) form.
concurrency_groups() {
  awk '
    function indent(l) { match(l, /^[ ]*/); return RLENGTH }
    function clean(v) {
      sub(/^[[:space:]]+/, "", v); sub(/[[:space:]]+#.*$/, "", v)
      sub(/[[:space:]]+$/, "", v); return v
    }
    # A ${{ ... }} expression is one unit: its braces neither end the flow map
    # nor cut the group value.
    function flow_group(v,  g) {
      if (match(v, /group:[[:space:]]*(\$\{\{[^}]*\}\}|[^,}])+/)) {
        g = substr(v, RSTART + 6, RLENGTH - 6); print clean(g)
      }
    }
    function flow_closed(v) { gsub(/\$\{\{[^}]*\}\}/, "", v); return v ~ /\}/ }
    function flow_start(v) {
      if (flow_closed(v)) flow_group(v)
      else { inflow = 1; flow = v }
    }
    /^[[:space:]]*#/ { next }
    inflow {
      flow = flow " " clean($0)
      if (flow_closed(flow)) { inflow = 0; flow_group(flow) }
      next
    }
    inblk && /^[[:space:]]*$/ { next }
    inblk && indent($0) <= cind { inblk = 0 }
    inblk && /^[[:space:]]+group:/ { v = $0; sub(/^[[:space:]]+group:/, "", v); print clean(v); next }
    inblk && /^[[:space:]]+\{/ { inblk = 0; flow_start(clean($0)); next }
    /^[[:space:]]*concurrency:/ {
      v = $0; sub(/^[[:space:]]*concurrency:/, "", v); v = clean(v)
      if (v == "") { inblk = 1; cind = indent($0) }
      else if (v ~ /^\{/) flow_start(v)
      else print v
    }
    # An unterminated flow map is reported as a group no ref check accepts.
    END { if (inflow) print "<unterminated concurrency flow map>" }
  ' "$1"
}

# Succeeds when the group text contains the real ${{ github.ref }} context (not
# github.ref_type / github.ref_name, which do not identify one queue ref).
group_keyed_on_ref() {
  grep -Eq '\$\{\{[^}]*github\.ref([^._A-Za-z0-9]|$)' <<< "$1"
}

@test "the merge_group trigger in a required-check template carries no filter" {
  # A filtered trigger can skip the workflow for some queue entries, which leaves
  # the required check unreported for exactly those entries.
  local violations=() entry wf f
  for entry in "${REQUIRED_CHECK_STUBS[@]}"; do
    wf="${entry%%:*}"; f="${WF_DIR}/${wf}"
    [ -f "$f" ] || continue
    if merge_group_has_nested_keys "$f"; then
      violations+=("${wf}: merge_group has nested keys")
    fi
  done
  if [ "${#violations[@]}" -ne 0 ]; then
    printf 'filtered merge_group trigger -> %s\n' "${violations[@]}"
    return 1
  fi
}

@test "every template provider is a guarded required-check stub" {
  # A provider in TEMPLATE_PROVIDERS that is not in REQUIRED_CHECK_STUBS would
  # escape the merge_group and job-name checks above.
  local missing=() entry wf stub found
  for entry in "${TEMPLATE_PROVIDERS[@]}"; do
    wf="${entry#*|}"; found=0
    for stub in "${REQUIRED_CHECK_STUBS[@]}"; do
      [ "${stub%%:*}" = "$wf" ] && found=1
    done
    [ "$found" -eq 1 ] || missing+=("$wf")
  done
  if [ "${#missing[@]}" -ne 0 ]; then
    printf 'template provider not in REQUIRED_CHECK_STUBS -> %s\n' "${missing[@]}"
    return 1
  fi
}

@test "the sonarcloud template's job still reports as SonarCloud" {
  grep -Eq '^    name: SonarCloud[[:space:]]*$' "${WF_DIR}/sonarcloud.yml"
}

# Succeeds when the sonarcloud job wires merge_group.base_ref into the scans:
# the `branch` step reads it (env BASE_REF) and writes the `name` output, and
# both scanner steps (`sonar` and `sonar_retry`) pass that output as
# sonar.branch.name in their `with.args`. Prints what is missing otherwise.
sonar_branch_wiring() {
  local f="$1" id args base run
  command -v yq >/dev/null || { echo "yq (mikefarah) is required"; return 1; }
  base="$(yq '.jobs.sonarcloud.steps[] | select(.id == "branch") | .env.BASE_REF // ""' "$f")"
  [[ "$base" == *'github.event.merge_group.base_ref'* ]] \
    || { echo "step 'branch' does not read github.event.merge_group.base_ref into BASE_REF"; return 1; }
  run="$(yq '.jobs.sonarcloud.steps[] | select(.id == "branch") | .run // ""' "$f")"
  [[ "$run" == *'name=${BASE_REF'*'GITHUB_OUTPUT'* ]] \
    || { echo "step 'branch' does not write the name output from BASE_REF"; return 1; }
  for id in sonar sonar_retry; do
    [ "$(yq ".jobs.sonarcloud.steps[] | select(.id == \"${id}\") | .uses // \"\"" "$f")" != "" ] \
      || { echo "scanner step '${id}' not found"; return 1; }
    args="$(yq ".jobs.sonarcloud.steps[] | select(.id == \"${id}\") | .with.args // \"\"" "$f")"
    [[ "$args" == *"-Dsonar.branch.name={0}', steps.branch.outputs.name"* ]] \
      || { echo "scanner step '${id}' does not pass steps.branch.outputs.name as sonar.branch.name"; return 1; }
  done
}

@test "the sonarcloud template names the base branch on a merge queue run" {
  # Without it every queued PR is recorded as a new long-lived branch in
  # SonarCloud. Same wiring as this repo's own .github/workflows/sonarcloud.yml.
  run sonar_branch_wiring "${WF_DIR}/sonarcloud.yml"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "sonar_branch_wiring rejects wiring that is not on the scan steps" {
  # Negative control: the literals present only in an unused step, with the
  # scans not passing the branch, must fail.
  local f
  f="$(mktemp)"
  # The decoy step carries the exact strings the check looks for.
  DECOY="echo \${{ github.event.merge_group.base_ref }} \${{ format('-Dsonar.branch.name={0}', steps.branch.outputs.name) }}" \
    yq '(.jobs.sonarcloud.steps[] | select(.id == "sonar" or .id == "sonar_retry") | .with.args) = "-Dsonar.qualitygate.wait=true"
      | .jobs.sonarcloud.steps += [{"name": "unused", "run": strenv(DECOY)}]' \
    "${WF_DIR}/sonarcloud.yml" > "$f"
  grep -Fq "{0}', steps.branch.outputs.name" "$f" || { rm -f "$f"; echo "decoy not written"; return 1; }
  run sonar_branch_wiring "$f"
  [ "$status" -ne 0 ] || { rm -f "$f"; echo "disconnected wiring accepted"; return 1; }
  [[ "$output" == *"scanner step 'sonar'"* ]] || { rm -f "$f"; echo "unexpected: $output"; return 1; }
  # And a branch step that no longer reads merge_group.base_ref.
  yq '(.jobs.sonarcloud.steps[] | select(.id == "branch") | .env.BASE_REF) = "${{ github.base_ref }}"' \
    "${WF_DIR}/sonarcloud.yml" > "$f"
  run sonar_branch_wiring "$f"
  [ "$status" -ne 0 ] || { rm -f "$f"; echo "branch step without merge_group.base_ref accepted"; return 1; }
  [[ "$output" == *"step 'branch' does not read"* ]] || { rm -f "$f"; echo "unexpected: $output"; return 1; }
  # And a branch step that writes an empty name instead of BASE_REF.
  yq '(.jobs.sonarcloud.steps[] | select(.id == "branch") | .run) = "echo \"name=\" >> \"$GITHUB_OUTPUT\" # BASE_REF unused"' \
    "${WF_DIR}/sonarcloud.yml" > "$f"
  run sonar_branch_wiring "$f"
  rm -f "$f"
  [ "$status" -ne 0 ] || { echo "branch step that drops BASE_REF accepted"; return 1; }
  [[ "$output" == *"does not write the name output"* ]] || { echo "unexpected: $output"; return 1; }
}

@test "the sonarcloud template header lists the merge_group trigger" {
  # The CONVENTIONS block is what adopters read; it must not describe the old
  # push + pull_request trigger set.
  local f="${WF_DIR}/sonarcloud.yml"
  grep -Eq '^#.*triggers:.*merge_group' "$f" || { echo "header triggers line does not name merge_group"; return 1; }
  ! grep -Eq '^#.*triggers: push \+ pull_request to main;' "$f" || { echo "stale header triggers line"; return 1; }
}

@test "no required-check template cancels runs through a shared concurrency group" {
  # A cancelled merge-group run ejects its queue entries (Factory decision 0206).
  # Each queue group runs on its own gh-readonly-queue/* ref, so a group keyed on
  # github.ref never spans two queue groups; a group without it can.
  local violations=() entry wf f group seen=0
  for entry in "${REQUIRED_CHECK_STUBS[@]}"; do
    wf="${entry%%:*}"; f="${WF_DIR}/${wf}"
    [ -f "$f" ] || continue
    while IFS= read -r group; do
      [ -z "$group" ] && continue
      seen=$((seen + 1))
      group_keyed_on_ref "$group" \
        || violations+=("${wf}: concurrency group '${group}' is not keyed on \${{ github.ref }}")
    done < <(concurrency_groups "$f")
  done
  if [ "${#violations[@]}" -ne 0 ]; then
    printf 'shared concurrency group -> %s\n' "${violations[@]}"
    return 1
  fi
  # Positive control: the matcher must find the groups codeql.yml and
  # nosonar-marker-gate.yml declare, or the check above is vacuous.
  [ "$seen" -ge 2 ] || { echo "expected >=2 concurrency groups, found ${seen}"; return 1; }
}

@test "concurrency_groups and group_keyed_on_ref catch shared groups in every form" {
  local f g
  f="$(mktemp)"
  printf 'concurrency: {group: shared, cancel-in-progress: true}\njobs:\n  a:\n    concurrency:\n      group: job-shared\n      cancel-in-progress: true\n    runs-on: x\n  b:\n    concurrency: scalar-shared\n  c:\n    concurrency: {\n      group: multiline-shared,\n      cancel-in-progress: true\n    }\n    runs-on: x\n' > "$f"
  g="$(concurrency_groups "$f")"; rm -f "$f"
  [ "$(wc -l <<< "$g")" -eq 4 ] || { echo "expected 4 groups, got: ${g}"; return 1; }
  grep -Fxq 'shared' <<< "$g"
  grep -Fxq 'job-shared' <<< "$g"
  grep -Fxq 'scalar-shared' <<< "$g"
  grep -Fxq 'multiline-shared' <<< "$g" || { echo "multiline flow map group missed: ${g}"; return 1; }
  # A ${{ }} expression before or inside group: must not end the flow map early;
  # a flow map opened on the line after `concurrency:` counts; an unterminated
  # one is reported (as a group no ref check accepts), never dropped.
  f="$(mktemp)"
  printf 'jobs:\n  a:\n    concurrency: {\n      cancel-in-progress: ${{ github.event_name == 1 }},\n      group: expr-before\n    }\n  b:\n    concurrency: {\n      group: ci-${{ github.workflow }}-${{ github.ref }},\n    }\n  c:\n    concurrency:\n      { group: next-line }\n' > "$f"
  g="$(concurrency_groups "$f")"; rm -f "$f"
  [ "$(wc -l <<< "$g")" -eq 3 ] || { echo "expected 3 groups, got: ${g}"; return 1; }
  grep -Fxq 'expr-before' <<< "$g" || { echo "group after an expression missed: ${g}"; return 1; }
  grep -Fxq 'ci-${{ github.workflow }}-${{ github.ref }}' <<< "$g" || { echo "expression group cut: ${g}"; return 1; }
  grep -Fxq 'next-line' <<< "$g" || { echo "next-line flow map missed: ${g}"; return 1; }
  f="$(mktemp)"
  printf 'concurrency: {\n  group: never-closed\n' > "$f"
  g="$(concurrency_groups "$f")"; rm -f "$f"
  [ -n "$g" ] || { echo "unterminated flow map dropped silently"; return 1; }
  if group_keyed_on_ref "$g"; then echo "unterminated flow map accepted: ${g}"; return 1; fi
  if group_keyed_on_ref 'codeql-${{ github.ref_type }}'; then echo "wrongly accepted: "'codeql-${{ github.ref_type }}'; return 1; fi
  if group_keyed_on_ref 'codeql-${{ github.ref_name }}'; then echo "wrongly accepted: "'codeql-${{ github.ref_name }}'; return 1; fi
  if group_keyed_on_ref 'sonarcloud'; then echo "wrongly accepted: "'sonarcloud'; return 1; fi
  group_keyed_on_ref 'codeql-${{ github.ref }}'
  group_keyed_on_ref 'x-${{ github.event_name }}-${{ github.ref }}'
}

@test "merge_group_has_nested_keys rejects any indentation of a nested key" {
  local f n
  for n in 3 5 6; do
    f="$(mktemp)"
    printf 'on:\n  merge_group:\n%*sbranches: [main]\njobs: {}\n' "$n" "" > "$f"
    merge_group_has_nested_keys "$f" || { rm -f "$f"; echo "indent ${n} not rejected"; return 1; }
    rm -f "$f"
  done
  f="$(mktemp)"
  printf 'on:\n  merge_group:\n  # c\n\n  push:\n    branches: [main]\n' > "$f"
  if merge_group_has_nested_keys "$f"; then rm -f "$f"; echo "bare merge_group flagged"; return 1; fi
  rm -f "$f"
}
