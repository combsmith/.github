#!/usr/bin/env bats
# Issue #1696 — deploy and audit wiring for the org-standard CodeQL stub
# (standards/workflows/codeql.yml).
#
# Unlike the universal stubs, codeql.yml goes only to repos that are cut over to
# advanced setup, the ones listed in scripts/lib/codeql-advanced.sh. A repo that
# still runs default setup must never get it: GitHub rejects the stub's upload
# while default setup is on, so the required CodeQL check would fail there. The
# two meta-repos on the list (.github, .github-private) keep their own inline
# codeql.yml and are never targeted.
#
# All deploy runs are --dry-run against a single --repo/--workflow with a fake
# `gh`, as in nosonar-marker-gate-rollout.bats.

bats_require_minimum_version 1.5.0

setup() {
  TT_TMP="$(mktemp -d "$BATS_TEST_TMPDIR/codeql.XXXXXX")"
  REPO_ROOT="$(cd -- "${BATS_TEST_DIRNAME}/../../.." && pwd)"
  SCRIPT="${REPO_ROOT}/scripts/deploy-standard-workflows.sh"
  AUDIT="${REPO_ROOT}/scripts/compliance-audit.sh"
  LIB="${REPO_ROOT}/scripts/lib/codeql-advanced.sh"
  TEMPLATE="${REPO_ROOT}/standards/workflows/codeql.yml"
  WF="codeql.yml"
  AGENT="codeql"
}

teardown() { rm -rf "$TT_TMP"; }

# Fake gh (same contract as nosonar-marker-gate-rollout.bats):
#   GH_MATCHING_REFS  newline `refs/tags/<agent>/…` for matching-refs.
#   GH_CONTENT_B64    base64 of the existing stub (unset → 404, stub missing).
#   GH_EXISTING_TAGS  newline `<agent>/<ref>` the assert-exists probe resolves
#                     (unset → every ref resolves).
install_gh_stub() {
  local bin="${TT_TMP}/bin"
  mkdir -p "$bin"
  cat > "$bin/gh" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = "api" ]; then
  case "$2" in
    *git/ref/tags/*)
      [ -z "${GH_EXISTING_TAGS:-}" ] && exit 0
      tag="${2##*/git/ref/tags/}"
      printf '%s\n' "$GH_EXISTING_TAGS" | grep -qxF "$tag" && exit 0
      printf 'Not Found\n' >&2
      exit 1 ;;
    *matching-refs/tags/*)
      [ -n "${GH_MATCHING_REFS:-}" ] && printf '%s\n' "${GH_MATCHING_REFS}"
      exit 0 ;;
    *code-scanning/default-setup)
      printf '%s\n' "${GH_CODEQL_DEFAULT_SETUP-not-configured}"; exit 0 ;;
    *contents/.github/workflows/agent-ingress.yml)
      echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
    *contents*)
      if [ -n "${GH_CONTENT_B64:-}" ]; then
        printf '{"sha":"abc123","content":"%s"}' "$GH_CONTENT_B64"
        exit 0
      fi
      exit 1 ;;
    repos/*/*)
      # Repository-access probe in probe_agent_ingress (after a 404 on agent-ingress).
      printf '%s\n' "${2##*/}"; exit 0 ;;
  esac
fi
printf 'gh: unexpected call: %s %s\n' "$1" "$2" >&2
exit 1
STUB
  chmod +x "$bin/gh"
  PATH="${bin}:${PATH}"; export PATH
}

b64() { base64 -w 0 2>/dev/null || base64 -b 0; }

channel_refs() {  # <M>
  local m="$1" t
  for t in stable next ring0 ring1; do printf 'refs/tags/%s/v%s-%s\n' "$AGENT" "$m" "$t"; done
}

deployed() {  # <ref>
  sed -E "s|(${AGENT}-reusable\.yml)@[^[:space:]]+|\1@${1}|" "$TEMPLATE"
}

# ---------------------------------------------------------------------------
# The list (scripts/lib/codeql-advanced.sh)
# ---------------------------------------------------------------------------

