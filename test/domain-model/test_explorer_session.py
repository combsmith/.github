"""The explorer plays a session with the validator's own engine and tells what happened."""

import json

import pytest

from conftest import EXAMPLES
from domain_model import strict_yaml
from domain_model.explorer.api import Api
from domain_model.explorer.workspace import RequestError, Workspace
from domain_model.findings import Report
from explorer_help import LENT, LIBRARIAN, RENEW, TWICE, base, copied


@pytest.fixture
def library(monkeypatch):
    monkeypatch.chdir(EXAMPLES)
    return Api(Workspace("lending-library"))


@pytest.fixture
def locker(monkeypatch):
    monkeypatch.chdir(EXAMPLES)
    return Api(Workspace("parcel-locker"))


def last(answer):
    return answer["turns"][-1]


def action(answer, name):
    return next(a for a in answer["actions"] if a["name"] == name)


@pytest.mark.parametrize("sample", ["lending-library", "parcel-locker/context.yaml"])
def test_a_model_is_described_in_words(sample, monkeypatch):
    monkeypatch.chdir(EXAMPLES)
    told = Api(Workspace(sample)).model({})
    json.dumps(told)
    assert told["problems"] == [] and told["rules"]
    for section in ("aggregates", "commands", "events", "read_models", "roles", "slices"):
        assert told["model"][section] and all(entry["label"] for entry in told["model"][section])


def test_the_description_of_a_command(library):
    command = next(c for c in library.model({})["model"]["commands"] if c["name"] == "RenewLoan")
    assert command["who"] == "a borrower or a librarian" and not command["new"]
    assert [rule["rejection"] for rule in command["requires"]] == ["Loan held by another borrower", "Renewal limit reached", "Loan already due"]
    assert command["requires"][0]["only"] == "Only for: borrower"
    assert command["examples"][0]["accepted"] and command["examples"][0]["data"]["extra_days"] == "7"
    assert command["emits"][0]["worked_out"][0]["label"] == "Renewal"


def test_the_roles_that_must_say_who_they_are(library):
    assert library.model({})["model"]["identified"] == {"borrower": ["member-1", "member-2"]}


def test_every_change_of_an_event_and_every_repeat_is_told(monkeypatch, tmp_path):
    edit = ("      - { append: notes, item: { ref: event.note } }", """      - { remove: notes, as: old, where: { eq: [{ ref: old.note_id }, { ref: event.note.note_id }] } }
      - { clear: closed_on }""")
    model = base(monkeypatch, tmp_path, edit).model({})
    assert model["model"] is None and "source/unsourced-field" in {p["rule"] for p in model["problems"]}
    kept = ("    changes:\n      - { set: closed_on, to: { ref: event.closed_on } }", """    changes:
      - { set: closed_on, to: { ref: event.closed_on } }
      - { remove: notes, as: old, where: { eq: [{ ref: old.body }, { text: "" }] } }""")
    told = base(monkeypatch, tmp_path, kept).model({})["model"]
    shut = next(e for e in told["events"] if e["name"] == "TicketClosed")
    assert shut["changes"][1] == "“notes” loses every “old” where “old › body” is empty text"


def test_a_cleared_field_is_told(monkeypatch, tmp_path):
    edit = ("      - { append: notes, item: { ref: event.note } }", "      - { append: notes, item: { ref: event.note } }\n      - { clear: closed_on }")
    told = base(monkeypatch, tmp_path, edit).model({})["model"]
    assert next(e for e in told["events"] if e["name"] == "NoteAdded")["changes"] == ["“notes” gains the event's “note”", "“closed on” is emptied"]


def test_starting_from_nothing(library):
    answer = library.play({"who": LIBRARIAN})
    assert answer["now"]["things"] == [] and answer["turns"] == [] and answer["reactions"] == []
    assert action(answer, "LendCopy")["verdict"] == "yes"
    assert action(answer, "RenewLoan")["why"] == "There is no loan yet."


