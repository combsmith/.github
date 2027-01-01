"""How a command handles a repeat: the declaration, and the repeat the validator runs after every accepted case."""

import pytest

from conftest import BASE, edited
from rule_fixtures import REOPEN, SHUT_BY_KEY
from test_lifecycle_and_coverage import STATELESS

OPEN_TICKET = "    repeat: { by: refusal, rejection: TicketExists }\n"
ADD_NOTE = "    repeat: { by: key }\n"
CLOSE_TICKET = "    repeat: { by: refusal, rejection: TicketIsShut }\n"
# RenameQueue, from the model without a lifecycle: it emits QueueRenamed every time it is accepted.
RENAME_QUEUE = "    issued_by: { anyone: true }\n    repeat: { by: key }\n"
RENAMED_AGAIN = '[{"event": "QueueRenamed", "with": {"queue_id": "q-1", "title": "third"}}]'
ONLY_A_NEW_TITLE = ("      - event: QueueRenamed\n        with:\n",
                    "      - event: QueueRenamed\n        when: { ne: [{ ref: state.title }, { ref: command.title }] }\n        with:\n")


ONLY_WHEN_OPEN = ("      - event: TicketClosed\n        with:\n",
                  "      - event: TicketClosed\n        when: { ne: [{ ref: state.phase }, { enum: Phase.shut }] }\n        with:\n")


def rules(findings):
    return [rule for rule, _ in findings]


def mismatch(case, command, declared, actual):
    return ("case/repeat-mismatch", "case '%s': %s declares that a repeat is %s, but issued again after this case the rules give %s"
            % (case, command, declared, actual))


BY_NATURE = "accepted with no event, by nature"


def renaming(declared, *more):
    return edited(*(STATELESS + [(RENAME_QUEUE, RENAME_QUEUE.replace("{ by: key }", declared))] + list(more)))


# The declaration.

def test_a_command_that_does_not_say_how_it_handles_a_repeat_is_an_error(findings_for):
    found = findings_for(edited((CLOSE_TICKET, "")))
    assert rules(found) == ["schema/missing-field"] and "'repeat'" in found[0][1]


@pytest.mark.parametrize("declared,rule", [
    ("{}", "schema/missing-field"),
    ("{ by: chance }", "schema/value"),
    ("{ by: [key, nature] }", "schema/value"),
    ("{ by: refusal }", "schema/missing-field"),
    ("{ by: key, rejection: TicketIsShut }", "schema/value"),
    ("{ by: nature, rejection: TicketIsShut }", "schema/value"),
    ("{ rejection: TicketIsShut }", "schema/missing-field"),
    ("{ by: refusal, rejection: ticket-is-shut }", "schema/value"),
    ("{ by: key, within_days: 7 }", "schema/unknown-field"),
    ("key", "schema/type"),
    ('"safe to send twice"', "schema/type"),
    ("true", "schema/type"),
])
def test_a_repeat_is_declared_in_one_of_three_ways_and_never_as_text(declared, rule, findings_for):
    assert rules(findings_for(edited((CLOSE_TICKET, "    repeat: %s\n" % declared)))) == [rule]


def test_a_rejection_is_named_only_for_a_refusal(findings_for):
    found = findings_for(edited((CLOSE_TICKET, "    repeat: { by: key, rejection: TicketIsShut }\n")))
    assert found == [("schema/value", "this field cannot be used here: rejection")]


# The repeat is run: after each accepted case, the same command by the same issuer, on the state the case left.

def test_the_three_ways_are_each_held_to_what_the_rules_do(findings_for):
    """OpenTicket and CloseTicket refuse a repeat with the rejection they name; AddNote is recorded by key."""
    assert OPEN_TICKET in BASE and ADD_NOTE in BASE and CLOSE_TICKET in BASE
    assert findings_for(BASE) == []


def test_a_command_declared_safe_by_nature_that_would_emit_again_is_wrong(findings_for):
    found = findings_for(renaming("{ by: nature }"))
    assert found == [mismatch("a-queue-is-renamed-any-number-of-times", "RenameQueue", BY_NATURE, "acceptance with " + RENAMED_AGAIN)]


