#!/usr/bin/env bash
# merge-queue-audit.sh — pure decision helpers for the merge-queue compliance
# checks in scripts/compliance-audit.sh (merge-queue ADR §7,
# docs/initiatives/merge-queue-adr.md, #1836). Sourced, never executed.
#
# Every function takes JSON in and prints a result; none calls the API, so the
# audit does the reads and these decide. Tested by
# test/scripts/compliance-audit/merge-queue-helpers.bats.
#
#   mq_branch_facts <rules_json>
#       <rules_json> is GET repos/{o}/{r}/rules/branches/{branch} (a flat array).
#       Prints {queue, queue_rules, strict, contexts}:
#         queue        true when a merge_queue rule applies (the audit's queue
#                      detection; classic-protection queues are not sanctioned)
#         queue_rules  [{ruleset_id, parameters}] per live merge_queue rule
#         strict       "true" when any required_status_checks rule is strict (the
#                      most restrictive wins), "false" when none is, "none" when
#                      no required_status_checks rule applies
#         contexts     the required contexts, unique and sorted
#         app_pinned   [{context, integration_id}] for each requirement pinned
#                      to an app other than GitHub Actions (15368): no workflow
#                      job can satisfy it, so it is never matched to one
#       Fails (non-zero) when the input is not an array.
#
#   mq_repo_targeted <ruleset_json> <repo>
#       0 when the ruleset's conditions.repository_name include matches <repo>
#       (fnmatch: `*`, `?`, and `~ALL`) and no exclude does; 1 when it does not;
#       2 when the ruleset has no repository_name condition (undecidable here).
#
#   mq_workflow_facts <workflow_json> <default_branch>
#       <workflow_json> is one workflow file as JSON (yq -o=json). Prints
#       {merge_group, push_on_queue, jobs}:
#         merge_group    the top-level on: carries merge_group and its
#                        branches / branches-ignore filters (if any) let it run
#                        for groups targeting <default_branch>
#         push_on_queue  a push trigger fires on the queue's
#                        gh-readonly-queue/<default>/pr-* branches: no branch or
#                        tag filter, a branches list a queue ref matches (last
#                        match wins, `!` negates), or a branches-ignore that
#                        does not ignore it
#         jobs           [{name, reusable}] with name = `name:` or the job id,
#                        reusable = the job is a `uses:` caller
#
#   mq_contexts_no_merge_group <contexts_json> <workflows_json>
#       <workflows_json> is [{file, facts}] (facts from mq_workflow_facts).
#       Prints one TSV line per context that no merge_group workflow provides:
#       <context>\t<comma-joined provider files>\t<expression-named files>: the
#       provider files are empty when no workflow provides the context at all,
#       and then the third column lists the files with a job named only by an
#       expression (unmatchable, so possibly the real provider). A job provides a context equal to
#       its name, its name plus " (<matrix values>)", or, for a reusable caller,
#       its name plus " / <inner job>" (optionally with the matrix values
#       before the slash). With `inner` resolved (mq_resolve_inner_jobs), the
#       inner job must be one of the called workflow's jobs, with its own
#       matrix suffix or nested " / <job>" where it has one. A `${{ }}`
#       expression in a job name
#       matches any text; a name with no literal text before its first
#       expression provides nothing, so it can never pass a check silently.

# shellcheck disable=SC2016  # jq program text throughout

# Sample queue branches: GitHub names them gh-readonly-queue/<base>/pr-<n>-<sha>.
# A push filter fires on the queue when it admits ANY of them, so a negation
# that excludes one PR number or SHA does not hide the rest. The samples vary
# the PR number's digits and length and the SHA's characters.
MQ_QUEUE_REF_SAMPLE_SUFFIXES='["pr-1-0123456789abcdef0123456789abcdef01234567","pr-23-fedcba9876543210fedcba9876543210fedcba98","pr-4567-89abcdef0123456789abcdef0123456789abcdef","pr-890123-a1b2c3d4e5f60718293a4b5c6d7e8f9000112233"]'
# The GitHub Actions app: the only app whose check runs a workflow job posts.
MQ_ACTIONS_APP_ID=15368

