"""The change fixtures: for every change rule, two versions of a model that differ by that change.

Both versions start from fixtures/base.yaml. ``old`` and ``new`` are edits to it, each a path and a value: the value
replaces what is there, GONE removes it, and a path that ends in "+" appends to a list. ``also`` names the other rules
the change cannot avoid. The old cases are run too, so a change that shows in one brings its own evidence.
"""

import copy

from domain_model import strict_yaml
from domain_model.findings import Report
import rule_fixtures

GONE = object()
BASE = strict_yaml.load(rule_fixtures.BASE, "base.yaml", Report())
OUTCOME, LOST, NOW = "old-case/outcome-changed", "old-case/not-comparable", "old-case/now-accepted"


def ref(name):
    return {"ref": name}


def edited(edits, document=BASE):
    """A copy of the document with the edits made."""
    result = copy.deepcopy(document)
    for path, value in edits.items():
        node = result
        *parents, last = path.split(".")
        for part in parents:
            node = node[int(part)] if isinstance(node, list) else node.setdefault(part, {})
        if last == "+":
            node.append(copy.deepcopy(value))
        elif value is GONE:
            del node[int(last) if isinstance(node, list) else last]
        else:
            node[int(last) if isinstance(node, list) else last] = copy.deepcopy(value)
    return result


class Fixture:
    def __init__(self, rule, new, old=None, also=(), name=""):
        self.rule, self.old, self.new, self.also = rule, edited(old or {}), edited(new, edited(old or {})), set(also)
        self.id = rule + (":" + name if name else "")


FIXTURES = []


def add(rule, new, old=None, also=(), name=""):
    FIXTURES.append(Fixture(rule, new, old, also, name))


TEXT, OPTIONAL, LISTED = {"type": "text"}, {"type": "text", "optional": True}, {"type": "text", "list": True}
REASON_OUT = {"commands.CloseTicket.emits.0.with.reason": {"text": "done"}}
TRANSITIONS = "aggregates.Ticket.lifecycle.transitions"
CLOSE, NOTE, OPEN = "commands.CloseTicket", "commands.AddNote", "commands.OpenTicket"
RENAMED = {"name": "the-note-says-something", "rule": {"gt": [{"length": ref("command.note.body")}, {"int": 0}]}, "rejection": "NoteIsEmpty"}
LATE = {"name": "not-before-the-year", "rule": {"gte": [ref("command.closed_on"), {"date": "2020-01-01"}]}, "rejection": "TooEarly"}

# Shapes, field by field, in each position.
add("event/optional-field-added", {"events.TicketClosed.fields.reason": OPTIONAL})
add("event/list-field-added", {"events.TicketClosed.fields.tags": LISTED})
add("event/required-field-added", {"events.TicketClosed.fields.reason": TEXT, **REASON_OUT}, also=["command/emit-value-added", LOST])
add("event/field-removed", {"events.TicketClosed.fields.reason": GONE, CLOSE + ".emits.0.with.reason": GONE},
    old={"events.TicketClosed.fields.reason": OPTIONAL, **REASON_OUT}, also=[OUTCOME])
add("event/field-now-required", {"events.TicketClosed.fields.reason": TEXT}, old={"events.TicketClosed.fields.reason": OPTIONAL, **REASON_OUT}, also=[LOST])
add("event/field-now-optional", {"events.TicketClosed.fields.reason": OPTIONAL}, old={"events.TicketClosed.fields.reason": TEXT, **REASON_OUT})
add("event/field-type-changed", {"events.NoteAdded.fields.added_on": TEXT, NOTE + ".emits.0.with.added_on": {"text": "a day"},
                                 "policies.CloseTicketOnRequest.with.closed_on": {"date": "2026-02-03"}},
    also=["command/emit-value-changed", "policy/value-changed", OUTCOME])
FROM_LABEL = {"events.TicketOpened.changes.+": {"set": "reason", "to": ref("event.label")}}
add("state/optional-field-added", {"aggregates.Ticket.state.reason": OPTIONAL, **FROM_LABEL}, also=["event/effect-added"])
TAGGED = {"events.TicketOpened.fields.tags": LISTED}
add("state/list-field-added", {"aggregates.Ticket.state.tags": LISTED, "events.TicketOpened.changes.+": {"set": "tags", "to": ref("event.tags")}}, old=TAGGED,
    also=["event/effect-added"])
add("state/required-field-added", {"aggregates.Ticket.state.reason": TEXT, "events.TicketOpened.changes.+": {"set": "reason", "to": ref("event.label")}},
    also=["event/effect-added"])
add("state/field-removed", {"aggregates.Ticket.state.closed_on": GONE, "events.TicketClosed.changes": []}, also=[OUTCOME])
add("state/field-now-required", {"aggregates.Ticket.state.reason": TEXT},
    old={"aggregates.Ticket.state.reason": OPTIONAL, "events.TicketOpened.changes.+": {"set": "reason", "to": ref("event.label")}})
add("state/field-now-optional", {"aggregates.Ticket.state.reason": OPTIONAL},
    old={"aggregates.Ticket.state.reason": TEXT, "events.TicketOpened.changes.+": {"set": "reason", "to": ref("event.label")}})
add("state/field-type-changed", {"aggregates.Ticket.state.label": TEXT, "events.TicketOpened.changes.1.to": {"text": "a"}}, also=["event/effect-changed", OUTCOME])
add("command/optional-field-added", {CLOSE + ".fields.reason": OPTIONAL})
add("command/list-field-added", {CLOSE + ".fields.tags": LISTED})
add("command/required-field-added", {CLOSE + ".fields.reason": TEXT, "policies.CloseTicketOnRequest.with.reason": {"text": "asked"}},
    also=["policy/value-added", LOST])
add("command/field-removed", {CLOSE + ".fields.reason": GONE}, old={CLOSE + ".fields.reason": OPTIONAL})
add("command/field-now-required", {CLOSE + ".fields.reason": TEXT},
    old={CLOSE + ".fields.reason": OPTIONAL, "policies.CloseTicketOnRequest.with.reason": {"text": "asked"}}, also=[LOST])
