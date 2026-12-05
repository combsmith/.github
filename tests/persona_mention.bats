#!/usr/bin/env bats
# Unit tests for the persona @-mention routing core (scripts/lib/persona-mention.sh).
# Standard: standards/persona-standards.md §4.1 (addressing).
#
# The recursion guards get the most coverage here on purpose: .github-private#860
# burned 1,481 acks in 4.5h from a single self-loop, and with N mutually
# addressable personas the cycles are combinatorial rather than self-loops. A
# regression in pm_should_route is the expensive kind.

SCRIPT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
LIB="$SCRIPT_DIR/scripts/lib/persona-mention.sh"

setup() {
  # shellcheck source=/dev/null
  source "$LIB"
}

# A minimal manifest shaped like personas/qa-lead/persona.yml.
manifest() {
  local surface_block="${1:-}"
  cat <<YAML
id: qa-lead
name: QA Lead
address:
  handle: combsmith/qa-lead
triggers:
  default_mode: advisory
  opt_out_label: qa-lead:hands-off
  surfaces:
${surface_block}
trust:
  author_association_floor: [OWNER, MEMBER, COLLABORATOR]
YAML
}

MENTION_ON='    - surface: mention
      enabled: true
      mode: advisory'

# --- slug extraction -------------------------------------------------------

@test "pm_extract_slugs finds a handle in prose" {
  run pm_extract_slugs "hey @combsmith/qa-lead please look at this"
  [ "$status" -eq 0 ]
  [ "$output" = "qa-lead" ]
}

@test "pm_extract_slugs collapses duplicates so one mention dispatches once" {
  run pm_extract_slugs "@combsmith/qa-lead and again @combsmith/qa-lead"
  [ "$output" = "qa-lead" ]
}

@test "pm_extract_slugs finds several distinct personas, order preserved" {
  run pm_extract_slugs "@combsmith/qa-lead and @combsmith/dev-lead"
  [ "${lines[0]}" = "qa-lead" ]
  [ "${lines[1]}" = "dev-lead" ]
  [ "${#lines[@]}" -eq 2 ]
}

@test "pm_extract_slugs ignores a bare user handle" {
  # '@qa-lead' is a REAL GitHub account owned by a stranger (§4.1) — the whole
  # reason handles are org-scoped. It must never route.
  run pm_extract_slugs "@qa-lead take a look"
  [ -z "$output" ]
}

@test "pm_extract_slugs ignores another org's handle" {
  run pm_extract_slugs "@some-other-org/qa-lead take a look"
  [ -z "$output" ]
}

@test "pm_extract_slugs finds nothing in a plain comment" {
  run pm_extract_slugs "looks good to me, shipping"
  [ -z "$output" ]
}

# --- recursion guards ------------------------------------------------------

@test "pm_is_agent_comment matches any persona-authored comment, not one exact string" {
  run pm_is_agent_comment '<!-- persona:qa-lead --> risk looks low'
  [ "$status" -eq 0 ]
  run pm_is_agent_comment '<!-- persona:dev-lead ack --> on it'
  [ "$status" -eq 0 ]
}

@test "pm_is_agent_comment does not match a human comment" {
  run pm_is_agent_comment 'no marker here'
  [ "$status" -ne 0 ]
}

# pm_is_agent_authored_body is the PR-path axis 2: a PR body is AUTHORED as a
# persona only when the marker leads it (pr_ensure_marker's convention). A marker
# anywhere else is a quotation and must not suppress routing (#1286).

@test "pm_is_agent_authored_body matches a body whose first line is the marker" {
  run pm_is_agent_authored_body $'<!-- persona:qa-lead -->\n## Summary\nautomated PR'
  [ "$status" -eq 0 ]
}

@test "pm_is_agent_authored_body ignores leading blank lines and indentation" {
  run pm_is_agent_authored_body $'\n\n   \n<!-- persona:qa-lead -->\nbody'
  [ "$status" -eq 0 ]
  run pm_is_agent_authored_body $'  \t<!-- persona:dev-lead -->\nbody'
  [ "$status" -eq 0 ]
  run pm_is_agent_authored_body $'\r\n<!-- persona:dev-lead -->\r\nbody'
  [ "$status" -eq 0 ]
}

@test "pm_is_agent_authored_body does not match a marker quoted mid-body in prose" {
  run pm_is_agent_authored_body $'## Summary\n\nThe `<!-- persona:solution-architect -->` marker is unchanged.'
  [ "$status" -eq 1 ]
}

@test "pm_is_agent_authored_body does not match a marker inside a later fenced code block" {
  run pm_is_agent_authored_body $'## Summary\n\n```\n<!-- persona:qa-lead -->\n```'
  [ "$status" -eq 1 ]
}

@test "pm_is_agent_authored_body does not match an empty or blank body" {
  run pm_is_agent_authored_body ''
  [ "$status" -eq 1 ]
  run pm_is_agent_authored_body $'\n  \n'
  [ "$status" -eq 1 ]
}

@test "pm_is_bot_actor recognises the agent identities" {
  run pm_is_bot_actor donpetry-bot
  [ "$status" -eq 0 ]
  run pm_is_bot_actor 'github-actions[bot]'
  [ "$status" -eq 0 ]
}

@test "pm_is_bot_actor does not match a human" {
  run pm_is_bot_actor don-petry
  [ "$status" -ne 0 ]
}

@test "pm_should_route blocks a comment authored by an agent (axis 1)" {
  run pm_should_route donpetry-bot OWNER "@combsmith/qa-lead please review"
  [ "$status" -ne 0 ]
}

@test "pm_should_route blocks a comment carrying the agent marker (axis 2)" {
  run pm_should_route don-petry OWNER '<!-- persona:qa-lead --> @combsmith/dev-lead over to you'
  [ "$status" -ne 0 ]
}

@test "pm_should_route blocks the combinatorial cross-persona loop" {
  # The failure mode §4.1 warns about: qa-lead answering a thread and mentioning
  # dev-lead. Marked AND bot-authored — either axis alone must stop it.
  run pm_should_route donpetry-bot OWNER '<!-- persona:qa-lead --> @combsmith/dev-lead your turn'
  [ "$status" -ne 0 ]
}

@test "pm_should_route allows a trusted human addressing a persona" {
  run pm_should_route don-petry OWNER "@combsmith/qa-lead please review"
  [ "$status" -eq 0 ]
}

@test "pm_should_route blocks an untrusted commenter" {
  run pm_should_route drive-by NONE "@combsmith/qa-lead please review"
  [ "$status" -ne 0 ]
}

@test "pm_should_route blocks a comment that addresses nobody" {
  run pm_should_route don-petry OWNER "looks good to me"
  [ "$status" -ne 0 ]
}

# --- trust -----------------------------------------------------------------

@test "pm_trust_ok admits an association in the floor" {
  run pm_trust_ok MEMBER OWNER MEMBER COLLABORATOR
  [ "$status" -eq 0 ]
}

