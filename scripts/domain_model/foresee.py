"""What the rules already say about a command whose fields are not filled in yet.

The evaluator is the one that decides cases. It is run here with the unknown fields marked as not given. An answer is
given only when it is the same whatever those fields will hold; otherwise the verdict is "depends", never a guess.
"""

from __future__ import annotations

from typing import List, NamedTuple, Optional, Tuple

from .cases import Engine
from .expr import EvalError, Evaluator
from .model import ISSUER

Cause = Tuple[object, ...]


class NotGiven(Exception):
    """A rule read a field that has no value yet, and the answer turns on it."""


class Given(dict):
    """A record of which only some fields are known. Reading another one raises NotGiven."""

    def get(self, key, default=None):
        if key not in self:
            raise NotGiven(key)
        return self[key]


class PartialEvaluator(Evaluator):
    """Evaluates a rule on partly known data. A part that is not known raises NotGiven only when the result turns on it."""

    def _settled(self, parts, decisive: bool) -> bool:
        """``decisive`` if any part is, else its opposite. An unknown part counts only when no other part decides."""
        unknown = None
        for expr, env, negated in parts:
            try:
                if (self.value(expr, env) != negated) == decisive:
                    return decisive
            except NotGiven as missing:
                unknown = missing
        if unknown is not None:
            raise unknown
        return not decisive

    def _op_and(self, arg, env):
        return self._settled([(item, env, False) for item in arg], False)

    def _op_or(self, arg, env):
        return self._settled([(item, env, False) for item in arg], True)

    def _op_implies(self, arg, env):
        return self._settled([(arg[0], env, True), (arg[1], env, False)], True)

    def _items(self, arg, env):
        return [(arg["holds"], dict(env, **{arg["as"]: item}), False) for item in self.value(arg["in"], env)]

    def _op_all(self, arg, env):
        return self._settled(self._items(arg, env), False)

    def _op_any(self, arg, env):
        return self._settled(self._items(arg, env), True)

    def _either(self, missing: NotGiven, branches, env):
        """The branch is not known. That does not matter when every branch gives the same value."""
        values = [self.value(branch, env) for branch in branches]
        if any(value != values[0] for value in values):
            raise missing
        return values[0]

    def _op_if(self, arg, env):
        try:
            return super()._op_if(dict(arg, cond={"bool": self.value(arg["cond"], env)}), env)
        except NotGiven as missing:
            return self._either(missing, [arg["then"], arg["else"]], env)

    def _op_match(self, arg, env):
        try:
            member = self.value(arg["value"], env)
        except NotGiven as missing:
            return self._either(missing, list(arg["cases"].values()), env)
        return self.value(arg["cases"][member], env)


class Foresight(NamedTuple):
    """What is known about a command in advance.

    ``no``: refused whatever is filled in, and ``cause`` says why, as in an Outcome. ``yes``: no rule refuses it,
    whatever is filled in. ``depends``: the answer turns on the parts named in ``depends``, each ("requires", position),
    ("when", position in emits) or ("transition", position in emits). ``quiet``: accepted, and nothing would happen.
    """

    verdict: str
    cause: Cause = ()
    rejection: Optional[str] = None
    depends: List[Cause] = []
    quiet: bool = False


def foresee(engine: Engine, name: str, state: Optional[dict], issuer: dict, identity: Optional[str]) -> Foresight:
    """What the rules say about the command now, for this issuer, on the instance in ``state`` (None: there is none)."""
    return _Look(engine, name, issuer, identity).on(state)


class _Look:
    def __init__(self, engine: Engine, name: str, issuer: dict, identity: Optional[str]) -> None:
        self.model = engine.model
        self.name = name
        self.command = self.model.section("commands")[name]
        self.aggregate = self.model.section("aggregates")[self.command["aggregate"]]
        self.issuer = issuer
        self.data = Given({} if identity is None else {self.aggregate["identity"]: identity})
        self.evaluator = PartialEvaluator(self.model)
        self.depends: List[Cause] = []

    def _no(self, refusal: str, *cause: object) -> Foresight:
        return Foresight("no", cause, self.aggregate["refusals"].get(refusal, refusal))

    def _try(self, rule: dict, env: dict, *part: object) -> Optional[bool]:
        """The rule's value. None when it is not known yet, and then the part is noted."""
        try:
            return self.evaluator.value(rule, env)
        except (NotGiven, EvalError):
            if part:
                self.depends.append(part)
            return None

    def on(self, state: Optional[dict]) -> Foresight:
        if not self.model.permits(self.name, self.issuer):
            return self._no("forbidden", "issuer")
        creating = bool(self.model.section("events")[self.command["emits"][0]["event"]].get("creates"))
        if creating != (state is None):
            return self._no(*(("present", "present") if creating else ("absent", "absent")))
        env = {"command": self.data, "state": state, ISSUER: Given(self.issuer)}
        for index, rule in enumerate(self.command.get("requires", [])):
            if "for" in rule and self.issuer.get("role") not in rule["for"]:
                continue
            if self._try(rule["rule"], env, "requires", index) is False:
                return self._no(rule["rejection"], "requires", index)
        return self._events(env, state)

    def _events(self, env: dict, state: Optional[dict]) -> Foresight:
        """Follow the events the command would emit through the lifecycle, as far as the state after each is known."""
        lifecycle = self.aggregate.get("lifecycle")
        current: Optional[dict] = state
        quiet = True
        for index, emit in enumerate(self.command["emits"]):
            happens = self._try(emit["when"], env, "when", index) if "when" in emit else True
            if happens is False:
                continue
            quiet = False
            if lifecycle is None:
                continue
            if self.model.section("events")[emit["event"]].get("creates"):
                current = Given({lifecycle["field"]: lifecycle["initial"]})
                continue
            if current is None:  # an earlier event may or may not have moved it on
                self.depends.append(("transition", index))
                continue
            to = self._to(lifecycle, emit, env, current)
            if to == "" and happens:
                return self._no("transition", "transition", index)
            if to is None or to == "":
                self.depends.append(("transition", index))
            current = Given({lifecycle["field"]: to}) if to and happens else None
        return Foresight("depends" if self.depends else "yes", depends=self.depends, quiet=quiet)

    def _to(self, lifecycle: dict, emit: dict, env: dict, current: dict) -> Optional[str]:
        """The state the event leads to. Empty when nothing allows it; None when that is not known yet."""
        stage = current.get(lifecycle["field"])
        event = self._event(emit, env)
        open_ended = False
        for transition in lifecycle["transitions"]:
            if transition["from"] != stage or transition["event"] != emit["event"]:
                continue
            allowed = self._try(transition["guard"], {"event": event, "state": current}) if "guard" in transition else True
            if allowed:
                return transition["to"]
            open_ended = open_ended or allowed is None
        return None if open_ended else ""

    def _event(self, emit: dict, env: dict) -> Given:
        """The event as far as it is known."""
        fields = self.model.fields("events", emit["event"])
        known = Given({name: [] if field.is_list else None for name, field in fields.items() if name not in emit["with"] and not field.required})
        for name, rule in emit["with"].items():
            try:
                known[name] = self.evaluator.value(rule, env)
            except (NotGiven, EvalError):
                continue
        return known