add("command/field-now-optional", {CLOSE + ".fields.reason": OPTIONAL},
    old={CLOSE + ".fields.reason": TEXT, "policies.CloseTicketOnRequest.with.reason": {"text": "asked"}})
add("command/field-type-changed", {CLOSE + ".fields.reason.list": True, CLOSE + ".fields.reason.optional": False}, old={CLOSE + ".fields.reason": OPTIONAL}, also=[OUTCOME])
add("external/optional-field-added", {"externals.Mail.fields.reason": OPTIONAL})
add("external/list-field-added", {"externals.Mail.fields.tags": LISTED})
add("external/required-field-added", {"externals.Mail.fields.reason": TEXT}, also=[LOST])
add("external/field-removed", {"externals.Mail.fields.reason": GONE}, old={"externals.Mail.fields.reason": OPTIONAL})
add("external/field-now-required", {"externals.Mail.fields.reason": TEXT}, old={"externals.Mail.fields.reason": OPTIONAL}, also=[LOST])
add("external/field-now-optional", {"externals.Mail.fields.reason": OPTIONAL}, old={"externals.Mail.fields.reason": TEXT})
add("external/field-type-changed", {"externals.Mail.fields.reason": {"type": "int", "optional": True}}, old={"externals.Mail.fields.reason": OPTIONAL})
add("query/optional-field-added", {"queries.ListTickets.parameters.label": OPTIONAL})
add("query/list-field-added", {"queries.ListTickets.parameters.labels": LISTED})
add("query/required-field-added", {"queries.ListTickets.parameters.label": TEXT})
add("query/field-removed", {"queries.ListTickets.parameters.label": GONE}, old={"queries.ListTickets.parameters.label": TEXT})
add("query/field-now-required", {"queries.ListTickets.parameters.label": TEXT}, old={"queries.ListTickets.parameters.label": OPTIONAL})
add("query/field-now-optional", {"queries.ListTickets.parameters.label": OPTIONAL}, old={"queries.ListTickets.parameters.label": TEXT})
add("query/field-type-changed", {"queries.ListTickets.parameters.label": {"type": "int"}}, old={"queries.ListTickets.parameters.label": TEXT})
ROWS = "read_models.TicketList."
FILLED = {ROWS + "projections.0.set.reason": {"text": "none"}}
add("read-model/optional-field-added", {ROWS + "fields.reason": OPTIONAL, **FILLED}, also=["read-model/projection-value-added"])
add("read-model/list-field-added", {ROWS + "fields.tags": LISTED, ROWS + "projections.0.set.tags": ref("event.tags")}, old=TAGGED,
    also=["read-model/projection-value-added"])
add("read-model/required-field-added", {ROWS + "fields.reason": TEXT, **FILLED}, also=["read-model/projection-value-added"])
add("read-model/field-removed", {ROWS + "fields.label": GONE, ROWS + "projections.0.set.label": GONE}, also=[OUTCOME])
add("read-model/field-now-required", {ROWS + "fields.reason": TEXT}, old={ROWS + "fields.reason": OPTIONAL, **FILLED})
add("read-model/field-now-optional", {ROWS + "fields.reason": OPTIONAL}, old={ROWS + "fields.reason": TEXT, **FILLED})
add("read-model/field-type-changed", {ROWS + "fields.label": TEXT, ROWS + "projections.0.set.label": {"text": "a"}}, also=["read-model/projection-value-changed", OUTCOME])

# A change to a shared type counts once for every position the type is used in. This one is used in all six.
COLOUR = {"enums.Colour": {"values": ["red", "blue"]}, "events.TicketClosed.fields.colour": {"type": "Colour", "optional": True},
          "aggregates.Ticket.state.colour": {"type": "Colour", "optional": True}, CLOSE + ".fields.colour": {"type": "Colour", "optional": True},
          "externals.Mail.fields.colour": {"type": "Colour", "optional": True}, "queries.ListTickets.parameters.colour": {"type": "Colour", "optional": True},
          ROWS + "fields.colour": {"type": "Colour", "optional": True}, "events.TicketClosed.changes.+": {"set": "colour", "to": ref("event.colour")}, ROWS + "projections.1.set.colour": ref("event.colour")}
SIZED = {"values.Colour": {"base": "text", "pattern": "[a-z]+"}, **{key: value for key, value in COLOUR.items() if key != "enums.Colour"}}
EVERYWHERE = ("event", "state", "command", "external", "query", "read-model")
for _position in EVERYWHERE:
    _others = lambda kind, mine=_position: ["%s/%s" % (other, kind) for other in EVERYWHERE if other != mine]  # noqa: E731
    add(_position + "/type-narrowed", {"enums.Colour.values": ["red"]}, old=COLOUR, also=_others("type-narrowed"))
    add(_position + "/type-widened", {"enums.Colour.values.+": "green"}, old=COLOUR, also=_others("type-widened"))
    add(_position + "/type-unclear", {"values.Colour.pattern": "[a-y]+"}, old=SIZED, also=_others("type-unclear"))

# The limits of a value type, each in both directions.
PRICED = ("event", "state", "command")
NARROW, WIDE, UNCLEAR, ANOTHER = ([p + "/" + kind for p in PRICED] for kind in ("type-narrowed", "type-widened", "type-unclear", "field-type-changed"))
for _key, _low, _high in (("min", "0.00", "1.00"), ("max", "900.00", "800.00")):
    add("command/type-narrowed", {"values.Price." + _key: _high}, also=NARROW, name=_key)
    add("command/type-widened", {"values.Price." + _key: _low}, old={"values.Price." + _key: _high}, also=WIDE, name=_key)
    add("command/type-widened", {"values.Price." + _key: GONE}, also=WIDE, name=_key + "-gone")
    add("command/type-narrowed", {"values.Price." + _key: _low}, old={"values.Price." + _key: GONE}, also=NARROW, name=_key + "-new")
