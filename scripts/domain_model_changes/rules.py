"""The change rules: every kind of change between two versions of a model, with a fixed verdict.

A rule id is stable, like the validator's. Nothing here looks at a model; compare.py decides which rule a
change falls under, and this table decides what that means.
"""

from __future__ import annotations

from typing import Dict, NamedTuple, Tuple

SAFE, BREAKING, UNDECIDED = "safe", "breaking", "undecided"
# The verdicts that need a major version. "undecided" is treated as breaking.
UNSAFE = (BREAKING, UNDECIDED)
# What the version of the model must do for a change. NEVER: no version settles it.
MAJOR, MINOR, PATCH, NONE, NEVER = "major", "minor", "patch", "none", "no version settles it"

# Who a change can break.
AUDIENCES: Dict[str, str] = {
    "stored-events": "events already stored, which are never rewritten",
    "consumers": "other contexts that consume the events",
    "callers": "whoever issues the command",
    "readers": "whoever reads the read model or runs the query",
    "roles": "people acting in a role",
    "instances": "instances that already exist",
    "senders": "the outside source of an external input",
    "reactions": "whoever relies on an automation doing this",
}
EVERYONE = ("stored-events", "consumers", "callers", "readers", "roles", "instances")


class ChangeRule(NamedTuple):
    verdict: str
    who: Tuple[str, ...]
    meaning: str
    advice: str = ""  # a non-breaking alternative, or what a safe change still needs


_ADD_BESIDE = "Add the new one beside the old one, move its users over, and remove the old one in a later, approved change."
_RETIRE = "Add the new context beside the old one and move its users over. Then empty the old one with a major bump, and delete it in a later, approved change."
_NEW_EVENT = "Leave this event as it is and add a new event type."
_NEW_FIELD = "Keep the old field and add an optional one beside it."
_NEW_COMMAND = "Keep this command as it is and add a new command with the new behaviour."
_NEW_VIEW = "Keep this read model as it is and add a new one beside it."
_NEW_TYPE = "Keep this type as it is and add a new type for the new use."
_NEW_QUERY = "Keep this query as it is and add a new one beside it."
_MIGRATE = "Make it optional, or deal with the existing instances first and change the rule in a later, approved change."
_ALLOW_OLD = "Keep allowing it for the existing instances, and stop new ones from getting there."
_NEW_REACTION = "Add a new automation beside this one, and remove this one in a later, approved change."
_REBUILD = "Rebuild the stored rows so that existing rows have it too."


def _rule(verdict: str, who: str, meaning: str, advice: str = "") -> ChangeRule:
    return ChangeRule(verdict, tuple(who.split()), meaning, advice)


