"""Comparing two versions of a model: every difference becomes a finding with a rule from rules.py.

Things are matched by name. A rename is a removal and an addition, and is reported as both: nothing here guesses.
"""

from __future__ import annotations

import itertools
from typing import Callable, Dict, List, NamedTuple, Optional, Set, Tuple

from . import looser, old_cases
from .rules import RULES, SHAPES, UNSAFE, ChangeRule
from domain_model.findings import Src, pointer
from domain_model.model import Model
from .sides import Unit
from domain_model.static import parse_bound

BASE, HEAD = "base", "head"
# Where each kind of fielded thing keeps its fields, and the position those fields stand in.
_FIELDED = (("events", "fields", "event"), ("aggregates", "state", "state"), ("commands", "fields", "command"),
            ("externals", "fields", "external"), ("queries", "parameters", "query"), ("read_models", "fields", "read-model"))
_TYPES = ("enums", "values", "entities")
# Lists in which the order of the entries means nothing. The order that matters is compared where it matters.
_UNORDERED = ("values", "roles", "for", "terminal", "transitions", "invariants", "changes", "projections")
# Findings that do not explain a difference between the rules of two versions.
_BESIDE_THE_MODEL = ("context", "description", "language", "slice", "old-case")
# What a context file says of itself. The rest declares something.
_HEADER = ("language", "context", "version", "description")
_NO_ROLE = "a person with no role"
_AUTOMATION = "an automation"


class Change(NamedTuple):
    """One finding. ``side`` says which version ``file`` and ``line`` belong to: a thing that is gone is found in the base."""

    context: str
    side: str
    file: str
    line: int
    column: int
    path: str
    rule: str
    message: str

    @property
    def meaning(self) -> ChangeRule:
        return RULES[self.rule]

    @property
    def unsafe(self) -> bool:
        return self.meaning.verdict in UNSAFE


def _rule_of(node: dict, key: str) -> dict:
    return node.get(key, looser.ALWAYS)


def _numbered(items: List[dict], key: Callable[[dict], object]) -> Dict[object, int]:
    """The position of each item by its key. A key used again gets a number, so that no item is lost."""
    seen: Dict[object, int] = {}
    found = {}
    for index, item in enumerate(items):
        name = key(item)
        seen[name] = seen.get(name, 0) + 1
        found[(name, seen[name])] = index
    return found


def _without(node: dict, *keys: str) -> dict:
    return {key: value for key, value in node.items() if key not in keys}


def _unordered(node):
    """The document with every list whose order means nothing in one order."""
    if isinstance(node, dict):
        return {key: sorted((_unordered(item) for item in value), key=repr) if key in _UNORDERED and isinstance(value, list) else _unordered(value)
                for key, value in sorted(node.items())}
    return [_unordered(item) for item in node] if isinstance(node, list) else node


def _descriptions(node, path: Tuple[object, ...] = ()) -> Dict[Tuple[object, ...], str]:
    items = node.items() if isinstance(node, dict) else enumerate(node) if isinstance(node, list) else ()
    found = {}
    for key, value in items:
        if key == "description" and isinstance(value, str):
            found[path] = value
        elif key != "slices" or path:
            found.update(_descriptions(value, path + (key,)))
    return found


def _undescribed(node):
    """The document without what ``_descriptions`` finds in it."""
    if isinstance(node, dict):
        return {key: _undescribed(value) for key, value in node.items() if key != "description" or not isinstance(value, str)}
    return [_undescribed(item) for item in node] if isinstance(node, list) else node


def _judged(old: dict, new: dict) -> Tuple[str, str]:
    """What became of a rule that allows something: the end of a rule id, empty when it means the same, and the words for it."""
    return {
        looser.SAME: ("", "is written differently, with the same meaning"),
        looser.LOOSER: ("loosened", "allows everything it did, and more"),
        looser.TIGHTER: ("tightened", "allows nothing that it did not, and no proof was found that it still allows all it did"),
        looser.UNCLEAR: ("unclear", "changed, and no proof was found that it only got looser"),
    }[looser.compare(old, new)]


def _effect(change: dict) -> Tuple[str, str, dict]:
    """What a change does to a state field: the field, the kind of change, and its rule."""
    if "set" in change:
        return change["set"], "set", change["to"]
    if "append" in change:
        return change["append"], "append", change["item"]
    if "remove" in change:
        field = change["remove"]
        return field, "remove", {"any": {"in": {"ref": "state." + field}, "as": change["as"], "holds": change["where"]}}
    return change["clear"], "clear", looser.ALWAYS


