"""Rules, types and values as text a person can read. A fixed renderer: the same rule always gives the same words."""

from __future__ import annotations

import re
from typing import Dict, List, Optional, Tuple

from .expr import Checker, Scope, operator
from .findings import Report, Src
from .model import BOOL, DATE, INSTANT, ID, ISSUER, FieldT, Model, Type

_WORD = re.compile(r"[A-Z]+(?=[A-Z][a-z])|[A-Z]?[a-z0-9]+|[A-Z]+[0-9]*|[0-9]+")
_NOWHERE = Src("", ())
_CONDITIONS = ("bool", "and", "or", "not", "implies", "eq", "ne", "lt", "lte", "gt", "gte", "contains", "one_of", "all", "any", "present")
# Words for an order, by what is compared: numbers, dates, moments.
_ORDER = {
    "lt": ("is less than", "is before", "is before"), "lte": ("is at most", "is on or before", "is at or before"),
    "gt": ("is more than", "is after", "is after"), "gte": ("is at least", "is on or after", "is at or after"),
}
_TYPES = {"bool": "yes or no", "int": "a whole number", "decimal": "a number", "text": "text", "date": "a date",
          "instant": "a date and time in UTC", "id": "an identifier"}


def words(name: str) -> str:
    """A declared name as lower-case words."""
    return " ".join(_WORD.findall(name)).lower()


def capital(text: str) -> str:
    return text[:1].upper() + text[1:]


def quoted(text: str) -> str:
    return "“%s”" % text


def article(text: str) -> str:
    return ("an " if text[:1] in "aeio" else "a ") + text


def padded(value, decimals: int) -> str:
    whole, fraction = str(value).split(".")
    return "%s.%s" % (whole, fraction.ljust(decimals, "0"))


