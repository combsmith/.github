# ADR: The domain model language writes rules as typed trees in YAML

- **Status:** Proposed (2026-12-31). The Maintainer asked for the language; merging this record accepts the detail.
- **Date:** 2026-12-31, extended 2027-01-01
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
8. **Every command says who may issue it.** A context declares roles; a command names the roles that may issue it,
   or an automation, or anyone. Leaving it out is an error. Detail under "Decided by the Maintainer on 2027-01-01".
9. **Every command says how it handles a repeat.** `repeat` is by key, by nature or by refusal. The validator derives
   the repeat from each accepted case and runs it, straight after the case and, in a bounded search, after later
   commands. Detail under "Decided by the Maintainer on 2027-01-01".
10. **Every model has a version.** `version` in the context document is MAJOR.MINOR.PATCH and required. It is the version of
    the model, and `language` is the version of the language. Detail under "Decided by the Maintainer on 2027-01-01".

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

- We own a language: about 2,800 lines of Python, a schema and 86 rules, each with a valid and an invalid fixture.
- A model needs more cases than before: one for each transition, each policy outcome, each restricted command and
  each role a command lists. Both samples already had an accepted case for every listed role.
  Writing them for the sample found two transitions that no case had shown.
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

## Decided by the Maintainer on 2027-01-01

The Maintainer decided that the language says who may issue a command, before it is first released. How it does so
was left to this record.

- **The word is "role".** A context declares `roles`; a command's `issued_by` lists the roles that may issue it. A
  role is the business word for the capacity in which someone acts, and one person may hold several. "Actor" was
  the other candidate: it also means a unit of concurrency in several frameworks, and in event storming it includes
  systems, which here are automations. "User", "principal" and "subject" belong to authentication, which the
  language leaves out. Roles are `snake_case` with a namespace of their own, so a role can share a word with an
  aggregate.
- **No default.** `issued_by` is required and has three forms: `roles` (with or without `automation: true`),
  `automation: true` alone, or `anyone: true` alone. A command that leaves it out fails the schema. "Anyone" is
  always written down.
- **Its own refusal, checked first.** An aggregate with a restricted command names `refusals.forbidden`. The
  permission is step 1 of deciding a command, before the instance is looked for and before any precondition. It
  reads no state, so an issuer who is not permitted learns nothing, not even whether the instance exists. The other
  order, existence first, would tell them.
- **Cases name the issuer, and the refusal needs a case.** Every state change case says who issues the command: a
  role, an automation, or a person with no role. Each restricted command needs a case in which the issuer is
  refused. Coverage is decided by running the case, as for transitions, and not by the name of the rejection.
- **Rules about the issuer use what rules already have.** A precondition may be limited to roles with `for`, and may
  read `issuer.id`, an `id` given by the case like any other input. "A borrower renews only a loan they hold" is an
  equality of two ids. No new operator was added. A rule that needs more about the issuer than role and identity
  cannot be written; the reference lists this under "What is not checked".
- **An automation is an issuer of its own kind.** A policy or translation does not act in a role. It may issue only
  a command that permits an automation. The alternative, a policy that runs "as" a role, would let an automation do
  whatever a person in that role may, and would need an identity for it.
- **Reading is left out.** Queries declare no roles. No case runs a query, so a read permission would be declared and
  never checked. It belongs with running queries, if that is added.
- **Not authentication.** No accounts, credentials, tokens, sessions or providers. The model states the business
  permission; a service decides how it learns who the issuer is.

This adds five rules and makes three fields required: `issued_by` on a command, `issuer` on a state change case, and
`refusals.forbidden` on an aggregate with a restricted command. No released version is affected, because 1.0 has
not been released.

Later the same day the Maintainer decided the first open question below:

- **Every permitted role needs an accepted case.** Each role a command lists under `issued_by.roles` needs a state
  change case in which that role issues the command and it is accepted. This finds a role that was granted by
  mistake. The rule is `case/issuer-role-not-covered`; it names the command and the role and points at the role in
  the list. Coverage is decided by running the case, as for transitions.
- **How the other two forms are treated** was left to this record. `anyone: true` lists no role, so the rule asks
  for nothing; asking for a case by each declared role would make a model show roles the command never names.
  `automation: true` needs no accepted case either. The decision is about roles, a model can show an automation
  only as the one undivided kind of issuer, and whether that permission should be tied to something in the model is
  still open below.

This adds one rule and no field.

The Maintainer also decided that every command declares how it handles a repeat, and that a case shows it. The model
of a repeat is the one in the event-driven services standard: the same command id, sent again by the same issuer,
handled in exactly one of three ways.

- **The field is `repeat`, with `by`.** `{ by: key }`: the command id is recorded and a repeat returns the first
  result. `{ by: nature }`: the state already shows the result, so the repeat is accepted and emits nothing.
  `{ by: refusal, rejection: Name }`: the state refuses the repeat with that rejection. It is required and has no
  default, like `issued_by`.
