# Runbook — Ruleset Remediation (Bypass Actors & Legacy Rulesets)

Manual procedure for remediating repository-ruleset findings raised by the
weekly compliance audit (`check_ruleset_bypass_actors()` and
`check_legacy_rulesets()` in [`scripts/compliance-audit.sh`](../scripts/compliance-audit.sh)).

> **Why this is manual.** Ruleset changes are **not** auto-remediated.
> [`scripts/compliance-remediate.sh`](../scripts/compliance-remediate.sh)
> classifies the `rulesets` category as *"requires admin API access — run
> scripts/apply-rulesets.sh or use the GitHub UI"* and skips it. Ruleset
> `PUT`/`DELETE` needs an **admin token** (`admin:org` + `repo`, or
> `administration:write`) that the CI `GITHUB_TOKEN` does not carry — so these
> findings are detected and filed every week but never auto-applied. Run this
> runbook with an admin token to close them.
>
> **Weekly self-heal (preferred first line).** The `Apply repo settings` workflow
> (org reusable [`apply-repo-settings-reusable.yml`](../.github/workflows/apply-repo-settings-reusable.yml),
> adopted per repo via [`standards/workflows/apply-repo-settings.yml`](workflows/apply-repo-settings.yml))
> now runs `apply-rulesets.sh` on a **weekly cron**, converging `pr-quality` /
> `code-quality` to the codified `standards/rulesets/*.json` — this is what fixes the
> recurring `require_last_push_approval` drift (combsmith/.github#984). It
> authenticates with the classic admin PAT `GH_PAT_DON_PETRY`. To remediate now
> without waiting for the cron, dispatch it: `gh workflow run "Apply repo settings"
> --repo combsmith/<repo>`. This runbook remains the path for **bypass-actor**
> and **legacy-ruleset** findings, which `apply-rulesets.sh` does not cover.
>
> **Org rulesets (#1668).** After the cutover, `pr-quality` / `code-quality` (and the
> targeted rulesets) are **org rulesets**. A finding on one of them is fixed once, at
> the org, with `GH_TOKEN=<org-owner> bash scripts/apply-rulesets.sh --org <name>`,
> not per repo. The self-heal no longer recreates per-repo copies of them. It only
> maintains each repo's `repo-required-checks` add-on. Cutover and rollback:
> [`rulesets/README.md` § Cutover](rulesets/README.md#cutover-to-org-rulesets-1668).

See [`github-settings.md` § Repository Rulesets](github-settings.md#repository-rulesets)
for the policy this enforces:

- **Only the sanctioned rulesets belong on the default branch:** `pr-quality`,
  `code-quality`, `duplicate-decl-gate`, `nosonar-marker-gate` (org rulesets) and
  the per-repo `repo-required-checks` add-on. Legacy `protect-branches` and ad-hoc
  `main` rulesets are deprecated and must be migrated into the sanctioned rulesets
  and removed.
- **Every ruleset targeting the default branch** must grant `bypass_mode: always`
  to both `OrganizationAdmin` and the `combsmith-dependabot-automrg` app
  (Integration `3167543`). GitHub evaluates bypass per ruleset, so a duplicate
  ruleset is a second place every bypass actor must be kept in sync.

---

## 0. Prerequisites

```bash
gh auth status            # token must have admin:org + repo
export GH_TOKEN="$(gh auth token)"
ORG=combsmith
```

## 1. Snapshot every ruleset (rollback insurance) — ALWAYS do this first

```bash
SNAP="$HOME/ruleset-snapshots/$(date -u +%Y%m%dT%H%M%SZ)"; mkdir -p "$SNAP"
for repo in $(gh repo list "$ORG" --no-archived --json name -q '.[].name' --limit 500); do
  gh api "repos/$ORG/$repo/rulesets" > "$SNAP/${repo}__rulesets-list.json"
  for id in $(jq -r '.[].id' < "$SNAP/${repo}__rulesets-list.json"); do
    gh api "repos/$ORG/$repo/rulesets/$id" > "$SNAP/${repo}__${id}.json"
  done
done
echo "Snapshot: $SNAP"
```

## 2. Bypass actors — additive, reversible

[`scripts/fix-ruleset-bypass.sh`](../scripts/fix-ruleset-bypass.sh) normalizes
bypass actors on **every** default-branch ruleset (including legacy ones), adding
`OrganizationAdmin` + the dependabot app, both `bypass_mode: always`, while
preserving any existing actors. Already-compliant rulesets are skipped.

```bash
# Preview ready-to-PUT payloads (writes to a temp dir, no mutation):
./scripts/fix-ruleset-bypass.sh --all --dry-run
# Apply:
./scripts/fix-ruleset-bypass.sh --all
# Single repo:
./scripts/fix-ruleset-bypass.sh <repo>
```

> `apply-rulesets.sh` full-replaces `pr-quality` / `code-quality` from the codified
> `standards/rulesets/*.json` (which carry the two canonical bypass actors);
> `fix-ruleset-bypass.sh` is the least-destructive, any-ruleset complement used to
> remediate audit findings.

## 3. Legacy rulesets — migrate checks first, THEN delete

A legacy ruleset is safe to delete only when `check_legacy_rulesets()` reports an
**empty migration delta** — i.e. every required status check it carries is also
required by a sanctioned ruleset. If it carries a unique check, migrate that
check into `code-quality` **before** deleting, or deletion silently drops a merge
gate.

### 3a. Migrate a missing check into `code-quality`

> Once `code-quality` is an org ruleset, do **not** edit it per repo. Declare the check
> (with its `integration_id`) in the repo's `.github/required-checks.json` and run
> `apply-rulesets.sh <repo> code-quality`: it lands in the repo's `repo-required-checks`
> add-on, which the guard in 3b includes. The manual `PUT` below applies only while a
> repo-level `code-quality` copy still exists. `gh api repos/$ORG/$repo/rulesets`
> includes the org rulesets that apply (`includes_parents` defaults to `true`), so
> during the overlap it lists two `code-quality` entries. Use
> `?includes_parents=false` and `source_type == "Repository"` to address the repo copy.

Rebuild the `PUT` body from the live `GET`. Required-check entries are bare
`{"context":"..."}` — do **not** add an `integration_id` field; the API rejects
it with `422 Invalid request`.

```bash
repo=<repo>; new_check="coverage"   # example
cqid=$(gh api "repos/$ORG/$repo/rulesets?includes_parents=false" --jq '.[]|select(.name=="code-quality" and .source_type=="Repository")|.id')
gh api "repos/$ORG/$repo/rulesets/$cqid" | jq --arg c "$new_check" '{
  name, target, enforcement, conditions, bypass_actors,
  rules: (.rules | map(
    if .type=="required_status_checks" then
      .parameters.required_status_checks |= (
        if (map(.context)|index($c))==null then . + [{"context":$c}] else . end)
    else . end))
}' | gh api -X PUT "repos/$ORG/$repo/rulesets/$cqid" --input -
```

### 3b. Delete a legacy ruleset, guarded by a final empty-delta re-check

The replacement coverage is what GitHub enforces on the default branch right now
(`rules/branches/<default>`: branch conditions and enforcement already applied),
from every org ruleset and the sanctioned repo rulesets, as in the audit. An
app-pinned legacy check is covered only by the same context from the same app.

```bash
repo=<repo>; lname=<protect-branches|main>
list=$(gh api --paginate "repos/$ORG/$repo/rulesets" | jq -s 'add')   # org rulesets included
lid=$(jq -r --arg n "$lname" '.[]|select(.name==$n and .source_type=="Repository")|.id' <<< "$list")
: "${lid:?no repo-level ruleset named $lname}"
keep=$(jq -c '[.[]|select(.source_type=="Organization" or (.name|IN("pr-quality","code-quality","nosonar-marker-gate","duplicate-decl-gate","repo-required-checks")))|.id]' <<< "$list")
branch=$(gh api "repos/$ORG/$repo" --jq .default_branch | jq -Rr @uri)
sanctioned=$(gh api --paginate "repos/$ORG/$repo/rules/branches/$branch" | jq -rs --argjson keep "$keep" '
  add // [] | .[] | select(.type=="required_status_checks" and (.ruleset_id|IN($keep[])))
  | .parameters.required_status_checks[] | "\(.context)\t\(.integration_id // "")"')
uncovered=""
while IFS=$'\t' read -r c app; do
  [ -z "$c" ] && continue
  if [ -n "$app" ]; then grep -qxF "$c"$'\t'"$app" <<< "$sanctioned" && continue
  else awk -F'\t' -v k="$c" '$1==k{f=1} END{exit !f}' <<< "$sanctioned" && continue; fi
  uncovered+="$c${app:+ (app $app)}; "
done < <(gh api "repos/$ORG/$repo/rulesets/$lid" --jq '.rules[]?|select(.type=="required_status_checks")|.parameters.required_status_checks[]?|"\(.context)\t\(.integration_id // "")"')
[ -n "$uncovered" ] && echo "ABORT — would drop: $uncovered" || gh api -X DELETE "repos/$ORG/$repo/rulesets/$lid"
```

## 4. Verify

```bash
# Re-run the audit; expect zero findings in the `rulesets` category.
DRY_RUN=true CREATE_ISSUES=false bash scripts/compliance-audit.sh
```

## 5. Rollback (if needed)

```bash
# Restore an updated ruleset from its snapshot:
gh api -X PUT "repos/$ORG/<repo>/rulesets/<id>" --input "$SNAP/<repo>__<id>.json"

# Recreate a deleted ruleset (strip server-only fields first):
jq '{name,target,enforcement,conditions,rules,bypass_actors}' "$SNAP/<repo>__<id>.json" \
  | gh api -X POST "repos/$ORG/<repo>/rulesets" --input -
```

---

## 6. Merging `standards-sync` PRs through protection (no `--admin`)

Standards-sync / dev-lead remediation PRs hit a **structural reviewer deadlock**
under `pr-quality` — the ruleset requires a code-owner approval **plus**
`require_last_push_approval` **plus** not-own-PR, but CODEOWNERS is
`* @combsmith/org-leads` = `{don-petry, donpetry-bot}`. On these PRs the
author is one org-lead (cannot self-approve) and the last pusher is the other
(its own approval is disqualified by last-push-approval), so **both** code-owners
are disqualified and the only historical path was an org-admin `--admin` bypass.
That is why the automation could not merge its own remediation across the
2026-07-21 rollout.

**Resolution — approve as the distinct code-owner, then native auto-merge.**
[`scripts/automerge-standards-sync.sh`](../scripts/automerge-standards-sync.sh)
resolves the deadlock **through** branch protection, never around it:

1. **Distinct review identity.** It approves as the org-leads code-owner that is
   **neither the author nor the last pusher**. That single approval legitimately
   satisfies `require_code_owner_review` + `require_last_push_approval` +
   not-own-PR. The approval is posted with `APPROVER_TOKEN` (the approver's own
   PAT) so the review is attributable to that identity — auditable.
2. **Native auto-merge.** It then runs `gh pr merge --auto --squash`, so **GitHub**
   merges the PR once the **required status checks are green**. The merge passes
   the full ruleset (all required checks + the now-satisfied approval); the
   required-status-check gates are never weakened and `--admin` is never used.

```bash
# One PR (approver's token supplies the distinct identity):
GH_TOKEN=<repo-scope> APPROVER_TOKEN=<approver-pat> \
  bash scripts/automerge-standards-sync.sh --repo combsmith/<repo> --pr <n>

# Sweep every open standards-sync PR in a repo (incl. the SKIP_REPOS meta-repos):
GH_TOKEN=<repo-scope> APPROVER_TOKEN=<approver-pat> \
  bash scripts/automerge-standards-sync.sh --repo combsmith/.github-private

# Preview only — no approval, no auto-merge, no mutation:
bash scripts/automerge-standards-sync.sh --repo combsmith/<repo> --pr <n> --dry-run
```

Eligibility is gated to a **trusted source**: the PR must carry the
`standards-sync` label, its head branch must be a `standards-sync/` branch, and
its author must be in `TRUSTED_AUTHORS` (default = `ORG_LEADS_MEMBERS`). Those
only say who opened the PR, so the script also verifies the **current head**
before approving ([#1386](https://github.com/combsmith/.github/issues/1386)):
every commit is authored and committed by the PR author (a verified GitHub
"Update branch" merge by that author is allowed), every push GitHub recorded for
the head branch was made by the PR author, and every changed path is a
`.github/workflows/<w>` stub listed in `DEPLOYABLE_WORKFLOWS` of
`deploy-standard-workflows.sh` (added or modified only). The approval is posted
against that verified head SHA, and auto-merge is enabled with
`--match-head-commit` only after re-checking the head has not moved. Anything
else is skipped untouched, with the reason logged. Every run emits an `AUDIT
pr=… approver=… merge=native-auto-merge admin=none` line (live runs also record
`head=<sha>`).

> **Genuine deadlock (author + last-pusher consume every code-owner).** With only
> `{don-petry, donpetry-bot}` as code-owners, a PR whose author is one and whose
> last pusher is the other leaves **no** distinct approver. The script refuses to
> proceed (non-zero, no `--admin`) and prints the remediation: give the PR a
> **single push identity** (author == last pusher, freeing the other owner) or add
> a **distinct org-leads code-owner** (a third machine user in the team — see the
> [CODEOWNERS Standard](codeowners-standard.md#required-setup-for-new-bots)) and
> pass it via `--approver-login`.

---

## Reference: 2026-06-10 fleet remediation

First full application of this runbook. Re-audit afterward reported **zero
ruleset findings** across all 8 repos.

- **Bypass actors normalized** on every default-branch ruleset (`OrganizationAdmin`
  and dependabot app, both `always`). `.github-private` was already compliant.
- **Legacy rulesets retired:** `.github/protect-branches`,
  `bmad-bgreat-suite/protect-branches`, `TalkTerm/main`, and
  `google-app-scripts/protect-branches` (after migrating its `coverage` check
  into `code-quality`).

### Known follow-up

`.github/pr-quality` non-canonically carries required status checks (Lint,
ShellCheck, Agent Security Scan). Deleting `.github/protect-branches` was safe
because those checks survive in `pr-quality` — but running `apply-rulesets.sh`
against `.github` would replace `pr-quality` with the canonical (no-checks)
version while `.github/code-quality` lacks ShellCheck / Agent Security Scan.
Reconcile `.github/code-quality`'s check set before canonicalizing
`.github/pr-quality`.