add("command/type-narrowed", {"values.Price.scale": 1}, also=NARROW, name="scale")
add("command/type-widened", {"values.Price.scale": 3}, also=WIDE, name="scale")
add("rule/rewritten", {"values.Price.max": "900.0"}, name="limit")
LABELLED = PRICED + ("read-model",)
for _key, _less, _more in (("min_length", 2, 0), ("max_length", 15, 30)):
    add("command/type-narrowed", {"values.Label." + _key: _less}, also=[p + "/type-narrowed" for p in LABELLED], name=_key)
    add("command/type-widened", {"values.Label." + _key: _more}, also=[p + "/type-widened" for p in LABELLED], name=_key)
add("command/field-type-changed", {"values.Price.base": "int", "values.Price.scale": GONE, "values.Price.min": 0, "values.Price.max": 900,
                                   "aggregates.Ticket.invariants": []}, old={"aggregates.Ticket.invariants": []}, also=ANOTHER + [LOST], name="base")
NOTED = ("event", "state", "command")
add("event/optional-field-added", {"entities.Note.fields.author": OPTIONAL}, also=[p + "/optional-field-added" for p in NOTED], name="nested")
add("command/field-type-changed", {"entities.Note.fields.other": {"type": "int", "optional": True}}, old={"entities.Note.fields.other": OPTIONAL},
    also=[p + "/field-type-changed" for p in NOTED], name="nested")
add("command/field-now-optional", {"entities.Note.fields.other.optional": True}, old={"entities.Note.fields.other": {"type": "text", "optional": False},
    "translations.FileMailAsNote.with.note.record.fields.other": {"text": "x"}}, also=[p + "/field-now-optional" for p in NOTED], name="nested")
add("command/field-type-changed", {"entities.Note.fields.tags.list": False, "entities.Note.fields.tags.optional": True},
    old={"entities.Note.fields.tags": LISTED}, also=[p + "/field-type-changed" for p in NOTED] + [OUTCOME], name="nested-list")
add("command/field-type-changed", {"entities.Note.identity": "other_id"}, old={
    "entities.Note.fields.other_id": {"type": "id"}, "translations.FileMailAsNote.with.note.record.fields.other_id": ref("external.mail_id")},
    also=[p + "/field-type-changed" for p in NOTED], name="entity-identity")
SHORT = {"name": "the-body-is-short", "rule": {"lte": [{"length": ref("self.body")}, {"int": 99}]}}
INVARIANTS = {"entities.Note.invariants": [SHORT]}
add("command/type-narrowed", INVARIANTS, also=[p + "/type-narrowed" for p in NOTED], name="invariant-added")
add("command/type-widened", {"entities.Note.invariants": []}, old=INVARIANTS, also=[p + "/type-widened" for p in NOTED], name="invariant-removed")
LIMIT = "entities.Note.invariants.0.rule.lte.1.int"
add("command/type-widened", {LIMIT: 120}, old=INVARIANTS, also=[p + "/type-widened" for p in NOTED], name="invariant-loosened")
add("command/type-narrowed", {LIMIT: 90}, old=INVARIANTS, also=[p + "/type-narrowed" for p in NOTED], name="invariant-tightened")
add("command/type-unclear", {"entities.Note.invariants.0.rule": {"ne": [ref("self.body"), {"text": "x"}]}}, old=INVARIANTS,
    also=[p + "/type-unclear" for p in NOTED], name="invariant")
add("rule/rewritten", {"entities.Note.invariants.0.name": "a-short-body"}, old=INVARIANTS, name="entity-invariant-name")
SPAN = {"aggregates.Ticket.state.span": {"type": "Span", "optional": True}, "events.TicketClosed.fields.span": {"type": "Span", "optional": True},
        "events.TicketClosed.changes.+": {"set": "span", "to": ref("event.span")}}
add("state/optional-field-added", {"values.Span.fields.note": OPTIONAL}, old=SPAN, also=["event/optional-field-added"], name="nested")
add("state/field-now-optional", {"values.Span.fields.extra.optional": True}, old={**SPAN, "values.Span.fields.extra": {"type": "text", "optional": False}}, also=["event/field-now-optional"], name="nested")
add("state/field-type-changed", {"values.Span.fields.extra": {"type": "int"}}, old={**SPAN, "values.Span.fields.extra": TEXT}, also=["event/field-type-changed"], name="nested")
add("state/field-type-changed", {"values.Span.fields.extra.list": False}, old={**SPAN, "values.Span.fields.extra": LISTED}, also=["event/field-type-changed"], name="nested-list")
add("rule/rewritten", {"values.Span.invariants.0.name": "low-first"}, old=SPAN, name="value-invariant-name")
add("state/type-unclear", {"values.Span.invariants.0.rule": {"ne": [ref("self.low"), ref("self.high")]}}, old=SPAN, also=["event/type-unclear"], name="value-invariant")
add("type/added", {"enums.Colour": {"values": ["red"]}})
add("type/removed", {"enums.Urgency": GONE, "enums.Haste": {"values": ["low", "high"]}, "events.TicketOpened.fields.urgency.type": "Haste",
                     "aggregates.Ticket.state.urgency.type": "Haste", OPEN + ".fields.urgency.type": "Haste"}, also=["type/added"] + ANOTHER)
add("type/unused-removed", {"values.Span": GONE})
add("type/unused-changed", {"values.Span.fields.low.type": "decimal", "values.Span.fields.high.type": "decimal"})

# The model as a whole.
add("description/changed", {"description": "Another text."})
add("order/changed", {"enums.Urgency.values": ["high", "low"]})
add("role/added", {"roles.auditor": {}})
add("role/removed", {"roles.auditor": GONE}, old={"roles.auditor": {}})