def test_a_command_is_safe_by_nature_when_its_repeat_is_accepted_and_emits_nothing(findings_for):
    assert findings_for(edited((CLOSE_TICKET, "    repeat: { by: nature }\n"), ONLY_WHEN_OPEN)) == []


def test_a_command_declared_safe_by_nature_that_refuses_a_repeat_is_wrong(findings_for):
    found = findings_for(edited((CLOSE_TICKET, "    repeat: { by: nature }\n")))
    assert found == [mismatch("a-ticket-is-closed", "CloseTicket", BY_NATURE, "the rejection TicketIsShut")]


def test_a_refusal_names_the_rejection_the_rules_give(findings_for):
    found = findings_for(edited((CLOSE_TICKET, "    repeat: { by: refusal, rejection: TicketMissing }\n")))
    assert found == [mismatch("a-ticket-is-closed", "CloseTicket", "refused with TicketMissing", "the rejection TicketIsShut")]


def test_a_rejection_that_nothing_declares_is_never_what_the_rules_give(findings_for):
    found = findings_for(edited((CLOSE_TICKET, "    repeat: { by: refusal, rejection: TicketSentTwice }\n")))
    assert found == [mismatch("a-ticket-is-closed", "CloseTicket", "refused with TicketSentTwice", "the rejection TicketIsShut")]


def test_a_command_declared_to_refuse_a_repeat_that_would_accept_it_is_wrong(findings_for):
    found = findings_for(renaming("{ by: refusal, rejection: QueueExists }"))
    assert found == [mismatch("a-queue-is-renamed-any-number-of-times", "RenameQueue", "refused with QueueExists",
                              "acceptance with " + RENAMED_AGAIN)]
    found = findings_for(renaming("{ by: refusal, rejection: QueueExists }", ONLY_A_NEW_TITLE))
    assert found == [mismatch("a-queue-is-renamed-any-number-of-times", "RenameQueue", "refused with QueueExists", "acceptance with no event")]


def test_a_repeat_that_breaks_a_rule_is_reported_for_every_accepted_case(findings_for):
    """Adding the same note twice would put two notes with one identity on the ticket."""
    found = findings_for(edited((ADD_NOTE, "    repeat: { by: nature }\n")))
    stopped = "a step the rules do not allow (after NoteAdded: field 'notes': two Note entities have the identity '%s')"
    assert found == [mismatch("a-note-is-added", "AddNote", BY_NATURE, stopped % "n-1"),
                     mismatch("a-caller-adds-a-note-of-their-own", "AddNote", BY_NATURE, stopped % "c-1")]


def test_a_command_recorded_by_key_is_not_issued_again(findings_for):
    """The record answers its repeat, not a rule, so whatever the rules would do the second time is not looked at."""
    assert findings_for(edited((CLOSE_TICKET, "    repeat: { by: key }\n"))) == []
    assert findings_for(renaming("{ by: key }", ONLY_A_NEW_TITLE)) == []


def test_the_repeat_is_issued_by_the_same_issuer(findings_for):
    """A caller's repeat is a caller's: it meets the transition refusal, not the refusal of an issuer who is not permitted."""
    text = edited((CLOSE_TICKET.replace("    repeat", "    issued_by: { roles: [agent], automation: true }\n    repeat"),
                   "    issued_by: { roles: [agent], automation: true }\n    repeat: { by: refusal, rejection: TicketOffLimits }\n"))
    found = findings_for(text)
    assert found == [mismatch("a-ticket-is-closed", "CloseTicket", "refused with TicketOffLimits", "the rejection TicketIsShut")]


def test_a_case_that_fails_is_not_repeated(findings_for):
    text = edited((CLOSE_TICKET, "    repeat: { by: nature }\n"), ("            phase: shut\n", "            phase: open\n"))
    assert rules(findings_for(text)) == ["case/then-mismatch"]


