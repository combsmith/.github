# Repository Rulesets — codified source of truth

> **These are organization rulesets.** `combsmith` is on GitHub **Team**
> (`GET /orgs/combsmith` → `plan.name: team`), so each JSON here is applied **once** at
> `/orgs/combsmith/rulesets` by `scripts/apply-rulesets.sh --org`. Each file's
> `conditions.repository_name` picks the repos it covers. This replaces the old
> per-repo replication, which existed only because org rulesets used to need a paid
> plan. The capability research and fleet inventory are in the
> [org-rulesets ADR](../../docs/initiatives/org-rulesets-adr.md). The cutover from the
> per-repo copies is [below](#cutover-to-org-rulesets-1668).

This directory holds the **org-wide compliance ruleset JSONs** for `combsmith`.
`.github` owns org-wide standards and compliance policy; its canonical home is
`standards/`. See [`docs/agents/repo-boundaries.md`](../../docs/agents/repo-boundaries.md) for the
repo-boundary rule (codified in combsmith/.github#576) and
[`standards/github-settings.md`](../github-settings.md#repository-rulesets) for how
these rulesets are enforced.

| File | Ruleset | Target | Enforces |
|------|---------|--------|----------|
| [`pr-quality.json`](pr-quality.json) | `pr-quality` | `~DEFAULT_BRANCH` | 1 approval, code-owner review, thread resolution, dismiss-stale, last-push approval, squash-only merge, block force-pushes & branch deletion |
| [`code-quality.json`](code-quality.json) | `code-quality` | `~DEFAULT_BRANCH` | Required status checks (SonarCloud, CodeQL, agent-shield, dependency-audit, nosonar-marker-gate), each bound to GitHub Actions `15368` ([app bindings](#app-bindings-1793)), and code scanning merge protection: CodeQL, security alerts `medium_or_higher`, alerts `errors` — a floor the applier never lowers ([standard](../github-settings.md#code-scanning-merge-protection-all-repositories)) |
| [`code-quality-codeql-reusable.json`](code-quality-codeql-reusable.json) | `code-quality-codeql-reusable` | `~DEFAULT_BRANCH` | `code-quality` with `CodeQL / CodeQL` in place of `CodeQL`, for repos on the org CodeQL reusable workflow. **Replaces** `code-quality` on the repos in `CODEQL_REUSABLE_RULESET_REPOS` (see [below](#codeql-reusable-variant-1706)) |
| [`release-channel-tags.json`](release-channel-tags.json) | `release-channel-tags` | `refs/tags/**` | Blocks unauthorized **update/deletion** of any tag (protects moving channel pointers + version tags); creation stays free |
| [`duplicate-decl-gate.json`](duplicate-decl-gate.json) | `duplicate-decl-gate` | `~DEFAULT_BRANCH` | Required status check `duplicate-decl-gate` — the #1485 corruption-class merge backstop. **Targeted** to the reusable-hosting meta-repos only (see below) |
| [`instruction-hygiene.json`](instruction-hygiene.json) | `instruction-hygiene` | `~DEFAULT_BRANCH` | Required **workflow** `combsmith/.github` `.github/workflows/instruction-hygiene.yml` (the agent instruction-file check, #1736). `enforcement: active`; the caller runs in `mode: enforce` (see [below](#instruction-hygiene-ruleset-1736)) |

The one repo-level ruleset the applier still manages is **`repo-required-checks`**. It
is not a file here, because it is built per repo from that repo's
`.github/required-checks.json`
([standard](../github-settings.md#repo-declared-required-checks)). An org ruleset is
one payload for every repo, so it cannot carry repo-specific checks.

`pr-quality` / `code-quality` carry the two mandatory bypass actors —
`OrganizationAdmin` and the `combsmith-dependabot-automrg` Integration app (id
`3167543`), both `bypass_mode: always`. `release-channel-tags` additionally grants
bypass to the **release-manager** Integration app (id `4193127`) so channel promotion
and dev-lead autocut can move channel tags.

## Applying

These files are the **desired-state source of truth**. `scripts/apply-rulesets.sh --org`
creates or updates each org ruleset to match. Every run sends a PUT for existing org
rulesets (idempotent from the API perspective), and a POST to create missing ones.
Editing a file here changes the desired state, not any live ruleset, until the applier
runs.

### Org mode (`--org`)

`--org` applies each file **once** at `/orgs/combsmith/rulesets` instead of copying it
onto every repo (#1667, epic #1672). Which repos each one covers is set in the file's
`conditions.repository_name`, using the name patterns from the
[org-rulesets ADR](../../docs/initiatives/org-rulesets-adr.md#6-targeting-fleet-versus-meta-repos):

| Ruleset | `conditions.repository_name` |
|---------|------------------------------|
| `pr-quality`, `code-quality` | `include: ["~ALL"]`, `exclude`: `FLEET_EXCLUDE` + `*-ghsa-????-????-????` (`code-quality` also excludes the repos in `CODEQL_REUSABLE_RULESET_REPOS`, added by the applier) |
| `code-quality-codeql-reusable` | `include`: the repos in `CODEQL_REUSABLE_RULESET_REPOS`, filled in by the applier (the file has `[]`); not applied while the list is empty |
| `release-channel-tags`, `duplicate-decl-gate` | `include: [".github", ".github-private"]` |
| `instruction-hygiene` | `include: ["~ALL"]`, `exclude`: `software-factory`, `software-factory-canary-moved` + `*-ghsa-????-????-????` |
| `merge-queue` | **Not an org ruleset** (`--org` refuses it; see [Merge-queue ruleset](#merge-queue-ruleset-1836)). Its `include: [".github-private", ".github"]` (ring 0; `.github` since 2026-12-30) is the ring list the repo mode checks |

```bash
# Preview every org ruleset (no writes), then apply; needs an org owner token (admin:org):
GH_TOKEN=<org-owner> bash scripts/apply-rulesets.sh --org --dry-run
GH_TOKEN=<org-owner> bash scripts/apply-rulesets.sh --org [<name>...]
```

With no name, `--org` applies every JSON here except `merge-queue`
(`REPO_LEVEL_ONLY`), and `--org merge-queue` is refused before any write: on Team the
org API rejects a `merge_queue` rule (merge-queue ADR §6.2, T1). It is applied per repo
as `--repo <owner/repo> merge-queue`; each apply and each widening of its `include` are
separate, approved steps. The repo modes strip `repository_name`, so
`--all merge-queue` is refused, and `--repo <r> merge-queue` only writes to a repo its
`include` names. `--org` creates a missing org ruleset and
PUTs an existing one by id, so re-running is idempotent. Like the repo mode, it never
lowers a stricter live `code_scanning` threshold. It refuses a file with no repository
targeting. It does **not** merge a repo's `.github/required-checks.json`, which stays
repo-level (see `repo-required-checks` above).

### Repo modes (`--repo`, `--all`, `<repo>`)

The repo modes strip the org-only repository conditions and apply a file as a
repo-level ruleset. After the cutover they matter for two things:

- **Self-heal.** The weekly `apply-repo-settings` workflow runs
  `apply-rulesets.sh <repo>`. For each name, it reads
  `GET repos/<repo>/rulesets?includes_parents=true`. When an **active** org ruleset of
  that name applies to the repo, a missing repo copy is **not** recreated (an existing
  copy is still converged until it is deleted). For `code-quality`, the applier then
  creates or updates `repo-required-checks` from the repo's declaration, and deletes
  it once nothing is declared beyond the codified contexts. If the parent-inclusive
  list cannot be read, the run fails rather than guess.
- **Rollback.** A **disabled** org ruleset does not count, so after the org ruleset is
  disabled the repo mode recreates the repo copy (see [Rollback](#rollback)).

```bash
# Preview one repo (no writes):
GH_TOKEN=<admin-token> bash scripts/apply-rulesets.sh <repo> --dry-run
```

## CodeQL reusable variant (#1706)

A repo on the org CodeQL reusable workflow (#1689) reports its CodeQL gate as
`CodeQL / CodeQL`, so it gets `code-quality-codeql-reusable` instead of
`code-quality`. The adopting repos are listed once, in `CODEQL_REUSABLE_RULESET_REPOS`
in [`scripts/lib/codeql-advanced.sh`](../../scripts/lib/codeql-advanced.sh), and every
entry must be a CodeQL stub consumer. The applier keeps the two rulesets apart:

- **`--org`** adds the listed repos to `code-quality`'s `repository_name.exclude` and
  makes them the variant's `repository_name.include` (`org_cq_targeting`). The JSON
  files stay static, so the list is the only place a repo is named. With an empty
  list, the variant is skipped and `code-quality` is sent exactly as the file. Apply
  the two together. Naming either one applies both when the list is nonempty (the
  applier adds the other and says so):

  ```bash
  GH_TOKEN=<org-owner> bash scripts/apply-rulesets.sh --org --dry-run code-quality code-quality-codeql-reusable
  GH_TOKEN=<org-owner> bash scripts/apply-rulesets.sh --org code-quality code-quality-codeql-reusable
  ```

  This is the **org-owner step**: the CI tokens cannot write org rulesets, so a change
  to the list reaches the org rulesets only when an org owner runs it.
- **Repo modes** treat either name as "the code-quality ruleset" and apply the right
  one for the repo. Once that one is written, or an org ruleset of its name applies,
  a leftover repo-level copy of the other is deleted. Declared checks and the
  `repo-required-checks` add-on work the same for both.

The adopt order (list, apply, switch default setup off, merge the stub) is in
[`ci-standards.md` §2](../ci-standards.md#2-codeql-analysis-org-reusable-workflow).

## Instruction-hygiene ruleset (#1736)

`instruction-hygiene` requires a **workflow**, not a status check: a `workflows` rule
runs `.github/workflows/instruction-hygiene.yml` from `combsmith/.github` (repository
id `1193782397`, ref `refs/heads/main`) on every pull request to a covered
repository's default branch. No repository carries a copy, so none can opt out. That
caller calls `instruction-hygiene-reusable.yml` with `mode: enforce`. A ruleset can only
require a workflow with a `pull_request`, `pull_request_target` or `merge_queue`
trigger, so the `workflow_call` reusable cannot be required directly. The standard is
in [`agent-standards.md`](../agent-standards.md#instruction-hygiene-ruleset).

Apply it with an **org owner token** (`admin:org`), once, after the caller is on
`main`. This is the one command:

```bash
GH_TOKEN=<org-owner> gh api --method POST orgs/combsmith/rulesets --input standards/rulesets/instruction-hygiene.json
```

`scripts/apply-rulesets.sh --org` also manages it (with no name it applies every JSON
here, this one included), and converges a live copy with a PUT by id:
`GH_TOKEN=<org-owner> bash scripts/apply-rulesets.sh --org instruction-hygiene`
(add `--dry-run` first to preview without writing).

It is `enforcement: active` (#1765). Do not use `evaluate` for a `workflows` rule on
this Team org. What we found on 2026-12-16:

- **`evaluate` gives no signal.** The API accepts it, but the ruleset never ran its
  required workflow. A push to `combsmith/.github-private#2856` started 15
  `pull_request` runs and no instruction-hygiene run.
- **The org rule insights are Enterprise-only.** `GET orgs/combsmith/rulesets/rule-suites`
  returns 403. The per-repository endpoint
  (`GET repos/combsmith/<repo>/rulesets/rule-suites`) works on public repositories.
- **`active` works.** A pilot in `active` mode, narrowed to `repo-template`, ran the
  caller on a pull request (`repo-template#288`, run `49707171700`). The caller called
  `combsmith/.github/.github/workflows/instruction-hygiene-reusable.yml@main` and
  passed. The ruleset was then widened to `~ALL` with the exclusions below.

To roll it out again, or to roll out another `workflows` rule, use this order:

1. Apply it `active`, with `conditions.repository_name.include` narrowed to one pilot
   repository.
2. Open a pull request in the pilot repository. Confirm the required workflow runs
   on it (in the pull request checks, or the per-repository `rule-suites` endpoint on
   a public repository).
3. Widen `include` back to `["~ALL"]` and apply again.

The caller runs in `mode: enforce` (maintainer decision 2026-12-17, #1781): every
finding, size limits included, fails the check and blocks the merge. That is a missing
`AGENTS.md`, an invalid `CLAUDE.md` / `GEMINI.md` pointer, or an `AGENTS.md` (32 KB) or
`.github/copilot-instructions.md` (4 KB) at or above its size error line. A size at or
above the warn line still only warns.

Coverage on 2026-12-17 (16 public and 6 private repositories):

- **Covered:** the public repositories other than those excluded below.
- **Excluded:** `software-factory` (outside the standard, like the other org
  rulesets), `software-factory-canary-moved` (empty), and the 5 private `*-ghsa-*`
  security-advisory forks (temporary, with the pre-split files). So no private
  repository is covered today.

## Cutover to org rulesets (#1668)

Run this with an **org owner token** (`admin:org` + `repo`). The CI tokens cannot read or
write `/orgs/combsmith/rulesets`. Org and repo rulesets add up and the stricter rule
wins, so the overlap is safe: a repo is never less protected than before. Enforcement
has no dry-run on Team (`evaluate` is Enterprise-only), so verify the live result
before deleting anything.

**0. Pre-flight.**

- Merge the applier change first (it stops the self-heal from recreating deleted
  copies), then **publish it to every consumer channel** and verify it. The standard
  `apply-repo-settings` stub pins the reusable and its `checkout_ref` to
  `apply-repo-settings/v1-stable`, so until that channel (and any other channel a
  consumer pins) points at a commit with the fix, consumers still run the old applier,
  which recreates deleted copies. Promote with
  `cut-release.sh apply-repo-settings <version> --channel <name>`, then confirm each
  channel's `scripts/apply-rulesets.sh` contains `org_owns_ruleset`. Do not delete any
  per-repo copy before that.
- Check that the fleet pattern (`~ALL` minus the fleet JSONs' `repository_name.exclude`,
  which matches `FLEET_EXCLUDE` plus the GHSA shape) covers exactly the repos you
  expect. `software-factory-control-room` is excluded there, like the other
  hand-managed repos ([ADR §5.2](../../docs/initiatives/org-rulesets-adr.md#52-hand-managed-rulesets-out-of-scope-keep-as-repo-level)),
  so it keeps its repo-level rulesets and is not part of this cutover.
- Confirm `nosonar-marker-gate.yml` is reporting on the default branch of **every** repo
  the fleet pattern targets, before step 2. Applying `code-quality` makes
  `nosonar-marker-gate / nosonar-marker-gate` a required check, and a repo that does
  not produce it is blocked from merging. Stop the cutover if any target lacks it
  (see [Changing the required-check set](#changing-the-required-check-set)).
- The non-meta `release-channel-tags` copies on `incubator` and `broodminder-data`
  are outside the org ruleset's targets. Leave them in place
  ([ADR §5.1](../../docs/initiatives/org-rulesets-adr.md#51-rulesets-created-by-apply-rulesetssh-to-be-replaced-by-org-rulesets)).

**1. Snapshot what applies today.** Record each repo's effective default-branch rules:

```bash
ORG=combsmith; SNAP="$(mktemp -d)"; echo "snapshots in $SNAP"
# One line per repo: the same set the fleet rulesets target. The exclusions come from
# code-quality.json's repository_name.exclude (fnmatch globs turned into one regex),
# so this list cannot drift from the rulesets' own targets.
EXCL="$(jq -r '.conditions.repository_name.exclude
  | map(gsub("\\."; "\\.") | gsub("\\*"; ".*") | gsub("\\?"; ".")) | join("|")' standards/rulesets/code-quality.json)"
REPOS="$(gh repo list "$ORG" --no-archived --limit 1000 --json name --jq '.[].name' | grep -vxE "$EXCL")"
summary() {  # rules on <repo>'s default branch → comparable summary
  local r="$1" b; b="$(gh api "repos/$ORG/$r" --jq .default_branch)"
  gh api --paginate "repos/$ORG/$r/rules/branches/$b" | jq -s 'add // [] | {
    types: (map(.type) | unique),
    checks: ([.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | {context, integration_id}] | unique),
    pull_request: ([.[] | select(.type == "pull_request") | .parameters] | unique),
    code_scanning: ([.[] | select(.type == "code_scanning") | .parameters.code_scanning_tools[]] | unique)}'
}
for r in $REPOS; do summary "$r" > "$SNAP/$r.before.json"; done
```

**2. Apply the org rulesets.** Applying every JSON also activates rulesets that no
repo has today. `duplicate-decl-gate` is live on no repository, so on `.github` and
`.github-private` it adds a required check. That is an **approved delta**, not a
migration regression: step 4 expects it on those two repos only and nothing else.

```bash
GH_TOKEN=<org-owner> bash scripts/apply-rulesets.sh --org --dry-run
GH_TOKEN=<org-owner> bash scripts/apply-rulesets.sh --org
```

**3. Create the `repo-required-checks` add-ons.** Once the org `code-quality` is
active, the repo mode moves each repo's declared checks into the add-on (today that is
`empower-personal-dashboard`'s `mutation (all)`):

```bash
GH_TOKEN=<admin> bash scripts/apply-rulesets.sh --all code-quality
```

**4. Verify.** Every repo must show the org rulesets and the same rules as before:

```bash
for r in $REPOS; do
  gh api "repos/$ORG/$r/rulesets?includes_parents=true" \
    --jq '[.[] | select(.source_type == "Organization") | .name] | sort | join(",")' | sed "s|^|$r: |"
  summary "$r" > "$SNAP/$r.after.json"
  diff -u "$SNAP/$r.before.json" "$SNAP/$r.after.json" >/dev/null || echo "::error::$r: effective rules changed"
done
```

Every fleet repo must list `code-quality,pr-quality`, and `.github` / `.github-private`
must also list their targeted rulesets. No repo may print an error, with two approved
exceptions. On `.github` and `.github-private` the `duplicate-decl-gate` required check
may be added. On any fleet repo, the `nosonar-marker-gate / nosonar-marker-gate`
required check may be added. On a repo that already requires that context without an
`integration_id` (for example `.github`, via the retired targeted ruleset), the context
may be re-bound to `integration_id` `15368`. Both are allowed only after `nosonar-marker-gate.yml` is confirmed reporting on that repo's default branch
(see [Changing the required-check set](#changing-the-required-check-set)). Inspect the
diff and confirm those additions are all. Any other difference stops the cutover. Do
not go on until both hold.

**4b. Compare tag protections (meta-repos only).** `summary` reads default-branch rules
only, so it cannot see tag rules. Before deleting a `release-channel-tags` copy,
snapshot it and compare it with the org JSON: the rules with their parameters, the tag
ref conditions, the enforcement and the bypass actors (who may create, move or delete
tags). The [ADR](../../docs/initiatives/org-rulesets-adr.md) records an extra
`creation` rule on `.github` that the org JSON does not carry:

```bash
# Comparable projection. Only ref_name is compared: the org JSON's repository_name
# targeting does not exist on a repo copy. Run it with an admin token: without write
# access GitHub omits bypass_actors, which would read as an empty list.
TAGS_JQ='{name, target, enforcement, ref_name: .conditions.ref_name,
  bypass_actors: ((.bypass_actors // []) | map({actor_type, bypass_mode,
      actor_id: (if .actor_type == "OrganizationAdmin" then null else .actor_id end)})
    | sort_by(.actor_type, .actor_id)),
  rules: ((.rules // []) | map({type, parameters: (.parameters // null)}) | sort_by(.type))}'
jq -S "$TAGS_JQ" standards/rulesets/release-channel-tags.json > "$SNAP/tags.org.json"
for r in .github .github-private; do
  # The list endpoint returns summaries without `rules`: resolve the id, then fetch the ruleset.
  id="$(gh api "repos/$ORG/$r/rulesets?includes_parents=false" \
    --jq '.[] | select(.name == "release-channel-tags" and .source_type == "Repository") | .id')"
  [ -n "$id" ] || continue
  gh api "repos/$ORG/$r/rulesets/$id" | jq -S "$TAGS_JQ" > "$SNAP/$r.tags.before.json"
  diff -u "$SNAP/tags.org.json" "$SNAP/$r.tags.before.json" || echo "::warning::$r: tag ruleset differs from the org JSON"
done
```

Any difference (such as that `creation` rule, a changed tag pattern, or a bypass actor
the repo copy lacks or the org JSON adds) needs **explicit approval** before step 5
deletes the copy. A rule parameter the API only fills in with its default (for example
`update_allows_fetch_and_merge: false`) is not a difference. This approval is separate
from, and does not widen, step 4's approved `duplicate-decl-gate` addition. Without
approval, keep the repo copy.

**5. Delete the per-repo copies,** one repo at a time, re-running the step 4 check for
that repo after each one:

```bash
r=<repo>
for name in pr-quality code-quality; do   # and, on the meta-repos: release-channel-tags duplicate-decl-gate
  id="$(gh api "repos/$ORG/$r/rulesets?includes_parents=false" \
    --jq ".[] | select(.name == \"$name\" and .source_type == \"Repository\") | .id")"
  [ -n "$id" ] && gh api --method DELETE "repos/$ORG/$r/rulesets/$id"
done
summary "$r" | diff -u "$SNAP/$r.before.json" - && echo "$r: unchanged"
```

**6. Audit.** Run the compliance audit. No repo may report `missing-pr-quality`,
`missing-code-quality` or `legacy-ruleset-*` for these rulesets.

### Rollback

A repo copy cannot be recreated while the active org ruleset of the same name
applies, so roll back in this order:

```bash
# 1. Disable EVERY org ruleset you roll back (or delete it). A disabled org ruleset
#    enforces nothing. Any name left active keeps its repo copies from being
#    recreated in step 2, so a full fleet rollback disables both.
for name in pr-quality code-quality; do   # only the names you roll back
  id="$(GH_TOKEN=<org-owner> gh api orgs/combsmith/rulesets --jq ".[] | select(.name == \"$name\") | .id")"
  GH_TOKEN=<org-owner> gh api --method PUT "orgs/combsmith/rulesets/$id" -f enforcement=disabled
done
# 2. Recreate the repo-level copies (the pre-cutover apply command):
GH_TOKEN=<admin> bash scripts/apply-rulesets.sh --all                                    # fleet
GH_TOKEN=<admin> bash scripts/apply-rulesets.sh --repo combsmith/<repo> [<name>...]       # one repo / targeted
```

Step 2 is the same command that maintained the per-repo copies before the cutover.
For the targeted rulesets, name them as in [Scope boundary](#scope-boundary).
Re-enable with `-f enforcement=active` once the problem is fixed.

## Scope boundary

- **Org standards → here.** All ruleset definitions are org standards owned by
  `.github`. `pr-quality` / `code-quality` are applied **fleet-wide** (the default
  set); `release-channel-tags` and `duplicate-decl-gate` are org standards but
  **targeted** — applied only to the reusable-hosting meta-repos (`.github`,
  `.github-private`). `release-channel-tags` protects those repos' release tags;
  `duplicate-decl-gate` is the #1485 corruption-class merge backstop, required
  only where the `duplicate-decl-gate.yml` workflow runs (a required status-check
  context is a permanent merge block on any repo that does not *produce* it — see
  below). As org rulesets their `repository_name` targets keep them there. In the
  repo modes (rollback only) they are applied by name, never swept fleet-wide:

  ```bash
  GH_TOKEN=<admin> bash scripts/apply-rulesets.sh --repo combsmith/.github release-channel-tags
  GH_TOKEN=<admin> bash scripts/apply-rulesets.sh --repo combsmith/.github-private release-channel-tags
  GH_TOKEN=<admin> bash scripts/apply-rulesets.sh --repo combsmith/.github duplicate-decl-gate
  GH_TOKEN=<admin> bash scripts/apply-rulesets.sh --repo combsmith/.github-private duplicate-decl-gate
  ```

- **The default (no-name) set is the `FLEET_RULESETS` allowlist**, *not* every
  `*.json` here — so adding a targeted ruleset like `release-channel-tags` or
  `duplicate-decl-gate` never leaks into `--all` / `--repo` fleet runs.

## Changing the required-check set

Adding a required status-check context to `code-quality.json` makes it a **merge
gate on every repo the ruleset targets**. A repo that does not *produce* that check
is bricked (the required check never reports). Sequence any additions safely: ship
the producing CI job fleet-wide first, then add the context here. Keep stricter sets
scoped to the template / new repos until the fleet backfill lands.

The NOSONAR gate followed this order (#1671). The `nosonar-marker-gate.yml` stub rolled
out first (#1670), and `nosonar-marker-gate / nosonar-marker-gate` was added to
`code-quality.json` only once it reported on the default branch of every repo the
ruleset targets. That retired the targeted `nosonar-marker-gate` ruleset, which had
required the check on `.github` alone. Its JSON is gone from this directory, so
`--org` no longer manages it. After `code-quality` is applied and verified, delete the
org copy by hand:

```bash
GH_TOKEN=<org-owner> bash scripts/apply-rulesets.sh --org --dry-run code-quality
GH_TOKEN=<org-owner> bash scripts/apply-rulesets.sh --org code-quality
# confirm the context is required on .github's default branch, then:
id="$(GH_TOKEN=<org-owner> gh api orgs/combsmith/rulesets --jq '.[] | select(.name == "nosonar-marker-gate") | .id')"
[ -n "$id" ] && GH_TOKEN=<org-owner> gh api --method DELETE "orgs/combsmith/rulesets/$id"
# the repo-scoped copy on .github (ruleset 28909734 per the ADR) is separate; delete it too:
rid="$(GH_TOKEN=<org-owner> gh api "repos/combsmith/.github/rulesets?includes_parents=false" --jq '.[] | select(.name == "nosonar-marker-gate" and .source_type == "Repository") | .id')"
[ -n "$rid" ] && GH_TOKEN=<org-owner> gh api --method DELETE "repos/combsmith/.github/rulesets/$rid"
```

### App bindings (#1793)

Every required context in `code-quality.json` and `code-quality-codeql-reusable.json`
carries `integration_id` `15368` (GitHub Actions), the app whose workflow job is the
gate. Without it, a context is satisfied by a check run of that name from **any** app.
GitHub Advanced Security (`57789`) posts `SonarCloud` and `CodeQL` check runs of its
own (the code-scanning upload), so an unbound context could pass on that run while the
workflow job fails. On combsmith/broodly#51, `SonarCloud` reported `FAILURE` from
Actions and `SUCCESS` from GHAS at the same time.

| Context | Ruleset | Bound to |
|---|---|---|
| `SonarCloud` | both | `15368` |
| `CodeQL` | `code-quality` | `15368` |
| `CodeQL / CodeQL` | `code-quality-codeql-reusable` | `15368` |
| `agent-shield / AgentShield` | both | `15368` |
| `dependency-audit / Audit gate` | both | `15368` (#1406) |
| `nosonar-marker-gate / nosonar-marker-gate` | both | `15368` (#1671) |

A new context gets an `integration_id` too. Before you bind one, read its producer
from a recent PR in a covered repo:

```bash
sha="$(gh pr view <PR> --repo combsmith/<repo> --json headRefOid --jq .headRefOid)"
gh api "repos/combsmith/<repo>/commits/$sha/check-runs?per_page=100" --paginate \
  --jq '.check_runs[] | "\(.name)\t\(.app.id)\t\(.app.slug)\t\(.conclusion)"' | sort -u
```

Re-binding a live context changes what can satisfy it. The org-owner apply runs
`--dry-run` first, then checks `rules/branches` on each covered repo and keeps the
pre-apply ruleset JSON for rollback. On a repo where the bound app does not report
the context, the merge is blocked.

After the apply, verify the live state: the repo test suite checks only the JSON in this
repo, and the compliance audit does not compare `integration_id` on the live rulesets, so
read `rules/branches` on a covered repo and confirm each pinned context carries its
`integration_id`. After a rollback, re-run repo reconciliation (`apply-rulesets.sh --repo`)
and re-check `rules/branches`: restoring the unbound org snapshot leaves a repo's own
`CodeQL` / 15368 pin unenforced until it is reconciled.

For `Secret scan (gitleaks)` + `coverage` (#581), the backfill and the gate are
`scripts/backfill-ci-quality-jobs.sh`:

```bash
GH_TOKEN=<repo-write> bash scripts/backfill-ci-quality-jobs.sh --all --dry-run  # preview
GH_TOKEN=<repo-write> bash scripts/backfill-ci-quality-jobs.sh --all            # one standards-sync PR per repo
# merge each standards-sync PR first: --verify reads the default branch (or a merged PR)
GH_TOKEN=<read>       bash scripts/backfill-ci-quality-jobs.sh --verify --all   # the gate
```

It adds each missing template job block, unchanged, to an eligible repo's existing
`ci.yml`; checks already supplied by another workflow are skipped, and repos
without `ci.yml` or with conflicting job IDs are reported for manual follow-up. Copying the whole template would delete the repo's own
stack jobs, which is why `ci.yml` is not in `deploy-standard-workflows.sh`. It also
seeds `.gitleaks.toml` when needed. Add the two contexts here and run
`apply-rulesets.sh --org code-quality` **only after `--verify --all` exits 0**.

## Merge-queue ruleset (#1836)

[`merge-queue.json`](merge-queue.json) holds one `merge_queue` rule for the default
branch: `SQUASH`, `ALLGREEN`, min 1 entry, no wait, max 5 to merge, max 5 to build,
a 60-minute check timeout (merge-queue ADR §3.1).

**Repo-level only on Team (update 2026-12-27).** Trial T1 failed: `POST
/orgs/combsmith/rulesets` with this file returned 422 (`Invalid property /rules/0`). So
it is applied one repo at a time, as a repo-level ruleset named `merge-queue`
(merge-queue ADR §5):

```bash
# Ring 0 (done 2026-12-27, repo ruleset id 30659310), then one call per widened repo:
GH_TOKEN=<admin-token> bash scripts/apply-rulesets.sh --repo combsmith/.github-private merge-queue
```

- `conditions.repository_name.include` is the ring list: a literal list of repo names
  (no patterns, no `~ALL`), because the repo mode compares each entry to the repo name
  literally (ignoring case) and refuses a repo the list does not name. Widening is a PR to `include`,
  then that repo's apply.
- A parameter change is a PR here, then a `--repo` apply on every repo in `include`.
  The weekly self-heal does not apply it, so the audit's `merge-queue-parameter-drift`
  catches a repo that was missed, and `merge-queue-rule-missing` a listed repo with no
  live rule.
- A bare `--org` skips it; `--org merge-queue` and `--all merge-queue` refuse it.
- Rollback deletes the repo ruleset (look the id up with `gh api repos/<r>/rulesets`,
  then `gh api -X DELETE repos/<r>/rulesets/<id>`) and narrows `include` in the same
  sitting (merge-queue ADR §8).

Its only bypass actor is `OrganizationAdmin`. The Dependabot App has **no**
bypass on it, so Dependabot PRs go through the queue; the compliance audit flags an
App bypass here (`ruleset-bypass-dependabot-forbidden-merge-queue`), and
`fix-ruleset-bypass.sh` never adds one. A repo joins the queue only once every check
it requires reports on `merge_group`.