# Aggregates and lifecycles.
add("aggregate/identity-changed", {"aggregates.Ticket.identity": "other_id"}, old={
    "aggregates.Ticket.state.other_id": {"type": "id"}, "events.TicketOpened.changes.+": {"set": "other_id", "to": ref("event.other_id")},
    **{"events.%s.fields.other_id" % name: {"type": "id"} for name in ("TicketOpened", "NoteAdded", "TicketClosed")},
    **{"commands.%s.fields.other_id" % name: {"type": "id"} for name in ("OpenTicket", "AddNote", "CloseTicket")},
    **{"commands.%s.emits.0.with.other_id" % name: ref("command.other_id") for name in ("OpenTicket", "AddNote", "CloseTicket")},
    "policies.CloseTicketOnRequest.with.other_id": ref("event.other_id"), "translations.FileMailAsNote.with.other_id": ref("external.ticket_id")},
    )
LIMITED = "aggregates.Ticket.invariants.0."
ZERO = {"name": "not-free", "rule": {"gt": [ref("state.price"), {"decimal": "0.00"}]}}
add("invariant/added", {"aggregates.Ticket.invariants.+": ZERO})
add("invariant/removed", {"aggregates.Ticket.invariants": []})
add("invariant/loosened", {LIMITED + "rule.lte.1.decimal": "600.00"})
add("invariant/tightened", {LIMITED + "rule.lte.1.decimal": "400.00"})
add("invariant/unclear", {LIMITED + "rule": {"ne": [ref("state.price"), {"decimal": "500.00"}]}})
add("rule/rewritten", {LIMITED + "name": "the-price-is-limited"}, name="invariant-name")
add("rule/rewritten", {LIMITED + "rule": {"gte": [{"decimal": "500.0"}, ref("state.price")]}}, name="invariant")
add("aggregate/refusal-changed", {"aggregates.Ticket.refusals.forbidden": "TicketForbidden"}, also=[OUTCOME])
add("aggregate/refusal-changed", {"aggregates.Ticket.refusals.absent": "TicketGone"}, name="absent")
add("aggregate/refusal-changed", {"aggregates.Ticket.refusals.transition": "TicketIsClosed"}, name="transition")
add("aggregate/refusal-changed", {"aggregates.Ticket.refusals.present": "TicketThere", OPEN + ".repeat.rejection": "TicketThere"}, also=["command/repeat-changed"], name="present")
ANYONE = {"commands.%s.issued_by" % name: {"anyone": True} for name in ("AddNote", "CloseTicket")}
UNRESTRICTED = {**ANYONE, NOTE + ".requires.1.rule": {"ne": [ref("command.note.body"), {"text": "no"}]}, NOTE + ".requires.1.for": GONE, "aggregates.Ticket.refusals.forbidden": GONE}
add("aggregate/refusal-removed", UNRESTRICTED, also=["command/issuer-added", "command/precondition-unclear", "command/precondition-issuer-added", NOW])
add("aggregate/refusal-added", {"aggregates.Ticket.refusals.forbidden": "TicketOffLimits", CLOSE + ".issued_by": {"automation": True}}, old=UNRESTRICTED,
    also=["command/issuer-removed", OUTCOME])
NO_LIFE = {"aggregates.Ticket.lifecycle": GONE, "aggregates.Ticket.refusals.transition": GONE, "events.TicketOpened.changes.+": {"set": "phase", "to": {"enum": "Phase.open"}}}
add("lifecycle/removed", NO_LIFE, also=["aggregate/refusal-removed", "event/effect-changed", OUTCOME])
add("lifecycle/added", {"aggregates.Ticket.lifecycle": BASE["aggregates"]["Ticket"]["lifecycle"], "aggregates.Ticket.refusals.transition": "TicketIsShut",
                        "events.TicketOpened.changes.4": GONE}, old=NO_LIFE, also=["aggregate/refusal-added", "event/effect-changed", OUTCOME])
add("lifecycle/field-changed", {"aggregates.Ticket.lifecycle.field": "stage", "events.TicketOpened.changes.4": {"set": "phase", "to": {"enum": "Phase.open"}}},
    old={"aggregates.Ticket.state.stage": {"type": "Phase"}, "events.TicketOpened.changes.+": {"set": "stage", "to": {"enum": "Phase.open"}}},
    also=["event/effect-changed", OUTCOME])
HELD = {"enums.Phase.values": ["open", "held", "shut"], TRANSITIONS: [
    {"from": "open", "to": "open", "event": "NoteAdded"}, {"from": "open", "to": "held", "event": "TicketHeld"},
    {"from": "held", "to": "open", "event": "TicketHeld"}, {"from": "open", "to": "shut", "event": "TicketClosed"}],
    "events.TicketHeld": {"aggregate": "Ticket", "fields": {"ticket_id": {"type": "id"}}, "changes": []},
    "commands.HoldTicket": {"aggregate": "Ticket", "issued_by": {"automation": True}, "repeat": {"by": "key"}, "fields": {"ticket_id": {"type": "id"}},
                            "emits": [{"event": "TicketHeld", "with": {"ticket_id": ref("command.ticket_id")}}]},
    "slices.hold-ticket": {"type": "state-change", "command": "HoldTicket", "cases": [
        {"name": "held", "given": [{"event": "TicketOpened", "with": {"ticket_id": "t-1", "label": "jam", "price": "1.00", "urgency": "low"}}],
         "issuer": {"automation": True}, "when": {"ticket_id": "t-1"}, "then": {"events": [{"event": "TicketHeld", "with": {"ticket_id": "t-1"}}]}}]}}
add("lifecycle/initial-changed", {"aggregates.Ticket.lifecycle.initial": "held"}, old=HELD, also=[OUTCOME])
add("lifecycle/terminal-added", {"aggregates.Ticket.lifecycle.terminal": ["shut", "held"], TRANSITIONS + ".2": GONE}, old=HELD, also=["transition/removed"])
add("lifecycle/terminal-removed", {"aggregates.Ticket.lifecycle.terminal": ["shut"], TRANSITIONS + ".+": {"from": "held", "to": "open", "event": "TicketHeld"}},
    old={**HELD, "aggregates.Ticket.lifecycle.terminal": ["shut", "held"], TRANSITIONS: HELD[TRANSITIONS][:2] + HELD[TRANSITIONS][3:]}, also=["transition/added"])
