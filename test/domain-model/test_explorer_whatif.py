"""Changing a rule in a working copy, comparing, and writing the change only when asked."""

import json
import os

import pytest

from conftest import EXAMPLES, edited
from domain_model.cli import ReadError
from domain_model.explorer import whatif, workspace
from domain_model.explorer.api import Api
from domain_model.explorer.workspace import Conflict, RequestError, Workspace
from explorer_help import LENT, LIBRARIAN, RENEW, TWICE, base, copied, literal, rule, whole

LIMIT = "commands/RenewLoan/requires/1/rule"


def files(tmp_path):
    return {p: p.read_text() for p in tmp_path.rglob("*.yaml")}


def test_a_changed_limit_changes_the_session_and_is_shown_as_yaml(monkeypatch, tmp_path):
    api = copied(monkeypatch, tmp_path)
    before = files(tmp_path)
    entry = rule(api, LIMIT)
    assert entry["text"] == "The number of entries in the loan's “renewals” is less than 2"
    assert [c["kind"] for c in entry["controls"]] == ["operator", "literal"]
    edit = literal(entry, 1, "3")
    third = dict(RENEW, data=dict(RENEW["data"], renewed_on="2026-03-25", renewal_id="r-3"))
    found = api.compare({"start": TWICE, "steps": [third], "edits": [edit]})
    (pair,) = found["session"]
    assert (pair["before"]["result"], pair["after"]["result"], pair["same"]) == ("refused", "broken", False)
    assert "after loan renewed: the always-true rule “at most two renewals” of loan does not hold" in pair["after"]["why"]
    assert found["difference"].count("\n-") == 1 + found["difference"].count("\n---")
    assert "{ int: 3 }" in found["difference"]
    assert files(tmp_path) == before, "trying a change writes nothing"
    both = [edit, literal(rule(api, "aggregates/Loan/invariants/0/rule"), 1, "3")]
    found = api.compare({"start": TWICE, "steps": [third], "edits": both})
    assert found["session"][0]["after"]["result"] == "accepted"
    (case,) = found["cases"]["changed"]
    assert case["case"] == "a-third-renewal-is-refused" and case["fails"]
    assert (case["before"]["headline"], case["after"]["headline"]) == ("Refused: renewal limit reached", "Accepted: loan renewed")
    assert found["cases"]["total"] == 46 and found["already"] == [] and found["problems"]
    assert api.play({"start": TWICE, "steps": [third], "edits": both})["turns"][0]["result"] == "accepted"


def test_an_operator_and_a_value_of_one_rule_change_together(monkeypatch, tmp_path):
    api = copied(monkeypatch, tmp_path)
    entry = rule(api, LIMIT)
    found = api.compare({"edits": [literal(entry, 0, "lte"), literal(entry, 1, "1")]})
    assert "+        rule: { lte: [{ count: { ref: state.renewals } }, { int: 1 }] }" in found["difference"]
    assert found["cases"]["changed"] == [] and found["session"] == []


def test_a_permission_can_be_given_and_taken_away(monkeypatch, tmp_path):
    api = copied(monkeypatch, tmp_path)
    entry = rule(api, "commands/WriteOffLoan/issued_by")
    assert entry["permission"] == {"roles": ["librarian"]}
    late = {"command": "MarkLoanOverdue", "who": {"automation": True}, "data": {"loan_id": "loan-1", "as_of": "2026-03-17"}}
    off = {"command": "WriteOffLoan", "who": {"role": "borrower"}, "data": {"loan_id": "loan-1", "written_off_on": "2026-04-20"}}
    found = api.compare({"start": LENT, "steps": [late, off], "edits": [whole(entry, "permission", {"roles": ["borrower"], "automation": True})]})
    assert [pair["same"] for pair in found["session"]] == [True, False]
    assert "issued_by: { roles: [borrower], automation: true }" in found["difference"]
    assert {case["about"] for case in found["cases"]["changed"]} == {"Write off loan"}
    anyone = api.compare({"edits": [whole(entry, "permission", {"anyone": True, "roles": ["borrower"]})]})
    assert "issued_by: { anyone: true }" in anyone["difference"]
    with pytest.raises(RequestError, match="Someone has to"):
        api.compare({"edits": [whole(entry, "permission", {"roles": []})]})


