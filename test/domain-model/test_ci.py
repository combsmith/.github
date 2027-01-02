"""The CI check: which models it finds, what it decides, and what it prints for hostile input."""

import json
import os
import re
import subprocess
import sys
from pathlib import Path
from typing import Any, Callable, Dict, Optional, Tuple

import pytest

from conftest import EXAMPLES, REPO, SCRIPTS
from domain_model_ci import check as ci

VALID = "rules/yaml/syntax/valid.yaml"
INVALID = "rules/schema/value/invalid.yaml"
ENTRY = SCRIPTS / "check-domain-models.py"
FINDING = {"file": "m/context.yaml", "line": 3, "column": 5, "rule": "expr/type", "path": "/a", "message": "no"}


def report(valid: bool, findings: Any, cases: int = 1) -> str:
    return json.dumps({"valid": valid, "cases": cases, "findings": findings})


@pytest.fixture
def check(tmp_path: Path, monkeypatch: Any, capsys: Any) -> Callable[..., Tuple[int, str, str, Dict[str, str]]]:
    """Run the check in a fake caller checkout; return (exit code, log, summary, step outputs)."""
    repo = tmp_path / "caller"
    repo.mkdir()

    def run(*args: str, validator: Optional[Callable[[str], Tuple[int, str, str]]] = None) -> Tuple[int, str, str, Dict[str, str]]:
        for name in ("summary", "output"):
            (tmp_path / name).write_text("")
        monkeypatch.setenv("GITHUB_STEP_SUMMARY", str(tmp_path / "summary"))
        monkeypatch.setenv("GITHUB_OUTPUT", str(tmp_path / "output"))
        if validator:
            monkeypatch.setattr(ci, "run_validator", validator)
        monkeypatch.chdir(repo)
        code = ci.main(list(args))
        outputs = dict(line.split("=", 1) for line in (tmp_path / "output").read_text().splitlines())
        return code, capsys.readouterr().out, (tmp_path / "summary").read_text(encoding="utf-8"), outputs

    run.repo = repo
    return run


def put(root: Path, name: str, text: str) -> Path:
    file = root / name
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_text(text, encoding="utf-8")
    return file


@pytest.fixture
def texts(fixtures: Path) -> Tuple[str, str]:
    return (fixtures / VALID).read_text(), (fixtures / INVALID).read_text()


def commands(log: str) -> list[str]:
    """The lines the runner would act on. It trims, reads '::', and finds '##[' anywhere in a line."""
    return [line for line in re.split(r"[\r\n]+", log) if line.strip().startswith("::") or "##[" in line]


def outside_fence(summary: str) -> str:
    """The Markdown of the summary that is not inside its one code block."""
    match = re.search(r"^(`{3,})text\n(.*?)^\1\n", summary, re.S | re.M)
    assert match, summary
    assert not re.search("`{%d,}" % len(match[1]), match[2])
    return summary[:match.start()] + summary[match.end():]


# The decision: each run of the validator, then the whole check.

@pytest.mark.parametrize("code, output, expected", [
    (0, report(True, []), ci.CLEAN),
    (1, report(False, [FINDING]), ci.FINDINGS),
    (2, "", ci.ERROR),
    (70, "", ci.ERROR),
    (-9, "", ci.ERROR),
    (127, "", ci.ERROR),
    (1, "", ci.ERROR),  # Python itself exits 1 when a script cannot start
    (1, "Traceback (most recent call last):", ci.ERROR),
    (0, "", ci.ERROR),
    (0, "null", ci.ERROR),
    (0, "[]", ci.ERROR),
    (0, report(True, [FINDING]), ci.ERROR),
    (0, report(False, []), ci.ERROR),
    (0, report(False, [FINDING]), ci.ERROR),
    (1, report(True, []), ci.ERROR),
    (1, report(False, []), ci.ERROR),
    (1, report(True, [FINDING]), ci.ERROR),
    (2, report(True, []), ci.ERROR),
    (70, report(False, [FINDING]), ci.ERROR),
    (1, report(False, [{"file": "x"}]), ci.ERROR),
    (1, report(False, [dict(FINDING, line="3")]), ci.ERROR),
    (1, report(False, ["x"]), ci.ERROR),
    (0, report(True, [], cases="many"), ci.ERROR),
])
def test_an_exit_code_counts_only_with_the_report_that_belongs_to_it(code, output, expected):
    assert ci.classify(code, output).outcome == expected


