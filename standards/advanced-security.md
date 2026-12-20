# GitHub Advanced Security (GHAS) Standard

How GitHub Advanced Security is **enabled org-wide** across `combsmith`,
what it costs, and how to **verify it is actually enforcing** (not just toggled
on in the UI).

This standard covers the *enablement and verification* layer. The detailed
secret-scanning enforcement requirements — custom patterns, local hooks, CI
secret-scan job, and incident response — live in
[`push-protection.md`](push-protection.md). The per-repo settings flags live in
[`github-settings.md`](github-settings.md#security--analysis).

---

## Scope

Applies to **every repository** in `combsmith`, current and future,
regardless of visibility. The org is on the **GitHub Free plan** and all repos
are currently **public**, so GHAS features are free here (see
[Licensing & billing](#licensing--billing)).

---

## Enablement Mechanism — Code Security Configurations

GHAS is enabled org-wide through a **Code Security Configuration**, *not* by
toggling the legacy per-repo `security_and_analysis` flags one repo at a time
and *not* via the deprecated `POST /orgs/{org}/{security_product}/{enablement}`
(`enable_all`) endpoint.

The org standard is the **Org Custom Config** code security configuration
(`target_type: organization`, currently **id 280881**), which enables the same
full suite as the built-in "GitHub recommended" global configuration plus
`code_scanning_options.allow_advanced: true` (see
[CodeQL advanced-setup repos](#codeql-advanced-setup-repos)). Always resolve the
current id by name rather than hardcoding it:

```bash
# Resolve the "Org Custom Config" configuration id
gh api orgs/combsmith/code-security/configurations \
  -q '.[] | select(.name=="Org Custom Config") | .id'
```

Two actions make it the org standard:

```bash
CONFIG_ID=$(gh api orgs/combsmith/code-security/configurations \
  -q '.[] | select(.name=="Org Custom Config") | .id')

# 1. Attach the configuration to ALL existing repositories (async)
gh api --method POST \
  "orgs/combsmith/code-security/configurations/${CONFIG_ID}/attach" \
  -f scope=all

# 2. Make it the default for ALL new repositories
gh api --method PUT \
  "orgs/combsmith/code-security/configurations/${CONFIG_ID}/defaults" \
  -f default_for_new_repos=all
```

The `attach` call is **asynchronous** — repos move to `enforced` over the
following seconds/minutes. Confirm with the
[verification steps](#verification--proving-it-actually-works) below; do not
assume completion from a `200`/`{}` response.

---

## What the Configuration Enables

The Org Custom Config turns on the full GHAS suite:

| Product | Field in configuration | Standard value |
|---------|------------------------|----------------|
| Code scanning (CodeQL default setup) | `code_scanning_default_setup` | `enabled` |
| Secret scanning | `secret_scanning` | `enabled` |
| Secret scanning push protection | `secret_scanning_push_protection` | `enabled` |
| Secret scanning non-provider patterns | `secret_scanning_non_provider_patterns` | `enabled` |
| Secret scanning validity checks | `secret_scanning_validity_checks` | `enabled` |
| Dependency graph | `dependency_graph` | `enabled` |
| Dependabot alerts | `dependabot_alerts` | `enabled` |
| Private vulnerability reporting | `private_vulnerability_reporting` | `enabled` |
| Enforcement | `enforcement` | `enforced` |

Code scanning default setup auto-detects supported languages per repo
(`actions`, `javascript-typescript`, `python`, `go`, etc.). Repos with no
CodeQL-supported language still receive `actions` scanning.

The configuration keeps `code_scanning_default_setup: enabled`. This is a
standing decision, not a rollout stopgap (maintainer decision of 2026-12-16,
issue #1774; all rings are cut over: #1752, #1762, #1769). The CodeQL standard
is the `codeql.yml` stub with default setup switched off per repo
([ci-standards.md §2](ci-standards.md#2-codeql-analysis-org-reusable-workflow), #1690).
`allow_advanced: true` (below) lets that per-repo switch stick, and the org
rulesets keep the advanced-setup repos on advanced setup. See
[Coexisting with the enforced configuration](#codeql-advanced-setup-repos).

---

## CodeQL advanced-setup repos

The CodeQL standard is **advanced setup** through the org reusable workflow, not
default setup ([ci-standards.md §2](ci-standards.md#2-codeql-analysis-org-reusable-workflow), #1690).
It is rolled out in rings. The repos cut over so far are listed in
`CODEQL_ADVANCED_EXCEPTIONS` in
[`scripts/lib/codeql-advanced.sh`](../scripts/lib/codeql-advanced.sh):

- the merge-queue meta-repos (`.github`, `.github-private`), which keep an
  inline `codeql.yml`;
- every other cut-over repo, which runs the org-standard stub
  [`standards/workflows/codeql.yml`](workflows/codeql.yml) (#1696). The stub
  analyzes with `security-extended` and installs the first-party exception to
  `actions/unpinned-tag`, a CodeQL model pack kept in git
  ([ADR](../docs/initiatives/codeql-first-party-pin-exception-adr.md)). Without
  it, every org caller stub raises a medium alert, and the `code_scanning` rule
  blocks every pull request that adds or changes a stub.

**Coexisting with the enforced configuration.** GitHub rejects an
advanced-setup upload while default setup is on. There is **no separate
code-security configuration** for the listed repos: they stay on the org's
default configuration (the one `orgs/combsmith/code-security/configurations/defaults`
returns for new repos), which is attached `enforced` with
`code_scanning_default_setup: enabled` **and**
`code_scanning_options.allow_advanced: true`. Because it allows advanced setup,
a per-repo switch of default setup to `not-configured` sticks, and that switch
is all a listed repo needs. A configuration without `allow_advanced` does not
let default setup stay off, so a listed repo must never be moved to one.

**Decision: default setup stays on in the org configuration (#1774).** Org
Custom Config (id 280881, the default for new repos, attached `enforced` with
`allow_advanced: true`) keeps `code_scanning_default_setup: enabled`. The org
rulesets, not the configuration, keep the advanced-setup repos on advanced
setup. There is no drift-check workflow. This answers the open question in the
[#1747 ADR](../docs/initiatives/codeql-reusable-default-adr.md).

- **Coverage.** Default setup is the only CodeQL scanning for the
  `software-factory*` repos. New repos are scanned from creation until
  bootstrap switches default setup off (#1701).
- **Fail-closed enforcement.** If default setup comes back on in a stub repo
  (for example after Org Custom Config is re-applied or re-attached
  org-wide), GitHub rejects the stub's SARIF upload, and the required
  `CodeQL / CodeQL` check from the `code-quality-codeql-reusable` ruleset
  turns red. Merges block until default setup is switched off again. The
  `code-quality` ruleset's `code_scanning` rule (CodeQL results required;
  medium-or-higher alerts block) covers the other in-scope repos.

> **Operator note — after re-applying or re-attaching Org Custom Config
> org-wide:** re-run the per-repo `not-configured` switch below (steps 1–3) for
> every repo in `CODEQL_ADVANCED_EXCEPTIONS` **and** every repo whose
> registration PR is still open (bootstrap switches default setup off before
> that PR merges, so a pending repo is not yet in the list), and confirm each
> reports `not-configured`. Until that is done, `CodeQL / CodeQL` fails and
> blocks merges in the stub repos.

Per listed repo (needs repo admin):

```bash
# 1. Verify the attached configuration allows advanced setup (must print true).
gh api repos/combsmith/<repo>/code-security-configuration \
  -q '.configuration.code_scanning_options.allow_advanced'

# 2. Switch default setup off.
gh api -X PATCH repos/combsmith/<repo>/code-scanning/default-setup -f state=not-configured

# 3. Confirm default setup is off before the codeql.yml stub lands
#    (the PATCH is asynchronous; re-check until it reports not-configured).
gh api repos/combsmith/<repo>/code-scanning/default-setup -q '.state'   # not-configured
```

If step 1 does not print `true`, stop: an org owner must attach a configuration
that allows advanced setup (the org default does) before step 2.

A new repo created from `repo-template` gets this done by
`scripts/bootstrap-new-repo.sh`, which opens the PR that lists the repo, then
runs the three steps above and fails visibly if step 1 or step 3 does not pass
(#1701,
[new-repo-validation.md](../docs/bootstrap/new-repo-validation.md#codeql-the-stub-is-the-only-path-1701-1795)).
The compliance audit flags a listed repo whose attached configuration does not
allow advanced setup (`codeql-advanced-config-disallows-advanced`) and a listed
repo with default setup on (`codeql-default-setup-conflicts-advanced`). Any
unlisted repo is pending: `codeql-stub-missing` (an error — a repo on default
setup alone cannot merge, #1795), `codeql-default-setup-enabled` or
`codeql-stub-unlisted`. There is no opt-down to default setup
([ci-standards.md § What enforces the standard](ci-standards.md#what-enforces-the-standard)).

The cutover order (list the repo, cut the channel tag, disable default setup,
merge the stub) is in
[ci-standards.md § Cut-over repos](ci-standards.md#2-codeql-analysis-org-reusable-workflow).

---

## Licensing & billing

GHAS billing is **visibility-gated**, not plan-gated:

- **Public repos** — every GHAS feature (code scanning, secret scanning, push
  protection, Dependabot) is **free**, including on the Free plan. No seat, no
  purchase, no metering.
- **Private / internal repos** — code scanning and secret scanning require a
  **GitHub Advanced Security** (or standalone **Code Security** / **Secret
  Protection**) license seat active in org/enterprise billing. Without it, the
  repo-level toggle exists but the backend will not activate.

> **Consequence for this org:** because all repos are public, there is no
> billing gate and nothing to purchase. If a **private** repo is ever added,
> GHAS on that repo will require a license seat — that is the one scenario
> where a "toggle is on but nothing happens" symptom is genuinely a billing
> gate rather than propagation lag or an ineligible pattern.

---

## Verification — proving it actually works

A green toggle is not proof. Verify at four levels; the last one is the only
true end-to-end test of push-protection enforcement.

### 1. Configuration attachment status

All repos should report `enforced`:

```bash
gh api orgs/combsmith/code-security/configurations/${CONFIG_ID}/repositories \
  --paginate -q '.[] | "\(.status)\t\(.repository.name)"'
```

### 2. Per-repo settings flags

```bash
gh api repos/combsmith/<repo> \
  -q '.security_and_analysis | "secret_scanning=\(.secret_scanning.status) push_protection=\(.secret_scanning_push_protection.status)"'
```

### 3. Backend liveness (secret scanning)

The data-plane alerts endpoint returns `200` when the secret-scanning backend
is **active**, `404` when it is not provisioned, and `403` when it is
license-gated. A `200` proves the product is serving — something a gated or
unpurchased product cannot do:

```bash
gh api -i "repos/combsmith/<repo>/secret-scanning/alerts?per_page=1" | head -1
```

### 4. Push-protection live-fire test (canary)

The only way to confirm push protection actually **blocks** is to attempt to
push a real-format (but fake) secret on a throwaway branch:

```bash
# Use a PUSH-PROTECTION-ELIGIBLE pattern (see the gotcha below). A fake Stripe
# live key is regex-detected with no checksum, so a random value triggers it.
STRIPE="sk_live_$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c24)"
git checkout -b test/pp-canary
printf 'FAKE test value: stripe_live_key = %s\n' "$STRIPE" > CANARY_DELETE_ME.txt
git add CANARY_DELETE_ME.txt && git commit -m "test: pp canary"
git push -u origin test/pp-canary   # expect: GH013 push protection rejection, exit 1
```

A working configuration rejects the push with `GH013 → GITHUB PUSH PROTECTION →
Push cannot contain secrets`, naming the detected pattern. Because the push is
rejected, **nothing lands** — no remote branch, no alert.

**Cleanup** (always run, regardless of outcome):

```bash
git checkout main && git branch -D test/pp-canary
# If the push was NOT blocked (it landed), delete the remote branch and resolve
# the resulting alert as test data:
git push origin --delete test/pp-canary 2>/dev/null || true
for n in $(gh api "repos/combsmith/<repo>/secret-scanning/alerts?state=open" -q '.[].number'); do
  gh api --method PATCH "repos/combsmith/<repo>/secret-scanning/alerts/$n" \
    -f state=resolved -f resolution=used_in_tests
done
```

---

## Critical gotcha — not every detected pattern is push-protection-eligible

GitHub secret scanning detects **far more** pattern types than push protection
will **block**. A pattern can raise an *alert* (detect-only) while never
blocking a push. Testing push protection with a detect-only pattern produces a
**false negative**: the push succeeds and an alert appears, which looks exactly
like "push protection is broken" when it is working perfectly.

Confirmed example in this org: **Google API keys (`google_api_key`)** are
**detect-only — NOT push-protection-eligible**. Canary pushes with a fake
Google API key are *never* blocked and *always* generate an alert. Do not use
Google API keys to test push protection.

Use a pattern with push-protection support **and** no checksum/validation
gating (so a fabricated value is still detected). Verify support in
[GitHub's supported-patterns table](https://docs.github.com/en/code-security/secret-scanning/introduction/supported-secret-scanning-patterns)
(the "Push protection" column). Good fabricable canaries:

| Pattern | Why it works as a fake canary |
|---------|-------------------------------|
| **Stripe live key** (`sk_live_…`) | Push-protection-supported, regex-detected, no checksum — recommended |
| **OpenAI API key** (`sk-…`) | Push-protection-supported, regex-detected, no checksum |
| **AWS key pair** (`AKIA…` + 40-char secret) | Push-protection-supported; supply the *pair*, an access-key id alone may not block |

Avoid for canary testing:

- **GitHub PAT** (`ghp_…`) — push-protection-supported but **checksum-validated**,
  so a random fake is not detected.
- **Google API key**, and any other **detect-only** pattern — alerts but never
  blocks.

---

## Compliance audit checks

The weekly audit MUST confirm, for every repo:

1. The Org Custom Config is attached with status `enforced`
   (verification step 1). A repo in `scripts/lib/codeql-advanced.sh` has no
   separate configuration; its attached configuration must allow advanced setup
   (`code_scanning_options.allow_advanced`, audit finding
   `codeql-advanced-config-disallows-advanced`;
   [CodeQL advanced-setup repos](#codeql-advanced-setup-repos)).
2. `secret_scanning` and `secret_scanning_push_protection` are `enabled`
   (verification step 2).
3. The secret-scanning alerts endpoint returns `200` (verification step 3).
4. Code scanning default setup state is `configured`:

   ```bash
   gh api repos/combsmith/<repo>/code-scanning/default-setup -q '.state'
   ```

   For a repo in `scripts/lib/codeql-advanced.sh` it is the reverse: default
   setup is **off** (`codeql-default-setup-conflicts-advanced`), a
   `.github/workflows/codeql.yml` is present (`codeql-advanced-workflow-missing`),
   and on a stub consumer that file is the org stub at the repo's `codeql` ring
   channel (`non-stub-codeql.yml`, with its surfaces drift-checked). The stub
   reads its config and the first-party model pack from the channel it pins, so
   checking the pin also checks the config.

5. The default branch carries a `code_scanning` rule for CodeQL at security
   alerts `medium_or_higher` and alerts `errors`, or stricter
   ([github-settings.md § Code scanning merge protection](github-settings.md#code-scanning-merge-protection-all-repositories)).

A periodic **push-protection live-fire test** (verification step 4) SHOULD be
run after any change to the org configuration, using a push-protection-eligible
canary, to catch enforcement regressions that the settings flags alone cannot
reveal.

---

## Related Standards

- [`push-protection.md`](push-protection.md) — secret-scanning enforcement,
  custom patterns, local hooks, CI secret-scan job, incident response.
- [`github-settings.md`](github-settings.md#security--analysis) — per-repo
  `security_and_analysis` settings and the apply/audit scripts.
- [`dependabot-policy.md`](dependabot-policy.md) — Dependabot configuration and
  auto-merge policy.
