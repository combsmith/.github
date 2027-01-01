"""The language reference agrees with the validator."""

import json
import re

from conftest import REPO, SCHEMA
from domain_model import strict_yaml
from domain_model.findings import RULES, Report

REFERENCE = (REPO / "standards" / "domain-model-language.md").read_text(encoding="utf-8")
RECORD = (REPO / "docs" / "initiatives" / "domain-model-language-adr.md").read_text(encoding="utf-8")


def test_the_reference_lists_every_rule_with_the_validators_own_words():
    section = REFERENCE.split("## What is checked")[1].split("## What is not checked")[0]
    rows = dict(re.findall(r"^\| `([a-z-]+/[a-z-]+)` \| (.+) \|$", section, flags=re.M))
    assert rows == RULES


def test_every_yaml_example_in_the_reference_is_strict_yaml():
    blocks = re.findall(r"```yaml\n(.*?)```", REFERENCE, flags=re.S)
    assert len(blocks) >= 8
    for block in blocks:
        report = Report()
        assert strict_yaml.load(block, "example", report) is not None, report.findings()


def test_the_reference_documents_every_operator_and_type():
    schema = json.loads(SCHEMA.read_text())
    table = REFERENCE.split("## Rules")[1].split("## Aggregates")[0]
    for operator in schema["$defs"]["expression"]["properties"]:
        assert "`%s`" % operator in table or "{ %s:" % operator in table, operator
    types = REFERENCE.split("## Types")[1].split("## Rules")[0]
    for name in ("bool", "int", "decimal", "text", "date", "instant", "id"):
        assert "| `%s` |" % name in types


def test_the_reference_and_the_record_say_what_is_not_proved():
    assert "## What is not checked" in REFERENCE
    assert "not on every reachable state" in REFERENCE
    assert "does not prove that invariants hold in every reachable state" in RECORD


def test_the_record_names_the_licence_of_each_source_it_draws_on():
    table = RECORD.split("## Prior art")[1].split("## Consequences")[0]
    rows = [line for line in table.splitlines() if line.startswith("| [")]
    assert len(rows) >= 10
    for row in rows:
        assert re.search(r"Apache-2\.0|MIT|W3C|OMG", row.split("|")[-2]), row


def test_the_reference_says_who_may_issue_a_command_and_what_it_leaves_out():
    assert "## Who may issue a command" in REFERENCE
    limits = REFERENCE.split("## What is not checked")[1]
    assert "Who may read is not modelled" in limits
    assert "No authentication" in limits


def test_the_reference_says_that_every_event_lists_its_changes():
    events = REFERENCE.split("## Events and commands")[1].split("## Read models")[0]
    assert "`changes` is required on every event" in events


def test_the_record_dates_the_decision_on_issuers():
    assert "## Decided by the Maintainer on 2027-01-01" in RECORD


def test_the_workflow_runs_when_a_document_these_tests_read_changes():
    workflow = (REPO / ".github" / "workflows" / "domain-model-tests.yml").read_text(encoding="utf-8")
    for path in ("standards/domain-model-language.md", "docs/initiatives/domain-model-language-adr.md"):
        assert workflow.count("- '%s'" % path) == 2, path


def test_the_reference_says_how_a_repeat_is_handled_and_what_is_not_shown():
    assert "## When a command is sent twice" in REFERENCE
    assert "idempotency are outside the language" not in REFERENCE
    limits = REFERENCE.split("## What is not checked")[1]
    assert "`by: key` is not shown at all" in limits
    assert "Command ids are not in the model" in limits
    assert "Every command says how it handles a repeat" in RECORD


def test_the_reference_says_what_the_search_for_a_late_repeat_finds_and_that_it_proves_nothing():
    from domain_model import cases

    twice = REFERENCE.split("## When a command is sent twice")[1].split("## Read models")[0]
    assert "### A repeat that arrives late" in twice and "`case/late-repeat`" in twice
    assert "right only when no later command can make the repeat act again. Otherwise use `by: key`" in twice
    bounds = "at most %d later commands deep and looks at no more than %d" % (cases.LATE_STEPS, cases.LATE_STATES)
    assert bounds in twice
    limits = REFERENCE.split("## What is not checked")[1]
    assert "A late repeat is looked for only where the cases lead. Passing is not proof." in limits
    assert "It does not run a repeat that arrives later" not in REFERENCE
    assert "`case/late-repeat`" in RECORD and "A bounded search, not a proof" in RECORD
    assert "Whether a repeat should also be run later" not in RECORD


def test_the_example_of_a_command_safe_by_nature_is_one_the_full_sample_declares():
    sample = (REPO / "standards" / "domain-model" / "examples" / "lending-library" / "context.yaml").read_text(encoding="utf-8")
    twice = REFERENCE.split("## When a command is sent twice")[1].split("## Read models")[0]
    by_nature = re.findall(r"^  (\w+):\n(?:    .*\n)*?    repeat: \{ by: nature \}", sample, flags=re.M)
    assert by_nature and all("  %s:\n" % name in twice for name in by_nature)
    assert re.search(r"  ShelveEdition:\n(?:    .*\n)*?    repeat: \{ by: key \}", sample)