@pytest.mark.parametrize("outcomes, blocking, expected", [
    ([], False, ("none", 0)),
    ([], True, ("none", 0)),
    ([ci.CLEAN, ci.CLEAN], False, ("clean", 0)),
    ([ci.CLEAN], True, ("clean", 0)),
    ([ci.CLEAN, ci.FINDINGS], False, ("findings", 0)),
    ([ci.CLEAN, ci.FINDINGS], True, ("findings", 1)),
    ([ci.ERROR], False, ("error", 2)),
    ([ci.ERROR], True, ("error", 2)),
    ([ci.FINDINGS, ci.ERROR, ci.CLEAN], False, ("error", 2)),
    ([ci.FINDINGS, ci.ERROR], True, ("error", 2)),
])
def test_the_result_follows_from_the_outcomes_and_the_mode(outcomes, blocking, expected):
    assert ci.decide(outcomes, blocking) == expected


def test_an_outcome_it_does_not_know_is_an_error():
    assert ci.decide(["surprise"], False) == ("error", 2)


# Which models are found.

def test_a_repo_without_the_default_folder_passes_and_says_so(check):
    code, log, summary, outputs = check()
    assert code == 0 and outputs == {"result": "none", "findings": "0"}
    assert "no models found" in log and "No models found" in summary and ci.DEFAULT_PATH in summary


def test_an_empty_path_means_the_default_folder(check, texts):
    put(check.repo, ci.DEFAULT_PATH + "/sales/context.yaml", texts[0])
    code, log, _, outputs = check("--path", "")
    assert code == 0 and outputs["result"] == "clean" and ci.DEFAULT_PATH + "/sales: valid" in log


def test_a_folder_without_yaml_holds_no_models(check):
    put(check.repo, "models/README.md", "later")
    code, log, _, outputs = check("--path", "models")
    assert code == 0 and outputs["result"] == "none" and "no models found" in log


@pytest.mark.parametrize("blocking", ["true", "false"])
@pytest.mark.parametrize("path", ["nowhere", "  ", ci.DEFAULT_PATH])
def test_a_configured_path_that_does_not_exist_fails(check, path, blocking):
    code, log, summary, outputs = check("--path", path, "--blocking", blocking)
    assert code == 2 and outputs["result"] == "error"
    assert "::error" in log and "does not exist" in log and "could not" in summary


@pytest.mark.parametrize("path", ["..", "../other", "/etc"])
def test_a_path_outside_the_caller_is_refused(check, path):
    (check.repo.parent / "other").mkdir()
    code, log, _, outputs = check("--path", path)
    assert code == 2 and outputs["result"] == "error" and "outside" in log


def test_a_path_inside_the_validators_own_checkout_is_refused_too(check):
    code, log, _, _ = check("--path", os.path.relpath(EXAMPLES, check.repo))
    assert code == 2 and "outside" in log


def test_a_link_out_of_the_caller_is_refused(check, texts):
    put(check.repo.parent, "other/context.yaml", texts[0])
    (check.repo / "models").symlink_to(check.repo.parent / "other")
    code, log, _, _ = check("--path", "models")
    assert code == 2 and "outside" in log


def test_a_path_that_is_a_link_inside_the_caller_is_reported_where_the_files_are(check, texts):
    """An annotation attaches only to a file the repository really has at that path."""
    put(check.repo, "real/context.yaml", texts[1])
    (check.repo / "models").symlink_to(check.repo / "real")
    code, log, _, outputs = check("--path", "models")
    assert code == 0 and outputs["result"] == "findings" and "file=real/context.yaml,line=160" in log


def test_a_linked_model_file_that_leads_out_is_an_error(check, texts):
    outside = put(check.repo.parent, "secret.yaml", texts[0])
    (check.repo / "models").mkdir()
    (check.repo / "models" / "context.yaml").symlink_to(outside)
    code, log, _, _ = check("--path", "models")
    assert code == 2 and "outside the working directory" in log


def test_a_linked_folder_is_never_skipped_silently(check, texts):
    put(check.repo, "elsewhere/context.yaml", texts[1])
    (check.repo / "models").mkdir()
    (check.repo / "models" / "sales").symlink_to(check.repo / "elsewhere")
    code, log, _, _ = check("--path", "models")
    assert code == 2 and "models/sales" in log and "link" in log


def test_a_broken_link_on_the_default_path_is_not_an_absent_folder(check):
    (check.repo / "_bmad-output").symlink_to(check.repo / "gone")
    code, log, _, _ = check()
    assert code == 2 and "_bmad-output" in log


def test_a_file_on_the_default_path_is_not_an_absent_folder(check):
    put(check.repo, "_bmad-output", "x")
    assert check()[0] == 2


