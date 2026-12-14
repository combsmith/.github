# Structured Logging

> Moved from [`AGENTS.md`](../../AGENTS.md) → *Structured Logging* word for word (#1737).
> Read this when adding or changing logging in a service, or adding an HTTP/GraphQL handler.

All services MUST use structured logging. Structured logs are machine-parseable, correlatable across services, and essential for observability.
These rules apply to every language and framework in the stack.

## Format & Fields

- **Emit all logs as JSON objects in production.** Never use unstructured print statements or string interpolation for application logs.
- **Every log line MUST include these baseline fields.** Configure your logging library at initialization to automatically include
  `timestamp`, `service`, and `version` in every log entry — do not rely on developers adding these per-call.

  | Field | Format | Example |
  |-------|--------|---------|
  | `timestamp` | ISO 8601 / RFC 3339, always UTC | `2026-03-29T14:22:01.123Z` |
  | `level` | `debug`, `info`, `warn`, `error`, `fatal` | `info` |
  | `msg` | Static, human-readable string (no interpolated variables) | `order placed` |
  | `service` | Name of the emitting service | `markets-api` |
  | `version` | Deployed version or git SHA | `a1b2c3d` |

- **Put variable data in fields, not in the message string.**
  - WRONG: `logger.Info("User 1234 placed order 5678")`
  - RIGHT: `logger.Info("order placed", "user_id", "1234", "order_id", "5678")`
- **Use `snake_case` for all field names.** Check existing logs in the codebase for canonical field names before inventing new ones.
- **Canonical field names:** `user_id`, `request_id`, `correlation_id`, `causation_id`, `trace_id`, `span_id`, `duration_ms`,
`http_method`, `http_path`, `http_status`, `error_message`, `error_stack`.
- **Relationship between correlation IDs:** `request_id` is assigned per inbound request. `correlation_id` tracks a logical operation
  across multiple services/events (often equal to the originating `request_id`). `causation_id` identifies the direct parent event
  or command that triggered the current action. `trace_id` and `span_id` are OpenTelemetry-specific and bridge logs to distributed traces.
  When CQRS domain events include `correlation_id`/`causation_id` in metadata, these MUST use the same field names and values
  as the logging context.

## Correlation & Tracing

- **Every inbound request MUST be assigned a `request_id`.** If the caller provides one via `X-Request-ID` header, propagate it. Otherwise, generate a UUIDv4.
- **Attach `request_id` to the logger context at the middleware layer.** All subsequent logs within that request lifecycle inherit it automatically.
- **When making outbound calls (HTTP, gRPC, queues), propagate `request_id` in headers.**
- **If OpenTelemetry is in use, include `trace_id` and `span_id` in every log line.** These fields bridge logs to distributed traces.

## Log Levels

| Level | Use when | Examples |
|-------|----------|----------|
| **DEBUG** | Detailed diagnostics, useful only during development. **Disabled in production by default.** | Variable values, SQL queries, cache hit/miss |
| **INFO** | Normal operational events confirming the system works as expected | Request completed, job finished, service started |
| **WARN** | Something unexpected but the system recovered or can continue | Retry attempted, deprecated API called, slow query detected |
| **ERROR** | An operation failed and could not be completed. Every ERROR must be actionable | External service call failed after retries, database write failed |
| **FATAL** | The process cannot continue and will exit. Use extremely sparingly | Failed to bind port, required config missing at startup |

**Rules:**

- A 404 for a missing resource is INFO, not ERROR.
- Validation failures caused by user input are WARN at most, usually INFO.
- Every ERROR and FATAL log MUST include `error_message` (string) and, where available, `error_stack` (string).
If the logging library supports automatic error serialization (e.g., passing an error object that the library expands
into `error_message` and `error_stack` fields), use that mechanism — but verify the emitted JSON contains the canonical field names.
- If an error is caught and handled with a fallback, log at WARN, not ERROR.

## What to Log

- **Request/response boundaries:** method, path, status, `duration_ms`, request size.
- **State transitions:** job started/completed/failed, circuit breaker changes, cache invalidation.
- **Errors with full context:** the attempted operation, input parameters (sanitized), error message and type, retry count, stack trace for unexpected errors.
- **Security events:** authentication success/failure (without credentials), authorization denial, rate limiting triggered, admin operations.
- **Performance data:** external call durations, database query durations above threshold.

## What NOT to Log

- **NEVER log passwords, API keys, secrets, tokens (JWT, session, bearer), or private keys.**
- **NEVER log full request/response bodies that may contain `Authorization`, `Cookie`, `Set-Cookie`, or `X-API-Key` headers.**
- **NEVER log PII in plain text:** email addresses, phone numbers, physical addresses, SSNs, credit card numbers.
- **NEVER log at DEBUG level in production by default.** DEBUG must be gated behind a runtime flag.
- **NEVER log inside tight loops** (per-item in a batch). Log once before and once after with a count.
- **NEVER use `log.Fatal` or `log.Panic` in library code.** Return errors; let the caller decide.

## Agentic Directives

These rules are deterministic — apply them whenever writing or modifying code:

1. When creating any new HTTP/GraphQL handler, add structured logging middleware that logs: method, path/operation, status, `duration_ms`, `request_id`.
2. When adding a logger call, ALWAYS use structured key-value pairs. NEVER concatenate or interpolate variables into the message string.
3. When handling an error, log with at minimum: `level=error`, `msg=<static description>`, `error_message`, and all context IDs (`request_id`, `user_id`) available in scope.
4. When calling an external service, log before (at DEBUG) and after (ERROR on failure with `duration_ms`, INFO/DEBUG on success with `duration_ms`).
5. When a function receives a `context.Context` (Go) or request object (Node), extract the logger from it. NEVER create a new bare logger inside a handler.
6. NEVER log any variable whose name exactly matches or ends with: `password`, `secret`, `token`, `api_key`, `private_key`,
`secret_key`, `access_key`, `authorization`, `cookie`, `ssn`, `credit_card`, `card_number`.
When in doubt, omit the field rather than risk leaking sensitive data.
7. When adding retry logic, log each retry at WARN with `attempt_number` and `max_retries`.
8. When choosing a log level, ask: "Will someone be paged?" → ERROR. "Degradation?" → WARN. "Normal operation?" → INFO. "Only useful debugging?" → DEBUG.

## Go Patterns

- **Use `log/slog` (Go 1.21+) as the default.** Use `slog.NewJSONHandler` for production, `slog.NewTextHandler` for local development.
- **Propagate loggers via `context.Context`.** Use `slog.InfoContext(ctx, ...)` so OpenTelemetry bridges can extract trace/span IDs.
- **Never use the global `log` package** from the standard library. Always use `slog` or a structured alternative.
- **In tests, use `slog.New(slog.NewTextHandler(io.Discard, nil))` to suppress log output.**
- **Log at the point of handling, not at every intermediate layer.** Wrap errors with `fmt.Errorf("operation: %w", err)` and log once at the top-level handler.

## TypeScript / Node Patterns

- **Use `pino` as the default structured logger.**
- **Use `logger.child({...})` to create request-scoped loggers.** Never add fields to the root logger at runtime.
- **In Express/Fastify, attach the child logger to the request object in middleware.** All downstream code uses `req.log`.
- **Never use `console.log`, `console.error`, or `console.warn` in application code.** `console.*` is acceptable only in CLI tools and build scripts.
- **When logging errors, pass the Error object in a field:** `logger.error({ msg: "payment failed", err })`.