@test "pm_trust_ok denies an association outside the floor" {
  run pm_trust_ok CONTRIBUTOR OWNER MEMBER COLLABORATOR
  [ "$status" -ne 0 ]
}

@test "pm_trust_ok denies when the floor is empty" {
  # A persona that declared no floor must not be MORE permissive than one that did.
  run pm_trust_ok OWNER
  [ "$status" -ne 0 ]
}

@test "pm_trust_ok denies an empty association" {
  run pm_trust_ok "" OWNER MEMBER
  [ "$status" -ne 0 ]
}

# --- manifest decisions ----------------------------------------------------

@test "pm_mention_decision reads an explicit enabled mention surface" {
  run pm_mention_decision "$(manifest "$MENTION_ON")"
  [ "$output" = "true advisory qa-lead:hands-off" ]
}

@test "pm_mention_decision honours an explicitly disabled mention surface" {
  run pm_mention_decision "$(manifest '    - surface: mention
      enabled: false
      mode: advisory')"
  [ "$output" = "false advisory qa-lead:hands-off" ]
}

@test "pm_mention_decision falls back to default_mode advisory when unlisted" {
  run pm_mention_decision "$(manifest '    - surface: issues
      enabled: true
      mode: advisory')"
  [ "$output" = "true advisory qa-lead:hands-off" ]
}

@test "pm_mention_decision treats default_mode off as not addressable" {
  local m
  m="$(manifest '    - surface: issues
      enabled: true
      mode: advisory')"
  run pm_mention_decision "${m/default_mode: advisory/default_mode: off}"
  [ "${output% *}" = "false off" ]
}

@test "pm_mention_decision surfaces a write-mode mention" {
  run pm_mention_decision "$(manifest '    - surface: mention
      enabled: true
      mode: write
      gate_label: qa-lead')"
  [ "$output" = "true write qa-lead:hands-off" ]
}

@test "pm_mention_trust_floor defaults to the persona-wide floor" {
  run pm_mention_trust_floor "$(manifest "$MENTION_ON")"
  [ "$output" = "OWNER MEMBER COLLABORATOR" ]
}

@test "pm_mention_trust_floor lets a surface tighten the persona-wide floor" {
  run pm_mention_trust_floor "$(manifest '    - surface: mention
      enabled: true
      mode: advisory
      trust_floor: [OWNER]')"
  [ "$output" = "OWNER" ]
}

@test "pm_persona_id reads the id the manifest claims" {
  run pm_persona_id "$(manifest "$MENTION_ON")"
  [ "$output" = "qa-lead" ]
}

@test "pm_manifest_query fails loudly on unparseable YAML" {
  run pm_manifest_query '.id' <<<'this: [is: not: yaml'
  [ "$status" -ne 0 ]
}

# --- urls ------------------------------------------------------------------

@test "pm_manifest_url builds the raw manifest path by convention" {
  run pm_manifest_url qa-lead
  [ "$output" = "https://raw.githubusercontent.com/combsmith/.github-private/main/personas/qa-lead/persona.yml" ]
}

@test "pm_manifest_url honours PERSONA_REF for testing against a branch" {
  PERSONA_REF=some-branch run pm_manifest_url qa-lead
  [[ "$output" == */some-branch/personas/qa-lead/persona.yml ]]
}

# --- mention precision (#755 finding 9) ------------------------------------
# The router must not be MORE trigger-happy than GitHub itself. Firing where
# GitHub renders no mention means pasting an example summons an agent.

@test "pm_extract_slugs ignores a handle inside a fenced code block" {
  run pm_extract_slugs 'Example:
```
@combsmith/qa-lead review this
```
done'
  [ -z "$output" ]
}

@test "pm_extract_slugs ignores a handle inside a tilde fence" {
  run pm_extract_slugs 'Example:
~~~
@combsmith/qa-lead review this
~~~
done'
  [ -z "$output" ]
}

@test "pm_extract_slugs ignores a handle in inline code" {
  run pm_extract_slugs 'The handle is `@combsmith/qa-lead` for QA.'
  [ -z "$output" ]
}

@test "pm_extract_slugs ignores a handle in a blockquote (quote-reply)" {
  # GitHub's one-click Quote reply prefixes '>'. Re-running an agent over quoted
  # text is not what the quoter meant, and no recursion axis catches it.
  run pm_extract_slugs '> @combsmith/qa-lead please review

Agreed.'
  [ -z "$output" ]
}

@test "pm_extract_slugs still fires on a real mention beside a quote" {
  run pm_extract_slugs '> some earlier comment

@combsmith/qa-lead thoughts?'
  [ "$output" = "qa-lead" ]
}

@test "pm_extract_slugs still fires on a real mention after a code block" {
  run pm_extract_slugs 'Repro:
```
npm test
```
@combsmith/qa-lead can you look?'
  [ "$output" = "qa-lead" ]
}

@test "pm_should_route ignores a comment whose only handle is in a code fence" {
  run pm_should_route don-petry OWNER 'docs:
```
@combsmith/qa-lead
```'
  [ "$status" -ne 0 ]
}

# --- gate_label (#755 finding 2) -------------------------------------------

@test "pm_mention_gate_label returns the gate for a write-mode mention" {
  run pm_mention_gate_label "$(manifest '    - surface: mention
      enabled: true
      mode: write
      gate_label: qa-lead')"
  [ "$output" = "qa-lead" ]
}

@test "pm_mention_gate_label is empty for an advisory mention" {
  run pm_mention_gate_label "$(manifest "$MENTION_ON")"
  [ -z "$output" ]
}

@test "pm_mention_gate_label is empty when the surface is absent" {
  run pm_mention_gate_label "$(manifest '    - surface: issues
      enabled: true
      mode: advisory')"
  [ -z "$output" ]
}

@test "gate_label survives an empty opt_out_label (the read-shift trap)" {
  # A 4th space-separated field on pm_mention_decision would silently shift an
  # empty opt_out_label's place onto the gate. Separate functions cannot.
  local m
  m="$(manifest '    - surface: mention
      enabled: true
      mode: write
      gate_label: qa-lead')"
  m="${m/  opt_out_label: qa-lead:hands-off/  opt_out_label: \"\"}"
  run pm_mention_gate_label "$m"
  [ "$output" = "qa-lead" ]
}

# --- stop markers (#1133) --------------------------------------------------
# A human hold (needs-human-review, dev-lead:needs-human, <id>:hands-off) must
# stop a MENTIONED persona the way it stops the event-driven surfaces. Each
# persona declares its brakes in personas/<id>/interaction.yml; the router reads
# them from there — no marker is ever a literal in the routing logic (AC #2).

# A minimal interaction contract shaped like personas/qa-lead/interaction.yml.
interaction() {
  local markers="${1:-  stop_markers:
    - qa-lead:hands-off
    - needs-human-review
    - dev-lead:needs-human}"
  cat <<YAML
