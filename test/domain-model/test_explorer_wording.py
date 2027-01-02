"""The parts of the explorer that turn decoded values into a case's data, a form's data and the facts behind an answer."""

import datetime

import pytest
from conftest import EXAMPLES
from domain_model import strict_yaml
from domain_model.cli import checked_model, model_files, read_text
from domain_model.explorer.wording import Facts, as_form, raw_record
from domain_model.expr import Evaluator
from domain_model.findings import Report
from domain_model.readable import Reader
from domain_model.values import Dec

DAY = datetime.date(2026, 3, 2)


@pytest.fixture(scope="module")
def model():
    report = Report()
    documents = [(path, strict_yaml.load(read_text(path), path, report)) for path in model_files(str(EXAMPLES / "lending-library"))]
    return checked_model(documents, "sample", report)


@pytest.fixture(scope="module")
def facts(model):
    reader = Reader(model)
    return Facts(reader, Evaluator(model))


def _loan(**more):
    return {"loan_id": "loan-1", "stage": "on_loan", "fee_charged": Dec(25, 2), "period": {"starts_on": DAY, "due_on": DAY}, "renewals": [], **more}


def test_a_decoded_record_is_written_the_way_a_case_writes_it(model):
    renewal = {"renewal_id": "r-1", "renewed_on": DAY, "due_on": DAY}
    written = raw_record(_loan(renewals=[renewal], returned_on=None), model.fields("aggregates", "Loan"), model)
    assert written == {"loan_id": "loan-1", "stage": "on_loan", "fee_charged": "0.25", "period": {"starts_on": "2026-03-02", "due_on": "2026-03-02"},
                       "renewals": [{"renewal_id": "r-1", "renewed_on": "2026-03-02", "due_on": "2026-03-02"}]}


def test_a_form_holds_whole_numbers_as_text():
    assert as_form({"days": 7, "sure": True, "parts": [{"size": 12}], "name": "a"}) == {"days": "7", "sure": True, "parts": [{"size": "12"}], "name": "a"}


STAGE, RETURNED, RENEWALS, LATE = {"ref": "state.stage"}, {"ref": "state.returned_on"}, {"ref": "state.renewals"}, {"ref": "state.period.due_on"}
IS_OPEN = {"eq": [STAGE, {"enum": "LoanStage.on_loan"}]}


@pytest.mark.parametrize("rule, labels, values", [
    ({"bool": True}, [], []),
    ({"not": IS_OPEN}, [STAGE], ["on loan"]),
    ({"and": [IS_OPEN, {"present": RETURNED}]}, [STAGE, RETURNED], ["on loan", "not filled in"]),
    ({"if": {"cond": IS_OPEN, "then": {"present": RETURNED}, "else": {"bool": False}}}, [STAGE, RETURNED], ["on loan", "not filled in"]),
    ({"all": {"in": RENEWALS, "as": "renewal", "that": {"bool": True}}}, [RENEWALS], ["none"]),
    ({"unwrap": {"of": RETURNED, "as": "day", "then": {"bool": True}, "else": {"bool": True}}}, [RETURNED], ["not filled in"]),
])
def test_the_facts_are_the_values_an_answer_turned_on(model, facts, rule, labels, values):
    scope = {"state": model.fields("aggregates", "Loan")}
    env = {"state": _loan(returned_on=None)}
    found = facts.of(rule, env, scope, "the loan's")
    assert [fact["label"].lower() for fact in found] == [facts.reader.value(part, scope, "the loan's").lower() for part in labels]
    assert [fact["value"] for fact in found] == values


def test_a_fact_that_cannot_be_worked_out_says_so(model, facts):
    last = {"add_days": [LATE, {"int": 1}]}
    env = {"state": _loan(period={"starts_on": DAY, "due_on": datetime.date.max})}
    found = facts.of({"lt": [LATE, last]}, env, {"state": model.fields("aggregates", "Loan")}, "the loan's")
    assert found[0]["value"] == "9999-12-31" and found[1]["value"].startswith("add_days leaves the range of dates")
