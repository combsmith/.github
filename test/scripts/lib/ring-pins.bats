#!/usr/bin/env bats
# Unit tests for scripts/lib/ring-pins.sh — the canary-ring pin model shared by
# compliance-audit.sh (check_centralized_workflow_stubs) and
# deploy-standard-workflows.sh (is_already_compliant). The lib has no `main`, so
# it is sourced directly and its pure helpers are exercised in-process.

setup() {
  REPO_ROOT="$(cd -- "${BATS_TEST_DIRNAME}/../../.." && pwd)"
  # shellcheck source=/dev/null
  source "${REPO_ROOT}/scripts/lib/ring-pins.sh"
}

# #1092: ring_tier_for_repo is now agent-aware and derived from canary-rings.json.
# The tier is resolved from the given agent's rings[], falling back to the ring
# whose members contain "*" (today: stable). The meta-repo tiers are identical for
# every agent (next/ring0 are host-relative in the registry), so a representative
# agent exercises them.
@test "ring_tier_for_repo maps each tier (agent-aware, #1092)" {
  [ "$(ring_tier_for_repo agent-shield .github-private)" = "next" ]
  [ "$(ring_tier_for_repo agent-shield .github)" = "ring0" ]
  [ "$(ring_tier_for_repo agent-shield TalkTerm)" = "ring1" ]
  [ "$(ring_tier_for_repo agent-shield bmad-bgreat-suite)" = "ring1" ]
  [ "$(ring_tier_for_repo agent-shield markets)" = "stable" ]
  [ "$(ring_tier_for_repo agent-shield anything-else)" = "stable" ]
}

# #1092 AC4 — the point cases the issue enumerates verbatim.
@test "ring_tier_for_repo: markets is ring1 ONLY for apply-repo-settings (#1092 AC4)" {
  [ "$(ring_tier_for_repo apply-repo-settings markets)" = "ring1" ]
  [ "$(ring_tier_for_repo dev-lead markets)" = "stable" ]
  # markets is stable for every other agent, too.
  [ "$(ring_tier_for_repo auto-rebase markets)" = "stable" ]
  [ "$(ring_tier_for_repo pr-auto-review markets)" = "stable" ]
}

@test "ring_tier_for_repo: TalkTerm/.github/.github-private are agent-invariant (#1092 AC4)" {
  local a
  for a in $(jq -r '(.agents // {}) | keys[]?' "${REPO_ROOT}/standards/canary-rings.json"); do
    # #1696: codeql's rings hold only its stub consumers (scripts/lib/codeql-advanced.sh);
    # none of these three repos runs the CodeQL stub. Asserted in its own test below.
    [ "$a" = "codeql" ] && continue
    [ "$(ring_tier_for_repo "$a" TalkTerm)" = "ring1" ]
    [ "$(ring_tier_for_repo "$a" .github)" = "ring0" ]
    # #1594: dev-lead's pin_overrides moves its host's own stub to ring0 (SC2, #503).
    [ "$a" = "dev-lead" ] && continue
    [ "$(ring_tier_for_repo "$a" .github-private)" = "next" ]
  done
}

# #1696 — codeql's rings name only CodeQL stub consumers. The usual canaries run an
# inline CodeQL workflow (.github, .github-private) or default setup (TalkTerm), so
# they never execute the candidate and would stall the gate.
@test "ring_tier_for_repo: codeql rings are its stub consumers, not the usual canaries (#1696)" {
  [ "$(ring_tier_for_repo codeql incubator)" = "next" ]
  [ "$(ring_tier_for_repo codeql worldchest)" = "ring0" ]
  [ "$(ring_tier_for_repo codeql empower-personal-dashboard)" = "ring1" ]
  [ "$(ring_tier_for_repo codeql broodminder-data)" = "stable" ]
  [ "$(ring_tier_for_repo codeql repo-template)" = "stable" ]
  # Non-consumers fall to the wildcard; the sweep never deploys the stub to them anyway.
  [ "$(ring_tier_for_repo codeql .github-private)" = "stable" ]
  [ "$(ring_tier_for_repo codeql TalkTerm)" = "stable" ]
}

# #1594 — per-agent pin_overrides. Safe Release SC2 (#503) requires dev-lead's host
# (.github-private) to pin a PROMOTED tier for its own dev-lead stub, so the sweep
# must expect ring0 there instead of the host-relative `next`.
@test "ring_tier_for_repo: dev-lead pin_overrides puts .github-private on ring0 (#1594)" {
  [ "$(ring_tier_for_repo dev-lead combsmith/.github-private)" = "ring0" ]
  [ "$(ring_tier_for_repo dev-lead .github-private)" = "ring0" ]
  # .github is dev-lead's ring0 member already — unchanged.
  [ "$(ring_tier_for_repo dev-lead .github)" = "ring0" ]
  # Overrides are per-agent: other agents keep .github-private on next.
  [ "$(ring_tier_for_repo pr-review .github-private)" = "next" ]
  [ "$(ring_tier_for_repo agent-shield .github-private)" = "next" ]
}

