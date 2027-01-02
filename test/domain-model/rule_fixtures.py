"""The rule fixtures: for every rule, a model that passes and one that breaks it.

Each fixture is the base model, fixtures/base.yaml, with a few lines replaced.
That keeps what makes a model invalid in plain sight: it is the edit. The exact
output expected for each invalid model is in fixtures/expected/<rule id>.txt.

Write the fixtures out as files, to read them or to run the validator by hand:

    python3 test/domain-model/rule_fixtures.py OUTDIR

After a deliberate change to a message or a position, rewrite the expected
output and review the diff:

    python3 test/domain-model/rule_fixtures.py --write-expected
"""

import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
EXPECTED = os.path.join(HERE, "fixtures", "expected")
VALIDATOR = os.path.join(HERE, "..", "..", "scripts", "validate-domain-model.py")
with open(os.path.join(HERE, "fixtures", "base.yaml"), encoding="utf-8") as _handle:
    BASE = _handle.read()


def edit(text, edits):
    for old, new in edits:
        assert old in text, old
        text = text.replace(old, new, 1)
    return text

def cut(text, start, end):
    a = text.index(start)
    b = text.index(end, a)
    return text[:a] + text[b:]

INV = '      - name: price-stays-below-the-limit\n        rule: { lte: [{ ref: state.price }, { decimal: "500.00" }] }\n'
def add_inv(body):
    return (INV, INV + body)
TRANS = "        - { from: open, to: shut, event: TicketClosed }\n"
def add_trans(line):
    return (TRANS, TRANS + line)
CLOSED_CHANGE = "      - { set: closed_on, to: { ref: event.closed_on } }\n"
OPEN_GIVEN = '          - event: TicketOpened\n            with: { ticket_id: t-1, label: "printer jam", price: "12.50", urgency: low }\n'
EXTRA = [
    ("  Urgency:\n    values: [low, high]\n", "  Urgency:\n    values: [low, high]\n  QueueMode:\n    values: [live]\n"),
    ("\nevents:\n", """  Queue:
    identity: queue_id
    state:
      queue_id: { type: id }
      mode: { type: QueueMode }
    lifecycle:
      field: mode
      initial: live
      terminal: [live]
      transitions: []
    refusals:
      absent: QueueMissing
      present: QueueExists
      transition: QueueIsFixed

events:
"""),
    ("\ncommands:\n", """  QueueCreated:
    aggregate: Queue
    creates: true
    fields:
      queue_id: { type: id }
    changes:
      - { set: queue_id, to: { ref: event.queue_id } }

commands:
"""),
    ("\nread_models:\n", """  CreateQueue:
    aggregate: Queue
    issued_by: { anyone: true }
    repeat: { by: refusal, rejection: QueueExists }
    fields:
      queue_id: { type: id }
    emits:
      - event: QueueCreated
        with:
          queue_id: { ref: command.queue_id }

read_models:
"""),
    ("              with: { ticket_id: t-1, added_on: \"2026-02-03\", note: { note_id: m-1, body: \"still jammed\" } }\n",
     """              with: { ticket_id: t-1, added_on: "2026-02-03", note: { note_id: m-1, body: "still jammed" } }
  create-queue:
    type: state-change
    command: CreateQueue
    cases:
      - name: a-queue-is-created
        issuer: { anyone: true }
        when: { queue_id: q-1 }
        then:
          events:
            - event: QueueCreated
              with: { queue_id: q-1 }
"""),
]
def GUARDED(g1, g2):
    return (TRANS, "        - from: open\n          to: shut\n          event: TicketClosed\n          guard: %s\n        - from: open\n          to: shut\n          event: TicketClosed\n          guard: %s\n" % (g1, g2))
TINY = 'language: "1.0"\ncontext: %s\nversion: "1.0.0"\n'
TL_START, TL_END = "  ticket-list:\n", "  close-ticket-on-request:\n"
TL_BLOCK = BASE[BASE.index(TL_START):BASE.index(TL_END)]
NO_TL = cut(BASE, TL_START, TL_END)
SLICE_DOC = 'language: "1.0"\ncontext: %s\nslice: ticket-list\n' + "\n".join(line[4:] for line in TL_BLOCK.splitlines()[1:]) + "\n"
# Without the ticket-list slice inline, the read model still has its slice as a separate document.

