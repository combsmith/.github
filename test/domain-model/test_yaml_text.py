"""Edits that change only the text they are about, and data written as strict YAML."""

import pytest
import yaml

from domain_model import strict_yaml, yaml_text
from domain_model.findings import Report


def parsed(text):
    report = Report()
    data = strict_yaml.load(text, "t.yaml", report)
    assert not len(report), (report.findings(), text)
    return data


VALUES = ["plain", "kebab-name", "state.period.due_on", "true", "no", "y", "null", "~", "", " lead", "2026-01-01", "12", "0.50", "1e3", "a: b", "# no",
          "it's \"quoted\" \\ and\nnew\tline", "\u2028\x85\x7f\x00", "caf\u00e9 \U0001f41d", "\ufeff", "- x", "{a", "*a", "&a", "!t", "<<", "a,b", "a]"]


@pytest.mark.parametrize("value", VALUES + [True, False, 0, -12, 10 ** 30])
def test_a_scalar_is_read_back_as_it_was(value):
    assert parsed("k: " + yaml_text.flow(value) + "\n")["k"] == value
    assert parsed("k: { a: [" + yaml_text.flow(value) + "] }\n")["k"]["a"] == [value]


def test_nested_data_is_read_back_as_it_was():
    data = {"name": "a", "no": VALUES, "list": [{"event": "X", "with": {"a": [1, {"b": "c"}], "e": [], "f": {}}}, [1, [2]], "s"], "long": ["w" * 40] * 5,
            "m": {"k" * 30: "v" * 50, "j" * 30: "u" * 50}}
    assert parsed("\n".join(yaml_text.block(data)) + "\n") == data


TEXT = """\
# head
a:
  rule:            # why
    lte:
      - { ref: state.x }
      - { int: 2 }   # two
  other: 1

list:
  - name: one
    rule: { lt: [1, 2] }   # tail

  - name: two
    text: >-
      folded
      text

# foot
flow: [ { name: a }, ]
none: []
"""


@pytest.mark.parametrize("path,value,old,new", [
    (("a", "rule", "lte", 1, "int"), 3, "{ int: 2 }", "{ int: 3 }"),
    (("list", 0, "name"), "no", "name: one", 'name: "no"'),
    (("a", "other"), {"bool": True}, "other: 1", "other: { bool: true }"),
])
def test_replacing_a_value_leaves_the_rest_of_the_file_alone(path, value, old, new):
    assert yaml_text.replace(TEXT, path, value) == TEXT.replace(old, new, 1)


def test_replacing_a_block_keeps_what_follows_it():
    changed = yaml_text.replace(TEXT, ("a", "rule"), {"bool": True})
    assert "  rule: { bool: true }   # two\n  other: 1\n" in changed
    assert parsed(changed)["a"] == {"rule": {"bool": True}, "other": 1}
    assert parsed(yaml_text.replace(TEXT, ("list", 1), "x"))["list"][1] == "x"


def test_renaming_a_key():
    assert yaml_text.rename(TEXT, ("a", "rule", "lte"), "lt") == TEXT.replace("lte:", "lt:", 1)


@pytest.mark.parametrize("path", [("a", "missing"), ("list", 9), ("a", 0), ("list", "x"), ("a", "other", "deeper")])
def test_a_path_that_is_not_there_is_an_error(path):
    with pytest.raises(yaml_text.NoSuchPath):
        yaml_text.replace(TEXT, path, 1)


def test_a_key_is_needed_to_rename():
    with pytest.raises(yaml_text.NoSuchPath):
        yaml_text.rename(TEXT, ("list", 0), "x")


ITEM = {"name": "new", "when": {"a": 1}}


@pytest.mark.parametrize("key", ["list", "flow", "none"])
def test_appending_to_a_list(key):
    before = parsed(TEXT)
    changed = yaml_text.append(TEXT, (key,), ITEM)
    after = parsed(changed)
    assert after == dict(before, **{key: before[key] + [ITEM]})
    assert "# foot" in changed and "# tail" in changed and "# two" in changed


def test_appending_keeps_indent_and_line_ends():
    text = "cases:\r\n    - name: one\r\n      x: 1 # c"
    assert yaml_text.append(text, ("cases",), {"name": "two"}) == text + "\r\n    - name: two\r\n"


def test_appending_needs_a_list():
    with pytest.raises(yaml_text.NoSuchPath):
        yaml_text.append(TEXT, ("a",), ITEM)


def test_replacing_a_value_keeps_the_note_on_its_key() -> None:
    assert yaml_text.replace("a:\n  rule: # why\n    { bool: false }\n  z: 1\n", ["a", "rule"], {"bool": True}) == "a:\n  rule: { bool: true }  # why\n  z: 1\n"


def test_adding_a_case_keeps_the_blank_lines_a_keep_scalar_owns() -> None:
    text = "cases:\n  - name: x\n    description: |+\n      hello\n\n\n"
    assert yaml.safe_load(yaml_text.append(text, ["cases"], {"name": "y"}))["cases"][0]["description"] == "hello\n\n\n"


def test_replacing_a_value_in_a_flow_map_keeps_the_delimiters_outside_the_note() -> None:
    out = yaml_text.replace("a: { rule: # why\n  { bool: false }, z: 1 }\n", ["a", "rule"], {"bool": True})
    assert out == "a: { rule: # why\n  { bool: true }, z: 1 }\n"
    assert yaml.safe_load(out) == {"a": {"rule": {"bool": True}, "z": 1}}