# Minimal one-agent registry with a dev-lead-shaped ring set and the given
# pin_overrides JSON value. Prints the fixture path.
_override_fixture() {  # <name> <pin_overrides-json>
  local f="${BATS_TEST_TMPDIR}/$1.json"
  jq -n --argjson po "$2" '{
    org_infra_repos: ["combsmith/.github", "combsmith/.github-private"],
    agents: { "dev-lead": {
      host: "combsmith/.github-private",
      rings: [
        {channel: "next",   order: 0, members: ["$host"]},
        {channel: "ring0",  order: 1, members: ["$org_infra"]},
        {channel: "ring1",  order: 2, members: ["combsmith/TalkTerm"]},
        {channel: "stable", order: 3, members: ["*"]}
      ],
      pin_overrides: $po } } }' > "$f"
  printf '%s' "$f"
}

@test "ring_tier_for_repo: an override is matched by basename and cached (#1594)" {
  local f
  f="$(_override_fixture ok '{"combsmith/TalkTerm": {"tier": "stable", "reason": "x"}}')"
  RING_PINS_REGISTRY="$f"
  [ "$(ring_tier_for_repo dev-lead TalkTerm)" = "stable" ]
  [ "$(ring_tier_for_repo dev-lead combsmith/TalkTerm)" = "stable" ]
  # repos without an override still walk the rings
  [ "$(ring_tier_for_repo dev-lead .github-private)" = "next" ]
  # cached in-process like any other answer
  ring_tier_for_repo dev-lead TalkTerm >/dev/null
  [ "${_RING_TIER_CACHE[dev-lead,TalkTerm]}" = "stable" ]
}

@test "ring_tier_for_repo: a malformed override fails closed (rc 3, not cached) (#1594)" {
  local f po
  for po in \
    '{"combsmith/.github-private": {"tier": "ring9", "reason": "unknown tier"}}' \
    '{"combsmith/.github-private": {"reason": "no tier"}}' \
    '{"combsmith/.github-private": "ring0"}' \
    '["combsmith/.github-private"]'; do
    f="$(_override_fixture bad "$po")"
    RING_PINS_REGISTRY="$f" run ring_tier_for_repo dev-lead .github-private
    [ "$status" -eq 3 ] || { echo "not fail-closed for: $po (status=$status output=$output)"; false; }
    [[ "$output" == *"ring_tier_for_repo:"* ]]
  done
  # in-process: the failed lookup prints no tier and is not cached
  local rc=0 out
  RING_PINS_REGISTRY="$f"
  out="$(ring_tier_for_repo dev-lead .github-private 2>/dev/null)" || rc=$?
  [ "$rc" -eq 3 ]
  [ -z "$out" ]
  ring_tier_for_repo dev-lead .github-private >/dev/null 2>&1 || true
  [ -z "${_RING_TIER_CACHE[dev-lead,.github-private]+isset}" ]
}

# #1092 AC2 — the whole risk of the change: every agent EXCEPT apply-repo-settings
# must resolve identically to the old agent-agnostic hardcoded logic, for every
# repo. The old logic is inlined here as an independent oracle (NOT the impl).
@test "ring_tier_for_repo: no behaviour change for the other 15 agents (#1092 AC2)" {
  old_tier() {  # the pre-#1092 hardcoded case statement, verbatim
    case "$1" in
      .github-private)              printf 'next'  ;;
      .github)                      printf 'ring0' ;;
      TalkTerm | bmad-bgreat-suite) printf 'ring1' ;;
      *)                            printf 'stable' ;;
    esac
  }
  local a repo
  local -a repos=(.github-private .github TalkTerm bmad-bgreat-suite markets
                  broodly ContentTwin google-app-scripts some-unlisted-repo)
  for a in $(jq -r '(.agents // {}) | keys[]?' "${REPO_ROOT}/standards/canary-rings.json"); do
    [ "$a" = "apply-repo-settings" ] && continue
    # #1696: codeql's rings are its stub consumers, not the usual canaries (own test above).
    [ "$a" = "codeql" ] && continue
    for repo in "${repos[@]}"; do
      # #1594: dev-lead's pin_overrides pins its host's own stub to ring0 (SC2, #503) —
      # an intended PIN difference, asserted in its own test below.
      [ "$a" = "dev-lead" ] && [ "$repo" = ".github-private" ] && continue
      [ "$(ring_tier_for_repo "$a" "$repo")" = "$(old_tier "$repo")" ] \
        || { echo "drift: $a $repo -> $(ring_tier_for_repo "$a" "$repo") (old: $(old_tier "$repo"))"; false; }
    done
  done
  # apply-repo-settings is the ONE intended ring difference: markets moves to ring1.
  [ "$(ring_tier_for_repo apply-repo-settings markets)" != "$(old_tier markets)" ]
  [ "$(ring_tier_for_repo apply-repo-settings markets)" = "ring1" ]
}