add("transition/added", {TRANSITIONS + ".+": {"from": "held", "to": "shut", "event": "TicketClosed"}}, old=HELD)
add("transition/removed", {TRANSITIONS + ".4": GONE}, old={**HELD, TRANSITIONS: HELD[TRANSITIONS] + [{"from": "held", "to": "shut", "event": "TicketClosed"}]})
add("transition/removed", {TRANSITIONS + ".2.to": "shut"}, old=HELD, also=["transition/added"], name="to")
CHEAP = {TRANSITIONS + ".1.guard": {"lt": [ref("state.price"), {"decimal": "100.00"}]}}
add("transition/guard-tightened", CHEAP)
add("transition/guard-loosened", {TRANSITIONS + ".1.guard": GONE}, old=CHEAP)
add("transition/guard-unclear", {TRANSITIONS + ".1.guard": {"ne": [ref("state.price"), {"decimal": "100.00"}]}}, old=CHEAP)
PRICE = ref("state.price")
SPLIT = {TRANSITIONS + ".1.guard": {"lt": [PRICE, {"decimal": "100.00"}]},
         TRANSITIONS + ".+": {"from": "open", "to": "open", "event": "TicketClosed", "guard": {"gte": [PRICE, {"decimal": "100.00"}]}}}
add("transition/may-overlap", {TRANSITIONS + ".1.guard": {"lt": [PRICE, {"decimal": "200.00"}]}}, old=SPLIT, also=["transition/guard-loosened"])
add("transition/may-overlap", {TRANSITIONS + ".+": {"from": "open", "to": "open", "event": "TicketClosed", "guard": {"gte": [PRICE, {"decimal": "90.00"}]}}},
    old=CHEAP, also=["transition/added"], name="added")
# Every guard of an event is worked out, so one that may have no value stops an event that another transition took.
BEFORE_THE_END = {"lt": [{"add_days": [ref("event.closed_on"), {"int": 1}]}, {"date": "9999-12-31"}]}
NEW_GUARD = {"from": "open", "to": "open", "event": "TicketClosed", "guard": {"and": [{"gte": [PRICE, {"decimal": "100.00"}]}, BEFORE_THE_END]}}
add("transition/may-overlap", {TRANSITIONS + ".+": NEW_GUARD}, old=CHEAP, also=["transition/added"], name="a-new-guard-without-a-value")
add("transition/added", {TRANSITIONS + ".+": {**NEW_GUARD, "from": "held", "to": "shut"}}, old=HELD, name="a-guard-without-a-value-beside-none")
add("transition/guard-loosened", {TRANSITIONS + ".1.guard": {"lt": [PRICE, {"decimal": "100.00"}]}},
    old={**SPLIT, TRANSITIONS + ".1.guard": {"lt": [PRICE, {"decimal": "90.00"}]}}, name="still-apart")

# Events.
CLOSING, HOLD = BASE["slices"]["close-ticket"]["cases"][1], {"event": "TicketHeld", "with": {"ticket_id": "t-1"}}
add("event/added", HELD, also=["command/added", "slice/changed", "state/type-widened", "transition/added"])
add("event/removed", {"events.TicketHeld": GONE, "commands.HoldTicket": GONE, "slices.hold-ticket": GONE, TRANSITIONS + ".2": GONE, TRANSITIONS + ".1": GONE,
                      "enums.Phase.values": ["open", "shut"]},
    old={**HELD, "slices.close-ticket.cases.+": {**CLOSING, "name": "closed-after-a-hold", "given": CLOSING["given"] + [HOLD, HOLD]}},
    also=["command/removed", "slice/changed", "state/type-narrowed", "transition/removed", LOST])
DESK = {"aggregates.Desk": {"identity": "ticket_id", "state": {"ticket_id": {"type": "id"}}, "refusals": {"absent": "DeskMissing", "present": "DeskExists"}},
        "events.DeskAdded": {"aggregate": "Desk", "creates": True, "fields": {"ticket_id": {"type": "id"}}, "changes": [{"set": "ticket_id", "to": ref("event.ticket_id")}]},
        "commands.AddDesk": {"aggregate": "Desk", "issued_by": {"anyone": True}, "repeat": {"by": "key"}, "fields": {"ticket_id": {"type": "id"}},
                             "emits": [{"event": "DeskAdded", "with": {"ticket_id": ref("command.ticket_id")}}]},
        "slices.add-desk": {"type": "state-change", "command": "AddDesk", "cases": [
            {"name": "added", "issuer": {"anyone": True}, "when": {"ticket_id": "d-1"}, "then": {"events": [{"event": "DeskAdded", "with": {"ticket_id": "d-1"}}]}}]}}
add("aggregate/added", DESK, also=["event/added", "command/added", "slice/changed"])
add("aggregate/removed", {key: GONE for key in DESK}, old=DESK, also=["event/removed", "command/removed", "slice/changed"])
MOVED = {**DESK, "events.DeskSeen": {"aggregate": "Ticket", "fields": {"ticket_id": {"type": "id"}}, "changes": []},
         TRANSITIONS + ".+": {"from": "open", "to": "open", "event": "DeskSeen"},
         "commands.SeeDesk": {"aggregate": "Ticket", "issued_by": {"anyone": True}, "repeat": {"by": "key"}, "fields": {"ticket_id": {"type": "id"}},
                              "emits": [{"event": "DeskSeen", "with": {"ticket_id": ref("command.ticket_id")}}]},
         "slices.see-desk": {"type": "state-change", "command": "SeeDesk", "cases": [
             {"name": "none", "issuer": {"anyone": True}, "when": {"ticket_id": "d-1"}, "then": {"rejected": "TicketMissing"}}]}}
