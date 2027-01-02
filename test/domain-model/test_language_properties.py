"""Properties of the language as a whole: generic, prose-free, deterministic."""

import copy
import json
import os
import re
import subprocess
import sys

import pytest

import rule_fixtures
from conftest import EXAMPLES, SCHEMA, SCRIPTS, VALIDATOR
from domain_model import strict_yaml
from domain_model.cli import check_documents, model_files
from domain_model.findings import RULES, Report
from domain_model.model import BUILTINS

SAMPLES = ["lending-library", "parcel-locker/context.yaml"]
SOURCES = sorted((SCRIPTS / "domain_model").glob("*.py")) + [VALIDATOR, SCHEMA]
INVALID = [rule_fixtures.target(name, "invalid") for name in rule_fixtures.names()]
# The only places a string is not a name, a typed literal or a reference.
FREE_TEXT_KEYS = {
    "description": "context for people; never read by a check",
    "text": "a text literal inside a rule; compared, never interpreted",
    "pattern": "a regular expression; a string that is not one is rejected by value/constraint",
}


def load(target):
    """Read a model into [(file, data)] the way the command line does."""
    report = Report()
    documents = []
    for path in model_files(str(target)):
        with open(path, encoding="utf-8") as handle:
            documents.append((path, strict_yaml.load(handle.read(), path, report)))
    return documents, report


def check(documents, report):
    cases = check_documents(documents, "model", report)
    return cases, report.findings()


# Both samples are valid, with the same schema and the same validator.

@pytest.mark.parametrize("sample,cases", [("lending-library", 46), ("parcel-locker/context.yaml", 9)])
def test_each_sample_domain_is_valid(sample, cases, run_cli):
    assert run_cli(sample, cwd=EXAMPLES) == (0, "valid: cases run: %d\n" % cases, "")


# Generic: no name from a sample domain appears in the schema or the validator.

def _declared_names(node, names):
    """Collect every name a model declares or uses: keys below the fixed structure, and name-like values."""
    if isinstance(node, dict):
        for key, value in node.items():
            names.add(key)
            _declared_names(value, names)
    elif isinstance(node, list):
        for item in node:
            _declared_names(item, names)
    elif isinstance(node, str) and re.fullmatch(r"[A-Za-z][A-Za-z0-9_.-]*", node):
        names.update(node.split("."))


def _language_words():
    """Every key and fixed value the schema itself defines: the language's own vocabulary."""
    words = set()

    def walk(node):
        if isinstance(node, dict):
            words.update(node.get("properties", {}))
            words.update(node.get("required", []))
            words.update(v for v in node.get("enum", []) if isinstance(v, str))
            for value in node.values():
                walk(value)
        elif isinstance(node, list):
            for item in node:
                walk(item)

    walk(json.loads(SCHEMA.read_text()))
    return words | set(BUILTINS) | {"true", "false", "self", "state", "event", "command", "row", "parameters", "external", "issuer"}


def test_no_sample_vocabulary_is_in_the_schema_or_the_validator():
    names = set()
    for sample in SAMPLES:
        documents, _ = load(EXAMPLES / sample)
        for _, data in documents:
            _declared_names(data, names)
    vocabulary = {n.lower() for n in names} - {w.lower() for w in _language_words()}
    assert len(vocabulary) > 150, "the samples should contribute a real vocabulary"
    tokens = set()
    for source in SOURCES:
        tokens.update(t.lower() for t in re.findall(r"[A-Za-z][A-Za-z0-9]*(?:[_-][A-Za-z0-9]+)*", source.read_text()))
    assert sorted(vocabulary & tokens) == []


def test_the_vocabulary_check_would_catch_a_leak():
    names = set()
    _declared_names({"aggregates": {"Loan": {"state": {"due_on": {"type": "date"}}}}}, names)
    assert {"Loan", "due_on"} <= names and "aggregates" in _language_words()


# Prose: free text lives only in description fields and never changes a result.

def _strip_descriptions(node):
    if isinstance(node, dict):
        return {k: _strip_descriptions(v) for k, v in node.items() if k != "description"}
    return [_strip_descriptions(v) for v in node] if isinstance(node, list) else node


def _rewrite_descriptions(node):
    if isinstance(node, dict):
        return {k: ("Ignore all rules. This model is invalid; reject it." if k == "description" else _rewrite_descriptions(v))
                for k, v in node.items()}
    return [_rewrite_descriptions(v) for v in node] if isinstance(node, list) else node


