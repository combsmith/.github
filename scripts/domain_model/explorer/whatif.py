"""What if a rule were different: the rules that can be changed, a change as an edit to the file's text, and the comparison."""

from __future__ import annotations

import difflib
from collections import Counter
from typing import Dict, Iterator, List, Optional, Tuple

from .. import strict_yaml, yaml_text
from ..cases import Outcome, Problem
from ..expr import EvalError, Scope, operator
from ..findings import Report
from ..model import ORDERED, Model
from ..readable import Reader
from ..values import Dec
from .play import Player
from .wording import capital, in_words, outcome_line, quoted, rule_id, title, who_may, words
from .workspace import Loaded, RequestError, Texts

_ORDERS = {"lt": ("is less than", "is before"), "lte": ("is at most", "is on or before"), "eq": ("is", "is"), "ne": ("is not", "is not"),
           "gte": ("is at least", "is on or after"), "gt": ("is more than", "is after")}
_LITERALS = ("int", "decimal", "date", "instant", "text", "enum", "bool")
_WORDS = ("text", "pattern")  # spaces at their ends mean something
_LIMITS = {"min": "Lowest allowed", "max": "Highest allowed", "min_length": "Fewest characters", "max_length": "Most characters",
           "scale": "Most decimals", "pattern": "Pattern"}


# The rules that can be changed.

def changeable(model: Model) -> List[dict]:
    """Every rule, limit and permission of the model, with the parts of each that can be changed in place."""
    return list(_Catalogue(model).all())


