"""A strict YAML reader.

It accepts the part of YAML that every parser reads the same way: mappings with
unique string keys, sequences, and scalars that are strings, the booleans
``true`` and ``false``, or decimal integers. Everything else is reported, never
repaired: anchors, aliases, merge keys, explicit tags, nulls, floats, several
documents in one file, and plain scalars that YAML 1.1 and YAML 1.2 parsers
resolve to different values (``no``, ``on``, ``0o17``, ``2026-01-01``, ...).
"""

from __future__ import annotations

import re
from typing import Dict, List, Optional, Tuple

import yaml
from yaml.events import (
    AliasEvent,
    DocumentEndEvent,
    DocumentStartEvent,
    MappingEndEvent,
    MappingStartEvent,
    ScalarEvent,
    SequenceEndEvent,
    SequenceStartEvent,
    StreamEndEvent,
    StreamStartEvent,
)
from yaml.nodes import ScalarNode
from yaml.resolver import Resolver

from .findings import Path, Report

_INT = re.compile(r"^-?(0|[1-9][0-9]*)$")
_FLOAT = re.compile(
    r"^[-+]?(\.[0-9]+|[0-9]+\.[0-9]*)([eE][-+]?[0-9]+)?$"
    r"|^[-+]?[0-9]+[eE][-+]?[0-9]+$"
    r"|^[-+]?\.(inf|Inf|INF)$|^\.(nan|NaN|NAN)$"
)
_NULLS = ("", "~", "null", "Null", "NULL")
# Forms that YAML 1.2 reads as a number and YAML 1.1 as a string.
_YAML12_ONLY_NUMBER = re.compile(r"^0o[0-7]+$|^[-+]?0[0-9]+$")
# YAML 1.1 booleans that some 1.1 parsers resolve and others do not.
_SHORT_BOOLEANS = ("y", "Y", "n", "N")
_STR_TAG = "tag:yaml.org,2002:str"
_MERGE_TAG = "tag:yaml.org,2002:merge"

# Far deeper than any model needs; a bound keeps every later step bounded too.
MAX_DEPTH = 64

_INVALID = object()


