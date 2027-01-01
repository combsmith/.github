"""Edge cases of the meaning checks, each as a small change to the base fixture model."""

import pytest

from conftest import BASE, edited
from domain_model.static import Declarations, is_past, pattern_problem

INVARIANT = '      - name: price-stays-below-the-limit\n        rule: { lte: [{ ref: state.price }, { decimal: "500.00" }] }\n'
TRANSITION = "        - { from: open, to: shut, event: TicketClosed }\n"
APPEND = "      - { append: notes, item: { ref: event.note } }\n"
CLOSE_WHEN = '        issuer: { role: agent }\n        when: { ticket_id: t-1, closed_on: "2026-02-04" }\n'
OPENED = '          - event: TicketOpened\n            with: { ticket_id: t-1, label: "printer jam", price: "12.50", urgency: low }\n'
OPEN_WHEN = '        issuer: { anyone: true }\n        when: { ticket_id: t-1, label: "printer jam", price: "12.50", urgency: low }\n'
OPEN_THEN = '              with: { ticket_id: t-1, label: "printer jam", price: "12.50", urgency: low }\n'
POLICY_WHEN = '    when: { eq: [{ ref: event.note.body }, { text: "please close" }] }\n'


def rules(findings):
    return [rule for rule, _ in findings]


def test_the_base_model_is_valid(findings_for):
    assert findings_for(BASE) == []


# Names.

@pytest.mark.parametrize("word,past", [("Closed", True), ("Sent", True), ("Paid", True), ("Close", False),
                                       ("Feed", False), ("Need", False), ("Ticket", False),
                                       ("Cut", True), ("Hit", True), ("Let", True), ("Cast", True), ("Hurt", True),
                                       ("Bet", True), ("Bid", True)])
def test_past_forms(word, past):
    assert is_past(word) is past


@pytest.mark.parametrize("name,ok", [("CloseTicket", True), ("CheckInGuest", True), ("ArchiveClosedTicket", True),
                                     ("Close", False), ("TicketClosed", False), ("ClosedTicket", False),
                                     ("GetTicket", False), ("ListTickets", False), ("SentMail", False),
                                     ("SetPrice", True), ("RunJob", True), ("PutItem", True), ("SplitOrder", True),
                                     ("PriceSet", False), ("CutPrice", True), ("LetRoom", True), ("PriceCut", False)])
def test_command_names(name, ok):
    assert (Declarations._command_form(name) is None) is ok


@pytest.mark.parametrize("name,ok", [("TicketClosed", True), ("GuestCheckedIn", True), ("MailSent", True),
                                     ("CloseTicket", False), ("Closed", False), ("ClosedTicket", False),
                                     ("PriceCut", True), ("LimitHit", True), ("RoomLet", True), ("CutPrice", False)])
def test_event_names(name, ok):
    assert (Declarations._event_form(name) is None) is ok


@pytest.mark.parametrize("name,ok", [("GetTicketById", True), ("ListTickets", True), ("SearchNotes", True),
                                     ("CountTickets", True), ("List", False), ("FindTickets", False), ("TicketList", False)])
def test_query_names(name, ok):
    assert (Declarations._query_form(name) is None) is ok


def test_a_rejection_cannot_take_the_name_of_a_declared_thing(findings_for):
    assert rules(findings_for(edited(("rejection: NoteIsEmpty", "rejection: TicketList")))) == ["name/duplicate"]
    assert rules(findings_for(edited(("absent: TicketMissing", "absent: Ticket")))) == ["name/duplicate"]


def test_a_decimal_literal_that_ends_in_a_newline_is_reported_not_evaluated(findings_for):
    found = findings_for(edited(('{ decimal: "500.00" }', '{ decimal: "500.00\\n" }')))
    assert found == [("schema/value", "'500.00\\n' does not match '^-?(0|[1-9][0-9]*)\\\\.[0-9]+$(?!\\\\n)'")]


# Value types.

@pytest.mark.parametrize("pattern,ok", [("[a-z]+", True), (r"\d{3}-\w+\s?", True), (r"[A-Z]{2}\.[0-9]*x?", True),
                                        (r"[()|]+", True), (r"[^\]()]{1,3}", True), (r"[]()]", True), (r"\(\|\)", True),
                                        ("(a|b)*c", False), ("(a+)+", False), ("a|b", False), ("(?=a)b", False),
                                        (r"(a)\1", False), ("[a-", False), (r"\bword", False)])