class Reader:
    """Puts the rules of one model into words.

    ``says`` reads a yes-or-no rule as a sentence and ``value`` reads any other rule as a phrase. ``owner`` is the
    aggregate that ``state`` belongs to.
    """

    def __init__(self, model: Model) -> None:
        self.model = model
        self._checker = Checker(model)
        self._checker.report = Report()  # used for the types of operands only; the model is checked already

    # Scopes: what a rule may refer to, by where it is written.
    def command_scope(self, name: str) -> Scope:
        aggregate = self.model.section("commands")[name]["aggregate"]
        return {"command": self.model.fields("commands", name), "state": self.model.fields("aggregates", aggregate), ISSUER: {"id": FieldT(ID)}}

    def event_scope(self, name: str) -> Scope:
        aggregate = self.model.section("events")[name]["aggregate"]
        return {"event": self.model.fields("events", name), "state": self.model.fields("aggregates", aggregate)}

    def kind(self, rule: dict, scope: Scope) -> Optional[Type]:
        return self._checker.check(rule, _NOWHERE, scope)

    def knows(self, name: str) -> bool:
        return name in _CONDITIONS or name in _ORDER or hasattr(self, "_value_" + name)

    # Yes-or-no rules.
    def says(self, rule: dict, scope: Scope, owner: str = "") -> str:
        name, arg = operator(rule)
        if name in _ORDER:
            kind = self.kind(arg[0], scope)
            column = {DATE: 1, INSTANT: 2}.get(kind, 0)
            return "%s %s %s" % (self.value(arg[0], scope, owner), _ORDER[name][column], self.value(arg[1], scope, owner))
        said = getattr(self, "_says_" + name, None)
        return said(arg, scope, owner) if said else "%s is yes" % self.value(rule, scope, owner)

    def _part(self, rule: dict, scope: Scope, owner: str) -> str:
        """A yes-or-no rule inside another one, in brackets when it is itself made of parts."""
        text = self.says(rule, scope, owner)
        return "(%s)" % text if operator(rule)[0] in ("and", "or", "implies", "if", "match", "unwrap", "all", "any") else text

    def _says_bool(self, arg, scope, owner):
        return "this is always so" if arg else "this is never so"

    def _says_and(self, arg, scope, owner):
        return ", and ".join(self._part(item, scope, owner) for item in arg)

    def _says_or(self, arg, scope, owner):
        return ", or ".join(self._part(item, scope, owner) for item in arg)

    def _says_implies(self, arg, scope, owner):
        return "if %s, then %s" % (self._part(arg[0], scope, owner), self._part(arg[1], scope, owner))

    def _says_not(self, arg, scope, owner):
        name, inner = operator(arg)
        if name == "present":
            return "%s is not filled in" % self.value(inner, scope, owner)
        if name == "ref":
            return "%s is no" % self.value(arg, scope, owner)
        return "it is not so that %s" % self._part(arg, scope, owner)

    def _says_eq(self, arg, scope, owner):
        return "%s is %s" % (self.value(arg[0], scope, owner), self.value(arg[1], scope, owner))

    def _says_ne(self, arg, scope, owner):
        return "%s is not %s" % (self.value(arg[0], scope, owner), self.value(arg[1], scope, owner))

    def _says_contains(self, arg, scope, owner):
        return "%s include %s" % (self.value(arg[0], scope, owner), self.value(arg[1], scope, owner))

    def _says_one_of(self, arg, scope, owner):
        return "%s is %s" % (self.value(arg["value"], scope, owner), " or ".join(self.value(item, scope, owner) for item in arg["of"]))

    def _says_present(self, arg, scope, owner):
        return "%s is filled in" % self.value(arg, scope, owner)

    def _each(self, arg, scope, owner) -> Tuple[str, str, Scope]:
        return quoted(words(arg["as"])), self.value(arg["in"], scope, owner), self.inner(arg, "in", scope)

    def inner(self, arg: dict, source: str, scope: Scope) -> Scope:
        """The scope inside a rule that gives a name to an item of a list, or to an optional value."""
        kind = self.kind(arg[source], scope)
        return dict(scope, **{arg["as"]: kind[1]})

    def _says_all(self, arg, scope, owner):
        name, items, inner = self._each(arg, scope, owner)
        return "for every %s in %s: %s" % (name, items, self.says(arg["holds"], inner, owner))

    def _says_any(self, arg, scope, owner):
        name, items, inner = self._each(arg, scope, owner)
        return "for at least one %s in %s: %s" % (name, items, self.says(arg["holds"], inner, owner))

    def _says_if(self, arg, scope, owner):
        return "if %s: %s; otherwise: %s" % tuple(self.says(arg[key], scope, owner) for key in ("cond", "then", "else"))

    def _says_match(self, arg, scope, owner):
        return self._matched(arg, scope, owner, self.says)

    def _says_unwrap(self, arg, scope, owner):
        return self._unwrapped(arg, scope, owner, self.says)

    def _matched(self, arg, scope, owner, read):
        cases = "; ".join("%s: %s" % (quoted(words(member)), read(branch, scope, owner)) for member, branch in arg["cases"].items())
        return "depending on %s: %s" % (self.value(arg["value"], scope, owner), cases)

    def _unwrapped(self, arg, scope, owner, read):
        return "when %s is filled in (called %s here): %s; when it is not: %s" % (
            self.value(arg["of"], scope, owner), quoted(words(arg["as"])),
            read(arg["then"], self.inner(arg, "of", scope), owner), read(arg["else"], scope, owner))

    # Values.
    def value(self, rule: dict, scope: Scope, owner: str = "") -> str:
        name, arg = operator(rule)
        if name == "bool":
            return "yes" if arg else "no"
        if name in _CONDITIONS:
            return "whether " + self.says(rule, scope, owner)
        return getattr(self, "_value_" + name)(arg, scope, owner)

    def _operand(self, rule: dict, scope: Scope, owner: str) -> str:
        text = self.value(rule, scope, owner)
        name, arg = operator(rule)
        while name == "to_decimal":
            name, arg = operator(arg)
        return "(%s)" % text if name in ("add", "sub", "if", "match", "unwrap") else text

    def _value_int(self, arg, scope, owner):
        return str(arg)

    def _value_decimal(self, arg, scope, owner):
        return arg

    def _value_date(self, arg, scope, owner):
        return arg

    def _value_instant(self, arg, scope, owner):
        return moment(arg)

    def _value_text(self, arg, scope, owner):
        return quoted(arg) if arg else "empty text"

    def _value_enum(self, arg, scope, owner):
        return quoted(words(arg.split(".")[1]))

    def _value_ref(self, arg, scope, owner):
        root, *path = arg.split(".")
        label = quoted(" › ".join(words(part) for part in path))
        if not isinstance(scope.get(root), dict):  # a name given inside the rule
            return quoted(" › ".join(words(part) for part in [root] + path))
        if root == ISSUER:
            return "the identity of whoever is acting"
        named = {"state": "the %s's %%s" % words(owner), "command": "the given %s", "event": "the event's %s", "self": "its %s",
                 "row": "the row's %s", "parameters": "the %s asked for", "external": "the incoming %s"}
        return named[root] % label

    def _summand(self, rule: dict, scope: Scope, owner: str) -> str:
        """A term of a sum or the left of a difference: bracketed when it is a choice, which would otherwise swallow what follows."""
        text = self.value(rule, scope, owner)
        name, arg = operator(rule)
        while name == "to_decimal":
            name, arg = operator(arg)
        return "(%s)" % text if name in ("if", "match", "unwrap") else text

    def _value_add(self, arg, scope, owner):
        return " plus ".join(self._summand(item, scope, owner) for item in arg)

    def _value_sub(self, arg, scope, owner):
        return "%s minus %s" % (self._summand(arg[0], scope, owner), self._operand(arg[1], scope, owner))

    def _value_mul(self, arg, scope, owner):
        return " times ".join(self._operand(item, scope, owner) for item in arg)

    def _value_neg(self, arg, scope, owner):
        return "minus %s" % self._operand(arg, scope, owner)

    def _value_to_decimal(self, arg, scope, owner):
        return self.value(arg, scope, owner)

    def _value_add_days(self, arg, scope, owner):
        days = self._operand(arg[1], scope, owner)
        return "%s plus %s %s" % (self.value(arg[0], scope, owner), days, "days" if "int" in arg[1] else "in days")

    def _value_days_between(self, arg, scope, owner):
        return "the number of days from %s to %s" % (self.value(arg[0], scope, owner), self.value(arg[1], scope, owner))

    def _value_length(self, arg, scope, owner):
        return "the number of characters in %s" % self.value(arg, scope, owner)

    def _value_count(self, arg, scope, owner):
        return "the number of entries in %s" % self.value(arg, scope, owner)

    def _value_sum(self, arg, scope, owner):
        name, items, inner = self._each(arg, scope, owner)
        return "the total, over every %s in %s, of %s" % (name, items, self.value(arg["of"], inner, owner))

    def _value_or_else(self, arg, scope, owner):
        return "%s (or %s when it is not filled in)" % (self.value(arg[0], scope, owner), self.value(arg[1], scope, owner))

    def _value_record(self, arg, scope, owner):
        parts = "; ".join("%s: %s" % (quoted(words(name)), self.value(rule, scope, owner)) for name, rule in arg["fields"].items())
        return "%s with %s" % (article(words(arg["type"])), parts)

    def _value_if(self, arg, scope, owner):
        return "%s if %s, otherwise %s" % (self._operand(arg["then"], scope, owner), self.says(arg["cond"], scope, owner),
                                           self._operand(arg["else"], scope, owner))

    def _value_match(self, arg, scope, owner):
        return self._matched(arg, scope, owner, self.value)

    def _value_unwrap(self, arg, scope, owner):
        return self._unwrapped(arg, scope, owner, self.value)

    # Types.
    def hint(self, field: FieldT) -> str:
        """What may be filled in, in words."""
        kind = field.element
        if kind[0] == "enum":
            text = "one of " + ", ".join(quoted(words(member)) for member in self.model.enum_members(kind[1]))
        elif kind[0] == "record":
            text = article(words(kind[1]))
        else:
            text = _TYPES[kind[0]] + (self._limits(field.scalar) if field.scalar else "")
        if field.is_list:
            return "a list, each " + text
        return text + "; may be left empty" if field.is_optional else text

    def _limits(self, name: str) -> str:
        decl = self.model.section("values")[name]
        first = " with at most %d decimals" % decl["scale"] if "scale" in decl else ""
        bounds = {"min": "at least %s", "max": "at most %s", "min_length": "at least %s characters", "max_length": "at most %s characters"}
        limits = ["%s" % (bounds[key] % decl[key]) for key in bounds if key in decl]
        pattern = " that matches the pattern %s" % decl["pattern"] if "pattern" in decl else ""
        return first + pattern + "".join(", " + limit for limit in limits)

    # Data.
    def shown(self, value, field: FieldT) -> str:
        """A decoded value as a person writes it."""
        if field.is_list and value is not None:
            one = FieldT(field.element, field.scalar)
            return "; ".join(self.shown(item, one) for item in value) or "none"
        kind = field.element
        if value is None:
            return "not filled in"
        if kind == BOOL:
            return "yes" if value else "no"
        if kind[0] == "record":
            fields = self.model.record_fields(kind[1])
            return ", ".join("%s %s" % (words(name), self.shown(value.get(name), inner)) for name, inner in fields.items())
        if kind[0] == "enum":
            return words(value)
        if kind[0] == "decimal" and field.scalar:
            return padded(value, self.model.section("values")[field.scalar]["scale"])
        return moment(value) if kind == INSTANT else str(value)

    def rows(self, value, field: FieldT, label: str) -> List[Tuple[str, str]]:
        """A value as (label, text) lines: a record gives a line for each of its fields."""
        if field.element[0] != "record" or field.is_list or value is None:
            return [(label, self.shown(value, field))]
        lines: List[Tuple[str, str]] = []
        for name, inner in self.model.record_fields(field.element[1]).items():
            lines += self.rows(value.get(name), inner, "%s › %s" % (label, words(name)))
        return lines

    def lines(self, record: Dict[str, object], fields: Dict[str, FieldT]) -> List[Tuple[str, str]]:
        return [line for name, field in fields.items() for line in self.rows(record.get(name), field, words(name))]

    def shown_record(self, record: Dict[str, object], fields: Dict[str, FieldT]) -> str:
        return ", ".join("%s %s" % line for line in self.lines(record, fields))


def moment(text: str) -> str:
    return text.replace("T", " ").replace("Z", " UTC")
