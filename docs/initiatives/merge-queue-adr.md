# ADR: GitHub Merge Queue in Place of "Require Branches to Be Up to Date"

- **Status:** Recommended. This is the maintainer's decision of 2026-12-27: adopt GitHub
  merge queue, stop the update-branch automation from keeping PRs current, and turn off
  "require branches to be up to date" (`strict`). **Fleet rollout is gated on the ring-0
  trial T3 (§6.2); T5 passed.** T2 also gated it until the strict flip of 2026-12-30 took
  away its premise for queued repos (see that update). Apart from that flip and ring 1
  (`TalkTerm`, `bmad-bgreat-suite`, see the 2027-01-01 update), nothing beyond ring 0
  is applied until T3 passes and its result is appended here. Ring 0 is `.github-private` and, from
  2026-12-30, `.github`. By the Maintainer's decision of 2026-12-30, strict is already
  off org-wide (see the 2026-12-30 update). T1 failed; its question (can
  the queue be delivered as an org ruleset?) is answered by per-repo delivery (§5). T4
  failed too; the Maintainer accepted it with a fallback (§4.1, §4.3). T5 passed
  (2026-12-29, §6.2).
- **Date:** 2026-12-27
- **Update 2026-12-27 (T1 failed):** the org rulesets API rejects a `merge_queue` rule
  on Team (§6.2). The queue is delivered as a **per-repo** ruleset instead, created
  from the same `merge-queue.json` by `apply-rulesets.sh --repo <owner/repo> merge-queue`
  (§5). Ring 0 runs that way on `.github-private`. The strict flip (§6.1, step 4) is
  unchanged. Fleet rollout stays gated on T2, T3 and T5 (T4 failed and was accepted with
  a fallback, see the 2026-12-28 update). Unlike the original record, this update
  also changes code: `apply-rulesets.sh --org` refuses `merge-queue`, and the
  compliance-audit remediation for it names the repo mode.
- **Update 2026-12-28 (T4 failed, fallback accepted by the Maintainer):** the queue writes
  the squash message from the repository's settings and ignores a subject or body given
  at merge time (§6.2). The fallback is a rule, not a setting change: no path may rely on
  a merge-time message (§4.1), and a repo whose squash message is the pull request body
  may not run the Dependabot lanes under a queue until Dependabot's body is rewritten
  before enqueue (§4.3, §9). Documentation only.
- **Update 2026-12-29 (T5 passed):** a failed merge group ejects the PR with its
  approval standing, and dev-lead's sweep answers with one fix-ci pass, bounded by its
  ejection count (§6.2). The sweep's cron triggers the response but does not bound its
  time. Documentation only.
- **Update 2026-12-30 (Maintainer decisions: strict off org-wide, queue on `.github`):**
  two steps ran ahead of the order in §6.1, by the Maintainer's decision, and this
  record now carries them as the configuration of record (§6.1 steps 3 and 4).
  - **Strict is off org-wide.** One `apply-rulesets.sh --org` run set
    `strict_required_status_checks_policy` to `false` in `code-quality` (29082434),
    `code-quality-codeql-reusable` (29604228) and `duplicate-decl-gate` (29082436).
    That was the only field that changed: the live bodies read before and after the
    apply differ in that field alone, in each of the three. The queue is live only on `.github-private`
    and `.github`, so §2 item 2's precondition does not hold on the other repos
    those rulesets target. There, unless a repo-level ruleset still holds strict (§6.1
    step 4), two PRs that are each green against an older `main` can merge untested
    together until the queue reaches them (§9).
  - **The queue covers `.github`,** ring 0's second repo: `include` is
    `[".github-private", ".github"]`, and repo ruleset `merge-queue` (30858381) is
    active there with the §3.1 parameters. T3 runs on `.github`'s next Dependabot PR,
    with no App bypass (§6.2).
  - The rollback is in §8. T3 is still pending, so fleet rollout past ring 0 stays
    gated on it. T2 asked whether a behind PR can enqueue while strict is still `true`
    (steps 2–3 before the flip). On a queued repo whose effective strict is off, that
    question no longer arises, and both ring-0 repos are such repos. So T2 no longer
    gates the rollout, provided a repo joins only once its effective strict reads off
    (§6.1 step 3). Its result is not recorded in §6.2.
  - auto-rebase is enabled on `.github`. With strict off and the queue live there, its
    gate skips a clean behind PR and still attempts a conflicting one (§4.4). It does not
    push update commits to queued PRs as long as nothing on `.github` reports strict
    `true`. On 2026-12-30 both `required_status_checks` rules on `.github`'s `main` read
    `false`, and the branch has no classic protection. On `.github-private` it stays disabled.
- **Update 2027-01-01 (Maintainer decision: ring 1 joins ahead of T3):** by the
  Maintainer's decision of 2026-12-30, the queue widens to ring 1 before T3 has run:
  `include` adds `TalkTerm` and `bmad-bgreat-suite` (§6.1 step 3). Their prerequisite
  was `sonarcloud.yml` on `merge_group` (TalkTerm#650, bmad-bgreat-suite#565, merged
  2027-01-01). Every required check in both now triggers on `merge_group`, and their
  effective strict reads `false`. The repo rulesets are created by
  `apply-rulesets.sh --repo combsmith/<repo> merge-queue` after the dry run; the
  rollback is in §8. T3 still gates the rest of the fleet.
- **Update 2027-01-01 (Maintainer decision: `merge-queue-rule-missing` is an error):**
  with `include` past ring 0, the audit's `merge-queue-rule-missing` is raised from
  warning to error, as §7 planned. It fires only on a repo `merge-queue.json`'s
  `include` names that has no live `merge_queue` rule on its default branch; a repo
  `include` does not name gets no finding. On 2027-01-01 all four listed repos carry
  the rule (`.github-private` 30659310, `.github` 30858381, `TalkTerm` 31043164,
  `bmad-bgreat-suite` 31043165), so it reports nothing today. It is a finding of the
  weekly audit (`compliance-audit-and-improvement.yml`): it counts as an error in the
  report and opens or updates a `Compliance: merge-queue-rule-missing` issue labelled
  `dev-lead:hands-off` (category `rulesets`). It does not fail the job or block a PR.
  Code change: `scripts/compliance-audit.sh` and its tests.
