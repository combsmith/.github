"""Findings, source positions and the registry of rule ids."""

from __future__ import annotations

from typing import Dict, List, NamedTuple, Tuple

Path = Tuple[object, ...]

# Every rule the validator can report. The id is stable: tests and callers may
# depend on it. The text says what the rule checks, in one line.
RULES: Dict[str, str] = {
    # Layer 0: strict YAML.
    "yaml/syntax": "The file is well-formed YAML.",
    "yaml/multiple-documents": "A file holds exactly one YAML document.",
    "yaml/duplicate-key": "A mapping does not repeat a key.",
    "yaml/anchor": "Anchors are not used.",
    "yaml/alias": "Aliases are not used.",
    "yaml/merge-key": "Merge keys are not used.",
    "yaml/tag": "Explicit tags are not used.",
    "yaml/non-string-key": "Mapping keys are strings.",
    "yaml/null": "Null and empty values are not used.",
    "yaml/float": "Floating-point numbers are not used; a decimal is a quoted string.",
    "yaml/ambiguous-scalar": "A plain scalar that YAML versions read differently is quoted.",
    # Layer 1: structure (JSON Schema).
    "language/unsupported": "The file names a language version this validator supports.",
    "schema/unknown-field": "No field is present that the schema does not define.",
    "schema/missing-field": "Every required field is present.",
    "schema/type": "A value has the kind the schema asks for.",
    "schema/value": "A value has an allowed form.",
    "schema/name": "A declared name has the form its kind requires.",
    # Layer 2: meaning. Assembly of the model from its files.
    "model/context-count": "A model directory holds exactly one context document.",
    "model/slice-context": "A slice document names the context it belongs to.",
    # Names and references.
    "name/duplicate": "A name is declared once.",
    "name/command-form": "A command is named as an imperative verb and a noun.",
    "name/event-form": "An event is named as a noun and a past-tense verb.",
    "name/query-form": "A query name starts with Get, List, Search or Count.",
    "ref/unresolved": "A reference names something that is declared.",
    # Types.
    "type/recursive": "A record type does not contain itself.",
    "value/shape": "A value type is a constrained scalar or a record, not both.",
    "value/constraint": "A constraint fits its base type and can be met.",
    "entity/identity": "An entity names a required id field as its identity.",
    # Rules.
    "expr/unknown-root": "A rule refers only to the data in scope where it is written.",
    "expr/unknown-field": "A rule refers only to fields that exist.",
    "expr/shadowed-name": "A bound name does not hide a name already in scope.",
    "expr/literal": "A literal is a real value of its type.",
    "expr/type": "The operands and the result of a rule have the required types.",
    "expr/assignment": "A value given to a field has the field's type.",
    "enum/unknown-member": "An enum member that is used is declared.",
    "enum/non-exhaustive": "A match on an enum covers every member.",
    # Aggregates and state machines.
    "aggregate/identity": "An aggregate names a required id state field as its identity.",
    "aggregate/identity-missing": "Its commands and events carry the aggregate's identity field.",
    "aggregate/transition-refusal": "An aggregate names a transition refusal exactly when it has a lifecycle.",
    "aggregate/forbidden-refusal": "An aggregate names a forbidden refusal exactly when one of its commands restricts who may issue it.",
    "aggregate/no-creating-event": "An aggregate has an event that creates it.",
    "machine/field": "The lifecycle field is a required state field of an enum type.",
    "machine/unreachable-state": "Every state can be reached from the initial state.",
    "machine/dead-end": "A state with no way out is declared terminal.",
    "machine/terminal-transition": "No transition leaves a terminal state.",
    "machine/ambiguous-transition": "At most one transition can fire for a state and an event.",
    "machine/untriggered-event": "Every event that does not create the aggregate triggers a transition.",
    "machine/creating-trigger": "An event that creates the aggregate does not trigger a transition.",
    "machine/foreign-trigger": "A transition is triggered by an event of its own aggregate.",
    # Events and commands.
    "event/creation-incomplete": "A creating event sets every required state field.",
    "event/sets-lifecycle-field": "Only transitions change the lifecycle field.",
    "event/changes-identity": "Only a creating event sets the identity field.",
    "event/creation-identity": "A creating event sets the identity from its own identity field.",
    "event/duplicate-change": "An event changes a state field at most once.",
    "event/change-target": "A change fits its target: append and remove need a list, clear an optional.",
    "command/creation-order": "A creating event is emitted first and always.",
    "command/foreign-event": "A command emits only events of its own aggregate.",
    "command/event-identity": "An emitted event carries the identity its command names.",
    "command/precondition-role": "A precondition is limited only to roles that may issue its command.",
    "command/automation-not-permitted": "A policy or translation issues only a command that an automation may issue.",
    # Sources.
    "source/missing-field": "A mapping gives a value to every required field of its target.",
    "source/unknown-field": "A mapping names only fields of its target.",
    "source/unsourced-field": "Every state and read model field is set by some event.",
    "source/unsourced-event": "Every event is emitted by some command.",
    # Read models.
    "read-model/key": "A read model names a required scalar field as its key.",
    "projection/sets-key": "A projection does not set the key field; the key expression does.",
    # Slices.
    "slice/unsliced-element": "Every command, read model, policy and translation has a slice.",
    "slice/duplicate-element": "An element has one slice.",
    "slice/missing-accepted-case": "A state change slice has a case that is accepted.",
    "slice/rejection-not-covered": "Every rejection a command declares has a case.",
    # Cases, run against the declared rules.
    "case/duplicate-name": "Case names are unique in a slice.",
    "case/data": "Case data fits the declared types and constraints.",
    "case/unknown-rejection": "A case expects only a rejection its command can give.",
    "case/foreign-event": "A state change case is given only events of the command's aggregate.",
    "case/given-not-possible": "The given events are a history the rules allow.",
    "case/ambiguous-transition": "Exactly one transition fires for each event in a case.",
    "case/invariant-violated": "No step of a case breaks an invariant or a constraint.",
    "case/projection-conflict": "A projection inserts only new rows and updates or deletes existing ones.",
    "case/evaluation-error": "Every rule in a case evaluates to a value.",
    "case/then-mismatch": "The outcome a case expects is the outcome the rules give.",
    "case/transition-not-covered": "Every transition is fired by the command of a state change case.",
    "case/policy-outcome-not-covered": "Every outcome of a policy is shown by an automation case.",
    "case/issuer-identity": "A case gives the issuer's identity exactly when a rule that applies to the issuer reads it.",
    "case/issuer-refusal-not-covered": "Every command that restricts who may issue it has a case in which the issuer is refused.",
    "case/repeat-mismatch": "A command issued again after a case accepts it does what its 'repeat' declares.",
    "case/late-repeat": "A repeat that is safe by nature or refused emits no event after the later commands the cases reach.",
    "case/issuer-role-not-covered": "Every role that may issue a command has a case in which that role issues it and it is accepted.",
}


