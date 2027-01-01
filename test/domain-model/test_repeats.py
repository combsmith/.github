"""How a command handles a repeat: the declaration, and the repeat the validator runs after every accepted case."""

import pytest

from conftest import BASE, edited
from test_lifecycle_and_coverage import STATELESS

OPEN_TICKET = "    repeat: { by: refusal, rejection: TicketExists }\n"
ADD_NOTE = "    repeat: { by: key }\n"
CLOSE_TICKET = "    repeat: { by: refusal, rejection: TicketIsShut }\n"
# RenameQueue, from the model without a lifecycle: it emits QueueRenamed every time it is accepted.
RENAME_QUEUE = "    issued_by: { anyone: true }\n    repeat: { by: key }\n"
RENAMED_AGAIN = '[{"event": "QueueRenamed", "with": {"queue_id": "q-1", "title": "third"}}]'
ONLY_A_NEW_TITLE = ("      - event: QueueRenamed\n        with:\n",
                    "      - event: QueueRenamed\n        when: { ne: [{ ref: state.title }, { ref: command.title }] }\n        with:\n")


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
    assert findings_for(renaming("{ by: nature }", ONLY_A_NEW_TITLE)) == []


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
