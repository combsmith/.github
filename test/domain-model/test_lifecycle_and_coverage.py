"""An aggregate without a lifecycle, and the cases every transition and policy outcome needs."""

from conftest import BASE, edited

LAST = '              with: { ticket_id: t-1, added_on: "2026-02-03", note: { note_id: m-1, body: "still jammed" } }\n'
assert BASE.endswith(LAST)
CREATED = "          - event: QueueCreated\n            with: { queue_id: q-1, title: \"first\" }\n"
RENAMED = "          - event: QueueRenamed\n            with: { queue_id: q-1, title: \"second\" }\n"
QUEUE_REFUSALS = "    refusals:\n      absent: QueueMissing\n      present: QueueExists\n"
# A Queue has no states: it is created and renamed, nothing more.
STATELESS = [
    ("\nevents:\n", """  Queue:
    identity: queue_id
    state:
      queue_id: { type: id }
      title: { type: text }
    invariants:
      - name: a-queue-has-a-title
        rule: { gt: [{ length: { ref: state.title } }, { int: 0 }] }
%s
events:
""" % QUEUE_REFUSALS),
    ("\ncommands:\n", """  QueueCreated:
    aggregate: Queue
    creates: true
    fields:
      queue_id: { type: id }
      title: { type: text }
    changes:
      - { set: queue_id, to: { ref: event.queue_id } }
      - { set: title, to: { ref: event.title } }
  QueueRenamed:
    aggregate: Queue
    fields:
      queue_id: { type: id }
      title: { type: text }
    changes:
      - { set: title, to: { ref: event.title } }

commands:
"""),
    ("\nread_models:\n", """  CreateQueue:
    aggregate: Queue
    issued_by: { anyone: true }
    repeat: { by: refusal, rejection: QueueExists }
    fields:
      queue_id: { type: id }
      title: { type: text }
    emits:
      - event: QueueCreated
        with:
          queue_id: { ref: command.queue_id }
          title: { ref: command.title }
  RenameQueue:
    aggregate: Queue
    issued_by: { anyone: true }
    repeat: { by: key }
    fields:
      queue_id: { type: id }
      title: { type: text }
    emits:
      - event: QueueRenamed
        with:
          queue_id: { ref: command.queue_id }
          title: { ref: command.title }

read_models:
"""),
    (LAST, LAST + """  create-queue:
    type: state-change
    command: CreateQueue
    cases:
      - name: a-queue-is-created
        issuer: { anyone: true }
        when: { queue_id: q-1, title: "first" }
        then:
          events:
            - event: QueueCreated
              with: { queue_id: q-1, title: "first" }
      - name: a-queue-is-created-once
        given:
%s        issuer: { anyone: true }
        when: { queue_id: q-1, title: "again" }
        then:
          rejected: QueueExists
  rename-queue:
    type: state-change
    command: RenameQueue
    cases:
      - name: a-queue-is-renamed-any-number-of-times
        given:
%s%s        issuer: { anyone: true }
        when: { queue_id: q-1, title: "third" }
        then:
          events:
            - event: QueueRenamed
              with: { queue_id: q-1, title: "third" }
          state: { queue_id: q-1, title: "third" }
      - name: an-unknown-queue-is-not-renamed
        issuer: { anyone: true }
        when: { queue_id: q-9, title: "third" }
        then:
          rejected: QueueMissing
""" % (CREATED, CREATED, RENAMED)),
]


def rules(findings):
    return [rule for rule, _ in findings]


# An aggregate without a lifecycle.

def test_an_aggregate_needs_no_lifecycle(findings_for):
    assert findings_for(edited(*STATELESS)) == []


def test_without_a_lifecycle_an_event_for_an_unknown_instance_is_not_a_possible_history(findings_for):
    found = findings_for(edited(*STATELESS, (CREATED + RENAMED, RENAMED)))
    assert rules(found) == ["case/given-not-possible"] and "QueueRenamed needs a Queue that exists" in found[0][1]


