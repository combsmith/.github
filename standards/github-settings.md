# GitHub Repository Settings Standards

Standard configurations for all repositories in the **combsmith** organization.
These settings are enforced via the GitHub UI, API, and repository rulesets.

---

## Organization-Level Settings

| Setting | Value | Notes |
|---------|-------|-------|
| **Default repository permission** | `read` | Least privilege; grant write/admin via teams |
| **Organization profile** | `combsmith` | Public org (free plan) |
| **Default branch name** | `main` | Org-wide default for new repos |
| **Members can create repos** | Yes (public + private) | |
| **Two-factor requirement** | **Required** | All org members must have 2FA enabled |

---

## Repository Settings — Standard Defaults

All new repositories MUST be created with these settings. Existing repositories
SHOULD be audited and brought into compliance.

### General

| Setting | Standard Value | Rationale |
|---------|---------------|-----------|
| **Default branch** | `main` | All repos use `main` |
| **Visibility** | `public` | Default for org repos; private repos require justification |
| **Has Issues** | `true` | Issue tracking enabled on all repos |
| **Has Projects** | `true` | Currently enabled on all repos |
| **Has Wiki** | `false` | Disabled — documentation lives in the repo |
| **Has Discussions** | `true` | **Required** — enables Discussions for ideation, feedback, and community engagement (see [Discussions Configuration](#discussions-configuration)) |

### Security & Analysis

All repositories MUST have the following security features enabled. These are
the enforcement primitives behind the [Push Protection Standard](push-protection.md).
They are enabled org-wide via the "GitHub recommended" code security
configuration — see the [Advanced Security (GHAS) Standard](advanced-security.md).

| Setting | Standard Value | Rationale |
|---------|---------------|-----------|
| **Secret scanning** | `enabled` | Detect leaked credentials in history and new commits |
| **Secret scanning push protection** | `enabled` | Block pushes containing known secret patterns at the server side |
| **Secret scanning AI detection** | `enabled` | Catch generic secrets missed by regex patterns |
| **Secret scanning non-provider patterns** | `enabled` | Private keys, HTTP basic auth, high-entropy strings |
| **Dependabot security updates** | `enabled` | Automated patches for known-vulnerable dependencies |

> See the full requirements, custom patterns, CI job, incident response flow,
> and compliance audit checks in [`push-protection.md`](push-protection.md).

### Merge Settings

| Setting | Standard Value | Rationale |
|---------|---------------|-----------|
| **Allow squash merging** | `true` | **Primary merge method** — enforced by `pr-quality` ruleset |
| **Allow merge commits** | `true` | Enabled to avoid conflicts with admin overrides; `pr-quality` ruleset enforces squash-only |
| **Allow rebase merging** | `true` | Enabled to avoid conflicts with admin overrides; `pr-quality` ruleset enforces squash-only |
| **Allow auto-merge** | `true` | Required for Dependabot auto-merge workflow |
| **Automatically delete head branches** | `true` | Clean up merged branches automatically |
| **Default squash merge commit title** | `PR_TITLE` | Clean, descriptive commit history |
| **Default squash merge commit message** | Target: pull request body (`PR_BODY`), today for each repo in [`squash-pr-body-repos.json`](squash-pr-body-repos.json). Transitional: commit messages (`COMMIT_MESSAGES`) for every other repo | The prose ADR ([#1566](https://github.com/combsmith/.github/pull/1566), amended 2026-12-28) makes the reviewed body the target and moves repos to it one list entry at a time, once its preconditions hold. `PR_BODY` needs the `PR_TITLE` title, and both are always sent together. Under a merge queue a listed repo may not run the Dependabot lanes until Dependabot's PR body is rewritten before enqueue ([guard](dependabot-policy.md#update-and-merge-behind-prs-workflow)) |

> **Note:** While merge commits and rebase merging are enabled at the repository
> level, the `pr-quality` ruleset enforces **squash-only** merges. The repo-level
> settings are permissive to avoid conflicts with admin overrides when needed.

---

## Discussions Configuration

GitHub Discussions MUST be enabled on all repositories. Discussions serve as the
durable, threaded home for feature ideation, design proposals, and community
feedback — distinct from Issues (which track actionable work).

### Required Discussion Categories

All repositories MUST have the following categories configured:

| Category | Format | Emoji | Description |
|----------|--------|-------|-------------|
| **Ideas** | Open-ended | `💡` | Feature proposals, ideation threads, and innovation exploration |
| **General** | Open-ended | `💬` | General project discussions and questions |

Additional categories MAY be added per project needs (e.g., "Q&A", "Show and Tell",
"Polls"). The two above are the required minimum.

### Automated Ideation Workflow

Repositories with the [BMAD Method](https://github.com/bmad-code-org/BMAD-METHOD)
installed (`_bmad/` directory) MUST have the `feature-ideation.yml` workflow,
which uses the **Ideas** category to post and maintain feature proposal
Discussions. Each proposal is a separate Discussion thread, updated by subsequent
workflow runs as market signals and project context evolve. See
[CI Standards § Feature Ideation](ci-standards.md#8-feature-ideation-feature-ideationyml-bmad-method-repos)
for requirements.

### Setup

To enable and configure Discussions on an existing repository:

```bash
# Enable Discussions
gh api -X PATCH repos/<owner>/<repo> -f has_discussions=true

# Discussion categories are managed via the GitHub UI:
# Settings → General → Features → Discussions → Set up discussions
# Or via GraphQL after initial setup.
```

> **Note:** Discussion categories cannot currently be created via the REST API.
> Use the GitHub UI or GraphQL `createDiscussionCategory` mutation. The compliance
> audit checks that Discussions are enabled; category configuration is verified
> manually during onboarding.

---

## Repository Rulesets

Rulesets are the primary enforcement mechanism for branch policies. All
repositories MUST use rulesets on the default branch. Classic branch protection
rules are deprecated — migrate existing classic rules to rulesets.

### Source of truth & repo boundary

The codified ruleset JSONs are the source of truth for all rulesets.
`scripts/apply-rulesets.sh --org` applies each one **once, as an organization ruleset**
at `/orgs/combsmith/rulesets`, and each file's `conditions.repository_name` picks the
repos it covers (see [Org rulesets](#org-rulesets) below). The per-repo copies the
applier used to make are retired.
As **org-wide compliance policy they are owned by `combsmith/.github`**, and
their canonical home is `standards/rulesets/`. Do **not** author rulesets in
`combsmith/.github-private` — that repo is scoped to agents/skills and their
reusable assets. All rulesets, including targeted ones like `release-channel-tags`,
are defined in `.github/standards/rulesets/`.
See the repo-boundary rule in [`AGENTS.md`](../AGENTS.md).

**The sanctioned default-branch rulesets are `pr-quality` and `code-quality` (or, on a
repo that adopted the org CodeQL reusable workflow, `code-quality-codeql-reusable` in its
place), plus the targeted `duplicate-decl-gate` and the per-repo
`repo-required-checks` add-on** (see [Repo-declared required checks](#repo-declared-required-checks)).
All except the add-on are org rulesets. Legacy
`protect-branches` rulesets and ad-hoc `main` rulesets are deprecated: they
duplicate protections and, because GitHub evaluates bypass eligibility per
ruleset, they are a second place every bypass actor must be kept in sync (the
trap that produced inconsistent `OrganizationAdmin` / `RepositoryAdmin` bypass
state across the fleet). They MUST be migrated into the sanctioned rulesets
and removed. Deletion is only safe once every required status check the legacy
ruleset carries is ALSO required by a sanctioned ruleset — otherwise deletion
silently drops a merge gate. `check_legacy_rulesets()` in
[`scripts/compliance-audit.sh`](../scripts/compliance-audit.sh) flags each
legacy ruleset and reports the exact migration delta (checks to declare in
`.github/required-checks.json` first, or "safe to delete"). It never reports an org
ruleset as legacy, because a repo admin cannot delete one. The checks an org ruleset
requires count as covered.

**Source of truth.** All ruleset JSONs (`pr-quality`, `code-quality`,
`code-quality-codeql-reusable`, `release-channel-tags`, `duplicate-decl-gate`, `merge-queue`) live in this repo
at [`standards/rulesets/`](rulesets/). `.github` owns org-wide compliance policy (see
[`docs/agents/repo-boundaries.md`](../docs/agents/repo-boundaries.md) for the repo-boundary rule, codified
in #576). Run `apply-rulesets.sh --org` (org owner token) to converge the org rulesets
to the desired state documented here. `merge-queue` is the exception: it is applied per
repo (see [Org rulesets](#org-rulesets)).

### Org rulesets

`combsmith` is on GitHub **Team**, so rulesets are defined once at the org
([org-rulesets ADR](../docs/initiatives/org-rulesets-adr.md), epic #1672). Org and repo
rulesets on the same branch add up, and the stricter rule wins. A repo-level ruleset
can therefore add to an org ruleset but never loosen it.

| Org ruleset | Repos it covers (`conditions.repository_name`) |
|-------------|-----------------------------------------------|
| `pr-quality`, `code-quality` | Every repo except `software-factory`, `software-factory-canary`, `software-factory-control-room` and GHSA temporary forks (`*-ghsa-????-????-????`) |
| `code-quality-codeql-reusable` | Only the repos in `CODEQL_REUSABLE_RULESET_REPOS` ([`scripts/lib/codeql-advanced.sh`](../scripts/lib/codeql-advanced.sh)), which the applier also excludes from `code-quality`. It is `code-quality` with the required check `CodeQL / CodeQL` in place of `CodeQL`, for repos on the org CodeQL reusable workflow ([CI standards §2](ci-standards.md#2-codeql-analysis-org-reusable-workflow), #1706) |
| `release-channel-tags`, `duplicate-decl-gate` | `.github`, `.github-private` |

- **No per-repo copies.** Once an org ruleset is active and verified on a repo, that
  repo's copy of the same name is deleted. `apply-rulesets.sh <repo>` (the weekly
  `apply-repo-settings` self-heal) checks `GET repos/<repo>/rulesets?includes_parents=true`.
  When an org ruleset of the same name applies, it does **not** recreate the repo copy.
- **The repo-level rulesets the applier still manages** are `repo-required-checks`,
  which holds a repo's [declared checks](#repo-declared-required-checks), and
  `merge-queue`.
- **`merge_queue` is repo-level only on Team** (update 2026-12-27). The org rulesets
  API rejects a `merge_queue` rule on Team (422, merge-queue ADR §6.2, T1), so the
  `merge-queue` ruleset ([`rulesets/merge-queue.json`](rulesets/merge-queue.json)) is
  applied to one repo at a time with `apply-rulesets.sh --repo <owner/repo> merge-queue`,
  and `--org` refuses it. Its `repository_name.include` is the ring list: today
  ring 0, which is `.github-private` (live since 2026-12-27) and `.github` (repo ruleset
  30858381, live since 2026-12-30). It widens repo by repo (merge-queue ADR §5, §6). The repo mode writes it only to a repo the list names, and
  `--all` refuses it.
- **Cutover, verification and rollback** (apply → verify `rules/branches/<default>` →
  delete copies) are in [`rulesets/README.md` § Cutover](rulesets/README.md#cutover-to-org-rulesets-1668).
- **The audit reads org rulesets.** `check_rulesets` lists rulesets with
  `includes_parents=true`, so an org `pr-quality` / `code-quality` counts as present.
  When a repo copy and the org ruleset share a name, the audit checks the org one, and
  its remediation is `apply-rulesets.sh --org <name>`. For `merge-queue`, which has no
  org ruleset, the remediation is `apply-rulesets.sh --repo <owner/repo> merge-queue`.

**Compliance check — contents, not just presence (#766).** The weekly audit does
not merely verify that a ruleset with the right *name* exists.
`check_ruleset_contents()` in [`scripts/compliance-audit.sh`](../scripts/compliance-audit.sh)
compares each live `pr-quality` / `code-quality` ruleset against its codified
source in [`standards/rulesets/`](rulesets/) and raises a finding **per drifted
parameter** — naming the parameter, the expected value, and the actual value.
It covers `required_approving_review_count`, `require_code_owner_review`,
`required_review_thread_resolution`, `dismiss_stale_reviews_on_push`,
`require_last_push_approval`, `allowed_merge_methods`, and (for `code-quality`)
`required_status_checks`. The `code_scanning` rule is checked separately, as a
floor, by `check_code_scanning_rule()` (see
[Code scanning merge protection](#code-scanning-merge-protection-all-repositories)). Only codified parameters are compared, so API-only
fields never produce noise. `required_status_checks` uses **subset** semantics —
every codified context must be present, but repo-specific *additional* checks are
allowed (see [`code-quality`](#code-quality--required-checks-ruleset-all-repositories)
below); a *missing* codified context is drift. Additional checks a repo declares in
`.github/required-checks.json` are enforced separately by
`check_declared_required_checks` (see [Repo-declared required checks](#repo-declared-required-checks)). The check **fails closed**: a
ruleset that cannot be fetched or parsed is a finding, never a silent pass. This
means flipping `required_review_thread_resolution` to `false`, lowering the
review count, dropping `require_code_owner_review`, or widening
`allowed_merge_methods` is now caught — previously the audit passed as long as a
ruleset by that name existed.

> **Remediating ruleset findings is a manual, admin-token procedure** —
> `compliance-remediate.sh` skips the `rulesets` category. Follow the
> [Ruleset Remediation Runbook](ruleset-remediation-runbook.md) (snapshot →
> bypass actors → migrate-then-delete legacy → verify → rollback).

### Bypass Actors — Required on Every Ruleset Targeting `main`

**The `combsmith-dependabot-automrg` GitHub App MUST be a bypass actor on every
ruleset that targets the default branch**, not only on `pr-quality`. GitHub
evaluates bypass eligibility independently per ruleset — having bypass in
`pr-quality` does NOT grant bypass in `protect-branches`, `main`, or any other
ruleset applied to the same branch. Every such ruleset must include:

| Actor | Type | `bypass_mode` | Reason |
|-------|------|--------------|--------|
| `combsmith-dependabot-automrg` | GitHub App | `always` | Merges Dependabot PRs via API; rejected without bypass in every active ruleset |
| `OrganizationAdmin` | Role | `always` | Emergency admin override |

**One exception: `merge-queue`.** The `merge-queue` ruleset
([`rulesets/merge-queue.json`](rulesets/merge-queue.json), merge-queue ADR §3.1, #1836)
grants `OrganizationAdmin` only. The Dependabot App must **not** bypass it: under a
merge queue, Dependabot PRs are enqueued rather than merged directly, and a bypass
would let the App merge around the queue. The compliance audit reports an App bypass
there as `ruleset-bypass-dependabot-forbidden-merge-queue`, and
`scripts/fix-ruleset-bypass.sh` leaves the App off it.

**Why `bypass_mode: always`:** `pull_request` bypass mode only works when the
bypass actor *opens* the PR. Dependabot opens its own PRs, so the
`combsmith-dependabot-automrg` app cannot use that mode — its merge API calls are
rejected. `always` mode is safe here because the rebase workflow explicitly
verifies CI pass and `MERGEABLE` state before calling the merge API.

**Remediation — `scripts/fix-ruleset-bypass.sh`:** normalizes bypass actors on
**every** ruleset targeting the default branch (including legacy
`protect-branches` / `main` rulesets that `apply-rulesets.sh` does not manage).
Existing actors are preserved; the two required actors are added/normalized to
`bypass_mode: always`. Dry-run emits ready-to-PUT payloads for review without
mutating live rulesets:

```bash
# Preview payloads for one repo (or --all):
GH_TOKEN=<admin-token> ./scripts/fix-ruleset-bypass.sh <repo> --dry-run

# Apply:
GH_TOKEN=<admin-token> ./scripts/fix-ruleset-bypass.sh --all
```

> `apply-rulesets.sh` full-replaces `pr-quality` / `code-quality` with the two
> canonical bypass actors. `fix-ruleset-bypass.sh` is the least-destructive,
> any-ruleset complement used to remediate audit findings.

**Compliance check:** enforced automatically by the weekly audit —
`check_ruleset_bypass_actors()` in [`scripts/compliance-audit.sh`](../scripts/compliance-audit.sh)
verifies that every ruleset targeting the default branch grants `bypass_mode:
always` to both required actors, and flags the `Repository admin` role
(`RepositoryRole` id 5) as a non-conforming substitute for `OrganizationAdmin`.
GitHub shows an org ruleset's `bypass_actors` only to an org owner. When the audit
token cannot see that list, the org ruleset is skipped rather than reported as
missing an actor. `apply-rulesets.sh --org` applies the codified list.

### `pr-quality` — Standard Ruleset (All Repositories)

| Setting | Value |
|---------|-------|
| **Target branches** | Default branch (`main`) |
| **Enforcement** | Active |
| **Required approving reviews** | 1 |
| **Dismiss stale reviews on push** | **Yes** — prevents merging unreviewed code after approval |
| **Required review thread resolution** | **Yes** — all threads must be Resolved before merge |
| **Require code owner review** | **Yes** — requires approval from a CODEOWNERS-defined owner |
| **Require last push approval** | **Yes** — ensures different people review substantive code changes; Dependabot rebase workflow updates branches and directly merges via its bypass actor, bypassing the re-approval requirement |
| **Allow auto-merge** | **Yes** — enables automatic merge when all status checks pass and requirements are satisfied |
| **Allowed merge methods** | **Squash only** |
| **Allow force pushes** | No |
| **Allow deletions** | No |

> **CODEOWNERS:** All repos MUST have a `CODEOWNERS` file. Without one, the
> "Require code owner review" setting has no effect. See the
> [CODEOWNERS Standard](#codeowners-standard) below for the required format.

#### Auto-Merge Configuration

The **Allow auto-merge** setting enables PRs to merge automatically once all status checks pass and review requirements are satisfied. This is required for:

- **Dependabot auto-merge workflows** — enables `gh pr merge --auto` API calls
- **Agentic PR automation** — CI/CD agents can queue PRs for automatic merge after approval and check passage
- **Efficient CI workflows** — avoids manual merge steps when all quality gates have passed

Auto-merge is a **safe setting** because the ruleset still enforces all approval and review requirements before
the merge occurs — the automation only handles the final merge step after human review and all CI checks pass.
See [GitHub's auto-merge documentation](https://docs.github.com/en/pull-requests/collaborating-with-pull-requests/incorporating-changes-from-a-pull-request/automatically-merging-a-pull-request)
for more details.

##### `standards-sync` PRs — clearing the reviewer deadlock without `--admin`

`standards-sync` / dev-lead remediation PRs cannot satisfy `pr-quality`
unaided: with CODEOWNERS = `* @combsmith/org-leads` = `{don-petry,
donpetry-bot}`, an author=one-lead / last-pusher=other-lead PR disqualifies
**both** code-owners (author can't self-approve; the last pusher's approval is
voided by `require_last_push_approval`), so historically only an `--admin` bypass
merged them. [`scripts/automerge-standards-sync.sh`](../scripts/automerge-standards-sync.sh)
resolves this **through** the ruleset: it approves as the code-owner that is
neither the author nor the last pusher (a legitimate code-owner + last-push +
not-own-PR approval), then enables **native auto-merge** so GitHub merges on
required-checks-green — no `--admin`, no human click, required-check gates
unchanged. See the [Ruleset Remediation Runbook §6](ruleset-remediation-runbook.md#6-merging-standards-sync-prs-through-protection-no---admin).

#### Bypass Actors

See [Bypass Actors — Required on Every Ruleset Targeting `main`](#bypass-actors--required-on-every-ruleset-targeting-main) above.
The same `combsmith-dependabot-automrg` + `OrganizationAdmin` bypass actors MUST appear in `pr-quality` and in every other ruleset that targets `main`.

#### CODEOWNERS Approval Timing

GitHub evaluates code owner status **at the time an approval is submitted**, not
retroactively. If `CODEOWNERS` is updated (e.g., adding bot accounts), approvals
already on open PRs from those accounts are not retroactively credited as code
owner approvals.

**Recovery:** comment `@dependabot rebase` on blocked PRs. This triggers
Dependabot to push a new commit, which fires the automerge workflow and submits
a fresh approval under the current CODEOWNERS.

### `code-quality` — Required Checks Ruleset (All Repositories)

The **codified** [`standards/rulesets/code-quality.json`](rulesets/code-quality.json)
is the source of truth for the required-check set; `apply-rulesets.sh --org` applies it
as the org `code-quality` ruleset. (The detection-based in-code builder that dynamically probed
workflow files was **retired** in #580 — it diverged from this file.) The table below
reconciles to `code-quality.json`; keep the two in sync. All ruleset JSONs, including
`release-channel-tags`, live in `standards/rulesets/` (see
[§Source of truth & repo boundary](#source-of-truth--repo-boundary)).

#### Required Check Categories

The five contexts below are the **unconditional fleet-wide required checks** codified
in `code-quality.json`. `Dev-Lead Agent` is intentionally excluded, and
`Secret scan (gitleaks)` + `coverage` are staged (template / new repos first) — see
the reclassification table and sequencing note that follow.

| Check | Status | Check Name(s) | Notes |
|-------|--------|---------------|-------|
| **SonarCloud** | ✅ Required (codified) | `SonarCloud` | Code quality, maintainability, security hotspots. The context is exactly as codified in `code-quality.json`; verify with `gh pr checks <PR>` if a repo's SonarCloud workflow reports under a different name. Bound to the GitHub Actions app (`integration_id` 15368): GitHub Advanced Security (`57789`) also posts a `SonarCloud` check run (the code-scanning upload), so an unbound context could be satisfied by that run while the workflow gate job fails (#1793). The SonarQube Cloud app's own `SonarCloud Code Analysis` check is not required |
| **CodeQL** | ✅ Required (codified) | `CodeQL` (`CodeQL / CodeQL` on a repo in `CODEQL_REUSABLE_RULESET_REPOS`) | SAST via the org `codeql.yml` stub and reusable (`security-extended`), or the inline workflow on a merge-queue meta-repo (fixed `actions` and `python` matrix in `.github/workflows/codeql.yml`; add a language there by hand). The org reusable detects languages per run (see [ci-standards.md §2](ci-standards.md#2-codeql-analysis-org-reusable-workflow)). Bound to the GitHub Actions app (`integration_id` 15368): GitHub Advanced Security (`57789`) also posts a `CodeQL` check run (the code-scanning upload), so an unbound context could be satisfied by that run while the workflow gate job fails (#1793). Default setup's `CodeQL` check also comes from GitHub Advanced Security, so **default setup does not satisfy this check** (owner decision 2026-12-19, #1793). The opt-down path is retired (#1795) |
| **AgentShield** | ✅ Required (codified) | `agent-shield / AgentShield` | Deep agent-config security scan on every PR. Bound to the GitHub Actions app (`integration_id` 15368), so a status posted by any other app or token cannot satisfy it (#1793) |
| **Dependency Audit** | ✅ Required (codified) | `dependency-audit / Audit gate` | The reusable's aggregate job: it runs on every run (`if: always()`) and fails when detection or any per-ecosystem audit job failed or was cancelled; an audit skipped because its ecosystem was not detected passes (npm and pnpm are detected by lockfile; Go, Cargo and Python by manifest: `go.mod`, `Cargo.toml`, `pyproject.toml` or `requirements.txt`). Bound to the GitHub Actions app (`integration_id` 15368), so a status posted by any other app or token cannot satisfy it. It replaced `dependency-audit / Detect ecosystems`, which passed once discovery finished whatever the scanners found, so a vulnerable dependency never blocked a merge (#1406). Do not require the per-ecosystem audit jobs themselves: GitHub treats a job skipped by its `if:` as passing, so a required scanner that never ran would still satisfy its check |
| **NOSONAR gate** | ✅ Required (codified) | `nosonar-marker-gate / nosonar-marker-gate` | Rejects added SonarCloud suppression markers without a named rule or a reason, and added `sonar.issue.ignore.*` keys ([policy](ci-standards.md#sonarcloud-suppression-policy)). Produced by the `nosonar-marker-gate.yml` stub on every PR, push and merge-queue run, and bound to the GitHub Actions app (`integration_id` 15368). Required fleet-wide since #1671, which retired the targeted `nosonar-marker-gate` ruleset that required it on `.github` only |

The following are **intentionally NOT** in `code-quality.json` today:

| Check | Status | Check Name(s) | Why |
|-------|--------|---------------|-----|
| **Secret Scan** | ⏳ Template / new repos; not yet fleet-wide | `Secret scan (gitleaks)` | Produced by the template [`ci.yml`](workflows/ci.yml) (see [Push Protection Standard](push-protection.md#layer-3--ci-secret-scanning-secondary-defense)). Added to the ruleset fleet-wide only once existing repos produce it |
| **Coverage** | ⏳ Template / new repos; not yet fleet-wide | `coverage` | Produced by the template [`ci.yml`](workflows/ci.yml)'s `coverage` job, which stays green until tests exist (#578). Existing repos get it from the fleet backfill (`scripts/backfill-ci-quality-jobs.sh`, #581). Requiring it fleet-wide before repos produce it would block every PR, so backfill first, then add the context |
| **Dev-Lead Agent** | ❌ Not a required context | `Dev-Lead Agent / dev-lead` | Per-PR AI review, not a merge gate: the agent's GitHub App refuses to mint a token for any PR touching workflow files, so requiring it would deadlock every workflow-modifying PR |
| **CI Pipeline** | Repo-specific (not a fixed org context) | e.g. `build-and-test`, `TypeScript`, `Go` | Lint/format/typecheck/test; the job name is repo-defined, so it is required per-repo by declaring it in the repo's `.github/required-checks.json` (see [Repo-declared required checks](#repo-declared-required-checks)), not as a codified org-wide context |

**Sequencing (why Secret Scan + Coverage are staged).** Adding a required context
to `code-quality.json` makes it a merge gate on **every** repo the ruleset targets;
a repo that does not *produce* that check is bricked. Both contexts are produced by
the template `ci.yml` since #578, but existing repos produce them once the fleet
backfill (`scripts/backfill-ci-quality-jobs.sh`) has added the jobs to their `ci.yml`, unless they already define them.
Both are added to the shared ruleset only **after** `backfill-ci-quality-jobs.sh --verify --all`
exits 0. Until then, keep them scoped to repos that already produce them. See
[combsmith/.github#575](https://github.com/combsmith/.github/issues/575) and
[#581](https://github.com/combsmith/.github/issues/581).

> **Check names must match exactly.** GitHub-managed CodeQL produces a check named
> `CodeQL` — **not** `Analyze (actions)`, `Analyze (javascript-typescript)`, or
> `CodeQL / Analyze (go)`. Requiring a check name that no job produces permanently
> blocks every PR. Verify check names against actual workflow runs:
>
> ```bash
> gh pr checks <PR-number> --repo combsmith/<repo>
> ```

#### Repo-declared required checks

A repo that needs required checks beyond the four codified contexts — its CI
pipeline, mutation testing, a repo-specific gate — **declares them in its own
`.github/required-checks.json`** (read from the default branch, so a declaration
takes effect once merged):

```json
{
  "version": 1,
  "required_status_checks": [
    {"context": "mutation (all)", "integration_id": 15368}
  ]
}
```

- **`integration_id` is mandatory** — the GitHub App that must report the check
  (`15368` is GitHub Actions). Pinning the app means no other app or status can
  satisfy the gate.
- **[`apply-rulesets.sh`](../scripts/apply-rulesets.sh) enforces the declared
  entries** on every run, including the weekly `apply-repo-settings` self-heal. An
  org ruleset is one payload for every repo, so it cannot carry them. While the org
  `code-quality` applies to the repo, the applier keeps them in a repo-level
  **`repo-required-checks`** ruleset. That ruleset targets the default branch, has
  `code-quality`'s bypass actors and status-check settings, and holds only the declared
  checks. The applier creates or updates it from the declaration, and deletes it once
  nothing is declared beyond the codified contexts. A repo that still has its own
  `code-quality` copy also gets the entries merged into it, after the codified contexts.
  A declared context that is already codified keeps the codified entry. The merge is an **allowlist**:
  only declared entries are added, so a hand-added live context that is not declared
  is still converged away. Logic: [`scripts/lib/required-checks.sh`](../scripts/lib/required-checks.sh).
- **Fail closed.** If the declaration cannot be read (anything but HTTP 404) or is
  invalid (unknown `version`, empty `context`, missing or non-integer
  `integration_id`, unknown key, duplicate context), the applier does **not** update
  `code-quality` or `repo-required-checks` on that repo, so declared gates are never
  silently dropped.
- **The compliance audit enforces it in reverse** (`check_declared_required_checks`):
  a declared check that neither the live `code-quality` nor `repo-required-checks`
  requires, or that they require from a different app, is an error finding, as is an
  unreadable or invalid declaration.
- **Do not add a separate ruleset by hand** for extra checks. Declare them, and the
  applier maintains `repo-required-checks`. `check_legacy_rulesets()` flags any other
  repo-level default-branch ruleset. A legacy ruleset's uncovered checks migrate into the
  declaration, after which the ruleset is deleted.
- **Only declare checks every PR produces.** Like the codified contexts, a declared
  context that no job reports blocks every PR in that repo.

Decision record: combsmith/.github#1410 (option A, solution-architect advisory).

#### Ecosystem-Specific Configuration

The ecosystems scanned by each check depend on which languages/tools the repo
contains. If a repo contains an ecosystem, that ecosystem MUST be configured
in the relevant checks:

| Ecosystem Detected | CodeQL Language | SonarCloud | CI Pipeline | Dependency Audit |
|--------------------|----------------|------------|-------------|------------------|
| `package.json` / `package-lock.json` | `javascript-typescript` | JS/TS analysis | npm/pnpm lint, typecheck, test | `npm audit` or `pnpm audit` |
| `go.mod` | `go` | Go analysis | `go vet`, `golangci-lint`, `go test` | `govulncheck` |
| `Cargo.toml` | `rust` (if supported) | Rust analysis | `cargo fmt`, `cargo check`, `cargo test` | `cargo audit` |
| `pyproject.toml` / `requirements.txt` | `python` | Python analysis | pytest, coverage | `pip-audit` |
| `.github/workflows/*.yml` | `actions` | — | — | — |
| `*.tf` (Terraform) | — | — | `terraform validate` | Dependabot security updates |
| `_bmad/` (BMAD Method) | — | — | `feature-ideation.yml` (weekly) | — |

Multi-language repos (e.g., TypeScript + Go) MUST configure all applicable
ecosystems in each check.

#### Additional Settings

| Setting | Value |
|---------|-------|
| **Require branches to be up to date** | **No** (`strict: false`) in all three strict rulesets since the strict flip (2026-12-30) |
| **Merge queue** | The `merge-queue` ruleset (`SQUASH`, `ALLGREEN`), a repo-level ruleset on each repo it covers ([Org rulesets](#org-rulesets)). Live ring by ring from ADR §6.1 step 2. Today it covers ring 0: `.github-private` and `.github` |
| **Enforce for admins** | Yes |

> **Target state (2026-12-27, [merge-queue ADR](../docs/initiatives/merge-queue-adr.md)):**
> the merge queue replaces "require branches to be up to date". `strict` stays `true`
> until the queue is live on every repo `code-quality`, `code-quality-codeql-reusable`
> and `duplicate-decl-gate` target. It then goes to `false` in all three in one org
> apply (ADR §6.1, step 4). Fleet rollout is gated on the ring-0 trials T2, T3 and T5 (ADR §6.2); T1 failed, so the queue is applied per repo, and T4 failed with a fallback (ADR §4.1, §4.3).
>
> **Update (2026-12-30):** by the Maintainer's decision the strict flip ran ahead of the
> fleet rollout. One org apply set `strict: false` in `code-quality`,
> `code-quality-codeql-reusable` and `duplicate-decl-gate`, while the queue was live only
> on ring 0. On a repo whose effective strict is off and that has no queue, two PRs that
> are each green against an older `main` can merge untested together. The audit reports
> `strict-off-without-merge-queue` on such a repo until the queue arrives (ADR §6.1 step 4,
> §7, §9). A repo-level ruleset (`repo-required-checks`, or a repo copy of
> `code-quality`) keeps its own strict until the weekly self-heal re-applies it, on its
> first run on a channel that holds this JSON (ADR §6.1 step 4). Until then that repo
> stays strict and gets no such finding.

See [CI Standards](ci-standards.md) for workflow templates and patterns.

### Code scanning merge protection (All Repositories)

**Every repository's default branch MUST be protected by a `code_scanning`
ruleset rule** — GitHub's code scanning merge protection — at these values or
stricter:

| Parameter | Value |
|-----------|-------|
| `tool` | `CodeQL` |
| `security_alerts_threshold` | `medium_or_higher` |
| `alerts_threshold` | `errors` |

It is codified as the second rule of
[`standards/rulesets/code-quality.json`](rulesets/code-quality.json), beside the
required status checks, so `apply-rulesets.sh` applies it with the rest of
`code-quality`:

```json
{"type":"code_scanning","parameters":{"code_scanning_tools":[{"tool":"CodeQL","security_alerts_threshold":"medium_or_higher","alerts_threshold":"errors"}]}}
```

**Why.** The required `CodeQL` status check (above) says the analysis ran; on
its own, GitHub's code scanning check fails only on `high` or `critical`
security alerts. A pull request that introduces a `medium` security alert, or a
CodeQL `error` that is not a security alert, therefore merges silently. The rule
blocks the merge instead, while the alert is still on the pull request. The org
gates at `medium_or_higher` rather than `all` so `low` security alerts and
non-security warnings stay advisory.

**A floor, not an exact match.** A stricter value — `security_alerts_threshold`
`all`, `alerts_threshold` `errors_and_warnings` or `all` — is compliant. Nothing
lowers it: the audit passes it, and `apply-rulesets.sh` keeps a stricter live
threshold when it updates `code-quality` (`cs_floor_payload` in
[`scripts/lib/code-scanning.sh`](../scripts/lib/code-scanning.sh)). The rule may
also live in a ruleset of the repo's own: the audit reads every rule that
applies to the branch, not `code-quality` alone. `combsmith/software-factory`
does both — its own `main` ruleset gates at `security_alerts_threshold` `all`,
a departure that repo records in its decision 0014.

**What feeds it.** The repo's `codeql.yml` (the org stub, or the inline workflow
of a merge-queue meta-repo). That is the only supported CodeQL path: the
required `CodeQL` check is bound to the GitHub Actions app (#1793), so CodeQL
default setup — still on for a repo pending cutover — does not satisfy it, and
such a repo cannot merge. There is no opt-down to default setup (#1795,
[ci-standards.md §2](ci-standards.md#2-codeql-analysis-org-reusable-workflow)). GitHub
blocks the merge when CodeQL finds an alert at or above a threshold, when its
analysis is still in progress, and **when CodeQL is not configured for the
repository**.

**A repo with no CodeQL-supported language.** Because an unconfigured tool
blocks every pull request, the rule needs CodeQL to run. Every repo that carries
the org's required workflows has `.github/workflows/*.yml`, which CodeQL
analyzes as the `actions` language, so the stub always has a language to
scan; every repo in the org reports at least `actions` today. There is no
exemption list. A repo with nothing CodeQL can analyze is already short of the
required workflows and of the `CodeQL` required check, which has the same
precondition: give it the required workflows, including the `codeql.yml` stub,
before `code-quality` is applied to it. The stub reports `CodeQL / CodeQL`, so
installing it is not enough on its own: the repo must also adopt the reusable
ruleset variant ([CI standards §2, Adopting the reusable](ci-standards.md#2-codeql-analysis-org-reusable-workflow)),
or the standard `code-quality` still requires bare `CodeQL`. Until then the audit reports
`codeql-stub-missing` and `code-scanning-rule-missing` on it.

**Limits (from GitHub's documentation).**

- Merge protection does **not** apply to **merge queue groups**. In a repo with
  a merge queue the rule is evaluated on the pull request; the queue's
  `merge_group` run is gated only by required status checks — for CodeQL, the
  `CodeQL` check of the advanced `codeql.yml` that such a repo runs (§2). Whether
  GitHub evaluates the rule when a pull request joins the queue, rather than
  only on a direct merge, has not been verified by a trial here.
- It does not apply to **Dependabot pull requests analyzed by default setup**.
- It is not a status check: it never appears among a pull request's checks.

**Compliance check.** `check_code_scanning_rule()` in
[`scripts/compliance-audit.sh`](../scripts/compliance-audit.sh) reads
`GET repos/{owner}/{repo}/rules/branches/{default_branch}` and compares the
strictest CodeQL entry there with the floor in `code-quality.json`. Findings, all
in the `rulesets` category (routed to `dev-lead:hands-off`, like every ruleset
finding):

| Check | When |
|-------|------|
| `code-scanning-rule-missing` | No `code_scanning` rule for CodeQL applies to the default branch |
| `code-scanning-rule-weak-security_alerts_threshold` | The strictest value is weaker than `medium_or_higher` (e.g. `high_or_higher`) |
| `code-scanning-rule-weak-alerts_threshold` | The strictest value is weaker than `errors` (`none`) |
| `code-scanning-rule-unreadable` | The branch rules could not be read (fail closed; the repo is marked inconclusive) |
| `code-scanning-rule-source-invalid` | `code-quality.json` carries no `code_scanning` rule (fail closed) |

**Remediation.** `GH_TOKEN=<org-owner> bash scripts/apply-rulesets.sh --org code-quality`
for the org ruleset. A repo that still has its own `code-quality` copy uses
`GH_TOKEN=<admin> bash scripts/apply-rulesets.sh --repo combsmith/<repo> code-quality`,
or the weekly `apply-repo-settings` self-heal on repos that carry its stub. A
repo that sets its own rulesets adds the rule to one of them at the floor or
stricter.

---

## GitHub Apps & Integrations

### Installed GitHub Apps (org-wide, all repos)

| App | Purpose | Installed |
|-----|---------|-----------|
| **Claude** | AI code review and PR assistance via Claude Code Action (default dev-lead engine) | 2026-03-20 |
| **combsmith-dependabot-automrg** | Provides approving review for Dependabot auto-merge | 2026-03-23 |
| **petry-projects-pr-review-agent** | (deprecated) GitHub App formerly used for PR review — replaced by `donpetry-bot` machine user in `@combsmith/org-leads` because Apps cannot be CODEOWNERS | 2026-04-01 |
| **donpetry-bot** | Machine-user account in `@combsmith/org-leads`; satisfies CODEOWNERS for automated PR review | 2026-05-04 |
| **SonarQube Cloud (SonarCloud)** | Code quality, security hotspots, coverage tracking | 2026-03-25 |
| **CodeRabbit AI** | AI-powered code review on PRs | 2026-03-25 |

### AI Engine Support — Dev-Lead Workflow

The **dev-lead agent** workflow (`dev-lead.yml`) supports multiple AI engines for PR review and automation.
Set `vars.DEV_LEAD_ENGINE` per-repo to choose the engine; defaults to `claude`.

| Engine | Engine ID | Required Secrets | Purpose | Status |
|--------|-----------|-----------------|---------|--------|
| **Claude** | `claude` | `CLAUDE_CODE_OAUTH_TOKEN` | Anthropic Claude models for code review | Active (default) |
| **Gemini** | `gemini` | `CLAUDE_CODE_OAUTH_TOKEN`, `GOOGLE_API_KEY` | Google Gemini for code review (fallback if Claude unavailable) | Supported |
| **Copilot** | `copilot` | `CLAUDE_CODE_OAUTH_TOKEN`, `GH_PAT` | GitHub Copilot for code review (GitHub-native alternative) | Supported |

**Configuration per-repo (set as a repository variable):**

```bash
# GitHub does not propagate caller workflow env: values into called reusable
# workflows, so setting env: in the caller stub has no effect. Use a repository
# variable instead, which the reusable workflow reads as vars.DEV_LEAD_ENGINE.
gh variable set DEV_LEAD_ENGINE --body "gemini" --repo combsmith/<repo>
# Alternatively: Settings → Secrets and variables → Actions → Variables → New variable
```

**Secret requirements by engine:**

- **Claude**: requires `CLAUDE_CODE_OAUTH_TOKEN` only
- **Gemini**: requires `CLAUDE_CODE_OAUTH_TOKEN` + `GOOGLE_API_KEY`
- **Copilot**: requires `CLAUDE_CODE_OAUTH_TOKEN` + `GH_PAT` (GitHub token with Copilot scope)

### Check-Suite Auto-Trigger Preferences

GitHub automatically creates a check suite for any app that has previously created check runs in a repo, on every push.
Some apps (Claude, CodeRabbit, and alternative AI engines) create these suites proactively but only complete them when they have real work to do.
When they have nothing to do, the suite stays in `queued` state indefinitely —
**GitHub auto-merge waits for all check suites to reach a terminal state before merging**,
so these orphaned suites permanently block auto-merge.

**Required configuration** (enforced by `scripts/apply-repo-settings.sh` and detected by `scripts/compliance-audit.sh`):

| App | app_id | Setting |
|-----|--------|---------|
| Claude (`anthropics/claude-code-action`) | `1236702` | `auto_trigger_checks: false` |
| CodeRabbit | `347564` | `auto_trigger_checks: false` |

Disabling auto-trigger stops GitHub from creating suites on every push. The apps still create suites explicitly when they have work to report.

If an app has never created a check run in a repository, GitHub omits that app from `auto_trigger_checks` entirely.
Both `scripts/apply-repo-settings.sh` and `scripts/compliance-audit.sh` treat this `missing` state as compliant —
no PATCH is needed and no finding is raised until the app is first seen in the repo.

**Additional AI engines** (Gemini, Copilot) — if a repo activates an alternative `DEV_LEAD_ENGINE`:
Verify that the corresponding app has `auto_trigger_checks: false` set if/when it first creates a check run.

**Applying** — the fleet self-heals weekly via the **`Apply repo settings`** workflow
(the org reusable `apply-repo-settings-reusable.yml`, adopted per repo through the thin
caller stub `standards/workflows/apply-repo-settings.yml`). To apply on demand, dispatch it:

```bash
# Dispatch the self-heal for one repo (add -f dry_run=true to preview):
gh workflow run "Apply repo settings" --repo combsmith/<repo-name>
```

The workflow authenticates with the org secret **`GH_PAT_DON_PETRY`** (classic PAT, `repo`
scope, owner has repo-admin). The check-suites/preferences and ruleset APIs are legacy and
reject fine-grained PATs and `GITHUB_TOKEN` (403), which is why a classic admin PAT is
required. Running the scripts by hand (`GH_TOKEN=<classic-admin-pat> bash
scripts/apply-repo-settings.sh <repo-name>`) remains possible for break-glass, but the
dispatched workflow is the standard path.

### Other Integrations

| Integration | Purpose | Scope |
|-------------|---------|-------|
| **GitHub Copilot** | AI code review (native GitHub feature) | All repos |
| **CodeQL** | Static analysis (SAST) via GitHub Actions | Repos with CodeQL workflows |
| **Dependabot** | Security updates for dependencies | All repos (see [Dependabot Policy](dependabot-policy.md)) |

### Organization-Level Secrets for Standard CI

These secrets are configured at the **organization level** and inherited by
all repos automatically — no per-repo setup needed:

#### Required secrets (all repos)

| Secret | Purpose |
|--------|---------|
| `APP_ID` | GitHub App ID for Dependabot auto-merge (app_id: 3167543) |
| `APP_PRIVATE_KEY` | GitHub App private key for Dependabot auto-merge |
| `CLAUDE_CODE_OAUTH_TOKEN` | Authentication for Claude Code Action and dev-lead agent (default engine) |
| `DON_PETRY_BOT_GH_PAT` | Classic PAT (repo scope) owned by donpetry-bot; required by `pr-review-mention-reusable.yml` to post review-mention comments as the bot identity |
| `GH_PAT_DON_PETRY` | Classic PAT owned by donpetry-bot with **`repo` scope AND repo-admin on target repos**; used by the `Apply repo settings` self-heal (`apply-repo-settings-reusable.yml`) for the check-suites/preferences and ruleset admin APIs, which are legacy and **reject fine-grained PATs and `GITHUB_TOKEN` (403)**. Visibility must cover the whole fleet (including public repos) or the workflow preflight fails loud. Distinct from `DON_PETRY_BOT_GH_PAT` above (repo-scope only, no admin, review-mention identity) — do not conflate the two. |
| `GH_PAT_WORKFLOWS` | Classic PAT with `repo` scope; required for cross-repo script access and dev-lead to push workflow files |
| `GITLEAKS_LICENSE` | Gitleaks license key required for `secret-scan` job in organization repositories (see [ci-standards.md](ci-standards.md#4-secret-scanning-ciymll--gitleaks-job)) |
| `SONAR_TOKEN` | SonarCloud analysis authentication |

#### Optional secrets (by feature)

| Secret | Purpose | Required for |
|--------|---------|---------------|
| `GOOGLE_API_KEY` | Gemini API authentication | Repos using `vars.DEV_LEAD_ENGINE=gemini` |
| `GH_PAT` | GitHub token with Copilot scope | Repos using `vars.DEV_LEAD_ENGINE=copilot` |

Repos may require repo-specific secrets beyond this standard set.

---

## Labels — Standard Set

All repositories MUST have these labels configured. They fall into two groups: a
**fixed set** enumerated below, and a **derived family** (the persona opt-out labels)
computed from the persona manifests rather than hand-listed.

### Fixed set

| Label | Color | Purpose |
|-------|-------|---------|
| `security` | `#d93f0b` (red) | Security-related PRs and issues |
| `dependencies` | `#0075ca` (blue) | Dependency update PRs |
| `scorecard` | `#d93f0b` (red) | OpenSSF Scorecard findings (auto-created) |
| `bug` | `#d73a4a` (red) | Bug reports |
| `enhancement` | `#a2eeef` (teal) | Feature requests |
| `documentation` | `#0075ca` (blue) | Documentation changes |
| `in-progress` | `#fbca04` (yellow) | An agent is actively working this issue |
| `compliance-finding` | `#5319e7` (purple) | **Machine-owned.** Created and auto-closed by [`scripts/compliance-audit.sh`](../scripts/compliance-audit.sh). Do NOT hand-apply. |

> **`compliance-finding` is machine-owned (issue #1036).** The compliance audit
> creates this label and it is the **only** label the audit's auto-closer keys on:
> `close_resolved_issues()` closes an issue solely when it carries
> `compliance-finding`, is titled exactly `Compliance: <check>`, **and** its body
> carries the audit's generated-by marker. Do not hand-apply `compliance-finding`
> to an issue you do not want the audit to close. The human-facing
> `compliance-audit` label is safe to apply for triage — it no longer arms the
> closer.

### Derived family — persona opt-out labels (`<id>:hands-off`)

| Label | Color | Purpose |
|-------|-------|---------|
| `<id>:hands-off` (one per persona) | `#ededed` (grey) | Opt an item out of the `<id>` persona's automation entirely (per [persona-standards.md §4 rule 4](persona-standards.md)) |

This family is **derived, not enumerated.** [`scripts/apply-repo-settings.sh`](../scripts/apply-repo-settings.sh)
(`apply_labels()` → `persona_opt_out_label_configs()`) lists the persona directories
under `personas/<id>/` in [`combsmith/.github-private`](https://github.com/combsmith/.github-private)
and provisions each persona's `opt_out_label` (read from its `persona.yml`, defaulting
to the `<id>:hands-off` convention). The persona manifest is the index-of-record
([persona-standards.md §1.1](persona-standards.md)), so **onboarding a new persona
provisions its opt-out label automatically — no edit to the label list is required.**
Draft (`status: draft`) personas are included: being able to say "hands-off" is exactly
what a not-yet-stable persona needs.

> **`.github-private` is PUBLIC** (`private: false`, verified) despite its name, so the
> applier reads the manifests over the token it already uses for the rest of the run;
> no extra cross-repo auth is required.

All labels in this family share the single grey color `#ededed`, chosen to sit apart
from the functional labels above (which use red/blue/teal/yellow to signal category).

> **`dev-lead:hands-off` reconciliation.** `dev-lead:hands-off` already exists in
> repos but predates this mechanism — it was created ad hoc and appeared in neither
> the script nor this table (drift). It is now a member of this derived family: once
> the `dev-lead` persona is represented by a `personas/dev-lead/persona.yml` manifest,
> the applier provisions `dev-lead:hands-off` from that manifest like any other
> persona. The applier only creates/updates labels (never deletes), so the existing
> `dev-lead:hands-off` label is retained in the meantime.

---

## CODEOWNERS Standard

All repositories MUST have a `CODEOWNERS` file at `.github/CODEOWNERS`
(or `CODEOWNERS` at the repo root for repos with no `.github/` directory).

The full policy lives in [`codeowners-standard.md`](codeowners-standard.md).
Summary:

- The default owner line MUST be `* @combsmith/org-leads`
- Direct listings of users or bot accounts (e.g.,
  `@petry-projects-pr-review-agent`, `@combsmith-dependabot-automrg`) are
  **forbidden** — manage membership through the team instead
- GitHub Apps cannot be code owners (platform limitation); use machine-user
  accounts added to the team

### Standard Template

```gitignore
# CODEOWNERS
# Standard: https://github.com/combsmith/.github/blob/main/standards/codeowners-standard.md

* @combsmith/org-leads
```

Repos with finer-grained path ownership MUST include `@combsmith/org-leads`
on every owner line so the team can always satisfy `require_code_owner_review`.

---

## Applying to a New Repository

New repos are created from `combsmith/repo-template` and brought to compliance by
`scripts/bootstrap-new-repo.sh`, which applies the repository-level settings, rulesets,
labels, and CODEOWNERS checks this document describes (integration checks and the
selected-visibility secret grant remain manual); the three-step path is in
[AGENTS.md → Creating a new repository](../AGENTS.md#creating-a-new-repository).
The manual checklist that used to live here is superseded by that script and the
template's `BOOTSTRAP.md`.

Still unique to this document:

1. **Verify check names before requiring them.** The `code-quality` ruleset requires
   status checks by name; after the new repo's first `ci.yml` run, confirm the job names
   reported on the PR match the names the ruleset requires, and fix the workflow (not the
   ruleset) if they differ.
2. **Connect integrations.** Confirm CodeRabbit and SonarCloud (where applicable) are
   enabled for the new repo; SonarCloud project onboarding is not part of the bootstrap.

> **Note:** All standard CI secrets are configured at the org level and inherited
> automatically — see [Organization-Level Secrets](#organization-level-secrets-for-standard-ci).
> The one exception is the **selected-visibility** `INITIATIVES_APP_ID` /
> `INITIATIVES_APP_PRIVATE_KEY` pair, which an org admin grants per repo in step 2 of the
> AGENTS.md path.

---

## Organization-Level Workflows

The org runs several automated workflows across all repositories:

| Workflow | Schedule | Purpose | Details |
|----------|----------|---------|---------|
| **Actions Fleet Monitor** (`actions-fleet-monitor.yml` in `combsmith/.github-private`) | Daily, 6:00 UTC | Monitor health of all GitHub Actions workflows across the org | Tracks success/failure rates, duration percentiles (p50/p95), and assigns status (HEALTHY/WARNING/DEGRADED/CRITICAL) per workflow; creates issues when workflows have failures |
| **Org Scorecard Review** (`org-scorecard.yml`) | Weekly, Monday 9:00 UTC | Security posture scoring for all public repos via OpenSSF Scorecard | Creates/updates/closes GitHub Issues with findings; auto-closes when resolved |
| **CodeQL Audit** (`codeql-audit.yml`) | Weekly, Wednesday 17:02 UTC | Turns open CodeQL code-scanning alerts into one issue per repo × language family | Labeled `codeql-audit` + `dev-lead` + `priority:<level>`; auto-closes when resolved; skips alerts the compliance audit already files. See [ci-standards.md](ci-standards.md#codeql-audit-codeql-audityml) |
| **CodeRabbit Audit** (`coderabbit-audit.yml`) | Weekly, Thursday 17:01 UTC | Turns CodeRabbit Deep Scan findings into one issue per finding, in the repo that owns the code | Labeled `coderabbit-audit` + `needs-verification` + `security` + `priority:<level>`, never `dev-lead`; no finding detail in public output; closes only when CodeRabbit reports fixed or dismissed. See [ci-standards.md](ci-standards.md#coderabbit-audit-coderabbit-audityml) |
| **Org Standards Compliance Audit** (`compliance-audit-and-improvement.yml`) | Weekly, Friday 12:00 UTC | Deterministic audit of all repos against org standards + runtime health survey | Identifies missing workflows, misconfigured settings, stale PRs, security alerts; creates actionable issues labeled `dev-lead` for agent remediation |
| **Daily Org Status** (`daily-org-status.yml`) | Daily, 6:00 UTC | Org-wide health snapshot — PR counts, CI failures, dependency vulnerabilities | Reports via PR comments and workflow summary |
| **Dependency Audit** (`dependency-audit.yml`) | Per-repo CI (push/PR to `main`) | Multi-ecosystem dependency vulnerability scan (npm, pnpm, go, cargo, pip) | Fails the build when dependencies have known security advisories; adopted per-repo via the standard caller stub |

### Actions Fleet Monitor Details

The **Actions Fleet Monitor** runs daily and provides critical visibility into workflow health:

**Metrics tracked per workflow:**

- Total runs, successful runs, failed runs, cancelled runs (over lookback window)
- Failure rate (`failed / total`)
- Duration percentiles (p50 and p95)
- Health status: `HEALTHY` (0% failures), `WARNING` (>0%, ≤20%), `DEGRADED` (>20%, ≤50%), `CRITICAL` (>50%)

**Lookback window:** Defaults to 1 day; can be customized with `--field lookback_days=N` when running manually

**Results delivery:**

- Step Summary — workflow results table displayed in GitHub Actions UI (visible on every run)
- GitHub Issue — created in `.github-private` when any workflow has failed runs

**Manual trigger:**

```bash
gh workflow run actions-fleet-monitor.yml \
  --repo combsmith/.github-private \
  --field org=combsmith \
  --field lookback_days=7
```

This tool is essential for detecting CI flakiness, performance degradation, and systemic workflow issues before they impact development velocity.

**Ruleset bypass actors & legacy rulesets (remediated 2026-06-10):** a full
sweep (now enforced by `check_ruleset_bypass_actors()` and
`check_legacy_rulesets()`) found `.github-private` already compliant and every
other repo carrying findings — `code-quality` rulesets missing the
`combsmith-dependabot-automrg` bypass, `pr-quality` rulesets granting
`RepositoryAdmin` where `OrganizationAdmin` is required, and four deprecated
legacy rulesets still active. **All have been remediated.** A re-audit reports
**zero ruleset findings** across the fleet.

| Repository | Bypass actors | Legacy ruleset | Action taken |
|------------|:---:|:---:|-------|
| **.github-private** | ✅ | — | Already compliant |
| **.github** | ✅ | retired | `code-quality` dependabot bypass added; `protect-branches` deleted |
| **bmad-bgreat-suite** | ✅ | retired | `code-quality` bypass actors added; `protect-branches` deleted |
| **ContentTwin** | ✅ | — | `code-quality` dependabot bypass added; `pr-quality` OrganizationAdmin added |
| **broodly** | ✅ | — | `code-quality` dependabot bypass added; `pr-quality` OrganizationAdmin + dependabot added |
| **markets** | ✅ | — | `code-quality` bypass actors added; `pr-quality` OrganizationAdmin + dependabot added |
| **TalkTerm** | ✅ | retired | `code-quality` dependabot bypass added; redundant `main` ruleset deleted |
| **google-app-scripts** | ✅ | retired | `coverage` migrated into `code-quality`, then `protect-branches` deleted; `code-quality` bypass actors added |

> **Remediation:** see the [Ruleset Remediation Runbook](ruleset-remediation-runbook.md).
> Tooling: `scripts/fix-ruleset-bypass.sh` (bypass actors, least-destructive,
> dry-run capable) and `scripts/apply-rulesets.sh` (canonical `pr-quality` /
> `code-quality`). Legacy rulesets are retired with
> `gh api -X DELETE repos/combsmith/<repo>/rulesets/<id>` once
> `check_legacy_rulesets()` reports an empty migration delta.

---

## Audit & Compliance

### Compliance Audit Process

Every Friday at 12:00 UTC, the **Org Standards Compliance Audit** runs across all repositories:

1. **Deterministic compliance checks** (`scripts/compliance-audit.sh`) verify each repo meets org standards:
   - Required workflows present (CI, CodeQL, dev-lead agent, Dependabot, etc.)
   - Branch protection rules and rulesets correctly configured
   - Labels, CODEOWNERS, and settings match the standard
   - GitHub App auto-trigger preferences set correctly

2. **Runtime health survey** checks:
   - CI failures and flaky tests
   - Stale pull requests (open > 14 days)
   - Security alerts (CodeQL, Dependabot, secret scanning)
   - Dependency vulnerabilities

3. **Issue creation and categorization:**
   - Each finding becomes a GitHub Issue in the repository, labeled `compliance-finding`
     (machine-owned) plus `compliance-audit` (human triage) and `dev-lead` (agent pickup)
   - High-priority findings (errors) are escalated for immediate remediation
   - Fixed issues are auto-closed by the audit — but **only** issues that carry the
     machine-owned `compliance-finding` label, are titled `Compliance: <check>`, and
     carry the audit's generated-by marker (issue #1036). Hand-filed issues and the
     cross-repo umbrella are never auto-closed.
   - The audit is **read-only by default** and mutates issue/label state only when run
     with `--apply` / `COMPLIANCE_AUDIT_APPLY=true` (set by the workflow)

4. **Org-level summary and reporting:**
   - Overall compliance health report
   - Trend analysis and improvement suggestions
   - Published as a GitHub Issue in the `.github` repository

### Scorecard Results

The weekly [OpenSSF Scorecard](https://github.com/ossf/scorecard) audit via
[`org-scorecard.yml`](../.github/workflows/org-scorecard.yml) scans all public repos:

- Creates/updates GitHub Issues for findings (labeled `scorecard`)
- Auto-closes issues when checks reach a score of 10/10
- Produces a summary report in the workflow step summary

Scorecard findings should be reviewed and remediated per the
[OpenSSF Scorecard documentation](https://github.com/ossf/scorecard/blob/main/docs/checks.md).
