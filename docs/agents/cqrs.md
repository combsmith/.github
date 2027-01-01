# CQRS — Command Query Responsibility Segregation

> Moved from [`AGENTS.md`](../../AGENTS.md) → *CQRS — Command Query Responsibility Segregation* word for word (#1737).
> Amended 2026-12-31 to agree with [Event-Driven Services](../../standards/event-driven-services.md).
> Read this when adding commands, queries, events, projections or GraphQL mutations, or deciding whether to use CQRS.

CQRS separates read and write models to allow independent optimization of each. These rules define when and how to apply CQRS across the organization.
CQRS is a **per-use-case decision**, not an architectural mandate — some operations within a service may use CQRS while others use standard CRUD.

**CQRS is not Event Sourcing.** CQRS only requires separate read and write models. Event Sourcing (persisting state as a sequence of events
rather than current state) is an orthogonal pattern that pairs well with CQRS but is NOT required. Do not conflate them.
Event Sourcing is the default for complex bounded contexts and is not used for simple ones.
[Event-Driven Services](../../standards/event-driven-services.md) defines both, and how to store events.

## When to Apply

- **Use CQRS** when read and write workloads have significantly different scaling, performance, or modeling requirements.
- **Use CQRS** when the domain has complex business rules on the write side but simple, denormalized read requirements.
- **Use CQRS** when multiple read representations (projections) of the same data are needed.
- **Do NOT use CQRS** for simple CRUD domains where read and write models are nearly identical.
- **Do NOT apply CQRS to every bounded context.** Apply it selectively to contexts that benefit from it.

## Separation Rules

- The **write model** (command side) is optimized for enforcing invariants and business rules. It is the source of truth.
- The **read model** (query side) is optimized for query performance. It MAY be denormalized, pre-aggregated, or stored in a different database.
- **Commands MUST NOT return domain data.** They return either nothing (success), an ID of a created resource, or an error.
- **Queries MUST NOT mutate state.** A query handler is side-effect-free with respect to domain state. (Logging, metrics, and cache population are acceptable side effects.)

## Naming Conventions

| Concept | Convention | Examples |
|---------|-----------|----------|
| **Command** | Imperative verb + noun | `PlaceOrder`, `CancelSubscription`, `AssignRole` |
| **Event** | Noun + past-tense verb | `OrderPlaced`, `SubscriptionCancelled`, `RoleAssigned` |
| **Query** | `Get`/`List`/`Search`/`Count` + noun | `GetOrderById`, `ListActiveUsers`, `SearchProducts` |
| **Command handler** | `Handle(cmd)` or `<CommandName>Handler` | `PlaceOrderHandler` |
| **Event handler** | `On<EventName>` or `<EventName>Handler` | `OnOrderPlaced` |
| **Projection** | Noun describing the view | `OrderSummaryProjection`, `UserDashboardView` |

Mixing these conventions (e.g., a command named `OrderPlaced` or an event named `PlaceOrder`) is a design error.

## Command Patterns

- A command MUST be a plain data structure (DTO) with no behavior. It carries the intent and the data needed to fulfill it.
- Every command that creates or mutates state MUST be idempotent, or the system MUST detect and reject duplicates.
Strategies: idempotency key from client, natural idempotency ("set X" not "append X"), or conditional/versioned updates (`expectedVersion`/`ETag`).
[Event-Driven Services](../../standards/event-driven-services.md#idempotency-the-same-request-twice) says what a repeat returns and how to record it.
- Each command MUST have exactly one handler.
- A command handler's responsibilities are: (1) validate, (2) load aggregate/entity, (3) invoke domain logic, (4) persist changes, (5) publish domain events.
- **One command = one transaction = one aggregate mutation.** Do NOT mutate multiple aggregates in one command handler. Use domain events and sagas for cross-aggregate coordination.
- **Domain logic belongs in the aggregate/entity, not the handler.** If the handler has `if/else` business logic, move it into the domain model.
  In a context built as slices, a rule only one slice needs may live in that slice's own domain code.

## Command Validation

- **Structural/syntactic validation** on the command object before it reaches the handler (required fields, format, lengths). This can be middleware.
- **Domain/business validation** inside the aggregate/entity (e.g., "user has sufficient balance"). MUST NOT be in the handler or middleware.
  The exception above for a rule only one slice needs applies here too.
- Return validation errors as typed, structured responses — not exceptions for flow control.

## Query Patterns

- A query MUST be a plain data structure containing only retrieval parameters: filters, pagination, sorting, field selection.
- Query handlers MUST NOT invoke command handlers or emit domain events.
- Query handlers MAY read from a dedicated read database, cache, search index, or materialized view.
- Build projections (materialized views) shaped exactly for the UI/API consumer. One projection per distinct read use case is acceptable.

## Domain Events

- Events MUST be immutable. Once published, an event's schema and data MUST NOT change. To evolve, publish new event types and deprecate old ones.
One exception: an optional field may be added by raising `schema_version`.
- Events SHOULD carry enough data for consumers to process them without querying back to the source ("fat" events over "thin" events).
- Every event MUST include: `event_id` (unique), `event_type`, `aggregate_id`, `aggregate_type`, `timestamp`,
`version`/`sequence_number`, `payload`, `metadata` (`correlation_id`, `causation_id`, `user_id`).
The `correlation_id` and `causation_id` in event metadata use the same field names and semantics defined in [Structured Logging](structured-logging.md) —
propagate them from the request/command context that triggered the event.
`sequence_number` is the event's position in its aggregate's stream; `version` is an older name for the same field. The version of the event's shape is
`schema_version`, and a missing value means 1.
- Event handlers (projectors, reactors, sagas) MUST be idempotent. Use `event_id`, or `aggregate_type` with `aggregate_id` and `sequence_number` (add the source context when
`aggregate_type` can repeat across contexts), to detect and skip already-processed events.
`sequence_number` alone repeats across aggregates, and `aggregate_id` alone may repeat across contexts.
- **Outbox pattern:** When a command handler writes to the database AND publishes events, use the transactional outbox pattern —
write events to an outbox table in the same transaction as the aggregate, then publish from the outbox asynchronously.
This prevents dual-write problems.
- **Change feeds:** a database change feed may relay the outbox, but other contexts never consume raw table changes. See
[what a change feed may do](../../standards/event-driven-services.md#what-is-written-first-and-what-a-change-feed-may-do).

## Eventual Consistency

- Accept that the read model will lag behind the write model. Design UIs to handle this: optimistic updates, "your change is being processed" messaging, polling/subscriptions for completion.
- Define and monitor consistency SLAs — the acceptable lag time between a command and the read model update.
- Do NOT read from the write model after a command as a consistency workaround. This defeats CQRS and creates coupling.

## GraphQL + CQRS Integration

- **Mutations map to commands.** Each mutation field corresponds to a single command. The mutation name matches the command name.
- **Queries map to read models.** Each query field reads from the query side. Never route a GraphQL query through a command handler.
- **Subscriptions map to domain events** or projection change streams. Use event-driven push, not database polling. (An outbox relay may poll its own table.)
- Use GraphQL union types or typed error fields for command validation and domain errors. Do NOT rely solely on the `errors` array for business-logic errors.

## Agentic Directives

1. When implementing a new mutation, structure it as: parse input → construct command → dispatch to handler → return ID or error. Do NOT put business logic in the resolver.
2. When implementing a new query, read from the query/projection store. NEVER load aggregates or call domain services from a query resolver.
3. When naming a new command, use imperative form (`CreateMarket`). When naming an event, use past tense (`MarketCreated`). When naming a query, use `Get`/`List`/`Search` prefix (`GetMarketById`).
4. When a command handler needs to affect another aggregate, publish a domain event and handle it in a separate event handler. Do NOT modify two aggregates in the same transaction.
5. When creating an event handler, make it idempotent — check if the event has already been processed before applying side effects.
6. When adding a new read use case with different shape requirements, create a new projection rather than overloading an existing query with conditional logic.
7. When the domain is simple CRUD with no complex invariants or divergent read/write needs, use a standard repository pattern. Do NOT introduce CQRS for basic entity operations.
8. When a command creates a new entity, return only the new entity's ID. Do NOT return the full read model — let the caller issue a separate query.

## Testing CQRS

- **Event-sourced contexts** also need mutation testing or formal verification:
  see [Event-Driven Services](../../standards/event-driven-services.md#test-prove-the-rules-are-checked).
- **Commands:** Test handlers in isolation with in-memory repositories. Verify correct events are produced, state changes are persisted, and invariants are enforced. Include idempotency tests.
- **Queries:** Test against a pre-populated read store. Seed known data, assert query results.
- **Event handlers:** Feed events and assert side effects. Test idempotency (same event twice = same result). Test ordering if handler depends on sequence.
- **Projections:** In an event-sourced context, test that a projection can be rebuilt from scratch by replaying all events. Elsewhere, test that it can be rebuilt from the write model.
- **Integration:** Send a command, wait for projection update (with polling/timeout, NOT arbitrary sleep), then query and assert.