def test_a_rule_can_be_switched_off_or_written_anew(monkeypatch, tmp_path):
    api = copied(monkeypatch, tmp_path)
    entry = rule(api, LIMIT)
    off = api.compare({"edits": [whole(entry, "off")]})
    assert "rule: { bool: true }" in off["difference"] and len(off["cases"]["changed"]) == 1
    anew = api.compare({"edits": [whole(entry, "rule", "{ lt: [{ count: { ref: state.renewals } }, { int: 1 }] }")]})
    assert anew["playable"]
    wrong = api.compare({"edits": [whole(entry, "rule", "{ lt: [{ ref: state.nothing }, { int: 1 }] }")]})
    assert not wrong["playable"] and wrong["problems"][0]["rule"] == "expr/unknown-field" and wrong["cases"]["changed"] == []
    with pytest.raises(RequestError, match="cannot be read"):
        api.compare({"edits": [whole(entry, "rule", "{ lt: [")]})


def test_a_limit_of_a_value_changes_which_cases_still_fit(monkeypatch, tmp_path):
    api = copied(monkeypatch, tmp_path)
    entry = rule(api, "values/LoanDays")
    assert [(c["label"], c["value"]) for c in entry["controls"]] == [("Lowest allowed", "1"), ("Highest allowed", "60")]
    found = api.compare({"edits": [literal(entry, 1, "6")]})
    assert found["cases"]["changed"] and any(c["after"]["result"] == "broken" for c in found["cases"]["changed"])
    fee = rule(api, "values/Fee")
    assert 'max: "20.00"' in api.compare({"edits": [literal(fee, 1, "20")]})["difference"]


def test_a_history_that_the_change_makes_impossible_is_told_in_the_comparison(monkeypatch, tmp_path):
    api = copied(monkeypatch, tmp_path)
    entry = rule(api, "aggregates/Loan/invariants/0/rule")
    (pair,) = api.compare({"start": TWICE, "steps": [RENEW], "edits": [literal(entry, 1, "0")]})["session"]
    assert pair["after"]["result"] == "broken" and pair["after"]["headline"] == "The history is not possible under these rules"


def test_every_kind_of_outcome_is_compared(monkeypatch, tmp_path):
    api = copied(monkeypatch, tmp_path)
    context = tmp_path / "model" / "context.yaml"
    edit = {"file": "model/context.yaml", "path": ["read_models", "OpenLoans", "projections", 0, "set", "member_id"], "kind": "rule", "value": "{ ref: event.loan_id }"}
    rows = api.compare({"edits": [edit]})["cases"]["changed"]
    assert rows and rows[0]["before"]["headline"].endswith(("row", "rows")) and "member id loan-" in rows[0]["after"]["lines"][0]
    assert "member_id: { ref: event.loan_id }" not in context.read_text()
    sends = {"file": "model/context.yaml", "path": ["translations", "RecordDropBoxReturn", "with", "condition"], "kind": "rule",
             "value": "{ enum: CopyCondition.good }"}
    (case,) = api.compare({"edits": [sends]})["cases"]["changed"]
    assert case["before"]["headline"] == "Sends return copy" and "condition damaged" in case["before"]["lines"][0]


def test_an_automation_that_stops_acting_sends_nothing(monkeypatch, tmp_path):
    api = base(monkeypatch, tmp_path)
    entry = rule(api, "policies/CloseTicketOnRequest/when")
    found = api.compare({"edits": [literal(entry, 1, "never mind")]})
    assert "Sends nothing" in {case["after"]["headline"] for case in found["cases"]["changed"]}