R = {}
def rule(name, invalid, valid=()):
    R[name] = (valid, invalid)

rule("yaml/syntax", [("context: help-desk", "context: [help-desk")])
rule("yaml/multiple-documents", [])
rule("yaml/duplicate-key", [("context: help-desk\n", "context: help-desk\ncontext: help-desk\n")])
rule("yaml/anchor", [("values: [open, shut]", "values: &phases [open, shut]")])
rule("yaml/alias", [("values: [low, high]", "values: *phases"), ("values: [open, shut]", "values: &phases [open, shut]")])
rule("yaml/merge-key", [("  Urgency:\n    values: [low, high]", "  Urgency:\n    <<: { values: [low, high] }")])
rule("yaml/tag", [("context: help-desk", "context: !!str help-desk")])
rule("yaml/non-string-key", [("  Urgency:\n    values", "  7:\n    values")])
rule("yaml/null", [("description: A small model used by the validator's tests.", "description:")])
rule("yaml/float", [('price: "12.50"', "price: 12.50")])
rule("yaml/ambiguous-scalar", [('when: { ticket_id: t-1, closed_on: "2026-02-04" }', "when: { ticket_id: t-1, closed_on: 2026-02-04 }")])
rule("language/unsupported", [('language: "1.0"', 'language: "2.0"')])
rule("schema/unknown-field", [("      - name: price-stays-below-the-limit\n", "      - name: price-stays-below-the-limit\n        notes: the price must stay low\n")],
     valid=[("      - name: price-stays-below-the-limit\n", "      - name: price-stays-below-the-limit\n        description: the price must stay low\n")])
rule("schema/missing-field", [("    identity: ticket_id\n", "")])
rule("schema/type", [('rule: { lte: [{ ref: state.price }, { decimal: "500.00" }] }', 'rule: "the price is at most 500"')])
rule("schema/value", [("action: insert", "action: upsert")])
rule("schema/name", [("  TicketList:\n    key", "  ticket_list:\n    key")])
rule("name/duplicate", [("  Span:\n", "  Phase:\n")])
rule("name/command-form", [("CloseTicket", "TicketFinished")] * BASE.count("CloseTicket"))
rule("name/event-form", [("TicketClosed", "CloseTheTicket")] * BASE.count("TicketClosed"))
rule("name/query-form", [("ListTickets", "TicketsQuery")])
rule("ref/unresolved", [("label: { type: Label }", "label: { type: Lable }")])
rule("type/recursive", [("      high: { type: int }\n", "      high: { type: int }\n      inner: { type: Span, optional: true }\n")],
     valid=[("      high: { type: int }\n", "      high: { type: int }\n      extra: { type: Label, optional: true }\n")])
rule("value/shape", [("  Span:\n", "  Span:\n    base: int\n")])
rule("value/constraint", [("max_length: 20", "max_length: 0")])
rule("entity/identity", [("identity: note_id", "identity: body")])
rule("expr/unknown-root", [("{ ref: state.price }, { decimal", "{ ref: event.price }, { decimal")])
rule("expr/unknown-field", [("{ ref: state.price }, { decimal", "{ ref: state.cost }, { decimal")])
BIND = "      - name: every-note-has-text\n        rule:\n          all:\n            in: { ref: state.notes }\n            as: %s\n            holds: %s\n"
rule("expr/shadowed-name", [add_inv(BIND % ("state", "{ bool: true }"))],
     valid=[add_inv(BIND % ("note", "{ gt: [{ length: { ref: note.body } }, { int: 0 }] }"))])