def test_patterns_are_a_plain_subset(pattern, ok):
    assert (pattern_problem(pattern) is None) is ok


@pytest.mark.parametrize("pattern,message", [
    ("ab\\", "not a valid pattern: it ends with a lone backslash"),
    ("^ab$", "not a valid pattern: the whole text always has to match, so ^ and $ are not used"),
    ("*a", "not a valid pattern: nothing to repeat"),
    ("a]", "not a valid pattern: write \\] for the character itself"),
    ("a{2", "not a valid pattern: a repetition is written {m}, {m,} or {m,n}"),
    ("a{3,2}", "not a valid pattern: a repetition {m,n} needs m to be at most n"),
    ("a+?", "not a valid pattern: one repetition for each item"),
    ("a{2}{3}", "not a valid pattern: one repetition for each item"),
    ("[z-a]", "not a valid pattern: bad character range z-a"),
    ("[a\\b]", "a pattern may use the escapes \\d, \\w and \\s only"),
])
def test_what_is_wrong_with_a_pattern_is_said(pattern, message):
    assert pattern_problem(pattern) == message


def test_a_huge_repetition_is_a_pattern_like_any_other():
    from domain_model import patterns
    assert pattern_problem("a{4294967296}") is None
    assert patterns.matches(patterns.parse("a{4294967296}"), "aaa") is False
    assert patterns.matches(patterns.parse("a{2,4294967296}"), "aaa") is True


@pytest.mark.parametrize("pattern,text,ok", [
    ("", "", True), ("", "a", False), ("abc", "abc", True), ("abc", "abcd", False), ("abc", "ab", False),
    ("a*", "", True), ("a*", "aaaa", True), ("a+", "", False), ("a?b", "b", True), ("a?b", "aab", False),
    ("a{2}", "aa", True), ("a{2}", "aaa", False), ("a{2,}", "aaaaa", True), ("a{2,}", "a", False),
    ("a{1,3}b", "aaab", True), ("a{1,3}b", "aaaab", False), ("a{0}b", "b", True),
    ("[0-9]{13}", "9780306406157", True), ("[0-9]{13}", "97803064061", False), ("[^a-c]+", "xyz", True), ("[^a-c]+", "xbz", False),
    (r"\d+-\w+\s?", "12-ab_c ", True), (r"\d+", "\u0663", False), (r"\w", "\u00e9", False), (".", "x", True), (".", "\n", False),
    (r"\.\*", ".*", True), (r"\.\*", "ab", False), ("[]x]+", "]x]", True), (r"[\]\\]+", "]\\", True),
    ("a*a*a*b", "aaab", True), ("a*ab", "aaab", True), (".*b.*", "aabaa", True), (".*b.*", "aaaa", False),
    ("x*[a-z]{2}x*", "xx", True), ("a?a?a?aaa", "aaa", True), ("a?a?a?aaa", "aa", False),
])
def test_matching_a_pattern(pattern, text, ok):
    import re

    from domain_model import patterns
    assert patterns.matches(patterns.parse(pattern), text) is ok
    assert (re.fullmatch(pattern, text, re.ASCII) is not None) is ok  # the same answer as the usual engine


def test_matching_never_backtracks():
    from domain_model import patterns
    items = patterns.parse("a*" * 40 + "b" + "[a-z]*" * 40 + "c")
    assert patterns.matches(items, "a" * 5000) is False  # the usual engine would not finish
    assert patterns.matches(items, "a" * 5000 + "b" + "q" * 5000 + "c") is True


@pytest.mark.parametrize("old,new,message", [
    ("    min_length: 1\n", "    min_length: 1\n    min: 1\n", "'min' does not apply to base text"),
    ("    scale: 2\n", "", "a decimal value type states its scale"),
    ('    min: "0.00"\n', '    min: "zero"\n', "'zero' is not a value of base decimal"),
    ('    min: "0.00"\n', '    min: "0.001"\n', "'0.001' has more digits than the scale allows"),
    ('    max: "900.00"\n', '    max: "-1.00"\n', "max is below min; no value can meet both"),
    ('    pattern: "[a-z ]+"\n', '    pattern: "[a-z"\n', "not a valid pattern: unterminated character set"),
    ('    pattern: "[a-z ]+"\n', '    pattern: "(?i)[a-z ]+"\n', "a pattern is characters and classes with repetition; groups and alternation are not allowed"),
    ('    pattern: "[a-z ]+"\n', '    pattern: "[a-z ]+\\\\b"\n', "a pattern may use the escapes \\d, \\w and \\s only"),
])
def test_value_constraints(old, new, message, findings_for):
    assert findings_for(edited((old, new))) == [("value/constraint", message)]


