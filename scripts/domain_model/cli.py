"""Command line: read a model, run every layer, print every finding."""

from __future__ import annotations

import argparse
import json
import os
import sys
from typing import Dict, List, Optional, Tuple

from . import strict_yaml, structure
from .cases import CaseRunner
from .findings import RULES, Finding, Report, Src
from .model import Model
from .static import Declarations, Rules

EXIT_VALID, EXIT_INVALID, EXIT_USAGE = 0, 1, 2
_SUFFIXES = (".yaml", ".yml")
# The checkout that holds this script, so that its own examples can be validated from anywhere.
_CHECKOUT = os.path.realpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), os.pardir, os.pardir))


class ReadError(Exception):
    """A path that cannot be read at all. This is not a finding; the run stops."""


def _posix(path: str) -> str:
    return path.replace(os.sep, "/")


def _roots() -> List[str]:
    """The folders a model may be read from: the working directory and this checkout."""
    roots = [os.path.realpath(os.getcwd()), _CHECKOUT]
    return [root for root in roots if os.path.dirname(root) != root]  # a filesystem root would allow everything


def _listed(root: str, relative: str, shown: str) -> str:
    """``root``/``relative``, built from directory listings only and never from the argument's own text."""
    current = root
    if relative == os.curdir:
        return current
    for part in relative.split(os.sep):
        try:
            with os.scandir(current) as entries:
                found = next((entry.path for entry in entries if entry.name == part), None)
        except OSError as error:
            raise ReadError("%s: cannot be read: %s" % (_posix(shown), error.strerror)) from None
        if found is None:
            raise ReadError("%s: no such file or directory" % _posix(shown))
        current = found
    return current


def confined(path: str) -> str:
    """The real location of ``path``, which must lie inside the working directory or this checkout.

    The validator reads only what the caller could already read, but it is run by automation with
    paths taken from a pull request, so it refuses ``..``, absolute paths and links that lead out.
    """
    real = os.path.realpath(path)
    for root in _roots():
        try:
            inside = os.path.commonpath([root, real]) == root
        except ValueError:  # Windows: another drive
            inside = False
        if inside:
            return _listed(root, os.path.relpath(real, root), path)
    raise ReadError("%s: is outside the working directory" % _posix(path))


def model_files(path: str) -> List[str]:
    """The files of a model: one file, or a directory's documents and its slices/ documents."""
    real = confined(path)
    if os.path.isfile(real):
        return [path]
    files = []
    for shown, folder in ((path, real), (os.path.join(path, "slices"), os.path.join(real, "slices"))):
        if os.path.isdir(folder):
            try:
                names = sorted(os.listdir(folder))
            except OSError as error:
                raise ReadError("%s: cannot be read: %s" % (_posix(shown), error.strerror)) from None
            files += [os.path.join(shown, name) for name in names if name.endswith(_SUFFIXES)]
    if not files:
        raise ReadError("%s: no .yaml files found" % _posix(path))
    return files


def read_text(path: str) -> str:
    try:
        with open(confined(path), "rb") as handle:
            return handle.read().decode("utf-8")
    except OSError as error:
        raise ReadError("%s: cannot be read: %s" % (_posix(path), error.strerror)) from None
    except UnicodeDecodeError:
        raise ReadError("%s: is not UTF-8 text" % _posix(path)) from None


def _assemble(documents: List[Tuple[str, dict]], target: str, report: Report) -> Optional[Model]:
    contexts = [(file, doc) for file, doc in documents if "slice" not in doc]
    if len(contexts) != 1:
        file = contexts[1][0] if contexts else documents[0][0]
        report.add(Src(file, ()), "model/context-count",
                   "%s holds %d context documents; a model has exactly one" % (_posix(target), len(contexts)))
        return None
    context_file, context = contexts[0]
    slices: Dict[str, Tuple[dict, Src]] = {}
    for name, body in context.get("slices", {}).items():
        slices[name] = (body, Src(context_file, ("slices", name)))
    for file, doc in documents:
        if "slice" not in doc:
            continue
        if doc["context"] != context["context"]:
            report.add(Src(file, ("context",)), "model/slice-context",
                       "this slice belongs to '%s'; the context document here is '%s'" % (doc["context"], context["context"]))
        if doc["slice"] in slices:
            report.add(Src(file, ("slice",)), "name/duplicate", "slice '%s' is already declared in %s" % (doc["slice"], slices[doc["slice"]][1].file))
            continue
        slices[doc["slice"]] = (doc, Src(file, ()))
    return Model(context_file, context, slices, report)


def checked_model(documents: List[Tuple[str, dict]], target: str, report: Report) -> Optional[Model]:
    """The model the parsed documents make, checked up to its cases. None when a layer found something.

    Each layer runs only when the one before it found nothing. The cases are not run.
    """
    for file, document in documents:
        structure.check(document, file, report)
    if len(report):
        return None
    model = _assemble(documents, target, report)
    for layer in (Declarations, Rules):
        if model is None or len(report):
            return None
        layer(model).run()
    return None if len(report) else model


def check_documents(documents: List[Tuple[str, dict]], target: str, report: Report) -> int:
    """Check parsed documents, then run their cases. Return the number of cases that were run."""
    model = checked_model(documents, target, report)
    return 0 if model is None else CaseRunner(model).run()


def validate(target: str, report: Report) -> int:
    """Validate the model at ``target``: strict YAML first, then structure and meaning."""
    documents = []
    for path in model_files(target):
        documents.append((_posix(path), strict_yaml.load(read_text(path), _posix(path), report)))
    if len(report):
        return 0
    return check_documents(documents, target, report)


def _text(findings: List[Finding]) -> str:
    return "".join("%s:%d:%d: %s: %s (at %s)\n" % (f.file, f.line, f.column, f.rule, f.message, f.path) for f in findings)


def main(argv: Optional[List[str]] = None) -> int:
    if hasattr(sys, "set_int_max_str_digits"):
        sys.set_int_max_str_digits(0)  # integers have no size limit in the language
    parser = argparse.ArgumentParser(
        prog="validate-domain-model.py",
        description="Validate domain models. Exit 0: valid. Exit 1: invalid. Exit 2: usage or read error.")
    parser.add_argument("paths", nargs="*", metavar="PATH", help="a model: one .yaml file, or a directory with context.yaml and slices/")
    parser.add_argument("--format", choices=("text", "json"), default="text")
    parser.add_argument("--list-rules", action="store_true", help="print every rule id and what it checks")
    try:
        args = parser.parse_args(argv)
    except SystemExit as stop:
        return EXIT_VALID if stop.code == 0 else EXIT_USAGE
    if args.list_rules:
        sys.stdout.write("".join("%s\t%s\n" % item for item in sorted(RULES.items())))
        return EXIT_VALID
    if not args.paths:
        parser.print_usage(sys.stderr)
        return EXIT_USAGE
    cases = 0
    findings: List[Finding] = []
    try:
        for target in args.paths:
            report = Report()  # one per model, so one model's problems never stop another's checks
            cases += validate(target, report)
            findings += report.findings()
    except ReadError as error:
        sys.stderr.write("error: %s\n" % error)
        return EXIT_USAGE
    findings = sorted(set(findings))
    if args.format == "json":
        payload = {"valid": not findings, "cases": cases, "findings": [f._asdict() for f in findings]}
        sys.stdout.write(json.dumps(payload, indent=2, sort_keys=True) + "\n")
    else:
        sys.stdout.write(_text(findings))
        sys.stdout.write("valid: cases run: %d\n" % cases if not findings else "invalid: problems found: %d\n" % len(findings))
    return EXIT_INVALID if findings else EXIT_VALID