schema_version: 1
role: qa-lead
kind: persona
interaction:
${markers}
YAML
}

@test "pm_interaction_url builds the raw contract path by convention" {
  run pm_interaction_url qa-lead
  [ "$output" = "https://raw.githubusercontent.com/combsmith/.github-private/main/personas/qa-lead/interaction.yml" ]
}

@test "pm_interaction_url honours PERSONA_REF for testing against a branch" {
  PERSONA_REF=some-branch run pm_interaction_url qa-lead
  [[ "$output" == */some-branch/personas/qa-lead/interaction.yml ]]
}

@test "pm_stop_markers reads every declared marker from the contract" {
  run pm_stop_markers "$(interaction)"
  [ "${lines[0]}" = "qa-lead:hands-off" ]
  [ "${lines[1]}" = "needs-human-review" ]
  [ "${lines[2]}" = "dev-lead:needs-human" ]
  [ "${#lines[@]}" -eq 3 ]
}

@test "pm_stop_markers is empty when the contract declares none" {
  run pm_stop_markers "$(interaction '  stop_markers: []')"
  [ -z "$output" ]
}

@test "pm_stop_markers is empty when stop_markers is absent entirely" {
  run pm_stop_markers "$(interaction '  budget: pr-automation-budget')"
  [ -z "$output" ]
}

@test "pm_stop_markers rejects a boolean stop_markers (false is not 'absent')" {
  # `false` must not be quietly rewritten into "no markers" by a `//` fallback —
  # a malformed contract fails closed so the router never routes onto a held item.
  run pm_stop_markers "$(interaction '  stop_markers: false')"
  [ "$status" -ne 0 ]
}

@test "pm_stop_markers rejects an object stop_markers" {
  run pm_stop_markers "$(interaction '  stop_markers:
    needs-human-review: true')"
  [ "$status" -ne 0 ]
}

@test "pm_stop_markers rejects an empty-string marker entry" {
  run pm_stop_markers "$(interaction '  stop_markers:
    - ""
    - needs-human-review')"
  [ "$status" -ne 0 ]
}

@test "pm_stop_markers rejects a non-string marker entry" {
  run pm_stop_markers "$(interaction '  stop_markers:
    - 42
    - needs-human-review')"
  [ "$status" -ne 0 ]
}

@test "pm_first_stop_marker fails closed on a boolean stop_markers (never 'no markers')" {
  # An item carrying a hold label must NOT be read as routable just because the
  # contract's stop_markers is a malformed `false`.
  run pm_first_stop_marker "$(interaction '  stop_markers: false')" <<<'needs-human-review'
  [ "$status" -eq 2 ]
}

@test "pm_first_stop_marker names the marker holding the item (present -> skip)" {
  # Item carries the escalation brake -> the router must skip and log the marker.
  run pm_first_stop_marker "$(interaction)" <<<'needs-human-review
some-other-label'
  [ "$output" = "needs-human-review" ]
}

@test "pm_first_stop_marker fires on dev-lead:needs-human (cross-persona hold)" {
  run pm_first_stop_marker "$(interaction)" <<<'dev-lead:needs-human'
  [ "$output" = "dev-lead:needs-human" ]
}

@test "pm_first_stop_marker honours the persona's own opt-out among its markers" {
  run pm_first_stop_marker "$(interaction)" <<<'qa-lead:hands-off'
  [ "$output" = "qa-lead:hands-off" ]
}

@test "pm_first_stop_marker returns the FIRST declared marker present, in order" {
  # Two markers present; the contract's declaration order decides which is logged.
  run pm_first_stop_marker "$(interaction)" <<<'dev-lead:needs-human
needs-human-review'
  [ "$output" = "needs-human-review" ]
}

@test "pm_first_stop_marker is empty when no marker is present (absent -> route)" {
  run pm_first_stop_marker "$(interaction)" <<<'enhancement
good-first-issue'
  [ -z "$output" ]
  [ "$status" -eq 0 ]
}

@test "pm_first_stop_marker is empty on an empty label set" {
  run pm_first_stop_marker "$(interaction)" <<<''
  [ -z "$output" ]
}

@test "pm_first_stop_marker matches a marker whole-line, never as a substring" {
  # 'needs-human-review' must not fire on a label that merely contains it.
  run pm_first_stop_marker "$(interaction)" <<<'needs-human-review-later'
  [ -z "$output" ]
}

@test "pm_first_stop_marker routes when the contract declares no markers" {
  run pm_first_stop_marker "$(interaction '  stop_markers: []')" <<<'needs-human-review'
  [ -z "$output" ]
}

@test "pm_first_stop_marker fails closed on an unparseable contract (never 'no markers')" {
  # A 200 with a corrupt body must not be read as "not held" — it must fail the
  # job, exactly as a 5xx does. pm_stop_markers exits non-zero on bad YAML and
  # that propagates rather than being swallowed into an empty marker set.
  run pm_first_stop_marker 'this: [is: not: yaml' <<<'needs-human-review'
  [ "$status" -eq 2 ]
}

# --- interaction fetch disposition (AC #3) ---------------------------------
# The fetch mirrors the manifest fetch EXACTLY: a 200 is the contract, a 404 is
# a real answer ("no contract — refuse this slug"), and anything else is a
# FAILURE to get an answer and must fail the job. Never read a fetch failure as
# "no stop markers" — that is fail-open in the direction that matters.

@test "pm_fetch_disposition treats 200 as the contract to read" {
  run pm_fetch_disposition 200
  [ "$output" = "read" ]
}

@test "pm_fetch_disposition treats 404 as absent (refuse this slug)" {
  run pm_fetch_disposition 404
  [ "$output" = "absent" ]
}

@test "pm_fetch_disposition fails closed on a 5xx" {
  run pm_fetch_disposition 500
  [ "$output" = "fail" ]
  run pm_fetch_disposition 503
  [ "$output" = "fail" ]
}

@test "pm_fetch_disposition fails closed on a curl transport error (000)" {
  run pm_fetch_disposition 000
  [ "$output" = "fail" ]
}

@test "pm_fetch_disposition fails closed on any other status" {
  run pm_fetch_disposition 403
  [ "$output" = "fail" ]
}

# --- pm_should_retry_status (bounded-retry decision) -----------------------
# Only a transient status is worth retrying; a definitive answer must not be.

@test "pm_should_retry_status retries a curl transport error (000)" {
  run pm_should_retry_status 000
  [ "$status" -eq 0 ]
}

@test "pm_should_retry_status retries a 5xx" {
  run pm_should_retry_status 500
  [ "$status" -eq 0 ]
  run pm_should_retry_status 503
  [ "$status" -eq 0 ]
}

@test "pm_should_retry_status does NOT retry a definitive 200 or 404" {
  run pm_should_retry_status 200
  [ "$status" -eq 1 ]
  run pm_should_retry_status 404
  [ "$status" -eq 1 ]
}