def test_an_accepted_case_that_emits_nothing_has_nothing_to_repeat(findings_for):
    """The state is as it was, so the repeat is the same command on the same state. A refusal cannot be shown from it."""
    still = ("          state: { queue_id: q-1, title: \"third\" }\n", """          state: { queue_id: q-1, title: "third" }
      - name: a-queue-keeps-its-title
        given:
          - event: QueueCreated
            with: { queue_id: q-1, title: "first" }
        issuer: { anyone: true }
        when: { queue_id: q-1, title: "first" }
        then:
          events: []
""")
    found = findings_for(renaming("{ by: refusal, rejection: QueueExists }", ONLY_A_NEW_TITLE, still))
    assert [message.split("'")[1] for _, message in found] == ["a-queue-is-renamed-any-number-of-times"]


# The late repeat: the same command again, after later commands that the cases and their histories show.

def late(command, declared, case, later, repeat, events):
    return ("case/late-repeat", "%s declares that a repeat is %s, but a late repeat acts again: after case '%s', %s; then the repeat of %s "
            "emits %s. Declare 'by: key', or add a rule that refuses every late repeat"
            % (command, declared, case, "; ".join("%s is accepted (%s)" % step for step in later), repeat, events))


REOPENED = ('ReopenTicket {"ticket_id": "t-1"} by {"anyone": true}', "as in case 'a-shut-ticket-is-reopened'")
CLOSED_AGAIN = ('CloseTicket {"closed_on": "2026-02-04", "ticket_id": "t-1"} by {"role": "agent"}',
                '[{"event": "TicketClosed", "with": {"closed_on": "2026-02-04", "ticket_id": "t-1"}}]')
RENAMED_TO_THIRD = 'RenameQueue {"queue_id": "q-1", "title": "third"} by {"anyone": true}'
RENAME_CASE = "a-queue-is-renamed-any-number-of-times"


def test_a_refused_repeat_that_acts_again_once_the_refusing_state_is_left_is_wrong(findings_for):
    """Close, reopen, then the first close again: the ticket is shut a second time."""
    found = findings_for(edited(*REOPEN))
    assert found == [late("CloseTicket", "refused with TicketIsShut", "a-ticket-is-closed", [REOPENED], *CLOSED_AGAIN)]


def test_a_repeat_safe_by_nature_that_acts_again_after_a_later_command_is_wrong(findings_for):
    found = findings_for(edited(*REOPEN, (CLOSE_TICKET, "    repeat: { by: nature }\n"), ONLY_WHEN_OPEN))
    assert found == [late("CloseTicket", BY_NATURE, "a-ticket-is-closed", [REOPENED], *CLOSED_AGAIN)]


def test_a_command_recorded_by_key_has_no_late_repeat(findings_for):
    assert findings_for(edited(*REOPEN, SHUT_BY_KEY)) == []


def test_a_later_command_is_read_back_from_the_history_of_a_case(findings_for):
    """The case renames from "second" to "third". Its history shows a rename to "second", and after that one the repeat acts."""
    found = findings_for(renaming("{ by: nature }", ONLY_A_NEW_TITLE))
    second = ('RenameQueue {"queue_id": "q-1", "title": "second"} by {"anyone": true}',
              "read back from QueueRenamed in the history of case '%s'" % RENAME_CASE)
    assert found == [late("RenameQueue", BY_NATURE, RENAME_CASE, [second], RENAMED_TO_THIRD, RENAMED_AGAIN)]


RENAMED_ON = [(RENAME_QUEUE.replace("{ by: key }", "{ by: nature }") + "    fields:\n", RENAME_QUEUE.replace("{ by: key }", "{ by: nature }")
               + "    fields:\n      renamed_on: { type: date }\n"),
              ('when: { queue_id: q-1, title: "third" }', 'when: { queue_id: q-1, title: "third", renamed_on: "2026-02-05" }'),
              ('when: { queue_id: q-9, title: "third" }', 'when: { queue_id: q-9, title: "third", renamed_on: "2026-02-05" }')]
