"""A rule is called looser only with a proof. Each proof is checked against the evaluator over every value in a small range."""

import datetime
import itertools
import random

import pytest

from domain_model_changes import looser
from domain_model.expr import EvalError, Evaluator
from domain_model.findings import Report
from domain_model_changes.looser import LOOSER, SAME, TIGHTER, UNCLEAR, compare
from domain_model.model import Model

X, Y, FLAG, ITEMS, MAYBE, KIND = ({"ref": "a." + name} for name in ("x", "y", "flag", "items", "maybe", "kind"))


LAST_DAYS = (datetime.date(2026, 1, 1), datetime.date(9999, 12, 30))


def num(value):
    return {"int": value}


def lt(a, b):
    return {"lt": [a, b]}


def lte(a, b):
    return {"lte": [a, b]}


ONE, TWO, THREE = num(1), num(2), num(3)
PAIRS = [
    (lte(X, TWO), lte(X, THREE), LOOSER),
    (lte(X, THREE), lte(X, TWO), TIGHTER),
    (lt(X, THREE), lte(X, TWO), SAME),
    ({"gt": [X, ONE]}, {"gte": [X, TWO]}, SAME),
    ({"not": lt(X, Y)}, {"gte": [X, Y]}, SAME),
    (lt(X, Y), lte(X, Y), LOOSER),
    (lte(X, Y), lt(X, Y), TIGHTER),
    (lt(ONE, X), lt(num(0), X), LOOSER),
    (lte({"decimal": "1.0"}, X), lte({"decimal": "1.00"}, X), SAME),
    ({"and": [FLAG, lt(X, TWO)]}, FLAG, LOOSER),
    (FLAG, {"or": [lt(X, TWO), FLAG]}, LOOSER),
    (FLAG, {"and": [FLAG, {"bool": True}]}, SAME),
    (FLAG, {"and": [FLAG, {"bool": False}]}, TIGHTER),
    (FLAG, {"or": [FLAG, {"bool": True}]}, LOOSER),
    ({"and": [FLAG, {"and": [lt(X, Y), FLAG]}]}, {"and": [lt(X, Y), FLAG]}, SAME),
    ({"implies": [FLAG, lt(X, TWO)]}, {"or": [lt(X, TWO), {"not": FLAG}]}, SAME),
    ({"implies": [FLAG, lt(X, TWO)]}, {"implies": [{"and": [FLAG, lt(Y, TWO)]}, lt(X, TWO)]}, LOOSER),
    ({"eq": [X, ONE]}, {"one_of": {"value": X, "of": [TWO, ONE]}}, LOOSER),
    ({"ne": [X, ONE]}, {"not": {"one_of": {"value": X, "of": [TWO, ONE]}}}, TIGHTER),
    ({"eq": [X, TWO]}, lte(X, THREE), LOOSER),
    ({"eq": [X, TWO]}, {"ne": [X, THREE]}, LOOSER),
    ({"eq": [X, TWO]}, {"gt": [X, TWO]}, UNCLEAR),
    ({"one_of": {"value": X, "of": [Y, ONE, TWO]}}, {"or": [{"eq": [Y, X]}, {"eq": [X, ONE]}, {"eq": [X, TWO]}]}, SAME),
    ({"eq": [FLAG, {"bool": False}]}, {"not": FLAG}, SAME),
    ({"eq": [X, Y]}, {"eq": [Y, X]}, SAME),
    ({"all": {"in": ITEMS, "as": "i", "holds": lt({"ref": "i"}, TWO)}}, {"all": {"in": ITEMS, "as": "j", "holds": lt({"ref": "j"}, THREE)}}, LOOSER),
    ({"any": {"in": ITEMS, "as": "i", "holds": lt({"ref": "i"}, TWO)}}, {"not": {"all": {"in": ITEMS, "as": "j", "holds": {"gte": [{"ref": "j"}, TWO]}}}}, SAME),
    ({"unwrap": {"of": MAYBE, "as": "m", "then": lt({"ref": "m"}, TWO), "else": {"bool": False}}},
     {"unwrap": {"of": MAYBE, "as": "n", "then": lt({"ref": "n"}, THREE), "else": {"bool": True}}}, LOOSER),
    ({"not": {"if": {"cond": FLAG, "then": lt(X, TWO), "else": lt(Y, TWO)}}}, {"if": {"cond": FLAG, "then": {"gte": [X, ONE]}, "else": {"gte": [Y, TWO]}}}, LOOSER),
    ({"match": {"value": KIND, "cases": {"p": FLAG, "q": {"bool": False}}}}, {"match": {"value": KIND, "cases": {"q": FLAG, "p": FLAG}}}, LOOSER),
    ({"match": {"value": KIND, "cases": {"p": FLAG}}}, {"match": {"value": KIND, "cases": {"q": FLAG, "p": FLAG}}}, UNCLEAR),
    ({"not": {"match": {"value": KIND, "cases": {"p": FLAG, "q": FLAG}}}}, {"match": {"value": KIND, "cases": {"p": {"not": FLAG}, "q": {"not": FLAG}}}}, SAME),
    (lt({"add": [X, {"add": [Y, ONE]}]}, TWO), lt({"add": [ONE, Y, X]}, TWO), SAME),
    (lt({"sub": [X, Y]}, TWO), lt({"sub": [Y, X]}, TWO), UNCLEAR),
    (lt({"sum": {"in": ITEMS, "as": "i", "of": {"ref": "i"}}}, TWO), lt({"sum": {"in": ITEMS, "as": "k", "of": {"ref": "k"}}}, THREE), LOOSER),
    ({"eq": [X, ONE]}, {"eq": [X, {"text": "1"}]}, UNCLEAR),
    (lte(X, ONE), lte(X, {"decimal": "2.0"}), UNCLEAR),
]