class Src(NamedTuple):
    """Where something is: a file and a path of keys and indexes inside it."""

    file: str
    path: Path

    def at(self, *keys: object) -> "Src":
        return Src(self.file, self.path + tuple(keys))


class Finding(NamedTuple):
    file: str
    line: int
    column: int
    rule: str
    path: str
    message: str


def pointer(path: Path) -> str:
    """Render a path as a JSON Pointer."""
    parts = [str(p).replace("~", "~0").replace("/", "~1") for p in path]
    return "/" + "/".join(parts) if parts else "/"


class Report:
    """Collects findings. Positions come from the loader's location maps."""

    def __init__(self) -> None:
        self._findings: List[Finding] = []
        self._locations: Dict[str, Dict[Path, Tuple[int, int]]] = {}

    def register(self, file: str, locations: Dict[Path, Tuple[int, int]]) -> None:
        self._locations[file] = locations

    def add_at(self, file: str, line: int, column: int, rule: str, message: str, path: Path = ()) -> None:
        if rule not in RULES:
            raise KeyError("unregistered rule id: " + rule)
        self._findings.append(Finding(file, line, column, rule, pointer(path), message))

    def add(self, src: Src, rule: str, message: str) -> None:
        locations = self._locations.get(src.file, {})
        path = src.path
        while path and path not in locations:
            path = path[:-1]
        line, column = locations.get(path, (1, 1))
        self.add_at(src.file, line, column, rule, message, src.path)

    def __len__(self) -> int:
        return len(self._findings)

    def messages(self, start: int = 0) -> List[str]:
        """The messages added since the report held ``start`` findings, in the order they were added."""
        return [finding.message for finding in self._findings[start:]]

    def findings(self) -> List[Finding]:
        return sorted(set(self._findings))
