# ADR: Organization Rulesets on the Team Plan — Capabilities and Fleet Inventory

- **Status:** Proposed. Two items still need an org-owner token to confirm, see §8.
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
   and tag update/deletion/creation. Every live repo ruleset in §5 can be expressed
   as an org ruleset.
2. **Do not assume the `workflows` rule ("Require workflows to pass before merging")
   is available on Team.** GitHub documents it only in the **Enterprise Cloud** docs.
   The Free/Pro/Team version of the same page leaves it out (§3.1). The REST schema
   lists the rule type but carries no plan note. The epic should **keep caller stubs**
   as the gate mechanism unless the disabled test ruleset in §8 succeeds.
3. **All three bypass actors work in org rulesets** (§3.2): `OrganizationAdmin`, the
   Dependabot auto-merge App (Integration `3167543`), and the release-manager App
   (Integration `4193127`). The `actor_type` values carry over unchanged.
4. **Org and repo rulesets add up, and the stricter rule wins** (§3.3). No ruleset
   has a priority. Migration must therefore **delete** the replicated repo copies
   after the org ruleset is active. Leaving them is harmless but creates drift, and
   a repo copy can never loosen the org rule.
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
version. The docs therefore indicate the rule is **not available on Team**.

**Not confirmed empirically.** This story's token has no `admin:org`, so it could not
create the disabled test ruleset the issue asks for. §8 gives the exact one-shot
probe for an org owner. Until that probe succeeds, the epic must not plan on
running `.github`'s gate across repos without caller stubs.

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
`/orgs/combsmith/rulesets` as it is.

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

---

## 4. Plan facts relevant to the migration

- Limit: 75 org-wide rulesets plus 75 per repo (About rulesets). We need about 5.
- **`evaluate` enforcement is Enterprise-only** (REST schema). On Team the only
  dry-run is `enforcement: disabled`, which neither enforces nor records insights.
  Rollout cannot shadow-test a rule; it is either active or off.
- Org rulesets target repos by **all repos**, **a selected list**, **name pattern**
  (`fnmatch` include/exclude), or **property filter** (custom or system properties).
  The org page documents all four for Team/Enterprise (§6).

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

**Total to replace: 31 repo rulesets.** That is 13 `code-quality`, 13 `pr-quality`,
4 `release-channel-tags`, and 1 `nosonar-marker-gate`. The `duplicate-decl-gate`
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
`FLEET_EXCLUDE`. `software-factory-control-room` was created on 2026-12-07 and has no
`code-quality` / `pr-quality` yet. Its fleet membership needs a decision before
cutover, because "all repos" targeting would include it automatically.

### 5.3 Repos with no readable rulesets

- `software-factory-canary-moved` (private): no rulesets.
- Five GHSA temporary private forks (`*-ghsa-*`): `404`, as expected. The applier's
  `classify_fleet_repos` already skips them. Org rulesets with name targeting should
  **exclude `*-ghsa-*`** to match.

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
| `pr-quality`, `code-quality` (fleet) | `include: ["~ALL"]`, `exclude: ["software-factory", "software-factory-canary", "*-ghsa-*"]` | `~DEFAULT_BRANCH` |
| `release-channel-tags` (meta-repos) | `include: [".github", ".github-private"]` | `refs/tags/**` |
| `duplicate-decl-gate` (meta-repos) | `include: [".github", ".github-private"]` | `~DEFAULT_BRANCH` |
| `nosonar-marker-gate` | `include: [".github"]` | `~DEFAULT_BRANCH` |

The `exclude` list is the same as `FLEET_EXCLUDE` plus the GHSA filter, so the
fleet/meta split stays identical to what `apply-rulesets.sh` enforces now.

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
- Caller stubs remain the cross-repo gate mechanism unless §8's probe shows the
  `workflows` rule works on Team.
- Without `evaluate` mode, cutover is "create active org ruleset → verify through
  `includes_parents` → delete repo copy", one repo or ruleset at a time.

---

## 8. Open items that need an org-owner token

These could not be closed from inside CI because the token lacks `admin:org`. An
org owner should run them and append the results here.

1. **`workflows` rule probe (decisive for §3.1).** Create a **disabled** org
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
   # 422 / 403 naming the plan → Enterprise-only; §2.2 stands.
   ```

   Look up the repository id with `gh api repos/combsmith/.github --jq .id`. Do not
   type it from memory.
2. **Custom-property schema:** `gh api /orgs/combsmith/properties/schema`. This
   confirms no properties are defined (§6).
