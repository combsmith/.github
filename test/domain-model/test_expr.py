"""The rule language: every operator's typing, its type errors and its value."""

import datetime

import pytest

from domain_model.expr import Checker, EvalError, Evaluator
from domain_model.findings import Report, Src
from domain_model.model import BOOL, DATE, DECIMAL, ID, INSTANT, INT, TEXT, Model
from domain_model.values import Dec

DOCUMENT = {
    "enums": {"Tone": {"values": ["warm", "cold"]}},
    "values": {
        "Amount": {"base": "decimal", "scale": 2},
        "Pair": {"fields": {"a": {"type": "int"}, "b": {"type": "int"}, "tags": {"type": "text", "list": True}}},
    },
    "externals": {
        "Input": {
            "fields": {
                "n": {"type": "int"}, "d": {"type": "Amount"}, "t": {"type": "text"}, "flag": {"type": "bool"},
                "day": {"type": "date"}, "at": {"type": "instant"}, "key": {"type": "id"}, "tone": {"type": "Tone"},
                "maybe": {"type": "int", "optional": True}, "nums": {"type": "int", "list": True},
                "pairs": {"type": "Pair", "list": True}, "pair": {"type": "Pair"},
            }
        }
    },
}
ENV = {
    "x": {
        "n": 3, "d": Dec.parse("2.50"), "t": "abc", "flag": True, "day": datetime.date(2026, 2, 27),
        "at": "2026-02-27T10:00:00Z", "key": "k-1", "tone": "cold", "maybe": None, "nums": [1, 2, 3],
        "pairs": [{"a": 1, "b": 2, "tags": []}, {"a": 5, "b": 4, "tags": []}], "pair": {"a": 7, "b": 9, "tags": ["p"]},
    }
}


def ref(path):
    return {"ref": "x." + path}


def lit(value):
    return {"int": value}


def new_model():
    return Model("m.yaml", DOCUMENT, {}, Report())


def check(expr):
    model = new_model()
    scope = {"x": model.fields("externals", "Input")}
    kind = Checker(model).check(expr, Src("m.yaml", ()), scope)
    return kind, [f.rule for f in model.report.findings()], model


PAIR = ("record", "Pair")
TONE = ("enum", "Tone")
EACH_PAIR = {"in": ref("pairs"), "as": "p"}

