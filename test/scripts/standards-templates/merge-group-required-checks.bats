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

fleet_required_contexts() {
  local f files=()
  for f in "${FLEET_RULESETS[@]}"; do files+=("${RULESETS_DIR}/${f}"); done
  jq -r '.rules[]? | select(.type == "required_status_checks")
         | .parameters.required_status_checks[].context' "${files[@]}" | sort -u
}

@test "every context the fleet rulesets require has a template or a recorded exception" {
  local missing=() ctx entry found
  while IFS= read -r ctx; do
    found=0
    for entry in "${TEMPLATE_PROVIDERS[@]}" "${NO_TEMPLATE[@]}"; do
      [ "${entry%%|*}" = "$ctx" ] && found=1
    done
    [ "$found" -eq 1 ] || missing+=("$ctx")
  done < <(fleet_required_contexts)
  if [ "${#missing[@]}" -ne 0 ]; then
    printf 'fleet required context with no template -> %s\n' "${missing[@]}"
    return 1
  fi
  [ "$(fleet_required_contexts | wc -l)" -ge 5 ] || { echo "expected >=5 fleet contexts"; return 1; }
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

@test "the sonarcloud template names the base branch on a merge queue run" {
  # Without it every queued PR is recorded as a new long-lived branch in
  # SonarCloud. Same wiring as this repo's own .github/workflows/sonarcloud.yml.
  local f="${WF_DIR}/sonarcloud.yml" n
  grep -v '^[[:space:]]*#' "$f" | grep -Fq 'github.event.merge_group.base_ref' \
    || { echo "no step reads github.event.merge_group.base_ref"; return 1; }
  n="$(grep -v '^[[:space:]]*#' "$f" | grep -c -- '-Dsonar.branch.name=')"
  # Both the first scan and its retry must pass the argument.
  [ "$n" -eq 2 ] || { echo "expected sonar.branch.name on scan and retry, found ${n}"; return 1; }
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
    group="$(awk '
      /^concurrency:/ { on = 1; next }
      on && /^[^[:space:]]/ { on = 0 }
      on && /^  group:/ { sub(/^  group:[[:space:]]*/, ""); print; exit }
    ' "$f")"
    [ -z "$group" ] && continue
    seen=$((seen + 1))
    case "$group" in
      *github.ref*) ;;
      *) violations+=("${wf}: concurrency group '${group}' is not keyed on github.ref") ;;
    esac
  done
  if [ "${#violations[@]}" -ne 0 ]; then
    printf 'shared concurrency group -> %s\n' "${violations[@]}"
    return 1
  fi
  # Positive control: the matcher must find the groups codeql.yml and
  # nosonar-marker-gate.yml declare, or the check above is vacuous.
  [ "$seen" -ge 2 ] || { echo "expected >=2 concurrency groups, found ${seen}"; return 1; }
}