ANOTHER_TITLE = ("      - name: an-unknown-queue-is-not-renamed\n", """      - name: a-queue-takes-another-title
        given:
          - event: QueueCreated
            with: { queue_id: q-7, title: "first" }
        issuer: { anyone: true }
        when: { queue_id: q-7, title: "fourth", renamed_on: "2026-02-06" }
        then:
          events:
            - event: QueueRenamed
              with: { queue_id: q-7, title: "fourth" }
      - name: an-unknown-queue-is-not-renamed
""")


def test_an_event_that_does_not_hold_the_whole_command_is_not_read_back(findings_for):
    """The event has no 'renamed_on', so the history gives no command, and no case shows another title: nothing is found."""
    assert findings_for(renaming("{ by: nature }", ONLY_A_NEW_TITLE, *RENAMED_ON)) == []


def test_a_later_command_is_taken_from_another_case_and_sent_to_the_same_instance(findings_for):
    """The other case renames queue q-7. Sent to q-1 after the first case, it is accepted, and then the repeat acts.
    Two cases show RenameQueue accepted; the command is reported once, with the first sequence found."""
    found = findings_for(renaming("{ by: nature }", ONLY_A_NEW_TITLE, *RENAMED_ON, ANOTHER_TITLE))
    fourth = ('RenameQueue {"queue_id": "q-1", "renamed_on": "2026-02-06", "title": "fourth"} by {"anyone": true}',
              "as in case 'a-queue-takes-another-title'")
    assert found == [late("RenameQueue", BY_NATURE, RENAME_CASE, [fourth],
                          'RenameQueue {"queue_id": "q-1", "renamed_on": "2026-02-05", "title": "third"} by {"anyone": true}', RENAMED_AGAIN)]


def test_a_command_read_back_must_fit_the_types_of_the_command(findings_for):
    """The history holds a title the command could never carry, so no command is read back from it."""
    short = [("    repeat: { by: nature }\n    fields:\n      queue_id: { type: id }\n      title: { type: text }\n",
              "    repeat: { by: nature }\n    fields:\n      queue_id: { type: id }\n      title: { type: Label }\n"),
             ('with: { queue_id: q-1, title: "second" }', 'with: { queue_id: q-1, title: "Second 2" }')]
    assert findings_for(renaming("{ by: nature }", ONLY_A_NEW_TITLE, *short)) == []


# A shut ticket can be reopened, but a close dated before the reopening is refused: the first close can never act again.
DATED = [
    ("      closed_on: { type: date, optional: true }\n", "      closed_on: { type: date, optional: true }\n      reopened_on: { type: date, optional: true }\n"),
    ("      ticket_id: { type: id }\n    changes:\n      - { clear: closed_on }\n",
     "      ticket_id: { type: id }\n      reopened_on: { type: date }\n    changes:\n      - { clear: closed_on }\n"
     "      - { set: reopened_on, to: { ref: event.reopened_on } }\n"),
    ("      ticket_id: { type: id }\n    emits:\n      - event: TicketReopened\n        with:\n",
     "      ticket_id: { type: id }\n      reopened_on: { type: date }\n    emits:\n      - event: TicketReopened\n        with:\n"
     "          reopened_on: { ref: command.reopened_on }\n"),
    ("      closed_on: { type: date }\n    emits:\n      - event: TicketClosed\n", """      closed_on: { type: date }
    requires:
      - name: the-close-is-not-before-a-reopening
        rule: { gt: [{ ref: command.closed_on }, { or_else: [{ ref: state.reopened_on }, { date: "2000-01-01" }] }] }
        rejection: ClosedBeforeReopening
    emits:
      - event: TicketClosed
"""),
    ("        when: { ticket_id: t-1 }\n", '        when: { ticket_id: t-1, reopened_on: "2026-02-10" }\n'),
    ("              with: { ticket_id: t-1 }\n", '              with: { ticket_id: t-1, reopened_on: "2026-02-10" }\n'),
    ("      - name: a-ticket-is-closed\n", """      - name: a-close-from-before-the-reopening-is-refused
        given:
          - event: TicketOpened
            with: { ticket_id: t-1, label: "printer jam", price: "12.50", urgency: low }
          - event: TicketClosed
            with: { ticket_id: t-1, closed_on: "2026-02-04" }
          - event: TicketReopened
            with: { ticket_id: t-1, reopened_on: "2026-02-10" }
        issuer: { role: agent }
        when: { ticket_id: t-1, closed_on: "2026-02-04" }
        then:
          rejected: ClosedBeforeReopening
      - name: a-ticket-is-closed
"""),
]


