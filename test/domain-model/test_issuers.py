"""Who may issue a command: roles, automations, the refusal and its place in the order."""

import pytest

import rule_fixtures
from conftest import BASE, edited

ADD_NOTE = "    issued_by: { roles: [agent, caller], automation: true }\n"
CLOSE_TICKET = "    issued_by: { roles: [agent], automation: true }\n"
FOR_CALLER = "        for: [caller]\n"
AGENT_ADDS = '        issuer: { role: agent }\n        when: { ticket_id: t-1, added_on: "2026-02-03", note: { note_id: n-1, body: "tray two" } }\n'
AGENT_CLOSES = '        issuer: { role: agent }\n        when: { ticket_id: t-1, closed_on: "2026-02-04" }\n'
CALLER_SIGNS = "        issuer: { role: caller, id: c-1 }\n"
CALLER_CLOSES = "        issuer: { role: caller }\n        when: { ticket_id: t-9, closed_on: \"2026-02-09\" }\n"
STRANGER = BASE[BASE.index("      - name: a-stranger-adds-no-note\n"):BASE.index("  close-ticket:\n")]
CALLER_ADDS = BASE[BASE.index("      - name: a-caller-adds-a-note-of-their-own\n"):BASE.index("      - name: a-stranger-adds-no-note\n")]
AGENT_ADDS_CASE = BASE[BASE.index("      - name: a-note-is-added\n"):BASE.index("      - name: an-empty-note-is-refused\n")]
CALLER_CASE = BASE[BASE.index("      - name: a-caller-closes-nothing\n"):BASE.index("      - name: a-ticket-is-closed\n")]
OPENED = '              with: { ticket_id: t-1, label: "printer jam", price: "12.50", urgency: low }\n'
# OpenTicket for callers only. Every issuer is then a role, so any of its rules may read the issuer's identity.
OWN = [
    ("    issued_by: { anyone: true }\n", "    issued_by: { roles: [caller] }\n"),
    ("      urgency: { type: Urgency }\n    emits:\n", """      urgency: { type: Urgency }
    requires:
      - name: a-ticket-is-not-numbered-after-its-caller
        rule: { ne: [{ ref: issuer.id }, { ref: command.ticket_id }] }
        rejection: TicketNumberTaken
    emits:
"""),
    ("        issuer: { anyone: true }\n", "        issuer: { role: caller, id: c-1 }\n"),
    (OPENED, OPENED + """      - name: a-ticket-numbered-after-its-caller-is-refused
        issuer: { role: caller, id: t-2 }
        when: { ticket_id: t-2, label: "desk lamp", price: "9.00", urgency: low }
        then:
          rejected: TicketNumberTaken
      - name: an-agent-opens-no-ticket
        issuer: { role: agent }
        when: { ticket_id: t-3, label: "desk lamp", price: "9.00", urgency: low }
        then:
          rejected: TicketOffLimits
"""),
]


def rules(findings):
    return [rule for rule, _ in findings]


# Declaring who may issue a command.

def test_a_command_that_does_not_say_who_may_issue_it_is_an_error(findings_for):
    found = findings_for(edited((CLOSE_TICKET, "")))
    assert rules(found) == ["schema/missing-field"] and "issued_by" in found[0][1]


@pytest.mark.parametrize("declared", [
    "{}",
    "{ roles: [] }",
    "{ roles: [agent, agent] }",
    "{ anyone: false }",
    "{ automation: false }",
    "{ anyone: true, roles: [agent] }",
    "{ anyone: true, automation: true }",
])
def test_who_may_issue_a_command_is_stated_in_one_of_the_allowed_forms(declared, findings_for):
    assert rules(findings_for(edited((CLOSE_TICKET, "    issued_by: %s\n" % declared)))) == ["schema/value"]


@pytest.mark.parametrize("declared", ["anyone", "[agent]", '"only the desk staff"'])
def test_who_may_issue_a_command_is_never_text(declared, findings_for):
    assert rules(findings_for(edited((CLOSE_TICKET, "    issued_by: %s\n" % declared)))) == ["schema/type"]


def test_a_role_that_may_issue_a_command_is_declared(findings_for):
    found = findings_for(edited((CLOSE_TICKET, "    issued_by: { roles: [clerk], automation: true }\n")))
    assert found == [("ref/unresolved", "no role named 'clerk'")]


