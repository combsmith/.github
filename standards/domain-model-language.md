# Domain Model Language

A small language, written in YAML, that defines a bounded context so that a program can check it: its roles, types,
aggregates, state machines, commands and who may issue them, events, read models, policies, slices and example cases. It is the language that the
event-driven services standard ([#1878](https://github.com/combsmith/.github/pull/1878)) asks for
([#1877](https://github.com/combsmith/.github/issues/1877)).
Decision record: [`domain-model-language-adr.md`](../docs/initiatives/domain-model-language-adr.md).

- **Version:** 1.0. Every file names the version it is written in.
- **Schema:** [`domain-model/v1/domain-model.schema.json`](domain-model/v1/domain-model.schema.json) (JSON Schema, draft 2020-12).
- **Validator:** [`scripts/validate-domain-model.py`](../scripts/validate-domain-model.py).
- **Samples:** [`domain-model/examples/`](domain-model/examples/): a lending library, split into files, and a parcel locker, in one file.
- **Status:** built and tested here. No other repo is required to run it yet.

Three rules shape everything below.

1. **The language is generic.** It has no word from any business. The two samples share the schema and the validator
   and nothing else, and a test fails if a name from a sample appears in either.
2. **Nothing is defined in prose.** Free text is allowed in `description` fields only. A description never changes a
   result: a test removes and rewrites every one and compares the output. A rule can only be written as a typed
   expression, so a rule given as text is a structure error.
3. **Validation is deterministic.** The same files give the same output, byte for byte. The validator reads no clock,
   network, locale, environment variable or random source, and uses no floating point.

## Running the validator

```bash
pip install --require-hashes --only-binary :all: -r scripts/domain-model-requirements.txt
python3 scripts/validate-domain-model.py PATH [PATH ...]      # --format json for machines
python3 scripts/validate-domain-model.py --list-rules
```

`PATH` is one model: a single file, or a folder that holds one context document and its slice documents under
`slices/`. In a product repo that folder is `_bmad-output/planning-artifacts/event-model/<context>/`. A path must lie
inside the working directory (or the checkout that holds the validator): `..`, an absolute path or a link that leads
out of it is refused with exit code 2.

| Exit code | Meaning |
|---|---|
| 0 | Every model is valid |
| 1 | A model is invalid. Every problem is printed as `file:line:column: rule-id: message (at /path/in/file)` |
| 2 | Usage error, or a path that cannot be read. No verdict is given |
| 70 | A fault in the validator itself. The traceback is printed and no verdict is given |

The validator never repairs a file and never skips one. Problems are sorted by file, then position. Layers run in
order: strict YAML, then structure, then names and types, then rules, then cases. A layer runs only when the one before
it found nothing, so fix what is reported and run it again.

## Exploring a model

The explorer is a local page for a person who knows the business and not the YAML. It shows a model in words, lets
them act as a role, and shows what a changed rule would do.

```bash
python3 scripts/explore-domain-model.py --open PATH     # needs the same two packages as the validator
```

- **The model**: each aggregate with its state diagram, its rules as sentences, who may do what, and the slices that
  connect commands, events, read models and policies.
- **Try it**: choose a role and a start (nothing, or the history of a case), see what that role may do now and why
  not, issue a command, and see the events and the changed state, or the rule that refused it. Step back at any time.
- **What if**: change a limit, a comparison or a permission in a working copy. The page plays the same session before
  and after, and lists the cases whose outcome changes. It shows the change to the YAML, to copy or to save.
- **Save a case**: a session becomes a case in its slice's file, once the validator accepts it.

The validator's engine gives every answer, so the explorer and CI cannot disagree. The sentences are written by fixed
code. The explorer writes a file only when the person confirms a save, and keeps the file's comments and layout.

Limits:

- A model with problems found before its cases are run cannot be tried. The page lists the problems. A model whose
  cases fail can still be tried, and the failing cases stay visible in the problems list.
- The diagram is drawn up to 12 states. An aggregate with more than 12 states is shown as a list of its transitions.
- Whether a command is permitted can depend on a field that is not filled in yet. The page then says "depends" and
  names the field; it does not guess.
- An automation runs only when the person lets it. Translations are shown, not played, and queries are not run.
- A rule can be changed in place, not added, removed or given another form. Do that in the file and reload the page.
- A saved case holds the history of the instance its last command is about, and only that command. No case is saved
  while a changed rule is being tried.
- It is for one person on one computer. It listens on `127.0.0.1` only, and its address holds a key for that run.

Why it is built this way is in the [decision record](../docs/initiatives/domain-model-explorer-adr.md).

## Strict YAML

A file is one YAML document in UTF-8. These are rejected, because parsers disagree on them or because they hide what a
diff shows:

- duplicate keys, anchors, aliases, merge keys, explicit tags, and more than one document in a file
- null and empty values, and keys that are not strings
- floating-point numbers: write a decimal as a quoted string, `"12.50"`
- plain scalars that YAML 1.1 and YAML 1.2 read differently: `yes`, `no`, `on`, `off`, `y`, `n`, `0o17`, `08`, `0x1F`,
  `1_000`, `12:30`, and unquoted dates. Quote them.

Only three kinds of scalar exist: strings, the booleans `true` and `false`, and decimal integers. No key of the language
is one of the ambiguous words; that is why a transition names its `event`, not what it happens `on`.

## Documents

A **context document** holds the shared definitions. Every section is optional.

```yaml
language: "1.0"
context: lending-library        # kebab-case
description: free text          # allowed on every definition; never checked
roles: {}
enums: {}
values: {}
entities: {}
aggregates: {}
events: {}
commands: {}
read_models: {}
queries: {}
policies: {}
externals: {}
translations: {}
slices: {}                      # slices may be inline, or one file each
```

A **slice document** holds one slice and names its context:

```yaml
language: "1.0"
context: lending-library
slice: return-copy
type: state-change
command: ReturnCopy
cases: []
```

Names of types, aggregates, events, commands, read models, queries, policies, externals, translations and rejections
are `PascalCase` and share one namespace. Fields, enum members and roles are `snake_case`; roles have a namespace of
their own, so a role may share a word with an aggregate. Contexts, slices, cases,
invariants and preconditions are `kebab-case`. A field that the schema does not define is an error.

## Types

| Type | Written in case data as | Notes |
|---|---|---|
| `bool` | `true`, `false` | |
| `int` | `42` | Whole numbers of any size |
| `decimal` | `"12.50"` | Exact. Never a float |
| `text` | `"any text"` | |
| `date` | `"2026-03-16"` | A calendar date, with no time zone |
| `instant` | `"2026-03-16T09:00:00Z"` | A moment in UTC, to the second |
| `id` | `loan-1` | An opaque identifier. It can only be compared for equality |
| an enum | `overdue` | One of the declared members |
| a value type or entity | a mapping of its fields | |

A field is `{ type: T }`, with `optional: true` or `list: true` when it may be absent or holds several. There is no
"now": a date or instant is always a field of a command, an event or an external input.

```yaml
enums:
  CopyCondition:
    values: [good, scuffed, damaged]

values:
  Fee:                          # a constrained scalar
    base: decimal               # int, decimal, text, date or instant
    scale: 2                    # decimal: at most this many decimal places (required)
    min: "0.00"                 # int, decimal, date, instant: min, max
    max: "500.00"
  Isbn:
    base: text
    pattern: "[0-9]{13}"        # text: min_length, max_length, pattern (must match the whole text)
  LoanPeriod:                   # a record
    fields:
      starts_on: { type: date }
      due_on: { type: date }
    invariants:
      - name: due-date-is-after-the-start
        rule: { lt: [{ ref: self.starts_on }, { ref: self.due_on }] }

entities:
  Renewal:                      # a record with an identity; unique within a list
    identity: renewal_id
    fields:
      renewal_id: { type: id }
      renewed_on: { type: date }
      due_on: { type: date }
```

A pattern is a sequence of characters and character classes, each with an optional repetition (`*`, `+`, `?`, `{m}`,
`{m,}`, `{m,n}`), and may use `.`, `\d`, `\w` and `\s` (ASCII). Write `\` before any other special character to mean
the character itself. Groups, alternation, anchors, lookaround and back-references are rejected. The validator matches
a pattern itself, in time that grows with the length of the pattern times the length of the text, whatever the pattern.

## Rules

A rule is a mapping with exactly one key, the operator. Operands are rules too. There are no strings to parse, no
functions, no loops and no recursion, so every rule has a type that is known before any data exists, evaluation always
ends, and nothing a rule does can change anything. Operands of one operator must have the same type: there is no
implicit conversion, and `to_decimal` is the only explicit one.

| Operator | Form | Result |
|---|---|---|
| Literals | `{ bool: true }`, `{ int: 3 }`, `{ decimal: "0.25" }`, `{ text: "a" }`, `{ date: "2026-01-31" }`, `{ instant: "2026-01-31T00:00:00Z" }`, `{ enum: CopyCondition.good }` | That type |
| `ref` | `{ ref: state.period.due_on }` | The field's type |
| `and`, `or` | `{ and: [a, b, ...] }` | bool |
| `not` | `{ not: a }` | bool |
| `implies` | `{ implies: [a, b] }` | bool |
| `eq`, `ne` | `{ eq: [a, b] }`: any scalar or enum | bool |
| `lt`, `lte`, `gt`, `gte` | `{ lt: [a, b] }`: int, decimal, date or instant | bool |
| `add`, `mul` | `{ add: [a, b, ...] }`: int or decimal | Same type |
| `sub`, `neg` | `{ sub: [a, b] }`, `{ neg: a }` | Same type |
| `to_decimal` | `{ to_decimal: an_int }` | decimal |
| `add_days` | `{ add_days: [a_date, an_int] }` | date |
| `days_between` | `{ days_between: [from_date, to_date] }` | int |
| `length` | `{ length: a_text }` | int |
| `count` | `{ count: a_list }` | int |
| `contains` | `{ contains: [a_list, item] }` | bool |
| `one_of` | `{ one_of: { value: a, of: [b, c] } }` | bool |
| `all`, `any` | `{ all: { in: a_list, as: name, holds: a_bool } }` | bool |
| `sum` | `{ sum: { in: a_list, as: name, of: a_number } }` | int or decimal |
| `present` | `{ present: an_optional }` | bool |
| `or_else` | `{ or_else: [an_optional, fallback] }` | The inner type |
| `unwrap` | `{ unwrap: { of: an_optional, as: name, then: a, else: b } }` | Type of `then` and `else` |
| `if` | `{ if: { cond: a_bool, then: a, else: b } }` | Type of `then` and `else` |
| `match` | `{ match: { value: an_enum, cases: { member: a, ... } } }` | Type of the cases |
| `record` | `{ record: { type: LoanPeriod, fields: { starts_on: a, due_on: b } } }` | That record type |

There is no division, so decimal arithmetic is exact at any size. A `match` must name every member of its enum, and
only members: there is no default branch. An optional value can only be used through `present`, `or_else` or `unwrap`.
A name bound with `as` must not hide a name already in scope.

What a rule may refer to depends on where it is written:

| Where | In scope |
|---|---|
| Invariant of a value type or entity | `self` |
| Invariant of an aggregate | `state` |
| Transition guard, event change | `state` (before the event), `event`. A creating event has no `state` |
| Command precondition, `emits` | `command`, `state` (before the command). A creating command has no `state`. `issuer` where every issuer is in a role: see [who may issue a command](#who-may-issue-a-command) |
| Projection | `event`; an `update` also has `row` |
| Query `where` | `row`, `parameters` |
| Policy | `event`; with `reads`, also `row` |
| Translation | `external` |

## Aggregates and state machines

```yaml
aggregates:
  Loan:
    identity: loan_id                 # a required state field of type id
    state:
      loan_id: { type: id }
      stage: { type: LoanStage }
      period: { type: LoanPeriod }
      renewals: { type: Renewal, list: true }
      fee_charged: { type: Fee }
    invariants:
      - name: at-most-two-renewals
        rule: { lte: [{ count: { ref: state.renewals } }, { int: 2 }] }
    lifecycle:
      field: stage                    # a required state field of an enum type; its members are the states
      initial: on_loan
      terminal: [closed, written_off]
      transitions:
        - { from: on_loan, to: on_loan, event: LoanRenewed }
        - from: on_loan
          to: closed
          event: CopyReturned
          guard: { eq: [{ ref: event.fee }, { decimal: "0.00" }] }
        - from: on_loan
          to: fee_due
          event: CopyReturned
          guard: { gt: [{ ref: event.fee }, { decimal: "0.00" }] }
    refusals:                         # the rejections the aggregate itself gives
      absent: LoanNotFound            # the command needs an instance and there is none
      present: LoanAlreadyExists      # the command creates an instance that exists
      transition: LoanStageForbidsThis  # no transition allows the event in this state
      forbidden: LoanChangeNotPermitted # the issuer is not permitted to issue the command
```

- An event marked `creates: true` puts a new instance in the `initial` state. It triggers no transition.
- Every other event must trigger at least one transition, so the states that allow it are written down. An event that
  keeps the state is a transition from a state to itself.
- Only a transition changes the lifecycle field. Only a creating event sets the identity.
- Exactly one transition may fire for a state and an event. Two transitions for the same pair each need a guard.

### An aggregate without a lifecycle

An aggregate that has no real states leaves out `lifecycle`. Do not invent a one-state enum for it.

```yaml
aggregates:
  Edition:                            # a catalogue entry: catalogued once, then shelved any number of times
    identity: edition_id
    state:
      edition_id: { type: id }
      isbn: { type: Isbn }
      name: { type: text }
      shelf: { type: text, optional: true }
    refusals:
      absent: EditionNotFound
      present: EditionAlreadyCatalogued
```

What holds for it:

- It still has an identity, at least one creating event, and a source for every state field. Invariants, the identity
  rules and the naming rules apply as for any aggregate.
- A creating event makes the instance, once. A creating event for an instance that exists is not a possible history,
  and a creating command for it is rejected with `refusals.present`.
- Every other event applies to an instance that exists, at any time and any number of times. Nothing but a
  precondition of a command stops it, and the instance never ends.
- An event for an instance that does not exist is not a possible history (`case/given-not-possible`). A command for
  it is rejected with `refusals.absent`.
- `refusals` never names `transition` here: it is an error without a lifecycle, and required with one
  (`aggregate/transition-refusal`). `forbidden` does not depend on the lifecycle.
- When some events are allowed only some of the time, that is a state: declare a lifecycle.

## Events and commands

An event says which aggregate it belongs to, what it carries and what it changes. A change is one of `set` with `to`,
`clear` (an optional field), `append` with `item` (a list), or `remove` with `as` and `where` (a list).
`changes` is required on every event. An event that changes no state field says so with `changes: []`; leaving the
key out is an error (`schema/missing-field`).

```yaml
events:
  LoanRenewed:
    aggregate: Loan
    fields:
      loan_id: { type: id }           # every event and command carries the aggregate's identity field
      renewal: { type: Renewal }
    changes:
      - { append: renewals, item: { ref: event.renewal } }
      - set: period
        to:
          record:
            type: LoanPeriod
            fields:
              starts_on: { ref: state.period.starts_on }
              due_on: { ref: event.renewal.due_on }
```

A command names its aggregate, who may issue it, how it handles a repeat, its fields, its preconditions and the events it emits. Every field of an emitted event
is given a value by a rule over the command and the state, so every event field has a source. The identity of an
emitted event is always the command's own: `{ ref: command.<identity> }`.

```yaml
commands:
  RenewLoan:
    aggregate: Loan
    issued_by: { roles: [borrower, librarian] }   # required: see "Who may issue a command"
    repeat: { by: key }                           # required: see "When a command is sent twice"
    fields:
      loan_id: { type: id }
      renewal_id: { type: id }
      renewed_on: { type: date }
      extra_days: { type: LoanDays }
    requires:
      - name: fewer-than-two-renewals-so-far
        rule: { lt: [{ count: { ref: state.renewals } }, { int: 2 }] }
        rejection: RenewalLimitReached
    emits:
      - event: LoanRenewed            # an emit may carry `when`, a bool rule
        with:
          loan_id: { ref: command.loan_id }
          renewal:
            record:
              type: Renewal
              fields:
                renewal_id: { ref: command.renewal_id }
                renewed_on: { ref: command.renewed_on }
                due_on: { add_days: [{ ref: state.period.due_on }, { ref: command.extra_days }] }
```

**How a command is decided.** The steps are fixed, so the outcome is a function of the history and the command:

1. A command whose issuer is not permitted is rejected with `refusals.forbidden`. This comes first and reads no
   state, so an issuer who is not permitted learns nothing about the instance, not even whether it exists.
2. A creating command on an instance that exists is rejected with `refusals.present`. Any other command on an
   instance that does not exist is rejected with `refusals.absent`.
3. Preconditions are checked in the order written. One limited with `for` is skipped when the issuer is not in one of
   its roles. The first one that is false rejects with its `rejection`.
4. Each `emits` entry whose `when` is true, or absent, builds its event from the command and the state before the
   command, then applies it. If no transition allows an event, the whole command is rejected with
   `refusals.transition` and nothing is emitted. An aggregate without a lifecycle has no transitions, so this
   rejection cannot happen there.
5. After each event, every constraint and invariant must hold. A break here is not a rejection: it is a fault in the
   model, reported as `case/invariant-violated`. Declare the precondition that prevents it.

Names follow [`cqrs.md`](../docs/agents/cqrs.md): a command is an imperative verb and a noun (`ReturnCopy`), an event
a noun and a past-tense verb (`CopyReturned`), a query starts with `Get`, `List`, `Search` or `Count`.

## Who may issue a command

This is a business rule, like a precondition: which role may do what. It is not authentication. The language has no
accounts, credentials, tokens or sessions, and it does not say how a service learns that a person holds a role.

A context declares its **roles**. A role is the capacity in which someone acts: one person may hold several, and a
case names the one they act in. A role carries a description and nothing else.

```yaml
roles:
  librarian:
    description: Staff at the desk.
  borrower: {}
```

Every command says who may issue it, with `issued_by`. Leaving it out is an error (`schema/missing-field`): nothing
is open to everyone unless the model says so.

| `issued_by` | Who may issue the command |
|---|---|
| `{ roles: [borrower, librarian] }` | Someone acting in one of these roles |
| `{ roles: [librarian], automation: true }` | One of these roles, or an automation |
| `{ automation: true }` | Only an automation |
| `{ anyone: true }` | Anyone: every role, every automation, and a person with no role. It stands alone |

**Automations.** A policy or a translation issues its command as an automation, never in a role. So it may issue
only a command whose `issued_by` has `automation: true` or `anyone: true` (`command/automation-not-permitted`).
`automation: true` also covers an automation outside the model, such as a scheduled run, so the validator does not
ask that a policy or translation in the model issues the command. An automation has no identity.

**The refusal.** A command that does not say `anyone: true` is restricted. An aggregate with a restricted command
names `refusals.forbidden`, the rejection for an issuer who is not permitted; an aggregate with none must not name it
(`aggregate/forbidden-refusal`). It is step 1 of [how a command is decided](#events-and-commands), before every
other refusal.

**Rules about the issuer.** A precondition may be limited to some of the permitted roles with `for`, and a rule may
read the issuer's identity, `issuer.id`, of type `id`. That is enough for a rule such as "a borrower renews only a
loan they hold, a librarian renews any":

```yaml
commands:
  RenewLoan:
    aggregate: Loan
    issued_by: { roles: [borrower, librarian] }
    repeat: { by: key }
    fields:
      loan_id: { type: id }
    requires:
      - name: a-borrower-renews-only-a-loan-they-hold
        for: [borrower]               # skipped for a librarian
        rule: { eq: [{ ref: issuer.id }, { ref: state.member_id }] }
        rejection: LoanHeldByAnotherBorrower
    emits:
      - event: LoanRenewed
        with:
          loan_id: { ref: command.loan_id }
```

- `for` lists roles that are declared and that `issued_by` permits (`ref/unresolved`, `command/precondition-role`).
- `issuer` is in scope only where every issuer the rule can meet is in a role, because only a role has an identity:
  in a precondition with `for`, and, when `issued_by` is `roles` alone, in every precondition and in `emits`. Anywhere
  else a reference to it is `expr/unknown-root`.
- `issuer` has one field, `id`. An emitted event can record it: `renewed_by: { ref: issuer.id }`.
- The identity is an input, like a date. The model does not say where it comes from or that it is genuine.

**In a case,** `issuer` says who issues the command, in one of three forms:

| `issuer` | Who |
|---|---|
| `{ role: borrower }` or `{ role: borrower, id: member-1 }` | Someone acting in that role |
| `{ automation: true }` | An automation |
| `{ anyone: true }` | A person with none of the declared roles |

A case gives `id` exactly when a rule that applies to that issuer reads `issuer.id`, and never for an issuer who is
refused (`case/issuer-identity`). Every restricted command needs a case in which the issuer is refused
(`case/issuer-refusal-not-covered`). The validator runs it: the case counts only when the rules reject the command
at step 1, so a precondition that happens to give the same rejection name does not cover it.

**A case for every permitted role.** Each role that a command lists under `issued_by.roles` needs a state change
case in which that role issues the command and it is accepted (`case/issuer-role-not-covered`). A role listed by
mistake is found this way: someone has to write down that the role does this, and the rules have to agree.

- The validator runs the case. It counts only when the issuer is `{ role: ... }` with that role and the rules accept
  the command. A case in which the role is rejected does not count, and nor does one issued by another role.
- The finding points at the role in the list and names the command and the role.
- `anyone: true` lists no role, so no role needs a case. The slice still needs one accepted case, by any issuer.
- `automation: true` needs no accepted case of its own. Only the listed roles do. A case may still show one, with
  `issuer: { automation: true }`.

## When a command is sent twice

Delivery is at least once, so a service can receive the same command twice. A **repeat** is the same command id, sent
again by the same issuer. Every command says how it handles one, with `repeat`. Leaving it out is an error
(`schema/missing-field`); there is no default.

| `repeat` | What a repeat does | What the validator does |
|---|---|---|
| `{ by: key }` | The service records the command id. A repeat returns the first result and stores no new event | Nothing is run: the record answers, not a rule |
| `{ by: nature }` | The state already shows the result, for good. The repeat is accepted and emits nothing | Runs the repeat and expects acceptance with no event; then looks for a late repeat that emits an event |
| `{ by: refusal, rejection: LoanAlreadyExists }` | The state refuses the repeat with that rejection, for good | Runs the repeat and expects that rejection; then looks for a late repeat that emits an event |

```yaml
commands:
  WriteOffLoan:
    aggregate: Loan
    issued_by: { roles: [librarian] }
    repeat: { by: nature }            # written_off is terminal, so the result holds for good
    fields:
      loan_id: { type: id }
      written_off_on: { type: date }
    emits:
      - event: LoanWrittenOff         # nothing is emitted when the loan is written off already
        when: { ne: [{ ref: state.stage }, { enum: LoanStage.written_off }] }
        with:
          loan_id: { ref: command.loan_id }
          written_off_on: { ref: command.written_off_on }
```

**No repeat case is written.** The validator derives it. After every state change case whose command is accepted
and emits an event, it issues the same command again, by the same issuer, on the state the case left, and holds the
outcome to the declaration (`case/repeat-mismatch`). A command declared safe by nature that would emit an event the
second time fails, as does a refusal that names another rejection than the rules give. Deriving the repeat was chosen
over a written case because a written one adds nothing the validator does not know: its `given` is the accepted
case, its `when` is the same command, and its `then` is the declaration.

- Every accepted case is repeated, not one chosen case, so a declaration must hold wherever a case shows the command
  accepted. The finding points at the case.
- A case that is accepted and emits nothing is not repeated: the state is unchanged, so the repeat is the first
  command again.
- The repeat is not a case. It covers no transition and no role.
- A step of the repeat that breaks an invariant or a constraint is a mismatch too. The command needs `by: key`, or a
  precondition that refuses the repeat.

### A repeat that arrives late

A repeat can arrive after other commands have changed the state. **The rule for authors: `by: nature` and
`by: refusal` are right only when no later command can make the repeat act again. Otherwise use `by: key`.** Two
commands that break it:

- `ShelveEdition` with `by: nature`. Shelve on A, shelve on B, and a late repeat of "shelve on A" moves the edition
  back. The sample records it by key.
- A command that suspends with `by: refusal`, in a model where a suspension can be lifted. Suspend, reinstate, and a
  late repeat of "suspend" suspends again.

`WriteOffLoan` above keeps the rule: `written_off` is terminal, so no command leaves it.

The validator looks for a breach and reports one it finds (`case/late-repeat`). Once every case passes, for each
state change case whose command is accepted, emits an event and is not recorded by key, it:

1. Starts from the state the case left.
2. Sends later commands to that same instance, and keeps each one the rules accept with an event. The later commands
   are the command of every state change case on the aggregate, with its data and issuer, and every command
   **read back** from a `given` event: where a command's `emits` entry copies every command field into the event
   with a plain `{ ref: command.<field> }`, the event gives the command that emits it, by each permitted issuer the
   cases show for that command. A command read back is dropped when its data breaks a constraint of the command's
   fields.
3. After each later command, issues the first command again, with the same data and issuer. If it is accepted and
   emits an event, the declaration is wrong.

The search is breadth first, in the order the cases are written, so the shortest sequence is the one reported. It
goes at most 3 later commands deep and looks at no more than 64 different states for each case; a state already
seen is not looked at again. It is reported once for a command, at the command's `repeat`, and the message names
the whole sequence: the case, each later command with its data, issuer and origin, and the events the repeat emits.
Every step of a reported sequence was run against the rules, so a finding is always a sequence the model allows.

- **Only an emitted event counts.** A late repeat that is refused changes nothing, so it is not reported, even when
  the rejection is not the one `repeat` names or the command is declared safe by nature. The named rejection is
  held only for the repeat straight after the case. A late repeat that is accepted with no event is not reported
  either, nor is one that stops at a step the rules do not allow, such as a broken invariant: nothing is stored.
- **To fix a finding** declare `by: key`, or add a rule that stops the repeat for good, such as a precondition that
  refuses a command dated before the last change.
- **Finding nothing proves nothing.** The search reaches only what the cases and their histories show. See
  [What is not checked](#what-is-not-checked).

**What the service does, and the model does not say.** These belong to the
event-driven services standard, and nothing in a model expresses them:

- The same command id with different content is an error, not a repeat.
- Only an accepted command is recorded. A rejected command may be sent again and is decided again.
- A command issued by an automation gets a stable id from the id of the event that triggered it and the name of the
  automation, so a redelivered event gives the same command id. A policy reacts to one event and issues at most one
  command, so those two are enough and the language adds nothing for it. A translation does the same with the
  identity of the input it translates.
- Where the record of command ids is kept, what a key looks like, how long it is kept and how a command travels.

## Read models, queries, policies and translations

```yaml
read_models:
  OpenLoans:
    key: loan_id                      # a required scalar field; the key expression gives its value
    fields:
      loan_id: { type: id }
      due_on: { type: date }
      is_overdue: { type: bool }
    projections:
      - event: CopyLent
        action: insert                # sets every required field; the row must be new
        key: { ref: event.loan_id }
        set:
          due_on: { ref: event.period.due_on }
          is_overdue: { bool: false }
      - event: LoanMarkedOverdue
        action: update                # the row must exist; may read `row`
        key: { ref: event.loan_id }
        set:
          is_overdue: { bool: true }
      - { event: CopyReturned, action: delete, key: { ref: event.loan_id } }

queries:
  CountOverdueLoans:
    read_model: OpenLoans
    where: { ref: row.is_overdue }

policies:
  SuspendBorrowerOfWrittenOffLoan:    # event -> read model -> command
    event: LoanWrittenOff
    reads: { read_model: LoanBorrowers, key: { ref: event.loan_id } }   # optional; no row, no command
    issues: SuspendMembership         # `when`, a bool rule, is optional; the command permits an automation
    with:
      member_id: { ref: row.member_id }
      suspended_on: { ref: event.written_off_on }

externals:
  DropBoxScan:                        # input from outside the context
    fields:
      loan_id: { type: id }
      scanned_on: { type: date }
      looks_damaged: { type: bool }

translations:
  RecordDropBoxReturn:
    from: DropBoxScan
    issues: ReturnCopy
    with:
      loan_id: { ref: external.loan_id }
      returned_on: { ref: external.scanned_on }
      condition:
        if:
          cond: { ref: external.looks_damaged }
          then: { enum: CopyCondition.damaged }
          else: { enum: CopyCondition.good }
```

Every field has a source: a state field is set by an event, an event field by the command that emits it, a read model
field by a projection, and a command field by whoever issues it: a person in a role, a policy or a translation. An event that no
command emits is an error.

## Slices and cases

A slice is one story. Its cases are examples that the validator runs against the rules above. A case never defines a
rule: it states an outcome, and it fails when the rules give a different one.

| Slice `type` | Names | A case has | `then` |
|---|---|---|---|
| `state-change` | `command` | `given` events (optional), `issuer`, `when` the command's fields | `rejected: Name`, or `events` (empty when every `when` is false) and optionally the whole `state` |
| `state-view` | `read_model` | `given` events | `rows`, all of them |
| `automation` | `policy` | `given` events (optional), `when` one event | `commands`, possibly empty |
| `translation` | `translation` | `when` the external input's fields | `commands` |

```yaml
language: "1.0"
context: lending-library
slice: mark-loan-overdue
type: state-change
description: The date is an input. Nothing here reads a clock.
command: MarkLoanOverdue
cases:
  - name: a-loan-is-overdue-the-day-after-it-was-due
    given:
      - event: CopyLent
        with:
          loan_id: loan-1
          member_id: member-1
          isbn: "9780000000019"
          period: { starts_on: "2026-03-02", due_on: "2026-03-16" }
    issuer: { automation: true }
    when: { loan_id: loan-1, as_of: "2026-03-17" }
    then:
      events:
        - event: LoanMarkedOverdue
          with: { loan_id: loan-1, as_of: "2026-03-17" }
  - name: a-loan-is-not-overdue-on-its-due-date
    given:
      - event: CopyLent
        with:
          loan_id: loan-1
          member_id: member-1
          isbn: "9780000000019"
          period: { starts_on: "2026-03-02", due_on: "2026-03-16" }
    issuer: { automation: true }
    when: { loan_id: loan-1, as_of: "2026-03-16" }
    then:
      rejected: LoanNotYetDue
  - name: only-the-nightly-run-marks-a-loan-overdue
    issuer: { role: librarian }       # not permitted; no `given` is needed, the issuer is refused first
    when: { loan_id: loan-1, as_of: "2026-03-17" }
    then:
      rejected: LoanChangeNotPermitted
```

- Case data is checked against the declared types, constraints and invariants. Use invented values, never personal
  data or secrets.
- The `given` events must be a history the rules allow, for every aggregate instance they mention.
- Every command, read model, policy and translation has exactly one slice. A state change slice has an accepted case,
  a case for each rejection its command declares, an accepted case for each role the command lists and, when the
  command is restricted, a case in which the issuer is refused. The repeat of a command needs no case: the validator
  [derives it](#when-a-command-is-sent-twice).

### Every transition and every policy outcome needs a case

A model with a transition or a policy outcome that no case shows is invalid.

- **A transition is covered** when a `state-change` case has its command accepted and an event that the command emits
  fires that transition. The command in `when` must cause it (`case/transition-not-covered`).
- **Each entry under `transitions` is one transition.** Two entries with the same `from`, `to` and `event` that
  differ by guard are two transitions, and each needs a case that makes its own guard true.
- **A `given` history does not count.** A transition that is taken only while the `given` events are replayed is not
  covered. Nor is one in a case whose command is rejected, or one that only a `state-view` or `automation` case
  passes through.
- **A transition that no command can fire** cannot be covered, so it is reported. A guard that is never true is found
  this way.
- **A policy has one outcome, or two.** It issues its command. If it has a `when`, it also issues nothing because the
  `when` is false. Each needs an `automation` case with that result (`case/policy-outcome-not-covered`). A case in
  which a policy with `reads` issues nothing because the row does not exist shows neither outcome.
- Coverage is reported only when every case passes, like every later layer. The finding points at the transition or
  the policy and names it.

## What is checked

Each row is a rule id and what must hold. `--list-rules` prints the same list. Each rule has a valid and an invalid
fixture, defined in [`test/domain-model/rule_fixtures.py`](../test/domain-model/rule_fixtures.py) as a small edit to one
base model.

### Strict YAML

| Rule | What must hold |
|---|---|
| `yaml/syntax` | The file is well-formed YAML. |
| `yaml/multiple-documents` | A file holds exactly one YAML document. |
| `yaml/duplicate-key` | A mapping does not repeat a key. |
| `yaml/anchor` | Anchors are not used. |
| `yaml/alias` | Aliases are not used. |
| `yaml/merge-key` | Merge keys are not used. |
| `yaml/tag` | Explicit tags are not used. |
| `yaml/non-string-key` | Mapping keys are strings. |
| `yaml/null` | Null and empty values are not used. |
| `yaml/float` | Floating-point numbers are not used; a decimal is a quoted string. |
| `yaml/ambiguous-scalar` | A plain scalar that YAML versions read differently is quoted. |

### Structure (JSON Schema)

| Rule | What must hold |
|---|---|
| `language/unsupported` | The file names a language version this validator supports. |
| `schema/unknown-field` | No field is present that the schema does not define. |
| `schema/missing-field` | Every required field is present. |
| `schema/type` | A value has the kind the schema asks for. |
| `schema/value` | A value has an allowed form. |
| `schema/name` | A declared name has the form its kind requires. |

Every pattern in the schema ends in `$(?!\n)`. In JSON Schema's own dialect `$` is the end of the text. In Python it
also matches just before a final newline, so `$` alone would let a quoted name such as `"Urgency\n"` through; the
lookahead closes that in both.

### Meaning: names and types

| Rule | What must hold |
|---|---|
| `model/context-count` | A model directory holds exactly one context document. |
| `model/slice-context` | A slice document names the context it belongs to. |
| `name/duplicate` | A name is declared once. |
| `name/command-form` | A command is named as an imperative verb and a noun. |
| `name/event-form` | An event is named as a noun and a past-tense verb. |
| `name/query-form` | A query name starts with Get, List, Search or Count. |
| `ref/unresolved` | A reference names something that is declared. |
| `type/recursive` | A record type does not contain itself. |
| `value/shape` | A value type is a constrained scalar or a record, not both. |
| `value/constraint` | A constraint fits its base type and can be met. |
| `entity/identity` | An entity names a required id field as its identity. |

### Meaning: rules

| Rule | What must hold |
|---|---|
| `expr/unknown-root` | A rule refers only to the data in scope where it is written. |
| `expr/unknown-field` | A rule refers only to fields that exist. |
| `expr/shadowed-name` | A bound name does not hide a name already in scope. |
| `expr/literal` | A literal is a real value of its type. |
| `expr/type` | The operands and the result of a rule have the required types. |
| `expr/assignment` | A value given to a field has the field's type. |
| `enum/unknown-member` | An enum member that is used is declared. |
| `enum/non-exhaustive` | A match on an enum covers every member. |

### Meaning: aggregates and state machines

| Rule | What must hold |
|---|---|
| `aggregate/identity` | An aggregate names a required id state field as its identity. |
| `aggregate/identity-missing` | Its commands and events carry the aggregate's identity field. |
| `aggregate/no-creating-event` | An aggregate has an event that creates it. |
| `aggregate/transition-refusal` | An aggregate names a transition refusal exactly when it has a lifecycle. |
| `aggregate/forbidden-refusal` | An aggregate names a forbidden refusal exactly when one of its commands restricts who may issue it. |
| `machine/field` | The lifecycle field is a required state field of an enum type. |
| `machine/unreachable-state` | Every state can be reached from the initial state. |
| `machine/dead-end` | A state with no way out is declared terminal. |
| `machine/terminal-transition` | No transition leaves a terminal state. |
| `machine/ambiguous-transition` | At most one transition can fire for a state and an event. |
| `machine/untriggered-event` | Every event that does not create the aggregate triggers a transition. |
| `machine/creating-trigger` | An event that creates the aggregate does not trigger a transition. |
| `machine/foreign-trigger` | A transition is triggered by an event of its own aggregate. |
| `event/creation-incomplete` | A creating event sets every required state field. |
| `event/sets-lifecycle-field` | Only transitions change the lifecycle field. |
| `event/changes-identity` | Only a creating event sets the identity field. |
| `event/creation-identity` | A creating event sets the identity from its own identity field. |
| `event/duplicate-change` | An event changes a state field at most once. |
| `event/change-target` | A change fits its target: append and remove need a list, clear an optional. |
| `command/creation-order` | A creating event is emitted first and always. |
| `command/foreign-event` | A command emits only events of its own aggregate. |
| `command/event-identity` | An emitted event carries the identity its command names. |
| `command/precondition-role` | A precondition is limited only to roles that may issue its command. |
| `command/automation-not-permitted` | A policy or translation issues only a command that an automation may issue. |

### Meaning: sources, read models and slices

| Rule | What must hold |
|---|---|
| `source/missing-field` | A mapping gives a value to every required field of its target. |
| `source/unknown-field` | A mapping names only fields of its target. |
| `source/unsourced-field` | Every state and read model field is set by some event. |
| `source/unsourced-event` | Every event is emitted by some command. |
| `read-model/key` | A read model names a required scalar field as its key. |
| `projection/sets-key` | A projection does not set the key field; the key expression does. |
| `slice/unsliced-element` | Every command, read model, policy and translation has a slice. |
| `slice/duplicate-element` | An element has one slice. |
| `slice/missing-accepted-case` | A state change slice has a case that is accepted. |
| `slice/rejection-not-covered` | Every rejection a command declares has a case. |

### Meaning: cases, run against the rules

| Rule | What must hold |
|---|---|
| `case/duplicate-name` | Case names are unique in a slice. |
| `case/data` | Case data fits the declared types and constraints. |
| `case/unknown-rejection` | A case expects only a rejection its command can give. |
| `case/foreign-event` | A state change case is given only events of the command's aggregate. |
| `case/given-not-possible` | The given events are a history the rules allow. |
| `case/ambiguous-transition` | Exactly one transition fires for each event in a case. |
| `case/invariant-violated` | No step of a case breaks an invariant or a constraint. |
| `case/projection-conflict` | A projection inserts only new rows and updates or deletes existing ones. |
| `case/evaluation-error` | Every rule in a case evaluates to a value. |
| `case/then-mismatch` | The outcome a case expects is the outcome the rules give. |
| `case/transition-not-covered` | Every transition is fired by the command of a state change case. |
| `case/policy-outcome-not-covered` | Every outcome of a policy is shown by an automation case. |
| `case/issuer-identity` | A case gives the issuer's identity exactly when a rule that applies to the issuer reads it. |
| `case/issuer-refusal-not-covered` | Every command that restricts who may issue it has a case in which the issuer is refused. |
| `case/repeat-mismatch` | A command issued again after a case accepts it does what its 'repeat' declares. |
| `case/late-repeat` | A repeat that is safe by nature or refused emits no event after the later commands the cases reach. |
| `case/issuer-role-not-covered` | Every role that may issue a command has a case in which that role issues it and it is accepted. |

## What is not checked

The validator proves what the table above says and no more.

- **Invariants hold on the cases, not on every reachable state.** There is no model checking. A command that can
  break an invariant from a state no case reaches is not found.
- **Guards are compared, not solved.** Two transitions for one state and event are rejected when one has no guard or
  both have the same guard. Guards that differ but overlap are found only when a case makes both true.
- **Coverage stops at transitions, rejections, policy outcomes, permitted roles and the refusal of an issuer.** The
  validator asks for an accepted case for each command and for each role the command lists, a case for each declared
  rejection, each transition and each policy outcome, and a refused issuer for each restricted command. It does not
  ask for a case on every conditional `emits`, every branch of an `if` or `match`, every bound of a constraint, every
  projection or every event of an aggregate without a lifecycle. Nor does it ask for a case where a policy reads a
  row that does not exist, for the aggregate's other refusals (`absent`, `present`, `transition`), or for each kind
  of issuer that is not permitted.
- **A permitted role is shown once, and an automation not at all.** One accepted case for a role covers it. The
  validator does not ask for that role on every transition, every conditional `emits` or every precondition limited
  to it with `for`. It does not ask for an accepted case issued by an automation where a command says
  `automation: true`, or for a case by each declared role where a command says `anyone: true`. A role that is
  permitted by mistake and has an accepted case written for it is not found.
- **No authentication.** The language says which role may issue a command. It does not say who holds a role, how a
  service establishes that, or that an issuer's identity is genuine. Credentials, tokens, sessions and identity
  providers are outside it.
- **A rule sees the issuer's role and identity, nothing more.** A rule that needs anything else about the issuer,
  such as their branch, their rank or the state of their own record in another aggregate, cannot be written. A
  command field can carry such a fact, but nothing ties that field to the issuer. Roles have no hierarchy: a role
  that may do everything another may is listed wherever the other is. A conditional `emits` cannot be limited to a
  role.
- **Automations are one kind of issuer.** A command permits every automation or none. The validator does not tell
  one policy from another, and does not ask that a command marked `automation: true` is issued by a policy or
  translation in the model.
- **A late repeat is looked for only where the cases lead. Passing is not proof.** The rule is the author's to
  keep: `by: nature` and `by: refusal` are right only when no later command can make the repeat act again;
  otherwise use `by: key`. The validator finds a breach only through a sequence it can build: it starts from the
  state an accepted case leaves, uses only commands with the data a case issues or a `given` event gives back, goes
  at most 3 later commands deep and looks at no more than 64 states for each case. It misses a later command that
  no case issues and no history shows, such as a move to a shelf that no case names; a command whose event does not
  hold a copy of every command field and so cannot be read back; a later command that needs another issuer than the
  cases show for it; a sequence longer than 3 commands; and a state that only a case's `given` reaches. A late
  repeat that is refused is not compared with the rejection `repeat` names.
- **A repeat is shown on the cases, and `by: key` is not shown at all.** For `by: nature` and `by: refusal` the
  validator runs the repeat straight after each accepted case, and the bounded search above is all it does for a
  repeat that arrives later. For `by: key` it checks only that the declaration is there. That the service records the command id, returns the first result,
  stores no new event, treats the same id with other content as an error and records only accepted commands is code,
  and no case runs it. The validator does not ask why a command that could be refused or is safe by nature says
  `by: key`.
- **Command ids are not in the model.** A case has no command id, so "the same id" is always taken to mean the same
  command by the same issuer. How an id is made, for a person or for an automation, how long a record is kept, and
  where, are outside the language.
- **Who may read is not modelled.** A query and a read model declare no roles. No case runs a query, so a read
  permission would be declared and never checked; it is left out until queries are run.
- **Names are checked by shape.** It knows past forms by their ending and a fixed word list. It cannot tell that a
  word is a verb, so `OrderShipment` passes as a command whatever it means.
- **Queries are type-checked, not run.** No case evaluates a `where`.
- **One step at a time.** A policy is checked from event to command. Chains across aggregates, ordering between
  instances, timing and delivery are not modelled.
- **One context.** A model cannot refer to another context.
- **No runtime concerns.** The event envelope (`event_id`, `correlation_id` and the rest in `cqrs.md`), storage
  and versions of stored events are outside the language. Idempotency is inside it only as far as
  [a command's `repeat`](#when-a-command-is-sent-twice) goes.
- **Patterns** are matched by the validator's own matcher on the subset above. Another engine may differ on an edge
  case, such as what `\w` or `.` accepts.
- **Numbers have no size limit.** Overflow in the language a service is written in is not modelled.

## Versions

- `language` is `major.minor`. The validator accepts the versions it knows and rejects every other one.
- A minor version only adds: a model that was valid stays valid and means the same.
- Anything else is a new major version, with its own schema folder (`domain-model/v2/`), and follows
  [breaking changes](../docs/agents/breaking-changes.md). Tightening a check counts as breaking.
- Rule ids are part of the contract. An id is never reused for a different check.
- The schema, the validator and this document are released together with the other standards
  ([standards versioning](standards-versioning.md)). Other repos use them at a pinned release and keep no edited copy.

The language generates no code, and names no cloud, database or framework.
