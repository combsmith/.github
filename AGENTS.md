# AGENTS.md — CombSmith Organization Standards

This file defines cross-cutting development standards for all repositories in the **combsmith** organization.
It follows the [AGENTS.md convention](https://agents.md/) and is intended to be imported by each repository's own AGENTS.md or CLAUDE.md.

> Individual repositories extend these standards with project-specific guidance. If a repo-level rule conflicts with this file, the repo-level rule takes precedence.

**On demand** sections live in [`docs/agents/`](docs/agents/README.md). Their rules still apply: read the doc when its trigger matches your task.

---

## Organization Standards

The full set of org standards lives at
**[`combsmith/.github/tree/main/standards/`](https://github.com/combsmith/.github/tree/main/standards)**.
Read the relevant standard *before* making changes that touch CI, repo settings, agent configuration, or labels.

| Topic | Standard | What it covers |
|-------|----------|----------------|
| **CI/CD workflows** | [`standards/ci-standards.md`](https://github.com/combsmith/.github/blob/main/standards/ci-standards.md) | Required workflows, action pinning, permissions, job naming, tech-stack patterns |
| **Standards versioning** | [`standards/standards-versioning.md`](https://github.com/combsmith/.github/blob/main/standards/standards-versioning.md) | How `standards/` is published as a versioned artifact: immutable `standards/vX.Y.Z` releases, the moving `standards/v1-stable` channel consumers pin, the idempotent cut script, and N-1 resolvability |
| **Workflow templates** | [`standards/workflows/`](https://github.com/combsmith/.github/tree/main/standards/workflows) | Copy-paste-ready templates: `agent-shield.yml`, `dev-lead.yml`, `dependabot-automerge.yml`, `dependabot-rebase.yml`, `dependency-audit.yml`, `feature-ideation.yml`, `nosonar-marker-gate.yml`, `codeql.yml` |
| **Agent configuration** | [`standards/agent-standards.md`](https://github.com/combsmith/.github/blob/main/standards/agent-standards.md) | CLAUDE.md / AGENTS.md / SKILL.md required structure, frontmatter rules, cross-references |
| **Repo settings + labels** | [`standards/github-settings.md`](https://github.com/combsmith/.github/blob/main/standards/github-settings.md) | Required settings, label set with exact colors, code-quality ruleset, branch protection |
| **Rulesets** | [`standards/rulesets/`](https://github.com/combsmith/.github/tree/main/standards/rulesets) | Codified source-of-truth JSON for the org rulesets (`pr-quality`, `code-quality`, `release-channel-tags`, `duplicate-decl-gate`), applied once at the org by `apply-rulesets.sh --org` |
| **Dependabot config** | [`standards/dependabot-policy.md`](https://github.com/combsmith/.github/blob/main/standards/dependabot-policy.md) and [`standards/dependabot/`](https://github.com/combsmith/.github/tree/main/standards/dependabot) | Per-ecosystem dependabot.yml templates and policy |
| **Advanced Security (GHAS)** | [`standards/advanced-security.md`](https://github.com/combsmith/.github/blob/main/standards/advanced-security.md) | Org-wide GHAS enablement via the "GitHub recommended" code security configuration, licensing model, and how to verify push protection actually enforces |
| **Supply chain** | [`standards/supply-chain.md`](https://github.com/combsmith/.github/blob/main/standards/supply-chain.md) | SBOM, build provenance attestation and PR-time dependency review: scope (artifact-publishing repos), templates, exemptions, warn → enforce rollout |
| **Push protection** | [`standards/push-protection.md`](https://github.com/combsmith/.github/blob/main/standards/push-protection.md) | Secret scanning + push protection, local gitleaks hooks, CI secret-scan job, incident response |
| **Ruleset remediation** | [`standards/ruleset-remediation-runbook.md`](https://github.com/combsmith/.github/blob/main/standards/ruleset-remediation-runbook.md) | Manual admin-token procedure for ruleset bypass-actor + legacy-ruleset findings (snapshot → fix → migrate-then-delete → verify → rollback) |
| **PR limits** | [`standards/pr-limits.md`](https://github.com/combsmith/.github/blob/main/standards/pr-limits.md) | Org-wide soft cap on concurrent open automation PRs: source-of-truth (`pr-limits.json`), source-side apply path (`pr-limit-gate.sh`), exempt-actor rationale, operator runbook |
| **Agent rate limits** | [`standards/agent-rate-limits.md`](https://github.com/combsmith/.github/blob/main/standards/agent-rate-limits.md) | Per-agent-type rate limits + circuit breakers and the org-wide Claude token-budget breaker: source-of-truth (`agent-rate-limits.json`), ADR decision record, exempt-actor rationale, operator runbook |
| **Commercial support** | [`standards/commercial-support-standard.md`](https://github.com/combsmith/.github/blob/main/standards/commercial-support-standard.md) | Standard commercial support, enterprise SLA, custom engineering, and dual-licensing language via CombSmith LLC |

**When fixing a compliance finding, the rule is: read the standard, then copy
the template — do not generate from scratch.** Anything generated from scratch
is, by definition, drift from the standard. If a needed standard or template
is missing, file an issue against `combsmith/.github` rather than
diverging silently.

### What lives where — `.github` vs `.github-private`

**On demand:** read [`docs/agents/repo-boundaries.md`](docs/agents/repo-boundaries.md) before adding a standard, ruleset or org-wide script.

## Creating a new repository

**On demand:** read [`docs/agents/creating-a-new-repository.md`](docs/agents/creating-a-new-repository.md) when creating or bootstrapping a repository.

## This repository (`combsmith/.github`)

Applies only when working in `combsmith/.github` itself. It holds this file, `standards/` (canonical standards and
templates), `docs/agents/`, `profile/` (org profile README) and `scripts/` (used by CI). Stack: Bash, YAML, Markdown, Python.

- Read the relevant standard in `standards/` before fixing a compliance finding.
- Copy templates in `standards/workflows/` verbatim; never regenerate them.
- Look up action-pinning SHAs via the GitHub API; never guess them.
- Read `standards/ci-standards.md` before changing any file in `.github/workflows/`.

---

## Project Context

- **Assume brownfield.** When exploring a repo, check for existing source code before assuming it is greenfield.
Look at all directories, worktrees, and non-main branches before concluding that code does not exist.

---

## Git Workflow

### Branch Creation

- **Always base new branches off the default branch (`main`)** (not off other feature or PR branches) unless explicitly told otherwise.
- Before creating a branch, ensure your working directory is clean (commit or stash any changes), then run:

  ```bash
  git checkout main && git pull origin main
  ```

### Branch Switching

- **Before switching branches, always commit or stash current work.** Git usually prevents checkouts that would overwrite local changes,
but forced operations (e.g., `git checkout -f` or `git reset --hard`) or resolving conflicts incorrectly can cause you to lose or misplace work.
- After switching, verify you are on the correct branch with `git branch --show-current` before making any changes.

---

## Development Environment

**On demand:** read [`docs/agents/development-environment.md`](docs/agents/development-environment.md) when asked to run or launch an app.

---

## Test-Driven Development (TDD)

- **TDD is mandatory.** Write tests before implementing features or bug fixes. Include tests in the same PR as the implementation.
- **Achieve and maintain excellent test coverage.** Verify locally before pushing. PRs that reduce coverage below repo-defined thresholds will be rejected.
- **NEVER use `.skip()` to avoid failing tests.** If tests fail, fix them. If functionality cannot be directly tested, extract testable logic and test the extraction.
- **NEVER add coverage-ignore comments** (e.g., `/* istanbul ignore next */`, `/* c8 ignore next */`, `// v8 ignore next`) to artificially boost coverage.
  If code is difficult to test, improve mocking strategies or adjust thresholds instead.
- Unit tests MUST be fast, deterministic, and not access external networks.
- Integration tests are allowed but MUST be clearly marked. They may be skipped locally during rapid iteration, but CI MUST always run them (for example, in a separate job or scheduled workflow).
- Mock external services using project-provided helpers where available.

### Decision Logic Lives in a Pure, Tested Script

**On demand:** read [`docs/agents/decision-logic.md`](docs/agents/decision-logic.md) when writing or changing a workflow or script that makes a decision.

---

## End-to-End Testing — Validate Real Functional Requirements

**On demand:** read [`docs/agents/e2e-testing.md`](docs/agents/e2e-testing.md) when writing or reviewing end-to-end tests.

---

## Pre-Commit Quality Checks

Before every commit, agents MUST run and pass the project's full check suite. At minimum:

1. **Format** — run the project's formatter (e.g., `prettier`, `gofmt`)
2. **Lint** — run the project's linter with zero warnings/errors
3. **Type check** — if applicable (e.g., `tsc --noEmit`)
4. **Tests** — run the full test suite with coverage (during iteration, run specific tests for speed — see Agent Operation Guidance)

Pre-commit hooks may not run in agent sessions — apply formatting and checks manually.

---

## Code Style & Commits

- Follow existing code style and lint rules in each repository.
- Keep commits small and focused — include tests with behavior changes.
- Do not introduce new linting, formatting, or build tooling unless essential and approved.
- Follow the repository's established naming conventions.

---

## Coding Standards & Principles

All repositories MUST follow these software engineering principles. They apply to every language, framework, and layer in the stack.
Repository-level AGENTS.md or CLAUDE.md files may specify how each principle maps to project-specific patterns — those specifics take precedence over the general guidance here.

**On demand:** read [`docs/agents/coding-principles.md`](docs/agents/coding-principles.md) when designing or refactoring code (SOLID, CLEAN, DRY, DDD, KISS, YAGNI, boundaries, layering, layout).

### Fail Loud, Never Fake

Prefer a visible failure over a silent fallback. A crashed system with a stack trace is a 5-minute fix; a system silently
returning fake data is a full day lost — and only discovered after the wrong data has caused downstream problems.

**Priority order when something can fail:**

1. **Works correctly** with real data.
2. **Falls back visibly** — degraded mode is signaled by a banner, log warning, metadata flag, or response field. The caller can tell.
3. **Fails with a clear error** — exception, non-zero exit, error response. The failure is observable.
4. **Silently degrades to look "fine"** — never acceptable.

**Forbidden patterns:**

- Bare `except:` / `catch (e) {}` blocks that swallow errors and return empty or default values with no logging.
- Generating plausible-looking sample, mock, or placeholder data when a real fetch, query, or computation fails.
- Returning hardcoded "success" responses from a function whose real work errored.
- Reporting "I've set up X" or "X is working" when X actually failed and a fallback was substituted.
- Disabling, skipping, or weakening tests to make a failing run look green.

**Disclosed fallbacks are fine.** A local model stepping in when a cloud API is down is good engineering — *as long as the
caller can tell.* Examples of acceptable disclosure: a `degraded: true` field on the response, a `WARN` log line with the
reason, a UI banner ("Showing cached data from 2h ago"), a metric increment on a `fallback_used` counter.

**Agentic directives:**

1. NEVER swallow an exception to keep output looking successful. Surface it, log it, or propagate it.
2. NEVER substitute synthetic, sample, or placeholder data for a failed real fetch without an explicit, disclosed fallback path.
3. NEVER report a task as complete if any step errored. Report the actual state — including what failed and why — even when the failure is inconvenient.
4. When adding a fallback, ALWAYS make it observable: log line, response flag, metric, or user-visible indicator.
5. When a test fails, fix the underlying cause. Do not delete, skip, or relax the assertion to make it pass.

### Breaking Changes — Human Approval Required

**On demand:** read [`docs/agents/breaking-changes.md`](docs/agents/breaking-changes.md) before removing, renaming or reshaping anything others depend on,
including tightening validation or changing behaviour. Breaking changes need explicit human approval.

---

## Pull Request Reviews

- When addressing PR review comments, **mark each resolved comment thread as Resolved** on GitHub after the fix is pushed.
- Use the GitHub GraphQL API via `gh api graphql` with the `resolveReviewThread` mutation:

  ```bash
  gh api graphql -f query='mutation { resolveReviewThread(input: {threadId: "PRRT_..."}) { thread { id isResolved } } }'
  ```

  Retrieve thread IDs first with a `reviewThreads` query on the pull request.
- Resolve all addressed threads in one pass after pushing the fix commit.

---

## Security & Secrets

- **Never commit secrets.** Use environment variables, GitHub Actions secrets, or an external secret manager.
- Do not commit `.env` files, credentials, API keys, or tokens.
- Request maintainer review for changes requiring elevated permissions or access to sensitive data.

---

## BMAD Method — Spec-Driven Development

**On demand:** read [`docs/agents/bmad.md`](docs/agents/bmad.md) when the repo uses BMAD or you plan a feature.

---

## CI Quality Gates — Required Checks

**On demand:** read [`docs/agents/ci-quality-gates.md`](docs/agents/ci-quality-gates.md) before opening or merging a PR, or when a check blocks a merge.

---

## Multi-Agent Isolation — Git Worktrees

**On demand:** read [`docs/agents/multi-agent-isolation.md`](docs/agents/multi-agent-isolation.md) when several agents share a repo, or you set up a worktree.

---

## Multi-Agent Issue Coordination

**On demand:** read [`docs/agents/issue-coordination.md`](docs/agents/issue-coordination.md) before working any GitHub issue or compliance finding (claim-before-work).

---

## Stacked PRs for Epic/Feature Development

**On demand:** read [`docs/agents/stacked-prs.md`](docs/agents/stacked-prs.md) when planning or working a stack of dependent epic or feature PRs.

---

## Agent Operation Guidance

- Prefer interactive or dev commands when iterating; avoid running production-only commands from an agent session.
- Keep dependencies and lockfiles in sync.
- Prefer small, focused commands — run specific tests rather than the full suite when iterating (the full suite is still required before committing; see Pre-Commit Quality Checks).
- Document project-specific dev/test/run commands and required environment variables in the repo's own AGENTS.md or README.
- Every repository-level AGENTS.md or README MUST include sections following this template:

  ```markdown
  ## Local Development Commands
  - Install: `<install command>`
  - Dev run: `<dev command>`
  - Test: `<test command>`
  - Lint: `<lint command>`
  - Typecheck (if applicable): `<typecheck command>`

  ## Required Environment Variables
  - `VAR_NAME`: purpose, allowed values, example
  ```

---

## Structured Logging

**On demand:** read [`docs/agents/structured-logging.md`](docs/agents/structured-logging.md) when adding or changing service logging, or adding an HTTP/GraphQL handler.

---

## CQRS — Command Query Responsibility Segregation

**On demand:** read [`docs/agents/cqrs.md`](docs/agents/cqrs.md) when adding commands, queries, events, projections or GraphQL mutations, or deciding whether to use CQRS.

---

## References

- AGENTS.md convention: <https://agents.md/>
- BMAD Method: <https://github.com/bmad-code-org/BMAD-METHOD>
- Organization: <https://github.com/combsmith>
