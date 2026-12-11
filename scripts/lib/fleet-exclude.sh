# shellcheck shell=bash
# scripts/lib/fleet-exclude.sh — repos left out of the fleet rulesets
#
# These repos are hand-managed: the fleet rulesets (pr-quality, code-quality) do
# not apply to them, because a code-quality required check would never report
# there and would block every merge. They keep their existing rulesets. Each org
# ruleset's `exclude` list in standards/rulesets/ names the same repos
# (docs/initiatives/org-rulesets-adr.md §5.2).
#
#   software-factory, software-factory-canary: no dependency-audit workflow
#     (`dependency-audit / Audit gate`).
#   software-factory-control-room: no sonarcloud.yml (`SonarCloud`); it is a
#     derived public history repo with no pr-quality/code-quality today (#1668).
#   software-factory-canary-moved: empty repo (no commits, no workflows), so no
#     required check could ever report there (#1668 cutover).
#
# Consumers:
#   scripts/apply-rulesets.sh   — --all skips these repos (an explicit --repo
#                                 still applies to them).
#   scripts/compliance-audit.sh — check_rulesets skips them, so it does not
#                                 report fleet-ruleset findings no one can act
#                                 on (#1703).
#
# One list, so the applier and the audit cannot disagree about a repo.
#
# This library is `set -euo pipefail`-safe and does not call `set` itself. It
# may be sourced more than once in one shell (e.g. via apply-rulesets.sh and
# directly); the readonly array is declared only the first time.

# Skip only when it is already our readonly array; an inherited scalar or
# writable variable of the same name is discarded and replaced.
if [[ "$(declare -p FLEET_EXCLUDE 2>/dev/null)" != "declare -ar FLEET_EXCLUDE="* ]]; then
  unset FLEET_EXCLUDE 2>/dev/null || true
  readonly FLEET_EXCLUDE=(software-factory software-factory-canary software-factory-control-room software-factory-canary-moved)
fi

# is_fleet_excluded <repo> — succeed if <repo> (bare name, or owner/repo) is in
# FLEET_EXCLUDE.
is_fleet_excluded() {
  local name excluded
  # GitHub repo names are case-insensitive. FLEET_EXCLUDE is lowercase, so
  # lowercase only the input, once, outside the loop.
  name=$(printf '%s' "${1##*/}" | tr '[:upper:]' '[:lower:]')
  for excluded in "${FLEET_EXCLUDE[@]}"; do
    [[ "$name" == "$excluded" ]] && return 0
  done
  return 1
}