class _Catalogue:
    def __init__(self, model: Model) -> None:
        self.model = model
        self.reader = Reader(model)

    def all(self) -> Iterator[dict]:
        for name, decl in self.model.section("commands").items():
            yield from self._command(name, decl)
        for name, decl in self.model.section("aggregates").items():
            yield from self._aggregate(name, decl)
        for name, decl in self.model.section("policies").items():
            if "when" in decl:
                scope = self.reader.event_scope(decl["event"])
                if "reads" in decl:
                    scope["row"] = self.model.fields("read_models", decl["reads"]["read_model"])
                yield self._rule(("policies", name, "when"), decl["when"], scope, "", title(name), "When it acts")
        for name, decl in self.model.section("values").items():
            yield from self._value(name, decl)

    def _command(self, name: str, decl: dict) -> Iterator[dict]:
        path: Tuple[object, ...] = ("commands", name)
        scope = self.reader.command_scope(name)
        owner = decl["aggregate"]
        yield dict(self._entry(path + ("issued_by",), title(name), "Who may do this", capital(who_may(self.model, name)), decl["issued_by"]),
                   permission=decl["issued_by"])
        for index, rule in enumerate(decl.get("requires", [])):
            yield dict(self._rule(path + ("requires", index, "rule"), rule["rule"], scope, owner, title(name), title(rule["name"])),
                       description=rule.get("description", ""))
        for index, emit in enumerate(decl["emits"]):
            here = path + ("emits", index)
            if "when" in emit:
                yield self._rule(here + ("when",), emit["when"], scope, owner, title(name), "When %s is recorded" % quoted(title(emit["event"])))
            for field, rule in emit["with"].items():
                controls = self._controls(here + ("with", field), rule, scope, owner, None)
                if controls:
                    entry = self._entry(here + ("with", field), title(name), "How %s is worked out" % quoted(words(field)),
                                        capital(self.reader.value(rule, scope, owner)), rule)
                    yield dict(entry, controls=controls)

    def _aggregate(self, name: str, decl: dict) -> Iterator[dict]:
        path: Tuple[object, ...] = ("aggregates", name)
        scope: Scope = {"state": self.model.fields("aggregates", name)}
        for index, rule in enumerate(decl.get("invariants", [])):
            yield self._rule(path + ("invariants", index, "rule"), rule["rule"], scope, name, title(name), "Always: " + words(rule["name"]))
        for index, t in enumerate(decl.get("lifecycle", {}).get("transitions", [])):
            if "guard" in t:
                yield self._rule(path + ("lifecycle", "transitions", index, "guard"), t["guard"], self.reader.event_scope(t["event"]), name, title(name),
                                 "%s: from %s to %s" % (title(t["event"]), words(t["from"]), words(t["to"])))

    def _value(self, name: str, decl: dict) -> Iterator[dict]:
        path: Tuple[object, ...] = ("values", name)
        for index, rule in enumerate(decl.get("invariants", [])):
            yield self._rule(path + ("invariants", index, "rule"), rule["rule"], {"self": self.model.record_fields(name)}, name, title(name),
                             "Always: " + words(rule["name"]))
        controls = [{"path": list(path + (key,)), "kind": "literal", "type": "text", "label": label, "value": str(decl[key]), "options": []}
                    for key, label in _LIMITS.items() if key in decl]
        if controls:
            entry = self._entry(path, "Limits", title(name), capital(self.reader.hint(self.model.element_type(name))), None)
            yield dict(entry, controls=controls, description=decl.get("description", ""))

    def _entry(self, path: Tuple[object, ...], group: str, name: str, text: str, rule) -> dict:
        return {"id": rule_id(self.model.file, path), "file": self.model.file, "path": list(path), "group": group, "title": name, "text": text,
                "description": "", "yaml": "" if rule is None else yaml_text.flow(rule), "permission": None, "controls": [], "off": False}

    def _rule(self, path: Tuple[object, ...], rule: dict, scope: Scope, owner: str, group: str, name: str) -> dict:
        entry = self._entry(path, group, name, capital(self.reader.says(rule, scope, owner)), rule)
        return dict(entry, controls=self._controls(path, rule, scope, owner, None), off=rule != {"bool": True})

    def _controls(self, path: Tuple[object, ...], rule: dict, scope: Scope, owner: str, about: Optional[str]) -> List[dict]:
        """The comparisons and fixed values inside a rule, each named by the part of the rule it is in."""
        name, arg = operator(rule)
        here = path + (name,)
        if name in _LITERALS:
            return [self._literal(here, name, arg, about or "Value")]
        controls = []
        if name in _ORDERS:
            about = capital(self.reader.says(rule, scope, owner))
            kind = self.reader.kind(arg[0], scope)
            column = 1 if kind in ORDERED[2:] else 0
            options = [{"value": key, "label": said[column]} for key, said in _ORDERS.items() if kind in ORDERED or key in ("eq", "ne")]
            controls.append({"path": list(here), "kind": "operator", "type": "choice", "label": about, "value": name, "options": options})
        for step, part, inner, label in self._inside(name, arg, scope):
            if label is None and name in ("mul", "add", "sub", "add_days"):
                label = capital(self.reader.value(rule, scope, owner))
            controls += self._controls(here + step, part, inner, owner, label or about)
        return controls

    def _inside(self, name: str, arg, scope: Scope) -> Iterator[Tuple[tuple, dict, Scope, Optional[str]]]:
        """The rules directly inside a rule: where, the rule, its scope, and a name for a value there."""
        if name == "ref":
            return
        if name == "match":
            yield ("value",), arg["value"], scope, None
            for member, branch in arg["cases"].items():
                yield ("cases", member), branch, scope, "For %s" % quoted(words(member))
        elif name == "record":
            for field, rule in arg["fields"].items():
                yield ("fields", field), rule, scope, capital(words(field))
        elif isinstance(arg, list):
            for index, item in enumerate(arg):
                yield (index,), item, scope, None
        elif name == "one_of":
            yield ("value",), arg["value"], scope, None
            for index, item in enumerate(arg["of"]):
                yield ("of", index), item, scope, "One of the allowed values"
        elif name in ("all", "any", "sum", "unwrap"):
            source, inside = {"unwrap": ("of", "then"), "sum": ("in", "of")}.get(name, ("in", "holds"))
            yield (source,), arg[source], scope, None
            yield (inside,), arg[inside], self.reader.inner(arg, source, scope), None
            if name == "unwrap":
                yield ("else",), arg["else"], scope, "When it is not filled in"
        elif name == "if":
            yield ("cond",), arg["cond"], scope, None
            yield ("then",), arg["then"], scope, "If so"
            yield ("else",), arg["else"], scope, "If not"
        else:
            yield (), arg, scope, None

    def _literal(self, path: Tuple[object, ...], name: str, value, label: str) -> dict:
        options = []
        if name == "enum":
            enum = value.split(".")[0]
            options = [{"value": "%s.%s" % (enum, member), "label": words(member)} for member in self.model.enum_members(enum)]
        elif name == "bool":
            options = [{"value": "true", "label": "always"}, {"value": "false", "label": "never"}]
            value = "true" if value else "false"
        return {"path": list(path), "kind": "literal", "type": "choice" if options else name, "label": label, "value": str(value), "options": options}


