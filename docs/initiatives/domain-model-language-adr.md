# ADR: The domain model language writes rules as typed trees in YAML

- **Status:** Proposed (2026-12-31). The Maintainer asked for the language; merging this record accepts the detail.
- **Date:** 2026-12-31
- **Issue:** [#1877](https://github.com/combsmith/.github/issues/1877)
- **Extends:** decision 4 of the event-driven services record, proposed in
  [#1878](https://github.com/combsmith/.github/pull/1878).
- **Reference:** [`standards/domain-model-language.md`](../../standards/domain-model-language.md)

**Verdict:** we define our own small language, version 1.0. A model is plain YAML checked by a JSON Schema and a
validator. A business rule is a tree of typed operators, never a string and never prose. Given/when/then cases are
examples that the validator runs against the rules.

## Context

The event-driven services standard asks for a checked language for event models. Its first draft said the language
holds "no expressions, conditions" and that a business rule is written as cases. The Maintainer replaced that: rules,
invariants, enums and state transitions are declared formally and checked deterministically; prose is allowed for
description only; and the schema must be generic, with a sample domain to prove it.

## Decision

1. **Our own language, in YAML.** The exact form is in the schema,
   `standards/domain-model/v1/domain-model.schema.json`, and the validator, `scripts/domain_model/`.
2. **Rules are structured trees.** `{ lte: [{ ref: state.price }, { decimal: "500.00" }] }`, one operator per mapping.
3. **Two layers.** JSON Schema (draft 2020-12, unknown fields rejected) checks structure. The validator checks meaning:
   names, types, state machines, sources, and every case.
4. **Rules are total and typed.** No functions, loops, recursion or division. Decimals are exact. Time is a field,
   never "now".
5. **Cases are checked, not trusted.** The rules decide a case's outcome. A case that expects another outcome fails.
6. **Strict YAML.** Only the part of YAML that all parsers read the same way. No key of the language is `on`, `no`
   or another word that YAML 1.1 reads as a boolean.
7. **Generic and prose-free by test.** Tests fail if a sample's vocabulary enters the schema or validator, or if a
   `description` changes a result.

Limits: the validator does not prove that invariants hold in every reachable state, or that guards never overlap. The
reference lists what is not checked.

## Why a tree and not an expression string

The candidates were a tree in YAML and a small infix string with its own parser. Only the tree was built.

| | Tree in YAML | Expression string |
|---|---|---|
| Prose in place of a rule | Impossible by structure: a string where a rule goes is a schema error | Rejected only when the parser fails on it |
| Code we own | A type checker and an evaluator | The same, plus a lexer, a parser, precedence rules and error recovery |
| Where an error points | The YAML path of the operand | A character offset inside a string |
| Literals | Typed by their key, so `"0.25"` is a decimal and never a float | Need their own lexical rules |
| Writing by agents | The schema guides and checks each node | Free text; quoting clashes with YAML's `:`, `#`, `>`, `*` and `&` |
| Reading in review | Wordy; long arithmetic nests deeply | Compact and familiar |
| Diffs | One operand per line | The whole line changes |

The string wins only on compactness. The tree wins on the requirement that matters most here: a rule that exists only
as text cannot be written. A later minor version could add a string form that parses to the same tree; the reverse
move would break every model.

## Alternatives

- **Reuse an existing language whole.** None meets the requirements. Context Mapper and Sculptor model aggregates
  but have no checked rules or cases and are not YAML. Lemma, CEL, Cedar and DMN express rules but have no aggregates,
  events, state machines or slices. Alloy, TLA+ and Quint check more than we do, but they are specification languages
  that the people and agents writing stories here would not read.
- **Embed CEL for rules.** The strongest reuse candidate: typed, terminating, with maintained parsers. Left out
  because a rule would again be a string, and the validator would depend on a CEL implementation with float and
  dynamic types to switch off. Worth revisiting if the tree proves too wordy in the pilot.
- **Cases as the only definition of a rule,** as first drafted. Rejected by the Maintainer: examples cannot be checked
  for completeness and leave agents to guess the rule between them.
- **Generate code from the model.** Out of scope, as the services record says.

## Prior art

Ideas only. No code, grammar or text was copied. Licences were read at the source on 2026-12-31.

| Source | What we take | What we leave | Licence |
|---|---|---|---|
| [Lemma](https://github.com/lemma/lemma) | Rules that are pure, typed and checked before they run; an explicit effective date in place of a clock | Its own syntax and engine; `unless` clauses where the last match wins | Apache-2.0 (`LICENSE`) |
| [Context Mapper DSL](https://github.com/ContextMapper/context-mapper-dsl) | An aggregate's lifecycle as an enum of states, with transitions tied to operations; the tactic vocabulary | Context maps, generators, the Xtext grammar | Apache-2.0 (`LICENSE`) |
| [Sculptor](https://github.com/sculptor/sculptor) | Entities, value objects and aggregates as declared building blocks | Code generation | Apache-2.0 (`LICENSE`) |
| [CEL](https://github.com/google/cel-spec) | Rules that are side-effect free, not Turing-complete and typed | The string syntax and its parser | Apache-2.0 (repository) |
| [Cedar](https://github.com/cedar-policy/cedar) | A language kept small so it can be analysed | The policy model | Apache-2.0 (repository) |
| [JsonLogic](https://github.com/jwadhams/json-logic-js) | The shape `{ operator: [operands] }` | Loose typing and truthiness | MIT (repository label; licence file not read) |
| [SCXML](https://www.w3.org/TR/scxml/), [XState](https://github.com/statelyai/xstate) | Initial and final states; a transition with an event and a condition | Nested and parallel states; actions | W3C document use rules; MIT (repository label) |
| [DMN](https://www.omg.org/spec/DMN/), [OCL](https://www.omg.org/spec/OCL/) | Exactly one rule may match; invariants and preconditions over a typed model | FEEL and OCL syntax | OMG specifications, "RF-Limited" IPR mode |
| [Smithy](https://github.com/smithy-lang/smithy), [TypeSpec](https://github.com/microsoft/typespec) | Constraints on scalar types: length, range, pattern | Interface description | Apache-2.0 (repository); MIT (repository label) |
| [Alloy](https://github.com/AlloyTools/org.alloytools.alloy), [TLA+](https://github.com/tlaplus/tlaplus), [Quint](https://github.com/informalsystems/quint) | Nothing in 1.0. They show what checking every reachable state would take | Model checking | Alloy's licence file says Apache-2.0 "not valid yet", MIT for now; MIT (repository); Apache-2.0 (repository label) |
| [Morphir](https://github.com/finos/morphir) | Business logic kept as data | Its Elm front end | Apache-2.0 (repository) |

The DMN and OCL pages give the licence terms only; what we take from them is from the specifications as generally
known, not re-read for this record. The Eventmodelers build kits were not read, as their licence (CC BY-NC 4.0)
requires us to avoid.

## Consequences

- We own a language: about 2,650 lines of Python, a schema and 79 rules, each with a valid and an invalid fixture.
- A model needs more cases than before: one for each transition and each policy outcome. Writing them for the sample
  found two transitions that no case had shown.
- The validator is not a required check anywhere. A product repo adopts it in the pilot.
- The standards table in `AGENTS.md` has no row for the language: the file is within 600 bytes of its 16 KB limit.
  `README.md` lists it.

## Decided by the Maintainer on 2026-12-31

- **A lifecycle is optional.** An aggregate with no real states leaves out `lifecycle`. A declared lifecycle is
  checked in full. Without one, a creating event makes the instance once, every other event applies to an instance
  that exists, and the aggregate names no transition refusal.
- **Every transition and every policy outcome needs a case.** A transition is covered only by a state change case
  whose command fires it. We took the stricter reading: a transition taken only in a `given` history does not count,
  and two transitions that differ only by guard each need their own case.

## Open for the Maintainer

- The name. "Domain model language" covers more than the event model; the services standard calls it the event model
  language.
- The location: `standards/domain-model/v1/` for the schema and `scripts/domain_model/` for the validator.
- Path confinement. The validator reads a model only from inside the working directory or its own checkout. The
  other way to satisfy the code scanner is an inline suppression marker.
- The identity rules. An emitted event takes its identity from the command, and a creating event sets the state
  identity from its own, each with exactly `{ ref: ... }`. Nothing looser is accepted.
- The pattern subset: characters, classes and repetition only; no groups, alternation or anchors.
- Whether to check invariants over every reachable state, by a bounded search here or by export to a model checker.
- Whether a case should also be required where a policy reads a row that does not exist. It is not required now,
  because in some models no possible history gives that outcome.
