"""A model as the page shows it: names and descriptions first, and every rule in words."""

from __future__ import annotations

from typing import Dict, List

from ..model import FieldT, Model
from ..readable import Reader
from .play import Player
from .wording import article, as_form, capital, creates, quoted, title, who_may, words

_KINDS = {"state-change": "command", "state-view": "read_model", "automation": "policy", "translation": "translation"}


def describe(model: Model) -> dict:
    return _Describer(model).all()


class _Describer:
    def __init__(self, model: Model) -> None:
        self.model = model
        self.reader = Reader(model)
        self.player = Player(model)

    def all(self) -> dict:
        document = self.model.document
        told = {"name": document["context"], "label": title(document["context"]), "description": document.get("description", ""),
                "roles": [dict(self._named(name, role), one=article(words(name))) for name, role in self.model.section("roles").items()],
                "identified": self._identified(), "slices": self._slices()}
        sections = {"aggregates": self._aggregate, "commands": self._command, "events": self._event, "read_models": self._read_model,
                    "queries": self._query, "policies": self._policy, "translations": self._translation, "externals": self._external,
                    "values": self._value, "enums": self._enum}
        for section, tell in sections.items():
            told[section] = [dict(self._named(name, decl), **tell(name, decl)) for name, decl in self.model.section(section).items()]
        return told

    @staticmethod
    def _named(name: str, decl: dict) -> dict:
        return {"name": name, "label": title(name), "description": decl.get("description", "")}

    def _identified(self) -> Dict[str, List[str]]:
        """The roles that have to say who they are, because a rule reads it, with identities the cases use."""
        found: Dict[str, List[str]] = {}
        for role in self.model.section("roles"):
            if any(self.model.permits(name, {"role": role}) and self.model.reads_issuer(name, role) for name in self.model.section("commands")):
                found[role] = []
        for body, _ in self.model.slices.values():
            for case in body["cases"]:
                issuer = case.get("issuer", {})
                if "id" in issuer and issuer["id"] not in found.get(issuer["role"], [issuer["id"]]):
                    found[issuer["role"]].append(issuer["id"])
        return found

    def _slices(self) -> List[dict]:
        return [{"name": name, "label": title(name), "type": body["type"], "about": body[_KINDS[body["type"]]], "description": body.get("description", ""),
                 "cases": [{"name": case["name"], "label": title(case["name"]), "description": case.get("description", ""),
                            "history": len(case.get("given", [])) + (body["type"] == "automation")} for case in body["cases"]]}
                for name, (body, _) in self.model.slices.items()]

    def _fields(self, section: str, name: str) -> List[dict]:
        return [dict(self._form(field, kind)) for field, kind in self.model.fields(section, name).items()]

    def _form(self, name: str, field: FieldT) -> dict:
        """A field as an input: its type, its limits in words, and its parts when it has any."""
        kind = field.element
        told = {"name": name, "label": title(name), "hint": capital(self.reader.hint(field)), "type": kind[0], "list": field.is_list,
                "optional": field.is_optional, "options": [], "fields": []}
        if kind[0] == "enum":
            told["options"] = [{"value": member, "label": words(member)} for member in self.model.enum_members(kind[1])]
        if kind[0] == "record":
            told["fields"] = [self._form(part, inner) for part, inner in self.model.record_fields(kind[1]).items()]
        return told

    def _invariants(self, decl: dict, scope: dict, owner: str) -> List[dict]:
        return [{"title": title(rule["name"]), "description": rule.get("description", ""), "text": capital(self.reader.says(rule["rule"], scope, owner))}
                for rule in decl.get("invariants", [])]

    def _aggregate(self, name: str, decl: dict) -> dict:
        refusals = [{"when": when, "label": title(refusal)} for when, refusal in decl["refusals"].items()]
        told = {"identity": decl["identity"], "fields": self._fields("aggregates", name), "refusals": refusals, "lifecycle": None,
                "invariants": self._invariants(decl, {"state": self.model.fields("aggregates", name)}, name)}
        lifecycle = decl.get("lifecycle")
        if lifecycle:
            states = self.model.enum_members(self.model.fields("aggregates", name)[lifecycle["field"]].type[1])
            told["lifecycle"] = {
                "states": [{"name": state, "label": words(state), "first": state == lifecycle["initial"], "last": state in lifecycle["terminal"]}
                           for state in states],
                "transitions": [self._transition(name, t) for t in lifecycle["transitions"]]}
        return told

    def _transition(self, aggregate: str, transition: dict) -> dict:
        guard = ""
        if "guard" in transition:
            guard = capital(self.reader.says(transition["guard"], self.reader.event_scope(transition["event"]), aggregate))
        return {"from": transition["from"], "to": transition["to"], "event": transition["event"], "label": words(transition["event"]), "guard": guard,
                "description": transition.get("description", "")}

    def _command(self, name: str, decl: dict) -> dict:
        scope = self.reader.command_scope(name)
        emits = []
        for emit in decl["emits"]:
            fields = [{"label": title(field), "text": self.reader.value(rule, scope, decl["aggregate"])} for field, rule in emit["with"].items()
                      if "ref" not in rule]
            when = capital(self.reader.says(emit["when"], scope, decl["aggregate"])) if "when" in emit else ""
            emits.append({"event": emit["event"], "label": title(emit["event"]), "when": when, "worked_out": fields})
        return {"aggregate": decl["aggregate"], "new": creates(self.model, name), "who": who_may(self.model, name),
                "requires": [dict(self.player.precondition(name, index), rejection=title(rule["rejection"]))
                             for index, rule in enumerate(decl.get("requires", []))],
                "emits": emits, "repeat": self._repeat(decl["repeat"]), "fields": self._fields("commands", name), "examples": self._examples(name)}

    @staticmethod
    def _repeat(repeat: dict) -> str:
        if repeat["by"] == "key":
            return "Sent twice by mistake, it counts once: the service keeps a record of it."
        if repeat["by"] == "nature":
            return "Sent twice by mistake, the second one changes nothing."
        return "Sent twice by mistake, the second one is refused: %s." % words(repeat["rejection"])

    def _examples(self, command: str) -> List[dict]:
        """What the cases fill in for the command, accepted ones first."""
        found = []
        for name, (body, _) in self.model.slices.items():
            for case in body["cases"] if body.get("command") == command else []:
                found.append({"slice": name, "case": case["name"], "label": title(case["name"]), "accepted": "events" in case["then"],
                              "data": as_form(case["when"]), "who": case["issuer"]})
        return sorted(found, key=lambda example: not example["accepted"])

    def _event(self, name: str, decl: dict) -> dict:
        scope = self.reader.event_scope(name)
        changes = []
        for change in decl["changes"]:
            if "set" in change:
                changes.append("%s becomes %s" % (quoted(words(change["set"])), self.reader.value(change["to"], scope, decl["aggregate"])))
            elif "clear" in change:
                changes.append("%s is emptied" % quoted(words(change["clear"])))
            elif "append" in change:
                changes.append("%s gains %s" % (quoted(words(change["append"])), self.reader.value(change["item"], scope, decl["aggregate"])))
            else:
                element = self.model.fields("aggregates", decl["aggregate"])[change["remove"]].element
                where = self.reader.says(change["where"], dict(scope, **{change["as"]: element}), decl["aggregate"])
                changes.append("%s loses every %s where %s" % (quoted(words(change["remove"])), quoted(words(change["as"])), where))
        return {"aggregate": decl["aggregate"], "new": bool(decl.get("creates")), "changes": changes, "fields": self._fields("events", name)}

    def _read_model(self, name: str, decl: dict) -> dict:
        does = {"insert": "adds a row", "update": "changes the row", "delete": "removes the row"}
        return {"fields": self._fields("read_models", name), "projections": [
            {"event": projection["event"], "label": title(projection["event"]), "does": does[projection["action"]]} for projection in decl["projections"]]}

    def _query(self, name: str, decl: dict) -> dict:
        scope = {"row": self.model.fields("read_models", decl["read_model"]), "parameters": self.model.fields("queries", name)}
        return {"read_model": title(decl["read_model"]), "where": capital(self.reader.says(decl["where"], scope)) if "where" in decl else "Every row"}

    def _issues(self, decl: dict, scope: dict) -> dict:
        given = [{"label": title(field), "text": self.reader.value(rule, scope)} for field, rule in decl["with"].items()]
        return {"issues": decl["issues"], "issues_label": title(decl["issues"]), "given": given}

    def _policy(self, name: str, decl: dict) -> dict:
        scope = self.player.policy_scope(decl)
        return dict(self._issues(decl, scope), event=decl["event"], event_label=title(decl["event"]),
                    reads=title(decl["reads"]["read_model"]) if "reads" in decl else "",
                    when=capital(self.reader.says(decl["when"], scope)) if "when" in decl else "")

    def _translation(self, name: str, decl: dict) -> dict:
        source = decl["from"]
        return dict(self._issues(decl, {"external": self.model.fields("externals", source)}), source=title(source))

    def _external(self, name: str, decl: dict) -> dict:
        return {"fields": self._fields("externals", name)}

    def _value(self, name: str, decl: dict) -> dict:
        kind = self.model.element_type(name)
        scope = {"self": self.model.record_fields(name)} if "fields" in decl else {}
        return {"hint": "" if scope else capital(self.reader.hint(kind)), "fields": self._fields("values", name) if scope else [],
                "invariants": self._invariants(decl, scope, name)}

    def _enum(self, name: str, decl: dict) -> dict:
        return {"members": [words(member) for member in decl["values"]]}