@pytest.mark.parametrize("sample", ["lending-library", "parcel-locker"])
def test_every_part_that_can_be_changed_is_a_place_in_the_file(sample, monkeypatch, tmp_path):
    """Setting each control to the value it has changes nothing but, at most, how that value is written."""
    api = copied(monkeypatch, tmp_path, sample)
    texts = api.workspace.texts()
    entries = api.model({})["rules"]
    json.dumps(entries)
    controls = [dict(control, file=entry["file"]) for entry in entries for control in entry["controls"]]
    assert len(controls) >= 8
    for control in controls:
        after = whatif.changed(texts, [control])
        assert api.workspace.load(after).documents == api.workspace.load(texts).documents, control
        assert control["type"] != "choice" or control["value"] in [option["value"] for option in control["options"]]


def test_controls_reach_into_every_kind_of_rule(monkeypatch, tmp_path):
    deep = ("        rule: { gt: [{ length: { ref: command.note.body } }, { int: 0 }] }", """        rule:
          and:
            - { all: { in: { ref: state.notes }, as: it, holds: { ne: [{ ref: it.body }, { text: a }] } } }
            - { unwrap: { of: { ref: state.closed_on }, as: c, then: { gt: [{ ref: c }, { date: "2026-01-01" }] }, else: { bool: true } } }
            - { one_of: { value: { ref: state.urgency }, of: [{ enum: Urgency.low }, { enum: Urgency.high }] } }
            - { if: { cond: { bool: true }, then: { bool: true }, else: { bool: false } } }
            - { gte: [{ sum: { in: { ref: state.notes }, as: it, of: { add: [{ int: 1 }, { int: 2 }] } } }, { int: 0 }] }
            - { lte: [{ ref: self_price }, { ref: self_price }] }""".replace("self_price", "state.price"))
    entry = rule(base(monkeypatch, tmp_path, deep), "commands/AddNote/requires/0/rule")
    labels = [control["label"] for control in entry["controls"]]
    assert {"One of the allowed values", "When it is not filled in", "If so", "If not", "1 plus 2"} <= set(labels)
    assert [o["label"] for c in entry["controls"] if c["type"] == "choice" for o in c["options"]].count("is after") == 1


def test_an_automation_rule_that_reads_a_list_can_be_changed(monkeypatch, tmp_path):
    reads = ("    when: { eq: [{ ref: event.note.body }, { text: \"please close\" }] }\n",
             "    reads: { read_model: TicketList, key: { ref: event.ticket_id } }\n    when: { ne: [{ ref: row.is_closed }, { bool: true }] }\n")
    entry = rule(base(monkeypatch, tmp_path, reads), "policies/CloseTicketOnRequest/when")
    assert entry["text"] == "The row's “is closed” is not yes"
    assert entry["controls"][1]["options"][0] == {"value": "true", "label": "always"}


@pytest.mark.parametrize("edit,message", [
    ({}, "does not name"), ({"file": "x", "path": ["a"]}, "does not name"), ({"file": "base.yaml", "path": "a"}, "does not name"),
    ({"file": "base.yaml", "path": []}, "does not name"),
    ({"file": "base.yaml", "path": ["commands", "X"], "kind": "literal", "value": "1"}, "does not fit"),
    ({"file": "base.yaml", "path": ["commands", "X"], "kind": "off"}, "does not fit"),
    ({"file": "base.yaml", "path": ["values"], "kind": "delete"}, "not known"),
    ({"file": "base.yaml", "path": ["values", "Label", "max_length"], "kind": "literal", "value": "x"}, "not a whole number"),
    ({"file": "base.yaml", "path": ["commands", "AddNote", "issued_by", "automation"], "kind": "literal", "value": "x"}, "always or never"),
])
def test_a_change_that_makes_no_sense_is_refused(monkeypatch, tmp_path, edit, message):
    with pytest.raises(RequestError, match=message):
        base(monkeypatch, tmp_path).compare({"edits": [edit]})


