"""Every rule has a fixture that passes and one that fails with that rule.

rule_fixtures.py defines them: the base model, fixtures/base.yaml, with a small
edit for each rule. fixtures/expected/<rule id>.txt is the exact output for the
invalid one.
"""

import json
from pathlib import Path

import pytest

import rule_fixtures
from domain_model.findings import RULES

# Invalid fixtures that cannot break their rule without breaking another one.
COMPANIONS = {
    "aggregate/no-creating-event": {"machine/untriggered-event", "event/changes-identity"},
    "case/unknown-rejection": {"slice/rejection-not-covered"},
    "event/creation-incomplete": {"source/unsourced-field"},
    "machine/field": {"source/unsourced-field", "event/creation-incomplete", "event/sets-lifecycle-field"},
    "read-model/key": {"source/unsourced-field"},
    "yaml/alias": {"yaml/anchor"},
}


_target = rule_fixtures.target


def _rules_in(output):
    return {line.split(": ")[1] for line in output.splitlines()[:-1]}


def test_every_rule_has_fixtures_and_every_fixture_has_a_rule():
    expected = Path(rule_fixtures.EXPECTED)
    assert set(rule_fixtures.names()) == set(RULES)
    assert {p.relative_to(expected).with_suffix("").as_posix() for p in expected.rglob("*.txt")} == set(RULES)


@pytest.mark.parametrize("rule", sorted(RULES))
def test_valid_fixture_passes(rule, run_cli):
    code, out, err = run_cli(_target(rule, "valid"))
    assert (code, err) == (0, ""), out
    assert out.startswith("valid: cases run: ")


@pytest.mark.parametrize("rule", sorted(RULES))
def test_invalid_fixture_fails_with_its_rule(rule, run_cli):
    code, out, err = run_cli(_target(rule, "invalid"))
    assert (code, err) == (1, "")
    assert out == Path(rule_fixtures.expected_path(rule)).read_text(encoding="utf-8")
    assert _rules_in(out) - {rule} == COMPANIONS.get(rule, set())
    assert rule in _rules_in(out)


@pytest.mark.parametrize("rule", sorted(RULES))
def test_every_finding_has_a_file_a_position_and_a_rule_id(rule, run_cli):
    code, out, _ = run_cli("--format", "json", _target(rule, "invalid"))
    payload = json.loads(out)
    assert code == 1 and payload["valid"] is False and payload["findings"]
    for finding in payload["findings"]:
        assert finding["file"].startswith("rules/" + rule + "/invalid")
        assert finding["line"] >= 1 and finding["column"] >= 1
        assert finding["rule"] in RULES
        assert finding["path"].startswith("/") and finding["message"]
