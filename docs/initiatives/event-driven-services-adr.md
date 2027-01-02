# ADR: Complex services use event modeling, vertical slices and event sourcing together

- **Status:** Proposed. The direction is the Maintainer's decision of 2026-12-31; merging this record accepts the detail.
- **Date:** 2026-12-31
- **Issue:** [#1877](https://github.com/combsmith/.github/issues/1877)
- **Standard:** [`standards/event-driven-services.md`](../../standards/event-driven-services.md)

**Verdict:** a complex bounded context is designed with an event model, built as vertical slices and stored as events.
A simple one stays CRUD. Every service, simple or complex, uses a store that allows a transactional outbox.

## Context

Our standards name commands and events, but say nothing about how to find them, how to cut code around them, or how to
store them. Event sourcing was allowed only for audit, temporal query or replay needs. No rule said whether a service
may depend on one cloud.

Martin Dilger argues that the three techniques
[pay off only together](https://eventmodelers.ai/docs/blog/triplet-architecture/). That is a practitioner's view with
no measurements behind it. The Solution Architect advised keeping event sourcing opt-in and piloting first. The
Maintainer chose the full bundle for complex work, on experience with it in complex systems.

## Decision

1. **Complex contexts use all three.** The standard says what counts as complex. The choice is made per bounded context.
2. **Every service store allows a transactional outbox,** even where no event is published yet. Adding events later must
   not need a new database.
3. **Portable core.** Domain code sees Postgres-backed ports and a publisher port. Cloud services are adapters.
4. **Models live in git, in a language of our own.** It is a declarative DSL in YAML with a JSON Schema and a validator. It
   says what the service does, never how. Rules are formal and checked by script, never prose, and no
   domain is built in. The standard lists what it must do;
   [`domain-model-language.md`](../../standards/domain-model-language.md) defines it.
5. **Business rules shared by several slices stay in the aggregate.** Slices do not copy them.
6. **Every event-sourced context uses mutation testing or formal verification** on its domain logic. Mutation testing is
   the default; tools such as TLA+, Quint, Alloy, Lean and Kani are the advanced option. Both are required where the service
   itself moves or holds money, or its failure could hurt someone (the Maintainer, 2027-01-01).
7. **Every command says how it handles a repeat,** by key, by nature or by refusing it, in every service.
8. **A change feed is transport, never the record.** Complex contexts store the event first and derive every view from it.
   A feed may relay the outbox or event table, or refresh a context's own index or cache. Other contexts never read raw
   table changes, because those show what changed but not why (the Maintainer, 2027-01-01).
9. **Postgres is the event store, behind a thin adapter** (the Maintainer, 2027-01-01). Go services write their own, first in
   the pilot, because no Go library is a clear standard. Python services may use the `eventsourcing` library. KurrentDB was
   not chosen: it is another server to run, its licence is not open source, and clusters need a paid key. Emmett
   declares no licence. The port keeps a later change out of domain code.

## Consequences

- Complex contexts pay for event versioning, projections, read delay and a plan for erasing personal data.
- Repos that hold no service are out of scope. software-factory keeps its own rule that state is derived and never stored.
- broodly and markets were designed before this. Their architectures need a revision before their backends are built:
  broodly names Google Cloud as its sole host, and markets publishes after its write with no outbox.
- Mutation runs cost CI time and formal methods cost skill. Both are limited to domain logic to keep that cost down.
- We own a language: its schema, validator, versions and documentation need upkeep. The pilot tests whether it earns that.
- We do not copy the [Eventmodelers build kits](https://github.com/Nebulit-GmbH/Eventmodelers-Build-Kits). Their licence
  is CC BY-NC 4.0, which is non-commercial.
- We do not build an event store product, a schema registry or a code generator.

## Pilot

The pilot is vendor check-in and checkout in markets. The Maintainer confirmed it on 2027-01-01; it starts once
the standard, the language, the agents' skills and the tools listed in
[#1877](https://github.com/combsmith/.github/issues/1877) are ready.

- **Passes if** each story maps to one slice, the slice's given/when/then cases are its acceptance tests, killing the
  service between write and publish loses no event, no repeated command or event changes anything twice, every projection
  rebuilds from the stored events, and no unexplained mutant survives in the domain logic.
- **Fails if** a slice needs edits to another slice to ship, or planning takes longer without fewer review rounds. A
  failure reopens this record.