@test "lib: the five extended-suite repos from #1696 are on the advanced list" {
  run bash -c '
    source "$1"
    for r in worldchest broodminder-data repo-template incubator empower-personal-dashboard; do
      codeql_advanced_exception "$r" || { echo "missing $r"; exit 1; }
    done
  ' _ "$LIB"
  [ "$status" -eq 0 ]
}

# #1758 — ring 2, step 1: the default-suite JS/TS repos become stub consumers so
# the sweep deploys the stub. #1762 — step 2: on 2026-12-16 their default-branch
# stubs reported `CodeQL / CodeQL`, so they joined CODEQL_REUSABLE_RULESET_REPOS
# (ci-standards.md §2), bare or org-qualified.
@test "lib: the ring-2 repos are stub consumers on the reusable ruleset (#1758, #1762)" {
  run bash -c '
    source "$1"
    for r in broodly TalkTerm google-app-scripts; do
      codeql_uses_org_stub "$r"    || { echo "not a stub consumer: $r"; exit 1; }
      codeql_pending_stub "$r"     && { echo "still pending: $r"; exit 1; }
      codeql_reusable_ruleset "$r" || { echo "not on the reusable ruleset: $r"; exit 1; }
      codeql_reusable_ruleset "combsmith/$r" || { echo "org-qualified not on the reusable ruleset: $r"; exit 1; }
    done
    exit 0
  ' _ "$LIB"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

# #1766 — ring 3, step 1: bmad-bgreat-suite, ContentTwin and markets become stub
# consumers so the sweep deploys the stub. #1769 — step 2: on 2026-12-16 their
# named stubs were merged (bmad-bgreat-suite#553, ContentTwin#546, markets#579)
# and reported `CodeQL / CodeQL`, so they joined CODEQL_REUSABLE_RULESET_REPOS
# (ci-standards.md §2), bare or org-qualified.
@test "lib: the ring-3 repos are stub consumers on the reusable ruleset (#1766, #1769)" {
  run bash -c '
    source "$1"
    for r in bmad-bgreat-suite ContentTwin markets; do
      codeql_uses_org_stub "$r"           || { echo "not a stub consumer: $r"; exit 1; }
      codeql_uses_org_stub "combsmith/$r" || { echo "org-qualified not a stub consumer: $r"; exit 1; }
      codeql_pending_stub "$r"            && { echo "still pending: $r"; exit 1; }
      codeql_reusable_ruleset "$r"        || { echo "not on the reusable ruleset: $r"; exit 1; }
      codeql_reusable_ruleset "combsmith/$r" || { echo "org-qualified not on the reusable ruleset: $r"; exit 1; }
    done
    exit 0
  ' _ "$LIB"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "lib: codeql_uses_org_stub is the list minus the inline meta-repos" {
  run bash -c '
    source "$1"
    codeql_uses_org_stub worldchest      || { echo "worldchest"; exit 1; }
    codeql_uses_org_stub incubator       || { echo "incubator"; exit 1; }
    codeql_uses_org_stub .github         && { echo ".github"; exit 1; }
    codeql_uses_org_stub .github-private && { echo ".github-private"; exit 1; }
    codeql_uses_org_stub some-unlisted-repo && { echo "some-unlisted-repo (unlisted)"; exit 1; }
    codeql_uses_org_stub ""              && { echo "empty"; exit 1; }
    codeql_uses_org_stub combsmith/worldchest || { echo "org-qualified"; exit 1; }
    exit 0
  ' _ "$LIB"
  [ "$status" -eq 0 ]
}

# ---------------------------------------------------------------------------
# Deploy sweep
# ---------------------------------------------------------------------------

@test "deploy: codeql.yml is in DEPLOYABLE_WORKFLOWS" {
  run bash -c 'source "$1" >/dev/null 2>&1; is_deployable_workflow "$2"' _ "$SCRIPT" "$WF"
  [ "$status" -eq 0 ]
}

@test "deploy: a listed stable-tier repo missing the stub gets @codeql/v1-stable" {
  GH_MATCHING_REFS="$(channel_refs 1)"; export GH_MATCHING_REFS
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo broodminder-data --workflow "$WF"
  [ "$status" -eq 0 ]
  echo "$output" | grep -qF 'broodminder-data/codeql.yml would pin @codeql/v1-stable'
  echo "$output" | grep -qE "Would open PR for broodminder-data .* $WF"
}

@test "deploy: a listed repo whose default setup is still enabled (or unreadable) is not sent the stub" {
  GH_MATCHING_REFS="$(channel_refs 1)"; export GH_MATCHING_REFS
  install_gh_stub
  local st
  for st in configured ""; do
    GH_CODEQL_DEFAULT_SETUP="$st" run env GH_TOKEN=x GH_CODEQL_DEFAULT_SETUP="$st" bash "$SCRIPT" --dry-run --repo broodminder-data --workflow "$WF" --force
    [ "$status" -eq 0 ] || { echo "state '$st': $output"; return 1; }
    echo "$output" | grep -qF 'SKIP  broodminder-data/codeql.yml' || { echo "$output"; return 1; }
    run grep -qi 'Would open PR' <<< "$output"
    [ "$status" -eq 1 ] || { echo "state '$st' was targeted"; return 1; }
  done
}

@test "deploy: each ring-2 repo is sent the stub on @codeql/v1-stable (#1758)" {
  GH_MATCHING_REFS="$(channel_refs 1)"; export GH_MATCHING_REFS
  install_gh_stub
  local repo
  for repo in broodly TalkTerm google-app-scripts; do
    run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo "$repo" --workflow "$WF"
    [ "$status" -eq 0 ] || { echo "$repo: status $status: $output"; return 1; }
    echo "$output" | grep -qF "$repo/codeql.yml would pin @codeql/v1-stable" \
      || { echo "$repo: expected @codeql/v1-stable: $output"; return 1; }
    echo "$output" | grep -qE "Would open PR for $repo .* $WF" \
      || { echo "$repo: no stub PR: $output"; return 1; }
  done
}

@test "deploy: each ring-3 repo is sent the stub on @codeql/v1-stable (#1766)" {
  GH_MATCHING_REFS="$(channel_refs 1)"; export GH_MATCHING_REFS
  install_gh_stub
  local repo
  for repo in bmad-bgreat-suite ContentTwin markets; do
    run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo "$repo" --workflow "$WF"
    [ "$status" -eq 0 ] || { echo "$repo: status $status: $output"; return 1; }
    echo "$output" | grep -qF "$repo/codeql.yml would pin @codeql/v1-stable" \
      || { echo "$repo: expected @codeql/v1-stable: $output"; return 1; }
    echo "$output" | grep -qE "Would open PR for $repo .* $WF" \
      || { echo "$repo: no stub PR: $output"; return 1; }
  done
}

@test "deploy: each canary-ring repo gets its own ring channel" {
  GH_MATCHING_REFS="$(channel_refs 1)"; export GH_MATCHING_REFS
  install_gh_stub
  local pair repo tier
  for pair in incubator:next worldchest:ring0 empower-personal-dashboard:ring1; do
    repo="${pair%%:*}" tier="${pair#*:}"
    run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo "$repo" --workflow "$WF"
    [ "$status" -eq 0 ] || { echo "$repo: status $status: $output"; return 1; }
    echo "$output" | grep -qF "$repo/codeql.yml would pin @codeql/v1-$tier" \
      || { echo "$repo: expected @codeql/v1-$tier: $output"; return 1; }
  done
}

@test "deploy: an unlisted repo (still on default setup) never gets the stub" {
  GH_MATCHING_REFS="$(channel_refs 1)"; export GH_MATCHING_REFS
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo some-unlisted-repo --workflow "$WF"
  [ "$status" -eq 0 ]
  echo "$output" | grep -qF 'SKIP  some-unlisted-repo/codeql.yml'
  run grep -qi 'Would open PR' <<< "$output"
  [ "$status" -eq 1 ]
}

@test "deploy: the sweep never touches the meta-repos' inline codeql.yml" {
  GH_MATCHING_REFS="$(channel_refs 1)"; export GH_MATCHING_REFS
  GH_CONTENT_B64="$(printf 'name: CodeQL\njobs:\n  analyze:\n    runs-on: ubuntu-latest\n' | b64)"; export GH_CONTENT_B64
  install_gh_stub
  local r
  for r in .github .github-private; do
    run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo "$r" --workflow "$WF" --force
    [ "$status" -eq 0 ]
    run grep -qi 'Would open PR' <<< "$output"
    [ "$status" -eq 1 ] || { echo "$r was targeted"; return 1; }
  done
}

@test "deploy: no sync PR while codeql/v1-stable has not been cut" {
  export GH_MATCHING_REFS="refs/tags/codeql/v1-next
refs/tags/codeql/v1-ring0
refs/tags/codeql/v1-ring1"
  export GH_EXISTING_TAGS="codeql/v1-next
codeql/v1-ring0
codeql/v1-ring1"
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo broodminder-data --workflow "$WF"
  [ "$status" -eq 1 ]
  echo "$output" | grep -qi 'does not resolve'
  run grep -qi 'Would open PR' <<< "$output"
  [ "$status" -eq 1 ]
}

@test "deploy: a tier-correct stub matching the template is already compliant (no churn)" {
  GH_MATCHING_REFS="$(channel_refs 1)"; export GH_MATCHING_REFS
  GH_CONTENT_B64="$(deployed codeql/v1-stable | b64)"; export GH_CONTENT_B64
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo broodminder-data --workflow "$WF"
  [ "$status" -eq 0 ]
  run grep -qi 'Would open PR' <<< "$output"
  [ "$status" -eq 1 ]
}

@test "deploy: a pin-correct stub missing merge_group is drift and is re-synced" {
  GH_MATCHING_REFS="$(channel_refs 1)"; export GH_MATCHING_REFS
  GH_CONTENT_B64="$(deployed codeql/v1-stable \
    | grep -vE '^[[:space:]]+merge_group:' | b64)"; export GH_CONTENT_B64
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo broodminder-data --workflow "$WF"
  [ "$status" -eq 0 ]
  echo "$output" | grep -qE "Would open PR for broodminder-data .* $WF"
}

# #1753: the caller job's `name: CodeQL` makes the check report `CodeQL / CodeQL`,
# the context code-quality-codeql-reusable requires. A stub without it reports
# `codeql / CodeQL`, so it is drift whatever its pin, and the re-sync keeps the
# repo's ring channel pin.
unnamed() {  # <ref> — the deployed stub without the caller job's name: line
  deployed "$1" | grep -vE '^[[:space:]]+name:[[:space:]]*CodeQL'
}

@test "#1753: a ring-pinned stub without the job name is re-synced on its own ring channel" {
  GH_MATCHING_REFS="$(channel_refs 1)"; export GH_MATCHING_REFS
  install_gh_stub
  local pair repo tier
  for pair in incubator:next worldchest:ring0 empower-personal-dashboard:ring1; do
    repo="${pair%%:*}" tier="${pair#*:}"
    GH_CONTENT_B64="$(unnamed "codeql/v1-$tier" | b64)"; export GH_CONTENT_B64
    run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo "$repo" --workflow "$WF"
    [ "$status" -eq 0 ] || { echo "$repo: status $status: $output"; return 1; }
    if grep -q 'already compliant' <<< "$output"; then echo "$repo reported compliant: $output"; return 1; fi
    echo "$output" | grep -qE "Would open PR for $repo .* $WF" || { echo "$repo: no PR: $output"; return 1; }
    echo "$output" | grep -qF "$repo/codeql.yml would pin @codeql/v1-$tier" \
      || { echo "$repo: expected @codeql/v1-$tier: $output"; return 1; }
    echo "$output" | grep -qF "$repo/codeql.yml surface drift detected" \
      || { echo "$repo: expected an in-place re-sync: $output"; return 1; }
  done
}

@test "#1753: a ring-pinned stub that has the job name is skipped as compliant" {
  GH_MATCHING_REFS="$(channel_refs 1)"; export GH_MATCHING_REFS
  install_gh_stub
  local pair repo tier
  for pair in incubator:next worldchest:ring0 empower-personal-dashboard:ring1; do
    repo="${pair%%:*}" tier="${pair#*:}"
    GH_CONTENT_B64="$(deployed "codeql/v1-$tier" | b64)"; export GH_CONTENT_B64
    run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo "$repo" --workflow "$WF"
    [ "$status" -eq 0 ] || { echo "$repo: status $status: $output"; return 1; }
    echo "$output" | grep -qF "SKIP  $repo/.github/workflows/codeql.yml already compliant" \
      || { echo "$repo: not compliant: $output"; return 1; }
    run grep -qi 'Would open PR' <<< "$output"
    [ "$status" -eq 1 ] || { echo "$repo was targeted"; return 1; }
  done
}

@test "#1753: the re-synced stub gains name: CodeQL and keeps its ring pin" {
  run bash -c '
    source "$1" >/dev/null 2>&1
    template="$(< "$2")"
    existing="$(printf "%s\n" "$template" | grep -vE "^[[:space:]]+name:[[:space:]]*CodeQL" \
      | sed -E "s|(codeql-reusable\.yml)@[^[:space:]]+|\1@codeql/v1-ring0|")"
    stub_surface_drift "$template" "$existing" job-name || { echo "unnamed stub not drift"; exit 1; }
    merged="$(merge_guarded_surfaces codeql.yml "$template" "$existing")"
    final="$(printf "%s\n" "$merged" | ring_repin_uses codeql codeql/v1-ring0)"
    stub_any_surface_drift codeql.yml "$template" "$final" && { echo "still drifted"; printf "%s\n" "$final"; exit 1; }
    printf "%s\n" "$final" | grep -qE "^  codeql:$" || exit 1
    printf "%s\n" "$final" | grep -A1 -E "^  codeql:$" | grep -qxE "    name: CodeQL" || { echo "name not under the job"; printf "%s\n" "$final"; exit 1; }
    printf "%s\n" "$final" | grep -qF "codeql-reusable.yml@codeql/v1-ring0" || { echo "ring pin lost"; exit 1; }
    printf "%s\n" "$final" | grep -qF "@codeql/v1-stable" && { echo "moved to stable"; exit 1; }
    exit 0
  ' _ "$SCRIPT" "$TEMPLATE"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "#1753: a renamed caller job is drift; the repair replaces the name in place" {
  run bash -c '
    source "$1" >/dev/null 2>&1
    template="$(< "$2")"
    existing="$(printf "%s\n" "$template" | sed -E "s/^([[:space:]]+name:[[:space:]]*)CodeQL\$/\1Analyze/")"
    stub_surface_drift "$template" "$existing" job-name || { echo "renamed job not drift"; exit 1; }
    merged="$(merge_guarded_surfaces codeql.yml "$template" "$existing")"
    stub_surface_drift "$template" "$merged" job-name && { echo "still drifted"; exit 1; }
    [ "$(printf "%s\n" "$merged" | grep -cE "^[[:space:]]+name:")" -eq 1 ] || { echo "duplicate name"; printf "%s\n" "$merged"; exit 1; }
    exit 0
  ' _ "$SCRIPT" "$TEMPLATE"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "#1753: the job name is compared without inline comments or quotes" {
  run bash -c '
    source "$1" >/dev/null 2>&1
    template="$(< "$2")"
    existing="$(printf "%s\n" "$template" | sed -E "s/^([[:space:]]+name:[[:space:]]*)CodeQL\$/\1\"CodeQL\"  # required context/")"
    stub_surface_drift "$template" "$existing" job-name && { echo "quoted name flagged"; exit 1; }
    exit 0
  ' _ "$SCRIPT" "$TEMPLATE"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

# ---------------------------------------------------------------------------
# Compliance audit
# ---------------------------------------------------------------------------

@test "audit: codeql.yml is NOT a universal REQUIRED workflow" {
  run bash -c 'source "$1" >/dev/null 2>&1; printf "%s\n" "${REQUIRED_WORKFLOWS[@]}"' _ "$AUDIT"
  [ "$status" -eq 0 ]
  run grep -qxF "$WF" <<< "$output"
  [ "$status" -eq 1 ]
}

# audit_stub_pin <repo> <stub-yaml>: run check_centralized_workflow_stubs with
# only codeql.yml present. Prints FLAGGED:<check>.
audit_stub_pin() {
  FIXTURE_B64=$(printf '%s' "$2" | base64 | tr -d '\n'); export FIXTURE_B64
  AUDIT_MATCHING_REFS="$(channel_refs 1)"; export AUDIT_MATCHING_REFS
  run bash -c '
    source "$1" >/dev/null 2>&1
    ORG=combsmith
    gh() {
      case "$2" in
        *matching-refs/tags/*) printf "%s\n" "$AUDIT_MATCHING_REFS" ;;
        *) return 1 ;;
      esac
    }
    gh_api() {
      case "$1" in
        */contents/.github/workflows) printf "codeql.yml\n" ;;
        */contents/.github/workflows/codeql.yml) printf "%s" "$FIXTURE_B64" ;;
      esac
    }
    add_finding() { printf "FLAGGED:%s\n" "$3"; }
    check_centralized_workflow_stubs "$2"
  ' _ "$AUDIT" "$1"
}

