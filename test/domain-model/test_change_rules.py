"""Every kind of change has a rule, a verdict and a fixture, and every construct of the language has a rule."""

import functools
import json
import re

import pytest

import change_fixtures
from change_fixtures import BASE, FIXTURES, edited
from conftest import REPO, SCHEMA
from domain_model_changes import looser, report
from domain_model_changes.rules import AUDIENCES, BREAKING, CONSTRUCTS, RULES, SAFE, UNDECIDED, UNSAFE, VERSION_RULES
from domain_model_changes.compare import compare
from domain_model_changes.sides import units

REFERENCE = REPO / "standards" / "domain-model-changes.md"
INVALID = {"base/invalid", "head/invalid"}


def changes(old, new):
    """Compare two documents. JSON is strict YAML, so that is how they are written."""
    before, after = ({"m/context.yaml": json.dumps(document, indent=1)} for document in (old, new))
    return compare(units(before), units(after))


def constructs(schema):
    """Every place in the schema where a model can differ, as a path. An expression is one construct; so is free case data."""
    defs, found = schema["$defs"], set()

    def walk(node, path, seen):
        if "$ref" in node:
            name = node["$ref"].split("/")[-1]
            if name in seen:
                found.add(path)
            elif name == "data":  # free values of any depth
                found.add(path)
            else:
                walk(defs[name], path, seen | {name})
            return
        inner = False
        if node.get("$comment") != "expression":
            for key, value in node.get("properties", {}).items():
                walk(value, (path + "." + key).lstrip("."), seen)
                inner = True
            if isinstance(node.get("additionalProperties"), dict):
                walk(node["additionalProperties"], path + ".*", seen)
                inner = True
            elif isinstance(node.get("items"), dict) and node["type"] == "array":
                walk(node["items"], path + "[]", seen)
                inner = True
            for part in node.get("allOf", []):
                part = part.get("then", part)
                if "$ref" in part or "properties" in part:
                    walk(part, path, seen)
                    inner = True
        if not inner:
            found.add(path)

    walk(defs["contextDocument"], "", frozenset())
    return {path for path in found if not path.endswith("description") and "not" not in path.split(".")}


SCHEMA_CONSTRUCTS = constructs(json.loads(SCHEMA.read_text()))
# Entries that hold nothing of their own but a name, and so are no path of the walk.
NAMES_ONLY = {"roles.*", "externals.*"}


def test_every_construct_of_the_schema_has_a_verdict():
    assert SCHEMA_CONSTRUCTS - set(CONSTRUCTS) == set()
    assert set(CONSTRUCTS) - SCHEMA_CONSTRUCTS == NAMES_ONLY


def test_a_construct_that_the_schema_gains_has_no_verdict_until_one_is_given():
    schema = json.loads(SCHEMA.read_text())
    schema["$defs"]["command"]["properties"]["priority"] = {"type": "integer"}
    schema["$defs"]["contextDocument"]["properties"]["sagas"] = {"type": "object", "additionalProperties": {"type": "object", "properties": {"on": {"type": "string"}}}}
    assert constructs(schema) - set(CONSTRUCTS) - SCHEMA_CONSTRUCTS == {"commands.*.priority", "sagas.*.on"}


def test_every_operator_of_the_schema_can_be_compared():
    operators = {name for name in json.loads(SCHEMA.read_text())["$defs"]["expression"]["properties"]}
    one = {"ref": "a.x"}
    shapes = {"bool": True, "int": 1, "decimal": "1.0", "text": "a", "date": "2026-01-01", "instant": "2026-01-01T00:00:00Z", "enum": "A.b", "ref": "a.x",
              "one_of": {"value": one, "of": [one]}, "all": {"in": one, "as": "i", "holds": one}, "any": {"in": one, "as": "i", "holds": one},
              "sum": {"in": one, "as": "i", "of": one}, "unwrap": {"of": one, "as": "i", "then": one, "else": one}, "if": {"cond": one, "then": one, "else": one},
              "match": {"value": one, "cases": {"b": one}}, "record": {"type": "R", "fields": {"x": one}}}
    for name in operators:
        for shape in [shapes[name]] if name in shapes else [[one, one], one]:
            try:
                assert looser.normal({name: shape})
                break
            except (TypeError, IndexError):
                continue
        else:
            pytest.fail(name)
    with pytest.raises(ValueError, match="no comparison is defined for the operator 'xor'"):
        looser.normal({"xor": [one, one]})


