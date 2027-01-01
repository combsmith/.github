"""The model: one context document, its slices, and the resolved types."""

from __future__ import annotations

from typing import Dict, NamedTuple, Optional, Tuple

from .findings import Report, Src

BUILTINS = ("bool", "int", "decimal", "text", "date", "instant", "id")
# Sections whose entries share one namespace of type-like names.
SECTIONS = (
    "enums", "values", "entities", "aggregates", "events", "commands",
    "read_models", "queries", "policies", "externals", "translations",
)
Type = Tuple[object, ...]
BOOL: Type = ("bool",)
INT: Type = ("int",)
DECIMAL: Type = ("decimal",)
TEXT: Type = ("text",)
DATE: Type = ("date",)
INSTANT: Type = ("instant",)
ID: Type = ("id",)
NUMERIC = (INT, DECIMAL)
ORDERED = (INT, DECIMAL, DATE, INSTANT)
# The root under which a rule of a command reads who issues it.
ISSUER = "issuer"


class FieldT(NamedTuple):
    """A declared field: its type and the scalar value type that constrains it."""

    type: Type
    scalar: Optional[str] = None

    @property
    def element(self) -> Type:
        return self.type[1] if self.type[0] in ("list", "optional") else self.type

    @property
    def is_list(self) -> bool:
        return self.type[0] == "list"

    @property
    def is_optional(self) -> bool:
        return self.type[0] == "optional"

    @property
    def required(self) -> bool:
        return self.type[0] not in ("list", "optional")


Fields = Dict[str, FieldT]


def show(kind: Optional[Type]) -> str:
    if kind is None:
        return "unknown"
    if kind[0] in ("list", "optional"):
        return "%s of %s" % (kind[0], show(kind[1])) if kind[0] == "list" else "optional " + show(kind[1])
    return str(kind[1]) if kind[0] in ("enum", "record") else str(kind[0])


def equatable(kind: Type) -> bool:
    return kind[0] not in ("list", "optional", "record")


def _reads(node, root: str) -> bool:
    """Whether a rule refers to the root anywhere inside it."""
    if isinstance(node, dict):
        return any((key == "ref" and isinstance(value, str) and value.split(".")[0] == root) or _reads(value, root) for key, value in node.items())
    return isinstance(node, list) and any(_reads(item, root) for item in node)


class Model:
    def __init__(self, file: str, document: dict, slices: Dict[str, Tuple[dict, Src]], report: Report) -> None:
        self.file = file
        self.document = document
        self.slices = slices
        self.report = report
        # Record types (value types with fields, and entities) by name.
        self.records: Dict[str, Fields] = {}
        self._fields: Dict[Tuple[str, str, str], Fields] = {}
        # Types the checker worked out for nodes the evaluator needs them for.
        self.sum_types: Dict[int, Type] = {}

    def section(self, name: str) -> dict:
        return self.document.get(name, {})

    def src(self, *path: object) -> Src:
        return Src(self.file, tuple(path))

    def enum_members(self, name: str):
        return self.section("enums")[name]["values"]

    def element_type(self, name: str) -> Optional[FieldT]:
        """Resolve a type name to an element type, or None if it is not a type."""
        if name in BUILTINS:
            return FieldT((name,))
        if name in self.section("enums"):
            return FieldT(("enum", name))
        if name in self.section("entities"):
            return FieldT(("record", name))
        value = self.section("values").get(name)
        if value is None:
            return None
        if "base" in value:
            return FieldT((value["base"],), name)
        return FieldT(("record", name))

    def resolve_fields(self, section: str, name: str, key: str) -> Fields:
        """Resolve the field block at document[section][name][key]; report unknown types once."""
        cache_key = (section, name, key)
        if cache_key in self._fields:
            return self._fields[cache_key]
        resolved: Fields = {}
        for field, spec in self.section(section)[name].get(key, {}).items():
            element = self.element_type(spec["type"])
            if element is None:
                self.report.add(self.src(section, name, key, field, "type"), "ref/unresolved",
                                "no type named '%s'" % spec["type"])
                continue
            kind = element.type
            if spec.get("list"):
                kind = ("list", kind)
            elif spec.get("optional"):
                kind = ("optional", kind)
            resolved[field] = FieldT(kind, element.scalar)
        self._fields[cache_key] = resolved
        return resolved

    def fields(self, section: str, name: str) -> Fields:
        key = {"aggregates": "state", "queries": "parameters"}.get(section, "fields")
        return self.resolve_fields(section, name, key)

    def record_section(self, name: str) -> str:
        return "entities" if name in self.section("entities") else "values"

    def record_fields(self, name: str) -> Fields:
        return self.fields(self.record_section(name), name)

    # Who may issue a command.
    def restricted(self, command: str) -> bool:
        """True when not everyone may issue the command."""
        return "anyone" not in self.section("commands")[command]["issued_by"]

    def permits(self, command: str, issuer: dict) -> bool:
        """Whether the issuer of a case, a role, an automation or someone with no role, may issue the command."""
        allowed = self.section("commands")[command]["issued_by"]
        if "anyone" in allowed:
            return True
        if "role" in issuer:
            return issuer["role"] in allowed.get("roles", [])
        return "automation" in issuer and "automation" in allowed

    def issuer_in_scope(self, command: str) -> bool:
        """Whether every rule of the command may read the issuer: only roles may issue it, and a role has an identity."""
        return list(self.section("commands")[command]["issued_by"]) == ["roles"]

    def reads_issuer(self, command: str, role: str) -> bool:
        """Whether a rule of the command that applies to the role reads the issuer.

        Only rules that have the issuer in scope are looked at. Anywhere else the name is free, and a rule may
        bind it with 'as'; where it is in scope nothing can hide it, so a reference to it is the issuer.
        """
        decl = self.section("commands")[command]
        everywhere = self.issuer_in_scope(command)
        rules = [rule["rule"] for rule in decl.get("requires", []) if role in rule.get("for", [role] if everywhere else [])]
        if everywhere:
            rules += [part for emit in decl["emits"] for part in [emit.get("when", {})] + list(emit["with"].values())]
        return any(_reads(rule, ISSUER) for rule in rules)

    def lifecycle_field(self, aggregate: str) -> Optional[str]:
        """The state field a lifecycle owns. None for an aggregate without a lifecycle."""
        return self.section("aggregates")[aggregate].get("lifecycle", {}).get("field")
