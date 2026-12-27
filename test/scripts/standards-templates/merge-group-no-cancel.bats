#!/usr/bin/env bats
# Guard: no required-check workflow may cancel a merge-group run
# (merge-queue ADR, .github-private#2998; Factory decision 0206).
#
# A merge queue ejects a group whose required check is cancelled, so a
# `cancel-in-progress: true` that can apply to a `merge_group` run turns a
# superseded or re-queued group into a failed one. Each required-check stub
# template (and this repo's own copy of the nosonar gate, a required check here)
# must therefore have no concurrency cancel, `false`, or an expression that is
# false on `merge_group`. A per-ref group is fine.

REPO_ROOT="$(cd -- "${BATS_TEST_DIRNAME}/../../.." && pwd)"

REQUIRED_CHECK_WORKFLOWS=(
  "standards/workflows/agent-shield.yml"
  "standards/workflows/dependency-audit.yml"
  "standards/workflows/nosonar-marker-gate.yml"
  ".github/workflows/nosonar-marker-gate.yml"
)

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
  v="$(tr -s '[:space:]' ' ' <<< "$1" | sed -E 's/^ //; s/ $//')"
  case "$v" in
    false) return 0 ;;
    "\${{ github.event_name != 'merge_group' }}") return 0 ;;
    "\${{ github.event_name == 'pull_request' }}") return 0 ;;
    *) return 1 ;;
  esac
}

@test "no required-check workflow cancels in progress on merge_group" {
  local violations=() f v
  for f in "${REQUIRED_CHECK_WORKFLOWS[@]}"; do
    [ -f "${REPO_ROOT}/${f}" ] || { violations+=("${f}: missing"); continue; }
    while IFS= read -r v; do
      [ -n "$v" ] || continue
      cancel_is_safe "$v" || violations+=("${f}: cancel-in-progress: ${v}")
    done < <(cancel_values "${REPO_ROOT}/${f}")
  done
  if [ "${#violations[@]}" -ne 0 ]; then
    printf 'can cancel a merge_group run -> %s\n' "${violations[@]}"
    return 1
  fi
}

@test "cancel_values and cancel_is_safe catch an unsafe cancel" {
  # Negative control: a literal true, top level or per job, is reported and unsafe.
  local wf
  wf="$(mktemp)"
  # shellcheck disable=SC2016  # the ${{ }} text is literal workflow YAML
  printf 'on:\n  merge_group:\nconcurrency:\n  group: g-${{ github.ref }}\n  cancel-in-progress: true\njobs:\n  x:\n    concurrency:\n      group: j\n      cancel-in-progress: ${{ github.event_name != '"'"'push'"'"' }}\n    runs-on: ubuntu-latest\n' > "$wf"
  run cancel_values "$wf"
  rm -f "$wf"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  if cancel_is_safe "${lines[0]}"; then echo "top-level true accepted"; return 1; fi
  if cancel_is_safe "${lines[1]}"; then echo "!= 'push' accepted"; return 1; fi
  cancel_is_safe "false"
  cancel_is_safe "\${{ github.event_name != 'merge_group' }}"
}

@test "the guard inspects real files that trigger on merge_group" {
  # Positive control: the list must not go stale and pass vacuously.
  local f
  for f in "${REQUIRED_CHECK_WORKFLOWS[@]}"; do
    [ -f "${REPO_ROOT}/${f}" ] || { echo "not found: ${f}"; return 1; }
    yq -e '.on | has("merge_group")' "${REPO_ROOT}/${f}" > /dev/null \
      || { echo "${f}: no merge_group trigger"; return 1; }
  done
}
