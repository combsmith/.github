"""Layer 2, part one: checks on the model that need no example data."""

from __future__ import annotations

import json
import re
from typing import Dict, List, Optional, Set

from . import patterns
from .expr import Checker, Scope
from .findings import Src
from .model import BOOL, ID, ISSUER, SECTIONS, FieldT, Fields, Model, equatable, show
from .values import Dec, parse_date, parse_instant

_WORD = re.compile(r"[A-Z][a-z0-9]*")
QUERY_PREFIXES = ("Get", "List", "Search", "Count")
# Past forms that do not end in "ed". English, not taken from any model.
IRREGULAR_PAST = frozenset((
    "Became", "Become", "Began", "Begun", "Bet", "Bid", "Bought", "Broken", "Brought", "Built", "Cast", "Caught",
    "Chosen", "Come", "Cut", "Done", "Drawn", "Driven", "Fallen", "Felt", "Forgotten", "Found", "Frozen", "Given",
    "Gone", "Grown", "Heard", "Held", "Hidden", "Hit", "Hurt", "Kept", "Known", "Laid", "Left", "Lent", "Let", "Lost",
    "Made", "Meant", "Met",
    "Paid", "Put", "Read", "Risen", "Run", "Seen", "Sent", "Set", "Shown", "Shut", "Sold", "Spent", "Split",
    "Stolen", "Sworn", "Taken", "Taught", "Told", "Thrown", "Understood", "Withdrawn", "Won", "Worn", "Written",
))
# Words that end in "ed" and are not past forms.
NOT_PAST = frozenset(("Bed", "Bleed", "Breed", "Creed", "Deed", "Embed", "Exceed", "Feed", "Greed", "Heed", "Hundred",
                      "Need", "Proceed", "Red", "Reed", "Seed", "Speed", "Succeed", "Weed"))
# Past forms spelled like the imperative: "SetPrice" is a command, "PriceSet" an event.
IMPERATIVE_TOO = frozenset(("Bet", "Bid", "Cast", "Cut", "Hit", "Hurt", "Let", "Put", "Read", "Run", "Set", "Shut", "Split"))
_CONSTRAINTS = {
    "int": ("min", "max"),
    "decimal": ("scale", "min", "max"),
    "text": ("min_length", "max_length", "pattern"),
    "date": ("min", "max"),
    "instant": ("min", "max"),
}
_ALL_CONSTRAINTS = ("scale", "min", "max", "min_length", "max_length", "pattern")


def is_past(word: str) -> bool:
    return word in IRREGULAR_PAST or (word.endswith("ed") and word not in NOT_PAST)


def parse_bound(base: str, raw: object):
    """Read a min or max of a scalar value type. None when it is not a value of the base."""
    if base == "int":
        return raw if isinstance(raw, int) and not isinstance(raw, bool) else None
    if base == "decimal":
        return Dec.parse(raw)
    if base == "date":
        return parse_date(raw)
    return parse_instant(raw)


def pattern_problem(pattern: str) -> Optional[str]:
    """Why ``pattern`` is not a pattern of the subset in patterns.py, or None when it is one."""
    try:
        patterns.parse(pattern)
    except patterns.PatternError as error:
        return str(error)
    return None


