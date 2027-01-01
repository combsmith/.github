"""Command line: compare the models below some paths with their version on the base, and say whether that blocks."""

from __future__ import annotations

import argparse
import os
import sys
from typing import List, Optional

from . import report, sides
from domain_model.cli import ReadError
from .compare import compare

EXIT_FINE, EXIT_BLOCKED, EXIT_USAGE = 0, 1, 2
# Where a product repo keeps its models. A repo without models has nothing there.
DEFAULT_PATH = "_bmad-output/planning-artifacts/event-model"


def _arguments(argv: Optional[List[str]]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog="compare-domain-models.py",
        description="Label every change to a domain model safe or breaking. Exit 0: nothing blocks. Exit 1: a change needs a "
                    "person's approval. Exit 2: usage error, or a version that cannot be read; no verdict.")
    parser.add_argument("paths", nargs="*", metavar="PATH", help="a folder that holds models, or one model; one argument may hold several lines. Left out: %s, which may be absent" % DEFAULT_PATH)
    parser.add_argument("--base", help="the commit to compare with")
    parser.add_argument("--event", help="take the base from this GitHub event instead: pull_request or merge_group")
    parser.add_argument("--event-base", default="", help="the base commit a merge_group event names")
    parser.add_argument("--head", help="the commit to compare; the working tree when left out")
    parser.add_argument("--blocking", choices=("true", "false"), default="true", help="false: only report, and exit 0 whatever the verdict")
    parser.add_argument("--format", choices=("text", "json"), default="text")
    parser.add_argument("--annotations", action="store_true", help="also print GitHub annotations")
    parser.add_argument("--summary", action="store_true", help="also append a Markdown summary to the file that GITHUB_STEP_SUMMARY names")
    parser.add_argument("--list-rules", action="store_true", help="print every rule as a Markdown table")
    args = parser.parse_args(argv)
    args.paths = [line.strip() for path in args.paths for line in path.splitlines() if line.strip()]
    if not args.list_rules:
        if (args.base is None) == (args.event is None):
            parser.error("give either --base or --event")
    return args


def _write_summary(text: str) -> None:
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if not path:
        raise ReadError("GITHUB_STEP_SUMMARY names no file to write the job summary to")
    try:
        with open(path, "a", encoding="utf-8") as handle:
            handle.write(text)
    except OSError as error:
        raise ReadError("the job summary cannot be written: %s" % error.strerror) from None


def _run(args: argparse.Namespace) -> int:
    blocking = args.blocking == "true"
    roots = [sides.check_root(path) for path in args.paths or [DEFAULT_PATH]]
    base = sides.commit(args.base) if args.event is None else sides.merge_base_of_event(args.event, args.event_base)
    before, after = {}, {}
    for root in roots:
        was, now = sides.files_at(base, root), sides.files_here(root) if args.head is None else sides.files_at(args.head, root)
        if args.paths and not was and not now:
            raise ReadError("no model below %s, on the base or now; check the path" % root)
        before.update(was)
        after.update(now)
    old, new = sides.units(before), sides.units(after)
    changes = compare(old, new)
    subject = report.approval_subject(old, new, changes)
    body = report.text(changes, len(new), subject)
    if args.summary:
        _write_summary(report.summary(body, blocking))
    sys.stdout.write(body if args.format == "text" else report.as_json(changes, len(new), subject))
    if args.annotations:
        sys.stdout.write(report.annotations(changes, "error" if blocking else "warning"))
    return EXIT_BLOCKED if blocking and any(change.blocks for change in changes) else EXIT_FINE


def main(argv: Optional[List[str]] = None) -> int:
    if hasattr(sys, "set_int_max_str_digits"):
        sys.set_int_max_str_digits(0)  # integers have no size limit in the language
    try:
        args = _arguments(argv)
    except SystemExit as stop:
        return EXIT_FINE if stop.code == 0 else EXIT_USAGE
    if args.list_rules:
        sys.stdout.write(report.rule_table())
        return EXIT_FINE
    try:
        return _run(args)
    except ReadError as error:
        message = report.clean(str(error))
        sys.stderr.write("error: %s\nNo verdict is given: this does not mean that nothing changed.\n" % message)
        if args.annotations:
            sys.stdout.write("::error title=domain models not compared::%s\n" % message.replace("%", "%25"))
        return EXIT_USAGE
