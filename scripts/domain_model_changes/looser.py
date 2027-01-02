"""Whether a changed rule only got looser.

Comparing two rules in general is hard, and this does not try. Both are brought into one normal form, and then a small
set of sound steps looks for a proof that whatever makes one true makes the other true. No proof means "unclear",
never "the same". The proof assumes that a field means the same in both versions; a changed field is reported elsewhere.
"""

from __future__ import annotations

from fractions import Fraction
from typing import Dict, FrozenSet, List, Optional, Tuple

from domain_model.expr import operator
from domain_model.values import Dec

SAME, LOOSER, TIGHTER, UNCLEAR = "same", "looser", "tighter", "unclear"
Form = Tuple[object, ...]
TRUE: Form = ("lit", "bool", True)
FALSE: Form = ("lit", "bool", False)
ALWAYS = {"bool": True}  # a guard or a condition that is not written

_LITERALS = ("int", "text", "date", "instant", "enum")
# Operators kept as they are, over operands in normal form. Any operator not handled here or below is an error, not a guess.
_OPAQUE = ("contains", "length", "count", "present", "or_else", "sub", "neg", "to_decimal", "add_days", "days_between")

_SOMETIMES = ("if", "match", "unwrap", "or_else", "all", "any", "sum")


def _ordered(items) -> list:
    return sorted(set(items), key=repr)


def _merged(kind: str, parts: List[Form]) -> List[Form]:
    """Put the listed values of one term together: "a or b" in an "or", "neither a nor b" in an "and"."""
    listed: Dict[Form, set] = {}
    others = []
    for part in parts:
        member = part if kind == "or" else part[1] if part[0] == "not" else ()
        if member[:1] == ("in",):
            listed.setdefault(member[1], set()).update(member[2])
        else:
            others.append(part)
    joined = [("in", term, tuple(_ordered(members))) for term, members in listed.items()]
    return others + (joined if kind == "or" else [("not", member) for member in joined])


def _may_fail(form) -> FrozenSet[Form]:
    """The parts that may have no value: adding days can leave the range of dates.

    What is worked out only sometimes counts as a whole, so that taking a part out of it is not taken for no change.
    """
    if not isinstance(form, tuple):
        return frozenset()
    found = frozenset(part for child in form for part in _may_fail(child))
    if form[:1] == ("add_days",):
        return found | {form}
    return frozenset((form,)) if found and form[0] in _SOMETIMES else found


def _junction(kind: str, parts) -> Form:
    """An "and" or an "or": flat, without repeats, in one order."""
    unit, zero = (TRUE, FALSE) if kind == "and" else (FALSE, TRUE)
    flat = []
    for part in parts:
        flat += part[1:] if part[0] == kind else [part]
    flat = _merged(kind, flat)
    kept = _ordered(part for part in flat if part != unit)
    if zero in kept:
        kept = [zero] + [part for part in kept if _may_fail(part)]  # each operand is worked out, also when it cannot matter
    if len(kept) < 2:
        return kept[0] if kept else unit
    return (kind,) + tuple(kept)


def _is_int(form: Form) -> bool:
    return form[:2] == ("lit", "int")


def _less(left: Form, right: Form, strict: bool) -> Form:
    """left < right, or left <= right. Against a whole number, "<" is written as "<="."""
    if strict and _is_int(right):
        return ("le", left, ("lit", "int", right[2] - 1))
    if strict and _is_int(left):
        return ("le", ("lit", "int", left[2] + 1), right)
    return ("lt" if strict else "le", left, right)


def _equal(left: Form, right: Form) -> Form:
    if left[0] == "lit" and right[0] != "lit":
        left, right = right, left
    if right[:2] == ("lit", "bool"):
        return left if right[2] else negated(left)
    if right[0] == "lit":
        return ("in", left, (right,))
    return ("eq",) + tuple(sorted((left, right), key=repr))


def negated(form: Form) -> Form:  # NOSONAR(S8495) a form is as long as its rule
    kind = form[0]
    if form in (TRUE, FALSE):
        return FALSE if form == TRUE else TRUE
    if kind in ("and", "or"):
        return _junction("or" if kind == "and" else "and", [negated(part) for part in form[1:]])
    if kind in ("lt", "le"):
        return _less(form[2], form[1], kind == "le")
    if kind == "not":
        return form[1]
    if kind in ("all", "any"):
        return ("any" if kind == "all" else "all", form[1], negated(form[2]))
    if kind in ("if", "unwrap"):
        return (kind, form[1], negated(form[2]), negated(form[3]))
    if kind == "match":
        return (kind, form[1], tuple((member, negated(branch)) for member, branch in form[2]))
    return ("not", form)


