# Event-Driven Services

How to design, build and store a backend service. Decision record:
[`event-driven-services-adr.md`](../docs/initiatives/event-driven-services-adr.md). Command, event and query rules are in
[`cqrs.md`](../docs/agents/cqrs.md) and still apply.

**Scope:** services that own persistent state. Command-line tools, desktop apps, workflows and scripts are out of scope.

## Which path a context takes

Decide per bounded context and record the answer in the architecture document.

| The context has | Path |
|---|---|
| A need for full history, temporal queries or replay | Complex |
| Two or more of: a workflow with several steps or states, several read models of the same data, events other contexts react to | Complex |
| None of the above, or only one from the second row and none from the first | Simple |

- **Complex:** event model, vertical slices and event sourcing, all three.
- **Simple:** CRUD behind a repository. No event model or event store.

## Rules for every service

1. The system of record MUST be able to commit a state change and an outbox row in one transaction, even if the service
   publishes no events yet. Postgres is the default.
2. The outbox table is added when the first event is published, not before. From then on, a state change that publishes an
   event MUST commit with its outbox row in one transaction.
3. Domain and application code MUST NOT import a cloud SDK. Brokers, object storage, identity and schedulers sit behind
   ports, with one adapter for each provider.
4. Tests MUST be able to run the domain and application layers with in-process adapters.

## Design: the event model

Model before writing stories, in this order:

1. **Storm.** List the events the business cares about, in the past tense, and put them on a timeline.
2. **Add the edges.** For each event, add the command that causes it. For each screen or consumer, add the read model it needs.
3. **Cut slices.** Each slice is one of the types below.
4. **Write the cases.** Give each slice given/when/then cases, with a refused case for each way a command can be refused.
5. **Check completeness.** Every field in a read model comes from an event, and every field in an event comes from a
   command, an earlier event or a named external source.

| Slice type | Shape |
|---|---|
| State change | Command → events |
| State view | Events → read model |
| Automation | Events → read model → processor → command |
| Translation | External input → command or event |

One slice is one story, and its cases are the story's acceptance criteria. The model is written in the language below.

## The event model language

The event model needs a domain-specific language (DSL): a small, declarative vocabulary in YAML, with a schema and a
validator. Prose and diagrams cannot be checked, so agents fill the gaps by guessing. A checked model gives people, the
modeling skill, story writing and tests one source to read.

