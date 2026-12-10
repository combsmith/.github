#!/usr/bin/env bash
# shellcheck shell=bash
# scripts/lib/codeql-gate.sh — the verdict of the org CodeQL gate job
# (.github/workflows/codeql-reusable.yml, job `CodeQL`, #1696).
#
# Pure: no I/O besides a message on stderr. The workflow passes the `needs.*.result`
# facts and exits with this function's status.

# codeql_gate_verdict <detect-result> <analyze-result>
#   Returns 0 only when both jobs ended `success`. Fails closed: `cancelled`,
#   `skipped`, `failure` and anything unrecognised ran no complete scan.
codeql_gate_verdict() {
  local detect="${1:-}" analyze="${2:-}"
  if [[ "$detect" != "success" || "$analyze" != "success" ]]; then
    echo "CodeQL detect result: ${detect}, analyze result: ${analyze} (expected success for both)" >&2
    return 1
  fi
  return 0
}