UNW = "      - name: closing-is-not-in-the-past\n        rule:\n          unwrap:\n            of: { ref: state.closed_on }\n            as: closed\n            then: { gte: [{ ref: closed }, { date: \"%s\" }] }\n            else: { bool: true }\n"
rule("expr/literal", [add_inv(UNW % "2026-02-30")], valid=[add_inv(UNW % "2026-01-01")])
rule("expr/type", [('{ decimal: "500.00" }', "{ int: 500 }")])
rule("expr/assignment", [("- { set: price, to: { ref: event.price } }", "- { set: price, to: { ref: event.label } }")])
rule("enum/unknown-member", [("terminal: [shut]", "terminal: [closed]")])
MATCH = "      - name: urgent-tickets-cost-little\n        rule:\n          match:\n            value: { ref: state.urgency }\n            cases:\n              low: { bool: true }\n%s"
HIGH = "              high: { lte: [{ ref: state.price }, { decimal: \"100.00\" }] }\n"
rule("enum/non-exhaustive", [add_inv(MATCH % "")], valid=[add_inv(MATCH % HIGH)])
rule("aggregate/identity", [("identity: ticket_id", "identity: label")])
rule("aggregate/identity-missing", [
    ("  NoteAdded:\n    aggregate: Ticket\n    fields:\n      ticket_id: { type: id }", "  NoteAdded:\n    aggregate: Ticket\n    fields:\n      ticket: { type: id }"),
    ("      - event: NoteAdded\n        with:\n          ticket_id: { ref: command.ticket_id }", "      - event: NoteAdded\n        with:\n          ticket: { ref: command.ticket_id }"),
    ("      ticket_id: { ref: event.ticket_id }\n      closed_on: { ref: event.added_on }", "      ticket_id: { ref: event.ticket }\n      closed_on: { ref: event.added_on }")])
rule("aggregate/transition-refusal", [("      transition: TicketIsShut\n", "")])
rule("aggregate/forbidden-refusal", EXTRA + [("      transition: QueueIsFixed\n", "      transition: QueueIsFixed\n      forbidden: QueueOffLimits\n")], valid=EXTRA)
rule("aggregate/no-creating-event", [("    creates: true\n", "")])
rule("machine/field", [("field: phase", "field: label")])
rule("machine/unreachable-state", [("values: [open, shut]", "values: [open, shut, parked]")])
rule("machine/dead-end", [("terminal: [shut]", "terminal: []")])
rule("machine/terminal-transition", [add_trans("        - { from: shut, to: open, event: NoteAdded }\n")])
rule("machine/ambiguous-transition", [add_trans("        - { from: open, to: shut, event: NoteAdded }\n")])
rule("machine/untriggered-event", [("        - { from: open, to: open, event: NoteAdded }\n", "")])
rule("machine/creating-trigger", [add_trans("        - { from: open, to: open, event: TicketOpened }\n")])
rule("machine/foreign-trigger", EXTRA + [add_trans("        - { from: open, to: open, event: QueueCreated }\n")], valid=EXTRA)
rule("event/creation-incomplete", [("      - { set: urgency, to: { ref: event.urgency } }\n", "")])
rule("event/sets-lifecycle-field", [(CLOSED_CHANGE, CLOSED_CHANGE + "      - { set: phase, to: { enum: Phase.shut } }\n")])
rule("event/creation-identity", [
    ("      ticket_id: { type: id }\n      label: { type: Label }\n      price: { type: Price }\n      urgency: { type: Urgency }\n    changes:", "      ticket_id: { type: id }\n      other_id: { type: id }\n      label: { type: Label }\n      price: { type: Price }\n      urgency: { type: Urgency }\n    changes:"),
    ("      - { set: ticket_id, to: { ref: event.ticket_id } }\n      - { set: label,", "      - { set: ticket_id, to: { ref: event.other_id } }\n      - { set: label,"),
    ("      ticket_id: { type: id }\n      label: { type: Label }\n      price: { type: Price }\n      urgency: { type: Urgency }\n    emits:", "      ticket_id: { type: id }\n      other_id: { type: id }\n      label: { type: Label }\n      price: { type: Price }\n      urgency: { type: Urgency }\n    emits:"),
    ("          ticket_id: { ref: command.ticket_id }\n          label: { ref: command.label }", "          ticket_id: { ref: command.ticket_id }\n          other_id: { ref: command.other_id }\n          label: { ref: command.label }"),
])
rule("event/changes-identity", [(CLOSED_CHANGE, CLOSED_CHANGE + "      - { set: ticket_id, to: { ref: event.ticket_id } }\n")])
rule("event/duplicate-change", [(CLOSED_CHANGE, CLOSED_CHANGE + CLOSED_CHANGE)])
APPEND = "      - { append: notes, item: { ref: event.note } }\n"
rule("event/change-target", [(APPEND, APPEND + "      - { clear: label }\n")], valid=[(APPEND, APPEND + "      - { clear: closed_on }\n")])
rule("command/creation-order", [("      - event: TicketOpened\n        with:\n          ticket_id: { ref: command.ticket_id }", "      - event: TicketOpened\n        when: { bool: true }\n        with:\n          ticket_id: { ref: command.ticket_id }")])
rule("command/foreign-event", EXTRA + [("          closed_on: { ref: command.closed_on }\n", "          closed_on: { ref: command.closed_on }\n      - event: QueueCreated\n        with:\n          queue_id: { ref: command.ticket_id }\n")], valid=EXTRA)
rule("command/event-identity", [("          ticket_id: { ref: command.ticket_id }\n          added_on: { ref: command.added_on }", "          ticket_id: { ref: command.note.note_id }\n          added_on: { ref: command.added_on }")])
rule("command/precondition-role", [("issued_by: { roles: [agent, caller], automation: true }", "issued_by: { roles: [agent], automation: true }")])
rule("command/automation-not-permitted", [("issued_by: { roles: [agent], automation: true }", "issued_by: { roles: [agent] }")])
rule("source/missing-field", [("      closed_on: { ref: event.added_on }\n", "")])
rule("source/unknown-field", [("      closed_on: { ref: event.added_on }\n", "      closed_on: { ref: event.added_on }\n      colour: { text: \"red\" }\n")])
rule("source/unsourced-field", [("      closed_on: { type: date, optional: true }\n", "      closed_on: { type: date, optional: true }\n      owner: { type: text, optional: true }\n")])
rule("source/unsourced-event", [add_trans("        - { from: open, to: open, event: TicketEscalated }\n"),
                                ("\ncommands:\n", "  TicketEscalated:\n    aggregate: Ticket\n    fields:\n      ticket_id: { type: id }\n    changes: []\n\ncommands:\n")])
