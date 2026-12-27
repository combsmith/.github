#!/usr/bin/env bats
# Guard: no required-check workflow ever cancels a merge-group run (merge-queue
# ADR, .github-private#2998; Factory decision 0206).
#
# A merge queue ejects a group whose required check is cancelled, so a
# `cancel-in-progress: true` that can apply to a `merge_group` run turns a
# superseded or re-queued group into a failed one. Every workflow that provides
# a required check must have no concurrency cancel, `false`, or an expression
# that is false on `merge_group`, and every concurrency group it sets must be
# per-ref: an allowlist of plain expressions with github.ref or
# github.ref_name among them (group_is_safe).
#
# The set is derived, not hand-listed:
#   - every `required_status_checks` context in standards/rulesets/*.json (all
#     of them, code-quality-codeql-reusable.json included) and in this repo's
#     .github/required-checks.json when present;
#   - every required workflow path (`workflows` rules) in those rulesets.
# A context is provided by a job in .github/workflows/ (this repo) or
# standards/workflows/ (the templates other repos adopt) whose name equals it,
# or, for a reusable-workflow caller, whose name is the left half of
# `<caller> / <inner job>` when the reusable it calls in this repo has that
# inner job (an external reusable fails closed). A reusable a provider calls
# in this repo is checked too, since its jobs can set their own concurrency;
# one in another repository is reported missing. Every context must find at
# least one provider, so the guard cannot pass vacuously.
#
# It checks the files in this checkout only. GitHub runs the revision a ruleset
# or a `uses: ...@<ref>` names (a published channel tag, or a template copy a
# consumer repo has not re-synced), so a pass here says nothing about a
# revision already deployed: verify those on a pilot merge group.

REPO_ROOT="$(cd -- "${BATS_TEST_DIRNAME}/../../.." && pwd)"
RULESETS_DIR="${RULESETS_DIR:-${REPO_ROOT}/standards/rulesets}"
DECLARED_CHECKS="${DECLARED_CHECKS:-${REPO_ROOT}/.github/required-checks.json}"
REPO_WF_DIR="${REPO_WF_DIR:-${REPO_ROOT}/.github/workflows}"
# combsmith/.github (standards/rulesets/README.md): a required workflow from any
# other repository cannot be checked here, so the guard fails on one.
THIS_REPO_ID="${THIS_REPO_ID:-1193782397}"
TEMPLATE_WF_DIR="${TEMPLATE_WF_DIR:-${REPO_ROOT}/standards/workflows}"

# jq reads the glob as one stream, so a malformed JSON stops it part-way: each
# read is captured and its status checked, so it fails instead of silently
# dropping the contexts in the files after it.
required_contexts() {
  local out decl=""
  out="$(jq -r '.rules[]? | select(.type == "required_status_checks")
                | .parameters.required_status_checks[].context' "$RULESETS_DIR"/*.json)" || return 1
  if [ -f "$DECLARED_CHECKS" ]; then
    decl="$(jq -r '.required_status_checks[].context' "$DECLARED_CHECKS")" || return 1
  fi
  printf '%s\n%s\n' "$out" "$decl" | sed '/^$/d' | sort -u
}

# Required workflow files (`workflows` rules), as paths in this repo. One from
# another repository prints a line that names it, which test 2 reports missing.
required_workflow_files() {
  local out p
  out="$(jq -r --arg id "$THIS_REPO_ID" '.rules[]? | select(.type == "workflows")
         | .parameters.workflows[]
         | if (.repository_id | tostring) == $id then .path
           else "OTHER-REPO(\(.repository_id)):\(.path)" end' "$RULESETS_DIR"/*.json)" || return 1
  while IFS= read -r p; do
    [ -z "$p" ] || printf '%s/%s\n' "$REPO_ROOT" "$p"
  done <<< "$out" | sort -u
}