@pytest.mark.parametrize("base,bound,ok", [("int", "5", True), ("int", '"5"', False), ("int", "true", False),
                                           ("date", '"2026-01-01"', True), ("date", '"2026-02-30"', False),
                                           ("instant", '"2026-01-01T00:00:00Z"', True), ("instant", '"2026-01-01"', False)])
def test_a_bound_is_a_value_of_its_base(base, bound, ok, findings_for):
    text = edited(("  Span:\n", "  Limit:\n    base: %s\n    min: %s\n  Span:\n" % (base, bound)))
    assert rules(findings_for(text)) == ([] if ok else ["schema/type" if bound == "true" else "value/constraint"])


@pytest.mark.parametrize("old,new", [
    ("  Span:\n    fields:", "  Span:\n    max: 5\n    fields:"),
    ('    pattern: "[a-z ]+"\n', '    pattern: "[a-z ]+"\n    invariants:\n      - name: never\n        rule: { bool: true }\n'),
    ("  Span:\n    fields:\n      low: { type: int }\n      high: { type: int }\n", "  Span:\n"),
])
def test_value_shapes(old, new, findings_for):
    found = findings_for(edited((old, new)))
    assert found and set(rules(found)) <= {"value/shape", "schema/value"}


def test_a_record_that_contains_itself_through_another_is_reported(findings_for):
    text = edited(("  Span:\n", "  Outer:\n    fields:\n      inner: { type: Inner }\n  Inner:\n    fields:\n      outer: { type: Outer, list: true }\n  Span:\n"))
    assert rules(findings_for(text)) == ["type/recursive", "type/recursive"]


def test_an_entity_identity_must_be_declared(findings_for):
    assert rules(findings_for(edited(("identity: note_id", "identity: number")))) == ["entity/identity"]


# Structure messages.

@pytest.mark.parametrize("old,new,rule,fragment", [
    (APPEND, "      - { append: notes, item: { ref: event.note }, clear: closed_on }\n", "schema/value", "exactly one of these fields is needed: set, clear, append, remove"),
    (APPEND, "      - { }\n", "schema/value", "exactly one of these fields is needed"),
    (APPEND, "      - { append: notes }\n", "schema/missing-field", "'item' is a dependency of 'append'"),
    ("closed_on: { type: date, optional: true }", "closed_on: { type: date, optional: true, list: true }", "schema/value", "these fields cannot be used together: optional, list"),
    ("rule: { lte: [{ ref: state.price }, { decimal: \"500.00\" }] }", "rule: { bool: true, int: 1 }", "schema/value", "a rule is one operator with its operands; found 2 keys"),
    ("rule: { lte: [{ ref: state.price }, { decimal: \"500.00\" }] }", "rule: { }", "schema/value", "found 0 keys"),
    ("rule: { lte: [{ ref: state.price }, { decimal: \"500.00\" }] }", "rule: { at_most: [1, 2] }", "schema/unknown-field", "unknown field: at_most"),
    ("          rejected: NoteIsEmpty\n", "          rejected: NoteIsEmpty\n          events: []\n", "schema/value", "exactly one of these fields is needed: rejected, events"),
    ("    read_model: TicketList\n    cases:", "    read_model: TicketList\n    command: OpenTicket\n    cases:", "schema/unknown-field", "unknown field: command"),
    ("        action: update\n", "        action: delete\n", "schema/unknown-field", "this field is not allowed here"),
    ("    type: translation\n", "    type: integration\n", "schema/value", "is not one of"),
    ('with: { ticket_id: t-1, closed_on: "2026-02-04" }\n          state:', 'with: { ticket_id: t-1, closed_on: [2026, [2, 4]] }\n          state:', "case/data", "is not a value of type date"),
])
def test_structure_problems_are_explained(old, new, rule, fragment, findings_for):
    found = findings_for(edited((old, new)))
    assert any(r == rule and fragment in message for r, message in found), found


# State machines.