**Status:** required, not built yet ([#1877](https://github.com/combsmith/.github/issues/1877)). The requirements below
are settled in review of this standard; the exact field names are settled with the schema.

### What the language must do

1. **Say what, not how.** It declares contexts, aggregates, events, commands, read models, screens, processors, slices and
   cases. It holds no program code, cloud names or table names.
2. **Define rules formally, never in prose.** Enums, invariants, state transitions, preconditions and other rules are typed
   declarations that a script can evaluate, always with the same result. Free text appears only in context fields such as
   `description`, which never affect validation. Cases are examples checked against the rules; they do not define them.
3. **Stay generic.** The language names no business domain. A new domain needs no change to the schema or the validator.
4. **Define each thing once.** The context file declares the events and aggregates that slices share. Slices refer to them
   by name.
5. **Carry a version.** Every file names the language version it uses. A breaking change to the language is a new major
   version and follows [breaking changes](../docs/agents/breaking-changes.md).
6. **Use our names.** Commands, events and queries follow the naming rules in [`cqrs.md`](../docs/agents/cqrs.md).
7. **Stay plain YAML.** YAML 1.2, with no anchors, aliases, merge keys, custom tags or duplicate keys, so that a file means
   the same to every parser and reads cleanly in a diff.
8. **Hold no real data.** Cases use invented values, never personal data or secrets.

Files live in the repo that builds the service, under `_bmad-output/planning-artifacts/event-model/<context>/`:
`context.yaml` for the shared definitions, and `slices/<slice>.yaml` for each slice.

This example shows the intended shape of a slice. It is not the schema, and it leaves out the rules, which the context file
declares.

```yaml
language: "1.0"
slice: check-in-vendor
type: state-change
command:
  name: CheckInVendor
  fields:
    vendor_id: { type: id }
    market_id: { type: id }
emits: [VendorCheckedIn]
cases:
  - name: vendor checks in on market day
    given:
      - event: VendorAssigned
        with: { vendor_id: vendor-1, market_id: market-1 }
    when: { vendor_id: vendor-1, market_id: market-1 }
    then:
      - event: VendorCheckedIn
        with: { vendor_id: vendor-1, market_id: market-1 }
  - name: a vendor who is not assigned is refused
    given: []
    when: { vendor_id: vendor-2, market_id: market-1 }
    then: { rejected: VendorNotAssigned }
```

### How it is validated

| Layer | Checks | Done by |
|---|---|---|
| Syntax | The plain YAML rules above, checked while loading, before a parser can drop a duplicate key or expand an alias | Strict YAML loader in the validator script |
| Structure | Required fields, types, allowed values, no unknown fields | JSON Schema (draft 2020-12) |
| Meaning | Every name resolves; no name is defined twice; each slice has the parts its type needs; names follow the rules; every field has a source; rules are well typed; state machines have no unreachable or undeclared dead-end states; every case agrees with the rules; each state change has an accepted case and, where it can refuse, a refused one; every state transition and automation outcome has a case | Validator script |

- The schema and the validator live together in this repo and are released together with
  [standards versioning](standards-versioning.md). Other repos use them and do not keep edited copies.
- The validator is a pure script with tests, one valid and one invalid example for each rule.
- It reports every problem with its file, location and rule, and exits non-zero. It never repairs a file or skips one it
  cannot read.
- Once the validator is released, validation MUST pass before stories are written from a model, and again whenever the
  model changes. It becomes a required CI check only after the pilot passes.
- Until the validator is released, including during the pilot, a reviewer checks the model by hand before stories are
  written: every name resolves, every event field has a source, every state change has an accepted case, and every state
  change that can refuse has a refused case. The review is recorded on the model's pull request.
- The language does not generate code. Agents write the slice from the model, and the cases become its tests.

## Build: vertical slices

- A slice owns its handler, its projection and its tests, together in one folder.
- Layering still holds inside a slice: domain code does not depend on infrastructure.
- Slices share events and the aggregate, nothing else. A slice MUST NOT call another slice's code.
- A rule that only one slice needs lives in that slice. A rule that several slices must enforce lives in the aggregate.
- Code that merely looks alike in two slices stays separate.

## Store: event sourcing

The reference is one append-only Postgres table for each context, behind an event store port.

- **Order and concurrency:** `sequence_number` is the event's position in its aggregate's stream. A unique constraint on
  `(aggregate_type, aggregate_id, sequence_number)` makes a conflicting write fail; the handler reloads and retries, or reports the conflict.
- **Outbox:** the event table MAY serve as the outbox. Track publication in a separate table or stream, so the event table
  stays append-only. A relay MUST NOT rely only on "position greater than the last one seen": transactions can commit out
  of order, and such a relay skips events.
- **Delivery:** publishing is at least once, so consumers MUST be idempotent.
- **Boundaries:** other contexts receive published events, never reads of the event table. Published events are a contract.
- **Versions:** an event carries `schema_version`; a missing value means 1. Adding an optional field raises it; any
  other change is a new event type. Old events are never rewritten: convert them to the current shape when reading.
- **Replay:** projections MUST rebuild from the stored events. Processors that issue commands, send messages or call
  other systems MUST NOT run during a rebuild.
- **Personal data:** keep it out of events and refer to it by id, or encrypt it with a key for each person and delete the
  key to erase it. Choose before the first event is stored.
- **Snapshots:** add them only after measuring a slow load.

## Test: prove the rules are checked

Stored events cannot be corrected later, so a wrong rule leaves wrong facts for good. Passing tests and line coverage do not
show that a test would notice a broken rule.

**Every event-sourced context MUST use mutation testing or formal verification on its domain logic,** before it stores its
first production event. This is on top of the [CQRS tests](../docs/agents/cqrs.md#testing-cqrs) and the model's cases.

Domain logic here means: command decisions, invariants, guards and state transitions, applying events to state, converting
old event shapes, and projections.

### Mutation testing: the default

A tool makes small breaks in the code and checks that a test fails for each one.

- Every mutant in domain logic MUST be killed, or recorded as equivalent with a reason a reviewer accepts. A percentage
  score is not enough, because it hides which rule is untested.
- A timeout, a crash of the tool or a flaky test does not count as a kill.
- Run it on changed domain logic in each pull request, and on all of it on a schedule. The pull request run MUST be able to
  fail the check; `continue-on-error` does not meet this rule.
- Start with Stryker (TypeScript), mutmut (Python), Gremlins (Go) or cargo-mutants (Rust).

### Formal verification: the advanced option

A tool checks a stated property over every case within its bounds, or proves it outright. Use it where the risk is in the
order of things: concurrent commands, retries, duplicate or late events, processes across aggregates, and money or safety
rules.

| Tool | What it checks | Good for |
|---|---|---|
| TLA+, Quint | A model of the design, over its reachable states | Concurrency, ordering, retries, progress |
| Alloy | A model of the design, within a chosen size | Structure and relationships, finding counterexamples |
| Lean | A proof, checked by machine | Rules that must hold for every input, when the effort is justified |
| Kani | The Rust code itself, within bounds | Rust domain logic |

- State the properties: at least every invariant in the event model, and that no forbidden state is reachable.
- Record the bounds and assumptions. A bounded check is not a proof beyond its bounds.
- Keep the specification in git beside the event model, and run it in CI when the specification, the event model or the
  domain code it covers changes.
- **A verified design does not verify the code.** When the tool checks a model and not the code, tests MUST also replay the
  model's traces or cases against the real domain logic. Where that link is missing, use mutation testing as well.

### Which to choose

| The context has | Use |
|---|---|
| Rules within one aggregate | Mutation testing |
| Concurrent or multi-step processes across aggregates | Mutation testing, and consider TLA+ or Quint for the process |
| Rules where one failure is unacceptable, such as money or safety | Both |

Record the choice in the architecture document. The event model validator does not replace either one: it checks the model
against its own cases, not the code and not every reachable state.

## Third-party assets

- Do not copy the Eventmodelers build kits or skills. Their licence, CC BY-NC 4.0, is non-commercial.
- Check that a library declares a licence before adopting it. Its public source code alone grants no right to use it.
