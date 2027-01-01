"""Sentences about a model that several parts of the page need."""

from __future__ import annotations

import re
from typing import Dict, List, Optional, Tuple

from ..cases import Outcome
from ..expr import EvalError, Evaluator, Scope, operator
from ..model import SECTIONS, FieldT, Fields, Model
from ..readable import Reader, article, capital, quoted, words
from ..values import Dec

_LITERALS = ("bool", "int", "decimal", "text", "date", "instant", "enum")


def title(name: str) -> str:
    return capital(words(name))


def who_may(model: Model, command: str) -> str:
    allowed = model.section("commands")[command]["issued_by"]
    if "anyone" in allowed:
        return "anyone"
    who = [article(words(role)) for role in allowed.get("roles", [])] + (["an automation"] if "automation" in allowed else [])
    return ", ".join(who[:-1]) + " or " + who[-1] if len(who) > 1 else who[0]


def who_is(issuer: dict) -> str:
    if "role" in issuer:
        return title(issuer["role"]) + (" (%s)" % issuer["id"] if "id" in issuer else "")
    return "An automation" if "automation" in issuer else "Someone with no role"


def rule_id(file: str, path) -> str:
    """One name for a rule's place in the files, so that a refusal can lead to the rule that caused it."""
    return "%s#%s" % (file, "/".join(str(part) for part in path))


def creates(model: Model, command: str) -> bool:
    first = model.section("commands")[command]["emits"][0]["event"]
    return bool(model.section("events")[first].get("creates"))


def raw(value, field: FieldT, model: Model):
    """A decoded value as a case writes it."""
    if value is None:
        return None
    if field.is_list:
        one = FieldT(field.element, field.scalar)
        return [raw(item, one, model) for item in value]
    if field.element[0] == "record":
        return raw_record(value, model.record_fields(field.element[1]), model)
    if isinstance(value, Dec):
        return Reader(model).shown(value, field)
    return value if isinstance(value, (bool, int, str)) else value.isoformat()


def raw_record(record: dict, fields: Fields, model: Model) -> dict:
    """A decoded record as a case writes it. What is not filled in is left out."""
    written = {name: raw(record.get(name), field, model) for name, field in fields.items()}
    return {name: value for name, value in written.items() if value is not None}


def as_form(value):
    """Data as the page's form holds it: whole numbers as text, because a browser cannot hold every one."""
    if isinstance(value, dict):
        return {name: as_form(item) for name, item in value.items()}
    if isinstance(value, list):
        return [as_form(item) for item in value]
    return str(value) if isinstance(value, int) and not isinstance(value, bool) else value


class Facts:
    """The values a rule looked at, so that a person can see why it gave its answer."""

    def __init__(self, reader: Reader, evaluator: Evaluator) -> None:
        self.reader = reader
        self.evaluator = evaluator

    def of(self, rule: dict, env: dict, scope: Scope, owner: str) -> List[Dict[str, str]]:
        found: Dict[str, str] = {}
        for part in self._parts(rule):
            try:
                found[self.reader.value(part, scope, owner)] = self.reader.shown(self.evaluator.value(part, env), self._field(part, scope))
            except EvalError as error:
                found[self.reader.value(part, scope, owner)] = str(error)
        return [{"label": capital(label), "value": value} for label, value in found.items()]

    def _field(self, part: dict, scope: Scope) -> FieldT:
        if "ref" in part:
            root, *path = part["ref"].split(".")
            fields = scope[root]
            for name in path[:-1]:
                fields = self.reader.model.record_fields(fields[name].type[1])
            return fields[path[-1]]
        return FieldT(self.reader.kind(part, scope))

    def _parts(self, rule: dict) -> List[dict]:
        """The smallest values that the answer turned on. Inside a list, the list stands for its items."""
        name, arg = operator(rule)
        if name in _LITERALS:
            return []
        if name in ("and", "or", "implies"):
            return [part for item in arg for part in self._parts(item)]
        if name == "not":
            return self._parts(arg)
        if name in ("eq", "ne", "lt", "lte", "gt", "gte", "contains"):
            return [item for item in arg if operator(item)[0] not in _LITERALS]
        if name == "if":
            return self._parts(arg["cond"]) + self._parts(arg["then"]) + self._parts(arg["else"])
        inner = {"all": "in", "any": "in", "one_of": "value", "match": "value", "unwrap": "of"}
        if name in inner:
            return [arg[inner[name]]]
        return [arg if name == "present" else rule]


def outcome_line(outcome: Outcome) -> str:
    """What happened, in one line."""
    if outcome.rejected:
        return "Refused: %s" % words(outcome.rejected)
    if not outcome.events:
        return "Accepted, and nothing changed"
    return "Accepted: %s" % ", ".join(words(event) for event, _ in outcome.events)


def thing(aggregate: str, identity: Optional[str]) -> str:
    return words(aggregate) if identity is None else "%s %s" % (words(aggregate), quoted(identity))


def in_words(model: Model, message: str) -> str:
    """A message of the validator with the names in it as words. What is not a name of the model stays as it is."""
    declared = {name for section in SECTIONS for name in model.section(section)}
    message = re.sub(r"^case '[^']*': ", "", message)
    message = re.sub(r"'([a-z][a-z0-9]*(?:[-_][a-z0-9]+)*)'", lambda found: quoted(words(found.group(1))), message)
    message = re.sub(r"\b[A-Z][A-Za-z0-9]*\b", lambda found: words(found.group(0)) if found.group(0) in declared else found.group(0), message)
    return message.replace("invariant ", "the always-true rule ")


def transitions_from(lifecycle: dict, state: str, event: str) -> List[Tuple[int, dict]]:
    return [(index, t) for index, t in enumerate(lifecycle["transitions"]) if t["from"] == state and t["event"] == event]


__all__ = ["Facts", "article", "as_form", "capital", "creates", "in_words", "outcome_line", "quoted", "raw_record", "rule_id", "thing", "title",
           "transitions_from", "who_is", "who_may", "words"]