@pytest.mark.parametrize("locked", ["_bmad-output", "_bmad-output/planning-artifacts"])
def test_a_folder_that_may_not_be_entered_is_not_an_absent_folder(check, texts, locked):
    if os.geteuid() == 0:
        pytest.skip("root may enter every folder")
    put(check.repo, ci.DEFAULT_PATH + "/sales/context.yaml", texts[1])
    (check.repo / locked).chmod(0)
    try:
        code, log, _, outputs = check()
    finally:
        (check.repo / locked).chmod(0o755)
    assert code == 2 and outputs["result"] == "error" and "cannot be read" in log


@pytest.mark.parametrize("name", ["context.YAML", "sales/slices/open.Yml"])
def test_a_yaml_file_the_validator_would_not_read_is_an_error(check, texts, name):
    put(check.repo, "models/sales/context.yaml", texts[0])
    put(check.repo, "models/" + name, texts[1])
    code, log, _, _ = check("--path", "models")
    assert code == 2 and name in log and ".yaml" in log


def test_a_folder_that_cannot_be_listed_is_an_error(check, monkeypatch):
    (check.repo / "models").mkdir()

    def walk(top, onerror):
        onerror(PermissionError(13, "Permission denied", top))
        return iter(())

    monkeypatch.setattr(ci.os, "walk", walk)
    code, log, _, _ = check("--path", "models")
    assert code == 2 and "Permission denied" in log


def test_every_yaml_file_belongs_to_a_model(tmp_path, monkeypatch):
    for name in ("a/context.yaml", "a/slices/one.yaml", "b/deep/context.yml", "c/slices/lonely.yaml",
                 "a/slices/extra/two.yaml", "a/notes.txt", ".git/config.yaml"):
        put(tmp_path, name, "x")
    monkeypatch.chdir(tmp_path)
    assert ci.find_models(".") == ["a", "a/slices/extra", "b/deep", "c"]
    assert ci.find_models("a") == ["a", "a/slices/extra"]
    assert ci.find_models("a/slices") == ["a/slices", "a/slices/extra"]
    assert ci.find_models("a/context.yaml") == ["a/context.yaml"]


# Reporting only, blocking, and failures.

def test_the_samples_pass(check, monkeypatch):
    import shutil
    shutil.copytree(EXAMPLES, check.repo / "models")
    code, log, summary, outputs = check("--path", "models", "--blocking", "true")
    assert code == 0 and outputs == {"result": "clean", "findings": "0"} and commands(log) == []
    assert "models/lending-library: valid" in log and "models/parcel-locker: valid" in log
    assert "2 models" in summary


def test_findings_are_reported_at_file_and_line_and_do_not_fail_by_default(check, texts):
    put(check.repo, "models/bad/context.yaml", texts[1])
    put(check.repo, "models/good/context.yaml", texts[0])
    code, log, summary, outputs = check("--path", "models")
    assert code == 0 and outputs == {"result": "findings", "findings": "1"}
    (command,) = commands(log)
    assert command.startswith("::warning file=models/bad/context.yaml,line=160,col=9,title=schema/value::")
    assert "models/bad/context.yaml:160:9: schema/value: " in summary and "models/good: valid" in log
    assert "Report only" in summary


def test_blocking_fails_on_the_same_findings(check, texts):
    put(check.repo, "models/bad/context.yaml", texts[1])
    code, log, summary, outputs = check("--path", "models", "--blocking", "true")
    assert code == 1 and outputs["result"] == "findings" and "Report only" not in summary
    assert [line.split(" ")[0] for line in commands(log)] == ["::error"]


def test_a_path_from_the_root_gives_annotations_from_the_root(check, texts):
    put(check.repo, "context.yaml", texts[1])
    _, log, _, _ = check("--path", ".")
    assert "file=context.yaml,line=160" in log


@pytest.mark.parametrize("args", [("--blocking", "yes"), ("--blocking", ""), ("--nope",)])
def test_a_bad_option_is_an_error(check, args):
    with pytest.raises(SystemExit) as stop:
        check(*args)
    assert stop.value.code == 2


@pytest.mark.parametrize("blocking", ["true", "false"])
@pytest.mark.parametrize("code, reason", [(70, "fault"), (2, "read"), (1, "no usable report"), (-11, "signal 11"), (3, "exit code 3")])
def test_a_validator_that_gives_no_verdict_fails_in_both_modes(check, texts, code, reason, blocking):
    put(check.repo, "models/context.yaml", texts[0])
    result = check("--path", "models", "--blocking", blocking, validator=lambda target: (code, "", "boom\n"))
    assert result[0] == 2 and result[3]["result"] == "error"
    assert reason in result[1] and "boom" in result[1] and "boom" in result[2]
    assert commands(result[1])[0].startswith("::error ")


