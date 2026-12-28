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
    limit=20 created="" fields=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --json) fields="$2"; shift ;;
        --limit) limit="$2"; shift ;;
        --created) created="${2#>=}"; shift ;;
      esac
      shift
    done
    if [ -n "$created" ] && [ -e "$GH_FIX/created.transient" ]; then
      echo "HTTP 502" >&2; exit 1
    fi
    lo="${created%%..*}" hi=""
    case "$created" in *..*) hi="${created#*..}" ;; esac
    jq -c --argjson n "$limit" --arg lo "$lo" --arg hi "$hi" \
      'map(select(.createdAt >= $lo and ($hi == "" or .createdAt <= $hi))) | sort_by(.createdAt) | reverse | .[:$n]' "$GH_FIX/runs.json" \
      | jq -c --arg f "$fields" '($f | split(",")) as $k | map(with_entries(select(.key as $x | $k | index($x))))'
    ;;
  "api "*)
    id="$(sed -E 's#.*/runs/([0-9]+)/jobs.*#\1#' <<<"${@: -1}")"
    if [ -e "$GH_FIX/ratelimit" ]; then echo "gh: API rate limit exceeded (HTTP 429)" >&2; exit 1; fi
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

@test "a cancelled run counts when its dispatch step succeeded, not when it was skipped" {
  add_run 1 60 cancelled success
  add_run 2 90 cancelled skipped
  run_gate
  [[ "$output" == *"decision=defer"* ]]
  [[ "$output" == *"cooldown 60s/600s"* ]]
  [[ "$output" == *"last_run=$(( NOW - 60 )) daily=1 "* ]]
}

