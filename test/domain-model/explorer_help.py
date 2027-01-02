"""Models and requests shared by the tests of the explorer."""

import shutil

from conftest import EXAMPLES, edited
from domain_model.explorer.api import Api
from domain_model.explorer.workspace import Workspace

LIBRARIAN = {"role": "librarian"}
RENEW = {"command": "RenewLoan", "who": LIBRARIAN,
         "data": {"loan_id": "loan-1", "renewal_id": "r-1", "renewed_on": "2026-03-10", "extra_days": "7"}}
LENT = {"slice": "renew-loan", "case": "a-loan-is-renewed-before-it-is-due"}
TWICE = {"slice": "renew-loan", "case": "a-third-renewal-is-refused"}


def copied(monkeypatch, tmp_path, sample="lending-library"):
    """An api on a copy of a sample, so that a test may save."""
    shutil.copytree(EXAMPLES / sample, tmp_path / "model")
    monkeypatch.chdir(tmp_path)
    return Api(Workspace("model"))


def base(monkeypatch, tmp_path, *edits):
    """An api on the validator's own small test model, with edits."""
    (tmp_path / "base.yaml").write_text(edited(*edits), encoding="utf-8")
    monkeypatch.chdir(tmp_path)
    return Api(Workspace("base.yaml"))


def rule(api, path):
    """The entry of the rule at a path, as the page gets it."""
    return next(entry for entry in api.model({})["rules"] if entry["id"].endswith("#" + path))


def literal(entry, control, value):
    found = entry["controls"][control]
    return {"file": entry["file"], "path": found["path"], "kind": found["kind"], "value": value}


def whole(entry, kind, value=None):
    return {"file": entry["file"], "path": entry["path"], "kind": kind, "value": value}