def test_a_model_that_cannot_be_played_is_not_compared(monkeypatch, tmp_path):
    api = base(monkeypatch, tmp_path, ("    issues: CloseTicket\n", "    issues: Nothing\n"))
    edit = {"file": "base.yaml", "path": ["policies", "CloseTicketOnRequest", "issues"], "kind": "literal", "value": "CloseTicket"}
    found = api.compare({"edits": [edit]})
    assert found["playable"] and found["already"] and found["cases"]["total"] == 0


# Saving a change.

def test_a_change_is_written_only_when_saved_and_keeps_the_rest_of_the_file(monkeypatch, tmp_path):
    api = copied(monkeypatch, tmp_path)
    context = tmp_path / "model" / "context.yaml"
    os.chmod(context, 0o640)
    before = context.read_text()
    edit = literal(rule(api, LIMIT), 1, "1")
    found = api.save_change({"edits": [edit], "version": api.model({})["version"]})
    assert found["saved"] and found["files"] == ["model/context.yaml"]
    assert context.read_text() == before.replace("rule: { lt: [{ count: { ref: state.renewals } }, { int: 2 }] }", "rule: { lt: [{ count: { ref: state.renewals } }, { int: 1 }] }")
    assert context.stat().st_mode & 0o777 == 0o640
    assert found["version"] == api.model({})["version"]
    assert [p.name for p in (tmp_path / "model").iterdir() if p.name.startswith(".")] == []


def test_a_change_is_not_written_over_files_that_changed_meanwhile(monkeypatch, tmp_path):
    api = copied(monkeypatch, tmp_path)
    version = api.model({})["version"]
    context = tmp_path / "model" / "context.yaml"
    context.write_text(context.read_text() + "# someone else\n")
    with pytest.raises(Conflict, match="Nothing was written"):
        api.save_change({"edits": [literal(rule(api, LIMIT), 1, "1")], "version": version})
    assert context.read_text().endswith("# someone else\n") and "{ int: 2 }] }\n        rejection: RenewalLimitReached" in context.read_text()


def test_a_change_that_makes_the_model_unreadable_is_not_written(monkeypatch, tmp_path):
    api = copied(monkeypatch, tmp_path)
    before = files(tmp_path)
    found = api.save_change({"edits": [whole(rule(api, LIMIT), "rule", "{ int: 1 }")], "version": api.model({})["version"]})
    assert not found["saved"] and found["problems"] and files(tmp_path) == before


def test_a_write_that_fails_leaves_the_old_file(monkeypatch, tmp_path):
    api = copied(monkeypatch, tmp_path)
    before = files(tmp_path)
    request = {"edits": [literal(rule(api, LIMIT), 1, "1")], "version": api.model({})["version"]}

    def fail(*_):
        raise OSError("disk full")

    monkeypatch.setattr(workspace.os, "replace", fail)
    with pytest.raises(OSError, match="disk full"):
        api.save_change(request)
    assert files(tmp_path) == before and len(list((tmp_path / "model").iterdir())) == 2


def test_only_files_inside_the_model_folder_are_read(monkeypatch, tmp_path):
    outside = tmp_path / "outside.yaml"
    outside.write_text(edited())
    (tmp_path / "model").mkdir()
    (tmp_path / "model" / "context.yaml").symlink_to(outside)
    monkeypatch.chdir(tmp_path)
    with pytest.raises(ReadError, match="leads out"):
        Workspace("model")
    with pytest.raises(ReadError, match="outside"):
        Workspace("../")


def test_only_a_few_checked_models_are_kept(monkeypatch):
    monkeypatch.chdir(EXAMPLES)
    place = Workspace("parcel-locker")
    for number in range(9):
        place.load({"a.yaml": "a: %d\n" % number})
    assert len(place._cache) <= 6


