"""Rules: a typed expression tree, its type checker and its evaluator.

A rule is a mapping with one key, the operator. There are no functions, no
loops and no recursion; a quantifier walks a finite list once. So every rule
has a type that is known before any data exists, and evaluation always ends.
"""

from __future__ import annotations

import datetime
from typing import Dict, Optional, Union

from .findings import Src
from .model import (BOOL, DATE, DECIMAL, INSTANT, INT, NUMERIC, ORDERED, TEXT, FieldT, Fields, Model, Type, equatable, show)
from .values import Dec, parse_date, parse_instant

Scope = Dict[str, Union[Fields, Type]]


class EvalError(Exception):
    """A rule had no value for the given data (for example a date out of range)."""


def operator(expr: dict):
    """Return the operator and operand of an expression node."""
    name = next(iter(expr))
    return name, expr[name]


class Checker:
    """Works out the type of a rule and reports what does not fit."""

    def __init__(self, model: Model) -> None:
        self.model = model
        self.report = model.report

    def check(self, expr: dict, src: Src, scope: Scope) -> Optional[Type]:
        name, arg = operator(expr)
        return getattr(self, "_op_" + name)(arg, src.at(name), scope)

    def expect(self, expr: dict, src: Src, scope: Scope, wanted: Type, what: str) -> bool:
        found = self.check(expr, src, scope)
        if found is None:
            return False
        if found != wanted:
            self.report.add(src, "expr/type", "%s must be %s, found %s" % (what, show(wanted), show(found)))
            return False
        return True

    def assign(self, expr: dict, src: Src, scope: Scope, target: FieldT, what: str) -> bool:
        """The value of ``expr`` is given to a field of type ``target``."""
        kind = self.check(expr, src, scope)
        if kind is None:
            return False
        if kind == target.type or (target.is_optional and kind == target.element):
            return True
        self.report.add(src, "expr/assignment", "%s is %s, but the value given is %s" % (what, show(target.type), show(kind)))
        return False

    def mapping(self, mapping: dict, src: Src, target: Fields, scope: Scope, what: str, skip=(), complete=True) -> bool:
        """A mapping of field names to rules gives the fields of ``target`` their values."""
        fine = True
        for field, expr in mapping.items():
            if field not in target:
                self.report.add(src.at(field), "source/unknown-field", "%s has no field '%s'" % (what, field))
                fine = False
            elif not self.assign(expr, src.at(field), scope, target[field], "field '%s'" % field):
                fine = False
        missing = [f for f, kind in target.items() if kind.required and f not in mapping and f not in skip]
        if complete and missing:
            self.report.add(src, "source/missing-field", "no value is given for %s of %s" % (", ".join(missing), what))
            fine = False
        return fine

    def _same(self, items, src: Src, scope: Scope, allowed, what: str) -> Optional[Type]:
        """All operands share one type, taken from ``allowed`` (a tuple of types, or a test)."""
        kinds = [self.check(item, src.at(index), scope) for index, item in enumerate(items)]
        if None in kinds:
            return None
        first = kinds[0]
        fits = allowed(first) if callable(allowed) else first in allowed
        if not fits:
            self.report.add(src.at(0), "expr/type", "%s cannot be used on %s" % (what, show(first)))
            return None
        for index, kind in enumerate(kinds):
            if kind != first:
                self.report.add(src.at(index), "expr/type",
                                "operands of %s must have one type, found %s and %s" % (what, show(first), show(kind)))
                return None
        return first

    # Literals.
    def _op_bool(self, arg, src, scope):
        return BOOL

    def _op_int(self, arg, src, scope):
        return INT

    def _op_decimal(self, arg, src, scope):
        if Dec.parse(arg) is None:
            self.report.add(src, "expr/literal", "'%s' is not a decimal number" % arg)
            return None
        return DECIMAL

    def _op_text(self, arg, src, scope):
        return TEXT

    def _op_date(self, arg, src, scope):
        if parse_date(arg) is None:
            self.report.add(src, "expr/literal", "'%s' is not a calendar date" % arg)
            return None
        return DATE

    def _op_instant(self, arg, src, scope):
        if parse_instant(arg) is None:
            self.report.add(src, "expr/literal", "'%s' is not a UTC instant" % arg)
            return None
        return INSTANT

    def _op_enum(self, arg, src, scope):
        enum, member = arg.split(".")
        if enum not in self.model.section("enums"):
            self.report.add(src, "ref/unresolved", "no enum named '%s'" % enum)
            return None
        if member not in self.model.enum_members(enum):
            self.report.add(src, "enum/unknown-member", "enum %s has no member '%s'" % (enum, member))
            return None
        return ("enum", enum)

    def _op_ref(self, arg, src, scope):
        parts = arg.split(".")
        if parts[0] not in scope:
            self.report.add(src, "expr/unknown-root",
                            "'%s' is not in scope here; in scope: %s" % (parts[0], ", ".join(sorted(scope)) or "nothing"))
            return None
        current = scope[parts[0]]
        for part in parts[1:]:
            if not isinstance(current, dict):
                if current[0] != "record":
                    self.report.add(src, "expr/unknown-field",
                                    "'%s' is %s and has no field '%s'" % (arg, show(current), part))
                    return None
                current = self.model.record_fields(current[1])
            if part not in current:
                self.report.add(src, "expr/unknown-field", "no field '%s' in '%s'" % (part, arg))
                return None
            current = current[part].type
        if isinstance(current, dict):
            self.report.add(src, "expr/unknown-field", "'%s' names a whole record; name one of its fields" % arg)
            return None
        return current

    # Logic.
    def _all_bool(self, items, src, scope, what):
        results = [self.expect(item, src.at(index), scope, BOOL, "operand of " + what) for index, item in enumerate(items)]
        return BOOL if all(results) else None

    def _op_and(self, arg, src, scope):
        return self._all_bool(arg, src, scope, "and")

    def _op_or(self, arg, src, scope):
        return self._all_bool(arg, src, scope, "or")

    def _op_implies(self, arg, src, scope):
        return self._all_bool(arg, src, scope, "implies")

    def _op_not(self, arg, src, scope):
        return BOOL if self.expect(arg, src, scope, BOOL, "operand of not") else None

    # Comparison.
    def _equality(self, arg, src, scope, what):
        return BOOL if self._same(arg, src, scope, equatable, what) else None

    def _order(self, arg, src, scope, what):
        return BOOL if self._same(arg, src, scope, ORDERED, what) else None

    def _op_eq(self, arg, src, scope):
        return self._equality(arg, src, scope, "eq")

    def _op_ne(self, arg, src, scope):
        return self._equality(arg, src, scope, "ne")

    def _op_lt(self, arg, src, scope):
        return self._order(arg, src, scope, "lt")

    def _op_lte(self, arg, src, scope):
        return self._order(arg, src, scope, "lte")

    def _op_gt(self, arg, src, scope):
        return self._order(arg, src, scope, "gt")

    def _op_gte(self, arg, src, scope):
        return self._order(arg, src, scope, "gte")

    # Arithmetic. There is no division, so every result is exact.
    def _op_add(self, arg, src, scope):
        return self._same(arg, src, scope, NUMERIC, "add")

    def _op_sub(self, arg, src, scope):
        return self._same(arg, src, scope, NUMERIC, "sub")

    def _op_mul(self, arg, src, scope):
        return self._same(arg, src, scope, NUMERIC, "mul")

    def _numeric(self, expr, src, scope, what) -> Optional[Type]:
        kind = self.check(expr, src, scope)
        if kind is not None and kind not in NUMERIC:
            self.report.add(src, "expr/type", "%s needs an int or a decimal, found %s" % (what, show(kind)))
            return None
        return kind

    def _op_neg(self, arg, src, scope):
        return self._numeric(arg, src, scope, "neg")

    def _op_to_decimal(self, arg, src, scope):
        return DECIMAL if self.expect(arg, src, scope, INT, "operand of to_decimal") else None

    def _op_add_days(self, arg, src, scope):
        date_ok = self.expect(arg[0], src.at(0), scope, DATE, "first operand of add_days")
        days_ok = self.expect(arg[1], src.at(1), scope, INT, "second operand of add_days")
        return DATE if date_ok and days_ok else None

    def _op_days_between(self, arg, src, scope):
        return INT if self._same(arg, src, scope, (DATE,), "days_between") else None

    def _op_length(self, arg, src, scope):
        return INT if self.expect(arg, src, scope, TEXT, "operand of length") else None

    # Lists.
    def _list(self, expr, src, scope, what) -> Optional[Type]:
        kind = self.check(expr, src, scope)
        if kind is None:
            return None
        if kind[0] != "list":
            self.report.add(src, "expr/type", "%s needs a list, found %s" % (what, show(kind)))
            return None
        return kind[1]

    def _op_count(self, arg, src, scope):
        return INT if self._list(arg, src, scope, "count") else None

    def _op_contains(self, arg, src, scope):
        element = self._list(arg[0], src.at(0), scope, "contains")
        if element is None:
            return None
        if not equatable(element):
            self.report.add(src.at(0), "expr/type", "contains cannot compare %s" % show(element))
            return None
        return BOOL if self.expect(arg[1], src.at(1), scope, element, "the item looked for") else None

    def _op_one_of(self, arg, src, scope):
        kind = self.check(arg["value"], src.at("value"), scope)
        if kind is None:
            return None
        if not equatable(kind):
            self.report.add(src.at("value"), "expr/type", "one_of cannot compare %s" % show(kind))
            return None
        results = [self.expect(item, src.at("of", index), scope, kind, "an option of one_of")
                   for index, item in enumerate(arg["of"])]
        return BOOL if all(results) else None

    def _bind(self, arg, src, scope, kind) -> Optional[Scope]:
        name = arg["as"]
        if name in scope:
            self.report.add(src.at("as"), "expr/shadowed-name", "'%s' is already in scope; choose another name" % name)
            return None
        if kind is None:
            return None
        inner = dict(scope)
        inner[name] = kind
        return inner

    def _quantifier(self, arg, src, scope, what):
        element = self._list(arg["in"], src.at("in"), scope, what)
        inner = self._bind(arg, src, scope, element)
        if inner is None:
            return None
        return BOOL if self.expect(arg["holds"], src.at("holds"), inner, BOOL, "holds") else None

    def _op_all(self, arg, src, scope):
        return self._quantifier(arg, src, scope, "all")

    def _op_any(self, arg, src, scope):
        return self._quantifier(arg, src, scope, "any")

    def _op_sum(self, arg, src, scope):
        element = self._list(arg["in"], src.at("in"), scope, "sum")
        inner = self._bind(arg, src, scope, element)
        if inner is None:
            return None
        kind = self._numeric(arg["of"], src.at("of"), inner, "sum")
        if kind is not None:
            self.model.sum_types[id(arg)] = kind
        return kind

    # Optional values.
    def _optional(self, expr, src, scope, what) -> Optional[Type]:
        kind = self.check(expr, src, scope)
        if kind is None:
            return None
        if kind[0] != "optional":
            self.report.add(src, "expr/type", "%s needs an optional value, found %s" % (what, show(kind)))
            return None
        return kind[1]

    def _op_present(self, arg, src, scope):
        return BOOL if self._optional(arg, src, scope, "present") else None

    def _op_or_else(self, arg, src, scope):
        kind = self._optional(arg[0], src.at(0), scope, "or_else")
        if kind is None:
            return None
        return kind if self.expect(arg[1], src.at(1), scope, kind, "the fallback of or_else") else None

    def _op_unwrap(self, arg, src, scope):
        kind = self._optional(arg["of"], src.at("of"), scope, "unwrap")
        inner = self._bind(arg, src, scope, kind)
        then_kind = self.check(arg["then"], src.at("then"), inner) if inner is not None else None
        else_kind = self.check(arg["else"], src.at("else"), scope)
        return self._branches(src, [(("then",), then_kind), (("else",), else_kind)])

    def _op_record(self, arg, src, scope):
        name = arg["type"]
        element = self.model.element_type(name)
        if element is None or element.type[0] != "record":
            self.report.add(src.at("type"), "ref/unresolved", "no record type named '%s'" % name)
            return None
        fine = self.mapping(arg["fields"], src.at("fields"), self.model.record_fields(name), scope, name)
        return element.type if fine else None

    # Branches.
    def _branches(self, src, kinds) -> Optional[Type]:
        if any(kind is None for _, kind in kinds):
            return None
        first = kinds[0][1]
        for key, kind in kinds[1:]:
            if kind != first:
                self.report.add(src.at(*key), "expr/type",
                                "every branch must have one type, found %s and %s" % (show(first), show(kind)))
                return None
        return first

    def _op_if(self, arg, src, scope):
        cond_ok = self.expect(arg["cond"], src.at("cond"), scope, BOOL, "cond")
        kinds = [((key,), self.check(arg[key], src.at(key), scope)) for key in ("then", "else")]
        result = self._branches(src, kinds)
        return result if cond_ok else None

    def _op_match(self, arg, src, scope):
        kind = self.check(arg["value"], src.at("value"), scope)
        kinds = [(("cases", member), self.check(branch, src.at("cases", member), scope))
                 for member, branch in arg["cases"].items()]
        if kind is None:
            return None
        if kind[0] != "enum":
            self.report.add(src.at("value"), "expr/type", "match needs an enum value, found %s" % show(kind))
            return None
        members = self.model.enum_members(kind[1])
        complete = True
        for member in arg["cases"]:
            if member not in members:
                self.report.add(src.at("cases", member), "enum/unknown-member", "enum %s has no member '%s'" % (kind[1], member))
                complete = False
        missing = [member for member in members if member not in arg["cases"]]
        if missing:
            self.report.add(src.at("cases"), "enum/non-exhaustive",
                            "match on %s does not cover: %s" % (kind[1], ", ".join(missing)))
            complete = False
        result = self._branches(src, kinds)
        return result if complete else None