@test "audit: a listed repo whose codeql.yml is not the org stub is flagged non-stub-codeql.yml" {
  audit_stub_pin broodminder-data "name: CodeQL
jobs:
  analyze:
    runs-on: ubuntu-latest
    steps:
      - uses: github/codeql-action/init@v3"
  [ "$status" -eq 0 ]
  echo "$output" | grep -q 'FLAGGED:non-stub-codeql.yml'
}

@test "audit: an @main pin on the stub is flagged" {
  audit_stub_pin broodminder-data "jobs:
  codeql:
    uses: combsmith/.github/.github/workflows/codeql-reusable.yml@main"
  [ "$status" -eq 0 ]
  echo "$output" | grep -q 'FLAGGED:non-stub-codeql.yml'
}

@test "audit: the tier-correct @codeql/v1-stable pin is accepted" {
  audit_stub_pin broodminder-data "jobs:
  codeql:
    uses: combsmith/.github/.github/workflows/codeql-reusable.yml@codeql/v1-stable"
  [ "$status" -eq 0 ]
  run grep -q 'FLAGGED:' <<< "$output"
  [ "$status" -eq 1 ]
}

@test "audit: .github-private's inline codeql.yml is not pin-checked" {
  audit_stub_pin .github-private "name: CodeQL
jobs:
  analyze:
    runs-on: ubuntu-latest
    steps:
      - uses: github/codeql-action/init@v3"
  [ "$status" -eq 0 ]
  run grep -q 'FLAGGED:' <<< "$output"
  [ "$status" -eq 1 ]
}

