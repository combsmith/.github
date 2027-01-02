"""What is written about the explorer agrees with the explorer, and CI runs its browser tests."""

import re

import pytest
import yaml
from conftest import REPO

REFERENCE = (REPO / "standards" / "domain-model-language.md").read_text(encoding="utf-8")
RECORD = (REPO / "docs" / "initiatives" / "domain-model-explorer-adr.md").read_text(encoding="utf-8")
WORKFLOW = (REPO / ".github" / "workflows" / "domain-model-tests.yml").read_text(encoding="utf-8")
SCRIPT = (REPO / "scripts" / "domain_model" / "explorer" / "page" / "explorer.js").read_text(encoding="utf-8")


def _section() -> str:
    return REFERENCE.split("## Exploring a model")[1].split("\n## ")[0]


def test_the_reference_gives_the_one_command() -> None:
    assert "python3 scripts/explore-domain-model.py --open PATH" in _section()
    assert (REPO / "scripts" / "explore-domain-model.py").exists()


def test_the_reference_and_the_record_say_where_the_diagram_stops() -> None:
    most = re.search(r"const MOST_STATES = (\d+);", SCRIPT).group(1)
    assert "more than %s states" % most in _section() and "more than %s states" % most in RECORD


@pytest.mark.parametrize("path", ["scripts/explore-domain-model.py", "scripts/domain-model-browser-requirements.txt", "test/domain-model-browser/**",
                                  "docs/initiatives/domain-model-explorer-adr.md"])
def test_the_workflow_runs_for_everything_the_explorer_is_made_of(path: str) -> None:
    assert WORKFLOW.count("- '%s'" % path) == 2, path


def test_the_browser_tests_run_in_ci_with_the_runners_own_browser() -> None:
    steps = "\n".join(step.get("run", "") for step in yaml.safe_load(WORKFLOW)["jobs"]["browser"]["steps"])
    assert "python3 -m pytest test/domain-model-browser" in steps
    assert "playwright install" not in steps and "continue-on-error" not in WORKFLOW