def test_an_accepted_command_shows_events_state_and_lists(library):
    answer = library.play({"start": LENT, "steps": [RENEW], "who": LIBRARIAN})
    turn = last(answer)
    assert (turn["result"], turn["headline"]) == ("accepted", "Accepted: loan renewed")
    assert {"label": "Period › due on", "before": "2026-03-16", "after": "2026-03-23", "state": False} in turn["changes"]
    assert [e["label"] for e in answer["now"]["events"]] == ["Copy lent", "Loan renewed"]
    open_loans = next(item for item in answer["now"]["lists"] if item["name"] == "OpenLoans")
    assert open_loans["rows"] == [["loan-1", "member-1", "9780000000019", "2026-03-23", "no"]]
    assert answer["start"]["things"][0]["fields"] != answer["now"]["things"][0]["fields"]


def test_a_refusal_names_the_rule_and_the_values_it_looked_at(library):
    turn = last(library.play({"start": TWICE, "steps": [RENEW]}))
    assert (turn["result"], turn["rejection"], turn["rule"]["title"]) == ("refused", "RenewalLimitReached", "Fewer than two renewals so far")
    assert turn["facts"] == [{"label": "The number of entries in the loan's “renewals”", "value": "2"}]
    assert turn["changes"] == [] and turn["events"] == []


def test_each_kind_of_refusal_says_why(library):
    def why(command, who, data, start=LENT):
        return last(library.play({"start": start, "steps": [{"command": command, "who": who, "data": data}]}))

    by = why("MarkLoanOverdue", LIBRARIAN, {"loan_id": "loan-1", "as_of": "2026-03-17"})
    assert by["why"] == "Only an automation may do this."
    missing = why("RenewLoan", LIBRARIAN, dict(RENEW["data"], loan_id="loan-9"))
    assert missing["why"] == "There is no loan “loan-9” yet."
    lend = {"loan_id": "loan-1", "member_id": "m", "isbn": "9780000000019", "lent_on": "2026-03-02", "loan_days": "14"}
    assert why("LendCopy", LIBRARIAN, lend)["why"] == "There is a loan “loan-1” already, and this makes a new one."
    early = why("WriteOffLoan", LIBRARIAN, {"loan_id": "loan-1", "written_off_on": "2026-03-17"})
    assert early["why"] == "The loan is “on loan”. “Loan written off” can happen only when it is “overdue”."


def test_a_guard_that_stops_an_event_is_told_with_its_values(monkeypatch, tmp_path):
    api = copied(monkeypatch, tmp_path)
    path = tmp_path / "model" / "context.yaml"
    text = path.read_text()
    path.write_text(text.replace("rule: { gt: [{ ref: command.as_of }, { ref: state.period.due_on }] }", "rule: { bool: true }"))
    late = {"command": "MarkLoanOverdue", "who": {"automation": True}, "data": {"loan_id": "loan-1", "as_of": "2026-03-10"}}
    turn = last(api.play({"start": LENT, "steps": [late]}))
    assert turn["why"] == "From “on loan”, “Loan marked overdue” can happen only if the event's “as of” is after the loan's “period › due on”."
    assert {"label": "The event's “as of”", "value": "2026-03-10"} in turn["facts"] and turn["rule"]["id"].endswith("transitions/1/guard")


def test_the_state_an_earlier_event_of_the_same_command_led_to_is_the_one_told(monkeypatch, tmp_path):
    more = ("          note: { ref: command.note }\n  CloseTicket:", """          note: { ref: command.note }
      - event: TicketClosed
        when: { bool: false }
        with:
          ticket_id: { ref: command.ticket_id }
          closed_on: { ref: command.added_on }
      - event: TicketClosed
        with:
          ticket_id: { ref: command.ticket_id }
          closed_on: { ref: command.added_on }
      - event: TicketClosed
        with:
          ticket_id: { ref: command.ticket_id }
          closed_on: { ref: command.added_on }
  CloseTicket:""")
    api = base(monkeypatch, tmp_path, more)
    opened = {"command": "OpenTicket", "who": {"anyone": True}, "data": {"ticket_id": "t-1", "label": "a", "price": "1", "urgency": "low"}}
    note = {"command": "AddNote", "who": {"role": "agent"}, "data": {"ticket_id": "t-1", "added_on": "2026-01-01", "note": {"note_id": "n", "body": "x"}}}
    answer = api.play({"steps": [opened, note], "who": {"role": "agent"}})
    assert last(answer)["why"] == "The ticket is “shut”. “Ticket closed” can happen only when it is “open”."
    assert action(answer, "AddNote")["why"] == "It would record “Ticket closed”, which the state it is in by then does not allow."


