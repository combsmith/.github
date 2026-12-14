#!/usr/bin/env bats
# Tests for check_copilot_instructions' pointer-form exemption in
# scripts/compliance-audit.sh (#1738, Epic #1733).
#
# Under the pointer rule, .github/copilot-instructions.md is a short pointer to
# AGENTS.md (under 2 KB) rather than a duplicated stack summary. A pointer-form
# file must not raise the `## Tech Stack` / `## Local Dev Commands` section
# warnings — otherwise the audit would file remediation issues that re-bloat
# every converted repo. A long-form file is still held to the section checks.
bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"

setup() {
  TEST_TMP="$(mktemp -d "$BATS_TEST_TMPDIR/stub.XXXXXX")"
  MOCK_BIN="$TEST_TMP/bin"
  mkdir -p "$MOCK_BIN"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$MOCK_BIN/sleep"
  chmod +x "$MOCK_BIN/sleep"
}

teardown() { rm -rf "$TEST_TMP"; }

# _run_check <file>: serve <file> as the repo's copilot-instructions.md, run
# check_copilot_instructions, print findings.json.
_run_check() {
  local b64
  b64="$(base64 < "$1" | tr -d '\n')"
  printf '#!/usr/bin/env bash\necho "%s"\n' "$b64" > "$MOCK_BIN/gh"
  chmod +x "$MOCK_BIN/gh"
  PATH="$MOCK_BIN:$PATH" REPORT_DIR="$TEST_TMP" bash -c '
    set -uo pipefail
    echo "[]" > "$REPORT_DIR/findings.json"
    # shellcheck disable=SC1090
    source "'"$REPO_ROOT"'/scripts/compliance-audit.sh"
    check_copilot_instructions "demo-repo"
    cat "$REPORT_DIR/findings.json"
  '
}

@test "canonical pointer copilot-instructions.md raises no section warnings" {
  run _run_check "$REPO_ROOT/standards/agent-pointers/copilot-instructions.md"
  [ "$status" -eq 0 ]
  [[ "$output" != *"copilot-instructions-missing-tech-stack"* ]]
  [[ "$output" != *"copilot-instructions-missing-local-dev-commands"* ]]
  [[ "$output" != *"missing-copilot-instructions"* ]]
}

@test "a short file that does not reference AGENTS.md is still section-checked" {
  printf '# Copilot\n\nBe nice.\n' > "$TEST_TMP/f.md"
  run _run_check "$TEST_TMP/f.md"
  [ "$status" -eq 0 ]
  [[ "$output" == *"copilot-instructions-missing-tech-stack"* ]]
}

@test "a long-form file (over 2 KB) referencing AGENTS.md is still section-checked" {
  { printf '# Copilot\n\nSee AGENTS.md.\n\n'; for _ in $(seq 1 60); do printf 'Some repo-specific prose line here.\n'; done; } > "$TEST_TMP/f.md"
  [ "$(wc -c < "$TEST_TMP/f.md")" -gt 2048 ]
  run _run_check "$TEST_TMP/f.md"
  [ "$status" -eq 0 ]
  [[ "$output" == *"copilot-instructions-missing-tech-stack"* ]]
}

@test "a long-form file with both sections raises no section warnings" {
  { printf '# Copilot\n\n## Tech Stack\n\n- Node\n\n## Local Dev Commands\n\n- npm test\n'; for _ in $(seq 1 60); do printf 'Some repo-specific prose line here.\n'; done; } > "$TEST_TMP/f.md"
  run _run_check "$TEST_TMP/f.md"
  [ "$status" -eq 0 ]
  [[ "$output" != *"copilot-instructions-missing-"* ]]
}
