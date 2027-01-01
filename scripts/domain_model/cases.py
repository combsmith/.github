"""Layer 2, part two: run every case against the declared rules.

A case is an example. The rules decide its outcome; the case only states which
outcome it expects. A case that expects anything else fails.
"""

from __future__ import annotations

import json
from typing import Dict, List, NamedTuple, Optional, Set, Tuple

from . import patterns
from .expr import EvalError, Evaluator
from .findings import Src
from .model import ID, ISSUER, FieldT, Fields, Model, Type, show
from .static import parse_bound
from .values import Dec, parse_date, parse_instant


class Problem(Exception):
    """A step of a case that the rules do not allow."""

    def __init__(self, rule: str, message: str) -> None:
        super().__init__(message)
        self.rule = rule
        self.message = message


class Refused(Exception):
    """An event has no transition from the current state."""


class Outcome(NamedTuple):
    rejected: Optional[str]
    events: List[Tuple[str, dict]]
    state: Optional[dict]
    transitions: Tuple[Tuple[str, int], ...] = ()  # (aggregate, position) of each transition an accepted command fired
    forbidden: bool = False  # rejected because the issuer is not permitted


# The outcomes of a policy.
ISSUED, NOT_WHEN, NO_ROW = "issued", "not-when", "no-row"


def plain(value):
    """A value as plain data with one spelling, for comparing and for messages."""
    if isinstance(value, dict):
        return {key: plain(item) for key, item in value.items() if item is not None}
    if isinstance(value, list):
        return [plain(item) for item in value]
    if isinstance(value, (bool, int, str)):
        return value
    return str(value) if isinstance(value, Dec) else value.isoformat()


def render(value) -> str:
    return json.dumps(plain(value), sort_keys=True, ensure_ascii=True)