@pytest.mark.parametrize("old,new,verdict", PAIRS)
def test_what_is_proved_of_two_rules(old, new, verdict):
    assert compare(old, new) == verdict
    assert compare(new, old) == {LOOSER: TIGHTER, TIGHTER: LOOSER}.get(verdict, verdict)


def test_a_rule_that_may_now_have_no_value_is_not_called_looser():
    day = {"ref": "a.day"}
    limit = {"date": "2026-01-01"}
    added = {"or": [lt(day, limit), lt({"add_days": [day, X]}, limit)]}
    assert compare(lt(day, limit), added) == UNCLEAR
    assert compare(added, lt(day, limit)) == TIGHTER
    assert compare(added, {"or": [added, FLAG]}) == LOOSER


def test_a_part_that_may_have_no_value_counts_even_where_it_cannot_change_the_answer():
    """The evaluator works out every operand of an "and" and an "or"."""
    late = lt({"add_days": [{"ref": "a.day"}, ONE]}, {"date": "9999-12-31"})
    for idle in ({"or": [{"bool": True}, late]}, {"not": {"and": [late, {"bool": False}]}}, {"implies": [{"bool": False}, late]}):
        assert compare(FLAG, {"and": [FLAG, idle]}) not in (SAME, LOOSER)
        assert not looser.same(FLAG, {"and": [FLAG, idle]})
        assert compare({"and": [FLAG, idle]}, FLAG) == LOOSER


def test_a_part_that_was_worked_out_in_one_branch_only_is_not_the_same_as_one_always_worked_out():
    late = lt({"add_days": [{"ref": "a.day"}, ONE]}, {"date": "9999-12-31"})
    choice = {"if": {"cond": FLAG, "then": late, "else": {"bool": True}}}
    assert compare({"and": [choice, lt(X, TWO)]}, {"or": [late, lt(X, TWO)]}) == UNCLEAR
    assert compare({"and": [choice, lt(X, TWO)]}, choice) == LOOSER
    spare = lt({"or_else": [{"ref": "a.maybe_day"}, {"add_days": [{"ref": "a.day"}, ONE]}]}, {"date": "9999-12-31"})
    assert compare(spare, {"or": [spare, late]}) == UNCLEAR and compare(spare, {"or": [spare, FLAG]}) == LOOSER


