# CI/CD Standards

Standard CI/CD configurations for all repositories in the **combsmith** organization.
This document defines the required workflows, quality gates, and patterns that every
repository must implement.

---

## Using Templates from `standards/workflows/`

> **Rule:** When fixing a compliance finding by adding a workflow file, **copy
> the template from [`standards/workflows/`](workflows/) verbatim.** Do not
> generate the file from scratch, even if the change seems trivial. The
> templates are the source of truth — anything generated from scratch is, by
> definition, drift.

### Centralization tiers

Every standard workflow falls into one of three tiers. Knowing the tier tells
you how much of the file you may edit when adopting it in a new repo, and
where to send a fix when behavior needs to change.

| Tier | Examples | What lives in `standards/workflows/` | Where logic lives | Edits allowed in adopting repo |
|---|---|---|---|---|
| **1. Stub** | `dev-lead.yml`, `dependency-audit.yml`, `nosonar-marker-gate.yml`, `codeql.yml`, `dependabot-automerge.yml`, `dependabot-rebase.yml`, `agent-shield.yml`, `feature-ideation.yml`, `pr-review-mention.yml` | A thin caller stub that delegates via `uses: …/<name>-reusable.yml@<name>/stable` — the reusable's moving `stable` channel tag ([Reusable workflow versioning](#reusable-workflow-versioning--the-stable-channel)). Reusables not yet migrated to a channel keep their current canonical pin in the interim; `check_centralized_workflow_stubs` in `scripts/compliance-audit.sh` enforces the expected pin per reusable. | The matching `*-reusable.yml` (single source of truth) | **None** in normal use. May tune `with:` inputs where the reusable exposes them (e.g. `agent-shield` accepts `min-severity`, `required-files`; `feature-ideation` requires `project_context`). To change behavior, open a PR against the reusable; a release is cut and promoted by moving the channel tag, never by editing callers. |
| **2. Per-repo template** | `ci.yml`, `sonarcloud.yml` | _(no template — see the patterns documented below)_ | In each repo, because the workflow is tech-stack-specific (language matrix, build tool, test framework) | **Limited.** Each adopting repo carries its own copy. Stay within the patterns in this document; do not change action SHAs, permission scopes, trigger events, or job names without raising a standards PR first. |
| **GitHub-managed** | CodeQL default setup | _(no workflow file — managed via repo Settings → Code security)_ | GitHub | **Not a supported CodeQL path** (#1795): default setup does not satisfy the required `CodeQL` check, which is bound to GitHub Actions (#1793), so it must be `not-configured`. Every repo runs the Tier 1 `codeql.yml` stub (or, on the merge-queue meta-repos, an inline `codeql.yml`); see `scripts/lib/codeql-advanced.sh` and [§2 CodeQL Analysis](#2-codeql-analysis-org-reusable-workflow). |
| **3. Free per-repo** | `release.yml`, project-specific automation | _(out of scope for this standard)_ | Per-repo | Free, but must still comply with the [Action Pinning Policy](#action-pinning-policy) and the [Required Workflows](#required-workflows) constraints. |

Tier 1 stubs all carry an identical `SOURCE OF TRUTH` header block telling
agents what they may and may not edit. If you're considering modifying a
file with that header, **stop and read the header first** — if the change
isn't allowed by the contract, the right move is a PR against the central
reusable, not a local edit.

**Full-file identity (Tier 1).** A Tier-1 stub is **full-file identical across
every adopting repo, modulo the tier channel pin** — the `uses:` ref and its
matching `agent_ref`, pinned to the reusable's moving `stable` channel tag
(`@<name>/stable`, or a canary-ring tag under the
[stable channel](#reusable-workflow-versioning--the-stable-channel)).
**Everything else is fixed: `on:`, `permissions:`, and `concurrency:` are
_not_ repo-adjustable.** Trimming a trigger, narrowing a permission, or adding a
`concurrency:` block when adopting the stub is drift, not a repo-specific
liberty — the behavior lives in the reusable. To change any of it, open a PR
against the reusable (or a standards PR that updates the template here) and let
the channel tag promote the change centrally; never edit a caller to adjust its
trigger, permission, or concurrency surface.

**Required-check stubs must support `merge_group`.** Any org-standard stub that
provides a **required status check** (e.g. `agent-shield.yml` →
`agent-shield / AgentShield`, `dependency-audit.yml` →
`dependency-audit / Audit gate`, `nosonar-marker-gate.yml` →
`nosonar-marker-gate / nosonar-marker-gate`) MUST include the **`merge_group`** event
in its `on:` trigger set, alongside `push`/`pull_request`:

```yaml
on:
  push:
    branches: [main]
  pull_request:
    branches: [main]
  merge_group:
```

This is a property of the standard, not a per-repo patch. A GitHub **merge
queue** only merges a PR once its required checks report on the queue's temporary
`gh-readonly-queue/*` ref, and a workflow reports there only if it triggers on
`merge_group`. Because these stubs forbid consumers from editing trigger events
(the job name is a required-check context that must stay verbatim), a consumer
cannot add `merge_group` itself — so it lives in the template here and every
adopter inherits it verbatim. Any repo adopting a merge queue then needs **no
cross-repo change**. The reusables themselves are `workflow_call` and are
indifferent to the outer event, so they need no change. Do not strip
`merge_group` on a stub sync and do not flag it as trigger drift — the `on:`
surface-drift checks compare against this template, so the merge-queue trigger set
is the compliant baseline.

The same rule holds for the required checks that are **not** stubs. A repo that
turns on a merge queue must make every required context report on `merge_group`:
its own `sonarcloud.yml` (`SonarCloud`) needs the trigger, and `CodeQL` needs the
advanced-setup exception in [§2](#2-codeql-analysis-github-managed-default-setup),
because default setup cannot be given one. In this repo
`test/workflows/required-checks/merge-group.bats` fails if any context in
`standards/rulesets/code-quality.json` has no providing workflow that triggers on
`merge_group`.

**Fleet merge queue (target state, [merge-queue ADR](../docs/initiatives/merge-queue-adr.md)
§3.3, 2026-12-27).** Once the repo-level `merge-queue` ruleset covers the fleet, this rule
covers two more providers. Until each is fixed, that repo cannot join the queue:

- **The fleet `sonarcloud.yml` template** ([`standards/workflows/sonarcloud.yml`](workflows/sonarcloud.yml))
  provides the required `SonarCloud` context. On `main` it has no `merge_group` trigger;
  #1837 adds the trigger, `sonar.branch.name` from `merge_group.base_ref`, and no
  quality-gate wait on `merge_group`, as this repo's own `.github/workflows/sonarcloud.yml`
  does ([§3](#3-sonarcloud-analysis-sonarcloudyml)), and brings the template under
  `test/scripts/standards-templates/merge-group-required-checks.bats`.
- **Repo-declared checks** (`.github/required-checks.json`, e.g. `mutation (all)` in
  `empower-personal-dashboard`) must each report on `merge_group` before the repo
  joins the queue. A declared check without the trigger stalls the queue for the full
  `check_response_timeout_minutes` and ejects the entry.

In both cases `merge_group` is added alongside `pull_request`, never in its place: a
PR enters the queue only once its required checks have passed on the PR itself.

A caller stub template gets a top-level `merge_group:` with no keys; reusables need
nothing. No required workflow may cancel a merge-group run through a shared
concurrency group, because a cancelled run ejects its entries.

### Reusable workflow versioning — the `stable` channel

**Standard.** Every reusable workflow is versioned by a **moving `stable`
channel tag**, and every caller pins to it **once** —
`uses: …/<name>-reusable.yml@<name>/stable`. A caller must **never** pin a
reusable to `@main` (a branch) and **never** to a frozen `@vX.Y.Z` (a version).
This applies to **every** reusable workflow regardless of which repo hosts it
(public or private) or which repo calls it (a downstream consumer or the
reusable's own self-host duty).

**Why not `@main` (a branch).** `@main` has no version boundary: the instant a
commit lands on the reusable's default branch it is live for every caller at
once — no canary, no health gate, no rollback. For a *self-hosting* reusable
(one that gates changes to itself — e.g. an agent that reviews or merges its own
PRs) it is worse: a broken change becomes the very version that must approve its
own fix, so the fix is gated by the breakage — a circular dependency that fails
closed.

**Why not a frozen `@vX.Y.Z` (a version).** A bare version pin is immutable, so
rolling out a change means **editing every caller** to the new tag: a fan-out PR
per release, a partially-migrated fleet in between, and security fixes that wait
behind that churn.

**The `stable` channel gets both right.** It is a *moving* tag that always
points at the current known-good release. Callers pin it once and are never
edited again; a release is rolled out by **moving the tag centrally** and rolled
back by moving it back.

**Benefits.**

- **Version boundary** — `main` can move freely; callers only ever see what `stable` points at.
- **No caller churn** — pin once; promotion and rollback never touch caller repos.
- **Instant, uniform rollback** — one tag move restores the last good release fleet-wide; no caller edits, no file surgery.
- **Health-gated promotion** — a candidate is validated before `stable` advances, so callers never run an unvalidated version.
- **Breaks self-host circular dependencies** — production runs the pinned channel, so an in-development version can no longer gate its own fix.
- **Single source of version truth** — the `stable` tag is the one place that defines "what is in production"; immutable `vX.Y.Z` tags are the audit trail and rollback targets.
- **Bounded supply-chain risk** — channel tags are first-party refs the org owns; a tag-protection ruleset restricts who may move them (see [Action Pinning Policy](#action-pinning-policy)).

**Expected release process.**

1. **Develop & merge** the change to the reusable's `main` as normal (reviewed, CI-green).
2. **Cut** an immutable release tag `<name>/vX.Y.Z` at the merged commit — the audit trail and rollback target; never moved or deleted.
3. **Promote through concentric rings** — advance each ring's channel to the new
   `vX.Y.Z` from the innermost ring outward, moving to the next ring only after
   the inner one has run it healthy for a soak window (see
   [Staged promotion through concentric rings](#staged-promotion-through-concentric-rings)
   below). Each promotion is a single central tag move, gated to an authorized identity.
4. **`<name>/stable`** is the outermost ring and advances last — that is full-production rollout.
5. **Roll back** (if a regression surfaces in any ring) by moving that ring's
   channel back to the prior `vX.Y.Z` — the same move in reverse; callers recover
   on their next run with no change on their side.

Where a reusable also checks out its own scripts or prompts, thread an
`agent_ref`-style input pinned to the same channel, so logic **and** code run at
the one validated version.

**A superseded channel major is drift.** Ring channels are major-scoped
(`<name>/v<M>-<tier>`), and a caller must pin the **current** major for its ring
tier: the highest `M` for which `<name>/v<M>-<tier>` exists on the reusable's host
repo. It is resolved per tier, so a major cut only at `next`/`ring0` does not yet
move `stable` callers. Promotion only moves the current major's tags, so a stub
left on an older family (e.g. `dev-lead/v1-stable` once `dev-lead/v139-stable`
exists) never receives another release. The standards sweep
(`scripts/deploy-standard-workflows.sh`) treats such a pin as drift and re-pins it
in place to the current `<name>/v<M>-<tier>`. The compliance audit raises a finding
that names the pinned ref and the expected ref. Both use `ring_pin_current` in
`scripts/lib/ring-pins.sh`, so they cannot disagree. If the tag listing cannot be
read, both fail closed: nothing is declared compliant and nothing is re-pinned.

Throughout this document, `@<name>/stable`, `@dev-lead/stable` and the matching
`agent_ref` name the **tier** (`stable`); the ref a stub actually pins is that
tier's current major-scoped ref `<name>/v<M>-<tier>` (e.g. `dev-lead/v139-stable`).

#### Staged promotion through concentric rings

`stable` is not a single hop. A release reaches full production by passing
through a series of **concentric rings** — channels ordered from the smallest
blast radius to the whole fleet. A release is promoted **one ring at a time**,
advancing to the next ring only after it has run healthy in the inner ring for a
defined **soak window**:

| Ring | Channel | Members (host-relative) | Blast radius |
|---|---|---|---|
| canary | `<name>/next` | the repo that **hosts** the reusable (dogfood at the source) | the host's own self-host duty |
| 0 | `<name>/ring0` | the **other** org-infra repo (`.github` + `.github-private`, partitioned by host) | org infrastructure |
| 1 | `<name>/ring1` | named low-traffic consumers | a couple of real consumers |
| _n_ | `<name>/ring`_n_ | progressively more consumers | widening fleet |
| Production | `<name>/stable` | everyone else | the whole fleet |

`next` is **host-relative**: it resolves to whichever org-infra repo owns the reusable,
and `ring0` is the other — so `next` + `ring0` always span `.github` + `.github-private`.
For `dev-lead` (hosted in `.github-private`): `next` = `.github-private`, `ring0` = `.github`,
`ring1` = `{TalkTerm, bmad-bgreat-suite}`, `stable` = the rest. The machine-readable source
of truth is [`standards/canary-rings.json`](https://github.com/combsmith/.github-private/blob/main/standards/canary-rings.json)
in the host repo, consumed by the promotion automation.

How it works:

- **One immutable release, many channels.** Cut `<name>/vX.Y.Z` once; promotion is moving each ring's channel forward to it, innermost ring first.
- **Callers stay put; the release moves.** A caller pins exactly one ring's
  channel (most pin `stable`) and is never edited — the *release* advances
  through the rings, the *callers* don't. Which ring a repo sits in is a
  deployment choice, set once.
- **Soak + health gate.** A ring's channel advances to the new release only
  after the inner ring has run it healthy for the soak window (no regressions,
  error budget intact). A failure in any ring **stops promotion** — the outer
  rings never receive the bad version.
- **Bounded blast radius + fast rollback.** A regression that slips past an inner ring is contained to that ring and rolled back with one tag move, long before it could reach `stable`.

The canary ring (`next`) is the reusable's **own self-host**: it dogfoods every release first, at
zero external blast radius. This is also what breaks the self-host circular
dependency — production callers keep running `stable` while the new version is
exercised on `next`, so a broken candidate can never gate its own fix.

> **Rollout status.** The full ring model — host-relative `next`/`ring`_n_/`stable`
> channels, immutable `<agent>/vX.Y.Z` releases, and promotion by a central tag move
> — is **implemented and in production** for `dev-lead` (the pathfinder; `v1.4.0`
> rolled out canary → rings → `stable` and verified). It is managed in
> `combsmith/.github-private` (the canary/ring versioning initiative, epic #495):
>
> - `scripts/cut-release.sh` cuts immutable releases.
> - `standards/canary-rings.json` is the ring-membership source of truth.
> - `scripts/canary-rollout.sh` + `.github/workflows/canary-rollout.yml` run the
>   **automated, health-gated promotion**: a read-only `evaluate` every 4h reports
>   each ring's gate state, and a dispatch-gated `promote` advances **one ring at a
>   time** only when the rings already on the candidate pass the **soak gate** —
>   volume `healthy_runs ≥ ceil(baseline_runs / 7)` **and** candidate failure-rate
>   `≤` baseline (no synthetic floor; an unused reusable simply parks). Rollback is
>   the same single tag move in reverse against the prior `vX.Y.Z`.
> - The channel tags are protected by a `release-channel-tags` ruleset in the host repo
>   (`.github-private`); the promotion workflow is the authorized mover.
>
> The authoritative process lives in that repo's `docs/release/` (`versioning.md`,
> `runbook.md`); this section summarizes it. `pr-review` and the `.github`-hosted
> reusables (e.g. `feature-ideation`) are being brought under the same model next
> (#499/#616/#688). Until a given reusable has its ring channels cut, it may run on
> `stable` alone and promote in one gated hop — an interim state, not the target.

**Migration.** This is the target for all reusable workflows; they adopt it
incrementally. A reusable that has not yet published a `stable` channel keeps its
current pin until it migrates, at which point its callers re-pin once and the
compliance audit (`scripts/compliance-audit.sh`) tightens to the channel for
that reusable. The reference implementation and the full rationale live in the
release-strategy initiative
(`combsmith/.github-private/docs/initiatives/agentic-release-strategy.md`).

#### The same model for the `standards/` artifact

The `standards/` directory is itself consumed by other repos as a versioned
artifact, and it is published with the **same channel-tag vocabulary** as a
reusable workflow — an immutable `standards/vX.Y.Z` release and a moving
`standards/v<major>-stable` channel — but per-repo, so there are no concentric
rings. See [`standards/standards-versioning.md`](./standards-versioning.md) for
the cut script, the N-1 policy, and who moves the tags.

#### Caller-stub input forwarding across channel pins

**Rule.** Never add or modify a `with:` forward on a channel-pinned caller stub
to pass an input the **pinned channel does not yet declare**. GitHub validates a
reusable's `with:` inputs against the workflow **as it exists at the pinned ref**,
and only at **run startup** — so forwarding an input the channel has not yet
published makes the stub fail closed with `startup_failure` the first time it is
triggered on `main`.

**Sequencing** — to add a new `workflow_call` input to a channel-pinned reusable
and forward it from the stub, land the three steps **in this order**:

1. **Land the input in the reusable** — merge the new `workflow_call` input into
   the reusable's `main` (and cut its release tag).
2. **Promote the pinned channel** to a commit that declares the input — move the
   channel tag forward (`cut-release.sh --channel`, or the ring promotion) so the
   ref the stub pins now includes the input.
3. **Then teach the stub to forward it** — only now add the `with:` forward to the
   caller stub.

Doing these in any other order — most easily, adding the `with:` forward first —
strands the stub on a channel that predates the input and breaks every trigger
at startup.

**Why PR CI does not catch this.** While a standard `pull_request` trigger
executes the PR-branch stub, workflows triggered by comments or reviews (such as
`pull_request_review` or `issue_comment`) always execute the **default-branch
(base)** stub. Because the base-branch stub does not carry the new forward, and
the pinned channel lags the PR, the new forward is exercised by **nothing** in
PR CI. The change is green pre-merge and only dies at `startup_failure` on
the **first real trigger after merge to `main`** (the failure mode behind
incident #1034: a channel-pinned pr-review caller stub was edited to forward a
`with:` input the pinned channel did not yet declare, breaking **every** review
with `startup_failure`).

**`actionlint` does not cover this.** `actionlint` input-checks only **local
`./` reusable refs** — it never resolves the pinned **remote** channel, so it
cannot see that the forwarded key is undeclared there. The dedicated guards below
are required **in addition to** `actionlint`.

**Reference guards** (landed in `.github-private` via #1052, companion to this
standard):

- `scripts/validate-caller-inputs.sh` — resolves each reusable `uses: …@<ref>`
  carrying a `with:` block **at the pinned ref** and fails on any forwarded key
  not declared there (includes an incident-#1034 regression test).
- `scripts/stub_freeze_drift.sh` — byte-identity freeze of the ring-0 caller
  stubs' forwarding block.
- `pr-review-trigger-canary.yml` — a dry-run canary that fails loud on
  `startup_failure` before a real trigger can.

### Pure reusable workflows must be disabled

**Standard.** A **pure reusable workflow** — one whose `on:` block declares
**`workflow_call` and nothing else** — MUST be set to `disabled_manually` in the
Actions UI, and MUST be named with a **`-reusable.yml`** suffix. Both apply to
the single-source-of-truth reusable definition files hosted in
`combsmith/.github` and `combsmith/.github-private`.

**Naming.** The `-reusable.yml` suffix makes the "this is a library, safe to
disable, never runnable on its own" property legible from the filename alone — a
reader (or an auditor) should not have to open the file and parse its `on:` block
to know it is a reusable. The suffix is a **readability aid, not the detection
mechanism**: compliance tooling classifies by triggers, never by name (a name can
lie — see the `pr-review.yml` engine, a pure reusable that predates this rule).
When you extract logic into a new reusable, name it `<purpose>-reusable.yml` from
the start. *Grandfathered exception:* `.github-private/.github/workflows/pr-review.yml`
is a pure reusable that keeps its legacy name until it can be renamed in lockstep
with its caller path and `pr-review/*` release-channel tags — tracked in
`combsmith/.github-private#1127`.

**Why.** A pure reusable has no independent event triggers, so it can never run
on its own — it executes **only** when another workflow invokes it via `uses:`.
Left active, it clutters the Actions sidebar with an entry that never has its own
runs, and a lone active-vs-disabled mix reads as "something is broken" to anyone
auditing the repo. Disabling states plainly: *this is a library, not a runnable
workflow.*

**Disabling is safe — it has zero effect on callers.** GitHub **ignores** a
reusable workflow's enabled/disabled state when it is invoked through
`workflow_call`; the flag only suppresses a workflow's *own* event triggers, of
which a pure reusable has none. A disabled reusable is still fully callable, at
any ref, by any number of caller stubs. (Verified: `dev-lead-reusable.yml` sat
disabled while 8 caller repos ran it successfully.) Caller count is irrelevant —
a reusable with 0 callers and one with 8 are both disabled.

**Exemption — anything with a real trigger stays active.** A workflow that
declares `workflow_call` **alongside** a real trigger (`schedule`,
`workflow_dispatch`, `push`, `pull_request`, `repository_dispatch`, …) is **not**
a pure reusable: it runs on its own and MUST remain active. Example:
`actions-fleet-monitor.yml` (has `schedule` + `workflow_dispatch` + `workflow_call`).

Thin **caller / trigger stubs** are likewise not pure reusables — they carry the
real event triggers and stay active. Note the common engine-plus-stub split: an
**engine** that is `workflow_call`-only is a pure reusable and **is disabled**,
while its **trigger stub** carries the events and **stays active**. For example
`pr-review.yml` (the engine, `workflow_call`-only → disabled) is invoked by
`pr-review-trigger.yml` (the stub, `check_suite`/`pull_request`/… → active).
Disabling the engine does not stop reviews — the stub still fires and calls it.

**How to disable.**

```bash
gh workflow disable <name>-reusable.yml -R combsmith/<repo>
# verify:
gh api repos/combsmith/<repo>/actions/workflows/<name>-reusable.yml --jq '.state'  # -> disabled_manually
```

**Compliance.** `check_reusable_workflows_disabled` in
[`scripts/compliance-audit.sh`](../scripts/compliance-audit.sh) flags any pure
`workflow_call`-only workflow found in the `active` state as a `warning`
finding. Note that disabled state is **not** captured in git — a newly added
reusable is born `active` and must be disabled explicitly, which is exactly what
this check catches on the next audit.

It also flags, as a separate `warning` finding, any pure reusable whose
filename doesn't carry the `-reusable.yml` suffix (grandfathered exception:
`pr-review.yml`, tracked in `combsmith/.github-private#1127`).

### Available templates

| Template | Tier | Purpose |
|----------|------|---------|
| [`agent-shield.yml`](workflows/agent-shield.yml) | 1 | Deep agent-config security scan via `ecc-agentshield` |
| [`dev-lead.yml`](workflows/dev-lead.yml) | 1 | Event-driven AI automation (PR fixes, CI relay, review responses, issue handling) — replaced `claude.yml` 2026-05 |
| ~~`claude.yml`~~ | ~~1~~ | **Deprecated 2026-05.** Replaced by `dev-lead.yml`. See [§5 Migration](#migration-from-claudeyml). |
| [`dependabot-automerge.yml`](workflows/dependabot-automerge.yml) | 1 | Auto-approve and squash-merge eligible Dependabot PRs |
| [`auto-rebase.yml`](workflows/auto-rebase.yml) | 1 | Keep non-Dependabot PRs up-to-date with the base branch on every push to `main` |
| [`dependabot-rebase.yml`](workflows/dependabot-rebase.yml) | 1 | Update and auto-merge eligible Dependabot PRs on every push to `main` |
| [`dismiss-stale-bot-reviews.yml`](workflows/dismiss-stale-bot-reviews.yml) | 1 | Automatically dismiss stale allow-listed bot reviews on superseded commits (#1115); a PR carrying a hold label (`needs-human-review`, `dev-lead:needs-human`, `dev-lead:hands-off`) is skipped |
| [`dependency-audit.yml`](workflows/dependency-audit.yml) | 1 | Multi-ecosystem audit (npm, pnpm, gomod, cargo, pip) |
| [`codeql.yml`](workflows/codeql.yml) | 1 | CodeQL advanced setup (`security-extended`, with the first-party `actions/unpinned-tag` exception) — **only** for repos cut over in `scripts/lib/codeql-advanced.sh` ([§2](#org-standard-advanced-setup-the-codeqlyml-stub)) |
| [`nosonar-marker-gate.yml`](workflows/nosonar-marker-gate.yml) | 1 | Rejects added SonarCloud suppression markers without a named rule or reason, and added `sonar.issue.ignore.*` keys — required check `nosonar-marker-gate / nosonar-marker-gate` ([Suppression Policy](#sonarcloud-suppression-policy)) |
| [`feature-ideation.yml`](workflows/feature-ideation.yml) | 1 | Weekly ideation pipeline — **required org-wide** (#844). Its `project_context` MUST be a real per-repo description, not the seed `TODO:`/`Example:` placeholder. |
| [`pr-auto-review.yml`](workflows/pr-auto-review.yml) | 1 | Automated AI code review on PRs — **required org-wide** (#844) |
| [`initiative-driver.yml`](workflows/initiative-driver.yml) | 1 | Dispatches the central initiative-driver to release ready sub-issues of `initiative:auto` epics to dev-lead — **required org-wide** (#844) |
| [`pr-review-mention.yml`](workflows/pr-review-mention.yml) | 1 | Trigger the pr-review agent when `@donpetry-bot` is mentioned or `donpetry-bot` is assigned as reviewer |
| [`persona-mention.yml`](workflows/persona-mention.yml) | 1 | Route `@combsmith/<role>` mentions to the addressed persona — one router for **all** personas ([persona-standards.md §4.1](persona-standards.md)) |
| [`apply-repo-settings.yml`](workflows/apply-repo-settings.yml) | 1 | Weekly branch-policy compliance self-heal — applies standard repo settings + `pr-quality`/`code-quality` rulesets ([github-settings.md](github-settings.md), [ruleset-remediation-runbook.md](ruleset-remediation-runbook.md)). Requires org secret `GH_PAT_DON_PETRY`. |
| [`copilot-setup-steps.yml`](workflows/copilot-setup-steps.yml) | 2 | Pre-install tools and dependencies for Copilot cloud agent sessions |

**Adapt only when the template genuinely requires repo-specific content** (e.g., a
project name in a comment, a different cron schedule for a known reason). Anything
beyond surface adaptation indicates either a missing template or a missing standard
— file an issue against `combsmith/.github` rather than diverging silently.

**Fetching a template programmatically** (e.g., from a Claude Code automation run):

```bash
gh api repos/combsmith/.github/contents/standards/workflows/<file>.yml \
  --jq '.content' | base64 -d > .github/workflows/<file>.yml
```

### Deploying & syncing stubs

**Standard.** Caller stubs are deployed and re-synced to consumer repos **via
pull requests**, never by pushing directly to a repo's default branch.
`scripts/deploy-standard-workflows.sh` is the canonical mechanism: for each
target repo it creates a `standards-sync/<workflow>` branch off the default
branch, writes the verbatim template onto it, and opens a PR labeled
`standards-sync` (creating the label if the repo lacks it). It **never merges and
never uses `--admin`** — the opened PRs run the repo's own CI and are landed by
the normal review/auto-merge pipeline. The shared primitive lives in
`scripts/lib/standards-deploy.sh` (`sd_deploy_via_pr`).

**Why a PR, not a direct push.** A direct Contents-API push to the default
branch is rejected (HTTP 409 `Required status check … expected`) on any repo
whose ruleset enforces required status checks — the Contents API does **not**
honor the org-admin ruleset bypass. It also skips review and CI on the repos
where it *would* succeed. A PR works uniformly on protected and unprotected
repos, runs CI against the change (e.g. AgentShield scans the new workflow), and
leaves an auditable record. (Background: [#478](https://github.com/combsmith/.github/issues/478).)

```bash
# Plan only — opens nothing:
scripts/deploy-standard-workflows.sh --dry-run [--workflow <name>.yml] [--repo <name>]
# Open the standards-sync PRs:
scripts/deploy-standard-workflows.sh [--workflow <name>.yml] [--repo <name>] [--force]
```

The script is idempotent: it skips a repo whose stub already pins the template's
`uses:` ref, and skips opening a second PR when a `standards-sync` one is already
open for that workflow. Deployment never edits a caller's `uses:`/`agent_ref`
pins by hand — a release is rolled out by moving the channel tag (see
[Reusable workflow versioning](#reusable-workflow-versioning--the-stable-channel)).

**Replace-if-present stubs (`pr-review.yml`).** Not every repo runs the PR
reviewer, so `pr-review.yml` is listed in the script's `REPLACE_IF_PRESENT_WORKFLOWS`:
the sweep never adds it to a repo that has no `.github/workflows/pr-review.yml`, and
never targets `combsmith/.github-private`, whose `pr-review.yml` is the engine
itself (`ENGINE_HOST_REPOS`). Where a caller exists, the sweep compares the whole
file with the template rendered at the repo's tier channel. Any difference, including
a leftover stub-level `concurrency:` block or the legacy bare `@pr-review/stable` pin,
is drift. The caller is then replaced with the template, with `uses:` and `agent_ref`
both pinned to the tier channel
([#1125](https://github.com/combsmith/.github/issues/1125)). A repo that serves
pr-review from a `pr-review` job in `agent-ingress.yml` is skipped, the same as any
other collapsed role.

**Deploy identity (least-privilege).** The scheduled driver
([`standards-deploy.yml`](../.github/workflows/standards-deploy.yml)) writes stub content and
opens PRs **across the fleet**, so it must run under a cross-repo write identity —
`contents:write` + `pull_requests:write` on the target repos, and nothing more. It
uses `GH_PAT_DON_PETRY` (falling back to the legacy `GH_PAT_WORKFLOWS`), the same
identity `dev-lead.yml` / `pr-auto-review.yml` / `initiative-driver.yml` already
author cross-repo PRs with. It **must not** use `ORG_SCORECARD_TOKEN`: that is the
**audit** identity (a fine-grained PAT with **Contents: Read-only**), so its
content PUTs 422 and every deploy fails with an opaque `put-failed`
([#864](https://github.com/combsmith/.github/issues/864)). The deploy identity
is also deliberately **not `donpetry-bot`** (it acts as `don-petry`): the PRs it
opens are authored by a distinct code-owner, so `donpetry-bot` can approve them via
the pr-review agent and they land through native auto-merge with **no `--admin`**. A
GitHub App carrying only those two scopes — non-author-blocked and not
`donpetry-bot` — is an acceptable substitute.

The deploy primitive also **preflights write access per repo** before touching any
branch and **never issues a sha-less content PUT against an existing file**: a
token-scope gap surfaces as a single `no-write-access` finding, and a genuine HTTP
error is reported with its status (e.g. `put-failed:… (HTTP 422)`) instead of being
swallowed.

#### Self-managing meta-repos: `SKIP_REPOS` + `SKIP_OVERRIDES`

`deploy-standard-workflows.sh` exempts a small set of **self-managing meta-repos**
from the blanket sweep via its `SKIP_REPOS` list — currently `.github` (the source
of truth; its callers use local `./` refs a channel-pinned stub must never
overwrite) and `.github-private` (self-manages its own workflow fleet). A `SKIP_REPO`
is exempt from the blanket sweep; explicit `SKIP_OVERRIDES` entries bypass that
exemption and may deploy an opted-in workflow stub.

But the compliance audit requires every **universal-required** workflow (see
[Required Workflows](#required-workflows)) on **every** repo — a `SKIP_REPO` is not
exempt from the audit. So a `SKIP_REPO` must still *satisfy* each
required-and-deployable workflow. There are exactly **two** canonical ways it may
do so, and every such workflow MUST use one of them:

1. **Self-manage it.** The repo hosts the workflow file in its own tree (present
   verbatim, or re-pinned in place as a channel consumer). Declare this in the
   deploy script's `SKIP_SELF_MANAGED` map so the config is a complete account of
   how the repo satisfies the standard.
2. **Opt into the sweep** for that one workflow via `SKIP_OVERRIDES` (keyed by
   workflow filename → space-separated repos). The sweep then deploys *that* stub
   — pinned at the repo's computed canary tier — while the repo stays exempt from
   all other stubs. This is how `.github-private` receives `pr-auto-review.yml`
   (reconciled in [#847](https://github.com/combsmith/.github/issues/847))
   and `add-to-project.yml`.

A required-and-deployable workflow left in **neither** bucket is drift: the sweep
skips it and the audit flags it `missing-<workflow>` on that repo **forever**,
with no reconciliation path. `reconcile_skip_repo_required_workflows()` in
`deploy-standard-workflows.sh` is the codified guard for this invariant — it
fails (and its bats suite goes red) if any `SKIP_REPO` has a required-and-deployable
workflow that is neither self-managed nor opted-in. Promoting a new workflow to
universal-required therefore REQUIRES deciding, for each `SKIP_REPO`, which of the
two buckets it lands in. (Manual-only required workflows — `ci.yml`, `sonarcloud.yml`
— are not part of the sweep and so are outside this guard.)

---

## Required Workflows

Every repository MUST have these 11 workflows. Reusable templates for Dependabot
and AgentShield workflows are in [`standards/workflows/`](workflows/). The CI,
SonarCloud, and Dev-Lead Agent workflows are documented as patterns
below — copy and adapt the examples to each repo's tech stack. CodeQL is the
thin caller stub [`standards/workflows/codeql.yml`](workflows/codeql.yml), which
calls the org reusable, with default setup turned off. It is the only supported
CodeQL path: there is no opt-down to default setup, which cannot satisfy the
required `CodeQL` check (#1795; see [§2](#2-codeql-analysis-org-reusable-workflow)).

| # | Workflow | Notes |
|---|----------|-------|
| 1 | `ci.yml` | Build-and-test pipeline (per tech stack) |
| 2 | `sonarcloud.yml` | SonarCloud analysis |
| 3 | `dev-lead.yml` | Dev-Lead Agent |
| 4 | `dependabot-automerge.yml` | Dependabot auto-merge |
| 5 | `dependency-audit.yml` | Multi-ecosystem dependency audit |
| 6 | `agent-shield.yml` | AgentShield agent-config scan |
| 7 | `pr-review-mention.yml` | pr-review agent mention/assignment trigger |
| 8 | `feature-ideation.yml` | Weekly ideation pipeline — see the `project_context` rule below |
| 9 | `pr-auto-review.yml` | Automated AI code review on PRs |
| 10 | `initiative-driver.yml` | Releases ready sub-issues of `initiative:auto` epics to dev-lead |
| 11 | `nosonar-marker-gate.yml` | SonarCloud suppression-marker gate — see [Adopting the PR-time check](#sonarcloud-suppression-policy) |

`feature-ideation.yml`, `pr-auto-review.yml`, and `initiative-driver.yml` were
promoted from optional/BMAD-conditional to **required org-wide** in
[#844](https://github.com/combsmith/.github/issues/844). All three ship as
thin caller stubs deployed by `deploy-standard-workflows.sh`.

**ADR-0007 agent-ingress collapse.** A repo that has collapsed its per-role
agent caller stubs into a single `.github/workflows/agent-ingress.yml` satisfies
a required per-role workflow (e.g. `dev-lead.yml`, `pr-review-mention.yml`,
`pr-auto-review.yml`) when the ingress has a **job keyed by that role**. The
audit counts such a role as present. `deploy-standard-workflows.sh` never
re-seeds or re-pins that role's stub, because a resurrected stub would
double-dispatch every event. Both read the repo's live ingress state, so no
per-repo configuration is needed for ordinary repos as the collapse fans out
([#1226](https://github.com/combsmith/.github/issues/1226)); `SKIP_REPOS`
still require a `SKIP_SELF_MANAGED` or `SKIP_OVERRIDES` declaration under the
guard above. A role that the ingress does **not** carry still needs its own
stub. `feature-ideation.yml` is outside this collapse: it is schedule-driven and
carries the mandatory per-repo `project_context`, so it always keeps its own
stub, and a repo whose ingress lacks the `feature-ideation` job still needs the
file.

The canonical ingress is
[`standards/workflows/agent-ingress.yml`](workflows/agent-ingress.yml): one job per
ring-registered role (`dev-lead`, `pr-auto-review`, `pr-review`, `pr-review-mention`,
`ci-failure-analyst`), a pure-event-filter `if:` on each, bounded job-level
`concurrency:` per ADR-0010, and the per-job `<agent>/v<M>-stable` channel pin as the only
per-repo difference. It is published as a standard, **not yet deployed**: it is not in
`deploy-standard-workflows.sh`'s `DEPLOYABLE_WORKFLOWS`, so adopting it is a per-repo
collapse PR (copy verbatim, delete the five stubs in the same commit). The canary registry's
`ingress_job` values are linted against it in CI (`tests/canary_rollout.bats`, "registry lint",
[#1246](https://github.com/combsmith/.github/issues/1246) item 10), so a misspelled
`ingress_job` is caught before it can read as "no caller".

> **`feature-ideation.yml` — the `project_context` invariant.** Presence of the
> file is necessary but **not** sufficient. The seed stub ships a `TODO:`/`Example:`
> placeholder `project_context`; each adopting repo MUST replace it with a real
> 3-5 sentence per-repo description before the weekly run does anything useful.
> The audit raises a separate `feature-ideation-placeholder-context` **warning**
> for any repo whose stub is still on the seed placeholder. See
> [§9 Feature Ideation](#9-feature-ideation-feature-ideationyml--bmad-method-repos).

In addition, BMAD Method-enabled repositories MUST also include the conditional
[Feature Ideation workflow](#9-feature-ideation-feature-ideationyml--bmad-method-repos)
documented below — see [`standards/workflows/feature-ideation.yml`](workflows/feature-ideation.yml)
for the template.

### 1. CI Pipeline (`ci.yml`)

The primary build-and-test workflow. Structure varies by tech stack but must include:

| Stage | Purpose | Required |
|-------|---------|----------|
| **Lint** | Static analysis / style enforcement | Yes |
| **Format check** | Formatting verification | Yes |
| **Type check** | Type safety (where applicable) | Yes |
| **Unit tests** | Fast, deterministic tests | Yes |
| **Coverage** | Code coverage reporting | Yes |
| **Integration tests** | Backend/API integration | If applicable |
| **E2E tests** | End-to-end functional tests | If applicable |
| **Build / Docker build** | Verify the artifact builds | If applicable |

**Standard triggers:**

```yaml
on:
  push:
    branches: [main]
  pull_request:
    branches: [main]
```

**Standard configuration patterns:**

```yaml
permissions: {}   # Reset top-level; set per-job (see Permissions Policy below)

concurrency:
  group: ci-${{ github.ref }}-${{ github.sha }}
  cancel-in-progress: true
```

> **Why SHA-scoped concurrency?** Per-ref groups (`ci-${{ github.ref }}`) with
> `cancel-in-progress: true` create a race: if the final push arrives while the
> previous cancellation is in flight, GitHub may not fire a new
> `pull_request: synchronize` event, leaving the HEAD commit with no CI results
> and blocking the PR indefinitely. Scoping the group to the commit SHA gives
> every commit its own concurrency slot so CI always runs to completion.
>
> **Why keep `cancel-in-progress: true`?** With SHA-scoped groups, no two
> pushes share a slot, so the setting is a no-op in practice. It is kept
> explicitly to signal intent — if someone later changes the group formula back
> to a per-ref pattern, the cancellation behaviour they expect is already
> declared and will take effect immediately without a separate edit.

### 2. CodeQL Analysis (org reusable workflow)

<a id="2-codeql-analysis-github-managed-default-setup"></a>

Static Application Security Testing (SAST) via GitHub's CodeQL. Cut-over repos
(except the inline meta-repos) run the thin caller stub
[`standards/workflows/codeql.yml`](workflows/codeql.yml), copied verbatim. The
stub calls the org reusable
[`.github/workflows/codeql-reusable.yml`](../.github/workflows/codeql-reusable.yml)
at the `codeql/v<M>-<tier>` channel. Code-scanning **default setup is
`not-configured`**. This replaces the earlier "default setup + `default` suite"
standard (#1690). The decision is recorded in
[`docs/initiatives/codeql-reusable-default-adr.md`](../docs/initiatives/codeql-reusable-default-adr.md).

**The stub (or, on the merge-queue meta-repos, the inline workflow) is the only
supported CodeQL path.** The owner decided on 2026-12-19 (#1793) that the
required `CodeQL` check in the org rulesets is bound to the GitHub Actions app
(`integration_id` 15368). Default setup posts `CodeQL` from GitHub Advanced
Security (57789), so it never satisfies the required check: a repo whose CodeQL
comes only from default setup **cannot merge**. The opt-down to default setup is
retired (#1795).

**Standard configuration (per repo):**

| Setting | Required value |
|---|---|
| `.github/workflows/codeql.yml` | The org stub, verbatim, pinned to the repo's `codeql` ring channel (only the cron minute may change) |
| Code scanning → Default setup | **`not-configured`** (GitHub rejects the stub's upload while it is on) |
| Query suite | `security-extended`, from the central [`standards/codeql/codeql-config.yml`](codeql/codeql-config.yml) |
| First-party exception | The owner-wide `combsmith` model pack (below), installed by the reusable |
| Triggers | `push` to `main`, `pull_request`, `merge_group`, weekly `schedule` |
| Required check | `CodeQL / CodeQL`, via the [`code-quality-codeql-reusable`](rulesets/code-quality-codeql-reusable.json) ruleset (#1706) |
| Merge protection | The ruleset's `code_scanning` rule (tool `CodeQL`, security alerts `medium_or_higher`, alerts `errors`) |

**The exception is owner-wide.** The reusable installs a CodeQL model pack that
adds the owner `combsmith` to `actions/unpinned-tag`'s trusted-owner list. So
**every** `combsmith/*` ref is exempt from that query, whatever its form: a
channel tag (`@<name>/v1-stable`), a plain tag (`@v1`) or a branch (`@main`).
It is **not** limited to channel tags. Limiting it that way would need a
different mechanism (a SARIF filter or a forked query) and a new ADR. Every
third-party action or reusable workflow pinned by tag is still reported. The
broodminder-data pilot (broodminder-data#272, evidence in
[broodminder-data#279](https://github.com/combsmith/broodminder-data/pull/279#issuecomment-7687710171))
showed this: its `combsmith/*` `actions/unpinned-tag` alerts went from 10 to 0,
no other alert changed, and the third-party `docker/setup-buildx-action@v3` tag
pin is still reported. Whether a first-party ref uses the right form (a channel
tag, not `@main` or a bare tier) is a matter for the
[action pinning policy](#action-pinning-policy) and the audit's stub pin checks
(`non-stub-<workflow>`), not for CodeQL.

**Why the reusable, not default setup.** The earlier standard chose default setup
for three reasons. The reusable now meets each of them:

| Old reason for default setup | How the org reusable meets it |
|---|---|
| **Managed analyzer versions**: no Dependabot bumps, SHA churn or drift between repos | `github/codeql-action` is SHA-pinned in **one** file for every consuming repo, the reusable (annotated with its release tag so Dependabot bumps it, #1689). This repo's own `codeql.yml` and live fixture use the same commit; CodeQL Advanced Setup Tests fails a PR whose `github/codeql-action` uses sit on more than one commit or lack a `# vX.Y.Z` tag (#1817). Every repo picks up the bump through its channel tag, promoted through the canary rings. Repos carry no pin of their own, so they cannot drift. |
| **Automatic language re-detection** | The reusable detects languages on every run from GitHub's language breakdown, as default setup does ([`scripts/codeql-languages.sh`](../scripts/codeql-languages.sh)), and always includes `actions`. A new language is analyzed on the next run without any YAML edit. Swift is not analyzed (it needs a macOS runner). |
| **Lower CI surface area** | Each repo carries one thin stub with no inputs, which the sweep keeps verbatim and the audit pin-checks. The config, the model pack and the scripts live once, in this repo, at the reusable's own commit (`job.workflow_sha`). |

Default setup cannot do three things the reusable does. It cannot take the
first-party exception, so `security-extended` blocks every PR that changes a
channel-pinned stub. It cannot report on `merge_group`
([github/codeql-action#1537](https://github.com/github/codeql-action/issues/1537)).
And it cannot run the org's central config.

**What `security-extended` changes for a repo moving off the `default` suite.**
The suite runs more queries, so a repo's first stub run may surface **new
alerts**. The `code_scanning` merge rule blocks a pull request **only on alerts in
that PR's own diff lines**. An alert newly found in code the PR does not touch is
filed on the default branch, where the weekly [CodeQL Audit](#codeql-audit-codeql-audityml)
files an issue for it. It does not block unrelated PRs.

**Status check name.** The stub's caller job and the reusable's gate job are both
named `CodeQL`, so the gate reports **`CodeQL / CodeQL`**. A cut-over repo moves
from `code-quality` (which requires the bare `CodeQL`) to
`code-quality-codeql-reusable` (which requires `CodeQL / CodeQL`). See
[Adopting the reusable](#org-standard-advanced-setup-the-codeqlyml-stub) below.

#### Rollout rings

Repos are cut over ring by ring. A repo not yet cut over is **pending**: the
compliance audit reports it (below), and `apply-repo-settings.sh` leaves default
setup on as the interim floor until its ring is cut over.

| Ring | Repos | Status |
|---|---|---|
| 1 | The repos already on `extended`: `worldchest`, `broodminder-data` (pilot), `repo-template`, `incubator`, `empower-personal-dashboard` | Listed in `CODEQL_ADVANCED_EXCEPTIONS` (#1696). `broodminder-data` moves to `code-quality-codeql-reusable` first (#1690); the others follow it, each once `CodeQL / CodeQL` is confirmed on a live PR there. **Sequencing note:** Land the named stub on the default branch first (the standards sweep opens it). Only then add the repo here and apply the rulesets. Applying the variant earlier blocks every other open PR in the repo (broodminder-data on 2026-12-15: #283 sat BLOCKED until the stub sync #281 merged). On 2026-12-15 all four others passed the stub check: their default-branch stubs name the caller job `CodeQL` and report `CodeQL / CodeQL`. All five are in `CODEQL_REUSABLE_RULESET_REPOS` (#1752). Each repo moves onto the variant once an org owner applies the rulesets (step 2 of "Adopting the reusable" below) and `CodeQL / CodeQL` is confirmed required on a live PR there |
| 2 | The `default` repos with JS/TS: `broodly`, `TalkTerm`, `organizerbot` (renamed from `google-app-scripts`) | Listed in `CODEQL_ADVANCED_EXCEPTIONS` (#1758), so the standards sweep deploys the stub. Baseline on 2026-12-15: default setup `configured` with the `default` suite and 0 open CodeQL alerts in each. Expect new `security-extended` alerts (see above). On 2026-12-16 all three met the ring-1 sequencing note: default setup `not-configured`, the named stub merged (broodly#724, TalkTerm#622, google-app-scripts#753), and the default-branch run reports `CodeQL / CodeQL`. All three are in `CODEQL_REUSABLE_RULESET_REPOS` (#1762). New `security-extended` alerts after the cut-over: `broodly` 0; `TalkTerm` 1 (a false positive in an e2e test); `google-app-scripts` 11 (nine `js/insecure-temporary-file` in tests, being fixed in google-app-scripts#754, and two `actions/untrusted-checkout/medium` in `ci.yml` awaiting a maintainer disposition). Each repo moves onto the variant once an org owner applies the rulesets and `CodeQL / CodeQL` is confirmed required on a live PR there |
| 3 (final) | The remaining repos: `bmad-bgreat-suite`, `ContentTwin`, `markets` | Listed in `CODEQL_ADVANCED_EXCEPTIONS` (#1766), so the standards sweep deploys the stub. Baseline on 2026-12-16: default setup `configured` with the `default` suite and language `actions` only, and 0 open CodeQL alerts in each. Later on 2026-12-16 all three met the ring-1 sequencing note: default setup `not-configured`, the named stub merged (bmad-bgreat-suite#553, ContentTwin#546, markets#579), and the default-branch run reports `CodeQL / CodeQL`. All three are in `CODEQL_REUSABLE_RULESET_REPOS` (#1769). New `security-extended` alerts after the cut-over: 0 in each. Each repo moves onto the variant once an org owner applies the rulesets and `CodeQL / CodeQL` is confirmed required on a live PR there. Out of scope: the `*-ghsa-*` temporary advisory forks, which the rulesets already exclude, and the `software-factory*` repos, which these rulesets exclude and whose changes go through their own orchestrator |

New repos start cut over: they inherit the stub from `repo-template`, and
`bootstrap-new-repo.sh` lists them and switches default setup off (#1701).

<a id="opt-down-to-default-setup"></a>

#### No opt-down to default setup

There is **no** opt-down to GitHub-managed default setup: the path is retired
(owner decision 2026-12-19, #1793; removed in #1795). `code-quality` requires
`CodeQL` from the GitHub Actions app (`integration_id` 15368), and default setup
posts `CodeQL` from GitHub Advanced Security, so a repo on default setup alone
cannot merge. `CODEQL_DEFAULT_SETUP_REPOS` and `bootstrap-new-repo.sh --codeql
default` are gone; bootstrap rejects `--codeql default` with an error pointing
here. A repo that cannot run the stub needs an inline `codeql.yml` that reports
`CodeQL` from GitHub Actions, as the merge-queue meta-repos do, and an owner
decision; it does not fall back to default setup.

#### What enforces the standard

`apply-repo-settings.sh` and the compliance audit read the lists in
[`scripts/lib/codeql-advanced.sh`](../scripts/lib/codeql-advanced.sh):

| | Cut over (`CODEQL_ADVANCED_EXCEPTIONS`) | Pending (any other repo) |
|---|---|---|
| `apply-repo-settings.sh` | never enables default setup; warns if it is on | ships `codeql.yml`: never enables default setup, warns to list it (and if default setup is on). No `codeql.yml`: keeps default setup on so the repo is still scanned, and warns that it cannot merge until it is cut over |
| Compliance audit | `codeql-advanced-workflow-missing`, `codeql-default-setup-conflicts-advanced`, `codeql-advanced-config-disallows-advanced`; for a stub consumer also `non-stub-codeql.yml` (ring pin) and stub surface drift | `codeql-stub-missing` (**error**: nothing posts `CodeQL` from GitHub Actions, so the repo cannot merge, even when default setup still scans it, #1795), `codeql-default-setup-enabled` (warning), `codeql-stub-unlisted` (warning). A `codeql.yml` is never drift |
| Standards sweep | deploys the stub to stub consumers; never touches an inline repo | does not deploy (the upload would be rejected while default setup is on) |
| `bootstrap-new-repo.sh` | the default for a new repo: lists it and switches default setup off (#1701). `--codeql default` is rejected (#1795) | n/a |

Each finding's detail carries the remediation: cut over (list the repo, disable
default setup, merge the stub PR). There is no opt-down to record (#1795).

**Merge-queue meta-repos.** `.github` and `.github-private` run an **inline**
`codeql.yml` (`CODEQL_INLINE_WORKFLOW_REPOS`) that triggers on `push`,
`pull_request` and `merge_group` and ends in a job named `CodeQL`. They are cut
over but self-manage their workflows, so the sweep never sends them the stub.

#### Org-standard advanced setup: the `codeql.yml` stub

Every cut-over repo except the inline meta-repos runs the thin caller stub
[`standards/workflows/codeql.yml`](workflows/codeql.yml). It calls
[`.github/workflows/codeql-reusable.yml`](../.github/workflows/codeql-reusable.yml)
at the `codeql/v<M>-<tier>` channel. The reusable:

- detects the repo's languages from GitHub's language breakdown, as default setup
  did, with [`scripts/codeql-languages.sh`](../scripts/codeql-languages.sh).
  `actions` is always analyzed. Swift is not (it needs a macOS runner);
- analyzes with the central config
  [`standards/codeql/codeql-config.yml`](codeql/codeql-config.yml)
  (`security-extended`);
- installs the first-party exception, a CodeQL model pack at
  [`standards/codeql/extensions/combsmith-actions-trusted-owner/`](codeql/extensions/combsmith-actions-trusted-owner/),
  into the caller's `.github/codeql/extensions/` before `codeql init`. The pack adds
  the owner `combsmith` to the query's `trustedActionsOwnerDataModel` list, so
  `actions/unpinned-tag` skips `combsmith/*` refs and still flags every third-party
  action or reusable pinned by tag. The installer refuses to run if the caller
  already has a file at that path;
- uploads under the tool `CodeQL` with default setup's `/language:<id>`
  categories, so the `code_scanning` rule and the existing alerts carry over;
- ends in a `CodeQL` gate job that fails unless every analysis succeeded.

The config, pack and scripts are checked out from `combsmith/.github` at the
reusable's own commit (`job.workflow_sha`). A caller therefore runs exactly what
its channel pinned and cannot widen the exception. On a pull request the ruleset's
`CodeQL / CodeQL` context is met by the reusable's `CodeQL` gate job (GitHub Actions,
`integration_id` 15368), which fails unless every analysis succeeded. The stub forwards no inputs. The decision and its alternatives are in
[`docs/initiatives/codeql-first-party-pin-exception-adr.md`](../docs/initiatives/codeql-first-party-pin-exception-adr.md).
[`codeql-trusted-owner-tests.yml`](../.github/workflows/codeql-trusted-owner-tests.yml)
proves it with real CodeQL on a fixture, run with and without the pack.

The standards sweep deploys the stub **only** to repos listed as stub consumers in
[`scripts/lib/codeql-advanced.sh`](../scripts/lib/codeql-advanced.sh)
(`codeql_uses_org_stub`), never to a pending repo still on default setup. The compliance
audit pin-checks it as a ring reusable (`non-stub-codeql.yml`), guards its
`on:`/`permissions:`/`concurrency:` surfaces, and checks the cut-over state below.

**Org channel pins are filtered out of the upload.** An inline `codeql.yml`
analyzes with `upload: failure-only`, runs the base branch's copy of
[`scripts/codeql-filter-org-pins.sh`](../scripts/codeql-filter-org-pins.sh) on
the SARIF (a pull request's edit to it counts only after merge), and uploads
the result with `github/codeql-action/upload-sarif` at the same pinned commit
and category. The script drops only `actions/unpinned-tag`
results on `combsmith/` refs, which the
[exception for internal reusable workflow references](#exception-internal-reusable-workflow-references)
makes deliberate, and keeps every other result, third-party tag pins included. A
SARIF it cannot read fails the job, so nothing is uploaded, and a step in the
workflow itself checks that only org-ref `actions/unpinned-tag` results went
missing. Default setup cannot filter results; its default suite does not run
this query, and the CodeQL audit files no issue for these alerts. (The inline
meta-repos keep this SARIF filter; the org-standard stub above uses the model
pack instead, which drops the result inside CodeQL rather than after it.)

**Cut-over repos.** The repos cut over are listed once, in
`CODEQL_ADVANCED_EXCEPTIONS` in
[`scripts/lib/codeql-advanced.sh`](../scripts/lib/codeql-advanced.sh). The name
dates from when advanced setup was the exception; `bootstrap-new-repo.sh` edits
the array by name, so it is kept. What each tool does with the list is in
[What enforces the standard](#what-enforces-the-standard). Each listed repo has a
row here:

| Repo | Reason | Runs |
|---|---|---|
| `.github` | Merge queue: `CodeQL` must report on `merge_group` | inline `codeql.yml` |
| `.github-private` | Merge queue: `CodeQL` must report on `merge_group` | inline `codeql.yml` |
| `worldchest` | security-extended suite, needs the first-party `actions/unpinned-tag` exception (#1696) | org stub |
| `broodminder-data` | security-extended suite, needs the first-party `actions/unpinned-tag` exception (#1696) | org stub |
| `repo-template` | security-extended suite, needs the first-party `actions/unpinned-tag` exception (#1696) | org stub |
| `incubator` | security-extended suite, needs the first-party `actions/unpinned-tag` exception (#1696) | org stub |
| `empower-personal-dashboard` | security-extended suite, needs the first-party `actions/unpinned-tag` exception (#1696) | org stub |
| `broodly` | security-extended suite, rollout ring 2 (#1758) | org stub |
| `TalkTerm` | security-extended suite, rollout ring 2 (#1758) | org stub |
| `organizerbot` | security-extended suite, rollout ring 2 (#1758); renamed from `google-app-scripts` | org stub |
| `bmad-bgreat-suite` | security-extended suite, rollout ring 3 (#1766) | org stub |
| `ContentTwin` | security-extended suite, rollout ring 3 (#1766) | org stub |
| `markets` | security-extended suite, rollout ring 3 (#1766) | org stub |
| `spendcomb` | security-extended suite, cut over at creation from `repo-template` (#1701) | org stub |
| `cloudalbumsync` | security-extended suite, needs the first-party `actions/unpinned-tag` exception; created from `repo-template` (#1701) | org stub |
| `ledgercomb` | security-extended suite, needs the first-party `actions/unpinned-tag` exception; created from `repo-template` (#1701) | org stub |
| `prettypleaseprint` | security-extended suite, needs the first-party `actions/unpinned-tag` exception; a public fork, cut over when its gates were added (prettypleaseprint#2) | org stub |
| `prettypleaseprint-next` | security-extended suite, needs the first-party `actions/unpinned-tag` exception; the new working repository for `prettypleaseprint`, with the stub on `main` from the start | org stub |

**Cutover order matters.** Default setup must be **disabled** on a listed repo
(`gh api -X PATCH repos/combsmith/<repo>/code-scanning/default-setup -f state=not-configured`).
While it is enabled GitHub rejects the advanced-setup upload, which fails the
`CodeQL` check on every pull request. Add the repo to the list in the same change
that adds its `codeql.yml`, or the next `apply-repo-settings.sh` run turns
default setup back on.

For a stub consumer the order is: (1) list the repo; (2) make sure a
`codeql/v<M>-<tier>` channel tag exists for its tier (the sweep refuses to
deploy a pin that does not resolve); (3) disable default setup; (4) run the sweep
(`deploy-standard-workflows.sh --workflow codeql.yml --repo <repo>`) and merge
the stub PR. Between (3) and (4) the repo has no CodeQL analysis, so do them
together. Step (3) holds only because the repo's attached code-security
configuration (the org default) has `code_scanning_options.allow_advanced: true`;
check that first. There is no separate configuration to attach
([advanced-security.md § CodeQL advanced setup](advanced-security.md#codeql-advanced-setup-repos)).
After the first analysis, confirm that the repo's open alerts were carried over
under the same `/language:<id>` categories and not duplicated.

**Adopting the reusable: the `code-quality-codeql-reusable` ruleset (#1706).** The
stub runs the `CodeQL` gate inside the reusable workflow, so GitHub reports it as
`CodeQL / CodeQL` (caller job / reusable job), not the `CodeQL` that `code-quality`
requires. A repo that adopts the stub therefore gets
[`standards/rulesets/code-quality-codeql-reusable.json`](rulesets/code-quality-codeql-reusable.json)
instead of `code-quality`. The variant is identical to `code-quality.json` except for
its name and that one required context. Its `code_scanning` rule (tool `CodeQL`) is
the same. The adopting repos are listed once, in `CODEQL_REUSABLE_RULESET_REPOS` in
[`scripts/lib/codeql-advanced.sh`](../scripts/lib/codeql-advanced.sh). Its first
entry is `broodminder-data`, the pilot (#1690). The rest of ring 1 (`worldchest`,
`incubator`, `empower-personal-dashboard`, `repo-template`) followed (#1752), then
ring 2 (`broodly`, `TalkTerm`, `organizerbot`, #1762), then ring 3
(`bmad-bgreat-suite`, `ContentTwin`, `markets`, #1769).
Every entry must also be a stub consumer. `scripts/apply-rulesets.sh`
reads it, so no repo gets both rulesets:

| Mode | Listed repo | Any other repo |
|---|---|---|
| `--org` | added to `code-quality`'s `repository_name.exclude`; it is the variant's `repository_name.include` | `code-quality` only; with an empty list the variant is skipped and `code-quality` is sent as the file |
| `--repo` / `--all` / `<repo>` | either name applies the variant; a leftover repo-level `code-quality` copy is deleted once the variant is in place | either name applies `code-quality`; a leftover repo-level variant copy is deleted |

The compliance audit accepts the variant in place of `code-quality` only for a
listed repo.

Adopt a repo in this order:

1. **Add the repo to `CODEQL_REUSABLE_RULESET_REPOS`** and merge the change.
2. **Apply the rulesets.** An org owner runs both halves of the pair together,
   because one moves the repo out and the other moves it in:

   ```bash
   GH_TOKEN=<org-owner> bash scripts/apply-rulesets.sh --org --dry-run code-quality code-quality-codeql-reusable
   GH_TOKEN=<org-owner> bash scripts/apply-rulesets.sh --org code-quality code-quality-codeql-reusable
   ```

   The dry run prints each ruleset's new targeting. The CI tokens cannot write
   org rulesets, so this step is manual. Then run
   `apply-rulesets.sh --repo combsmith/<repo> --dry-run` to see what the repo mode
   would change: it deletes a leftover repo-level `code-quality` copy and moves any
   declared checks to `repo-required-checks`. Run it without `--dry-run` to apply.
3. **Switch default setup to `not-configured`**
   (`gh api -X PATCH repos/combsmith/<repo>/code-scanning/default-setup -f state=not-configured`),
   then **merge the stub PR** (the sweep above). The stub PR is the first run that
   reports `CodeQL / CodeQL`, so it can pass the variant's required check.

Between steps 2 and 3 the repo requires `CodeQL / CodeQL` and nothing reports it,
so do them together. After step 3, **confirm on a live PR** that `CodeQL / CodeQL`
is reported and is listed as required. Only then move the next repo in the ring.

`broodminder-data` already ran step 3 in the pilot (default setup
`not-configured`, stub merged), so it needs only steps 1 and 2 and the live-PR
check. The same holds for the rest of ring 1 (`worldchest`, `incubator`,
`empower-personal-dashboard`, `repo-template`). On 2026-12-15 each had default
setup `not-configured` and a merged named stub (#1752). So does ring 2
(`broodly`, `TalkTerm`, `organizerbot`): on 2026-12-16 each had default
setup `not-configured` and a merged named stub (#1762). So does ring 3
(`bmad-bgreat-suite`, `ContentTwin`, `markets`): on 2026-12-16 each had default
setup `not-configured` and a merged named stub (#1769). The `broodminder-data`
stub was moved to `@codeql/v1-stable` on 2026-12-15 (broodminder-data#281), and
`codeql/v1-stable` is v1.1.0. To back a repo out, keep a merge path and the scanning gate
the whole way (removing the stub first would leave the removal PR without the
`CodeQL / CodeQL` check the variant still requires):

0. **Prerequisite — do this first.** The stub reports `CodeQL / CodeQL`, not the
   bare `CodeQL` that `code-quality` requires, so switching rulesets first blocks
   every PR. Merge an inline GitHub Actions job named bare `CodeQL` into
   `codeql.yml` **alongside** the stub's reusable-workflow job, so both checks
   report, and **confirm on a live PR that the bare `CodeQL` Actions check
   completes successfully** (a failing job is still reported, and would block
   every PR once required). Only then does an org owner run steps 1–2. Keep the
   stub's job (`CodeQL / CodeQL`) until the switch completes; afterwards remove
   only that job, never `codeql.yml`. Adding the inline job changes the stub's
   guarded `job-name` surface, so until the repo is reclassified (step 3) the
   audit reports `stub-surface-drift-codeql.yml-job-name` and the sweep may
   restore the verbatim stub. Pause the sweep for the repo (or merge steps 0–3
   together) so nothing overwrites the inline job before the switch.
1. Remove the repo from `CODEQL_REUSABLE_RULESET_REPOS` (keep it in
   `CODEQL_ADVANCED_EXCEPTIONS` for now) and merge that change.
2. Re-run step 2 (`apply-rulesets.sh --org code-quality code-quality-codeql-reusable`).
   `code-quality` covers the repo again, and once the list is empty the org-level
   variant is deleted too, so nothing requires `CodeQL / CodeQL` any more. Deleting
   the org variant does **not** remove a repo-level copy: run
   `apply-rulesets.sh --repo combsmith/<repo>` explicitly to delete a leftover
   repo-level `code-quality-codeql-reusable`.
3. Once the reusable job is removed, classify the repo as an inline-workflow repo:
   add it to `CODEQL_INLINE_WORKFLOW_REPOS` in `scripts/lib/codeql-advanced.sh`
   (it stays in `CODEQL_ADVANCED_EXCEPTIONS`). `codeql_uses_org_stub` is then
   false, so the audit and the standards sweep no longer require the stub or
   flag its absence as drift.
The repo then requires the bare `CodeQL` from `code-quality`, so it must keep a
`codeql.yml` that reports a job named `CodeQL` from GitHub Actions. There is no
step 3 that turns default setup back on and removes the stub: that off-ramp to
default setup is retired (#1795), because default setup posts `CodeQL` from GitHub
Advanced Security and the repo could not merge.

There is no instruction in this document to enable default setup or to delete
`codeql.yml` on a repo: the stub (or inline workflow) is the only supported
CodeQL path ([No opt-down](#opt-down-to-default-setup), #1795).

### 3. SonarCloud Analysis (`sonarcloud.yml`)

Code quality, maintainability, security hotspots, and coverage tracking.

**Standard configuration:**

```yaml
name: SonarCloud Analysis

permissions: {}

on:
  push:
    branches: [main]
  pull_request:
    branches: [main]
  merge_group:  # the required check must report on the merge queue's ref

jobs:
  sonarcloud:
    name: SonarCloud
    runs-on: ubuntu-latest
    permissions:
      contents: read
      pull-requests: read
    # No job-level env: SONAR_TOKEN is scoped to the gate and scan steps only.
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          fetch-depth: 0
          persist-credentials: false
      # On merge_group, name the base branch so a queued PR is not recorded as
      # a new SonarCloud branch. Empty on push and pull_request.
      - name: Resolve Sonar branch name
        id: branch
        env:
          EVENT_NAME: ${{ github.event_name }}
          BASE_REF: ${{ github.event.merge_group.base_ref }}
        run: ...  # see standards/workflows/sonarcloud.yml
      # Token gate: outputs present=true|false; fails a fork PR that has no
      # token, whatever vars.SONAR_BOOTSTRAP says. Full script:
      # standards/workflows/sonarcloud.yml (the canonical copy).
      - name: Check SonarCloud token
        id: token
        env:
          SONAR_TOKEN: ${{ secrets.SONAR_TOKEN }}
          SONAR_BOOTSTRAP: ${{ vars.SONAR_BOOTSTRAP }}
          EVENT_NAME: ${{ github.event_name }}
          HEAD_REPO: ${{ github.event.pull_request.head.repo.full_name }}
          BASE_REPO: ${{ github.repository }}
        run: ...  # see standards/workflows/sonarcloud.yml
      # First attempt. continue-on-error lets the retry step below recover from
      # transient 403/5xx responses from binaries.sonarsource.com (the scanner
      # CLI download), without failing the job on a single CDN blip.
      - name: SonarCloud Scan
        id: sonar
        if: steps.token.outputs.present == 'true'
        uses: SonarSource/sonarqube-scan-action@df8fcbf68e4d0aa897a60b23717c13dec6bfe079 # v9.0.0
        with:
          args: >-
            ${{ steps.branch.outputs.name != '' &&
            format('-Dsonar.branch.name={0}', steps.branch.outputs.name)
            || '' }}
            ${{ github.event_name == 'pull_request' &&
            '-Dsonar.qualitygate.wait=true' || '' }}
        continue-on-error: true
        env:
          SONAR_TOKEN: ${{ secrets.SONAR_TOKEN }}
      - name: SonarCloud Scan (retry)
        id: sonar_retry
        if: steps.token.outputs.present == 'true' && steps.sonar.outcome == 'failure' && hashFiles('.scannerwork/report-task.txt') == ''
        uses: SonarSource/sonarqube-scan-action@df8fcbf68e4d0aa897a60b23717c13dec6bfe079 # v9.0.0
        env:
          SONAR_TOKEN: ${{ secrets.SONAR_TOKEN }}
        with:
          args: >-
            ${{ steps.branch.outputs.name != '' &&
            format('-Dsonar.branch.name={0}', steps.branch.outputs.name)
            || '' }}
            ${{ github.event_name == 'pull_request' &&
            '-Dsonar.qualitygate.wait=true' || '' }}
      - name: Fail on SonarCloud quality gate
        if: steps.token.outputs.present == 'true' && steps.sonar.outcome == 'failure' && steps.sonar_retry.outcome == 'skipped'
        run: exit 1
```

This block is abridged; copy
[`standards/workflows/sonarcloud.yml`](https://github.com/combsmith/.github/blob/main/standards/workflows/sonarcloud.yml)
verbatim rather than this excerpt.

**Required secrets:** `SONAR_TOKEN`

**Keep `SONAR_TOKEN` away from the code under test.** Never set `SONAR_TOKEN`
in a job- or workflow-level `env:`. Only the token gate and the two scan steps
may reference it. A repo that builds or tests its code to produce coverage
(dependency install, test runner, build tool) does that in a **separate job
with no secrets** and passes the report to the `SonarCloud` job as an artifact.
That job must use `if: ${{ !cancelled() }}` and fail explicitly when the
coverage job did not succeed, because a skipped required job counts as passing.
This repo's own `.github/workflows/sonarcloud.yml` is the reference
implementation. Guards: `test/scripts/standards-templates/sonarcloud-token-gate.bats`
and `test/workflows/required-checks/sonarcloud-token-scope.bats`.

**When the token is unavailable.** `SonarCloud` is a required check, so the
gate decides whether a run that cannot analyse may still pass:

| Situation | Result |
|-----------|--------|
| `SONAR_TOKEN` available | Analysis runs |
| No token, pull request from a fork | **Fails**, even when `vars.SONAR_BOOTSTRAP == 'true'`. GitHub never passes secrets to fork runs, so the change cannot be analysed. A maintainer can push the branch to the repo and open a same-repo PR |
| No token, same-repo run, `vars.SONAR_BOOTSTRAP == 'true'` | Passes with a notice. This is an explicit opt-in for a repo not yet onboarded to SonarCloud; delete the variable once it is |
| No token, same-repo run (push, same-repo PR, merge queue; this includes Dependabot PRs, which do not receive Actions secrets) | Passes with a warning |

Each repo needs a `sonar-project.properties` file at root with project key and org.

**The required `SonarCloud` check carries the quality gate.** On
`pull_request` the scan passes `-Dsonar.qualitygate.wait=true`: the scanner
uploads the analysis, polls SonarCloud until the gate is computed (up to
`sonar.qualitygate.timeout`, 300 s by default), and exits non-zero when the
gate is not `OK`. A failed gate therefore fails the job, and with it the
`SonarCloud` context that the `code-quality` ruleset requires. Without the
flag the job succeeds as soon as the upload does, whatever the gate says. On
2026-10-27, 5 of 5 org PRs whose gate was `ERROR` in SonarCloud
(`broodly#51`, `broodminder-data#230`, `software-factory#59`, `#67`, `#69`)
had a green Actions `SonarCloud` job; `software-factory#59` and `#67` merged
that way.

`push` and `merge_group` runs do not wait. The gate was already enforced on
the PR; on `push` a main-branch verdict could only fail a run after the merge,
and on `merge_group` it would stall the queue on main's long-term gate
rather than the PR's.

Two other checks report alongside it and are **not** the gate:

| Check run | App | What it reports |
|---|---|---|
| `SonarCloud` | `github-actions` | This job. Fails when the scan fails or, on a PR, when the gate fails. |
| `SonarCloud` | `github-advanced-security` | Sonar's security findings imported into code scanning. Fails only on new security alerts, not on coverage, duplication or maintainability conditions. The required context is not bound to an app, so GitHub counts this run as required `SonarCloud` too. |
| `SonarCloud Code Analysis` | `sonarqubecloud` | The gate result posted by the SonarCloud app. Not required: it is posted by an external app, not by a workflow that triggers on `merge_group`, so it cannot be relied on to report on a merge queue ref (see **Required-check stubs must support `merge_group`** under [Centralization tiers](#centralization-tiers); `merge-group.bats` rejects a required context with no such provider). |

**Why the retry, and why it skips a gate failure?**
`SonarSource/sonarqube-scan-action` first downloads the SonarScanner CLI
binary from `binaries.sonarsource.com`. That CDN occasionally returns
transient `403`/`5xx` responses unrelated to the workflow, secrets, or runner —
a single blip would otherwise fail the whole job and skew the fleet
failure-rate metric. The first scan step uses `continue-on-error: true` and an
`id`; the second step re-invokes the same pinned action only when the first
attempt reports `outcome == 'failure'` **and no analysis was uploaded**. The
scanner writes `.scannerwork/report-task.txt` right after a successful upload
and before it polls the gate, so the file's presence means the first attempt
failed on the gate (or the gate wait timed out). Re-analysing would only reach
the same verdict, so the retry is skipped and the `Fail on SonarCloud quality
gate` step fails the job instead — `continue-on-error` would otherwise leave it
green. A download blip still gets its single retry, and the job fails when
both attempts fail. `test/workflows/required-checks/sonarcloud-quality-gate.bats` guards this
wiring in both the repo workflow and the template.

#### SonarCloud Suppression Policy

Decision record: [`docs/initiatives/sonarcloud-suppression-adr.md`](../docs/initiatives/sonarcloud-suppression-adr.md).

- **Never customize SonarCloud in the web UI.** Do not mark issues or hotspots
  *Accepted* / *False positive* / *Safe*, do not change a project's analysis
  scope or ignore-issue settings, and do not assign custom quality profiles or
  gates. Any SonarCloud state that does not come from Git is drift.
- **Suppress with an inline marker** on the offending line that names the rule
  and gives a reason, in the syntax the analyzer accepts: GitHub Actions YAML
  `# NOSONAR(githubactions:S7637) <reason>` (the analyzer ignores the
  parentheses, so the marker hides every issue on the line); Python
  `# NOSONAR(S4721) <reason>` (bare rule ID only, no `python:` prefix). A bare
  `NOSONAR` and file- or block-wide disables are not allowed. Fix the finding
  first. Details in the ADR.
- **`sonar-project.properties` sets analysis scope only** (project key,
  organization, report paths, and `sonar.exclusions` for vendored or generated
  code such as `node_modules/**`). `sonar.issue.ignore.*` criteria are
  deprecated and must not be added.

**Enforcement.** Both checks share one rule,
[`scripts/lib/nosonar-markers.sh`](../scripts/lib/nosonar-markers.sh):

| Where | What it checks | Result |
|-------|----------------|--------|
| PR time: [`scripts/check-nosonar-markers.sh --base HEAD^1`](../scripts/check-nosonar-markers.sh), run by the reusable [`nosonar-marker-gate-reusable.yml`](../.github/workflows/nosonar-marker-gate-reusable.yml) through each repo's `nosonar-marker-gate.yml` caller stub | Only lines the change adds: each new marker, and any new `sonar.issue.ignore.*` key | Fails the required `nosonar-marker-gate / nosonar-marker-gate` check ([`code-quality` ruleset](rulesets/code-quality.json)) |
| Org-wide: the compliance audit's `check_nosonar_markers` | Every file that mentions the keyword, in each SonarCloud-gated repo | `nosonar-marker-invalid` (warning) and `sonar-issue-ignore-deprecated` (warning) |

A marker is any comment that contains the keyword, so prose comments must not
use it either: a bare or malformed mention fails the check. Refer to "the S7637
suppression marker" instead. Strings are not
comments: code that greps for a marker is not flagged. Scanned file types:
shell, YAML, Python, Ruby, R, Dockerfile, Terraform/HCL (`#`, `//`, `/* */`),
SQL (`--`, `/* */`), HTML/XML/SVG/Vue (`<!-- -->`) and C-style languages
(JS/TS, Java, Kotlin, Go, C/C++, C#, Swift, Scala, PHP, Groovy, Rust, Dart, CSS).
Markdown and other prose formats are not scanned. Running
`scripts/check-nosonar-markers.sh` without `--base` checks a whole tree.

**Adopting the PR-time check (#1669).** A repo copies the Tier-1 caller stub
[`workflows/nosonar-marker-gate.yml`](workflows/nosonar-marker-gate.yml)
verbatim into `.github/workflows/`. **No scripts are copied:** the reusable checks
out the caller with `fetch-depth: 0` and fetches `scripts/check-nosonar-markers.sh`
and `scripts/lib/nosonar-markers.sh` from `combsmith/.github` at its own commit
(`job.workflow_sha`), so every repo runs the gate of the channel it pins. The diff
base is the same everywhere: `HEAD^1` on a pull request or merge-queue run, the
push event's `before` SHA on a push (the whole tree for a new ref, and a failure
when `before` is unreachable).

- The stub triggers on `pull_request`, `push` to the default branch and
  `merge_group`, with **no paths filter**. A required check that is path-skipped
  never reports and blocks the merge.
- It pins the moving `nosonar-marker-gate/v1-stable` channel tag with the inline
  S7637 marker (see the next section). The reusable is released through the
  canary rings in [`canary-rings.json`](canary-rings.json) like the other
  reusables. A change to any of the three gate scripts cuts a new candidate
  (`agent_ref_paths`).
- The job id `nosonar-marker-gate` plus the reusable's job name give the check
  `nosonar-marker-gate / nosonar-marker-gate`. The org `code-quality` ruleset
  requires it on every repo it targets (#1671). It was added there only once the
  check reported on each of them, because a required check that never reports
  blocks every merge. That retired the targeted `nosonar-marker-gate` ruleset,
  which required it on `.github` alone.
- `.github` calls the reusable by a local ref (ring0 dogfood). The pre-#1669 bare
  `nosonar-marker-gate` context is retired and must not be published again.
- **Fleet rollout (#1670).** The stub is in `deploy-standard-workflows.sh`'s
  `DEPLOYABLE_WORKFLOWS`. The sweep pins each repo's ring-tier channel, and the
  compliance audit requires the stub (`REQUIRED_WORKFLOWS`), pin-checks it as a
  RING reusable, and guards its `on:` / `permissions:` / `concurrency:` surfaces.
  `.github` self-manages its caller and `.github-private` opts into the sweep.
  The sweep's assert-exists guard refuses a pin whose channel tag has not been
  cut, so sync PRs open only once `nosonar-marker-gate/v1-stable` exists. Existing
  markers do not fail the first run, because the gate checks only the lines a
  change adds.

#### SonarCloud Exemption: First-Party Reusable-Ref S7637

SonarCloud's GitHub Actions rule **`githubactions:S7637`** ("pin actions to a
full-length commit SHA") fires on first-party
`combsmith/.github(-private)` reusable-workflow refs in thin caller stubs.
Those refs are **intentionally not SHA-pinned** — the org pins them to a moving
channel/tag (`@<name>/stable`, `@v1`/`@v2`) by design (see the
[Action Pinning Policy exemption](#exception-internal-reusable-workflow-references)).
The org compliance audit already exempts them via `check_action_pinning`, but
SonarCloud is an **external** gate that doesn't know about that exemption, so it
flags them as high-severity findings and can fail the quality gate.

**Standard (canonical — inline NOSONAR in the stub):** the first-party
channel-pinned `uses:` line in every caller stub MUST carry an inline
`# NOSONAR(githubactions:S7637)` marker, e.g.:

```yaml
jobs:
  dev-lead:
    # First-party channel tag — do NOT SHA-pin (AGENTS.md mutable-ref exception).
    uses: combsmith/.github-private/.github/workflows/dev-lead-reusable.yml@dev-lead/stable  # NOSONAR(githubactions:S7637) first-party channel ref
```

SonarCloud honors the inline comment and suppresses issues on exactly that line
(every issue on it: the analyzer ignores the rule key in parentheses),
so the exemption travels **with the stub file** — adopters who copy the template
verbatim inherit it with **zero** per-repo `sonar-project.properties` entries and
**no file rename**. Spike-validated on `bmad-bgreat-suite#334` (`3cbfa005`):
Quality Gate ERROR → OK, `new_security_rating` C → A, required `SonarCloud`
check fail → pass. (S7637 is a security finding, so at the time the failing
`SonarCloud` check was the code-scanning one from `github-advanced-security`;
the Actions job did not yet wait for the gate. See
[§3](#3-sonarcloud-analysis-sonarcloudyml).)

The marker goes **only on first-party reusable-ref lines** pinned to a moving
channel/tag (`@<name>/stable`, `@v1`/`@v2`). A SHA-pinned ref (e.g.
`feature-ideation.yml`'s `@<sha> # v1`) already satisfies S7637 and gets **no**
marker. Third-party actions stay SHA-pinned and S7637-enforced; never add a
blanket glob or a file-wide disable.

Caller-stub templates carrying a channel-pinned first-party reusable ref (and
therefore the inline marker): `dev-lead.yml`, `agent-shield.yml`,
`pr-review-mention.yml`, `pr-auto-review.yml`, `auto-rebase.yml`,
`dependabot-rebase.yml`, `dependabot-automerge.yml`, `dependency-audit.yml`,
`add-to-project.yml`, `idea-triage.yml`, `idea-enhancer.yml`,
`initiative-planner.yml`. Copy each template verbatim from
[`standards/workflows/`](https://github.com/combsmith/.github/tree/main/standards/workflows)
and the marker comes with it.

**Legacy (per-file `sonar-project.properties` — optional, transitional):** the
older mechanism suppressed S7637 **only on the individual caller-stub workflow
files** via one `sonar.issue.ignore.multicriteria` criterion per file path. It
still works and is **accepted during the transition**, but is **deprecated** by the
[suppression policy](#sonarcloud-suppression-policy): migrate it to the inline
marker and do not add new entries. It is no longer required
once the stubs carry the inline marker — the inline marker is the canonical
mechanism and auto-covers any newly added channel-pinned stub without a per-repo
edit. A blanket `resourceKey` such as `**/.github/workflows/*.yml`, `*.yml`, or
`**` remains **forbidden**: it would also drop S7637 on `ci.yml` /
`sonarcloud.yml`, leaving third-party actions un-enforced.

```properties
# Legacy / optional — only needed for stubs not yet carrying the inline marker.
sonar.issue.ignore.multicriteria=s7637_agentshield,…
sonar.issue.ignore.multicriteria.s7637_agentshield.ruleKey=githubactions:S7637
sonar.issue.ignore.multicriteria.s7637_agentshield.resourceKey=**/agent-shield.yml
# …one ruleKey/resourceKey pair per caller-stub file
```

The compliance audit's `check_sonar_s7637_exemption` enforces this org-wide: a
repo is compliant when every channel-pinned first-party caller stub carries the
inline marker **or** (during transition) the legacy per-file properties
exemption is present. It files `sonar-s7637-exemption-missing` (warning) when a
SonarCloud-gated repo has neither, and `sonar-s7637-exemption-too-broad` (error)
when the legacy exemption uses a blanket workflow-path `resourceKey`.

#### SonarCloud Exemption: First-Party `secrets: inherit` S7635

SonarCloud's rule **`githubactions:S7635`** ("only pass required secrets to this
workflow") fires on the **`secrets: inherit`** line of a first-party caller stub.
Caller stubs pass `secrets: inherit` **by design** so the central reusable
receives every secret it needs (e.g. `GH_PAT_WORKFLOWS` + `CLAUDE_CODE_OAUTH_TOKEN` + more) without each caller enumerating — and re-enumerating on every reusable
change. The reusable is **first-party and fully trusted**, the same trust boundary
that exempts the channel ref from S7637 above.

**Standard (canonical — inline NOSONAR on the `secrets:` line):** every
first-party caller stub that uses `secrets: inherit` MUST carry an inline
`# NOSONAR(githubactions:S7635)` marker on that line, e.g.:

```yaml
jobs:
  idea-triage:
    uses: combsmith/.github/.github/workflows/idea-triage-reusable.yml@idea-triage/stable  # NOSONAR(githubactions:S7637) first-party channel ref
    secrets: inherit  # NOSONAR(githubactions:S7635) first-party trusted reusable
```

Like the S7637 marker, SonarCloud suppresses every issue on exactly that line, so the
exemption travels **with the stub file** — verbatim adopters inherit it with
**zero** per-repo `sonar-project.properties` entries. The grandfathered existing
deployments pass because they are not "new code"; the rule only bites a stub the
first time it is **added** to a SonarCloud-gated repo. (The legacy per-file
`sonar.issue.ignore.multicriteria` mechanism with `ruleKey=githubactions:S7635`
also works and is accepted during transition, but the inline marker is canonical.)

Caller-stub templates that use `secrets: inherit` and therefore carry the S7635
marker: `initiative-planner.yml`, `idea-triage.yml`, `idea-enhancer.yml`,
`persona-mention.yml`, `dev-lead.yml`, `auto-rebase.yml`,
`dependabot-automerge.yml`. Every template with a `secrets: inherit` line now
carries the marker; the
[`s7635-secrets-inherit.bats`](https://github.com/combsmith/.github/blob/main/test/scripts/standards-templates/s7635-secrets-inherit.bats)
template guard fails CI if any such line drops it (mirrors the S7637 v-form pin
guard).

Stubs that pass secrets **explicitly** (least privilege — no `secrets: inherit`
line, e.g. `add-to-project.yml`, `pr-review-mention.yml`) never trip S7635 and
carry **no** marker. Do not add one, as the marker is only necessary for `secrets: inherit` lines, which these stubs lack.

### 4. Secret Scanning (`ci.yml` — gitleaks job)

Secret detection via the gitleaks action. This job **must be added to the CI pipeline**
for all organization repositories. The job scans commit history for hardcoded secrets,
API keys, and other sensitive data.

**Why a separate job?** Gitleaks requires a license key when scanning organization
repositories (free for open-source). The job is part of the main `ci.yml` pipeline
but documented separately to clarify the licensing requirement.

**Standard configuration:** See the canonical job specification in
[`push-protection.md` — Layer 3: CI Secret Scanning](push-protection.md#layer-3--ci-secret-scanning-secondary-defense).

**Organization repos only — GITLEAKS_LICENSE requirement:**

When adding the `secret-scan` job to an organization repository's `ci.yml`, you **must**
pass the `GITLEAKS_LICENSE` secret to the gitleaks action:

```yaml
      env:
        GITHUB_TOKEN: ${{ secrets.GITHUB_TOKEN }}
        GITLEAKS_LICENSE: ${{ secrets.GITLEAKS_LICENSE }}
```

Without this environment variable, gitleaks will fail with "missing gitleaks license"
when scanning in an organization context.

**Required secrets:** `GITLEAKS_LICENSE` (org-level, organization repositories only)

**License requirement:** Gitleaks is free for open-source, but organization scans
require a valid license. Obtain a free license at [gitleaks.io](https://gitleaks.io).

**License setup:**

1. Create or log into your account at [gitleaks.io](https://gitleaks.io)
2. Generate a free license key for your organization
3. Add the license as the org-level secret `GITLEAKS_LICENSE`:

   ```bash
   gh secret set GITLEAKS_LICENSE --org combsmith --body "<license-key>"
   ```

**For personal/user repos:** The `GITLEAKS_LICENSE` environment variable is optional.
If omitted, gitleaks runs in open-source mode (free, no license needed).

**CI failure — common causes and fixes:**

| Failure | Root cause | Fix |
|---------|-----------|-----|
| `missing gitleaks license` | License not passed to action | Ensure env includes `GITLEAKS_LICENSE: ${{ secrets.GITLEAKS_LICENSE }}` |
| Secrets found | Legitimate secrets in the code | Use `.gitleaksignore` to allowlist false positives, or remove the secret |

### 5. Claude Code (`claude.yml`) — *Deprecated 2026-05*

> **Deprecated.** `claude.yml` has been removed from all `combsmith` repos and replaced by
> `dev-lead.yml`. See [Adopting the Dev-Lead Agent](#adopting-the-dev-lead-agent) and
> [Migration from `claude.yml`](#migration-from-claudeyml). The content below is preserved for
> historical reference only.

AI-assisted code review on PRs and issue automation via Claude Code Action.
The template has been removed; see [Migration from `claude.yml`](#migration-from-claudeyml) below for the historical reference and migration path.

> **OIDC security constraint — `claude.yml` is immutable on PR branches.**
> Anthropic's token endpoint validates that `.github/workflows/claude.yml` on
> a PR branch is byte-for-byte identical to the same file on the default branch.
> Any diff — including SHA-pinning the `uses:` line, adding a trigger, or
> changing a comment — causes the OIDC token exchange to fail:
>
> ```text
> App token exchange failed: 401 Unauthorized — Workflow validation failed.
> The workflow file must exist and have identical content to the version
> on the repository's default branch.
> ```
>
> Claude Code will not run on that PR. Agents must not open PRs that modify
> `.github/workflows/claude.yml`. The caller stub template now includes a
> `paths-ignore` guard that prevents this workflow from triggering on PRs that
> only change this file. See also [Action Pinning Policy](#action-pinning-policy)
> for the reusable workflow ref exemption.
>
> **All three jobs require a checkout step.** The `claude` job (PR reviews), the
> `claude-issue` job (issue automation), and the `claude-ci-fix` job (CI failure
> response) each need `actions/checkout` **before** the `claude-code-action` step.
> Without it, `claude-code-action` cannot read `CLAUDE.md` or `AGENTS.md` and
> will error on every trigger. The weekly compliance audit
> (`check_claude_workflow_checkout`) detects repos missing the checkout step or
> the `check_run` trigger and creates a labeled issue to drive remediation.

The workflow has three jobs:

- **`claude`** (interactive mode) — reviews PRs and responds to `@claude`
  mentions in comments. No `prompt` input; runs in interactive mode.
- **`claude-issue`** (automation mode) — triggered when the `claude` label is
  applied to an issue. Uses a `prompt` to drive the full lifecycle:
  implement the fix, create a PR, self-review, resolve review comments,
  monitor CI, and tag the maintainer when ready for human review.
- **`claude-ci-fix`** (CI failure response) — triggered by `check_run:
  completed` when a non-Claude check fails on an open PR. Looks up the
  associated PR (falling back to the GitHub API when the webhook payload
  omits `pull_requests`), checks out the branch, reads the failure logs,
  applies the minimal fix, pushes, and comments with a summary. Requires
  the `check_run` trigger in the caller's `on:` block — the compliance audit
  verifies this is present.

**Billing:** This workflow uses Anthropic credits via `CLAUDE_CODE_OAUTH_TOKEN`,
not GitHub Copilot premium requests. This is distinct from the "Assign to Agent"
UI feature which consumes Copilot premium requests.

**Archived configuration — do not adopt.** The YAML below is a read-only historical reference;
`claude.yml` is no longer deployed in org repos. For the current AI-automation implementation,
see [Adopting the Dev-Lead Agent](#adopting-the-dev-lead-agent).

```yaml
name: Claude Code

on:
  pull_request:
    branches: [main]
    types: [opened, reopened, synchronize]
  issue_comment:
    types: [created]
  pull_request_review_comment:
    types: [created]
  issues:
    types: [labeled]
  check_run:          # enables claude-ci-fix — do not remove
    types: [completed]

permissions: {}

jobs:
  # Interactive mode: PR reviews and @claude mentions
  claude:
    if: >-
      (github.event_name == 'pull_request' &&
        github.event.pull_request.head.repo.full_name == github.repository) ||
      (github.event_name == 'issue_comment' && github.event.issue.pull_request &&
        contains(github.event.comment.body, '@claude') &&
        contains(fromJson('["OWNER","MEMBER","COLLABORATOR"]'), github.event.comment.author_association)) ||
      (github.event_name == 'pull_request_review_comment' &&
        contains(github.event.comment.body, '@claude') &&
        contains(fromJson('["OWNER","MEMBER","COLLABORATOR"]'), github.event.comment.author_association))
    runs-on: ubuntu-latest
    timeout-minutes: 60
    permissions:
      contents: write
      id-token: write
      pull-requests: write
      issues: write
      actions: read
      checks: read
    steps:
      - name: Checkout repository
        uses: actions/checkout@de0fac2e4500dabe0009e67214ff5f5447ce83dd # v6.0.2
        with:
          # Full history so Claude can rebase / pull / resolve conflicts against main
          # when the remote branch advances mid-run (e.g. auto-rebase merges).
          fetch-depth: 0
      - name: Run Claude Code
        if: github.event_name != 'pull_request' || github.event.pull_request.user.login != 'dependabot[bot]'
        uses: anthropics/claude-code-action@51ea8ea73a139f2a74ff649e3092c25a904aed7e # v1.0.123
        with:
          claude_code_oauth_token: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}
          additional_permissions: |
            actions: read
            checks: read
          # claude_args.--allowedTools replaces the action defaults — keep this
          # list broad enough to cover interactive workflows (rebases, conflict
          # resolution, gh CLI usage). Narrowing it has caused regressions.
          claude_args: |
            --allowedTools "Bash(git:*),Bash(gh:*),Bash(grep:*),Bash(find:*),Bash(jq:*),Bash(sed:*),Bash(awk:*),Bash(cat:*),Bash(ls:*),Bash(head:*),Bash(tail:*),Bash(wc:*),Bash(test:*),Edit,Write,Read,Grep,Glob,LS,MultiEdit,WebFetch,WebSearch,Task,TodoWrite,BashOutput,KillBash"

  # Automation mode: issue-triggered work — implement, open PR, review, and notify
  claude-issue:
    if: >-
      github.event_name == 'issues' && github.event.action == 'labeled' &&
        github.event.label.name == 'claude'
    concurrency:
      group: claude-issue-${{ github.event.issue.number }}
      cancel-in-progress: true
    runs-on: ubuntu-latest
    timeout-minutes: 60
    permissions:
      contents: write
      id-token: write
      pull-requests: write
      issues: write
      actions: read
      checks: read
    steps:
      - name: Checkout repository
        uses: actions/checkout@de0fac2e4500dabe0009e67214ff5f5447ce83dd # v6.0.2
        with:
          fetch-depth: 1
      - name: Run Claude Code
        uses: anthropics/claude-code-action@51ea8ea73a139f2a74ff649e3092c25a904aed7e # v1.0.123
        with:
          claude_code_oauth_token: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}
          label_trigger: "claude"
          track_progress: "true"
          additional_permissions: |
            actions: read
            checks: read
          claude_args: |
            --allowedTools "Bash(git:*),Bash(gh pr create:*),Bash(gh pr view:*),Bash(gh pr comment:*),Bash(gh issue comment:*),Bash(gh run view:*),Bash(gh run watch:*),Edit,Write"
          prompt: |
            Implement a fix for issue #${{ github.event.issue.number }}.

            After implementing:
            1. Create a pull request with a clear title and description.
               Include "Closes #${{ github.event.issue.number }}" in the PR body.
            2. Self-review your own PR — look for bugs, style issues,
               missed edge cases, and test gaps. If you find problems, push fixes.
            3. Review all comments and review threads on the PR. For each one:
               - If you can address the feedback, make the fix, push, and
                 mark the conversation as resolved.
               - If the comment requires human judgment, leave a reply
                 explaining what you need.
            4. Check CI status. If CI fails, read the logs, fix the issues,
               and push again. Repeat until CI passes.
            5. When CI is green, all actionable review comments are resolved,
               and the PR is ready, read the CODEOWNERS file and leave a
               comment tagging the relevant code owners to review and merge.
```

*Historical secrets: `CLAUDE_CODE_OAUTH_TOKEN`*

*Historical labels: `claude` (color: `7c3aed`) — was required on every repo for issue-triggered automation.*

**How Claude followed org standards:** `claude-code-action` read `CLAUDE.md` from the repository
root. The org-level `.github/CLAUDE.md` was inherited by repos without their own. Each repo's
`CLAUDE.md` referenced `AGENTS.md` for cross-cutting standards. The `claude-issue` job added an
automation `prompt` for the issue-to-PR lifecycle. These behaviors are now handled by `dev-lead.yml`.

**Permissions note:** Both jobs used the same permission set: `contents: write` for branch/push
operations, `actions: read` and `checks: read` for CI monitoring via GitHub MCP tools.

**Dependabot behavior:** The Claude Code step in the `claude` job was skipped
for Dependabot PRs. The job still ran and reported SUCCESS to satisfy required
status checks. See [AGENTS.md § Dependabot Auto-Merge](../docs/agents/ci-quality-gates.md#dependabot-auto-merge).

**Issue trigger security:** The `issues: [labeled]` event fired when any user
with triage or write access applied a label. Only the `claude` label triggered
the workflow — other labels were ignored.

**Maintainer notification:** The `claude-issue` prompt read `CODEOWNERS` at
runtime to determine who to tag.

### 6. Dependabot Auto-Merge (`dependabot-automerge.yml`)

Automatically approves and squash-merges eligible Dependabot PRs.
See [`workflows/dependabot-automerge.yml`](workflows/dependabot-automerge.yml)
and the [Dependabot Policy](dependabot-policy.md) for full details.

### 7. Dependency Audit (`dependency-audit.yml`)

Vulnerability scanning for all package ecosystems.
See [`workflows/dependency-audit.yml`](workflows/dependency-audit.yml)
and the [Dependabot Policy](dependabot-policy.md).

### 8. AgentShield (`agent-shield.yml`)

Agent configuration security validation. Checks that CLAUDE.md and
AGENTS.md exist and follow standards, scans for secrets in agent config
files, validates SKILL.md frontmatter, and detects permission bypasses.
See [`workflows/agent-shield.yml`](workflows/agent-shield.yml) and the
[Agent Configuration Standards](agent-standards.md) for full details.

### 8. Auto-Rebase (`auto-rebase.yml`)

Keeps open non-Dependabot PRs up-to-date with the base branch.
A copy-paste ready template is available at [`standards/workflows/auto-rebase.yml`](workflows/auto-rebase.yml).

**Trigger:** every `push` to `main` (i.e., every merged PR) plus manual `workflow_dispatch`.

On each run the workflow:

1. Lists all open same-repo PRs excluding `dependabot[bot]` and fork PRs.
2. Keeps only the PRs that are **eligible** under the `eligibility` input (see below),
   then for each eligible PR that is behind the base branch **and** whose update
   gate passes (see below), calls `PUT /pulls/{n}/update-branch` with `merge`
   method to fast-forward it.
   The `merge` method is used (never `rebase`) so the PR's own commits keep their SHAs.
   It does not keep approvals: `pr-quality.json` sets `dismiss_stale_reviews_on_push`
   and `require_last_push_approval` to `true`, so any update push can dismiss an
   approval. Since the strict flip (2026-12-30, [merge-queue ADR](../docs/initiatives/merge-queue-adr.md)
   §4.4, §6.1 step 4), clean behind PRs are not updated, so they no longer
   churn approvals. Conflicting PRs are still attempted.
3. On `workflows` permission error: posts an idempotent comment (sentinel `<!-- auto-rebase-blocked -->`) asking the author to rebase manually.
4. On merge conflict (422): deletes any prior sentinel and posts a fresh comment
   (sentinel `<!-- auto-rebase-conflict -->`), which triggers the `claude-rebase`
   job in `claude-code-reusable.yml` to automatically resolve the conflict.
   If Claude cannot resolve it, it posts a clear failure comment with manual instructions.

**Update gate (#1272):** being behind only matters if it blocks something, and
each update restarts every review/CI cycle on the PR. A behind PR is updated only
when the base branch's *effective* rules (rulesets and classic protection, read
via the API) require branches to be up to date; a PR's own merge-queue
membership and auto-merge are not conditions. Conflicting PRs are still
attempted so the conflict notice fires, and an unreadable gate fails safe to
updating, except where the base branch requires a merge queue
(merge-queue ADR §4.4, `docs/initiatives/merge-queue-adr.md` (#1836)): there,
unreadable strict rules are decided as strict-off, and mergeability still
unknown after polling skips with a warning. The base requires a queue when its
rules carry a `merge_queue` rule or the PR's GraphQL `isMergeQueueEnabled` is
true; that signal is consulted only on those two paths.
The pure decision lives in `.github/scripts/auto-rebase/lib/update-gate.sh`;
facts are gathered by `lib/gate-facts.sh`.

**Under a merge queue ([merge-queue ADR](../docs/initiatives/merge-queue-adr.md)
§4.4, 2026-12-27; strict flip applied 2026-12-30).** Since the strict flip (ADR §6.1,
step 4) the queue, not this workflow, tests each PR against the latest `main` where it
is live, so keeping PRs up to date is no longer this workflow's purpose. It stays as the **conflict notifier**: with strict off
the gate skips a behind PR that merges cleanly and still attempts a conflicting one, so
the `<!-- auto-rebase-conflict -->` notice and the `claude-rebase` path keep firing. It
is also the rollback path (ADR §8), so it is not retired. The fail-safe changes before
the flip, only where the base requires a queue: strict rules that cannot be read are
decided as strict-off (a clean PR is skipped with a warning, a conflicting one is still
attempted), and mergeability still unknown after the polls in `lib/gate-facts.sh`
**skips and warns** instead of updating. With no evidence of a queue the gate still
fails safe to updating. Since 2026-12-30 strict is `false` in all three org rulesets. So where
the gate reads strict as off, it skips clean behind PRs, queue or not. A PR is still updated
where a repo-level ruleset or classic protection still holds strict. It is also updated
where strict cannot be read (the rules or the classic-protection read fails) and there is
no evidence of a queue. Repo-level rulesets converge at the weekly self-heal (ADR §6.1 step 4). On a branch whose
effective strict is off and that has no queue, nothing tests a PR against the latest `main`
before it merges (ADR §9).

**Eligibility:** Which behind PRs to update is selectable via a tunable
`eligibility` input:

| `eligibility` | Updates a behind PR when… |
|---------------|---------------------------|
| `all` (default) | every behind PR, including drafts (then subject to the update gate above) |

The predicate lives in `.github/scripts/auto-rebase/lib/eligibility.sh` and is
unit-tested via bats; new modes (e.g. a future "front-of-queue N") can be added
there and selected through the `eligibility` input with no change to the
workflow file.

**Secrets:** `GH_PAT_WORKFLOWS` is optional but **required for `claude-rebase` to be triggered** —
comments posted with `GITHUB_TOKEN` do not fire `issue_comment` workflow runs (GitHub limitation).
Without it the sentinel comment still appears but no automatic resolution will run.
Dependabot PRs are excluded because `dependabot-rebase.yml` handles those.

**Compliance:** The compliance audit (`check_centralized_workflow_stubs`) verifies that repos adopting `auto-rebase.yml` use the canonical thin caller stub delegating to `combsmith/.github/.github/workflows/auto-rebase-reusable.yml@v1`.

### 10. PR Review Mention (`pr-review-mention.yml`)

Triggers the pr-review agent whenever `@donpetry-bot` is mentioned in a PR
comment or review comment, or when `donpetry-bot` is assigned as a reviewer.
A copy-paste ready template is available at [`standards/workflows/pr-review-mention.yml`](workflows/pr-review-mention.yml).

**Trigger:** `issue_comment` (created), `pull_request_review_comment` (created),
`pull_request` (review_requested).

On each trigger the workflow:

1. Guards against non-PR issue comments. For the `review_requested` trigger, also guards
   against fork PRs (which cannot receive org secrets); comment-based triggers fire only
   in the base repo's context and are protected by the trust check below.
2. Verifies the actor is an OWNER, MEMBER, or COLLABORATOR — prevents external contributors
   from consuming review quota.
3. Posts an acknowledgement comment so the requester knows the agent is starting.
4. Fires a `repository_dispatch` event to `combsmith/.github-private` with
   `event_type=pr-review-mention` and `client_payload.pr_url`, which triggers the
   review cascade.

**Required secrets:** `GH_PAT_WORKFLOWS` (classic PAT with `repo` scope) — already
present as an org-level secret; no per-repo setup needed.

**Compliance:** The compliance audit (`check_centralized_workflow_stubs`) verifies that
repos have `pr-review-mention.yml` as a thin caller stub delegating to
`combsmith/.github/.github/workflows/pr-review-mention-reusable.yml@v2`.

### 11. Copilot Cloud Agent Setup (`copilot-setup-steps.yml`)

**Recommended for all repos.** Pre-installs tools and dependencies in the Copilot
cloud agent's ephemeral environment before the agent begins working. This is a
**Tier 2 per-repo template** because the setup steps are inherently tech-stack-specific.

**Why this matters:** Without a setup file Copilot discovers and installs dependencies
itself via trial and error — slow, non-deterministic, and impossible for repos with
private packages. Pre-installing dependencies via a deterministic setup file:

- Speeds up every agent session (no discovery phase)
- Ensures exact tool versions that match CI
- Makes internal/private packages available to the agent
- Surfaces missing instruction files (`AGENTS.md`, `copilot-instructions.md`) at
  session start so the agent is fully oriented before it touches any code

**Adoption:** Copy [`standards/workflows/copilot-setup-steps.yml`](workflows/copilot-setup-steps.yml)
verbatim to `.github/workflows/copilot-setup-steps.yml` in the target repo, then uncomment
the stack block(s) matching the repo's tech stack and delete the rest.

> **Important:** The file must be merged to the default branch before it takes effect —
> GitHub does not pick it up from feature branches.

**Constraints enforced by GitHub (not configurable):**

| Constraint | Value |
|---|---|
| Job name | Must be exactly `copilot-setup-steps` |
| `timeout-minutes` | Max 59 |
| `fetch-depth` on checkout | Always overridden by the agent |
| Customizable job keys | `steps`, `permissions`, `runs-on`, `services`, `snapshot`, `timeout-minutes` |
| Default branch required | Workflow only triggers when present on the default branch |

**Workflow trigger pattern** (standard — validates the file on change; the push
branch filter keeps it off a merge queue's `gh-readonly-queue/*` branches):

```yaml
on:
  workflow_dispatch:
  push:
    branches: [main]
    paths:
      - .github/workflows/copilot-setup-steps.yml
  pull_request:
    paths:
      - .github/workflows/copilot-setup-steps.yml
```

**Stack blocks** (see template for full commented examples with SHA-pinned actions):

| Stack | Actions used | Cache strategy |
|---|---|---|
| Node.js / npm | `actions/setup-node@v4` | Built-in npm cache via `cache: "npm"` |
| Node.js / pnpm | `pnpm/action-setup@v4` + `actions/setup-node@v4` | Built-in pnpm cache via `cache: "pnpm"` |
| Go | `actions/setup-go@v5` | Built-in module cache via `cache-dependency-path` |
| Python / pip | `actions/setup-python@v5` | Built-in pip cache via `cache: "pip"` |

**Optional additions** (uncomment in the template as needed):

| Optional step | Use when |
|---|---|
| Build step (`npm run build`) | Agent needs pre-built artifacts (generated types, dist files) to run tests |
| `gh-aw` MCP extension | Repo does heavy GitHub platform work (PR management, issue triage, release automation) |
| `services:` block | Agent needs a database or queue service running during tests (see Elasticsearch example in `github/docs`, SQL Server in `dotnet/efcore`) |

**Verify step** (required — always runs last): Prints tool versions and confirms
`AGENTS.md` exists. **Fails the job if `AGENTS.md` is missing** — a repo without
`AGENTS.md` violates agent-standards.md and the agent won't be properly oriented.

**Fetching the template programmatically:**

```bash
gh api repos/combsmith/.github/contents/standards/workflows/copilot-setup-steps.yml \
  --jq '.content' | base64 -d > .github/workflows/copilot-setup-steps.yml
```

**Real-world inspiration** for advanced patterns (services, custom runners, Docker caching):

- Multi-language monorepo: `github/copilot-sdk`
- Node.js + Electron + custom runner pool: `microsoft/vscode`
- SQL Server + CosmosDB services: `dotnet/efcore`
- Docker image pre-pull with parallel caching: `Significant-Gravitas/AutoGPT`

---

## Conditional Workflows

These workflows are required only when a specific ecosystem is detected.

> **Note:** `feature-ideation.yml` (§9) is **no longer** ecosystem-conditional —
> it was promoted to **required org-wide** in
> [#844](https://github.com/combsmith/.github/issues/844) and is listed in
> [Required Workflows](#required-workflows) above. The `initiative-driver.yml`
> stub in §10 was likewise promoted to required org-wide. The remaining §10 stubs
> (`initiative-planner.yml`, `idea-triage.yml`, `idea-enhancer.yml`) stay
> conditional. These sections are retained for their design detail.

### 9. Feature Ideation (`feature-ideation.yml`) — BMAD Method repos

**Status:** **Required org-wide** as of [#844](https://github.com/combsmith/.github/issues/844)
(previously BMAD-conditional). Every repo MUST carry the stub, and its
`project_context` MUST be a real per-repo description — a stub still on the seed
`TODO:`/`Example:` placeholder is flagged `feature-ideation-placeholder-context`
(warning) by the audit. The BMAD Method framing below reflects the original
pilot; the pipeline itself is not BMAD-specific.

Scheduled weekly workflow that runs the BMAD Analyst (Mary) on the **Claude Opus family**
through a 5-phase multi-skill ideation pipeline, producing evidence-grounded
feature proposals as GitHub Discussions in the **Ideas** category. Each proposal
is a separate Discussion, updated by subsequent runs as the market and project
evolve.

**Triggers:** the weekly `schedule`, manual `workflow_dispatch`, **and
`discussion: created`**. `claude-code-action` aborts on `discussion` event
contexts, so the stub does **not** call the reusable inline on that event.
Instead a `redispatch` job — gated to new Discussions in the **Ideas** category,
skipping the bot's own creations, and run only when the author has write access
(read from the repository permission API; the event's `author_association` does
not mark private org members as maintainers) — re-invokes the workflow via
`workflow_dispatch` with the job's `GITHUB_TOKEN` (`actions: write`; this needs no
personal token), forwarding the Discussion number as the `target_discussion` input.
The dispatched run is titled `Feature ideation for Discussion <n>` (the stub's
`run-name:`); the bridge then links that run on the Idea with a comment, using
`discussions: write` granted to the `redispatch` job only. It links only when exactly
one run has that exact title, and otherwise warns. A failed lookup or post warns and
does not fail the job. The re-dispatched run puts the reusable in
**single-idea enhancement mode**: it researches and refines that one new idea and
posts a single enhancement comment, rather than running the broad scan.
Enhancement is a comment (which does not re-fire `created`), so there is no
trigger loop.

**Trusted authors only.** Org repos are public, so the reusable passes the model
only text from people with write access to the repo, and from the pipeline's own
bot:

- `collect-signals.sh` drops issues and Ideas by anyone else from `signals.json`.
- `load-discussion-context.sh` runs before the model in single-idea and backlog
  mode. It stops the run if the author is not trusted, and removes other people's
  comments from the file the model reads.
- The prompt treats all issue, Discussion and web text as data.

An idea from someone without write access is therefore not enhanced automatically.
A maintainer who wants it analysed can restate it in their own Discussion.

> **#571 — never reference the `inputs` context in the reusable `with:`.** A
> reusable-workflow call graph (`uses:` + `with:`) is validated at **workflow
> setup**, before and regardless of the calling job's `if:`. The `inputs`
> context is only populated for `workflow_dispatch` / `workflow_call`, so a
> `with:` value referencing `${{ inputs.* }}` fails the whole run (zero jobs,
> "Invalid workflow file") on the `discussion` trigger even though the `ideate`
> job is gated off it. The stub therefore resolves dispatch inputs in an
> ordinary `prep` job (whose step expressions run at job time and are skipped on
> `discussion`) and passes them to `ideate` via `needs.prep.outputs.*` — an
> always-valid context that defers the `with:` evaluation to run time. This is
> enforced by [`lint-caller.sh`](../.github/scripts/feature-ideation/lint-caller.sh)
> in the feature-ideation test suite.

**Backlog enhancement (backfill) + dry-run.** Beyond enhancing *newly-created*
Ideas, the reusable can **backfill the existing Ideas backlog**: dispatch with
`enhance_backlog: true` to sweep this repo's open, **human-authored**,
not-yet-enhanced Ideas and post **exactly one** enhancement comment on each
(bots and already-enhanced Ideas are skipped). Combine with `dry_run: true` to
**preview** — the intended per-Discussion comments are logged to the JSONL
artifact and nothing is posted:

```bash
# Preview the backfill (posts nothing):
gh workflow run feature-ideation.yml -R <owner>/<repo> -f enhance_backlog=true -f dry_run=true
# Run it for real:
gh workflow run feature-ideation.yml -R <owner>/<repo> -f enhance_backlog=true
```

Idempotency is **marker-continuous**: a Discussion is treated as already-enhanced
if it carries **either** `<!-- feature-ideation:enhanced -->` **or** the legacy
`<!-- idea-enhancer:enhanced -->`, so re-runs are no-ops and the cutover from the
former standalone `idea-enhancer` never double-enhances. `target_discussion`
(single-idea mode) takes precedence over `enhance_backlog` when both are set.

**Backlog enhancement (backfill) + dry-run.** Beyond enhancing *newly-created*
Ideas, the reusable can **backfill the existing Ideas backlog**: dispatch with
`enhance_backlog: true` to sweep this repo's open, **human-authored**,
not-yet-enhanced Ideas and post **exactly one** enhancement comment on each
(bots and already-enhanced Ideas are skipped). Combine with `dry_run: true` to
**preview** — the intended per-Discussion comments are logged to the JSONL
artifact and nothing is posted:

```bash
# Preview the backfill (posts nothing):
gh workflow run feature-ideation.yml -R <owner>/<repo> -f enhance_backlog=true -f dry_run=true
# Run it for real:
gh workflow run feature-ideation.yml -R <owner>/<repo> -f enhance_backlog=true
```

Idempotency is **marker-continuous**: a Discussion is treated as already-enhanced
if it carries **either** `<!-- feature-ideation:enhanced -->` **or** the legacy
`<!-- idea-enhancer:enhanced -->`, so re-runs are no-ops and the cutover from the
former standalone `idea-enhancer` never double-enhances. `target_discussion`
(single-idea mode) takes precedence over `enhance_backlog` when both are set.

**The pipeline (the reason this workflow exists):**

| Phase | Skill | Purpose |
|------:|-------|---------|
| 1 | Load Context | Read signals JSON, planning artifacts, README, codebase extension points |
| 2 | **Market Research** | Iterative evidence gathering — competitor moves, emerging capabilities, user-need signals. Loops until evidence base feels solid. |
| 3 | **Brainstorming** | Divergent ideation — 8-15 raw ideas, builds on Phase 2 evidence. Loops back to research if gaps appear. |
| 4 | **Party Mode** | Collaborative refinement — amplify, connect synergies, ground in feasibility, score on Feasibility/Impact/Urgency. Top 5 advance. |
| 5 | **Adversarial** | 5-question stress test ("So what?", "Who else?", "At what cost?", "What breaks?", "Prove it."). Only survivors are proposed. |
| 6-7 | Publish | Resolve Discussion category, then create new Discussions or comment on existing ones with deltas. |

The adversarial pass is the load-bearing part: ideas that survive it are
**robust and defensible**, with a documented rebuttal to the strongest objection.

| Setting | Value |
|---------|-------|
| **Model** | `opus` family by default (the reusable workflow's `model` input, passed as `--model`) |
| **Schedule** | Weekly (template uses Friday 07:00 UTC) |
| **Output** | GitHub Discussions in the Ideas category, one per proposal |
| **Inputs** | `focus_area` (optional), `research_depth` (quick/standard/deep) |
| **Permissions** | Caller grants `contents: read`, `discussions: write`, `id-token: write`. Inside the reusable, the model job is read-only; only the model-free `publish` job uses `discussions: write` (#1389) |
| **Required secrets** | `CLAUDE_CODE_OAUTH_TOKEN` (org-level) |
| **Typical cost** | ~$2-3 per run on Opus, standard depth, 25-40 turns |

**Prerequisite:** Discussions must be enabled with an "Ideas" category
(see [Discussions Configuration](github-settings.md#discussions-configuration)).

#### Architecture: reusable workflow + thin caller stub

To avoid duplicating ~600 lines of prompt logic across every BMAD repo —
and to let us tune the multi-skill pipeline in one place — the workflow is
split into two parts:

1. **Reusable workflow** (single source of truth, hosted in this repo):
   [`.github/workflows/feature-ideation-reusable.yml`](../.github/workflows/feature-ideation-reusable.yml).
   Contains both jobs (signal collection + analyst), the full prompt with
   the 5-phase pipeline, and the four critical gotchas (model selection,
   token override, etc.) hard-coded so they cannot regress.

2. **Caller stub** (copied into each adopting repo, ~60 lines):
   [`standards/workflows/feature-ideation.yml`](workflows/feature-ideation.yml).
   Defines the schedule, the `workflow_dispatch` inputs, and calls the
   reusable workflow with a single required parameter: `project_context`.

3. **Reputable Source List** (repo-local, per-repo):
   Each adopting repo maintains its own copy at `.github/feature-ideation-sources.md`
   (or the path passed via the `sources_file` workflow input).
   Use [`standards/feature-ideation-sources.md`](feature-ideation-sources.md)
   as a starter template, then customise it for your project. The Phase 2 prompt
   instructs Mary to read that file as her **starting set** for market research —
   vendor blogs, RSS feeds, podcasts, and YouTube channels organised by category.
   If the file is absent Mary falls back to open web search automatically.
   Each repo owns its own copy; add or remove entries via PR in that repo.

When we tune the prompt, the model, or the gotchas, we change one file in
this repo. Repos tracking `@main` pick up the change on their next scheduled
run; repos pinned to `@v1` pick it up only after the `v1` tag is updated and
then on their next scheduled run. The source list is repo-local and propagates
only within the repo that owns it.

#### Adopting in a new repo

1. Copy [`standards/workflows/feature-ideation.yml`](workflows/feature-ideation.yml)
   to `.github/workflows/feature-ideation.yml` in the target repo.
2. Replace the `project_context` value with a 3-5 sentence description of
   what the project is, who it serves, and the competitive landscape Mary
   should research. This is the **only** required edit.
3. (Optional) Copy [`standards/feature-ideation-sources.md`](feature-ideation-sources.md)
   to `.github/feature-ideation-sources.md` in the target repo and customise
   it for your project. Mary reads YOUR copy — not the central template — so
   each repo controls its own source list.
4. (Optional) Adjust the cron schedule, focus area choices, or pin to a
   tag instead of `@main` if you want change isolation.
5. Ensure GitHub Discussions is enabled with an "Ideas" category — see
   [Discussions Configuration](github-settings.md#discussions-configuration).
6. Confirm the org-level secret `CLAUDE_CODE_OAUTH_TOKEN` is accessible.

#### Critical gotchas (baked into the reusable workflow)

These were discovered during the TalkTerm pilot. They live in the reusable
workflow with inline warning comments — **do not remove them without
understanding why they exist:**

1. **`github_token: ${{ secrets.GITHUB_TOKEN }}` is passed explicitly.**
   The `claude-code-action` auto-generates its own GitHub App installation
   token (`claude[bot]`), which lacks the `discussions: write` scope.
   Without an explicit `github_token` input, every `createDiscussion` and
   `addDiscussionComment` mutation fails silently with `FORBIDDEN: Resource
   not accessible by integration` — the run reports success and produces
   no Discussions. Passing the workflow's `GITHUB_TOKEN` makes the job-level
   grant apply. Since #1389 that grant is read-only in the model job: the
   model records its mutations to a plan, and a separate `publish` job with
   no model validates the plan against the caller's `dry_run` and
   `target_discussion` and executes it.

2. **The `model` input defaults to the `opus` family.**
   The reusable workflow passes this via `--model ${{ inputs.model }}` to the
   Claude Code action, which then resolves the family to the current version ID.
   Opus is required for the depth the multi-skill pipeline expects; Sonnet runs
   cheaper but produces noticeably shallower adversarial passes. The `model`
   input is optional — callers may override it per the
   [operator override](agent-standards.md#operator-override)
   described in agent-standards.md, which is the canonical family-not-version
   rule this gotcha follows.

3. **`show_full_output: true` is NOT enabled.**
   It echoes raw tool results to public action logs, which can leak secrets.
   The reusable workflow intentionally omits it.

4. **The Phase 2-5 sequence is structural, not cosmetic.**
   Each phase explicitly switches the agent's mindset ("skill"), which is
   what produces *defensible* ideas instead of plausible ones. Keep this
   structure when tuning the prompt.

#### Reusable workflow inputs

| Input | Required | Default | Notes |
|-------|----------|---------|-------|
| `project_context` | yes | — | 3-5 sentence project description; the only required input |
| `focus_area` | no | `''` | Optional research focus, typically wired to `workflow_dispatch` input |
| `research_depth` | no | `'standard'` | `quick` / `standard` / `deep` |
| `model` | no | `'opus'` | Model family; override only for cost experiments — see gotcha #2 |
| `timeout_minutes` | no | `60` | Analyst job timeout (signal collection has its own short timeout) |

| Secret | Required | Notes |
|--------|----------|-------|
| `CLAUDE_CODE_OAUTH_TOKEN` | yes | Org-level secret, must be passed explicitly by the caller |

#### Reference implementation

[`combsmith/TalkTerm`](https://github.com/combsmith/TalkTerm/blob/main/.github/workflows/feature-ideation.yml)
is the pilot adopter. The TalkTerm workflow is the standard caller stub
with `project_context` set to a TalkTerm-specific paragraph — no other
customisation.

---

### 10. Idea → Initiative pipeline (`initiative-planner.yml`, `idea-triage.yml`, `idea-enhancer.yml`) — BMAD Method repos

**Condition:** BMAD Method-enabled repos that want approved ideas turned into
tracked initiatives (epic + story DAG) automatically. Builds on
[Feature Ideation](#9-feature-ideation-feature-ideationyml--bmad-method-repos) —
ideation produces ideas; this pipeline triages, enriches, and (on human approval)
plans them.

**Prerequisite:** Discussions enabled with an "Ideas" category, and the
`idea:approved` label present on the repo.

#### Architecture: thin caller stub → dispatch reusable → central planner

Unlike feature-ideation (which runs the analyst inline), the BMAD Scrum Master
planner and the vendored BMAD frameworks live **once** in
`combsmith/.github-private`. `claude-code-action` aborts on `discussion`
event contexts, so each stub's reusable **re-dispatches** the central
`workflow_dispatch` with the host repo passed as `target_repo`, rather than
planning inline. Three stub + reusable pairs, all pinned to their `<name>/stable`
channel:

| Stub (`standards/workflows/`) | Reusable (`.github/workflows/`) | Trigger → action |
|---|---|---|
| [`initiative-planner.yml`](workflows/initiative-planner.yml) | [`initiative-planner-reusable.yml`](../.github/workflows/initiative-planner-reusable.yml) | `discussion [labeled] idea:approved` (trusted actor) → central planner builds an **inert** epic + story DAG (`initiative`, **not** `initiative:auto`) in the host repo |
| [`idea-triage.yml`](workflows/idea-triage.yml) | [`idea-triage-reusable.yml`](../.github/workflows/idea-triage-reusable.yml) | weekly + dispatch → refresh the host repo's "Idea Promotion Queue" issue |
| [`idea-enhancer.yml`](workflows/idea-enhancer.yml) | [`idea-enhancer-reusable.yml`](../.github/workflows/idea-enhancer-reusable.yml) | new Ideas Discussion + weekly → enrich the host repo's un-enhanced ideas |
| [`initiative-driver.yml`](workflows/initiative-driver.yml) | _(none — direct `gh workflow run`)_ | `issues [closed, labeled] initiative:auto` + off-peak `schedule` → dispatches the central `initiative-driver` with `target_repo=<host>`; the central driver releases ready sub-issues of the host's `initiative:auto` epics to dev-lead |

Two human gates keep judgement with a maintainer: adding `idea:approved` to a
Discussion fires the planner; adding `initiative:auto` to the resulting epic
hands it to `initiative-driver` for auto-implementation.

#### Project-board funnel (hybrid)

Where a planner-created epic lands depends on the repo:

- **Consumer (fleet) repos** → the repo's **own** project board. Point the repo's
  [`add-to-project`](workflows/add-to-project.yml) at its repo-level project.
- **`combsmith/.github` and `combsmith/.github-private`** → the
  **org-level** project (`orgs/combsmith/projects/1`, "Initiatives").

#### Adopting in a new repo

1. Copy [`standards/workflows/initiative-planner.yml`](workflows/initiative-planner.yml)
   and [`standards/workflows/initiative-driver.yml`](workflows/initiative-driver.yml)
   to `.github/workflows/` (and, optionally,
   [`standards/workflows/idea-triage.yml`](workflows/idea-triage.yml) and
   [`standards/workflows/idea-enhancer.yml`](workflows/idea-enhancer.yml)) in the
   target repo. Copy **verbatim** — the templates carry the inline
   `# NOSONAR(githubactions:S7637)` and `# NOSONAR(githubactions:S7635)` markers,
   so a SonarCloud-gated repo needs **no** `sonar-project.properties` edits (see
   [SonarCloud Exemption: First-Party Reusable-Ref S7637](#sonarcloud-exemption-first-party-reusable-ref-s7637)
   and [First-Party `secrets: inherit` S7635](#sonarcloud-exemption-first-party-secrets-inherit-s7635)).
2. Ensure Discussions is enabled with an "Ideas" category, and **create the gate
   labels** the pipeline relies on. The driver's `initiative:auto` gate **cannot be
   armed if its label is missing** (the driver pilot hit exactly this — see #888),
   so create them all up front:

   ```bash
   gh label create "idea:approved"      -R <owner>/<repo> -c 0E8A16 -d "Approved ideas ready for planning" 2>/dev/null || true
   gh label create "initiative"         -R <owner>/<repo> -c 1D76DB -d "Tracked initiatives (epics)" 2>/dev/null || true
   gh label create "initiative:auto"    -R <owner>/<repo> -c 0E8A16 -d "Armed initiatives for auto-implementation" 2>/dev/null || true
   gh label create "dev-lead"           -R <owner>/<repo> -c 5319E7 -d "Issues assigned to the dev-lead agent" 2>/dev/null || true
   gh label create "dev-lead:hands-off" -R <owner>/<repo> -c FBCA04 -d "Exclude from dev-lead agent automation" 2>/dev/null || true
   gh label create "initiative:hold"    -R <owner>/<repo> -c FBCA04 -d "Initiatives on hold" 2>/dev/null || true
   ```

3. Confirm the org-level secret `GH_PAT_WORKFLOWS` is accessible **and its owner
   has write access to the target repo** (the central planner writes the epic +
   sub-issues cross-repo with that PAT).
4. Point `add-to-project` per the hybrid funnel above.
5. Approve an idea: add `idea:approved` to an Ideas Discussion. The central
   planner materializes an inert epic + story DAG in the repo; review it and add
   `initiative:auto` to the epic to begin auto-implementation.

The cross-repo trigger is watched by the central
`initiative-planner-canary.yml` and Fleet Monitor stub-drift checks, so a silent
regression (e.g. the [#655](https://github.com/combsmith/.github-private/issues/655)
stale-base revert class) surfaces on the first approval rather than going unnoticed.

---

## Scheduled Workflow Timing

**Origin.** This is the org-wide promotion of the repo-local "Scheduled
workflows" convention first established in
[`combsmith/.github-private`](https://github.com/combsmith/.github-private)
(epic `#722`, story `#726`), where it took that repo from a fleet-worst offender
to **0 minute-0 crons out of 20**. This section is the canonical, fleet-wide
statement of the rule; the `.github-private` repo-local section defers to it, and
so does every downstream repo. (Precedent: the same repo-local → org promotion
path the Cost-reporting section followed.)

### The standard

Every `schedule:` cron in a workflow MUST be offset **off the top of the hour**:

1. **No `0 * * * *`.** An hourly job pinned to minute 0 stacks the whole fleet's
   hourly load onto `:00`. If a job must run hourly, pick any other minute
   (`11 * * * *`, `37 * * * *`, …).
2. **No minute-0 starts at all.** The minute field of a `schedule:` cron MUST NOT
   be `0` — this applies to daily, weekly, and every-N-hours crons alike
   (`0 7 * * *`, `0 8 * * 1`, `0 */4 * * *` are all non-compliant). The top of
   the hour is GitHub's most contended slot; scheduled workflows there are the
   most likely to be **delayed or dropped** under load.
3. **Spread minutes across the hour.** Two workflows in the same repo MUST NOT
   share an identical cron expression. Choosing a distinct minute per workflow
   both de-collides them and smooths the repo's own load.
4. **Higher-frequency idempotent sweeps.** A safety-net sweep that only needs to
   run *eventually* (an every-N-hours reconciler, a chain-stall backstop) SHOULD
   use a coarse interval (`*/15`, `*/4h`) with a non-zero minute — never
   `0 * * * *`. Because these sweeps are idempotent, the exact minute is
   immaterial to correctness; picking a non-zero one keeps them off the
   contended slot at zero behavioural cost. Do **not** change a sweep's
   *frequency* to satisfy this rule — only its minute.

> **Change the minute field only.** When bringing an existing workflow into
> compliance, edit **only** the cron minute; never the hour, day-of-week, or
> frequency. Retiming *when* or *how often* a workflow runs changes its
> behaviour and is out of scope for a timing-compliance change.

### Picking the minute deterministically

Choose the offset by **hashing the workflow filename**, not by hand, so the CI
check and the chosen value always agree and a newly added workflow gets a
defensible, collision-resistant minute automatically. The canonical recipe lives
in [`scripts/lib/cron-timing.sh`](../scripts/lib/cron-timing.sh)
(`cron_offset_minute`): `cksum` of the basename, `% 59 + 1`, yielding a minute in
**1–59**. Distinct filenames hash to distinct minutes, which is what
de-collides workflows that previously shared a cron.

### CI enforcement

[`scripts/check-cron-timing.sh`](../scripts/check-cron-timing.sh) scans a repo's
`.github/workflows/*.yml`, fails on any cron whose minute field is `0`, and
prints the suggested replacement minute alongside a pointer to this section. It
is wired into this repo's `ci.yml` **Lint** job and its
`.dev-lead/scripts/dev-lead-lint.sh`, and is unit-tested by
[`test/scripts/cron-timing/`](../test/scripts/cron-timing). Downstream repos
adopting the check point it at their own `.github/workflows/` — the rule is the
same everywhere and defers to this section for its rationale.

> **Templates in `standards/workflows/` are deliberately not swept by this
> repo's check.** Retiming a template's cron changes what every consumer repo
> receives, i.e. downstream fan-out — tracked separately in
> [`combsmith/.github-private#726`](https://github.com/combsmith/.github-private/issues/726),
> not folded into a source-of-truth timing fix.

---

## Workflow Patterns by Tech Stack

### TypeScript / Node.js (npm)

```yaml
steps:
  - uses: actions/checkout@v4
  - uses: actions/setup-node@v4
    with:
      node-version: '24'       # or 'lts/*'
      cache: npm
  - run: npm ci
  - run: npm run check         # lint + format
  - run: npm run typecheck     # tsc --noEmit
  - run: npm test              # unit tests + coverage
```

**Repos using this pattern:** organizerbot, ContentTwin

### TypeScript / Node.js (pnpm)

```yaml
steps:
  - uses: actions/checkout@v4
  - uses: pnpm/action-setup@v4
  - uses: actions/setup-node@v4
    with:
      node-version: 24
      cache: pnpm
  - run: pnpm install --frozen-lockfile
  - run: pnpm run lint
  - run: pnpm run typecheck
  - run: pnpm run test
```

**Repos using this pattern:** broodly (TypeScript layer)

### Go

```yaml
steps:
  - uses: actions/checkout@v4
  - uses: actions/setup-go@v5
    with:
      go-version: 'stable'   # Or pin to specific version (e.g., '1.24') matching go.mod
      cache-dependency-path: apps/api/go.sum
  - run: go vet ./...
  - uses: golangci/golangci-lint-action@v6
  - run: go test ./... -race -coverprofile=coverage.out
```

**Repos using this pattern:** broodly (Go API)

### TypeScript + Electron (npm)

```yaml
strategy:
  matrix:
    os: [ubuntu-latest, macos-latest, windows-latest]
steps:
  - uses: actions/checkout@v4
  - uses: actions/setup-node@v4
    with:
      node-version: 24
      cache: npm
  - run: npm ci
  - run: npm run typecheck
  - run: npm run lint
  - run: npm run format:check
  - run: npm test
  - run: npm run test:coverage
```

**Additional jobs for Electron:**

- Mutation testing (`npm run test:mutate`) — `continue-on-error: true`
- E2E tests via Playwright (`npx playwright test`) on macOS — `continue-on-error: true`

**Repos using this pattern:** TalkTerm

### Python

```yaml
steps:
  - uses: actions/checkout@v4
  - uses: actions/setup-python@v5
    with:
      python-version: '3.x'
  # Project-specific: pip install, pytest, etc.
```

**Repos using this pattern:** _(none currently)_

---

## Action Pinning Policy

All GitHub Actions MUST be pinned to a specific commit SHA, not a tag or branch.

```yaml
# CORRECT — pinned to SHA
- uses: actions/checkout@de0fac2e4500dabe0009e67214ff5f5447ce83dd # v6.0.2

# WRONG — mutable tag
- uses: actions/checkout@v4
```

**Rationale:** SHA pinning prevents supply-chain attacks where a tag is
force-pushed to a malicious commit. The comment after the SHA documents the
version for human readability.

Dependabot keeps pinned SHAs up to date via the `github-actions` ecosystem
entry in `dependabot.yml`.

### Looking Up the Correct SHA

> **Never guess or fabricate a SHA.** A SHA that doesn't exist in the upstream
> repo will fail at runtime — and worse, may "pass CI" if the job that uses it
> is conditionally skipped, leaving a latent failure waiting to bite the next
> developer.

Use the GitHub API to resolve a tag or branch to its current commit SHA:

```bash
# For a tag (e.g., v6.0.2)
gh api repos/actions/checkout/git/refs/tags/v6.0.2 --jq '.object.sha'

# For a branch (e.g., stable)
gh api repos/dtolnay/rust-toolchain/branches/stable --jq '.commit.sha'

# Verify a SHA exists in the upstream repo before pinning
gh api repos/actions/checkout/commits/de0fac2e4500dabe0009e67214ff5f5447ce83dd --jq '.sha'
```

**If the lookup fails or the network is unavailable, do not pin.** Leave the
action with its tag reference and document the blocker in the PR body so a
human can complete the fix. A correct unpinned reference is better than an
incorrect pinned one.

> **Note on examples in this document:** The "Workflow Patterns by Tech Stack"
> section uses tag references (e.g., `@v4`) for readability since those are
> illustrative patterns, not copy-paste templates. The "Required Workflows"
> section above uses SHA-pinned references where possible. When copying any
> example to a repository, always look up the current SHA for each action and
> pin to it with a version comment.

### Exception: Internal Reusable Workflow References

Calls to first-party `combsmith/*` reusable workflows are **exempt from
SHA-pinning** — they are refs to workflows the org owns, not third-party
actions. Per [Reusable workflow versioning](#reusable-workflow-versioning--the-stable-channel),
pin them to the reusable's moving `stable` channel tag (a reusable still being
migrated keeps its current canonical tag in the interim). Never `@main`, never a
SHA.

```yaml
# CORRECT — pin a reusable workflow to its moving `stable` channel tag (pin once)
uses: combsmith/<repo>/.github/workflows/<name>-reusable.yml@<name>/stable

# WRONG — a branch ref has no version boundary; a bad commit is instantly live for all callers
uses: combsmith/<repo>/.github/workflows/<name>-reusable.yml@main

# WRONG — do not SHA-pin first-party reusable workflow refs (and a frozen pin needs a per-caller edit to roll out)
uses: combsmith/<repo>/.github/workflows/<name>-reusable.yml@ee22b427cbce9ecadcf2b436acb57c3adf0cb63d
```

**Why:** Pinning the `uses:` line in a Tier 1 caller stub creates a diff from
the default branch. Anthropic's OIDC token endpoint validates that the
workflow file on a PR branch is identical to the default branch — any diff
causes `401 Workflow validation failed` and the agent cannot run on that PR.

The canonical tags (e.g. `@v1`, `@v2`) on `combsmith/.github` are managed
deliberately (bumped only on backward-compatible releases) and are not subject
to tag-force-push risk because the org controls the tag. **Do not open
compliance PRs to pin these references.**

> **SonarCloud agrees via a scoped exemption, not a blanket disable.**
> SonarCloud's external `githubactions:S7637` gate doesn't know about this
> exemption, so each SonarCloud-gated repo suppresses S7637 *only on the
> first-party caller-stub files* — see
> [SonarCloud Exemption: First-Party Reusable-Ref S7637](#sonarcloud-exemption-first-party-reusable-ref-s7637).
> Third-party actions stay SHA-pinned.

---

## Permissions Policy

All workflows MUST follow the principle of least privilege:

```yaml
# Multi-job workflows: reset at top, set per-job
permissions: {}

jobs:
  my-job:
    permissions:
      contents: read          # Only what this job needs
```

For single-job workflows, top-level least-privilege permissions are acceptable
(e.g., `permissions: contents: read`) since there is only one job to scope.

**Common permission sets:**

| Workflow | Permissions |
|----------|------------|
| CI (build/test) | `contents: read` |
| SonarCloud | `contents: read`, `pull-requests: read` |
| Claude Code | `contents: write`, `id-token: write`, `pull-requests: write`, `issues: write`, `actions: read`, `checks: read` |
| Dependabot auto-merge | `contents: read`, `pull-requests: read` (+ app token for merge) |

> **CodeQL is not in this table** because it is configured via GitHub
> default setup, not a workflow file. GitHub manages the analyzer's
> permissions internally; no `permissions:` block exists to audit. The
> exception is a repo approved for advanced setup, whose `codeql.yml` sets
> `permissions: {}` at top level and `contents: read` + `security-events: write`
> on the analysis job. See [§2 CodeQL Analysis](#2-codeql-analysis-github-managed-default-setup).
>
> **Note on admin operations from Claude Code:** GitHub Actions does **not**
> expose an `administration` permission scope. The valid set is documented at
> [docs.github.com](https://docs.github.com/en/actions/using-jobs/assigning-permissions-to-jobs).
> Admin-level operations the `claude-issue` job needs — creating repository
> rulesets, enabling Discussions, modifying repo settings — must be performed
> with a token that already carries the right scope. The reusable workflow
> passes `GH_PAT_WORKFLOWS` to `claude-code-action` for exactly this reason:
> as long as that org-level secret is a classic PAT with `repo` scope (which
> includes admin capability for the authenticated user's repos) or a
> fine-grained PAT with `Administration: Read and write`, admin calls
> succeed. Granting a non-existent workflow permission has no effect and
> will fail `actionlint`.

---

## Organization-Level Secrets for Standard CI

All secrets required by the standard CI workflows are configured at the
**organization level** and inherited by all repos automatically:

| Secret | Purpose |
|--------|---------|
| `CLAUDE_CODE_OAUTH_TOKEN` | Claude Code Action authentication |
| `SONAR_TOKEN` | SonarCloud analysis authentication |
| `GITLEAKS_LICENSE` | Gitleaks secret scanning (organization repositories only) |
| `APP_ID` | GitHub App ID for Dependabot auto-merge |
| `APP_PRIVATE_KEY` | GitHub App private key for Dependabot auto-merge |

New repositories inherit these secrets with no additional configuration.
Repos with infrastructure beyond standard CI (e.g., GCP deployment) may
require additional repo-specific secrets.

---

## CI Job Naming Convention

CI job names become the GitHub status check names that branch protection
references. Use consistent, descriptive names:

| Pattern | Example | Notes |
|---------|---------|-------|
| Language / tool name | `TypeScript`, `Go`, `SonarCloud` | For multi-language repos |
| `build-and-test` | `build-and-test` | For single-language repos |
| `CodeQL` | `CodeQL` | Default-setup CodeQL — single context regardless of language count. Repos approved for advanced setup produce the same context from a final job named `CodeQL` in their `codeql.yml`. |
| `Analyze (actions)` | `Analyze (actions)` | Manual `codeql.yml` with `jobs.analyze.name: Analyze` — the language is appended in parentheses by `codeql-action`. Use `Analyze ({language})` (e.g. `Analyze (javascript-typescript)`) in required-check configs for repos with a per-repo `codeql.yml`. |
| `claude` | `claude` | Claude Code Action |

These names are referenced in branch protection required status checks.
Changing a job name requires updating the branch protection configuration.

> **Default vs manual CodeQL check names:** repos using GitHub-managed default
> setup (the org standard — see [§2](#2-codeql-analysis-github-managed-default-setup))
> produce a single `CodeQL` check. Repos with a hand-authored `codeql.yml` produce
> one `Analyze ({language})` check per language. If a ruleset was configured with
> `Analyze` (no language suffix), it will never be satisfied — use the language-qualified
> name that actually appears in the PR check list. The approved advanced-setup
> repos ([§2](#2-codeql-analysis-github-managed-default-setup)) add a job named
> `CodeQL` that depends on every `Analyze ({language})` job, so their required
> context stays the single `CodeQL`.

---

## Org-Level Workflows

The [`.github` repository](https://github.com/combsmith/.github) contains
org-level workflows that run across all repositories:

### OpenSSF Scorecard (`org-scorecard.yml`)

- **Schedule:** Weekly (Monday 09:06 UTC — offset off the top of the hour per [Scheduled Workflow Timing](#scheduled-workflow-timing))
- **Purpose:** Security posture scoring for all public repos
- **Token Requirements (`ORG_SCORECARD_TOKEN`):** Must be a Fine-Grained Personal Access
  Token with **Repository access** set to "All repositories" (or specific audit targets).
  It requires **Administration: Read-only**, **Metadata: Read-only**, **Contents: Read-only**,
  and **Issues: Read and write**. Additionally, it requires **Organization: Metadata (Read-only)**
  to list repositories in the organization.
- **Behavior:** Creates/updates GitHub Issues with findings, auto-closes resolved findings
- **Skip list:** CII-Best-Practices, Contributors, Fuzzing, Maintained, Packaging, Signed-Releases
- **Pinned-Dependencies — first-party exemption:** Our first-party reusable refs
  deliberately use moving channel tags (see [Action Pinning Policy](#action-pinning-policy)),
  so Scorecard permanently docks `Pinned-Dependencies` and that finding can never
  reach 10/10. Third-party **action** pinning is already enforced by
  `check_action_pinning` in `scripts/compliance-audit.sh` (which exempts first-party),
  so an Actions-only Pinned-Dependencies finding is fully covered elsewhere and is
  suppressed (no issue) rather than looping forever. A finding is **still raised**
  when it includes a non-Actions gap (container image / pip / npm / go) that nothing
  else tracks — the suppression keys off Scorecard's per-detail dependency type.
  Because of that, the CLI **must** run with `--show-details`: without it the JSON
  `.checks[].details` array is `null`, no detail is recognised, and the exemption
  (correctly) errs toward keeping the issue — i.e. it never fires at all.
- **Issue titles track the score:** an issue is created as `Scorecard: <Check> (<N>/10)`
  and the `(<N>/10)` suffix is refreshed on each weekly update when the score moves;
  the score-free prefix `Scorecard: <Check>` is the issue's identity across runs.
- **Decision helpers:** the exemption and title logic live in
  `scripts/lib/scorecard-triage.sh` (pure, no network) and are gated by
  `test/scripts/scorecard/` via `scorecard-tests.yml` on any PR touching the workflow.

### CodeQL Audit (`codeql-audit.yml`)

- **Schedule:** Weekly, Wednesday 17:02 UTC — between the Tuesday SonarCloud
  audit and the Friday compliance audit, so no two audits file into the same
  repos or wake dev-lead on the same day. Minute from `cron_offset_minute`.
- **Purpose:** Turns open **CodeQL** code-scanning alerts into work. The
  `code_scanning` ruleset rule only *blocks* a merge at `medium_or_higher`;
  alerts already on the default branch need an owner, and this gives them one.
- **Source:** `GET repos/{owner}/{repo}/code-scanning/alerts?state=open&tool_name=CodeQL`
  (paginated) for every non-archived org repo. `tool_name=CodeQL` keeps
  Scorecard's SARIF uploads out — those belong to `org-scorecard.yml`.
- **One issue per (repo × language family)**, titled `CodeQL: <family>` (e.g.
  `CodeQL: JavaScript/TypeScript alerts`) and keyed by a hidden
  `<!-- codeql-audit:key=<repo>/<family> -->` body marker. Labels: `codeql-audit`
  (marker), `dev-lead`, `priority:<level>`, and `security` when any alert in the
  group is a security alert. Re-runs refresh the body, comment, and re-trigger
  dev-lead via `scripts/lib/dev-lead-retrigger.sh`; a group with no open alerts
  is closed automatically.
- **No alert locations in issues.** Issues in public repos are public, while
  code-scanning alerts are visible only to people with write access. Issue
  bodies therefore list rule ids, severities and counts, linking to the
  access-gated code-scanning pages, and never list a file or line.
- **Priority** uses the shared scale the SonarCloud audit uses, from the
  group's worst alert (`security_severity_level`, else the rule severity):

  | CodeQL severity | Label |
  |---|---|
  | `critical` | `priority:blocker` |
  | `high` | `priority:critical` |
  | `medium`, rule `error` | `priority:major` |
  | `low`, rule `warning` | `priority:minor` |
  | rule `note` | `priority:info` |

- **Suppressed, never filed** (counted in the run summary instead), so the
  audits never file the same problem twice and dev-lead is never sent against
  policy:

  | Rule | Why |
  |---|---|
  | `actions/unpinned-tag` on a `combsmith/*` ref | First-party channel-tag refs are exempt from SHA-pinning ([Exception: Internal Reusable Workflow References](#exception-internal-reusable-workflow-references)) |
  | `actions/unpinned-tag` on any other ref in `.github/workflows/` | Filed by the compliance audit as `Compliance: unpinned-actions-<wf>`. That check reads only `.github/workflows/`, so alerts in composite `action.yml` files are **not** suppressed and are filed here |
  | `actions/missing-workflow-permissions` in a non-reusable workflow under `.github/workflows/` | Filed by the compliance audit as `Compliance: missing-permissions-<wf>`. That check skips `*-reusable.yml`, so alerts in reusable workflows are **not** suppressed and are filed here |

  The SonarCloud audit reads SonarCloud, not code scanning, and uses its own
  marker label, title prefix and body key, so the two never adopt or close each
  other's issues.
- **Fail closed:** a repo whose alerts cannot be read (other than GitHub's
  `no analysis found`, which means zero alerts) is reported as inconclusive,
  its issues are left untouched, and the run fails after writing the summary.
- **Dispatch inputs:** `target_repo` (one repo) and `dry_run` (scan and report,
  no issue writes).
- **Token (`ORG_SCORECARD_TOKEN`):** additionally needs **Code scanning alerts:
  Read-only** on every repo. Its repository access must be **All repositories**:
  the audit lists repos with that token (paginated, no cap), and a repo the token
  cannot see is never listed, so it cannot be reported as skipped.
- **Code and tests:** `scripts/codeql-audit.sh`; pure helpers gated by
  `test/scripts/codeql-audit/` via `codeql-audit-tests.yml`.

### CodeRabbit Audit (`coderabbit-audit.yml`)

- **Schedule:** Weekly, Thursday 17:01 UTC — between the Wednesday CodeQL audit
  and the Friday compliance audit. Minute from `cron_offset_minute`.
- **Purpose:** Gives CodeRabbit Deep Scan findings an owner. They reach neither
  the SonarCloud nor the CodeQL audit otherwise.
- **Source:** `GET https://api.coderabbit.ai/v1/security/scans/code?format=sarif&state=all`
  ([API reference](https://docs.coderabbit.ai/api-reference/security-scans-code-list)).
  SARIF because the paginated JSON format has no `findingFingerprint`; `state=all`
  because closing an issue requires an explicit `fixed` or `dismissed`. The API
  only reads results. Deep Scans run on the schedule set per repo in CodeRabbit
  (**Security > Repositories**), are usage-billed, and should finish before Thursday.
- **One issue per finding**, titled `CodeRabbit Deep Scan: finding <fingerprint prefix>`
  and keyed org-wide by a hidden `<!-- coderabbit-audit:key=<findingFingerprint> -->`
  body marker. Labels: `coderabbit-audit` (marker), `needs-verification`, `security`,
  and `priority:<level>`. Every severity is filed by default; findings below `MIN_SEVERITY`
  (default `low`) would be counted in the summary instead.
- **No finding detail in public output.** Every org repo is public, so issues,
  workflow logs, the step summary and the artifact are public, and these findings
  can describe exploit chains. Only the fingerprint, finding id, severity, state and
  repo names are written. Description, category, CWE, subsystem, path, line and call
  stack stay in CodeRabbit (**Security > Findings**), and the artifact is the
  counts-only summary.
- **Never `dev-lead`.** Findings are unverified LLM output, and the API exposes no
  verification result to gate on. A person confirms the finding, removes
  `needs-verification`, and adds `dev-lead` if an agent should fix it. Re-runs
  change neither label. Fixes must keep exploit detail out of the PR and commit
  message too.
- **Routing:** an issue is filed in the repo that owns the code. A finding located
  in a caller stub (under `.github/workflows/`, no `steps:`, calling one org repo's
  reusable workflow) goes to that repo, because a stub has no code of its own. All
  other findings stay with the scanned repo, including a stub calling two org repos.
  The stub is read at the scanned revision. Call-stack frames are not used:
  CodeRabbit guarantees neither their order nor their format. An issue that already
  exists stays where it is if the route later changes.
- **Priority** uses the shared scale of the other audits:

  | Deep Scan severity | Label |
  |---|---|
  | `critical` | `priority:blocker` |
  | `high` | `priority:critical` |
  | `medium`, or any unrecognized value | `priority:major` |
  | `low` | `priority:minor` |

- **Closing:** an issue closes only when the export reports its finding as `fixed` or
  `dismissed`. A finding absent from the export leaves its issue open and is counted
  in the full-org summary (targeted `target_repo` runs leave them open but report
  zero, because they cover one repo), because a partial-coverage scan omits findings
  it did not reach. To
  reject a finding, use **Dismiss finding** in CodeRabbit: an issue closed only on
  GitHub is filed again on the next run.
- **Fail closed:** a failed read, an export without the expected fingerprint, finding
  id, state or repo id, an unreadable stub, or an unlistable repo fails the run with
  no issue writes. API error bodies are never logged.
- **Dispatch inputs:** `target_repo` (one repo) and `dry_run` (read and report, no
  issue writes).
- **Tokens:** `CODERABBIT_API_KEY` is a repository secret on `combsmith/.github`, a
  non-agentic CodeRabbit API key with the `security:read` permission.
  `ORG_SCORECARD_TOKEN` needs no permissions beyond those
  [OpenSSF Scorecard](#openssf-scorecard-org-scorecardyml) already requires.
- **Code and tests:** `scripts/coderabbit-audit.sh`; helpers and stubbed end-to-end
  runs gated by `test/scripts/coderabbit-audit/` via `coderabbit-audit-tests.yml`.

---

## CI Auto-Fix Pattern

Some repositories implement automatic formatting fixes on PRs:

```yaml
autofix:
  needs: build-and-test
  if: >
    github.event_name == 'pull_request' &&
    github.event.pull_request.head.repo.full_name == github.repository
  runs-on: ubuntu-latest
  permissions:
    contents: write
  steps:
    - uses: actions/checkout@de0fac2e4500dabe0009e67214ff5f5447ce83dd # v6.0.2
      with:
        ref: ${{ github.event.pull_request.head.ref }}
    - run: npm run format && npm run lint -- --fix
    - name: Commit fixes
      run: |
        if ! git diff --quiet; then
          git config user.name "github-actions[bot]"
          git config user.email "github-actions[bot]@users.noreply.github.com"
          git add -A
          git commit -m "chore(ci): apply prettier/eslint auto-fixes"
          git push
        fi
```

**Repos using this pattern:** organizerbot

> **Note:** Auto-fix only runs on same-repo PRs (not forks) since it needs
> write access to the PR branch.

---

## Applying CI to a New Repository

New repos are created from `combsmith/repo-template`, which already ships every standard
workflow stub (`ci.yml`, `sonarcloud.yml`, `dev-lead.yml`, `dependabot-automerge.yml`,
`dependency-audit.yml`, `agent-shield.yml`, `copilot-setup-steps.yml`, and the rest) plus a
`BOOTSTRAP.md` runbook for the per-stack picks (Dependabot stack, `ci.yml` stages); the
three-step path is in [AGENTS.md → Creating a new repository](../AGENTS.md#creating-a-new-repository).
The manual checklist that used to live here is superseded by the template and
`scripts/bootstrap-new-repo.sh`; ongoing updates to an existing repo still flow through the
PR-based standards sync (`deploy-standard-workflows.sh`), not by re-templating.

Still unique to this document:

1. **CodeQL: a new repo from `repo-template` joins the advanced list.** The template carries
   the org CodeQL stub, so `bootstrap-new-repo.sh` (`step_codeql_stub`, #1701) opens a PR here
   adding the repo to the advanced list and the exception table in
   [§2](#2-codeql-analysis-github-managed-default-setup), checks that the repo's attached
   code-security configuration allows advanced setup, and switches its default setup off. `--codeql default` is retired and rejected (#1795): default setup cannot satisfy the required
   `CodeQL` check (#1793). The path is in
   [new-repo-validation.md](../docs/bootstrap/new-repo-validation.md#codeql-the-stub-is-the-only-path-1701-1795).
2. **Verify check names before requiring them.** The `code-quality` ruleset requires checks
   by name; after the first `ci.yml` run, confirm the job names match what the ruleset
   requires (see [GitHub Settings](github-settings.md#applying-to-a-new-repository)).

---

## Current Repository CI Status

> **Dated snapshot.** The per-repo findings in this section (the table, the numbered
> gaps that name a repo, and the SonarCloud version row) date from April–May 2026 and are
> not kept current. Repo names are updated on rename; the findings are not. Check the
> repo itself, or the weekly compliance audit, for its present state.

All five check categories are **required on every repository** (see
[GitHub Settings — code-quality ruleset](github-settings.md#code-quality--required-checks-ruleset-all-repositories)).
The specific ecosystems configured in each check depend on the repo's stack.

The **CodeQL** column reflects the [§2](#2-codeql-analysis-org-reusable-workflow)
standard: compliant means `codeql.yml` present and default setup
`not-configured`. A repo on default setup alone cannot merge (#1795).

| Repository | CI | CodeQL† | SonarCloud | Claude | Coverage | Dep Auto-merge | Dep Audit | Dependabot Config | Copilot Setup |
|------------|:--:|:------:|:----------:|:------:|:--------:|:--------------:|:---------:|:-----------------:|:-------------:|
| **broodly** | Yes | Pending | Yes | Yes | Yes | Yes | Yes | Yes | — |
| **markets** | — | Pending | Yes | Yes | — | Yes | Yes | Partial | — |
| **organizerbot** | Yes | Pending | Yes | Yes | Yes | Yes (older) | — | Non-standard | — |
| **TalkTerm** | Yes | Pending | — | — | Yes | — | — | — | — |
| **ContentTwin** | — | Pending | Yes | — | — | — | — | — | — |
| **bmad-bgreat-suite** | — | Pending | — | — | — | — | — | — | — |

† **CodeQL** values are listed as `Pending` in this historical snapshot. The
weekly compliance audit reports the live state: `codeql-stub-missing` is an
error on any unlisted (pending) repo without the stub, and
`codeql-advanced-workflow-missing` is the error for a listed cut-over repo
without `codeql.yml`. Either way the repo cannot merge (#1795).

### Gaps to Address

Every `—` in the table above is a gap that must be remediated. Priority order:

1. **bmad-bgreat-suite:** Missing all CI workflows — needs full onboarding
2. **ContentTwin:** Missing CI, Claude, Coverage, Dependabot — 4 of 8 categories missing
3. **TalkTerm:** Missing SonarCloud, Claude, Dependabot — 3 of 8 categories missing
4. **markets:** Missing CI pipeline and Coverage; Dependabot config only covers `github-actions` (missing `npm` ecosystem)
5. **organizerbot:** Missing dependency audit; Dependabot npm `limit:10` (should be `0` per policy); auto-merge uses older `--admin` bypass pattern
6. **All repos except those approved for advanced setup ([§2](#2-codeql-analysis-github-managed-default-setup)):**
   Keep a CodeQL GitHub Actions workflow (`codeql.yml`): default setup cannot satisfy the required `CodeQL` check (#1793)
7. **All repos:** Add `copilot-setup-steps.yml` — copy from [`standards/workflows/`](workflows/copilot-setup-steps.yml), uncomment the matching stack block, and merge to `main`

### Version Inconsistencies

All repos MUST align to the latest version of each action:

| Action | Target Version | Repos Needing Update |
|--------|---------------|---------------------|
| **SonarCloud action** | v7.0.0 | ContentTwin, organizerbot (currently v6) |
| **Claude Code Action** | v1.0.123 (`51ea8ea7`) | All repos should use the same pinned SHA |

> **`github/codeql-action` is no longer pinned per repo** because the
> standard no longer ships a `codeql.yml` workflow. GitHub manages the
> analyzer version internally for default-setup repos. The repos approved for
> advanced setup pin it by SHA in their own `codeql.yml`, kept current by
> Dependabot like any other action.

---

## Dev-Lead Agent

The dev-lead agent is a reactive, write-enabled automation that keeps pull requests in a clean, approvable, and mergeable state.
It responds to CI failures, bot reviews, human `@mentions`, and labeled issues.

### Concurrency, pinning, and the permission contract

The dev-lead stub is a **Tier-1 caller** ([Centralization tiers](#centralization-tiers)):
it is **full-file identical across every adopting repo, modulo the tier channel
pin** on its `uses:` ref and matching `agent_ref` (`@dev-lead/stable`, or a
canary-ring tag — see
[Reusable workflow versioning](#reusable-workflow-versioning--the-stable-channel)).
Its **`on:`, `permissions:`, and `concurrency:` surface is _not_
repo-adjustable**: editing a trigger, permission scope, or concurrency block on a
PR branch is drift, not a repo-specific liberty. Behavior changes go through the
reusable (or a standards PR that updates the template), promoted by moving the
channel tag centrally — never by editing this caller.

Three things are deliberately **not** tuned in the caller stub — they are owned
centrally so they cannot drift per repo:

- **Concurrency.** The stub carries **no `concurrency:` block**. Concurrency is
  centralized in `dev-lead-reusable.yml` with per-issue / per-PR / ci-relay
  lanes (`dev-lead-issue-<n>`, `dev-lead-pr-<n>`, `dev-lead-ci-relay-<sha>`,
  `cancel-in-progress: false`). This keeps a labeled-issue pickup from being
  cancelled by unrelated PR follow-up traffic — per-stub concurrency previously
  drifted into three incompatible variants and starved issue pickups
  (combsmith/.github#402). Running lanes in parallel is safe because the
  agent checks out PR branches in an isolated worktree (combsmith/.github-private#448).
- **Pin.** The stub pins the reusable's moving `stable` channel tag —
  `combsmith/.github-private/.github/workflows/dev-lead-reusable.yml@dev-lead/stable`
  — and passes `with: { agent_ref: dev-lead/stable }` so dev-lead's own
  scripts/prompts checkout runs at the same pinned channel (it defaults to `main`
  when omitted). This is the org reusable-workflow versioning standard; see
  [Reusable workflow versioning](#reusable-workflow-versioning--the-stable-channel)
  for the policy, benefits, and release process.
- **Permissions.** The stub's `jobs.dev-lead.permissions` must grant the **full
  set that the reusable requests**:

  ```yaml
  permissions:
    contents: write
    pull-requests: write
    issues: write
    actions: read
    checks: read
    statuses: read
  ```

  A reusable workflow can only use permissions its caller grants; if the
  reusable requests a scope the stub lacks, **every consumer fails at startup**
  (`startup_failure`, with no runtime error). When the reusable needs a new
  scope, add it to the template **and** every shim *before* the reusable
  requests it — the `caller-permissions` CI guard in `.github-private` enforces
  that ordering.

To exclude a specific PR or issue from the agent — e.g. a PR that edits the
dev-lead workflow itself, so the agent doesn't pile commits onto its own infra
change — add the **`dev-lead:hands-off`** label; the classifier then skips every
event on it.

### Failed issue implementations: visibility & bounded auto-retry

When a labeled-issue implementation fails at the engine step **before a PR
exists** (e.g. a transient timeout — `124` — or a one-off engine error), the
agent no longer fails silently (combsmith/.github-private#781):

- The failure is classified (`rate-limited` / `missing-binary` / `engine-error`)
  and surfaced **on the issue** with the cause, a run deep-link, and a redacted
  tail of the session output — plus a machine-readable marker
  `<!-- dev-lead-issue <N> status=<failed|rate-limited> attempt=<K> … -->`.
- The scheduled `dev-lead-retry` cron scans open `dev-lead`-labeled issues for
  that marker and re-dispatches a **`dev-lead-issue-retry`** `repository_dispatch`
  (honouring any rate-limit `reset=` window), up to **3 attempts**. A consumer's
  caller stub must therefore list `dev-lead-issue-retry` in
  `on.repository_dispatch.types` (the template does — see [Adopting](#adopting-the-dev-lead-agent)).
- After 3 attempts — or immediately for a deterministic `missing-binary` infra
  failure — the agent labels the issue **`dev-lead:needs-human`** and stops
  retrying it. The cron skips any issue carrying that label. Remove the label
  (and re-apply `dev-lead`) to re-engage.

The cron's three `repository_dispatch` retry types — `dev-lead-ci-failure`,
`dev-lead-reviews-retry`, and `dev-lead-issue-retry` — are all centrally owned in
`dev-lead-reusable.yml` (issue retries route to the issue lane via
`client_payload.issue_number`).

### Adopting the Dev-Lead Agent

1. Copy `standards/workflows/dev-lead.yml` verbatim to `.github/workflows/dev-lead.yml` in your repo.
2. Set `CLAUDE_CODE_OAUTH_TOKEN` as an org or repo secret (required).
3. Set `GH_PAT_WORKFLOWS` — a PAT with read access to `combsmith/.github-private` — as an org or repo secret (required for cross-repo script access).
4. Optionally set `vars.DEV_LEAD_ENGINE` to `claude` (default), `gemini`, or `copilot`.
5. Optionally set `vars.DEV_LEAD_DRY_RUN=true` during the initial rollout period.
6. **If the repo is SonarCloud-gated**, the S7637 exemption is already baked
   into the stub: `dev-lead.yml`'s `uses:` line carries the inline
   `# NOSONAR(githubactions:S7637)` marker, so copying the template verbatim
   (step 1) is all that is required. `dev-lead.yml` is a first-party
   reusable-ref caller stub pinned to a moving channel tag — `@dev-lead/stable`,
   or a canary-ring tag (`@dev-lead/ring0` | `@dev-lead/ring1` | `@dev-lead/next`)
   under the [canary-rings rollout](#reusable-workflow-versioning--the-stable-channel).
   That mutable ref is intentionally **not** SHA-pinned, so without the marker
   SonarCloud's `githubactions:S7637` would flag it at HIGH severity, drive
   `new_security_rating` to **C**, and fail the Quality Gate — failing the
   required `SonarCloud` check (the scan waits for the gate on pull requests,
   and the code-scanning `SonarCloud` check also fails on the new alert). The inline marker suppresses S7637 on exactly
   that line and travels with the file. **No `sonar-project.properties` entry is
   needed.** (The legacy per-file `s7637_devlead` criterion keyed to
   `**/dev-lead.yml` still works and is accepted during the transition, but is
   optional once the stub carries the marker.) See
   [SonarCloud Exemption: First-Party Reusable-Ref S7637](#sonarcloud-exemption-first-party-reusable-ref-s7637);
   `check_sonar_s7637_exemption` files `sonar-s7637-exemption-missing` only when
   a repo has neither the inline marker nor the legacy entry.

### Required secrets

| Secret | Required | Purpose |
|--------|----------|---------|
| `CLAUDE_CODE_OAUTH_TOKEN` | Yes | Primary LLM engine |
| `GH_PAT_WORKFLOWS` | Yes (cross-repo) | Read access to `.github-private` scripts; push workflow files |
| `GOOGLE_API_KEY` | No | Gemini engine fallback |
| `GH_PAT` | No | Copilot engine — **must be a fine-grained PAT.** Classic tokens (`ghp_…`) are rejected at runtime |

### Failure-mode runbook

When Fleet Monitor flags a `dev-lead.yml` stub as DEGRADED (failure rate > 10%),
the fix is almost never in the stub itself — the stub is a Tier-1 caller and
the centralized contract makes it byte-equivalent across repos. Match the
failed-run log line against the table below and act in the indicated repo.

| Log signature in failing run | Root cause | Where to fix |
|------------------------------|-----------|--------------|
| `Process completed with exit code 124` after a long-running `dispatch` step | Engine call timed out inside the reusable (per-tier `timeout`). For a **labeled-issue** run this now posts a cause-bearing marker and is auto-retried up to 3× before escalating to `dev-lead:needs-human` (see [Failed issue implementations](#failed-issue-implementations-visibility--bounded-auto-retry)) | `combsmith/.github-private` — engine timeout / step-level `timeout-minutes` in `dev-lead-reusable.yml` |
| `_ApiError ... code:429 ... Resource has been exhausted` / `RetryableQuotaError` | `GOOGLE_API_KEY` project is out of quota or prepayment credits | Google AI Studio billing for the project backing `GOOGLE_API_KEY`; until refilled, the Gemini step of the engine-fallback cascade will keep failing |
| `Error: Classic Personal Access Tokens (ghp_) are not supported by Copilot` | `GH_PAT` is a Classic PAT and the engine cascade fell through to Copilot | Rotate `GH_PAT` to a fine-grained PAT at the org-secret level |
| `startup_failure` with no step logs | Stub is missing a permission the reusable now requests | Update **the template** in `standards/workflows/dev-lead.yml` and every adopting stub *before* the reusable starts requesting the scope (see [Concurrency, pinning, and the permission contract](#concurrency-pinning-and-the-permission-contract)) |

High cancellation counts on the run history are expected and not a defect:
the reusable uses per-issue / per-PR / ci-relay lanes with
`cancel-in-progress: false`, so queued events that another lane preempts still
register as cancelled runs in the metrics window.

When triage points at the reusable or an external secret, **close the Fleet
Monitor issue with a comment linking to the upstream fix** rather than editing
the stub — local edits to a Tier-1 stub are drift.

### Migration from `claude.yml`

The dev-lead agent supersedes `claude.yml`. Migration steps:

1. Add `dev-lead.yml` (from this standard).
2. Run both in parallel for at least 2 weeks (shadow period).
3. Confirm no regressions via the Actions run history.
4. Delete `claude.yml`.

See tracking issue combsmith/.github-private#180 for the shadow period status of `.github-private` itself.

### Key differences from `claude.yml`

| Feature | `claude.yml` | `dev-lead.yml` |
|---------|-------------|----------------|
| OIDC byte-for-byte constraint | Yes | No |
| Engine-agnostic | No (Claude only) | Yes (claude/gemini/copilot) |
| Dry-run mode | No | Yes (`vars.DEV_LEAD_DRY_RUN`) |
| Anti-loop guard | No | Yes |
| Idempotency markers | No | Yes (SHA-based) |
| CI relay deduplication | No | Yes |