# #1092 AC4 — the registry-conformance regression (analogue of #1088's
# "RING_REUSABLES equals the registry"): for every (agent, repo) pair the resolved
# tier equals an INDEPENDENT derivation straight from canary-rings.json.
@test "ring_tier_for_repo equals the canary-rings.json derivation for every pair (#1092 AC4)" {
  local rings="${REPO_ROOT}/standards/canary-rings.json"
  # Independent oracle: an agent's pin_overrides entry for the repo basename wins
  # (#1594); otherwise expand $host/$org_infra tokens, return the first ring
  # (registry order = tier order) whose members contain the repo basename, else
  # the ring whose members contain "*".
  expected_tier() {
    jq -r --arg a "$1" --arg repo "${2##*/}" '
      .agents[$a] as $ag
      | ([($ag.pin_overrides // {}) | to_entries[] | select((.key | sub(".*/";"")) == $repo) | .value.tier][0]) as $ov
      | if $ov != null then $ov else .
      | ($ag.host | sub(".*/";"")) as $host
      | ([.org_infra_repos[]? | sub(".*/";"")] - [$host]) as $orginfra
      | ( $ag.rings
          | map({ channel,
                  m: (reduce (.members[]?) as $x ([];
                        if   $x == "$host"      then . + [$host]
                        elif $x == "$org_infra" then . + $orginfra
                        else . + [($x | sub(".*/";""))] end)) }) ) as $r
      | ( ([$r[] | select(.m | index($repo)) | .channel][0])
          // ([$r[] | select(.m | index("*")) | .channel][0]) ) end' "$rings"
  }
  # The repo universe: every explicitly-named member plus the meta-repos and a
  # couple of fleet repos not named in any ring.
  local -a repos
  mapfile -t repos < <(
    { jq -r '.agents[].rings[].members[] | select(startswith("$")|not) | select(. != "*") | sub(".*/";"")' "$rings"
      printf '%s\n' .github .github-private markets broodly some-unlisted-repo
    } | sort -u)
  local a repo want got
  for a in $(jq -r '(.agents // {}) | keys[]?' "$rings"); do
    for repo in "${repos[@]}"; do
      want="$(expected_tier "$a" "$repo")"
      got="$(ring_tier_for_repo "$a" "$repo")"
      [ "$got" = "$want" ] || { echo "mismatch: $a $repo -> got=$got want=$want"; false; }
    done
  done
}

# #1096 — fail CLOSED on an unreadable/corrupt registry rather than silently
# returning `stable`. A missing or unparseable source of truth must surface as an
# error (non-zero) so the audit/deploy cannot accept or emit incorrect stable pins
# during an infra outage — mirroring ring_host_current_channel_major's fail-closed
# probe (#870). A genuine no-match on a READABLE registry still falls back to stable.
@test "ring_tier_for_repo: fails closed on an unreadable/corrupt registry (#1096)" {
  RING_PINS_REGISTRY="${BATS_TEST_TMPDIR}/does-not-exist.json" \
    run ring_tier_for_repo agent-shield markets
  [ "$status" -eq 3 ]
  [[ "$output" != "stable" ]]
  printf 'not-json{' > "${BATS_TEST_TMPDIR}/corrupt.json"
  RING_PINS_REGISTRY="${BATS_TEST_TMPDIR}/corrupt.json" \
    run ring_tier_for_repo agent-shield markets
  [ "$status" -eq 3 ]
  [[ "$output" != "stable" ]]
  # a readable registry with a genuine no-match (unknown agent) still returns stable
  run ring_tier_for_repo not-a-real-agent markets
  [ "$status" -eq 0 ]
  [ "$output" = "stable" ]
}

@test "ring_is_ring_reusable recognises the ring set (incl. dev-lead)" {
  ring_is_ring_reusable auto-rebase
  ring_is_ring_reusable pr-review-mention
  ring_is_ring_reusable dev-lead
  # channel-ified in #606 (Story B of the shim-identity epic #604)
  ring_is_ring_reusable feature-ideation
  ring_is_ring_reusable pr-auto-review
  # #1088: the 7 agents that had drifted OUT of RING_REUSABLES are all registered
  # in canary-rings.json, so they are ring-managed too. Before #1088 they returned
  # false here, so emit_ref_for returned empty and the deploy shipped their template
  # verbatim (hardcoded @<agent>/v1-stable) instead of the repo's tier channel.
  ring_is_ring_reusable add-to-project
  ring_is_ring_reusable apply-repo-settings
  ring_is_ring_reusable ci-failure-analyst
  ring_is_ring_reusable idea-enhancer
  ring_is_ring_reusable idea-triage
  ring_is_ring_reusable initiative-planner
  ring_is_ring_reusable persona-mention
  # a name that is NOT a registered agent is still not ring-managed
  ! ring_is_ring_reusable not-a-real-agent
}

# #1088 (AC1/AC3): RING_REUSABLES must not drift from the registry. It MUST equal
# `.agents | keys` in standards/canary-rings.json so every REGISTERED agent is
# ring-managed by the deploy sweep (emit_ref_for) and the audit — mirroring the
# "the agent choice list agrees with the registry" assertion in canary_rollout.bats.
@test "RING_REUSABLES equals the canary-rings.json agent registry (#1088)" {
  local reusables_sorted registry_sorted
  reusables_sorted="$(printf '%s\n' "${RING_REUSABLES[@]}" | sort -u)"
  registry_sorted="$(jq -r '(.agents // {}) | keys[]?' "${REPO_ROOT}/standards/canary-rings.json" | sort -u)"
  [ -n "$reusables_sorted" ]
  [ "$reusables_sorted" = "$registry_sorted" ]
}

@test "ring_canonical_ref: feature-ideation and pr-auto-review resolve to tier channels (#606)" {
  [ "$(ring_canonical_ref feature-ideation markets)" = "feature-ideation/stable" ]
  [ "$(ring_canonical_ref feature-ideation TalkTerm)" = "feature-ideation/ring1" ]
  [ "$(ring_canonical_ref pr-auto-review markets)" = "pr-auto-review/stable" ]
  [ "$(ring_canonical_ref pr-auto-review TalkTerm)" = "pr-auto-review/ring1" ]
}

@test "ring_canonical_ref is the repo's tier channel" {
  [ "$(ring_canonical_ref agent-shield TalkTerm)" = "agent-shield/ring1" ]
  [ "$(ring_canonical_ref agent-shield markets)" = "agent-shield/stable" ]
  [ "$(ring_canonical_ref agent-shield .github-private)" = "agent-shield/next" ]
  # #1594: dev-lead's pin_overrides pins its host's own stub to ring0 (SC2, #503).
  [ "$(ring_canonical_ref dev-lead .github-private)" = "dev-lead/ring0" ]
}

# #1092 — end-to-end: because the tier is now agent-aware, ring_canonical_ref (and
# thus the deploy/audit that consume it) computes markets as apply-repo-settings's
# ring1 channel, but every other agent still gets markets/stable.
@test "ring_canonical_ref: apply-repo-settings markets resolves to ring1, others to stable (#1092)" {
  [ "$(ring_canonical_ref apply-repo-settings markets)" = "apply-repo-settings/ring1" ]
  [ "$(ring_canonical_ref apply-repo-settings markets 1)" = "apply-repo-settings/v1-ring1" ]
  [ "$(ring_canonical_ref auto-rebase markets)" = "auto-rebase/stable" ]
}

@test "ring_canonical_ref: major-aware form yields <agent>/v<major>-<tier> (#657 F3)" {
  # A major argument opts the ref into the major-scoped channel line; the tier
  # is still the repo's ring tier.
  [ "$(ring_canonical_ref agent-shield markets 2)" = "agent-shield/v2-stable" ]
  [ "$(ring_canonical_ref agent-shield TalkTerm 2)" = "agent-shield/v2-ring1" ]
  [ "$(ring_canonical_ref agent-shield .github-private 5)" = "agent-shield/v5-next" ]
  [ "$(ring_canonical_ref dev-lead .github-private 5)" = "dev-lead/v5-ring0" ]  # pin_overrides (#1594)
  # No major argument is backward-compatible: the legacy bare-tier ref.
  [ "$(ring_canonical_ref agent-shield markets)" = "agent-shield/stable" ]
}

@test "ring_pinned_major: extracts M from v<M>-<tier>, empty for bare tier (#657 F3)" {
  [ "$(ring_pinned_major agent-shield/v3-stable)" = "3" ]
  [ "$(ring_pinned_major agent-shield/v12-ring1)" = "12" ]
  # Bare-tier (legacy/unmajored) refs carry no major.
  [ -z "$(ring_pinned_major agent-shield/stable)" ]
  [ -z "$(ring_pinned_major agent-shield/ring0)" ]
}

@test "ring_accepted_refs: canonical first, then the ring-channel grace" {
  run ring_accepted_refs auto-rebase TalkTerm
  [ "${lines[0]}" = "auto-rebase/ring1" ]                 # canonical = tier channel
  printf '%s\n' "${lines[@]}" | grep -qx "auto-rebase/stable"  # higher tier accepted
  # the pre-ring @v1/@v2 grace was dropped in #870 — migration complete
  ! printf '%s\n' "${lines[@]}" | grep -qx "v1"
  ! printf '%s\n' "${lines[@]}" | grep -qx "v2"
}

@test "ring_legacy_csv excludes the canonical and comma-joins the ring channels" {
  run ring_legacy_csv auto-rebase markets
  [[ "$output" == *"auto-rebase/next"* ]]
  [[ "$output" == *"auto-rebase/ring1"* ]]
  [[ "$output" != *"auto-rebase/stable"* ]]
  # no pre-ring grace
  [[ "$output" != *"v1"* ]]
  [[ "$output" != *"v2"* ]]
}

# ══ major-scoped channels tooling: F5 shared helpers (epic #657) ═══════════════

@test "ring_highest_major: picks the MAJOR of the highest strict semver" {
  [ "$(ring_highest_major 1.2.3 2.0.1 1.9.9)" = "2" ]
  [ "$(ring_highest_major 10.0.0 9.9.9)" = "10" ]
  # tolerate a leading v on the token
  [ "$(ring_highest_major v3.1.0 v2.9.9)" = "3" ]
}

@test "ring_highest_major: ignores non-semver tokens; empty when none valid" {
  [ "$(ring_highest_major 2.0.0 not-a-version 1.0.0)" = "2" ]
  [ -z "$(ring_highest_major)" ]
  [ -z "$(ring_highest_major 2-next latest '')" ]
}

# ── channel major (#870): the CALLER-CONTRACT major, not the release major ──────

@test "ring_highest_channel_major: picks the highest v<M>-<tier> channel token" {
  # channel tokens are `<M>-<tier>` (the `v` prefix is already stripped by the
  # caller, mirroring ring_host_current_channel_major's sed).
  [ "$(ring_highest_channel_major 1-stable 1-ring1 1-next)" = "1" ]
  [ "$(ring_highest_channel_major 2-stable 3-ring0 2-ring1)" = "3" ]
  [ "$(ring_highest_channel_major 10-stable 9-ring1)" = "10" ]
}

@test "ring_highest_channel_major: ignores RELEASE semver; empty when no channel token (#870)" {
  # The dev-lead regression: a high release major (14.0.0) must NOT be picked up —
  # only the channel tokens count, so v1 is the caller-contract major.
  [ "$(ring_highest_channel_major 14.0.0 1-stable 1-ring1)" = "1" ]
  # release-only input (no channel token) yields empty → callers fall back to bare.
  [ -z "$(ring_highest_channel_major 14.0.0 13.9.9)" ]
  [ -z "$(ring_highest_channel_major)" ]
  # a bare tier (no v<M>- major) is not a channel-major token.
  [ -z "$(ring_highest_channel_major stable ring1)" ]
}

@test "ring_repin_uses: rewrites the reusable uses: ref, preserving the trailing comment" {
  local stub="jobs:
  auto-rebase:
    uses: combsmith/.github/.github/workflows/auto-rebase-reusable.yml@auto-rebase/stable  # NOSONAR keep
    secrets: inherit"
  run bash -c 'source "'"$REPO_ROOT"'/scripts/lib/ring-pins.sh"; ring_repin_uses auto-rebase auto-rebase/v2-stable <<<"$1"' _ "$stub"
  [ "$status" -eq 0 ]
  [[ "$output" == *"auto-rebase-reusable.yml@auto-rebase/v2-stable  # NOSONAR keep"* ]]
  [[ "$output" != *"@auto-rebase/stable "* ]]
}

@test "ring_repin_uses: also rewrites a matching agent_ref (dev-lead stub)" {
  local stub="    uses: combsmith/.github-private/.github/workflows/dev-lead-reusable.yml@dev-lead/stable
    with:
      agent_ref: dev-lead/stable"
  run bash -c 'source "'"$REPO_ROOT"'/scripts/lib/ring-pins.sh"; ring_repin_uses dev-lead dev-lead/v4-ring1 <<<"$1"' _ "$stub"
  [ "$status" -eq 0 ]
  [[ "$output" == *"dev-lead-reusable.yml@dev-lead/v4-ring1"* ]]
  [[ "$output" == *"agent_ref: dev-lead/v4-ring1"* ]]
}

# The apply-repo-settings stub forwards a checkout_ref input that MUST stay in
# lockstep with the uses: channel pin (the reusable checks out .github at that
# ref). Re-pinning uses: without also re-pinning checkout_ref would run the
# ring-tier reusable while checking out the stable scripts — a version mismatch.
@test "ring_repin_uses: also rewrites a matching checkout_ref in lockstep, preserving the trailing comment" {
  local stub="    uses: combsmith/.github/.github/workflows/apply-repo-settings-reusable.yml@apply-repo-settings/v1-stable  # NOSONAR keep
    with:
      checkout_ref: apply-repo-settings/v1-stable  # keep in lockstep with the uses: channel pin"
  run bash -c 'source "'"$REPO_ROOT"'/scripts/lib/ring-pins.sh"; ring_repin_uses apply-repo-settings apply-repo-settings/v1-ring1 <<<"$1"' _ "$stub"
  [ "$status" -eq 0 ]
  [[ "$output" == *"apply-repo-settings-reusable.yml@apply-repo-settings/v1-ring1  # NOSONAR keep"* ]]
  [[ "$output" == *"checkout_ref: apply-repo-settings/v1-ring1  # keep in lockstep with the uses: channel pin"* ]]
  [[ "$output" != *"apply-repo-settings/v1-stable"* ]]
}

# pr-review's engine keeps its grandfathered `pr-review.yml` name (#1127), so the
# fleet caller's `uses:` line has no `-reusable` suffix. The re-pin must follow the
# registry's reusable filename and move `uses:` and `agent_ref:` in lockstep (#1125).
@test "ring_repin_uses: rewrites a grandfathered pr-review.yml pin and its agent_ref in lockstep (#1125)" {
  local stub="    uses: combsmith/.github-private/.github/workflows/pr-review.yml@pr-review/stable  # NOSONAR keep
    with:
      agent_ref: pr-review/stable"
  run bash -c 'source "'"$REPO_ROOT"'/scripts/lib/ring-pins.sh"; ring_repin_uses pr-review pr-review/v1-ring1 <<<"$1"' _ "$stub"
  [ "$status" -eq 0 ]
  [[ "$output" == *"workflows/pr-review.yml@pr-review/v1-ring1  # NOSONAR keep"* ]]
  [[ "$output" == *"agent_ref: pr-review/v1-ring1"* ]]
  [[ "$output" != *"pr-review/stable"* ]]
}

@test "ring_repin_uses: a pr-review re-pin never touches a pr-review-mention pin (#1125)" {
  local stub="    uses: combsmith/.github/.github/workflows/pr-review-mention-reusable.yml@pr-review-mention/v1-stable"
  run bash -c 'source "'"$REPO_ROOT"'/scripts/lib/ring-pins.sh"; ring_repin_uses pr-review pr-review/v1-ring1 <<<"$1"' _ "$stub"
  [ "$status" -eq 0 ]
  [ "$output" = "$stub" ]
}

@test "ring_vform_tier_aligned: true only for the repo's tier v-form (any major)" {
  ring_vform_tier_aligned auto-rebase/v2-ring1 auto-rebase TalkTerm    # ring1 repo
  ring_vform_tier_aligned auto-rebase/v9-stable auto-rebase markets    # stable repo
  # wrong tier for the repo → not aligned
  ! ring_vform_tier_aligned auto-rebase/v2-ring0 auto-rebase TalkTerm
  # bare tier (no v<M>-) → not a v-form
  ! ring_vform_tier_aligned auto-rebase/ring1 auto-rebase TalkTerm
}

# ── meta-repo self-host vs channel-consumer discrimination (#704) ──────────────

@test "ring_stub_selfhosts: true for a local ./ self-host ref" {
  # .github hosts agent-shield's reusable itself, so its own stub uses a local ref.
  local stub="jobs:
  agent-shield:
    uses: ./.github/workflows/agent-shield-reusable.yml  # local ref — always current
    secrets: inherit"
  run ring_stub_selfhosts agent-shield <<< "$stub"
  [ "$status" -eq 0 ]
}

@test "ring_stub_selfhosts: false for a channel-pinned consumer ref" {
  # .github does NOT host dev-lead (it lives in .github-private) — its stub is a
  # channel consumer, so it must be re-pinned, not treated as self-host.
  local stub="jobs:
  dev-lead:
    uses: combsmith/.github-private/.github/workflows/dev-lead-reusable.yml@dev-lead/ring0
    with:
      agent_ref: dev-lead/ring0"
  run ring_stub_selfhosts dev-lead <<< "$stub"
  [ "$status" -ne 0 ]
}

@test "ring_stub_selfhosts: false when the stub does not reference the reusable at all" {
  local stub="jobs:
  something-else:
    uses: ./.github/workflows/other-reusable.yml"
  run ring_stub_selfhosts dev-lead <<< "$stub"
  [ "$status" -ne 0 ]
}

# ── gh-backed channel-major / tag-existence helpers (#870) ──────────────────────
# These read the host repo's tags via `gh api`, so a fake gh is put on PATH. It
# serves matching-refs (already `--jq '.[]?.ref'`-projected, one ref per line) and
# single-ref existence probes.

_install_gh_stub() {
  local bin="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "$bin"
  cat > "$bin/gh" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = "api" ]; then
  case "$2" in
    *git/ref/tags/*)
      tag="${2##*/git/ref/tags/}"
      printf '%s\n' "${GH_EXISTING_TAGS:-}" | grep -qxF "$tag" && exit 0
      printf 'Not Found\n' >&2
      exit 1 ;;
    *matching-refs/tags/*)
      [ -n "${GH_MATCHING_REFS:-}" ] && printf '%s\n' "${GH_MATCHING_REFS}"
      exit 0 ;;
  esac
fi
exit 0
STUB
  chmod +x "$bin/gh"
  PATH="${bin}:${PATH}"; export PATH
}

@test "ring_host_current_channel_major: picks v1 for dev-lead despite a v14 release tag (#870)" {
  export GH_MATCHING_REFS="refs/tags/dev-lead/v14.0.0
refs/tags/dev-lead/v1-stable
refs/tags/dev-lead/v1-next
refs/tags/dev-lead/v1-ring0
refs/tags/dev-lead/v1-ring1"
  _install_gh_stub
  [ "$(ring_host_current_channel_major combsmith/.github-private dev-lead)" = "1" ]
}

@test "ring_host_current_channel_major: empty when only release tags exist (#870)" {
  export GH_MATCHING_REFS="refs/tags/auto-rebase/v2.3.1
refs/tags/auto-rebase/v1.0.0"
  _install_gh_stub
  [ -z "$(ring_host_current_channel_major combsmith/.github auto-rebase)" ]
}

@test "ring_tag_exists: true only for a ref present on the host (#870)" {
  export GH_EXISTING_TAGS="dev-lead/v1-ring1
dev-lead/v1-stable"
  _install_gh_stub
  run ring_tag_exists combsmith/.github-private dev-lead/v1-ring1
  [ "$status" -eq 0 ]
  run ring_tag_exists combsmith/.github-private dev-lead/v1-ring0
  [ "$status" -ne 0 ]
}

# ── ring_reusable_file / ring_caller_stub — registry-derived names (#1166) ──
# pinned-version-report.sh scans each ring agent's caller stub for the reusable it
# pins. Both filenames are derived from the registry so a grandfathered agent that
# breaks the `<agent>.yml` / `<agent>-reusable.yml` convention (pr-review: engine
# `pr-review.yml` invoked by `pr-review-trigger.yml`, #1127) is matched rather than
# silently omitted from the report.
@test "ring_reusable_file: convention for a normally-named agent (#1166)" {
  [ "$(ring_reusable_file dev-lead)" = "dev-lead-reusable.yml" ]
  [ "$(ring_reusable_file pr-auto-review)" = "pr-auto-review-reusable.yml" ]
}

@test "ring_reusable_file: grandfathered engine name for pr-review (#1166)" {
  # Must be the legacy `pr-review.yml`, NOT the conventional `pr-review-reusable.yml` —
  # the report's `uses:` matcher keys on this, and the wrong suffix omits pr-review.
  [ "$(ring_reusable_file pr-review)" = "pr-review.yml" ]
}

@test "ring_reusable_file: falls back to the convention for an unknown agent (#1166)" {
  [ "$(ring_reusable_file not-an-agent)" = "not-an-agent-reusable.yml" ]
}

@test "ring_caller_stub: convention for an agent without an override (#1166)" {
  [ "$(ring_caller_stub dev-lead)" = ".github/workflows/dev-lead.yml" ]
  [ "$(ring_caller_stub not-an-agent)" = ".github/workflows/not-an-agent.yml" ]
}

@test "ring_caller_stub: registry caller_stub override for pr-review (#1166)" {
  # The engine `pr-review.yml` is workflow_call-only and carries no self-referencing
  # `uses:`; the real pinned caller is the separate `pr-review-trigger.yml` stub.
  [ "$(ring_caller_stub pr-review)" = ".github/workflows/pr-review-trigger.yml" ]
}

# ── #1267: current channel major PER TIER — a superseded major is drift ─────────
# "Any major" acceptance had no upper bound, so a stub left on an abandoned channel
# family (dev-lead/v1-stable while promotion moves dev-lead/v139-*) read as healthy
# forever. The current major is per TIER: when a new major is cut at next/ring0 only,
# a stable repo's current major is still the older one.

@test "ring_tier_channel_major: highest major whose channel tag exists for THAT tier (#1267)" {
  [ "$(ring_tier_channel_major stable 1-stable 139-stable 139-next 139.50.2)" = "139" ]
  # new major cut at next/ring0 only → stable stays on v1, ring0 moves to v2
  [ "$(ring_tier_channel_major stable 2-next 2-ring0 1-ring1 1-stable)" = "1" ]
  [ "$(ring_tier_channel_major ring0  2-next 2-ring0 1-ring1 1-stable)" = "2" ]
  [ "$(ring_tier_channel_major ring1  2-next 2-ring0 1-ring1 1-stable)" = "1" ]
  # no channel tag for the tier → empty; release semver and other tiers ignored
  [ -z "$(ring_tier_channel_major ring1 1-stable 14.0.0)" ]
  [ -z "$(ring_tier_channel_major stable)" ]
  # ring1 must not match ring10
  [ -z "$(ring_tier_channel_major ring1 3-ring10)" ]
}

@test "ring_pin_current: stale major is drift, current major is compliant (#1267)" {
  export GH_MATCHING_REFS="refs/tags/dev-lead/v1-stable
refs/tags/dev-lead/v139.50.2
refs/tags/dev-lead/v139-stable
refs/tags/dev-lead/v139-ring1
refs/tags/dev-lead/v139-ring0
refs/tags/dev-lead/v139-next"
  _install_gh_stub
  local rc=0
  ring_pin_current combsmith/.github-private dev-lead broodminder-data dev-lead/v1-stable || rc=$?
  [ "$rc" -eq 1 ]
  [ "$RING_EXPECTED_REF" = "dev-lead/v139-stable" ]
  rc=0
  ring_pin_current combsmith/.github-private dev-lead broodminder-data dev-lead/v139-stable || rc=$?
  [ "$rc" -eq 0 ]
  [ "$RING_EXPECTED_REF" = "dev-lead/v139-stable" ]
  # wrong tier (current major) and bare tier are still drift
  rc=0
  ring_pin_current combsmith/.github-private dev-lead broodminder-data dev-lead/v139-ring1 || rc=$?
  [ "$rc" -eq 1 ]
  rc=0
  ring_pin_current combsmith/.github-private dev-lead broodminder-data dev-lead/stable || rc=$?
  [ "$rc" -eq 1 ]
}

@test "ring_pin_current: new major cut on some tiers only is resolved per tier (#1267)" {
  export GH_MATCHING_REFS="refs/tags/dev-lead/v2-next
refs/tags/dev-lead/v2-ring0
refs/tags/dev-lead/v1-ring1
refs/tags/dev-lead/v1-stable"
  _install_gh_stub
  local rc=0
  # stable repo on v1-stable: v2-stable does not exist → still current
  ring_pin_current combsmith/.github-private dev-lead markets dev-lead/v1-stable || rc=$?
  [ "$rc" -eq 0 ]
  [ "$RING_EXPECTED_REF" = "dev-lead/v1-stable" ]
  # a pin on the uncut v2-stable is drift, never "current"
  rc=0
  ring_pin_current combsmith/.github-private dev-lead markets dev-lead/v2-stable || rc=$?
  [ "$rc" -eq 1 ]
  [ "$RING_EXPECTED_REF" = "dev-lead/v1-stable" ]
  # ring0 repo (.github, for the .github-private-hosted dev-lead) on v1-ring0 → drift → v2-ring0
  rc=0
  ring_pin_current combsmith/.github-private dev-lead .github dev-lead/v1-ring0 || rc=$?
  [ "$rc" -eq 1 ]
  [ "$RING_EXPECTED_REF" = "dev-lead/v2-ring0" ]
}

@test "ring_pin_current: a failed tag probe fails closed (rc 2, no expected ref) (#1267)" {
  local bin="${BATS_TEST_TMPDIR}/failbin"
  mkdir -p "$bin"
  printf '#!/usr/bin/env bash\necho "HTTP 502" >&2\nexit 1\n' > "$bin/gh"
  chmod +x "$bin/gh"
  PATH="${bin}:${PATH}"
  local rc=0
  ring_pin_current combsmith/.github-private dev-lead broodly dev-lead/v1-stable 2>/dev/null || rc=$?
  [ "$rc" -eq 2 ]
  [ -z "$RING_EXPECTED_REF" ]
}

@test "ring_pin_current: no channel tag at all keeps the bare-tier grace (#1267, unchanged)" {
  export GH_MATCHING_REFS="refs/tags/auto-rebase/v2.3.1"
  _install_gh_stub
  local rc=0
  ring_pin_current combsmith/.github auto-rebase markets auto-rebase/stable || rc=$?
  [ "$rc" -eq 0 ]
  [ "$RING_EXPECTED_REF" = "auto-rebase/stable" ]
}