rule("read-model/key", [("    key: ticket_id\n", "    key: tickets\n")])
rule("projection/sets-key", [("          label: { ref: event.label }\n          is_closed", "          ticket_id: { ref: event.ticket_id }\n          label: { ref: event.label }\n          is_closed")])
rule("slice/unsliced-element", "CUT:ticket-list")
rule("slice/duplicate-element", [(TL_END, "  ticket-list-again:\n" + "\n".join(TL_BLOCK.splitlines()[1:]) + "\n" + TL_END)])
rule("slice/missing-accepted-case", "CUT:accepted")
rule("slice/rejection-not-covered", "CUT:refused")
rule("case/duplicate-name", [("      - name: an-empty-note-is-refused", "      - name: a-note-is-added")])
rule("case/data", [('when: { ticket_id: t-1, closed_on: "2026-02-04" }', 'when: { ticket_id: t-1, closed_on: "2026-02-31" }')])
rule("case/unknown-rejection", [("rejected: NoteIsEmpty", "rejected: TicketGone")])
AGENT = "        issuer: { role: agent }\n"
rule("case/foreign-event", EXTRA + [(OPEN_GIVEN + AGENT + '        when: { ticket_id: t-1, closed_on', OPEN_GIVEN + "          - event: QueueCreated\n            with: { queue_id: q-1 }\n" + AGENT + '        when: { ticket_id: t-1, closed_on')], valid=EXTRA)
TC_GIVEN = '          - event: TicketClosed\n            with: { ticket_id: t-1, closed_on: "2026-02-04" }\n'
rule("case/given-not-possible", [(TC_GIVEN, TC_GIVEN + TC_GIVEN)])
BY_PRICE = GUARDED('{ lt: [{ ref: state.price }, { decimal: "100.00" }] }', '{ gte: [{ ref: state.price }, { decimal: "100.00" }] }')
CLOSE_END = '            closed_on: "2026-02-04"\n  ticket-list:\n'
# A second ticket, dear enough for the second of the two guarded transitions.
DEAR_CASE = (CLOSE_END, """            closed_on: "2026-02-04"
      - name: a-dear-ticket-is-closed
        given:
          - event: TicketOpened
            with: { ticket_id: t-2, label: "new desk", price: "150.00", urgency: low }
        issuer: { role: agent }
        when: { ticket_id: t-2, closed_on: "2026-02-05" }
        then:
          events:
            - event: TicketClosed
              with: { ticket_id: t-2, closed_on: "2026-02-05" }
  ticket-list:
""")
rule("case/ambiguous-transition",
     [GUARDED('{ gte: [{ ref: state.price }, { decimal: "0.00" }] }', '{ lte: [{ ref: state.price }, { decimal: "900.00" }] }')],
     valid=[BY_PRICE, DEAR_CASE])