def test_a_role_name_is_snake_case(findings_for):
    assert rules(findings_for(edited(("  caller: {}\n", "  caller: {}\n  NightShift: {}\n")))) == ["schema/name"]


def test_a_role_carries_nothing_but_a_description(findings_for):
    assert rules(findings_for(edited(("  caller: {}\n", "  caller: { may: close tickets }\n")))) == ["schema/unknown-field"]


# The refusal.

def test_an_aggregate_with_a_restricted_command_names_the_refusal(findings_for):
    found = findings_for(edited(("      forbidden: TicketOffLimits\n", "")))
    assert ("aggregate/forbidden-refusal", "'Ticket' has a command that restricts who may issue it; "
            "name the rejection for an issuer who is not permitted: 'forbidden'") in found


def test_an_aggregate_whose_commands_anyone_may_issue_names_no_refusal(findings_for):
    extra = rule_fixtures.EXTRA + [("      transition: QueueIsFixed\n", "      transition: QueueIsFixed\n      forbidden: QueueOffLimits\n")]
    assert findings_for(edited(*extra)) == [
        ("aggregate/forbidden-refusal", "'Queue' has no command that restricts who may issue it, so no issuer is refused; remove 'forbidden'")]


def test_the_refusal_cannot_take_the_name_of_a_declared_thing(findings_for):
    assert "name/duplicate" in rules(findings_for(edited(("      forbidden: TicketOffLimits\n", "      forbidden: TicketList\n"))))


# Cases say who issues the command, and the rules decide.

def test_a_case_that_does_not_say_who_issues_the_command_is_an_error(findings_for):
    found = findings_for(edited((AGENT_CLOSES, AGENT_CLOSES.split("\n", 1)[1])))
    assert rules(found) == ["schema/missing-field"] and "issuer" in found[0][1]


@pytest.mark.parametrize("issuer", ["{}", "{ role: agent, anyone: true }", "{ automation: true, anyone: true }", "{ anyone: false }"])
def test_a_case_names_exactly_one_kind_of_issuer(issuer, findings_for):
    assert rules(findings_for(edited((AGENT_CLOSES, AGENT_CLOSES.replace("{ role: agent }", issuer))))) == ["schema/value"]


def test_only_a_role_has_an_identity(findings_for):
    found = findings_for(edited((AGENT_CLOSES, AGENT_CLOSES.replace("{ role: agent }", "{ automation: true, id: a-1 }"))))
    assert rules(found) == ["schema/missing-field"]


def test_the_role_in_a_case_is_declared(findings_for):
    found = findings_for(edited((AGENT_CLOSES, AGENT_CLOSES.replace("agent", "clerk"))))
    assert found == [("ref/unresolved", "no role named 'clerk'")]


def test_a_permitted_role_is_let_through(findings_for):
    assert findings_for(BASE) == []


def test_a_role_that_is_not_permitted_is_refused(findings_for):
    found = findings_for(edited((AGENT_CLOSES, AGENT_CLOSES.replace("agent", "caller"))))
    assert found == [("case/then-mismatch", "case 'a-ticket-is-closed': the case expects events, the rules give the rejection TicketOffLimits")]


def test_someone_with_no_role_is_refused_unless_anyone_may(findings_for):
    assert findings_for(edited((CALLER_CLOSES, CALLER_CLOSES.replace("{ role: caller }", "{ anyone: true }")))) == []
    found = findings_for(edited((AGENT_CLOSES, AGENT_CLOSES.replace("{ role: agent }", "{ anyone: true }"))))
    assert rules(found) == ["case/then-mismatch"]


@pytest.mark.parametrize("issuer", ["{ role: agent }", "{ role: caller }", "{ automation: true }"])
def test_where_anyone_may_every_issuer_is_let_through(issuer, findings_for):
    assert findings_for(edited(("        issuer: { anyone: true }\n", "        issuer: %s\n" % issuer))) == []


def test_the_permission_is_checked_before_the_instance_is_looked_for(findings_for):
    """The refused case has no 'given': there is no ticket t-9, and the refusal is still the issuer's."""
    found = findings_for(edited(("        then:\n          rejected: TicketOffLimits\n      - name: a-ticket-is-closed\n",
                                 "        then:\n          rejected: TicketMissing\n      - name: a-ticket-is-closed\n")))
    assert found == [("case/then-mismatch", "case 'a-caller-closes-nothing': the case expects the rejection TicketMissing, "
                      "the rules give the rejection TicketOffLimits")]


