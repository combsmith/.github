#!/usr/bin/env bats
# Guard: no required-check workflow ever cancels a merge-group run (merge-queue
# ADR, .github-private#2998; Factory decision 0206).
#
# A merge queue ejects a group whose required check is cancelled, so a
# `cancel-in-progress: true` that can apply to a `merge_group` run turns a
# superseded or re-queued group into a failed one. Every workflow that provides
# a required check must have no concurrency cancel, `false`, or an expression
# that is false on `merge_group`. A per-ref group is fine.
#
# The set is derived, not hand-listed:
#   - every `required_status_checks` context in standards/rulesets/*.json (all
#     of them, code-quality-codeql-reusable.json included) and in this repo's
#     .github/required-checks.json when present;
#   - every required workflow path (`workflows` rules) in those rulesets.
# A context is provided by a job in .github/workflows/ (this repo) or
# standards/workflows/ (the templates other repos adopt) whose name equals it,
# or, for a reusable-workflow caller, whose name is the left half of
# `<caller> / <inner job>`. A reusable a provider calls in this repo is checked
# too, since its jobs can set their own concurrency. Every context must find at
# least one provider, so the guard cannot pass vacuously.

REPO_ROOT="$(cd -- "${BATS_TEST_DIRNAME}/../../.." && pwd)"
RULESETS_DIR="${RULESETS_DIR:-${REPO_ROOT}/standards/rulesets}"
DECLARED_CHECKS="${DECLARED_CHECKS:-${REPO_ROOT}/.github/required-checks.json}"
REPO_WF_DIR="${REPO_WF_DIR:-${REPO_ROOT}/.github/workflows}"
TEMPLATE_WF_DIR="${TEMPLATE_WF_DIR:-${REPO_ROOT}/standards/workflows}"

required_contexts() {
  {
    jq -r '.rules[]? | select(.type == "required_status_checks")
           | .parameters.required_status_checks[].context' "$RULESETS_DIR"/*.json
    if [ -f "$DECLARED_CHECKS" ]; then
      jq -r '.required_status_checks[].context' "$DECLARED_CHECKS"
    fi
  } | sort -u
}

