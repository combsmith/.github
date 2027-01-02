"""Edits to the text of a model file, and data written as strict YAML.

An edit changes only the characters it is about: comments, order and layout stay as their author wrote them, so the
difference a person reviews is the change and nothing else.
"""

from __future__ import annotations

import re
from typing import List, Optional, Tuple

import yaml
from yaml.nodes import MappingNode, Node, ScalarNode, SequenceNode

from . import strict_yaml
from .findings import Report

_PLAIN = re.compile(r"[A-Za-z][A-Za-z0-9_.-]*\Z")
_ESCAPES = {'"': '\\"', "\\": "\\\\", "\n": "\\n", "\t": "\\t"}
_WIDTH = 100


class NoSuchPath(Exception):
    """The text holds nothing at the path of an edit."""


# Writing data.

def _quoted(text: str) -> str:
    shown = []
    for char in text:
        if char in _ESCAPES:
            shown.append(_ESCAPES[char])
        elif char.isprintable() and char != "\ufeff":
            shown.append(char)
        else:
            shown.append("\\U%08x" % ord(char))
    return '"%s"' % "".join(shown)


def _scalar(value) -> str:
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, int):
        return str(value)
    plain = _PLAIN.match(value) and strict_yaml.load(value, "", Report()) == value
    return value if plain else _quoted(value)


def flow(value) -> str:
    """The value on one line."""
    if isinstance(value, dict):
        return "{ %s }" % ", ".join("%s: %s" % (_scalar(key), flow(item)) for key, item in value.items()) if value else "{}"
    if isinstance(value, list):
        return "[%s]" % ", ".join(flow(item) for item in value)
    return _scalar(value)


def block(value) -> List[str]:
    """The value as lines: short parts on one line, longer ones indented under their key."""
    lines: List[str] = []
    if isinstance(value, dict) and value:
        for key, item in value.items():
            name = _scalar(key) + ":"
            short = flow(item)
            events = isinstance(item, list) and any(isinstance(part, dict) for part in item)
            if not isinstance(item, (dict, list)) or (len(name) + len(short) < _WIDTH and not events):
                lines.append("%s %s" % (name, short))
            else:
                lines += [name] + ["  " + line for line in block(item)]
        return lines
    if isinstance(value, list) and value:
        for item in value:
            first, *rest = block(item)
            lines += ["- " + first] + ["  " + line for line in rest]
        return lines
    return [flow(value)]


# Finding and changing text.

def _find(text: str, path) -> Tuple[Optional[ScalarNode], Node]:
    """The key node, if the path ends at a key, and the value node."""
    key: Optional[ScalarNode] = None
    node = yaml.compose(text, Loader=yaml.SafeLoader)
    for part in path:
        found = None
        if isinstance(node, MappingNode):
            found = next(((k, v) for k, v in node.value if k.value == part), None)
        elif isinstance(node, SequenceNode) and isinstance(part, int) and 0 <= part < len(node.value):
            found = (None, node.value[part])
        if found is None:
            raise NoSuchPath("nothing is at /%s" % "/".join(str(step) for step in path))
        key, node = found
    return key, node


def _end(text: str, node: Node) -> int:
    """Where the node's own text ends. A block's end mark is past the blank lines and comments that follow it."""
    if isinstance(node, (MappingNode, SequenceNode)) and not node.flow_style:
        last = node.value[-1]
        return _end(text, last[1] if isinstance(last, tuple) else last)
    end = node.end_mark.index
    return len(text[:end].rstrip()) if isinstance(node, ScalarNode) and node.style in ("|", ">") else end


def _kept_end(text: str, node: Node) -> int:
    """Where the node's text ends, counting the blank lines that a keep-style block scalar (`|+`, `>+`) owns."""
    if isinstance(node, (MappingNode, SequenceNode)) and not node.flow_style:
        last = node.value[-1]
        return _kept_end(text, last[1] if isinstance(last, tuple) else last)
    if isinstance(node, ScalarNode) and node.style in ("|", ">") and re.match(r"[|>][0-9]*\+", text[node.start_mark.index:node.start_mark.index + 3]):
        return node.end_mark.index
    return _end(text, node)


def replace(text: str, path, value) -> str:
    """The text with the value at the path replaced, written on one line."""
    key, node = _find(text, path)
    start, end = node.start_mark.index, _end(text, node)
    rest = text[end:].split("\n")[0].strip()
    inline = bool(rest) and not rest.startswith("#")  # more flow syntax follows the value on its line: a note moved there would hide it
    if key is not None and key.end_mark.line != node.start_mark.line and not inline:
        between = text[key.end_mark.index:start]
        comment = between[between.index("#"):].split("\n")[0].rstrip() if "#" in between else ""  # a note on the key's line stays
        if "#" in text[end:].split("\n")[0]:  # the value's own line already has a note
            comment = ""
        return text[:key.end_mark.index] + ": " + flow(value) + ("  " + comment if comment else "") + text[end:]
    return text[:start] + flow(value) + text[end:]


def rename(text: str, path, name: str) -> str:
    """The text with the last key of the path renamed."""
    key, _ = _find(text, path)
    if key is None:
        raise NoSuchPath("/%s does not end at a key" % "/".join(str(step) for step in path))
    return text[:key.start_mark.index] + _scalar(name) + text[key.end_mark.index:]


def append(text: str, path, item) -> str:
    """The text with one more item at the end of the list at the path."""
    _, node = _find(text, path)
    if not isinstance(node, SequenceNode):
        raise NoSuchPath("/%s is not a list" % "/".join(str(step) for step in path))
    if node.flow_style:
        at = _end(text, node.value[-1]) if node.value else node.start_mark.index + 1
        return text[:at] + (", " if node.value else "") + flow(item) + text[at:]
    newline = "\r\n" if "\r\n" in text else "\n"
    indent = " " * node.start_mark.column
    first, *rest = block(item)
    added = newline.join([indent + "- " + first] + [indent + "  " + line for line in rest]) + newline
    kept = _kept_end(text, node)
    if kept > 0 and text[kept - 1] == "\n" and kept != _end(text, node):  # a keep scalar already ends at a line start
        return text[:kept] + added + text[kept:]
    after = text.find("\n", kept)
    if after < 0:
        return text + newline + added
    return text[:after + 1] + added + text[after + 1:]