@test "pm_should_retry_status does NOT retry an other 4xx" {
  run pm_should_retry_status 403
  [ "$status" -eq 1 ]
}

# ===========================================================================
# The pull_request surface (#1165) — the router also serves PR events.
# ===========================================================================
# Which personas fire on pull_request is DERIVED from each manifest's declared
# surfaces (#756), and every brake the mention path binds — stop markers,
# opt-out, write-mode gate, trust floor, the bot/marker recursion guards — binds
# here too (AC #2/#4). These are pure-function tests so the new path is proven
# per branch, not by inspection.

PR_ON='    - surface: pull_request
      enabled: true
      mode: advisory'

# --- pm_surface_decision (derive-don't-enumerate) --------------------------
# Unlike pm_mention_decision, an EXPLICIT surface row is required: there is no
# default_mode fallback, so a persona fires on pull_request only when it declares
# that surface enabled.

@test "pm_surface_decision reads an explicit enabled pull_request surface" {
  run pm_surface_decision "$(manifest "$PR_ON")" pull_request
  [ "$status" -eq 0 ]
  [ "$output" = "true advisory qa-lead:hands-off" ]
}

@test "pm_surface_decision reports a persona that does NOT declare the surface as off (not dispatched)" {
  # The mention manifest declares no pull_request row — it must not fire on a PR.
  run pm_surface_decision "$(manifest "$MENTION_ON")" pull_request
  [ "$status" -eq 0 ]
  [ "$output" = "false off qa-lead:hands-off" ]
}

@test "pm_surface_decision does NOT fall back to default_mode for an unlisted surface" {
  # A persona whose default_mode is advisory but which lists only 'issues' must
  # still be OFF for pull_request — derive from declared surfaces, never enumerate.
  run pm_surface_decision "$(manifest '    - surface: issues
      enabled: true
      mode: advisory')" pull_request
  [ "$status" -eq 0 ]
  [ "${output% *}" = "false off" ]
}

@test "pm_surface_decision honours an explicitly disabled pull_request surface" {
  run pm_surface_decision "$(manifest '    - surface: pull_request
      enabled: false
      mode: advisory')" pull_request
  [ "$status" -eq 0 ]
  [ "$output" = "false advisory qa-lead:hands-off" ]
}

@test "pm_surface_decision surfaces a write-mode pull_request surface" {
  run pm_surface_decision "$(manifest '    - surface: pull_request
      enabled: true
      mode: write
      gate_label: qa-lead')" pull_request
  [ "$status" -eq 0 ]
  [ "$output" = "true write qa-lead:hands-off" ]
}

# --- pm_surface_trust_floor / pm_surface_gate_label ------------------------

@test "pm_surface_trust_floor defaults to the persona-wide floor for pull_request" {
  run pm_surface_trust_floor "$(manifest "$PR_ON")" pull_request
  [ "$status" -eq 0 ]
  [ "$output" = "OWNER MEMBER COLLABORATOR" ]
}

@test "pm_surface_trust_floor lets a pull_request surface tighten the persona-wide floor" {
  run pm_surface_trust_floor "$(manifest '    - surface: pull_request
      enabled: true
      mode: advisory
      trust_floor: [OWNER]')" pull_request
  [ "$status" -eq 0 ]
  [ "$output" = "OWNER" ]
}

@test "pm_surface_trust_floor cannot widen the persona-wide floor" {
  # The security property: a surface floor can only tighten, never loosen. The
  # persona-wide floor permits [OWNER, MEMBER, COLLABORATOR]; the surface floor
  # adds CONTRIBUTOR, which is NOT in the global floor and must be dropped by the
  # intersection. If a later change swapped intersect for surface-wins,
  # CONTRIBUTOR would get through and this test would fail.
  run pm_surface_trust_floor "$(manifest '    - surface: pull_request
      enabled: true
      mode: advisory
      trust_floor: [OWNER, CONTRIBUTOR]')" pull_request
  [ "$status" -eq 0 ]
  [ "$output" = "OWNER" ]
}

@test "pm_surface_gate_label returns the gate for a write-mode pull_request surface" {
  run pm_surface_gate_label "$(manifest '    - surface: pull_request
      enabled: true
      mode: write
      gate_label: qa-lead')" pull_request
  [ "$status" -eq 0 ]
  [ "$output" = "qa-lead" ]
}

