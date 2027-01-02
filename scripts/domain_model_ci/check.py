"""The check a repository runs in CI: find its models, validate each one, report, decide.

The validator gives the verdict on a model; this module adds no rule of its own. It runs the
validator once for each model in a process of its own, so that a crash is seen as a crash.
``classify`` and ``decide`` are the whole decision and have no side effects.

Language reference: standards/domain-model-language.md
"""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
from typing import List, NamedTuple, Optional, Sequence, Tuple, TypedDict

from domain_model.cli import EXIT_INVALID, EXIT_USAGE, EXIT_VALID, ReadError, confined
from .github_output import annotate, code_block, log


class Finding(TypedDict):
    """A validation finding: the file, rule, location, and message."""
    file: str
    line: int
    column: int
    rule: str
    path: str
    message: str

DEFAULT_PATH = "_bmad-output/planning-artifacts/event-model"
CLEAN, FINDINGS, ERROR = "clean", "findings", "error"  # the outcomes for one model
NONE = "none"  # the result when there is no model
EXIT_PASS, EXIT_BLOCKED, EXIT_ERROR = 0, 1, 2
EXIT_FAULT = 70  # the validator's own code for a fault in itself
MAX_ANNOTATIONS = 10  # GitHub shows 10 of each level for a step and drops the rest without a word
_SUFFIXES = (".yaml", ".yml")
_TIMEOUT_SECONDS = 300
_SUMMARY_BYTES = 200_000  # GitHub drops a summary over 1 MiB
_VALIDATOR = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "validate-domain-model.py")


class Verdict(NamedTuple):
    """What one run of the validator said about one model."""

    outcome: str
    findings: List[Finding]
    cases: int
    reason: str


# The decision.

def _reason(code: int) -> str:
    if code < 0:
        return "the validator was ended by signal %d" % -code
    if code in (EXIT_VALID, EXIT_INVALID):
        return "the validator gave no usable report"
    return {
        EXIT_USAGE: "the model could not be read, or the validator could not start",
        EXIT_FAULT: "a fault in the validator itself",
    }.get(code, "the validator ended with exit code %d" % code)


def _is_finding(item: object) -> bool:
    return (isinstance(item, dict)
            and all(isinstance(item.get(key), str) for key in ("file", "rule", "path", "message"))
            and all(isinstance(item.get(key), int) for key in ("line", "column")))


def classify(code: int, output: str) -> Verdict:
    """Read one run. An exit code counts only with the report that belongs to it; all else is an error."""
    error = Verdict(ERROR, [], 0, _reason(code))
    if code not in (EXIT_VALID, EXIT_INVALID):
        return error
    try:
        report = json.loads(output)
    except ValueError:
        return error
    if not isinstance(report, dict):
        return error
    valid, findings, cases = report.get("valid"), report.get("findings"), report.get("cases")
    if not isinstance(findings, list) or not all(map(_is_finding, findings)) or not isinstance(cases, int):
        return error
    if code == EXIT_VALID and valid is True and not findings:
        return Verdict(CLEAN, [], cases, "")
    if code == EXIT_INVALID and valid is False and findings:
        return Verdict(FINDINGS, findings, cases, "")
    return error


def decide(outcomes: Sequence[str], blocking: bool) -> Tuple[str, int]:
    """The result and exit code of the check. An error fails in both modes; findings only when blocking."""
    if not outcomes:
        return NONE, EXIT_PASS
    if any(outcome not in (CLEAN, FINDINGS) for outcome in outcomes):
        return ERROR, EXIT_ERROR
    if FINDINGS in outcomes:
        return FINDINGS, EXIT_BLOCKED if blocking else EXIT_PASS
    return CLEAN, EXIT_PASS


# The facts.

def _stop(error: OSError) -> None:
    raise ReadError("%s: cannot be read: %s" % (error.filename, error.strerror))


def _absent(path: str) -> bool:
    """Whether nothing is at ``path``. Anything else that keeps it from being read is an error, not an absence."""
    parts = path.split("/")
    try:
        for count in range(1, len(parts)):
            parent = "/".join(parts[:count]) or "/"
            os.lstat(parent)
            if not os.path.isdir(parent):
                raise ReadError("%s: is not a folder" % parent)
        os.lstat(path)
    except FileNotFoundError:
        return True
    except OSError as error:
        _stop(error)
    return False


def find_models(path: str) -> List[str]:
    """Every model at or below ``path``: a folder that holds YAML files, its own or under slices/.

    Each YAML file belongs to a model found here, or stops the run. None is passed over.
    """
    real = confined(path)
    here = os.path.realpath(os.getcwd())
    if real != here and not real.startswith(os.path.join(here, "")):  # confined() also allows the validator's own checkout
        raise ReadError("%s: is outside the working directory" % path)
    top = os.path.relpath(real, here)  # from the directory listings confined() read, not from the input's own text
    if os.path.isfile(real):
        return [top]
    models = set()
    for folder, subfolders, files in os.walk(top, onerror=_stop):
        if ".git" in subfolders:
            subfolders.remove(".git")
        for name in subfolders:
            if os.path.islink(os.path.join(folder, name)):
                raise ReadError("%s: is a link to a folder, which is not followed" % os.path.join(folder, name))
        for name in files:
            if not name.lower().endswith(_SUFFIXES):
                continue
            if not name.endswith(_SUFFIXES):
                raise ReadError("%s: would not be read; its name must end in .yaml or .yml" % os.path.join(folder, name))
            in_slices = os.path.basename(folder) == "slices" and folder != top
            models.add(os.path.normpath(os.path.dirname(folder) if in_slices else folder))
    return sorted(models)