mq_branch_facts() {
  jq -ce --argjson actions "$MQ_ACTIONS_APP_ID" '
    if type != "array" then error("not an array") else . end
    | [ .[] | select(.type == "required_status_checks") ] as $rsc
    | {
        queue: any(.[]; .type == "merge_queue"),
        queue_rules: [ .[] | select(.type == "merge_queue")
                       | {ruleset_id: (.ruleset_id // null), parameters: (.parameters // {})} ],
        strict: (if ($rsc | length) == 0 then "none"
                 elif any($rsc[]; .parameters.strict_required_status_checks_policy == true) then "true"
                 else "false" end),
        contexts: ([ $rsc[] | .parameters.required_status_checks[]? | .context // empty ] | unique),
        app_pinned: ([ $rsc[] | .parameters.required_status_checks[]?
                       | select(.context != null and .integration_id != null
                                and .integration_id != $actions)
                       | {context, integration_id} ] | unique)
      }' <<< "$1" 2>/dev/null
}

mq_repo_targeted() {
  local rs="$1" repo="$2" verdict
  verdict=$(jq -r --arg r "$repo" '
    def re: gsub("(?<c>[.+^$(){}|\\[\\]\\\\])"; "\\\(.c)") | gsub("\\*"; ".*") | gsub("\\?"; ".")
            | "^" + . + "$";
    # Repository names are case-insensitive on GitHub.
    def m($r): . as $p | ($p == "~ALL") or ($r | test($p | re; "i"));
    (.conditions.repository_name // null) as $c
    | if $c == null then "undecidable"
      elif ((($c.include // []) | any(m($r))) and ((($c.exclude // []) | any(m($r))) | not)) then "yes"
      else "no" end' <<< "$rs" 2>/dev/null) || return 2
  case "$verdict" in
    yes) return 0 ;;
    no) return 1 ;;
    *) return 2 ;;
  esac
}

mq_workflow_facts() {
  local wf="$1" db="${2:-main}"
  jq -c --arg db "$db" --argjson qs "$MQ_QUEUE_REF_SAMPLE_SUFFIXES" '
    # GitHub filter patterns: `**` crosses `/`, `*` does not; `?` and `+` act on
    # the preceding character and `[...]` is a class, as in a regex, so they
    # pass through; `\\` escapes the next character (taken literally);
    # everything else is literal. An escaped character is parked as
    # \u0002<codepoint>\u0003 until the operators are translated.
    def lit: if test("[.+*?^$(){}|\\[\\]\\\\/-]") then "\\" + . else . end;
    def fre: gsub("\\\\(?<c>.)"; "\u0002\(.c | explode[0])\u0003")
             | gsub("(?<c>[.^$(){}|\\\\])"; "\\\(.c)")
             | gsub("\\*\\*"; "\u0001") | gsub("\\*"; "[^/]*") | gsub("\u0001"; ".*")
             | gsub("\u0002(?<n>[0-9]+)\u0003"; ([.n | tonumber] | implode | lit))
             | "^" + . + "$";
    def listed: if type == "array" then . elif type == "string" then [.] else [] end;
    # branches: evaluated in order, the last matching pattern wins (`!` negates).
    def branches_fire($ref; $pats):
      reduce ($pats | listed)[] as $p (false;
        if ($p | startswith("!")) then (if ($ref | test($p[1:] | fre)) then false else . end)
        elif ($ref | test($p | fre)) then true else . end);
    def ignored($ref; $pats): ($pats | listed) | any(. as $i | $ref | test($i | fre));
    def triggers:
      (.on // {}) | if type == "string" then {(.): null}
                    elif type == "array" then (map({(tostring): null}) | add // {})
                    elif type == "object" then . else {} end;
    ($qs | map("gh-readonly-queue/\($db)/\(.)")) as $qrefs
    | triggers as $t
    | ($t | has("push")) as $has_push
    | ($t.push // {} | if type == "object" then . else {} end) as $p
    | ($t.merge_group // {} | if type == "object" then . else {} end) as $g
    | {
        # merge_group branch filters are evaluated against the name of the
        # target branch, and a workflow with both branches and
        # branches-ignore for one event is invalid (docs.github.com, Actions
        # workflow syntax, on.merge_group.<branches|branches-ignore>). A
        # `types` list without checks_requested (the only merge_group activity
        # type) never runs for a queue entry.
        merge_group: (
          if ($t | has("merge_group") | not) then false
          elif ($g | has("types")) and (($g.types | listed | index("checks_requested")) == null) then false
          elif ($g | has("branches")) and ($g | has("branches-ignore")) then false
          elif ($g | has("branches")) then branches_fire($db; $g.branches)
          elif ($g | has("branches-ignore")) then (ignored($db; $g["branches-ignore"]) | not)
          else true end),
        push_on_queue: (
          if ($has_push | not) then false
          elif ($p | has("branches")) then any($qrefs[]; branches_fire(.; $p.branches))
          elif ($p | has("branches-ignore")) then any($qrefs[]; ignored(.; $p["branches-ignore"]) | not)
          elif ($p | has("tags")) or ($p | has("tags-ignore")) then false
          else true end),
        jobs: [ (.jobs // {}) | to_entries[]
                | {name: ((.value.name // .key) | tostring), reusable: (.value.uses != null),
                    uses: (.value.uses // null),
                    matrix: ((.value.strategy | if type == "object" then .matrix else null end) != null)} ]
      }' <<< "$wf" 2>/dev/null
}

mq_contexts_no_merge_group() {
  jq -rn --argjson ctx "$1" --argjson wfs "$2" '
    def esc: gsub("(?<c>[.+*?^$(){}|\\[\\]\\\\])"; "\\\(.c)");
    # The job name as a regex: literal text, each ${{ }} expression as `.*`.
    # null when the name has no literal text before its first expression.
    def name_re:
      if test("^\\s*\\$\\{\\{") then null
      else [ splits("\\$\\{\\{.*?\\}\\}") | esc ] | join(".*") end;
    # One resolved inner job of a called workflow as a regex: {name, matrix},
    # or a bare name (no metadata: possibly a matrix job). A matrix job may
    # add " (<values>)". A name led by an expression is null: it provides
    # nothing (as at the top level, never a silent pass) and its file is named
    # in the third column. Never a deeper level: mq_resolve_inner_jobs leaves
    # a caller of a nested reusable unresolved.
    def inner_re:
      (if type == "object" then . else {name: tostring, matrix: true} end) as $j
      | ($j.name | tostring | name_re) as $i
      | if $i == null then null
        else $i + (if ($j.matrix // false) then "( \\(.*\\))?" else "" end) end;
    def provides($c):
      (.reusable // false) as $r
      | (.name | name_re) as $n
      | if $n == null then false
        else ((if has("matrix") then .matrix else true end) as $m
              # A " (values)" suffix only exists on a matrix job; facts without
              # matrix metadata are treated as possibly-matrix.
              | (if $m then "( \\(.*\\))?" else "" end) as $sfx
              # A reusable caller reports only nested "<caller> / <inner job>"
              # contexts, never a bare caller check, so it needs the suffix.
              # When the job names of the called workflow are resolved (`inner`), the
              # suffix must be one of them; otherwise any suffix is accepted.
              | (if $r then
                   (if (.inner | type) == "array"
                    then ([ .inner[] | inner_re | select(. != null) ]
                          | any(. as $i | $c | test("^" + $n + $sfx + " / " + $i + "$")))
                    else ($c | test("^" + $n + $sfx + " / .+$")) end)
                 else ($c | test("^" + $n + $sfx + "$")) end))
        end;
    $ctx[] as $c
    | [ $wfs[] | select(any(.facts.jobs[]?; provides($c))) ] as $prov
    | select(any($prov[]; .facts.merge_group) | not)
    | [ $wfs[] | select(any(.facts.jobs[]?; ((.name | name_re) == null)
                                 or any(.inner[]?; inner_re == null))) | .file ] as $expr
    | [ $c, ([ $prov[].file ] | join(",")), (if ($prov | length) == 0 then $expr | join(",") else "" end) ]
    | @tsv'
}

# mq_contexts_via_unresolved <contexts_json> <entry_json>
#   <entry_json> is [{file, facts}] after mq_resolve_inner_jobs. Prints, one per
#   line (sorted, unique), each context that a reusable caller left unresolved
#   (no `inner`) could provide: "<caller>[ (<values>)] / ...". Such a caller
#   accepts any inner name, so these contexts must fail closed; a caller no
#   required context runs through cannot affect a verdict.
mq_contexts_via_unresolved() {
  jq -rn --argjson ctx "$1" --argjson e "$2" '
    def esc: gsub("(?<c>[.+*?^$(){}|\\[\\]\\\\])"; "\\\(.c)");
    def name_re:
      if test("^\\s*\\$\\{\\{") then null
      else [ splits("\\$\\{\\{.*?\\}\\}") | esc ] | join(".*") end;
    [ $e[].facts.jobs[]? | select((.reusable // false) and (has("inner") | not))
      | (.name | tostring | name_re) as $n | select($n != null)
      | "^" + $n + (if (if has("matrix") then .matrix else true end) then "( \\(.*\\))?" else "" end) + " / " ] as $pre
    | [ $ctx[] | select(. as $c | any($pre[]; . as $p | $c | test($p))) ] | unique | .[]'
}