@test "pm_surface_gate_label is empty for an advisory pull_request surface" {
  run pm_surface_gate_label "$(manifest "$PR_ON")" pull_request
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# --- pm_surface_declares_event (gate on declared events, not just enabled) --
# A pull_request surface fires only on the actions it declares in `events`. A row
# with no events list is undeclared for every action, so `synchronize` never
# fires against a persona that only lists opened/ready_for_review (maintainer
# review item 1).

PR_EVENTS='    - surface: pull_request
      enabled: true
      mode: advisory
      events: [opened, ready_for_review]'

@test "pm_surface_declares_event is true for a declared action (opened)" {
  run pm_surface_declares_event "$(manifest "$PR_EVENTS")" pull_request opened
  [ "$status" -eq 0 ]
}

@test "pm_surface_declares_event is true for a declared action (ready_for_review)" {
  run pm_surface_declares_event "$(manifest "$PR_EVENTS")" pull_request ready_for_review
  [ "$status" -eq 0 ]
}

@test "pm_surface_declares_event is false for an undeclared action (synchronize)" {
  run pm_surface_declares_event "$(manifest "$PR_EVENTS")" pull_request synchronize
  [ "$status" -ne 0 ]
}

@test "pm_surface_declares_event is false for a row that declares no events" {
  # PR_ON declares the surface enabled but lists no events — undeclared for every
  # action, so it does not fire even on opened.
  run pm_surface_declares_event "$(manifest "$PR_ON")" pull_request opened
  [ "$status" -ne 0 ]
}

# --- pm_persona_runtime_reusable (own-runtime personas are not router-served) --

@test "pm_persona_runtime_reusable prints the path for a dev-lead-shaped manifest" {
  m="$(manifest "$PR_ON")
runtime:
  reusable: .github/workflows/dev-lead-reusable.yml"
  run pm_persona_runtime_reusable "$m"
  [ "$status" -eq 0 ]
  [ "$output" = ".github/workflows/dev-lead-reusable.yml" ]
}

@test "pm_persona_runtime_reusable prints nothing for runtime.identity only" {
  m="$(manifest "$PR_ON")
runtime:
  identity: qa-lead"
  run pm_persona_runtime_reusable "$m"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "pm_persona_runtime_reusable prints nothing when there is no runtime block" {
  run pm_persona_runtime_reusable "$(manifest "$PR_ON")"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "pm_persona_runtime_reusable fails closed on an unparseable manifest" {
  run pm_persona_runtime_reusable "id: [unclosed"
  [ "$status" -ne 0 ]
}

# --- pm_pr_should_route (event pre-filter) ---------------------------------
# Same two recursion axes and trust floor as pm_should_route, but WITHOUT the
# @-mention requirement: a PR is derived, not addressed. A PR event must not
# become an ungated write surface, so the guards apply on this path too (AC #4).
#
# The workflow's pull_request pre-filter uses !startsWith(body, '<!-- persona:')
# for axis 2 (not substring contains). The tests below verify this prefix-matching
# semantics: a marker quoted mid-body does NOT block routing, but a marker at the
# start (or after leading blank lines, per pm_is_agent_authored_body) DOES block.

@test "pm_pr_should_route allows a trusted human's PR with no @-mention in the body" {
  run pm_pr_should_route don-petry don-petry OWNER "Ordinary PR description, no handles."
  [ "$status" -eq 0 ]
}

@test "pm_pr_should_route blocks a PR opened by an agent identity (axis 1a: author)" {
  run pm_pr_should_route donpetry-bot donpetry-bot OWNER "PR body"
  [ "$status" -eq 1 ]
}

@test "pm_pr_should_route blocks a bot push/reopen on a human-authored PR (axis 1b: actor)" {
  # PR author is a human, but the triggering actor is an agent identity — the
  # codeant/tier-3 recursion finding: an agent update must not re-arm the router.
  run pm_pr_should_route don-petry github-actions[bot] OWNER "PR body"
  [ "$status" -eq 1 ]
}

@test "pm_pr_should_route blocks a PR whose body carries the agent marker (axis 2)" {
  run pm_pr_should_route don-petry don-petry OWNER '<!-- persona:qa-lead --> automated PR'
  [ "$status" -eq 1 ]
}

@test "pm_pr_should_route allows a trusted human's PR that QUOTES the marker on a later line (#1286)" {
  run pm_pr_should_route don-petry don-petry OWNER $'## Summary\n\nThe `<!-- persona:solution-architect -->` marker is unchanged.'
  [ "$status" -eq 0 ]
}

@test "pm_pr_should_route blocks a PR whose body leads with the marker after blank lines (axis 2)" {
  run pm_pr_should_route don-petry don-petry OWNER $'\n\n<!-- persona:qa-lead -->\nautomated PR'
  [ "$status" -eq 1 ]
}

@test "pm_pr_should_route blocks a PR from an author below the default floor" {
  run pm_pr_should_route drive-by drive-by CONTRIBUTOR "PR body"
  [ "$status" -eq 1 ]
}

# The workflow's route-pull-request job uses a cheap if: condition that must match
# the authoritative pm_pr_should_route function. The condition uses startsWith for
# the marker axis (not contains), matching pm_is_agent_authored_body's semantics:
# a marker quoted mid-body is not considered agent-authored. These verifications
# ensure a regression from startsWith back to contains would be caught by CI.
@test "pull_request workflow pre-filter uses prefix matching (startsWith, not contains)" {
  local workflow="$SCRIPT_DIR/.github/workflows/persona-mention-reusable.yml"
  # Inspect each job's own `if:` so a match elsewhere in the file cannot mask a
  # lost guard.
  local pr_if comment_if
  pr_if="$(yq '.jobs.route-pull-request.if' "$workflow")"
  comment_if="$(yq '.jobs.route.if' "$workflow")"
  [[ "$pr_if" == *"!startsWith(github.event.pull_request.body, '<!-- persona:')"* ]]
  [[ "$pr_if" != *"contains(github.event.pull_request.body, '<!-- persona:')"* ]]
  # The comment path keeps substring matching: any persona marker in a comment
  # means the comment is agent-authored.
  [[ "$comment_if" == *"!contains(github.event.comment.body, '<!-- persona:')"* ]]
}

# --- pm_pr_route_verdict (the composed PR gauntlet — AC #2/#4 proof) --------
# Given a manifest that DECLARES the pull_request surface enabled and its
# interaction contract, decide the verdict for one PR: stop-marker → write-gate
# → trust-floor → dispatch. Stop markers bind here exactly as on the mention
# path, and an unreadable contract fails CLOSED — proven per branch below.

@test "pm_pr_route_verdict dispatches when no stop marker holds the PR" {
  run pm_pr_route_verdict "$(manifest "$PR_ON")" "$(interaction)" OWNER <<<'enhancement'
  [ "$status" -eq 0 ]
  [ "$output" = "dispatch advisory" ]
}

@test "pm_pr_route_verdict skips and NAMES the marker when the PR is held" {
  run pm_pr_route_verdict "$(manifest "$PR_ON")" "$(interaction)" OWNER <<<'needs-human-review'
  [ "$status" -eq 0 ]
  [ "$output" = "skip stop-marker needs-human-review" ]
}

@test "pm_pr_route_verdict honours a cross-persona hold on the PR path" {
  run pm_pr_route_verdict "$(manifest "$PR_ON")" "$(interaction)" OWNER <<<'dev-lead:needs-human'
  [ "$status" -eq 0 ]
  [ "$output" = "skip stop-marker dev-lead:needs-human" ]
}

@test "pm_pr_route_verdict fails CLOSED on an unparseable contract (never dispatches a held PR)" {
  run pm_pr_route_verdict "$(manifest "$PR_ON")" 'this: [is: not: yaml' OWNER <<<'enhancement'
  [ "$status" -eq 2 ]
}

@test "pm_pr_route_verdict fails CLOSED on a malformed boolean stop_markers" {
  run pm_pr_route_verdict "$(manifest "$PR_ON")" "$(interaction '  stop_markers: false')" OWNER <<<'enhancement'
  [ "$status" -eq 2 ]
}

@test "pm_pr_route_verdict dispatches when the contract declares no markers" {
  run pm_pr_route_verdict "$(manifest "$PR_ON")" "$(interaction '  stop_markers: []')" OWNER <<<'needs-human-review'
  [ "$status" -eq 0 ]
  [ "$output" = "dispatch advisory" ]
}

@test "pm_pr_route_verdict skips an unarmed write-mode PR (no gate label present)" {
  run pm_pr_route_verdict "$(manifest '    - surface: pull_request
      enabled: true
      mode: write
      gate_label: qa-lead')" "$(interaction)" OWNER <<<'enhancement'
  [ "$status" -eq 0 ]
  [ "$output" = "skip not-armed qa-lead" ]
}

@test "pm_pr_route_verdict dispatches an armed write-mode PR" {
  run pm_pr_route_verdict "$(manifest '    - surface: pull_request
      enabled: true
      mode: write
      gate_label: qa-lead')" "$(interaction)" OWNER <<<'qa-lead'
  [ "$status" -eq 0 ]
  [ "$output" = "dispatch write" ]
}

@test "pm_pr_route_verdict fails CLOSED on a write surface with no gate_label (never an ungated write)" {
  run pm_pr_route_verdict "$(manifest '    - surface: pull_request
      enabled: true
      mode: write')" "$(interaction)" OWNER <<<'enhancement'
  [ "$status" -eq 3 ]
}

@test "pm_pr_route_verdict skips a PR author below the persona floor" {
  run pm_pr_route_verdict "$(manifest '    - surface: pull_request
      enabled: true
      mode: advisory
      trust_floor: [OWNER]')" "$(interaction)" MEMBER <<<'enhancement'
  [ "$status" -eq 0 ]
  [ "$output" = "skip below-floor" ]
}

# --- workflow job-level if: pre-filters (#1288) ----------------------------
# jobs.route.if and jobs.route-pull-request.if decide whether a run ever reaches
# a step holding the org token. Each restates, in expression syntax, a shell
# pre-filter tested above (pm_should_route / pm_pr_should_route), so the two
# copies can drift. These tests parse the workflow (python3 + PyYAML, already
# required by pm_manifest_query) and pin the expressions clause by clause — not
# the file's text, so a matching string in a YAML comment cannot satisfy them.

WORKFLOW="$SCRIPT_DIR/.github/workflows/persona-mention-reusable.yml"

# job_if <job> — the job's raw if: expression, as parsed from the workflow.
job_if() {
  python3 - "$WORKFLOW" "$1" <<'PY'
import sys, yaml
with open(sys.argv[1]) as f:
    print(yaml.safe_load(f)["jobs"][sys.argv[2]]["if"])
PY
}

# job_if_clauses <job> — the if: split on '&&', one whitespace-normalised clause
# per line. Asserting on whole clauses means a negated or wrapped copy of an
# expected clause (e.g. '!contains(...)' for 'contains(...)') does not match.
job_if_clauses() {
  python3 - "$WORKFLOW" "$1" <<'PY'
import sys, yaml
with open(sys.argv[1]) as f:
    expr = yaml.safe_load(f)["jobs"][sys.argv[2]]["if"]
for clause in expr.split("&&"):
    print(" ".join(clause.split()))
PY
}

# has_clause <clauses> <clause> — 0 if <clause> is one of <clauses> exactly.
has_clause() {
  grep -Fxq -- "$2" <<<"$1"
}

# bot_logins_compared <clauses> <lhs> — the sorted logins excluded by
# "<lhs> != '<login>'" clauses.
bot_logins_compared() {
  local clause lhs="$2" pattern="^([^[:space:]]+) != '([^']+)'$"
  while IFS= read -r clause; do
    if [[ "$clause" =~ $pattern ]] && [ "${BASH_REMATCH[1]}" = "$lhs" ]; then
      printf '%s\n' "${BASH_REMATCH[2]}"
    fi
  done <<<"$1" | sort -u
}

TRUST_FLOOR_CLAUSE_COMMENT="contains(fromJSON('[\"OWNER\",\"MEMBER\",\"COLLABORATOR\"]'), github.event.comment.author_association)"
TRUST_FLOOR_CLAUSE_PR="contains(fromJSON('[\"OWNER\",\"MEMBER\",\"COLLABORATOR\"]'), github.event.pull_request.author_association)"

@test "route.if is a pure && conjunction (no || can bypass a guard)" {
  run job_if route
  [ "$status" -eq 0 ]
  [[ "$output" != *"||"* ]]
}

@test "route.if keeps the comment recursion guard: marker matched ANYWHERE (!contains, #860)" {
  local clauses
  clauses="$(job_if_clauses route)"
  has_clause "$clauses" "!contains(github.event.comment.body, '<!-- persona:')"
  # No narrower variant may sit alongside or replace it.
  [[ "$clauses" != *"startsWith(github.event.comment.body"* ]]
  [[ "$clauses" != *"endsWith(github.event.comment.body"* ]]
}

@test "route.if has exactly the 5 expected clauses (no extra restrictive clause)" {
  [ "$(job_if_clauses route | wc -l)" -eq 5 ]
}

@test "route.if requires an @combsmith/ handle in the comment" {
  has_clause "$(job_if_clauses route)" "contains(github.event.comment.body, '@combsmith/')"
}

@test "route.if excludes both bot logins as the comment author" {
  local clauses
  clauses="$(job_if_clauses route)"
  has_clause "$clauses" "github.event.comment.user.login != 'donpetry-bot'"
  has_clause "$clauses" "github.event.comment.user.login != 'github-actions[bot]'"
}

@test "route.if enforces the OWNER/MEMBER/COLLABORATOR trust floor" {
  has_clause "$(job_if_clauses route)" "$TRUST_FLOOR_CLAUSE_COMMENT"
}

@test "route-pull-request.if is a pure && conjunction (no || can bypass a guard)" {
  run job_if route-pull-request
  [ "$status" -eq 0 ]
  [[ "$output" != *"||"* ]]
}

@test "route-pull-request.if has exactly the 8 expected clauses (no extra restrictive clause)" {
  # A pure conjunction can also be broken by ADDING a clause (e.g. a draft
  # filter) that stops valid PRs from routing; pin the clause count.
  [ "$(job_if_clauses route-pull-request | wc -l)" -eq 8 ]
}

@test "route-pull-request.if marker axis is prefix (startsWith), matching pm_pr_should_route (#1286)" {
  # Policy is pinned explicitly (not derived from the helper): only a body that
  # LEADS with the marker is agent-authored; a trusted human's body that merely
  # QUOTES the marker mid-text must still route.
  local clauses quoted
  clauses="$(job_if_clauses route-pull-request)"
  quoted=$'## Summary\n\nThe `<!-- persona:qa-lead -->` marker is unchanged.'
  run pm_pr_should_route don-petry don-petry OWNER "$quoted"
  [ "$status" -eq 0 ]
  has_clause "$clauses" "!startsWith(github.event.pull_request.body, '<!-- persona:')"
  [[ "$clauses" != *"!contains(github.event.pull_request.body"* ]]
}

@test "route-pull-request.if only runs for same-repo pull_request events" {
  local clauses
  clauses="$(job_if_clauses route-pull-request)"
  has_clause "$clauses" "github.event_name == 'pull_request'"
  has_clause "$clauses" "github.event.pull_request.head.repo.full_name == github.repository"
}

@test "route-pull-request.if excludes both bot logins as PR author AND as github.actor" {
  local clauses
  clauses="$(job_if_clauses route-pull-request)"
  has_clause "$clauses" "github.event.pull_request.user.login != 'donpetry-bot'"
  has_clause "$clauses" "github.event.pull_request.user.login != 'github-actions[bot]'"
  has_clause "$clauses" "github.actor != 'donpetry-bot'"
  has_clause "$clauses" "github.actor != 'github-actions[bot]'"
}

@test "route-pull-request.if enforces the OWNER/MEMBER/COLLABORATOR trust floor" {
  has_clause "$(job_if_clauses route-pull-request)" "$TRUST_FLOOR_CLAUSE_PR"
}

@test "bot logins hardcoded in both if: expressions equal the set pm_is_bot_actor rejects" {
  local expected route_clauses pr_clauses login lhs
  unset PERSONA_BOT_LOGINS
  expected="$(pm_bot_logins | sort -u)"
  [ -n "$expected" ]
  # Every expected login really is rejected by pm_is_bot_actor.
  while IFS= read -r login; do
    pm_is_bot_actor "$login"
  done <<<"$expected"

  route_clauses="$(job_if_clauses route)"
  pr_clauses="$(job_if_clauses route-pull-request)"
  [ "$(bot_logins_compared "$route_clauses" github.event.comment.user.login)" = "$expected" ]
  [ "$(bot_logins_compared "$pr_clauses" github.event.pull_request.user.login)" = "$expected" ]
  [ "$(bot_logins_compared "$pr_clauses" github.actor)" = "$expected" ]

  # No login exclusion on any other identity slipped in unpaired.
  for lhs in $( { printf '%s\n' "$route_clauses" "$pr_clauses"; } \
      | sed -nE "s/^([^[:space:]]+) != '[^']+'\$/\\1/p" | sort -u); do
    case "$lhs" in
      github.event.comment.user.login|github.event.pull_request.user.login|github.actor) ;;
      *) echo "unexpected login exclusion on $lhs"; return 1 ;;
    esac
  done
}

# ===========================================================================
# Comment-path gating regressions (#1398, #1407)
# ===========================================================================

# --- #1407: the mention surface floor only TIGHTENS the persona-wide floor --

@test "pm_mention_trust_floor cannot widen the persona-wide floor (#1407)" {
  # persona-standards.md: a per-surface trust_floor "may tighten it but never
  # loosen below it". The persona-wide floor is [OWNER, MEMBER, COLLABORATOR];
  # the mention surface adds CONTRIBUTOR, which must be dropped. Surface-wins
  # would emit "OWNER CONTRIBUTOR" and admit a CONTRIBUTOR.
  run pm_mention_trust_floor "$(manifest '    - surface: mention
      enabled: true
      mode: advisory
      trust_floor: [OWNER, CONTRIBUTOR]')"
  [ "$status" -eq 0 ]
  [ "$output" = "OWNER" ]
}

@test "pm_mention_trust_floor + pm_trust_ok deny an association only the surface lists (#1407)" {
  local floor
  floor="$(pm_mention_trust_floor "$(manifest '    - surface: mention
      enabled: true
      mode: advisory
      trust_floor: [OWNER, MEMBER, COLLABORATOR, CONTRIBUTOR]')")"
  # shellcheck disable=SC2086  # floor is a set
  run pm_trust_ok CONTRIBUTOR $floor
  [ "$status" -eq 1 ]
  # shellcheck disable=SC2086
  run pm_trust_ok MEMBER $floor
  [ "$status" -eq 0 ]
}

# --- #1398: the comment path reads EVERY page of labels, failing closed -----
#
# `gh` is stubbed on PATH. The stub serves 30 filler labels on page 1 and the
# hold/opt-out labels on page 2, and only returns page 2 when called with
# --paginate (as the real gh api does). GH_STUB_FAIL=all fails outright;
# GH_STUB_FAIL=page2 prints page 1 then fails, like a mid-pagination error.

make_gh_stub() {
  GH_STUB_DIR="$BATS_TEST_TMPDIR/ghstub"
  mkdir -p "$GH_STUB_DIR"
  export GH_STUB_LOG="$GH_STUB_DIR/args.log"
  : >"$GH_STUB_LOG"
  cat >"$GH_STUB_DIR/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$GH_STUB_LOG"
[ "${GH_STUB_FAIL:-}" = "all" ] && { echo "HTTP 502" >&2; exit 1; }
for i in $(seq 1 30); do printf 'filler-%s\n' "$i"; done
case " $* " in
  *" --paginate "*)
    [ "${GH_STUB_FAIL:-}" = "page2" ] && { echo "HTTP 502" >&2; exit 1; }
    printf '%s\n' 'qa-lead:hands-off' 'needs-human-review' ;;
esac
exit 0
STUB
  chmod +x "$GH_STUB_DIR/gh"
  PATH="$GH_STUB_DIR:$PATH"
}

@test "pm_item_labels returns labels beyond the first page (#1398)" {
  make_gh_stub
  run pm_item_labels combsmith/example 7
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 32 ]
  printf '%s\n' "$output" | grep -qxF 'qa-lead:hands-off'
  printf '%s\n' "$output" | grep -qxF 'needs-human-review'
}