def test_a_command_that_changes_nothing_is_accepted_and_says_so(library):
    off = {"command": "WriteOffLoan", "who": LIBRARIAN, "data": {"loan_id": "loan-1", "written_off_on": "2026-04-20"}}
    late = {"command": "MarkLoanOverdue", "who": {"automation": True}, "data": {"loan_id": "loan-1", "as_of": "2026-03-17"}}
    answer = library.play({"start": LENT, "steps": [late, off, off], "who": LIBRARIAN})
    assert last(answer)["headline"] == "Accepted, and nothing changed" and last(answer)["why"]
    assert action(answer, "WriteOffLoan")["quiet"] and answer["reactions"] == []


def test_a_command_that_breaks_an_invariant_is_a_gap_in_the_rules_and_not_a_refusal(library):
    endless = {"command": "RenewLoan", "who": LIBRARIAN, "data": dict(RENEW["data"], extra_days="60", renewed_on="2026-03-01")}
    far = {"command": "LendCopy", "who": LIBRARIAN,
           "data": {"loan_id": "l", "member_id": "m", "isbn": "9780000000019", "lent_on": "9999-12-30", "loan_days": "60"}}
    turn = last(library.play({"steps": [far]}))
    assert turn["result"] == "broken" and "gap in the rules" in turn["why"]
    assert last(library.play({"start": LENT, "steps": [endless]}))["result"] == "accepted"


@pytest.mark.parametrize("change,field,message", [
    ({"extra_days": "61"}, "extra_days", "Needs a whole number, at least 1, at most 60"),
    ({"extra_days": "many"}, "extra_days", "Needs a whole number, at least 1, at most 60"),
    ({"renewed_on": ""}, "renewed_on", "Needs a date"),
    ({"loan_id": ""}, "loan_id", "Needs an identifier"),
])
def test_data_that_does_not_fit_is_named_by_field_and_nothing_is_issued(library, change, field, message):
    answer = library.play({"start": LENT, "steps": [dict(RENEW, data=dict(RENEW["data"], **change))]})
    assert last(answer)["result"] == "incomplete"
    assert [(p["field"], p["message"]) for p in last(answer)["problems"]] == [(field, message)]
    assert len(answer["now"]["events"]) == 1


def test_a_record_that_does_not_fit_says_what_is_wrong_inside_it(monkeypatch, tmp_path):
    api = base(monkeypatch, tmp_path)
    note = {"command": "AddNote", "who": {"automation": True}, "data": {"ticket_id": "t-1", "added_on": "2026-01-01", "note": {"note_id": "", "extra": "1"}}}
    problems = last(api.play({"steps": [note]}))["problems"]
    assert problems[0]["field"] == "note" and "has no field “extra”" in problems[0]["message"] and "needs the field “note id”" in problems[0]["message"]


def test_typed_values_are_read_the_way_people_write_them(monkeypatch, tmp_path):
    edits = (("      closed_on: { type: date, optional: true }", "      closed_on: { type: date, optional: true }\n      tags: { type: int, list: true }\n"
              "      sure: { type: bool }"),
             ("      urgency: { type: Urgency }\n    changes:", "      urgency: { type: Urgency }\n      tags: { type: int, list: true }\n      sure: { type: bool }\n    changes:"),
             ("      - { set: urgency, to: { ref: event.urgency } }", "      - { set: urgency, to: { ref: event.urgency } }\n"
              "      - { set: tags, to: { ref: event.tags } }\n      - { set: sure, to: { ref: event.sure } }"),
             ("      urgency: { type: Urgency }\n    emits:", "      urgency: { type: Urgency }\n      tags: { type: int, list: true }\n      sure: { type: bool }\n    emits:"),
             ("          urgency: { ref: command.urgency }\n", "          urgency: { ref: command.urgency }\n          tags: { ref: command.tags }\n"
              "          sure: { ref: command.sure }\n"))
    api = base(monkeypatch, tmp_path, *edits)
    data = {"ticket_id": "t-1", "label": "a", "price": "12", "urgency": "low", "tags": ["1", "22"], "sure": "true"}
    step = {"command": "OpenTicket", "who": {"anyone": True}, "data": data}
    shown = {c["label"]: c["after"] for c in last(api.play({"steps": [step]}))["changes"]}
    assert (shown["Price"], shown["Tags"], shown["Sure"]) == ("12.00", "1; 22", "yes")
    assert last(api.play({"steps": [dict(step, data=dict(data, tags="1"))]}))["problems"][0]["message"] == "A list is needed here"


