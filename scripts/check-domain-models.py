#!/usr/bin/env python3
"""Check every domain model of a repository in CI, and report on GitHub Actions.

Usage:
    check-domain-models.py [--path FOLDER] [--blocking true|false]

Run it from the root of the repository to check. .github/workflows/domain-model-reusable.yml
does that for a caller.

Exit codes:
    0   no model is invalid, there are no models, or problems are only reported
    1   a model is invalid and blocking is on
    2   no verdict: a path is missing or cannot be read, or the validator did not run
    70  a fault in this check; the traceback is printed

Language reference: standards/domain-model-language.md
"""

import os
import sys
import traceback

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from domain_model_ci.github_output import annotate, log  # noqa: E402 - needs the path set above


def run() -> int:
    sys.stdout.reconfigure(encoding="utf-8")
    try:
        from domain_model_ci.check import main
    except ImportError as error:  # jsonschema or PyYAML is missing
        annotate("error", "Domain model check", "%s. Install scripts/domain-model-requirements.txt" % error)
        return 2
    try:
        return main()
    except Exception:  # a bug here must never look like a verdict
        for line in traceback.format_exc().splitlines():
            log(line)
        annotate("error", "Domain model check", "a fault in the check itself; the log has the traceback")
        return 70


if __name__ == "__main__":
    sys.exit(run())