def test_the_permission_is_checked_before_any_precondition(findings_for):
    assert findings_for(edited((STRANGER, STRANGER.replace('body: "hello"', 'body: ""')))) == []


def test_a_permitted_issuer_meets_the_other_refusals_in_their_usual_order(findings_for):
    missing = CALLER_CASE.replace("a-caller-closes-nothing", "an-agent-closes-no-unknown-ticket").replace("caller", "agent").replace("TicketOffLimits", "TicketMissing")
    assert findings_for(edited((CALLER_CASE, CALLER_CASE + missing))) == []


# Every restricted command needs a case in which the issuer is refused.

def test_a_restricted_command_needs_a_case_where_the_issuer_is_refused(findings_for):
    assert findings_for(edited((CALLER_CASE, ""))) == [
        ("case/issuer-refusal-not-covered",
         "no state change case shows CloseTicket refused because its issuer is not permitted; add one that expects TicketOffLimits")]


def test_a_command_anyone_may_issue_needs_no_such_case(findings_for):
    assert findings_for(edited((CLOSE_TICKET, "    issued_by: { anyone: true }\n"), (CALLER_CASE, ""))) == []


def test_the_refusal_is_covered_by_running_the_case_not_by_its_name(findings_for):
    """A precondition that gives the same rejection name does not show an issuer being refused."""
    same_name = ("        rejection: NoteIsEmpty\n", "        rejection: TicketOffLimits\n")
    found = findings_for(edited(same_name, ("          rejected: NoteIsEmpty\n", "          rejected: TicketOffLimits\n"), (STRANGER, "")))
    assert rules(found) == ["case/issuer-refusal-not-covered"] and "AddNote" in found[0][1]


# A case for every role that may issue a command.

def not_covered(command, role):
    return [("case/issuer-role-not-covered", "no state change case shows %s accepted when the role '%s' issues it; "
             "add one with that issuer, or remove the role from 'issued_by'" % (command, role))]


def test_every_role_that_may_issue_a_command_needs_a_case_in_which_it_is_accepted(findings_for):
    """Without it the caller is still in a case, but one that is rejected, and that does not count."""
    assert "issuer: { role: caller, id: c-1 }" in BASE.replace(CALLER_ADDS, "")
    assert findings_for(edited((CALLER_ADDS, ""))) == not_covered("AddNote", "caller")


def test_one_roles_accepted_case_does_not_stand_in_for_another_role(findings_for):
    assert findings_for(edited((AGENT_ADDS_CASE, ""))) == not_covered("AddNote", "agent")


def test_a_missing_case_is_reported_for_each_command_and_role(findings_for):
    found = findings_for(edited((AGENT_ADDS_CASE, ""), (CALLER_ADDS, CALLER_ADDS.replace("{ role: caller, id: c-1 }", "{ automation: true }")),
                                (AGENT_CLOSES, AGENT_CLOSES.replace("{ role: agent }", "{ automation: true }"))))
    assert found == not_covered("AddNote", "agent") + not_covered("AddNote", "caller") + not_covered("CloseTicket", "agent")


def test_an_automation_that_is_accepted_does_not_stand_in_for_a_role(findings_for):
    found = findings_for(edited((AGENT_CLOSES, AGENT_CLOSES.replace("{ role: agent }", "{ automation: true }"))))
    assert found == not_covered("CloseTicket", "agent")


def test_the_finding_points_at_the_role_in_the_list(run_cli, tmp_path):
    (tmp_path / "model.yaml").write_text(edited((CALLER_ADDS, "")), encoding="utf-8")
    code, out, _ = run_cli("model.yaml", cwd=tmp_path)
    line = BASE.splitlines().index(ADD_NOTE.rstrip("\n")) + 1
    column = ADD_NOTE.index("caller") + 1
    assert code == 1 and out.startswith("model.yaml:%d:%d: case/issuer-role-not-covered: " % (line, column))
    assert "(at /commands/AddNote/issued_by/roles/1)" in out