def normal(expr: dict, bound: Optional[Dict[str, str]] = None) -> Form:  # NOSONAR(S8495) a form is as long as its rule
    """The normal form: one spelling for rules that plainly mean the same. Bound names are replaced by their depth."""
    bound = bound or {}
    name, arg = operator(expr)
    if name == "bool":
        return TRUE if arg else FALSE
    if name == "decimal":
        value = Dec.parse(arg)
        return ("lit", name, Fraction(value.units, 10 ** value.scale))
    if name in _LITERALS:
        return ("lit", name, arg)
    if name == "ref":
        root, dot, rest = arg.partition(".")
        return ("ref", bound.get(root, root) + dot + rest)
    if name in ("all", "any", "sum", "unwrap"):
        depth = "$%d" % len(bound)
        inner = dict(bound, **{arg["as"]: depth})
        if name == "unwrap":
            return (name, normal(arg["of"], bound), normal(arg["then"], inner), normal(arg["else"], bound))
        return (name, normal(arg["in"], bound), normal(arg["of" if name == "sum" else "holds"], inner))
    if name == "if":
        return (name,) + tuple(normal(arg[key], bound) for key in ("cond", "then", "else"))
    if name == "match":
        return (name, normal(arg["value"], bound), tuple(sorted((member, normal(branch, bound)) for member, branch in arg["cases"].items())))
    if name == "record":
        return (name, arg["type"], tuple(sorted((field, normal(value, bound)) for field, value in arg["fields"].items())))
    if name == "one_of":
        value = normal(arg["value"], bound)
        return _junction("or", [_equal(value, normal(option, bound)) for option in arg["of"]])
    parts = [normal(item, bound) for item in (arg if isinstance(arg, list) else [arg])]
    if name in ("and", "or"):
        return _junction(name, parts)
    if name == "implies":
        return _junction("or", [negated(parts[0]), parts[1]])
    if name == "not":
        return negated(parts[0])
    if name in ("eq", "ne"):
        return _equal(*parts) if name == "eq" else negated(_equal(*parts))
    if name in ("lt", "lte"):
        return _less(parts[0], parts[1], name == "lt")
    if name in ("gt", "gte"):
        return _less(parts[1], parts[0], name == "gt")
    if name in ("add", "mul"):
        flat = [piece for part in parts for piece in (part[1:] if part[0] == name else (part,))]
        return (name,) + tuple(sorted(flat, key=repr))
    if name in _OPAQUE:
        return (name,) + tuple(parts)
    raise ValueError("no comparison is defined for the operator '%s'" % name)


def _holds(low: Form, high: Form, strict: bool) -> bool:
    """Whether literal ``low`` is below (or equal to) literal ``high``."""
    return low[1] == high[1] and (low[2] < high[2] or (not strict and low[2] == high[2]))


def _bounded(member: Form, limit: Form, term: Form) -> bool:
    """Whether the literal ``member``, standing for ``term``, satisfies the comparison ``limit``."""
    low, high = (member if side == term else side for side in limit[1:])
    return low[0] == high[0] == "lit" and _holds(low, high, limit[0] == "lt")


class _Prover:
    """Looks for a proof. Each pair of parts is looked at once, so the work is bounded by the product of their sizes."""

    def __init__(self) -> None:
        self._known: Dict[Tuple[Form, Form], bool] = {}

    def implies(self, a: Form, b: Form) -> bool:
        if a == b or a == FALSE or b == TRUE:
            return True
        if (a, b) not in self._known:
            self._known[(a, b)] = self._step(a, b)
        return self._known[(a, b)]

    def _step(self, a: Form, b: Form) -> bool:
        if a[0] == "or":
            return all(self.implies(part, b) for part in a[1:])
        if b[0] == "and":
            return all(self.implies(a, part) for part in b[1:])
        if a[0] == "and" and any(self.implies(part, b) for part in a[1:]):
            return True
        if b[0] == "or":
            return any(self.implies(a, part) for part in b[1:])
        if a[0] == b[0] == "not":
            return self.implies(b[1], a[1])
        if a[0] == "in":
            return self._member(a, b)
        if a[0] in ("lt", "le") and b[0] in ("lt", "le"):
            return self._limit(a, b)
        if a[0] == b[0] and a[0] in ("all", "any") and a[1] == b[1]:
            return self.implies(a[2], b[2])
        if a[0] == b[0] and a[0] in ("if", "unwrap") and a[1] == b[1]:
            return self.implies(a[2], b[2]) and self.implies(a[3], b[3])
        if a[0] == b[0] == "match" and a[1] == b[1]:
            old, new = dict(a[2]), dict(b[2])
            return set(old) == set(new) and all(self.implies(old[member], new[member]) for member in old)
        return False

    @staticmethod
    def _member(a: Form, b: Form) -> bool:
        term, members = a[1], a[2]
        if b[0] == "in" and b[1] == term:
            return set(members) <= set(b[2])
        if b[0] == "not" and b[1][0] == "in" and b[1][1] == term:
            return not set(members) & set(b[1][2])
        return b[0] in ("lt", "le") and term in b[1:] and all(_bounded(member, b, term) for member in members)

    @staticmethod
    def _limit(a: Form, b: Form) -> bool:
        strict = a[0] == "le" and b[0] == "lt"  # "<=" gives "<" only with room to spare
        if a[1] == b[1] and a[2] == b[2]:
            return not strict
        if a[1] == b[1] and a[2][0] == b[2][0] == "lit":
            return _holds(a[2], b[2], strict)
        return a[2] == b[2] and a[1][0] == b[1][0] == "lit" and _holds(b[1], a[1], strict)


def same(old: dict, new: dict) -> bool:
    """Whether two rules or values are the same in normal form."""
    return normal(old) == normal(new)


def compare(old: dict, new: dict) -> str:
    """SAME, LOOSER (all that was true still is), TIGHTER (nothing else is true now; whether all that was true still is was not proved) or UNCLEAR."""
    before, after = normal(old), normal(new)
    if before == after:
        return SAME
    prover = _Prover()
    wider = prover.implies(before, after) and _may_fail(after) <= _may_fail(before)
    narrower = prover.implies(after, before)
    if wider:
        return SAME if narrower and _may_fail(after) == _may_fail(before) else LOOSER
    return TIGHTER if narrower else UNCLEAR


def exclusive(one: dict, other: dict) -> bool:
    """Whether a proof was found that two rules are never true together."""
    return _Prover().implies(normal(one), negated(normal(other)))


def may_fail(expr: dict) -> bool:
    """Whether working out a rule or a value can end without one."""
    return bool(_may_fail(normal(expr)))
