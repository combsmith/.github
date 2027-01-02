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

## What is written first, and what a change feed may do

| The context | Written first | What other contexts receive |
|---|---|---|
| Complex | The event. It is the record, and every view is derived from it. | Published events, relayed from the event table or an outbox |
| Simple, publishes events | The current-state row and an outbox row, in one transaction | Published events, relayed from the outbox |
| Simple, publishes nothing | The current-state row | Nothing |

In a complex context:

- A command handler decides from the stored events and appends new ones. It MUST NOT change a view without storing the event
  that explains the change.
- A view MAY be updated in the same transaction as the event, or later. A command MUST NOT take its decision from a view. A unique
  constraint written in the same transaction as the event MAY enforce uniqueness across aggregates.

A **change feed** reports changes to stored rows, as Postgres logical replication and the feeds of cloud databases do. It
says what changed in a table, not why, and it ties its readers to the table's layout. It is transport, never the record:

- It MAY relay the outbox or the event table to the broker. A cloud provider's feed sits behind an adapter.
- It MAY refresh a search index, cache or view that belongs to the same context.
- Other contexts MUST NOT consume raw table changes. They receive published events.
- It MUST NOT stand in for event sourcing. A context that needs history stores events, because a feed may keep changes only for
  a limited time.
- It delivers at least once, so its readers MUST be idempotent. Monitor its lag: a stalled Postgres replication slot
  keeps log files until the disk fills.

## Idempotency: the same request twice

