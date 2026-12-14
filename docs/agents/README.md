# AGENTS.md on-demand docs

The org [`AGENTS.md`](../../AGENTS.md) holds only the rules that apply in every session, so it stays under 16 KB
(#1737). Every other section was moved here word for word. Its old heading in `AGENTS.md` keeps a one-line
**On demand** pointer that says when to read it. Links to a moved `##` heading still find that pointer; links to a
`###` heading inside a moved section now land at the top of `AGENTS.md` and must point at the topic doc instead.

## Topic docs

| Doc | When to read it |
|-----|-----------------|
| [`bmad.md`](bmad.md) | Read this when the repo uses BMAD, or when planning or implementing a feature, epic or story. |
| [`breaking-changes.md`](breaking-changes.md) | Read this before removing, renaming or changing the shape of anything another caller, consumer or test depends on, including tightening validation or changing behaviour. |
| [`ci-quality-gates.md`](ci-quality-gates.md) | Read this before opening, fixing or merging a pull request, or when a required check or ruleset blocks a merge. |
| [`coding-principles.md`](coding-principles.md) | Read this when designing or refactoring code: it holds SOLID, CLEAN, DRY, DDD, KISS, YAGNI, defensive coding, separation of concerns and code organization. |
| [`cqrs.md`](cqrs.md) | Read this when adding commands, queries, events, projections or GraphQL mutations, or deciding whether to use CQRS. |
| [`creating-a-new-repository.md`](creating-a-new-repository.md) | Read this when creating or bootstrapping a new repository. |
| [`decision-logic.md`](decision-logic.md) | Read this when writing or changing a reusable workflow or script that makes a decision (gate, verdict, routing). |
| [`development-environment.md`](development-environment.md) | Read this when asked to run or launch an app. |
| [`e2e-testing.md`](e2e-testing.md) | Read this when writing or reviewing end-to-end tests. |
| [`issue-coordination.md`](issue-coordination.md) | Read this before working any GitHub issue or compliance finding (claim-before-work). |
| [`multi-agent-isolation.md`](multi-agent-isolation.md) | Read this when more than one agent works on the same repository, or when setting up a worktree. |
| [`repo-boundaries.md`](repo-boundaries.md) | Read this before adding a standard, ruleset or org-wide script, to decide whether it belongs in `.github` or `.github-private`. |
| [`stacked-prs.md`](stacked-prs.md) | Read this when planning or working a stack of dependent epic or feature PRs. |
| [`structured-logging.md`](structured-logging.md) | Read this when adding or changing logging in a service, or adding an HTTP/GraphQL handler. |

## Where each old heading went

Every heading of the pre-split `AGENTS.md`, in its original order. `tests/agents_md_split.bats` fails if a heading
is missing from this table or from both `AGENTS.md` and the docs here.

| Old parent section | Old heading | New place |
|--------------------|-------------|-----------|
| — | Organization Standards | [`AGENTS.md` (core)](../../AGENTS.md#organization-standards) |
| Organization Standards | What lives where — `.github` vs `.github-private` | [`docs/agents/repo-boundaries.md`](repo-boundaries.md#what-lives-where--github-vs-github-private) |
| — | Creating a new repository | [`docs/agents/creating-a-new-repository.md`](creating-a-new-repository.md#creating-a-new-repository) |
| — | Project Context | [`AGENTS.md` (core)](../../AGENTS.md#project-context) |
| — | Git Workflow | [`AGENTS.md` (core)](../../AGENTS.md#git-workflow) |
| Git Workflow | Branch Creation | [`AGENTS.md` (core)](../../AGENTS.md#branch-creation) |
| Git Workflow | Branch Switching | [`AGENTS.md` (core)](../../AGENTS.md#branch-switching) |
| — | Development Environment | [`docs/agents/development-environment.md`](development-environment.md#development-environment) |
| — | Test-Driven Development (TDD) | [`AGENTS.md` (core)](../../AGENTS.md#test-driven-development-tdd) |
| Test-Driven Development (TDD) | Decision Logic Lives in a Pure, Tested Script | [`docs/agents/decision-logic.md`](decision-logic.md#decision-logic-lives-in-a-pure-tested-script) |
| — | End-to-End Testing — Validate Real Functional Requirements | [`docs/agents/e2e-testing.md`](e2e-testing.md#end-to-end-testing--validate-real-functional-requirements) |
| End-to-End Testing — Validate Real Functional Requirements | What E2E Tests MUST Do | [`docs/agents/e2e-testing.md`](e2e-testing.md#what-e2e-tests-must-do) |
| End-to-End Testing — Validate Real Functional Requirements | Forbidden Patterns | [`docs/agents/e2e-testing.md`](e2e-testing.md#forbidden-patterns) |
| End-to-End Testing — Validate Real Functional Requirements | Test Structure — Arrange, Act, Assert, Verify, Cleanup | [`docs/agents/e2e-testing.md`](e2e-testing.md#test-structure--arrange-act-assert-verify-cleanup) |
| End-to-End Testing — Validate Real Functional Requirements | Test Design Patterns | [`docs/agents/e2e-testing.md`](e2e-testing.md#test-design-patterns) |
| End-to-End Testing — Validate Real Functional Requirements | API E2E | [`docs/agents/e2e-testing.md`](e2e-testing.md#api-e2e) |
| End-to-End Testing — Validate Real Functional Requirements | Backend E2E | [`docs/agents/e2e-testing.md`](e2e-testing.md#backend-e2e) |
| End-to-End Testing — Validate Real Functional Requirements | Frontend E2E (Web and Mobile) | [`docs/agents/e2e-testing.md`](e2e-testing.md#frontend-e2e-web-and-mobile) |
| End-to-End Testing — Validate Real Functional Requirements | Agentic Directives | [`docs/agents/e2e-testing.md`](e2e-testing.md#agentic-directives) |
| — | Pre-Commit Quality Checks | [`AGENTS.md` (core)](../../AGENTS.md#pre-commit-quality-checks) |
| — | Code Style & Commits | [`AGENTS.md` (core)](../../AGENTS.md#code-style--commits) |
| — | Coding Standards & Principles | [`AGENTS.md` (core)](../../AGENTS.md#coding-standards--principles) |
| Coding Standards & Principles | SOLID Principles | [`docs/agents/coding-principles.md`](coding-principles.md#solid-principles) |
| Coding Standards & Principles | CLEAN Code | [`docs/agents/coding-principles.md`](coding-principles.md#clean-code) |
| Coding Standards & Principles | DRY — Don't Repeat Yourself | [`docs/agents/coding-principles.md`](coding-principles.md#dry--dont-repeat-yourself) |
| Coding Standards & Principles | DDD — Domain-Driven Design | [`docs/agents/coding-principles.md`](coding-principles.md#ddd--domain-driven-design) |
| Coding Standards & Principles | KISS — Keep It Simple | [`docs/agents/coding-principles.md`](coding-principles.md#kiss--keep-it-simple) |
| Coding Standards & Principles | YAGNI — You Aren't Gonna Need It | [`docs/agents/coding-principles.md`](coding-principles.md#yagni--you-arent-gonna-need-it) |
| Coding Standards & Principles | Defensive Coding at System Boundaries | [`docs/agents/coding-principles.md`](coding-principles.md#defensive-coding-at-system-boundaries) |
| Coding Standards & Principles | Fail Loud, Never Fake | [`AGENTS.md` (core)](../../AGENTS.md#fail-loud-never-fake) |
| Coding Standards & Principles | Separation of Concerns | [`docs/agents/coding-principles.md`](coding-principles.md#separation-of-concerns) |
| Coding Standards & Principles | Breaking Changes — Human Approval Required | [`docs/agents/breaking-changes.md`](breaking-changes.md#breaking-changes--human-approval-required) |
| Coding Standards & Principles | Code Organization | [`docs/agents/coding-principles.md`](coding-principles.md#code-organization) |
| — | Pull Request Reviews | [`AGENTS.md` (core)](../../AGENTS.md#pull-request-reviews) |
| — | Security & Secrets | [`AGENTS.md` (core)](../../AGENTS.md#security--secrets) |
| — | BMAD Method — Spec-Driven Development | [`docs/agents/bmad.md`](bmad.md#bmad-method--spec-driven-development) |
| BMAD Method — Spec-Driven Development | Setup | [`docs/agents/bmad.md`](bmad.md#setup) |
| BMAD Method — Spec-Driven Development | Required Workflow | [`docs/agents/bmad.md`](bmad.md#required-workflow) |
| BMAD Method — Spec-Driven Development | BMAD Agents Available | [`docs/agents/bmad.md`](bmad.md#bmad-agents-available) |
| — | CI Quality Gates — Required Checks | [`docs/agents/ci-quality-gates.md`](ci-quality-gates.md#ci-quality-gates--required-checks) |
| CI Quality Gates — Required Checks | Security & Code Analysis | [`docs/agents/ci-quality-gates.md`](ci-quality-gates.md#security--code-analysis) |
| CI Quality Gates — Required Checks | Automated Code Review | [`docs/agents/ci-quality-gates.md`](ci-quality-gates.md#automated-code-review) |
| CI Quality Gates — Required Checks | Code Quality | [`docs/agents/ci-quality-gates.md`](ci-quality-gates.md#code-quality) |
| CI Quality Gates — Required Checks | Testing | [`docs/agents/ci-quality-gates.md`](ci-quality-gates.md#testing) |
| CI Quality Gates — Required Checks | Enforcement | [`docs/agents/ci-quality-gates.md`](ci-quality-gates.md#enforcement) |
| CI Quality Gates — Required Checks | Branch Protection & Repository Rulesets | [`docs/agents/ci-quality-gates.md`](ci-quality-gates.md#branch-protection--repository-rulesets) |
| CI Quality Gates — Required Checks | Classic Branch Protection (all repos) | [`docs/agents/ci-quality-gates.md`](ci-quality-gates.md#classic-branch-protection-all-repos) |
| CI Quality Gates — Required Checks | Required Status Checks by Repo | [`docs/agents/ci-quality-gates.md`](ci-quality-gates.md#required-status-checks-by-repo) |
| CI Quality Gates — Required Checks | Repository Rulesets — `pr-quality` (all repos) | [`docs/agents/ci-quality-gates.md`](ci-quality-gates.md#repository-rulesets--pr-quality-all-repos) |
| CI Quality Gates — Required Checks | SonarCloud Check Names | [`docs/agents/ci-quality-gates.md`](ci-quality-gates.md#sonarcloud-check-names) |
| CI Quality Gates — Required Checks | Thread Resolution Policy | [`docs/agents/ci-quality-gates.md`](ci-quality-gates.md#thread-resolution-policy) |
| CI Quality Gates — Required Checks | Dependabot Auto-Merge | [`docs/agents/ci-quality-gates.md`](ci-quality-gates.md#dependabot-auto-merge) |
| CI Quality Gates — Required Checks | Pull Request Limits (automation open-PR cap) | [`docs/agents/ci-quality-gates.md`](ci-quality-gates.md#pull-request-limits-automation-open-pr-cap) |
| — | Multi-Agent Isolation — Git Worktrees | [`docs/agents/multi-agent-isolation.md`](multi-agent-isolation.md#multi-agent-isolation--git-worktrees) |
| Multi-Agent Isolation — Git Worktrees | Rules | [`docs/agents/multi-agent-isolation.md`](multi-agent-isolation.md#rules) |
| Multi-Agent Isolation — Git Worktrees | Detecting File Overlap | [`docs/agents/multi-agent-isolation.md`](multi-agent-isolation.md#detecting-file-overlap) |
| Multi-Agent Isolation — Git Worktrees | Worktree Naming Convention | [`docs/agents/multi-agent-isolation.md`](multi-agent-isolation.md#worktree-naming-convention) |
| Multi-Agent Isolation — Git Worktrees | Tool-Specific Setup | [`docs/agents/multi-agent-isolation.md`](multi-agent-isolation.md#tool-specific-setup) |
| Multi-Agent Isolation — Git Worktrees | Environment & Dependencies | [`docs/agents/multi-agent-isolation.md`](multi-agent-isolation.md#environment--dependencies) |
| Multi-Agent Isolation — Git Worktrees | Cleanup | [`docs/agents/multi-agent-isolation.md`](multi-agent-isolation.md#cleanup) |
| Multi-Agent Isolation — Git Worktrees | Repository Configuration | [`docs/agents/multi-agent-isolation.md`](multi-agent-isolation.md#repository-configuration) |
| Multi-Agent Isolation — Git Worktrees | Multi-Repo Orchestration | [`docs/agents/multi-agent-isolation.md`](multi-agent-isolation.md#multi-repo-orchestration) |
| Multi-Agent Isolation — Git Worktrees | Coordination Checklist (for humans orchestrating multiple agents) | [`docs/agents/multi-agent-isolation.md`](multi-agent-isolation.md#coordination-checklist-for-humans-orchestrating-multiple-agents) |
| — | Multi-Agent Issue Coordination | [`docs/agents/issue-coordination.md`](issue-coordination.md#multi-agent-issue-coordination) |
| Multi-Agent Issue Coordination | Claim-Before-Work Protocol | [`docs/agents/issue-coordination.md`](issue-coordination.md#claim-before-work-protocol) |
| Multi-Agent Issue Coordination | File-Conflict Check | [`docs/agents/issue-coordination.md`](issue-coordination.md#file-conflict-check) |
| Multi-Agent Issue Coordination | Compliance Umbrella Issues | [`docs/agents/issue-coordination.md`](issue-coordination.md#compliance-umbrella-issues) |
| — | Stacked PRs for Epic/Feature Development | [`docs/agents/stacked-prs.md`](stacked-prs.md#stacked-prs-for-epicfeature-development) |
| Stacked PRs for Epic/Feature Development | How It Works | [`docs/agents/stacked-prs.md`](stacked-prs.md#how-it-works) |
| Stacked PRs for Epic/Feature Development | Rules for Stacked Epic/Feature PRs | [`docs/agents/stacked-prs.md`](stacked-prs.md#rules-for-stacked-epicfeature-prs) |
| Stacked PRs for Epic/Feature Development | Workflow — Planning the Stack | [`docs/agents/stacked-prs.md`](stacked-prs.md#workflow--planning-the-stack) |
| Stacked PRs for Epic/Feature Development | Workflow — Implementing the Stack | [`docs/agents/stacked-prs.md`](stacked-prs.md#workflow--implementing-the-stack) |
| Stacked PRs for Epic/Feature Development | Workflow — Merging the Stack | [`docs/agents/stacked-prs.md`](stacked-prs.md#workflow--merging-the-stack) |
| Stacked PRs for Epic/Feature Development | Workflow — Handling Changes to a Lower Epic/Feature PR | [`docs/agents/stacked-prs.md`](stacked-prs.md#workflow--handling-changes-to-a-lower-epicfeature-pr) |
| Stacked PRs for Epic/Feature Development | Keeping Epic/Feature Branches in Sync with Main | [`docs/agents/stacked-prs.md`](stacked-prs.md#keeping-epicfeature-branches-in-sync-with-main) |
| Stacked PRs for Epic/Feature Development | Story and Sprint Organization Within an Epic/Feature | [`docs/agents/stacked-prs.md`](stacked-prs.md#story-and-sprint-organization-within-an-epicfeature) |
| Stacked PRs for Epic/Feature Development | Combining Stacked Epics/Features with Parallel Agents | [`docs/agents/stacked-prs.md`](stacked-prs.md#combining-stacked-epicsfeatures-with-parallel-agents) |
| Stacked PRs for Epic/Feature Development | Stack Coordination Checklist | [`docs/agents/stacked-prs.md`](stacked-prs.md#stack-coordination-checklist) |
| Stacked PRs for Epic/Feature Development | Tooling Notes | [`docs/agents/stacked-prs.md`](stacked-prs.md#tooling-notes) |
| — | Agent Operation Guidance | [`AGENTS.md` (core)](../../AGENTS.md#agent-operation-guidance) |
| — | Structured Logging | [`docs/agents/structured-logging.md`](structured-logging.md#structured-logging) |
| Structured Logging | Format & Fields | [`docs/agents/structured-logging.md`](structured-logging.md#format--fields) |
| Structured Logging | Correlation & Tracing | [`docs/agents/structured-logging.md`](structured-logging.md#correlation--tracing) |
| Structured Logging | Log Levels | [`docs/agents/structured-logging.md`](structured-logging.md#log-levels) |
| Structured Logging | What to Log | [`docs/agents/structured-logging.md`](structured-logging.md#what-to-log) |
| Structured Logging | What NOT to Log | [`docs/agents/structured-logging.md`](structured-logging.md#what-not-to-log) |
| Structured Logging | Agentic Directives | [`docs/agents/structured-logging.md`](structured-logging.md#agentic-directives) |
| Structured Logging | Go Patterns | [`docs/agents/structured-logging.md`](structured-logging.md#go-patterns) |
| Structured Logging | TypeScript / Node Patterns | [`docs/agents/structured-logging.md`](structured-logging.md#typescript--node-patterns) |
| — | CQRS — Command Query Responsibility Segregation | [`docs/agents/cqrs.md`](cqrs.md#cqrs--command-query-responsibility-segregation) |
| CQRS — Command Query Responsibility Segregation | When to Apply | [`docs/agents/cqrs.md`](cqrs.md#when-to-apply) |
| CQRS — Command Query Responsibility Segregation | Separation Rules | [`docs/agents/cqrs.md`](cqrs.md#separation-rules) |
| CQRS — Command Query Responsibility Segregation | Naming Conventions | [`docs/agents/cqrs.md`](cqrs.md#naming-conventions) |
| CQRS — Command Query Responsibility Segregation | Command Patterns | [`docs/agents/cqrs.md`](cqrs.md#command-patterns) |
| CQRS — Command Query Responsibility Segregation | Command Validation | [`docs/agents/cqrs.md`](cqrs.md#command-validation) |
| CQRS — Command Query Responsibility Segregation | Query Patterns | [`docs/agents/cqrs.md`](cqrs.md#query-patterns) |
| CQRS — Command Query Responsibility Segregation | Domain Events | [`docs/agents/cqrs.md`](cqrs.md#domain-events) |
| CQRS — Command Query Responsibility Segregation | Eventual Consistency | [`docs/agents/cqrs.md`](cqrs.md#eventual-consistency) |
| CQRS — Command Query Responsibility Segregation | GraphQL + CQRS Integration | [`docs/agents/cqrs.md`](cqrs.md#graphql--cqrs-integration) |
| CQRS — Command Query Responsibility Segregation | Agentic Directives | [`docs/agents/cqrs.md`](cqrs.md#agentic-directives) |
| CQRS — Command Query Responsibility Segregation | Testing CQRS | [`docs/agents/cqrs.md`](cqrs.md#testing-cqrs) |
| — | References | [`AGENTS.md` (core)](../../AGENTS.md#references) |
