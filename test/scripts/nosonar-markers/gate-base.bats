#!/usr/bin/env bats
# Unit tests for the pure base-selection policy of the NOSONAR marker gate (#1669).

setup() {
  # shellcheck source=/dev/null
  . "$BATS_TEST_DIRNAME/../../../scripts/lib/nosonar-gate-base.sh"
}

ZERO=0000000000000000000000000000000000000000
SHA=0123456789abcdef0123456789abcdef01234567

@test "pull_request with a parent diffs against HEAD^1" {
  run nosonar_gate_select_base pull_request "" false true
  [ "$output" = "diff|HEAD^1" ]
}

@test "merge_group with a parent diffs against HEAD^1" {
  run nosonar_gate_select_base merge_group "" false true
  [ "$output" = "diff|HEAD^1" ]
}

@test "a parentless non-push checks the whole tree" {
  run nosonar_gate_select_base pull_request "" false false
  [[ "$output" == "tree|No parent commit"* ]]
}

@test "a push with a reachable before diffs against it" {
  run nosonar_gate_select_base push "$SHA" true true
  [ "$output" = "diff|$SHA" ]
}

@test "a push with an empty before checks the whole tree" {
  run nosonar_gate_select_base push "" false true
  [[ "$output" == "tree|Push has no previous tip"* ]]
}

@test "a push with the zero before checks the whole tree" {
  run nosonar_gate_select_base push "$ZERO" false true
  [[ "$output" == "tree|Push has no previous tip"* ]]
}

@test "a push with an unreachable before fails, never falling back to HEAD^1" {
  run nosonar_gate_select_base push "$SHA" false true
  [[ "$output" == "fail|"*"is not reachable"* ]]
}

@test "a push ignores HEAD^1 when before is reachable" {
  run nosonar_gate_select_base push "$SHA" true false
  [ "$output" = "diff|$SHA" ]
}
