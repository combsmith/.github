"""The engine says why it refused, and the case runner keeps what the rules gave for each case."""

import pytest

from conftest import EXAMPLES, edited
from domain_model import strict_yaml
from domain_model.cases import CaseRunner
from domain_model.cli import checked_model, model_files, read_text
from domain_model.findings import Report


def run(documents):
    report = Report()
    loaded = [(name, strict_yaml.load(text, name, report)) for name, text in documents]
    model = checked_model(loaded, "model", report)
    runner = CaseRunner(model)
    runner.run()
    return runner, report


@pytest.fixture(scope="module")
def library():
    return run([(path, read_text(path)) for path in model_files(str(EXAMPLES / "lending-library"))])[0]


@pytest.mark.parametrize("case,rejection,cause", [
    ("a-third-renewal-is-refused", "RenewalLimitReached", ("requires", 1)),
    ("an-unknown-loan-is-not-renewed", "LoanNotFound", ("absent",)),
    ("a-loan-is-renewed-before-it-is-due", None, ()),
])
def test_a_refusal_names_its_cause(library, case, rejection, cause):
    kind, outcome = library.gave[("renew-loan", case)]
    assert (kind, outcome.rejected, outcome.cause) == ("outcome", rejection, cause)


def test_the_cause_is_also_given_for_the_issuer_the_stage_and_an_instance_that_exists(library):
    causes = {outcome.cause[0] for kind, outcome in library.gave.values() if kind == "outcome" and outcome.cause}
    assert causes >= {"issuer", "absent", "present", "requires", "transition"}


def test_every_case_has_a_result_and_none_fails(library):
    cases = [(name, case["name"]) for name, (body, _) in library.model.slices.items() for case in body["cases"]]
    assert sorted(library.gave) == sorted(cases) and library.failed == set()
    assert {kind for kind, _ in library.gave.values()} == {"outcome", "rows", "commands"}


def test_a_case_the_rules_contradict_is_marked_and_its_problem_kept():
    runner, report = run([("base.yaml", edited(("rule: { lte: [{ ref: state.price }, { decimal: \"500.00\" }] }",
                                               "rule: { lte: [{ ref: state.price }, { decimal: \"0.00\" }] }")))])
    assert len(report) and runner.failed
    kind, message = runner.gave[sorted(runner.failed)[0]]
    assert kind == "problem" and "price-stays-below-the-limit" in message


def test_data_that_no_longer_fits_is_kept_as_a_problem():
    runner, _ = run([("base.yaml", edited(("    max_length: 20", "    max_length: 1")))])
    assert any(kind == "problem" and "length limits" in what for kind, what in runner.gave.values())


def test_checked_model_stops_at_the_first_layer_that_finds_something():
    report = Report()
    assert checked_model([("a.yaml", {"language": "1.0"})], "a.yaml", report) is None and len(report)
    report = Report()
    data = strict_yaml.load(edited(("    issues: CloseTicket\n", "    issues: Nothing\n")), "a.yaml", report)
    assert checked_model([("a.yaml", data)], "a.yaml", report) is None and len(report)
