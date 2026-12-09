#!/usr/bin/env bats
# Issue #1670 — roll out the nosonar-marker-gate caller stub to the fleet.
#
# #1669 shipped the reusable, the Tier-1 template and the ring registry entry, but
# the stub was in no deploy list, so no sweep could carry it, and the audit did not
# require it. This file pins the rollout wiring:
#   1. deploy: the stub is in DEPLOYABLE_WORKFLOWS and the sweep emits the repo's
#      tier channel (a stable-tier repo gets @nosonar-marker-gate/v1-stable).
#   2. deploy: the assert-exists guard refuses that pin while the v1-stable tag has
#      not been cut. This is the sequencing caveat on the issue: no sync PR may open
#      with a ref that does not resolve, or the check never reports.
#   3. deploy: a pin-correct stub missing `merge_group` is surface drift and gets
#      re-synced, because the required check must report on the merge queue.
#   4. audit: the stub is a REQUIRED workflow, is pin-checked as a RING reusable,
#      is enrolled in the surface-drift guard, and is pin-managed (its template
#      calls a reusable), so the verbatim-stub check does not apply.
#
# All deploy runs are --dry-run against a single --repo/--workflow with a fake
# `gh`, mirroring persona-mention-deployable.bats: deterministic, no network.

bats_require_minimum_version 1.5.0

setup() {
  TT_TMP="$(mktemp -d "$BATS_TEST_TMPDIR/nosonar.XXXXXX")"
  REPO_ROOT="$(cd -- "${BATS_TEST_DIRNAME}/../../.." && pwd)"
  SCRIPT="${REPO_ROOT}/scripts/deploy-standard-workflows.sh"
  AUDIT="${REPO_ROOT}/scripts/compliance-audit.sh"
  TEMPLATE="${REPO_ROOT}/standards/workflows/nosonar-marker-gate.yml"
  WF="nosonar-marker-gate.yml"
  AGENT="nosonar-marker-gate"
}

teardown() { rm -rf "$TT_TMP"; }

# Fake gh, same contract as persona-mention-deployable.bats:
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
    *contents/.github/workflows/agent-ingress.yml)
      echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
    *contents*)
      if [ -n "${GH_CONTENT_B64:-}" ]; then
        printf '{"sha":"abc123","content":"%s"}' "$GH_CONTENT_B64"
        exit 0
      fi
      exit 1 ;;
    repos/*/markets|repos/*/.github-private)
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

# Channel tags for the agent at major <M> across every ring tier.
channel_refs() {  # <M>
  local m="$1" t
  for t in stable next ring0 ring1; do printf 'refs/tags/%s/v%s-%s\n' "$AGENT" "$m" "$t"; done
}

# The template re-pinned to <ref>, as the sweep would deploy it.
deployed() {  # <ref>
  sed -E "s|(${AGENT}-reusable\.yml)@[^[:space:]]+|\1@${1}|" "$TEMPLATE"
}

# ---------------------------------------------------------------------------
# Deploy sweep
# ---------------------------------------------------------------------------

@test "deploy: nosonar-marker-gate.yml is in DEPLOYABLE_WORKFLOWS" {
  run bash -c 'source "$1" >/dev/null 2>&1; is_deployable_workflow "$2"' _ "$SCRIPT" "$WF"
  [ "$status" -eq 0 ]
}

@test "deploy: a stable-tier repo missing the stub gets @nosonar-marker-gate/v1-stable" {
  # markets is in no explicit nosonar-marker-gate ring, so it falls to stable.
  GH_MATCHING_REFS="$(channel_refs 1)"; export GH_MATCHING_REFS
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo markets --workflow "$WF"
  [ "$status" -eq 0 ]
  echo "$output" | grep -qF '@nosonar-marker-gate/v1-stable'
  echo "$output" | grep -qE "Would open PR for markets .* $WF"
}

@test "deploy: no sync PR while nosonar-marker-gate/v1-stable has not been cut (issue sequencing)" {
  export GH_MATCHING_REFS="refs/tags/nosonar-marker-gate/v1-next
refs/tags/nosonar-marker-gate/v1-ring0
refs/tags/nosonar-marker-gate/v1-ring1"
  export GH_EXISTING_TAGS="nosonar-marker-gate/v1-next
nosonar-marker-gate/v1-ring0
nosonar-marker-gate/v1-ring1"
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo markets --workflow "$WF"
  [ "$status" -eq 1 ]
  echo "$output" | grep -qi 'does not resolve'
  run grep -qi 'Would open PR' <<< "$output"
  [ "$status" -eq 1 ]
}