class _Reader:
    def __init__(self, text: str, file: str, report: Report) -> None:
        self._events = yaml.parse(text, Loader=yaml.SafeLoader)
        self._file = file
        self._report = report
        self._resolver = Resolver()
        self.locations: Dict[Path, Tuple[int, int]] = {(): (1, 1)}

    def _problem(self, event, rule: str, message: str, path: Path) -> None:
        mark = event.start_mark
        self._report.add_at(self._file, mark.line + 1, mark.column + 1, rule, message, path)

    def _check_props(self, event, path: Path) -> None:
        if getattr(event, "anchor", None) is not None:
            self._problem(event, "yaml/anchor", "anchor '&%s' is not allowed" % event.anchor, path)
        tag = getattr(event, "tag", None)
        implicit = getattr(event, "implicit", True)
        # A bare "!" is the non-specific tag: written down, though the parser calls it implicit.
        explicit = tag is not None and (tag == "!" or implicit is False or implicit == (False, False))
        if explicit:
            self._problem(event, "yaml/tag", "explicit tag '%s' is not allowed" % tag, path)

    def read_stream(self):
        documents = []
        for event in self._events:
            if isinstance(event, (StreamStartEvent, DocumentEndEvent)):
                continue
            if isinstance(event, StreamEndEvent):
                break
            if isinstance(event, DocumentStartEvent):
                if documents:
                    self._problem(event, "yaml/multiple-documents", "a file holds one document; a second one starts here", ())
                    documents.append(self._skip(next(self._events)))
                else:
                    documents.append(self._node(next(self._events), ()))
        if not documents:
            self._report.add_at(self._file, 1, 1, "yaml/null", "the file is empty", ())
            return _INVALID
        return documents[0]

    def _skip(self, event):
        depth = 0
        while True:
            if isinstance(event, (MappingStartEvent, SequenceStartEvent)):
                depth += 1
            elif isinstance(event, (MappingEndEvent, SequenceEndEvent)):
                depth -= 1
            if depth == 0:
                return _INVALID
            event = next(self._events)

    def _node(self, event, path: Path):
        if len(path) > MAX_DEPTH:
            self._problem(event, "yaml/syntax", "nesting is deeper than %d levels" % MAX_DEPTH, path)
            return self._skip(event)
        if isinstance(event, AliasEvent):
            self._problem(event, "yaml/alias", "alias '*%s' is not allowed" % event.anchor, path)
            return _INVALID
        self._check_props(event, path)
        if isinstance(event, ScalarEvent):
            return self._scalar(event, path)
        if isinstance(event, SequenceStartEvent):
            return self._sequence(path)
        return self._mapping(path)

    def _sequence(self, path: Path):
        items: List[object] = []
        while True:
            event = next(self._events)
            if isinstance(event, SequenceEndEvent):
                return items
            item_path = path + (len(items),)
            self.locations[item_path] = (event.start_mark.line + 1, event.start_mark.column + 1)
            items.append(self._node(event, item_path))

    def _mapping(self, path: Path):
        result: Dict[str, object] = {}
        while True:
            event = next(self._events)
            if isinstance(event, MappingEndEvent):
                return result
            key = self._key(event, path)
            value_event = next(self._events)
            if key is None:
                self._skip(value_event)
                continue
            key_path = path + (key,)
            if key in result:
                self._problem(event, "yaml/duplicate-key", "key '%s' is already used in this mapping" % key, key_path)
                self._skip(value_event)
                continue
            self.locations[key_path] = (event.start_mark.line + 1, event.start_mark.column + 1)
            result[key] = self._node(value_event, key_path)

    def _key(self, event, path: Path) -> Optional[str]:
        if not isinstance(event, ScalarEvent):
            self._problem(event, "yaml/non-string-key", "a mapping key must be a string", path)
            self._skip(event)
            return None
        self._check_props(event, path)
        if event.style is None and event.value == "<<":
            self._problem(event, "yaml/merge-key", "merge key '<<' is not allowed", path)
            return None
        value = self._scalar(event, path)
        if value is _INVALID:
            return None
        if not isinstance(value, str):
            self._problem(event, "yaml/non-string-key", "key '%s' is not a string; quote it" % event.value, path)
            return None
        return value

    def _scalar(self, event, path: Path):
        text = event.value
        if event.style is not None:
            return text
        if text in ("true", "false"):
            return text == "true"
        if _INT.match(text):
            return int(text)
        if text in _NULLS:
            self._problem(event, "yaml/null", "null or empty value is not allowed", path)
            return _INVALID
        if _FLOAT.match(text):
            self._problem(event, "yaml/float", "'%s' is a floating-point number; write a decimal as a quoted string" % text, path)
            return _INVALID
        tag = self._resolver.resolve(ScalarNode, text, (True, False))
        if tag == _MERGE_TAG:
            self._problem(event, "yaml/merge-key", "merge key '<<' is not allowed", path)
            return _INVALID
        if tag != _STR_TAG or _YAML12_ONLY_NUMBER.match(text) or text in _SHORT_BOOLEANS:
            self._problem(event, "yaml/ambiguous-scalar", "'%s' is read differently by different YAML parsers; quote it" % text, path)
            return _INVALID
        return text


def _has_invalid(value) -> bool:
    if value is _INVALID:
        return True
    if isinstance(value, dict):
        return any(_has_invalid(v) for v in value.values())
    if isinstance(value, list):
        return any(_has_invalid(v) for v in value)
    return False


def load(text: str, file: str, report: Report):
    """Parse ``text``. Return the data, or None when anything was reported."""
    before = len(report)
    reader = _Reader(text, file, report)
    try:
        data = reader.read_stream()
    except yaml.YAMLError as error:
        mark = getattr(error, "problem_mark", None) or getattr(error, "context_mark", None)
        line, column = (mark.line + 1, mark.column + 1) if mark else (1, 1)
        problem = getattr(error, "problem", None) or "not well-formed YAML"
        report.add_at(file, line, column, "yaml/syntax", str(problem), ())
        return None
    report.register(file, reader.locations)
    if len(report) != before or _has_invalid(data):
        return None
    return data