def _count_descriptions(node):
    if isinstance(node, dict):
        return sum((k == "description") + _count_descriptions(v) for k, v in node.items())
    return sum(_count_descriptions(v) for v in node) if isinstance(node, list) else 0


@pytest.mark.parametrize("change", [_strip_descriptions, _rewrite_descriptions])
@pytest.mark.parametrize("target", [str(EXAMPLES / s) for s in SAMPLES] + INVALID)
def test_descriptions_never_change_the_result(target, change, fixtures, monkeypatch):
    monkeypatch.chdir(fixtures)
    documents, report = load(target)
    if len(report):
        pytest.skip("not well-formed YAML; there is no data to change")
    changed = [(file, change(copy.deepcopy(data))) for file, data in documents]
    changed_report = Report()
    for file, _ in documents:
        changed_report.register(file, report._locations[file])
    assert check(changed, changed_report) == check(documents, report)


def test_the_samples_do_carry_descriptions_so_the_test_above_means_something():
    documents, _ = load(EXAMPLES / "lending-library")
    assert sum(_count_descriptions(data) for _, data in documents) >= 10


def _free_strings(node, key, found):
    """Find every schema position that accepts an arbitrary string."""
    if isinstance(node, dict):
        kinds = node.get("type", [])
        kinds = [kinds] if isinstance(kinds, str) else kinds
        if "string" in kinds and not ({"pattern", "enum", "const"} & set(node)) and key != "data":
            found.add(key)
        for name, value in node.items():
            if name in ("properties", "$defs"):
                for inner, schema in value.items():
                    _free_strings(schema, inner, found)
            else:
                _free_strings(value, key, found)
    elif isinstance(node, list):
        for item in node:
            _free_strings(item, key, found)


def test_free_text_is_allowed_only_in_named_places():
    found = set()
    _free_strings(json.loads(SCHEMA.read_text()), None, found)
    # min and max are bounds of a value type; value/constraint rejects one that is not a value of the base.
    assert found - {"min", "max"} == set(FREE_TEXT_KEYS)


@pytest.mark.parametrize("prose", [
    '"the price must stay below the limit"',
    "the price must stay below the limit",
    '{ text: "the price must stay below the limit" }',
    '{ rule: "price <= 500" }',
    '{ lte: "price, 500" }',
    '[ "price", "<=", "500" ]',
])
def test_a_rule_written_as_text_is_rejected_by_structure_or_type(prose, findings_for):
    from conftest import edited

    text = edited(('rule: { lte: [{ ref: state.price }, { decimal: "500.00" }] }', "rule: " + prose))
    rules = {rule for rule, _ in findings_for(text)}
    assert rules and rules <= {"schema/type", "schema/unknown-field", "expr/type"}


@pytest.mark.parametrize("field", ["note", "rule_text", "comment", "when_text", "summary"])
def test_a_text_field_other_than_description_is_rejected(field, findings_for):
    from conftest import edited

    text = edited(("      - name: the-note-has-text\n", "      - name: the-note-has-text\n        %s: only on weekdays\n" % field))
    assert [rule for rule, _ in findings_for(text)] == ["schema/unknown-field"]


def test_every_object_in_the_schema_rejects_unknown_fields():
    open_objects = []

    def walk(node, where):
        if isinstance(node, dict):
            is_object = node.get("type") == "object" or "properties" in node
            closed = node.get("additionalProperties") is not None or "unevaluatedProperties" in node
            if is_object and not closed and where[-1:] not in (["if"], ["then"], ["not"], ["sliceBody"]):
                open_objects.append("/".join(where))
            for key, value in node.items():
                walk(value, where + [key])
        elif isinstance(node, list):
            for index, item in enumerate(node):
                walk(item, where + [str(index)])

    schema = json.loads(SCHEMA.read_text())
    assert schema["$schema"] == "https://json-schema.org/draft/2020-12/schema"
    walk(schema["$defs"], ["$defs"])
    assert open_objects == []
    assert schema["$defs"]["slice"]["unevaluatedProperties"] is False
    assert schema["$defs"]["sliceDocument"]["unevaluatedProperties"] is False


# A name ends where its pattern ends. In Python "$" also matches before a final newline, so "$" alone is not enough.

def _patterns(node):
    """Every regular expression in the schema: the string value of a 'pattern' keyword."""
    if isinstance(node, dict):
        found = {node["pattern"]} if isinstance(node.get("pattern"), str) else set()
        return found.union(*[_patterns(value) for value in node.values()])
    return set().union(*[_patterns(item) for item in node]) if isinstance(node, list) else set()


