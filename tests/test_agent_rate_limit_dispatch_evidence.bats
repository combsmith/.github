#!/usr/bin/env bats
# Issue #1327 — cooldown and the daily budget must count actual DISPATCHES.
#
# initiative-driver's caller runs finish `success` even when the gate deferred and
# the dispatch step was skipped, and finish `skipped` when the event's label was
# not the gate label. Counting those runs let events that dispatched nothing
# extend the cooldown and exhaust the daily budget. For an agent type whose config
# declares `dispatch_step`, the gate now counts only runs in which that step
# succeeded, at the time it succeeded. Concurrency and the circuit breaker still
# read the full run history.
#
# `gh` is a fixture-driven fake; no network is touched.

bats_require_minimum_version 1.5.0

GATE="$(cd "$BATS_TEST_DIRNAME/.." && pwd)/scripts/agent-rate-limit-gate.sh"
STEP="Dispatch central initiative-driver"
NOW=1788221100 # 2026-09-01T00:05:00Z

setup() {
  TMP="$(mktemp -d "$BATS_TEST_TMPDIR/dispatch.XXXXXX")"
  export TMP
  export GH_FIX="$TMP/fix" GH_STUB_LOG="$TMP/gh.log"
  mkdir -p "$GH_FIX/jobs" "$TMP/bin"
  echo '[]' >"$GH_FIX/runs.json"
  : >"$GH_STUB_LOG"
  unset GITHUB_RUN_ID GITHUB_OUTPUT DRY_RUN DEV_LEAD_DRY_RUN AGENT_TOKEN_BUDGET_ENABLED

  # `run list` honours --limit and --created like gh does (newest first), so a
  # truncated history is reproducible. A missing jobs fixture is an HTTP 502 that
  # prints an error BODY on stdout, as `gh api` does.
  cat >"$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%q ' "$@" >>"$GH_STUB_LOG"; printf '\n' >>"$GH_STUB_LOG"
case "$1 ${2:-}" in
  "run list")
    limit=20 created=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --limit) limit="$2"; shift ;;
        --created) created="${2#>=}"; shift ;;
      esac
      shift
    done
    if [ -n "$created" ] && [ -e "$GH_FIX/created.transient" ]; then
      echo "HTTP 502" >&2; exit 1
    fi
    jq -c --argjson n "$limit" --arg c "$created" \
      'map(select(.createdAt >= $c)) | sort_by(.createdAt) | reverse | .[:$n]' "$GH_FIX/runs.json"
    ;;
  "api "*)
    id="$(sed -E 's#.*/runs/([0-9]+)/jobs.*#\1#' <<<"$2")"
    if [ -f "$GH_FIX/jobs/$id.json" ]; then cat "$GH_FIX/jobs/$id.json"; exit 0; fi
    echo '{"message":"Bad Gateway"}'; echo "HTTP 502" >&2; exit 1
    ;;
esac
STUB
  chmod +x "$TMP/bin/gh"
  PATH="$TMP/bin:$PATH"
  export PATH

  write_config 10 20
}

# write_config <cooldown> <daily> [with_step=true]
write_config() {
  export AGENT_RATE_LIMITS_CONFIG="$TMP/agent-rate-limits.json"
  jq -n --argjson cooldown "$1" --argjson daily "$2" --arg step "$STEP" --argjson with "${3:-true}" '{
    status: "signed-off", _schema_version: 1,
    agent_types: { "initiative-driver": ({
      max_concurrent_runs: 1, max_runtime_minutes: 5,
      cooldown_minutes: $cooldown, daily_run_budget: $daily,
      circuit_breaker: { consecutive_failure_threshold: 3, backoff_minutes: 30 }
    } + (if $with then { dispatch_step: $step } else {} end)) },
    org_wide: {}, exempt_actors: [], exempt_labels: []
  }' >"$AGENT_RATE_LIMITS_CONFIG"
}

iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }

# add_run <id> <seconds-ago> <run-conclusion|in_progress> [step-conclusion]
# Without a step conclusion the run has no readable jobs fixture.
add_run() {
  local id="$1" at status=completed concl="$3"
  at="$(iso $(( NOW - $2 )))"
  if [ "$concl" = in_progress ]; then status=in_progress; concl=""; fi
  jq -c --argjson id "$id" --arg s "$status" --arg c "$concl" --arg t "$at" \
    '. + [{databaseId: $id, status: $s, conclusion: $c, createdAt: $t}]' \
    "$GH_FIX/runs.json" >"$GH_FIX/runs.new"
  mv "$GH_FIX/runs.new" "$GH_FIX/runs.json"
  [ -n "${4:-}" ] || return 0
  jq -n --arg step "$STEP" --arg c "$4" --arg t "$at" '{total_count: 1, jobs: [{
    name: "dispatch", status: "completed", conclusion: "success", steps: [
      {name: "Agent rate-limit admission gate (enforcing)", status: "completed", conclusion: "success", completed_at: $t},
      {name: $step, status: "completed", conclusion: $c, completed_at: $t}
    ]}]}' >"$GH_FIX/jobs/$id.json"
}

run_gate() {
  run bash -c "SOURCE_NOW=$NOW bash '$GATE' initiative-driver --mode enforce --workflow initiative-driver.yml --repo o/r"
  [ "$status" -eq 0 ]
}

