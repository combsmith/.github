# ADR: The first-party exception to CodeQL `actions/unpinned-tag` is a model pack in git

- **Status:** Accepted
- **Date:** 2026-12-10
- **Scope:** every `combsmith` repository that runs CodeQL's `security-extended` suite
- **Issue:** combsmith/.github#1696 (unblocks #1670, and so #1671; part of #1672)
- **Related standards:** [`standards/ci-standards.md` §2](../../standards/ci-standards.md#org-standard-advanced-setup-the-codeqlyml-stub),
  [Exception: internal reusable workflow references](../../standards/ci-standards.md#exception-internal-reusable-workflow-references),
  [`standards/advanced-security.md` § CodeQL advanced-setup repos](../../standards/advanced-security.md#codeql-advanced-setup-repos),
  [SonarCloud suppression ADR](sonarcloud-suppression-adr.md) (the same "suppress in git, never in the UI" rule)

## Context

Every org-standard caller stub pins a first-party channel tag on purpose, for
example `combsmith/.github/.github/workflows/<name>-reusable.yml@<name>/v1-stable`.
The channel tag is the release and rollback mechanism. CodeQL's
`actions/unpinned-tag` query (security severity 5.0, so **medium**) flags each
one. The query is in the `security-extended` suite, not the default suite. On
the repos that run `extended`, the org `code-quality` ruleset's `code_scanning`
rule (`security_alerts_threshold: medium_or_higher`) blocks every pull request
that adds or changes a stub. Five approved #1670 sync PRs were stuck this way.

The owner decided (2026-12-10) to fix this at the source: CodeQL advanced setup,
with the exception kept in git and reviewable, scoped to first-party refs only,
and keeping `security-extended`. Alerts are not dismissed in the UI.

The options for scoping the exception:

| Mechanism | Scope | In git? | Notes |
|-----------|-------|---------|-------|
| Dismiss alerts in the UI | per alert | No | Ruled out by the decision |
| `query-filters: exclude: id: actions/unpinned-tag` | whole query | Yes | Also hides third-party tag pins; ruled out |
| SARIF post-filter (`scripts/codeql-filter-org-pins.sh`, used by the inline meta-repos) | per result | Yes | Runs after CodeQL: needs `upload: failure-only`, a second upload step and a check that only org results were dropped. Another script to copy or fetch per repo |
| Custom query wrapping `actions/unpinned-tag` with an owner allow list | per result | Yes | A fork of a GitHub query to maintain across bundle upgrades |
| **Model pack extending `trustedActionsOwnerDataModel`** | per owner | Yes | The query's own extension point, below |

`UnpinnedActionsTag.ql` skips any `uses:` whose owner is in the extensible
predicate `trustedActionsOwnerDataModel` (`codeql/actions-all` 0.4.3 and later,
first shipped in CodeQL CLI 2.20.5). The CodeQL Action commit the org pins
(release `v4.39.6`, annotated with that action tag so Dependabot bumps it, #1689)
defaults to CLI 2.27.6, well past that. The default data trusts
`actions`, `github` and `advanced-security`. GitHub documents adding an owner
through a model pack. Model packs under `.github/codeql/extensions/` of the
checkout are picked up automatically by both default and advanced setup.

## Decision

1. **The exception is the model pack**
   [`standards/codeql/extensions/combsmith-actions-trusted-owner/`](../../standards/codeql/extensions/combsmith-actions-trusted-owner/).
   It adds exactly one row, `["combsmith"]`, to `trustedActionsOwnerDataModel`.
   A third-party action or reusable workflow pinned by tag is still reported.
   The pack's bats suite fails if any other owner, any `!owner` row or any other
   extensible predicate is added. Such a change needs a new ADR.
2. **It lives once, in this repo.** The org-standard reusable
   [`.github/workflows/codeql-reusable.yml`](../../.github/workflows/codeql-reusable.yml)
   checks out the pack, the central config
   [`standards/codeql/codeql-config.yml`](../../standards/codeql/codeql-config.yml)
   (`security-extended`) and its scripts from `combsmith/.github` at its own
   commit (`job.workflow_sha`). It then installs the pack into the caller's
   `.github/codeql/extensions/` with
   [`scripts/codeql-install-model-pack.sh`](../../scripts/codeql-install-model-pack.sh).
   That script refuses to run when the caller already has a file at that path.
   A repo gets the exception by pinning a channel, so it cannot widen the
   exception, and a change to the pack goes through the canary rings like any
   reusable change. The fleet does not hold 30 copies to keep in step.
3. **Repos opt in by being listed.** A repo runs the thin caller stub
   [`standards/workflows/codeql.yml`](../../standards/workflows/codeql.yml) only
   when [`scripts/lib/codeql-advanced.sh`](../../scripts/lib/codeql-advanced.sh)
   lists it as a stub consumer. Its canary rings (`standards/canary-rings.json`)
   name only stub consumers: `incubator` (next), `worldchest` (ring0),
   `empower-personal-dashboard` (ring1), the rest stable. The usual canaries
   (`.github-private`, `.github`) run an inline workflow that is also named
   `CodeQL`, which would give the gate a baseline the candidate never samples.
   The standards sweep deploys the stub only to the listed stub consumers,
   because GitHub rejects the stub's upload while default setup is still on. The
   compliance audit pin-checks the stub and checks that default setup is off.
   The first consumers are the five `extended` repos from #1696.
4. **Default setup's identity is kept.** The upload uses the tool `CodeQL` and
   the categories `/language:<id>`, the same as default setup. The `code_scanning`
   rule, which requires the tool `CodeQL`, keeps applying, and existing alerts
   are carried over instead of duplicated. Languages come from GitHub's language
   breakdown, as with default setup ([`scripts/codeql-languages.sh`](../../scripts/codeql-languages.sh)),
   always including `actions`.
5. **The proof is a live fixture.**
   [`codeql-trusted-owner-tests.yml`](../../.github/workflows/codeql-trusted-owner-tests.yml)
   runs the pinned CodeQL bundle with the central config on a fixture holding
   first-party and third-party tag pins, as steps and as reusable jobs. With the
   pack, only the third-party pins are flagged. Without the pack (the control),
   both are flagged, so the first run is not passing vacuously.

## Consequences

- The five repos' stubs stop raising `actions/unpinned-tag` once they are cut
  over, and their #1670 sync PRs can merge without an admin bypass or a
  dismissal. A third-party tag pin in those repos still blocks a PR, as it should.
- A repo that runs the stub cannot keep its own pack at
  `.github/codeql/extensions/combsmith-actions-trusted-owner`: the analysis fails
  instead.
- A repo's **other** model packs under `.github/codeql/extensions/` still load.
  One of them could trust a third-party owner. That would be a reviewed change
  in that repo's git history, but no check catches it yet (follow-up).
- Each repo's cutover needs a repo-admin action: default setup is switched off
  per repo (`PATCH .../code-scanning/default-setup state=not-configured`). That
  holds only because the org default code-security configuration, which every
  listed repo stays on, has `code_scanning_options.allow_advanced: true`; there
  is no separate advanced-setup configuration
  ([advanced-security.md](../../standards/advanced-security.md#codeql-advanced-setup-repos)).
  Between turning default setup off and merging the stub, the repo has no CodeQL
  analysis.
- The inline meta-repos (`.github`, `.github-private`) keep their SARIF
  post-filter. They run the default suite, so the filter has nothing to drop
  today. Moving them to the model pack is optional and not part of this change.
- The ruleset's `CodeQL` context on a pull request is met by the code-scanning
  results check that every CodeQL upload posts. The stub's caller job is named
  `CodeQL`, so its gate reports as `CodeQL / CodeQL` (maintainer decision
  2026-12-10, #1689). A stub consumer that later adopts a merge queue needs the
  bare `CodeQL` context on `merge_group`, as the meta-repos do.

## Follow-up

- Owner: confirm the five repos' attached configuration allows advanced setup,
  cut the `codeql/v1-*` channel tags, then run
  `deploy-standard-workflows.sh --workflow codeql.yml` for each repo after
  disabling its default setup. On the first canary (`incubator`, the `next`
  ring), confirm that: the `CodeQL` context reports; the alert on the stub
  closes rather than being duplicated; and the five #1670 PRs go green on re-run.
- `repo-template` is a stub consumer, and new repos are created from it, so a new
  repo inherits `codeql.yml` but is not on the list. `bootstrap-new-repo.sh`
  (`step_codeql_stub`) now puts such a repo on the advanced path (#1701): it
  opens a PR adding the repo to `scripts/lib/codeql-advanced.sh`, checks that
  its attached configuration allows advanced setup, and switches its default
  setup off. The `--codeql default` opt-out (a PR removing the inherited stub)
  is retired (#1795): the required `CodeQL` check is bound to GitHub Actions
  (#1793), so a repo on default setup alone cannot merge. The stub (or an inline
  workflow) is the only supported CodeQL path, and bootstrap rejects
  `--codeql default`.
- Optional: an audit check that no repo-side model pack extends
  `trustedActionsOwnerDataModel`.
- Done: the rest of the fleet moved from default setup to the stub (rings 2
  and 3, #1758, #1766). Since #1795 the stub is required, not optional.