@test "a cancelled run whose dispatch step was skipped counts toward neither limit" {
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

@test "unreadable jobs of a successful run: retried once, then counted at createdAt" {
  add_run 1 60 success
  run_gate
  [[ "$output" == *"decision=defer"* ]]
  [[ "$output" == *"warning: jobs of run 1"* ]]
  run grep -c '^api ' "$GH_STUB_LOG"
  [ "$output" = "2" ]
}

@test "unreadable jobs of a failed run: not counted, with a warning" {
  add_run 1 60 failure
  run_gate
  [[ "$output" == *"decision=allow"* ]]
  [[ "$output" == *"warning: jobs of run 1"* ]]
  [[ "$output" == *"last_run=0 daily=0 "* ]]
}

@test "jobs are read through every page" {
  add_run 1 60 success success
  run_gate
  grep -q -- '--paginate' "$GH_STUB_LOG"
}

@test "a dispatch on a later jobs page is counted" {
  add_run 1 60 success success
  # --paginate emits one document per page: page 1 has no dispatch step.
  { jq -nc '{total_count: 2, jobs: [{name: "x", steps: []}]}'; cat "$GH_FIX/jobs/1.json"; } >"$GH_FIX/jobs/1.multi"
  mv "$GH_FIX/jobs/1.multi" "$GH_FIX/jobs/1.json"
  run_gate
  [[ "$output" == *"decision=defer"* ]]
  [[ "$output" == *"cooldown 60s/600s"* ]]
}

@test "a run created before the window but re-run inside it is counted" {
  add_run 1 172800 success success
  local t; t="$(iso $(( NOW - 300 )))"
  jq -c --arg t "$t" 'map(.updatedAt = $t)' "$GH_FIX/runs.json" >"$GH_FIX/runs.new"; mv "$GH_FIX/runs.new" "$GH_FIX/runs.json"
  jq -c --arg t "$t" '.jobs[0].steps |= map(.completed_at = $t)' "$GH_FIX/jobs/1.json" >"$GH_FIX/jobs/1.new"; mv "$GH_FIX/jobs/1.new" "$GH_FIX/jobs/1.json"
  run_gate
  [[ "$output" == *"decision=defer"* ]]
  [[ "$output" == *"cooldown 300s/600s"* ]]
}

@test "a saturated run listing is partitioned so skipped runs cannot hide a dispatch" {
  add_run 1 3000 success success
  local i
  for i in $(seq 2 40); do add_run "$i" $(( i )) skipped; done
  export ARGATE_RUN_LIST_LIMIT=10 ARGATE_HISTORY_LIMIT=10
  run bash -c "SOURCE_NOW=$NOW bash '$GATE' initiative-driver --mode enforce --workflow initiative-driver.yml --repo o/r --history-limit 5"
  [ "$status" -eq 0 ]
  [[ "$output" == *"last_run=$(( NOW - 3000 )) "* ]]
}

@test "reading stops at the first dispatch inside the cooldown" {
  local i
  add_run 1 30 success success
  for i in $(seq 2 20); do add_run "$i" $(( i * 700 )) success success; done
  run_gate
  [[ "$output" == *"decision=defer"* ]]
  run grep -c '^api ' "$GH_STUB_LOG"
  [ "$output" = "1" ]
}

@test "no jobs are read when the breaker already defers" {
  local i
  for i in 1 2 3; do add_run "$i" $(( i * 60 )) failure skipped; done
  add_run 4 700 success success
  run_gate
  [[ "$output" == *"decision=defer"* ]]
  run grep -c '^api ' "$GH_STUB_LOG"
  [ "$output" = "0" ]
}

@test "no jobs are read when concurrency already defers" {
  add_run 1 5 in_progress skipped
  add_run 2 700 success success
  run_gate
  [[ "$output" == *"concurrency 1/1"* ]]
  run grep -c '^api ' "$GH_STUB_LOG"
  [ "$output" = "0" ]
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

@test "jobs are read with filter=all so a re-run keeps an earlier attempt's dispatch" {
  add_run 1 60 success success
  run_gate
  grep -q -- 'filter=all' "$GH_STUB_LOG"
}

@test "the listing window reaches one hour before the 24h window" {
  # Created 24h30m ago, dispatched 23h45m ago: only the extra hour lists it, as
  # the 1-run history read holds just the newer skipped run.
  add_run 1 88200 success success
  add_run 2 10 skipped
  local t; t="$(iso $(( NOW - 85500 )))"
  jq -c --arg t "$t" 'map(select(.databaseId == 1).updatedAt = $t)' "$GH_FIX/runs.json" >"$GH_FIX/runs.new"; mv "$GH_FIX/runs.new" "$GH_FIX/runs.json"
  jq -c --arg t "$t" '.jobs[0].steps |= map(.completed_at = $t)' "$GH_FIX/jobs/1.json" >"$GH_FIX/jobs/1.new"; mv "$GH_FIX/jobs/1.new" "$GH_FIX/jobs/1.json"
  run bash -c "SOURCE_NOW=$NOW bash '$GATE' initiative-driver --mode enforce --workflow initiative-driver.yml --repo o/r --history-limit 1"
  [ "$status" -eq 0 ]
  [[ "$output" == *" daily=1 "* ]]
}

@test "a dispatch exactly at cooldown expiry does not stop the daily-budget scan" {
  write_config 10 2
  add_run 1 600 success success
  add_run 2 1200 success success
  run_gate
  [[ "$output" == *" daily=2 "* ]]
  [[ "$output" == *"decision=defer"* ]]
}

@test "three failed jobs reads in a row stop the API calls, then fall back" {
  local i
  for i in 1 2 3 4 5 6; do add_run "$i" $(( i * 1000 )) success; done
  run_gate
  run grep -c '^api ' "$GH_STUB_LOG"
  # 3 candidates x 2 attempts, then none for the other 3 runs.
  [ "$output" = "6" ]
}

@test "a 429 on the first jobs read stops all further API calls" {
  local i
  touch "$GH_FIX/ratelimit"
  for i in 1 2 3 4 5; do add_run "$i" $(( i * 1000 )) success; done
  run_gate
  [[ "$output" == *"rate limit"* ]]
  run grep -c '^api ' "$GH_STUB_LOG"
  [ "$output" = "1" ]
}
