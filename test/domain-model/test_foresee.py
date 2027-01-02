"""What can be said about a command before its fields are filled in. It never guesses."""

import pytest

from conftest import EXAMPLES, edited
from domain_model import strict_yaml
from domain_model.cases import CaseRunner, Engine, Problem
from domain_model.cli import checked_model, model_files, read_text
from domain_model.expr import EvalError
from domain_model.findings import Report
from domain_model.foresee import Given, NotGiven, PartialEvaluator, foresee

SAMPLES = ["lending-library", "parcel-locker/context.yaml"]


def sample(name):
    report = Report()
    documents = [(path, strict_yaml.load(read_text(path), path, report)) for path in model_files(str(EXAMPLES / name))]
    model = checked_model(documents, name, report)
    assert not len(report)
    return model


LENT = {"loan_id": "loan-1", "member_id": "member-1", "isbn": "9780000000019", "stage": "on_loan", "renewals": [], "fee_charged": None}


def loan(model, **changes):
    from domain_model.values import Dec, parse_date
    state = dict(LENT, period={"starts_on": parse_date("2026-03-02"), "due_on": parse_date("2026-03-16")}, fee_charged=Dec(0, 0))
    return dict(state, **changes)


@pytest.mark.parametrize("command,state,issuer,verdict,cause", [
    ("RenewLoan", {}, {"anyone": True}, "no", ("issuer",)),
    ("RenewLoan", None, {"role": "librarian"}, "no", ("absent",)),
    ("RenewLoan", {}, {"role": "librarian"}, "depends", ()),
    ("RenewLoan", {"renewals": [{}, {}]}, {"role": "librarian"}, "no", ("requires", 1)),
    ("RenewLoan", {}, {"role": "borrower", "id": "member-2"}, "no", ("requires", 0)),
    ("RenewLoan", {}, {"role": "borrower"}, "depends", ()),
    ("RenewLoan", {"stage": "closed"}, {"role": "librarian"}, "no", ("transition", 0)),
    ("WriteOffLoan", {"stage": "overdue"}, {"role": "librarian"}, "yes", ()),
    ("WriteOffLoan", {"stage": "on_loan"}, {"role": "librarian"}, "no", ("transition", 0)),
    ("ReturnCopy", {"stage": "closed"}, {"automation": True}, "no", ("transition", 0)),
    ("LendCopy", None, {"role": "librarian"}, "yes", ()),
    ("LendCopy", {}, {"role": "librarian"}, "no", ("present",)),
])
def test_the_verdict_on_a_command_with_nothing_filled_in(command, state, issuer, verdict, cause):
    model = sample("lending-library")
    found = foresee(Engine(model), command, None if state is None else loan(model, **state), issuer, "loan-1")
    assert (found.verdict, found.cause) == (verdict, cause)
    assert (found.rejection is not None) is (verdict == "no")


def test_what_it_depends_on_is_named():
    model = sample("lending-library")
    found = foresee(Engine(model), "RenewLoan", loan(model), {"role": "borrower"}, "loan-1")
    assert found.depends == [("requires", 0), ("requires", 2)]
    assert foresee(Engine(model), "ReturnCopy", loan(model), {"role": "librarian"}, "loan-1").depends == [("requires", 0), ("transition", 0)]


def test_a_command_that_would_change_nothing_says_so():
    model = sample("lending-library")
    found = foresee(Engine(model), "WriteOffLoan", loan(model, stage="written_off"), {"role": "librarian"}, "loan-1")
    assert found.verdict == "yes" and found.quiet


@pytest.mark.parametrize("name", SAMPLES)
def test_a_verdict_is_never_contradicted_by_the_rules(name):
    """Every command of every case, by every issuer, on every state a case reaches: 'no' is refused and 'yes' is accepted."""
    model = sample(name)
    runner = CaseRunner(model)
    runner.run()
    engine = Engine(model)
    issuers = [step.issuer for step in runner.issued] + [{"anyone": True}, {"automation": True}]
    states = [None] + [start.state for start in runner.starts]
    seen = set()
    for step in runner.issued:
        command = model.section("commands")[step.command]
        aggregate = command["aggregate"]
        identity = model.section("aggregates")[aggregate]["identity"]
        creating = bool(model.section("events")[command["emits"][0]["event"]].get("creates"))
        for state in states:
            if state is not None and (identity not in state or set(state) - set(model.fields("aggregates", aggregate))):
                continue
            for issuer in issuers:
                if "role" in issuer and model.reads_issuer(step.command, issuer["role"]) and "id" not in issuer:
                    continue
                found = foresee(engine, step.command, state, issuer, step.data[identity])
                try:
                    outcome = engine.decide(step.command, step.data, state, creating, issuer)
                except (Problem, EvalError):
                    continue
                seen.add(found.verdict)
                if found.verdict == "no":
                    assert outcome.rejected, (step, state, issuer)
                if found.verdict == "yes":
                    assert outcome.rejected is None, (step, state, issuer)
                    assert found.quiet is (not outcome.events)
                if outcome.rejected is None:
                    assert outcome.cause == ()
    assert seen >= {"no", "yes", "depends"}


def refs(*known):
    return {"command": Given(dict(known))}


