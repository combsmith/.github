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

1. A service that publishes events MUST commit a state change and an outbox row in one transaction. Postgres is the default.
2. The outbox table is added when the first event is published, not before.
3. Domain and application code MUST NOT import a cloud SDK. Brokers, object storage, identity and schedulers sit behind
   ports, with one adapter for each provider.
4. Tests MUST be able to run the domain and application layers with in-process adapters.

## Design: the event model

Model before writing stories, in this order:

1. **Storm.** List the events the business cares about, in the past tense, and put them on a timeline.
2. **Add the edges.** For each event, add the command that causes it. For each screen or consumer, add the read model it needs.
3. **Cut slices.** Each slice is one of the types below.
4. **Write the cases.** Give each slice given/when/then cases, including the ones that must be refused.
5. **Check completeness.** Every field in a read model comes from an event, and every field in an event comes from a
   command, an earlier event or a named external source.

| Slice type | Shape |
|---|---|
| State change | Command → events |
| State view | Events → read model |
| Automation | Events → read model → processor → command |
| Translation | External input → command or event |

Slice files live in the repo that builds them, under `_bmad-output/planning-artifacts/event-model/<context>/`. Each file
holds the slice's name, type, commands, events, read models, screens, processors and cases. One slice is one story, and
its cases are the story's acceptance criteria.

## Build: vertical slices

- A slice owns its handler, its projection and its tests, together in one folder.
- Layering still holds inside a slice: domain code does not depend on infrastructure.
- Slices share events and the aggregate, nothing else. A slice MUST NOT call another slice's code.
- A rule that only one slice needs lives in that slice. A rule that several slices must enforce lives in the aggregate.
- Code that merely looks alike in two slices stays separate.

## Store: event sourcing

The reference is one append-only Postgres table for each context, behind an event store port.

- **Order and concurrency:** `sequence_number` is the event's position in its aggregate's stream. A unique constraint on
  aggregate and sequence number makes a conflicting write fail; the handler reloads and retries, or reports the conflict.
- **Outbox:** the event table MAY serve as the outbox. Track publication in a separate table or stream, so the event table stays append-only. A relay MUST NOT rely only on "position
  greater than the last one seen": transactions can commit out of order, and such a relay skips events.
- **Delivery:** publishing is at least once, so consumers MUST be idempotent.
- **Boundaries:** other contexts receive published events, never reads of the event table. Published events are a contract.
- **Versions:** an event carries `schema_version`; a missing value means 1. Adding an optional field raises it; any
  other change is a new event type. Old events are never rewritten: convert them to the current shape when reading.
- **Replay:** projections MUST rebuild from the stored events. Processors that send messages or call other systems MUST NOT
  run during a rebuild.
- **Personal data:** keep it out of events and refer to it by id, or encrypt it with a key for each person and delete the
  key to erase it. Choose before the first event is stored.
- **Snapshots:** add them only after measuring a slow load.

## Third-party assets

- Do not copy the Eventmodelers build kits or skills. Their licence, CC BY-NC 4.0, is non-commercial.
- Check that a library declares a licence before adopting it. Its public source code alone grants no right to use it.