- **The repeat is derived, not written.** After each accepted case that emits an event, the validator issues the
  same command again by the same issuer on the state the case left, and compares the outcome with the declaration
  (`case/repeat-mismatch`). A written repeat case would restate an accepted case and the declaration, and could be
  left out or written for the easy case only. Derived, every accepted case is repeated and cases stay as short as
  they were.
- **A wrong declaration fails.** A command declared safe by nature that emits again, or that is refused, fails. So
  does a refusal that names a rejection other than the one the rules give.
- **By key is declared and not shown.** Recording the id and returning the first result happen in code. The
  validator runs nothing for such a command, and the reference says so under "What is not checked". It would be
  dishonest to run a repeat against a record the model does not have.
- **No command id in the model.** A case has one command and one issuer, which is all "the same id by the same
  issuer" needs. That the same id with other content is an error, that only accepted commands are recorded, and how
  an automation's command gets its id (from the triggering event's id and the automation's name) are rules for the
  service. A policy issues at most one command for an event, so the language needs nothing more for that id.
- **Left out:** storage, the form of a key, how long a record is kept, and transport.

This adds one rule and makes one field required: `repeat` on a command. The three commands of the second sample
refuse a repeat.

The Maintainer then asked that a repeat which arrives late is checked too. The event-driven services standard says
that by nature and refused are safe only if no later command can make the repeat act again, and that by key is used
otherwise. The first version ran the repeat straight after the accepted case only, so it passed `ShelveEdition` as
safe by nature: shelve on A, shelve on B, and a late repeat of "shelve on A" moves the edition back.

- **A bounded search, not a proof.** Once every case passes, the validator starts from the state each accepted case
  leaves, sends later commands to the same instance, and after each one issues the first command again. A repeat
  that emits an event fails (`case/late-repeat`), reported once for a command at its `repeat`, with the whole
  sequence in the message. The search is breadth first in case order, at most 3 later commands deep and 64 states
  for each case, so the result is the same on every run and the cost is bounded.
- **Later commands come from the model, not from a generator.** They are the commands the state change cases issue,
  and commands read back from `given` events where the event holds a plain copy of every command field. Reading back
  was added because a case usually shows a command with one set of data, and its history is where the other value
  is: the sample's case shelves on "oversize 1" after a history that shelved on "natural history 3". Inventing data
  was rejected: it would need a generator for every type and constraint, and its sequences would be harder to
  recognise in a message.
- **No false alarm.** Every step of a reported sequence is run against the rules and accepted. A later command is
  sent to the instance of the case by replacing its identity; nothing else is changed.
- **A late refusal for another reason is accepted.** Straight after the case the rejection must be the one `repeat`
  names. Later, any refusal passes, as does acceptance with no event: nothing changes, and that is what the
  standard asks for. A command that refuses a late repeat with a precondition, such as a date check, is therefore
  safe without a key.
- **What it cannot find** is written under "What is not checked": a later command no case issues and no history
  shows, a sequence longer than the bound, a later command that needs an issuer no case shows. The rule stays the
  author's; the check catches the breaches the model itself exhibits.

This adds one rule, `case/late-repeat`, and no field. In the full sample `ShelveEdition` was the one declaration it
caught, and is now recorded by key. `WriteOffLoan` is the sample's command safe by nature: `written_off` is
terminal, so the result holds for good; it gained a condition on its event and a case. Two commands are recorded by
key, one is safe by nature and seven refuse a repeat. No command of either sample refuses by a state that can be
left again.

The Maintainer also decided that a model carries a version, and that a breaking change must raise its major number.

- **The field is `version`,** in the context document only: a model has one version, and its slices are part of it. The name is the
  common one. To keep it apart from `language`, the message for a missing or malformed version names both fields.
- **MAJOR starts at 1.** Under 0.x nothing would count as breaking. The forms with a suffix are refused.
- **The validator checks the form.** Whether the version rose far enough needs the base branch, and is checked by another script:
  [`domain-model-breaking-changes-adr.md`](domain-model-breaking-changes-adr.md#a-break-needs-a-major-version).
- **The language stays at 1.0.** A required field makes every older model invalid, which a minor version may not do. It is accepted
  because nothing else uses the language yet: it was merged the same day, no release of the standards holds it, and a search of the
  organization's repositories found no model outside this one.

This makes one field required and adds no rule to the validator.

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
- Whether a command marked `automation: true` should need a policy or translation in the model, or an accepted case
  issued by an automation, as each listed role now does. It needs neither now, because a scheduled run outside the
  model is also an automation.
- Whether a late repeat that is refused should have to give the rejection `repeat` names. It need not now: any
  refusal passes, since nothing changes.
- Whether a command that the rules already make safe should be allowed to say `by: key`. It is allowed now, since
  recording the id is never wrong, only more than is needed.
- Whether a case should also be required where a policy reads a row that does not exist. It is not required now,
  because in some models no possible history gives that outcome.