@test "pm_item_labels requests the item's labels paginated at per_page=100 (#1398)" {
  make_gh_stub
  run pm_item_labels combsmith/example 7
  [ "$status" -eq 0 ]
  grep -q -- '--paginate' "$GH_STUB_LOG"
  grep -qF -- '/repos/combsmith/example/issues/7/labels?per_page=100' "$GH_STUB_LOG"
}

@test "a page-2 opt-out and stop marker are both seen by the decision helpers (#1398)" {
  make_gh_stub
  local labels
  labels="$(pm_item_labels combsmith/example 7)"
  printf '%s\n' "$labels" | grep -qxF -- 'qa-lead:hands-off'
  run pm_first_stop_marker 'interaction:
  stop_markers: [needs-human-review]' <<<"$labels"
  [ "$status" -eq 0 ]
  [ "$output" = "needs-human-review" ]
}

@test "pm_item_labels fails closed when the label fetch fails (#1398)" {
  make_gh_stub
  GH_STUB_FAIL=all run pm_item_labels combsmith/example 7
  [ "$status" -ne 0 ]
}

@test "pm_item_labels fails closed when a later page fails (never a partial set) (#1398)" {
  make_gh_stub
  GH_STUB_FAIL=page2 run pm_item_labels combsmith/example 7
  [ "$status" -ne 0 ]
}

