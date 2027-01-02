"""Printing the changes: text, JSON, GitHub annotations and a job summary.

Model text, file names and git messages come from a pull request, so every one is made harmless before it is printed.
"""

from __future__ import annotations

import json
import re
from typing import Dict, List, NamedTuple

from .rules import AUDIENCES, LEVELS, NEVER, NONE, RULES, UNSAFE, VERSION_RULES
from .compare import HEAD, Change
from .versions import Judgement

# GitHub cuts a job summary at 1 MiB; the log always holds everything.
SUMMARY_LIMIT = 200_000
NOT_AN_APPROVAL = ("A major bump declares a break. It does not show that a person approved it: that happens in the review of the pull request.")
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


def _who(change: Change) -> str:
    return "; ".join(AUDIENCES[who] for who in change.meaning.who)


def headline(changes: List[Change], judgements: List[Judgement], models: int) -> str:
    found, wrong = counts(changes), sum(1 for one in judgements if one.problem)
    return "changes: %d breaking, %d undecided, %d safe. Models compared: %d%s" % (
        found["breaking"], found["undecided"], found["safe"], models, ". Versions that do not fit: %d" % wrong if wrong else "")


def _place(found: NamedTuple) -> str:
    return "%s:%d:%d%s" % (found.file, found.line, found.column, "" if found.side == HEAD else " (base)")


def _causes(changes: List[Change]) -> str:
    return ", ".join("%s at %s" % (change.rule, change.path) for change in changes)


def _version(one: Judgement) -> str:
    """The bump that is needed, the one that was found, and what is wrong with it."""
    was = one.base + (", assumed: the base names none" if one.assumed else "")
    if one.problem == "version/no-bump-counts":
        return one.message
    if not one.base:
        return one.message or "new, at %s" % one.head
    if not one.head:
        return "gone, was at %s" % was
    asked = "needs no bump" if one.needed == NONE else "needs a %s bump" % one.needed
    found = {NONE: "none", "down": "a lower version"}.get(one.found, "a %s one" % one.found)
    return "%s, found %s (%s -> %s)%s" % (asked, found, was, one.head, ". " + one.message[0].upper() + one.message[1:] if one.problem else "")


def text(changes: List[Change], judgements: List[Judgement], models: int) -> str:
    lines = []
    for change in changes:
        meaning = change.meaning
        lines.append("%s: %s: %s: %s (at %s)" % (meaning.verdict, _place(change), change.rule, change.message, change.path))
        lines.append("    what: " + meaning.meaning)
        if meaning.who:
            lines.append("    breaks: " + _who(change))
        if meaning.advice:
            lines.append("    %s: %s" % ("instead" if change.unsafe else "note", meaning.advice))
    for one in judgements:
        lines.append("%s: %s: %s: %s" % (one.problem or "version", _place(one), one.context or "a model that names no context", _version(one)))
        if one.causes:
            lines.append("    because of: " + _causes(one.causes))
        if one.stored_events:
            lines.append("    stored events: no version makes events already stored readable again. This breaks them, or may: %s. Use the alternative given with each, "
                         "or show in the pull request how the old events are still read" % _causes(one.stored_events))
    lines.append(headline(changes, judgements, models))
    if any(change.unsafe for change in changes):
        lines.append(NOT_AN_APPROVAL)
    return "".join(clean(line) + "\n" for line in lines)


def _cause(change: Change) -> Dict[str, object]:
    return {"rule": change.rule, "file": change.file, "line": change.line, "path": change.path}


def as_json(changes: List[Change], judgements: List[Judgement], models: int) -> str:
    listed = [dict(change._asdict(), verdict=change.meaning.verdict, breaks=list(change.meaning.who), advice=change.meaning.advice) for change in changes]
    judged = [dict(one._asdict(), causes=[_cause(change) for change in one.causes], stored_events=[_cause(change) for change in one.stored_events]) for one in judgements]
    payload = {"fails": any(one.problem for one in judgements), "counts": counts(changes), "models": models, "changes": listed, "versions": judged}
    return json.dumps(payload, indent=2, sort_keys=True) + "\n"


def _property(value: str) -> str:
    return clean(value).replace("%", "%25").replace(":", "%3A").replace(",", "%2C")


def _annotation(level: str, found: NamedTuple, title: str, body: str) -> str:
    """A thing that is gone has no line in the new version to point at."""
    place = "file=%s,line=%d,col=%d," % (_property(found.file), found.line, found.column) if found.side == HEAD else ""
    return "::%s %stitle=%s::%s\n" % (level, place, _property(title), clean(body).replace("%", "%25"))


def annotations(changes: List[Change], judgements: List[Judgement], level: str) -> str:
    """One annotation for each change that is not safe and each version that does not fit. A break whose version fits is a warning."""
    wrong = {one.context for one in judgements if one.problem}
    lines = []
    for change in changes:
        if change.unsafe:
            body = "%s. Breaks: %s. Instead: %s" % (change.message, _who(change), change.meaning.advice or "ask the Maintainer")
            lines.append(_annotation(level if change.context in wrong else "warning", change, "%s %s" % (change.meaning.verdict, change.rule), body))
    for one in judgements:
        if one.problem and not any(change.unsafe and LEVELS[change.rule] == NEVER for change in one.causes):  # that change is annotated already
            rules = ", ".join(sorted({change.rule for change in one.causes}))
            lines.append(_annotation(level, one, one.problem, "%s: %s%s" % (one.context, _version(one), ". Because of: " + rules if rules else "")))
    return "".join(lines)


def summary(body: str, blocking: bool) -> str:
    """The text report as a job summary, inside a fence that nothing in it can close."""
    note = ("This check fails while a version does not fit the change. " + NOT_AN_APPROVAL if blocking else "This check only reports. It does not block.")
    if len(body) > SUMMARY_LIMIT:
        body = body[:SUMMARY_LIMIT].rsplit("\n", 1)[0] + "\n[cut here; the job log holds the whole report]\n"
    fence = "`" * (max([2] + [len(run) for run in re.findall("`+", body)]) + 1)
    return "## Changes to domain models\n\n%s\n\n%stext\n%s%s\n" % (note, fence, body, fence)


def rule_table() -> str:
    """Every change rule as the Markdown table in the reference; a test holds the two together."""
    rows = ["| Rule | Verdict | Bump | Who breaks | What changed |", "|---|---|---|---|---|"]
    for name, rule in sorted(RULES.items()):
        rows.append("| `%s` | %s | %s | %s | %s |" % (name, "**%s**" % rule.verdict if rule.verdict in UNSAFE else rule.verdict, LEVELS[name], ", ".join(rule.who) or "nobody", rule.meaning))
    return "\n".join(rows) + "\n"


def version_rule_table() -> str:
    """Every rule about versions as the Markdown table in the reference."""
    rows = ["| Rule | What must hold |", "|---|---|"]
    return "\n".join(rows + ["| `%s` | %s |" % item for item in sorted(VERSION_RULES.items())]) + "\n"