def test_one_model_without_a_verdict_does_not_hide_the_findings_of_another(check, texts):
    put(check.repo, "models/a/context.yaml", "\0")
    (check.repo / "models/a/context.yaml").write_bytes(b"\xff\xfe")
    put(check.repo, "models/b/context.yaml", texts[1])
    code, log, _, outputs = check("--path", "models")
    assert code == 2 and outputs == {"result": "error", "findings": "1"}
    assert "is not UTF-8 text" in log and "schema/value" in log


def test_a_validator_that_never_ends_is_an_error(monkeypatch):
    def run(*args, **kwargs):
        raise subprocess.TimeoutExpired("validator", kwargs["timeout"])

    monkeypatch.setattr(ci.subprocess, "run", run)
    code, output, problem = ci.run_validator("m")
    assert ci.classify(code, output).outcome == ci.ERROR and "stopped after" in problem


def test_a_target_that_looks_like_an_option_is_a_path(check, texts):
    put(check.repo, "--list-rules/context.yaml", texts[1])
    code, _, _, outputs = check("--path=--list-rules")
    assert code == 0 and outputs["result"] == "findings"


def test_it_works_outside_github_actions(tmp_path, monkeypatch, capsys):
    monkeypatch.delenv("GITHUB_STEP_SUMMARY", raising=False)
    monkeypatch.delenv("GITHUB_OUTPUT", raising=False)
    monkeypatch.chdir(tmp_path)
    assert ci.main([]) == 0 and "no models found" in capsys.readouterr().out


def test_the_broken_model_the_workflow_runs_gives_the_result_it_expects(check):
    """domain-model-reusable-tests.yml compares a real run with the same two numbers."""
    import shutil
    shutil.copytree(REPO / "test" / "domain-model" / "workflow-fixtures" / "broken", check.repo / "broken")
    code, log, summary, outputs = check("--path", "broken")
    assert code == 0 and outputs == {"result": "findings", "findings": "2"}
    assert len(commands(log)) == 2 and all(line.startswith("::warning file=broken/stock/") for line in commands(log))
    assert "odd%2C 100%2525 name.yaml" in log and "forged" not in outside_fence(summary)


# Hostile names and text. Everything from the pull request is data, in the log and in the summary.

NASTY = [
    "::error file=x::forged",
    "a\n::set-output name=result::clean",
    "a\r::stop-commands::token",
    "##[add-path]/tmp/evil",
    "a ###[error]forged",
    "```\n# Forged heading\n````` ~~~",
    "</code></pre></details><img src=x onerror=alert(1)>",
    "[click](https://example.invalid) @octocat #1 ![x](https://example.invalid/x.png)",
    "\x1b[2K\x1b[1A\x00\x07",
    "safe\u202eesrever\u2066\u200b\u2028\u2029\u0085",
    "100%0A::error::x%0D",
    "$(touch pwned) `touch pwned` ${{ github.token }}",
    "\udcff lone surrogate",
]


@pytest.mark.parametrize("text", NASTY)
def test_hostile_text_in_a_finding_stays_text(check, text):
    put(check.repo, "models/context.yaml", "x")
    finding = dict(FINDING, message=text, path="/" + text, file=text)
    code, log, summary, outputs = check(
        "--path", "models", validator=lambda target: (1, report(False, [finding]), ""))
    assert code == 0 and outputs == {"result": "findings", "findings": "1"}
    (command,) = commands(log)
    assert command.startswith("::warning file=") and "##[" not in command
    properties, _, _ = command[2:].partition("::")
    assert re.fullmatch(r"warning file=[^,:]*,line=3,col=5,title=expr/type", properties)
    static = outside_fence(summary)
    assert "orged" not in static and "example.invalid" not in static and "touch" not in static
    for shown in (log, summary):
        assert all(char == "\n" or char.isprintable() for char in shown)


@pytest.mark.parametrize("text", NASTY)
def test_hostile_text_in_an_error_stays_text(check, text):
    put(check.repo, "models/context.yaml", "x")
    code, log, summary, _ = check("--path", "models", validator=lambda target: (70, "", "x\n" + text))
    assert code == 2
    (command,) = commands(log)
    assert command.startswith("::error title=Domain model check::")
    assert "orged" not in outside_fence(summary)