def run_validator(target: str) -> Tuple[int, str, str]:
    """Validate one model in a process of its own; return its exit code, output and error output."""
    command = [sys.executable, "-I", _VALIDATOR, "--format", "json", "--", target]
    try:
        done = subprocess.run(command, capture_output=True, encoding="utf-8", errors="backslashreplace",
                              timeout=_TIMEOUT_SECONDS, check=False)
    except subprocess.TimeoutExpired:
        return EXIT_FAULT, "", "stopped after %d seconds" % _TIMEOUT_SECONDS
    return done.returncode, done.stdout, done.stderr


# The report.

def _report_findings(findings: List[Finding], blocking: bool, shown: int) -> List[str]:
    """Annotate and log the findings; return their lines for the summary."""
    lines = []
    for finding in findings:
        file = os.path.normpath(finding["file"])
        if len(lines) < shown:
            annotate("error" if blocking else "warning", finding["rule"],
                     "%s (at %s)" % (finding["message"], finding["path"]), file, finding["line"], finding["column"])
        lines.append("%s:%d:%d: %s: %s (at %s)" % (
            file, finding["line"], finding["column"], finding["rule"], finding["message"], finding["path"]))
        log(lines[-1])
    if len(lines) > shown:
        annotate("notice", "Domain model check",
                 "%d more problems are in the job summary and the log" % (len(lines) - shown))
    return lines


def _append(variable: str, text: str) -> None:
    """Add to one of the files GitHub Actions names in the environment. Outside Actions there is none."""
    if os.environ.get(variable):
        with open(os.environ[variable], "a", encoding="utf-8") as handle:
            handle.write(text)


def _headline(result: str, models: int, findings: int, cases: int, blocking: bool) -> str:
    counts = "%d model%s, %d case%s run" % (models, "" if models == 1 else "s", cases, "" if cases == 1 else "s")
    if result == ERROR:
        return "**The check could not give a verdict.** This fails in every mode."
    if result == NONE:
        return "**No models found.** Nothing was checked."
    if result == CLEAN:
        return "**Valid.** %s." % counts
    mode = "Blocking is on, so the check fails." if blocking else "Report only: these problems do not fail the check."
    return "**Problems found: %d.** %s. %s" % (findings, counts, mode)


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(prog="check-domain-models.py", allow_abbrev=False,
                                     description="Check every domain model of a repository in CI.")
    parser.add_argument("--path", default="", help="folder that holds the models; empty means %s, which may be absent" % DEFAULT_PATH)
    parser.add_argument("--blocking", choices=("true", "false"), default="false", help="fail when a model is invalid")
    args = parser.parse_args(argv)
    blocking = args.blocking == "true"
    path = args.path or DEFAULT_PATH

    outcomes: List[str] = []
    errors: List[str] = []
    findings: List[Finding] = []
    status: List[str] = []
    cases = 0
    try:
        if not _absent(path):
            models = find_models(path)
        elif args.path:
            raise ReadError("%s: the configured path does not exist" % path)
        else:
            models = []
    except ReadError as error:
        models = []
        outcomes.append(ERROR)
        errors.append(str(error))
    for model in models:
        code, output, problem = run_validator(model)
        verdict = classify(code, output)
        outcomes.append(verdict.outcome)
        findings += verdict.findings
        cases += verdict.cases
        if verdict.outcome == ERROR:
            lines = problem.splitlines()
            errors.append("%s: %s%s" % (model, verdict.reason, ": " + lines[-1] if lines else ""))
            status.append("%s: no verdict" % model)
            for line in lines:
                log(line)
        else:
            status.append("%s: %s" % (model, "problems found: %d" % len(verdict.findings) if verdict.findings else "valid"))
    result, exit_code = decide(outcomes, blocking)
    if result == NONE:
        status.append("no models found at %s" % path)

    for line in status:
        log(line)
    for error in errors[:MAX_ANNOTATIONS]:
        annotate("error", "Domain model check", error)
    for error in errors:
        log("error: " + error)
    room = MAX_ANNOTATIONS - min(len(errors), MAX_ANNOTATIONS) if blocking else MAX_ANNOTATIONS
    reported = _report_findings(findings, blocking, room)
    _append("GITHUB_STEP_SUMMARY", "## Domain models\n\n%s\n\n%s" % (
        _headline(result, len(models), len(findings), cases, blocking),
        code_block(["error: " + error for error in errors] + reported + status, _SUMMARY_BYTES)))
    _append("GITHUB_OUTPUT", "result=%s\nfindings=%d\n" % (result, len(findings)))
    return exit_code