def test_a_late_repeat_refused_for_another_reason_than_the_declared_one_is_not_reported(findings_for):
    """Straight after the case the repeat is refused with TicketIsShut, as declared. After a reopening it is refused with
    ClosedBeforeReopening. Nothing changes either way, so the declaration stands."""
    assert findings_for(edited(*REOPEN, *DATED)) == []


def test_a_rule_that_does_not_stop_the_repeat_for_good_is_still_found(findings_for):
    """The same model, but the rule now lets a close through on the day of the reopening, and the first close is of that day."""
    same_day = [("rule: { gt: [{ ref: command.closed_on }, { or_else: [{ ref: state.reopened_on }",
                 "rule: { gte: [{ ref: command.closed_on }, { or_else: [{ ref: state.reopened_on }"),
                ('        when: { ticket_id: t-1, reopened_on: "2026-02-10" }\n', '        when: { ticket_id: t-1, reopened_on: "2026-02-04" }\n'),
                ('              with: { ticket_id: t-1, reopened_on: "2026-02-10" }\n', '              with: { ticket_id: t-1, reopened_on: "2026-02-04" }\n')]
    found = findings_for(edited(*REOPEN, *DATED, *same_day))
    assert rules(found) == ["case/late-repeat"] and "after case 'a-ticket-is-closed', ReopenTicket" in found[0][1]


def test_the_search_for_a_late_repeat_is_bounded(findings_for, monkeypatch):
    """At most LATE_STEPS later commands, over at most LATE_STATES states. Past either bound nothing is reported."""
    from domain_model import cases

    assert (cases.LATE_STEPS, cases.LATE_STATES) == (3, 64)
    monkeypatch.setattr(cases, "LATE_STEPS", 0)
    assert findings_for(edited(*REOPEN)) == []
    monkeypatch.setattr(cases, "LATE_STEPS", 3)
    monkeypatch.setattr(cases, "LATE_STATES", 1)
    assert findings_for(edited(*REOPEN)) == []


def test_a_late_repeat_is_looked_for_only_when_every_case_passes(findings_for):
    found = findings_for(edited(*REOPEN, ("            phase: shut\n", "            phase: open\n")))
    assert rules(found) == ["case/then-mismatch"]


def test_a_late_repeat_is_found_after_two_later_commands(findings_for):
    """A reopened ticket takes a close only once it has a note: reopen, add a note, then the first close again."""
    noted = [("      closed_on: { type: date }\n    emits:\n      - event: TicketClosed\n", """      closed_on: { type: date }
    requires:
      - name: a-reopened-ticket-is-closed-with-a-note
        rule: { or: [{ not: { present: { ref: state.reopened_on } } }, { gt: [{ count: { ref: state.notes } }, { int: 0 }] }] }
        rejection: ReopenedWithoutNote
    emits:
      - event: TicketClosed
"""), ("          rejected: ClosedBeforeReopening\n", "          rejected: ReopenedWithoutNote\n")]
    found = findings_for(edited(*REOPEN, *(DATED[:3] + DATED[4:]), *noted))
    note = ('AddNote {"added_on": "2026-02-03", "note": {"body": "tray two", "note_id": "n-1"}, "ticket_id": "t-1"} by {"role": "agent"}',
            "as in case 'a-note-is-added'")
    reopened = ('ReopenTicket {"reopened_on": "2026-02-10", "ticket_id": "t-1"} by {"anyone": true}', REOPENED[1])
    assert found == [late("CloseTicket", "refused with TicketIsShut", "a-ticket-is-closed", [reopened, note], *CLOSED_AGAIN)]