@test "deploy: a tier-correct stub matching the template is already compliant (no churn)" {
  GH_MATCHING_REFS="$(channel_refs 1)"; export GH_MATCHING_REFS
  GH_CONTENT_B64="$(deployed nosonar-marker-gate/v1-stable | b64)"; export GH_CONTENT_B64
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo markets --workflow "$WF"
  [ "$status" -eq 0 ]
  run grep -qi 'Would open PR' <<< "$output"
  [ "$status" -eq 1 ]
}

@test "deploy: a pin-correct stub missing merge_group is drift and is re-synced" {
  GH_MATCHING_REFS="$(channel_refs 1)"; export GH_MATCHING_REFS
  GH_CONTENT_B64="$(deployed nosonar-marker-gate/v1-stable \
    | grep -vE '^[[:space:]]+merge_group:' | b64)"; export GH_CONTENT_B64
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo markets --workflow "$WF"
  [ "$status" -eq 0 ]
  echo "$output" | grep -qE "Would open PR for markets .* $WF"
}

@test "deploy: .github self-manages the stub and .github-private opts into the sweep" {
  run bash -c '
    source "$1" >/dev/null 2>&1
    [[ " ${SKIP_SELF_MANAGED[.github]} " == *" $2 "* ]] || { echo "not self-managed on .github"; exit 1; }
    [[ " ${SKIP_OVERRIDES[$2]:-} " == *" $ENGINE_HOST_REPO "* ]] || { echo "no .github-private opt-in"; exit 1; }
  ' _ "$SCRIPT" "$WF"
  [ "$status" -eq 0 ]
}

# ---------------------------------------------------------------------------
# Compliance audit
# ---------------------------------------------------------------------------

@test "audit: nosonar-marker-gate.yml is a REQUIRED workflow" {
  run bash -c 'source "$1" >/dev/null 2>&1; printf "%s\n" "${REQUIRED_WORKFLOWS[@]}"' _ "$AUDIT"
  [ "$status" -eq 0 ]
  grep -qxF "$WF" <<< "$output"
}

@test "audit: a repo without the stub is flagged missing-nosonar-marker-gate.yml" {
  local findings="$BATS_TEST_TMPDIR/findings.json"
  echo "[]" > "$findings"
  run bash -c '
    source "$1" >/dev/null 2>&1
    FINDINGS_FILE="$2"
    list_workflow_files() { return 0; }
    gh_api() {
      local wf="${1##*/}"
      [ "$wf" = "agent-ingress.yml" ] && return 1
      [ "$wf" = "nosonar-marker-gate.yml" ] && return 1
      case " $* " in *" .content "*) : ;; *) printf "%s" "$wf" ;; esac
      return 0
    }
    check_required_workflows markets
    jq -r ".[].check" "$FINDINGS_FILE"
  ' _ "$AUDIT" "$findings"
  [ "$status" -eq 0 ]
  grep -qx 'missing-nosonar-marker-gate.yml' <<< "$output"
}

# audit_stub_pin <stub-yaml>: run check_centralized_workflow_stubs on stable-tier
# markets with only nosonar-marker-gate.yml present. Prints FLAGGED:<check>.
audit_stub_pin() {
  FIXTURE_B64=$(printf '%s' "$1" | base64 | tr -d '\n'); export FIXTURE_B64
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
        */contents/.github/workflows) printf "nosonar-marker-gate.yml\n" ;;
        */contents/.github/workflows/nosonar-marker-gate.yml) printf "%s" "$FIXTURE_B64" ;;
      esac
    }
    add_finding() { printf "FLAGGED:%s\n" "$3"; }
    check_centralized_workflow_stubs markets
  ' _ "$AUDIT"
}

@test "audit: an @main pin on the stub is flagged as a non-stub RING pin" {
  audit_stub_pin "jobs:
  nosonar-marker-gate:
    uses: combsmith/.github/.github/workflows/nosonar-marker-gate-reusable.yml@main"
  [ "$status" -eq 0 ]
  echo "$output" | grep -q 'FLAGGED:non-stub-nosonar-marker-gate.yml'
}

@test "audit: the tier-correct @nosonar-marker-gate/v1-stable pin is accepted" {
  audit_stub_pin "jobs:
  nosonar-marker-gate:
    uses: combsmith/.github/.github/workflows/nosonar-marker-gate-reusable.yml@nosonar-marker-gate/v1-stable"
  [ "$status" -eq 0 ]
  run grep -q 'FLAGGED:non-stub-nosonar-marker-gate.yml' <<< "$output"
  [ "$status" -eq 1 ]
}

@test "audit: the stub's on/permissions/concurrency surfaces are guarded" {
  run bash -c 'source "$1" >/dev/null 2>&1; stub_guarded_surfaces "$2"' _ "$AUDIT" "$WF"
  [ "$status" -eq 0 ]
  [ "$output" = "on,permissions,concurrency" ]
}