def test_a_session_is_the_same_each_time(monkeypatch):
    monkeypatch.chdir(EXAMPLES)
    request = {"start": TWICE, "steps": [RENEW], "who": LIBRARIAN}
    first, second = (json.dumps(Api(Workspace("lending-library")).play(request)) for _ in range(2))
    assert first == second


@pytest.mark.parametrize("text, fault", [("\ud800", UnicodeEncodeError), ("fine", KeyboardInterrupt)])
def test_a_write_that_fails_leaves_the_old_file_and_nothing_else(tmp_path, monkeypatch, text, fault):
    path = tmp_path / "context.yaml"
    path.write_text("old")

    def stopped(*_):
        raise KeyboardInterrupt

    monkeypatch.setattr(workspace.os, "replace", stopped)
    with pytest.raises(fault):
        workspace._write(str(path), text)
    assert [entry.name for entry in tmp_path.iterdir()] == ["context.yaml"] and path.read_text() == "old"


@pytest.mark.parametrize("typed", [" please close ", "  "])
def test_spaces_in_a_text_are_kept(monkeypatch, tmp_path, typed):
    api = base(monkeypatch, tmp_path)
    found = next(({**entry, "controls": [control]} for entry in api.model({})["rules"] for control in entry["controls"] if control["value"] == "please close"))
    told = api.compare({"edits": [literal(found, 0, typed)]})
    assert "{ text: %s }" % json.dumps(typed) in told["difference"]


def test_a_text_that_looks_like_a_number_is_kept_as_typed(monkeypatch, tmp_path):
    api = base(monkeypatch, tmp_path, ('{ text: "please close" }', '{ text: "1.23" }'))
    found = next(({**entry, "controls": [control]} for entry in api.model({})["rules"] for control in entry["controls"] if control["value"] == "1.23"))
    assert '{ text: "4" }' in api.compare({"edits": [literal(found, 0, "4")]})["difference"]


def test_a_history_that_cannot_be_worked_out_is_a_fault_of_the_changed_rules(monkeypatch, tmp_path):
    library = copied(monkeypatch, tmp_path)
    edit = {"file": library.model({})["rules"][0]["file"], "path": ["aggregates", "Loan", "invariants", 0, "rule"], "kind": "rule",
            "value": '{ lt: [{ ref: state.period.due_on }, { add_days: [{ date: "9999-12-31" }, { int: 1 }] }] }'}
    request = {"start": LENT, "steps": [RENEW], "who": LIBRARIAN, "edits": [edit]}
    told = library.play(request)
    assert told["playable"] is False and "add_days leaves the range of dates" in told["problems"][0]["message"]
    after = library.compare(request)["session"][0]["after"]
    assert after["headline"] == "The history is not possible under these rules" and "add_days leaves the range of dates" in after["why"]


def test_a_case_that_ends_in_another_state_changes_its_outcome(monkeypatch, tmp_path):
    """The event is the same; only the state that it leads to differs."""
    plain = "        - { from: open, to: open, event: NoteAdded }\n"
    guarded = ('        - { from: open, to: open, event: NoteAdded, guard: { ne: [{ ref: event.note.body }, { text: bye }] } }\n'
               '        - { from: open, to: shut, event: NoteAdded, guard: { eq: [{ ref: event.note.body }, { text: bye }] } }\n')
    api = base(monkeypatch, tmp_path, (plain, guarded))
    edits = [{"file": "base.yaml", "path": ["aggregates", "Ticket", "lifecycle", "transitions", position, "guard", operator, 1, "text"],
              "kind": "literal", "value": "tray two"} for position, operator in enumerate(("ne", "eq"))]
    changed = {entry["case"]: entry for entry in api.compare({"edits": edits})["cases"]["changed"]}
    assert list(changed) == ["a-note-is-added"]
    assert changed["a-note-is-added"]["before"]["lines"] == ["Phase: open"] and changed["a-note-is-added"]["after"]["lines"] == ["Phase: shut"]