# Required workflow files (`workflows` rules), as paths in this repo.
required_workflow_files() {
  jq -r '.rules[]? | select(.type == "workflows") | .parameters.workflows[].path' \
    "$RULESETS_DIR"/*.json | sort -u | while IFS= read -r p; do
      printf '%s/%s\n' "$REPO_ROOT" "$p"
    done
}

# One line per job: <file> TAB <job name or id> TAB <uses or empty>.
job_table() {
  local f
  for f in "$REPO_WF_DIR"/*.yml "$TEMPLATE_WF_DIR"/*.yml; do
    [ -f "$f" ] || continue
    yq -o=json -I=0 '.jobs // {}' "$f" \
      | jq -r --arg f "$f" 'to_entries[]
          | [$f, ((.value.name // .key) | tostring), (.value.uses // "")] | @tsv'
  done
}

# Files whose jobs provide <context>, one per line.
providers_of() {
  local ctx="$1"
  awk -F '\t' -v c="$ctx" '
    $2 == c || ($3 != "" && index(c, $2 " / ") == 1) { print $1 }
  ' <<< "$JOBS"
}

# The in-repo file a `uses:` value names, or nothing for an external one.
local_reusable() {
  local u="$1" p=""
  case "$u" in
    ./.github/workflows/*) p="${u#./.github/workflows/}" ;;
    combsmith/.github/.github/workflows/*@*) p="${u#combsmith/.github/.github/workflows/}"; p="${p%%@*}" ;;
  esac
  [ -z "$p" ] || printf '%s/%s\n' "$REPO_WF_DIR" "$p"
}

# Every required-check workflow file plus the in-repo reusables they call.
required_check_files() {
  local ctx f u
  {
    while IFS= read -r ctx; do providers_of "$ctx"; done < <(required_contexts)
    required_workflow_files
  } | sort -u | while IFS= read -r f; do
    printf '%s\n' "$f"
    [ -f "$f" ] || continue
    yq -o=json -I=0 '.jobs // {}' "$f" | jq -r '.[] | .uses // empty' \
      | while IFS= read -r u; do local_reusable "$u"; done
  done | sort -u
}

# Every cancel-in-progress value in the file (top level and per job), one per
# line; prints nothing when none is set.
cancel_values() {
  yq -r '[.concurrency, .jobs[].concurrency]
         | .[] | select(. != null and tag == "!!map")
         | .["cancel-in-progress"] | select(. != null)' "$1"
}

# 0 when a cancel-in-progress value can never cancel a merge_group run.
cancel_is_safe() {
  local v
  # Strip all whitespace and normalize quotes so spacing/quote style can't matter.
  v="$(tr -d '[:space:]' <<< "$1" | tr '"' "'")"
  case "$v" in
    false) return 0 ;;
    "\${{github.event_name!='merge_group'}}") return 0 ;;
    "\${{github.event_name=='pull_request'}}") return 0 ;;
    *) return 1 ;;
  esac
}

setup() {
  JOBS="$(job_table)"
}

@test "every required context has at least one provider workflow" {
  local missing=() ctx n=0
  while IFS= read -r ctx; do
    n=$((n + 1))
    [ -n "$(providers_of "$ctx")" ] || missing+=("$ctx")
  done < <(required_contexts)
  [ "$n" -gt 0 ] || { echo "no required contexts read from $RULESETS_DIR"; return 1; }
  if [ "${#missing[@]}" -ne 0 ]; then
    printf 'required context with no provider -> %s\n' "${missing[@]}"
    return 1
  fi
}

@test "no required-check workflow cancels in progress on merge_group" {
  local violations=() f v
  while IFS= read -r f; do
    [ -f "$f" ] || { violations+=("${f#"$REPO_ROOT"/}: missing"); continue; }
    while IFS= read -r v; do
      [ -n "$v" ] || continue
      cancel_is_safe "$v" || violations+=("${f#"$REPO_ROOT"/}: cancel-in-progress: ${v}")
    done < <(cancel_values "$f")
  done < <(required_check_files)
  if [ "${#violations[@]}" -ne 0 ]; then
    printf 'can cancel a merge_group run -> %s\n' "${violations[@]}"
    return 1
  fi
}

@test "the derived set covers the known required-check workflows" {
  # Positive control: if the derivation breaks, these known providers drop out
  # and this fails instead of the guard above passing on an empty set.
  run required_check_files
  [ "$status" -eq 0 ]
  local want
  for want in \
    .github/workflows/codeql.yml standards/workflows/codeql.yml \
    .github/workflows/codeql-reusable.yml \
    .github/workflows/duplicate-decl-gate.yml \
    .github/workflows/instruction-hygiene.yml .github/workflows/instruction-hygiene-reusable.yml \
    .github/workflows/nosonar-marker-gate.yml standards/workflows/nosonar-marker-gate.yml \
    .github/workflows/nosonar-marker-gate-reusable.yml \
    .github/workflows/agent-shield.yml standards/workflows/agent-shield.yml \
    .github/workflows/dependency-audit.yml standards/workflows/dependency-audit.yml \
    .github/workflows/sonarcloud.yml standards/workflows/sonarcloud.yml; do
    grep -qxF "${REPO_ROOT}/${want}" <<< "$output" || { echo "not derived: ${want}"; return 1; }
  done
}

@test "derivation: contexts, required workflows, callers and reusables from fixtures" {
  local d="${BATS_TEST_TMPDIR}"
  mkdir -p "$d/rulesets" "$d/repo" "$d/tpl"
  printf '{"rules":[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"plain"},{"context":"caller / inner"}]}},{"type":"workflows","parameters":{"workflows":[{"path":"req.yml"}]}}]}' > "$d/rulesets/a.json"
  printf '{"version":1,"required_status_checks":[{"context":"declared"}]}' > "$d/declared.json"
  printf 'jobs:\n  p:\n    name: plain\n    runs-on: x\n' > "$d/repo/plain.yml"
  printf 'jobs:\n  caller:\n    uses: ./.github/workflows/inner-reusable.yml\n' > "$d/tpl/caller.yml"
  printf 'jobs:\n  declared:\n    runs-on: x\n' > "$d/repo/declared.yml"
  printf 'jobs:\n  other:\n    name: plain-not\n    runs-on: x\n' > "$d/repo/other.yml"
  RULESETS_DIR="$d/rulesets" DECLARED_CHECKS="$d/declared.json" \
    REPO_WF_DIR="$d/repo" TEMPLATE_WF_DIR="$d/tpl"
  JOBS="$(job_table)"
  run required_check_files
  [ "$status" -eq 0 ]
  grep -qxF "$d/repo/plain.yml" <<< "$output"
  grep -qxF "$d/tpl/caller.yml" <<< "$output"
  grep -qxF "$d/repo/inner-reusable.yml" <<< "$output"
  grep -qxF "$d/repo/declared.yml" <<< "$output"
  grep -qxF "${REPO_ROOT}/req.yml" <<< "$output"
  if grep -qxF "$d/repo/other.yml" <<< "$output"; then echo "unrelated job matched"; return 1; fi
}

@test "cancel_values and cancel_is_safe catch an unsafe cancel" {
  # Negative control: a literal true, top level or per job, is reported and unsafe.
  local wf="${BATS_TEST_TMPDIR}/wf.yml"
  # shellcheck disable=SC2016  # the ${{ }} text is literal workflow YAML
  printf 'on:\n  merge_group:\nconcurrency:\n  group: g-${{ github.ref }}\n  cancel-in-progress: true\njobs:\n  x:\n    concurrency:\n      group: j\n      cancel-in-progress: ${{ github.event_name != '"'"'push'"'"' }}\n    runs-on: ubuntu-latest\n' > "$wf"
  run cancel_values "$wf"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  if cancel_is_safe "${lines[0]}"; then echo "top-level true accepted"; return 1; fi
  if cancel_is_safe "${lines[1]}"; then echo "!= 'push' accepted"; return 1; fi
  cancel_is_safe "false"
  cancel_is_safe "\${{ github.event_name != 'merge_group' }}"
}