class Comparison:
    """Compares two valid models that name the same context."""

    def __init__(self, old: Unit, new: Unit) -> None:
        self.units = {BASE: old, HEAD: new}
        self.old: Model = old.model
        self.new: Model = new.model
        self.found: List[Change] = []

    # Reporting.
    def _at(self, side: str, src: Src, rule: str, message: str) -> None:
        line, column = self.units[side].report.position(src)
        self.found.append(Change(self.new.document["context"], side, src.file, line, column, pointer(src.path), rule, message))

    def _gone(self, path: Tuple[object, ...], rule: str, message: str) -> None:
        self._at(BASE, self.old.src(*path), rule, message)

    def _here(self, path: Tuple[object, ...], rule: str, message: str) -> None:
        self._at(HEAD, self.new.src(*path), rule, message)

    def _names(self, section: str, prefix: str, what: str) -> List[str]:
        """Report what was added to and removed from a section. Return the names in both."""
        old, new = self.old.section(section), self.new.section(section)
        for name in old:
            if name not in new:
                self._gone((section, name), prefix + "/removed", "%s '%s' is gone%s" % (what, name, self._rename_note(old, new)))
        for name in new:
            if name not in old:
                self._here((section, name), prefix + "/added", "%s '%s' is new" % (what, name))
        return [name for name in new if name in old]

    @staticmethod
    def _rename_note(old: dict, new: dict) -> str:
        added = sorted(set(new) - set(old))
        return "; new in the same change: %s. A rename cannot be told from a removal and an addition" % ", ".join(added) if added else ""

    def _value(self, old: dict, new: dict, path: Tuple[object, ...], rule: str, message: str) -> None:
        """A rule that gives a value, or selects: any change of meaning counts."""
        if old == new:
            return
        if looser.same(old, new):
            self._here(path, "rule/rewritten", "%s: written differently, with the same meaning" % message)
        else:
            self._here(path, rule, "%s changed" % message)

    def _condition(self, old: dict, new: dict, path: Tuple[object, ...], prefix: str, message: str) -> None:
        """A rule that allows something: it may get looser."""
        if old != new:
            suffix, said = _judged(old, new)
            self._here(path, prefix + suffix if suffix else "rule/rewritten", "%s %s" % (message, said))

    # The whole model.
    def run(self) -> List[Change]:
        old, new = self.units[BASE], self.units[HEAD]
        if old.place != new.place:
            self._here(("context",), "context/moved", "the model moved from '%s' to '%s'" % (old.place, new.place))
        self._language()
        self._names("roles", "role", "role")
        self._types()
        self._fields()
        for method in (self._aggregates, self._events, self._commands, self._read_models, self._queries, self._policies, self._translations):
            method()
        self._names("externals", "external", "external input")
        self._slices()
        for result in old_cases.run(self.old, self.new):
            self._at(BASE, self.old.slices[result.slice][1].at("cases", result.case), "old-case/" + result.kind, result.message)
        self._rest()
        return self.found

    def _language(self) -> None:
        old, new = self.old.document["language"], self.new.document["language"]
        if old != new:
            minor = old.split(".")[0] == new.split(".")[0]
            self._here(("language",), "language/%s-changed" % ("minor" if minor else "major"), "the language changed from %s to %s" % (old, new))

    def _rest(self) -> None:
        """Descriptions, order, and a net below the rules: when none of them claims the difference between two versions, a person looks.

        It cannot see a difference that no rule claims beside one that a rule does claim. The test over the constructs
        of the schema is what keeps every difference claimed.
        """
        old, new = _descriptions(self.old.document), _descriptions(self.new.document)
        changed = [path for path in sorted(set(old) | set(new), key=repr) if old.get(path) != new.get(path)]
        if changed:
            self._here(changed[0], "description/changed", "%d descriptions differ" % len(changed))
        # A slice may move between files, and the version of the language and that of the model have their own rules.
        before, after = (_undescribed(_without(model.document, "slices", "language", "version")) for model in (self.old, self.new))
        if before == after or any(change.rule.split("/")[0] not in _BESIDE_THE_MODEL for change in self.found):
            return
        if _unordered(before) == _unordered(after):
            self._here((), "order/changed", "entries are listed in another order, and nothing else changed")
        else:
            self._here((), "context/unclassified", "the two versions differ in a way this tool has no rule for; that is a fault in the tool")

    # Fields and types.
    def _users(self, model: Model) -> Dict[str, Dict[str, Set[str]]]:
        """For each type, the fields that hold it, directly or inside another type, by position."""
        inside = {name: {spec["type"] for spec in decl.get("fields", {}).values()} for section in ("values", "entities") for name, decl in model.section(section).items()}
        users: Dict[str, Dict[str, Set[str]]] = {}
        for section, key, position in _FIELDED:
            for owner, decl in model.section(section).items():
                for field, spec in decl.get(key, {}).items():
                    reached, queue = set(), [spec["type"]]
                    while queue:
                        name = queue.pop()
                        if name not in reached:
                            reached.add(name)
                            queue += inside.get(name, ())
                    for name in reached:
                        users.setdefault(name, {}).setdefault(position, set()).add("%s.%s" % (owner, field))
        return users

    def _fields(self) -> None:
        for section, key, position in _FIELDED:
            old, new = self.old.section(section), self.new.section(section)
            for owner in new:
                if owner in old:
                    self._field_changes(old[owner].get(key, {}), new[owner].get(key, {}), (section, owner, key),
                                        lambda kind, side, path, message: self._at(side, Src(self._file(side), path), "%s/%s" % (position, kind), message))

    def _file(self, side: str) -> str:
        return self.old.file if side == BASE else self.new.file

    @staticmethod
    def _field_changes(old: dict, new: dict, path: Tuple[object, ...], report: Callable[[str, str, Tuple[object, ...], str], None]) -> None:
        owner = str(path[1])
        for name in old:
            if name not in new:
                report("field-removed", BASE, path + (name,), "%s.%s is gone%s" % (owner, name, Comparison._rename_note(old, new)))
        for name, spec in new.items():
            here, shown = path + (name,), "%s.%s" % (owner, name)
            if name not in old:
                kind = "optional" if spec.get("optional") else "list" if spec.get("list") else "required"
                report(kind + "-field-added", HEAD, here, "%s is new" % shown)
                continue
            before = old[name]
            if before["type"] != spec["type"] or bool(before.get("list")) != bool(spec.get("list")):
                was, now = ("%s%s" % ("list of " if s.get("list") else "", s["type"]) for s in (before, spec))
                report("field-type-changed", HEAD, here, "%s was %s and is now %s" % (shown, was, now))
            elif bool(before.get("optional")) != bool(spec.get("optional")):
                report("field-now-optional" if spec.get("optional") else "field-now-required", HEAD, here, "%s changed" % shown)

    def _types(self) -> None:
        old, new = ({name: (section, decl) for section in _TYPES for name, decl in model.section(section).items()} for model in (self.old, self.new))
        before, after = self._users(self.old), self._users(self.new)
        for name, (section, _) in old.items():
            if name not in new:
                self._gone((section, name), "type/removed" if name in before else "type/unused-removed", "type '%s' is gone%s" % (name, self._rename_note(old, new)))
        for name, (section, decl) in new.items():
            if name not in old:
                self._here((section, name), "type/added", "type '%s' is new" % name)
                continue
            users = {position: owners & after.get(name, {}).get(position, set()) for position, owners in before.get(name, {}).items()}
            self._type(name, old[name], (section, decl), {position: owners for position, owners in users.items() if owners})

    def _type(self, name: str, old: Tuple[str, dict], new: Tuple[str, dict], users: Dict[str, Set[str]]) -> None:
        """Report each change to a type once for every position its users stand in."""
        def report(kind: str, side: str, path: Tuple[object, ...], message: str) -> None:
            if kind not in SHAPES:
                self._at(side, Src(self._file(side), path), kind, message)
                return
            for position in users:
                self._at(side, Src(self._file(side), path), "%s/%s" % (position, kind), "%s; used by %s" % (message, ", ".join(sorted(users[position]))))
            if not users:
                self._at(side, Src(self._file(side), path), "type/unused-changed", "%s; no field uses it in both versions" % message)

        (old_section, before), (section, after) = old, new
        here = (section, name)
        if old_section != section or ("base" in before) != ("base" in after) or before.get("base") != after.get("base"):
            report("field-type-changed", HEAD, here, "type '%s' is another kind of type" % name)
        elif section == "enums":
            for member in before["values"]:
                if member not in after["values"]:
                    report("type-narrowed", BASE, here + ("values", before["values"].index(member)), "'%s' is gone from %s" % (member, name))
            for member in after["values"]:
                if member not in before["values"]:
                    report("type-widened", HEAD, here + ("values", after["values"].index(member)), "'%s' is new in %s" % (member, name))
        elif "base" in after:
            self._limits(name, before, after, here, report)
        else:
            self._field_changes(before["fields"], after["fields"], here + ("fields",), report)
            if before.get("identity") != after.get("identity"):
                report("field-type-changed", HEAD, here + ("identity",), "another field identifies %s" % name)
            self._invariants(before, after, here, {"added": "type-narrowed", "removed": "type-widened", "loosened": "type-widened",
                                                   "tightened": "type-narrowed", "unclear": "type-unclear"}, report)

    @staticmethod
    def _limits(name: str, old: dict, new: dict, here: Tuple[object, ...], report: Callable[[str, str, Tuple[object, ...], str], None]) -> None:
        for key, upper in (("min", False), ("max", True), ("min_length", False), ("max_length", True), ("scale", True), ("pattern", None)):
            if old.get(key) == new.get(key):
                continue
            side, decl = (HEAD, new) if key in new else (BASE, old)
            message = "%s of %s was %s and is now %s" % (key, name, old.get(key, "not limited"), new.get(key, "not limited"))
            if key not in old or key not in new:
                kind = "type-narrowed" if key in new else "type-widened"
            elif upper is None:
                kind = "type-unclear"
            else:
                before, after = (parse_bound(old["base"], decl[key]) if key in ("min", "max") else decl[key] for decl in (old, new))
                kind = "rule/rewritten" if before == after else "type-widened" if (after > before) == upper else "type-narrowed"
            report(kind, side, here + (key,) if key in decl else here, message)

    def _invariants(self, old: dict, new: dict, here: Tuple[object, ...], rules: Dict[str, str],
                    report: Callable[[str, str, Tuple[object, ...], str], None]) -> None:
        before, after = old.get("invariants", []), new.get("invariants", [])
        gone, added, common = self._named_rules(before, after)
        owner = here[1]
        for old_index, new_index in common:
            a, b = before[old_index], after[new_index]
            path, shown = here + ("invariants", new_index), "invariant '%s' of %s" % (b["name"], owner)
            if a["name"] != b["name"]:
                report("rule/rewritten", HEAD, path, "%s was named '%s'" % (shown, a["name"]))
            if a["rule"] != b["rule"]:
                suffix, said = _judged(a["rule"], b["rule"])
                report(rules[suffix] if suffix else "rule/rewritten", HEAD, path, "%s %s" % (shown, said))
        for index in gone:
            report(rules["removed"], BASE, here + ("invariants", index), "invariant '%s' of %s is gone" % (before[index]["name"], owner))
        for index in added:
            report(rules["added"], HEAD, here + ("invariants", index), "invariant '%s' of %s is new" % (after[index]["name"], owner))

    @staticmethod
    def _named_rules(old: List[dict], new: List[dict]) -> Tuple[List[int], List[int], List[Tuple[int, int]]]:
        """Match rules by name. One whose name alone changed is matched too: that is shown by comparing the rest, not guessed."""
        before, after = (_numbered(items, lambda item: item["name"]) for items in (old, new))
        common = [(before[key], index) for key, index in after.items() if key in before]
        gone = [index for key, index in before.items() if key not in after]
        added = []
        for key, index in after.items():
            if key in before:
                continue
            twin = next((other for other in gone if _without(old[other], "name", "description") == _without(new[index], "name", "description")), None)
            if twin is None:
                added.append(index)
            else:
                gone.remove(twin)
                common.append((twin, index))
        return gone, added, sorted(common, key=lambda pair: pair[1])

    # Aggregates.
    def _aggregates(self) -> None:
        for name in self._names("aggregates", "aggregate", "aggregate"):
            old, new, here = self.old.section("aggregates")[name], self.new.section("aggregates")[name], ("aggregates", name)
            if old["identity"] != new["identity"]:
                self._here(here + ("identity",), "aggregate/identity-changed", "the identity of %s was '%s' and is now '%s'" % (name, old["identity"], new["identity"]))
            self._invariants(old, new, here, {kind: "invariant/" + kind for kind in ("added", "removed", "loosened", "tightened", "unclear")},
                             lambda rule, side, path, message: self._at(side, Src(self._file(side), path), rule, message))
            for key in ("absent", "present", "transition", "forbidden"):
                was, now = old["refusals"].get(key), new["refusals"].get(key)
                if was is not None and now is None:
                    self._gone(here + ("refusals", key), "aggregate/refusal-removed", "%s no longer names the refusal '%s'" % (name, key))
                elif was != now:
                    self._here(here + ("refusals", key), "aggregate/refusal-" + ("added" if was is None else "changed"),
                               "the refusal '%s' of %s was %s and is now %s" % (key, name, was or "not named", now))
            self._lifecycle(name, old.get("lifecycle"), new.get("lifecycle"), here + ("lifecycle",))

    def _states(self, model: Model, aggregate: str, lifecycle: dict) -> List[str]:
        return model.enum_members(model.section("aggregates")[aggregate]["state"][lifecycle["field"]]["type"])

    def _lifecycle(self, name: str, old: Optional[dict], new: Optional[dict], here: Tuple[object, ...]) -> None:
        if old is None or new is None:
            if new is not None:
                self._here(here, "lifecycle/added", "%s has a lifecycle now" % name)
            elif old is not None:
                self._gone(here, "lifecycle/removed", "%s has no lifecycle any more" % name)
            return
        for key in ("field", "initial"):
            if old[key] != new[key]:
                self._here(here + (key,), "lifecycle/%s-changed" % key, "the %s of the lifecycle of %s was '%s' and is now '%s'" % (key, name, old[key], new[key]))
        for index, state in enumerate(new["terminal"]):
            if state not in old["terminal"] and state in self._states(self.old, name, old):
                self._here(here + ("terminal", index), "lifecycle/terminal-added", "%s: '%s' is final now" % (name, state))
        for index, state in enumerate(old["terminal"]):
            if state not in new["terminal"] and state in self._states(self.new, name, new):
                self._gone(here + ("terminal", index), "lifecycle/terminal-removed", "%s: '%s' is not final any more" % (name, state))
        self._transitions(name, old["transitions"], new["transitions"], here + ("transitions",))

    def _transitions(self, name: str, old: List[dict], new: List[dict], here: Tuple[object, ...]) -> None:
        """Match entries that are the same first, then entries that differ by guard. Another target is a removal and an addition."""
        before, after = list(range(len(old))), list(range(len(new)))
        pairs = []
        for alike in (lambda a, b: _without(a, "description") == _without(b, "description"),
                      lambda a, b: all(a[key] == b[key] for key in ("from", "to", "event"))):
            for index in list(after):
                twin = next((other for other in before if alike(old[other], new[index])), None)
                if twin is not None:
                    before.remove(twin)
                    after.remove(index)
                    pairs.append((twin, index))

        def shown(transition: dict) -> str:
            return "%s: from '%s' to '%s' on %s" % (name, transition["from"], transition["to"], transition["event"])
        for index in before:
            self._gone(here + (index,), "transition/removed", "%s is gone" % shown(old[index]))
        for index in after:
            self._here(here + (index,), "transition/added", "%s is new" % shown(new[index]))
        for a, b in pairs:
            self._condition(_rule_of(old[a], "guard"), _rule_of(new[b], "guard"), here + (b,), "transition/guard-", "the guard of %s" % shown(new[b]))

        # Only one transition may fire, and every guard for the event is worked out. What is new or allows more may now hold
        # together with one that was there, and what is new may have no value. A guard that is only looser has one wherever it had.
        kept = {b for _, b in pairs}
        wider = set(after) | {b for a, b in pairs if looser.compare(_rule_of(old[a], "guard"), _rule_of(new[b], "guard")) == looser.LOOSER}
        for one, other in itertools.combinations(range(len(new)), 2):
            if {one, other} & wider and {one, other} & kept and all(new[one][key] == new[other][key] for key in ("from", "event")):
                fails = [index for index in (one, other) if index in after and looser.may_fail(_rule_of(new[index], "guard"))]
                if fails:
                    self._here(here + (fails[0],), "transition/may-overlap", "the guard of %s may have no value, and then no transition on the event fires" % shown(new[fails[0]]))
                elif not looser.exclusive(_rule_of(new[one], "guard"), _rule_of(new[other], "guard")):
                    self._here(here + (one if one in wider else other,), "transition/may-overlap",
                               "%s and %s may both hold now" % (shown(new[one]), shown(new[other])))

    # Events.
    def _events(self) -> None:
        for name in self._names("events", "event", "event"):
            old, new, here = self.old.section("events")[name], self.new.section("events")[name], ("events", name)
            if old["aggregate"] != new["aggregate"]:
                self._here(here + ("aggregate",), "event/aggregate-changed", "%s belonged to %s and now to %s" % (name, old["aggregate"], new["aggregate"]))
                continue  # its effects are on the state of another aggregate now
            if bool(old.get("creates")) != bool(new.get("creates")):
                self._here(here, "event/creation-changed", "%s %s %s" % (name, "now creates" if new.get("creates") else "no longer creates", new["aggregate"]))
            self._effects(name, old, new, here + ("changes",))

    def _effects(self, name: str, old: dict, new: dict, here: Tuple[object, ...]) -> None:
        old_state, new_state = (model.section("aggregates").get(new["aggregate"], {"state": {}})["state"] for model in (self.old, self.new))
        before, after = ({_effect(change)[0]: (index, _effect(change)) for index, change in enumerate(decl["changes"])} for decl in (old, new))
        for field, (index, (_, kind, rule)) in after.items():
            message = "what %s does to '%s'" % (name, field)
            if field not in old_state:
                fits = self._fits(rule, new_state[field], {"event": new["fields"], "state": new_state}) if kind in ("set", "append") else not looser.may_fail(rule)
                self._here(here + (index,), "event/effect-added" if fits else "field/value-may-not-fit", "%s sets '%s', which is new" % (name, field))
            elif field not in before or before[field][1][1] != kind:
                self._here(here + (index,), "event/effect-changed", "%s changed" % message)
            else:
                self._value(before[field][1][2], rule, here + (index,), "event/effect-changed", message)
        for field, (index, _) in before.items():
            if field not in after and field in new_state:
                self._gone(here + (index,), "event/effect-changed", "%s no longer changes '%s'" % (name, field))

    def _fits(self, rule: dict, target: dict, scope: Dict[str, dict]) -> bool:
        """Whether a new field can hold every value its rule gives: its type has no limits, or the value has that type already."""
        if looser.may_fail(rule):
            return False
        model, name = self.new, target["type"]
        if name not in model.section("values") and name not in model.section("entities"):
            return True
        if "ref" not in rule or (name in model.section("entities") and target.get("list")):  # entities in a list need their own identity
            return False
        root, *steps = rule["ref"].split(".")
        fields, source = scope.get(root, {}), {}
        for step in steps:
            source = fields.get(step, {})
            fields = next((model.section(section)[source["type"]].get("fields", {}) for section in ("values", "entities")
                           if source.get("type") in model.section(section)), {})
        return source.get("type") == name

    # Commands.
    def _permitted(self, command: dict) -> Set[str]:
        allowed = command["issued_by"]
        if "anyone" in allowed:
            return {"role '%s'" % role for model in (self.old, self.new) for role in model.section("roles")} | {_AUTOMATION, _NO_ROLE}
        return {"role '%s'" % role for role in allowed.get("roles", [])} | ({_AUTOMATION} if "automation" in allowed else set())

    def _commands(self) -> None:
        for name in self._names("commands", "command", "command"):
            old, new, here = self.old.section("commands")[name], self.new.section("commands")[name], ("commands", name)
            if old["aggregate"] != new["aggregate"]:
                self._here(here + ("aggregate",), "command/aggregate-changed", "%s acted on %s and now on %s" % (name, old["aggregate"], new["aggregate"]))
            before, after = self._permitted(old), self._permitted(new)
            if before - after:
                self._here(here + ("issued_by",), "command/issuer-removed", "%s can no longer be issued by %s" % (name, ", ".join(sorted(before - after))))
            if after - before:
                self._here(here + ("issued_by",), "command/issuer-added", "%s can now be issued by %s" % (name, ", ".join(sorted(after - before))))
            if old["repeat"] != new["repeat"]:
                was, now = (" ".join(str(part) for part in decl["repeat"].values()) for decl in (old, new))
                self._here(here + ("repeat",), "command/repeat-changed", "a repeat of %s was handled by %s and now by %s" % (name, was, now))
            self._preconditions(name, old, new, before & after)
            self._emits(name, old, new)

    def _preconditions(self, name: str, old: dict, new: dict, issuers: Set[str]) -> None:
        before, after, here = old.get("requires", []), new.get("requires", []), ("commands", name, "requires")
        gone, added, common = self._named_rules(before, after)
        for index in gone:
            self._gone(here + (index,), "command/precondition-removed", "precondition '%s' of %s is gone" % (before[index]["name"], name))
        for index in added:
            self._here(here + (index,), "command/precondition-added", "precondition '%s' of %s is new" % (after[index]["name"], name))

        def held(rule: dict) -> Set[str]:
            return issuers & {"role '%s'" % role for role in rule["for"]} if "for" in rule else issuers
        for old_index, new_index in common:
            a, b, path = before[old_index], after[new_index], here + (new_index,)
            shown = "precondition '%s' of %s" % (b["name"], name)
            if a["name"] != b["name"]:
                self._here(path, "rule/rewritten", "%s was named '%s'" % (shown, a["name"]))
            if a["rejection"] != b["rejection"]:
                self._here(path + ("rejection",), "command/rejection-changed", "%s refused with %s and now with %s" % (shown, a["rejection"], b["rejection"]))
            self._condition(a["rule"], b["rule"], path, "command/precondition-", shown)
            more, less = held(b) - held(a), held(a) - held(b)
            if more:
                self._here(path, "command/precondition-issuer-added", "%s now also holds for %s" % (shown, ", ".join(sorted(more))))
            if less:
                self._here(path, "command/precondition-issuer-removed", "%s no longer holds for %s" % (shown, ", ".join(sorted(less))))
            if a.get("for") != b.get("for") and not more and not less:
                self._here(path, "rule/rewritten", "%s names its roles differently and holds for the same issuers" % shown)
        swapped = [(one, other) for one, other in itertools.combinations(common, 2) if other[0] < one[0]]
        if any(before[one[0]]["rejection"] != before[other[0]]["rejection"] or after[one[1]]["rejection"] != after[other[1]]["rejection"]
               or any(looser.may_fail(rule["rule"]) for rule in (before[one[0]], before[other[0]], after[one[1]], after[other[1]])) for one, other in swapped):
            self._here(here, "command/precondition-order-changed", "%s checks its preconditions in another order" % name)
        elif swapped:
            self._here(here, "order/changed", "%s checks its preconditions in another order, with the same outcome" % name)

    def _emits(self, name: str, old: dict, new: dict) -> None:
        here = ("commands", name, "emits")
        scope = {"command": new["fields"], "state": self.new.section("aggregates")[new["aggregate"]]["state"]}
        before, after = (_numbered(decl["emits"], lambda emit: emit["event"]) for decl in (old, new))
        for key, index in before.items():
            if key not in after:
                self._gone(here + (index,), "command/emit-removed", "%s no longer emits %s" % (name, key[0]))
        common = []
        for key, index in after.items():
            if key not in before:
                self._here(here + (index,), "command/emit-added", "%s now also emits %s" % (name, key[0]))
                continue
            common.append(before[key])
            a, b = old["emits"][before[key]], new["emits"][index]
            self._value(_rule_of(a, "when"), _rule_of(b, "when"), here + (index,), "command/emit-condition-changed", "the condition on which %s emits %s" % (name, key[0]))
            self._mapping(a["with"], b["with"], ("events", key[0]), scope, here + (index, "with"), "command/emit-value", "the value %s gives to %s" % (name, key[0]))
        if common != sorted(common):
            self._here(here, "command/emit-order-changed", "%s emits its events in another order" % name)

    def _mapping(self, old: dict, new: dict, target: Tuple[str, str], scope: Dict[str, dict], here: Tuple[object, ...], prefix: str, what: str) -> None:
        """The rules that give the fields of ``target`` their values. A field that is new or gone is reported as a field."""
        before, after = (model.section(target[0]).get(target[1], {"fields": {}})["fields"] for model in (self.old, self.new))
        for field in new:
            if field not in before:
                fits = self._fits(new[field], after[field], scope)
                self._here(here + (field,), prefix + "-added" if fits else "field/value-may-not-fit", "%s.%s, which is new" % (what, field))
            elif field not in old:
                self._here(here + (field,), prefix + "-changed", "%s.%s was not given before" % (what, field))
            else:
                self._value(old[field], new[field], here + (field,), prefix + "-changed", "%s.%s" % (what, field))
        for field in old:
            if field not in new and field in after:
                self._gone(here + (field,), prefix + "-changed", "%s.%s is no longer given" % (what, field))

    # Read models and queries.
    def _read_models(self) -> None:
        for name in self._names("read_models", "read-model", "read model"):
            old, new, here = self.old.section("read_models")[name], self.new.section("read_models")[name], ("read_models", name)
            if old["key"] != new["key"]:
                self._here(here + ("key",), "read-model/key-changed", "the key of %s was '%s' and is now '%s'" % (name, old["key"], new["key"]))
            before, after = (_numbered(decl["projections"], lambda projection: projection["event"]) for decl in (old, new))
            for key, index in before.items():
                if key not in after:
                    self._gone(here + ("projections", index), "read-model/projection-removed", "%s no longer follows %s" % (name, key[0]))
            for key, index in after.items():
                path = here + ("projections", index)
                if key not in before:
                    rule = "read-model/projection-added" if key[0] in self.old.section("events") else "read-model/projection-for-new-event"
                    self._here(path, rule, "%s now also follows %s" % (name, key[0]))
                    continue
                a, b = old["projections"][before[key]], new["projections"][index]
                shown = "what %s does with %s" % (name, key[0])
                if a["action"] != b["action"]:
                    self._here(path + ("action",), "read-model/projection-changed", "%s was %s and is now %s" % (shown, a["action"], b["action"]))
                self._value(a["key"], b["key"], path + ("key",), "read-model/projection-changed", "%s, the row it picks," % shown)
                if a["action"] == b["action"]:
                    self._mapping(a.get("set", {}), b.get("set", {}), ("read_models", name),
                                  {"event": self.new.section("events")[key[0]]["fields"], "row": new["fields"]}, path + ("set",), "read-model/projection-value", "%s:" % shown)

    def _queries(self) -> None:
        for name in self._names("queries", "query", "query"):
            old, new, here = self.old.section("queries")[name], self.new.section("queries")[name], ("queries", name)
            if old["read_model"] != new["read_model"]:
                self._here(here + ("read_model",), "query/read-model-changed", "%s read %s and now reads %s" % (name, old["read_model"], new["read_model"]))
            self._value(_rule_of(old, "where"), _rule_of(new, "where"), here, "query/filter-changed", "the rows %s selects" % name)

    # Automations.
    def _wired(self, prefix: str, name: str, source: str, old: dict, new: dict, here: Tuple[object, ...]) -> None:
        for key in (source, "issues"):
            if old[key] != new[key]:
                self._here(here + (key,), prefix + "/rewired", "'%s' of %s was %s and is now %s" % (key, name, old[key], new[key]))
        if old["issues"] == new["issues"]:
            root = "event" if source == "event" else "external"
            scope = {root: self.new.section(root + "s")[new[source]]["fields"]}
            if "reads" in new:
                scope["row"] = self.new.section("read_models")[new["reads"]["read_model"]]["fields"]
            self._mapping(old["with"], new["with"], ("commands", new["issues"]), scope, here + ("with",), prefix + "/value", "the value %s gives to %s" % (name, new["issues"]))

    def _policies(self) -> None:
        for name in self._names("policies", "policy", "policy"):
            old, new, here = self.old.section("policies")[name], self.new.section("policies")[name], ("policies", name)
            self._wired("policy", name, "event", old, new, here)
            was, now = old.get("reads"), new.get("reads")
            if was and now and was["read_model"] == now["read_model"]:
                self._value(was["key"], now["key"], here + ("reads", "key"), "policy/lookup-changed", "the row %s looks up" % name)
            elif was != now:
                self._here(here, "policy/lookup-changed", "%s looked up %s and now %s" % (name, *(reads["read_model"] if reads else "nothing" for reads in (was, now))))
            self._value(_rule_of(old, "when"), _rule_of(new, "when"), here, "policy/condition-changed", "the condition on which %s acts" % name)

    def _translations(self) -> None:
        for name in self._names("translations", "translation", "translation"):
            self._wired("translation", name, "from", self.old.section("translations")[name], self.new.section("translations")[name], ("translations", name))

    def _slices(self) -> None:
        bodies = [{name: _without(body, "language", "context", "slice") for name, (body, _) in model.slices.items()} for model in (self.old, self.new)]
        for name in sorted(set(bodies[0]) | set(bodies[1])):
            old, new = (side.get(name) for side in bodies)
            if old == new:
                continue
            side, model = (BASE, self.old) if new is None else (HEAD, self.new)
            said = "is gone" if new is None else "is new" if old is None else "changed"
            self._at(side, model.slices[name][1], "slice/changed", "slice '%s' %s" % (name, said))