class Engine:
    def __init__(self, model: Model) -> None:
        self.model = model
        self.report = model.report
        self.evaluator = Evaluator(model)
        self.fired: List[Tuple[str, int]] = []  # every transition taken, in order

    # Decoding example data against declared types.
    def decode_record(self, data: dict, fields: Fields, src: Src, what: str) -> Optional[dict]:
        before = len(self.report)
        record = {}
        for key in data:
            if key not in fields:
                self.report.add(src.at(key), "case/data", "%s has no field '%s'" % (what, key))
        for name, field in fields.items():
            if name in data:
                record[name] = self._decode(data[name], field, src.at(name))
            elif field.is_list:
                record[name] = []
            elif field.required:
                self.report.add(src, "case/data", "%s needs the field '%s'" % (what, name))
        if len(self.report) != before:
            return None
        for message in self.record_problems(record, fields):
            self.report.add(src, "case/data", message)
        return record if len(self.report) == before else None

    def _decode(self, raw, field: FieldT, src: Src):
        if field.is_list:
            if not isinstance(raw, list):
                self.report.add(src, "case/data", "a list is needed here")
                return None
            return [self._decode_element(item, field.element, src.at(index)) for index, item in enumerate(raw)]
        return self._decode_element(raw, field.element, src)

    def _decode_element(self, raw, kind: Type, src: Src):
        if kind[0] == "record":
            if not isinstance(raw, dict):
                self.report.add(src, "case/data", "a %s is written as a mapping of its fields" % kind[1])
                return None
            return self.decode_record(raw, self.model.record_fields(kind[1]), src, kind[1])
        value = self._scalar(raw, kind)
        if value is None:
            self.report.add(src, "case/data", "%s is not a value of type %s" % (json.dumps(raw, sort_keys=True), show(kind)))
        return value

    def decode_value(self, raw, kind: Type, src: Src):
        """Decode one value of a scalar type. None means a problem was reported."""
        return self._decode_element(raw, kind, src)

    def _scalar(self, raw, kind: Type):
        name = kind[0]
        if name == "bool":
            return raw if isinstance(raw, bool) else None
        if name == "int":
            return raw if isinstance(raw, int) and not isinstance(raw, bool) else None
        if name == "decimal":
            return Dec.parse(raw)
        if name == "date":
            return parse_date(raw)
        if name == "instant":
            return parse_instant(raw)
        if name == "enum":
            return raw if isinstance(raw, str) and raw in self.model.enum_members(kind[1]) else None
        return raw if isinstance(raw, str) else None

    # Constraints and invariants on values.
    def record_problems(self, record: dict, fields: Fields) -> List[str]:
        problems: List[str] = []
        for name, field in fields.items():
            value = record.get(name)
            if value is None:
                continue
            items = value if field.is_list else [value]
            for item in items:
                problems += ["field '%s': %s" % (name, p) for p in self._element_problems(item, field)]
            if field.is_list and field.element[0] == "record":
                problems += self._identity_problems(name, items, field.element[1])
        return problems

    def _identity_problems(self, name: str, items: List[dict], record: str) -> List[str]:
        entity = self.model.section("entities").get(record)
        if entity is None:
            return []
        identities = [item[entity["identity"]] for item in items]
        repeated = sorted({i for i in identities if identities.count(i) > 1})
        return ["field '%s': two %s entities have the identity '%s'" % (name, record, i) for i in repeated]

    def _element_problems(self, value, field: FieldT) -> List[str]:
        if field.element[0] == "record":
            name = field.element[1]
            fields = self.model.record_fields(name)
            decl = self.model.section(self.model.record_section(name))[name]
            return self.record_problems(value, fields) + self.invariant_problems(decl, {"self": value}, name)
        if field.scalar is None:
            return []
        return self._scalar_problems(value, field.scalar)

    def _scalar_problems(self, value, name: str) -> List[str]:
        decl = self.model.section("values")[name]
        base = decl["base"]
        shown = render(value)
        problems = []
        if base == "decimal" and value.scale > decl["scale"]:
            problems.append("%s has more than %d decimal places (%s)" % (shown, decl["scale"], name))
        for key, breaks in (("min", lambda bound: value < bound), ("max", lambda bound: value > bound)):
            if key in decl and base != "text" and breaks(parse_bound(base, decl[key])):
                problems.append("%s breaks %s %s of %s" % (shown, key, decl[key], name))
        if base == "text":
            if len(value) < decl.get("min_length", 0) or len(value) > decl.get("max_length", len(value)):
                problems.append("%s breaks the length limits of %s" % (shown, name))
            if "pattern" in decl and not patterns.matches(patterns.parse(decl["pattern"]), value):
                problems.append("%s does not match the pattern of %s" % (shown, name))
        return problems

    def invariant_problems(self, decl: dict, env: dict, owner: str) -> List[str]:
        broken = []
        for invariant in decl.get("invariants", []):
            if not self.evaluator.value(invariant["rule"], env):
                broken.append("invariant '%s' of %s does not hold" % (invariant["name"], owner))
        return broken

    # Aggregates: applying events.
    def _mapped(self, mapping: dict, env: dict, fields: Fields) -> dict:
        record = {name: self.evaluator.value(expr, env) for name, expr in mapping.items()}
        for name, field in fields.items():
            if field.is_list:
                record.setdefault(name, [])
        return record

    def _checked(self, record: dict, fields: Fields, what: str) -> dict:
        problems = self.record_problems(record, fields)
        if problems:
            raise Problem("case/invariant-violated", "%s: %s" % (what, "; ".join(problems)))
        return record

    def apply(self, aggregate: str, state: Optional[dict], event: str, data: dict) -> dict:
        """Return the state after ``event``. Raise Refused or Problem when the rules forbid it."""
        decl = self.model.section("aggregates")[aggregate]
        lifecycle = decl.get("lifecycle")
        creates = bool(self.model.section("events")[event].get("creates"))
        if creates != (state is None):
            raise Refused("%s %s" % (event, "needs a %s that exists" % aggregate if state is None else "creates a %s that already exists" % aggregate))
        fields = self.model.fields("aggregates", aggregate)
        env = {"event": data, "state": state}
        if creates:
            new = {name: [] for name, field in fields.items() if field.is_list}
            if lifecycle:
                new[lifecycle["field"]] = lifecycle["initial"]
        else:
            new = dict(state)  # without a lifecycle, every event of an instance that exists applies
            if lifecycle:
                index = self._transition(lifecycle, state, event, env)
                new[lifecycle["field"]] = lifecycle["transitions"][index]["to"]
                self.fired.append((aggregate, index))
        for change in self.model.section("events")[event]["changes"]:
            self._change(change, new, env)
        self._checked(new, fields, "after %s" % event)
        broken = self.invariant_problems(decl, {"state": new}, aggregate)
        if broken:
            raise Problem("case/invariant-violated", "after %s: %s" % (event, "; ".join(broken)))
        return new

    def _transition(self, lifecycle: dict, state: dict, event: str, env: dict) -> int:
        """The position of the one transition that fires."""
        current = state[lifecycle["field"]]
        enabled = [i for i, t in enumerate(lifecycle["transitions"])
                   if t["from"] == current and t["event"] == event and ("guard" not in t or self.evaluator.value(t["guard"], env))]
        if not enabled:
            raise Refused("no transition from '%s' on %s is allowed" % (current, event))
        if len(enabled) > 1:
            raise Problem("case/ambiguous-transition", "%d transitions from '%s' on %s can fire; their guards overlap"
                          % (len(enabled), current, event))
        return enabled[0]

    def _change(self, change: dict, new: dict, env: dict) -> None:
        if "set" in change:
            new[change["set"]] = self.evaluator.value(change["to"], env)
        elif "clear" in change:
            new[change["clear"]] = None
        elif "append" in change:
            new[change["append"]] = new[change["append"]] + [self.evaluator.value(change["item"], env)]
        else:
            kept = []
            for item in new[change["remove"]]:
                inner = dict(env)
                inner[change["as"]] = item
                if not self.evaluator.value(change["where"], inner):
                    kept.append(item)
            new[change["remove"]] = kept

    def history(self, events: List[Tuple[str, dict]]) -> Dict[Tuple[str, str], dict]:
        """Fold given events into one state per aggregate instance."""
        streams: Dict[Tuple[str, str], dict] = {}
        for event, data in events:
            aggregate = self.model.section("events")[event]["aggregate"]
            identity = data[self.model.section("aggregates")[aggregate]["identity"]]
            try:
                streams[(aggregate, identity)] = self.apply(aggregate, streams.get((aggregate, identity)), event, data)
            except Refused as refused:
                raise Problem("case/given-not-possible", "the given events are not a possible history: %s" % refused) from None
        return streams

    # Commands.
    def decide(self, name: str, data: dict, state: Optional[dict], creating: bool, issuer: dict) -> Outcome:
        command = self.model.section("commands")[name]
        aggregate = command["aggregate"]
        refusals = self.model.section("aggregates")[aggregate]["refusals"]
        if not self.model.permits(name, issuer):
            return Outcome(refusals["forbidden"], [], None, forbidden=True)
        if creating != (state is None):
            return Outcome(refusals["present" if creating else "absent"], [], None)
        env = {"command": data, "state": state, ISSUER: issuer}
        for rule in command.get("requires", []):
            if "for" in rule and issuer.get("role") not in rule["for"]:
                continue
            if not self.evaluator.value(rule["rule"], env):
                return Outcome(rule["rejection"], [], None)
        events = []
        current = state
        before = len(self.fired)
        for emit in command["emits"]:
            if "when" in emit and not self.evaluator.value(emit["when"], env):
                continue
            fields = self.model.fields("events", emit["event"])
            record = self._checked(self._mapped(emit["with"], env, fields), fields, "event %s" % emit["event"])
            try:
                current = self.apply(aggregate, current, emit["event"], record)
            except Refused:
                return Outcome(refusals["transition"], [], None)
            events.append((emit["event"], record))
        return Outcome(None, events, current, tuple(self.fired[before:]))

    # Read models.
    def project(self, name: str, events: List[Tuple[str, dict]]) -> Dict[object, dict]:
        read_model = self.model.section("read_models")[name]
        fields = self.model.fields("read_models", name)
        rows: Dict[object, dict] = {}
        for event, data in events:
            for projection in read_model["projections"]:
                if projection["event"] == event:
                    self._project_one(name, projection, {"event": data}, rows, fields, read_model["key"])
        return rows

    def _project_one(self, name: str, projection: dict, env: dict, rows: Dict[object, dict], fields: Fields, key_field: str) -> None:
        key = self.evaluator.value(projection["key"], env)
        action = projection["action"]
        if (action == "insert") == (key in rows):
            raise Problem("case/projection-conflict", "%s on %s: the row %s %s"
                          % (action, projection["event"], render(key), "already exists" if action == "insert" else "does not exist"))
        if action == "delete":
            del rows[key]
            return
        row = {name_: [] for name_, field in fields.items() if field.is_list} if action == "insert" else dict(rows[key])
        env = dict(env, row=rows.get(key))
        row.update({field: self.evaluator.value(expr, env) for field, expr in projection["set"].items()})
        row[key_field] = key
        rows[key] = self._checked(row, fields, "row of %s after %s" % (name, projection["event"]))

    # Policies and translations.
    def react(self, name: str, event: dict, rows: Optional[Dict[object, dict]]) -> Tuple[str, List[Tuple[str, dict]]]:
        """The outcome of a policy, ISSUED, NOT_WHEN or NO_ROW, and the commands it issues."""
        policy = self.model.section("policies")[name]
        env = {"event": event}
        if "reads" in policy:
            row = rows.get(self.evaluator.value(policy["reads"]["key"], env))
            if row is None:
                return NO_ROW, []
            env["row"] = row
        if "when" in policy and not self.evaluator.value(policy["when"], env):
            return NOT_WHEN, []
        return ISSUED, [self.issue(policy, env)]

    def issue(self, decl: dict, env: dict) -> Tuple[str, dict]:
        fields = self.model.fields("commands", decl["issues"])
        return decl["issues"], self._checked(self._mapped(decl["with"], env, fields), fields, "command %s" % decl["issues"])


