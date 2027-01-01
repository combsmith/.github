"""Print to a GitHub Actions log, and to its job summary, text that a pull request controls.

The runner reads commands from the log: a line that starts with ``::`` after trimming, or
``##[`` anywhere in a line. The summary is Markdown. File names and model text come from a pull
request, so they pass through here and stay text in both places. Only the standard library is
used, so that a missing dependency can be reported too.
"""

from __future__ import annotations

import re
import unicodedata
from typing import List

_MAX_LINE = 1000
# Control, format (bidirectional marks, zero width), surrogate, private, unassigned, line and paragraph separators.
_HIDDEN = ("Cc", "Cf", "Cs", "Co", "Cn", "Zl", "Zp")


def visible(text: str) -> str:
    """``text`` on one line, with every character that does not show as itself written as an escape."""
    return "".join("\\u{%04x}" % ord(c) if unicodedata.category(c) in _HIDDEN else c for c in text)


def _cut(text: str) -> str:
    return text if len(text) <= _MAX_LINE else text[:_MAX_LINE] + " [cut]"


def _unbracketed(line: str) -> str:
    return line.replace("##[", "#\\u{0023}[")


def log(text: str) -> None:
    """Print one plain line. The prefix keeps ``::`` off the start; ``##[`` is broken up."""
    print("domain-model: " + _unbracketed(_cut(visible(text))))


def _data(text: str) -> str:
    return text.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")


def _property(text: str) -> str:
    return _data(text).replace(":", "%3A").replace(",", "%2C")


def annotate(level: str, title: str, message: str, file: str = "", line: int = 0, column: int = 0) -> None:
    """Print one annotation. ``level`` is error, warning or notice."""
    properties = ["title=" + _property(visible(title))]
    if file:
        properties = ["file=" + _property(visible(file)), "line=%d" % line, "col=%d" % column] + properties
    print(_unbracketed("::%s %s::%s" % (level, ",".join(properties), _data(_cut(visible(message))))))


def code_block(lines: List[str], limit: int) -> str:
    """The lines in a Markdown code block that no line can close, cut after ``limit`` bytes."""
    shown: List[str] = []
    size = 0
    for line in lines:
        line = _cut(visible(line))
        size += len(line.encode("utf-8")) + 1
        if size > limit:
            shown.append("... and %d more lines; the job log has them all" % (len(lines) - len(shown)))
            break
        shown.append(line)
    longest = max([len(run) for line in shown for run in re.findall("`+", line)] + [2])
    fence = "`" * (longest + 1)
    return "%stext\n%s\n%s\n" % (fence, "\n".join(shown), fence)