def test_without_a_lifecycle_an_instance_is_still_created_once(findings_for):
    found = findings_for(edited(*STATELESS, (CREATED + RENAMED, CREATED + CREATED)))
    assert rules(found) == ["case/given-not-possible"] and "QueueCreated creates a Queue that already exists" in found[0][1]


def test_without_a_lifecycle_a_command_for_an_unknown_instance_is_refused(findings_for):
    found = findings_for(edited(*STATELESS, ("          rejected: QueueMissing\n", "          events:\n            - event: QueueRenamed\n              with: { queue_id: q-9, title: \"third\" }\n")))
    assert rules(found) == ["case/then-mismatch"] and "the rules give the rejection QueueMissing" in found[0][1]


def test_without_a_lifecycle_invariants_still_hold(findings_for):
    found = findings_for(edited(*STATELESS, ('when: { queue_id: q-1, title: "third" }', 'when: { queue_id: q-1, title: "" }'),
                                ('with: { queue_id: q-1, title: "third" }\n          state: { queue_id: q-1, title: "third" }', 'with: { queue_id: q-1, title: "" }')))
    assert rules(found) == ["case/invariant-violated"]


def test_without_a_lifecycle_every_state_field_still_needs_a_source(findings_for):
    found = findings_for(edited(*STATELESS, ("      title: { type: text }\n    invariants:", "      title: { type: text }\n      owner: { type: text, optional: true }\n    invariants:")))
    assert rules(found) == ["source/unsourced-field"]


def test_without_a_lifecycle_there_is_no_transition_refusal(findings_for):
    found = findings_for(edited(*STATELESS, (QUEUE_REFUSALS, QUEUE_REFUSALS + "      transition: QueueIsFixed\n")))
    assert found == [("aggregate/transition-refusal", "'Queue' has no lifecycle, so no transition can refuse a command; remove 'transition'")]


def test_with_a_lifecycle_the_transition_refusal_is_named(findings_for):
    found = findings_for(edited(("      transition: TicketIsShut\n", "")))
    assert found == [("aggregate/transition-refusal", "'Ticket' has a lifecycle; name the rejection for a command that no transition allows: 'transition'")]


# A case for every transition.

BY_PRICE = ("        - { from: open, to: shut, event: TicketClosed }\n",
            "        - from: open\n          to: shut\n          event: TicketClosed\n          guard: { lt: [{ ref: state.price }, { decimal: \"100.00\" }] }\n"
            "        - from: open\n          to: shut\n          event: TicketClosed\n          guard: { gte: [{ ref: state.price }, { decimal: \"100.00\" }] }\n")
DEAR = '          - event: TicketOpened\n            with: { ticket_id: t-2, label: "new desk", price: "150.00", urgency: low }\n'
DEAR_CLOSED = '          - event: TicketClosed\n            with: { ticket_id: t-2, closed_on: "2026-02-05" }\n'
CLOSE_SLICE_END = "            closed_on: \"2026-02-04\"\n  ticket-list:\n"
DEAR_CASE = ("      - name: a-dear-ticket-is-closed\n        given:\n" + DEAR
             + "        issuer: { role: agent }\n        when: { ticket_id: t-2, closed_on: \"2026-02-05\" }\n        then:\n          events:\n  " + DEAR_CLOSED.replace("\n    ", "\n      "))
UNCOVERED = ("no state change case fires this transition of Ticket (from 'open' to 'shut' on TicketClosed, with its guard true); "
             "the command in 'when' must cause it, and a 'given' history does not count")


def test_two_transitions_that_differ_by_guard_each_need_a_case(findings_for):
    assert findings_for(edited(BY_PRICE)) == [("case/transition-not-covered", UNCOVERED)]
    assert findings_for(edited(BY_PRICE, (CLOSE_SLICE_END, CLOSE_SLICE_END.replace("  ticket-list:\n", DEAR_CASE + "  ticket-list:\n")))) == []