# One line per job: <file> TAB <job name or id> TAB <uses or empty>.
job_table() {
  local f json
  for f in "$REPO_WF_DIR"/*.yml "$REPO_WF_DIR"/*.yaml "$TEMPLATE_WF_DIR"/*.yml "$TEMPLATE_WF_DIR"/*.yaml; do
    [ -f "$f" ] || continue
    # Read first so a parse failure is a failure, not an empty job list.
    json="$(yq -o=json -I=0 '.jobs // {}' "$f")" || return 1
    jq -r --arg f "$f" 'to_entries[]
          | [$f, ((.value.name // .key) | tostring), (.value.uses // "")] | @tsv' <<< "$json" || return 1
  done
}

# Files whose jobs provide <context>, one per line. Matching is on the raw
# `name:` text (or job id) on purpose: a matrix or expression name never
# matches, so such a context fails test 1 (closed) instead of passing. A caller
# (a job with `uses:`) never matches a plain context by its own name: it
# provides `<caller> / <inner>` only when the reusable it calls in this repo
# has a job named <inner>. A caller of an external reusable cannot be checked
# here: it prints `<repo>/EXTERNAL:<uses>`, which test 2 reports missing (fail
# closed, as for a required workflow in another repository).
providers_of() {
  local ctx="$1" f n u r
  while IFS=$'\t' read -r f n u; do
    [ -n "$f" ] || continue
    if [ -z "$u" ]; then
      [ "$n" != "$ctx" ] || printf '%s\n' "$f"
      continue
    fi
    case "$ctx" in "$n / "*) ;; *) continue ;; esac
    r="$(local_reusable "$u")"
    if [ -z "$r" ]; then
      printf '%s/EXTERNAL:%s\n' "$REPO_ROOT" "$u"
    elif awk -F '\t' -v r="$r" -v i="${ctx#"$n / "}" \
        '$1 == r && $2 == i { found = 1 } END { exit !found }' <<< "$JOBS"; then
      printf '%s\n' "$f"
    fi
  done <<< "$JOBS"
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

# Every required-check workflow file plus the in-repo reusables they call (one
# level: no current reusable calls another in-repo reusable). Fails when any
# read fails.
required_check_files() {
  local ctxs wfs files f uses u r ctx jobs_json out=""
  ctxs="$(required_contexts)" || return 1
  wfs="$(required_workflow_files)" || return 1
  files="$(
    while IFS= read -r ctx; do [ -z "$ctx" ] || providers_of "$ctx"; done <<< "$ctxs"
    printf '%s\n' "$wfs"
  )"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    out+="$f"$'\n'
    [ -f "$f" ] || continue
    jobs_json="$(yq -o=json -I=0 '.jobs // {}' "$f")" || return 1
    uses="$(jq -r '.[] | .uses // empty' <<< "$jobs_json")" || return 1
    while IFS= read -r u; do
      [ -n "$u" ] || continue
      r="$(local_reusable "$u")"
      # An external reusable cannot be checked here: test 2 reports it missing.
      out+="${r:-${REPO_ROOT}/EXTERNAL:${u}}"$'\n'
    done <<< "$uses"
  done <<< "$files"
  printf '%s' "$out" | sed '/^$/d' | sort -u
}

# Every cancel-in-progress value in the file (top level and per job), one per
# line; prints nothing when none is set.
cancel_values() {
  yq -r '[.concurrency, .jobs[].concurrency]
         | .[] | select(. != null and tag == "!!map")
         | .["cancel-in-progress"] | select(. != null)' "$1"
}

# Every concurrency group value in the file (top level and per job), one per
# line, as written: `concurrency: <group>` (the string form) or its `group:`.
group_values() {
  yq -r '[.concurrency, .jobs[].concurrency]
         | .[] | select(. != null)
         | (select(tag == "!!map") | .group // "") // .' "$1"
}

# 0 when a cancel-in-progress value can never cancel a merge_group run.
cancel_is_safe() {
  # Whitespace is only flexible outside the quoted literal, so a padded
  # 'merge_group ' (which GitHub compares literally) is not accepted.
  local v ws='[[:space:]]*' q="['\"]"
  v="$(sed -E 's/^[[:space:]]+|[[:space:]]+$//g' <<< "$1")"
  [ "$v" = "false" ] && return 0
  [[ "$v" =~ ^\$\{\{${ws}github\.event_name${ws}!=${ws}${q}merge_group${q}${ws}\}\}$ ]] && return 0
  [[ "$v" =~ ^\$\{\{${ws}github\.event_name${ws}==${ws}${q}pull_request${q}${ws}\}\}$ ]] && return 0
  return 1
}

# 0 when a concurrency group is per-ref, so each queue ref
# (gh-readonly-queue/<base>/pr-<n>-<sha>) gets its own group. An allowlist, not
# a text search: every ${{ }} in the group must be exactly github.ref,
# github.ref_name, or a plain context value that only splits groups further
# (github.workflow, github.repository, github.event_name, github.sha), and at
# least one must be github.ref or github.ref_name. Anything else (an
# event-only or literal group, a conditional that can collapse to a constant)
# fails: one group for every merge_group run lets a new run replace a pending one.
group_is_safe() {
  local rest="$1" e per_ref=1
  # Find the ${{ }} markers on the raw text (Actions does not read `${ {` or
  # `$ {{` as an expression); strip whitespace only inside each expression.
  while [[ "$rest" == *'${{'* ]]; do
    rest="${rest#*'${{'}"
    [[ "$rest" == *'}}'* ]] || return 1
    e="$(tr -d '[:space:]' <<< "${rest%%'}}'*}")"
    rest="${rest#*'}}'}"
    case "$e" in
      github.ref|github.ref_name) per_ref=0 ;;
      github.workflow|github.repository|github.event_name|github.sha) ;;
      *) return 1 ;;
    esac
  done
  return "$per_ref"
}

setup() {
  JOBS="$(job_table)" || { echo "could not read the workflow jobs"; return 1; }
}

@test "every required context has at least one provider workflow" {
  local missing=() ctx n=0 ctxs
  ctxs="$(required_contexts)" || { echo "could not read the required contexts"; return 1; }
  while IFS= read -r ctx; do
    [ -n "$ctx" ] || continue
    n=$((n + 1))
    [ -n "$(providers_of "$ctx")" ] || missing+=("$ctx")
  done <<< "$ctxs"
  [ "$n" -gt 0 ] || { echo "no required contexts read from $RULESETS_DIR"; return 1; }
  if [ "${#missing[@]}" -ne 0 ]; then
    printf 'required context with no provider -> %s\n' "${missing[@]}"
    return 1
  fi
}

@test "no required-check workflow cancels in progress on merge_group" {
  local violations=() f v g groups files vals
  files="$(required_check_files)" || { echo "could not derive the required-check workflows"; return 1; }
  while IFS= read -r f; do
    [ -f "$f" ] || { violations+=("${f#"$REPO_ROOT"/}: missing"); continue; }
    vals="$(cancel_values "$f")" || { echo "could not parse ${f#"$REPO_ROOT"/}"; return 1; }
    while IFS= read -r v; do
      [ -n "$v" ] || continue
      cancel_is_safe "$v" || violations+=("${f#"$REPO_ROOT"/}: cancel-in-progress: ${v}")
    done <<< "$vals"
    groups="$(group_values "$f")" || { echo "could not parse ${f#"$REPO_ROOT"/}"; return 1; }
    while IFS= read -r g; do
      [ -n "$g" ] || continue
      group_is_safe "$g" || violations+=("${f#"$REPO_ROOT"/}: group not per-ref: ${g}")
    done <<< "$groups"
  done <<< "$files"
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
  printf '{"rules":[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"plain"},{"context":"caller / inner"}]}},{"type":"workflows","parameters":{"workflows":[{"path":"req.yml","repository_id":1},{"path":"far.yml","repository_id":2}]}}]}' > "$d/rulesets/a.json"
  printf '{"version":1,"required_status_checks":[{"context":"declared"},{"context":"declared / inner"}]}' > "$d/declared.json"
  printf 'jobs:\n  p:\n    name: plain\n    runs-on: x\n' > "$d/repo/plain.yml"
  printf 'jobs:\n  caller:\n    uses: ./.github/workflows/inner-reusable.yml\n' > "$d/tpl/caller.yml"
  printf 'jobs:\n  declared:\n    uses: combsmith/.github/.github/workflows/pinned-reusable.yml@x/v1-stable\n' > "$d/tpl/declared-stub.yml"
  printf 'jobs:\n  declared:\n    runs-on: x\n' > "$d/repo/declared.yml"
  printf 'jobs:\n  other:\n    name: plain-not\n    runs-on: x\n' > "$d/repo/other.yml"
  printf 'on:\n  workflow_call:\njobs:\n  inner:\n    runs-on: x\n' > "$d/repo/inner-reusable.yml"
  printf 'on:\n  workflow_call:\njobs:\n  i:\n    name: inner\n    runs-on: x\n' > "$d/repo/pinned-reusable.yml"
  RULESETS_DIR="$d/rulesets" DECLARED_CHECKS="$d/declared.json" \
    REPO_WF_DIR="$d/repo" TEMPLATE_WF_DIR="$d/tpl" THIS_REPO_ID=1
  JOBS="$(job_table)"
  run required_check_files
  [ "$status" -eq 0 ]
  grep -qxF "$d/repo/plain.yml" <<< "$output"
  grep -qxF "$d/tpl/caller.yml" <<< "$output"
  grep -qxF "$d/repo/inner-reusable.yml" <<< "$output"
  grep -qxF "$d/repo/declared.yml" <<< "$output"
  grep -qxF "${REPO_ROOT}/req.yml" <<< "$output"
  grep -qxF "$d/repo/pinned-reusable.yml" <<< "$output"
  grep -qxF "${REPO_ROOT}/OTHER-REPO(2):far.yml" <<< "$output"
  if grep -qxF "$d/repo/other.yml" <<< "$output"; then echo "unrelated job matched"; return 1; fi
  # A caller provides "<caller> / <inner>" only when its in-repo reusable has
  # that job (a mistyped inner name finds no provider); an external reusable
  # cannot be read here, so its caller yields EXTERNAL:<uses> (fail closed).
  [ -n "$(providers_of "caller / inner")" ]
  [ -z "$(providers_of "caller / typo")" ]
  printf 'jobs:\n  ext:\n    uses: other-org/x/.github/workflows/r.yml@v1\n' > "$d/tpl/ext.yml"
  JOBS="$(job_table)"
  [ "$(providers_of "ext / anything")" = "${REPO_ROOT}/EXTERNAL:other-org/x/.github/workflows/r.yml@v1" ]
  # ...and that line reaches the derived set, where test 2 reports it missing,
  # as does an external reusable called by a required provider.
  printf '{"rules":[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"ext / anything"}]}}]}' > "$d/rulesets/c.json"
  printf 'jobs:\n  p:\n    name: plain\n    runs-on: x\n  q:\n    uses: other-org/y/.github/workflows/z.yml@v2\n' > "$d/repo/plain.yml"
  JOBS="$(job_table)"
  run required_check_files
  [ "$status" -eq 0 ]
  grep -qxF "${REPO_ROOT}/EXTERNAL:other-org/x/.github/workflows/r.yml@v1" <<< "$output"
  grep -qxF "${REPO_ROOT}/EXTERNAL:other-org/y/.github/workflows/z.yml@v2" <<< "$output"
  [ ! -f "${REPO_ROOT}/EXTERNAL:other-org/x/.github/workflows/r.yml@v1" ]
  # A malformed ruleset fails the context read instead of dropping contexts.
  printf '{"rules": [' > "$d/rulesets/b.json"
  run required_contexts
  [ "$status" -ne 0 ]
  run required_check_files
  [ "$status" -ne 0 ]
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
  if cancel_is_safe "\${{ github.event_name != 'merge_group ' }}"; then echo "padded literal accepted"; return 1; fi
}

@test "group_values and group_is_safe verify per-ref groups" {
  local wf="${BATS_TEST_TMPDIR}/wf.yml"
  # shellcheck disable=SC2016  # the ${{ }} text is literal workflow YAML
  printf 'on:\n  merge_group:\nconcurrency:\n  group: g-${{ github.ref }}\n  cancel-in-progress: false\njobs:\n  x:\n    concurrency:\n      group: shared-group\n      cancel-in-progress: false\n    runs-on: ubuntu-latest\n  y:\n    concurrency:\n      group: event-${{ github.event_name }}\n      cancel-in-progress: false\n    runs-on: ubuntu-latest\n  z:\n    concurrency: scalar-shared\n    runs-on: ubuntu-latest\n' > "$wf"
  run group_values "$wf"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 4 ]
  group_is_safe "${lines[0]}"  # top-level group with github.ref
  if group_is_safe "${lines[1]}"; then echo "shared group without a ref accepted"; return 1; fi
  # An event-only group is one group for every merge_group run, so distinct
  # queue refs share it and a new run replaces a pending one.
  if group_is_safe "${lines[2]}"; then echo "event-only group accepted"; return 1; fi
  if group_is_safe "${lines[3]}"; then echo "scalar shared group accepted"; return 1; fi
  group_is_safe "x-\${{github.ref_name}}"
  group_is_safe "x-\${{ github.repository }}-\${{ github.ref }}"
  group_is_safe "codeql-\${{ github.event_name }}-\${{ github.ref }}"
  local bad
  for bad in \
    "x-\${{ github.ref_type }}" \
    "github.ref" \
    "\${{ github.event.pull_request.number || github.ref }}" \
    "g-\${{ github.event_name == 'merge_group' && 'mq' || github.ref }}" \
    "g-\${{ startsWith(github.ref, 'refs/heads/gh-readonly-queue') && 'mq' || github.ref }}" \
    "g-\${{ github.event_name }}-\${{ 'github.ref' }}" \
    "g-\${{ github.ref_name && 'const' }}" \
    "g-\${{ github.workflow }}#github.ref}" \
    "g-\${{ github.workflow }}" \
    "g-\${{ github.ref" \
    "g-\${ { github.ref }}" \
    "g-\$ {{ github.ref }}"; do
    if group_is_safe "$bad"; then echo "accepted: $bad"; return 1; fi
  done
}

@test "group_values reads the string form of concurrency too" {
  local wf="${BATS_TEST_TMPDIR}/wf.yml"
  printf 'on:\n  merge_group:\nconcurrency: shared-group\njobs:\n  x:\n    concurrency: job-shared\n    runs-on: ubuntu-latest\n' > "$wf"
  run group_values "$wf"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[0]}" = "shared-group" ]
  [ "${lines[1]}" = "job-shared" ]
  if group_is_safe "${lines[0]}"; then echo "shared string group accepted"; return 1; fi
  # The string form sets no cancel-in-progress (false).
  run cancel_values "$wf"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a malformed workflow fails the guard instead of reading as safe" {
  local d="${BATS_TEST_TMPDIR}"
  mkdir -p "$d/repo" "$d/tpl"
  printf 'jobs:\n  p:\n    name: plain\n    runs-on: [x\n' > "$d/repo/bad.yml"
  run cancel_values "$d/repo/bad.yml"
  [ "$status" -ne 0 ]
  REPO_WF_DIR="$d/repo" TEMPLATE_WF_DIR="$d/tpl"
  run job_table
  [ "$status" -ne 0 ]
}