add("event/aggregate-changed", {"events.DeskSeen.aggregate": "Desk", "commands.SeeDesk.aggregate": "Desk", TRANSITIONS + ".2": GONE}, old=MOVED,
    also=["command/aggregate-changed", "transition/removed", OUTCOME])
add("command/aggregate-changed", {"events.DeskSeen.aggregate": "Desk", "commands.SeeDesk.aggregate": "Desk", TRANSITIONS + ".2": GONE}, old=MOVED,
    also=["event/aggregate-changed", "transition/removed", OUTCOME])
SEEN_DESK = {**MOVED, "events.DeskSeen.aggregate": "Desk", "commands.SeeDesk.aggregate": "Desk", TRANSITIONS: BASE["aggregates"]["Ticket"]["lifecycle"]["transitions"]}
add("event/creation-changed", {"events.DeskSeen.creates": True, "events.DeskSeen.changes": [{"set": "ticket_id", "to": ref("event.ticket_id")}]}, old=SEEN_DESK,
    also=["event/effect-changed", NOW])
add("event/effect-added", {"aggregates.Ticket.state.first_label": OPTIONAL, "events.TicketOpened.changes.+": {"set": "first_label", "to": ref("event.label")}},
    also=["state/optional-field-added"])
# A new field whose type refuses some of the values it gets: what worked may stop. The cases use prices that fit.
SMALL = {"values.SmallPrice": {"base": "decimal", "scale": 2, "max": "100.00"}}
SMALL_PRICE, NAME = {"type": "SmallPrice", "optional": True}, {"type": "Label", "optional": True}
add("field/value-may-not-fit", {**SMALL, "aggregates.Ticket.state.small_price": SMALL_PRICE,
                                "events.TicketOpened.changes.+": {"set": "small_price", "to": ref("event.price")}}, also=["type/added", "state/optional-field-added"])
add("field/value-may-not-fit", {"aggregates.Ticket.state.next_day": {"type": "date", "optional": True},
                                "events.TicketClosed.changes.+": {"set": "next_day", "to": {"add_days": [ref("event.closed_on"), {"int": 1}]}}},
    also=["state/optional-field-added"], name="no-value")
add("field/value-may-not-fit", {"events.TicketClosed.fields.about": NAME, CLOSE + ".emits.0.with.about": {"text": "jam"}},
    also=["event/optional-field-added"], name="emit")
add("field/value-may-not-fit", {**SMALL, ROWS + "fields.small_price": SMALL_PRICE, ROWS + "projections.0.set.small_price": ref("event.price")},
    also=["type/added", "read-model/optional-field-added"], name="projection")
add("field/value-may-not-fit", {CLOSE + ".fields.about": NAME, "policies.CloseTicketOnRequest.with.about": ref("event.note.body")},
    also=["command/optional-field-added"], name="policy")
add("field/value-may-not-fit", {NOTE + ".fields.about": NAME, "translations.FileMailAsNote.with.about": ref("external.body")},
    also=["command/optional-field-added"], name="translation")
add("event/effect-added", {"aggregates.Ticket.state.notes_again": {"type": "Note", "optional": True}, "events.NoteAdded.changes.+": {"set": "notes_again", "to": ref("event.note")}},
    also=["state/optional-field-added"], name="same-type")
add("field/value-may-not-fit", {"aggregates.Ticket.state.notes_again": {"type": "Note", "list": True}, "events.NoteAdded.changes.+": {"append": "notes_again", "item": ref("event.note")}},
    also=["state/list-field-added"], name="append")

CHANGE = "events.TicketClosed.changes.0"
add("event/effect-changed", {CHANGE + ".to": {"date": "2026-01-01"}}, also=[OUTCOME])
add("event/effect-changed", {CHANGE: {"clear": "closed_on"}, "events.NoteAdded.changes.+": {"set": "closed_on", "to": ref("event.added_on")}}, also=[OUTCOME], name="set-to-clear")
CLEARED = {"events.NoteAdded.changes.+": {"clear": "closed_on"}}
add("event/effect-changed", CLEARED, name="clear")
ITEM = {"record": {"type": "Note", "fields": {"note_id": ref("event.note.note_id"), "body": {"text": "x"}}}}
add("event/effect-changed", {"events.NoteAdded.changes.0.item": ITEM}, also=[OUTCOME], name="item")
add("event/effect-changed", {"events.NoteAdded.changes.0": GONE, "events.TicketClosed.changes.+": {
    "append": "notes", "item": {"record": {"type": "Note", "fields": {"note_id": ref("event.ticket_id"), "body": {"text": "x"}}}}}}, also=[OUTCOME], name="append")
REMOVES = {"events.TicketClosed.changes.+": {"remove": "notes", "as": "kept", "where": {"eq": [ref("kept.body"), {"text": "x"}]}}}
add("event/effect-changed", REMOVES, name="remove")
add("event/effect-changed", {"events.TicketClosed.changes.1.where": {"eq": [ref("kept.body"), {"text": "y"}]}}, old=REMOVES, name="where")
add("rule/rewritten", {"events.TicketClosed.changes.1": {"remove": "notes", "as": "one", "where": {"eq": [{"text": "x"}, ref("one.body")]}}}, old=REMOVES, name="as")

# Commands.
add("command/added", {"commands.ShutTicket": BASE["commands"]["CloseTicket"],
                      "slices.shut-ticket": {**BASE["slices"]["close-ticket"], "command": "ShutTicket"}}, also=["slice/changed"])
add("command/removed", {"commands.ShutTicket": GONE, "slices.shut-ticket": GONE},
    old={"commands.ShutTicket": BASE["commands"]["CloseTicket"], "slices.shut-ticket": {**BASE["slices"]["close-ticket"], "command": "ShutTicket"}}, also=["slice/changed"])
