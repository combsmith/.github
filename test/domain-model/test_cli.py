"""The command line: exit codes, output formats and what counts as a model."""

import json
import subprocess
import sys

from conftest import EXAMPLES, VALIDATOR
from domain_model.findings import RULES

VALID = "rules/yaml/syntax/valid.yaml"
INVALID = "rules/schema/value/invalid.yaml"


def test_exit_0_for_a_valid_model(run_cli):
    assert run_cli(VALID) == (0, "valid: cases run: 12\n", "")


def test_exit_1_for_an_invalid_model_and_every_problem_is_printed(run_cli):
    code, out, err = run_cli(INVALID)
    assert code == 1 and err == ""
    assert out.splitlines()[-1] == "invalid: problems found: 1"
    assert out.startswith(INVALID + ":161:9: schema/value: ")


def test_one_invalid_model_fails_the_run_and_the_others_are_still_checked(run_cli):
    code, out, _ = run_cli(VALID, INVALID, "rules/yaml/float/invalid.yaml")
    assert code == 1
    assert "schema/value" in out and "yaml/float" in out and out.endswith("invalid: problems found: 2\n")


def test_exit_2_without_a_path(run_cli):
    code, out, err = run_cli()
    assert (code, out) == (2, "") and "usage" in err


def test_exit_2_for_an_unknown_option(run_cli):
    code, out, err = run_cli("--fix", VALID)
    assert (code, out) == (2, "") and "--fix" in err


def test_help_exits_0(run_cli):
    code, out, _ = run_cli("--help")
    assert code == 0 and "Exit 2" in out


def test_exit_2_for_a_missing_path(run_cli):
    assert run_cli("nowhere/model.yaml") == (2, "", "error: nowhere/model.yaml: no such file or directory\n")


def test_exit_2_for_a_path_through_a_regular_file(run_cli, tmp_path):
    (tmp_path / "model.yaml").write_text("context: a\n")
    code, out, err = run_cli("model.yaml/inner.yaml", cwd=tmp_path)
    assert (code, out) == (2, "") and err.startswith("error: model.yaml/inner.yaml: cannot be read")


def test_exit_2_for_a_folder_that_cannot_be_listed(run_cli, tmp_path):
    folder = tmp_path / "model"
    folder.mkdir()
    (folder / "context.yaml").write_text("context: a\n")
    folder.chmod(0)
    try:
        code, out, err = run_cli("model", cwd=tmp_path)
    finally:
        folder.chmod(0o700)
    assert (code, out) == (2, "") and err.startswith("error: model: cannot be read")


def test_exit_2_for_a_folder_with_no_model(run_cli, tmp_path):
    assert run_cli(".", cwd=tmp_path) == (2, "", "error: .: no .yaml files found\n")


def test_exit_2_for_a_path_outside_the_working_directory(run_cli, tmp_path):
    (tmp_path / "inside").mkdir()
    (tmp_path / "model.yaml").write_text("language: \"1.0\"\n")
    outside = "error: ../model.yaml: is outside the working directory\n"
    assert run_cli("../model.yaml", cwd=tmp_path / "inside") == (2, "", outside)
    absolute = str(tmp_path / "model.yaml")
    assert run_cli(absolute, cwd=tmp_path / "inside") == (2, "", "error: %s: is outside the working directory\n" % absolute)


def test_exit_2_for_a_link_that_leads_out_of_the_working_directory(run_cli, tmp_path):
    (tmp_path / "inside").mkdir()
    (tmp_path / "model.yaml").write_text("language: \"1.0\"\n")
    (tmp_path / "inside" / "link.yaml").symlink_to(tmp_path / "model.yaml")
    (tmp_path / "inside" / "linked").symlink_to(tmp_path)
    assert run_cli("link.yaml", cwd=tmp_path / "inside") == (2, "", "error: link.yaml: is outside the working directory\n")
    assert run_cli("linked", cwd=tmp_path / "inside") == (2, "", "error: linked: is outside the working directory\n")
    assert run_cli(".", cwd=tmp_path / "inside") == (2, "", "error: ./link.yaml: is outside the working directory\n")


def test_an_absolute_path_inside_the_working_directory_is_read(run_cli, fixtures):
    code, out, err = run_cli(str(fixtures / "rules" / "yaml" / "syntax" / "valid.yaml"))
    assert (code, err) == (0, "") and out.startswith("valid: ")


def test_exit_2_for_a_file_that_is_not_utf8(run_cli, tmp_path):
    (tmp_path / "model.yaml").write_bytes(b"context: caf\xe9\n")
    assert run_cli("model.yaml", cwd=tmp_path) == (2, "", "error: model.yaml: is not UTF-8 text\n")