def test_an_unknown_initial_state_is_reported(findings_for):
    assert rules(findings_for(edited(("initial: open", "initial: fresh")))) == ["enum/unknown-member"]


@pytest.mark.parametrize("guards,ambiguous", [
    (("", ""), True),
    ((", guard: { bool: true }", ""), True),
    ((", guard: { bool: true }", ", guard: { bool: true }"), True),
])
def test_two_transitions_for_one_state_and_event_need_guards_that_differ(guards, ambiguous, findings_for):
    lines = "".join("        - { from: open, to: shut, event: TicketClosed%s }\n" % guard for guard in guards)
    assert rules(findings_for(edited((TRANSITION, lines)))) == (["machine/ambiguous-transition"] if ambiguous else [])


def test_a_transition_whose_guard_is_never_true_cannot_be_covered(findings_for):
    lines = "".join("        - { from: open, to: shut, event: TicketClosed, guard: { bool: %s } }\n" % guard for guard in ("true", "false"))
    assert rules(findings_for(edited((TRANSITION, lines)))) == ["case/transition-not-covered"]


def test_a_guard_reads_the_state_before_the_event_and_the_event(findings_for):
    guard = "        - from: open\n          to: shut\n          event: TicketClosed\n          guard: %s\n"
    fine = guard % "{ and: [{ gte: [{ ref: state.price }, { decimal: \"0.00\" }] }, { gte: [{ ref: event.closed_on }, { date: \"2026-01-01\" }] }] }"
    assert findings_for(edited((TRANSITION, fine))) == []
    assert rules(findings_for(edited((TRANSITION, guard % "{ ref: state.price }")))) == ["expr/type"]
    assert rules(findings_for(edited((TRANSITION, guard % "{ ref: command.closed_on }")))) == ["expr/unknown-root"]


def test_a_guard_that_is_false_refuses_the_command(findings_for):
    guard = "        - from: open\n          to: shut\n          event: TicketClosed\n          guard: { gt: [{ ref: state.price }, { decimal: \"100.00\" }] }\n"
    found = findings_for(edited((TRANSITION, guard)))
    assert rules(found) == ["case/then-mismatch", "case/given-not-possible"]
    assert "the rules give the rejection TicketIsShut" in found[0][1]


# Events.

@pytest.mark.parametrize("change,expected", [
    ("- { set: colour, to: { text: \"red\" } }", ["source/unknown-field"]),
    ("- { append: label, item: { text: \"x\" } }", ["event/change-target"]),
    ("- { remove: label, as: each, where: { bool: true } }", ["event/change-target"]),
    ("- { append: notes, item: { text: \"x\" } }", ["event/duplicate-change", "expr/assignment"]),
    ("- { remove: closed_on, as: each, where: { bool: true } }", ["event/change-target"]),
])
def test_changes_must_fit_their_target(change, expected, findings_for):
    assert sorted(rules(findings_for(edited((APPEND, APPEND + "      " + change + "\n"))))) == sorted(expected)


def test_remove_binds_each_item_under_a_new_name(findings_for):
    remove = "      - { remove: notes, as: %s, where: %s }\n"
    assert rules(findings_for(edited((APPEND, remove % ("event", "{ bool: true }"))))) == ["source/unsourced-field", "expr/shadowed-name"]
    assert rules(findings_for(edited((APPEND, remove % ("each", "{ ref: each.body }"))))) == ["source/unsourced-field", "expr/type"]


def test_remove_and_clear_change_the_state(findings_for):
    closed = "      - { set: closed_on, to: { ref: event.closed_on } }\n"
    changes = closed + "      - { remove: notes, as: each, where: { eq: [{ ref: each.body }, { text: \"tray two\" }] } }\n"
    case = """      - name: closing-drops-matching-notes
        given:
""" + OPENED + """          - event: NoteAdded
            with: { ticket_id: t-1, added_on: "2026-02-03", note: { note_id: n-1, body: "tray two" } }
          - event: NoteAdded
            with: { ticket_id: t-1, added_on: "2026-02-03", note: { note_id: n-2, body: "tray three" } }
        issuer: { role: agent }
        when: { ticket_id: t-1, closed_on: "2026-02-04" }
        then:
          events:
            - event: TicketClosed
              with: { ticket_id: t-1, closed_on: "2026-02-04" }
          state:
            ticket_id: t-1
            phase: shut
            label: "printer jam"
            price: "12.50"
            urgency: low
            notes: [{ note_id: n-2, body: "tray three" }]
            closed_on: "2026-02-04"
"""
    text = edited((closed, changes), (APPEND, APPEND + "      - { clear: closed_on }\n"), ("  ticket-list:\n", case + "  ticket-list:\n"))
    assert findings_for(text) == []


