"""A session: commands issued one after another on one model. The engine decides; this only tells the story.

A session is data (a starting history and a list of commands) and is played from the start every time. So stepping
back is playing a shorter list, and the same session can be played on a changed model.
"""

from __future__ import annotations

import re
from typing import Dict, List, NamedTuple, Optional, Tuple

from ..cases import ISSUED, NOT_WHEN, Engine, Outcome, Problem
from ..expr import EvalError
from ..findings import Report, Src
from ..foresee import foresee
from ..model import ISSUER, FieldT, Fields, Model
from ..readable import Reader
from .wording import (Facts, as_form, capital, creates, in_words, outcome_line, quoted, raw_record, rule_id, thing, title, transitions_from,
                      who_is, who_may, words)
from .workspace import RequestError

Event = Tuple[str, dict]
Key = Tuple[str, str]  # an aggregate and the identity of one instance
_FORM = Src("", ())


class World(NamedTuple):
    """Everything that is so at one moment: what happened, and the state it led to."""

    events: Tuple[Event, ...]
    streams: Dict[Key, dict]


class Turn(NamedTuple):
    """One command as it was issued, and what came of it."""

    command: str
    issuer: dict
    data: Optional[dict]  # None: a field was not filled in well enough to issue the command
    outcome: Optional[Outcome]  # None: not issued, or the rules broke
    before: World
    after: World
    shown: dict