def test_a_permitted_automation_needs_no_accepted_case(findings_for):
    """CloseTicket permits an automation, and no state change case issues it as one."""
    assert "issuer: { automation: true }" not in BASE and CLOSE_TICKET in BASE
    assert findings_for(BASE) == []


def test_a_command_anyone_may_issue_needs_no_case_for_each_role(findings_for):
    """OpenTicket lists no role, so no role is asked for; its one case is issued by a person with no role."""
    open_ticket = BASE[BASE.index("  open-ticket:\n"):BASE.index("  add-note:\n")]
    assert "issued_by: { anyone: true }" in BASE and "role:" not in open_ticket
    assert findings_for(BASE) == []


# Rules that depend on who the issuer is.

def test_a_precondition_for_a_role_binds_only_that_role(findings_for):
    """The agent's note n-1 is signed by nobody and is accepted; the rule for callers applies to a caller's note only."""
    assert findings_for(BASE) == []
    found = findings_for(edited((CALLER_ADDS, CALLER_ADDS.replace("{ role: caller, id: c-1 }", "{ role: caller, id: c-9 }"))))
    assert found == [("case/then-mismatch", "case 'a-caller-adds-a-note-of-their-own': the case expects events, "
                      "the rules give the rejection NoteSignedForAnother")]


def test_a_precondition_for_a_role_does_not_bind_an_automation(findings_for):
    automated = CALLER_ADDS.replace("a-caller-adds-a-note-of-their-own", "an-automation-adds-a-note")
    assert findings_for(edited((CALLER_ADDS, CALLER_ADDS + automated.replace("{ role: caller, id: c-1 }", "{ automation: true }")))) == []


def test_a_precondition_is_limited_to_roles_that_may_issue_the_command(findings_for):
    found = findings_for(edited((ADD_NOTE, "    issued_by: { roles: [agent], automation: true }\n")))
    assert found == [("command/precondition-role", "'caller' is not a role that may issue AddNote, so this precondition never applies; "
                      "name it in 'issued_by' or take it out of 'for'")]


def test_a_precondition_is_limited_to_declared_roles(findings_for):
    assert findings_for(edited((FOR_CALLER, "        for: [clerk]\n"))) == [("ref/unresolved", "no role named 'clerk'")]


@pytest.mark.parametrize("limit", ["[]", "[caller, caller]", "caller"])
def test_the_limit_of_a_precondition_is_a_list_of_distinct_roles(limit, findings_for):
    assert rules(findings_for(edited((FOR_CALLER, "        for: %s\n" % limit)))) in (["schema/value"], ["schema/type"])


def test_the_issuer_is_out_of_scope_where_an_automation_may_issue_the_command(findings_for):
    found = findings_for(edited((FOR_CALLER, "")))
    assert found == [("expr/unknown-root", "'issuer' is not in scope here; in scope: command, state")]


def test_the_issuer_is_in_scope_everywhere_when_only_roles_may_issue_the_command(findings_for):
    assert findings_for(edited(*OWN)) == []


def test_an_emitted_event_can_record_the_issuer(findings_for):
    by = [("      urgency: { type: Urgency }\n    changes:\n", "      urgency: { type: Urgency }\n      opened_by: { type: id, optional: true }\n    changes:\n"),
          ("          urgency: { ref: command.urgency }\n", "          urgency: { ref: command.urgency }\n          opened_by: { ref: issuer.id }\n"),
          (OPENED, OPENED.replace("urgency: low }", "urgency: low, opened_by: c-1 }"))]
    assert findings_for(edited(*(OWN + by))) == []
    found = findings_for(edited(*(OWN + by[:2])))
    assert rules(found) == ["case/then-mismatch"] and '"opened_by": "c-1"' in found[0][1]


def test_the_issuer_is_out_of_scope_where_anyone_may_issue_the_command(findings_for):
    found = findings_for(edited(*OWN[1:2]))
    assert ("expr/unknown-root", "'issuer' is not in scope here; in scope: command") in found


def test_the_issuer_has_an_identity_and_nothing_else(findings_for):
    found = findings_for(edited(("{ ref: issuer.id }, { ref: command.note.note_id }", "{ ref: issuer.name }, { ref: command.note.note_id }")))
    assert rules(found) == ["expr/unknown-field"]