def test_two_rules_exclude_each_other_only_with_a_proof():
    assert looser.exclusive(lt(X, TWO), {"gte": [X, TWO]}) and looser.exclusive({"gt": [X, THREE]}, lt(X, TWO))
    assert looser.exclusive({"and": [FLAG, lt(X, TWO)]}, {"not": FLAG})
    assert not looser.exclusive(lt(X, THREE), {"gte": [X, TWO]}) and not looser.exclusive(FLAG, looser.ALWAYS)


def _random_rule(rng, depth):
    term = lambda: rng.choice([X, Y, num(rng.randint(0, 3)), {"add": [X, num(rng.randint(0, 2))]}])  # noqa: E731
    if depth == 0 or rng.random() < 0.3:
        kind = rng.choice(["lt", "lte", "gt", "gte", "eq", "ne", "one_of", "flag", "bool", "late"])
        if kind == "late":
            return lt({"add_days": [{"ref": "a.day"}, num(rng.randint(0, 2))]}, {"date": "9999-12-31"})
        if kind == "one_of":
            return {"one_of": {"value": X, "of": [term() for _ in range(rng.randint(1, 3))]}}
        return FLAG if kind == "flag" else {"bool": rng.random() < 0.5} if kind == "bool" else {kind: [term(), term()]}
    kind = rng.choice(["and", "or", "not", "implies", "if", "all", "any", "unwrap"])
    inner = lambda: _random_rule(rng, depth - 1)  # noqa: E731
    if kind == "not":
        return {"not": inner()}
    if kind == "if":
        return {"if": {"cond": inner(), "then": inner(), "else": inner()}}
    if kind in ("all", "any"):
        return {kind: {"in": ITEMS, "as": "i%d" % depth, "holds": {"or": [lt({"ref": "i%d" % depth}, term()), inner()]}}}
    if kind == "unwrap":
        return {"unwrap": {"of": MAYBE, "as": "m%d" % depth, "then": lte({"ref": "m%d" % depth}, term()), "else": inner()}}
    return {kind: [inner(), inner()]}


def test_no_proof_is_ever_wrong_on_random_rules():
    """Sound, not complete: whatever is claimed must hold for every value. The seed is fixed, so the test always does the same."""
    rng = random.Random(1887)
    evaluator = Evaluator(Model("m", {}, {}, Report()))
    worlds = [{"a": {"x": x, "y": y, "flag": flag, "items": items, "maybe": maybe, "day": day}}
              for x, y, flag, items, maybe, day in itertools.product(range(4), range(4), (True, False), ([], [0, 2]), (None, 1), LAST_DAYS)]

    def holds(rule, world):
        try:
            return evaluator.value(rule, world)
        except EvalError:
            return None  # no value: whatever asked is stopped
    seen = {SAME: 0, LOOSER: 0, TIGHTER: 0, UNCLEAR: 0}
    for _ in range(3000):
        old = _random_rule(rng, 2)
        new = _random_rule(rng, 2) if rng.random() < 0.3 else {rng.choice(["or", "and"]): [old, _random_rule(rng, 1)]}
        verdict = compare(old, new)
        seen[verdict] += 1
        for world in worlds:
            before, after = holds(old, world), holds(new, world)
            assert verdict not in (SAME, LOOSER) or after or not before, (old, new, world)
            assert verdict not in (SAME, TIGHTER) or before or not after or (verdict == TIGHTER and before is None), (old, new, world)
    assert all(count > 100 for count in seen.values()), seen


def test_long_rules_are_compared_in_reasonable_time():
    old = {"or": [{"and": [lt(X, num(i)), {"ne": [Y, num(i)]}]} for i in range(60)]}
    new = {"or": [{"and": [lt(X, num(i + 1)), {"ne": [Y, num(i)]}]} for i in range(60)]}
    assert compare(old, new) == LOOSER


def test_a_guard_that_is_not_written_is_always_true():
    assert compare(looser.ALWAYS, FLAG) == TIGHTER and compare(FLAG, looser.ALWAYS) == LOOSER
