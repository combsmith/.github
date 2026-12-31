"""Every rule has a fixture that passes and one that fails with that rule.

fixtures/rules/<rule id>/ holds valid.yaml and invalid.yaml (or the folders
valid/ and invalid/ for rules about several files) and expected.txt, the exact
output for the invalid one.
"""

import pytest

from conftest import FIXTURES
from domain_model.findings import RULES

RULE_DIR = FIXTURES / "rules"
# Invalid fixtures that cannot break their rule without breaking another one.
COMPANIONS = {
    "aggregate/no-creating-event": {"machine/untriggered-event", "event/changes-identity"},
    "case/unknown-rejection": {"slice/rejection-not-covered"},
    "event/creation-incomplete": {"source/unsourced-field"},
    "machine/field": {"source/unsourced-field", "event/creation-incomplete", "event/sets-lifecycle-field"},
    "read-model/key": {"source/unsourced-field"},
    "yaml/alias": {"yaml/anchor"},
}


def _target(rule, kind):
    folder = RULE_DIR / rule
    path = folder / (kind + ".yaml")
    return (path if path.exists() else folder / kind).relative_to(FIXTURES).as_posix()


def _rules_in(output):
    return {line.split(": ")[1] for line in output.splitlines()[:-1]}


def test_every_rule_has_fixtures_and_every_fixture_has_a_rule():
    on_disk = {p.parent.relative_to(RULE_DIR).as_posix() for p in RULE_DIR.rglob("expected.txt")}
    assert on_disk == set(RULES)


@pytest.mark.parametrize("rule", sorted(RULES))
def test_valid_fixture_passes(rule, run_cli):
    code, out, err = run_cli(_target(rule, "valid"))
    assert (code, err) == (0, ""), out
    assert out.startswith("valid: cases run: ")


@pytest.mark.parametrize("rule", sorted(RULES))
def test_invalid_fixture_fails_with_its_rule(rule, run_cli):
    code, out, err = run_cli(_target(rule, "invalid"))
    assert (code, err) == (1, "")
    assert out == (RULE_DIR / rule / "expected.txt").read_text(encoding="utf-8")
    assert _rules_in(out) - {rule} == COMPANIONS.get(rule, set())
    assert rule in _rules_in(out)


@pytest.mark.parametrize("rule", sorted(RULES))
def test_every_finding_has_a_file_a_position_and_a_rule_id(rule, run_cli):
    code, out, _ = run_cli("--format", "json", _target(rule, "invalid"))
    import json

    payload = json.loads(out)
    assert code == 1 and payload["valid"] is False and payload["findings"]
    for finding in payload["findings"]:
        assert finding["file"].startswith("rules/" + rule + "/invalid")
        assert finding["line"] >= 1 and finding["column"] >= 1
        assert finding["rule"] in RULES
        assert finding["path"].startswith("/") and finding["message"]