# Commands.

@pytest.mark.parametrize("old,new,expected", [
    ("  CloseTicket:\n    aggregate: Ticket", "  CloseTicket:\n    aggregate: Desk", ["ref/unresolved"]),
    ("      - event: TicketClosed\n        with:\n          ticket_id", "      - event: TicketShelved\n        with:\n          ticket_id", ["ref/unresolved", "source/unsourced-event"]),
    ("      - event: TicketClosed\n        with:\n          ticket_id", "      - event: TicketClosed\n        when: { int: 1 }\n        with:\n          ticket_id", ["expr/type"]),
    ("  NoteAdded:\n    aggregate: Ticket", "  NoteAdded:\n    aggregate: Desk", ["ref/unresolved", "source/unsourced-field"]),
])
def test_command_and_event_references(old, new, expected, findings_for):
    assert sorted(rules(findings_for(edited((old, new))))) == sorted(expected)


def test_an_emit_with_a_false_condition_emits_nothing(findings_for):
    emit = "      - event: NoteAdded\n        with:\n          ticket_id: { ref: command.ticket_id }\n"
    conditional = "      - event: NoteAdded\n        when: { ne: [{ ref: command.note.body }, { text: \"tray two\" }] }\n        with:\n          ticket_id: { ref: command.ticket_id }\n"
    found = findings_for(edited((emit, conditional)))
    assert rules(found) == ["case/then-mismatch"] and "the rules give []" in found[0][1]


def test_a_case_can_expect_an_accepted_command_that_emits_nothing(findings_for):
    emit = "      - event: NoteAdded\n        with:\n          ticket_id: { ref: command.ticket_id }\n"
    conditional = "      - event: NoteAdded\n        when: { ne: [{ ref: command.note.body }, { text: \"tray two\" }] }\n        with:\n          ticket_id: { ref: command.ticket_id }\n"
    expected = "          events:\n            - event: NoteAdded\n              with: { ticket_id: t-1, added_on: \"2026-02-03\", note: { note_id: n-1, body: \"tray two\" } }\n      - name: an-empty-note"
    other = ("          events: []\n      - name: another-note-is-added\n        given:\n" + OPENED
             + "        issuer: { role: agent }\n        when: { ticket_id: t-1, added_on: \"2026-02-03\", note: { note_id: n-1, body: \"tray three\" } }\n        then:\n" + expected.replace("tray two", "tray three"))
    assert findings_for(edited((emit, conditional), (expected, other))) == []


def test_preconditions_are_checked_in_order_and_the_first_failure_is_the_rejection(findings_for):
    second = "        rejection: NoteIsEmpty\n      - name: the-note-is-not-dated-early\n        rule: { gt: [{ ref: command.added_on }, { date: \"2026-12-31\" }] }\n        rejection: NoteIsEarly\n"
    found = findings_for(edited(("        rejection: NoteIsEmpty\n", second)))
    assert rules(found) == ["slice/rejection-not-covered"]
    covered = edited(("        rejection: NoteIsEmpty\n", second), ("          rejected: NoteIsEmpty\n", "          rejected: NoteIsEarly\n"))
    found = findings_for(covered)
    assert rules(found) == ["slice/rejection-not-covered"] and "NoteIsEmpty" in found[0][1]


@pytest.mark.parametrize("old,new,fragment", [
    ('note: { note_id: n-1, body: "" } }\n        then:\n          rejected: NoteIsEmpty', 'note: { note_id: n-1, body: "x" } }\n        then:\n          rejected: NoteIsEmpty', "the rules give acceptance with"),
    ("            phase: shut\n", "            phase: open\n", "state: the case expects"),
    (CLOSE_WHEN, CLOSE_WHEN.replace("t-1", "t-9"), "the rules give the rejection TicketMissing"),
])
def test_an_outcome_the_rules_do_not_give_is_a_mismatch(old, new, fragment, findings_for):
    found = [f for f in findings_for(edited((old, new))) if f[0] == "case/then-mismatch"]
    assert len(found) == 1 and fragment in found[0][1]