@test "pm_item_labels refuses a missing repo or item number (#1398)" {
  make_gh_stub
  run pm_item_labels "" 7
  [ "$status" -ne 0 ]
  run pm_item_labels combsmith/example ""
  [ "$status" -ne 0 ]
  [ ! -s "$GH_STUB_LOG" ]
}

@test "every labels read in the router is paginated (#1398)" {
  # Parse each job's run: scripts (not the raw file, so a YAML comment cannot
  # satisfy or trip it). Any gh call against an issue's /labels must paginate,
  # and the comment path must read labels through pm_item_labels.
  run python3 - "$WORKFLOW" <<'PY'
import re, sys, yaml
with open(sys.argv[1]) as f:
    wf = yaml.safe_load(f)
bad, route_uses_helper = [], False
for job_name, job in wf["jobs"].items():
    for step in job.get("steps", []):
        for line in (step.get("run") or "").splitlines():
            if line.lstrip().startswith("#"):
                continue
            if re.search(r"\bgh(_retry)?\s+api\b", line) and "/labels" in line \
                    and "--paginate" not in line:
                bad.append(f"{job_name}: {line.strip()}")
            if job_name == "route" and re.search(r"\bpm_item_labels\b", line):
                route_uses_helper = True
for b in bad:
    print("unpaginated labels read:", b)
if not route_uses_helper:
    print("route job does not read labels via pm_item_labels")
sys.exit(1 if bad or not route_uses_helper else 0)
PY
  [ "$status" -eq 0 ]
}

