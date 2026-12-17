# Agent Configuration Standards

Standards for repositories that use AI agent configurations (AGENTS.md,
CLAUDE.md, GEMINI.md, `.github/copilot-instructions.md`, BMAD modules, Claude plugins, MCP server configs).

---

## Required Files

Every repository MUST have:

| File | Purpose | Compliance Check |
|------|---------|-----------------|
| `AGENTS.md` | Single shared source of agent instructions for every harness | error if missing |
| `CLAUDE.md` | One-line `@AGENTS.md` pointer for Claude Code | error if missing |

`GEMINI.md` is not required. If it exists, it MUST be the same one-line pointer
(see [Pointer Files](#claudemd-and-geminimd-one-line-pointers)).

Agent instructions are **harness-agnostic** and **size-capped**. Every rule
lives in `AGENTS.md` and `docs/`. Harness-specific files only point to them,
so Claude Code, Gemini CLI, Copilot, and any other `AGENTS.md`-aware tool see
the same instructions, and no rule exists only in a file that some harnesses
never load.

## Compliance Exemptions — Files Agents Must Not Modify

The following files are structurally immutable. Agents must not open PRs that
modify them. No compliance finding will ever require a change to these files;
if an existing agent-created PR touches them, close it without merging.

**Canonical source:** [`standards/workflow-exemptions.json`](workflow-exemptions.json)

| File | Reason |
|------|--------|
| `.github/workflows/agent-shield.yml` | Security boundary — agents are not permitted to weaken security scanning; changes require explicit human review |

These files must be adopted verbatim from `standards/workflows/` and updated
only by merging a standards PR from `combsmith/.github`, which propagates
to all repos via the `@v1` tag bump.

### CLAUDE.md and GEMINI.md: One-Line Pointers

`CLAUDE.md` and `GEMINI.md` (when present) MUST each be exactly one non-empty
line, and nothing else:

```text
@AGENTS.md
```

- The file content MUST be exactly `@AGENTS.md`, optionally followed by one
  trailing newline. Leading or trailing whitespace, a byte-order mark, blank
  lines, comments, headings, and any other content all fail the check.
- Project context such as tech stack, conventions, and key files belongs in
  `AGENTS.md` or a topic doc under `docs/`, never in a pointer file. Content in
  `CLAUDE.md` or `GEMINI.md` is invisible to every other harness.
- Secrets, credentials, and overly permissive tool authorization (for example
  `dangerouslySkipPermissions`) are still forbidden in every agent file. A
  one-line pointer cannot contain them.

**How each harness resolves `@AGENTS.md`.** Both harnesses expand `@` imports
when they load their memory file, so the one line loads the full `AGENTS.md`:

| Harness | Mechanism | Resolution |
|---------|-----------|------------|
| Claude Code | `@path` imports in `CLAUDE.md` | Resolved relative to the importing file. Imports nest up to 5 levels deep. |
| Gemini CLI | Memory import processor ([`docs/reference/memport.md`](https://github.com/google-gemini/gemini-cli/blob/main/docs/reference/memport.md), [`memoryImportProcessor.ts`](https://github.com/google-gemini/gemini-cli/blob/main/packages/core/src/utils/memoryImportProcessor.ts)) | An `@` counts as an import when it starts the file or follows whitespace, and the path starts with `.`, `/`, or a letter. A bare `@AGENTS.md` qualifies. The processor runs `path.resolve(<dir of GEMINI.md>, 'AGENTS.md')`, then `validateImportPath` checks that the result is inside the project root (the nearest `.git` ancestor). It skips imports inside code spans and blocks, detects circular imports, and stops at depth 5 by default. A missing target becomes an error comment in the loaded context, not a hard failure. |

Because a missing `AGENTS.md` fails silently in Gemini CLI, the
`required-files` rule (which requires `AGENTS.md`) is what makes the pointer
safe. Do not use `context.fileName` in `.gemini/settings.json` to load
`AGENTS.md` directly in place of `GEMINI.md`. That setting is per-user and
per-machine, while the committed pointer works for everyone.

### AGENTS.md Requirements

`AGENTS.md` is the **single shared source** of agent instructions. It has two
layers:

- **A short always-loaded core.** Keep only the rules that must apply in
  every session, such as security boundaries, CI expectations, and the
  test/lint commands. Every byte of it is paid on every model turn by every
  harness.
- **Topic docs under `docs/`, loaded on demand.** Detailed procedures,
  runbooks, and topic-specific standards live in `docs/<topic>.md`. The core
  links each one with a single "read X before Y" pointer line, for example:

  ```markdown
  - Read [docs/release-process.md](docs/release-process.md) before cutting a release.
  ```

  Do not use `@`-imports for topic docs. An `@`-import loads the file every
  session and defeats the split.

In addition, `AGENTS.md`:

- MUST reference the org-level standards: `combsmith/.github/AGENTS.md`
- MUST define project-specific development standards (testing, code style, architecture), in the core or in pointed-to topic docs
- MUST NOT override org-level security policies
- MUST stay within the [size limits](#instruction-size-limits)

### Instruction Size Limits

Always-loaded instruction files are size-capped. Sizes are measured in bytes
of the file on the default branch (1 KB = 1,024 bytes):

| File | Warn at | Error at |
|------|--------:|---------:|
| `CLAUDE.md`, `GEMINI.md` | — | any content other than `@AGENTS.md` |
| `AGENTS.md` | 16 KB (16,384 bytes) | 32 KB (32,768 bytes) |
| `.github/copilot-instructions.md` | 2 KB (2,048 bytes) | 4 KB (4,096 bytes) |

`.github/copilot-instructions.md` SHOULD be a short pointer to `AGENTS.md` plus
any Copilot-only guidance (see
[copilot-instructions-standard.md](copilot-instructions-standard.md)). It MUST
NOT repeat content from `AGENTS.md`. A file at or above the warn threshold
gets a warning. A file at or above the error threshold fails the check.

## Agent Configuration Security

The workflow uses a **two-layer** approach:

### Layer 1: AgentShield Action (deep security scan)

The [`affaan-m/agentshield`](https://github.com/affaan-m/agentshield) GitHub
Action performs a comprehensive security scan with **102 rules** across 5
categories:

| Category | Rules | Coverage |
|----------|------:|----------|
| Secrets Detection | 10 rules, 14 patterns | API keys, tokens, credentials, env leaks |
| Permission Audit | 10 rules | Wildcard access, missing deny lists, dangerous flags |
| Hook Analysis | 34 rules | Command injection, data exfiltration, silent errors |
| MCP Server Security | 23 rules | High-risk servers, supply chain, hardcoded secrets |
| Agent Config Review | 25 rules | Prompt injection, auto-run, hidden instructions |

The action produces a graded security report (A–F, 0–100 score) and fails
the build if findings at or above `high` severity are detected.

**CLI reference (used via `npx` in CI — no install required):**

```yaml
- name: AgentShield Security Scan
  run: |
    npx ecc-agentshield@1.4.0 scan \
      --path . \
      --min-severity high \
      --format terminal
```

### Layer 2: Org-specific structural checks

Custom checks that enforce combsmith conventions not covered by the
generic AgentShield scanner:

| Rule | Severity | Description |
|------|----------|-------------|
| `required-files` | error | CLAUDE.md and AGENTS.md must exist |
| `instruction-hygiene` | warn / error | `CLAUDE.md` and `GEMINI.md` (if present) are exactly `@AGENTS.md`; `AGENTS.md` and `.github/copilot-instructions.md` are within the [size limits](#instruction-size-limits) |
| `org-reference` | error | AGENTS.md must reference `combsmith/.github/AGENTS.md` |
| `valid-frontmatter` | error | All SKILL.md files must have YAML frontmatter with `name` and `description` |

`instruction-hygiene` replaces the old `claude-reference` rule, which only
required `CLAUDE.md` to mention `AGENTS.md` somewhere. The new pointer rule
is stricter: the file must contain the pointer and nothing else.
`instruction-hygiene` rolled out as **warning-only** first, while existing
files were trimmed below the error line. An org ruleset now runs it on every
repository in `mode: enforce` (see below), so every finding, size limits
included, fails the check. See epic #1733 and #1781.

### Instruction hygiene ruleset

The org ruleset **`instruction-hygiene`** requires the check on every
repository, so no repository can opt out (#1736):

- **What it requires:** the workflow `.github/workflows/instruction-hygiene.yml`
  in `combsmith/.github` at `main`. That thin caller runs on `pull_request`
  and `merge_group` and calls `instruction-hygiene-reusable.yml` with
  `mode: enforce`. The ruleset needs the caller because a required workflow must
  have a `pull_request`, `pull_request_target` or `merge_queue` trigger.
- **Where:** every repository's default branch, except `software-factory`,
  `software-factory-control-room` and `software-factory-canary` (converted by
  the software-factory orchestrator), empty repositories such as
  `software-factory-canary-moved`, and the `*-ghsa-*` security-advisory forks.
- **Enforcement:** `active`, so the caller runs on every pull request to a
  covered repository. The caller runs in `mode: enforce` (#1781): every
  finding, size limits included, fails the check and blocks the merge. That is
  a missing `AGENTS.md`, an invalid `CLAUDE.md` / `GEMINI.md` pointer, or a
  file at or above its size error line. A size at or above the warn line still
  only warns. `evaluate` is not used: on this Team org
  it never ran the required workflow, and the org rule insights that would
  show its results are Enterprise-only (#1765).

**How to change it.** The source of truth is
[`rulesets/instruction-hygiene.json`](rulesets/instruction-hygiene.json).
Edit the JSON in a pull request. After it merges, an org owner applies it
with `bash scripts/apply-rulesets.sh --org instruction-hygiene`. The first
apply, the `gh api` command, and the coverage list are in the
[rulesets README](rulesets/README.md#instruction-hygiene-ruleset-1736).
To roll it out again, apply it `active` on one pilot repository, confirm a
pull request there runs the caller, then widen it to every repository.
To add or remove an exclusion, edit
`conditions.repository_name.exclude`. A new exclusion needs a reason in the
pull request.

## AgentShield CI Workflow

Every repository MUST include `.github/workflows/agent-shield.yml`.
See [`workflows/agent-shield.yml`](workflows/agent-shield.yml) for the
standard template.

**Standard triggers:** push to main, pull requests to main.

The workflow runs both the AgentShield action and the org structural checks.
Either layer failing causes the build to fail.

## Agent Ecosystem in Dependabot

Repositories with BMAD modules or Claude plugins should track agent
dependencies. While Dependabot does not have a native "agents" ecosystem,
the AgentShield CI workflow performs equivalent version and security checks
on agent configuration files.

For repos with `package.json` referencing BMAD modules (e.g., `bmad-method`,
`bmad-bgreat-suite`), the `npm` ecosystem already covers version tracking.
The AgentShield action adds the agent-specific security layer on top.

## Decision-Making Reusables — Pure, Tested Decision Cores

See [AGENTS.md § Decision Logic Lives in a Pure, Tested Script](../docs/agents/decision-logic.md)
for the full standard, exemplars, and rationale.

## Model selection

Agent code names a **model family**, never a pinned version ID. A caller MAY
suggest the family best suited to the task — **`opus`**, **`sonnet`**, or
**`haiku`** — but MUST NOT hard-code a specific version ID such as
`claude-opus-4-6`. A single resolver/CLI maps a family to the current model ID,
and version changes roll out centrally through the normal release channels — so
moving the whole fleet to a newer model is one change in the resolver, not a
find-and-replace of pinned IDs across every workflow, script, and prompt.

**Why family, not version.** A hard-coded version ID is drift waiting to happen:
every place that names `claude-opus-4-6` must be found and edited on each model
bump, migrations land unevenly, and a stale ID silently pins a repo to an
outdated model. Naming the family defers the ID to the one resolver, so the
version lives in exactly one place and is promoted like any other release.

### Allowed exceptions — each needs an audit marker

A literal version ID is permitted **only** in these four cases, and each
occurrence MUST carry an audit marker so the pin is auditable and intentional:

| # | Exception | Why a real ID is required | Audit marker |
|---|-----------|---------------------------|--------------|
| a | **The resolver itself** | It is the one place that maps family → current ID, so it must name the IDs. | Inline `# model-pin-ok: <reason>` |
| b | **Price data keyed by real IDs** | Cost is per concrete model, so the table is keyed by the actual version IDs. | Inline `# model-pin-ok: <reason>` for comment-supporting formats; metadata field or sidecar file for formats that don't support comments (e.g. a JSON price table). |
| c | **Recorded data** (fixtures, eval sets, baselines) | A captured artifact records the ID that produced it; rewriting it would falsify the record. | Inline `# model-pin-ok: <reason>` for comment-supporting formats; metadata field or sidecar file for formats that don't support comments. |
| d | **A fixed eval judge** | The judge must stay pinned so A/B results stay comparable across runs. | Inline `# model-pin-ok: <reason>` |

Anything outside these four names a family and lets the resolver supply the ID.

### Operator override

An **operator-supplied full model ID** — a workflow input or an Actions variable
set by a human operator — is an operator choice and stays allowed; it is not a
code default. The rule constrains **defaults in code**: those MUST name a family.
An operator MAY still pass a concrete ID to override for a one-off experiment or
pin, without that ID ever becoming the hard-coded default.

## BMAD Method Workflows

Repositories with the BMAD Method vendored in — a `git subtree` from
`combsmith/.github-private` or `software-factory`, never `npx bmad-method install`
(see [AGENTS.md § BMAD Method](../docs/agents/bmad.md)) —
detected by the presence of `_bmad/`, `_bmad-output/`, or equivalent BMAD
planning artifacts, MUST include the **Feature Ideation** workflow, which runs
the BMAD Analyst (Mary) on a weekly schedule to research the market and produce evidence-grounded feature proposals as GitHub Discussions.

See [CI Standards §8 — Feature Ideation](ci-standards.md#8-feature-ideation-feature-ideationyml--bmad-method-repos)
for the full standard, including the multi-skill ideation pipeline and the
critical configuration gotchas (Opus-family [model selection](#model-selection),
GitHub token override, log-secret hygiene). The template is at
[`standards/workflows/feature-ideation.yml`](workflows/feature-ideation.yml).

## Claude Code Runtime Settings

Every repository SHOULD commit a baseline `.claude/settings.json` derived from
[`standards/claude-settings.json`](claude-settings.json):

```json
{
  "autoCompactWindow": 400000,
  "disableClaudeAiConnectors": true
}
```

- **`autoCompactWindow: 400000`** pins a deterministic 400k-token auto-compaction
  ceiling across CLI, Desktop, and headless worker sessions so 1M-context models
  do not accumulate unbounded `O(N^2)` context or trigger expensive cold
  prompt-cache rewrites past the 5-minute TTL.
- **`disableClaudeAiConnectors: true`** blocks auto-fetched `claude.ai` cloud
  MCP connectors in engineering repositories, preventing unrelated connector
  schemas and auth prompts from bloating sessions. Repositories whose workflows
  legitimately rely on a cloud connector (for example personal/ops knowledge
  bases) may omit this key.
- **Explicit-allow per repo for plugins (`enabledPlugins`):** Repositories MUST
  omit `enabledPlugins` unless the repository actively integrates with a plugin
  (for example `"enabledPlugins": { "figma@claude-plugins-official": true }` in
  UI repositories that maintain Figma design files). Repositories with an
  existing `.claude/settings.json` (such as `hooks`) merge the baseline keys
  into that file rather than replacing it.
- **Local overrides (`.claude/settings.local.json`):**
  `.claude/settings.local.json` is git-ignored by the org L1 `.gitignore`
  baseline (`/.gitignore`) for developer-local overrides only. Never commit
  `.claude/settings.local.json` and never rely on it for team or worktree
  defaults (`git worktree` does not copy untracked files).
- **Multi-machine launcher isolation:** Because Claude Code merges
  `enabledPlugins` additively (`user < project < local < flag < policy`),
  headless launchers, CI runners, and remote-control supervisors SHOULD pass
  `--setting-sources project,local` (paired with `--settings <baseline.json>`
  for host runtime settings) so machine-local `~/.claude/settings.json` plugins
  cannot leak into repository sessions.