class Declarations:
    """Phase A: names, value types and the types of fields."""

    def __init__(self, model: Model) -> None:
        self.model = model
        self.report = model.report

    def run(self) -> None:
        self._names()
        for name in self.model.section("values"):
            self._value(name)
        for section in SECTIONS:
            for name in self.model.section(section):
                if section == "values" and "fields" not in self.model.section(section)[name]:
                    continue
                if section in ("enums", "policies", "translations"):
                    continue
                self.model.fields(section, name)
        self._recursion()
        for name in self.model.section("entities"):
            self._entity(name)

    def _names(self) -> None:
        seen: Dict[str, str] = {}
        for section in SECTIONS:
            for name in self.model.section(section):
                if name in seen:
                    self.report.add(self.model.src(section, name), "name/duplicate",
                                    "'%s' is already declared in %s" % (name, seen[name]))
                else:
                    seen[name] = section
        for name, aggregate in self.model.section("aggregates").items():
            for key, rejection in aggregate["refusals"].items():
                self._rejection_name(rejection, self.model.src("aggregates", name, "refusals", key), seen)
        for name, command in self.model.section("commands").items():
            for index, rule in enumerate(command.get("requires", [])):
                self._rejection_name(rule["rejection"], self.model.src("commands", name, "requires", index, "rejection"), seen)
        for name in self.model.section("commands"):
            self._form(name, "commands", "name/command-form", self._command_form(name))
        for name in self.model.section("events"):
            self._form(name, "events", "name/event-form", self._event_form(name))
        for name in self.model.section("queries"):
            self._form(name, "queries", "name/query-form", self._query_form(name))

    def _rejection_name(self, name: str, src: Src, seen: Dict[str, str]) -> None:
        if name in seen:
            self.report.add(src, "name/duplicate", "rejection '%s' has the name of an entry in %s" % (name, seen[name]))

    def _form(self, name: str, section: str, rule: str, problem: Optional[str]) -> None:
        if problem:
            self.report.add(self.model.src(section, name), rule, "'%s': %s" % (name, problem))

    @staticmethod
    def _command_form(name: str) -> Optional[str]:
        words = _WORD.findall(name)
        if len(words) < 2:
            return "a command is an imperative verb and a noun, at least two words"
        if words[0] in QUERY_PREFIXES:
            return "a command does not start with %s; that names a query" % words[0]
        if (is_past(words[0]) and words[0] not in IMPERATIVE_TOO) or is_past(words[-1]):
            return "a command is imperative; a past-tense name is an event"
        return None

    @staticmethod
    def _event_form(name: str) -> Optional[str]:
        words = _WORD.findall(name)
        if len(words) < 2 or not any(is_past(word) for word in words[1:]):
            return "an event is a noun and a past-tense verb"
        return None

    @staticmethod
    def _query_form(name: str) -> Optional[str]:
        words = _WORD.findall(name)
        if len(words) < 2 or words[0] not in QUERY_PREFIXES:
            return "a query starts with %s, then a noun" % ", ".join(QUERY_PREFIXES)
        return None

    def _value(self, name: str) -> None:
        value = self.model.section("values")[name]
        src = self.model.src("values", name)
        if ("base" in value) == ("fields" in value):
            self.report.add(src, "value/shape", "a value type has either a base or fields")
            return
        if "fields" in value:
            for key in _ALL_CONSTRAINTS:
                if key in value:
                    self.report.add(src.at(key), "value/shape", "'%s' applies to a base, not to a record" % key)
            return
        if "invariants" in value:
            self.report.add(src.at("invariants"), "value/shape", "invariants apply to a record; constrain a base with min, max and the like")
        self._constraints(value, src)

    def _constraints(self, value: dict, src: Src) -> None:
        base = value["base"]
        for key in _ALL_CONSTRAINTS:
            if key in value and key not in _CONSTRAINTS[base]:
                self.report.add(src.at(key), "value/constraint", "'%s' does not apply to base %s" % (key, base))
        if base == "decimal" and "scale" not in value:
            self.report.add(src, "value/constraint", "a decimal value type states its scale")
        if base == "text":
            self._text_constraints(value, src)
            return
        bounds = {}
        for key in ("min", "max"):
            if key in value:
                bounds[key] = parse_bound(base, value[key])
                if bounds[key] is None:
                    self.report.add(src.at(key), "value/constraint", "'%s' is not a value of base %s" % (value[key], base))
                elif base == "decimal" and bounds[key].scale > value.get("scale", bounds[key].scale):
                    self.report.add(src.at(key), "value/constraint", "'%s' has more digits than the scale allows" % value[key])
        if bounds.get("min") is not None and bounds.get("max") is not None and bounds["max"] < bounds["min"]:
            self.report.add(src.at("max"), "value/constraint", "max is below min; no value can meet both")

    def _text_constraints(self, value: dict, src: Src) -> None:
        if "max_length" in value and value.get("min_length", 0) > value["max_length"]:
            self.report.add(src.at("max_length"), "value/constraint", "max_length is below min_length; no value can meet both")
        if "pattern" in value:
            problem = pattern_problem(value["pattern"])
            if problem:
                self.report.add(src.at("pattern"), "value/constraint", problem)

    def _recursion(self) -> None:
        records = [("values", n) for n, v in self.model.section("values").items() if "fields" in v]
        records += [("entities", n) for n in self.model.section("entities")]
        contains: Dict[str, List[str]] = {}
        for section, name in records:
            fields = self.model.fields(section, name)
            contains[name] = [ft.element[1] for ft in fields.values() if ft.element[0] == "record"]
        for section, name in records:
            if self._reaches(name, name, contains, set()):
                self.report.add(self.model.src(section, name), "type/recursive", "record type '%s' contains itself" % name)

    def _reaches(self, start: str, target: str, contains: Dict[str, List[str]], seen: Set[str]) -> bool:
        for inner in contains.get(start, []):
            if inner == target:
                return True
            if inner not in seen:
                seen.add(inner)
                if self._reaches(inner, target, contains, seen):
                    return True
        return False

    def _entity(self, name: str) -> None:
        identity = self.model.section("entities")[name]["identity"]
        field = self.model.fields("entities", name).get(identity)
        declared = identity in self.model.section("entities")[name]["fields"]
        if (field is None and not declared) or (field is not None and field.type != ID):
            self.report.add(self.model.src("entities", name, "identity"), "entity/identity",
                            "identity '%s' must be a required field of type id" % identity)