def test_every_rule_a_construct_names_exists_and_every_rule_has_a_fixture():
    assert {rule for rules in CONSTRUCTS.values() for rule in rules} <= set(RULES) | set(VERSION_RULES)
    assert {fixture.rule for fixture in FIXTURES} == set(RULES) - change_fixtures.ELSEWHERE
    assert len({fixture.id for fixture in FIXTURES}) == len(FIXTURES)


def test_every_rule_says_who_breaks_exactly_when_it_is_not_safe():
    for name, rule in RULES.items():
        assert rule.verdict in (SAFE, BREAKING, UNDECIDED) and rule.meaning.endswith("."), name
        assert bool(rule.who) == (rule.verdict in UNSAFE) and set(rule.who) <= set(AUDIENCES), name


def test_a_view_whose_type_allows_less_is_not_called_safe():
    """A stored event may hold a value that the narrower type refuses, and then the view cannot be rebuilt."""
    own = edited({"values.ViewLabel": {"base": "text", "max_length": 100}, "read_models.TicketList.fields.label.type": "ViewLabel"})
    found = changes(own, edited({"values.ViewLabel.max_length": 15}, own))
    assert [(change.rule, change.unsafe) for change in found if change.rule not in INVALID] == [("read-model/type-narrowed", True)]
    assert RULES["read-model/type-narrowed"].verdict == UNDECIDED


@functools.lru_cache(maxsize=None)
def found_in(fixture):
    return changes(fixture.old, fixture.new)


@pytest.mark.parametrize("fixture", FIXTURES, ids=lambda fixture: fixture.id)
def test_a_change_is_reported_under_its_rule(fixture):
    found = found_in(fixture)
    rules = {change.rule for change in found} - INVALID
    assert fixture.rule in rules
    assert rules == {fixture.rule} | fixture.also
    # Both versions were sound enough to compare: only a case may fail, where the fixture leaves the cases as they were.
    for change in found:
        assert change.line >= 1 and change.file == "m/context.yaml" and change.context == "help-desk"
        if change.rule in INVALID:
            assert "compared all the same" in change.message, change.message


def differing(old, new, path=""):
    """The constructs at which two documents differ, as the schema names them."""
    if old == new:
        return set()
    if path in SCHEMA_CONSTRUCTS or (path in NAMES_ONLY and None in (old, new)):
        return {path}
    if isinstance(old, dict) or isinstance(new, dict):
        old, new = (side if isinstance(side, dict) else {} for side in (old, new))
        found = set()
        for key in set(old) | set(new):
            named = (path + "." + key).lstrip(".")
            inside = named if any(c == named or c.startswith((named + ".", named + "[")) for c in CONSTRUCTS) else path + ".*"
            found |= differing(old.get(key), new.get(key), inside)
        return found
    old, new = (side if isinstance(side, list) else [] for side in (old, new))
    found = set()
    for index in range(max(len(old), len(new))):
        pair = [side[index] if index < len(side) else None for side in (old, new)]
        found |= differing(*pair, path + "[]")
    return found


def test_every_construct_is_changed_by_a_fixture_that_gives_one_of_its_verdicts():
    shown = set()
    for fixture in FIXTURES:
        rules = {change.rule for change in found_in(fixture)}
        shown |= {construct for construct in differing(fixture.old, fixture.new) if rules & set(CONSTRUCTS.get(construct, ()))}
    cases = {construct for construct in CONSTRUCTS if construct.startswith("slices.")}
    assert set(CONSTRUCTS) - cases - shown == {"language", "context", "version"}  # shown below, in test_change_files.py and in test_change_versions.py


def test_a_change_to_cases_alone_is_safe():
    assert {CONSTRUCTS[construct] for construct in CONSTRUCTS if construct.startswith("slices.")} == {("slice/changed",)}
    for name in BASE["slices"]:
        found = changes(BASE, edited({"slices.%s.cases.0.name" % name: "another-name", "slices.%s.cases.0.description" % name: "Why."}))
        assert [(change.rule, change.unsafe, change.message) for change in found] == [("slice/changed", False, "slice '%s' changed" % name)]


