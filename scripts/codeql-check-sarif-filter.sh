#!/usr/bin/env bash
set -euo pipefail
# scripts/codeql-check-sarif-filter.sh — the acceptance policy for the SARIF
# that scripts/codeql-filter-org-pins.sh wrote, for
# .github/workflows/codeql-reusable.yml (#1689).
#
# Decision logic kept out of the workflow (AGENTS.md, "Decision Logic Lives in
# a Pure, Tested Script"). The policy is a function of two SARIF files and
# touches nothing else: everything outside the results is unchanged, and each
# run's results are its input's minus deletions only, in order, where every
# deleted result is an `actions/unpinned-tag` result naming a `combsmith/` ref
# on an ADR-0002 channel tag (`<name>/v<MAJOR>-<tier>`). It lives apart from the
# filter so a faulty filter cannot hide a result.
#
# Usage: codeql-check-sarif-filter.sh IN.sarif OUT.sarif
# Exit 0 when OUT is acceptable, 1 when it is not, 2 on a usage error.
# `source` it to call codeql_sarif_filter_acceptable IN OUT directly.

# codeql_sarif_filter_acceptable IN OUT — status 0 when OUT is an acceptable
# filtering of IN.
codeql_sarif_filter_acceptable() {
  local in="$1" out="$2"
  jq -e --slurpfile out "$out" '
    def rule: .ruleId // .rule.id // "";
    def org_channel_ref: (.message.text // "")
      | test("(\\]\\([0-9]+\\) uses|\u0027 uses reusable workflow) \u0027combsmith/[^\u0027\\s]+\u0027"
          + " with ref \u0027[a-z0-9][a-z0-9._-]*/v[0-9]+-[a-z][a-z0-9]*\u0027, not a pinned commit hash$"; "i");
    # The results this run lost, when the output keeps the rest in
    # order (deletions only); null when it does not.
    def removed($now): reduce .[] as $x ({i: 0, rm: []};
        if .i < ($now | length) and $now[.i] == $x then .i += 1 else .rm += [$x] end)
      | if .i == ($now | length) then .rm else null end;
    $out[0] as $o
    | (del(.runs[].results) == ($o | del(.runs[].results)))
      and ([.runs, $o.runs] | transpose | all(
            .[1] as $now
            | (.[0].results // []) | removed($now.results // [])
            | . != null and all(rule == "actions/unpinned-tag" and org_channel_ref)))' "$in" > /dev/null
}

main() {
  if [[ $# -ne 2 ]]; then
    echo "usage: codeql-check-sarif-filter.sh IN.sarif OUT.sarif" >&2
    return 2
  fi
  codeql_sarif_filter_acceptable "$1" "$2"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
