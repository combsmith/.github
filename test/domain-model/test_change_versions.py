"""The version of a model: what the language accepts, and how far it must rise for a change."""

import json
import re

import pytest

import rule_fixtures
from change_fixtures import GONE, edited
from conftest import EXAMPLES, REPO
from domain_model_changes import report, versions
from domain_model_changes.compare import compare
from domain_model_changes.rules import LEVELS, MAJOR, MINOR, NEVER, NONE, PATCH, RULES, UNSAFE, VERSION_RULES
from domain_model_changes.sides import units

BASE = rule_fixtures.BASE
LINE = 'version: "1.0.0"\n'
REFERENCE = (REPO / "standards" / "domain-model-changes.md").read_text(encoding="utf-8")
LANGUAGE = (REPO / "standards" / "domain-model-language.md").read_text(encoding="utf-8")

# Strings and values that are no version of a model, as they are written in YAML.
HOSTILE = [
    '"1.0"', '"1"', '""', '"01.0.0"', '"1.00.0"', '"1.0.00"', '"0.1.0"', '"0.0.0"', '"-1.0.0"', '"+1.0.0"', '"1.0.-1"', '"1.0.0-rc.1"', '"1.0.0+build.5"',
    '"v1.0.0"', '" 1.0.0"', '"1.0.0 "', '"1.0.0\\n"', '"1.0.0\\n2.0.0"', '"1.0.0\\0"', '"1.0.0.0"', '"1..0"', '"1.0."', '"1,0,0"', '"1.x.0"', '"1e1.0.0"', '"0x1.0.0"',
    '"1_0.0.0"', '"latest"', '"\uff11.0.0"', '"1.0.\u0660"', '"1.0.0\u200b"', '"\u202e1.0.0"', '"1000000000.0.0"', '"1.0.%s"' % ("9" * 5000),
    '"::error::1.0.0"', '"$(touch x).0.0"', "1", "true", '["1.0.0"]', '{ major: 1 }', "v1.0.0", "1.0.0-rc.1",
]


def written(version):
    return BASE.replace(LINE, "version: %s\n" % version)


def at(version, text=BASE):
    """The model at a version, written as most are: quoted."""
    assert LINE in text
    return text.replace(LINE, 'version: "%s"\n' % version)


def as_text(document):
    return json.dumps(document, indent=1)


# The language.

@pytest.mark.parametrize("version", ['"1.0.0"', "1.0.0", '"2.10.0"', '"999999999.999999999.999999999"', '"10.0.3"'])
def test_three_plain_numbers_are_a_version(version, findings_for):
    assert findings_for(written(version)) == []


@pytest.mark.parametrize("version", HOSTILE)
def test_anything_else_is_refused_and_the_message_tells_the_two_versions_apart(version, findings_for):
    (rule, message), = findings_for(written(version))
    assert rule in ("schema/value", "schema/type")
    assert "MAJOR.MINOR.PATCH" in message and "'language' is the version of the language" in message
    assert "\n" not in message and len(message) < 400


def test_numbers_that_yaml_reads_otherwise_are_refused_before_the_schema(findings_for):
    assert [rule for rule, _ in findings_for(written("1.0"))] == ["yaml/float"]
    assert [rule for rule, _ in findings_for(written("~"))] == ["yaml/null"]


def test_a_model_without_a_version_is_refused(findings_for):
    (rule, message), = findings_for(BASE.replace(LINE, ""))
    assert rule == "schema/missing-field" and "'version' is a required property" in message
    assert "MAJOR.MINOR.PATCH" in message and "'language' is the version of the language" in message


def test_the_version_stands_in_the_context_file_only(tmp_path, run_cli):
    (tmp_path / "slices").mkdir()
    (tmp_path / "context.yaml").write_text(rule_fixtures.NO_TL)
    path = tmp_path / "slices" / "ticket-list.yaml"
    path.write_text(rule_fixtures.SLICE_DOC % "help-desk")
    assert run_cli(".", cwd=tmp_path)[0] == 0
    path.write_text(LINE + rule_fixtures.SLICE_DOC % "help-desk")
    code, out, _ = run_cli(".", cwd=tmp_path)
    assert code == 1 and "schema/unknown-field: unknown field: version" in out