@test "audit: an unlisted repo's codeql.yml is left to the stray-codeql-workflow check" {
  audit_stub_pin some-unlisted-repo "jobs:
  codeql:
    uses: combsmith/.github/.github/workflows/codeql-reusable.yml@main"
  [ "$status" -eq 0 ]
  run grep -q 'FLAGGED:non-stub-codeql.yml' <<< "$output"
  [ "$status" -eq 1 ]
}

@test "audit: the stub's on/permissions/concurrency surfaces are guarded" {
  run bash -c 'source "$1" >/dev/null 2>&1; stub_guarded_surfaces "$2"' _ "$AUDIT" "$WF"
  [ "$status" -eq 0 ]
  [ "$output" = "on,permissions,concurrency,job-name" ]
}

@test "#1753 audit: a listed repo's stub without the job name is flagged job-name drift" {
  FIXTURE_B64=$(unnamed codeql/v1-next | base64 | tr -d '\n'); export FIXTURE_B64
  run bash -c '
    source "$1" >/dev/null 2>&1
    ORG=combsmith
    gh_api() {
      case "$1" in
        */contents/.github/workflows/codeql.yml) printf "%s" "$FIXTURE_B64" ;;
        *) return 1 ;;
      esac
    }
    add_finding() { printf "FLAGGED:%s\n" "$3"; }
    check_stub_surface_drift incubator
  ' _ "$AUDIT"
  [ "$status" -eq 0 ]
  [ "$output" = "FLAGGED:stub-surface-drift-codeql.yml-job-name" ] || { echo "$output"; return 1; }
}