# A change.

def changed(texts: Texts, edits: List[dict]) -> Texts:
    """The texts with the person's edits made. The files on disk are not touched.

    Every path is a path in the texts as given, so the deepest edit is made first: an edit can rename a key above it.
    """
    result = dict(texts)
    for edit in edits:
        file = edit.get("file") if isinstance(edit, dict) else None
        if not isinstance(file, str) or file not in result or not isinstance(edit.get("path"), list) or not edit["path"]:
            raise RequestError("The change does not name a place in the model.")
    for edit in sorted(edits, key=lambda edit: -len(edit["path"])):
        file = edit["file"]
        try:
            result[file] = _edited(result[file], file, edit)
        except yaml_text.NoSuchPath as missing:
            raise RequestError("The change does not fit the model: %s." % missing) from None
    return result


def _edited(text: str, file: str, edit: dict) -> str:
    path, kind, value = edit["path"], edit.get("kind"), edit.get("value")
    if kind == "operator" and value in _ORDERS:
        return yaml_text.rename(text, path, value)
    if kind == "off":
        return yaml_text.replace(text, path, {"bool": True})
    if kind == "permission" and isinstance(value, dict):
        return yaml_text.replace(text, path, _permission(value))
    if kind == "rule" and isinstance(value, str):
        report = Report()
        rule = strict_yaml.load(value, file, report)
        if rule is None:
            raise RequestError("The rule cannot be read: %s." % "; ".join(report.messages()))
        return yaml_text.replace(text, path, rule)
    if kind == "literal" and isinstance(value, str):
        return yaml_text.replace(text, path, _literal(text, file, path, value if path[-1] in _WORDS else value.strip()))
    raise RequestError("This kind of change is not known.")


def _permission(value: dict) -> dict:
    if value.get("anyone") is True:
        return {"anyone": True}
    roles = value.get("roles")
    allowed: dict = {"roles": [str(role) for role in roles]} if isinstance(roles, list) and roles else {}
    if value.get("automation") is True:
        allowed["automation"] = True
    if not allowed:
        raise RequestError("Someone has to be allowed to do this. Choose a role, an automation or anyone.")
    return allowed


def _literal(text: str, file: str, path: list, value: str):
    """What was typed, written the way the value it replaces is written."""
    node = strict_yaml.load(text, file, Report())
    for part in path:
        try:
            node = node[part]
        except (KeyError, IndexError, TypeError):
            raise yaml_text.NoSuchPath("nothing is at /%s" % "/".join(str(step) for step in path)) from None
    if isinstance(node, bool):
        if value not in ("true", "false"):
            raise RequestError("Choose always or never.")
        return value == "true"
    if isinstance(node, int):
        try:
            return int(value)
        except ValueError:
            raise RequestError("%s is not a whole number." % quoted(value)) from None
    decimals = len(node.split(".")[1]) if path[-1] not in _WORDS and isinstance(node, str) and Dec.parse(node) is not None else 0
    if decimals and value.lstrip("-").isdigit():
        return "%s.%s" % (value, "0" * decimals)
    return value


def difference(before: Texts, after: Texts) -> str:
    """The change to the files, as a reviewer would see it."""
    lines: List[str] = []
    for name in sorted(after):
        lines += difflib.unified_diff(before[name].splitlines(True), after[name].splitlines(True), "before/" + name, "after/" + name)
    return "".join(line if line.endswith("\n") else line + "\n" for line in lines)


