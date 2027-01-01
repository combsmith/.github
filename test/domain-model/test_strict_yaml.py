"""The strict YAML reader: what it accepts and what it reports."""

import pytest

from domain_model import strict_yaml
from domain_model.findings import Report


def load(text):
    report = Report()
    data = strict_yaml.load(text, "f.yaml", report)
    return data, report.findings()


def rules(text):
    return [f.rule for f in load(text)[1]]


def test_plain_data_is_read_as_written():
    data, findings = load('a: text\nb: "no"\nc: 12\nd: -3\ne: true\nf: false\ng: [x, "1.50"]\nh: {k: v}\ni: |\n  block\n')
    assert findings == []
    assert data == {"a": "text", "b": "no", "c": 12, "d": -3, "e": True, "f": False, "g": ["x", "1.50"],
                    "h": {"k": "v"}, "i": "block\n"}


@pytest.mark.parametrize("scalar", [
    "yes", "Yes", "NO", "no", "on", "Off", "y", "N", "True", "FALSE", "+1", "0x1F", "017", "0o17", "08", "-09", "007", "1_000",
    "12:30:00", "2026-01-01", "2026-01-01T10:00:00Z", "=",
])
def test_a_plain_scalar_that_parsers_disagree_on_is_reported(scalar):
    assert rules("a: %s\n" % scalar) == ["yaml/ambiguous-scalar"]
    data, findings = load('a: "%s"\n' % scalar)
    assert findings == [] and data == {"a": scalar}


@pytest.mark.parametrize("scalar", ["1.5", "-0.25", "1e3", "1.", ".5", ".inf", "-.Inf", ".nan"])
def test_a_float_is_reported(scalar):
    assert rules("a: %s\n" % scalar) == ["yaml/float"]


@pytest.mark.parametrize("text", ["a:\n", "a: ~\n", "a: null\n", "a: [x, ]\nb: NULL\n", ""])
def test_null_and_empty_are_reported(text):
    assert set(rules(text)) == {"yaml/null"}


@pytest.mark.parametrize("text,rule", [
    ("a: 1\na: 2\n", "yaml/duplicate-key"),
    ('a: 1\n"a": 2\n', "yaml/duplicate-key"),
    ("a: &x 1\n", "yaml/anchor"),
    ("a: &x {b: 1}\n", "yaml/anchor"),
    ("a: !!str 1\n", "yaml/tag"),
    ("a: !custom {b: 1}\n", "yaml/tag"),
    ("a: !!seq [b]\n", "yaml/tag"),
    ("a: ! 12\n", "yaml/tag"),
    ("a: {<<: {b: 1}}\n", "yaml/merge-key"),
    ("1: a\n", "yaml/non-string-key"),
    ("true: a\n", "yaml/non-string-key"),
    ("? [a, b]\n: c\n", "yaml/non-string-key"),
    ("a: 1\n---\nb: 2\n", "yaml/multiple-documents"),
    ("a: [1, 2\n", "yaml/syntax"),
    ("a: 'unterminated\n", "yaml/syntax"),
    ("\ta: 1\n", "yaml/syntax"),
])
def test_each_forbidden_construct_has_its_rule(text, rule):
    data, findings = load(text)
    assert data is None and rule in [f.rule for f in findings]


def test_an_alias_is_reported_and_never_expanded():
    data, findings = load("a: &x [1]\nb: *x\n")
    assert data is None
    assert [(f.rule, f.line, f.column) for f in findings] == [("yaml/anchor", 1, 4), ("yaml/alias", 2, 4)]


def test_every_problem_in_a_file_is_reported_with_its_position():
    _, findings = load("a: yes\nb:\n  - 1.5\n  - &k v\nb: again\n")
    assert [(f.line, f.column, f.rule, f.path) for f in findings] == [
        (1, 4, "yaml/ambiguous-scalar", "/a"),
        (3, 5, "yaml/float", "/b/0"),
        (4, 5, "yaml/anchor", "/b/1"),
        (5, 1, "yaml/duplicate-key", "/b"),
    ]


def test_nothing_is_repaired():
    assert load("a: yes\n")[0] is None
    assert load("a: 1\na: 2\n")[0] is None


def test_nesting_has_a_bound():
    deep = "a: " + "[" * 70 + "x" + "]" * 70 + "\n"
    data, findings = load(deep)
    assert data is None and [f.rule for f in findings] == ["yaml/syntax"]
    assert "nesting is deeper than 64 levels" in findings[0].message
    assert load("a: " + "[" * 60 + "x" + "]" * 60 + "\n")[1] == []