def test_an_identity_is_asked_for_only_when_a_rule_reads_it(library):
    nobody = last(library.play({"start": LENT, "steps": [dict(RENEW, who={"role": "borrower"})]}))
    assert nobody["result"] == "incomplete" and "identity" in nobody["problems"][0]["message"]
    other = last(library.play({"start": LENT, "steps": [dict(RENEW, who={"role": "borrower", "id": "member-2"})]}))
    assert other["rejection"] == "LoanHeldByAnotherBorrower"
    assert {"label": "The identity of whoever is acting", "value": "member-2"} in other["facts"]


def test_what_a_role_may_do_now(library):
    answer = library.play({"start": LENT, "who": {"role": "borrower", "id": "member-1"}, "focus": {"aggregate": "Loan", "id": "loan-1"}})
    assert action(answer, "LendCopy")["why"] == "Only a librarian may do this."
    renew = action(answer, "RenewLoan")
    assert (renew["verdict"], renew["target"]) == ("depends", "loan-1")
    assert renew["depends"] == ["The given “renewed on” is on or before the loan's “period › due on”"]
    third = library.play({"start": TWICE, "who": LIBRARIAN})
    assert action(third, "RenewLoan")["rule"]["title"] == "Fewer than two renewals so far"
    assert action(third, "ReturnCopy")["depends"][-1] == "“Copy returned” must be allowed by what you fill in"


def test_an_event_recorded_only_sometimes_is_named(library):
    lent = {"command": "CatalogueEdition", "who": LIBRARIAN, "data": {"edition_id": "e-1", "isbn": "9780000000019", "name": "x"}}
    shelve = action(library.play({"steps": [lent], "who": LIBRARIAN}), "ShelveEdition")
    assert shelve["depends"][1].startswith("“Edition shelved” is recorded only if ")


def test_automations_are_told_but_never_act_by_themselves(library):
    late = {"command": "MarkLoanOverdue", "who": {"automation": True}, "data": {"loan_id": "loan-1", "as_of": "2026-03-17"}}
    off = {"command": "WriteOffLoan", "who": LIBRARIAN, "data": {"loan_id": "loan-1", "written_off_on": "2026-04-20"}}
    answer = library.play({"start": LENT, "steps": [late, off]})
    (reaction,) = answer["reactions"]
    assert reaction["command"]["name"] == "SuspendMembership"
    assert reaction["command"]["data"] == {"member_id": "member-1", "suspended_on": "2026-04-20"}
    assert len(answer["turns"]) == 2


@pytest.mark.parametrize("body,expected", [("please close", None), ("hello", "It does nothing, because this is not so: the event's “note › body” is “please close”.")])
def test_an_automation_with_a_rule_of_its_own(monkeypatch, tmp_path, body, expected):
    api = base(monkeypatch, tmp_path)
    opened = {"command": "OpenTicket", "who": {"anyone": True}, "data": {"ticket_id": "t-1", "label": "a", "price": "1", "urgency": "low"}}
    note = {"command": "AddNote", "who": {"automation": True}, "data": {"ticket_id": "t-1", "added_on": "2026-01-01", "note": {"note_id": "n", "body": body}}}
    (reaction,) = api.play({"steps": [opened, note]})["reactions"]
    assert (reaction["why"] or None) == expected and (reaction["command"] is None) is (expected is not None)


def reading_policy(monkeypatch, tmp_path, key, *more):
    reads = ("    issues: CloseTicket\n", "    reads: { read_model: TicketList, key: %s }\n    issues: CloseTicket\n" % key)
    api = base(monkeypatch, tmp_path, reads, *more)
    opened = {"command": "OpenTicket", "who": {"anyone": True}, "data": {"ticket_id": "t-1", "label": "a", "price": "1", "urgency": "low"}}
    note = {"command": "AddNote", "who": {"automation": True}, "data": {"ticket_id": "t-1", "added_on": "2026-01-01", "note": {"note_id": "n", "body": "x"}}}
    return api.play({"steps": [opened, note]})


