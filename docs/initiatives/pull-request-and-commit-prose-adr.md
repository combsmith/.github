# ADR: Pull requests, commits and issues say what changed in plain words

- **Status:** Accepted (2026-11-23, the Maintainer)
- **Date:** 2026-11-22
- **Amended:** 2026-12-28 (the Maintainer, on the sf-architect's rulings on trial T4 and the squash standard):
  `PR_BODY` is the org standard's target squash message and `COMMIT_MESSAGES` the transitional holding value; under a
  merge queue the message cannot be edited at merge (Commits); the preconditions for moving a repo to the body
  (Consequences).
- **Issue:** [#1565](https://github.com/combsmith/.github/issues/1565)
- **Scope:** this ADR and the org's default pull request template. No setting, ruleset or workflow changes here.
- **Reference implementation:** [combsmith/software-factory](https://github.com/combsmith/software-factory), which has held these rules since 2026-11-21.

**Verdict:** every repo titles a pull request `area: plain verb phrase (#issue)` and writes its body to one short
template. The squash commit takes that title and body. Issues are titled the same way, and a decision record is a short
why-log. A repo can adopt a check that holds the mechanical half.

## Context

We squash-merge, so a pull request's title and body become main's log for good. Nothing says how they should read.
Recent titles here run to 121 characters (`feat: implement issue #1545 — Rename the Dependabot App …`). Bodies come in several
shapes, and the squash message is the branch's commits, "wip" included. Decision records grow too: software-factory's
reached a median of about 1,060 words, two thirds of it restating code, before it set a word budget.

## Decision

### Pull request titles

`area: plain verb phrase (#issue)`, for example `dependabot: accept the CodeQL check from code scanning (#123)`.

- At most 72 characters. The `(#PR)` that GitHub adds to the squash subject is not counted.
- The area is the part of the repo that changed, in lowercase: a directory, a component or an agent.
- The phrase starts in lowercase, ends without a stop, and names one change. No "and" joining two.
- The issue is required. A part of a stacked change ends `(#issue, part K of M)`.
- No name from inside the code: no backticks, `snake_case`, record or trial numbers, or schema ids.

The area replaces a type such as `feat:`, which tells a reader less. One exception: a repo whose release tooling reads
Conventional Commits types keeps the type, as `feat(area): plain verb phrase (#issue)`, and marks a breaking change
`feat(area)!:`. Today that is this repo and `.github-private`. Their canary autocut (`scripts/canary-rollout.sh`) reads
`feat:` at the start of the squash subject for a minor bump, and `!:` there for a major one. Only the title's `!` marks
a breaking change: `BREAKING CHANGE:` lines in the body are not read by the release tooling; a check flags a body that has one without the title's `!` (#1573).

### Pull request bodies

Four headings, each once, in this order, each over some text:

| Heading | What it says |
|---|---|
| `## Why` | One or two plain sentences: what was wrong or missing, and what a user would notice |
| `## What changed` | A short list, one line per file or area |
| `## What to look at` | What a reviewer should check, and what the change leaves out |
| `## Decisions and protected edits` | The decision record it adds, or "none", and any protected edit with who approved it |

Then a collapsed `<details>` block, "Checks and reviews": the tests run, and each reviewer's findings taken or declined,
with reasons. Tallies go there, not above it.

The org's default template, `.github/pull_request_template.md` in this repo, holds these headings. GitHub uses it for
every repo in the org that has no template of its own, this repo included. software-factory and `.github-private` keep
their own.

pr-review's triage escalates a body that lacks three of problem, risk, test plan, rollback and monitoring. Until it
reads these headings, say risk, rollback and monitoring in one line each under What to look at.

Once a pull request has been approved, an edit to its title or body needs a new approval before it merges. They become
the commit, so the final text must be reviewed. software-factory holds this with a check. Elsewhere no setting does, so
whoever edits dismisses the approval and asks for a new review. An editor who may not dismiss it asks someone who may.

The body is permanent public history: no secrets, tokens or raw logs, and security findings by count only.

### Commits

- Squash-merge only, as `pr-quality` already enforces.
- The squash commit's title is the pull request's title, and its message is the body: `squash_merge_commit_title` is
  `PR_TITLE` and `squash_merge_commit_message` is `PR_BODY`. That is the org standard's target (amended 2026-12-28).
  Until a repo meets the preconditions under Consequences it keeps `COMMIT_MESSAGES`, the transitional holding value,
  and [#1568](https://github.com/combsmith/.github/issues/1568) moves repos to `PR_BODY` one at a time.
- Without a merge queue these settings give only the default text, which the person merging can edit. Merge with the
  default, so the reviewed text is what lands.
- Under a merge queue no one edits the message at merge time. The queue writes it from these settings and ignores a
  subject or body given when the pull request is merged or armed (`gh pr merge --subject` / `--body`). Trial T4 showed
  it: combsmith/.github-private#3051 was armed with both, its auto-merge request stored them, and the commit on main
  (`782390cc`) used neither. The [merge-queue ADR](merge-queue-adr.md) records the result in §6.2. So with `PR_BODY` and a queue, the reviewed title and body are the only
  text that reaches main, and whatever is in the body when the queue merges is what lands.
- A commit on a branch is plain too: one short line that says what changed.

### Issue titles

`area: the problem in plain words`, at most 72 characters, one problem per issue. No `#N`, backticks, `snake_case` or
record numbers. Tags such as `[Phase 2]` belong in labels or milestones. A body says Why, What is asked, and Done when.
Issues that automation files in its own fixed format, such as Scorecard and Fleet Monitor issues, keep it.

### Decision records

For repos that keep them. A record is a short why-log that points to the code. It is not a spec: the code and its
tests hold the exact rule, and a copy goes stale when they change. Section names may follow the repo's own template;
this repo's Context is the Why.

| Part | Rule |
|---|---|
| Title | The decision as one plain sentence, at most 72 characters |
| Status | One line, at most 40 words: the date, who decided, the issue, what it replaces or extends |
| Decision | Plain sentences, or at most 8 short rows. Name the file that holds the exact form. End with "Limits:" |
| Why | Two to four sentences: the problem, the evidence, and what was rejected |
| Budget | Decision and Why together at most 300 words, or 450 for a record that replaces others |

### Enforcement

A check can hold only the mechanical half: length, shape, headings and banned marks. Whether a title names one change
in plain words stays the reviewer's call. software-factory is the reference:

| What it holds | Where |
|---|---|
| The title: length, area, lowercase phrase, no stop, issue or part, no names from the code | `tools/pr_title.py`, `problems()` |
| The body: the four headings, once each, in order, each over text; comments, `<details>` and fences hide what they hold | `tools/pr_title.py`, `body_problems()` |
| Both run in the required check from the base branch, so a pull request cannot loosen its own check; ones opened before a cutover are skipped | `tools/commits_are_the_maintainers.py` |
| A desk command checks a draft before opening: `python3 -m tools.pr_title "TITLE"`, or `--body FILE` | `tools/pr_title.py`, `main()` |
| A record's title and its word budget | `tools/check_context.py` |
| A title or body edited after approval holds the merge until a person approves | `kernel/`, software-factory's decision core |

For the org, this repo would offer a reusable workflow and a caller stub in `standards/workflows/`. As AGENTS.md asks,
its logic lives in a pure script with bats tests, and the workflow is thin glue. It runs on `pull_request` and
`merge_group`. It reads the title and body from the API, so a re-run sees an edit. It prints rule codes, never the
text, which is untrusted input. It starts as informational; a repo makes it required once its titles pass. Each repo
names its own four headings, so software-factory keeps "Record and protected edits".

## Consequences

- **Squash message.** [#1568](https://github.com/combsmith/.github/issues/1568) lets a repo on an opt-in list,
  `standards/squash-pr-body-repos.json`, move to `PR_BODY`; every other repo stays on `COMMIT_MESSAGES` for now. A run
  of `apply-repo-settings.sh` keeps an unlisted repo on commit messages, and would reset software-factory, which uses
  `PR_BODY`, if it were not listed. With `PR_BODY`, a footer in a branch commit no longer reaches main.
- **Preconditions for the body (amended 2026-12-28).** A repo moves to `PR_BODY` once steps 1 to 5 hold; the move
  itself is step 6, and step 7 is the end state:
  1. The records: this amendment, trial T4 in the merge-queue ADR and the `.github-private` trial log, and the
     Dependabot guard in `standards/dependabot-policy.md`.
  2. The body marker check (#1573) has a caller stub in `standards/workflows/` and is a required check on the repo
     before it is listed ([#1851](https://github.com/combsmith/.github/issues/1851)); the audit flags a body-message
     repo without it ([#1855](https://github.com/combsmith/.github/issues/1855)).
  3. A title and body shape check runs on `pull_request` and `merge_group`, with a rule for text a third-party App
     writes into a body ([#1852](https://github.com/combsmith/.github/issues/1852)).
  4. dev-lead's titles and bodies, and pr-review's description triage, follow these rules; dev-lead's run notes and
     backfill marker move to a pull request comment
     ([combsmith/.github-private#3078](https://github.com/combsmith/.github-private/issues/3078)).
  5. Dependabot's body is rewritten to the fixed body before it is enqueued
     ([#1853](https://github.com/combsmith/.github/issues/1853)).
  6. Each repo is enrolled on its own, after a dry run of `apply-repo-settings.sh`, with this repo and
     `.github-private` last. A repo that sets its own squash message drops that setting first
     ([#1856](https://github.com/combsmith/.github/issues/1856)).
  7. End state: once the list covers the fleet, the applier's default becomes `PR_BODY` and the list goes.
- **Dependabot under a queue.** The fixed Dependabot body (#1572) is passed at merge time, so a queue drops it (T4).
  Until step 5 is built and trialled, no repo on the opt-in list may run the Dependabot lanes under a queue. The guard
  is needed only on listed repos: on a `COMMIT_MESSAGES` repo the queue's commit carries Dependabot's links and YAML
  block, not the upstream release notes. The applier refuses the combination
  ([#1854](https://github.com/combsmith/.github/issues/1854)) and the audit reports it
  ([#1855](https://github.com/combsmith/.github/issues/1855)).
- **Open question: text a third-party App writes into a body.** cubic appends a marked block to bodies, and other bots
  may (#1570). Under `PR_BODY` it would land on main unreviewed. Whether the shape check fails on it, ignores a marked
  block, or the App is told to comment instead is the Maintainer's call (#1852).
- **Org template.** This ADR adds `.github/pull_request_template.md` with the four headings, as the org's default.
- **Agents (`.github-private`).** dev-lead's titles and body builder, and pr-review's description triage, move to these
  rules. The exception for Conventional Commits types can go once the autocut takes its bump from elsewhere.
- **The check.** One pull request here adds the reusable workflow and its stub (#1852); each repo then opts in.
- **Left out.** Dependabot keeps its own titles, and the check skips its pull requests; its body is handled by step 5. Whether this repo's own ADRs
  take the record budget is the Maintainer's call; existing ADRs stay as they are.

## References

- software-factory: `.github/pull_request_template.md`, `tools/pr_title.py`, `docs/development.md`, and its decision
  records on titles (0244), bodies (0246), record titles (0245), record numbers (1121) and the word budget (1166).
- [`standards/github-settings.md`](../../standards/github-settings.md), Merge Settings.
- [`scripts/canary-rollout.sh`](../../scripts/canary-rollout.sh), `_autocut_commit_signals`.