RULES: Dict[str, ChangeRule] = {
    # The model as a whole.
    "context/added": _rule(SAFE, "", "A context is new."),
    "context/removed": ChangeRule(BREAKING, EVERYONE, "A context is gone. A renamed or split context looks like this too.", _RETIRE),
    "context/empty-removed": _rule(SAFE, "", "A context is gone that declared nothing any more."),
    "context/moved": _rule(SAFE, "", "The files of a context moved; its name did not change."),
    "context/duplicated": ChangeRule(UNDECIDED, EVERYONE, "Two models name the same context, so the versions cannot be matched.",
                                     "Keep one model for each context."),
    "context/unclassified": ChangeRule(UNDECIDED, EVERYONE, "The versions differ in a way no rule here covers."),
    "base/invalid": ChangeRule(UNDECIDED, EVERYONE, "The version on the base branch is not a valid model, so the comparison is missing or incomplete."),
    "head/invalid": ChangeRule(UNDECIDED, EVERYONE, "The new version is not a valid model, so the comparison is missing or incomplete.",
                               "Fix what scripts/validate-domain-model.py reports."),
    "language/minor-changed": _rule(SAFE, "", "The file names another minor version of the language, which means the same."),
    "language/major-changed": ChangeRule(UNDECIDED, EVERYONE, "The file names another major version of the language, which may mean something else."),
    "description/changed": _rule(SAFE, "", "Only a description changed. Nothing reads it."),
    "order/changed": _rule(SAFE, "", "Only the order of entries changed, where order has no meaning."),
    "rule/rewritten": _rule(SAFE, "", "A rule or a limit is written or named differently and means the same."),
    # Roles.
    "role/added": _rule(SAFE, "", "A role is new."),
    "role/removed": _rule(BREAKING, "roles", "A role is gone.", _ADD_BESIDE),
    # Shared types. What a change to one means depends on where it is used: see SHAPES.
    "type/added": _rule(SAFE, "", "A type is new."),
    "type/removed": _rule(BREAKING, "consumers callers readers", "A type that fields use is gone.", _ADD_BESIDE),
    "type/unused-removed": _rule(SAFE, "", "A type that no field uses is gone."),
    "type/unused-changed": _rule(SAFE, "", "A type changed that no field uses in both versions."),
    # Aggregates.
    "aggregate/added": _rule(SAFE, "", "An aggregate is new."),
    "aggregate/removed": _rule(BREAKING, "instances callers", "An aggregate is gone.", _ADD_BESIDE),
    "aggregate/identity-changed": _rule(BREAKING, "instances callers", "Another field identifies the aggregate.",
                                        "Keep the identity and add the other field as plain data."),
    "aggregate/refusal-added": _rule(SAFE, "", "The aggregate names a refusal it did not name."),
    "aggregate/refusal-removed": _rule(SAFE, "", "The aggregate no longer names a refusal; the change that made it unused is reported on its own."),
    "aggregate/refusal-changed": _rule(BREAKING, "callers", "The aggregate refuses with another rejection.", "Keep the name of the rejection."),
    "invariant/added": _rule(BREAKING, "instances callers", "An invariant is new. An existing instance may break it already.", _MIGRATE),
    "invariant/removed": _rule(SAFE, "", "An invariant is gone, so more is allowed."),
    "invariant/loosened": _rule(SAFE, "", "An invariant allows everything it did, and more."),
    "invariant/tightened": _rule(BREAKING, "instances callers", "An invariant allows less. An existing instance may break it already.", _MIGRATE),
    "invariant/unclear": _rule(UNDECIDED, "instances callers", "An invariant changed, and it cannot be shown that it only got looser.", _MIGRATE),
    # The lifecycle.
    "lifecycle/added": _rule(BREAKING, "instances callers", "An aggregate has a lifecycle it did not have.", _ALLOW_OLD),
    "lifecycle/removed": _rule(BREAKING, "instances callers", "An aggregate no longer has a lifecycle.", _ADD_BESIDE),
    "lifecycle/field-changed": _rule(BREAKING, "instances", "Another field holds the state of the lifecycle.", "Keep the field."),
    "lifecycle/initial-changed": _rule(BREAKING, "instances", "New instances start elsewhere, and replaying a stored creating event gives another state.",
                                       "Keep the initial state, and add a new creating event if needed."),
    "lifecycle/terminal-added": _rule(BREAKING, "instances callers", "A state can no longer be left.", _ALLOW_OLD),
    "lifecycle/terminal-removed": _rule(UNDECIDED, "consumers readers", "A state that was final can be left. Someone may rely on it being final.",
                                        "Keep the state final and add a new state."),
    "transition/added": _rule(SAFE, "", "A transition is new, so more is allowed."),
    "transition/removed": _rule(BREAKING, "instances callers", "A transition is gone. Instances in its state lose that way out, and a stored event may not replay.",
                                _ALLOW_OLD),
    "transition/guard-loosened": _rule(SAFE, "", "A guard allows everything it did, and more."),
    "transition/guard-tightened": _rule(BREAKING, "instances callers", "A guard allows less. A stored event may not replay.", _ALLOW_OLD),
    "transition/guard-unclear": _rule(UNDECIDED, "instances callers", "A guard changed, and it cannot be shown that it only got looser.", _ALLOW_OLD),
    "transition/may-overlap": _rule(UNDECIDED, "instances callers", "Two transitions for one event may now both hold, or a new guard beside an old one may have no value. Then the event fails.",
                                    "Write the guards so that no two can hold together and each always has a value."),
    # Events.
    "event/added": _rule(SAFE, "", "An event type is new."),
    "event/removed": _rule(BREAKING, "stored-events consumers", "An event type is gone, but events of that type stay stored.",
                           "Keep the event type so that stored events can be read, and stop emitting it."),
    "event/aggregate-changed": _rule(BREAKING, "stored-events consumers", "The event belongs to another aggregate.", _NEW_EVENT),
    "event/creation-changed": _rule(BREAKING, "stored-events instances", "The event started or stopped creating the aggregate.", _NEW_EVENT),
    "event/effect-added": _rule(SAFE, "", "The event also sets a state field that is new."),
    "event/effect-changed": _rule(UNDECIDED, "stored-events instances", "The event changes the state differently, so replaying stored events may give another state.",
                                  _NEW_EVENT),
    "field/value-may-not-fit": _rule(UNDECIDED, "stored-events callers readers reactions",
                                     "A new field gets a value that its type may refuse, or that may not exist. Then what worked until now stops.",
                                     "Give the field the type of the value it gets, or a type without limits."),
    # Commands.
    "command/added": _rule(SAFE, "", "A command is new."),
    "command/removed": _rule(BREAKING, "callers", "A command is gone.", _ADD_BESIDE),
    "command/aggregate-changed": _rule(BREAKING, "callers", "The command acts on another aggregate.", _NEW_COMMAND),
    "command/issuer-added": _rule(SAFE, "", "More issuers may issue the command. Check that this is intended; it breaks nobody."),
    "command/issuer-removed": _rule(BREAKING, "roles callers reactions", "Someone who could issue the command no longer can.",
                                    "Keep the issuer permitted until nobody issues the command that way."),
    "command/repeat-changed": _rule(BREAKING, "callers", "A repeated command is handled differently.", _NEW_COMMAND),
    "command/precondition-added": _rule(BREAKING, "callers", "A precondition is new, so a command that was accepted may be refused.", _NEW_COMMAND),
    "command/precondition-removed": _rule(SAFE, "", "A precondition is gone, so more is accepted."),
    "command/precondition-loosened": _rule(SAFE, "", "A precondition accepts everything it did, and more."),
    "command/precondition-tightened": _rule(BREAKING, "callers", "A precondition accepts less.", _NEW_COMMAND),
    "command/precondition-unclear": _rule(UNDECIDED, "callers", "A precondition changed, and it cannot be shown that it only got looser.", _NEW_COMMAND),
    "command/precondition-issuer-added": _rule(BREAKING, "roles callers", "A precondition now also holds for issuers it did not hold for.", _NEW_COMMAND),
    "command/precondition-issuer-removed": _rule(SAFE, "", "A precondition no longer holds for some issuers."),
    "command/precondition-order-changed": _rule(UNDECIDED, "callers", "Preconditions are checked in another order, so a caller may get another rejection.",
                                                "Keep the order."),
    "command/rejection-changed": _rule(BREAKING, "callers", "A precondition refuses with another rejection.", "Keep the name of the rejection."),
    "command/emit-added": _rule(UNDECIDED, "consumers callers", "The command emits one more event. If a state forbids that event, the whole command is refused.",
                                _NEW_COMMAND),
    "command/emit-removed": _rule(BREAKING, "consumers", "The command no longer emits an event.", _NEW_COMMAND),
    "command/emit-condition-changed": _rule(UNDECIDED, "consumers", "An event is emitted under another condition.", _NEW_COMMAND),
    "command/emit-order-changed": _rule(UNDECIDED, "consumers", "The events of the command come in another order.", "Keep the order."),
    "command/emit-value-added": _rule(SAFE, "", "The command gives a value to an event field that is new."),
    "command/emit-value-changed": _rule(UNDECIDED, "consumers", "An event field gets another value, so it may mean something else.",
                                        "Keep the field and add an optional one for the new meaning."),
    # Read models and queries.
    "read-model/added": _rule(SAFE, "", "A read model is new."),
    "read-model/removed": _rule(BREAKING, "readers", "A read model is gone.", _ADD_BESIDE),
    "read-model/key-changed": _rule(BREAKING, "readers", "Another field is the key of the rows.", _NEW_VIEW),
    "read-model/projection-for-new-event": _rule(SAFE, "", "The read model also follows an event type that is new."),
    "read-model/projection-added": _rule(UNDECIDED, "readers", "The read model follows one more existing event, so rows differ from before.", _NEW_VIEW),
    "read-model/projection-removed": _rule(UNDECIDED, "readers", "The read model no longer follows an event, so rows differ from before.", _NEW_VIEW),
    "read-model/projection-changed": _rule(UNDECIDED, "readers", "An event changes the rows differently.", _NEW_VIEW),
    "read-model/projection-value-added": _rule(SAFE, "", "A projection gives a value to a field that is new.", _REBUILD),
    "read-model/projection-value-changed": _rule(UNDECIDED, "readers", "A projection gives a field another value.", _NEW_VIEW),
    "query/added": _rule(SAFE, "", "A query is new."),
    "query/removed": _rule(BREAKING, "readers", "A query is gone.", _ADD_BESIDE),
    "query/read-model-changed": _rule(BREAKING, "readers", "The query reads another read model.", _NEW_QUERY),
    "query/filter-changed": _rule(UNDECIDED, "readers", "The query selects rows by another rule.", _NEW_QUERY),
    # Automations.
    "policy/added": _rule(SAFE, "", "A policy is new. It issues commands nobody issued before; it breaks nobody."),
    "policy/removed": _rule(BREAKING, "reactions", "A policy is gone, so its command is no longer issued.", _NEW_REACTION),
    "policy/rewired": _rule(BREAKING, "reactions", "The policy reacts to another event or issues another command.", _NEW_REACTION),
    "policy/lookup-changed": _rule(UNDECIDED, "reactions", "The policy looks up another row.", _NEW_REACTION),
    "policy/condition-changed": _rule(UNDECIDED, "reactions", "The policy acts under another condition.", _NEW_REACTION),
    "policy/value-added": _rule(SAFE, "", "The policy gives a value to a command field that is new."),
    "policy/value-changed": _rule(UNDECIDED, "reactions", "The policy gives a command field another value.", _NEW_REACTION),
    "external/added": _rule(SAFE, "", "An external input is new."),
    "external/removed": _rule(BREAKING, "senders", "An external input is no longer accepted.", _ADD_BESIDE),
    "translation/added": _rule(SAFE, "", "A translation is new. It issues commands nobody issued before; it breaks nobody."),
    "translation/removed": _rule(BREAKING, "senders reactions", "A translation is gone, so its command is no longer issued.", _NEW_REACTION),
    "translation/rewired": _rule(BREAKING, "senders reactions", "The translation takes another input or issues another command.", _NEW_REACTION),
    "translation/value-added": _rule(SAFE, "", "The translation gives a value to a command field that is new."),
    "translation/value-changed": _rule(UNDECIDED, "senders reactions", "The translation gives a command field another value.", _NEW_REACTION),
    # Slices and cases. The old cases are also run against the new rules.
    "slice/changed": _rule(SAFE, "", "Slices or cases changed. Cases are examples; the old ones are run against the new rules separately."),
    "old-case/now-accepted": _rule(SAFE, "", "A command that an old case shows refused is now accepted, or its issuer is now permitted."),
    "old-case/outcome-changed": ChangeRule(BREAKING, EVERYONE + ("reactions", "senders"), "An old case has another outcome under the new rules.",
                                           "Keep the old outcome, and give the new behaviour a new command, event or read model."),
    "old-case/not-comparable": ChangeRule(UNDECIDED, EVERYONE, "Old cases cannot be run against the new rules, so nothing is known about their outcome."),
}