def test_the_issuer_is_not_in_scope_outside_a_command(findings_for):
    found = findings_for(edited(('rule: { lte: [{ ref: state.price }, { decimal: "500.00" }] }', "rule: { eq: [{ ref: issuer.id }, { ref: state.ticket_id }] }")))
    assert rules(found) == ["expr/unknown-root"]


# A case gives the issuer's identity exactly when a rule reads it.

def test_a_case_gives_the_identity_a_rule_reads(findings_for):
    found = findings_for(edited((CALLER_SIGNS, "        issuer: { role: caller }\n")))
    assert found == [("case/issuer-identity", "case 'a-caller-signs-for-another': a rule of AddNote that applies to 'caller' reads the issuer's identity; give 'id'")]


def test_a_case_gives_no_identity_that_no_rule_reads(findings_for):
    found = findings_for(edited((AGENT_ADDS, AGENT_ADDS.replace("{ role: agent }", "{ role: agent, id: a-1 }"))))
    assert found == [("case/issuer-identity", "case 'a-note-is-added': no rule of AddNote that applies to 'agent' reads the issuer's identity; remove 'id'")]


def test_a_role_that_is_refused_gives_no_identity(findings_for):
    found = findings_for(edited((CALLER_CLOSES, CALLER_CLOSES.replace("{ role: caller }", "{ role: caller, id: c-1 }"))))
    assert rules(found) == ["case/issuer-identity"] and "remove 'id'" in found[0][1]


def test_the_identity_in_a_case_is_an_id(findings_for):
    found = findings_for(edited((CALLER_SIGNS, "        issuer: { role: caller, id: 7 }\n")))
    assert found == [("case/data", "7 is not a value of type id")]


# Automations.

def test_a_policy_issues_only_a_command_an_automation_may_issue(findings_for):
    found = findings_for(edited((CLOSE_TICKET, "    issued_by: { roles: [agent] }\n")))
    assert found == [("command/automation-not-permitted", "CloseTicketOnRequest issues CloseTicket, which no automation may issue; "
                      "add 'automation: true' to its 'issued_by'")]


def test_a_translation_issues_only_a_command_an_automation_may_issue(findings_for):
    found = findings_for(edited((ADD_NOTE, "    issued_by: { roles: [agent, caller] }\n")))
    assert ("command/automation-not-permitted", "FileMailAsNote issues AddNote, which no automation may issue; "
            "add 'automation: true' to its 'issued_by'") in found


def test_a_command_can_be_for_automations_only(findings_for):
    only = (CLOSE_TICKET, "    issued_by: { automation: true }\n")
    assert findings_for(edited(only, (AGENT_CLOSES, AGENT_CLOSES.replace("{ role: agent }", "{ automation: true }")))) == []
    assert rules(findings_for(edited(only))) == ["case/then-mismatch"]


def test_an_automation_is_refused_where_only_roles_may_issue(findings_for):
    assert findings_for(edited(*OWN, ("        issuer: { role: agent }\n        when: { ticket_id: t-3,", "        issuer: { automation: true }\n        when: { ticket_id: t-3,"))) == []


def test_a_problem_inside_a_case_is_reported_once_and_not_as_unknown_fields_of_its_slice(findings_for):
    found = findings_for(edited((AGENT_CLOSES, AGENT_CLOSES.split("\n", 1)[0] + "\n")))
    assert rules(found) == ["schema/missing-field"] and "'when' is a required property" in found[0][1]


# A bound name that happens to be "issuer".

EACH_NOTE = "{ all: { in: { ref: state.notes }, as: issuer, holds: { eq: [{ ref: issuer.note_id }, { ref: issuer.note_id }] } } }"


def test_a_name_bound_where_the_issuer_is_out_of_scope_is_not_the_issuer(findings_for):
    """AddNote permits an automation, so 'issuer' is free to bind in its emits; no case then owes an identity."""
    emit = "      - event: NoteAdded\n        with:\n          ticket_id: { ref: command.ticket_id }\n"
    assert findings_for(edited((emit, emit.replace("        with:\n", "        when: %s\n        with:\n" % EACH_NOTE)))) == []


def test_a_name_cannot_be_bound_as_issuer_where_the_issuer_is_in_scope(findings_for):
    rule = "rule: { eq: [{ ref: issuer.id }, { ref: command.note.note_id }] }"
    assert rules(findings_for(edited((rule, "rule: %s" % EACH_NOTE)))) == ["expr/shadowed-name"]
