#!/usr/bin/env python3
"""Explore a domain model in the browser: see its rules in words, try commands, and change a rule to compare.

Usage:
    explore-domain-model.py [--open] [--port N] PATH

PATH is one model, as for validate-domain-model.py. The page is served on 127.0.0.1 only, until Ctrl+C.
Guide: standards/domain-model-language.md, "Exploring a model"
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

try:
    from domain_model.explorer.server import main
except ImportError as error:  # jsonschema or PyYAML is missing
    sys.stderr.write("error: %s. Install with: pip install -r scripts/domain-model-requirements.txt\n" % error)
    sys.exit(2)

if __name__ == "__main__":
    sys.exit(main())
