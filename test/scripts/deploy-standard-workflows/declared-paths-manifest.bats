#!/usr/bin/env bats
# Issue #1704 — every standards-sync PR opened by deploy-standard-workflows.sh
# must carry the `<!-- standards-sync:declared-paths ... -->` manifest that the
# sync-scope guard (scripts/lib/sync-scope-check.sh, #1700) parses. Without it
# the guard fails closed on every sync PR into .github-private until the manifest
# is added by hand (combsmith/.github-private#2780).
#
# The manifest must list exactly the stub paths the PR changes, so these tests
# parse it back with a mirror of the guard's parser rather than grepping a format.
# The guard lives in combsmith/.github-private (scripts/lib/sync-scope-check.sh,
# sync_extract_declared_paths) and is not vendored here, so extract_declared()
# below reproduces its contract: lines strictly between the line containing the
# begin marker and the next line containing `-->`, trimmed, blanks skipped.

bats_require_minimum_version 1.5.0

setup() {
  TT_TMP="$(mktemp -d "$BATS_TEST_TMPDIR/manifest.XXXXXX")"
  REPO_ROOT="$(cd -- "${BATS_TEST_DIRNAME}/../../.." && pwd)"
  SCRIPT="${REPO_ROOT}/scripts/deploy-standard-workflows.sh"
  # Mirror of sync_extract_declared_paths (see header), shared with the
  # `bash -c` subshells below via a sourced helper file.
  SCOPE_LIB="${TT_TMP}/extract-declared.sh"
  cat > "$SCOPE_LIB" <<'LIB'
extract_declared() {
  local line in_block=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [ "$in_block" -eq 0 ]; then
      case "$line" in *"<!-- standards-sync:declared-paths"*) in_block=1 ;; esac
      continue
    fi
    case "$line" in *"-->"*) break ;; esac
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -n "$line" ]] && printf '%s\n' "$line"
  done
  return 0
}
LIB
}

teardown() { rm -rf "$TT_TMP"; }

# Fake gh: every stub is missing (404), every channel ref resolves, and
# matching-refs returns GH_MATCHING_REFS. Nothing here opens a real PR —
# sd_deploy_files_via_pr is replaced in the sourced shell below.
install_gh_stub() {
  local bin="${TT_TMP}/bin"
  mkdir -p "$bin"
  cat > "$bin/gh" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = "api" ]; then
  case "$2" in
    *git/ref/tags/*) exit 0 ;;
    *matching-refs/tags/*)
      [ -n "${GH_MATCHING_REFS:-}" ] && printf '%s\n' "${GH_MATCHING_REFS}"
      exit 0 ;;
    *code-scanning/default-setup) echo "not-configured"; exit 0 ;;
    *contents*) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
    repos/*/*) printf '%s\n' "${2##*/}"; exit 0 ;;
  esac
fi
exit 0
STUB
  chmod +x "$bin/gh"
  PATH="${bin}:${PATH}"; export PATH
}

@test "batch_pr_body: emits a declared-paths block the scope guard parses back to exactly the given paths" {
  run bash -c '
    source "$1" >/dev/null || { echo "Failed to source $1" >&2; exit 1; }
    source "$2"
    body="$(batch_pr_body .github/workflows/agent-shield.yml .github/workflows/dependency-audit.yml)"
    grep -qF "<!-- standards-sync:declared-paths" <<< "$body" || { echo "no marker"; exit 1; }
    # The human-readable list still names each workflow.
    grep -qF -- "- \`agent-shield.yml\`" <<< "$body" || { echo "no human list"; exit 1; }
    extract_declared <<< "$body"
  ' _ "$SCRIPT" "$SCOPE_LIB"
  [ "$status" -eq 0 ]
  [ "$output" = $'.github/workflows/agent-shield.yml\n.github/workflows/dependency-audit.yml' ]
}

@test "deploy_repo: the sync PR body's manifest matches the files the PR changes (exact set)" {
  export GH_MATCHING_REFS=$'refs/tags/agent-shield/v2-stable\nrefs/tags/dependency-audit/v1-stable'
  install_gh_stub
  run bash -c '
    source "$1" >/dev/null || { echo "Failed to source $1" >&2; exit 1; }
    source "$2"
    out="$3"
    # Capture what would be sent to GitHub instead of opening a PR.
    sd_deploy_files_via_pr() {
      printf "%s" "$5" > "$out/body"
      shift 5
      : > "$out/paths"
      while [ "$#" -gt 0 ]; do printf "%s\n" "$1" >> "$out/paths"; shift 2; done
      echo "OPENED https://example.invalid/pr/1"
    }
    DRY_RUN=false; FORCE=false
    WORKFLOWS=(agent-shield.yml dependency-audit.yml)
    _OVERALL_FAILED=0
    deploy_repo markets >/dev/null 2>&1
    [ -s "$out/paths" ] || { echo "no PR files captured"; exit 1; }
    declared="$(extract_declared < "$out/body")"
    changed="$(cat "$out/paths")"
    [ "$declared" = "$changed" ] || { printf "declared:\n%s\nchanged:\n%s\n" "$declared" "$changed"; exit 1; }
    printf "%s\n" "$changed"
  ' _ "$SCRIPT" "$SCOPE_LIB" "$TT_TMP"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  echo "$output" | grep -qxF '.github/workflows/agent-shield.yml'
  echo "$output" | grep -qxF '.github/workflows/dependency-audit.yml'
}