@test "audit: the template is pin-managed, so the verbatim-stub check does not apply" {
  run bash -c 'source "$1" >/dev/null 2>&1; stub_is_verbatim_managed "$2"' _ "$AUDIT" "$TEMPLATE"
  [ "$status" -eq 1 ]
}

@test "audit: surface drift on a listed repo's stub is flagged; an unlisted repo is not surface-checked" {
  local drifted
  drifted="$(deployed codeql/v1-stable | grep -vE '^[[:space:]]+merge_group:')"
  FIXTURE_B64=$(printf '%s' "$drifted" | base64 | tr -d '\n'); export FIXTURE_B64
  local r want
  for r in broodminder-data some-unlisted-repo; do
    run bash -c '
      source "$1" >/dev/null 2>&1
      ORG=combsmith
      gh_api() {
        case "$1" in
          */contents/.github/workflows/codeql.yml) printf "%s" "$FIXTURE_B64" ;;
          *) return 1 ;;
        esac
      }
      add_finding() { printf "FLAGGED:%s\n" "$3"; }
      check_stub_surface_drift "$2"
    ' _ "$AUDIT" "$r"
    [ "$status" -eq 0 ]
    if [ "$r" = broodminder-data ]; then
      echo "$output" | grep -qx 'FLAGGED:stub-surface-drift-codeql.yml-on' || { echo "$r not flagged: $output"; return 1; }
    else
      run grep -q 'FLAGGED:stub-surface-drift-codeql.yml' <<< "$output"
      [ "$status" -eq 1 ] || { echo "$r flagged"; return 1; }
    fi
  done
}

