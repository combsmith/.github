# Dependabot Policy: Security-Only Updates

## Rationale

New package versions pose risk to stability and security. Keeping known-good versions
and upgrading only when vulnerabilities are found and fixed provides a better
security posture than chasing every minor/patch release.

## Policy

1. **Security updates only** for application dependencies (npm, Go modules, pip, Cargo).
   Dependabot opens PRs only when a vulnerability advisory exists for a dependency.
   Version update PRs are suppressed by setting `open-pull-requests-limit: 0` for
   application ecosystems — Dependabot security updates bypass this limit.
2. **Version updates weekly** for GitHub Actions, since pinned action versions do not
   affect application stability and staying current reduces CI attack surface.
3. **Labels** `security` and `dependencies` on every Dependabot PR for filtering and audit.
4. **Auto-merge** after all CI checks pass, approving and merging eligible PRs.
   Approvals come from members of the `@combsmith/org-leads` team listed
   in every repo's `CODEOWNERS` file (see
   [codeowners-standard.md](codeowners-standard.md)), so they satisfy
   `require_code_owner_review` without any bypass. Eligible updates:
   - **GitHub Actions**: all version bumps including major (SHA-pinned, no runtime impact)
   - **App ecosystems** (npm and every other ecosystem): patch and minor security
     updates only. A **major always needs a person**, for a direct and for an
     indirect (transitive) dependency alike. One major in a grouped PR makes the
     whole PR ineligible, and so does an update whose size cannot be read from
     Dependabot's metadata.

   Both workflows apply this rule: `dependabot-automerge` before it approves, and
   `dependabot-rebase` again before it merges.
   Uses `gh pr merge --auto` to wait for required checks before merging.
5. **Vulnerability audit CI check** runs on every PR and push to `main`, failing the
   build if any dependency has a known advisory. This is a required status check.

## Prerequisites

- **Dependabot security updates** must be enabled at the org or repo level
  (Settings > Code security > Dependabot security updates).
- The `dependabot.yml` entries below configure which ecosystems and directories
  Dependabot monitors. Setting `open-pull-requests-limit: 0` for application
  ecosystems suppresses routine version-update PRs while still allowing
  security-alert-triggered PRs to be created.

## Configuration Files

Each repository must have the following baseline files:

| File | Purpose |
|------|---------|
| `.github/dependabot.yml` | Dependabot config scoped to the repo's ecosystems |
| `.github/workflows/dependabot-automerge.yml` | Auto-approve + squash-merge security PRs |
| `.github/workflows/dependency-audit.yml` | CI check — fail on known vulnerabilities |
| `.github/workflows/dependabot-rebase.yml` | Keep Dependabot PRs up-to-date and merge them serially |

The `dependabot-rebase.yml` is required for all repos using the `code-quality`
ruleset (which enforces `require_branches_to_be_up_to_date: true`). Without it,
each merge to `main` leaves remaining Dependabot PRs behind and they stall
indefinitely — Dependabot only rebases on its weekly schedule or on merge conflicts,
not when a branch merely falls behind.

## Dependabot Templates

Use the template matching your repository type.

**Application ecosystems** (npm, gomod, cargo, pip, terraform) use:

```yaml
schedule:
  interval: "weekly"
open-pull-requests-limit: 0   # suppress version updates; security PRs bypass this
labels:
  - "security"
  - "dependencies"
```

**GitHub Actions** uses:

```yaml
schedule:
  interval: "weekly"
open-pull-requests-limit: 10  # allow version updates for CI actions
labels:
  - "security"
  - "dependencies"
```

### Frontend (npm)

For repos with `package.json` at root or in subdirectories.

- Ecosystem: `npm`
- Directory: `/` (or path to each `package.json`)

See [`dependabot/frontend.yml`](dependabot/frontend.yml)

### Backend — Go

For repos with `go.mod`.

- Ecosystem: `gomod`
- Directory: path to `go.mod`

See [`dependabot/backend-go.yml`](dependabot/backend-go.yml)

### Backend — Rust

For repos with `Cargo.toml`.

- Ecosystem: `cargo`
- Directory: `/`

See [`dependabot/backend-rust.yml`](dependabot/backend-rust.yml)

### Backend — Python

For repos with `pyproject.toml` or `requirements.txt`.

- Ecosystem: `pip`
- Directory: `/`

See [`dependabot/backend-python.yml`](dependabot/backend-python.yml)

### Infrastructure — Terraform

For repos with Terraform modules.