# Where a field can stand, who is on the other side, and the alternative to offer.
#   input:  narrowing what is accepted breaks the sender; accepting more does not.
#   output: giving less, or a value never seen before, breaks the reader; giving more fields does not.
#   stored: both directions break, because old data stays and readers of new data exist.
#   state:  what exists must stay possible.
POSITIONS: Dict[str, Tuple[str, str, str]] = {
    "event": ("stored", "stored-events consumers", "an event"),
    "state": ("state", "instances", "the state of an aggregate"),
    "command": ("input", "callers", "a command"),
    "external": ("input", "senders", "an external input"),
    "query": ("input", "readers", "the parameters of a query"),
    "read-model": ("output", "readers", "a read model"),
}
# Each kind of change to the shape of a field: its meaning, then the directions in which it is safe, then the advice where it is not.
_SHAPES = {
    "optional-field-added": ("An optional field is new in %s", ("stored", "state", "input", "output"), ""),
    "list-field-added": ("A list field is new in %s", ("state", "input", "output"), ""),
    "required-field-added": ("A required field is new in %s", ("output",), "Make the new field optional."),
    "field-removed": ("A field is gone from %s", (), _NEW_FIELD),
    "field-now-required": ("An optional field became required in %s", ("output",), "Keep the field optional."),
    "field-now-optional": ("A required field became optional in %s", ("state", "input"), _NEW_FIELD),
    "field-type-changed": ("A field has another type in %s", (), _NEW_FIELD),
    "type-narrowed": ("A type that allows less is used in %s", (), _NEW_TYPE),
    "type-widened": ("A type that allows more is used in %s", ("state", "input"), _NEW_TYPE),
    "type-unclear": ("A type whose limits cannot be compared is used in %s", (), _NEW_TYPE),
}
SHAPES = tuple(_SHAPES)