# (rule, its type, its value for ENV)
WELL_TYPED = [
    ({"bool": True}, BOOL, True),
    (lit(4), INT, 4),
    ({"decimal": "1.10"}, DECIMAL, Dec.parse("1.1")),
    ({"text": "hi"}, TEXT, "hi"),
    ({"date": "2026-03-01"}, DATE, datetime.date(2026, 3, 1)),
    ({"instant": "2026-03-01T00:00:00Z"}, INSTANT, "2026-03-01T00:00:00Z"),
    ({"enum": "Tone.warm"}, TONE, "warm"),
    (ref("key"), ID, "k-1"),
    (ref("pair.b"), INT, 9),
    (ref("d"), DECIMAL, Dec.parse("2.5")),
    ({"and": [ref("flag"), {"bool": False}]}, BOOL, False),
    ({"or": [ref("flag"), {"bool": False}]}, BOOL, True),
    ({"not": ref("flag")}, BOOL, False),
    ({"implies": [ref("flag"), {"bool": False}]}, BOOL, False),
    ({"implies": [{"bool": False}, {"bool": False}]}, BOOL, True),
    ({"eq": [ref("tone"), {"enum": "Tone.cold"}]}, BOOL, True),
    ({"ne": [ref("t"), {"text": "abc"}]}, BOOL, False),
    ({"lt": [ref("n"), lit(3)]}, BOOL, False),
    ({"lte": [ref("n"), lit(3)]}, BOOL, True),
    ({"gt": [ref("d"), {"decimal": "2.49"}]}, BOOL, True),
    ({"gte": [ref("day"), {"date": "2026-02-28"}]}, BOOL, False),
    ({"lt": [ref("at"), {"instant": "2026-02-27T10:00:01Z"}]}, BOOL, True),
    ({"add": [ref("n"), lit(1), lit(1)]}, INT, 5),
    ({"add": [{"decimal": "0.10"}, {"decimal": "0.20"}]}, DECIMAL, Dec.parse("0.30")),
    ({"sub": [ref("d"), {"decimal": "3.00"}]}, DECIMAL, Dec.parse("-0.50")),
    ({"mul": [ref("d"), {"decimal": "0.333"}]}, DECIMAL, Dec.parse("0.8325")),
    ({"neg": ref("n")}, INT, -3),
    ({"to_decimal": ref("n")}, DECIMAL, Dec.parse("3.0")),
    ({"add_days": [ref("day"), lit(2)]}, DATE, datetime.date(2026, 3, 1)),
    ({"days_between": [ref("day"), {"date": "2026-03-01"}]}, INT, 2),
    ({"length": ref("t")}, INT, 3),
    ({"count": ref("nums")}, INT, 3),
    ({"contains": [ref("nums"), lit(2)]}, BOOL, True),
    ({"one_of": {"value": ref("tone"), "of": [{"enum": "Tone.warm"}]}}, BOOL, False),
    ({"all": dict(EACH_PAIR, holds={"lt": [{"ref": "p.a"}, {"ref": "p.b"}]})}, BOOL, False),
    ({"any": dict(EACH_PAIR, holds={"lt": [{"ref": "p.a"}, {"ref": "p.b"}]})}, BOOL, True),
    ({"sum": dict(EACH_PAIR, of={"ref": "p.a"})}, INT, 6),
    ({"sum": {"in": ref("nums"), "as": "i", "of": {"to_decimal": {"ref": "i"}}}}, DECIMAL, Dec.parse("6.0")),
    ({"present": ref("maybe")}, BOOL, False),
    ({"or_else": [ref("maybe"), lit(8)]}, INT, 8),
    ({"unwrap": {"of": ref("maybe"), "as": "m", "then": {"ref": "m"}, "else": lit(-1)}}, INT, -1),
    ({"if": {"cond": ref("flag"), "then": lit(1), "else": lit(2)}}, INT, 1),
    ({"match": {"value": ref("tone"), "cases": {"warm": lit(1), "cold": lit(2)}}}, INT, 2),
    ({"record": {"type": "Pair", "fields": {"a": lit(1), "b": ref("n")}}}, PAIR, {"a": 1, "b": 3, "tags": []}),
]

