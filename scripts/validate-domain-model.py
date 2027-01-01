#!/usr/bin/env python3
"""Validate models written in the domain model language.

Usage:
    validate-domain-model.py [--format text|json] PATH [PATH ...]
    validate-domain-model.py --list-rules

PATH is one model: a single .yaml file, or a directory that holds one context
document and, under slices/, its slice documents.

Exit codes:
    0   every model is valid
    1   a model is invalid (every problem is printed with file, line, rule id)
    2   usage error, or a path that cannot be read
    70  a fault in the validator itself; the traceback is printed and no verdict is given

Language reference: standards/domain-model-language.md
"""

import os
import sys
import traceback

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

try:
    from domain_model.cli import main
except ImportError as error:  # jsonschema or PyYAML is missing
    sys.stderr.write("error: %s. Install with: pip install -r scripts/domain-model-requirements.txt\n" % error)
    sys.exit(2)


def run() -> int:
    try:
        return main()
    except Exception:  # a bug here must never look like the verdict "invalid" (exit 1)
        traceback.print_exc()
        sys.stderr.write("error: the validator failed; this is a fault in the validator, not a verdict on the model\n")
        return 70


if __name__ == "__main__":
    sys.exit(run())