class CaseRunner:
    """Runs the cases of every slice and reports the ones the rules contradict."""

    def __init__(self, model: Model) -> None:
        self.model = model
        self.report = model.report
        self.engine = Engine(model)
        self.fired: Set[Tuple[str, int]] = set()  # transitions that the command of a case fired
        self.shown: Set[Tuple[str, str]] = set()  # outcomes of policies that a case showed
        self.refused: Set[str] = set()  # commands that a case showed refusing an issuer who is not permitted
        self.accepted: Set[Tuple[str, str]] = set()  # (command, role) of each case in which the role's command is accepted

    def run(self) -> int:
        count = 0
        for body, src in self.model.slices.values():
            method = getattr(self, "_" + body["type"].replace("-", "_"))
            for index, case in enumerate(body["cases"]):
                count += 1
                case_src = src.at("cases", index)
                try:
                    method(body, case, case_src)
                except Problem as problem:
                    self.report.add(case_src, problem.rule, "case '%s': %s" % (case["name"], problem.message))
                except EvalError as error:
                    self.report.add(case_src, "case/evaluation-error", "case '%s': %s" % (case["name"], error))
        if not len(self.report):
            self._coverage()
        return count

    def _coverage(self) -> None:
        """Every transition, permitted role and policy outcome needs a case. Checked once every case passes."""
        for name, aggregate in self.model.section("aggregates").items():
            for index, transition in enumerate(aggregate.get("lifecycle", {}).get("transitions", [])):
                if (name, index) not in self.fired:
                    self.report.add(self.model.src("aggregates", name, "lifecycle", "transitions", index), "case/transition-not-covered",
                                    "no state change case fires this transition of %s (from '%s' to '%s' on %s%s); "
                                    "the command in 'when' must cause it, and a 'given' history does not count"
                                    % (name, transition["from"], transition["to"], transition["event"],
                                       ", with its guard true" if "guard" in transition else ""))
        for name, command in self.model.section("commands").items():
            if self.model.restricted(name) and name not in self.refused:
                self.report.add(self.model.src("commands", name, "issued_by"), "case/issuer-refusal-not-covered",
                                "no state change case shows %s refused because its issuer is not permitted; add one that expects %s"
                                % (name, self.model.section("aggregates")[command["aggregate"]]["refusals"]["forbidden"]))
            for index, role in enumerate(command["issued_by"].get("roles", [])):
                if (name, role) not in self.accepted:
                    self.report.add(self.model.src("commands", name, "issued_by", "roles", index), "case/issuer-role-not-covered",
                                    "no state change case shows %s accepted when the role '%s' issues it; "
                                    "add one with that issuer, or remove the role from 'issued_by'" % (name, role))
        for name, policy in self.model.section("policies").items():
            src = self.model.src("policies", name)
            if (name, ISSUED) not in self.shown:
                self.report.add(src, "case/policy-outcome-not-covered", "no automation case shows %s issuing %s" % (name, policy["issues"]))
            if "when" in policy and (name, NOT_WHEN) not in self.shown:
                self.report.add(src.at("when"), "case/policy-outcome-not-covered",
                                "no automation case shows %s issuing nothing because its 'when' is false" % name)

    # Decoding the parts of a case. None means a problem was reported.
    def _instances(self, items: List[dict], src: Src, key: str, section: str, single: bool = False) -> Optional[List[Tuple[str, dict]]]:
        decoded = []
        for index, item in enumerate(items):
            name = item[key]
            item_src = src if single else src.at(index)
            if name not in self.model.section(section):
                self.report.add(item_src.at(key), "ref/unresolved", "no %s named '%s'" % (key, name))
                decoded.append(None)
                continue
            record = self.engine.decode_record(item["with"], self.model.fields(section, name), item_src.at("with"), name)
            decoded.append(None if record is None else (name, record))
        return None if None in decoded else decoded

    def _events(self, items: List[dict], src: Src, single: bool = False) -> Optional[List[Tuple[str, dict]]]:
        return self._instances(items, src, "event", "events", single)

    def _mismatch(self, src: Src, name: str, what: str, expected, actual) -> None:
        self.report.add(src, "case/then-mismatch", "case '%s': %s: the case expects %s, the rules give %s"
                        % (name, what, render(expected), render(actual)))

    def _compare(self, src: Src, name: str, what: str, expected, actual) -> None:
        if plain(expected) != plain(actual):
            self._mismatch(src, name, what, expected, actual)

    @staticmethod
    def _named(items: List[Tuple[str, dict]], key: str) -> List[dict]:
        return [{key: name, "with": record} for name, record in items]

    # One method per slice type.
    def _state_change(self, body: dict, case: dict, src: Src) -> None:
        name = body["command"]
        command = self.model.section("commands")[name]
        aggregate = command["aggregate"]
        given = self._events(case.get("given", []), src.at("given"))
        data = self.engine.decode_record(case["when"], self.model.fields("commands", name), src.at("when"), name)
        then = case["then"]
        expected_events = self._events(then.get("events", []), src.at("then", "events"))
        expected_state = None
        if "state" in then:
            expected_state = self.engine.decode_record(then["state"], self.model.fields("aggregates", aggregate),
                                                       src.at("then", "state"), "the state of " + aggregate)
            if expected_state is None:
                return
        issuer = self._issuer(name, case, src.at("issuer"))
        if given is None or data is None or expected_events is None or issuer is None:
            return
        for index, (event, _) in enumerate(given):
            if self.model.section("events")[event]["aggregate"] != aggregate:
                self.report.add(src.at("given", index, "event"), "case/foreign-event",
                                "'%s' is not an event of %s, the aggregate %s acts on" % (event, aggregate, name))
                return
        streams = self.engine.history(given)
        identity = data[self.model.section("aggregates")[aggregate]["identity"]]
        first = self.model.section("events")[command["emits"][0]["event"]]
        outcome = self.engine.decide(name, data, streams.get((aggregate, identity)), bool(first.get("creates")), issuer)
        self.fired.update(outcome.transitions)
        if outcome.forbidden:
            self.refused.add(name)
        if outcome.rejected is None and "role" in issuer:
            self.accepted.add((name, issuer["role"]))
        before = len(self.report)
        self._compare_outcome(case, src, then, outcome, expected_events, expected_state)
        if outcome.events and len(self.report) == before:
            self._repeat(name, case, src, (data, outcome.state, bool(first.get("creates")), issuer))

    def _repeat(self, name: str, case: dict, src: Src, again: tuple) -> None:
        """Issue the accepted command of a case once more, on the state it left, and hold the result to 'repeat'.

        A command recorded by key is not issued again: the record, not a rule, answers its repeat.
        """
        declared = self.model.section("commands")[name]["repeat"]
        if declared["by"] == "key":
            return
        try:
            outcome = self.engine.decide(name, *again)
        except (Problem, EvalError) as stopped:
            actual = "a step the rules do not allow (%s)" % stopped
        else:
            if declared["by"] == "nature" and not outcome.rejected and not outcome.events:
                return
            if declared["by"] == "refusal" and outcome.rejected == declared["rejection"]:
                return
            actual = ("the rejection %s" % outcome.rejected if outcome.rejected
                      else "acceptance with %s" % (render(self._named(outcome.events, "event")) if outcome.events else "no event"))
        expected = ("accepted with no event, by nature" if declared["by"] == "nature"
                    else "refused with %s" % declared["rejection"])
        self.report.add(src, "case/repeat-mismatch", "case '%s': %s declares that a repeat is %s, but issued again after this case "
                        "the rules give %s" % (case["name"], name, expected, actual))

    def _issuer(self, command: str, case: dict, src: Src) -> Optional[dict]:
        """The issuer of a case, with its identity decoded. None means a problem was reported."""
        issuer = dict(case["issuer"])
        if "role" not in issuer:
            return issuer
        role = issuer["role"]
        if role not in self.model.section("roles"):
            self.report.add(src.at("role"), "ref/unresolved", "no role named '%s'" % role)
            return None
        reads = self.model.permits(command, issuer) and self.model.reads_issuer(command, role)
        if reads != ("id" in issuer):
            self.report.add(src, "case/issuer-identity", "case '%s': %s rule of %s that applies to '%s' reads the issuer's identity; %s 'id'"
                            % (case["name"], "a" if reads else "no", command, role, "give" if reads else "remove"))
            return None
        if reads:
            issuer["id"] = self.engine.decode_value(issuer["id"], ID, src.at("id"))
            if issuer["id"] is None:
                return None
        return issuer

    def _compare_outcome(self, case: dict, src: Src, then: dict, outcome: Outcome, expected_events, expected_state) -> None:
        name = case["name"]
        then_src = src.at("then")
        if "rejected" in then:
            if outcome.rejected != then["rejected"]:
                actual = "the rejection %s" % outcome.rejected if outcome.rejected else "acceptance with %s" % render(self._named(outcome.events, "event"))
                self.report.add(then_src.at("rejected"), "case/then-mismatch",
                                "case '%s': the case expects the rejection %s, the rules give %s" % (name, then["rejected"], actual))
            return
        if outcome.rejected:
            self.report.add(then_src, "case/then-mismatch",
                            "case '%s': the case expects events, the rules give the rejection %s" % (name, outcome.rejected))
            return
        self._compare(then_src.at("events"), name, "events", self._named(expected_events, "event"), self._named(outcome.events, "event"))
        if expected_state is not None:
            self._compare(then_src.at("state"), name, "state", expected_state, outcome.state)

    def _state_view(self, body: dict, case: dict, src: Src) -> None:
        name = body["read_model"]
        read_model = self.model.section("read_models")[name]
        fields = self.model.fields("read_models", name)
        given = self._events(case["given"], src.at("given"))
        rows_src = src.at("then", "rows")
        expected = [self.engine.decode_record(row, fields, rows_src.at(index), name) for index, row in enumerate(case["then"]["rows"])]
        if given is None or None in expected:
            return
        keys = [render(row[read_model["key"]]) for row in expected]
        if len(set(keys)) != len(keys):
            self.report.add(rows_src, "case/data", "two expected rows have the same key")
            return
        self.engine.history(given)
        actual = self.engine.project(name, given)
        ordered = sorted(actual.values(), key=lambda row: render(row[read_model["key"]]))
        self._compare(rows_src, case["name"], "rows", sorted(expected, key=lambda row: render(row[read_model["key"]])), ordered)

    def _automation(self, body: dict, case: dict, src: Src) -> None:
        name = body["policy"]
        policy = self.model.section("policies")[name]
        given = self._events(case.get("given", []), src.at("given"))
        trigger = self._events([case["when"]], src.at("when"), single=True)
        expected = self._commands(case, src)
        if given is None or trigger is None or expected is None:
            return
        if trigger[0][0] != policy["event"]:
            self.report.add(src.at("when", "event"), "case/data",
                            "%s reacts to %s, not to %s" % (name, policy["event"], trigger[0][0]))
            return
        events = given + trigger
        self.engine.history(events)
        rows = self.engine.project(policy["reads"]["read_model"], events) if "reads" in policy else None
        outcome, actual = self.engine.react(name, trigger[0][1], rows)
        self.shown.add((name, outcome))
        self._compare(src.at("then", "commands"), case["name"], "commands", self._named(expected, "command"), self._named(actual, "command"))

    def _translation(self, body: dict, case: dict, src: Src) -> None:
        translation = self.model.section("translations")[body["translation"]]
        external = translation["from"]
        data = self.engine.decode_record(case["when"], self.model.fields("externals", external), src.at("when"), external)
        expected = self._commands(case, src)
        if data is None or expected is None:
            return
        actual = [self.engine.issue(translation, {"external": data})]
        self._compare(src.at("then", "commands"), case["name"], "commands", self._named(expected, "command"), self._named(actual, "command"))

    def _commands(self, case: dict, src: Src) -> Optional[List[Tuple[str, dict]]]:
        return self._instances(case["then"]["commands"], src.at("then", "commands"), "command", "commands")