@test "audit: the template is pin-managed, so the verbatim-stub check does not apply" {
  run bash -c 'source "$1" >/dev/null 2>&1; stub_is_verbatim_managed "$2"' _ "$AUDIT" "$TEMPLATE"
  [ "$status" -eq 1 ]
  run bash -c 'source "$1" >/dev/null 2>&1; printf "%s\n" "${VERBATIM_STUB_WORKFLOWS[@]}"' _ "$AUDIT"
  run grep -qxF "$WF" <<< "$output"
  [ "$status" -eq 1 ]
}

# ---------------------------------------------------------------------------
# .github-private: opted in via SKIP_OVERRIDES, so the drift guards must reach it
# even though it is in SKIP_REPOS (behavioural, not just config membership).
# ---------------------------------------------------------------------------

@test "deploy: opted-in .github-private with a pin-correct stub missing merge_group is re-synced" {
  GH_MATCHING_REFS="$(channel_refs 1)"; export GH_MATCHING_REFS
  GH_CONTENT_B64="$(deployed nosonar-marker-gate/v1-next \
    | grep -vE '^[[:space:]]+merge_group:' | b64)"; export GH_CONTENT_B64
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo .github-private --workflow "$WF"
  [ "$status" -eq 0 ]
  echo "$output" | grep -qE "Would open PR for \.github-private .* $WF"
}

@test "deploy: opted-in .github-private with a compliant stub is left alone (control)" {
  GH_MATCHING_REFS="$(channel_refs 1)"; export GH_MATCHING_REFS
  GH_CONTENT_B64="$(deployed nosonar-marker-gate/v1-next | b64)"; export GH_CONTENT_B64
  install_gh_stub
  run env GH_TOKEN=x bash "$SCRIPT" --dry-run --repo .github-private --workflow "$WF"
  [ "$status" -eq 0 ]
  run grep -qi 'Would open PR' <<< "$output"
  [ "$status" -eq 1 ]
}

# audit_private_surface <stub-yaml>: run check_stub_surface_drift on .github-private.
audit_private_surface() {
  FIXTURE_B64=$(printf '%s' "$1" | base64 | tr -d '\n'); export FIXTURE_B64
  run bash -c '
    source "$1" >/dev/null 2>&1
    ORG=combsmith
    gh_api() {
      case "$1" in
        */contents/.github/workflows/nosonar-marker-gate.yml) printf "%s" "$FIXTURE_B64" ;;
        *) return 1 ;;
      esac
    }
    add_finding() { printf "FLAGGED:%s\n" "$3"; }
    check_stub_surface_drift .github-private
  ' _ "$AUDIT"
}

@test "audit: .github-private nosonar stub missing merge_group is flagged for on: drift" {
  audit_private_surface "$(deployed nosonar-marker-gate/v1-next | grep -vE '^[[:space:]]+merge_group:')"
  [ "$status" -eq 0 ]
  echo "$output" | grep -qx 'FLAGGED:stub-surface-drift-nosonar-marker-gate.yml-on'
}

@test "audit: .github-private compliant nosonar stub is not flagged (control)" {
  audit_private_surface "$(deployed nosonar-marker-gate/v1-next)"
  [ "$status" -eq 0 ]
  run grep -q 'FLAGGED:' <<< "$output"
  [ "$status" -eq 1 ]
}

# Test pin-aware verbatim check for pin-managed required stubs
audit_pin_aware_drift() {
  FIXTURE_B64=$(printf '%s' "$1" | base64 | tr -d '\n'); export FIXTURE_B64
  run bash -c '
    source "$1" >/dev/null 2>&1
    ORG=combsmith
    gh_api() {
      case "$1" in
        */contents/.github/workflows) printf "nosonar-marker-gate.yml\n" ;;
        */contents/.github/workflows/nosonar-marker-gate.yml) printf "%s" "$FIXTURE_B64" ;;
      esac
    }
    add_finding() { printf "FLAGGED:%s\n" "$3"; }
    check_verbatim_stubs markets
  ' _ "$AUDIT"
}

@test "audit: pin-managed stub with correct structure but different pin passes pin-aware check" {
  audit_pin_aware_drift "$(deployed nosonar-marker-gate/v1-next)" nosonar-marker-gate.yml
  [ "$status" -eq 0 ]
  run grep -q 'FLAGGED:pin-managed-stub-drift' <<< "$output"
  [ "$status" -eq 1 ]
}

@test "audit: pin-managed stub with drift in structure is flagged" {
  local broken="$(deployed nosonar-marker-gate/v1-stable | sed 's/concurrency:/concurrency_broken:/')"
  audit_pin_aware_drift "$broken" nosonar-marker-gate.yml
  [ "$status" -eq 0 ]
  echo "$output" | grep -qx 'FLAGGED:pin-managed-stub-drift-nosonar-marker-gate.yml'
}