add("command/issuer-added", {CLOSE + ".issued_by.roles": ["agent", "caller"]}, also=[NOW])
add("command/issuer-added", {CLOSE + ".issued_by": {"anyone": True}}, also=[NOW], name="anyone")
add("command/issuer-removed", {CLOSE + ".issued_by.roles": ["caller"]}, also=["command/issuer-added", NOW, OUTCOME])
add("command/issuer-removed", {CLOSE + ".issued_by.automation": GONE, "policies": {}, "slices.close-ticket-on-request": GONE}, also=["policy/removed", "slice/changed"], name="automation")
add("command/repeat-changed", {CLOSE + ".repeat": {"by": "key"}})
add("command/repeat-changed", {CLOSE + ".repeat.rejection": "TicketMissing"}, name="rejection")
REQUIRES = CLOSE + ".requires"
add("command/precondition-added", {REQUIRES: [LATE]})
add("command/precondition-removed", {NOTE + ".requires.0": GONE}, also=[NOW])
add("command/precondition-loosened", {REQUIRES + ".0.rule.gte.1.date": "2019-01-01"}, old={REQUIRES: [LATE]})
add("command/precondition-tightened", {REQUIRES + ".0.rule.gte.1.date": "2026-02-08"}, old={REQUIRES: [LATE]}, also=[OUTCOME])
add("command/precondition-unclear", {REQUIRES + ".0.rule": {"ne": [ref("command.closed_on"), {"date": "2020-01-01"}]}}, old={REQUIRES: [LATE]})
add("command/precondition-issuer-added", {NOTE + ".requires.1.for": ["caller", "agent"]}, also=[LOST])
add("command/precondition-issuer-removed", {NOTE + ".requires.1.for": ["caller"]}, old={NOTE + ".requires.1.for": ["caller", "agent"]})
add("rule/rewritten", {REQUIRES + ".0.for": ["agent"]}, old={CLOSE + ".issued_by": {"roles": ["agent"]}, "policies": {}, "slices.close-ticket-on-request": GONE, REQUIRES: [LATE]}, name="for")
add("rule/rewritten", {NOTE + ".requires.0.name": RENAMED["name"]}, name="precondition-name")
EARLY = {"name": "not-after-the-decade", "rule": {"lt": [ref("command.closed_on"), {"date": "2030-01-01"}]}, "rejection": "TooLate"}
add("command/precondition-order-changed", {REQUIRES: [EARLY, LATE]}, old={REQUIRES: [LATE, EARLY]})
LAST_DAY = {"date": "9999-12-31"}
SOON, SOONER = ({"name": name, "rule": {"lt": [day, LAST_DAY]}, "rejection": "TooLate"} for name, day in
                (("a-day-before", ref("command.closed_on")), ("two-days-before", {"add_days": [ref("command.closed_on"), {"int": 1}]})))
add("command/precondition-order-changed", {REQUIRES: [SOONER, SOON]}, old={REQUIRES: [SOON, SOONER]}, name="no-value")
add("order/changed", {REQUIRES: [SOON, {**EARLY}]}, old={REQUIRES: [EARLY, SOON]}, name="same-rejection")
add("command/rejection-changed", {NOTE + ".requires.0.rejection": "NoteIsBlank"}, also=[OUTCOME])
TWICE = {"event": "NoteAdded", "with": {"ticket_id": ref("command.ticket_id"), "added_on": ref("command.closed_on"),
                                        "note": {"record": {"type": "Note", "fields": {"note_id": {"ref": "command.ticket_id"}, "body": {"text": "closing"}}}}}}
CLOSED = BASE["commands"]["CloseTicket"]["emits"][0]
add("command/emit-added", {CLOSE + ".emits": [TWICE, CLOSED]}, also=[OUTCOME])
add("command/emit-removed", {CLOSE + ".emits": [CLOSED]}, old={CLOSE + ".emits": [TWICE, CLOSED]}, also=[OUTCOME])
OPENED, NOTED_FIRST = BASE["commands"]["OpenTicket"]["emits"][0], {"event": "TicketHeld", "with": {"ticket_id": ref("command.ticket_id")}}
add("command/emit-order-changed", {CLOSE + ".emits": [NOTED_FIRST, TWICE, CLOSED]}, old={
    **HELD, CLOSE + ".emits": [TWICE, NOTED_FIRST, CLOSED], TRANSITIONS + ".+": {"from": "held", "to": "shut", "event": "TicketClosed"}}, also=[OUTCOME])
add("command/emit-condition-changed", {CLOSE + ".emits.0.when": {"ne": [ref("command.closed_on"), {"date": "2026-02-04"}]}}, also=[OUTCOME])
add("command/emit-value-added", {"events.TicketClosed.fields.reason": OPTIONAL, **REASON_OUT}, also=["event/optional-field-added"])
add("command/emit-value-changed", {CLOSE + ".emits.0.with.closed_on": {"date": "2026-01-01"}}, also=[OUTCOME])
add("command/emit-value-changed", REASON_OUT, old={"events.TicketClosed.fields.reason": OPTIONAL}, also=[OUTCOME], name="given")
add("command/emit-value-changed", {CLOSE + ".emits.0.with.reason": GONE}, old={"events.TicketClosed.fields.reason": OPTIONAL, **REASON_OUT}, also=[OUTCOME], name="no-longer-given")

# Read models and queries.
VIEW = BASE["slices"]["ticket-list"]
TWIN = {"read_models.OpenList": BASE["read_models"]["TicketList"], "slices.open-list": {**VIEW, "read_model": "OpenList"}}
add("read-model/added", TWIN, also=["slice/changed"])
add("read-model/removed", {key: GONE for key in TWIN}, old=TWIN, also=["slice/changed"])
add("read-model/key-changed", {ROWS + "key": "other_id", ROWS + "projections.0.set": {**BASE["read_models"]["TicketList"]["projections"][0]["set"], "ticket_id": ref("event.ticket_id")}},
    old={ROWS + "fields.other_id": {"type": "id"}, ROWS + "projections.0.set.other_id": ref("event.ticket_id")}, also=["read-model/projection-value-changed"])
