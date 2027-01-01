#!/usr/bin/env bash
# Merge / approval gates for the Dependabot reusables (issues #1399, #1400).
#
# Pure decisions: no network calls, no sleeps. Each gate takes the JSON the
# I/O glue (lib/gh-io.sh) fetched, prints a one-line reason, and returns
#   0  pass   — safe to approve / merge the PR at the verified head SHA
#   1  block  — skip the PR (fail closed); the reason says why
# Malformed or missing input always blocks.
#
# Tested by test/workflows/dependabot/gates.bats.
# Contract: see .github/scripts/dependabot/README.md

# Logins GitHub attributes to genuine Dependabot commits. Dependabot commits are
# authored by dependabot[bot] and committed by GitHub (`web-flow`) with a
# GitHub-verified signature.
DEPENDABOT_LOGIN="dependabot[bot]"

# Org agent jobs that run on every PR but do not test the change. A cancelled or
# failed agent job says nothing about a dependency update, so it does not hold
# the merge. Exact names and prefixes only, and only from GitHub Actions, so a
# similarly named external check still counts. A check the base branch's rules
# require is never exempt.
#   dev-lead / *, pr-auto-review / *  caller jobs of those reusables
#   pr-review / review                the agent-ingress caller job
#   review / review                   the pre-ingress caller job
DEPENDABOT_AGENT_JOB_RE='^(dev-lead / .+|pr-auto-review / .+|pr-review / review|review / review)$'

# dependabot_checks_gate PR_JSON REQUIRED_JSON [EXPECTED_SHA]
#   PR_JSON      GraphQL `pullRequest` object (or the whole `{data:{repository:
#                {pullRequest:…}}}` response) with headRefOid and
#                commits(last:1){nodes{commit{oid statusCheckRollup{contexts{
#                pageInfo{hasNextPage} nodes{CheckRun{databaseId name status
#                conclusion checkSuite{app{slug} workflowRun{event workflow{
#                databaseId}}}} StatusContext{context state}}}}}}}.
#   REQUIRED_JSON  JSON array of the checks the base branch's rules require:
#                {context, integration_id} objects as dependabot_required_contexts
#                prints them, or plain names (no integration_id). `[]` when none.
#   EXPECTED_SHA  optional — block unless the PR head is this commit.
#
#   A check run superseded on the same commit — an earlier run of the same check
#   from the same app, workflow and event, e.g. one cancelled by a concurrency
#   group or replaced by a re-run — is not counted when the newest (highest
#   databaseId) run is unique and succeeded. Otherwise every run of the check
#   counts: runs without a databaseId, or whose app, workflow or event cannot
#   be read, are never collapsed, nor are runs whose newest was skipped,
#   neutral, failing or pending, or shares its databaseId.
#   Agent jobs (DEPENDABOT_AGENT_JOB_RE) are not counted. Passes only when every
#   other check run on the head commit COMPLETED as success, neutral or skipped,
#   every commit status is success, at least one such check was reported, and
#   every required check is present as a check run from the required app: the
#   app the rule's integration_id names, or, when it names none, GitHub Actions
#   or the one app GitHub itself reports that context from (CodeQL from code
#   scanning's github-advanced-security app, id 57789; see
#   DEPENDABOT_DEFAULT_CHECK_APPS).
#   A commit status, or a run from any other app or with an unreadable app,
#   does not count. Anything else — failure, cancelled,
#   timed_out, action_required, stale, startup_failure, pending, missing, or more
#   contexts than one page — blocks.
# Required checks whose rule names no app (integration_id) but which GitHub
# itself reports from a fixed app, not from Actions: context -> {slug, id}.
# CodeQL default setup posts its "CodeQL" check from github-advanced-security
# (app id 57789), so a repo that requires CodeQL without naming the app could
# never pass the Actions-only fallback, and no Dependabot PR merged after
# the #1399 gate shipped on 2026-11-04. Both the slug and the id must match.
DEPENDABOT_DEFAULT_CHECK_APPS='{"CodeQL":{"slug":"github-advanced-security","id":57789}}'

