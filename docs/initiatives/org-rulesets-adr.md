# ADR: Organization Rulesets on the Team Plan — Capabilities and Fleet Inventory

- **Status:** Proposed. The `workflows` probe returned 201 on 2026-12-07 (§8.1).
  The bypass probe and the custom-property schema still need an org-owner token (§8).
  Enforcement of the `workflows` rule is not yet proven.
- **Date:** 2026-12-07
- **Epic:** [#1672](https://github.com/combsmith/.github/issues/1672)
- **Story:** [#1666](https://github.com/combsmith/.github/issues/1666). This story only records the decision.
- **Scope of this story:** documentation only. **No** ruleset, repository setting, or org
  policy is changed here. Nothing moves until this record is accepted.

This ADR checks what GitHub **organization rulesets** can do on our current plan, so
the epic's migration (from per-repo replication by `scripts/apply-rulesets.sh` to
native `/orgs/combsmith/rulesets`) is planned against verified capabilities, not
assumptions. Following the org standard (API surfaces are looked up, never guessed;
see [CLAUDE.md](../../CLAUDE.md) and [AGENTS.md](../../AGENTS.md)), every claim
below cites a GitHub doc page or a live API response captured on 2026-12-07.

---

## 1. Context

[`standards/rulesets/README.md`](../../standards/rulesets/README.md) says `combsmith`
is on **Free** and that `GET /orgs/combsmith/rulesets` returns 403 *"Upgrade to
GitHub Team"*. That is why every org-intent ruleset is copied onto each repo as a
repo-level ruleset. The README also names the way out: *"If the org moves to Team,
the simplification is to define each once at `/orgs/{org}/rulesets` … and retire the
replication loop."*

That premise is now out of date:

| Probe (2026-12-07) | Result |
|---|---|
| `GET /orgs/combsmith` → `.plan` | `{"name":"team","seats":2,"filled_seats":2,…}`, so the org **is on Team** |
| `GET /orgs/combsmith/rulesets` (as reported in issue #1666) | `[]`: the endpoint is **available** and empty, not 403 |
| `GET /orgs/combsmith/rulesets` (CI token for this story, no `admin:org`) | `404`, with *"needs the `admin:org` scope"*. This is a token-scope limit, not a plan limit |
| `GET /repos/combsmith/<repo>/rulesets?includes_parents=true` across the fleet | Every ruleset returned has `source_type: Repository`. **No org-sourced ruleset applies to any repo yet** (§5) |

---

## 2. Decision (summary)

1. **Org rulesets are available to us on Team** for the rule types we use today:
   pull-request, required status checks, code scanning, deletion, non-fast-forward,
   and tag update/deletion/creation. Every live repo ruleset in §5.1 can be expressed
   as an org ruleset. **Not `merge_queue`** (update 2026-12-27, §4): it stays
   repo-level, as on the §5.2 hand-managed rulesets.
2. **The `workflows` rule ("Require workflows to pass before merging") is accepted
   by the org rulesets API on Team.** GitHub documents it only in the **Enterprise
   Cloud** docs, and the Free/Pro/Team version of the page leaves it out (§3.1). But
   the org owner ran the §8.1 probe on 2026-12-07 and got `201 Created`, with the
   stored rule keeping `type: workflows`. Acceptance by the API does not prove
   GitHub enforces the rule on an active ruleset, so **canary it on one repo first**.
   Track B (#1669) should plan for the `workflows` rule rather than caller stubs,
   keeping stubs as the fallback if the canary shows no enforcement.
3. **All three bypass actors are valid org-ruleset actor types** (§3.2):
   `OrganizationAdmin`, the Dependabot auto-merge App (Integration `3167543`), and the
   release-manager App (Integration `4193127`). Whether each one actually bypasses an
   org ruleset is **not yet verified** (§8). The `actor_type` values carry over unchanged.
4. **Org and repo rulesets add up, and the stricter rule wins** (§3.3). No ruleset
   has a priority. Migration must therefore **delete** the replicated repo copies
   after the org ruleset is active. Leaving them is harmless but creates drift, and
   a repo copy can never loosen the org rule. **Critical pre-cutover requirements:**
   (a) preserve `empower-personal-dashboard`'s repo-specific add-on (`mutation (all)` check)
   before deleting its `code-quality` repo ruleset, or the cutover silently drops a required
   check; (b) fix the applier's `ruleset_id_by_name` and self-heal logic before the first
   org ruleset goes active, or the scheduled self-heal will fail and re-create deleted repo
   copies. (c) Update the audit and the sanctioned-ruleset standard for the add-on, and keep
   repo-declared checks synchronized. Each is documented in detail in §3.3.
5. **Targeting:** use **repository name patterns** for now (§6). That means
   "all repos minus the excluded list" for the fleet and an explicit
   `.github` / `.github-private` include for the meta-repo rulesets. Custom
   properties are the better long-term selector, but none are defined today (§6).

---

## 3. Capability research

### 3.1 The `workflows` rule on Team

| Source consulted | What it says |
|---|---|
| [About rulesets](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets) (Free/Pro/Team version) | *"A ruleset is a named list of rules that applies to a repository or to multiple repositories in an organization for customers on GitHub Team and GitHub Enterprise plans."* (A later paragraph on the same page still says org-level rulesets need Enterprise. That contradicts the dedicated org page below and looks like outdated wording.) |
| [Creating rulesets for repositories in your organization](https://docs.github.com/en/organizations/managing-organization-settings/creating-rulesets-for-repositories-in-your-organization) (Free/Pro/Team version) | *"For customers on GitHub Team or GitHub Enterprise plans you can create rulesets in your organization…"* It never mentions ruleset workflows. |
| [Available rules for rulesets](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets) (**Free/Pro/Team** version) | Lists 18 rules, from "Restrict creations" to "Restrict file size". **"Require workflows to pass before merging" is not on the list.** |
| [Available rules for rulesets](https://docs.github.com/en/enterprise-cloud@latest/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets#require-workflows-to-pass-before-merging) (**Enterprise Cloud** version) | Has the section: *"Ruleset workflows can be configured at the organization or enterprise level…"* Its conditions: the workflow repo must match the visibility of the target repos, the workflow must be triggered by `pull_request`, `pull_request_target`, or `merge_group`, and most CodeQL actions are not allowed (only `upload-sarif`). |
| [REST: Organization rules](https://docs.github.com/en/rest/orgs/rules) | The `rules[]` schema includes `type: workflows` with `workflows[]: {path, ref, repository_id, sha}`. The REST reference has no per-plan split, so this neither proves nor rules out availability on Team. |

**Finding:** GitHub's docs present the `workflows` rule as an **Enterprise Cloud**
feature. Its absence from the Free/Pro/Team rule list is deliberate: the same pages
show other Enterprise-only items, such as `evaluate` enforcement (*"evaluate is only
available with GitHub Enterprise"* in the REST schema), only in the Enterprise Cloud
version. The docs therefore suggested the rule is **not available on Team**.

**Empirical result overrides the docs.** This story's token has no `admin:org`, so
the probe was run afterwards by the org owner (§8.1). `POST /orgs/combsmith/rulesets`
with a `workflows` rule returned **201 Created** and the stored rule kept
`type: workflows`. The test ruleset was then deleted. By the probe's own rule, the
rule is **available on Team** at the API level.

**Caveat.** The probe used `enforcement: disabled`. Acceptance by the API does not
prove GitHub enforces the rule on an active ruleset. Before the epic drops caller
stubs, run a canary: apply an active `workflows` ruleset to one repo and confirm a
PR is blocked when the required workflow fails.

### 3.2 Bypass actors in org rulesets

The REST schema for org rulesets
([`bypass_actors[].actor_type`](https://docs.github.com/en/rest/orgs/rules)) allows
`Integration`, `OrganizationAdmin`, `RepositoryRole`, `Team`, `DeployKey`, and `User`.
For `OrganizationAdmin`, *"actor_id is ignored"*. The org-ruleset UI doc lists
eligible bypass actors as *"Repository admins, organization owners, and enterprise
owners … Teams … GitHub Apps … Dependabot"*.

| Actor we use today | Live shape (from §5) | Valid in an org ruleset? |
|---|---|---|
| Org admins | `{"actor_type":"OrganizationAdmin","actor_id":null,"bypass_mode":"always"}` | **Yes**: listed in the org schema enum |
| Dependabot auto-merge App | `{"actor_type":"Integration","actor_id":3167543,…}` | **Yes**: `Integration` is in the enum. The App must be installed on the org; it already is, since every repo ruleset references it |
| release-manager App | `{"actor_type":"Integration","actor_id":4193127,…}` | **Yes**: same as above |

The bypass JSON in `standards/rulesets/*.json` can therefore be posted to
`/orgs/combsmith/rulesets` as it is. **However, schema validity does not confirm
functional bypass** — whether each actor actually bypasses an org ruleset must be
verified empirically before the migration (§8, bypass probe).

### 3.3 How org and repo rulesets combine

From [About rule layering](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets#about-rule-layering):
*"A ruleset does not have a priority. Instead, if multiple rulesets target the same
branch or tag in a repository, the rules in each of these rulesets are aggregated. If
the same rule is defined in different ways across the aggregated rulesets, the most
restrictive version of the rule applies."* Rulesets also layer with classic
branch protection.

From the org page: *"If a repository is targeted by a ruleset created at the
organization level, only owners of the organization can edit the ruleset. However,
people with admin access to the repository … can create additional rulesets at the
repository level. … creating a new ruleset can make the rules targeting a branch or
tag more restrictive, but never less restrictive."*

What this means for the migration:

- **A duplicate rule in both places is harmless.** For example, `pr-quality` existing as
  both an org and a repo ruleset gives the stricter combination: the higher approval
  count, and the union of required status checks.
- **A repo copy cannot loosen the org rule.** Repo-specific extra checks, such as
  `empower-personal-dashboard`'s `mutation (all)` context (§5), can stay as a small
  repo-level ruleset on top of the org baseline.
- **Bypass is per ruleset.** To bypass, an actor must be on the bypass list of
  *every* ruleset whose rule it would break. While org and repo copies coexist,
  both must carry the same bypass list, which today's JSON already does.
- **Cutover order:** create the org ruleset, confirm it shows on each repo via
  `includes_parents=true`, then delete the repo copy. Deleting first would briefly
  leave the repo unprotected.
- **Preserve repo-specific add-ons first.** `empower-personal-dashboard`'s
  `code-quality` carries an extra required context, `mutation (all)`, that the org
  baseline lacks. Before deleting that repo copy, create the repo-level add-on ruleset
  holding `mutation (all)` and verify it is active on the repo. Otherwise the cutover
  silently drops the check.
- **Applier lookup during overlap.** `ruleset_id_by_name` in
  `scripts/apply-rulesets.sh` lists `repos/<repo>/rulesets` without filtering on
  `source_type`. GitHub includes parent (org) rulesets in that list by default, so
  while a repo copy and an org copy of the same name coexist it can emit two ids.
  `apply_one` then builds `repos/<repo>/rulesets/<id>` from a two-line value and the
  request fails, so the scheduled self-heal reports the `rulesets` step as failed for
  that repo. Before the first org ruleset goes active, the migration must (a) make the
  lookup resolve to a single **repo-owned** ruleset (`includes_parents=false` or a
  `source_type == "Repository"` filter), and (b) change the applier so that, for names
  now owned by an org ruleset, a missing repo copy is **not** recreated. Without (b),
  the next self-heal run re-creates every repo copy just deleted.
- **Audit must recognize the add-on.** `check_legacy_rulesets` in
  `scripts/compliance-audit.sh` treats any default-branch ruleset not in
  `SANCTIONED_RULESETS` (`pr-quality`, `code-quality`, `nosonar-marker-gate`) as legacy.
  It reports an error and tells operators to migrate its checks and delete it. The
  repo-level add-on holding `mutation (all)` would be flagged exactly that way, and
  following the advice would drop the check. As part of the cutover, name the add-on
  ruleset in the standard (`standards/github-settings.md#repository-rulesets`) and add
  that name to `SANCTIONED_RULESETS`, or make the audit recognize it. Land this before
  the repo copy of `code-quality` is deleted.
- **Repo-declared checks must stay synchronized.** Today `apply-rulesets.sh` merges each
  repo's `.github/required-checks.json` into its `code-quality` ruleset
  (`rc_merge_payload`, #1410). Once `code-quality` is org-owned and self-heal stops
  recreating the repo copy, that merge no longer runs, so a newly declared check would
  silently stop being a merge gate. The cutover needs a replacement: the applier keeps
  maintaining a repo-level add-on ruleset per repo, built from the declared checks
  (the same one that holds `mutation (all)`), and still fails closed on an unreadable
  declaration. Until that exists, do not delete a repo's `code-quality` copy if its
  `required-checks.json` declares anything.

---

## 4. Plan facts relevant to the migration

- Limit: 75 org-wide rulesets plus 75 per repo (About rulesets). We need about 5.
- **`evaluate` enforcement is Enterprise-only** (REST schema). On Team the only
  dry-run is `enforcement: disabled`, which neither enforces nor records insights.
  Rollout cannot shadow-test a rule; it is either active or off.
- Org rulesets target repos by **all repos**, **a selected list**, **name pattern**
  (`fnmatch` include/exclude), or **property filter** (custom or system properties).
  The org page documents all four for Team/Enterprise (§6).
- **`merge_queue` is repo-level only on Team** (update 2026-12-27). `POST
  /orgs/combsmith/rulesets` with a `merge_queue` rule (`standards/rulesets/merge-queue.json`)
  returned **422** `Invalid property /rules/0: data matches no possible input`, for a
  public target repo ([merge-queue ADR §6.2, T1](merge-queue-adr.md#62-trials-ring-0)).
  A repo-level `merge_queue` rule works (§5.2). So the `merge-queue` ruleset is applied
  per repo with `apply-rulesets.sh --repo <owner/repo> merge-queue`, and `--org` refuses
  it ([merge-queue ADR §5](merge-queue-adr.md#5-delivery)).

---

## 5. Inventory — every repo-level ruleset in the fleet (2026-12-07)

Source: `gh repo list combsmith` (22 repos), then
`GET /repos/combsmith/<repo>/rulesets?includes_parents=true` and
`GET /repos/combsmith/<repo>/rulesets/<id>` for each. Every ruleset is
`enforcement: active` and `source_type: Repository`. "Std bypass" means
`OrganizationAdmin` + Integration `3167543`.

### 5.1 Rulesets created by `apply-rulesets.sh` (to be replaced by org rulesets)

| Repo | `code-quality` | `pr-quality` | `release-channel-tags` | Other |
|---|---|---|---|---|
| `.github` | 14872169 | 14872168 | 18516227 | `nosonar-marker-gate` 28909734 |
| `.github-private` | 16142164 | 16142042 | 17432201 | — |
| `broodly` | 15055268 | 14592511 | — | — |
| `bmad-bgreat-suite` | 14805960 | 14846923 | — | — |
| `google-app-scripts` | 14872174 | 14872172 | — | — |
| `TalkTerm` | 14847016 | 14872176 | — | — |
| `ContentTwin` | 15060926 | 14592515 | — | — |
| `incubator` | 18834165 | 18834182 | 18834183 ⚠ | — |
| `repo-template` | 19482857 | 18481726 | — | — |
| `empower-personal-dashboard` | 24418798 ⚠ | 24418796 | — | — |
| `markets` | 14805963 | 14592512 | — | — |
| `broodminder-data` | 18452224 | 18481703 | 18452275 ⚠ | — |
| `worldchest` | 25509353 | 25509355 | — | — |

**Total to replace: 29 repo rulesets** (13 `code-quality`, 13 `pr-quality`, 2
`release-channel-tags` on `.github` and `.github-private`, and 1 `nosonar-marker-gate`).
The two non-meta `release-channel-tags` rulesets (`incubator` 18834183 and
`broodminder-data` 18452275) are **not counted**: the org tag ruleset in §6 targets only
`.github` and `.github-private`, so it can neither replace nor be verified on them. They
use an older shape (§5.1 drift table). **Open decision for the migration story:** retain
them as repo-level rulesets, or widen the org target and bring them to the canonical
shape. Until decided, leave them in place. The `duplicate-decl-gate`
ruleset defined in `standards/rulesets/` is **not live on any repo**.

Rule shapes (all target `~DEFAULT_BRANCH` unless noted, all with std bypass):

- `code-quality`: `required_status_checks` with `SonarCloud`, `CodeQL`,
  `agent-shield / AgentShield`, and `dependency-audit / Audit gate` (matches
  `code-quality.json` on 12 of 13 repos), plus `code_scanning`.
- `pr-quality`: `pull_request`, `deletion`, `non_fast_forward` (identical on all 13).
- `nosonar-marker-gate`: `required_status_checks` (`.github` only).
- `release-channel-tags` (canonical): `refs/tags/**`, rules `update` and `deletion`,
  bypass std + Integration `4193127`.

**Drift found (⚠). Record it now, fix it in the migration story, not here:**

| Ruleset | Drift from `standards/rulesets/*.json` |
|---|---|
| `empower-personal-dashboard` / `code-quality` | An extra required context, `mutation (all)`. Repo-specific: under org rulesets it becomes a small repo-level add-on (§3.3) |
| `.github` / `release-channel-tags` | Has an extra **`creation`** rule. The JSON and README say *"creation stays free"* |
| `incubator` / `release-channel-tags` | Targets only `refs/tags/pr-review/**` and `refs/tags/dev-lead/**`, and **lacks the release-manager bypass (4193127)**. It is an older shape, and this repo is outside the documented targets (`.github`, `.github-private`) |
| `broodminder-data` / `release-channel-tags` | Same older shape as `incubator` |

### 5.2 Hand-managed rulesets (out of scope, keep as repo-level)

| Repo | Ruleset (id) | Target | Rules |
|---|---|---|---|
| `software-factory` | `main` (24886320) | `~DEFAULT_BRANCH` | deletion, non_fast_forward, pull_request, required_status_checks, merge_queue, code_scanning |
| `software-factory` | `factory channel branches` (26415167) | `refs/heads/factory/**/*` | creation, update |
| `software-factory` | `factory release tags` (25183656) | `refs/tags/factory/*` | creation, update, deletion, non_fast_forward. Bypass: RepositoryRole 5, Integration 5502359 |
| `software-factory` | `factory releases are immutable` (25996980) | `refs/tags/factory/v*.*.*` | update, deletion, non_fast_forward |
| `software-factory-canary` | `main` (25328026) | `~DEFAULT_BRANCH` | deletion, non_fast_forward, pull_request, merge_queue, required_status_checks |
| `software-factory-control-room` | `main: no force push, no deletion` (28910357) | `~DEFAULT_BRANCH` | deletion, non_fast_forward |

`software-factory` and `software-factory-canary` are in `apply-rulesets.sh`'s
`FLEET_EXCLUDE`. Their `merge_queue` rules are repo-level, which on Team is the only way
to have one (§4, update 2026-12-27). The fleet's `merge-queue` ruleset is repo-level for
the same reason, but it is codified and applied by `apply-rulesets.sh --repo` rather
than hand-managed ([merge-queue ADR §5](merge-queue-adr.md#5-delivery)). `software-factory-control-room` was created on 2026-12-07 and has no
`code-quality` / `pr-quality` yet. Its fleet membership needs a decision before
cutover, because "all repos" targeting would include it automatically.

### 5.3 Repos with no readable rulesets

- `software-factory-canary-moved` (private): no rulesets.
- Five GHSA temporary private forks (`*-ghsa-*`): `404`, as expected. The applier's
  `classify_fleet_repos` already skips them. Org rulesets with name targeting should
  exclude the GHSA identifier shape (§6). A name pattern cannot reproduce the
  applier's extra checks (private, issues disabled, parent repo exists), so it is only
  an approximation.

---

## 6. Targeting: fleet versus meta-repos

The org page documents four targeting modes for Team/Enterprise: all repositories,
selected repositories, **name pattern** (`fnmatch` include/exclude), and **property
filter** (custom/system properties, e.g. `props.team:infra`). REST conditions:
`repository_name` (`include`/`exclude`/`protected`), `repository_id`, or
`repository_property`.

**Custom properties today:** `GET /repos/combsmith/.github/properties/values` → `[]`.
No custom properties are set on any repo, and the org schema
(`GET /orgs/combsmith/properties/schema`) needs `admin:org` to read. Property
targeting would first need a property defined and populated on every repo.

**Recommendation: start with name patterns. They mirror today's applier logic exactly:**

| Org ruleset | `conditions.repository_name` | `ref_name` |
|---|---|---|
| `pr-quality`, `code-quality` (fleet) | `include: ["~ALL"]`, `exclude: ["software-factory", "software-factory-canary", "*-ghsa-????-????-????"]` | `~DEFAULT_BRANCH` |
| `release-channel-tags` (meta-repos) | `include: [".github", ".github-private"]` | `refs/tags/**` |
| `duplicate-decl-gate` (meta-repos) | `include: [".github", ".github-private"]` | `~DEFAULT_BRANCH` |
| `nosonar-marker-gate` | `include: [".github"]` | `~DEFAULT_BRANCH` |

> **Update (2026-12-10, #1671):** `nosonar-marker-gate / nosonar-marker-gate` is now
> required fleet-wide by `code-quality`. The targeted `nosonar-marker-gate` ruleset is
> retired, and its JSON is removed from `standards/rulesets/`.

The `exclude` list is `FLEET_EXCLUDE` plus a GHSA-shaped pattern. The bare `*-ghsa-*`
glob is deliberately **not** used: it would also drop legitimate repos such as
`project-ghsa-migration`, which the applier still treats as fleet repos. The applier
classifies a GHSA fork only when the name ends in `-ghsa-` plus three 4-character
groups, the repo is private, issues are off, and the parent repo exists. A name pattern
checks only the first condition, so it is an approximation of the applier, not an exact
match. Re-check that no real repo matches before cutover.

**Later option:** define a single-select custom property (for example `fleet-tier`:
`fleet` / `meta` / `excluded`) and switch conditions to `repository_property`. New
repos then opt in through metadata instead of a pattern edit. This is worth doing
only once the property is enforced at repo creation. Otherwise an unset property
silently drops a new repo from the fleet ruleset, which is the opposite failure
from name patterns, where a new repo is included by default.

---

## 7. Consequences

- `standards/rulesets/README.md`'s "Free plan / 403" paragraph is outdated. Rewrite
  it in the migration story, not here, because this story does not change standards.
- The JSON files remain the source of truth. Their `rules` and `bypass_actors` can
  be posted to `/orgs/combsmith/rulesets` unchanged. Only `conditions` gains a
  `repository_name` block (§6).
- The `workflows` rule was accepted on Team (§8.1, 201). Plan Track B (#1669) around
  it, but keep caller stubs in place until a one-repo canary confirms enforcement.
- Without `evaluate` mode, cutover is "create active org ruleset → verify through
  `includes_parents` → delete repo copy", one repo or ruleset at a time.

---

## 8. Open items that need an org-owner token

These could not be closed from inside CI because the token lacks `admin:org`. An
org owner should run them and append the results here.

1. **`workflows` rule probe (decisive for §3.1). Done 2026-12-07: 201 Created.**
   The org owner ran the probe below as written; the stored rule kept
   `type: workflows`, and the test ruleset was deleted. Next step: canary on one
   repo with an active ruleset to prove enforcement. Probe as run: create a **disabled** org
   ruleset that targets no real repo, then read the response:

   ```bash
   gh api --method POST /orgs/combsmith/rulesets --input - <<'JSON'
   {
     "name": "probe-workflows-rule-1666",
     "target": "branch",
     "enforcement": "disabled",
     "conditions": {
       "ref_name": { "include": ["refs/heads/__probe__"], "exclude": [] },
       "repository_name": { "include": ["__no-such-repo__"], "exclude": [] }
     },
     "rules": [{
       "type": "workflows",
       "parameters": { "workflows": [{
         "path": ".github/workflows/ci.yml",
         "repository_id": REPLACE_WITH_ID_OF_combsmith/.github,
         "ref": "refs/heads/main"
       }]}
     }]
   }
   JSON
   # 201 → available on Team. Delete it straight away:
   #   gh api --method DELETE /orgs/combsmith/rulesets/<id>
   # 422 / 403 naming the plan → Enterprise-only; keep caller stubs.
   ```

   Look up the repository id with `gh api repos/combsmith/.github --jq .id`. Do not
   type it from memory.
2. **Bypass probe (decisive for §2.3).** Schema validity does not prove an actor can
   bypass. A ruleset has a single `target`, so on a throwaway repo create two **active**
   org rulesets. The first has `target: branch` and blocks direct pushes and deletion of
   a probe branch. The second has `target: tag` and blocks updates and deletion of a
   probe tag under `refs/tags/**`. Put `OrganizationAdmin`, Integration `3167543`, and
   Integration `4193127` on the bypass list of both. Test and delete each one. Confirm each actor can push to or delete
   the probe branch. Confirm the release-manager App token can update the probe tag
   with `PATCH repos/<repo>/git/refs/tags/<probe-tag>`, the call `canary-rollout.sh`
   uses to promote channel tags. Confirm a non-bypass actor is blocked for both
   operations. Delete the probe ruleset afterwards. Do not rely on bypass in the
   cutover until this passes.
3. **Custom-property schema:** `gh api /orgs/combsmith/properties/schema`. This
   confirms no properties are defined (§6).