def test_an_automation_that_finds_no_row_says_so(monkeypatch, tmp_path):
    (reaction,) = reading_policy(monkeypatch, tmp_path, "{ ref: event.note.note_id }")["reactions"]
    assert reaction["why"] == "It does nothing, because “Ticket list” has no row for it."


def test_a_list_that_the_rules_break_says_so_and_so_does_the_automation_that_reads_it(monkeypatch, tmp_path):
    twice = ("      - event: TicketClosed\n        action: update", "      - event: NoteAdded\n        action: insert\n        key: { ref: event.ticket_id }\n"
             "        set:\n          label: { text: a }\n          is_closed: { bool: false }\n      - event: TicketClosed\n        action: update")
    answer = reading_policy(monkeypatch, tmp_path, "{ ref: event.ticket_id }", twice)
    assert "already exists" in answer["now"]["lists"][0]["problem"]
    assert answer["reactions"][0]["why"].startswith("The rules break here")


def test_starting_from_the_case_of_an_automation_includes_what_set_it_off(library):
    case = library.model({})["model"]["slices"]
    automation = next(s for s in case if s["type"] == "automation")
    start = {"slice": automation["name"], "case": automation["cases"][0]["name"]}
    answer = library.play({"start": start})
    assert len(answer["now"]["events"]) == automation["cases"][0]["history"] and answer["reactions"]


@pytest.mark.parametrize("request_,message", [
    ({"start": {"slice": "x", "case": "y"}}, "no case"), ({"who": {"role": "x"}}, "no role"), ({"steps": [{"command": "X"}]}, "no command"),
    ({"steps": [{"command": "RenewLoan", "who": 1}]}, "form"), ({"steps": 1}, "form"), ({"steps": [1]}, "form"), ({"start": 1}, "form"),
    ({"steps": [RENEW] * 201}, "form"),
])
def test_a_request_that_makes_no_sense_is_refused(library, request_, message):
    with pytest.raises(RequestError, match=message):
        library.play(request_)


def test_a_model_with_problems_is_told_and_not_played(monkeypatch, tmp_path):
    api = base(monkeypatch, tmp_path, ("    issues: CloseTicket\n", "    issues: Nothing\n"))
    told = api.model({})
    assert told["model"] is None and told["problems"][0]["rule"] == "ref/unresolved" and told["problems"][0]["line"]
    assert api.play({}) == {"playable": False, "problems": told["problems"]}
    with pytest.raises(RequestError, match="has problems"):
        api.draft_case({"steps": [RENEW], "name": "x"})


def test_a_history_the_rules_do_not_allow_cannot_be_played(monkeypatch, tmp_path):
    api = base(monkeypatch, tmp_path, ("    max_length: 20", "    max_length: 1"))
    slices = api.model({})["model"]["slices"]
    starts = [{"slice": s["name"], "case": c["name"]} for s in slices for c in s["cases"] if c["history"]]
    answers = [api.play({"start": start}) for start in starts]
    broken = [a for a in answers if not a["playable"]]
    assert broken and "length limits" in broken[0]["problems"][0]["message"]


def test_the_locker_plays_with_moments_and_a_person_without_a_role(locker):
    start = {"slice": "collect-parcel", "case": "a-wrong-code-opens-nothing"}
    step = {"command": "CollectParcel", "who": {"anyone": True}, "data": {"parcel_id": "parcel-1", "pickup_code": "K4T9QZ", "collected_at": "2026-05-08T00:00:00Z"}}
    turn = last(locker.play({"start": start, "steps": [step]}))
    assert turn["rejection"] == "HoldPeriodOver" and turn["who"] == "Someone with no role"
    assert {"label": "The parcel's “hold until”", "value": "2026-05-07 09:00:00 UTC"} in turn["facts"]


# Saving a session as a case.

