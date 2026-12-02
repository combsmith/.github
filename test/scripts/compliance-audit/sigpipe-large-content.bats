#!/usr/bin/env bats
# Regression guard: the audit must not die on a large file when SIGPIPE is
# ignored, as it is on GitHub Actions runners.
#
# Every scheduled audit from 2026-10-23 to 2026-11-27 crashed on its first repo:
#   scripts/compliance-audit.sh: line 613: echo: write error: Broken pipe
# `on_line=$(echo "$decoded" | grep -m1 '^on:')` — grep -m1 exits after its
# first match, so echo writes the rest of a large workflow into a closed pipe.
# With SIGPIPE ignored, echo fails instead of being killed quietly; `pipefail`
# then fails the assignment and `set -e` ends the whole run. The fix feeds such
# consumers from here-strings (no writer to break) and replaces `| head` with
# `| sed -n` (reads all input).
bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"

setup() {
  TEST_TMP="$(mktemp -d "$BATS_TEST_TMPDIR/stub.XXXXXX")"
  MOCK_BIN="$TEST_TMP/bin"
  mkdir -p "$MOCK_BIN"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$MOCK_BIN/sleep"
  chmod +x "$MOCK_BIN/sleep"
  # A ~200 KB workflow: `on:` first, then far more than a pipe buffer (64 KB).
  {
    printf 'name: big\non:\n  workflow_call:\n  push:\njobs:\n'
    for i in $(seq 1 4000); do printf '  job%d:\n    runs-on: ubuntu-latest\n' "$i"; done
  } > "$TEST_TMP/big.yml"
  B64="$(base64 < "$TEST_TMP/big.yml" | tr -d '\n')"
  printf '%s' "$B64" > "$TEST_TMP/big.b64"
}

teardown() { rm -rf "$TEST_TMP"; }

@test "check_reusable_workflows_disabled survives a large workflow with SIGPIPE ignored" {
  cat > "$MOCK_BIN/gh" <<GH
#!/usr/bin/env bash
case "\$2" in
  */contents/.github/workflows) echo big.yml ;;
  */contents/.github/workflows/big.yml) cat "$TEST_TMP/big.b64"; echo ;;
  *) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
esac
GH
  chmod +x "$MOCK_BIN/gh"
  run env PATH="$MOCK_BIN:$PATH" REPORT_DIR="$TEST_TMP" bash -c '
    trap "" PIPE
    exec bash -c "
      set -euo pipefail
      echo [] > \"\$REPORT_DIR/findings.json\"
      source \"'"$REPO_ROOT"'/scripts/compliance-audit.sh\"
      check_reusable_workflows_disabled demo
      echo AUDIT-SURVIVED
    "
  '
  [[ "$output" != *"Broken pipe"* ]]
  [[ "$output" == *"AUDIT-SURVIVED"* ]]
  [ "$status" -eq 0 ]
}

# Runs <function> <repo> from the audit with SIGPIPE ignored and strict mode on,
# then prints findings.json and AUDIT-SURVIVED.
_run_ignored_sigpipe() {
  env PATH="$MOCK_BIN:$PATH" REPORT_DIR="$TEST_TMP" FN="$1" bash -c '
    trap "" PIPE
    exec bash -c "
      set -euo pipefail
      echo [] > \"\$REPORT_DIR/findings.json\"
      source \"'"$REPO_ROOT"'/scripts/compliance-audit.sh\"
      \$FN demo
      cat \"\$REPORT_DIR/findings.json\"
      echo AUDIT-SURVIVED
    "
  '
}

@test "check_codeowners survives a large CODEOWNERS with SIGPIPE ignored and still sees the catch-all" {
  {
    printf '* @combsmith/org-leads\n'
    for i in $(seq 1 6000); do printf '/path/%d/ @combsmith/org-leads\n' "$i"; done
  } > "$TEST_TMP/CODEOWNERS"
  printf '{"content":"%s"}\n' "$(base64 < "$TEST_TMP/CODEOWNERS" | tr -d '\n')" > "$TEST_TMP/co.json"
  printf '#!/usr/bin/env bash\ncat "%s"\n' "$TEST_TMP/co.json" > "$MOCK_BIN/gh"
  chmod +x "$MOCK_BIN/gh"
  run _run_ignored_sigpipe check_codeowners
  [ "$status" -eq 0 ]
  [[ "$output" != *"Broken pipe"* ]]
  [[ "$output" == *"AUDIT-SURVIVED"* ]]
  [[ "$output" != *"codeowners-no-catchall"* ]]
}

@test "check_codeowners survives a large CODEOWNERS with SIGPIPE ignored and flags an extra-owner catch-all" {
  {
    printf '* @combsmith/org-leads @combsmith/security\n'
    for i in $(seq 1 6000); do printf '/path/%d/ @combsmith/org-leads\n' "$i"; done
  } > "$TEST_TMP/CODEOWNERS"
  printf '{"content":"%s"}\n' "$(base64 < "$TEST_TMP/CODEOWNERS" | tr -d '\n')" > "$TEST_TMP/co.json"
  printf '#!/usr/bin/env bash\ncat "%s"\n' "$TEST_TMP/co.json" > "$MOCK_BIN/gh"
  chmod +x "$MOCK_BIN/gh"
  run _run_ignored_sigpipe check_codeowners
  [ "$status" -eq 0 ]
  [[ "$output" != *"Broken pipe"* ]]
  [[ "$output" == *"AUDIT-SURVIVED"* ]]
  [[ "$output" == *"codeowners-catchall-extra-owners"* ]]
}

@test "check_workflow_permissions flags a single job with no permissions at either level" {
  printf 'name: x\non: push\njobs:\n  build:\n    runs-on: ubuntu-latest\n' > "$TEST_TMP/x.yml"
  cat > "$MOCK_BIN/gh" <<GH
#!/usr/bin/env bash
case "\$2" in
  */contents/.github/workflows) echo x.yml ;;
  */contents/.github/workflows/x.yml) base64 < "$TEST_TMP/x.yml" | tr -d '\n'; echo ;;
  *) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
esac
GH
  chmod +x "$MOCK_BIN/gh"
  run _run_ignored_sigpipe check_workflow_permissions
  [ "$status" -eq 0 ]
  [[ "$output" == *"missing-permissions-x.yml"* ]]
}