def _shape_rule(kind: str, position: str) -> ChangeRule:
    direction, who, place = POSITIONS[position]
    meaning, safe, advice = _SHAPES[kind]
    if direction in safe:
        note = ""
        if position == "event":
            note = "Raise the event's schema_version by one. It is not in the model."
        elif direction == "output" and kind.endswith("added"):
            note = _REBUILD
        return ChangeRule(SAFE, (), meaning % place + ".", note)
    # A view that gives less breaks no reader, but a stored event may give it a value that the narrower type refuses.
    verdict = UNDECIDED if kind == "type-unclear" or (kind, direction) == ("type-narrowed", "output") else BREAKING
    return _rule(verdict, who, meaning % place + ".", _NEW_EVENT if position == "event" else advice)


RULES.update({"%s/%s" % (position, kind): _shape_rule(kind, position) for position in POSITIONS for kind in SHAPES})


def _shaped(*kinds: str) -> Tuple[str, ...]:
    return tuple("%s/%s" % (position, kind) for position in POSITIONS for kind in kinds)


_TYPE = ("type/added", "type/removed", "type/unused-removed", "type/unused-changed")
_LIMIT = _shaped("type-narrowed", "type-widened") + ("rule/rewritten", "type/unused-changed")
_TYPE_RULE = _shaped("type-narrowed", "type-widened", "type-unclear") + ("rule/rewritten", "type/unused-changed")
_NESTED = _shaped(*SHAPES[:7])