rule("case/transition-not-covered", [BY_PRICE], valid=[BY_PRICE, DEAR_CASE])
rule("case/policy-outcome-not-covered", "CUT:nothing")
rule("case/issuer-identity", [("issuer: { role: caller, id: c-1 }", "issuer: { role: caller }")])
rule("case/issuer-refusal-not-covered", "CUT:forbidden")
rule("case/issuer-role-not-covered", "CUT:role")
rule("case/repeat-mismatch", [("repeat: { by: refusal, rejection: TicketIsShut }", "repeat: { by: nature }")])
# A shut ticket can be opened again, so shutting it is no longer for good.
REOPEN = [
    ("terminal: [shut]", "terminal: []"),
    add_trans("        - { from: shut, to: open, event: TicketReopened }\n"),
    ("\ncommands:\n", """  TicketReopened:
    aggregate: Ticket
    fields:
      ticket_id: { type: id }
    changes:
      - { clear: closed_on }

commands:
"""),
    ("\nread_models:\n", """  ReopenTicket:
    aggregate: Ticket
    issued_by: { anyone: true }
    repeat: { by: key }
    fields:
      ticket_id: { type: id }
    emits:
      - event: TicketReopened
        with:
          ticket_id: { ref: command.ticket_id }

read_models:
"""),
    (BASE[BASE.rindex("              with:"):], BASE[BASE.rindex("              with:"):] + """  reopen-ticket:
    type: state-change
    command: ReopenTicket
    cases:
      - name: a-shut-ticket-is-reopened
        given:
%s          - event: TicketClosed
            with: { ticket_id: t-1, closed_on: "2026-02-04" }
        issuer: { anyone: true }
        when: { ticket_id: t-1 }
        then:
          events:
            - event: TicketReopened
              with: { ticket_id: t-1 }
""" % OPEN_GIVEN),
]
SHUT_BY_KEY = ("repeat: { by: refusal, rejection: TicketIsShut }", "repeat: { by: key }")
rule("case/late-repeat", REOPEN, valid=REOPEN + [SHUT_BY_KEY])
rule("case/invariant-violated", [('        when: { ticket_id: t-1, label: "printer jam", price: "12.50", urgency: low }', '        when: { ticket_id: t-1, label: "printer jam", price: "600.00", urgency: low }'),
                                 ('              with: { ticket_id: t-1, label: "printer jam", price: "12.50", urgency: low }', '              with: { ticket_id: t-1, label: "printer jam", price: "600.00", urgency: low }')])
PROJ = "      - event: TicketClosed\n        action: update\n"
NOTE_PROJ = "      - event: NoteAdded\n        action: %s\n        key: { ref: event.ticket_id }\n        set:\n          label: { text: \"noted\" }\n%s"
NOTE_GIVEN = '          - event: NoteAdded\n            with: { ticket_id: t-1, added_on: "2026-02-03", note: { note_id: n-1, body: "tray two" } }\n'
TL_GIVEN = OPEN_GIVEN + TC_GIVEN
rule("case/projection-conflict",
     [(PROJ, NOTE_PROJ % ("insert", "          is_closed: { bool: false }\n") + PROJ), (TL_GIVEN, OPEN_GIVEN + NOTE_GIVEN + TC_GIVEN)],
     valid=[(PROJ, NOTE_PROJ % ("update", "") + PROJ), (TL_GIVEN, OPEN_GIVEN + NOTE_GIVEN + TC_GIVEN),
            ('- { ticket_id: t-1, label: "printer jam", is_closed: true }', '- { ticket_id: t-1, label: "noted", is_closed: true }')])
