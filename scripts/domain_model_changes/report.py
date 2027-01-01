"""Printing the changes: text, JSON, GitHub annotations and a job summary.

Model text, file names and git messages come from a pull request, so every one is made harmless before it is printed.
"""

from __future__ import annotations

import hashlib
import json
import re
from typing import Dict, List

from .rules import AUDIENCES, BLOCKING, RULES
from .compare import HEAD, Change
from .sides import Unit

# GitHub cuts a job summary at 1 MiB; the log always holds everything.
SUMMARY_LIMIT = 200_000
_UNPRINTABLE = re.compile(r"[^\x20-\x7e]")


def clean(text: str) -> str:
    """One line of plain ASCII that GitHub cannot read as a workflow command, in either of its two forms."""
    line = _UNPRINTABLE.sub(lambda match: match.group().encode("unicode_escape").decode("ascii"), text)
    return re.sub(":(?=:)", ": ", line).replace("##[", "## [")


def counts(changes: List[Change]) -> Dict[str, int]:
    found = {"breaking": 0, "undecided": 0, "safe": 0}
    for change in changes:
        found[change.meaning.verdict] += 1
    return found


def approval_subject(old: List[Unit], new: List[Unit], changes: List[Change]) -> str:
    """A fingerprint of exactly what a person would approve; empty when nothing needs approval.

    It covers both versions of every file of each context that has a blocking change, and those changes. So an approval
    bound to it is void as soon as one of them changes, and is not void because another context did.
    """
    blocking = [change for change in changes if change.blocks]
    if not blocking:
        return ""
    contexts, places = {change.context for change in blocking}, {change.file for change in blocking}
    content = [[[unit.place, sorted(unit.files.items())] for unit in units if (unit.context or "") in contexts or places & set(unit.files)] for units in (old, new)]
    return "sha256:" + hashlib.sha256(json.dumps([content, blocking], sort_keys=True).encode("utf-8")).hexdigest()


def _who(change: Change) -> str:
    return "; ".join(AUDIENCES[who] for who in change.meaning.who)


def headline(changes: List[Change], models: int) -> str:
    found = counts(changes)
    total = "%d breaking, %d undecided, %d safe" % (found["breaking"], found["undecided"], found["safe"])
    if found["breaking"] or found["undecided"]:
        return "changes: %s. A person must approve the %d that are not safe" % (total, found["breaking"] + found["undecided"])
    return "changes: %s. Models compared: %d" % (total, models)


def text(changes: List[Change], models: int, subject: str) -> str:
    lines = []
    for change in changes:
        meaning = change.meaning
        where = "%s:%d:%d%s" % (change.file, change.line, change.column, "" if change.side == HEAD else " (base)")
        lines.append("%s: %s: %s: %s (at %s)" % (meaning.verdict, where, change.rule, change.message, change.path))
        lines.append("    what: " + meaning.meaning)
        if meaning.who:
            lines.append("    breaks: " + _who(change))
        if meaning.advice:
            lines.append("    %s: %s" % ("instead" if change.blocks else "note", meaning.advice))
    lines.append(headline(changes, models))
    if subject:
        lines.append("what an approval would cover: " + subject)
    return "".join(clean(line) + "\n" for line in lines)


def as_json(changes: List[Change], models: int, subject: str) -> str:
    listed = [dict(change._asdict(), verdict=change.meaning.verdict, breaks=list(change.meaning.who), advice=change.meaning.advice) for change in changes]
    payload = {"blocking": any(change.blocks for change in changes), "counts": counts(changes), "models": models, "approval_subject": subject, "changes": listed}
    return json.dumps(payload, indent=2, sort_keys=True) + "\n"


def _property(value: str) -> str:
    return clean(value).replace("%", "%25").replace(":", "%3A").replace(",", "%2C")


def annotations(changes: List[Change], level: str) -> str:
    """One annotation for each change that is not safe. A thing that is gone has no line in the new version to point at."""
    lines = []
    for change in changes:
        if change.blocks:
            place = "file=%s,line=%d,col=%d," % (_property(change.file), change.line, change.column) if change.side == HEAD else ""
            body = "%s. Breaks: %s. Instead: %s" % (change.message, _who(change), change.meaning.advice or "ask the Maintainer")
            lines.append("::%s %stitle=%s::%s\n" % (level, place, _property("%s %s" % (change.meaning.verdict, change.rule)), clean(body).replace("%", "%25")))
    return "".join(lines)


def summary(body: str, blocking: bool) -> str:
    """The text report as a job summary, inside a fence that nothing in it can close."""
    note = ("This check blocks while a change is not safe. It cannot record an approval yet: see docs/initiatives/domain-model-breaking-changes-adr.md "
            "in combsmith/.github." if blocking else "This check only reports. It does not block.")
    if len(body) > SUMMARY_LIMIT:
        body = body[:SUMMARY_LIMIT].rsplit("\n", 1)[0] + "\n[cut here; the job log holds the whole report]\n"
    fence = "`" * (max([2] + [len(run) for run in re.findall("`+", body)]) + 1)
    return "## Changes to domain models\n\n%s\n\n%stext\n%s%s\n" % (note, fence, body, fence)


def rule_table() -> str:
    """Every change rule as the Markdown table in the reference; a test holds the two together."""
    rows = ["| Rule | Verdict | Who breaks | What changed |", "|---|---|---|---|"]
    for name, rule in sorted(RULES.items()):
        rows.append("| `%s` | %s | %s | %s |" % (name, "**%s**" % rule.verdict if rule.verdict in BLOCKING else rule.verdict, ", ".join(rule.who) or "nobody", rule.meaning))
    return "\n".join(rows) + "\n"
