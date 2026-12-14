#!/usr/bin/env bats
# ap_classify must not treat a line that merely mentions AGENTS.md as safe to
# discard when it carries other instructions (#1743 review).

setup() {
  # shellcheck source=scripts/lib/agent-pointers.sh
  source "${BATS_TEST_DIRNAME}/../scripts/lib/agent-pointers.sh"
  F="$(mktemp)"
}
teardown() { rm -f "$F"; }

@test "bare pointer is POINTER" {
  printf '@AGENTS.md\n' > "$F"
  [ "$(ap_classify "$F")" = "POINTER" ]
}

@test "heading plus plain reference is REFERENCE_ONLY" {
  printf '# Claude\nSee AGENTS.md for all rules.\n' > "$F"
  [ "$(ap_classify "$F")" = "REFERENCE_ONLY" ]
}

@test "line naming AGENTS.md and another document is HAS_CONTENT" {
  printf 'Read AGENTS.md and docs/deploy.md before deploying.\n' > "$F"
  [ "$(ap_classify "$F")" = "HAS_CONTENT" ]
}

@test "line with an independent second sentence is HAS_CONTENT" {
  printf 'See AGENTS.md. Always run tests first.\n' > "$F"
  [ "$(ap_classify "$F")" = "HAS_CONTENT" ]
}