def test_a_session_becomes_a_case_that_the_validator_accepts(monkeypatch, tmp_path, run_cli):
    api = copied(monkeypatch, tmp_path)
    version = api.model({})["version"]
    request = {"start": LENT, "steps": [RENEW, dict(RENEW, data=dict(RENEW["data"], renewal_id="r-2"))], "name": "A second renewal is fine",
               "description": "Tried in the explorer.", "version": version}
    before = {p: p.read_text() for p in (tmp_path / "model").rglob("*.yaml")}
    found = api.draft_case(request)
    assert found["valid"] and found["problems"] == [] and found["name"] == "a-second-renewal-is-fine"
    assert before == {p: p.read_text() for p in (tmp_path / "model").rglob("*.yaml")}, "a draft writes nothing"
    saved = api.save_case(request)
    assert saved["saved"] and saved["version"] != version
    changed = [p for p, text in before.items() if p.read_text() != text]
    assert [p.name for p in changed] == ["renew-loan.yaml"]
    assert changed[0].read_text().startswith(before[changed[0]])
    case = strict_yaml.load(changed[0].read_text(), "x", Report())["cases"][-1]
    assert [e["event"] for e in case["given"]] == ["CopyLent", "LoanRenewed"] and case["issuer"] == LIBRARIAN
    assert run_cli("model", cwd=tmp_path)[:2] == (0, "valid: cases run: 47\n")
    again = api.save_case(dict(request, version=saved["version"]))
    assert not again["saved"] and again["problems"][0]["rule"] == "case/duplicate-name"


def test_a_refusal_becomes_a_case_in_a_model_that_is_one_file(monkeypatch, tmp_path, run_cli):
    api = copied(monkeypatch, tmp_path, "parcel-locker")
    start = {"slice": "collect-parcel", "case": "a-wrong-code-opens-nothing"}
    step = {"command": "ExpireParcel", "who": {"automation": True}, "data": {"parcel_id": "parcel-1", "as_of": "2026-05-04T10:00:00Z"}}
    saved = api.save_case({"start": start, "steps": [step], "name": "tooEarly", "version": api.model({})["version"]})
    assert saved["saved"] and saved["name"] == "too-early" and "rejected: HoldPeriodNotOver" in saved["yaml"]
    assert run_cli("model", cwd=tmp_path)[:2] == (0, "valid: cases run: 10\n")


def test_only_the_history_of_the_same_instance_goes_into_a_case(monkeypatch, tmp_path):
    api = copied(monkeypatch, tmp_path)
    opened = {"command": "OpenMembership", "who": {"anyone": True}, "data": {"member_id": "m", "joined_on": "2026-01-01"}}
    lend = {"command": "LendCopy", "who": LIBRARIAN, "data": {"loan_id": "l-2", "member_id": "m", "isbn": "9780000000019", "lent_on": "2026-03-02", "loan_days": "5"}}
    assert "given" not in api.draft_case({"start": LENT, "steps": [opened, lend], "name": "x"})["yaml"]


def test_a_case_in_a_model_with_problems_is_not_saved_and_says_whose_they_are(monkeypatch, tmp_path):
    api = base(monkeypatch, tmp_path, ("    max_length: 20", "    max_length: 1"))
    opened = {"command": "OpenTicket", "who": {"anyone": True}, "data": {"ticket_id": "t-1", "label": "a", "price": "1", "urgency": "low"}}
    request = {"steps": [opened], "name": "short label", "version": api.model({})["version"]}
    text = (tmp_path / "base.yaml").read_text()
    saved = api.save_case(request)
    assert not saved["saved"] and not saved["valid"] and all(p["earlier"] for p in saved["problems"])
    assert (tmp_path / "base.yaml").read_text() == text


@pytest.mark.parametrize("change,message", [
    ({"steps": []}, "issue a command first"), ({"name": "  "}, "name"), ({"name": "12"}, "name"), ({"name": 1}, "form"),
    ({"steps": [dict(RENEW, data={})]}, "no outcome"), ({"edits": [{}]}, "being tried"),
])
def test_what_cannot_be_a_case(monkeypatch, tmp_path, change, message):
    api = copied(monkeypatch, tmp_path)
    with pytest.raises(RequestError, match=message):
        api.draft_case(dict({"start": LENT, "steps": [RENEW], "name": "x"}, **change))


def test_who_has_to_be_identified_follows_the_changed_rules(library):
    path = ["commands", "RenewLoan", "requires", 1, "rule"]
    file = library.model({})["rules"][0]["file"]
    edit = {"file": file, "path": path, "kind": "rule", "value": "{ eq: [{ ref: issuer.id }, { ref: state.member_id }] }"}
    assert list(library.play({})["identified"]) == ["borrower"]
    assert list(library.play({"edits": [edit]})["identified"]) == ["librarian", "borrower"]