class Evaluator:
    """Evaluates a type-checked rule. It reads its inputs and changes nothing."""

    def __init__(self, model: Model) -> None:
        self.model = model

    def value(self, expr: dict, env: dict):
        name, arg = operator(expr)
        return getattr(self, "_op_" + name)(arg, env)

    def _values(self, items, env):
        return [self.value(item, env) for item in items]

    def _op_bool(self, arg, env):
        return arg

    def _op_int(self, arg, env):
        return arg

    def _op_decimal(self, arg, env):
        return Dec.parse(arg)

    def _op_text(self, arg, env):
        return arg

    def _op_date(self, arg, env):
        return parse_date(arg)

    def _op_instant(self, arg, env):
        return arg

    def _op_enum(self, arg, env):
        return arg.split(".")[1]

    def _op_ref(self, arg, env):
        parts = arg.split(".")
        current = env[parts[0]]
        for part in parts[1:]:
            current = current.get(part)
        return current

    def _op_and(self, arg, env):
        return all(self._values(arg, env))

    def _op_or(self, arg, env):
        return any(self._values(arg, env))

    def _op_implies(self, arg, env):
        premise, conclusion = self._values(arg, env)
        return (not premise) or conclusion

    def _op_not(self, arg, env):
        return not self.value(arg, env)

    def _op_eq(self, arg, env):
        left, right = self._values(arg, env)
        return left == right

    def _op_ne(self, arg, env):
        left, right = self._values(arg, env)
        return left != right

    def _op_lt(self, arg, env):
        left, right = self._values(arg, env)
        return left < right

    def _op_lte(self, arg, env):
        left, right = self._values(arg, env)
        return left <= right

    def _op_gt(self, arg, env):
        left, right = self._values(arg, env)
        return left > right

    def _op_gte(self, arg, env):
        left, right = self._values(arg, env)
        return left >= right

    def _op_add(self, arg, env):
        values = self._values(arg, env)
        total = values[0]
        for value in values[1:]:
            total = total + value
        return total

    def _op_sub(self, arg, env):
        left, right = self._values(arg, env)
        return left - right

    def _op_mul(self, arg, env):
        values = self._values(arg, env)
        product = values[0]
        for value in values[1:]:
            product = product * value
        return product

    def _op_neg(self, arg, env):
        return -self.value(arg, env)

    def _op_to_decimal(self, arg, env):
        return Dec(self.value(arg, env), 0)

    def _op_add_days(self, arg, env):
        date, days = self._values(arg, env)
        try:
            return date + datetime.timedelta(days=days)
        except OverflowError:
            raise EvalError("add_days leaves the range of dates (%s plus %d days)" % (date.isoformat(), days)) from None

    def _op_days_between(self, arg, env):
        start, end = self._values(arg, env)
        return (end - start).days

    def _op_length(self, arg, env):
        return len(self.value(arg, env))

    def _op_count(self, arg, env):
        return len(self.value(arg, env))

    def _op_contains(self, arg, env):
        items, item = self._values(arg, env)
        return item in items

    def _op_one_of(self, arg, env):
        return self.value(arg["value"], env) in self._values(arg["of"], env)

    def _each(self, arg, env, body):
        results = []
        for item in self.value(arg["in"], env):
            inner = dict(env)
            inner[arg["as"]] = item
            results.append(self.value(arg[body], inner))
        return results

    def _op_all(self, arg, env):
        return all(self._each(arg, env, "holds"))

    def _op_any(self, arg, env):
        return any(self._each(arg, env, "holds"))

    def _op_sum(self, arg, env):
        total = Dec(0, 0) if self.model.sum_types[id(arg)] == DECIMAL else 0
        for value in self._each(arg, env, "of"):
            total = total + value
        return total

    def _op_present(self, arg, env):
        return self.value(arg, env) is not None

    def _op_or_else(self, arg, env):
        value = self.value(arg[0], env)
        return self.value(arg[1], env) if value is None else value

    def _op_unwrap(self, arg, env):
        value = self.value(arg["of"], env)
        if value is None:
            return self.value(arg["else"], env)
        inner = dict(env)
        inner[arg["as"]] = value
        return self.value(arg["then"], inner)

    def _op_record(self, arg, env):
        record = {name: self.value(expr, env) for name, expr in arg["fields"].items()}
        for name, field in self.model.record_fields(arg["type"]).items():
            if field.is_list:
                record.setdefault(name, [])
        return record

    def _op_if(self, arg, env):
        return self.value(arg["then" if self.value(arg["cond"], env) else "else"], env)

    def _op_match(self, arg, env):
        return self.value(arg["cases"][self.value(arg["value"], env)], env)
