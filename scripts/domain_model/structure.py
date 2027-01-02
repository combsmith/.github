"""Layer 1: structure, checked with the JSON Schema of the language version."""

from __future__ import annotations

import json
import re
from pathlib import Path as FilePath
from typing import Dict

from jsonschema import Draft202012Validator

from .findings import Report, Src

SUPPORTED = ("1.0",)
_SCHEMA_DIR = FilePath(__file__).resolve().parent.parent.parent / "standards" / "domain-model"
# `version` and `language` are easily taken for one another, so a problem with the first says which is which.
_MODEL_VERSION = "'version' is the version of this model: MAJOR.MINOR.PATCH, plain numbers with MAJOR at least 1, such as \"1.0.0\"; 'language' is the version of the language"
_QUOTED = re.compile(r"'([^']+)'")
_KIND = {
    "required": "schema/missing-field",
    "dependentRequired": "schema/missing-field",
    "additionalProperties": "schema/unknown-field",
    "unevaluatedProperties": "schema/unknown-field",
    "type": "schema/type",
}
_validators: Dict[str, Draft202012Validator] = {}


def schema_path(major: str) -> FilePath:
    return _SCHEMA_DIR / ("v" + major) / "domain-model.schema.json"


def _validator(major: str) -> Draft202012Validator:
    if major not in _validators:
        with open(schema_path(major), encoding="utf-8") as handle:
            schema = json.load(handle)
        Draft202012Validator.check_schema(schema)
        _validators[major] = Draft202012Validator(schema)
    return _validators[major]


def _exactly_one(error):
    options = error.validator_value
    if all(isinstance(o, dict) and list(o) == ["required"] and len(o["required"]) == 1 for o in options):
        return "exactly one of these fields is needed: " + ", ".join(o["required"][0] for o in options)
    return None


def _describe(error):
    """Turn one jsonschema error into (rule id, extra path keys, message)."""
    keyword = error.validator
    if error.schema is False:
        return "schema/unknown-field", (), "this field is not allowed here"
    if error.schema.get("$comment") == "model version":
        return _KIND.get(keyword, "schema/value"), (), _MODEL_VERSION
    if keyword == "required" and "'version'" in error.message:
        return _KIND[keyword], (), "%s. %s" % (error.message, _MODEL_VERSION)
    if "propertyNames" in error.absolute_schema_path:
        message = "'%s' is not a valid name here; it must match %s" % (error.instance, error.validator_value)
        return "schema/name", (error.instance,), message
    if keyword == "type" and error.schema.get("$comment") == "expression":
        return "schema/type", (), "a rule is written as one operator with its operands, never as text or a bare value"
    if keyword in ("additionalProperties", "unevaluatedProperties"):
        names = sorted(n for n in _QUOTED.findall(error.message) if n in error.instance)
        return _KIND[keyword], tuple(names[:1]), "unknown field: " + ", ".join(names)
    if keyword == "oneOf":
        message = _exactly_one(error)
        if message:
            return "schema/value", (), message
    if keyword == "not" and len(error.validator_value.get("required", [])) == 1:
        return "schema/value", (), "this field cannot be used here: " + error.validator_value["required"][0]
    if keyword == "not" and "required" in error.validator_value:
        return "schema/value", (), "these fields cannot be used together: " + ", ".join(error.validator_value["required"])
    if keyword in ("minProperties", "maxProperties") and error.schema.get("$comment") == "expression":
        return "schema/value", (), "a rule is one operator with its operands; found %d keys" % len(error.instance)
    return _KIND.get(keyword, "schema/value"), (), error.message


def _below(outer, inner) -> bool:
    """Whether ``inner`` is a problem somewhere inside the object ``outer`` is about."""
    outer_path, inner_path = list(outer.absolute_path), list(inner.absolute_path)
    return len(inner_path) > len(outer_path) and inner_path[:len(outer_path)] == outer_path


def check_language(data, file: str, report: Report) -> bool:
    """Report an unsupported version. Return True when the version is usable."""
    version = data.get("language") if isinstance(data, dict) else None
    if isinstance(version, str) and version not in SUPPORTED:
        report.add(Src(file, ("language",)), "language/unsupported",
                   "language '%s' is not supported; supported: %s" % (version, ", ".join(SUPPORTED)))
        return False
    return True


def check(data, file: str, report: Report) -> bool:
    """Validate one document. Return True when nothing was reported."""
    if not check_language(data, file, report):
        return False
    before = len(report)
    errors = sorted(_validator("1").iter_errors(data), key=lambda e: (list(map(str, e.absolute_path)), e.message))
    for error in errors:
        if error.validator == "unevaluatedProperties" and any(_below(error, other) for other in errors):
            continue  # a problem inside a slice leaves its fields unevaluated; the problem itself is reported
        rule, extra, message = _describe(error)
        report.add(Src(file, tuple(error.absolute_path) + extra), rule, message)
    return len(report) == before