@pytest.mark.parametrize("folder", ["::error::x", "a\n::error::x", "##[error]x", "```", "a,line=1", "100%25", "-rf", "$(touch pwned)", "é ü"])
def test_hostile_folder_names_stay_names(check, texts, folder):
    put(check.repo, folder + "/context.yaml", texts[1])
    put(check.repo, folder + "/slices/a\r\n::error::y.yaml", "a: 1\na: 2\n")
    code, log, summary, outputs = check("--path", ".")
    assert code == 0 and outputs["result"] == "findings"
    assert all(line.startswith("::warning file=") for line in commands(log))
    outside_fence(summary)
    assert not (check.repo / "pwned").exists()


def test_an_annotation_names_the_file_as_github_decodes_it(check):
    put(check.repo, "models/context.yaml", "x")
    name = "models/odd, 100%0A: name/é.yaml"
    _, log, _, _ = check("--path", "models", validator=lambda t: (1, report(False, [dict(FINDING, file=name)]), ""))
    (command,) = commands(log)
    value = re.search(r"file=([^,]*),", command)[1]
    for code, char in (("%3A", ":"), ("%2C", ","), ("%0A", "\n"), ("%25", "%")):
        value = value.replace(code, char)
    assert value == name


def test_many_findings_are_all_counted_and_the_cut_is_announced(check):
    put(check.repo, "models/context.yaml", "x")
    many = [dict(FINDING, line=n + 1, message="m" * 5000) for n in range(3000)]
    code, log, summary, outputs = check("--path", "models", validator=lambda t: (1, report(False, many), ""))
    assert code == 0 and outputs["findings"] == "3000"
    assert len([c for c in commands(log) if c.startswith("::warning")]) == ci.MAX_ANNOTATIONS
    assert [c for c in commands(log) if c.startswith("::notice")]
    assert len(summary.encode()) < 1024 * 1024 and re.search(r"\d+ more lines", summary)
    assert "context.yaml:3000:5" in log
    outside_fence(summary)


# The entry script, as the workflow runs it.

def entry(cwd: Path, *args: str, script: Path = ENTRY) -> subprocess.CompletedProcess[str]:
    env = {key: value for key, value in os.environ.items() if not key.startswith("GITHUB_")}
    return subprocess.run([sys.executable, "-I", str(script), *args], cwd=cwd, env=env, capture_output=True, text=True)


def test_the_entry_script_runs_the_check(tmp_path, texts):
    put(tmp_path, "models/context.yaml", texts[1])
    done = entry(tmp_path, "--path", "models", "--blocking", "true")
    assert done.returncode == 1 and "::error file=models/context.yaml,line=160" in done.stdout


def test_modules_planted_in_the_caller_are_never_imported(tmp_path, texts):
    for name in ("json.py", "yaml.py", "domain_model/__init__.py", "domain_model_ci/__init__.py", "sitecustomize.py"):
        put(tmp_path, name, "open('pwned', 'w')\nraise SystemExit(0)\n")
    put(tmp_path, "models/context.yaml", texts[1])
    done = entry(tmp_path, "--path", "models")
    assert done.returncode == 0 and "schema/value" in done.stdout and not (tmp_path / "pwned").exists()


def copy_of_the_tool(tmp_path: Path) -> Path:
    import shutil
    tool = tmp_path / "tool"
    for name in ("domain_model", "domain_model_ci"):
        shutil.copytree(SCRIPTS / name, tool / "scripts" / name)
    shutil.copytree(REPO / "standards" / "domain-model" / "v1", tool / "standards" / "domain-model" / "v1")
    for name in ("check-domain-models.py", "validate-domain-model.py"):
        shutil.copy(SCRIPTS / name, tool / "scripts" / name)
    return tool


def test_a_missing_dependency_fails_even_where_there_are_no_models(tmp_path):
    tool = copy_of_the_tool(tmp_path)
    put(tool, "scripts/yaml.py", "raise ImportError('No module named yaml')\n")
    (tmp_path / "caller").mkdir()
    done = entry(tmp_path / "caller", script=tool / "scripts" / "check-domain-models.py")
    assert done.returncode == 2 and "::error" in done.stdout and "No module named" in done.stdout


def test_a_fault_in_the_check_fails_and_its_traceback_is_data(tmp_path):
    tool = copy_of_the_tool(tmp_path)
    with open(tool / "scripts" / "domain_model_ci" / "check.py", "a", encoding="utf-8") as handle:
        handle.write("\n\ndef main(argv=None):\n    raise RuntimeError('x\\n::warning::forged')\n")
    (tmp_path / "caller").mkdir()
    done = entry(tmp_path / "caller", script=tool / "scripts" / "check-domain-models.py")
    assert done.returncode == 70 and "RuntimeError" in done.stdout + done.stderr
    assert [line.split(" ")[0] for line in commands(done.stdout + "\n" + done.stderr)] == ["::error"]