ILL_TYPED = [
    ({"date": "2026-02-30"}, "expr/literal"),
    ({"instant": "2026-02-27T24:00:00Z"}, "expr/literal"),
    ({"enum": "Mood.warm"}, "ref/unresolved"),
    ({"enum": "Tone.hot"}, "enum/unknown-member"),
    ({"ref": "y.n"}, "expr/unknown-root"),
    (ref("missing"), "expr/unknown-field"),
    (ref("n.inner"), "expr/unknown-field"),
    ({"ref": "x"}, "expr/unknown-field"),
    ({"and": [ref("flag"), ref("n")]}, "expr/type"),
    ({"not": ref("n")}, "expr/type"),
    ({"eq": [ref("n"), ref("d")]}, "expr/type"),
    ({"eq": [ref("pair"), ref("pair")]}, "expr/type"),
    ({"lt": [ref("t"), ref("t")]}, "expr/type"),
    ({"add": [ref("n"), ref("d")]}, "expr/type"),
    ({"add": [ref("t"), ref("t")]}, "expr/type"),
    ({"neg": ref("t")}, "expr/type"),
    ({"to_decimal": ref("d")}, "expr/type"),
    ({"add_days": [ref("at"), lit(1)]}, "expr/type"),
    ({"days_between": [ref("day"), ref("at")]}, "expr/type"),
    ({"length": ref("n")}, "expr/type"),
    ({"count": ref("n")}, "expr/type"),
    ({"contains": [ref("nums"), ref("t")]}, "expr/type"),
    ({"contains": [ref("pairs"), ref("pair")]}, "expr/type"),
    ({"one_of": {"value": ref("tone"), "of": [lit(1)]}}, "expr/type"),
    ({"one_of": {"value": ref("pair"), "of": [ref("pair")]}}, "expr/type"),
    ({"all": {"in": ref("nums"), "as": "i", "holds": {"ref": "i"}}}, "expr/type"),
    ({"all": {"in": ref("nums"), "as": "x", "holds": {"bool": True}}}, "expr/shadowed-name"),
    ({"sum": dict(EACH_PAIR, of={"ref": "p.tags"})}, "expr/type"),
    ({"present": ref("n")}, "expr/type"),
    ({"or_else": [ref("maybe"), ref("t")]}, "expr/type"),
    ({"add": [ref("maybe"), lit(1)]}, "expr/type"),
    ({"unwrap": {"of": ref("maybe"), "as": "m", "then": {"ref": "m"}, "else": ref("t")}}, "expr/type"),
    ({"if": {"cond": ref("n"), "then": lit(1), "else": lit(2)}}, "expr/type"),
    ({"if": {"cond": ref("flag"), "then": lit(1), "else": ref("t")}}, "expr/type"),
    ({"match": {"value": ref("n"), "cases": {"warm": lit(1)}}}, "expr/type"),
    ({"match": {"value": ref("tone"), "cases": {"warm": lit(1)}}}, "enum/non-exhaustive"),
    ({"match": {"value": ref("tone"), "cases": {"warm": lit(1), "cold": lit(2), "hot": lit(3)}}}, "enum/unknown-member"),
    ({"match": {"value": ref("tone"), "cases": {"warm": lit(1), "cold": ref("t")}}}, "expr/type"),
    ({"record": {"type": "Tone", "fields": {}}}, "ref/unresolved"),
    ({"record": {"type": "Pair", "fields": {"a": lit(1)}}}, "source/missing-field"),
    ({"record": {"type": "Pair", "fields": {"a": lit(1), "b": lit(2), "c": lit(3)}}}, "source/unknown-field"),
    ({"record": {"type": "Pair", "fields": {"a": lit(1), "b": ref("t")}}}, "expr/assignment"),
]


@pytest.mark.parametrize("expr,kind,value", WELL_TYPED, ids=lambda v: next(iter(v)) if isinstance(v, dict) else None)
def test_a_well_typed_rule_has_its_type_and_its_value(expr, kind, value):
    found, rules, model = check(expr)
    assert rules == [] and found == kind
    result = Evaluator(model).value(expr, ENV)
    assert result == value and type(result) is type(value)


@pytest.mark.parametrize("expr,rule", ILL_TYPED, ids=lambda v: next(iter(v)) if isinstance(v, dict) else v)
def test_an_ill_typed_rule_is_reported_and_has_no_type(expr, rule):
    found, rules, _ = check(expr)
    assert found is None and rule in rules


def test_every_operator_of_the_schema_is_tested():
    import json

    from conftest import SCHEMA

    operators = set(json.loads(SCHEMA.read_text())["$defs"]["expression"]["properties"])
    assert {next(iter(expr)) for expr, _, _ in WELL_TYPED} == operators
    assert all(hasattr(Checker, "_op_" + name) and hasattr(Evaluator, "_op_" + name) for name in operators)


def test_decimal_arithmetic_is_exact_where_floating_point_is_not():
    expr = {"eq": [{"add": [{"decimal": "0.1"}, {"decimal": "0.2"}]}, {"decimal": "0.3"}]}
    assert check(expr)[0] == BOOL
    assert Evaluator(new_model()).value(expr, {}) is True
    assert 0.1 + 0.2 != 0.3  # the reason there are no floats


def test_a_date_outside_the_calendar_is_an_error_not_a_value():
    with pytest.raises(EvalError):
        Evaluator(new_model()).value({"add_days": [{"date": "9999-12-31"}, lit(1)]}, {})


def test_evaluation_does_not_change_its_inputs():
    import copy

    before = copy.deepcopy(ENV)
    for expr, _, _ in WELL_TYPED:
        _, _, model = check(expr)
        Evaluator(model).value(expr, ENV)
    assert ENV == before