def test_a_creating_command_on_an_existing_aggregate_is_refused(findings_for):
    found = findings_for(edited((OPEN_WHEN, "        given:\n" + OPENED + OPEN_WHEN)))
    assert rules(found) == ["case/then-mismatch"] and "the rejection TicketExists" in found[0][1]


def test_other_instances_in_given_do_not_affect_the_command(findings_for):
    other = OPENED.replace("t-1", "t-2")
    assert findings_for(edited((OPENED + CLOSE_WHEN, OPENED + other + CLOSE_WHEN))) == []


# Case data.

@pytest.mark.parametrize("old,new,fragment", [
    (OPEN_WHEN, OPEN_WHEN.replace("urgency: low", "urgency: low, colour: red"), "OpenTicket has no field 'colour'"),
    (OPEN_WHEN, OPEN_WHEN.replace(", urgency: low", ""), "OpenTicket needs the field 'urgency'"),
    (OPEN_WHEN, OPEN_WHEN.replace("urgency: low", "urgency: medium"), '"medium" is not a value of type Urgency'),
    (OPEN_WHEN, OPEN_WHEN.replace('price: "12.50"', "price: 12"), "12 is not a value of type decimal"),
    (OPEN_WHEN, OPEN_WHEN.replace('price: "12.50"', 'price: "12.505"'), "has more than 2 decimal places (Price)"),
    (OPEN_WHEN, OPEN_WHEN.replace('price: "12.50"', 'price: "-1.00"'), "breaks min 0.00 of Price"),
    (OPEN_WHEN, OPEN_WHEN.replace('price: "12.50"', 'price: "901.00"'), "breaks max 900.00 of Price"),
    (OPEN_WHEN, OPEN_WHEN.replace('"printer jam"', '"a label that is much too long"'), "breaks the length limits of Label"),
    (OPEN_WHEN, OPEN_WHEN.replace('"printer jam"', '"Printer Jam"'), "does not match the pattern of Label"),
    (OPEN_WHEN, OPEN_WHEN.replace("ticket_id: t-1", "ticket_id: 1"), "1 is not a value of type id"),
    ('note: { note_id: n-1, body: "tray two" } }\n        then:', 'note: "tray two" }\n        then:', "a Note is written as a mapping of its fields"),
    ('note: { note_id: n-1, body: "tray two" } }\n        then:', 'note: { note_id: n-1 } }\n        then:', "Note needs the field 'body'"),
    ("            closed_on: \"2026-02-04\"\n  ticket-list:", "            closed_on: \"2026-02-04\"\n            notes: none\n  ticket-list:", "a list is needed here"),
    ("            closed_on: \"2026-02-04\"\n  ticket-list:", "            closed_on: \"2026-02-04\"\n            notes: [{ note_id: n-1, body: \"one\" }, none]\n  ticket-list:", "a Note is written as a mapping of its fields"),
    ("            closed_on: \"2026-02-04\"\n  ticket-list:", "            closed_on: \"2026-02-04\"\n            notes: [{ note_id: n-1, body: \"one\" }, { note_id: n-1, body: \"two\" }]\n  ticket-list:", "two Note entities have the identity 'n-1'"),
    ("            - { ticket_id: t-1, label: \"printer jam\", is_closed: true }\n", "            - { ticket_id: t-1, label: \"printer jam\", is_closed: true }\n" * 2, "two expected rows have the same key"),
    ("            - { ticket_id: t-1, label: \"printer jam\", is_closed: true }\n", "            - { ticket_id: t-1, label: \"printer jam\", is_closed: 1 }\n", "1 is not a value of type bool"),
])
def test_case_data_must_fit_the_declared_types(old, new, fragment, findings_for):
    found = findings_for(edited((old, new)))
    assert rules(found) == ["case/data"] and fragment in found[0][1]


def test_an_int_value_type_is_held_to_its_bounds(findings_for):
    text = edited(("  Span:\n", "  Level:\n    base: int\n    min: 1\n    max: 3\n  Span:\n"),
                  ("      mail_id: { type: id }\n", "      mail_id: { type: id }\n      level: { type: Level, optional: true }\n"),
                  ("when: { mail_id: m-1,", "when: { level: 4, mail_id: m-1,"))
    found = findings_for(text)
    assert rules(found) == ["case/data"] and "4 breaks max 3 of Level" in found[0][1]