def test_the_samples_start_at_the_first_version():
    for sample in ("lending-library", "parcel-locker"):
        assert LINE in (EXAMPLES / sample / "context.yaml").read_text(encoding="utf-8")


def test_the_reference_tells_the_version_of_a_model_from_the_version_of_the_language():
    section = LANGUAGE.split("### The version of a model")[1].split("\n## ")[0]
    for words in ("MAJOR.MINOR.PATCH", "`language`", "`version`", "at least 1", "nine digits", "domain-model-changes.md"):
        assert words in section, words


# How far a version must rise.

def judged(old, new, place="m/context.yaml"):
    before = units({place: old} if isinstance(old, str) else old, base=True)
    after = units({place: new} if isinstance(new, str) else new)
    return versions.judge(before, after, compare(before, after))


def only(old, new):
    (found,) = judged(old, new)
    return found


OPTIONAL = {"type": "text", "optional": True}
BREAKING = {"queries.ListTickets": GONE}
UNDECIDED = {"queries.ListTickets.where": {"ref": "row.is_closed"}}
SAFE = {"events.TicketClosed.fields.reason": OPTIONAL}
NOTHING = {"roles.caller.description": "Calls."}


def changed(edits, old, new):
    document = edited({"version": old})
    return as_text(document), as_text(edited({**edits, "version": new}, document))


# For every rule about versions: what changed, the versions before and after, and what is expected.
FITS = [
    (BREAKING, "1.2.3", "2.0.0", MAJOR), (UNDECIDED, "1.2.3", "2.0.0", MAJOR), (SAFE, "1.2.3", "1.3.0", MINOR), (NOTHING, "1.2.3", "1.2.4", PATCH),
    (NOTHING, "1.2.9", "1.2.10", PATCH), (SAFE, "1.9.0", "1.10.0", MINOR), (BREAKING, "9.0.0", "10.0.0", MAJOR),
    (SAFE, "1.2.3", "2.0.0", MINOR), (NOTHING, "1.2.3", "1.3.0", PATCH), (NOTHING, "1.2.3", "2.0.0", PATCH), (BREAKING, "1.2.3", "4.0.0", MAJOR),
    ({}, "1.2.3", "1.2.4", NONE), ({}, "1.2.3", "3.0.0", NONE), ({}, "1.2.3", "1.2.3", NONE),
    ({**BREAKING, **SAFE, **NOTHING}, "1.0.0", "2.0.0", MAJOR), ({**SAFE, **NOTHING}, "1.0.0", "1.1.0", MINOR),
]
FAILS = [
    ("version/too-small", BREAKING, "1.2.3", "1.2.3", "2.0.0"), ("version/too-small", BREAKING, "1.2.3", "1.2.4", "2.0.0"),
    ("version/too-small", BREAKING, "1.2.3", "1.3.0", "2.0.0"), ("version/too-small", UNDECIDED, "1.2.3", "1.3.0", "2.0.0"),
    ("version/too-small", SAFE, "1.2.3", "1.2.3", "1.3.0"), ("version/too-small", SAFE, "1.2.3", "1.2.4", "1.3.0"),
    ("version/too-small", NOTHING, "1.2.3", "1.2.3", "1.2.4"),
    ("version/went-down", BREAKING, "2.0.0", "1.9.9", "3.0.0"), ("version/went-down", SAFE, "1.10.0", "1.9.0", "1.11.0"),
    ("version/went-down", NOTHING, "1.2.3", "1.2.2", "1.2.4"), ("version/went-down", {}, "1.2.3", "1.2.2", "1.2.3"),
    ("version/not-reset", BREAKING, "1.2.3", "2.2.3", "2.0.0"), ("version/not-reset", BREAKING, "1.2.3", "2.0.1", "2.0.0"),
    ("version/not-reset", SAFE, "1.2.3", "1.3.3", "1.3.0"), ("version/not-reset", NOTHING, "1.2.3", "1.4.1", "1.4.0"), ("version/not-reset", {}, "1.2.3", "3.1.0", "3.0.0"),
]


