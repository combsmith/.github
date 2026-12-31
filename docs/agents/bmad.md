# BMAD Method — Spec-Driven Development

> Moved from [`AGENTS.md`](../../AGENTS.md) → *BMAD Method — Spec-Driven Development* word for word (#1737).
> Read this when the repo uses BMAD, or when planning or implementing a feature, epic or story.

Product repositories use the [BMAD Method](https://github.com/bmad-code-org/BMAD-METHOD) to enforce **Spec-Driven Development (SDD)**.
BMAD provides structured agents, workflows, and planning artifacts that ensure every feature is fully specified before implementation begins.

## Setup

- **BMAD is vendored, never installed.** When a project needs BMAD (or any other agent framework), it is added as a
  `git subtree` from the `frameworks/` tree in `combsmith/.github-private` (or from `software-factory`) — the same copy
  the whole org runs. Do not run `npx bmad-method install` in any repo.
- **Keep it current by refreshing the subtree** (`git subtree pull` against the vendoring remote), not by re-running an
  installer. Edits land upstream in the vendoring repo, never in the per-repo copy.
- **Agents never prompt a maintainer about BMAD.** Bootstrapping and onboarding agents do not ask whether to install,
  enable or configure it; a repo that needs it gets the subtree added by a maintainer, on demand.

## Required Workflow

1. **Plan before you build.** Every feature, epic, or significant change MUST have planning artifacts before implementation starts. Use BMAD agents (PM, Architect, UX Designer) to produce them.
2. **Planning artifacts live in `_bmad-output/planning-artifacts/`** and include:
   - Product Brief — vision, target users, success criteria
   - PRD — functional and non-functional requirements
   - Architecture — technical decisions, component design, data model
   - Event model — YAML files holding slices with commands, events, read models and given/when/then cases, for contexts that
     [Event-Driven Services](../../standards/event-driven-services.md) calls complex
   - UX Design Specification — user flows, wireframes, accessibility
   - Epics & Stories — implementation-ready backlog with acceptance criteria
3. **Always consult planning artifacts before implementing.** They are the source of truth for what to build and how.
If artifacts are missing or outdated, update them first — do not implement against stale specs.
4. **Use BMAD stories for implementation.** Stories created via `bmad-create-story` contain all context an agent needs. Use `bmad-dev-story` to execute them.
5. **Validate readiness before sprints.** Run `bmad-check-implementation-readiness` to ensure specs are complete before starting implementation work.

## BMAD Agents Available

Use BMAD's specialized agents via their slash commands: `bmad-pm` (Product Manager), `bmad-architect` (Solution Architect),
`bmad-ux-designer` (UX Designer), `bmad-dev` (Developer), `bmad-tea` (Test Architect), `bmad-qa` (QA), `bmad-sm` (Scrum Master), and others.
Run `bmad-help` for guidance on which agent or workflow to use next.
