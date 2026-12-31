"""A damaged model is reported, never a crash: every line of the base model is removed, then doubled."""

from conftest import BASE
from domain_model import strict_yaml
from domain_model.cli import check_documents
from domain_model.findings import RULES, Report

SWAPS = [("int", "text"), ("date", "id"), ("list: true", "optional: true"), ("state.", "event."), ("event.", "command."),
         ("Ticket", "Tickets"), ("decimal", "int"), ("set:", "clear:"), ("lte", "contains"), ("eq", "add"),
         ("ref", "count"), ("id }", "Note }"), ("id }", "Span, list: true }"), ("open", "shut")]


def _variants():
    lines = BASE.splitlines(keepends=True)
    for index, line in enumerate(lines):
        yield "".join(lines[:index] + lines[index + 1:])
        yield "".join(lines[:index + 1] + lines[index:])
        for old, new in SWAPS:
            if old in line:
                yield "".join(lines[:index] + [line.replace(old, new, 1)] + lines[index + 1:])


def test_every_damaged_variant_gets_a_verdict():
    verdicts = {"valid": 0, "invalid": 0}
    for text in _variants():
        report = Report()
        data = strict_yaml.load(text, "model.yaml", report)
        if data is not None:
            check_documents([("model.yaml", data)], "model.yaml", report)
        findings = report.findings()
        assert all(f.rule in RULES and f.line >= 1 for f in findings)
        verdicts["invalid" if findings else "valid"] += 1
    assert verdicts["invalid"] > 600
    # Some variants stay valid: a removed description, blank line or optional constraint.
    assert verdicts["valid"] < 60
