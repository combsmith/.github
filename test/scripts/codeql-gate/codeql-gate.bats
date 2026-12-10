#!/usr/bin/env bats
# scripts/lib/codeql-gate.sh — the pure verdict of the org CodeQL gate job (#1699).

setup() { source "${BATS_TEST_DIRNAME}/../../../scripts/lib/codeql-gate.sh"; }

@test "success of detect and analyze passes" {
  run codeql_gate_verdict success success
  [ "$status" -eq 0 ]
}

@test "every other combination fails closed" {
  local d a
  for d in success failure cancelled skipped ""; do
    for a in success failure cancelled skipped ""; do
      [ "$d" = success ] && [ "$a" = success ] && continue
      run codeql_gate_verdict "$d" "$a"
      [ "$status" -eq 1 ] || { echo "detect=$d analyze=$a passed"; return 1; }
    done
  done
}

@test "the failure names both results" {
  run codeql_gate_verdict success cancelled
  [[ "$output" == *"detect result: success"* && "$output" == *"analyze result: cancelled"* ]]
}
