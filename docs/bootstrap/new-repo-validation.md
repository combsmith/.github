# New-repo onboarding — primary path & end-to-end DRY_RUN validation

_Epic #964 · Phase 3 (#970). Validation recorded 2026-06-28._

> **Discoverable summary of this path:** [AGENTS.md → Creating a new repository](../../AGENTS.md#creating-a-new-repository).

This is the recorded, end-to-end validation that the documented onboarding path —
**"Use this template" → `scripts/bootstrap-new-repo.sh` → ring confirmation** —
produces a fully org-compliant repo, exercised under `DRY_RUN` with no drift.

## Primary onboarding path (one-click + one-command)

1. **Use this template.** Create the repo from `combsmith/repo-template`
   (`seed-repo-template.sh`, in `combsmith/.github-private`, keeps that template in sync with `combsmith/.github`
   `standards/`). This seeds day-0 only: the thin-caller workflow stubs pinned to
   their published `@<name>/stable` channel tags plus the root/baseline files
   (CODEOWNERS, AGENTS.md/CLAUDE.md pointers, LICENSE, `.gitignore`,
   `BOOTSTRAP.md`; `SECURITY.md` is inherited org-wide from `combsmith/.github`). Then follow `BOOTSTRAP.md` for the two per-stack picks
   (Dependabot stack, `ci.yml`).
2. **Run the bootstrap.** `bash scripts/bootstrap-new-repo.sh owner/new-repo`
   brings repo settings, security/GHAS + secret-scanning push protection, the two
   sanctioned rulesets (with required checks + bypass actors), the standard label
   set, and CODEOWNERS verification to org compliance by orchestrating the existing
   `apply-*` scripts. It reimplements no policy.
3. **Confirm the release ring.** The ring is an auditable choice (default
   `stable`, record-only). A non-stable ring is registered in both central files
   and the caller stub is repinned to the matching `@<agent>/<ring>` channel tag.

Preview any run with `DRY_RUN=true` first — it prints the full intended state and
makes zero write API calls.

> **Template seeds day-0 only.** Ongoing standards updates to an existing repo
> still flow through the PR-based sync (`deploy-standard-workflows.sh` /
> `aw-standards-sync.sh`), not by re-templating. The legacy manual runbook is the
> **existing-repo fallback**, not the primary path.

## Recorded DRY_RUN walkthrough

Captured with `gh` stubbed to a no-op reader (`echo '{}'`) so the real sub-scripts
(`apply-repo-settings.sh`, `apply-rulesets.sh`) run end-to-end without network or
writes — the same seam the bats suite uses. Executable form:
`tests/test_bootstrap_new_repo.bats` → _"e2e DRY_RUN: covers the whole
intended-state surface with no write calls (#970 AC #2/#3)"_.

### Default ring (`stable`)

```text
$ DRY_RUN=true GITHUB_ACTOR=octocat bash scripts/bootstrap-new-repo.sh combsmith/acme-service
[bootstrap] repo=combsmith/acme-service dry_run=true ring=dev-lead/stable
[bootstrap] (1/5) release ring confirmation (dev-lead/stable)
  [ring-audit] repo=combsmith/acme-service agent=dev-lead ring=stable operator=octocat at=... decision=recorded
  ring=stable — record-only; no central-file change required (covered by the '*' catch-all)
[bootstrap] (2/5) repo settings + security/GHAS + push protection
[dry-run] would patch security_and_analysis on combsmith/acme-service: secret_scanning secret_scanning_push_protection secret_scanning_ai_detection secret_scanning_non_provider_patterns dependabot_security_updates
[dry-run] would disable auto-trigger for apps 1236702 347564 on combsmith/acme-service
[bootstrap] (3/5) sanctioned fleet rulesets (pr-quality + code-quality)
[apply-rulesets] repo=combsmith/acme-service dir=<materialized from combsmith/.github> dry_run=true
  create ruleset 'code-quality' on combsmith/acme-service
    [dry-run] POST repos/combsmith/acme-service/rulesets
  create ruleset 'pr-quality' on combsmith/acme-service
    [dry-run] POST repos/combsmith/acme-service/rulesets
[apply-rulesets] done (2 ruleset(s))
[bootstrap] (4/5) standard label set
  [dry-run] would ensure label 'needs-human-review' on combsmith/acme-service
  [dry-run] would ensure label 'ack-test-deletion' on combsmith/acme-service
  [dry-run] would ensure label 'dependencies' on combsmith/acme-service
  [dry-run] would ensure label 'automerge' on combsmith/acme-service
[bootstrap] (5/5) verify CODEOWNERS team (@combsmith/org-leads first owner)
  [dry-run] would verify @combsmith/org-leads is the first CODEOWNERS owner on combsmith/acme-service

[bootstrap] PASS — combsmith/acme-service bootstrapped to org compliance (dry-run)
```

### Non-stable ring (`--ring ring1`)

The ring step additionally registers the repo in both central files and repins the
caller stub — and asserts no drift before writing:

```text
[bootstrap] (1/5) release ring confirmation (dev-lead/ring1)
  [ring-audit] repo=combsmith/acme-service agent=dev-lead ring=ring1 operator=octocat at=... decision=registered
  [dry-run] would add combsmith/acme-service to dev-lead 'ring1' members in canary-rings.json
  [ring] would register combsmith/acme-service in combsmith/.github:scripts/lib/ring-pins.sh for channel dev-lead/ring1 (cross-repo PR, keeps central files in sync)
  [ring] would repin combsmith/acme-service caller stub .github/workflows/dev-lead.yml to @dev-lead/ring1
  ring consistency OK — combsmith/acme-service sits in 'ring1' across both central files and its stub pins @dev-lead/ring1
```

## Intended state covered (no drift)

| Surface | Source of truth | Verified in walkthrough |
|---|---|---|
| Repo settings + security/GHAS | `apply-repo-settings.sh` | `security_and_analysis` patch intent |
| Secret-scanning push protection | `lib/push-protection.sh` | `secret_scanning_push_protection` in the patch set |
| Check-suite auto-trigger (Claude/CodeRabbit) | `apply-repo-settings.sh` | `would disable auto-trigger for apps 1236702 347564` |
| `pr-quality` ruleset + bypass actors | `combsmith/.github` → `standards/rulesets/pr-quality.json` | created; bypass = OrganizationAdmin + Integration (`bypass_mode: always`) |
| `code-quality` ruleset + required checks + bypass | `combsmith/.github` → `standards/rulesets/code-quality.json` | created; required checks SonarCloud, CodeQL, agent-shield, dependency-audit; same bypass actors |
| Required status checks | carried in the ruleset JSONs | not wired by bootstrap — live in `code-quality.json` |
| Standard labels | `bootstrap-new-repo.sh` `BOOTSTRAP_LABELS` | needs-human-review, ack-test-deletion, dependencies, automerge |
| CODEOWNERS team | new repo's `.github/CODEOWNERS` | first owner verified = `@combsmith/org-leads` |
| Recorded ring | `standards/canary-rings.json` (+ cross-repo `ring-pins.sh`) | audited; stable record-only / non-stable registered with no drift |
| No drift | — | `DRY_RUN` emits **zero** write API calls |

<a id="codeql-advanced-path-default-and-opt-out-1701"></a>

## CodeQL: the stub is the only path (#1701, #1795)

**The `codeql.yml` stub is the only supported CodeQL path.** The owner decided on
2026-12-19 (#1793) that the required `CodeQL` check is bound to the GitHub
Actions app; CodeQL default setup posts `CodeQL` from GitHub Advanced Security,
so a repo on default setup alone cannot merge. The `--codeql default` opt-out is
retired (#1795): bootstrap rejects `--codeql default` and `CODEQL_SETUP=default`
with an error, before any step runs.

`repo-template` runs CodeQL advanced setup (#1696), so a repo created from it
inherits the org-standard `.github/workflows/codeql.yml` stub. The repo settings
step turns CodeQL default setup on, and GitHub rejects an advanced upload while
default setup is on, so without this step the new repo's `CodeQL` check fails
from its first PR. There is no separate code-security configuration to attach:
the org default configuration has `code_scanning_options.allow_advanced: true`,
so switching default setup off per repo sticks. The CodeQL step
(`step_codeql_stub`, run after the rulesets) makes the stub, the advanced list
and default setup agree (`--codeql advanced`, the only value, is the default):

| Situation | What bootstrap does |
|---|---|
| Repo has the stub, not yet listed | 1. Opens one PR on `combsmith/.github` (branch `codeql-advanced/<repo>`) that adds the repo to `CODEQL_ADVANCED_EXCEPTIONS` in `scripts/lib/codeql-advanced.sh` and adds its row to the exception table in `standards/ci-standards.md` §2. It edits the upstream files, not your checkout, and opens no PR if the repo is already listed upstream. 2. Reads the repo's attached code-security configuration and fails, without touching default setup, unless it allows advanced setup (`code_scanning_options.allow_advanced`); an org owner then attaches one that does (the org default does) and re-runs. 3. Switches default setup to `not-configured` and waits (bounded by `CODEQL_DEFAULT_SETUP_POLL_TRIES` × `CODEQL_DEFAULT_SETUP_POLL_SLEEP`, default 30 × 5s) until it reports `not-configured`, else fails. See [advanced-security.md § CodeQL advanced-setup repos](../../standards/advanced-security.md#codeql-advanced-setup-repos). |
| Repo already on the advanced list | Keeps the stub and runs steps 2–3 above. If the repo has no `codeql.yml`, fails without touching default setup (switching it off would leave no CodeQL analysis). |
| Repo has no `codeql.yml` | Fails the `codeql-stub` step (non-zero, FAIL summary; later steps skipped): the repo cannot satisfy the required CodeQL check, which is bound to GitHub Actions (#1793, #1795). The step itself writes nothing, but the earlier `repo-settings` step has already run `apply-repo-settings.sh`, which for an unlisted repo with default setup off switches default setup **on** (`configured`) outside a dry run, so default setup is on after the failed run. Add `standards/workflows/codeql.yml` as `.github/workflows/codeql.yml`, list the repo in `CODEQL_REUSABLE_RULESET_REPOS` and adopt the reusable ruleset (the stub reports `CodeQL / CodeQL`; see [ci-standards.md §2](../../standards/ci-standards.md#2-codeql-analysis-org-reusable-workflow)), then re-run. |
| `--codeql default` / `CODEQL_SETUP=default` | Rejected with an error pointing at #1795; nothing is written. |

**Merge the list PR promptly.** Until it lands, `apply-repo-settings.sh` does not
know the repo is approved for advanced setup. Merging is not sufficient on its own
for a repo that runs the settings self-heal workflow: that workflow checks out
`apply-repo-settings/v1-stable`, which can still predate the list entry, and its
next run would re-enable default setup so advanced uploads fail. Confirm the
`apply-repo-settings/v1-stable` channel includes the entry (promote it with
`cut-release.sh` if not) before relying on that workflow. The compliance audit reports any
repo whose stub, list membership and default setup disagree:

- `codeql-stub-unlisted`: the repo ships `codeql.yml` but is not listed.
- `codeql-stub-missing` (error): the repo is not listed and ships no `codeql.yml`, so it cannot merge — even if default setup still scans it (#1795).
- `codeql-default-setup-enabled`: the repo is not listed and default setup is still on.
- `codeql-advanced-workflow-missing`: the repo is listed but ships no `codeql.yml`.
- `codeql-advanced-config-disallows-advanced`: the repo is listed but its attached configuration does not allow advanced setup.
- `codeql-default-setup-conflicts-advanced`: the repo is listed but default setup is still on.

Preview: `DRY_RUN=true` prints the list PR and the default-setup switch, and
writes nothing. The executable form is
`test/scripts/bootstrap-new-repo/codeql-stub.bats`, and the audit side is
`test/scripts/compliance-audit/codeql-advanced-exception.bats`.

```text
$ DRY_RUN=true bash scripts/bootstrap-new-repo.sh combsmith/acme-service
  [codeql] setup=advanced: checking combsmith/acme-service for an inherited .github/workflows/codeql.yml
  [dry-run] would open a PR on combsmith/.github adding acme-service to CODEQL_ADVANCED_EXCEPTIONS (scripts/lib/codeql-advanced.sh) and the exception table (standards/ci-standards.md)
  [dry-run] would check that the code-security configuration attached to combsmith/acme-service allows advanced setup, then switch CodeQL default setup to not-configured and confirm it

$ DRY_RUN=true bash scripts/bootstrap-new-repo.sh --codeql default combsmith/acme-service
::error::--codeql default (CODEQL_SETUP=default) is retired (#1795): the required CodeQL check is bound to the GitHub Actions app (#1793), …
```

## Detecting a repo that skipped the bootstrap (#1724)

A repo created or moved outside the template + `bootstrap-new-repo.sh` path shows up
in the compliance audit as many unrelated findings that all have one cause. When a
repo reports `allow_auto_merge`, `delete_branch_on_merge` **and** `missing-codeowners`
in the same run (the settings the bootstrap always applies, plus the CODEOWNERS the
template seeds), `check_bootstrap_signature()` in `scripts/compliance-audit.sh` adds
one root-cause finding, `bootstrap/not-bootstrapped` (error). That finding is routed to
`dev-lead:hands-off`, because the fix needs an org-admin PAT. Its issue body has the
`DRY_RUN=true` and real bootstrap commands and the manual steps from
[AGENTS.md → Creating a new repository](../../AGENTS.md#creating-a-new-repository).
Before bootstrapping, confirm the repo is live; archive it if it is not.

## AC #1 — cross-repo checklist cutover (combsmith/.github)

The two onboarding checklists live in **`combsmith/.github`**, not in this
repo, so they are landed via the standards cross-repo PR pattern
(`STANDARDS_REPO=combsmith/.github`, as `aw-standards-sync.sh` does), not on
this branch. The cutover content to apply (landed: both sections now point to
[AGENTS.md → Creating a new repository](../../AGENTS.md#creating-a-new-repository)):

- **`standards/github-settings.md` — "Applying to a New Repository":** lead with
  **"Use this template" + `scripts/bootstrap-new-repo.sh`** as the primary,
  one-click + one-command path (it applies repo settings, both rulesets with bypass
  actors + required checks, labels, CODEOWNERS, and secret-scanning push
  protection). Demote the existing 9-step manual settings runbook to an
  **existing-repo fallback**.
- **`standards/ci-standards.md` — "Applying to a New Repository":** same cutover —
  template + bootstrap first; the 13-step CI checklist becomes the existing-repo
  fallback. State explicitly that the template seeds **day-0 only** and ongoing
  CI/standards updates continue to flow through the PR-based sync
  (`deploy-standard-workflows.sh`), which remains the ongoing-sync path for
  existing repos and is out of scope to replace.

## See also

- `scripts/bootstrap-new-repo.sh` — the orchestrator (issues #967, #968)
- `scripts/seed-repo-template.sh` in `combsmith/.github-private` — day-0 template seeding + the generated
  `BOOTSTRAP.md` (#966), with its suite `tests/test_seed_repo_template.bats` there. That repo is the one home of
  the seeder; this repo's `scripts/emit-standard-file.sh` only prints a standard file.
- `tests/test_bootstrap_new_repo.bats` — the executable validation of the orchestrator