def _field(position: str) -> Dict[str, Tuple[str, ...]]:
    def rules(*kinds: str) -> Tuple[str, ...]:
        return tuple("%s/%s" % (position, kind) for kind in kinds)
    return {
        "type": rules("optional-field-added", "list-field-added", "required-field-added", "field-removed", "field-type-changed"),
        "optional": rules("field-now-required", "field-now-optional", "optional-field-added"),
        "list": rules("field-type-changed", "list-field-added"),
    }


_IDENTITY = _shaped("field-type-changed") + ("type/unused-changed",)
_INVARIANT = ("invariant/added", "invariant/removed", "rule/rewritten")
_UNFIT = "field/value-may-not-fit"
_EFFECT = ("event/effect-changed", "event/effect-added", _UNFIT)
_TRANSITION = ("transition/added", "transition/removed")
_PROJECTION = ("read-model/projection-changed", "read-model/projection-added", "read-model/projection-removed", "read-model/projection-for-new-event")

# How far the version must rise. Whatever is not safe needs the largest bump, and what is not named here is new and needs MINOR.
LEVELS: Dict[str, str] = {name: MINOR if rule.verdict == SAFE else MAJOR for name, rule in RULES.items()}
LEVELS.update(dict.fromkeys(("description/changed", "language/minor-changed", "order/changed", "rule/rewritten", "slice/changed"), PATCH))
LEVELS.update(dict.fromkeys(("context/added", "context/empty-removed", "context/moved"), NONE))
LEVELS.update(dict.fromkeys(("context/removed", "context/duplicated", "head/invalid"), NEVER))

