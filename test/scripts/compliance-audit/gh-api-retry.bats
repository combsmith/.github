#!/usr/bin/env bats
# Retry policy of gh_api in scripts/compliance-audit.sh (#1828).
#
# On 2026-12-25 the audit job hit its timeout. gh_api retried every failure, so
# each missing file cost 6s of sleeps, and one empty repo took over 5 minutes.
# A 404 and a token-permission 403 are final answers and are not retried; rate
# limits, 5xx and network errors still are.
bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"

setup() {
  TEST_TMP="$(mktemp -d "$BATS_TEST_TMPDIR/stub.XXXXXX")"
  MOCK_BIN="$TEST_TMP/bin"
  mkdir -p "$MOCK_BIN"
  export CALLS="$TEST_TMP/calls" SLEEPS="$TEST_TMP/sleeps"
  : > "$CALLS"
  : > "$SLEEPS"
  printf '#!/usr/bin/env bash\necho "$1" >> "$SLEEPS"\n' > "$MOCK_BIN/sleep"
  chmod +x "$MOCK_BIN/sleep"
}

# _gh_api <gh-mock-body>: call gh_api once against a mock gh that logs each call.
_gh_api() {
  printf '#!/usr/bin/env bash\necho x >> "$CALLS"\n%s\n' "$1" > "$MOCK_BIN/gh"
  chmod +x "$MOCK_BIN/gh"
  run --separate-stderr env PATH="$MOCK_BIN:$PATH" REPORT_DIR="$TEST_TMP" bash -c '
    source "'"$REPO_ROOT"'/scripts/compliance-audit.sh"
    gh_api "repos/combsmith/demo/contents/x"
  '
}

_calls() { wc -l < "$CALLS" | tr -d ' '; }

@test "gh_api: a 404 is final — one call, no sleep, failure returned, nothing on stdout" {
  _gh_api 'echo "{\"message\":\"Not Found\",\"status\":\"404\"}"; echo "gh: Not Found (HTTP 404)" >&2; exit 1'
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ "$(_calls)" -eq 1 ]
  [ ! -s "$SLEEPS" ]
}

@test "gh_api: a token-permission 403 is final, and the log says so" {
  _gh_api 'echo "gh: Resource not accessible by personal access token (HTTP 403)" >&2; exit 1'
  [ "$status" -eq 1 ]
  [ "$(_calls)" -eq 1 ]
  [ ! -s "$SLEEPS" ]
  [[ "$stderr" == *"repos/combsmith/demo/contents/x"*"not accessible"* ]]
}

@test "gh_api: a rate-limit 403, a 5xx and a network error are retried three times" {
  local err
  for err in "gh: API rate limit exceeded (HTTP 403)" \
             "gh: You have exceeded a secondary rate limit (HTTP 403)" \
             "gh: Bad Gateway (HTTP 502)" "dial tcp: i/o timeout"; do
    : > "$CALLS"
    _gh_api "echo '$err' >&2; exit 1"
    [ "$status" -eq 1 ] || { echo "$err: status $status"; return 1; }
    [ "$(_calls)" -eq 3 ] || { echo "$err: $(_calls) calls"; return 1; }
  done
}

@test "gh_api: a transient failure followed by success prints the response only" {
  _gh_api 'if [ "$(wc -l < "$CALLS")" -lt 2 ]; then echo "gh: Bad Gateway (HTTP 502)" >&2; exit 1; fi; echo "{\"ok\":true}"'
  [ "$status" -eq 0 ]
  [ "$output" = '{"ok":true}' ]
  [ "$(_calls)" -eq 2 ]
}