UNKNOWN = {"ref": "command.missing"}
YES, NO = {"bool": True}, {"bool": False}


@pytest.mark.parametrize("rule,expected", [
    ({"and": [UNKNOWN, NO]}, False), ({"and": [YES, YES]}, True), ({"and": [UNKNOWN, YES]}, None),
    ({"or": [UNKNOWN, YES]}, True), ({"or": [UNKNOWN, NO]}, None), ({"or": [NO, NO]}, False),
    ({"implies": [NO, UNKNOWN]}, True), ({"implies": [UNKNOWN, YES]}, True), ({"implies": [YES, UNKNOWN]}, None), ({"implies": [YES, NO]}, False),
    ({"if": {"cond": UNKNOWN, "then": {"int": 1}, "else": {"int": 1}}}, 1),
    ({"if": {"cond": UNKNOWN, "then": {"int": 1}, "else": {"int": 2}}}, None),
    ({"if": {"cond": YES, "then": {"int": 1}, "else": UNKNOWN}}, 1),
    ({"match": {"value": UNKNOWN, "cases": {"a": YES, "b": YES}}}, True),
    ({"match": {"value": UNKNOWN, "cases": {"a": YES, "b": NO}}}, None),
    ({"match": {"value": {"enum": "E.a"}, "cases": {"a": YES, "b": NO}}}, True),
    ({"all": {"in": {"ref": "command.items"}, "as": "i", "holds": {"and": [{"ref": "i"}, UNKNOWN]}}}, False),
    ({"any": {"in": {"ref": "command.items"}, "as": "i", "holds": {"or": [{"ref": "i"}, UNKNOWN]}}}, True),
    ({"not": UNKNOWN}, None),
])
def test_an_unknown_part_leaves_the_answer_open_only_when_it_matters(rule, expected):
    evaluator = PartialEvaluator(None)
    env = refs(("items", [False, True]))
    if expected is None:
        with pytest.raises(NotGiven):
            evaluator.value(rule, env)
    else:
        assert evaluator.value(rule, env) == expected


def model_of(text):
    report = Report()
    model = checked_model([("model.yaml", strict_yaml.load(text, "model.yaml", report))], "model.yaml", report)
    assert not len(report), report.findings()
    return model


TICKET = {"ticket_id": "t-1", "phase": "open", "notes": []}
SECOND_EMIT = ("          note: { ref: command.note }\n  CloseTicket:", """          note: { ref: command.note }
      - event: TicketClosed
        with:
          ticket_id: { ref: command.ticket_id }
          closed_on: { ref: command.added_on }
      - event: NoteAdded
        with:
          ticket_id: { ref: command.ticket_id }
          added_on: { ref: command.added_on }
          note: { ref: command.note }
  CloseTicket:""")


def test_each_event_of_a_command_is_followed_to_the_next_state():
    """The second note would be added to a ticket the same command has just shut."""
    model = model_of(edited(SECOND_EMIT))
    found = foresee(Engine(model), "AddNote", TICKET, {"role": "agent"}, "t-1")
    assert (found.verdict, found.cause, found.rejection) == ("no", ("transition", 2), "TicketIsShut")


def test_an_event_that_may_not_happen_leaves_the_rest_open():
    when = ("      - event: TicketClosed\n        with:\n          ticket_id: { ref: command.ticket_id }\n          closed_on: { ref: command.added_on }",
            "      - event: TicketClosed\n        when: { eq: [{ ref: command.note.body }, { text: bye }] }\n"
            "        with:\n          ticket_id: { ref: command.ticket_id }\n          closed_on: { ref: command.added_on }")
    model = model_of(edited(SECOND_EMIT, when))
    found = foresee(Engine(model), "AddNote", TICKET, {"role": "agent"}, "t-1")
    assert found.verdict == "depends"
    assert found.depends == [("requires", 0), ("when", 1), ("transition", 2)]


def test_a_rule_with_no_value_leaves_the_answer_open():
    late = ("        rule: { gt: [{ length: { ref: command.note.body } }, { int: 0 }] }",
            '        rule: { gt: [{ add_days: [{ date: "9999-12-31" }, { int: 1 }] }, { date: "2026-01-01" }] }')
    found = foresee(Engine(model_of(edited(late))), "AddNote", TICKET, {"role": "agent"}, "t-1")
    assert found.verdict == "depends" and ("requires", 0) in found.depends


def test_a_command_that_makes_a_new_instance_is_followed_past_its_first_event():
    extra = ("          urgency: { ref: command.urgency }\n  AddNote:", """          urgency: { ref: command.urgency }
      - event: TicketClosed
        with:
          ticket_id: { ref: command.ticket_id }
          closed_on: { date: "2026-01-01" }
  AddNote:""")
    found = foresee(Engine(model_of(edited(extra))), "OpenTicket", None, {"anyone": True}, None)
    assert (found.verdict, found.quiet) == ("yes", False)


def test_a_part_of_an_event_that_has_no_value_is_left_unknown():
    late = ("          closed_on: { ref: command.closed_on }\n", '          closed_on: { add_days: [{ date: "9999-12-31" }, { int: 1 }] }\n')
    assert foresee(Engine(model_of(edited(late))), "CloseTicket", TICKET, {"role": "agent"}, "t-1").verdict == "yes"