class Rules:
    """Phase B: rules, state machines, sources and slices."""

    def __init__(self, model: Model) -> None:
        self.model = model
        self.report = model.report
        self.checker = Checker(model)

    def run(self) -> None:
        for section in ("values", "entities"):
            for name, decl in self.model.section(section).items():
                self._invariants(decl, self.model.src(section, name), {"self": self.model.fields(section, name)})
        for name in self.model.section("aggregates"):
            self._aggregate(name)
        for name in self.model.section("events"):
            self._event(name)
        for name in self.model.section("commands"):
            self._command(name)
        for name in self.model.section("read_models"):
            self._read_model(name)
        for name in self.model.section("queries"):
            self._query(name)
        for name in self.model.section("policies"):
            self._policy(name)
        for name in self.model.section("translations"):
            self._translation(name)
        self._sources()
        self._slices()

    # Helpers.
    def _resolve(self, section: str, name: str, src: Src, what: str) -> bool:
        if name in self.model.section(section):
            return True
        self.report.add(src, "ref/unresolved", "no %s named '%s'" % (what, name))
        return False

    def _invariants(self, decl: dict, src: Src, scope: Scope) -> None:
        for index, invariant in enumerate(decl.get("invariants", [])):
            self.checker.expect(invariant["rule"], src.at("invariants", index, "rule"), scope, BOOL, "an invariant")

    def _assign(self, expr: dict, src: Src, scope: Scope, target: FieldT, what: str) -> None:
        self.checker.assign(expr, src, scope, target, what)

    def _mapping(self, mapping: dict, src: Src, target: Fields, scope: Scope, what: str, skip=(), complete=True) -> None:
        self.checker.mapping(mapping, src, target, scope, what, skip, complete)

    def _has_identity(self, section: str, name: str, aggregate: str) -> None:
        identity = self.model.section("aggregates")[aggregate]["identity"]
        if self.model.fields("aggregates", aggregate).get(identity, FieldT(("none",))).type != ID:
            return  # reported once, on the aggregate
        if self.model.fields(section, name).get(identity, FieldT(("none",))).type != ID:
            self.report.add(self.model.src(section, name, "fields"), "aggregate/identity-missing",
                            "'%s' needs the field '%s' of type id, the identity of %s" % (name, identity, aggregate))

    # Aggregates.
    def _aggregate(self, name: str) -> None:
        aggregate = self.model.section("aggregates")[name]
        src = self.model.src("aggregates", name)
        state = self.model.fields("aggregates", name)
        if state.get(aggregate["identity"], FieldT(("none",))).type != ID:
            self.report.add(src.at("identity"), "aggregate/identity",
                            "identity '%s' must be a required state field of type id" % aggregate["identity"])
        self._invariants(aggregate, src, {"state": state})
        events = [e for e, decl in self.model.section("events").items() if decl["aggregate"] == name]
        if not any(self.model.section("events")[e].get("creates") for e in events):
            self.report.add(src, "aggregate/no-creating-event", "no event creates '%s'; mark one with creates: true" % name)
        if "lifecycle" in aggregate:
            self._lifecycle(name, aggregate["lifecycle"], src.at("lifecycle"), state, events)
            if "transition" not in aggregate["refusals"]:
                self.report.add(src.at("refusals"), "aggregate/transition-refusal",
                                "'%s' has a lifecycle; name the rejection for a command that no transition allows: 'transition'" % name)
        elif "transition" in aggregate["refusals"]:
            self.report.add(src.at("refusals", "transition"), "aggregate/transition-refusal",
                            "'%s' has no lifecycle, so no transition can refuse a command; remove 'transition'" % name)
        restricted = any(c["aggregate"] == name and "anyone" not in c["issued_by"] for c in self.model.section("commands").values())
        if restricted and "forbidden" not in aggregate["refusals"]:
            self.report.add(src.at("refusals"), "aggregate/forbidden-refusal",
                            "'%s' has a command that restricts who may issue it; name the rejection for an issuer who is not permitted: 'forbidden'" % name)
        elif not restricted and "forbidden" in aggregate["refusals"]:
            self.report.add(src.at("refusals", "forbidden"), "aggregate/forbidden-refusal",
                            "'%s' has no command that restricts who may issue it, so no issuer is refused; remove 'forbidden'" % name)

    def _lifecycle(self, name: str, lifecycle: dict, src: Src, state: Fields, events: List[str]) -> None:
        field = state.get(lifecycle["field"])
        if field is None or field.type[0] != "enum":
            self.report.add(src.at("field"), "machine/field",
                            "lifecycle field '%s' must be a required state field of an enum type" % lifecycle["field"])
            return
        enum = field.type[1]
        states = self.model.enum_members(enum)
        known = self._known_states(lifecycle, src, enum, states)
        triggered: Set[str] = set()
        for index, transition in enumerate(lifecycle["transitions"]):
            self._transition(name, transition, src.at("transitions", index), state, lifecycle, triggered)
        for event in events:
            if not self.model.section("events")[event].get("creates") and event not in triggered:
                self.report.add(self.model.src("events", event), "machine/untriggered-event",
                                "'%s' triggers no transition of %s, so no state allows it" % (event, name))
        self._ambiguity(lifecycle, src)
        if known:
            self._graph(lifecycle, src, states)

    def _known_states(self, lifecycle: dict, src: Src, enum: str, states: List[str]) -> bool:
        uses = [(("initial",), lifecycle["initial"])]
        uses += [(("terminal", i), s) for i, s in enumerate(lifecycle["terminal"])]
        for index, transition in enumerate(lifecycle["transitions"]):
            uses += [(("transitions", index, key), transition[key]) for key in ("from", "to")]
        known = True
        for path, state in uses:
            if state not in states:
                self.report.add(src.at(*path), "enum/unknown-member", "enum %s has no member '%s'" % (enum, state))
                known = False
        return known

    def _transition(self, name: str, transition: dict, src: Src, state: Fields, lifecycle: dict, triggered: Set[str]) -> None:
        if transition["from"] in lifecycle["terminal"]:
            self.report.add(src.at("from"), "machine/terminal-transition",
                            "'%s' is terminal; nothing leaves it" % transition["from"])
        event = transition["event"]
        if not self._resolve("events", event, src.at("event"), "event"):
            return
        decl = self.model.section("events")[event]
        if decl["aggregate"] not in self.model.section("aggregates"):
            return  # reported once, on the event
        if decl["aggregate"] != name:
            self.report.add(src.at("event"), "machine/foreign-trigger", "'%s' is an event of %s, not of %s" % (event, decl["aggregate"], name))
            return
        triggered.add(event)
        if decl.get("creates"):
            self.report.add(src.at("event"), "machine/creating-trigger",
                            "'%s' creates the aggregate; it puts it in the initial state and triggers no transition" % event)
        if "guard" in transition:
            scope = {"state": state, "event": self.model.fields("events", event)}
            self.checker.expect(transition["guard"], src.at("guard"), scope, BOOL, "a guard")

    def _ambiguity(self, lifecycle: dict, src: Src) -> None:
        seen: Dict[tuple, List[Optional[str]]] = {}
        for index, transition in enumerate(lifecycle["transitions"]):
            guard = json.dumps(transition["guard"], sort_keys=True) if "guard" in transition else None
            earlier = seen.setdefault((transition["from"], transition["event"]), [])
            if earlier and (guard is None or None in earlier or guard in earlier):
                self.report.add(src.at("transitions", index), "machine/ambiguous-transition",
                                "another transition from '%s' on %s can fire at the same time; give each a guard that excludes the other"
                                % (transition["from"], transition["event"]))
            earlier.append(guard)

    def _graph(self, lifecycle: dict, src: Src, states: List[str]) -> None:
        outgoing: Dict[str, List[str]] = {state: [] for state in states}
        for transition in lifecycle["transitions"]:
            outgoing[transition["from"]].append(transition["to"])
        reached = [lifecycle["initial"]]
        for state in reached:
            reached.extend(s for s in outgoing[state] if s not in reached)
        for state in states:
            if state not in reached:
                self.report.add(src, "machine/unreachable-state", "state '%s' cannot be reached from '%s'" % (state, lifecycle["initial"]))
            elif not outgoing[state] and state not in lifecycle["terminal"]:
                self.report.add(src, "machine/dead-end", "state '%s' has no transition out and is not declared terminal" % state)

    # Events.
    def _event(self, name: str) -> None:
        event = self.model.section("events")[name]
        src = self.model.src("events", name)
        aggregate = event["aggregate"]
        if not self._resolve("aggregates", aggregate, src.at("aggregate"), "aggregate"):
            return
        self._has_identity("events", name, aggregate)
        state = self.model.fields("aggregates", aggregate)
        creates = bool(event.get("creates"))
        scope: Scope = {"event": self.model.fields("events", name)}
        if not creates:
            scope["state"] = state
        identity = self.model.section("aggregates")[aggregate]["identity"]
        lifecycle_field = self.model.lifecycle_field(aggregate)
        targets: List[str] = []
        for index, change in enumerate(event["changes"]):
            kind = next(key for key in ("set", "clear", "append", "remove") if key in change)
            target = change[kind]
            change_src = src.at("changes", index)
            if target not in state:
                self.report.add(change_src.at(kind), "source/unknown-field", "%s has no state field '%s'" % (aggregate, target))
                continue
            if target == lifecycle_field:
                self.report.add(change_src.at(kind), "event/sets-lifecycle-field",
                                "'%s' is the lifecycle field; only a transition changes it" % target)
                continue
            if target == identity and not creates:
                self.report.add(change_src.at(kind), "event/changes-identity", "'%s' is the identity; it is set once, at creation" % target)
            if target == identity and creates and change.get("to") != {"ref": "event.%s" % identity}:
                self.report.add(change_src.at(kind), "event/creation-identity",
                                "'%s' is the identity; a creating event sets it from its own: { ref: event.%s }" % (target, identity))
            if target in targets:
                self.report.add(change_src.at(kind), "event/duplicate-change", "'%s' is already changed by this event" % target)
            targets.append(target)
            self._change(kind, change, change_src, state[target], scope)
        if creates:
            missing = [f for f, kind in state.items() if kind.required and f != lifecycle_field and f not in targets]
            if missing:
                self.report.add(src.at("changes"), "event/creation-incomplete",
                                "a creating event sets every required state field; not set: %s" % ", ".join(missing))

    def _change(self, kind: str, change: dict, src: Src, target: FieldT, scope: Scope) -> None:
        name = change[kind]
        if kind == "set":
            self._assign(change["to"], src.at("to"), scope, target, "state field '%s'" % name)
        elif kind == "clear":
            if not target.is_optional:
                self.report.add(src.at("clear"), "event/change-target", "clear needs an optional field; '%s' is %s" % (name, show(target.type)))
        elif not target.is_list:
            self.report.add(src.at(kind), "event/change-target", "%s needs a list field; '%s' is %s" % (kind, name, show(target.type)))
        elif kind == "append":
            self._assign(change["item"], src.at("item"), scope, FieldT(target.element), "an item of '%s'" % name)
        elif change["as"] in scope:
            self.report.add(src.at("as"), "expr/shadowed-name", "'%s' is already in scope; choose another name" % change["as"])
        else:
            inner = dict(scope)
            inner[change["as"]] = target.element
            self.checker.expect(change["where"], src.at("where"), inner, BOOL, "where")

    # Commands.
    def is_creating(self, command: dict) -> bool:
        first = self.model.section("events").get(command["emits"][0]["event"], {})
        return bool(first.get("creates")) and first.get("aggregate") == command["aggregate"]

    def _command(self, name: str) -> None:
        command = self.model.section("commands")[name]
        src = self.model.src("commands", name)
        aggregate = command["aggregate"]
        if not self._resolve("aggregates", aggregate, src.at("aggregate"), "aggregate"):
            return
        self._has_identity("commands", name, aggregate)
        scope: Scope = {"command": self.model.fields("commands", name)}
        if not self.is_creating(command):
            scope["state"] = self.model.fields("aggregates", aggregate)
        roles = command["issued_by"].get("roles", [])
        for index, role in enumerate(roles):
            self._role(role, src.at("issued_by", "roles", index))
        # A rule reads the issuer only where every issuer it can meet is in a role, and so has an identity.
        identified: Scope = dict(scope)
        identified[ISSUER] = {"id": FieldT(ID)}
        general = identified if list(command["issued_by"]) == ["roles"] else scope
        for index, rule in enumerate(command.get("requires", [])):
            rule_src = src.at("requires", index)
            for position, role in enumerate(rule.get("for", [])):
                if self._role(role, rule_src.at("for", position)) and role not in roles:
                    self.report.add(rule_src.at("for", position), "command/precondition-role",
                                    "'%s' is not a role that may issue %s, so this precondition never applies; "
                                    "name it in 'issued_by' or take it out of 'for'" % (role, name))
            self.checker.expect(rule["rule"], rule_src.at("rule"), identified if "for" in rule else general, BOOL, "a precondition")
        for index, emit in enumerate(command["emits"]):
            self._emit(name, aggregate, emit, index, src.at("emits", index), general)

    def _role(self, role: str, src: Src) -> bool:
        if role in self.model.section("roles"):
            return True
        self.report.add(src, "ref/unresolved", "no role named '%s'" % role)
        return False

    def _emit(self, name: str, aggregate: str, emit: dict, index: int, src: Src, scope: Scope) -> None:
        event = emit["event"]
        if not self._resolve("events", event, src.at("event"), "event"):
            return
        decl = self.model.section("events")[event]
        if decl["aggregate"] not in self.model.section("aggregates"):
            return  # reported once, on the event
        if decl["aggregate"] != aggregate:
            self.report.add(src.at("event"), "command/foreign-event",
                            "'%s' is an event of %s; %s acts on %s" % (event, decl["aggregate"], name, aggregate))
            return
        if decl.get("creates") and (index > 0 or "when" in emit):
            self.report.add(src.at("event"), "command/creation-order",
                            "'%s' creates the aggregate; it is emitted first and always" % event)
        identity = self.model.section("aggregates")[aggregate]["identity"]
        if identity in emit["with"] and emit["with"][identity] != {"ref": "command.%s" % identity}:
            self.report.add(src.at("with", identity), "command/event-identity",
                            "'%s' is the identity of %s; an emitted event takes it from the command: { ref: command.%s }"
                            % (identity, aggregate, identity))
        if "when" in emit:
            self.checker.expect(emit["when"], src.at("when"), scope, BOOL, "when")
        self._mapping(emit["with"], src.at("with"), self.model.fields("events", event), scope, "event " + event)

    # Read side.
    def _read_model(self, name: str) -> None:
        read_model = self.model.section("read_models")[name]
        src = self.model.src("read_models", name)
        fields = self.model.fields("read_models", name)
        key = fields.get(read_model["key"])
        if key is None or not key.required or not equatable(key.type):
            self.report.add(src.at("key"), "read-model/key", "key '%s' must be a required field of a scalar type" % read_model["key"])
            return
        for index, projection in enumerate(read_model["projections"]):
            self._projection(name, projection, src.at("projections", index), fields, read_model["key"])

    def _projection(self, name: str, projection: dict, src: Src, fields: Fields, key: str) -> None:
        if not self._resolve("events", projection["event"], src.at("event"), "event"):
            return
        scope: Scope = {"event": self.model.fields("events", projection["event"])}
        self._assign(projection["key"], src.at("key"), scope, fields[key], "key '%s'" % key)
        if projection["action"] == "delete":
            return
        if projection["action"] == "update":
            scope["row"] = fields
        mapping = dict(projection["set"])
        if key in mapping:
            self.report.add(src.at("set", key), "projection/sets-key", "'%s' is the key; the key expression gives its value" % key)
            del mapping[key]
        self._mapping(mapping, src.at("set"), fields, scope, "read model " + name, skip=(key,),
                      complete=projection["action"] == "insert")

    def _query(self, name: str) -> None:
        query = self.model.section("queries")[name]
        src = self.model.src("queries", name)
        if not self._resolve("read_models", query["read_model"], src.at("read_model"), "read model"):
            return
        if "where" in query:
            scope = {"row": self.model.fields("read_models", query["read_model"]), "parameters": self.model.fields("queries", name)}
            self.checker.expect(query["where"], src.at("where"), scope, BOOL, "where")

    def _policy(self, name: str) -> None:
        policy = self.model.section("policies")[name]
        src = self.model.src("policies", name)
        if not self._resolve("events", policy["event"], src.at("event"), "event"):
            return
        scope: Scope = {"event": self.model.fields("events", policy["event"])}
        if "reads" in policy:
            reads = policy["reads"]
            if not self._resolve("read_models", reads["read_model"], src.at("reads", "read_model"), "read model"):
                return
            fields = self.model.fields("read_models", reads["read_model"])
            key = fields.get(self.model.section("read_models")[reads["read_model"]]["key"])
            if key is not None:
                self._assign(reads["key"], src.at("reads", "key"), scope, key, "the key of " + reads["read_model"])
            scope["row"] = fields
        if "when" in policy:
            self.checker.expect(policy["when"], src.at("when"), scope, BOOL, "when")
        self._issues(policy, src, scope)

    def _translation(self, name: str) -> None:
        translation = self.model.section("translations")[name]
        src = self.model.src("translations", name)
        if not self._resolve("externals", translation["from"], src.at("from"), "external"):
            return
        self._issues(translation, src, {"external": self.model.fields("externals", translation["from"])})

    def _issues(self, decl: dict, src: Src, scope: Scope) -> None:
        if self._resolve("commands", decl["issues"], src.at("issues"), "command"):
            allowed = self.model.section("commands")[decl["issues"]]["issued_by"]
            if "anyone" not in allowed and "automation" not in allowed:
                self.report.add(src.at("issues"), "command/automation-not-permitted",
                                "%s issues %s, which no automation may issue; add 'automation: true' to its 'issued_by'"
                                % (src.path[-1], decl["issues"]))
            self._mapping(decl["with"], src.at("with"), self.model.fields("commands", decl["issues"]), scope, "command " + decl["issues"])

    # Sources: every field and every event comes from somewhere.
    def _sources(self) -> None:
        emitted = {emit["event"] for command in self.model.section("commands").values() for emit in command["emits"]}
        changed: Dict[str, Set[str]] = {}
        for name, event in self.model.section("events").items():
            if name not in emitted:
                self.report.add(self.model.src("events", name), "source/unsourced-event", "no command emits '%s'" % name)
            for change in event["changes"]:
                changed.setdefault(event["aggregate"], set()).update(change[k] for k in ("set", "append") if k in change)
        for name in self.model.section("aggregates"):
            skip = (self.model.lifecycle_field(name),)
            self._unsourced("aggregates", name, "state", changed.get(name, set()), skip, "no event sets state field '%s'")
        for name, read_model in self.model.section("read_models").items():
            written = {f for p in read_model["projections"] for f in p.get("set", {})}
            self._unsourced("read_models", name, "fields", written, (read_model["key"],), "no projection sets field '%s'")

    def _unsourced(self, section: str, name: str, key: str, written: Set[str], skip, message: str) -> None:
        for field in self.model.section(section)[name][key]:
            if field not in written and field not in skip:
                self.report.add(self.model.src(section, name, key, field), "source/unsourced-field", message % field)

    # Slices.
    _ELEMENT = {"state-change": ("command", "commands"), "state-view": ("read_model", "read_models"),
                "automation": ("policy", "policies"), "translation": ("translation", "translations")}

    def _slices(self) -> None:
        sliced: Dict[tuple, str] = {}
        for name, (body, src) in self.model.slices.items():
            key, section = self._ELEMENT[body["type"]]
            self._case_names(body, src)
            if not self._resolve(section, body[key], src.at(key), key.replace("_", " ")):
                continue
            if (section, body[key]) in sliced:
                self.report.add(src.at(key), "slice/duplicate-element",
                                "'%s' already has the slice '%s'" % (body[key], sliced[(section, body[key])]))
                continue
            sliced[(section, body[key])] = name
            if body["type"] == "state-change":
                self._coverage(body, src)
        for _, section in self._ELEMENT.values():
            for element in self.model.section(section):
                if (section, element) not in sliced:
                    self.report.add(self.model.src(section, element), "slice/unsliced-element", "'%s' has no slice, so no case checks it" % element)

    def _case_names(self, body: dict, src: Src) -> None:
        names: Set[str] = set()
        for index, case in enumerate(body["cases"]):
            if case["name"] in names:
                self.report.add(src.at("cases", index, "name"), "case/duplicate-name", "case '%s' is already in this slice" % case["name"])
            names.add(case["name"])

    def _coverage(self, body: dict, src: Src) -> None:
        command = self.model.section("commands")[body["command"]]
        if command["aggregate"] not in self.model.section("aggregates"):
            return  # reported once, on the command
        refusals = self.model.section("aggregates")[command["aggregate"]]["refusals"]
        declared = [rule["rejection"] for rule in command.get("requires", [])]
        allowed = declared + list(refusals.values())
        expected = []
        for index, case in enumerate(body["cases"]):
            rejection = case["then"].get("rejected")
            if rejection is not None and rejection not in allowed:
                self.report.add(src.at("cases", index, "then", "rejected"), "case/unknown-rejection",
                                "%s cannot be rejected with '%s'" % (body["command"], rejection))
            expected.append(rejection)
        if None not in expected:
            self.report.add(src.at("cases"), "slice/missing-accepted-case", "no case shows %s being accepted" % body["command"])
        for rejection in dict.fromkeys(declared):
            if rejection not in expected:
                self.report.add(src.at("cases"), "slice/rejection-not-covered", "no case shows the rejection '%s'" % rejection)