def test_a_record_invariant_holds_for_case_data(findings_for):
    text = edited(("      mail_id: { type: id }\n", "      mail_id: { type: id }\n      span: { type: Span, optional: true }\n"),
                  ("when: { mail_id: m-1,", "when: { span: { low: 5, high: 2 }, mail_id: m-1,"))
    found = findings_for(text)
    assert rules(found) == ["case/data"] and "invariant 'low-is-not-above-high' of Span does not hold" in found[0][1]


def test_two_entities_in_a_list_cannot_share_an_identity(findings_for):
    again = OPENED + '          - event: NoteAdded\n            with: { ticket_id: t-1, added_on: "2026-02-02", note: { note_id: n-1, body: "first" } }\n'
    text = edited((OPENED + '        issuer: { role: agent }\n        when: { ticket_id: t-1, added_on: "2026-02-03", note: { note_id: n-1, body: "tray two" } }',
                   again + '        issuer: { role: agent }\n        when: { ticket_id: t-1, added_on: "2026-02-03", note: { note_id: n-1, body: "tray two" } }'))
    found = findings_for(text)
    assert rules(found) == ["case/invariant-violated"] and "two Note entities have the identity 'n-1'" in found[0][1]


def test_a_computed_value_that_breaks_a_constraint_fails_the_case(findings_for):
    text = edited(("          price: { ref: command.price }\n", "          price: { mul: [{ ref: command.price }, { decimal: \"0.01\" }] }\n"),
                  )
    found = findings_for(text)
    assert rules(found) == ["case/invariant-violated"]
    assert "event TicketOpened: field 'price': \"0.125\" has more than 2 decimal places (Price)" in found[0][1]


@pytest.mark.parametrize("given,fragment", [
    ('          - event: NoteAdded\n            with: { ticket_id: t-1, added_on: "2026-02-03", note: { note_id: n-1, body: "x" } }\n', "NoteAdded needs a Ticket that exists"),
    (OPENED + OPENED, "TicketOpened creates a Ticket that already exists"),
])
def test_given_events_must_be_a_possible_history(given, fragment, findings_for):
    found = findings_for(edited((OPENED + CLOSE_WHEN, given + CLOSE_WHEN)))
    assert rules(found) == ["case/given-not-possible"] and fragment in found[0][1]


def test_an_unknown_event_or_command_in_a_case_is_unresolved(findings_for):
    assert rules(findings_for(edited((OPENED + CLOSE_WHEN, OPENED.replace("TicketOpened", "TicketFiled") + CLOSE_WHEN)))) == ["ref/unresolved"]
    assert rules(findings_for(edited(("            - command: CloseTicket\n", "            - command: ShutTicket\n")))) == ["ref/unresolved"]


# Read models, queries, policies, translations and slices.

@pytest.mark.parametrize("old,new,expected", [
    ("      - event: TicketClosed\n        action: update", "      - event: TicketShelved\n        action: update", ["ref/unresolved"]),
    ("        key: { ref: event.ticket_id }\n        set:\n          is_closed", "        key: { ref: event.closed_on }\n        set:\n          is_closed", ["expr/assignment"]),
    ("          is_closed: { bool: true }\n", "          is_closed: { not: { ref: row.is_closed } }\n", []),
    ("          is_closed: { bool: false }\n", "          is_closed: { ref: row.is_closed }\n", ["expr/unknown-root"]),
    ("    read_model: TicketList\n    where", "    read_model: TicketBoard\n    where", ["ref/unresolved"]),
    ("    where: { not: { ref: row.is_closed } }\n", "    parameters:\n      label: { type: Label }\n    where: { eq: [{ ref: row.label }, { ref: parameters.label }] }\n", []),
    ("    where: { not: { ref: row.is_closed } }\n", "    where: { ref: row.label }\n", ["expr/type"]),
    ("    event: NoteAdded\n", "    event: NoteShelved\n", ["ref/unresolved"]),
    ("    issues: CloseTicket\n", "    issues: ShutTicket\n", ["ref/unresolved"]),
    (POLICY_WHEN, "    when: { ref: event.added_on }\n", ["expr/type"]),
    ("    from: Mail\n", "    from: Letter\n", ["ref/unresolved"]),
    ("    command: CloseTicket\n", "    command: ShutTicket\n", ["ref/unresolved", "slice/unsliced-element"]),
    ("    fields:\n      ticket_id: { type: id }\n      label: { type: Label }\n      is_closed", "    fields:\n      ticket_id: { type: id, optional: true }\n      label: { type: Label }\n      is_closed", ["read-model/key"]),
])
def test_read_side_and_reaction_references(old, new, expected, findings_for):
    assert sorted(rules(findings_for(edited((old, new))))) == sorted(expected)