# What can be wrong with the version of a model that changed. Each of these fails the run.
VERSION_RULES: Dict[str, str] = {
    "version/too-small": "The version rises at least as far as the changes ask.",
    "version/went-down": "The version never goes down.",
    "version/not-reset": "When a number rises, the ones after it go back to 0.",
    "version/new-model": "A new model starts at 1.0.0.",
    "version/no-bump-counts": "The change is one that a version can settle: not a deleted context, two models with one context, a new version that is not valid, "
                              "or a base whose version cannot be read.",
}

# Every construct of the language's schema and the rules a change to it can fall under. A test derives the constructs from the
# schema, so one that is added to the language without a verdict here fails. Descriptions are left out: they are never read.
CONSTRUCTS: Dict[str, Tuple[str, ...]] = {
    "language": ("language/minor-changed", "language/major-changed"),
    "context": ("context/added", "context/removed"),
    "version": tuple(VERSION_RULES),
    "enums.*.values[]": _LIMIT + _TYPE,
    "values.*.base": _shaped("field-type-changed") + _TYPE,
    "values.*.scale": _LIMIT,
    "values.*.min": _LIMIT,
    "values.*.max": _LIMIT,
    "values.*.min_length": _LIMIT,
    "values.*.max_length": _LIMIT,
    "values.*.pattern": _TYPE_RULE,
    "values.*.fields.*.type": _NESTED,
    "values.*.fields.*.optional": _NESTED,
    "values.*.fields.*.list": _NESTED,
    "values.*.invariants[].name": _LIMIT,
    "values.*.invariants[].rule": _TYPE_RULE,
    "entities.*.identity": _IDENTITY,
    "entities.*.fields.*.type": _NESTED,
    "entities.*.fields.*.optional": _NESTED,
    "entities.*.fields.*.list": _NESTED,
    "entities.*.invariants[].name": _LIMIT,
    "entities.*.invariants[].rule": _TYPE_RULE,
    "aggregates.*.identity": ("aggregate/identity-changed", "aggregate/added", "aggregate/removed"),
    "aggregates.*.invariants[].name": _INVARIANT,
    "aggregates.*.invariants[].rule": ("invariant/loosened", "invariant/tightened", "invariant/unclear") + _INVARIANT,
    "aggregates.*.lifecycle.field": ("lifecycle/field-changed", "lifecycle/added", "lifecycle/removed"),
    "aggregates.*.lifecycle.initial": ("lifecycle/initial-changed",),
    "aggregates.*.lifecycle.terminal[]": ("lifecycle/terminal-added", "lifecycle/terminal-removed"),
    "aggregates.*.lifecycle.transitions[].from": _TRANSITION,
    "aggregates.*.lifecycle.transitions[].to": _TRANSITION,
    "aggregates.*.lifecycle.transitions[].event": _TRANSITION,
    "aggregates.*.lifecycle.transitions[].guard": ("transition/guard-loosened", "transition/guard-tightened", "transition/guard-unclear", "transition/may-overlap", "rule/rewritten"),
    "aggregates.*.refusals.absent": ("aggregate/refusal-changed",),
    "aggregates.*.refusals.present": ("aggregate/refusal-changed",),
    "aggregates.*.refusals.transition": ("aggregate/refusal-changed", "aggregate/refusal-added", "aggregate/refusal-removed"),
    "aggregates.*.refusals.forbidden": ("aggregate/refusal-changed", "aggregate/refusal-added", "aggregate/refusal-removed"),
    "events.*.aggregate": ("event/aggregate-changed", "event/added", "event/removed"),
    "events.*.creates": ("event/creation-changed",),
    "events.*.changes[].set": _EFFECT,
    "events.*.changes[].to": _EFFECT + ("rule/rewritten",),
    "events.*.changes[].clear": _EFFECT,
    "events.*.changes[].append": _EFFECT,
    "events.*.changes[].item": _EFFECT + ("rule/rewritten",),
    "events.*.changes[].remove": _EFFECT,
    "events.*.changes[].as": _EFFECT + ("rule/rewritten",),
    "events.*.changes[].where": _EFFECT + ("rule/rewritten",),
    "commands.*.aggregate": ("command/aggregate-changed", "command/added", "command/removed"),
    "commands.*.issued_by.roles[]": ("command/issuer-added", "command/issuer-removed"),
    "commands.*.issued_by.automation": ("command/issuer-added", "command/issuer-removed"),
    "commands.*.issued_by.anyone": ("command/issuer-added", "command/issuer-removed"),
    "commands.*.repeat.by": ("command/repeat-changed",),
    "commands.*.repeat.rejection": ("command/repeat-changed",),
    "commands.*.requires[].name": ("command/precondition-added", "command/precondition-removed", "command/precondition-order-changed", "order/changed", "rule/rewritten"),
    "commands.*.requires[].for[]": ("command/precondition-issuer-added", "command/precondition-issuer-removed", "rule/rewritten"),
    "commands.*.requires[].rule": ("command/precondition-loosened", "command/precondition-tightened", "command/precondition-unclear", "rule/rewritten"),
    "commands.*.requires[].rejection": ("command/rejection-changed",),
    "commands.*.emits[].event": ("command/emit-added", "command/emit-removed", "command/emit-order-changed"),
    "commands.*.emits[].when": ("command/emit-condition-changed", "rule/rewritten"),
    "commands.*.emits[].with.*": ("command/emit-value-changed", "command/emit-value-added", _UNFIT, "rule/rewritten"),
    "read_models.*.key": ("read-model/key-changed", "read-model/added", "read-model/removed"),
    "read_models.*.projections[].event": _PROJECTION,
    "read_models.*.projections[].action": _PROJECTION,
    "read_models.*.projections[].key": _PROJECTION + ("rule/rewritten",),
    "read_models.*.projections[].set.*": ("read-model/projection-value-changed", "read-model/projection-value-added", _UNFIT, "rule/rewritten"),
    "queries.*.read_model": ("query/read-model-changed", "query/added", "query/removed"),
    "queries.*.where": ("query/filter-changed", "rule/rewritten"),
    "policies.*.event": ("policy/rewired", "policy/added", "policy/removed"),
    "policies.*.issues": ("policy/rewired",),
    "policies.*.reads.read_model": ("policy/lookup-changed",),
    "policies.*.reads.key": ("policy/lookup-changed", "rule/rewritten"),
    "policies.*.when": ("policy/condition-changed", "rule/rewritten"),
    "policies.*.with.*": ("policy/value-changed", "policy/value-added", _UNFIT, "rule/rewritten"),
    "translations.*.from": ("translation/rewired", "translation/added", "translation/removed"),
    "translations.*.issues": ("translation/rewired",),
    "translations.*.with.*": ("translation/value-changed", "translation/value-added", _UNFIT, "rule/rewritten"),
}
for _section, _key, _position in (("aggregates", "state", "state"), ("events", "fields", "event"), ("commands", "fields", "command"),
                                  ("read_models", "fields", "read-model"), ("queries", "parameters", "query"), ("externals", "fields", "external")):
    CONSTRUCTS.update({"%s.*.%s.*.%s" % (_section, _key, _part): _rules for _part, _rules in _field(_position).items()})
# Cases are examples and define no rule, so a change to one is safe in itself. compare.py runs the old ones against the new rules.
_CASE = ("name", "given[].event", "given[].with.*", "issuer.role", "issuer.id", "issuer.automation", "issuer.anyone", "when.*", "when.event", "when.with.*",
         "then.rejected", "then.events[].event", "then.events[].with.*", "then.state.*", "then.rows[].*", "then.commands[].command", "then.commands[].with.*")
CONSTRUCTS.update({"slices.*." + _part: ("slice/changed",)
                   for _part in ("type", "command", "read_model", "policy", "translation") + tuple("cases[]." + part for part in _CASE)})
# Sections whose entries hold nothing of their own but a name.
CONSTRUCTS["roles.*"] = ("role/added", "role/removed")
CONSTRUCTS["externals.*"] = ("external/added", "external/removed")