@pytest.mark.parametrize("edits,old,new,needed", FITS)
def test_a_version_that_rises_enough_fits(edits, old, new, needed):
    found = judged(*changed(edits, old, new))
    if old == new:
        assert found == []
        return
    assert [(one.problem, one.needed, one.base, one.head, one.context) for one in found] == [("", needed, old, new, "help-desk")]


@pytest.mark.parametrize("rule,edits,old,new,instead", FAILS)
def test_a_version_that_does_not_fit_names_its_rule_and_one_that_does(rule, edits, old, new, instead):
    found = only(*changed(edits, old, new))
    assert (found.problem, found.base, found.head) == (rule, old, new)
    assert re.search(r"(^|[^0-9.])%s($|[^0-9.]|\.$)" % re.escape(instead), found.message), found.message


def test_what_is_proposed_always_fits():
    for _, edits, old, _, instead in FAILS:
        assert all(one.problem == "" for one in judged(*changed(edits, old, instead)))


def test_every_rule_about_versions_has_a_fixture_that_fails():
    elsewhere = {"version/new-model", "version/no-bump-counts"}
    assert {fixture[0] for fixture in FAILS} | elsewhere == set(VERSION_RULES)


def test_the_findings_that_need_the_bump_are_its_causes():
    found = only(*changed({**BREAKING, **SAFE, **NOTHING}, "1.0.0", "1.1.0"))
    assert [(cause.rule, cause.path) for cause in found.causes] == [("query/removed", "/queries/ListTickets")]
    found = only(*changed({**SAFE, **NOTHING}, "1.0.0", "1.0.1"))
    assert [cause.rule for cause in found.causes] == ["event/optional-field-added"]


def test_every_rule_needs_a_bump_and_everything_that_is_not_safe_needs_the_largest():
    for name, rule in RULES.items():
        level = LEVELS[name]
        assert (level in (MAJOR, NEVER)) == (rule.verdict in UNSAFE), name
    assert {name for name, level in LEVELS.items() if level == PATCH} == {
        "description/changed", "language/minor-changed", "order/changed", "rule/rewritten", "slice/changed"}
    assert {name for name, level in LEVELS.items() if level == NONE} == {"context/added", "context/empty-removed", "context/moved"}
    assert {name for name, level in LEVELS.items() if level == NEVER} == {"context/removed", "context/duplicated", "head/invalid"}


def test_what_the_tool_does_not_see_needs_no_bump():
    assert judged(BASE, "# a comment\n" + BASE) == []


# New, deleted, renamed and broken models, and models from before the field existed.

def test_a_new_model_starts_at_the_first_version():
    (found,) = judged({}, BASE)
    assert (found.problem, found.base, found.head) == ("", "", "1.0.0")
    (found,) = judged({}, at("2.0.0"))
    assert found.problem == "version/new-model" and "1.0.0" in found.message


def test_a_model_from_before_the_field_existed_counts_as_the_first_version():
    bare = BASE.replace(LINE, "")
    (found,) = judged(bare, BASE)
    assert (found.problem, found.base, found.assumed, found.needed) == ("", "1.0.0", True, NONE)
    gone = as_text(edited(BREAKING))
    assert only(bare, gone).problem == "version/too-small"
    assert only(bare, as_text(edited({**BREAKING, "version": "2.0.0"}))).problem == ""
    # That is for the base alone: a new version without the field is not valid.
    assert only(bare, bare + "# more\n").problem == "version/no-bump-counts"
    assert judged(bare, bare) == []


def test_a_deleted_or_renamed_model_has_no_version_left_to_raise():
    (found,) = judged(at("3.1.0"), {})
    assert (found.problem, found.base, found.head) == ("version/no-bump-counts", "3.1.0", "")
    assert "empty" in found.message
    renamed = {one.context: one.problem for one in judged(BASE, BASE.replace("context: help-desk", "context: front-desk"))}
    assert renamed == {"help-desk": "version/no-bump-counts", "front-desk": ""}


