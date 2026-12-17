#!/usr/bin/env bats
# Tests for .github/scripts/feature-ideation/lib/placeholder-skip.sh (#1721)

load 'helpers/setup'

setup() {
  # shellcheck source=/dev/null
  source "${TT_REPO_ROOT}/.github/scripts/feature-ideation/lib/placeholder-skip.sh"
}

@test "schedule + placeholder: true" {
  run fi_placeholder_skip schedule "TODO: Replace this with a description."
  [ "$status" -eq 0 ]
  [ "$output" = "true" ]
}

@test "schedule + placeholder on a later line: true" {
  run fi_placeholder_skip schedule $'Some text.\nTODO: Replace this now.'
  [ "$output" = "true" ]
}

@test "schedule + customised context: false" {
  run fi_placeholder_skip schedule "A terminal chat client."
  [ "$output" = "false" ]
}

@test "workflow_dispatch + placeholder: false" {
  run fi_placeholder_skip workflow_dispatch "TODO: Replace this"
  [ "$output" = "false" ]
}

@test "empty arguments: false" {
  run fi_placeholder_skip
  [ "$output" = "false" ]
}
