"""Rules as readable text: a fixed renderer, so the same rule always gives the same words."""

import json

import pytest

from conftest import EXAMPLES, SCHEMA
from domain_model import strict_yaml
from domain_model.cli import checked_model, model_files, read_text
from domain_model.findings import Report
from domain_model.model import BOOL, DATE, DECIMAL, INT, TEXT, FieldT
from domain_model.readable import Reader, capital, words


@pytest.fixture(scope="module")
def reader():
    report = Report()
    documents = [(path, strict_yaml.load(read_text(path), path, report)) for path in model_files(str(EXAMPLES / "lending-library"))]
    return Reader(checked_model(documents, "sample", report))


@pytest.mark.parametrize("name,expected", [
    ("LoanAlreadyDue", "loan already due"), ("fee_charged", "fee charged"), ("the-loan-is-due", "the loan is due"),
    ("HTTPCallMade", "http call made"), ("Room2Booked", "room2 booked"),
])
def test_names_become_words(name, expected):
    assert words(name) == expected
    assert capital(expected) == expected[0].upper() + expected[1:]


SCOPE = {
    "command": {"on": FieldT(DATE), "amount": FieldT(DECIMAL), "note": FieldT(TEXT), "extra": FieldT(("optional", TEXT)),
                "sure": FieldT(BOOL), "days": FieldT(INT), "how": FieldT(("enum", "CopyCondition"))},
    "state": {"renewals": FieldT(("list", ("record", "Renewal"))), "period": FieldT(("record", "LoanPeriod")), "tags": FieldT(("list", TEXT))},
    "issuer": {"id": FieldT(("id",))},
}
ON, AMOUNT, DAYS = {"ref": "command.on"}, {"ref": "command.amount"}, {"ref": "command.days"}
DUE, RENEWALS = {"ref": "state.period.due_on"}, {"ref": "state.renewals"}


@pytest.mark.parametrize("rule,expected", [
    ({"lte": [ON, DUE]}, "the given “on” is on or before the loan's “period › due on”"),
    ({"gt": [ON, {"date": "2026-01-31"}]}, "the given “on” is after 2026-01-31"),
    ({"lt": [{"count": RENEWALS}, {"int": 2}]}, "the number of entries in the loan's “renewals” is less than 2"),
    ({"gte": [AMOUNT, {"decimal": "0.50"}]}, "the given “amount” is at least 0.50"),
    ({"lt": [{"instant": "2026-01-31T00:00:00Z"}, {"instant": "2026-02-01T00:00:00Z"}]},
     "2026-01-31 00:00:00 UTC is before 2026-02-01 00:00:00 UTC"),
    ({"eq": [{"ref": "command.how"}, {"enum": "CopyCondition.good"}]}, "the given “how” is “good”"),
    ({"ne": [{"ref": "command.note"}, {"text": ""}]}, "the given “note” is not empty text"),
    ({"and": [{"ref": "command.sure"}, {"or": [{"not": {"ref": "command.sure"}}, {"bool": True}]}]},
     "the given “sure” is yes, and (the given “sure” is no, or this is always so)"),
    ({"bool": False}, "this is never so"),
    ({"not": {"eq": [DAYS, {"int": 1}]}}, "it is not so that the given “days” is 1"),
    ({"implies": [{"ref": "command.sure"}, {"present": {"ref": "command.extra"}}]},
     "if the given “sure” is yes, then the given “extra” is filled in"),
    ({"not": {"present": {"ref": "command.extra"}}}, "the given “extra” is not filled in"),
    ({"eq": [{"ref": "issuer.id"}, {"ref": "issuer.id"}]}, "the identity of whoever is acting is the identity of whoever is acting"),
    ({"one_of": {"value": {"ref": "command.how"}, "of": [{"enum": "CopyCondition.good"}, {"enum": "CopyCondition.damaged"}]}},
     "the given “how” is “good” or “damaged”"),
    ({"contains": [{"ref": "state.tags"}, {"text": "a"}]}, "the loan's “tags” include “a”"),
    ({"all": {"in": RENEWALS, "as": "it", "holds": {"gt": [{"ref": "it.due_on"}, ON]}}},
     "for every “it” in the loan's “renewals”: “it › due on” is after the given “on”"),
    ({"any": {"in": {"ref": "state.tags"}, "as": "tag", "holds": {"eq": [{"ref": "tag"}, {"text": "a"}]}}},
     "for at least one “tag” in the loan's “tags”: “tag” is “a”"),
    ({"eq": [{"sum": {"in": {"ref": "state.tags"}, "as": "tag", "of": {"length": {"ref": "tag"}}}}, DAYS]},
     "the total, over every “tag” in the loan's “tags”, of the number of characters in “tag” is the given “days”"),
    ({"unwrap": {"of": {"ref": "command.extra"}, "as": "it", "then": {"gt": [{"length": {"ref": "it"}}, {"int": 0}]}, "else": {"bool": True}}},
     "when the given “extra” is filled in (called “it” here): the number of characters in “it” is more than 0; when it is not: this is always so"),
    ({"if": {"cond": {"ref": "command.sure"}, "then": {"bool": True}, "else": {"bool": False}}},
     "if the given “sure” is yes: this is always so; otherwise: this is never so"),
    ({"match": {"value": {"ref": "command.how"}, "cases": {"good": {"bool": True}, "scuffed": {"bool": True}, "damaged": {"bool": False}}}},
     "depending on the given “how”: “good”: this is always so; “scuffed”: this is always so; “damaged”: this is never so"),
])
def test_a_condition_reads_as_a_sentence(reader, rule, expected):
    assert reader.says(rule, SCOPE, "Loan") == expected


