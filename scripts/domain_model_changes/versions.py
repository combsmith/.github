"""Whether the version of each model rose as far as its changes ask.

A version declares a break, so that it stands in the diff. It is not an approval: whoever edits the model writes it.
"""

from __future__ import annotations

import re
from typing import Dict, List, NamedTuple, Optional, Tuple

from .compare import BASE, HEAD, Change
from .rules import LEVELS, MAJOR, MINOR, NEVER, NONE, PATCH
from .sides import FIRST_VERSION, Unit

Numbers = Tuple[int, int, int]
# From the smallest to the largest. A model needs the largest that any of its changes needs.
_ORDER = (NONE, PATCH, MINOR, MAJOR)
# The form the schema asks for. A base is read without the schema, so it is checked here too.
_VERSION = re.compile(r"([1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})")


class Judgement(NamedTuple):
    """One model that changed. ``problem`` is a rule of VERSION_RULES, or empty when the version fits."""

    context: str
    side: str
    file: str
    line: int
    column: int
    base: str  # empty when there is none, or none that can be read
    assumed: bool  # the base has no version, and counts as the first one
    head: str
    needed: str
    found: str
    problem: str
    message: str
    causes: List[Change]
    stored_events: List[Change]  # breaks that no version mends


def _numbers(version: object) -> Optional[Numbers]:
    match = _VERSION.fullmatch(version) if isinstance(version, str) else None
    return (int(match[1]), int(match[2]), int(match[3])) if match else None


def _shown(version: Numbers) -> str:
    return "%d.%d.%d" % version


def _raised(version: Numbers, level: str) -> Numbers:
    """The next version at a level, with the lower numbers back at 0."""
    major, minor, patch = version
    return {NONE: version, PATCH: (major, minor, patch + 1), MINOR: (major, minor + 1, 0), MAJOR: (major + 1, 0, 0)}[level]


def _rise(old: Numbers, new: Numbers) -> str:
    """The first number that differs, when ``new`` is not below ``old``."""
    return next((level for level, a, b in zip((MAJOR, MINOR, PATCH), old, new) if a != b), NONE)


def _problem(old: Numbers, new: Numbers, needed: str) -> Tuple[str, str]:
    """The version rule that ``new`` breaks, and the words for it."""
    use = "Use %s" % _shown(_raised(old, needed))
    if new < old:
        return "version/went-down", "the version went down. %s" % use
    found = _rise(old, new)
    if _ORDER.index(found) < _ORDER.index(needed):
        return "version/too-small", "%s, or a change that needs less" % use
    reset = {NONE: new, PATCH: new, MINOR: (new[0], new[1], 0), MAJOR: (new[0], 0, 0)}[found]
    if new != reset:
        return "version/not-reset", "the numbers below the one that rises go back to 0. Use %s" % _shown(reset)
    return "", ""


def _settles_nothing(change: Change, base: Optional[Numbers]) -> bool:
    """Whether a change stays a failure whatever version the model names."""
    if change.rule == "base/invalid":
        return base is None  # there is nothing to rise above
    # Where only the base has two models with one context, the one that stays can rise above both.
    return LEVELS[change.rule] == NEVER and not (change.rule == "context/duplicated" and change.side == BASE)


def _way_out(change: Change) -> str:
    return {
        "context/removed": "A model that is gone has none to raise. Keep it, empty but for its language, context and version, with a major bump, "
                           "and delete it in a later change",
        "context/duplicated": "Keep one model for each context",
        "head/invalid": "Mend the new version first",
        "base/invalid": "The base is not valid, and there is no version on both sides to compare",
    }[change.rule]


def _judge(context: str, old: List[Unit], new: List[Unit], mine: List[Change], doubtful: bool) -> Optional[Judgement]:
    # A broken copy beside a model that was compared does not stand in for it.
    old, new = ([unit for unit in units if unit.model] or units for units in (old, new))
    read = [_numbers(unit.claims.version) for unit in old]
    before = max(read) if read and None not in read else None
    after = _numbers(new[0].claims.version) if new else None
    assumed = any(unit.claims.assumed for unit in old)
    if not mine and (before is None or after is None or (before == after and not assumed)):
        return None  # nothing changed here, or the one place that did is reported under another name
    levels = [MAJOR if change.unsafe else LEVELS[change.rule] for change in mine]
    needed = max(levels, key=_ORDER.index, default=NONE)
    causes = [change for change, level in zip(mine, levels) if level == needed != NONE]
    unsettled = causes if after is None else [change for change in mine if _settles_nothing(change, before)]
    found = problem = message = ""
    if unsettled:
        problem, message = "version/no-bump-counts", "no version settles this. " + _way_out(unsettled[0])
    elif before is not None and after is not None:
        found = "down" if after < before else _rise(before, after)
        problem, message = _problem(before, after, needed)
    elif after is not None and _shown(after) != FIRST_VERSION and not doubtful:
        problem, message = "version/new-model", "a new model starts at %s" % FIRST_VERSION
    if new:
        side, file, (line, column) = HEAD, new[0].claims.file, new[0].version_position()
    else:
        side, file, line, column = mine[0].side, mine[0].file, mine[0].line, mine[0].column
    stored = [change for change in mine if change.unsafe and "stored-events" in change.meaning.who and not change.rule.endswith("/invalid")]
    return Judgement(context, side, file, line, column, _shown(before) if before else "", assumed, _shown(after) if after else "",
                     needed, found, problem, message, unsettled or causes, stored)


def judge(old: List[Unit], new: List[Unit], changes: List[Change]) -> List[Judgement]:
    """One judgement for each model that changed, in the order of the context names."""
    claimed: Dict[str, Tuple[List[Unit], List[Unit]]] = {change.context: ([], []) for change in changes}
    for index, units in enumerate((old, new)):
        for unit in units:
            if unit.claims.context:
                claimed.setdefault(unit.claims.context, ([], []))[index].append(unit)
    unnamed = {unit.place for unit in old if not unit.claims.context}
    found = []
    for context, (before, after) in sorted(claimed.items()):
        mine = [change for change in changes if change.context == context]
        found.append(_judge(context, before, after, mine, any(unit.place in unnamed for unit in after)))
    return [one for one in found if one is not None]