def _plain_finding(unit: Unit, side: str, rule: str, message: str, path: Tuple[object, ...] = ("context",)) -> Change:
    src = unit.model.src(*path)
    line, column = unit.report.position(src)
    return Change(str(unit.context), side, src.file, line, column, pointer(src.path), rule, message)


def _invalid(unit: Unit, side: str) -> Change:
    first = unit.findings[0]
    compared = "compared all the same" if unit.model else "not compared"
    return Change(unit.claims.context or "", side, first.file, first.line, first.column, first.path, side + "/invalid",
                  "%d problems, the model is %s. The first: %s: %s" % (len(unit.findings), compared, first.rule, first.message))


def compare(old: List[Unit], new: List[Unit]) -> List[Change]:
    """Every change between two versions of a set of models, in one fixed order: what is not safe comes first, then by place."""
    found: List[Change] = []
    sides = {BASE: old, HEAD: new}
    files = {side: [unit.files for unit in units] for side, units in sides.items()}
    contexts: Dict[str, Dict[str, Unit]] = {BASE: {}, HEAD: {}}
    unreadable = {unit.place for units in sides.values() for unit in units if unit.model is None}
    for side, units in sides.items():
        other = files[HEAD if side == BASE else BASE]
        for unit in units:
            if unit.findings and unit.files not in other:
                found.append(_invalid(unit, side))
            if unit.context in contexts[side]:
                found.append(_plain_finding(unit, side, "context/duplicated", "the context '%s' is also in '%s'" % (unit.context, contexts[side][unit.context].place)))
            elif unit.context:
                contexts[side][unit.context] = unit
    for name in sorted(set(contexts[BASE]) | set(contexts[HEAD])):
        before, after = contexts[BASE].get(name), contexts[HEAD].get(name)
        if before and after:
            if (before.place, before.files) != (after.place, after.files):
                found += Comparison(before, after).run()
        elif after:
            found.append(_plain_finding(after, HEAD, "context/added", "the context '%s' is new" % name))
        elif before.place not in unreadable:  # otherwise its new version is invalid, and that is reported
            if not any(before.model.section(section) for section in before.model.document if section not in _HEADER) and not before.model.slices:
                found.append(_plain_finding(before, BASE, "context/empty-removed", "the context '%s' is gone; it declared nothing" % name))
                continue
            added = sorted(set(contexts[HEAD]) - set(contexts[BASE]))
            note = "; new in the same change: %s. A rename or a split cannot be told from a removal and an addition" % ", ".join(added) if added else ""
            found.append(_plain_finding(before, BASE, "context/removed", "the context '%s' is gone%s" % (name, note)))
    return sorted(set(found), key=lambda change: (not change.unsafe, change.context, change.file, change.line, change.column, change.rule, change.message, change.side))