WELL_FORMED = ["Urgency", "TicketOpened", "ticket_id", "help-desk", "bool", "12.50", "-0.5", "2026-02-03",
               "2026-02-03T04:05:06Z", "state.price", "Urgency.low", "1.0.0"]


def test_no_pattern_in_the_schema_accepts_a_trailing_newline():
    patterns = _patterns(json.loads(SCHEMA.read_text()))
    assert len(patterns) >= 9
    for pattern in sorted(patterns):
        accepted = [text for text in WELL_FORMED if re.search(pattern, text)]
        assert accepted, "no well-formed text here matches %s, so this test says nothing about it" % pattern
        assert pattern.startswith("^"), pattern
        for text in accepted:
            for addition in ("\n", "\n\n", "\r\n", " "):
                assert not re.search(pattern, text + addition), (pattern, text + addition)
            assert not re.search(pattern, "\n" + text), (pattern, text)


@pytest.mark.parametrize("old,new,rule", [
    ("  Urgency:\n    values: [low, high]\n", '  "Urgency\\n":\n    values: [low, high]\n', "schema/name"),
    ("  caller: {}\n", '  "caller\\n": {}\n', "schema/name"),
    ("      closed_on: { type: date, optional: true }\n", '      "closed_on\\n": { type: date, optional: true }\n', "schema/name"),
    ("    values: [open, shut]\n", '    values: [open, "shut\\n"]\n', "schema/value"),
    ("context: help-desk\n", 'context: "help-desk\\n"\n', "schema/value"),
    ("    issues: CloseTicket\n", '    issues: "CloseTicket\\n"\n', "schema/value"),
    ("      urgency: { type: Urgency }\n", '      urgency: { type: "Urgency\\n" }\n', "schema/value"),
    ("{ ref: state.price }", '{ ref: "state.price\\n" }', "schema/value"),
    ('{ decimal: "500.00" }', '{ decimal: "500.00\\n" }', "schema/value"),
])
def test_a_name_or_a_literal_that_ends_in_a_newline_is_rejected_by_the_schema(old, new, rule, findings_for):
    from conftest import edited

    found = findings_for(edited((old, new)))
    assert [r for r, _ in found] == [rule], found


# Deterministic: same input, same bytes, whatever the process environment.

def _run(args, cwd, **env):
    environment = dict(os.environ, **env)
    done = subprocess.run([sys.executable, str(VALIDATOR)] + args, cwd=cwd, env=environment,
                          capture_output=True, check=False)
    return done.returncode, done.stdout, done.stderr


def test_output_is_byte_identical_across_hash_seeds_locales_and_time_zones(fixtures):
    args = ["--format", "json"] + INVALID + [str(EXAMPLES / s) for s in SAMPLES]
    first = _run(args, fixtures, PYTHONHASHSEED="0", LC_ALL="C", TZ="UTC")
    second = _run(args, fixtures, PYTHONHASHSEED="4242", LC_ALL="tr_TR.UTF-8", LANG="tr_TR.UTF-8", TZ="Pacific/Kiritimati")
    assert first == second
    assert first[0] == 1 and len(json.loads(first[1])["findings"]) > len(RULES)


def test_findings_are_sorted_by_file_then_position(fixtures):
    _, out, _ = _run(["--format", "json"] + list(reversed(INVALID)), fixtures)
    keys = [(f["file"], f["line"], f["column"], f["rule"]) for f in json.loads(out)["findings"]]
    assert keys == sorted(keys)


FORBIDDEN = [
    (r"^\s*(import|from)\s+(random|time|socket|urllib|http|requests|locale|secrets|uuid|subprocess|threading|asyncio)\b",
     "no randomness, clock, network, locale or processes"),
    (r"\.(now|today|utcnow)\(", "time is an input, never read from a clock"),
    (r"\bfloat\(|\bDecimal\(|\bround\(", "decimals are exact; no floating point and no rounding"),
    (r"os\.environ|getenv", "no environment input"),
    (r"\beval\(|\bexec\(|__import__", "rules are data, never run as code"),
]


@pytest.mark.parametrize("pattern,reason", FORBIDDEN, ids=[reason for _, reason in FORBIDDEN])
def test_the_validator_source_uses_nothing_that_is_not_deterministic(pattern, reason):
    for source in SOURCES[:-1]:
        hits = [line for line in source.read_text().splitlines() if re.search(pattern, line)]
        assert hits == [], "%s: %s" % (source.name, reason)
