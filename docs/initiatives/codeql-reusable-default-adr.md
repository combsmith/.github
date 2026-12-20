# ADR: Org-managed CodeQL through the reusable workflow is the default

- **Status:** Proposed
- **Date:** 2026-12-14
- **Scope:** every `combsmith` repository
- **Issue:** combsmith/.github#1690 (step 3 of 3, after #1689 and the pilot
  combsmith/broodminder-data#272). Supersedes the direction of PR #1623.
- **Builds on:** [ADR: first-party exception is a model pack](codeql-first-party-pin-exception-adr.md),
  ADR-0001 (thin caller and reusable workflow), ADR-0002 (channel-tag pins, rings
  and the exception to SHA pinning)
- **Standard:** [`standards/ci-standards.md` §2](../../standards/ci-standards.md#2-codeql-analysis-org-reusable-workflow)

## Context

Until now the CodeQL standard was GitHub-managed default setup with the `default`
suite. That choice was recorded in the standard itself, not in an ADR, for three
reasons: GitHub manages the analyzer versions, GitHub detects languages
automatically, and there is less CI surface. The repos that needed
`security-extended` already ran the org stub, so the org first-party pin
exception could apply (#1696).

The broodminder-data pilot ran that stub with default setup `not-configured`.
Its evidence is in
[broodminder-data#279](https://github.com/combsmith/broodminder-data/pull/279#issuecomment-7687710171):

- `combsmith/*` `actions/unpinned-tag` alerts went from 10 to 0;
- no other alert changed;
- a third-party tag pin (`docker/setup-buildx-action@v3`) is still reported.

## Decision

1. **The standard is the stub with default setup `not-configured`.** Each repo runs
   `standards/workflows/codeql.yml` verbatim. The stub calls
   `codeql-reusable.yml` at its `codeql` ring channel, which gives:
   - `security-extended`, from the central config;
   - the model-pack exception;
   - a run on `merge_group`;
   - the required context `CodeQL / CodeQL`, through the
     `code-quality-codeql-reusable` ruleset.
2. **The exception is owner-wide.** The model pack trusts the owner `combsmith`, so
   `actions/unpinned-tag` skips **every** `combsmith/*` ref, plain tags and
   branches included, not only `<name>/v<M>-<tier>` channel tags. The ref form
   is governed by the pinning policy and the audit's stub pin checks, not by
   CodeQL. Narrowing the exception to channel tags would need a different
   mechanism (a SARIF filter or a forked query) and a new ADR.
3. **The reusable meets the old reasons for default setup:**
   - *Managed versions:* `codeql-action` is SHA-pinned once, in the reusable.
     Dependabot bumps it, and the bump reaches repos through the channel rings.
   - *Automatic languages:* `scripts/codeql-languages.sh` reads GitHub's language
     breakdown on every run and always includes `actions`.
   - *Less CI surface:* one input-free stub per repo. The config, pack and
     scripts live once, in this repo.
4. **No opt-down (superseded by #1795).** This decision first let a repo keep
   default setup with the `default` suite given a written reason
   (`CODEQL_DEFAULT_SETUP_REPOS`). On 2026-12-19 the owner bound the required
   `CodeQL` check to the GitHub Actions app (#1793); default setup posts it from
   GitHub Advanced Security, so an opted-down repo could not merge. The path was
   removed in #1795: the stub (or an inline workflow) is the only CodeQL path.
5. **The rollout goes in rings:**
   - ring 1: the repos already on `extended`;
   - ring 2: the JS/TS repos on the `default` suite (`broodly`, `TalkTerm`,
     `google-app-scripts`);
   - ring 3: the rest.

   A repo waiting for its ring keeps default setup as a floor. The compliance
   audit reports it as `codeql-stub-missing` / `codeql-default-setup-enabled`,
   each with the cutover remediation.

## Consequences

- Repos moving off the `default` suite may see new alerts. The `code_scanning`
  merge rule blocks a pull request only on alerts in its own diff lines.
  Pre-existing alerts go to the weekly CodeQL Audit.
- The org owns analyzer upgrades. A broken `codeql-action` bump is caught by the
  canary rings, not by GitHub.
- Each cutover still needs a repo-admin action (default setup `not-configured`)
  and an org-owner ruleset run (`apply-rulesets.sh --org`).
- The org default code-security configuration keeps
  `code_scanning_default_setup: enabled`. This is a standing decision per issue
  #1774: the rulesets, not the configuration, enforce advanced setup on
  advanced-setup repos, so default setup stays on org-wide.
