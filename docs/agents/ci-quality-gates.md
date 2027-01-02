# CI Quality Gates — Required Checks

> Moved from [`AGENTS.md`](../../AGENTS.md) → *CI Quality Gates — Required Checks* word for word (#1737).
> Read this before opening, fixing or merging a pull request, or when a required check or ruleset blocks a merge.

All repositories MUST configure and enforce the following CI checks. PRs cannot be merged until all checks pass.

## Security & Code Analysis

| Check | Tool | Purpose |
|-------|------|---------|
| **Static analysis (SAST)** | [CodeQL](https://github.com/github/codeql-action) | Detect security vulnerabilities, bugs, and anti-patterns |
| **Code quality** | [SonarCloud](https://sonarcloud.io/) | Maintainability, reliability, security hotspots, duplication |

## Automated Code Review

| Check | Tool | Purpose |
|-------|------|---------|
| **AI code review** | [CodeRabbit](https://coderabbit.ai/) | Automated PR review for logic errors, best practices, and suggestions |
| **AI code review** | [GitHub Copilot](https://docs.github.com/en/copilot/using-github-copilot/code-review/using-copilot-code-review) | Copilot code review for security, performance, and correctness |

## Code Quality

| Check | Tool | Purpose |
|-------|------|---------|
| **Linting** | Project linter (ESLint, golangci-lint, etc.) | Zero warnings, zero errors |
| **Formatting** | Project formatter (Prettier, gofmt, etc.) | Consistent code style |
| **Type checking** | Language type checker (tsc, etc.) | Type safety (where applicable) |

## Testing

| Check | Tool | Purpose |
|-------|------|---------|
| **Unit & integration tests** | Project test framework (Jest, Vitest, etc.) | All tests must pass |
| **Code coverage** | Coverage reporter | Must meet repo-defined thresholds; PRs that reduce coverage are rejected |

## Enforcement

- All checks above are configured as **required status checks** on the default branch.
- **Iterate until all CI checks pass.** Before requesting review or marking a PR as ready:
  - Run all checks locally (format, lint, typecheck, tests, coverage)
  - If any check fails in CI, investigate locally, fix the issue, and re-run
  - Continue iterating until all checks pass both locally and in CI
- Never bypass CI gates or weaken thresholds to make a PR pass.
- Address CodeRabbit and Copilot review comments the same way you address human reviewer comments — fix or explicitly justify skipping with a reply.

## Branch Protection & Repository Rulesets

This org enforces branch protection via **classic branch protection rules** and **repository rulesets** on all repos. Both layers are active and additive — the strictest requirement wins.

### Classic Branch Protection (all repos)

| Setting | Value |
|---------|-------|
| **Required status checks** | Repo-specific (see table below) |
| **Require branches to be up to date** | `strict: false` in the org rulesets (the strict flip, 2026-12-30) |
| **Merge queue** | The `merge-queue` ruleset, repo-level on each repo (org rulesets cannot carry `merge_queue` on Team). Live on ring 0 (`.github-private`, `.github`), widened ring by ring (ADR §6.1 step 3) |
| **Require approving reviews** | 1 |
| **Dismiss stale reviews** | No |
| **Require code owner reviews** | No |
| **Enforce for admins** | Yes |
| **Allow force pushes** | No |
| **Allow deletions** | No |

The strict flip and the merge queue are the target state of the [merge-queue ADR](../initiatives/merge-queue-adr.md) (2026-12-27).
The strict flip ran on 2026-12-30, ahead of the fleet rollout, by the Maintainer's decision, so the org rulesets no longer require branches to be up to date.
A repo-level ruleset (`repo-required-checks`, or a repo copy of `code-quality`) keeps strict until the weekly self-heal re-applies it (ADR §6.1 step 4).
Where the queue is live, it tests each PR against the latest `main`, and every required check must report on `merge_group`.

### Required Status Checks by Repo

This table covers classic branch protection only. Only the `organizerbot` row was verified (2026-12-28).
The other rows have not been re-verified and may no longer match live branch protection.
The checks the org ruleset requires are separate.
They apply to every repo except the documented exclusions
(`software-factory`, `software-factory-canary`, `software-factory-control-room` and GHSA temporary forks).
See the [coverage table](../../standards/github-settings.md#org-rulesets)
and [github-settings.md § code-quality](../../standards/github-settings.md#code-quality--required-checks-ruleset-all-repositories).

| Repo | Required Checks |
|------|----------------|
| **broodly** | `Analyze` (CodeQL) |
| **markets** | `SonarCloud`, `claude` |
| **organizerbot** | `build-and-test` |
| **TalkTerm** | `Analyze (Python)` (CodeQL) |
| **ContentTwin** | `SonarCloud` |

### Repository Rulesets — `pr-quality` (all repos)

| Setting | Value |
|---------|-------|
| **Required approving reviews** | 1 |
| **Required review thread resolution** | **Yes** — all review comment threads must be marked Resolved before merge |
| **Dismiss stale reviews on push** | **Yes** — prevents regular reviews from being bypassed after branch updates (does not apply to bypass actors or org admin overrides) |
| **Require code owner review** | **Yes** — requires approval from a [CODEOWNERS Standard](../../standards/github-settings.md#codeowners-standard)-defined owner |
| **Require last push approval** | **Yes** — ensures a different person reviews substantive changes; the Dependabot rebase workflow updates branches and directly merges via its bypass actor, bypassing the re-approval requirement |
| **Allowed merge methods** | Squash only |

> **Code scanning merge protection (all repos):** `code-quality` also carries a `code_scanning` rule — CodeQL, security alerts `medium_or_higher`, alerts `errors` —
> so a security alert below `high` cannot merge silently.
> A stricter threshold is compliant and never lowered. See [github-settings.md § Code scanning merge protection](../../standards/github-settings.md#code-scanning-merge-protection-all-repositories).

### SonarCloud Check Names

SonarCloud check names may not match exactly across repos — expect check name mismatches. If a merge is blocked by a "check expected" error,
first identify the exact required check name(s), the actual check name reported, and the `app_id`. Then fix the branch protection configuration.
Use `gh pr merge --admin` only with explicit user approval and only after confirming all intended quality gates have passed.

### Thread Resolution Policy

- **All review threads must be resolved before merge.** This is enforced by the `pr-quality` ruleset.
- Agents MUST address and resolve Copilot, CodeRabbit, and human review comments before merging.
- For Dependabot auto-merge: the auto-merge workflow automatically resolves AI reviewer threads on patch/minor dependency bumps.
- **Do not retry a failing merge more than twice** without telling the user what is blocking it. Surface the specific check name, status, and reason before any override is considered.

### Dependabot Auto-Merge

The `dependabot-automerge.yml` workflow handles automatic merging of Dependabot PRs:

| Behavior | Detail |
|----------|--------|
| **Eligible updates** | Patch and minor bumps, direct or indirect; GitHub Actions bumps of any size |
| **Major version bumps** | Outside GitHub Actions, require manual review and approval, indirect dependencies and grouped PRs included |
| **Merge strategy** | `gh pr merge --squash --auto` (queues merge until all checks pass) |
| **AI reviewers** | Copilot/CodeRabbit threads are auto-resolved by the workflow |
| **Approval** | GitHub App token provides the required approving review |

### Pull Request Limits (automation open-PR cap)

The org enforces a **soft ceiling on concurrent open, non-draft automation PRs
org-wide** so automation cannot outrun merge throughput and inflate the
auto-rebase fan-out. Full standard, rationale, and operator runbook:
[`standards/pr-limits.md`](https://github.com/combsmith/.github/blob/main/standards/pr-limits.md).

- **GitHub has no native "max open PRs" surface** (no repo setting, org setting,
  or ruleset rule — verified in the [ADR](https://github.com/combsmith/.github/blob/main/docs/initiatives/pull-request-limits-adr.md)),
  so this is enforced **source-side** by [`scripts/lib/pr-limit-gate.sh`](https://github.com/combsmith/.github/blob/main/scripts/lib/pr-limit-gate.sh):
  a PR-creating workflow asks the gate before opening a PR and **defers** (never
  fails or closes) when the queue is at the cap. Live-path wiring is Story 3 (#508).
- **The signed-off default value lives only in [`standards/pr-limits.json`](https://github.com/combsmith/.github/blob/main/standards/pr-limits.json)** —
  the single source of truth for the default. Read it with `jq`; never hardcode or restate it.
- **Runtime override (the operational lever):** the org-level Actions variable `PR_LIMITS_ORG_CAP`
  (positive integer) overrides the file value without a code change; invalid or
  unset falls back to the file. Pass it via `vars.PR_LIMITS_ORG_CAP` (see
  [`standards/pr-limits.md` §2.1](https://github.com/combsmith/.github/blob/main/standards/pr-limits.md)).

> **Exempt actors are sanctioned policy, not drift.** `dependabot[bot]`,
> `OrganizationAdmin`, `@combsmith/org-leads`, the `combsmith-dependabot-automrg`
> app, and `security`-labeled PRs are on the cap's exempt list — never blocked
> and never counted. This mirrors the ruleset bypass-actor allowance (see
> [Ruleset remediation](https://github.com/combsmith/.github/blob/main/standards/ruleset-remediation-runbook.md)):
> `dependabot[bot]` is already bounded by its own per-ecosystem
> `open-pull-requests-limit` (so counting it here would double-cap and could
> starve a security PR), the human/admin actors are break-glass and maintainer
> traffic, and the app only operates on existing PRs. A compliance audit should
> treat these as intentional exemptions. To change the cap or the exempt list,
> follow the runbook in [`standards/pr-limits.md`](https://github.com/combsmith/.github/blob/main/standards/pr-limits.md).