class Player:
    def __init__(self, model: Model) -> None:
        self.model = model
        self.engine = Engine(model)
        self.engine.report = Report()
        self.reader = Reader(model)
        self.facts = Facts(self.reader, self.engine.evaluator)

    # Reading a request.
    def issuer(self, who: dict, command: Optional[str] = None) -> dict:
        """Who is acting. The identity is kept only where a rule of the command reads it, as in a case."""
        if who.get("automation") is True:
            return {"automation": True}
        if who.get("anyone") is True:
            return {"anyone": True}
        role = str(who.get("role"))
        if role not in self.model.section("roles"):
            raise RequestError("The model has no role named %s." % quoted(role))
        issuer = {"role": role}
        identity = who.get("id")
        reads = command is not None and self.model.permits(command, issuer) and self.model.reads_issuer(command, role)
        if reads and isinstance(identity, str) and identity:
            issuer["id"] = identity
        return issuer

    def start(self, start: Optional[dict]) -> World:
        """The world a session begins in: empty, or the history of a case."""
        if start is None:
            return World((), {})
        body, _ = self.model.slices.get(str(start.get("slice")), ({"cases": []}, None))
        case = next((case for case in body["cases"] if case["name"] == start.get("case")), None)
        if case is None:
            raise RequestError("The model has no case named %s." % quoted(str(start.get("case"))))
        items = list(case.get("given", [])) + ([case["when"]] if body["type"] == "automation" else [])
        events = []
        for item in items:
            record = self.engine.decode_record(item["with"], self.model.fields("events", item["event"]), _FORM, item["event"])
            if record is None:
                raise Problem("case/data", "; ".join(self._taken()))
            events.append((item["event"], record))
        return World(tuple(events), self.engine.history(events))

    def _taken(self) -> List[str]:
        """The problems reported since the last call."""
        messages = self.engine.report.messages()
        self.engine.report = Report()
        return messages

    def decode(self, name: str, form: dict) -> Tuple[Optional[dict], List[Dict[str, str]]]:
        """The command's data from what was typed, or the fields that do not fit and why."""
        record: dict = {}
        problems = []
        for field, kind in self.model.fields("commands", name).items():
            given = typed(form.get(field), kind, self.model)
            try:
                decoded = self.engine.decode_record({} if given is None else {field: given}, {field: kind}, _FORM, name)
            except EvalError as broken:  # a rule of the type cannot be worked out for this value
                self._taken()
                problems.append({"field": field, "label": title(field), "message": capital(in_words(self.model, str(broken)))})
                continue
            messages = self._taken()
            if decoded is None:
                whole = kind.element[0] == "record" or kind.is_list
                said = in_words(self.model, "; ".join(messages)) if whole and given is not None else "needs " + self.reader.hint(kind)
                problems.append({"field": field, "label": title(field), "message": capital(said)})
            else:
                record.update(decoded)
        return (None if problems else record), problems

    # Playing.
    def turn(self, world: World, step: dict) -> Turn:
        name = str(step.get("command"))
        if name not in self.model.section("commands"):
            raise RequestError("The model has no command named %s." % quoted(name))
        issuer = self.issuer(_mapping(step.get("who")), name)
        form = _mapping(step.get("data"))
        shown = {"command": name, "label": title(name), "who": who_is(issuer), "rejection": None, "why": "", "rule": None, "facts": [],
                 "events": [], "changes": [], "problems": []}
        data, problems = self.decode(name, form)
        if "role" in issuer and "id" not in issuer and self.model.permits(name, issuer) and self.model.reads_issuer(name, issuer["role"]):
            problems.append({"field": "", "label": "Who is acting", "message": "A rule asks who this %s is, so give their identity" % words(issuer["role"])})
        if data is None or problems:
            shown.update(result="incomplete", headline="Not sent: something is missing or does not fit", problems=problems)
            return Turn(name, issuer, None, None, world, world, shown)
        aggregate = self.model.section("commands")[name]["aggregate"]
        key = (aggregate, data[self.model.section("aggregates")[aggregate]["identity"]])
        state = world.streams.get(key)
        fields = self.model.fields("commands", name)
        shown.update(aggregate=aggregate, instance=key[1], sent=[{"label": capital(a), "value": b} for a, b in self.reader.lines(data, fields)])
        try:
            outcome = self.engine.decide(name, data, state, creates(self.model, name), issuer)
        except (Problem, EvalError) as broken:
            shown.update(result="broken", headline="The rules break here", why="No rule refuses this command, and carrying it out breaks the model: %s. "
                         "This is a gap in the rules, not a refusal." % in_words(self.model, str(broken)))
            return Turn(name, issuer, data, None, world, world, shown)
        shown["headline"] = outcome_line(outcome)
        if outcome.rejected:
            shown.update(result="refused", rejection=outcome.rejected, **self._refusal(name, data, state, issuer, outcome, key))
            return Turn(name, issuer, data, outcome, world, world, shown)
        after = World(world.events + tuple(outcome.events), {**world.streams, **({key: outcome.state} if outcome.state is not None else {})})
        shown.update(result="accepted", events=[self._event(event) for event in outcome.events], changes=self._changes(aggregate, state, outcome.state))
        if not outcome.events:
            shown["why"] = "Every condition for recording something was false, so this leaves things as they were."
        return Turn(name, issuer, data, outcome, world, after, shown)

    def turns(self, world: World, steps: List[dict]) -> List[Turn]:
        turns: List[Turn] = []
        for step in steps:
            turns.append(self.turn(turns[-1].after if turns else world, _mapping(step)))
        return turns

    # Telling what came of it.
    def _event(self, event: Event) -> dict:
        name, record = event
        lines = self.reader.lines(record, self.model.fields("events", name))
        return {"name": name, "label": title(name), "description": self.model.section("events")[name].get("description", ""),
                "fields": [{"label": capital(label), "value": value} for label, value in lines]}

    def _changes(self, aggregate: str, before: Optional[dict], after: Optional[dict]) -> List[dict]:
        fields = self.model.fields("aggregates", aggregate)
        old = dict(self.reader.lines(before, fields)) if before is not None else {}
        new = self.reader.lines(after or {}, fields)
        lifecycle = self.model.lifecycle_field(aggregate)
        return [{"label": capital(label), "before": old.get(label, ""), "after": value, "state": label == words(lifecycle or "")}
                for label, value in new if old.get(label) != value and not (before is None and value in ("not filled in", "none"))]

    def _refusal(self, name: str, data: dict, state: Optional[dict], issuer: dict, outcome: Outcome, key: Key) -> dict:
        kind, *where = outcome.cause
        if kind == "requires":
            env = {"command": data, "state": state, ISSUER: issuer}
            rule = self.model.section("commands")[name]["requires"][where[0]]
            return {"why": "This rule is not met: %s." % words(rule["name"]), "rule": self.precondition(name, where[0]),
                    "facts": self.facts.of(rule["rule"], env, self.reader.command_scope(name), key[0])}
        if kind == "transition":
            return self._forbidden_by_state(name, data, state, issuer, where[0], key)
        return {"why": self.known_refusal(name, kind, key[1])}

    def known_refusal(self, name: str, kind: str, identity: Optional[str]) -> str:
        """Why a command is refused before any of its own rules is looked at."""
        aggregate = self.model.section("commands")[name]["aggregate"]
        if kind == "issuer":
            return "Only %s may do this." % who_may(self.model, name)
        if kind == "present":
            return "There is a %s already, and this makes a new one." % thing(aggregate, identity)
        return "There is no %s yet." % thing(aggregate, identity)

    def precondition(self, name: str, index: int) -> dict:
        rule = self.model.section("commands")[name]["requires"][index]
        only = [words(role) for role in rule.get("for", [])]
        return {"id": rule_id(self.model.file, ("commands", name, "requires", index, "rule")), "title": title(rule["name"]),
                "description": rule.get("description", ""), "only": "Only for: %s" % ", ".join(only) if only else "",
                "text": capital(self.reader.says(rule["rule"], self.reader.command_scope(name), self.model.section("commands")[name]["aggregate"]))}

    def _forbidden_by_state(self, name: str, data: dict, state: Optional[dict], issuer: dict, index: int, key: Key) -> dict:
        """Which state stopped an event. The events the command emits before it have been applied by then."""
        command = self.model.section("commands")[name]
        env = {"command": data, "state": state, ISSUER: issuer}
        current = state
        for position, emit in enumerate(command["emits"][:index + 1]):
            if "when" in emit and not self.engine.evaluator.value(emit["when"], env):
                continue
            fields = self.model.fields("events", emit["event"])
            record = {field: self.engine.evaluator.value(rule, env) for field, rule in emit["with"].items()}
            record.update({field: [] for field, kind in fields.items() if kind.is_list and field not in record})
            if position < index:
                current = self.engine.apply(key[0], current, emit["event"], record)
        return self.state_refusal(key[0], current, command["emits"][index]["event"], record)

    def state_refusal(self, aggregate: str, state: dict, event: str, record: Optional[dict]) -> dict:
        lifecycle = self.model.section("aggregates")[aggregate]["lifecycle"]
        here = state[lifecycle["field"]]
        open_from = list(dict.fromkeys(words(t["from"]) for t in lifecycle["transitions"] if t["event"] == event))
        guarded = transitions_from(lifecycle, here, event)
        if not guarded:
            return {"why": "The %s is %s. %s can happen only when it is %s." % (words(aggregate), quoted(words(here)), quoted(title(event)),
                                                                              " or ".join(quoted(name) for name in open_from))}
        scope = self.reader.event_scope(event)
        told = [self.reader.says(t["guard"], scope, aggregate) for _, t in guarded]
        first, transition = guarded[0]
        facts = []
        for _, other in guarded if record is not None else []:
            facts += [fact for fact in self.facts.of(other["guard"], {"event": record, "state": state}, scope, aggregate) if fact not in facts]
        return {"why": "From %s, %s can happen only if %s." % (quoted(words(here)), quoted(title(event)), "; or if ".join(told)), "facts": facts,
                "rule": {"id": rule_id(self.model.file, ("aggregates", aggregate, "lifecycle", "transitions", first, "guard")), "only": "",
                         "title": "%s, from %s to %s" % (title(event), words(here), words(transition["to"])),
                         "description": transition.get("description", ""), "text": capital("; or ".join(told))}}

    # The world, for the page.
    def picture(self, world: World) -> dict:
        return {"events": [self._event(event) for event in world.events], "things": [self._thing(key, state) for key, state in world.streams.items()],
                "lists": [self._list(name, world) for name in self.model.section("read_models")]}

    def _thing(self, key: Key, state: dict) -> dict:
        aggregate, identity = key
        field = self.model.lifecycle_field(aggregate)
        lines = self.reader.lines(state, self.model.fields("aggregates", aggregate))
        return {"aggregate": aggregate, "id": identity, "label": title(aggregate), "state": state[field] if field else "",
                "state_label": words(state[field]) if field else "", "fields": [{"label": capital(label), "value": value} for label, value in lines]}

    def _list(self, name: str, world: World) -> dict:
        decl = self.model.section("read_models")[name]
        fields = self.model.fields("read_models", name)
        told = {"name": name, "label": title(name), "description": decl.get("description", ""), "columns": [title(field) for field in fields],
                "rows": [], "problem": ""}
        try:
            rows = self.engine.project(name, list(world.events)).values()
            told["rows"] = [[self.reader.shown(row.get(field), kind) for field, kind in fields.items()] for row in rows]
        except (Problem, EvalError) as broken:
            told["problem"] = in_words(self.model, str(broken))
        return told

    def reactions(self, world: World, count: int) -> List[dict]:
        """What the automations of the model would do about the last ``count`` events. Nothing is issued by itself."""
        told = []
        for position in range(len(world.events) - count, len(world.events)):
            event, record = world.events[position]
            for name, policy in self.model.section("policies").items():
                if policy["event"] == event:
                    told.append(self._reaction(name, policy, record, list(world.events[:position + 1])))
        return told

    def _reaction(self, name: str, policy: dict, record: dict, events: List[Event]) -> dict:
        told = {"name": name, "label": title(name), "description": policy.get("description", ""), "command": None, "why": ""}
        try:
            rows = self.engine.project(policy["reads"]["read_model"], events) if "reads" in policy else None
            outcome, commands = self.engine.react(name, record, rows)
        except (Problem, EvalError) as broken:
            return dict(told, why="The rules break here: %s" % in_words(self.model, str(broken)))
        if outcome == ISSUED:
            command, data = commands[0]
            fields = self.model.fields("commands", command)
            sent = [{"label": capital(label), "value": value} for label, value in self.reader.lines(data, fields)]
            return dict(told, command={"name": command, "label": title(command), "data": as_form(raw_record(data, fields, self.model)), "sent": sent})
        if outcome == NOT_WHEN:
            text = self.reader.says(policy["when"], self.policy_scope(policy))
            return dict(told, why="It does nothing, because this is not so: %s." % text)
        return dict(told, why="It does nothing, because %s has no row for it." % quoted(title(policy["reads"]["read_model"])))

    def policy_scope(self, policy: dict) -> dict:
        scope = self.reader.event_scope(policy["event"])
        if "reads" in policy:
            scope["row"] = self.model.fields("read_models", policy["reads"]["read_model"])
        return scope

    # What can be done now.
    def actions(self, world: World, who: dict, focus: Optional[dict]) -> List[dict]:
        return [self._action(name, world, who, focus or {}) for name in self.model.section("commands")]

    def _action(self, name: str, world: World, who: dict, focus: dict) -> dict:
        decl = self.model.section("commands")[name]
        aggregate = decl["aggregate"]
        new = creates(self.model, name)
        known = [identity for kind, identity in world.streams if kind == aggregate]
        chosen = focus.get("id") if focus.get("aggregate") == aggregate and focus.get("id") in known else (known[-1] if known else None)
        target = None if new else chosen
        state = world.streams.get((aggregate, target)) if target is not None else None
        found = foresee(self.engine, name, state, self.issuer(who, name), target)
        told = {"name": name, "label": title(name), "description": decl.get("description", ""), "aggregate": title(aggregate), "new": new,
                "target": target, "verdict": found.verdict, "quiet": found.quiet, "rejection": words(found.rejection) if found.rejection else "",
                "why": "", "rule": None, "facts": [], "depends": []}
        if found.verdict == "no":
            kind, *where = found.cause
            if kind == "requires":
                told["rule"] = self.precondition(name, where[0])
                told["why"] = "This rule is not met: %s." % words(decl["requires"][where[0]]["name"])
            elif kind == "transition" and state is not None and where[0] == 0:
                told["why"] = self.state_refusal(aggregate, state, decl["emits"][0]["event"], None)["why"]
            elif kind == "transition":
                told["why"] = "It would record %s, which the state it is in by then does not allow." % quoted(title(decl["emits"][where[0]]["event"]))
            else:
                told["why"] = self.known_refusal(name, kind, target)
        told["depends"] = [self._open(name, *part) for part in found.depends] if found.verdict == "depends" else []
        return told

    def _open(self, name: str, kind: str, index: int) -> str:
        """A part of the answer that turns on what is filled in."""
        decl = self.model.section("commands")[name]
        if kind == "requires":
            return self.precondition(name, index)["text"]
        event = quoted(title(decl["emits"][index]["event"]))
        if kind == "when":
            return "%s is recorded only if %s" % (event, self.reader.says(decl["emits"][index]["when"], self.reader.command_scope(name), decl["aggregate"]))
        return "%s must be allowed by what you fill in" % event


def _mapping(value) -> dict:
    if not isinstance(value, dict):
        raise RequestError("The request is not in the form the page sends.")
    return value


def typed(value, field: FieldT, model: Model):
    """What was typed, as a case would write it. None when nothing was filled in."""
    if field.is_list:
        one = FieldT(field.element, field.scalar)
        return [typed(item, one, model) if item != "" else "" for item in value] if isinstance(value, list) else value
    kind = field.element[0]
    if value is None or (value == "" and (kind != "text" or field.is_optional)):
        return None
    if kind == "record" and isinstance(value, dict):
        fields: Fields = model.record_fields(field.element[1])
        read = {name: typed(value.get(name), inner, model) for name, inner in fields.items()}
        unknown = {name: item for name, item in value.items() if name not in fields}
        return {name: item for name, item in {**read, **unknown}.items() if item is not None}
    if isinstance(value, str) and kind == "int" and re.match(r"-?[0-9]+\Z", value.strip()):
        return int(value)
    if isinstance(value, str) and kind == "decimal" and re.match(r"-?[0-9]+\Z", value.strip()):
        return "%d.0" % int(value)
    if kind == "bool" and value in ("true", "false"):
        return value == "true"
    return value
