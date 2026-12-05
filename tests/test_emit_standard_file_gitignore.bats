#!/usr/bin/env bats
# Tests for the repo-template .gitignore generator in
# scripts/emit-standard-file.sh (#798).
#
# The seeded template must carry the marker-wrapped org secrets baseline (L1) on
# top, with the template's own ecosystem/OS entries (L2) below the END marker —
# and it must NOT re-ignore a path the baseline negates (e.g. keep .env.example
# out of L2, since the baseline re-allows it via `!.env.example`).
#
# STANDARDS_DIR points the seed script at this checkout so `.gitignore` is read
# from the local canonical /.gitignore instead of the network.

setup() {
  REPO_ROOT="$(cd -- "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
  SEED="${REPO_ROOT}/scripts/emit-standard-file.sh"
  export STANDARDS_DIR="$REPO_ROOT"
}

emit() { STANDARDS_DIR="$REPO_ROOT" bash "$SEED" --emit-baseline .gitignore; }

@test "template .gitignore leads with the marker-wrapped L1 block" {
  run emit
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = '# >>> BEGIN combsmith secrets baseline (managed by .github — do not edit) >>>' ]
  echo "$output" | grep -qxF '# <<< END combsmith secrets baseline <<<'
}

@test "template .gitignore passes the STORY3 anchor check (.env, *.pem, *.key present)" {
  run emit
  [ "$status" -eq 0 ]
  echo "$output" | grep -qxF '.env'
  echo "$output" | grep -qxF '*.pem'
  echo "$output" | grep -qxF '*.key'
}

@test "template .gitignore keeps its L2 ecosystem entries below the END marker" {
  run emit
  [ "$status" -eq 0 ]
  local end_ln node_ln
  end_ln="$(printf '%s\n' "$output" | grep -nxF '# <<< END combsmith secrets baseline <<<' | head -1 | cut -d: -f1)"
  node_ln="$(printf '%s\n' "$output" | grep -nxF 'node_modules/' | head -1 | cut -d: -f1)"
  [ -n "$end_ln" ] && [ -n "$node_ln" ]
  [ "$end_ln" -lt "$node_ln" ]
  echo "$output" | grep -qxF 'dist/'
}

@test "template .gitignore does not re-ignore a baseline-negated path (no bare .env.* in L2)" {
  run emit
  [ "$status" -eq 0 ]
  # The baseline re-allows .env.example via `!.env.example`; an L2 `.env.*` would
  # silently re-hide it. Assert no L2 line re-ignores it.
  local end_ln l2
  end_ln="$(printf '%s\n' "$output" | grep -nxF '# <<< END combsmith secrets baseline <<<' | head -1 | cut -d: -f1)"
  l2="$(printf '%s\n' "$output" | tail -n +"$((end_ln + 1))")"
  ! printf '%s\n' "$l2" | grep -qxF '.env.*'
  ! printf '%s\n' "$l2" | grep -qxF '.env'
}

@test "template .gitignore ignores .claude/settings.local.json while keeping .claude/settings.json committable" {
  local tmpdir
  tmpdir="$(mktemp -d)"
  git -C "$tmpdir" init -q
  emit > "${tmpdir}/.gitignore"

  run git -C "$tmpdir" check-ignore -q .claude/settings.local.json
  local local_rc="$status"
  run git -C "$tmpdir" check-ignore -q .claude/settings.json
  local shared_rc="$status"
  rm -rf "$tmpdir"

  [ "$local_rc" -eq 0 ]
  [ "$shared_rc" -ne 0 ]
}

@test "emit-standard-file --emit-baseline .claude/settings.json emits canonical settings" {
  run bash "$SEED" --emit-baseline .claude/settings.json
  [ "$status" -eq 0 ]
  jq -e '.autoCompactWindow == 400000 and .disableClaudeAiConnectors == true' <<< "$output" >/dev/null
}
