"""Shared paths and helpers for the domain model language tests."""

import sys
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
SCRIPTS = REPO / "scripts"
EXAMPLES = REPO / "standards" / "domain-model" / "examples"
SCHEMA = REPO / "standards" / "domain-model" / "v1" / "domain-model.schema.json"
VALIDATOR = SCRIPTS / "validate-domain-model.py"

sys.path.insert(0, str(SCRIPTS))
sys.path.insert(0, str(HERE))

import rule_fixtures  # noqa: E402 - needs the path set above

BASE = rule_fixtures.BASE


@pytest.fixture(scope="session")
def fixtures(tmp_path_factory):
    """The rule fixtures written out as files: <folder>/rules/<rule id>/valid.yaml and invalid.yaml."""
    out = tmp_path_factory.mktemp("fixtures")
    rule_fixtures.materialize(str(out))
    return out


@pytest.fixture
def run_cli(capsys, monkeypatch, fixtures):
    """Run the validator in-process from the fixtures folder; return (exit code, stdout, stderr)."""
    from domain_model.cli import main

    def run(*args, cwd=None):
        monkeypatch.chdir(cwd or fixtures)
        code = main([str(a) for a in args])
        captured = capsys.readouterr()
        return code, captured.out, captured.err

    return run



def edited(*edits):
    """The base fixture model with each (old, new) pair replaced once."""
    text = BASE
    for old, new in edits:
        assert old in text, old
        text = text.replace(old, new, 1)
    return text


@pytest.fixture
def findings_for(tmp_path, run_cli):
    """Validate model text; return the findings as (rule, message) pairs."""
    import json

    def run(text):
        (tmp_path / "model.yaml").write_text(text, encoding="utf-8")
        code, out, err = run_cli("--format", "json", "model.yaml", cwd=tmp_path)
        assert err == "" and code in (0, 1)
        payload = json.loads(out)
        assert payload["valid"] is (code == 0)
        return [(f["rule"], f["message"]) for f in payload["findings"]]

    return run
