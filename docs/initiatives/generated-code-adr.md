# ADR: Generated code is reproducible, listed in a manifest and checked by regenerating it

- **Status:** Proposed
- **Date:** 2027-01-01
- **Issue:** [#1886](https://github.com/combsmith/.github/issues/1886), part of
  [#1877](https://github.com/combsmith/.github/issues/1877)
- **Scope:** every `combsmith` repository that holds generated files
- **Standard:** [`standards/generated-code.md`](../../standards/generated-code.md)

**Verdict:** generated files are committed by default, listed in one manifest for each repo, and proved true by a CI check that deletes
them, generates them again and compares.

## Context

We plan three generators: a story's acceptance criteria from a domain model (#1877), and TypeSpec from a model and OpenAPI
from TypeSpec ([#1889](https://github.com/combsmith/.github/issues/1889)). GraphQL may follow. No rule said how to mark
generated files, where to keep them or how to notice that one is stale or edited by hand.

### What exists today

Read from the default branches on 2027-01-01, by file name and code search, so a generator that leaves no mark may be missing.

| Where | What | Against the new standard |
|---|---|---|
| `organizerbot`, tool READMEs | Settings tables between markers, written from `tools.json`. A Jest test fails when one is stale. | Closest to it. Needs the manifest, and its markers name no version and do not say DO NOT EDIT. |
| `cloudalbumsync`, `tests/fixtures/immich_api/` and `photos_schemas/` | JSON made by scripts from outside sources. Marked `linguist-generated`, and the README records each source. | Does not comply. No manifest. CI checks the contents but does not regenerate, because the sources are not in the repo. |
| `.github-private`, `.github/workflows/*.lock.yml` | `.gitattributes` marks them generated with `merge=ours`. The one match, `ci-failure-analyst.lock.yml`, now reads as a hand-written caller stub. | Does not comply. Changes to a hand-written workflow are hidden in diffs, and the merge driver keeps one side wherever a clone defines it. |
| `markets`, `ci.yml` | `gqlgen validate` and `graphql-codegen --check`, ready for a backend that is not built yet. | Would not comply. gqlgen has no `validate` command: see below. |
| `broodly` | `gqlgen.yml` and `sqlc.yaml`, with no output yet. `AGENTS.md` says never to edit the generated types. | Nothing to check yet. Needs the manifest and the check before the first output. |
| `cloudalbumsync`, `ledgercomb` and others | `requirements` files compiled with hashes by uv | Out of scope: lockfiles. |
| `.github-private` `frameworks/`, `_bmad/` folders, workflow stubs, the `.gitignore` baseline | Copies and installer output | Out of scope: copies. |
| `.github-private`, `consumer-manifest.json` | A sorted list of which repos use which workflow | Out of scope: a snapshot of GitHub's state. |

The `Code generated ... DO NOT EDIT.` line appeared in no repo.

### What we tried

- **gqlgen 0.17.98:** deleting `generated.go` and `models_gen.go` and generating again gave the same bytes.
- **`gqlgen validate`:** the [command list](https://github.com/99designs/gqlgen/blob/v0.17.49/main.go) has `generate`, `init`
  and `version`, in the release `markets` pins and in the newest. With 0.17.98 an unknown word runs `generate`: it
  overwrote a hand edit and exited 0. As a CI step it reports success on a stale file.
- **`@typespec/openapi3` 1.19.0:** two runs gave the same bytes. The YAML it writes has no header.

## Decision

1. **Generated means reproducible.** Delete it, run the command, get the same bytes. Lockfiles, copies, scaffolding and code
   an AI agent writes fail that test and keep their own rules.
2. **A manifest is the record; the header is for people.** Established generators write their own headers or none, and
   JSON has no comments. One file that lists outputs, sources and pins works for all of them.
3. **Our own header follows the Go convention,** since
   [Go tools recognise it](https://pkg.go.dev/cmd/go#hdr-Generate_Go_files_by_processing_source). It adds the source, version and command.
4. **No source hash.** Regenerating proves more: a hash does not show a hand edit or a changed generator.
5. **Committed by default.** People, agents and scanners read what ships. The cost is larger diffs and more conflicts.
   Files that only the build reads may be built instead.
6. **The drift check deletes first.** Comparing after a plain run misses orphans.
7. **Gates are relaxed only behind a required drift check,** and never for security scans or business rules.
8. **No AI in the generating step.** Its output cannot be checked by running it again.
9. **Established generators first.** TypeSpec to OpenAPI uses
   [`@typespec/openapi3`](https://typespec.io/docs/emitters/openapi3/reference/emitter/). Acceptance criteria and
   TypeSpec from a model need our own, because the model language is ours. GraphQL waits for the trial in #1889:
   [`@typespec/graphql`](https://github.com/microsoft/typespec/blob/main/packages/graphql/package.json) is at 0.6.0.

### What this replaces

The event-driven services record (`event-driven-services-adr.md`, in
[#1878](https://github.com/combsmith/.github/pull/1878), not merged yet) says: "We do not build an event store product, a
schema registry or a code generator." When both are accepted, this record replaces that line as far as the code generator
goes. The event store product and the schema registry stay excluded.

Its standard also says "The language does not generate code. Agents write the slice from the model". That still holds for
a slice's domain code. The generators planned here write contracts and acceptance criteria, not business logic.

## Options not taken

| Option | Why not |
|---|---|
| Header only, no manifest | Fails for JSON and for TypeSpec's OpenAPI output, and cannot list a missing file |
| `linguist-generated` as the record | It [changes how GitHub shows a file](https://github.com/github-linguist/linguist/blob/main/docs/overrides.md#generated-code). It names no source or command |
| Build everything, commit nothing | Contract changes would not show in review, and every reader would need the toolchain |
| A bot that regenerates and pushes | It needs write access while running code from a pull request |
| `merge=ours` for generated files | It keeps one side without regenerating, and [a custom driver lives in each clone's git configuration](https://git-scm.com/docs/gitattributes#_defining_a_custom_merge_driver), not in the repo |

## Consequences

- A pull request that changes a source is larger, because it carries the output.
- A Dependabot bump of a generator cannot merge by itself when the output changes. Someone regenerates first.
- Two branches that change one source conflict in the output. Regenerating resolves it.
- A generator that needs its old output, or a service we cannot pin, cannot be used.
- Until the shared check exists, each repo writes its own step, and nobody checks the manifest's shape by script.

## Next steps

1. **Shared drift check.** A JSON Schema for the manifest, a tested script that does the four steps in the standard, a reusable
   workflow and a caller template. It ignores markers inside Markdown code blocks, so that documents such as the standard
   can show them. It should run the command with the network off; how to do that on GitHub's runners is not tried yet.
   Needed before the first planned generator ships.
2. **Make it required** only in repos that have a manifest, through `.github/required-checks.json`. A check that never
   reports would block every merge.
3. **Fix what does not comply,** one issue for each repo: the `.gitattributes` line in `.github-private`, the
   `gqlgen validate` step in `markets`, the manifest in `organizerbot`, and in `cloudalbumsync` a recorded SHA-256 for each
   source and a check that regenerates.