Networks fail after the work is done, so callers retry and brokers deliver again. This section applies to every service that
accepts commands or consumes events, simple or complex. It makes the rule in
[`cqrs.md`](../docs/agents/cqrs.md#command-patterns) concrete.

### Repeated commands

- Every command that changes state carries a command id. The caller creates it once for each intent and sends the same id on
  every retry. A command issued by an automation derives its id from the triggering event's id, the automation's name, the command name
  and its target (or a stable item key), so two commands issued for the same event get different ids.
- Every command declares how it handles a repeat, in one of these ways:

| Way | What a repeat does | Use when |
|---|---|---|
| By key | Returns the first result; stores no new event | The command adds something each time, such as renewing a loan |
| By nature | Is accepted and changes nothing | The state already shows the result for good, such as closing an account |
| Refused | Returns a named rejection | The caller must learn that it was already done |

- **By key:** record the command id and its result in the same transaction as the state change, under a unique constraint. Of
  two copies that arrive together, one wins and the other returns the recorded result.
- A recorded id belongs to one issuer and one command. The same id from another issuer, or with different content, is an
  error and never returns the recorded result.
- **By nature and refused** are safe only if no later command can make the repeat act again. A late repeat of "move to shelf A"
  undoes a newer "move to shelf B", and a late repeat of "suspend" suspends a member who has since been reinstated. Use by key there.
- Record accepted commands only, so that a rejected one can be tried again.
- Keep recorded ids for longer than any caller may retry, offline devices included. Write that period in the architecture
  document.
- The conflict check on `sequence_number` does not replace this. It stops two writes at the same position, not a repeat that
  arrives later.

### Repeated events

- Record the event as processed in the same transaction as the change it causes, once for each consumer. Recording it before
  or after that transaction loses or repeats work after a crash.
- For an effect outside the database, such as a message or a payment, store the intent to do it (what to send, and its key)
  in the same transaction as the change and the processed record. A separate sender then delivers it and retries until the
  receiver confirms. Without the stored intent, a crash after the commit loses the effect, because the event now counts as
  processed. Send a key that stays the same on every attempt: it stops a duplicate, but it does not make the effect happen.
  If the receiver takes no key, the effect can happen twice: say so in the architecture document.

### Tests for repeats

Send each command twice in a row, twice at once, and again after later commands have changed the state. Deliver each event
twice, and stop the service between the change and the reply. None of these may add a second event or change, or a second
outside effect unless the architecture document says it can happen.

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
| Translation | External input → command |

One slice is one story, and its cases are the story's acceptance criteria. The model is written in the language below.

## The event model language

The event model needs a domain-specific language (DSL): a small, declarative vocabulary in YAML, with a schema and a
validator. Prose and diagrams cannot be checked, so agents fill the gaps by guessing. A checked model gives people, the
modeling skill, story writing and tests one source to read.

**Status:** built. The language is defined in [`domain-model-language.md`](domain-model-language.md) (version 1.0), with a
[JSON Schema](domain-model/v1/domain-model.schema.json), the validator
[`scripts/validate-domain-model.py`](../scripts/validate-domain-model.py) and
[examples](domain-model/examples/) ([#1877](https://github.com/combsmith/.github/issues/1877)). Use that language; do not
invent another format. The requirements below are what it must satisfy; the language standard has the exact field names.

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
8. **Say who may act.** The context declares its roles, and each command states who may issue it. A missing statement is an
   error, never a silent "anyone".
9. **Say what a repeat does.** Each command states how it handles being sent twice. A missing statement is an error.
10. **Hold no real data.** Cases use invented values, never personal data or secrets.

Files live in the repo that builds the service, under `_bmad-output/planning-artifacts/event-model/<context>/`:
`context.yaml` for the shared definitions, and `slices/<slice>.yaml` for each slice.

These excerpts show the shape: a rule in the context file, and one case in a slice file. They are illustrative; the schema
and the [examples](domain-model/examples/) have the exact fields, and they win if an excerpt differs.

```yaml
# context.yaml, inside an aggregate
invariants:
  - name: at-most-two-renewals
    rule: { lte: [{ count: { ref: state.renewals } }, { int: 2 }] }
```

```yaml
# slices/renew-loan.yaml, inside cases
- name: a-third-renewal-is-refused
  given:
    - event: CopyLent
      with: { loan_id: loan-1, member_id: member-1 }
    - event: LoanRenewed
      with: { loan_id: loan-1, renewal_id: renewal-1 }
    - event: LoanRenewed
      with: { loan_id: loan-1, renewal_id: renewal-2 }
  when: { loan_id: loan-1, renewal_id: renewal-3 }
  then:
    rejected: RenewalLimitReached
```

### How it is validated

| Layer | Checks | Done by |
|---|---|---|
| Syntax | The plain YAML rules above, checked while loading, before a parser can drop a duplicate key or expand an alias | Strict YAML loader in the validator script |
| Structure | Required fields, types, allowed values, no unknown fields | JSON Schema (draft 2020-12) |
| Meaning | Every name resolves; no name is defined twice; each slice has the parts its type needs; names follow the rules; every field has a source; rules are well typed; state machines have no unreachable or undeclared dead-end states; every case agrees with the rules; each state change has an accepted case and, where it can refuse, a refused one; every state transition and automation outcome has a case; every command states who may issue it, and where that leaves someone out, a case shows them refused; every command states how it handles a repeat, and its rules agree | Validator script |

- The schema and the validator live together in this repo and are released together with
  [standards versioning](standards-versioning.md). Other repos use them and do not keep edited copies.
- The validator is a pure script with tests, one valid and one invalid example for each rule.
- It reports every problem with its file, location and rule, and exits non-zero. It never repairs a file or skips one it
  cannot read.
- Validation MUST pass (`python3 scripts/validate-domain-model.py <paths>`) before stories are written from a model, and
  again whenever the model changes. It becomes a required CI check only after the pilot passes.
- Where a repo cannot yet run the validator, a reviewer checks the model by hand before stories are written: every name
  resolves, every event and read-model field has a source, every command states who may issue it and how it handles a repeat,
  every state change has an accepted case, and every state change that can refuse has a refused case. The review is recorded on the model's pull request.
- The language does not generate code. Agents write the slice from the model, and the cases become its tests.

## Build: vertical slices

- A slice owns its handler, its projection and its tests, together in one folder.
- Layering still holds inside a slice: domain code does not depend on infrastructure.
- Slices share events and the aggregate, nothing else. A slice MUST NOT call another slice's code.
- A rule that only one slice needs lives in that slice's domain code, as a pure decision function, never in its handler. A
  rule that several slices must enforce lives in the aggregate.
- Code that merely looks alike in two slices stays separate.

## Store: event sourcing

The event store is one append-only Postgres table for each context, behind an event store port. No separate event store
server is run.

- **Adapter:** the port appends events with a conflict check, loads a stream, feeds the relay and rebuilds projections.
  In Go, write a thin adapter in the service, and share it only when a second service needs it. Python services MAY use the
  [`eventsourcing`](https://github.com/pyeventsourcing/eventsourcing) library (BSD-3-Clause) as the adapter. Any other library
  needs a decision record. Domain code MUST NOT import any of them, and every adapter MUST meet the rules below.
- **Order and concurrency:** `sequence_number` is the event's position in its aggregate's stream. A unique constraint on
  `(aggregate_type, aggregate_id, sequence_number)` makes a conflicting write fail; the handler reloads and retries, or reports the conflict.
- **Outbox:** the event table MAY serve as the outbox. Track publication in a separate table or stream, so the event table
  stays append-only. A relay MUST NOT rely only on "position greater than the last one seen": transactions can commit out
  of order, and such a relay skips events. The same holds for a projection that reads the event table.
- **Delivery:** publishing is at least once, so consumers MUST be [idempotent](#idempotency-the-same-request-twice).
  Deduplication does not keep order. A consumer whose result depends on order, such as a projection that applies
  `OrderCancelled` after `OrderPlaced`, MUST use ordered delivery for each aggregate, or apply events by `sequence_number`
  and hold back or re-read on a gap. A stale or repeated event MUST NOT overwrite newer state.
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
- Equivalent mutants are recorded in a file beside the domain code: the function, the change, and why no input can show it.
- A timeout, a crash of the tool or a flaky test does not count as a kill. For a mutant that never ends, bound the loop or
  add a test that stops after a fixed number of steps. If neither is possible, record it in the same file as non-ending,
  with a reason a reviewer accepts.
- Leave a mutant out of the total only if the test run itself cannot build it, and list it in the report. If the test
  runner strips types without checking them, as some TypeScript runners do, a mutant with a type error still runs: count it.
- Tools skip some code, often constants and configuration. List the rules the tool did not change, and give each one tests
  on both sides of its limit.
- In each pull request, run it on the domain logic that changed and on the domain logic covered by any test that changed or
  was removed. Run it on all domain logic on a schedule. The pull request run MUST be able to fail the check;
  `continue-on-error` does not meet this rule.
- Start with Stryker (TypeScript), mutmut (Python), Gremlins (Go) or cargo-mutants (Rust).

### Formal verification: the advanced option

A tool checks a stated property over every case within its bounds, or proves it outright. Use it where the risk is in the
order of things: concurrent commands, retries, duplicate or late events, processes across aggregates, and services
that move money or can hurt someone.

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
| A service that itself moves or holds money, or whose failure could hurt someone | Both, required |

Showing a price or recording a sum of money is not moving money: mutation testing is enough there, unless the service's
failure could hurt someone.

Record the choice in the architecture document. The event model validator does not replace either one: it checks the model
against its own cases, not the code and not every reachable state.

## Third-party assets

- Do not copy the Eventmodelers build kits or skills. Their licence, CC BY-NC 4.0, is non-commercial.
- Check that a library declares a licence before adopting it. Its public source code alone grants no right to use it.