@pytest.mark.parametrize("action,fragment", [("update", "update on NoteAdded: the row \"t-9\" does not exist"),
                                             ("delete", "delete on NoteAdded: the row \"t-9\" does not exist")])
def test_a_projection_cannot_touch_a_row_that_is_not_there(action, fragment, findings_for):
    projection = "      - event: NoteAdded\n        action: %s\n        key: { text: \"t-9\" }\n" % action
    projection += "        set:\n          is_closed: { bool: true }\n" if action == "update" else ""
    closed = '          - event: TicketClosed\n            with: { ticket_id: t-1, closed_on: "2026-02-04" }\n'
    note = '          - event: NoteAdded\n            with: { ticket_id: t-1, added_on: "2026-02-03", note: { note_id: n-1, body: "x" } }\n'
    text = edited(("      - event: TicketClosed\n        action: update\n", projection + "      - event: TicketClosed\n        action: update\n"),
                  (OPENED + closed, OPENED + note + closed))
    found = findings_for(text.replace('key: { text: "t-9" }', 'key: { ref: event.note.note_id }').replace("t-9", "n-1"))
    assert rules(found) == ["case/projection-conflict"] and fragment.replace("t-9", "n-1") in found[0][1]


READS = """    reads:
      read_model: TicketList
      key: { ref: event.ticket_id }
"""


def test_a_policy_can_read_a_row_and_does_nothing_without_one(findings_for):
    with_row = edited((POLICY_WHEN, READS + "    when: { and: [{ not: { ref: row.is_closed } }, { eq: [{ ref: event.note.body }, { text: \"please close\" }] }] }\n"))
    assert findings_for(with_row) == []
    no_row = with_row.replace("key: { ref: event.ticket_id }\n    when", "key: { ref: event.note.note_id }\n    when")
    found = findings_for(no_row)
    assert rules(found) == ["case/then-mismatch"] and "the rules give []" in found[0][1]


def test_a_policy_read_must_use_the_key_type_and_a_declared_read_model(findings_for):
    assert rules(findings_for(edited((POLICY_WHEN, READS.replace("event.ticket_id", "event.added_on"))))) == ["expr/assignment"]
    assert rules(findings_for(edited((POLICY_WHEN, READS.replace("TicketList", "TicketBoard"))))) == ["ref/unresolved"]


def test_a_policy_whose_condition_is_false_issues_nothing(findings_for):
    found = findings_for(edited((POLICY_WHEN, '    when: { eq: [{ ref: event.note.body }, { text: "shut it" }] }\n')))
    assert rules(found) == ["case/then-mismatch"] and "the rules give []" in found[0][1]
    quiet = edited((POLICY_WHEN, '    when: { eq: [{ ref: event.note.body }, { text: "shut it" }] }\n'),
                   ("          commands:\n            - command: CloseTicket\n              with: { ticket_id: t-1, closed_on: \"2026-02-03\" }\n", "          commands: []\n"))
    assert findings_for(quiet) == [("case/policy-outcome-not-covered", "no automation case shows CloseTicketOnRequest issuing CloseTicket")]


def test_an_automation_case_is_triggered_by_the_policy_event(findings_for):
    text = edited(('        when:\n          event: NoteAdded\n          with: { ticket_id: t-1, added_on: "2026-02-03", note: { note_id: n-1, body: "please close" } }\n',
                   '        when:\n          event: TicketClosed\n          with: { ticket_id: t-1, closed_on: "2026-02-03" }\n'))
    found = findings_for(text)
    assert found == [("case/data", "CloseTicketOnRequest reacts to NoteAdded, not to TicketClosed")]


def test_a_translation_that_gives_a_wrong_command_is_a_mismatch(findings_for):
    found = findings_for(edited(("      added_on: { ref: external.sent_on }\n", "      added_on: { add_days: [{ ref: external.sent_on }, { int: 1 }] }\n")))
    assert rules(found) == ["case/then-mismatch"] and '"added_on": "2026-02-04"' in found[0][1]