- Ecosystem: `terraform`
- Directory: path to Terraform root module

See [`dependabot/infra-terraform.yml`](dependabot/infra-terraform.yml)

### GitHub Actions (all repos)

Every repository must include the `github-actions` ecosystem entry.
GitHub Actions use **version updates** (not security-only) on a weekly schedule
since pinned action SHAs do not affect application runtime stability.

```yaml
- package-ecosystem: "github-actions"
  directory: "/"
  schedule:
    interval: "weekly"
  open-pull-requests-limit: 10
  labels:
    - "security"
    - "dependencies"
```

`directory: "/"` makes Dependabot scan `.github/workflows/` only. A repository that
publishes workflow YAML from another directory adds one more `github-actions` entry
for that directory, where Dependabot reads the `*.yml` files directly. This
repository does so for `standards/workflows/`, so the templates every consumer is
seeded from do not fall behind the consumers (#1172). That entry ignores
`combsmith/*`: first-party reusables are pinned to a moving channel tag, and
release tooling moves those pins.

Dependabot treats each sub-action of one repository (`github/codeql-action/init`,
`github/codeql-action/analyze`) as its own dependency and opens a PR for each. When
the sub-actions must share one commit, no such PR can pass CI alone. This repository
therefore groups them, so one PR bumps them all (#1812):

```yaml
  groups:
    codeql-action:
      patterns:
        - "github/codeql-action/*"
```

### Full-Stack Example

A full-stack repo (e.g., npm + Go + Terraform + GitHub Actions) combines the
relevant ecosystem entries into a single `dependabot.yml`. See
[`dependabot/fullstack.yml`](dependabot/fullstack.yml) for a complete example.

## Auto-Merge Workflow

See [`workflows/dependabot-automerge.yml`](workflows/dependabot-automerge.yml).

Behavior:

- Triggers on `pull_request_target` from `dependabot[bot]`
- Fetches Dependabot metadata to determine update type and ecosystem
- For **GitHub Actions**: approves and auto-merges all version bumps including
  major, since actions are SHA-pinned and CI catches breaking interface changes
- For **app ecosystems**: approves **patch** and **minor** updates, direct or
  indirect; **major** updates are left for human review
- The size comes from the metadata in Dependabot's commit message: its update type
  or, for security updates, which carry none, the old and new versions. Missing or
  unreadable metadata, a dependency with no old version, and versions that do not
  compare (digests) all mean not eligible
- The size check only asks whether an update is a **major**: two different
  versions with the same leading number count as minor, so a downgrade
  (1.5.0 to 1.2.0) or a tag-variant change (1.2-bookworm to 1.2-alpine) is
  eligible when no update type is present. Required checks still gate the merge.
  A change of leading number, such as a calendar version 2025.1 to 2026.1,
  reads as major and waits for a person
- Auto-merge a person turned on for an ineligible PR is left alone. It waits for
  the branch rules, including the review, like on any other PR;
  `dependabot-rebase` does not act on it
- Uses `gh pr merge --auto --squash` so the merge only happens after CI passes
- **Provenance gate:** Dependabot metadata describes only Dependabot's commit, so
  before approving, every commit on the PR must be from Dependabot (or a branch
  update the App made via `update-branch`) and the head must still be the commit
  the event was for. The approval (`commit_id`) and the auto-merge request
  (`--match-head-commit`) are bound to that head SHA, and the workflow re-reads
  the PR after both writes. If any other commit lands on the branch, the workflow
  does not approve, disables auto-merge and dismisses its earlier approval — the
  PR then needs a human review. A withdrawal that cannot be completed fails the
  run. To hand it back to automation, have Dependabot recreate it
  (`@dependabot recreate`).
- **Accepted residual risk (2026-11-02):** native auto-merge has no form tied to
  one commit, so a foreign head can stay eligible for it until the revocation
  completes. The required approval of the last push should block a merge in that
  window, but this has not been tested end to end. The maintainer accepted this
  and kept native auto-merge. The direct merger is not exposed: it re-runs both
  gates and merges with `sha=`. Under a merge queue it re-runs both gates and
  enqueues with `expectedHeadOid=` instead (to be confirmed live in trial T3).
- **Required before `stable` (decided 2026-11-03):** the backstop above must be
  tested live before `dependabot-automerge/v2-stable` or
  `dependabot-rebase/v2-stable` moves to a release containing these gates. On a
  sandbox repo with the org rulesets and the Dependabot App, take a Dependabot
  PR the App has approved with auto-merge on, then push a non-Dependabot commit
  to its branch twice: once with a normal token, and once with a token whose
  pushes do not trigger workflows (the workflow `GITHUB_TOKEN`), so no
  `synchronize` run can revoke. Confirm neither head can merge, natively or
  through the merger. Record the result here; if either merges, stop the
  promotion.
- **Required checks are bound to their app:** a check the base branch's rules
  require counts only as a check run from the app the rule names
  (`integration_id`), or from GitHub Actions when the rule names none, which is
  the case for every rule in the org rulesets today. A commit status, or a run
  from any other app, with the same name does not satisfy it.
- **Required before `dependabot-rebase` is promoted:** the Dependabot App must
  have `checks: read` and `statuses: read`. The merger reads every check run and
  commit status with the App token, so caller stubs keep granting only
  `contents: write` and `pull-requests: write`. Without them the token cannot be
  minted and the job stops with an error naming the missing permissions; no PR
  is merged.

## Update and Merge Behind PRs Workflow

See [`workflows/dependabot-rebase.yml`](workflows/dependabot-rebase.yml).

When branch protection requires branches to be up-to-date (`strict: true`),
merging one Dependabot PR makes the others fall behind. Dependabot only rebases
PRs on its scheduled run (weekly) or when there are merge conflicts — not when
a PR merely falls behind `main`. Additionally, GitHub's auto-merge (`--auto`)
may not trigger when rulesets cause `mergeable_state` to report "blocked" even
when all requirements are met. Together, these issues stall Dependabot PR
merges indefinitely.

This workflow fires on every push to `main` (and can be triggered manually via
`workflow_dispatch` to flush the queue) and:

1. **Updates behind PRs** — calls the GitHub `update-branch` API with the
   **APP_TOKEN** on any Dependabot PR that is behind `main`. This adds a merge
   commit from `main` onto the PR branch. CI triggers normally because the
   APP_TOKEN is a GitHub App installation token, not `GITHUB_TOKEN`.
2. **Merges ready PRs** — directly merges any Dependabot PR that is up-to-date,
   has auto-merge enabled, is an [eligible update](#policy), has no reviewer
   requesting changes and no `needs-human-review` label, is `MERGEABLE`, and
   passes the merge gate (see *Merge-readiness check* below). The merge is bound to the verified head SHA.

**Where `main` requires a merge queue** (GraphQL `isMergeQueueEnabled`;
merge-queue ADR §4.3, `docs/initiatives/merge-queue-adr.md`, #1836), the App has
no bypass on the queue and the workflow changes for that PR:

- no `update-branch`: the queue tests each entry against the latest `main`;
- no direct merge, not even as the fallback below: a PR that passes the same
  merge gate is **enqueued** (`enqueuePullRequest`, bound to the verified head
  with `expectedHeadOid`), and counts as enqueued only when GitHub answers with
  a queue entry;
- no one-merge-per-run limit for enqueues: the queue serializes;
- a PR already in the queue is left alone;
- if the queue state cannot be read, the PR is skipped for this run with a
  warning (fail closed); the next push to `main` or the 4-hour schedule retries.

A required check must also run on the PR (`pull_request`), not only on
`merge_group`: the merge gate requires every required check on the PR head, so a
check that runs only on the queue keeps every Dependabot PR out of it.

**Open for trial T3:** an entry the queue ejects (a red merge group) keeps green
PR checks, so the next run enqueues it again; nothing bounds the retries yet.

The queue builds the squash commit from the repository's squash settings and
ignores a body given at merge time (trial T4 failed, merge-queue ADR §6.2), so the
fixed squash body (#1572) applies only to the direct merge. On a repo whose
squash message is the branch's commits (`COMMIT_MESSAGES`) the queue's commit
carries Dependabot's commit message: its links and YAML block, not the upstream
release notes.

**Standing rule (2026-12-28, merge-queue ADR §4.3):** no repo in
[`squash-pr-body-repos.json`](squash-pr-body-repos.json), whose squash message is
the PR body, may run the Dependabot lanes (`dependabot-automerge`,
`dependabot-rebase`) where `main` has a merge queue. The PR body holds the
upstream release notes, and they would land on `main`. The rule stands until the
PR body is rewritten to the fixed body before the enqueue
([#1853](https://github.com/combsmith/.github/issues/1853)), the rewrite is
trialled, and the result is recorded in the ADR. The applier's refusal and the audit
finding for it are [#1854](https://github.com/combsmith/.github/issues/1854) and
[#1855](https://github.com/combsmith/.github/issues/1855).

Using the app token for merges ensures each merge triggers a new push to `main`,
creating a self-sustaining chain that serializes Dependabot PR merges.

**GitHub App permission requirement:** The `combsmith-dependabot-automrg` GitHub App
must have the `workflows` permission (Read and write), and the rebase workflow requests
it on its token. Without it, GitHub refuses both the merge of any PR that changes a
workflow file (nearly every GitHub Actions bump) and an `update-branch` that brings
workflow changes from `main`, with *"refusing to allow a GitHub App to create or update
workflow"*. Grant it in the GitHub App settings: Settings → GitHub Apps →
combsmith-dependabot-automrg → Permissions → Workflows → Read and write, then accept
the updated permissions on the org installation.

**Chain-stall safety net:** The rebase workflow also runs on a 4-hour schedule
(`cron: '0 */4 * * *'`) in addition to `push: main` and `workflow_dispatch`.
This prevents the serialization chain from stalling in repos where no PR merges
to `main` occur for extended periods, without relying solely on external pushes.

**Fallback merge when `update-branch` fails (no merge queue only):** If `update-branch` fails (e.g., due to merge conflicts), the
workflow falls through to the direct merge attempt instead of skipping the PR
permanently. Where `main` requires a merge queue there is no `update-branch` and
no fallback: the PR is enqueued instead (above). The bypass actor (`bypass_mode: always`) can call `gh api .../merge`
directly when the branch is behind `main`, provided the PR's own CI has passed
and `strict_required_status_checks_policy` is `false` for the repo. If a repo
enforces `strict_required_status_checks_policy: true` (branches must be up to
date before merge), the fallback direct merge will also fail — ensure the
`combsmith-dependabot-automrg` App has the `workflows` permission (Read and write)
granted and accepted; requesting a permission the App lacks fails the token step
before `update-branch` is attempted.

**Why `update-branch` with APP_TOKEN (not `GITHUB_TOKEN` or `@dependabot rebase`):**

- **`GITHUB_TOKEN`** is subject to GitHub's recursive-trigger guard — events it
  causes do not create new workflow runs. Calling `update-branch` with
  `GITHUB_TOKEN` pushes to the PR branch but CI never runs, so the PR stays
  blocked indefinitely.

- **`@dependabot rebase`** only works when posted by a *user account* with push
  access. GitHub App bots are rejected even if their installation has
  `contents: write` — Dependabot replies "Sorry, only users with push access can
  use that command." This makes bot-posted `@dependabot rebase` unusable for
  automation.

- **APP_TOKEN** (a GitHub App installation token) is treated as a distinct
  identity and is **not** subject to the `GITHUB_TOKEN` recursive-trigger guard.
  Pushes via APP_TOKEN trigger CI workflow runs normally.

**Merge-readiness check:** The App merges with ruleset bypass, so GitHub's
`mergeable` state is not enough — bypass also skips the required-check
requirement. Before each direct merge the workflow requires, for the PR's
current head commit:

- auto-merge requested and `mergeable` is `MERGEABLE`;
- the update is one the [policy](#policy) lets automation merge, whoever turned
  auto-merge on. An ineligible update is reviewed and merged by a person under
  the branch rules;
- no reviewer's latest review requests changes, and the PR does not have the
  `needs-human-review` label. To hand a held PR back to this workflow, a person
  has the review updated or dismissed, or removes the label (see *What the label
  does not stop* below);
- **every** check run concluded `success`, `neutral` or `skipped` and every
  commit status is `success` — a failed, cancelled, timed-out, action-required,
  stale or still-pending check (required or not) keeps the PR out of the
  automated merge;
- every status check the base branch's rulesets require has reported;
- every commit on the PR is from Dependabot or is an `update-branch` merge by
  the App (same provenance gate as the auto-merge workflow).

The merge call passes the verified head SHA, so GitHub rejects it if the branch
moved after the check. Org agent jobs (`dev-lead / *`, `pr-auto-review / *`,
`pr-review / review`, `review / review`) from GitHub Actions are not counted, since
they do not test the change, unless the rulesets require them. A Dependabot PR held back by a failing non-required check
(e.g. a gitleaks false positive) needs a human to fix the check or merge it.
Gate logic: [`.github/scripts/dependabot/`](../.github/scripts/dependabot/README.md).

**What the label does not stop:** only `dependabot-rebase` reads `needs-human-review`.
The label is not a branch rule, and `dependabot-automerge` does not check it: an
eligible PR with the label is still approved, and GitHub's native auto-merge still
merges it once the branch rules are met. A label added after a PR enters a merge
queue does not take it out of the queue. To hold an eligible PR, turn its auto-merge
off as well, and remove it from the queue if it is there. The next push to the PR
runs `dependabot-automerge` again, which can turn auto-merge back on.

The hold and the final checks are best-effort: the gate reads them last, but the
merge is bound only to the head SHA. A review or label that lands in the seconds
between that last read and the merge call is not honoured; a bad merge can be reverted.

**Under a merge queue ([merge-queue ADR](../docs/initiatives/merge-queue-adr.md)
§4.3, 2026-12-27).** This workflow was built on `strict: true`. Since the strict flip
(2026-12-30) `strict` is `false` in all three org rulesets. Where no queue is live,
nothing tests a Dependabot PR against the latest `main` before the direct merge: the
merge-readiness check above reads the PR head only (ADR §4.3, §9). On a base branch that requires a merge
queue (GraphQL `isMergeQueueEnabled` is `true`, which covers a ruleset,
classic-protection or hand-managed queue; ADR §4.4; the repo-level `merge-queue` ruleset is live from ADR §6.1 step 2 on the ring-0 repo
and later steps elsewhere, whether or not strict is still on) a merge queue tests each
PR against the latest `main`, so a behind Dependabot PR no longer needs updating to merge.
The `merge-queue` ruleset gives the App no bypass, so a direct `PUT .../merge` is refused
there:

- `dependabot-automerge.yml` (`--auto`) enqueues the PR unchanged.
- `dependabot-rebase.yml` is routed through the queue: the `merge-queue` ruleset gives
  the App no bypass, the workflow drops `update-branch` and enqueues instead of calling
  `PUT .../merge`. The "strict false" direct-merge fallback above changes in the same
  release.
- If ring-0 trial T3 (ADR §6.2) shows the App cannot use the queue, the App keeps its
  bypass and its own lane, and the ADR records why.

Where `isMergeQueueEnabled` is `false`, this section stands as written. Where it cannot be read, the PR is skipped for that run with a warning (fail closed; ADR §4.4).

### Caller Stub Format

The repo-level `dependabot-rebase.yml` is a thin caller stub. It must use
**explicit secrets** (not `secrets: inherit`) and **write permissions**. Copy
[`workflows/dependabot-rebase.yml`](workflows/dependabot-rebase.yml) verbatim;
its job is:

```yaml
jobs:
  dependabot-rebase:
    permissions:
      contents: write      # the reusable checks out its gate tooling (contents: read)
      pull-requests: write # the reusable lists Dependabot PRs (pull-requests: read)
    uses: combsmith/.github/.github/workflows/dependabot-rebase-reusable.yml@dependabot-rebase/v2-stable
    secrets:
      APP_ID: ${{ secrets.APP_ID }}
      APP_PRIVATE_KEY: ${{ secrets.APP_PRIVATE_KEY }}
```

> **Why not `secrets: inherit`?** GitHub reusable workflows receive no more
> permissions than the calling job grants them. A caller with `permissions: read`
> prevents the reusable from making any write API calls — branch updates and
> merges silently fail. Additionally, `secrets: inherit` with mismatched
> permission levels can cause `startup_failure` on the reusable job. Always use
> explicit secrets and grant write permissions.

To manually flush the Dependabot PR queue after fixing a stalled pipeline:

```bash
gh workflow run dependabot-rebase.yml --repo combsmith/<repo>
```

### Manual Rebase (Break-Glass)

If the automated chain stalls and a Dependabot PR is stuck behind `main`, any
user with push access can unblock it by posting `@dependabot rebase` directly:

```bash
# Post @dependabot rebase as a user with push access (not a bot):
gh pr list --repo combsmith/<repo> --label dependencies --json number \
  --jq '.[].number' | xargs -I{} gh pr comment {} --repo combsmith/<repo> \
  --body "@dependabot rebase"
```

This must be run as a human user (e.g. `gh auth status` should show your account,
not a bot). Dependabot ignores the command from GitHub App bot accounts.

### CODEOWNERS Approval Timing

GitHub evaluates code owner status **at the time an approval is submitted**, not
retroactively. If `CODEOWNERS` is updated (e.g., bot accounts are added), existing
approvals from those accounts on open PRs are not retroactively credited.

To re-trigger fresh approvals after a CODEOWNERS change, use the manual rebase
command above — each new Dependabot push causes the automerge workflow to fire
and submit a fresh approval.

## Vulnerability Audit CI Check

See [`workflows/dependency-audit.yml`](workflows/dependency-audit.yml).

This workflow template detects the ecosystems present in the repo and runs the
appropriate audit tool:

| Ecosystem | Tool | Command |
|-----------|------|---------|
| npm | `npm audit` | `npm audit --audit-level=low` per `package-lock.json` (fails on any advisory) |
| pnpm | `pnpm audit` | `pnpm audit --audit-level low` per `pnpm-lock.yaml` |
| Go | `govulncheck` | `govulncheck ./...` per `go.mod` directory |
| Rust | `cargo-audit` | `cargo audit` per `Cargo.toml` workspace |
| Python | `pip-audit` | `pip-audit .` per `pyproject.toml` / `-r requirements.txt` |

The workflow fails if any known vulnerability is found, blocking the PR from merging.

## Applying to a Repository

1. Copy the appropriate `dependabot.yml` template to `.github/dependabot.yml`,
   adjusting `directory` paths as needed.
2. Add `workflows/dependabot-automerge.yml` to `.github/workflows/`.
3. Add `workflows/dependabot-rebase.yml` to `.github/workflows/` (required for
   all repos using the `code-quality` ruleset with `require_branches_to_be_up_to_date: true`).
   Copy verbatim from [`standards/workflows/dependabot-rebase.yml`](workflows/dependabot-rebase.yml)
   — do **not** modify the secrets block or permissions.

   > **Note:** The rebase workflow is **not** required for `require_code_owner_review`.
   > The correct solution for CODEOWNERS enforcement is to list the
   > `@combsmith/org-leads` team in every CODEOWNERS pattern — see the
   > [CODEOWNERS Standard](codeowners-standard.md). The earlier approach of
   > using `gh api .../merge` as a bypass was fragile and has been superseded.
4. Add `workflows/dependency-audit.yml` to `.github/workflows/`.
5. **GitHub App permissions** — the Dependabot GitHub App requires
   `contents: write`, `pull_requests: write`, `checks: read`, `statuses: read` and
   `workflows: write`.
   The rebase workflow's merge gate reads check runs and commit statuses with the
   App token; without `checks: read` and `statuses: read` it stops with an error.
   Grant: GitHub App settings → Permissions → Repository, then accept the updated
   permissions in the org's installed-app settings. The rebase workflow requests
   `workflows: write` because merging a GitHub Actions bump changes a workflow
   file; its token step fails if the App has not been granted it.

6. **GitHub App secrets** — `APP_ID` and `APP_PRIVATE_KEY` are managed at the
   **organization level** (`gh secret set <name> --org combsmith --visibility all`),
   not per-repo. The caller stubs pass these explicitly via:

   ```yaml
   secrets:
     APP_ID: ${{ secrets.APP_ID }}
     APP_PRIVATE_KEY: ${{ secrets.APP_PRIVATE_KEY }}
   ```

   Per-repo `APP_ID` / `APP_PRIVATE_KEY` settings are deprecated drift — once the org
   secrets are confirmed in place, delete any per-repo copies so there's a
   single source of truth and rotations propagate everywhere.

   **Verify before deleting per-repo copies.** Run

   ```bash
   gh secret list --org combsmith | grep -E '^(APP_ID|APP_PRIVATE_KEY)\s'
   ```

   to confirm both org-level secrets exist with `visibility: all`. Only after
   both secrets are confirmed should you run `gh secret delete APP_ID --repo <repo>`
   to clean up per-repo copies — otherwise `gh pr review` calls fail with
   `Secret APP_ID is required`.
7. Create the `security` and `dependencies` labels in the repository if they
   don't already exist.
8. Require `dependency-audit / Audit gate` (set by the codified `code-quality`
   ruleset — `scripts/apply-rulesets.sh`). It fails when any per-ecosystem
   audit fails. Do **not** require the per-ecosystem audit jobs
   (`npm audit`, `govulncheck`, `cargo audit`, `pip-audit`, `pnpm audit`) —
   each runs only when its ecosystem is detected (npm/pnpm by lockfile;
   Go, Cargo and Python by manifest), and GitHub treats a job skipped by its
   `if:` as passing, so a required scanner that never ran would still satisfy
   its check.
