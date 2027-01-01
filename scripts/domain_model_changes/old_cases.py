"""Running the cases of the old version against the new rules, with the one rules engine.

An old case that now has another outcome is evidence of a change in behaviour that no comparison of texts can talk away,
and it also shows a case that was edited to hide one. It proves nothing about what no case shows.
"""

from __future__ import annotations

from typing import Dict, List, NamedTuple, Optional, Tuple

from domain_model.cases import Engine, Problem, plain, render
from domain_model.expr import EvalError
from domain_model.findings import Report, Src
from domain_model.model import FieldT, Fields, Model

_SUBJECTS = {"state-change": ("command", "commands"), "state-view": ("read_model", "read_models"),
             "automation": ("policy", "policies"), "translation": ("translation", "translations")}
ACCEPTED, CHANGED, NOT_COMPARABLE = "now-accepted", "outcome-changed", "not-comparable"


class Result(NamedTuple):
    kind: str
    slice: str
    case: int  # position in the slice
    message: str


class _NotComparable(Exception):
    """The data of an old case does not fit the new declarations."""


class _Run:
    """One case under the rules of one version. Both versions see the same data."""

    def __init__(self, model: Model, old: Model) -> None:
        # A report of its own: what an old case does here says nothing about the validity of the new model.
        self.model, self.old, self.report = model, old, Report()
        self.engine = Engine(model)
        self.engine.report = self.report

    def _record(self, section: str, name: str, data: dict) -> dict:
        if name not in self.model.section(section):
            raise _NotComparable("%s is gone" % name)
        record = self.engine.decode_record(data, self.model.fields(section, name), Src("", ()), name)
        if record is None:
            raise _NotComparable("; ".join(sorted({finding.message for finding in self.report.findings()})))
        return record

    def _events(self, items: List[dict]) -> List[Tuple[str, dict]]:
        return [(item["event"], self._record("events", item["event"], item["with"])) for item in items]

    def _known(self, record: dict, fields: Fields) -> dict:
        """A record without the fields that only the new version has."""
        return {name: self._part(record[name], field) for name, field in fields.items() if record.get(name) is not None}

    def _part(self, value, field: FieldT):
        if isinstance(value, list):
            return [self._part(item, field) for item in value]
        if isinstance(value, dict) and field.element[0] == "record":
            return self._known(value, self.old.record_fields(field.element[1]))
        return plain(value)

    def _named(self, section: str, items: List[Tuple[str, dict]]) -> List[dict]:
        return [{name: self._known(record, self.old.fields(section, name)) if name in self.old.section(section) else plain(record)}
                for name, record in items]

    def outcome(self, body: dict, case: dict) -> Dict[str, object]:
        try:
            return getattr(self, "_" + body["type"].replace("-", "_"))(body, case)
        except (Problem, EvalError) as stopped:
            return {"stopped": str(stopped)}

    def _state_change(self, body: dict, case: dict) -> Dict[str, object]:
        name, issuer = body["command"], case["issuer"]
        command = self.model.section("commands")[name]
        aggregate = command["aggregate"]
        given = self._events(case.get("given", []))
        data = self._record("commands", name, case["when"])
        if "role" in issuer and "id" not in issuer and self.model.permits(name, issuer) and self.model.reads_issuer(name, issuer["role"]):
            raise _NotComparable("a rule now reads the identity of the issuer, which the case does not give")
        state = self.engine.history(given).get((aggregate, data[self.model.section("aggregates")[aggregate]["identity"]]))
        emits = command.get("emits") or []
        creating = bool(emits and self.model.section("events")[emits[0]["event"]].get("creates"))
        outcome = self.engine.decide(name, data, state, creating, issuer)
        if outcome.rejected:
            return {"rejected": outcome.rejected, "permitted": not outcome.forbidden}
        old_aggregate = self.old.section("commands")[name]["aggregate"]
        return {"events": self._named("events", outcome.events), "state": self._known(outcome.state or {}, self.old.fields("aggregates", old_aggregate))}

    def _state_view(self, body: dict, case: dict) -> Dict[str, object]:
        name = body["read_model"]
        given = self._events(case["given"])
        self.engine.history(given)
        rows = self.engine.project(name, given).values()
        return {"rows": sorted((self._known(row, self.old.fields("read_models", name)) for row in rows), key=render)}

    def _automation(self, body: dict, case: dict) -> Dict[str, object]:
        name = body["policy"]
        policy = self.model.section("policies")[name]
        events = self._events(case.get("given", []) + [case["when"]])
        if policy["event"] != case["when"]["event"]:
            return {"commands": []}
        self.engine.history(events)
        rows = self.engine.project(policy["reads"]["read_model"], events) if "reads" in policy else None
        return {"commands": self._named("commands", self.engine.react(name, events[-1][1], rows)[1])}

    def _translation(self, body: dict, case: dict) -> Dict[str, object]:
        translation = self.model.section("translations")[body["translation"]]
        if translation["from"] != self.old.section("translations")[body["translation"]]["from"]:
            return {"commands": []}
        data = self._record("externals", translation["from"], case["when"])
        return {"commands": self._named("commands", [self.engine.issue(translation, {"external": data})])}


def _compared(old: Model, new: Model, body: dict, case: dict) -> Optional[Tuple[str, str]]:
    try:
        before = _Run(old, old).outcome(body, case)
    except _NotComparable:
        return None  # the case is wrong in its own version, which is reported as base/invalid
    try:
        after = _Run(new, old).outcome(body, case)
    except _NotComparable as problem:
        return NOT_COMPARABLE, str(problem)
    if before == after:
        return None
    # Whoever was not permitted at all gets more than before, whatever the rules now answer.
    gained = "rejected" in before and ("events" in after or after.get("permitted", False) > before["permitted"])
    return ACCEPTED if gained else CHANGED, "case '%s' gave %s and now gives %s" % (case["name"], render(before), render(after))


def run(old: Model, new: Model) -> List[Result]:
    """Every old case whose subject still exists, and what became of it. Cases that cannot be run are one result for a slice."""
    results = []
    for name, (body, _) in old.slices.items():
        key, section = _SUBJECTS[body["type"]]
        if body[key] not in new.section(section):
            continue  # its removal is reported already
        lost = []
        for index, case in enumerate(body["cases"]):
            found = _compared(old, new, body, case)
            if found is None:
                continue
            if found[0] == NOT_COMPARABLE:
                lost.append((index, case["name"], found[1]))
            else:
                results.append(Result(found[0], name, index, found[1]))
        if lost:
            results.append(Result(NOT_COMPARABLE, name, lost[0][0], "%d of %d cases cannot be run: %s. The first: %s" % (
                len(lost), len(body["cases"]), ", ".join(case for _, case, _ in lost), lost[0][2])))
    return results