def test_exit_2_for_a_file_that_cannot_be_read(run_cli, tmp_path):
    path = tmp_path / "model.yaml"
    path.write_text("context: a\n")
    path.chmod(0)
    try:
        code, out, err = run_cli("model.yaml", cwd=tmp_path)
    finally:
        path.chmod(0o600)
    assert (code, out) == (2, "") and err.startswith("error: model.yaml: cannot be read")


def test_an_unreadable_path_stops_the_run_before_any_verdict(run_cli):
    code, out, _ = run_cli(VALID, "nowhere.yaml")
    assert (code, out) == (2, "")


def test_a_folder_is_one_model_made_of_a_context_and_its_slices(run_cli):
    assert run_cli("rules/model/slice-context/valid") == (0, "valid: cases run: 12\n", "")


def test_a_slice_document_alone_is_not_a_model(run_cli):
    code, out, _ = run_cli("rules/model/slice-context/valid/slices/ticket-list.yaml")
    assert code == 1 and "model/context-count" in out and "holds 0 context documents" in out


def test_a_slice_in_two_files_is_a_duplicate(run_cli, tmp_path, fixtures):
    source = fixtures / "rules" / "model" / "slice-context" / "valid"
    (tmp_path / "slices").mkdir()
    (tmp_path / "context.yaml").write_text((source / "context.yaml").read_text())
    for name in ("a.yaml", "b.yml"):
        (tmp_path / "slices" / name).write_text((source / "slices" / "ticket-list.yaml").read_text())
    code, out, _ = run_cli(".", cwd=tmp_path)
    assert code == 1
    assert "slices/b.yml:3:1: name/duplicate: slice 'ticket-list' is already declared in ./slices/a.yaml" in out


def test_json_output_is_complete_and_sorted(run_cli):
    code, out, _ = run_cli("--format", "json", "rules/yaml/alias/invalid.yaml")
    payload = json.loads(out)
    assert code == 1 and payload["valid"] is False and payload["cases"] == 0
    assert [f["rule"] for f in payload["findings"]] == ["yaml/anchor", "yaml/alias"]
    assert sorted(payload["findings"][0]) == ["column", "file", "line", "message", "path", "rule"]
    assert out == json.dumps(payload, indent=2, sort_keys=True) + "\n"


def test_json_output_for_a_valid_model(run_cli):
    code, out, _ = run_cli("--format", "json", VALID)
    assert code == 0 and json.loads(out) == {"valid": True, "cases": 12, "findings": []}


def test_list_rules_prints_every_rule_once(run_cli):
    code, out, _ = run_cli("--list-rules")
    lines = out.splitlines()
    assert code == 0 and [line.split("\t")[0] for line in lines] == sorted(RULES)
    assert all(line.split("\t")[1] for line in lines)


def test_the_script_runs_as_a_program():
    done = subprocess.run([sys.executable, str(VALIDATOR), str(EXAMPLES / "parcel-locker" / "context.yaml")],
                          capture_output=True, text=True, check=False)
    assert (done.returncode, done.stdout, done.stderr) == (0, "valid: cases run: 9\n", "")


def test_the_validator_never_writes_to_the_model(run_cli, tmp_path, fixtures):
    source = (fixtures / INVALID).read_bytes()
    (tmp_path / "model.yaml").write_bytes(source)
    run_cli("model.yaml", cwd=tmp_path)
    assert (tmp_path / "model.yaml").read_bytes() == source
    assert [p.name for p in tmp_path.iterdir()] == ["model.yaml"]


def test_a_fault_in_the_validator_is_never_reported_as_a_verdict(tmp_path):
    """Exit 1 means "invalid". A crash must not look like that."""
    broken = tmp_path / "scripts"
    (broken / "domain_model").mkdir(parents=True)
    (broken / "validate-domain-model.py").write_text(VALIDATOR.read_text())
    (broken / "domain_model" / "__init__.py").write_text("")
    (broken / "domain_model" / "cli.py").write_text("def main():\n    raise RuntimeError('boom')\n")
    done = subprocess.run([sys.executable, str(broken / "validate-domain-model.py"), "x.yaml"],
                          capture_output=True, text=True, check=False)
    assert done.returncode == 70 and done.stdout == ""
    assert "RuntimeError: boom" in done.stderr and "not a verdict on the model" in done.stderr


def test_missing_dependencies_are_a_usage_error(tmp_path):
    broken = tmp_path / "scripts"
    (broken / "domain_model").mkdir(parents=True)
    (broken / "validate-domain-model.py").write_text(VALIDATOR.read_text())
    (broken / "domain_model" / "__init__.py").write_text("")
    (broken / "domain_model" / "cli.py").write_text("import a_module_that_is_not_installed\n")
    done = subprocess.run([sys.executable, str(broken / "validate-domain-model.py"), "x.yaml"],
                          capture_output=True, text=True, check=False)
    assert done.returncode == 2 and "pip install -r scripts/domain-model-requirements.txt" in done.stderr