def test_the_reference_holds_the_table_the_tool_prints():
    section = REFERENCE.read_text(encoding="utf-8").split("## Every kind of change")[1].split("\n## ")[0]
    assert "\n".join(re.findall(r"^\|.*$", section, flags=re.M)) + "\n" == report.rule_table()


def test_a_difference_no_rule_claims_is_never_passed_over(monkeypatch):
    from domain_model_changes.compare import Comparison

    monkeypatch.setattr(Comparison, "_queries", lambda self: None)
    found = changes(BASE, edited({"queries.ListTickets.where": {"ref": "row.is_closed"}}))
    assert [change.rule for change in found] == ["context/unclassified"] and found[0].unsafe
    found = changes(BASE, edited({"queries.ListTickets.where": {"ref": "row.is_closed"}, "description": "Another text."}))
    assert [change.rule for change in found] == ["context/unclassified", "description/changed"]


def test_order_that_means_nothing_is_ignored_whatever_the_order_of_keys():
    listed = list(reversed(BASE["events"]["TicketOpened"]["changes"]))
    for place, change in enumerate(listed):
        swapped = listed[:place] + [dict(reversed(list(change.items())))] + listed[place + 1:]
        assert [found.rule for found in changes(BASE, edited({"events.TicketOpened.changes": swapped}))] == ["order/changed"]


@pytest.mark.parametrize("version,rule", [("1.7", "language/minor-changed"), ("2.0", "language/major-changed")])
def test_another_version_of_the_language_that_the_tool_can_read(version, rule, monkeypatch):
    from domain_model import structure

    monkeypatch.setattr(structure, "check", lambda *args: True)  # no second version exists yet, so the schema would refuse it
    assert [change.rule for change in changes(BASE, edited({"language": version}))] == [rule]


def test_everything_is_reported_in_one_order_and_what_blocks_comes_first():
    new = edited({"commands.CloseTicket.issued_by": {"anyone": True}, "queries.ListTickets": change_fixtures.GONE, "roles.caller.description": "Calls."})
    found = changes(BASE, new)
    assert found == changes(BASE, new)
    assert [change.unsafe for change in found] == sorted((change.unsafe for change in found), reverse=True)
    assert {"query/removed", "command/issuer-added", "description/changed"} <= {change.rule for change in found}


def test_a_rename_is_a_removal_and_an_addition_and_says_so():
    new = edited({"queries.ListTickets": change_fixtures.GONE, "queries.ListOpenTickets": BASE["queries"]["ListTickets"]})
    found = {change.rule: change for change in changes(BASE, new)}
    assert set(found) == {"query/removed", "query/added"}
    assert "new in the same change: ListOpenTickets. A rename cannot be told from a removal and an addition" in found["query/removed"].message


def test_a_case_edited_to_hide_a_changed_rule_is_found_by_the_old_case():
    new = edited({"commands.AddNote.requires.0.rejection": "NoteIsBlank", "slices.add-note.cases.1.then.rejected": "NoteIsBlank"})
    found = {change.rule: change for change in changes(BASE, new)}
    assert found["old-case/outcome-changed"].message == (
        "case 'an-empty-note-is-refused' gave {\"permitted\": true, \"rejected\": \"NoteIsEmpty\"} "
        "and now gives {\"permitted\": true, \"rejected\": \"NoteIsBlank\"}")
    assert found["old-case/outcome-changed"].side == "base"


def test_a_removed_precondition_is_safe_unless_an_old_case_shows_another_rejection():
    both = {"name": "no-long-note", "rule": {"ne": [{"ref": "command.note.body"}, {"text": ""}]}, "rejection": "NoteIsOdd"}
    old = edited({"commands.AddNote.requires.+": both})
    rules = {change.rule for change in changes(old, edited({"commands.AddNote.requires.0": change_fixtures.GONE}, old))}
    assert {"command/precondition-removed", "old-case/outcome-changed"} <= rules
