#!/usr/bin/env python3
"""Validate models written in the domain model language.

Usage:
    validate-domain-model.py [--format text|json] PATH [PATH ...]
    validate-domain-model.py --list-rules

PATH is one model: a single .yaml file, or a directory that holds one context
document and, under slices/, its slice documents.

Exit codes:
    0  every model is valid
    1  a model is invalid (every problem is printed with file, line, rule id)
    2  usage error, or a path that cannot be read

Language reference: standards/domain-model-language.md
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

try:
    from domain_model.cli import main
except ImportError as error:  # jsonschema or PyYAML is missing
    sys.stderr.write("error: %s. Install with: pip install -r scripts/domain-model-requirements.txt\n" % error)
    sys.exit(2)

if __name__ == "__main__":
    sys.exit(main())