@pytest.mark.parametrize("rule,expected", [
    ({"add": [DAYS, {"int": 1}, {"neg": DAYS}]}, "the given “days” plus 1 plus minus the given “days”"),
    ({"sub": [DAYS, {"int": 1}]}, "the given “days” minus 1"),
    ({"add": [{"int": 1}, {"if": {"cond": {"ref": "command.sure"}, "then": {"int": 2}, "else": {"int": 3}}}]},
     "1 plus (2 if the given “sure” is yes, otherwise 3)"),
    ({"sub": [{"if": {"cond": {"ref": "command.sure"}, "then": {"int": 2}, "else": {"int": 3}}}, {"int": 1}]},
     "(2 if the given “sure” is yes, otherwise 3) minus 1"),
    ({"add": [{"unwrap": {"of": {"ref": "command.extra"}, "as": "it", "then": {"length": {"ref": "it"}}, "else": {"int": 0}}}, {"int": 1}]},
     "(when the given “extra” is filled in (called “it” here): the number of characters in “it”; when it is not: 0) plus 1"),
    ({"mul": [{"to_decimal": {"add": [DAYS, {"int": 1}]}}, {"decimal": "0.25"}]}, "(the given “days” plus 1) times 0.25"),
    ({"add_days": [ON, DAYS]}, "the given “on” plus the given “days” in days"),
    ({"add_days": [ON, {"int": 7}]}, "the given “on” plus 7 days"),
    ({"days_between": [ON, DUE]}, "the number of days from the given “on” to the loan's “period › due on”"),
    ({"or_else": [{"ref": "command.extra"}, {"text": "none"}]}, "the given “extra” (or “none” when it is not filled in)"),
    ({"record": {"type": "LoanPeriod", "fields": {"starts_on": ON, "due_on": DUE}}},
     "a loan period with “starts on”: the given “on”; “due on”: the loan's “period › due on”"),
    ({"bool": True}, "yes"),
    ({"eq": [DAYS, {"int": 1}]}, "whether the given “days” is 1"),
    ({"if": {"cond": {"ref": "command.sure"}, "then": {"int": 1}, "else": {"int": 2}}}, "1 if the given “sure” is yes, otherwise 2"),
    ({"match": {"value": {"ref": "command.how"}, "cases": {"good": {"int": 0}, "scuffed": {"int": 1}, "damaged": {"int": 2}}}},
     "depending on the given “how”: “good”: 0; “scuffed”: 1; “damaged”: 2"),
    ({"unwrap": {"of": {"ref": "command.extra"}, "as": "it", "then": {"length": {"ref": "it"}}, "else": {"int": 0}}},
     "when the given “extra” is filled in (called “it” here): the number of characters in “it”; when it is not: 0"),
])
def test_a_value_reads_as_a_phrase(reader, rule, expected):
    assert reader.value(rule, SCOPE, "Loan") == expected


def test_every_operator_of_the_language_has_words(reader):
    operators = json.loads(SCHEMA.read_text())["$defs"]["expression"]["properties"]
    assert [name for name in operators if not reader.knows(name)] == []


def test_types_and_limits_read_as_hints(reader):
    def field(name, section="commands", owner="LendCopy"):
        return reader.hint(reader.model.fields(section, owner)[name])

    assert field("loan_days") == "a whole number, at least 1, at most 60"
    assert field("lent_on") == "a date"
    assert field("loan_id") == "an identifier"
    assert field("isbn") == "text that matches the pattern [0-9]{13}"
    assert field("amount", owner="SettleFee") == "a number with at most 2 decimals, at least 0.00, at most 500.00"
    assert field("condition", owner="ReturnCopy") == "one of “good”, “scuffed”, “damaged”"
    assert field("renewals", "aggregates", "Loan") == "a list, each a renewal"
    assert field("returned_on", "aggregates", "Loan") == "a date; may be left empty"


def test_values_are_shown_the_way_a_person_writes_them(reader):
    engine_values = reader.model.fields("aggregates", "Loan")
    from domain_model.values import Dec, parse_date
    assert reader.shown(Dec.parse("1.50"), engine_values["fee_charged"]) == "1.50"
    assert reader.shown(Dec.parse("1.50"), FieldT(DECIMAL)) == "1.5"
    assert reader.shown(None, engine_values["returned_on"]) == "not filled in"
    assert reader.shown([], engine_values["renewals"]) == "none"
    assert reader.shown("on_loan", engine_values["stage"]) == "on loan"
    assert reader.shown(True, FieldT(BOOL)) == "yes"
    period = {"starts_on": parse_date("2026-03-02"), "due_on": parse_date("2026-03-16")}
    assert reader.shown(period, engine_values["period"]) == "starts on 2026-03-02, due on 2026-03-16"
    assert reader.shown(["a", "b"], FieldT(("list", TEXT))) == "a; b"
    assert reader.rows(period, engine_values["period"], "period") == [("period › starts on", "2026-03-02"), ("period › due on", "2026-03-16")]