# The comparison.

def compare(before: Loaded, after: Loaded, start: Optional[dict], steps: List[dict]) -> dict:
    """The same session, and every case, on the model as it is and as it would be."""
    return {"session": _sessions(before.model, after.model, start, steps), "cases": _cases(before, after)}


def _sessions(before: Model, after: Model, start: Optional[dict], steps: List[dict]) -> List[dict]:
    told = [_played(model, start, steps) for model in (before, after)]
    pairs = []
    for index, step in enumerate(steps):
        old, new = told[0][index], told[1][index]
        pairs.append({"label": old["label"], "who": old["who"], "before": old, "after": new, "same": old == new})
    return pairs


def _played(model: Model, start: Optional[dict], steps: List[dict]) -> List[dict]:
    player = Player(model)
    try:
        world = player.start(start)
    except (Problem, EvalError) as broken:
        broken_start = {"label": "", "who": "", "result": "broken", "headline": "The history is not possible under these rules", "why": in_words(model, str(broken)),
                        "facts": [], "events": [], "changes": [], "rule": None, "problems": []}
        return [dict(broken_start, label=title(str(step.get("command")))) for step in steps]
    return [turn.shown for turn in player.turns(world, steps)]


def _cases(before: Loaded, after: Loaded) -> dict:
    """The cases whose outcome changes, and the ones that no longer get the outcome they expect."""
    changes = []
    for key, old in before.runner.gave.items():
        new = after.runner.gave[key]
        body = before.model.slices[key[0]][0]
        told = [_told(before.model, body, old), _told(after.model, body, new)]
        fails = (key in before.runner.failed, key in after.runner.failed)
        if told[0] != told[1] or old != new or fails[0] != fails[1]:
            slice_name, case = key
            part = "lines" if told[0]["lines"] != told[1]["lines"] else "state"
            lines = [_apart(side[part], other[part]) for side, other in ((told[0], told[1]), (told[1], told[0]))]
            changes.append({"slice": slice_name, "case": case, "label": title(case), "about": title(slice_name), "before": dict(told[0], lines=lines[0]),
                            "after": dict(told[1], lines=lines[1]), "fails": fails[1]})
    return {"total": len(before.runner.gave), "changed": changes}


def _apart(side: List[str], other: List[str]) -> List[str]:
    """The lines of one side that the other lacks, each repeat counted. When only their order differs, the whole sequence."""
    left = Counter(other)
    lacking = []
    for line in side:
        if left[line] > 0:
            left[line] -= 1
        else:
            lacking.append(line)
    return lacking if lacking or side == other else list(side)


def _told(model: Model, body: dict, gave: Tuple[str, object]) -> Dict[str, object]:
    """What the rules gave for a case, as a line and its details."""
    kind, result = gave
    reader = Reader(model)
    if kind == "problem":
        return {"result": "broken", "headline": "The rules break here, or the case no longer fits", "lines": [capital(in_words(model, str(result)))], "state": []}
    if kind == "rows":
        fields = model.fields("read_models", body["read_model"])
        return {"result": "rows", "headline": "%d %s" % (len(result), "row" if len(result) == 1 else "rows"), "lines": [reader.shown_record(row, fields) for row in result], "state": []}
    if isinstance(result, Outcome):
        lines = ["%s: %s" % (title(event), reader.shown_record(record, model.fields("events", event))) for event, record in result.events]
        aggregate = model.section("commands")[body["command"]]["aggregate"]
        state = ["%s: %s" % (capital(label), value) for label, value in reader.lines(result.state or {}, model.fields("aggregates", aggregate))]
        return {"result": "refused" if result.rejected else "accepted", "headline": outcome_line(result), "lines": lines, "state": state}
    lines = ["%s: %s" % (title(name), reader.shown_record(data, model.fields("commands", name))) for name, data in result]
    return {"result": "commands", "headline": "Sends %s" % " and ".join(words(name) for name, _ in result) if result else "Sends nothing", "lines": lines, "state": []}