dependabot_checks_gate() {
  local pr_json="$1" required_json="${2:-[]}" expected="${3:-}" out verdict reason

  out=$(jq -r --argjson required "$required_json" --arg expected "$expected" \
      --argjson default_apps "$DEPENDABOT_DEFAULT_CHECK_APPS" \
      --arg agent_re "$DEPENDABOT_AGENT_JOB_RE" '
    (if has("data") then .data.repository.pullRequest else . end) as $pr
    | ($pr.headRefOid // "") as $head
    | ($pr.commits.nodes[0].commit // {}) as $commit
    | ($commit.statusCheckRollup.contexts // null) as $ctx
    | def run_key:
        [(.checkSuite.app.slug? // null), (.checkSuite.workflowRun.workflow.databaseId? // null),
         (.checkSuite.workflowRun.event? // null), (.name // null)];
      def collapsible: .__typename == "CheckRun" and ((.databaseId | type) == "number")
        and (run_key | (.[0] | type) == "string" and .[0] != ""
             and (.[1] | type) == "number"
             and (.[2] | type) == "string" and .[2] != ""
             and (.[3] | type) == "string" and .[3] != "");
      def latest_runs:
        # Older runs of a check are dropped only when the newest run of the
        # same (app, workflow, event, name) is unambiguous and succeeded. A run
        # whose key cannot be read fully, a newest run that was skipped,
        # neutral, failing or pending, or a tie on the newest databaseId keeps
        # every run of the group, so any failure among them still holds.
        ([.[] | select(collapsible)] | group_by(run_key)
         | map((map(.databaseId) | max) as $top
               | [.[] | select(.databaseId == $top)] as $newest
               | if ($newest | length) == 1
                    and (($newest[0].status // "" | ascii_upcase) == "COMPLETED")
                    and (($newest[0].conclusion // "" | ascii_upcase) == "SUCCESS")
                 then $newest else . end)
         | add // []) as $kept
        | [.[] | select(collapsible | not)] + $kept;
      ($ctx.nodes // [] | latest_runs) as $nodes
    | def name_of: if .__typename == "StatusContext" then (.context // "")
                   else (.name // "") end;
      def ok: if .__typename == "CheckRun" then
                ((.status // "" | ascii_upcase) == "COMPLETED")
                and ((.conclusion // "" | ascii_upcase)
                     | IN("SUCCESS", "NEUTRAL", "SKIPPED"))
              elif .__typename == "StatusContext" then
                ((.state // "" | ascii_upcase) == "SUCCESS")
              else false end;
      def outcome: if .__typename == "StatusContext" then (.state // "MISSING")
                   elif ((.status // "" | ascii_upcase) != "COMPLETED") then (.status // "MISSING")
                   else (.conclusion // "MISSING") end | ascii_downcase;
      def agent_job: .__typename == "CheckRun"
        and (.checkSuite.app.slug? // "") == "github-actions"
        and (name_of | test($agent_re))
        and (name_of as $n | [$required[] | if type == "object" then .context else . end] | index($n) | not);
      # A required check counts only as a CheckRun from the app the rule names
      # (integration_id). When it names none: from GitHub Actions, or from the
      # one fixed app GitHub reports that context from ($default_apps; both
      # slug and id must match). A commit status, or a run from any other app
      # or with an unreadable app, with the same name does not satisfy it.
      def satisfies($r):
        .__typename == "CheckRun" and name_of == $r.context
        and (if ($r.integration_id | type) == "number"
             then (.checkSuite.app.databaseId? // null) == $r.integration_id
             else ((.checkSuite.app.slug? // "") == "github-actions")
                  or ($default_apps[$r.context] as $d
                      | $d != null
                        and (.checkSuite.app.slug? // "") == $d.slug
                        and (.checkSuite.app.databaseId? // null) == $d.id) end);
      ([$required[] | if type == "object" then . else {context: ., integration_id: null} end]) as $req
    | ([$req[] | . as $r | select([$nodes[] | satisfies($r)] | any | not) | .context]) as $missing
    | ([$nodes[] | select(agent_job | not)]) as $counted
    | (($nodes | length) - ($counted | length)) as $exempt
    | ([$counted[] | select(ok | not) | "\(name_of) (\(outcome))"]) as $bad
    | if $head == "" then "block\tPR head commit unknown"
      elif ($expected != "" and $head != $expected) then
        "block\thead moved to \($head[0:7]) (expected \($expected[0:7]))"
      elif ($commit.oid // "") != $head then
        "block\tcheck rollup is not for the head commit \($head[0:7])"
      elif $ctx == null or ($counted | length) == 0 then
        "block\tno checks reported on \($head[0:7])"
      elif ($ctx.pageInfo.hasNextPage // false) then
        "block\tmore checks than fit in one page on \($head[0:7]) — cannot verify them all"
      elif ($bad | length) > 0 then
        "block\t\($bad | length) check(s) not successful on \($head[0:7]): \($bad | join(", "))"
      elif ($missing | length) > 0 then
        "block\trequired check(s) not reported by the required app on \($head[0:7]): \($missing | join(", "))"
      else
        "pass\tall \($counted | length) check(s) succeeded on \($head[0:7])\(if $exempt > 0 then " (\($exempt) agent job(s) not counted)" else "" end)"
      end
  ' <<<"$pr_json" 2>/dev/null) || out=""

  verdict="${out%%$'\t'*}"
  reason="${out#*$'\t'}"
  if [[ "$verdict" == "pass" ]]; then
    echo "$reason"
    return 0
  fi
  if [[ "$verdict" == "block" ]]; then
    echo "$reason"
  else
    echo "could not evaluate checks (malformed input)"
  fi
  return 1
}

# dependabot_provenance_gate PR_JSON COMMITS_JSON [TRUSTED_MERGE_LOGIN] [EXPECTED_SHA]
#   PR_JSON      REST `GET /repos/{r}/pulls/{n}` object (head.sha, commits).
#   COMMITS_JSON REST `GET /repos/{r}/pulls/{n}/commits` — a flat array, or the
#                array of pages `gh api --paginate --slurp` produces.
#   TRUSTED_MERGE_LOGIN  login of the merge App (e.g. `my-app[bot]`); merge
#                commits it created through the update-branch API are allowed.
#                Empty — only Dependabot commits are allowed.
#   EXPECTED_SHA optional — block unless the PR head is this commit.
#
#   Passes only when the full commit list was read (its length equals the PR's
#   commit count and contains the head), at least one commit is Dependabot's,
#   and EVERY commit is either
#     - authored by dependabot[bot], committed by web-flow or dependabot[bot],
#       with a GitHub-verified signature; or
#     - a merge commit (2+ parents) authored by TRUSTED_MERGE_LOGIN, committed
#       by web-flow, with a GitHub-verified signature (update-branch).
#   Any other commit — e.g. one pushed to the branch by someone else — blocks.
#
#   Returns 0 pass, 1 block (a verdict about the commits), 2 block (the reads
#   cannot be trusted: no head, no commits, a commit list that does not match
#   the PR — a push between the two reads — or malformed input). Callers must
#   not treat 2 as evidence of a foreign commit.
dependabot_provenance_gate() {
  local pr_json="$1" commits_json="$2" trusted="${3:-}" expected="${4:-}" out verdict reason

  # Both documents go through stdin: a long commit list can exceed the
  # per-argument size limit of --argjson.
  out=$({ printf '%s\n' "$pr_json"; printf '%s\n' "$commits_json"; } | jq -rs \
      --arg trusted "$trusted" --arg expected "$expected" --arg bot "$DEPENDABOT_LOGIN" '
    if length != 2 then error("expected two documents") else . end
    | .[0] as $pr | .[1] as $pages
    | ($pr.head.sha // "") as $head
    | ($pr.commits // -1) as $count
    | ([$pages | if type == "array" then flatten[] else empty end
        | select(type == "object")]) as $commits
    | def verified: (.commit.verification.verified // false) == true;
      def author: (.author.login // "");
      def committer: (.committer.login // "");
      def from_dependabot:
        author == $bot and (committer | IN("web-flow", $bot)) and verified;
      def trusted_merge:
        $trusted != "" and author == $trusted and committer == "web-flow"
        and ((.parents // []) | length) >= 2 and verified;
      ([$commits[] | select((from_dependabot or trusted_merge) | not)
        | "\(.sha // "?" | .[0:7]) (author \(author | if . == "" then "unknown" else . end), committer \(committer | if . == "" then "unknown" else . end)\(if verified then "" else ", unverified" end))"]) as $foreign
    | if $head == "" then "unreadable\tPR head commit unknown"
      elif ($expected != "" and $head != $expected) then
        "block\thead moved to \($head[0:7]) (expected \($expected[0:7]))"
      elif ($commits | length) == 0 then "unreadable\tno commits read"
      elif ($commits | length) != $count then
        "unreadable\tread \($commits | length) of \($count) commits — cannot verify them all"
      elif ([$commits[] | .sha] | index($head)) == null then
        "unreadable\thead \($head[0:7]) not in the commit list"
      elif ($foreign | length) > 0 then
        "block\t\($foreign | length) commit(s) not from Dependabot: \($foreign | join(", "))"
      elif ([$commits[] | select(from_dependabot)] | length) == 0 then
        "block\tno Dependabot commit on the PR"
      else
        "pass\tall \($commits | length) commit(s) from Dependabot\(if $trusted != "" then " or \($trusted) branch updates" else "" end) (head \($head[0:7]))"
      end
  ' 2>/dev/null) || out=""

  verdict="${out%%$'\t'*}"
  reason="${out#*$'\t'}"
  if [[ "$verdict" == "pass" ]]; then
    echo "$reason"
    return 0
  fi
  if [[ "$verdict" == "block" ]]; then
    echo "$reason"
    return 1
  fi
  if [[ "$verdict" == "unreadable" ]]; then
    echo "$reason"
  else
    echo "could not evaluate commit provenance (malformed input)"
  fi
  return 2
}

# dependabot_update_gate HEAD_REF COMMITS_JSON
#   HEAD_REF     the PR's head branch; its segment after `dependabot` names the
#                ecosystem (dependabot/npm_and_yarn/…, or another separator).
#   COMMITS_JSON REST `GET /repos/{r}/pulls/{n}/commits`, flat or paged.
#
#   Which updates automation may approve and merge (dependabot-policy.md):
#     - GitHub Actions: any size;
#     - every other ecosystem: patch and minor only, direct or indirect. A major
#       needs a person, and one major makes a whole grouped PR ineligible.
#   Both reusables use this one rule. It reads the metadata Dependabot writes in
#   its commit message, for every Dependabot commit on the PR. The caller must
#   have checked provenance: a commit message proves nothing by itself.
#
#   Security updates carry no update-type, so the size is then worked out from
#   the "Bumps … from A to B." / "Updates `x` from A to B" lines. A major there
#   wins over a smaller update-type. Anything that cannot be read or compared
#   (no metadata, no old version, digests) is ineligible.
dependabot_update_gate() {
  local ref="${1:-}" commits_json="${2:-}" out verdict reason

  out=$(jq -r --arg ref "$ref" --arg bot "$DEPENDABOT_LOGIN" '
    def unquote: if test("^\".*\"$|^\u0027.*\u0027$") then .[1:-1] else . end;
    def major_of: (capture("^v?(?<m>[0-9]+)([.][0-9A-Za-z.+_-]+)?$") | .m) // null;
    def size:
      (.from | major_of) as $a | (.to | major_of) as $b
      | if $a == null or $b == null or .from == .to then "unknown"
        elif $a == $b then "minor" else "major" end;
    # The metadata block, line by line; any line of another form is an error.
    def dependencies($lines):
      ($lines | indices("---")) as $s | ($lines | indices("...")) as $e
      | if ($s | length) != 1 or ($e | length) != 1 or $s[0] > $e[0]
           or $lines[$s[0] + 1] != "updated-dependencies:"
        then error("no metadata") else . end
      | reduce $lines[$s[0] + 2:$e[0]][] as $line ([];
          (($line | capture("^(?<lead>- |  )(?<key>[a-z-]+):( +(?<value>.*))?$"))
            // error("unreadable metadata")) as $m
          | if $m.lead == "- " then . + [{}]
            elif length == 0 then error("unreadable metadata") else . end
          | .[-1][$m.key] = (($m.value // "") | unquote))
      | if length == 0 or any(.[]; (.["dependency-name"] // "") == "")
        then error("no dependency named") else . end;
    # Prints one reason per dependency (or version line) that is not eligible.
    def problems:
      (.commit.message | gsub("\r"; "") | split("\n")) as $lines
      | dependencies($lines) as $deps
      | [$lines[] | capture("^Updates `(?<name>[^`]+)` from (?<from>\\S+) to (?<to>\\S+)$")] as $updates
      | [$lines[] | capture("^Bumps (?<name>.+) from (?<from>\\S+) to (?<to>\\S+)[.]$")] as $bumps
      | if ($ref | test("^dependabot(?<sep>[^0-9A-Za-z])github_actions\\k<sep>")) then empty
        else
          ($updates + $bumps | .[] | select(size == "major")
            | "major update of \(.name | sub("^\\[(?<n>[^\\]]+)\\].*$"; "\(.n)"))"),
          ($deps[] as $d
            | $d["dependency-name"] as $name | ($d["update-type"] // "") as $type
            | (if ($deps | length) == 1 and ($updates | length) == 0 then $bumps
               else [$updates[] | select(.name == $name)] end) as $versions
            | if $type == "version-update:semver-major" then "major update of \($name)"
              elif ($type | IN("version-update:semver-minor", "version-update:semver-patch")) then empty
              elif $type == ""
                   and ($versions | length) >= ([$deps[] | select(.["dependency-name"] == $name)] | length)
                   and all($versions[]; size == "minor")
                   and (($d["dependency-version"] // "") as $v
                        | $v == "" or any($versions[]; .to == $v)) then empty
              elif any($versions[]; size == "major") then empty # named above
              else "cannot tell the size of the update of \($name)" end)
        end;
    [if type == "array" then flatten[] else error("not a list") end
      | select(.author.login == $bot)] as $commits
    | if ($commits | length) == 0 then "block\tno Dependabot commit to read the update from"
      else ([$commits[] | problems] | unique) as $problems
        | if ($problems | length) > 0
          then "block\t\($problems | join(", ")) — needs a person"
          else "pass\tupdate eligible for automation" end
      end
  ' <<<"$commits_json" 2>/dev/null) || out=""

  verdict="${out%%$'\t'*}"
  reason="${out#*$'\t'}"
  if [[ "$verdict" == "pass" ]]; then
    echo "$reason"
    return 0
  fi
  if [[ "$verdict" == "block" ]]; then
    echo "$reason"
  else
    echo "no readable Dependabot metadata — needs a person"
  fi
  return 1
}

# The label that holds a PR for a person (matched case-insensitively). The
# rebase merger never merges past it; native auto-merge enabled by
# dependabot-automerge is not stopped by this label.
DEPENDABOT_HOLD_LABEL="needs-human-review"

# dependabot_hold_gate PR_JSON
#   PR_JSON  GraphQL `pullRequest` object with reviewDecision,
#            latestOpinionatedReviews{pageInfo{hasNextPage} nodes{state
#            author{login}}} and labels{pageInfo{hasNextPage} nodes{name}}.
#   Blocks while any reviewer's latest review requests changes, or the PR has
#   DEPENDABOT_HOLD_LABEL. The App bypasses the rulesets, so nothing else holds
#   its merge for a review. Any reviewer counts, with write access or not. Blocks
#   too when either list is missing or longer than the page read.
dependabot_hold_gate() {
  local pr_json="${1:-}" out verdict reason

  out=$(jq -r --arg label "$DEPENDABOT_HOLD_LABEL" '
    def nodes_of: if (.pageInfo.hasNextPage == false) and (.nodes | type) == "array"
        and all(.nodes[]; type == "object") then .nodes else error("not fully read") end;
    if has("reviewDecision") then . else error("no review decision") end
    | (.latestOpinionatedReviews | nodes_of) as $reviews
    | (.labels | nodes_of) as $labels
    | [$reviews[] | select(.state == "CHANGES_REQUESTED") | .author.login // "a deleted account"] as $by
    | if ($by | length) > 0 then "block\tchanges requested by \($by | join(", "))"
      elif .reviewDecision == "CHANGES_REQUESTED" then "block\tchanges requested"
      elif any($labels[]; (.name | type) == "string" and (.name | ascii_downcase) == $label) then "block\tlabelled \($label)"
      else "pass\tno hold" end
  ' <<<"$pr_json" 2>/dev/null) || out=""

  verdict="${out%%$'\t'*}"
  reason="${out#*$'\t'}"
  if [[ "$verdict" == "pass" ]]; then
    echo "$reason"
    return 0
  fi
  if [[ "$verdict" == "block" ]]; then
    echo "$reason"
  else
    echo "could not read the reviews or labels"
  fi
  return 1
}

# dependabot_required_contexts RULES_JSON
#   RULES_JSON  REST `GET /repos/{r}/rules/branches/{b}` — a flat array of
#               rules or the array of pages `--paginate --slurp` produces.
#   Prints a JSON array of the unique required checks as {context,
#   integration_id} (null when the rule names no app). Returns 1 (printing
#   nothing) when the input is not an array.
dependabot_required_contexts() {
  local rules_json="$1" out
  out=$(jq -c '
    if type != "array" then error("not an array") else . end
    | [flatten[] | select(type == "object" and .type == "required_status_checks")
       | (.parameters.required_status_checks // [])[]
       | select((.context | type) == "string" and .context != "")
       | {context, integration_id: (if (.integration_id | type) == "number" then .integration_id else null end)}]
      | unique
  ' <<<"$rules_json" 2>/dev/null) || return 1
  [[ -n "$out" ]] || return 1
  echo "$out"
}

# dependabot_squash_body TITLE PR_URL
#   The fixed squash commit body for a Dependabot merge (issue #1572): the
#   package, the from and to versions, and the pull request link. Never the
#   pull request's own body, which carries upstream release notes and commit
#   lists written outside the org; once a repo's squash message is the body
#   (#1568), those would land on main.
#
#   Reads only "bump PACKAGE from OLD to NEW" in TITLE (any case, after an
#   optional conventional prefix, backticks removed), and keeps each token only when it is plain
#   (letters, digits and @ / . _ + : -; the colon for Maven group:artifact). A title that does not parse that way,
#   e.g. a grouped update, gives a generic line. PR_URL is kept only when it is
#   a github.com pull request link. Always prints a body; never fails.
dependabot_squash_body() {
  local LC_ALL=C title="${1:-}" url="${2:-}" tok='[A-Za-z0-9@/._+:-]+' line
  # Docker digests and submodules quote the versions: "from `f6fe8f2` to `7ac9a3b`".
  title="${title//\`/}"
  local re="(^|[[:space:]])[Bb][Uu][Mm][Pp][[:space:]]+(${tok})[[:space:]]+from[[:space:]]+(${tok})[[:space:]]+to[[:space:]]+(${tok})([[:space:]]|$)"
  if [[ "$title" =~ $re ]]; then
    line="Bumps ${BASH_REMATCH[2]} from ${BASH_REMATCH[3]} to ${BASH_REMATCH[4]}."
  else
    line="Dependency update by Dependabot."
  fi
  if [[ "$url" =~ ^https://github\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/pull/[0-9]+$ ]]; then
    printf '%s\n\n%s\n' "$line" "$url"
  else
    printf '%s\n' "$line"
  fi
}

# dependabot_rebase_plan QUEUE QUEUED BEHIND
#   What dependabot-rebase does with one Dependabot PR (merge-queue ADR §4.3).
#   QUEUE   true when the base branch requires a merge queue, false when it
#           does not, anything else when that could not be read.
#   QUEUED  true when the PR is already in the merge queue, else false.
#   BEHIND  commits the head is behind the base (a non-negative integer).
#   Prints one word and returns 0:
#     enqueue  the base requires a queue: never update-branch (the queue tests
#              against the latest base) and never merge directly (the App has
#              no bypass on the queue); enqueue once the merge gate passes
#     queued   already in the queue: nothing to do
#     update   no queue and behind: update the branch (as before)
#     merge    no queue and up to date: merge once the merge gate passes
#     unknown  the queue state or BEHIND is unreadable: skip the PR (fail closed)
dependabot_rebase_plan() {
  local queue="${1:-}" queued="${2:-}" behind="${3:-}"
  if ! [[ "$behind" =~ ^[0-9]+$ ]]; then
    echo unknown
  elif [[ "$queue" == "true" && "$queued" == "true" ]]; then
    echo queued
  elif [[ "$queue" == "true" && "$queued" == "false" ]]; then
    echo enqueue
  elif [[ "$queue" == "false" && "$behind" -gt 0 ]]; then
    echo update
  elif [[ "$queue" == "false" ]]; then
    echo merge
  else
    echo unknown
  fi
}
