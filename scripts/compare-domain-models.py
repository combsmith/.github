#!/usr/bin/env python3
"""Compare domain models with a base commit: label every change, and check that the version of the model rose far enough.

Usage:
    compare-domain-models.py --base REV [--head REV] PATH [PATH ...]
    compare-domain-models.py --list-rules

PATH is a folder that holds models, or one model. Without --head the working tree is compared. Without PATH the
folder a product repo keeps its models in is compared, and may be absent.

Exit codes:
    0   the version of every model fits its changes (or --blocking=false)
    1   a version does not fit, or a change is one that no version settles
    2   usage error, or a commit or a file that cannot be read; no verdict
    70  a fault in this script; the traceback is printed and no verdict is given

Rules and limits: standards/domain-model-changes.md
"""

import os
import sys
import traceback

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

try:
    from domain_model_changes.cli import main
except ImportError as error:  # jsonschema or PyYAML is missing
    sys.stderr.write("error: %s. Install with: pip install -r scripts/domain-model-requirements.txt\n" % error)
    sys.exit(2)


def run() -> int:
    try:
        return main()
    except Exception:  # a bug here must never look like a verdict (exit 0 or 1)
        traceback.print_exc()
        sys.stderr.write("error: the comparison failed; this is a fault in the script, not a verdict on the model\n")
        return 70


if __name__ == "__main__":
    sys.exit(run())