@test "merge_guarded_surfaces: a drifted top-level permissions block is replaced in place, ahead of job-level permissions" {
  run bash -c '
    source "'"$SCRIPT"'"
    template="$(< "'"$TEMPLATE"'")"
    drifted="$(printf "%s\n" "$template" | awk "/^permissions:/ { print \"permissions: read-all\"; skip = 1; next } skip && /^[[:space:]]/ { next } { skip = 0; print }")"
    merged="$(merge_guarded_surfaces codeql.yml "$template" "$drifted" 2>/dev/null)"
    if stub_surface_drift "$template" "$merged" permissions; then echo "still drifted"; exit 1; fi
    first="$(printf "%s\n" "$merged" | grep -n "permissions:" | head -1 | cut -d: -f1)"
    jobs="$(printf "%s\n" "$merged" | grep -n "^jobs:" | cut -d: -f1)"
    [ "$first" -lt "$jobs" ]
  '
  [ "$status" -eq 0 ]
}

@test "#1753: a block-scalar job name equal to the template's is not drift" {
  run bash -c '
    source "$1" >/dev/null 2>&1
    template="$(< "$2")"
    existing="$(printf "%s\n" "$template" | awk "/^[[:space:]]+name:[[:space:]]*CodeQL\$/ { match(\$0, /[^ ]/); pad = substr(\$0, 1, RSTART - 1); print pad \"name: >-\"; print pad \"  CodeQL\"; next } { print }")"
    printf "%s\n" "$existing" | grep -q ">-" || { echo "fixture lacks block scalar"; exit 1; }
    stub_surface_drift "$template" "$existing" job-name && { echo "block scalar flagged"; exit 1; }
    exit 0
  ' _ "$SCRIPT" "$TEMPLATE"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "#1753: repairing a drifted block-scalar job name drops its continuation" {
  run bash -c '
    source "$1" >/dev/null 2>&1
    template="$(< "$2")"
    existing="$(printf "%s\n" "$template" | awk "/^[[:space:]]+name:[[:space:]]*CodeQL\$/ { match(\$0, /[^ ]/); pad = substr(\$0, 1, RSTART - 1); print pad \"name: >-\"; print pad \"  Other\"; next } { print }")"
    stub_surface_drift "$template" "$existing" job-name || { echo "drift not detected"; exit 1; }
    merged="$(stub_set_job_names "$template" "$existing")"
    printf "%s\n" "$merged" | grep -q "Other" && { echo "continuation left behind"; exit 1; }
    printf "%s\n" "$merged" | grep -q ">-" && { echo "header left behind"; exit 1; }
    stub_surface_drift "$template" "$merged" job-name && { echo "still drifted"; exit 1; }
    exit 0
  ' _ "$SCRIPT" "$TEMPLATE"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

# Builds a stub whose caller job name is replaced by the given scalar lines
# (split on ~, printed verbatim, after a `name:` key at the job's indent).
_scalar_fixture='
    source "$1" >/dev/null 2>&1
    template="$(< "$2")"
    existing="$(printf "%s\n" "$template" | awk -v body="$3" "/^[[:space:]]+name:[[:space:]]*CodeQL\$/ { match(\$0, /[^ ]/); pad = substr(\$0, 1, RSTART - 1); n = split(body, l, \"~\"); for (i = 1; i <= n; i++) print pad l[i]; next } { print }")"
'

@test "#1753: a multiline plain job name is drift and its continuation is removed" {
  run bash -c "$_scalar_fixture"'
    existing="$(printf "%s\n" "$existing" | sed "s/^\( *\)name: Other\$/\1name: Other\n\1  continued/")"
    printf "%s\n" "$existing" | grep -q "continued" || { echo "fixture lacks continuation"; exit 1; }
    stub_surface_drift "$template" "$existing" job-name || { echo "continuation not drift"; exit 1; }
    merged="$(stub_set_job_names "$template" "$existing")"
    printf "%s\n" "$merged" | grep -qE "Other|continued" && { echo "left behind"; exit 1; }
    stub_surface_drift "$template" "$merged" job-name && { echo "still drifted"; exit 1; }
    exit 0
  ' _ "$SCRIPT" "$TEMPLATE" "name: Other~  continued"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "#1753: a block-scalar name keeps blank and comment-looking lines as content" {
  run bash -c "$_scalar_fixture"'
    stub_surface_drift "$template" "$existing" job-name || { echo "comment line ignored"; exit 1; }
    merged="$(stub_set_job_names "$template" "$existing")"
    printf "%s\n" "$merged" | grep -qE "^ +(# extra|tail: value)$" && { echo "left behind"; printf "%s\n" "$merged"; exit 1; }
    stub_surface_drift "$template" "$merged" job-name && { echo "still drifted"; exit 1; }
    printf "%s\n" "$merged" | grep -qF "codeql-reusable.yml@" || { echo "pin lost"; exit 1; }
    exit 0
  ' _ "$SCRIPT" "$TEMPLATE" "name: |-~  CodeQL~  # extra~~  tail: value"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "#1753: a multiline quoted name keeps a deeper comment-looking line as content" {
  run bash -c "$_scalar_fixture"'
    stub_surface_drift "$template" "$existing" job-name || { echo "not drift"; exit 1; }
    merged="$(stub_set_job_names "$template" "$existing")"
    printf "%s\n" "$merged" | grep -qE "# extra|tail" && { echo "left behind"; printf "%s\n" "$merged"; exit 1; }
    stub_surface_drift "$template" "$merged" job-name && { echo "still drifted"; exit 1; }
    exit 0
  ' _ "$SCRIPT" "$TEMPLATE" "name: \"Other~  # extra~  tail\""
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}