def test_a_model_can_be_retired_by_emptying_it_first():
    empty = 'language: "1.0"\ncontext: help-desk\nversion: "%s"\n'
    assert only(BASE, empty % "1.0.1").problem == "version/too-small"
    assert only(BASE, empty % "2.0.0").problem == ""
    (found,) = judged(empty % "2.0.0", {})
    assert (found.problem, [change.rule for change in compare(units({"m/c.yaml": empty % "2.0.0"}, base=True), [])]) == ("", ["context/empty-removed"])


@pytest.mark.parametrize("version", ["1.0.0", "2.0.0", "99.0.0"])
def test_no_version_settles_a_new_version_that_is_not_valid(version):
    for broken in (at(version) + "extra: 1\n", at(version).replace("roles:\n", "roles: ~\nmore:\n", 1), at(version).replace("rejected: NoteIsEmpty", "rejected: NoteSignedForAnother", 1)):
        found = judged(BASE, broken)
        assert "version/no-bump-counts" in {one.problem for one in found}, broken[-20:]


@pytest.mark.parametrize("version", HOSTILE)
def test_a_hostile_version_is_never_enough_on_either_side(version):
    assert only(BASE, written(version)).problem == "version/no-bump-counts"
    assert only(written(version), at("9.0.0")).problem == "version/no-bump-counts"


def test_a_base_that_is_not_valid_is_settled_by_a_major_bump_when_its_version_can_be_read():
    broken = at("1.4.0") + "extra: 1\n"
    assert only(broken, at("1.5.0")).problem == "version/too-small"
    assert only(broken, at("2.0.0")).problem == ""
    unread = at("1.4.0").replace("roles:\n", "roles: ~\nmore:\n", 1)
    assert {one.context: one.problem for one in judged(unread, at("2.0.0"))}[""] == "version/no-bump-counts"


def test_a_base_that_is_not_valid_cannot_be_deleted_or_renamed_to_escape():
    broken = at("1.4.0") + "extra: 1\n"
    assert only(broken, {}).problem == "version/no-bump-counts"
    renamed = {one.context: one.problem for one in judged(broken, BASE.replace("context: help-desk", "context: front-desk"))}
    assert renamed["help-desk"] == "version/no-bump-counts"


def test_a_model_that_moved_is_the_same_version():
    (found,) = judged({"a/context.yaml": BASE}, {"b/context.yaml": BASE})
    assert (found.problem, found.needed, found.base, found.head) == ("", NONE, "1.0.0", "1.0.0")
    (found,) = judged({"a/context.yaml": BASE}, {"b/context.yaml": as_text(edited(BREAKING))})
    assert found.problem == "version/too-small"


def test_two_models_with_one_context_cannot_share_a_bump():
    two = {"a/context.yaml": at("1.4.0"), "b/context.yaml": at("3.0.0")}
    assert only(at("1.4.0"), {"a/context.yaml": at("2.0.0"), "b/context.yaml": at("2.0.0")}).problem == "version/no-bump-counts"
    # Where only the base has two, the one that stays rises above both.
    assert only(two, {"a/context.yaml": at("2.0.0")}).problem == "version/went-down"
    assert only(two, {"a/context.yaml": at("4.0.0")}).problem == ""


def test_a_broken_copy_that_did_not_change_hides_no_missing_bump():
    for version in ("v1", "1.0.0", "9.0.0"):
        for place in ("a/context.yaml", "z/context.yaml"):
            copy = {place: at(version) + "extra: 1\n"}
            (found,) = judged({"m/context.yaml": BASE, **copy}, {"m/context.yaml": as_text(edited(BREAKING)), **copy})
            assert (found.problem, found.base, found.head) == ("version/too-small", "1.0.0", "1.0.0")


def test_a_break_that_reaches_stored_events_says_that_no_bump_mends_them():
    stored = only(*changed({"events.TicketClosed.fields.tags": {"type": "text", "list": True}}, "1.0.0", "2.0.0"))
    assert stored.problem == "" and [change.rule for change in stored.stored_events] == ["event/list-field-added"]
    assert only(*changed(BREAKING, "1.0.0", "2.0.0")).stored_events == []


def test_the_reference_holds_the_table_of_version_rules():
    section = REFERENCE.split("## Every version rule")[1].split("\n## ")[0]
    assert "\n".join(re.findall(r"^\|.*$", section, flags=re.M)) + "\n" == report.version_rule_table()