def test_a_transition_taken_only_in_a_given_history_is_not_covered(findings_for):
    listed = "            - { ticket_id: t-1, label: \"printer jam\", is_closed: true }\n"
    given = '          - event: TicketClosed\n            with: { ticket_id: t-1, closed_on: "2026-02-04" }\n        then:\n          rows:\n'
    found = findings_for(edited(BY_PRICE, (given, DEAR + DEAR_CLOSED + given), (listed, listed + "            - { ticket_id: t-2, label: \"new desk\", is_closed: true }\n")))
    assert found == [("case/transition-not-covered", UNCOVERED)]


def test_a_rejected_command_covers_no_transition(findings_for):
    refused = DEAR_CASE.replace("when: { ticket_id: t-2,", "when: { ticket_id: t-3,")
    refused = refused[:refused.index("          events:")] + "          rejected: TicketMissing\n"
    found = findings_for(edited(BY_PRICE, (CLOSE_SLICE_END, CLOSE_SLICE_END.replace("  ticket-list:\n", refused + "  ticket-list:\n"))))
    assert found == [("case/transition-not-covered", UNCOVERED)]


def test_an_uncovered_transition_without_a_guard_is_named(findings_for):
    extra = "        - { from: open, to: shut, event: TicketClosed }\n"
    found = findings_for(edited((extra, extra + "        - { from: open, to: open, event: TicketRelabelled }\n"),
                                ("\ncommands:\n", "  TicketRelabelled:\n    aggregate: Ticket\n    fields:\n      ticket_id: { type: id }\n      label: { type: Label }\n    changes:\n      - { set: label, to: { ref: event.label } }\n\ncommands:\n"),
                                ("      - event: TicketClosed\n        with:\n          ticket_id: { ref: command.ticket_id }\n",
                                 "      - event: TicketRelabelled\n        when: { lt: [{ ref: command.closed_on }, { date: \"2026-01-01\" }] }\n        with:\n          ticket_id: { ref: command.ticket_id }\n          label: { text: \"late\" }\n"
                                 "      - event: TicketClosed\n        with:\n          ticket_id: { ref: command.ticket_id }\n")))
    assert found == [("case/transition-not-covered",
                      "no state change case fires this transition of Ticket (from 'open' to 'open' on TicketRelabelled); "
                      "the command in 'when' must cause it, and a 'given' history does not count")]


# A case for every outcome of a policy.

ISSUING = BASE[BASE.index("      - name: a-request-closes-the-ticket\n"):BASE.index("      - name: any-other-note-closes-nothing\n")]
NOTHING = BASE[BASE.index("      - name: any-other-note-closes-nothing\n"):BASE.index("  file-mail-as-note:\n")]
POLICY_WHEN = '    when: { eq: [{ ref: event.note.body }, { text: "please close" }] }\n'


def test_a_policy_with_a_condition_needs_a_case_where_it_issues_nothing(findings_for):
    assert findings_for(edited((NOTHING, ""))) == [
        ("case/policy-outcome-not-covered", "no automation case shows CloseTicketOnRequest issuing nothing because its 'when' is false")]


def test_a_policy_needs_a_case_where_it_issues_its_command(findings_for):
    assert findings_for(edited((ISSUING, ""))) == [
        ("case/policy-outcome-not-covered", "no automation case shows CloseTicketOnRequest issuing CloseTicket")]


def test_a_policy_without_a_condition_has_one_outcome(findings_for):
    assert findings_for(edited((POLICY_WHEN, ""), (NOTHING, ""))) == []


def test_coverage_is_reported_only_when_every_case_passes(findings_for):
    found = findings_for(edited((NOTHING, ""), ("is_closed: true }", "is_closed: false }")))
    assert rules(found) == ["case/then-mismatch"]