@test "cooldown: deferred runs after one dispatch do not extend it" {
  add_run 1 660 success success # dispatched 11 min ago: the 10-min cooldown is over
  add_run 2 400 success skipped
  add_run 3 200 success skipped
  add_run 4 30 success skipped
  run_gate
  [[ "$output" == *"decision=allow"* ]]
  [[ "$output" == *"last_run=$(( NOW - 660 )) daily=1 "* ]]
}

@test "cooldown: an actual dispatch inside the window still defers, with deferred runs after it" {
  add_run 1 540 success success
  add_run 2 100 success skipped
  run_gate
  [[ "$output" == *"decision=defer"* ]]
  [[ "$output" == *"cooldown 540s/600s"* ]]
}

@test "cooldown: expires exactly at the configured interval" {
  add_run 1 600 success success
  run_gate
  [[ "$output" == *"decision=allow"* ]]
}

@test "daily budget: deferred runs are not counted" {
  write_config 10 2
  add_run 1 7200 success success
  local i
  for i in 2 3 4 5 6; do add_run "$i" $(( i * 1000 )) success skipped; done
  run_gate
  [[ "$output" == *"decision=allow"* ]]
  [[ "$output" == *" daily=1 "* ]]
}

@test "daily budget: dispatches at the cap defer" {
  write_config 10 2
  add_run 1 7200 success success
  add_run 2 3600 success success
  run_gate
  [[ "$output" == *"decision=defer"* ]]
  [[ "$output" == *"daily budget 2/2"* ]]
}

@test "daily budget: a dispatch older than 24h leaves the window" {
  write_config 10 2
  add_run 1 86460 success success
  add_run 2 3600 success success
  run_gate
  [[ "$output" == *"decision=allow"* ]]
  [[ "$output" == *" daily=1 "* ]]
}

@test "a burst of skipped runs counts toward neither limit and costs no jobs reads" {
  local i
  for i in $(seq 1 36); do add_run "$i" $(( i * 10 )) skipped; done
  run_gate
  [[ "$output" == *"decision=allow"* ]]
  [[ "$output" == *"last_run=0 daily=0 "* ]]
  run grep -c '^api ' "$GH_STUB_LOG"
  [ "$output" = "0" ]
}

@test "a skipped burst larger than --history-limit does not hide a dispatch" {
  # The plain history read (100 runs) would hold only skipped runs here.
  add_run 1 500 success success
  local i
  for i in $(seq 2 122); do add_run "$i" $(( i * 2 )) skipped; done
  run_gate
  [[ "$output" == *"decision=defer"* ]]
  [[ "$output" == *"cooldown 500s/600s"* ]]
}

@test "cancelled runs count toward neither limit" {
  add_run 1 60 cancelled success
  add_run 2 90 cancelled skipped
  run_gate
  [[ "$output" == *"decision=allow"* ]]
  [[ "$output" == *"last_run=0 daily=0 "* ]]
}

@test "a failed dispatch step is not a dispatch" {
  add_run 1 60 failure failure
  run_gate
  [[ "$output" == *"decision=allow"* ]]
  [[ "$output" == *"last_run=0 daily=0 consecutive_failures=1 "* ]]
}

@test "the current run is not read as a dispatch" {
  add_run 7 5 in_progress success
  export GITHUB_RUN_ID=7
  run_gate
  [[ "$output" == *"decision=allow"* ]]
  [[ "$output" == *"last_run=0 daily=0 "* ]]
}

@test "concurrency still counts an in-flight run that has not dispatched" {
  add_run 1 5 in_progress skipped
  run_gate
  [[ "$output" == *"decision=defer"* ]]
  [[ "$output" == *"concurrency 1/1"* ]]
}

@test "the circuit breaker still opens on failed runs that never dispatched" {
  local i
  for i in 1 2 3; do add_run "$i" $(( i * 60 )) failure skipped; done
  run_gate
  [[ "$output" == *"decision=defer"* ]]
  [[ "$output" == *"consecutive_failures=3"* ]]
}

@test "unreadable jobs degrade visibly: the run is not counted and a warning is logged" {
  add_run 1 60 success
  run_gate
  [[ "$output" == *"decision=allow"* ]]
  [[ "$output" == *"warning: jobs of run 1"* ]]
}

@test "a failed windowed listing falls back to the fetched history, with a warning" {
  touch "$GH_FIX/created.transient"
  add_run 1 300 success success
  add_run 2 60 success skipped
  run_gate
  [[ "$output" == *"decision=defer"* ]]
  [[ "$output" == *"cooldown 300s/600s"* ]]
  [[ "$output" == *"warning: could not list"* ]]
}

@test "the jobs-read cap truncates visibly" {
  local i
  for i in 1 2 3; do add_run "$i" $(( i * 1000 )) success success; done
  export ARGATE_MAX_DISPATCH_READS=2
  run_gate
  [[ "$output" == *" daily=2 "* ]]
  [[ "$output" == *"jobs-read cap (2"* ]]
}

@test "an agent type without dispatch_step keeps counting every run and reads no jobs" {
  write_config 10 20 false
  add_run 1 60 success skipped
  run_gate
  [[ "$output" == *"decision=defer"* ]]
  [[ "$output" == *"cooldown 60s/600s"* ]]
  run grep -c '^api ' "$GH_STUB_LOG"
  [ "$output" = "0" ]
}