DAYS = ("      closed_on: { ref: event.added_on }\n", "      closed_on: { add_days: [{ ref: event.added_on }, { int: %d }] }\n")
rule("case/evaluation-error", [(DAYS[0], DAYS[1] % 4000000)],
     valid=[(DAYS[0], DAYS[1] % 1), ('with: { ticket_id: t-1, closed_on: "2026-02-03" }', 'with: { ticket_id: t-1, closed_on: "2026-02-04" }')])
rule("case/then-mismatch", [("is_closed: true }", "is_closed: false }")])

def build(name, edits, invalid=False):
    if edits == "CUT:ticket-list":
        return NO_TL
    if edits == "CUT:accepted":
        return cut(cut(BASE, "      - name: a-note-is-added\n", "      - name: an-empty-note-is-refused\n"),
                   "      - name: a-caller-adds-a-note-of-their-own\n", "      - name: a-stranger-adds-no-note\n")
    if edits == "CUT:nothing":
        return cut(BASE, "      - name: any-other-note-closes-nothing\n", "  file-mail-as-note:\n")
    if edits == "CUT:refused":
        return cut(BASE, "      - name: an-empty-note-is-refused\n", "      - name: a-caller-signs-for-another\n")
    if edits == "CUT:forbidden":
        return cut(BASE, "      - name: a-caller-closes-nothing\n", "      - name: a-ticket-is-closed\n")
    if edits == "CUT:role":
        return cut(BASE, "      - name: a-caller-adds-a-note-of-their-own\n", "      - name: a-stranger-adds-no-note\n")
    text = edit(BASE, edits)
    if name == "yaml/multiple-documents" and invalid:
        text += "---\n" + TINY % "second-desk"
    return text

DIRS = {
    "model/context-count": ({"context.yaml": TINY % "front-desk"}, {"context.yaml": TINY % "front-desk", "other.yaml": TINY % "back-desk"}),
    "model/slice-context": ({"context.yaml": NO_TL, "slices/ticket-list.yaml": SLICE_DOC % "help-desk"},
                            {"context.yaml": NO_TL, "slices/ticket-list.yaml": SLICE_DOC % "front-desk"}),
}


def is_folder(name):
    return name in DIRS


def target(name, kind):
    """The path of a fixture, relative to the folder the fixtures are written to."""
    return "rules/%s/%s%s" % (name, kind, "" if is_folder(name) else ".yaml")


def expected_path(name):
    return os.path.join(EXPECTED, name + ".txt")


def _write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)


def materialize(out):
    """Write every fixture below ``out``/rules/<rule id>/."""
    for name, (valid, invalid) in R.items():
        _write(os.path.join(out, target(name, "valid")), build(name, list(valid)))
        _write(os.path.join(out, target(name, "invalid")), build(name, invalid if isinstance(invalid, str) else list(invalid), True))
    for name, (valid, invalid) in DIRS.items():
        for kind, files in (("valid", valid), ("invalid", invalid)):
            for file, text in files.items():
                _write(os.path.join(out, target(name, kind), file), text)


def names():
    return sorted(list(R) + list(DIRS))


def write_expected():
    with tempfile.TemporaryDirectory() as out:
        materialize(out)
        for name in names():
            done = subprocess.run([sys.executable, VALIDATOR, target(name, "invalid")], cwd=out,
                                  capture_output=True, text=True, check=False)
            _write(expected_path(name), done.stdout)


if __name__ == "__main__":
    if sys.argv[1:] == ["--write-expected"]:
        write_expected()
    elif len(sys.argv) == 2:
        materialize(sys.argv[1])
    else:
        sys.exit(__doc__)