# --- #1657: item_kind and the reply-to node id in the dispatch payload -------
#
# A persona summoned from a Discussion replies ON that Discussion, threaded under
# the summoning comment. The runtime needs WHAT the number names (item_kind) and
# WHICH comment to reply under (reply_to_node_id). addDiscussionComment.replyToId
# accepts only a TOP-LEVEL comment, so a nested summoning comment threads under
# its parent.

@test "pm_item_kind: issue_comment on an issue is 'issue' (#1657)" {
  run pm_item_kind issue_comment ""
  [ "$status" -eq 0 ]
  [ "$output" = "issue" ]
}

@test "pm_item_kind: issue_comment on a PR is 'pull_request' (#1657)" {
  run pm_item_kind issue_comment "https://api.github.com/repos/combsmith/example/pulls/7"
  [ "$status" -eq 0 ]
  [ "$output" = "pull_request" ]
}

@test "pm_item_kind: pull_request_review_comment is 'pull_request' (#1657)" {
  run pm_item_kind pull_request_review_comment ""
  [ "$status" -eq 0 ]
  [ "$output" = "pull_request" ]
}

@test "pm_item_kind: pull_request is 'pull_request' (#1657)" {
  run pm_item_kind pull_request ""
  [ "$status" -eq 0 ]
  [ "$output" = "pull_request" ]
}

@test "pm_item_kind: discussion_comment is 'discussion' (#1657)" {
  run pm_item_kind discussion_comment ""
  [ "$status" -eq 0 ]
  [ "$output" = "discussion" ]
}

@test "pm_item_kind: an unknown event yields an empty kind, never a guess (#1657)" {
  run pm_item_kind workflow_dispatch ""
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# `gh` stub for the parent lookup. GH_STUB_REPLY_TO is the parent node id the
# GraphQL query answers with ("null" for a JSON null); GH_STUB_FAIL=all fails.
make_gh_graphql_stub() {
  GH_STUB_DIR="$BATS_TEST_TMPDIR/ghgqlstub"
  mkdir -p "$GH_STUB_DIR"
  export GH_STUB_LOG="$GH_STUB_DIR/args.log"
  : >"$GH_STUB_LOG"
  cat >"$GH_STUB_DIR/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$GH_STUB_LOG"
[ "${GH_STUB_FAIL:-}" = "all" ] && { echo "HTTP 502" >&2; exit 1; }
if [ "${GH_STUB_REPLY_TO:-null}" = "null" ]; then echo ""; else printf '%s\n' "$GH_STUB_REPLY_TO"; fi
exit 0
STUB
  chmod +x "$GH_STUB_DIR/gh"
  PATH="$GH_STUB_DIR:$PATH"
}

@test "pm_reply_to_node_id: a top-level discussion comment replies under itself, no API call (#1657)" {
  make_gh_graphql_stub
  run pm_reply_to_node_id DC_kwSELF ""
  [ "$status" -eq 0 ]
  [ "$output" = "DC_kwSELF" ]
  [ ! -s "$GH_STUB_LOG" ]
}

@test "pm_reply_to_node_id: a nested discussion comment replies under its PARENT (#1657)" {
  make_gh_graphql_stub
  GH_STUB_REPLY_TO=DC_kwPARENT run pm_reply_to_node_id DC_kwCHILD 12345
  [ "$status" -eq 0 ]
  [ "$output" = "DC_kwPARENT" ]
  grep -q -- 'graphql' "$GH_STUB_LOG"
  grep -qF -- 'id=DC_kwCHILD' "$GH_STUB_LOG"
}

@test "pm_reply_to_node_id: a failed parent lookup yields empty, not an error (#1657)" {
  make_gh_graphql_stub
  GH_STUB_FAIL=all run pm_reply_to_node_id DC_kwCHILD 12345
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "pm_reply_to_node_id: a null parent from the lookup yields empty, never the child (#1657)" {
  make_gh_graphql_stub
  GH_STUB_REPLY_TO=null run pm_reply_to_node_id DC_kwCHILD 12345
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "pm_reply_to_node_id: no summoning node id yields empty (#1657)" {
  make_gh_graphql_stub
  run pm_reply_to_node_id "" ""
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -s "$GH_STUB_LOG" ]
}

# dispatch_payload_keys <job> — the client_payload[...] keys the job's dispatch
# sends, parsed from its run: script (comment lines skipped), one per line.
dispatch_payload_keys() {
  python3 - "$WORKFLOW" "$1" <<'PY'
import re, sys, yaml
with open(sys.argv[1]) as f:
    wf = yaml.safe_load(f)
for step in wf["jobs"][sys.argv[2]].get("steps", []):
    for line in (step.get("run") or "").splitlines():
        if line.lstrip().startswith("#"):
            continue
        for k in re.findall(r"client_payload\[([a-z_]+)\]", line):
            print(k)
PY
}

@test "route dispatch adds item_kind, comment_node_id and reply_to_node_id, keeping every existing field (#1657)" {
  run dispatch_payload_keys route
  [ "$status" -eq 0 ]
  for k in persona mode source_repo item_number comment_url requested_by \
           item_kind comment_node_id reply_to_node_id; do
    printf '%s\n' "$output" | grep -qxF -- "$k" || { echo "missing client_payload[$k]"; return 1; }
  done
}

@test "route-pull-request dispatch adds item_kind, keeping every existing field (#1657)" {
  run dispatch_payload_keys route-pull-request
  [ "$status" -eq 0 ]
  for k in persona mode surface event_action source_repo item_number requested_by item_kind; do
    printf '%s\n' "$output" | grep -qxF -- "$k" || { echo "missing client_payload[$k]"; return 1; }
  done
}

@test "route step receives the comment node id, parent id and issue PR marker via env (#1657)" {
  run python3 - "$WORKFLOW" <<'PY'
import sys, yaml
with open(sys.argv[1]) as f:
    wf = yaml.safe_load(f)
env = {}
for step in wf["jobs"]["route"]["steps"]:
    env.update(step.get("env") or {})
want = {
    "COMMENT_NODE_ID": "${{ github.event.comment.node_id }}",
    "COMMENT_PARENT_ID": "${{ github.event.comment.parent_id }}",
    "ISSUE_PR_URL": "${{ github.event.issue.pull_request.url }}",
}
bad = [k for k, v in want.items() if env.get(k) != v]
print("bad env:", bad)
sys.exit(1 if bad else 0)
PY
  [ "$status" -eq 0 ]
}
