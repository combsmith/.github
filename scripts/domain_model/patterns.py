"""Text patterns: a small subset of regular expressions with a matcher that never backtracks.

A pattern is a sequence of items. An item is one character, ``.``, one of the
escapes ``\\d``, ``\\w`` and ``\\s`` (ASCII), or a character class in square
brackets, and may be followed by one repetition: ``*``, ``+``, ``?``, ``{m}``,
``{m,}`` or ``{m,n}``. The whole text must match. There are no groups, no
alternation and no anchors.

Matching takes time in proportion to the length of the pattern times the length
of the text, whatever the pattern is.
"""

from __future__ import annotations

import re
from typing import Callable, List, Optional, Tuple

Item = Tuple[Callable[[str], bool], int, Optional[int]]  # (test of one character, least, most or None)

_SPECIAL = "()|^$*+?{}[].\\"
_COUNT = re.compile(r"\{(\d+)(?:(,)(\d*))?\}")


class PatternError(Exception):
    """Text that is not a pattern of this subset."""


def _escape(pattern: str, index: int) -> None:
    following = pattern[index + 1:index + 2]
    if not following:
        raise PatternError("not a valid pattern: it ends with a lone backslash")
    if following.isascii() and following.isalnum() and following not in "dws":
        raise PatternError("a pattern may use the escapes \\d, \\w and \\s only")


def _class_end(pattern: str, start: int) -> int:
    """The index just past the class that opens at ``start``."""
    index = start + 1
    if pattern[index:index + 1] == "^":
        index += 1
    if pattern[index:index + 1] == "]":
        index += 1
    while index < len(pattern) and pattern[index] != "]":
        if pattern[index] == "\\":
            _escape(pattern, index)
            index += 1
        index += 1
    if index >= len(pattern):
        raise PatternError("not a valid pattern: unterminated character set")
    return index + 1


def _one_character(source: str) -> Callable[[str], bool]:
    try:
        compiled = re.compile(source, re.ASCII)
    except re.error as error:
        raise PatternError("not a valid pattern: %s" % error.msg) from None
    return lambda char: compiled.fullmatch(char) is not None


def _repetition(pattern: str, index: int) -> Tuple[int, Optional[int], int]:
    """(least, most, index after) for the repetition at ``index``, or one exactly when there is none."""
    char = pattern[index:index + 1]
    if char == "*":
        return 0, None, index + 1
    if char == "+":
        return 1, None, index + 1
    if char == "?":
        return 0, 1, index + 1
    if char != "{":
        return 1, 1, index
    count = _COUNT.match(pattern, index)
    if count is None:
        raise PatternError("not a valid pattern: a repetition is written {m}, {m,} or {m,n}")
    least = int(count.group(1))
    most = least if count.group(2) is None else (int(count.group(3)) if count.group(3) else None)
    if most is not None and most < least:
        raise PatternError("not a valid pattern: a repetition {m,n} needs m to be at most n")
    return least, most, count.end()


def parse(pattern: str) -> List[Item]:
    """The items of ``pattern``. Raises PatternError when it is outside the subset."""
    items: List[Item] = []
    index = 0
    while index < len(pattern):
        char = pattern[index]
        if char == "\\":
            _escape(pattern, index)
            end = index + 2
        elif char == "[":
            end = _class_end(pattern, index)
        elif char in "()|":
            raise PatternError("a pattern is characters and classes with repetition; groups and alternation are not allowed")
        elif char in "^$":
            raise PatternError("not a valid pattern: the whole text always has to match, so ^ and $ are not used")
        elif char in "*+?{":
            raise PatternError("not a valid pattern: nothing to repeat")
        elif char in "]}":
            raise PatternError("not a valid pattern: write \\%s for the character itself" % char)
        else:
            end = index + 1
        test = _one_character(pattern[index:end]) if char in "\\[." else (lambda candidate, wanted=char: candidate == wanted)
        least, most, index = _repetition(pattern, end)
        if pattern[index:index + 1] in ("*", "+", "?", "{"):
            raise PatternError("not a valid pattern: one repetition for each item")
        items.append((test, least, most))
    return items


def matches(items: List[Item], text: str) -> bool:
    """Whether the whole of ``text`` matches. One pass over the text for each item."""
    size = len(text)
    reached = [True] + [False] * size  # reached[p]: the items so far can match text[:p]
    for test, least, most in items:
        run = [0] * (size + 1)  # run[p]: how many characters from p on pass the test
        for position in range(size - 1, -1, -1):
            run[position] = run[position + 1] + 1 if test(text[position]) else 0
        marks = [0] * (size + 2)
        for position in range(size + 1):
            if reached[position]:
                furthest = run[position] if most is None else min(run[position], most)
                if furthest >= least:
                    marks[position + least] += 1
                    marks[position + furthest + 1] -= 1
        reached, total = [], 0
        for position in range(size + 1):
            total += marks[position]
            reached.append(total > 0)
    return reached[size]
