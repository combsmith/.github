# What lives where — `.github` vs `.github-private`

> Moved from [`AGENTS.md`](../../AGENTS.md) → *Organization Standards → What lives where* word for word (#1737).
> Read this before adding a standard, ruleset or org-wide script, to decide whether it belongs in `.github` or `.github-private`.
> "The table above" is the standards table in [`AGENTS.md` → Organization Standards](../../AGENTS.md#organization-standards).

Org-wide **standards and compliance policy are owned by `combsmith/.github`**
(this repo): everything in the table above, **plus the codified compliance
rulesets**, such as `code-quality` and `pr-quality`. `scripts/apply-rulesets.sh --org`
applies each one once as an organization ruleset that targets the repos it covers. No
per-repo copies are kept. The only repo-level ruleset it manages is the
`repo-required-checks` add-on built from a repo's `.github/required-checks.json`. The
canonical home for the ruleset JSONs is `standards/rulesets/`.

**`combsmith/.github-private` is scoped to agents, skills, and their reusable
workflows/assets.** It must **not** be the source of truth for org-wide policy.
No rulesets should be defined there; all rulesets are owned by `.github/standards/rulesets/`.

**Rule of thumb:** all standards and rulesets belong in `.github/standards/`, whether
they apply fleet-wide (like `pr-quality` and `code-quality`) or are targeted to specific
repos (like `release-channel-tags` for meta-repos). When in doubt, put it in `.github`
and have `.github-private` **consume** it — the way repo-seeding tooling fetches
`standards/workflows/` from `.github`. Do **not** add new org-wide standards or rulesets
to `.github-private`.

**`seed-repo-template.sh` has one home: `combsmith/.github-private`.** That script writes
the baseline scaffold into `combsmith/repo-template` and opens the seed PR. It reads this
repo's `standards/` at a pinned ref, so it is a consumer of the standards, not a standard. This
repo's `scripts/emit-standard-file.sh` is a different tool: it only prints one standard file (the
`.gitignore` baseline, or a workflow stub verbatim) from a local checkout. The two used to share a
name and were mistaken for diverged copies (`combsmith/.github-private#1927`). Do not add a
`seed-repo-template.sh` here; `tests/test_seed_repo_template_single_home.bats` fails if one
reappears.

> **Known exception being remediated:** `code-quality.json` and `pr-quality.json`
> currently live in `.github-private/.github/rulesets/` (added ad-hoc under
> compliance fix #60, before this boundary was documented) and are being relocated
> to `standards/rulesets/` — see
> [combsmith/.github#575](https://github.com/combsmith/.github/issues/575).
> Treat `.github` as the intended canonical home; do not extend the `.github-private`
> copies.