- **Issue:** [combsmith/.github-private#2998](https://github.com/combsmith/.github-private/issues/2998),
  root cause in [issuecomment-8112158861](https://github.com/combsmith/.github-private/issues/2998#issuecomment-8112158861)
- **Scope of this record:** documentation only (the original record; the 2026-12-27
  update and the 2027-01-01 `merge-queue-rule-missing` update above also change code). **No** ruleset JSON, workflow or script
  is changed here. The standards amended alongside it (§10) describe the target state
  and say that it takes effect at the strict flip (§6, step 4).

This ADR records the merge-queue pattern for the org: the problem it solves, the queue
configuration, what changes for the automation that merges PRs today, the order of
rollout, the trials that gate it, the compliance checks, and the rollback.

---

## 1. Context

### 1.1 Why an unchanged PR cannot get approved (#2998)

The root cause in #2998 was measured on `.github-private#2872` on 2026-12-26/27:

1. **`main` moves about every 45 minutes.** Nine first-parent merges landed between
   15:49 and 22:18 CT on 2026-12-26.
2. **auto-rebase merges `main` into every PR that falls behind** (`eligibility: all`,
   on every push to `main`). The rulesets require branches to be up to date
   (`strict_required_status_checks_policy: true`), so this is mandatory. #2872 got 7
   `Merge branch 'main'` commits between 23:28Z and 04:19Z.
3. **The PR's net diff doesn't change.** `git diff <head>^2 <head>` hashes the same
   (`40e27ffa62`, 5 files) at `e52df514`, `6ec7c5cf` and `be9f74eb`.
4. **The review bots still rewrite their summaries.** Each merge is a new head, so a
   `synchronize` event. CodeRabbit's summary was edited 52 times, the last three 9–11 s
   after the pushes at 02:49:05, 03:28:51 and 04:19:34. CodeAnt's summary was edited 27
   times, about a minute after each push. Only the commit pointer changes.
5. **pr-review's comment gate (#2008) fails closed on any edit after a disposition**, so
   dev-lead's earlier disposition goes stale and the PR needs another dev-lead run.
6. **CI takes about 45 minutes or more under the runner backlog**, about as long as
   `main` takes to move again. The PR is often behind again before it is green.

An unchanged PR can only be approved in the gap between "dev-lead re-dispositions and
CI goes green" and "`main` moves again", and that gap is often zero. #2998's option C
is the workflow fix: adopt a merge queue so PRs need not be kept up to date by hand.
Options A and B (fixes inside the comment gate) remain worthwhile, because the queue
does nothing for real pushes to a PR (§9).

### 1.2 What is live today

| Fact | Where it is recorded |
|---|---|
| `strict_required_status_checks_policy: true` was set in **three** rulesets (all `false` since 2026-12-30, §3.2) | [`standards/rulesets/code-quality.json`](../../standards/rulesets/code-quality.json), [`code-quality-codeql-reusable.json`](../../standards/rulesets/code-quality-codeql-reusable.json), [`duplicate-decl-gate.json`](../../standards/rulesets/duplicate-decl-gate.json). Rules add up and the most restrictive one wins ([org-rulesets ADR §3.3](org-rulesets-adr.md#33-how-org-and-repo-rulesets-combine)), so turning off one leaves strict on |
| No `merge_queue` rule was live on either meta-repo when this ADR was written | `GET repos/combsmith/{.github,.github-private}/rules/branches/main` on 2026-12-27: `required_status_checks` (twice, both strict), `code_scanning`, `workflows`, `deletion`, `non_fast_forward`, `pull_request`. Every ruleset is org-sourced: `code-quality`, `duplicate-decl-gate`, `instruction-hygiene`, `pr-quality`, `release-channel-tags`. Since ring 0 (§6.1, step 2) `.github-private` has the repo-level `merge-queue` ruleset |
| `.github-private` ran a queue from 2026-10-09 | [`scripts/lib/codeql-advanced.sh`](../../scripts/lib/codeql-advanced.sh) (the `CODEQL_ADVANCED_EXCEPTIONS` comment) and the "Cut-over repos" table of [`ci-standards.md` §2](../../standards/ci-standards.md#2-codeql-analysis-org-reusable-workflow). Its `merge_group` runs span 2026-10-11 to 2026-11-06 and none since. **No record says why it stopped** (§9) |
| The auto-rebase update gate already skips a behind PR when strict is off | [`ci-standards.md` §8, "Update gate (#1272)"](../../standards/ci-standards.md#8-auto-rebase-auto-rebaseyml) and `.github/scripts/auto-rebase/lib/update-gate.sh`. It still attempts a conflicting PR so the conflict notice fires, and fails safe to updating when the rules are unreadable |
| The Factory runs a queue | `combsmith/software-factory` ruleset `main` (24886320), listed in [org-rulesets ADR §5.2](org-rulesets-adr.md#52-hand-managed-rulesets-out-of-scope-keep-as-repo-level) |

### 1.3 Evidence on queue behaviour

| Record | What it shows |
|---|---|
| Factory decision 0085 (`combsmith/software-factory` `docs/decisions/0085-…`) | The queue merges a person's enqueue after checking the group's own commit. A failing group ejects its PR unmerged, **with its approval standing**. An App's push to a queued branch is refused (409). A draft is refused the queue |
| Factory decision 0089 | Under a ruleset that requires threads resolved, the queue refuses an enqueue with a thread open but merges a PR that gains a thread while it waits: **the requirement holds only at the enqueue** |
| Factory decision 0103 (P-37) | In 228 groups of a queue that builds five at once, each group's base is the head of the group ahead |
| Factory decision 0206 | A merge group's run is never cancelled: a cancelled run ejects its entries |
| [`.github-private#2174`](https://github.com/combsmith/.github-private/issues/2174) | Reviews are checked only when a PR joins the queue; the fleet must dequeue a PR whose last approval it withdraws |
| Factory ruleset 24886320 (live, 2026-12-27) | `SQUASH`, `ALLGREEN`, min 1, wait 0, max merge 5, max build 5, timeout 75 min |

---

## 2. Decision (summary)

1. **Adopt GitHub merge queue** on every repo the strict rulesets target, through the
   `merge-queue` ruleset (§3), applied to each repo as a repo-level ruleset (§5). The
   org API rejects a `merge_queue` rule on Team (T1, §6.2).
2. **Turn strict off** in all three rulesets, in **one** org apply, and only after the
   queue is live on every repo they target (§6, step 4). With strict off and no queue,
   two PRs that are each green against an older `main` can merge untested together.
3. **Keep auto-rebase, as a conflict notifier only.** With strict off the update gate
   already stops updating behind PRs that merge cleanly. It still attempts conflicting
   ones so the `<!-- auto-rebase-conflict: -->` notice and dev-lead's rebase path fire.
   It is also the rollback path (§8). It is not retired.
4. **Keep `dismiss_stale_reviews_on_push` and `require_last_push_approval` true** in
   `pr-quality`.
5. **Every required check reports on `merge_group`** (§3.3). A required check without
   the trigger stalls the queue for the full timeout and ejects the entry.
6. **Status "Recommended".** [ADR-0000](https://github.com/combsmith/.github-private/blob/main/docs/architecture/adr/0000-adr-process.md)
   in `.github-private` allows `proposed` / `accepted` / `superseded-by-NNNN`, and the
   other `.github` initiatives use "Proposed". The maintainer asked for
   "Recommended": it is the pattern's standing, and the T2, T3 and T5 trials (T1 and T4
   failed, §5 and §6.2; T5 passed, §6.2) are the preconditions for fleet rollout.
   (Update 2026-12-30: T3 alone remains. T2 no longer gates after the strict flip, see
   the update at the top.)

No record is superseded. The records amended are listed in §10.

---

## 3. Configuration

### 3.1 The ruleset

A new file, `standards/rulesets/merge-queue.json`, not a rule inside `pr-quality.json`,
so the queue can be staged by its own targeting and rolled back without touching review
rules. #1841 codified it and added `merge-queue` to `SANCTIONED_RULESETS` in
`scripts/compliance-audit.sh`, next to `pr-quality`, `code-quality`, the CodeQL-reusable
variant, `duplicate-decl-gate` and the add-on. It is a repo-level ruleset on each repo
it covers (§5), listed with the repo-level rulesets the applier manages in
[`github-settings.md` § Org rulesets](../../standards/github-settings.md#org-rulesets).

| Field | Value |
|---|---|
| `target` | `branch`; `ref_name.include: ["~DEFAULT_BRANCH"]` |
| `enforcement` | `active`. On Team, `evaluate` gives no signal ([org-rulesets ADR §4](org-rulesets-adr.md#4-plan-facts-relevant-to-the-migration); [`standards/rulesets/README.md` § Instruction-hygiene ruleset](../../standards/rulesets/README.md#instruction-hygiene-ruleset-1736), #1765) |
| `conditions.repository_name` | The ring list. Started as `include: [".github-private"]` for the pilot. It widens by editing `include` (§6); since 2026-12-30 it is `[".github-private", ".github"]`, and since 2027-01-01 `[".github-private", ".github", "TalkTerm", "bmad-bgreat-suite"]` (ring 1, §6.1 step 3). The repo mode strips this field from the payload and writes the ruleset only to a repo `include` names by its unqualified name (compared literally, ignoring case), so `include` stays a literal list of repo names: no patterns and no `~ALL`. The end state lists every repo `code-quality` targets |
| `bypass_actors` | `OrganizationAdmin` only. **No** Dependabot App bypass (§4.3), unless T3 fails |

| `merge_queue` parameter | Value | Basis |
|---|---|---|
| `merge_method` | `SQUASH` | Matches dev-lead's `--squash` and the Factory queue |
| `grouping_strategy` | `ALLGREEN` | Every entry in a group must pass its required checks. Factory ruleset 24886320 |
| `min_entries_to_merge` | `1` | No batching wait at our throughput |
| `min_entries_to_merge_wait_minutes` | `0` | Same |
| `max_entries_to_merge` | `5` | Factory ruleset 24886320 |
| `max_entries_to_build` | `5` | Factory ruleset 24886320; decision 0103 (P-37) observed five concurrent groups |
| `check_response_timeout_minutes` | `60` | Past `.github-private` merge-group required checks had a median of 0–1 min and a max of 16. The Factory uses 75. **Raise toward 75 if the p95 exceeds 30 min** |

### 3.2 `strict`

`strict_required_status_checks_policy` goes to `false` in `code-quality.json`,
`code-quality-codeql-reusable.json` and `duplicate-decl-gate.json` together, in one
`apply-rulesets.sh --org` run, at step 4 of §6. Changing one or two changes nothing on
a repo the third still targets (§1.2), and changing all three before the queue is live
lets untested combinations merge.

**Applied 2026-12-30.** All three went to `false` in one org apply, by the Maintainer's
decision. The queue was then live only on ring 0 (see the 2026-12-30 update at the
top, and §6.1 step 4).

### 3.3 Required checks that must report on `merge_group`

A queue merges an entry only once each required check has reported on the queue's
`gh-readonly-queue/*` ref, and a workflow reports there only if it triggers on
`merge_group` ([`ci-standards.md` § Centralization tiers, "Required-check stubs must support `merge_group`"](../../standards/ci-standards.md#centralization-tiers)).

| Required context | Provider | Ready? |
|---|---|---|
| `SonarCloud` | Fleet: [`standards/workflows/sonarcloud.yml`](../../standards/workflows/sonarcloud.yml). Meta-repos: their own `sonarcloud.yml` | **Blocker for the fleet until #1837 ships.** On `main` the template has no `merge_group` trigger and its header says "triggers: push + pull_request to main". #1837 adds the trigger, `sonar.branch.name` from `merge_group.base_ref`, and no quality-gate wait on `merge_group`, copying what `.github`'s own `.github/workflows/sonarcloud.yml` does ([`ci-standards.md` §3](../../standards/ci-standards.md#3-sonarcloud-analysis-sonarcloudyml): "`push` and `merge_group` runs do not wait"), and extends `merge-group-required-checks.bats` to the template. A fleet repo is ready once its copy carries that change |
| `CodeQL` / `CodeQL / CodeQL` | `codeql.yml` stub or the meta-repos' inline `codeql.yml` | Yes. Default setup cannot report on `merge_group` ([`ci-standards.md` §2](../../standards/ci-standards.md#2-codeql-analysis-org-reusable-workflow)), so a repo on default setup cannot join the queue |
| `agent-shield / AgentShield`, `dependency-audit / Audit gate`, `nosonar-marker-gate / nosonar-marker-gate` | Org stubs | Yes, guarded by `test/scripts/standards-templates/merge-group-required-checks.bats` |
| `duplicate-decl-gate` | Meta-repos' `duplicate-decl-gate.yml` | Yes, guarded by `test/workflows/required-checks/merge-group.bats` |
| `instruction-hygiene` (a `workflows` rule) | `combsmith/.github` `.github/workflows/instruction-hygiene.yml` | Yes, it triggers on `merge_group` |
| Each repo's `.github/required-checks.json` entries (e.g. `mutation (all)` in `empower-personal-dashboard`) | The repo's own workflows | **Unchecked.** Each must gain `merge_group` before that repo joins the queue ([ADR-0015](https://github.com/combsmith/.github-private/blob/main/docs/architecture/adr/0015-repo-declared-required-checks.md) stands; the standard is amended, not the ADR) |
| contexts from `.github/workflows/ci.yml` | Per-repo CI workflow (no central template) | No `merge_group` today. Matters only once the #581 contexts are required |

Rules for providers:

- A caller stub template gets a top-level `merge_group:` with no keys. Reusables are
  `workflow_call` and need nothing.
- `merge_group` is added alongside `pull_request`, never in its place. A PR enters the
  queue only once its required checks have passed on the PR itself, so a required check
  must still run on `pull_request`; one that runs only on `merge_group` never reports on
  the PR, and the PR can never be enqueued.
- No required workflow may cancel a merge-group run through a shared concurrency
  group: a cancelled run ejects the entry (Factory decision 0206).
- Never require an app-posted context. `SonarCloud Code Analysis` from the SonarCloud
  app is not required ([`ci-standards.md` §3](../../standards/ci-standards.md#3-sonarcloud-analysis-sonarcloudyml),
  the check-run table), and `CodeQL` is bound to the GitHub Actions app (15368,
  #1793, [`github-settings.md` § Required Check Categories](../../standards/github-settings.md#required-check-categories)).
- The `code_scanning` rule does not apply to merge groups
  ([`github-settings.md` § Code scanning merge protection, "Limits"](../../standards/github-settings.md#code-scanning-merge-protection-all-repositories)).
  The group is gated by the `CodeQL` status check alone.

---

## 4. Behaviour changes

### 4.1 dev-lead

dev-lead's auto-merge (`gh pr merge --auto --squash --match-head-commit`,
`.github-private` `scripts/lib/auto-merge.sh` and `scripts/dev-lead-fix-reviews.sh`) is
compatible: on a branch with a queue, `--auto` enqueues once requirements are met.
Changes:

- Treat a PR with a `mergeQueueEntry` as handled, and never push to a queued branch:
  the push is refused (409, Factory decision 0085).
- Classify an ejection (a failed group or a timeout) as fix-flow input, with a retry
  bound, since the approval stands after ejection (decision 0085).
- **A merge-time message does not survive the queue (T4 failed, §6.2).** The queue
  builds the commit from the repository's squash settings
  (`squash_merge_commit_title`, `squash_merge_commit_message`) and nothing else. A
  `--subject` / `--body` given to `gh pr merge`, or stored in the PR's
  `autoMergeRequest` when auto-merge is armed, is dropped. So the text that lands is
  fixed before the enqueue: the PR's title, and its body or its branch commits, as the
  settings name. No path may rely on a merge-time message. dev-lead's auto-merge restore
  (`scripts/lib/auto-merge.sh`) replays a captured subject or body, which the queue
  drops; its default path, which passes none, is unaffected
  ([combsmith/.github-private#3078](https://github.com/combsmith/.github-private/issues/3078)).

### 4.2 pr-review

- `.github-private` `scripts/post-pr-review.sh` (the "Check merge state and rebase if
  needed" block, lines 790–830) calls `update-branch` after approving a `BEHIND` PR.
  Skip that when the base branch requires a queue.
- Reviews and threads are checked only at the enqueue (decision 0089, #2174), so a
  withdrawn approval must dequeue the PR, as #2174 does. The same goes for a review
  thread opened or reopened while the PR is queued: pr-review must dequeue it, so the
  "all threads resolved before merge" requirement
  ([`ci-quality-gates.md`](../agents/ci-quality-gates.md)) holds after admission too. The
  PR is re-enqueued once the thread is resolved. GitHub Actions has no trigger for a
  thread being resolved or unresolved (`pull_request_review_thread` is a webhook only), so
  the mechanism cannot be an event handler: pr-review checks for unresolved threads in a
  sweep (as dev-lead-retry does) and again at enqueue time. A new comment still fires
  `pull_request_review_comment`, but an "Unresolve conversation" click fires nothing, so
  the sweep is what catches it and what re-enqueues after a resolve.
- **Closing the gap between a reopen and the next sweep.** A sweep alone leaves a window:
  a thread reopened after the enqueue can still merge before the sweep sees it. So the
  queue needs a merge-time control as well: a required check that triggers on
  `merge_group`, reads the unresolved-thread count of the entry's PR through GraphQL
  (`reviewThreads`), and fails the group when it is above zero. A failed group ejects the
  PR (§6.2, T5), so a thread reopened before the group's check runs stops the merge. The
  check is one of the §3.3 required contexts and must be in place before the fleet
  widening (step 3 of §6.1). A residual window remains and is accepted: a thread
  reopened after that check passes, while the group's other required checks are still
  running, is not seen before the merge. The window lasts until the slowest required
  check of the group completes (bounded by `check_response_timeout_minutes`, §3.1), not
  only seconds. The sweep still dequeues the PR if it runs inside the window.
- The header of `.github` `test/workflows/auto-rebase/approval-survival.bats` models
  `dismiss_stale_reviews_on_push: false`. The live value is `true`
  (`standards/rulesets/pr-quality.json`). Correct the header with the pr-review change.

### 4.3 Dependabot

- `dependabot-automerge` (`--auto`) enqueues unchanged.
- `dependabot-rebase` updates behind Dependabot PRs and then merges with `PUT .../merge`
  under the App's bypass ([`dependabot-policy.md` § Update and Merge Behind PRs Workflow](../../standards/dependabot-policy.md#update-and-merge-behind-prs-workflow)).
  Under a queue it is routed through the queue: no App bypass on `merge-queue`, no
  `update-branch`, enqueue instead. Its "strict false" direct-merge fallback changes in
  the same release.
- **No body squash message with the Dependabot lanes under a queue (T4).** The fixed
  squash body (#1572) is passed at merge time, so the queue drops it. On a repo whose
  message is `COMMIT_MESSAGES` that is harmless: the commit carries Dependabot's commit
  message, its links and YAML block, not the upstream release notes. On a repo in
  [`squash-pr-body-repos.json`](../../standards/squash-pr-body-repos.json) the commit
  would be the PR body, which holds the release notes (about 12,000 characters on
  #1820). So no listed repo may run the Dependabot lanes under a queue until the PR
  body is rewritten to the fixed body before it is enqueued
  ([#1853](https://github.com/combsmith/.github/issues/1853)), the rewrite is trialled,
  and the result is recorded here. The standing rule is in
  [`dependabot-policy.md`](../../standards/dependabot-policy.md#update-and-merge-behind-prs-workflow).
  The applier's refusal and the audit finding for it are
  [#1854](https://github.com/combsmith/.github/issues/1854) and
  [#1855](https://github.com/combsmith/.github/issues/1855).
- **If T3 fails**, keep the App's bypass and its own lane, and record why here. That
  direct-merge lane must not pass through the strict flip (step 4 of §6.1) unless an
  equivalent tested-merge gate protects it: today's gate checks the PR head, not its
  combination with current `main`
  (`.github/scripts/dependabot/lib/gh-io.sh`), so with strict off two individually
  green changes could merge untested together.

### 4.4 auto-rebase

- With strict off, the update gate skips a behind PR that merges cleanly, and still
  attempts a conflicting one, so the conflict notice and dev-lead's rebase path keep
  working. [ADR-0012](https://github.com/combsmith/.github-private/blob/main/docs/architecture/adr/0012-comment-gate-exemption-set.md)'s
  exemption for the `auto-rebase-conflict:` marker stays valid.
- Fix the fail-safe before the flip: today, when the rules are unreadable, or
  mergeability is still unknown after the polls in `lib/gate-facts.sh` (5 × 3 s by
  default), the gate updates "as before". Under a queue it should skip and warn.
- **Queue detection.** A base branch requires a queue when its rules
  (`GET repos/{owner}/{repo}/rules/branches/{branch}`) carry a `merge_queue` rule, **or**
  the PR's GraphQL `isMergeQueueEnabled` is `true` (which also covers a
  classic-protection queue and an unreadable rules call). Either source alone is enough.
  For the auto-rebase gate, when neither source says a queue is required there is no
  evidence of a queue and the pre-queue fail-safe (update "as before") stands. That
  includes a rules read with no `merge_queue` rule while `isMergeQueueEnabled` is
  unreadable: the gate runs fleet-wide and is the rollback path (§8), so skipping on an
  unknown would strand behind PRs on strict repos with no queue. The gate consults this
  signal only on the two unreadable paths above; with strict `true` it changes nothing,
  and the gate updates. A conflicting PR is still attempted, so the conflict notice fires.
  The same detection rule decides "under a queue" for pr-review (§4.2).
  `dependabot-rebase` (§4.3, #1840) reads GraphQL `isMergeQueueEnabled` alone (it covers
  ruleset and classic-protection queues) and fails closed instead: it merges directly
  under the App's bypass, so when that read fails it skips the PR for that run and
  warns. Its pre-queue path stands only when `isMergeQueueEnabled` is `false`.
- **Between step 2 and the flip** the queue is live while strict is still `true`, and an
  update commit to a queued PR withdraws its approval or is refused (409, decision
  0085). (Update 2026-12-30: this window closed with the strict flip, and the gate skips a
  clean behind PR wherever strict reads off. The rest of this bullet is the pre-flip
  record.) Whether the gate must also skip a clean behind PR on a queued base in that
  window depends on T2 (§6.2). If T2 passes, the gate gains that skip before step 3 and
  this section is amended. If T2 fails, a behind PR must still be updated to merge, and
  the rollout order is revisited. Until T2 has run, ring-0 auto-rebase is disabled
  (§6.1 step 2).

---

## 5. Delivery

Each change ships through its channel and rings
([ADR-0001](https://github.com/combsmith/.github-private/blob/main/docs/architecture/adr/0001-thin-caller-reusable-two-tier.md),
[ADR-0002](https://github.com/combsmith/.github-private/blob/main/docs/architecture/adr/0002-channel-tag-release-and-rings.md);
[canary-rollout ADR](canary-rollout-adr.md)). Rulesets are governed by the
[org-rulesets ADR](org-rulesets-adr.md), which listed `merge_queue` only on hand-managed
repo rulesets (§5.2). Whether the org API accepts a `merge_queue` rule on Team was
unverified, and was T1.

**Update 2026-12-27: `merge-queue` is a per-repo ruleset.** T1 failed (§6.2): on Team
the org API rejects a `merge_queue` rule. Repo-level `merge_queue` rules already run on
`software-factory` and `software-factory-canary` ([org-rulesets ADR §5.2](org-rulesets-adr.md#52-hand-managed-rulesets-out-of-scope-keep-as-repo-level)).
So the queue is delivered one repo at a time:

- **One source.** `standards/rulesets/merge-queue.json` stays the only definition. Its
  `conditions.repository_name.include` is the ring list (§3.1).
- **Apply per repo.** `GH_TOKEN=<admin> scripts/apply-rulesets.sh --repo <owner/repo> merge-queue`
  creates the repo ruleset, or PUTs the existing one of that name, so a re-run is
  idempotent. The repo mode strips `repository_name` and refuses a repo that `include`
  does not name (`explicit_only_repo_allowed`; names match case-insensitively, and the
  owner must be the org). `--all` refuses `merge-queue`, and `--org` refuses it too,
  before any write, pointing at `--repo` (`REPO_LEVEL_ONLY`). The applier recognises
  the ruleset by its content (its `name`, or any `merge_queue` rule), not by the name
  typed, so a case variant or a renamed copy is refused as well.
  A local refusal is clearer than the API's 422, and it keeps delivery from splitting
  between org and repo copies if the org API ever starts accepting the rule.
- **Widening** (§6.1, step 3) is a PR that adds the repo to `include`, then one `--repo`
  apply for that repo. Each is a separate, approved step.
- **A parameter change** is a PR to the JSON, then a `--repo` apply on every repo in
  `include`. The weekly `apply-repo-settings` self-heal does not apply `merge-queue`
  (it applies only `FLEET_RULESETS`), so `merge-queue-parameter-drift` (§7, error) is
  the backstop for a repo that was missed.
- **What would change this:** a plan on which the org API accepts `merge_queue`. Then
  re-run T1 and revisit; re-enabling the org path needs a code change in
  `apply-rulesets.sh`.

---

## 6. Rollout

### 6.1 Steps

1. **Prerequisites through the rings:** the fleet `sonarcloud.yml` template (§3.3), the
   gate fail-safe (§4.4), `dependabot-rebase` (§4.3), the dev-lead and pr-review
   changes (§4.1, §4.2), and the doc amendments in §10.
2. **Ring 0, `.github-private`:** apply `merge-queue` active, with `include` narrowed to
   `.github-private`. Run T1–T5. T1 failed (§6.2), so ring 0 was applied repo-level on
   2026-12-27 with `apply-rulesets.sh --repo combsmith/.github-private merge-queue`:
   repo ruleset `merge-queue`, id 30659310, active; `rules/branches/main` shows
   `merge_queue` with the §3.1 parameters. Disable ring-0 auto-rebase at least until T2 has run:
   otherwise it updates the behind trial PR and spoils T2 (§4.4). Beyond T2, keep it
   disabled for the interim if the other trials need it (§9). (Update 2026-12-30: T2's
   window closed with the strict flip; auto-rebase stays disabled on `.github-private`
   and is enabled on `.github`, see the 2026-12-30 update.)
3. **`.github`, then the other rings,** by widening `include` and then applying the repo
   ruleset to each added repo (`apply-rulesets.sh --repo <owner/repo> merge-queue`, §5).
   A repo joins only once every check it requires reports on `merge_group` (§3.3).
   From 2026-12-30 it also joins only once its effective strict reads `false`
   (`rules/branches/<default>`, and classic protection if any). A repo whose repo-level
   ruleset still holds strict waits for its self-heal (step 4). Otherwise its
   auto-rebase gate reads strict `true` and updates queued PRs, which is T2's premise.
   **`.github` joined on 2026-12-30** as ring 0's second repo, by the Maintainer's
   decision: `include` widened to `[".github-private", ".github"]`, and
   `apply-rulesets.sh --repo combsmith/.github merge-queue` created repo ruleset
   `merge-queue`, id 30858381, active. All six required callers in `.github` trigger
   on `merge_group`. T3 moves to `.github` (§6.2).
   **Ring 1 (`TalkTerm`, `bmad-bgreat-suite`) joined on 2027-01-01,** ahead of T3, by
   the Maintainer's decision of 2026-12-30: `include` widened to
   `[".github-private", ".github", "TalkTerm", "bmad-bgreat-suite"]`, then one
   `apply-rulesets.sh --repo combsmith/<repo> merge-queue` per repo. Both require the
   same six checks, all on `merge_group`: `SonarCloud`, `CodeQL / CodeQL`,
   `agent-shield / AgentShield` and `dependency-audit / Audit gate`, plus
   `nosonar-marker-gate / nosonar-marker-gate` from `code-quality-codeql-reusable`
   (29604228, strict `false`), and the `instruction-hygiene` required workflow
   (29631270). Neither has a repo-level ruleset or classic protection. `SonarCloud`
   gained its `merge_group` trigger in TalkTerm#650 and bmad-bgreat-suite#565.
4. **Strict flip:** one org apply that sets strict `false` in all three JSONs, after the
   queue is live on every repo they target. The org apply does not touch the repo-level
   `repo-required-checks` ruleset, which copies strict from `code-quality` when the
   per-repository applier runs (`scripts/apply-rulesets.sh`). Run that applier on every
   repo with declared checks after the org apply, and verify that each live
   `repo-required-checks` ruleset has strict `false`.
   **Applied 2026-12-30, ahead of step 3, by the Maintainer's decision.** The org apply
   turned strict off in `code-quality` (29082434), `code-quality-codeql-reusable`
   (29604228) and `duplicate-decl-gate` (29082436). The queue was live only on
   `.github-private` and `.github`. Repo-level rulesets keep their own strict until
   they are re-applied. On 2026-12-30, `repo-required-checks` was still strict on
   `prettypleaseprint`, `empower-personal-dashboard` and `spendcomb`, and so were the
   repo-level `code-quality` copies on `cloudalbumsync` and `ledgercomb`. No separate
   step is needed for them. The weekly `apply-repo-settings` self-heal runs
   `apply-rulesets.sh <repo>`
   (`.github/workflows/apply-repo-settings-reusable.yml`), and that call PUTs a
   repo-level `code-quality` copy from the file. It also builds `repo-required-checks`
   with strict copied from the code-quality file the applier picked (`addon_payload`;
   `code-quality-codeql-reusable.json` for a repo in `CODEQL_REUSABLE_RULESET_REPOS`).
   Both files hold `false`. So strict goes off on
   those five at their first self-heal run on a `apply-repo-settings` channel that
   contains this record's JSON. `.github` uses its local copy, so it converges on its
   first run after merge. A new repo bootstrapped from then on starts with strict off.
   None of the five has a queue, so each one then reports `strict-off-without-merge-queue` (§7).

### 6.2 Trials (ring 0)

| # | Trial | Pass means |
|---|---|---|
| T1 | The org rulesets API accepts a `merge_queue` rule on Team | `POST /orgs/combsmith/rulesets` returns 201 and the stored rule keeps `type: merge_queue`; the rule shows on `.github-private` through `rules/branches/main` |
| T2 | A behind PR can enqueue while strict is still true | No longer gates the rollout since the 2026-12-30 strict flip (the update at the top). Before it: steps 2–3 run before the flip, so this must hold. On pass, add the §4.4 clean-behind skip for queued bases to the auto-rebase gate before step 3 |
| T3 | How the Dependabot App behaves under the queue | Its enqueue works without bypass, or its direct merge with bypass is recorded |
| T4 | dev-lead's squash subject and body survive the queue | The commit on `main` carries them |
| T5 | A failed group ejects and dev-lead responds | The PR is ejected with its approval standing and dev-lead's fix flow picks it up within its retry bound |

**Results.**

- **T3: pending.** On 2026-12-30 it moved to `.github`, with no App bypass, and runs on
  that repo's next Dependabot PR. `.github-private` had no Dependabot update pending.
- **T1: FAIL (2026-12-27).** `POST /orgs/combsmith/rulesets` with `merge-queue.json`
  returned **422** `Invalid property /rules/0: data matches no possible input`. The org
  is on the **Team** plan. `.github-private` is public, so the private-repo plan limit
  (§9) does not apply: the org rulesets API on Team does not accept a `merge_queue`
  rule. Nothing was created. The Maintainer chose
  the repo-level fallback (§5), and ring 0 went live repo-level (§6.1, step 2).
- **T4: FAIL, with a fallback (2026-12-28).** dev-lead's own path passes: it arms
  `--auto --squash` with no subject or body, and the queue wrote GitHub's default
  squash message, `<PR title> (#N)` and the commit messages as bullets, the same as
  before the queue (`.github-private` #3049, commit `7b32d94a`; #3011, `bb7323ab`). An
  explicit subject and body fail: `.github-private` #3051 was armed with
  `gh pr merge --auto --squash --subject "… [T4 subject probe] (#3051)" --body "T4
  probe: …"`, its `autoMergeRequest` stored both, and the commit on `main`
  (`782390cc`) has the PR-title subject and the commit-message body. The full log is in
  `.github-private` `docs/initiatives/merge-queue-trials.md`
  ([combsmith/.github-private#3073](https://github.com/combsmith/.github-private/pull/3073)).
  The Maintainer accepted the failure on 2026-12-28 with a fallback, as for T1: the rule
  in §4.1, the body-message exclusion in §4.3, and the guard in `dependabot-policy.md`.
  Changing a repository setting to carry a fixed body was rejected (sf-architect,
  2026-12-28). During the trial `.github-private` had the squash title
  `COMMIT_OR_PR_TITLE` where the standard wants `PR_TITLE`; once the Maintainer
  re-applies the standard settings, the default-path check is repeated.
- **T5: PASS (2026-12-29, on the second rerun).** All PR and issue numbers in this
  entry are in `.github-private`.
  - **Earlier attempts.** The first run (#3056) ejected correctly, but dev-lead ignored
    the removal: it mistook `RemovedFromMergeQueueEvent.beforeCommit`, which is the
    merge-group commit, for the PR head (#3072). #3074 fixed that. The first rerun
    (#3139) was invalidated, not failed: a deliberate rollback of `dev-lead/v139-ring0`
    took the fix away before the sweep ran (it moved the tag back to `97ee7567`, which
    predates #3074).
  - **The second rerun.** #3146 ran with the `dev-lead/v139-ring0` tag at `2cbba7d9`,
    which contains the fix. It added only a sentinel file, which a temporary
    `merge_group`-only step in `duplicate-decl-gate` rejects (#3051; #3148 removes it,
    issue #3052). Its `pull_request` checks passed and pr-review approved it.
  - **The ejection.** In the group, the sentinel step failed. The queue removed the PR
    with `reason: "failed_checks"`. The approval stood and `autoMergeRequest` was null.
  - **dev-lead's response.** The dev-lead-retry sweep classified the removal as
    `failed` and posted the `dev-lead-mq-ejection … class=failed action=fix-ci` marker.
    This was ejection 1 of 2: dev-lead acts on the first, and the second escalates
    (`MQE_MAX_EJECTIONS`). It dispatched fix-ci at the PR head, which found nothing to
    change (`status=no-changes`), as expected for a synthetic failure. Nothing
    re-enqueued the PR at the same head.
  - **Side effect.** An ejected group's still-running CodeQL run fails afterwards,
    because the `gh-readonly-queue/…` ref it uploads to is deleted. The group shows
    that failure, but dev-lead keeps only the checks that completed before the removal,
    so fix-ci received `duplicate-decl-gate` alone.
  - **Latency.** Every sweep in the trials was dispatched by hand, because the 2-hour
    cron fired late or not at all. So the trial does not show the cron path. In
    production the cron is the normal trigger, not a deadline: a slot can fire late or
    not at all, and no sweep runs while `AGENTS_PAUSED` is `true`.
  - The full log is in `.github-private` `docs/initiatives/merge-queue-trials.md`
    ([combsmith/.github-private#3148](https://github.com/combsmith/.github-private/pull/3148),
    which also removes the hook).

---

## 7. Compliance checks

`scripts/compliance-audit.sh` gains:

| Finding | Severity | When |
|---|---|---|
| `merge-queue-rule-missing` | error (warning until 2027-01-01) | A repo `merge-queue` targets has no live `merge_queue` rule. Raised to error once `include` widened past ring 0 (step 3, see the 2027-01-01 update): with per-repo delivery (§5) a missed apply is the likeliest fault. The error also shows between a widening PR merging and that repo's apply. A repo `include` does not name gets nothing |
| `merge-queue-parameter-drift` | error | A live parameter differs from `merge-queue.json` (one finding per parameter) |
| `strict-off-without-merge-queue` | **error** | strict is off on a default branch with no queue |
| `strict-enabled-with-merge-queue` | warning | strict is still on where the queue is live (expected only between steps 2 and 4 of §6.1; consider error in the flip PR) |
| `required-check-no-merge-group` | error where the queue is live, warning where the repo is only targeted | A live or declared required context has no provider that triggers on `merge_group`, or no workflow provider at all |
| `unfiltered-push-trigger` | **warning** | A workflow's `push` trigger has no branch filter, so it also fires on `gh-readonly-queue/*` |

The severities not fixed above were set in the audit story (sf-architect, 2026-12-27).
A queue is "live" when the default branch's rules (`rules/branches/{branch}`) carry a
`merge_queue` rule; an unreadable read fails closed. The strict checks run on every
audited repo; the last two run only where a queue is live or `merge-queue.json`
targets the repo. The first two skip when `merge-queue.json` is absent; it is on `main`
since #1841, which also added `merge-queue` to `SANCTIONED_RULESETS`. Before this, the
audit did not compare strict.

Since the strict flip (2026-12-30, §6.1 step 4) `strict-off-without-merge-queue` reports
an error on every audited repo that has strict off and no live queue. That is every repo
outside ring 0 except those whose repo-level rulesets still hold strict (§6.1 step 4).
The error is correct: it marks the repos where untested combinations can merge. It
clears as the queue widens. Its remedy now names the widening (§5) and, for the whole
fleet, the rollback (§8), since re-applying `code-quality` no longer restores strict.
`strict-enabled-with-merge-queue` stays a warning. After the flip it fires only on a
ring-0 repo whose repo-level ruleset has not yet been re-applied, and the self-heal
clears that (§6.1 step 4).

Planned after T4 ([#1855](https://github.com/combsmith/.github/issues/1855)): an error
where a repo has the body squash message, a live queue and the Dependabot lanes but no
Dependabot body rewrite (§4.3).

---

## 8. Rollback

1. Drain the queue. What deleting the rule does to queued entries is unverified.
2. If the strict flip has run, restore strict `true` in the three JSONs and apply
   (`apply-rulesets.sh --org`), then re-run the applier on the repos with
   `repo-required-checks` (§6.1, step 4).
3. Delete the repo-level `merge-queue` ruleset on each repo. Look its id up by name
   (`gh api repos/<owner/repo>/rulesets`), then
   `gh api -X DELETE repos/<owner/repo>/rulesets/<id>`. Re-applying with
   `apply-rulesets.sh --repo <owner/repo> merge-queue` recreates it by name.
4. In the same sitting, merge a PR that removes those repos from `include`, so
   `merge-queue-rule-missing` (§7) does not fire on them.

The update gate then resumes updating behind PRs, because auto-rebase was kept.

For the 2026-12-30 apply, the operator saved the pre-flip bodies of the three org
rulesets outside the repository, and they can be PUT back. The canonical pre-flip
source is these three JSONs at `91fc968` (strict `true`). Rollback sets strict `true`
in them through a PR, then runs
`apply-rulesets.sh --org code-quality code-quality-codeql-reusable duplicate-decl-gate`.
Re-applying does not set strict back to `true` on the repo-level rulesets the
self-heal has already converged (§6.1 step 4). Where an org ruleset covers the repo
this does not matter, because any strict rule wins. A repo-level `code-quality` copy on
a repo no org ruleset covers stays off until its self-heal runs on an
`apply-repo-settings` channel that contains the rollback PR. So, from a checkout that
contains the rollback JSON, run `apply-rulesets.sh --repo <owner/repo>` on those repos
as part of the rollback. They are the repos `strict-off-without-merge-queue` (§7) still
reports after the org apply. `.github`'s queue is removed with
`gh api -X DELETE repos/combsmith/.github/rulesets/30858381`, together with a PR that
removes `.github` from `include`.

---

## 9. Risks and open questions

- **Why the earlier `.github-private` queue stopped** is unknown; no record was found.
- **Plan limits.** A queue on a private repo needed Enterprise. Every fleet repo is
  public today.
- **The Dependabot bypass** (§4.3, T3).
- **Strict off before the queue is fleet-wide (2026-12-30).** On a repo with no queue
  whose effective strict is off, two PRs that are each green against an older `main` can merge untested together. This
  lasts until the queue reaches each repo (§6.1 step 3) or strict is restored (§8).
  `dependabot-rebase`'s direct merge is a separate case (§4.3). The App merges under
  its `bypass_mode: always` on the strict rulesets, and its gate checks the PR head, not
  the combination with the current `main`. Whether that bypass also skipped strict
  before the flip is not settled. `dependabot-policy.md` says bypass skips the
  required-check rule, of which strict is a parameter, and also says a strict repo
  makes the fallback fail. So this record does not claim that restoring strict closes
  that path. The main Dependabot path still calls `update-branch` on a behind PR.
- **Tokens.** Each per-repo `merge-queue` apply needs a token with
  `administration:write` on the repo. The strict flip (§6.1, step 4) is an org apply and
  needs an `admin:org` token, as in
  [org-rulesets ADR §8](org-rulesets-adr.md#8-open-items-that-need-an-org-owner-token).
  T1 used one too, and failed (§6.2).
- **Actions capacity:** up to five speculative groups per repo.
- **Disabling ring-0 auto-rebase in the interim** while the trials run.
- **The body squash message and the queue
  ([#1568](https://github.com/combsmith/.github/issues/1568)).** The org's target squash
  message is the PR body (the prose ADR, #1566, amended 2026-12-28). The queue suits it:
  the reviewed title and body are the only text that reaches `main`. But the queue drops
  every merge-time message (T4), so the fixed Dependabot body (#1572) no longer applies,
  and a body-message repo would land Dependabot's release notes. The two rollouts meet in
  the prose ADR's preconditions: a repo joins the opt-in list under a queue only once
  Dependabot's body is rewritten before enqueue (#1853), or if it runs no Dependabot
  lanes. software-factory has the body message and a live queue, and runs no Dependabot
  lanes.
- **Only required checks gate a group.** Non-required `.github-private` workflows such
  as `test.yml` and `ci.yml` have no `merge_group` trigger, so they never run on a group.
- **Unfiltered `push` triggers** also fire on `gh-readonly-queue/*` branches (§7).
- **The queue does not fix real pushes.** A push to the PR still edits the bot
  summaries, so #2998's options A and B remain worthwhile.
- **A declared check without `merge_group`** stalls the queue for the full timeout
  before ejecting.

---

## 10. Records amended (none superseded)

| Record | Amendment |
|---|---|
| `.github-private` [`docs/initiatives/auto-rebase-vs-merge-queue.md`](https://github.com/combsmith/.github-private/blob/main/docs/initiatives/auto-rebase-vs-merge-queue.md) | Dated update closing G4 as "go" (its no-go lean rested on a 2026-07 reading), citing #2998 and this ADR |
| [`standards/github-settings.md` § `code-quality` → Additional Settings](../../standards/github-settings.md#additional-settings) | Up-to-date row: `strict: false` from the flip; new merge-queue row |
| [`docs/agents/ci-quality-gates.md` § Classic Branch Protection](../agents/ci-quality-gates.md#classic-branch-protection-all-repos) | Same |
| [`standards/ci-standards.md` §8 Auto-Rebase](../../standards/ci-standards.md#8-auto-rebase-auto-rebaseyml) | Purpose under a queue; the fail-safe change |
| [`standards/ci-standards.md` § Centralization tiers, "Required-check stubs must support `merge_group`"](../../standards/ci-standards.md#centralization-tiers) | Extended to the fleet `sonarcloud.yml` template and to repo-declared checks |
| [`docs/initiatives/pull-request-limits-adr.md`](pull-request-limits-adr.md) | Dated update to the strict premise of §1, §4 and §9 |
| [`standards/pr-limits.md` §1](../../standards/pr-limits.md#1-what-is-limited) | Same |
| [`standards/dependabot-policy.md` § Update and Merge Behind PRs Workflow](../../standards/dependabot-policy.md#update-and-merge-behind-prs-workflow) | Behaviour under a queue; from 2026-12-28 (T4) the standing guard on body-message repos |
| [`standards/github-settings.md` § Merge Settings](../../standards/github-settings.md#merge-settings) | Amended (2026-12-28): the body is the target squash message, commit messages the transitional value, and the Dependabot guard |
| [`.github/scripts/dependabot/README.md`](../../.github/scripts/dependabot/README.md) | Amended (2026-12-28): the fixed `--body` is inert under a queue |
| [org-rulesets ADR](org-rulesets-adr.md) §2, §4, §5.2 | Dated update (2026-12-27): `merge_queue` is repo-level only on Team (T1) |
| [`standards/github-settings.md` § Org rulesets](../../standards/github-settings.md#org-rulesets) | Dated update (2026-12-27): `merge-queue` leaves the org-ruleset table and joins the repo-level rulesets the applier manages |
| [`standards/rulesets/README.md`](../../standards/rulesets/README.md) | Same: `merge-queue` is applied with `--repo`, and `--org` refuses it |

Records that stay as they are: ADR-0012, ADR-0015 (the standard is amended instead)
and ADR-0001/0002. The org-rulesets ADR still governs delivery (§5); it is amended by
a dated update rather than superseded, because it is "Proposed".
