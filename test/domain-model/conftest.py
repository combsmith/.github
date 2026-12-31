"""Shared paths and helpers for the domain model language tests."""

import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent.parent
SCRIPTS = REPO / "scripts"
FIXTURES = Path(__file__).resolve().parent / "fixtures"
EXAMPLES = REPO / "standards" / "domain-model" / "examples"
SCHEMA = REPO / "standards" / "domain-model" / "v1" / "domain-model.schema.json"
VALIDATOR = SCRIPTS / "validate-domain-model.py"

sys.path.insert(0, str(SCRIPTS))


@pytest.fixture
def run_cli(capsys, monkeypatch):
    """Run the validator in-process from the fixtures folder; return (exit code, stdout, stderr)."""
    from domain_model.cli import main

    def run(*args, cwd=FIXTURES):
        monkeypatch.chdir(cwd)
        code = main([str(a) for a in args])
        captured = capsys.readouterr()
        return code, captured.out, captured.err

    return run


BASE = (FIXTURES / "rules" / "yaml" / "syntax" / "valid.yaml").read_text(encoding="utf-8")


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