add("read-model/projection-for-new-event", {**HELD, ROWS + "projections.+": {"event": "TicketHeld", "action": "delete", "key": ref("event.ticket_id")}},
    also=["event/added", "command/added", "slice/changed", "state/type-widened", "transition/added"])
FOLLOWS = {ROWS + "projections.+": {"event": "NoteAdded", "action": "update", "key": ref("event.ticket_id"), "set": {"label": {"text": "noted"}}}}
add("read-model/projection-added", FOLLOWS)
add("read-model/projection-removed", {ROWS + "projections.2": GONE}, old=FOLLOWS)
add("read-model/projection-changed", {ROWS + "projections.1": {"event": "TicketClosed", "action": "delete", "key": ref("event.ticket_id")}}, also=[OUTCOME])
add("read-model/projection-changed", {ROWS + "projections.0.key": {"if": {"cond": {"eq": [ref("event.label"), {"text": "x"}]}, "then": ref("event.ticket_id"), "else": ref("event.ticket_id")}}}, name="key")
add("read-model/projection-value-added", {ROWS + "fields.reason": OPTIONAL, **FILLED}, also=["read-model/optional-field-added"])
add("read-model/projection-value-changed", {ROWS + "projections.1.set.is_closed": {"bool": False}}, also=[OUTCOME])
add("query/added", {"queries.CountTickets": {"read_model": "TicketList"}})
add("query/removed", {"queries.ListTickets": GONE})
add("query/read-model-changed", {"queries.ListTickets.read_model": "OpenList"}, old=TWIN)
add("query/filter-changed", {"queries.ListTickets.where": ref("row.is_closed")})
add("rule/rewritten", {"queries.ListTickets.where": {"eq": [ref("row.is_closed"), {"bool": False}]}}, name="where")

# Automations.
POLICY = "policies.CloseTicketOnRequest"
SECOND = {"policies.CloseTicketAgain": BASE["policies"]["CloseTicketOnRequest"], "slices.close-again": {**BASE["slices"]["close-ticket-on-request"], "policy": "CloseTicketAgain"}}
add("policy/added", SECOND, also=["slice/changed"])
add("policy/removed", {key: GONE for key in SECOND}, old=SECOND, also=["slice/changed"])
add("policy/rewired", {POLICY: {"event": "TicketClosed", "issues": "CloseTicket", "with": {"ticket_id": ref("event.ticket_id"), "closed_on": ref("event.closed_on")}}},
    also=["policy/condition-changed", "policy/value-changed", OUTCOME])
add("policy/rewired", {POLICY + ".issues": "ShutTicket"}, old={"commands.ShutTicket": BASE["commands"]["CloseTicket"],
    "slices.shut-ticket": {**BASE["slices"]["close-ticket"], "command": "ShutTicket"}}, also=[OUTCOME], name="issues")
LOOKUP = {POLICY + ".reads": {"read_model": "TicketList", "key": ref("event.ticket_id")}}
add("policy/lookup-changed", LOOKUP)
add("policy/lookup-changed", {POLICY + ".reads.key": ref("event.note.note_id")}, old=LOOKUP, also=[OUTCOME], name="key")
add("policy/lookup-changed", {POLICY + ".reads.read_model": "OpenList"}, old={**TWIN, **LOOKUP}, name="read-model")
add("policy/condition-changed", {POLICY + ".when.eq.1.text": "close it"}, also=[OUTCOME])
add("policy/value-added", {CLOSE + ".fields.reason": OPTIONAL, POLICY + ".with.reason": {"text": "asked"}}, also=["command/optional-field-added"])
add("policy/value-changed", {POLICY + ".with.closed_on": {"date": "2026-01-01"}}, also=[OUTCOME])
add("external/added", {"externals.Fax": BASE["externals"]["Mail"]})
add("external/removed", {"externals.Fax": GONE}, old={"externals.Fax": BASE["externals"]["Mail"]})
FAXED = {"translations.FileFax": BASE["translations"]["FileMailAsNote"], "slices.file-fax": {**BASE["slices"]["file-mail-as-note"], "translation": "FileFax"}}
add("translation/added", FAXED, also=["slice/changed"])
add("translation/removed", {key: GONE for key in FAXED}, old=FAXED, also=["slice/changed"])
add("translation/rewired", {"translations.FileMailAsNote.from": "Fax"}, old={"externals.Fax": BASE["externals"]["Mail"]}, also=[OUTCOME])
add("translation/rewired", {"translations.FileMailAsNote.issues": "JotNote"}, old={"commands.JotNote": BASE["commands"]["AddNote"],
    "slices.jot-note": {**BASE["slices"]["add-note"], "command": "JotNote"}}, also=[OUTCOME], name="issues")
add("translation/value-added", {NOTE + ".fields.via": OPTIONAL, "translations.FileMailAsNote.with.via": {"text": "mail"}}, also=["command/optional-field-added"])
add("translation/value-changed", {"translations.FileMailAsNote.with.added_on": {"date": "2026-01-01"}}, also=[OUTCOME])

# Cases.
add("slice/changed", {"slices.open-ticket.cases.0.name": "a-ticket-opens"})
add("old-case/now-accepted", {NOTE + ".requires.0": GONE, "slices.add-note.cases.1": GONE}, also=["command/precondition-removed", "slice/changed"])
add("old-case/outcome-changed", {POLICY + ".when.eq.1.text": "close it", "slices.close-ticket-on-request.cases.0.when.with.note.body": "close it"},
    also=["policy/condition-changed", "slice/changed"])
add("old-case/not-comparable", {"externals.Mail.fields.reason": TEXT, "slices.file-mail-as-note.cases.0.when.reason": "asked"}, also=["external/required-field-added", "slice/changed"])

# Rules that come from files, versions and folders rather than from one edit. test_change_files.py and test_change_rules.py show them.
ELSEWHERE = {"context/added", "context/removed", "context/empty-removed", "context/moved", "context/duplicated", "context/unclassified", "base/invalid", "head/invalid",
             "language/minor-changed", "language/major-changed"}
