#!/usr/bin/env bats
# Unit tests for scripts/apply-rulesets.sh — the codified, file-driven applier that
# replaced the retired detection-based builder (combsmith/.github#580 / #575).

SCRIPT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../../.." && pwd)"
APPLY="$SCRIPT_DIR/scripts/apply-rulesets.sh"
RULESETS_DIR="$SCRIPT_DIR/standards/rulesets"

setup() {
  STUB_BIN="$(mktemp -d)"; export PATH="$STUB_BIN:$PATH"
  CALLS="$STUB_BIN/calls.log"; export CALLS
  READS="$STUB_BIN/reads.log"; export READS
  GH_LOG="$STUB_BIN/gh.log"; export GH_LOG
  # Default-branch rules (GET repos/<r>/rules/branches/<b>): org rulesets 11 and 12
  # enforce there, so an Organization entry with either id in RULESETS_LIST is a
  # ruleset that covers the default branch. No required checks, so none is pruned.
  ORG_RULES='[{"type":"deletion","ruleset_source_type":"Organization","ruleset_id":11},{"type":"required_status_checks","ruleset_source_type":"Organization","ruleset_id":12,"parameters":{"required_status_checks":[]}}]'
  export ORG_RULES
}
teardown() { [ -n "${STUB_BIN:-}" ] && rm -rf "$STUB_BIN"; return 0; }

# gh stub: logs every call's args to $GH_LOG; records writes (POST/PUT/DELETE) to $CALLS (args line then --input body);
# returns $RULESETS_LIST for the rulesets LIST (default [] → create path);
# returns $RULESET_DETAIL for one ruleset by id (default {}; the literal FAIL
# makes that read fail); fails every rulesets call whose args contain
# $RULESETS_FAIL (unset → none fail); returns $REPO_LIST for `repo list`
# (minus isArchived entries under --no-archived); serves the repo's
# .github/required-checks.json from $DECLARED (unset → HTTP 404, i.e. the repo
# declares nothing; the literal FAIL → HTTP 500) and logs that read to $READS.
# The parent-inclusive list (includes_parents=true) also returns $RULESETS_LIST,
# so an entry with source_type Organization is an org ruleset that applies to the
# repo; PARENTS_FAIL makes that read fail.
_stub_gh() {
  cat > "$STUB_BIN/gh" <<EOF
#!/usr/bin/env bash
args="\$*"
echo "\$args" >> "$GH_LOG"
case "\$args" in
  *"--method POST"*|*"--method PUT"*|*"--method DELETE"*)
    prev=""
    for arg in "\$@"; do
      if [ "\$prev" = "--input" ] && [ -n "\${WRITE_FAIL_NAME:-}" ] && jq -e --arg n "\$WRITE_FAIL_NAME" '.name == \$n' "\$arg" >/dev/null 2>&1; then
        echo "gh: Server Error (HTTP 500)" >&2; exit 1
      fi
      prev="\$arg"
    done
    echo "\$args" >> "$CALLS"
    prev=""
    for arg in "\$@"; do
      [ "\$prev" = "--input" ] && { cat "\$arg" >> "$CALLS"; break; }
      prev="\$arg"
    done
    echo '{}' ;;
  *"/contents/.github/required-checks.json"*)
    echo "\$args" >> "$READS"
    [ "\${DECLARED:-}" = "FAIL" ] && { echo "gh: Server Error (HTTP 500)" >&2; exit 1; }
    [ -z "\${DECLARED:-}" ] && { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    printf '%s' "\$DECLARED" ;;
  *"repo list"*"--no-archived"*) jq -c 'map(select(.isArchived != true))' <<< "\${REPO_LIST:-[]}" ;;
  *"repo list"*) printf '%s' "\${REPO_LIST:-}" ;;
  *"\${RULESETS_FAIL:-//none//}"*"rulesets"*)
    echo "failed to fetch rulesets: failed to resolve ruleset ID (HTTP 404)" >&2; exit 1 ;;
  *"/rules/branches/"*) printf '%s' "\${ORG_RULES:-[]}" ;;
  *"rulesets?includes_parents=true"*)
    [ -n "\${PARENTS_FAIL:-}" ] && { echo "gh: Server Error (HTTP 500)" >&2; exit 1; }
    printf '%s' "\${RULESETS_LIST:-[]}" ;;
  *"/rulesets/12"*)
    if [ -n "\${RULESET_DETAIL_12:-}" ]; then printf '%s' "\$RULESET_DETAIL_12"; exit 0; fi ;;&
  *"/rulesets/"*)
    [ "\${RULESET_DETAIL:-}" = "FAIL" ] && { echo "gh: Server Error (HTTP 500)" >&2; exit 1; }
    empty='{}'; printf '%s' "\${RULESET_DETAIL:-\$empty}" ;;
  *"rulesets"*)  printf '%s' "\${RULESETS_LIST:-[]}" ;;
  *) echo '{}' ;;
esac
EOF
  chmod +x "$STUB_BIN/gh"
}

# ── codified source of truth: shape + the anti-divergence guard (#580) ────────
@test "code-quality.json: requires exactly the 5 codified contexts" {
  run jq -r '[.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[].context] | sort | join(",")' "$RULESETS_DIR/code-quality.json"
  [ "$status" -eq 0 ]
  [ "$output" = "CodeQL,SonarCloud,agent-shield / AgentShield,dependency-audit / Audit gate,nosonar-marker-gate / nosonar-marker-gate" ]
}

# The dependency gate is the aggregate `Audit gate` job, not `Detect ecosystems`,
# which passes whatever the scanners find (#1406). It is bound to the GitHub
# Actions app so a status from any other app or token cannot satisfy it.
@test "code-quality.json: requires 'dependency-audit / Audit gate' from GitHub Actions (#1406)" {
  run jq -c '[.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[] | select(.context | startswith("dependency-audit /"))]' "$RULESETS_DIR/code-quality.json"
  [ "$status" -eq 0 ]
  [ "$output" = '[{"context":"dependency-audit / Audit gate","integration_id":15368}]' ]
}

# The NOSONAR gate is produced by the nosonar-marker-gate.yml stub, a GitHub
# Actions job, so it is bound to that app the same way (#1671).
@test "code-quality.json: requires 'nosonar-marker-gate / nosonar-marker-gate' from GitHub Actions (#1671)" {
  run jq -c '[.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[] | select(.context | startswith("nosonar-marker-gate"))]' "$RULESETS_DIR/code-quality.json"
  [ "$status" -eq 0 ]
  [ "$output" = '[{"context":"nosonar-marker-gate / nosonar-marker-gate","integration_id":15368}]' ]
}

# SonarCloud, CodeQL and AgentShield are also posted under the same name by
# GitHub Advanced Security (57789, the code-scanning upload), so an unbound
# context could be satisfied by that run while the workflow gate job fails
# (combsmith/broodly#51 showed `SonarCloud` as FAILURE and SUCCESS at once).
# Each is bound to the GitHub Actions job that is the real gate (#1793).
@test "code-quality.json: requires 'SonarCloud' from GitHub Actions (#1793)" {
  run jq -c '[.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[] | select(.context == "SonarCloud")]' "$RULESETS_DIR/code-quality.json"
  [ "$status" -eq 0 ]
  [ "$output" = '[{"context":"SonarCloud","integration_id":15368}]' ]
}

@test "code-quality.json: requires 'CodeQL' from GitHub Actions (#1793)" {
  run jq -c '[.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[] | select(.context == "CodeQL")]' "$RULESETS_DIR/code-quality.json"
  [ "$status" -eq 0 ]
  [ "$output" = '[{"context":"CodeQL","integration_id":15368}]' ]
}

@test "code-quality.json: requires 'agent-shield / AgentShield' from GitHub Actions (#1793)" {
  run jq -c '[.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[] | select(.context | startswith("agent-shield"))]' "$RULESETS_DIR/code-quality.json"
  [ "$status" -eq 0 ]
  [ "$output" = '[{"context":"agent-shield / AgentShield","integration_id":15368}]' ]
}

@test "code-quality.json + variant: no required context is left unbound (#1793)" {
  local f
  for f in code-quality code-quality-codeql-reusable; do
    run jq -c '[.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[] | select(.integration_id != 15368)]' "$RULESETS_DIR/$f.json"
    [ "$status" -eq 0 ]
    [ "$output" = '[]' ] || { echo "$f: unbound or mis-bound: $output"; return 1; }
  done
}

@test "code-quality.json: does NOT require 'Dev-Lead Agent' (the retired divergence)" {
  run jq -e '[.rules[]?.parameters?.required_status_checks?[]?.context] | any(. // "" | test("Dev-Lead"))' "$RULESETS_DIR/code-quality.json"
  # jq `any` over no match exits 1 (false) — that is the pass condition.
  [ "$status" -ne 0 ]
}

@test "pr-quality.json + code-quality.json carry both bypass actors (OrgAdmin + Integration)" {
  local f
  for f in pr-quality code-quality; do
    run jq -e '[.bypass_actors[].actor_type] | (index("OrganizationAdmin") and index("Integration"))' "$RULESETS_DIR/$f.json"
    [ "$status" -eq 0 ]
  done
}

@test "pr-quality.json: allows squash merges only (allowed_merge_methods == [squash])" {
  # Anti-divergence guard (#771): the pr-quality ruleset enforces squash-only merges.
  # Widening this to include merge/rebase is exactly the drift the compliance audit's
  # check_ruleset_contents() flags. Lock the codified source of truth so it can never
  # silently regress to [merge, rebase, squash].
  run jq -c '.rules[]? | select(.type=="pull_request") | .parameters.allowed_merge_methods' "$RULESETS_DIR/pr-quality.json"
  [ "$status" -eq 0 ]
  [ "$output" = '["squash"]' ]
}

@test "pr-quality.json: requires last-push approval (require_last_push_approval == true)" {
  # Anti-divergence guard (#957): the pr-quality ruleset requires that the last
  # push be re-approved, so a substantive push after approval cannot merge on the
  # stale review (github-settings.md#pr-quality). Flipping this to false is exactly
  # the drift the compliance audit's check_ruleset_contents() flags. Lock the
  # codified source of truth so it can never silently regress to false.
  run jq -r '.rules[]? | select(.type=="pull_request") | .parameters.require_last_push_approval' "$RULESETS_DIR/pr-quality.json"
  [ "$status" -eq 0 ]
  [ "$output" = "true" ]
}

@test "pr-quality.json: dismisses stale reviews on push (dismiss_stale_reviews_on_push == true)" {
  # Anti-divergence guard (#958): the pr-quality ruleset dismisses existing approvals
  # when a new commit is pushed, so a stale review cannot carry a substantive push to
  # merge (github-settings.md#pr-quality). Flipping this to false is exactly the drift
  # the compliance audit's check_ruleset_contents() flags. Lock the codified source of
  # truth so it can never silently regress to false.
  run jq -r '.rules[]? | select(.type=="pull_request") | .parameters.dismiss_stale_reviews_on_push' "$RULESETS_DIR/pr-quality.json"
  [ "$status" -eq 0 ]
  [ "$output" = "true" ]
}

@test "pr-quality.json: omits 'automatic_copilot_code_review_enabled' (Free-plan API rejects it)" {
  # GitHub's rulesets API 422s ("Unexpected parameter") on this pull_request
  # parameter for Free-plan orgs, which blocks apply-rulesets from creating or
  # updating pr-quality fleet-wide. It must stay out of the codified ruleset.
  run jq '.rules[] | select(.type=="pull_request") | .parameters | has("automatic_copilot_code_review_enabled")' "$RULESETS_DIR/pr-quality.json"
  [ "$status" -eq 0 ]
  [ "$output" = "false" ]
}

@test "pr-quality.json: enforces branch deletion and force-push protection (deletion + non_fast_forward)" {
  # Anti-divergence guard: github-settings.md#pr-quality requires Allow force
  # pushes: No (non_fast_forward) and Allow deletions: No (deletion), which
  # OpenSSF Scorecard Branch-Protection also checks on the default branch.
  run jq -r '[.rules[].type] | sort | join(",")' "$RULESETS_DIR/pr-quality.json"
  [ "$status" -eq 0 ]
  [ "$output" = "deletion,non_fast_forward,pull_request" ]
}

@test "release-channel-tags.json: tag ruleset, generic refs/tags/** include, update+deletion only" {
  run jq -er '.target == "tag"
    and (.conditions.ref_name.include == ["refs/tags/**"])
    and ([.rules[].type] | sort == ["deletion","update"])' "$RULESETS_DIR/release-channel-tags.json"
  [ "$status" -eq 0 ]
}

@test "release-channel-tags.json: carries OrgAdmin + both Integration apps (automation 3167543 + release-manager 4193127)" {
  run jq -er '([.bypass_actors[] | select(.actor_type=="Integration") | .actor_id] | sort == [3167543,4193127])
    and ([.bypass_actors[].actor_type] | index("OrganizationAdmin"))' "$RULESETS_DIR/release-channel-tags.json"
  [ "$status" -eq 0 ]
}

# ── repo self-host guard: dependency-audit.yml publishes the codified context ─
# code-quality.json requires `dependency-audit / Audit gate` (asserted
# above). GitHub composes that context as `<caller-job-id> / <reusable-job
# displayName>`, so this repo's OWN dependency-audit.yml must be the thin caller
# stub (job id `dependency-audit` → dependency-audit-reusable.yml, whose
# audit-gate job is displayName "Audit gate"), matching agent-shield.yml's self-host
# pattern. The pre-centralization inline workflow ran a top-level `detect` job
# directly, publishing the bare `Detect ecosystems` context and drifting the
# live ruleset off the codified name (#772).
DEP_AUDIT_WF="$SCRIPT_DIR/.github/workflows/dependency-audit.yml"

@test "dependency-audit.yml: is a caller stub with job 'dependency-audit' using the reusable" {
  run grep -Eq '^  dependency-audit:[[:space:]]*$' "$DEP_AUDIT_WF"
  [ "$status" -eq 0 ]
  run grep -Eq '^[[:space:]]*uses:[[:space:]]*.*dependency-audit-reusable\.yml' "$DEP_AUDIT_WF"
  [ "$status" -eq 0 ]
}

@test "dependency-audit.yml: carries no inline 'detect' job (would publish bare 'Detect ecosystems')" {
  run grep -Eq '^  detect:[[:space:]]*$' "$DEP_AUDIT_WF"
  [ "$status" -eq 1 ]
}

# ── apply behavior: create / update / dry-run ─────────────────────────────────
@test "apply --repo: creates rulesets when absent (POST per file)" {
  _stub_gh
  export RULESETS_LIST='[]'
  run bash "$APPLY" --repo combsmith/acme
  [ "$status" -eq 0 ]
  [[ "$output" == *"done (2 ruleset(s))"* ]]
  [ "$(grep -c 'method POST' "$CALLS")" -eq 2 ]
  ! grep -q 'method PUT' "$CALLS"
}

@test "apply --repo: updates when present (PUT by id)" {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality"},{"id":9,"name":"pr-quality"}]'
  run bash "$APPLY" --repo combsmith/acme
  [ "$status" -eq 0 ]
  grep -q 'method PUT' "$CALLS"
  ! grep -q 'method POST' "$CALLS"
}

@test "apply: --dry-run makes no write calls" {
  _stub_gh
  export RULESETS_LIST='[]'
  run bash "$APPLY" --repo combsmith/acme --dry-run
  [ "$status" -eq 0 ]
  [ ! -f "$CALLS" ]
  [[ "$output" == *"dry-run"* ]]
}

@test "apply --repo: pr-quality POST payload includes dismiss_stale_reviews_on_push=true" {
  # Verifies that apply-rulesets.sh actually sends dismiss_stale_reviews_on_push in
  # the request body — not just that the field exists in the checked-in JSON. If the
  # script ever strips or transforms the payload before sending, this test catches it.
  _stub_gh
  export RULESETS_LIST='[]'
  run bash "$APPLY" --repo combsmith/acme pr-quality
  [ "$status" -eq 0 ]
  jq -e '
    any(.rules[]?;
      .type == "pull_request" and
      .parameters.dismiss_stale_reviews_on_push == true)
  ' < <(tail -n +2 "$CALLS") >/dev/null
}

# ── target resolution: bare name (back-compat) + name filter ──────────────────
@test "apply: a bare <repo-name> resolves to \$ORG/<name>" {
  _stub_gh
  export RULESETS_LIST='[]'
  run bash "$APPLY" acme --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"repo=combsmith/acme"* ]]
}

@test "apply: a name filter applies only that ruleset" {
  _stub_gh
  export RULESETS_LIST='[]'
  run bash "$APPLY" --repo combsmith/acme code-quality --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"code-quality"* ]]
  [[ "$output" != *"pr-quality"* ]]
  [[ "$output" == *"done (1 ruleset(s))"* ]]
}

@test "apply: default set is the fleet allowlist only — release-channel-tags is NOT swept in" {
  _stub_gh
  export RULESETS_LIST='[]'
  run bash "$APPLY" --repo combsmith/acme
  [ "$status" -eq 0 ]
  # code-quality + pr-quality applied; release-channel-tags excluded despite being in the dir.
  [[ "$output" == *"done (2 ruleset(s))"* ]]
  [[ "$output" != *"release-channel-tags"* ]]
}

@test "apply: release-channel-tags applies only when named explicitly" {
  _stub_gh
  export RULESETS_LIST='[]'
  run bash "$APPLY" --repo combsmith/.github release-channel-tags --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"release-channel-tags"* ]]
  [[ "$output" == *"done (1 ruleset(s))"* ]]
}

@test "apply: unknown ruleset name errors" {
  _stub_gh
  run bash "$APPLY" --repo combsmith/acme no-such-ruleset
  [ "$status" -ne 0 ]
  [[ "$output" == *"no ruleset file no-such-ruleset.json"* ]]
}

# ── fleet mode ────────────────────────────────────────────────────────────────
# _repo <name> <isPrivate> <hasIssuesEnabled> [<isArchived>] — one `gh repo list --json` entry.
_repo() { jq -cn --arg n "$1" --argjson p "$2" --argjson i "$3" --argjson a "${4:-false}" '{name: $n, isArchived: $a, isPrivate: $p, hasIssuesEnabled: $i}'; }
_repo_list() { jq -cs . <<< "$(printf '%s\n' "$@")"; }

@test "apply --all: iterates every non-archived org repo" {
  _stub_gh
  export RULESETS_LIST='[]'
  REPO_LIST="$(_repo_list "$(_repo alpha false true)" "$(_repo beta true true)")"; export REPO_LIST
  run bash "$APPLY" --all --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"repo=combsmith/alpha"* ]]
  [[ "$output" == *"repo=combsmith/beta"* ]]
  [[ "$output" == *"across the fleet"* ]]
}

# GHSA temporary private forks (<repo>-ghsa-<id>) answer "failed to resolve
# ruleset ID" on every rulesets read, so applying to them made --all exit 1
# ("N repo(s) failed") even when every real repo succeeded.
@test "apply --all: skips GHSA temporary private forks with a log line and exits 0" {
  _stub_gh
  export RULESETS_LIST='[]' RULESETS_FAIL='-ghsa-'
  REPO_LIST="$(_repo_list \
    "$(_repo TalkTerm false true)" \
    "$(_repo TalkTerm-ghsa-pc5f-cw67-7cmm true false)" \
    "$(_repo .github false true)" \
    "$(_repo .github-ghsa-qpjq-vrh6-8wcg true false)")"; export REPO_LIST
  run bash "$APPLY" --all --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"skip combsmith/TalkTerm-ghsa-pc5f-cw67-7cmm: GHSA temporary private fork"* ]]
  [[ "$output" == *"skip combsmith/.github-ghsa-qpjq-vrh6-8wcg: GHSA temporary private fork"* ]]
  [[ "$output" == *"repo=combsmith/TalkTerm "* ]]
  [[ "$output" == *"repo=combsmith/.github "* ]]
  [[ "$output" != *"repo=combsmith/TalkTerm-ghsa"* ]]
  [[ "$output" != *"repo=combsmith/.github-ghsa"* ]]
  [[ "$output" != *"failed"* ]]
}

# The listing includes archived repos so the parent lookup still finds a parent
# that was archived after the advisory's fork was created.
@test "apply --all: skips a GHSA fork whose parent is archived; never applies to archived repos" {
  _stub_gh
  export RULESETS_LIST='[]' RULESETS_FAIL='-ghsa-'
  REPO_LIST="$(_repo_list \
    "$(_repo alpha false true)" \
    "$(_repo oldapp false true true)" \
    "$(_repo oldapp-ghsa-pc5f-cw67-7cmm true false)")"; export REPO_LIST
  run bash "$APPLY" --all --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"skip combsmith/oldapp-ghsa-pc5f-cw67-7cmm: GHSA temporary private fork"* ]]
  [[ "$output" == *"repo=combsmith/alpha "* ]]
  [[ "$output" != *"repo=combsmith/oldapp"* ]]
}

@test "apply --all: a GHSA-shaped name alone never skips a repo" {
  _stub_gh
  export RULESETS_LIST='[]'
  # public; issues on; no parent repo in the org; 'a'/'b' are not in the GHSA id alphabet
  REPO_LIST="$(_repo_list \
    "$(_repo app false true)" \
    "$(_repo app-ghsa-pc5f-cw67-7cmm false false)" \
    "$(_repo app-ghsa-rw84-v39h-45cp true true)" \
    "$(_repo gone-ghsa-fx78-wx9r-525p true false)" \
    "$(_repo app-ghsa-aaaa-bbbb-aaaa true false)")"; export REPO_LIST
  run bash "$APPLY" --all --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" != *"skip "* ]]
  local r
  for r in app-ghsa-pc5f-cw67-7cmm app-ghsa-rw84-v39h-45cp gone-ghsa-fx78-wx9r-525p app-ghsa-aaaa-bbbb-aaaa; do
    [[ "$output" == *"repo=combsmith/${r} "* ]]
  done
}

@test "apply --all: a real repo failing still fails the run" {
  _stub_gh
  export RULESETS_LIST='[]' RULESETS_FAIL='combsmith/beta/'
  REPO_LIST="$(_repo_list "$(_repo alpha false true)" "$(_repo beta false true)")"; export REPO_LIST
  run bash "$APPLY" --all --dry-run
  [ "$status" -eq 1 ]
  [[ "$output" == *"1 repo(s) failed"* ]]
}

# software-factory and software-factory-canary have no dependency-audit workflow;
# the code-quality ruleset would block every merge there.
@test "apply --all: skips FLEET_EXCLUDE repos with a log line, makes no gh calls for them" {
  _stub_gh
  export RULESETS_LIST='[]' RULESETS_FAIL='software-factory'
  REPO_LIST="$(_repo_list \
    "$(_repo alpha false true)" \
    "$(_repo software-factory false true)" \
    "$(_repo software-factory-canary false true)")"; export REPO_LIST
  run bash "$APPLY" --all
  [ "$status" -eq 0 ]
  [[ "$output" == *"skip combsmith/software-factory: in FLEET_EXCLUDE"* ]]
  [[ "$output" == *"skip combsmith/software-factory-canary: in FLEET_EXCLUDE"* ]]
  [[ "$output" != *"repo=combsmith/software-factory"* ]]
  # Every gh call, reads included (a handled 404 on required-checks.json would
  # not fail the run), so none may target an excluded repo.
  grep -q 'repos/combsmith/alpha/' "$GH_LOG"
  run grep -c 'combsmith/software-factory' "$GH_LOG"
  [ "$output" = "0" ]
}

@test "apply --repo: an explicit --repo still applies to a FLEET_EXCLUDE repo" {
  _stub_gh
  export RULESETS_LIST='[]'
  run bash "$APPLY" --repo combsmith/software-factory --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"repo=combsmith/software-factory "* ]]
}

@test "apply: --all and --repo are mutually exclusive" {
  _stub_gh
  run bash "$APPLY" --all --repo combsmith/acme
  [ "$status" -ne 0 ]
  [[ "$output" == *"mutually exclusive"* ]]
}

@test "apply: a bare token after --all is a ruleset-name filter (unknown → errors)" {
  _stub_gh
  REPO_LIST="$(_repo_list "$(_repo alpha false true)")"; export REPO_LIST
  run bash "$APPLY" --all not-a-ruleset --dry-run
  [ "$status" -ne 0 ]
  [[ "$output" == *"no ruleset file not-a-ruleset.json"* ]]
}

# ── sourced helpers ───────────────────────────────────────────────────────────
@test "ruleset_id_by_name: resolves id from the list" {
  _stub_gh
  export RULESETS_LIST='[{"id":42,"name":"pr-quality"},{"id":7,"name":"code-quality"}]'
  run bash -c "source '$APPLY' && ruleset_id_by_name combsmith/acme code-quality"
  [ "$status" -eq 0 ]; [ "$output" = "7" ]
}

# ── code-scanning merge protection: a floor, never lowered ────────────────────
# code-quality.json's code_scanning rule (standards/github-settings.md
# #code-scanning-merge-protection-all-repositories) is a minimum. A full-replace
# PUT would lower a repo that is stricter (security_alerts_threshold `all`), so
# an update keeps the stricter live value (cs_floor_payload).

# _put_body — the JSON body of the single recorded PUT/POST.
_put_body() { tail -n +2 "$CALLS"; }

# _live_cq <security_alerts_threshold> <alerts_threshold> — a live code-quality ruleset.
_live_cq() {
  jq -c --arg s "$1" --arg a "$2" \
    '.id = 7 | .rules |= map(if .type == "code_scanning"
       then .parameters.code_scanning_tools = [{tool:"CodeQL",security_alerts_threshold:$s,alerts_threshold:$a}]
       else . end)' "$RULESETS_DIR/code-quality.json"
}

@test "code-quality.json: code_scanning rule is CodeQL, medium_or_higher, errors" {
  run jq -c '[.rules[] | select(.type=="code_scanning") | .parameters.code_scanning_tools[]]' "$RULESETS_DIR/code-quality.json"
  [ "$status" -eq 0 ]
  [ "$output" = '[{"tool":"CodeQL","security_alerts_threshold":"medium_or_higher","alerts_threshold":"errors"}]' ]
}

@test "apply --repo: create POSTs the code_scanning rule" {
  _stub_gh
  export RULESETS_LIST='[]'
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  run jq -r '.rules[] | select(.type=="code_scanning") | .parameters.code_scanning_tools[0].security_alerts_threshold' < <(_put_body)
  [ "$output" = "medium_or_higher" ]
}

@test "apply --repo: update keeps a stricter live security threshold (all), never lowers it" {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality"}]'
  RULESET_DETAIL="$(_live_cq all errors)"; export RULESET_DETAIL
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  grep -q 'method PUT' "$CALLS"
  run jq -c '.rules[] | select(.type=="code_scanning") | .parameters.code_scanning_tools[0]' < <(_put_body)
  [ "$output" = '{"tool":"CodeQL","security_alerts_threshold":"all","alerts_threshold":"errors"}' ]
}

@test "apply --repo: update keeps a stricter live alerts threshold (errors_and_warnings)" {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality"}]'
  RULESET_DETAIL="$(_live_cq medium_or_higher errors_and_warnings)"; export RULESET_DETAIL
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  run jq -r '.rules[] | select(.type=="code_scanning") | .parameters.code_scanning_tools[0].alerts_threshold' < <(_put_body)
  [ "$output" = "errors_and_warnings" ]
}

@test "apply --repo: update raises a weaker live threshold (high_or_higher) to the floor" {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality"}]'
  RULESET_DETAIL="$(_live_cq high_or_higher none)"; export RULESET_DETAIL
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  run jq -c '.rules[] | select(.type=="code_scanning") | .parameters.code_scanning_tools[0]' < <(_put_body)
  [ "$output" = '{"tool":"CodeQL","security_alerts_threshold":"medium_or_higher","alerts_threshold":"errors"}' ]
}

@test "apply --repo: update over a live ruleset with no code_scanning rule PUTs the file as is" {
  # "As is" minus the org-only repository targeting (#1667), which repo-level
  # rulesets do not take; repo_payload strips it.
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality"}]'
  export RULESET_DETAIL='{"id":7,"name":"code-quality","rules":[{"type":"required_status_checks","parameters":{}}]}'
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  [ "$(_put_body | jq -cS .)" = "$(jq -cS 'del(.conditions.repository_name)' "$RULESETS_DIR/code-quality.json")" ]
}

@test "apply --repo: an unreadable live ruleset is not updated (nothing stricter is lowered)" {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality"}]' RULESET_DETAIL='FAIL'
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -ne 0 ]
  [[ "$output" == *"not updating it"* ]]
  [ ! -f "$CALLS" ]
}

@test "apply: --dry-run says when it keeps a stricter live threshold, and writes nothing" {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality"}]'
  RULESET_DETAIL="$(_live_cq all errors)"; export RULESET_DETAIL
  run bash "$APPLY" --repo combsmith/acme code-quality --dry-run
  [ "$status" -eq 0 ]
  [ ! -f "$CALLS" ]
  [[ "$output" == *"keeps the live, stricter code_scanning thresholds"* ]]
  [[ "$output" == *'"security_alerts_threshold":"all"'* ]]
}

@test "cs_floor_payload: ignores an unknown live value and another tool's entry" {
  run bash -c "source '$APPLY' && cs_floor_payload '$RULESETS_DIR/code-quality.json' \
    '{\"rules\":[{\"type\":\"code_scanning\",\"parameters\":{\"code_scanning_tools\":[{\"tool\":\"CodeQL\",\"security_alerts_threshold\":\"bogus\",\"alerts_threshold\":\"errors\"},{\"tool\":\"Semgrep\",\"security_alerts_threshold\":\"all\",\"alerts_threshold\":\"all\"}]}}]}' \
    | jq -c '.rules[] | select(.type==\"code_scanning\") | .parameters.code_scanning_tools'"
  [ "$status" -eq 0 ]
  [ "$output" = '[{"tool":"CodeQL","security_alerts_threshold":"medium_or_higher","alerts_threshold":"errors"}]' ]
}

# ── repo-declared required checks (combsmith/.github#1410) ──────────────────
_mut='{"version":1,"required_status_checks":[{"context":"mutation (all)","integration_id":15368}]}'
_contexts() { jq -c '[.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[]]'; }

@test "apply --repo: update merges the repo's declared checks into code-quality" {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality"}]' DECLARED="$_mut"
  RULESET_DETAIL="$(jq -c '.id = 7' "$RULESETS_DIR/code-quality.json")"; export RULESET_DETAIL
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  [ "$(_put_body | _contexts)" = "$(jq -c '[.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[]] + [{"context":"mutation (all)","integration_id":15368}]' "$RULESETS_DIR/code-quality.json")" ]
}

@test "apply --repo: create POSTs code-quality with the declared checks" {
  _stub_gh
  export RULESETS_LIST='[]' DECLARED="$_mut"
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  grep -q 'method POST' "$CALLS"
  _put_body | _contexts | jq -e 'any(.[]; .context == "mutation (all)" and .integration_id == 15368)'
}

@test "apply --repo: a live context the repo does not declare is still converged away" {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality"}]' DECLARED="$_mut"
  RULESET_DETAIL="$(jq -c '.id = 7 | .rules |= map(if .type=="required_status_checks" then .parameters.required_status_checks += [{"context":"stale-check"}] else . end)' "$RULESETS_DIR/code-quality.json")"; export RULESET_DETAIL
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  grep -q 'method PUT' "$CALLS"
  _put_body | _contexts | jq -e 'any(.[]; .context == "mutation (all)")'
  ! _put_body | _contexts | jq -e 'any(.[]; .context == "stale-check")'
}

@test "apply --repo: an unreadable declaration is not applied (declared checks are never dropped)" {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality"}]' DECLARED='FAIL'
  RULESET_DETAIL="$(jq -c '.id = 7' "$RULESETS_DIR/code-quality.json")"; export RULESET_DETAIL
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -ne 0 ]
  [[ "$output" == *"required-checks.json"* ]]
  [ ! -f "$CALLS" ]
}

@test "apply --repo: an invalid declaration is not applied and names the problem" {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality"}]' DECLARED='{"version":1,"required_status_checks":[{"context":"x"}]}'
  RULESET_DETAIL="$(jq -c '.id = 7' "$RULESETS_DIR/code-quality.json")"; export RULESET_DETAIL
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -ne 0 ]
  [[ "$output" == *"integration_id"* ]]
  [ ! -f "$CALLS" ]
}

@test "apply --repo: pr-quality never reads the declaration" {
  _stub_gh
  export RULESETS_LIST='[]' DECLARED="$_mut"
  run bash "$APPLY" --repo combsmith/acme pr-quality
  [ "$status" -eq 0 ]
  [ ! -f "$READS" ]
}

@test "apply: --dry-run names the declared checks it would keep, and writes nothing" {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality"}]' DECLARED="$_mut"
  RULESET_DETAIL="$(jq -c '.id = 7' "$RULESETS_DIR/code-quality.json")"; export RULESET_DETAIL
  run bash "$APPLY" --repo combsmith/acme code-quality --dry-run
  [ "$status" -eq 0 ]
  [ ! -f "$CALLS" ]
  [[ "$output" == *"declared required checks"*"mutation (all)"* ]]
}

# ── org mode: one org ruleset per JSON at /orgs/$ORG/rulesets (#1667) ─────────
# Targeting lives in each JSON's conditions.repository_name, following the
# name patterns in docs/initiatives/org-rulesets-adr.md §6. The repo-level mode
# strips those org-only conditions, so its payloads are unchanged.
_FLEET_TARGET='{"include":["~ALL"],"exclude":["software-factory","software-factory-canary","software-factory-control-room","software-factory-canary-moved","*-ghsa-????-????-????"]}'
_META_TARGET='{"include":[".github",".github-private"],"exclude":[]}'

@test "pr-quality.json + code-quality.json: target the fleet (all repos minus FLEET_EXCLUDE and GHSA forks)" {
  local f
  for f in pr-quality code-quality; do
    run jq -cS '.conditions.repository_name' "$RULESETS_DIR/$f.json"
    [ "$status" -eq 0 ]
    [ "$output" = "$(jq -cS . <<< "$_FLEET_TARGET")" ]
  done
}

@test "fleet targeting excludes exactly the applier's FLEET_EXCLUDE list (plus the GHSA shape)" {
  run bash -c "source '$APPLY' && printf '%s\n' \"\${FLEET_EXCLUDE[@]}\" '*-ghsa-????-????-????' | jq -Rsc 'split(\"\n\") | map(select(length > 0)) | sort'"
  [ "$status" -eq 0 ]
  [ "$output" = "$(jq -c '.conditions.repository_name.exclude | sort' "$RULESETS_DIR/code-quality.json")" ]
}

@test "release-channel-tags.json + duplicate-decl-gate.json: target only the meta-repos" {
  local f
  for f in release-channel-tags duplicate-decl-gate; do
    run jq -cS '.conditions.repository_name' "$RULESETS_DIR/$f.json"
    [ "$status" -eq 0 ]
    [ "$output" = "$(jq -cS . <<< "$_META_TARGET")" ]
  done
}

# The NOSONAR gate is required fleet-wide through code-quality (#1671). The
# targeted ruleset that required it on .github alone is retired, so it must not
# come back as a second source of the same context.
@test "nosonar-marker-gate: required by code-quality, no separate targeted ruleset (#1671)" {
  [ ! -e "$RULESETS_DIR/nosonar-marker-gate.json" ]
  run jq -r '[.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[].context] | map(select(. == "nosonar-marker-gate / nosonar-marker-gate")) | length' "$RULESETS_DIR/code-quality.json"
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "every ruleset JSON carries repository targeting (org mode applies them all)" {
  local f
  for f in "$RULESETS_DIR"/*.json; do
    jq -e '.conditions | has("repository_name") or has("repository_property") or has("repository_id")' "$f" >/dev/null
  done
}

@test "repo_payload: strips the org-only repository conditions, keeps everything else" {
  run bash -c "source '$APPLY' && repo_payload '$RULESETS_DIR/code-quality.json'"
  [ "$status" -eq 0 ]
  [ "$(jq -cS . <<< "$output")" = "$(jq -cS 'del(.conditions.repository_name)' "$RULESETS_DIR/code-quality.json")" ]
}

@test "apply --repo: POST payload carries no repository targeting (repo rulesets take ref_name only)" {
  _stub_gh
  export RULESETS_LIST='[]'
  run bash "$APPLY" --repo combsmith/acme pr-quality
  [ "$status" -eq 0 ]
  _put_body | jq -e '.conditions | (has("repository_name") or has("repository_property") or has("repository_id")) | not'
  [ "$(_put_body | jq -cS .conditions)" = '{"ref_name":{"exclude":[],"include":["~DEFAULT_BRANCH"]}}' ]
}

@test "org_payload: is the file as is, targeting included" {
  run bash -c "source '$APPLY' && org_payload '$RULESETS_DIR/release-channel-tags.json'"
  [ "$status" -eq 0 ]
  [ "$(jq -cS . <<< "$output")" = "$(jq -cS . "$RULESETS_DIR/release-channel-tags.json")" ]
}

@test "org_payload: refuses a ruleset with no repository targeting (never all repos by accident)" {
  local d; d="$(mktemp -d)"
  jq 'del(.conditions.repository_name)' "$RULESETS_DIR/pr-quality.json" > "$d/pr-quality.json"
  run bash -c "source '$APPLY' && org_payload '$d/pr-quality.json'"
  rm -rf "$d"
  [ "$status" -ne 0 ]
  [[ "$output" == *"no repository targeting"* ]]
}

@test "apply --org: creates each absent ruleset with one POST to orgs/<org>/rulesets" {
  _stub_gh
  export RULESETS_LIST='[]'
  # Pinned to an empty CodeQL-reusable list: with one, the variant is a sixth
  # org ruleset (covered by the #1706 tests below). The five: pr-quality,
  # code-quality, release-channel-tags, duplicate-decl-gate, instruction-hygiene (#1736).
  run _apply_listed "" --org
  [ "$status" -eq 0 ]
  [ "$(grep -c 'method POST orgs/combsmith/rulesets' "$CALLS")" -eq 5 ]
  ! grep -q 'method PUT' "$CALLS"
  ! grep -q 'repos/' "$GH_LOG"
  [[ "$output" == *"done (5 org ruleset(s))"* ]]
}

@test "apply --org: POST payload carries the JSON's targeting" {
  _stub_gh
  export RULESETS_LIST='[]'
  run bash "$APPLY" --org duplicate-decl-gate
  [ "$status" -eq 0 ]
  [ "$(_put_body | jq -cS .)" = "$(jq -cS . "$RULESETS_DIR/duplicate-decl-gate.json")" ]
}

@test "apply --org: updates a present org ruleset with a PUT by id" {
  _stub_gh
  export RULESETS_LIST='[{"id":11,"name":"pr-quality","source_type":"Organization"}]'
  RULESET_DETAIL="$(jq -c '.id = 11' "$RULESETS_DIR/pr-quality.json")"; export RULESET_DETAIL
  run bash "$APPLY" --org pr-quality
  [ "$status" -eq 0 ]
  grep -q 'method PUT orgs/combsmith/rulesets/11' "$CALLS"
  ! grep -q 'method POST' "$CALLS"
  [ "$(_put_body | jq -cS .)" = "$(jq -cS . "$RULESETS_DIR/pr-quality.json")" ]
}

@test "apply --org: re-running against an in-sync org ruleset converges to the same payload (idempotent)" {
  _stub_gh
  export RULESETS_LIST='[{"id":11,"name":"pr-quality","source_type":"Organization"}]'
  RULESET_DETAIL="$(jq -c '.id = 11' "$RULESETS_DIR/pr-quality.json")"; export RULESET_DETAIL
  run bash "$APPLY" --org pr-quality
  [ "$status" -eq 0 ]
  local first; first="$(_put_body | jq -cS .)"
  rm -f "$CALLS"
  run bash "$APPLY" --org pr-quality
  [ "$status" -eq 0 ]
  [ "$(_put_body | jq -cS .)" = "$first" ]
  ! grep -q 'method POST' "$CALLS"
}

@test "apply --org: --dry-run makes no writes and prints each ruleset's targeting" {
  _stub_gh
  export RULESETS_LIST='[{"id":11,"name":"pr-quality","source_type":"Organization"}]'
  RULESET_DETAIL="$(jq -c '.id = 11' "$RULESETS_DIR/pr-quality.json")"; export RULESET_DETAIL
  run bash "$APPLY" --org --dry-run
  [ "$status" -eq 0 ]
  [ ! -f "$CALLS" ]
  [[ "$output" == *"[dry-run] PUT orgs/combsmith/rulesets/11"* ]]
  [[ "$output" == *"[dry-run] POST orgs/combsmith/rulesets"* ]]
  [[ "$output" == *'targets repository_name {"include":[".github",".github-private"],"exclude":[]}'* ]]
}

@test "apply --org: a name filter applies only that ruleset" {
  _stub_gh
  export RULESETS_LIST='[]'
  run bash "$APPLY" --org release-channel-tags --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"release-channel-tags"* ]]
  [[ "$output" != *"pr-quality"* ]]
  [[ "$output" == *"done (1 org ruleset(s))"* ]]
}

@test "apply --org: unknown ruleset name errors" {
  _stub_gh
  run bash "$APPLY" --org no-such-ruleset
  [ "$status" -ne 0 ]
  [[ "$output" == *"no ruleset file no-such-ruleset.json"* ]]
}

@test "apply --org: a JSON without repository targeting is refused, nothing written" {
  _stub_gh
  export RULESETS_LIST='[]'
  local d; d="$(mktemp -d)"
  jq 'del(.conditions.repository_name)' "$RULESETS_DIR/pr-quality.json" > "$d/pr-quality.json"
  RULESETS_DIR="$d" run bash "$APPLY" --org pr-quality
  rm -rf "$d"
  [ "$status" -ne 0 ]
  [[ "$output" == *"no repository targeting"* ]]
  [ ! -f "$CALLS" ]
}

@test "org_ruleset_id_by_name: ignores entries not sourced from the org" {
  _stub_gh
  export RULESETS_LIST='[{"id":3,"name":"pr-quality","source_type":"Repository"},{"id":11,"name":"pr-quality","source_type":"Organization"}]'
  run bash -c "source '$APPLY' && org_ruleset_id_by_name pr-quality"
  [ "$status" -eq 0 ]; [ "$output" = "11" ]
}

@test "apply --org: two org rulesets with the same name fail instead of writing" {
  _stub_gh
  export RULESETS_LIST='[{"id":11,"name":"pr-quality","source_type":"Organization"},{"id":12,"name":"pr-quality","source_type":"Organization"}]'
  run bash "$APPLY" --org pr-quality
  [ "$status" -ne 0 ]
  [[ "$output" == *"2 org rulesets named 'pr-quality'"* ]]
  [ ! -f "$CALLS" ]
}

@test "apply --org: a failed org rulesets list fails the run" {
  _stub_gh
  export RULESETS_FAIL='orgs/combsmith'
  run bash "$APPLY" --org pr-quality
  [ "$status" -ne 0 ]
  [[ "$output" == *"failed to fetch org rulesets for combsmith"* ]]
  [ ! -f "$CALLS" ]
}

@test "apply --org: update keeps a stricter live code_scanning threshold" {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality","source_type":"Organization"}]'
  RULESET_DETAIL="$(_live_cq all errors)"; export RULESET_DETAIL
  # Empty CodeQL-reusable list, so code-quality is applied alone (#1706 pair below).
  run _apply_listed "" --org code-quality
  [ "$status" -eq 0 ]
  run jq -c '.rules[] | select(.type=="code_scanning") | .parameters.code_scanning_tools[0]' < <(_put_body)
  [ "$output" = '{"tool":"CodeQL","security_alerts_threshold":"all","alerts_threshold":"errors"}' ]
  _put_body | jq -e '.conditions.repository_name.include == ["~ALL"]'
}

@test "apply --org: an unreadable live org ruleset is not updated" {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality","source_type":"Organization"}]' RULESET_DETAIL='FAIL'
  run _apply_listed "" --org code-quality
  [ "$status" -ne 0 ]
  [[ "$output" == *"not updating it"* ]]
  [ ! -f "$CALLS" ]
}

@test "apply --org: never reads a repo's declared checks (those stay repo-level)" {
  _stub_gh
  export RULESETS_LIST='[]' DECLARED="$_mut"
  run bash "$APPLY" --org code-quality
  [ "$status" -eq 0 ]
  [ ! -f "$READS" ]
}

@test "apply: --org is mutually exclusive with --repo, --all and a bare repo" {
  _stub_gh
  run bash "$APPLY" --org --repo combsmith/acme
  [ "$status" -eq 2 ]; [[ "$output" == *"mutually exclusive"* ]]
  run bash "$APPLY" --org --all
  [ "$status" -eq 2 ]; [[ "$output" == *"mutually exclusive"* ]]
  run bash "$APPLY" acme --org
  [ "$status" -eq 2 ]; [[ "$output" == *"mutually exclusive"* ]]
}

# ── cutover: rulesets owned by the org (#1668) ────────────────────────────────
# Once pr-quality / code-quality are org rulesets, the repo copies are deleted.
# The weekly self-heal (apply-repo-settings-reusable.yml → apply-rulesets.sh
# <repo>) must not recreate them, and a repo's declared checks
# (.github/required-checks.json) move to a repo-level add-on ruleset,
# `repo-required-checks`, because an org ruleset cannot carry per-repo checks.
_ORG_OWNED='[{"id":11,"name":"pr-quality","source_type":"Organization"},{"id":12,"name":"code-quality","source_type":"Organization"}]'

@test "apply --repo: an org-owned ruleset with no repo copy is not recreated" {
  _stub_gh
  export RULESETS_LIST="$_ORG_OWNED"
  run bash "$APPLY" --repo combsmith/acme
  [ "$status" -eq 0 ]
  [ ! -f "$CALLS" ]
  [[ "$output" == *"pr-quality"*"org ruleset"* ]]
  [[ "$output" == *"code-quality"*"org ruleset"* ]]
}

@test "apply --repo: org-owned + no repo copy for one name still creates the other" {
  _stub_gh
  export RULESETS_LIST='[{"id":11,"name":"pr-quality","source_type":"Organization"}]'
  run bash "$APPLY" --repo combsmith/acme
  [ "$status" -eq 0 ]
  [ "$(grep -c 'method POST' "$CALLS")" -eq 1 ]
  _put_body | jq -e '.name == "code-quality"'
}

@test "apply --repo: org-owned code-quality + declared checks → creates the repo-required-checks add-on" {
  _stub_gh
  export RULESETS_LIST="$_ORG_OWNED" DECLARED="$_mut"
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  [ "$(grep -c 'method POST repos/combsmith/acme/rulesets' "$CALLS")" -eq 1 ]
  local body; body="$(_put_body)"
  jq -e '.name == "repo-required-checks" and .target == "branch" and .enforcement == "active"' <<< "$body"
  [ "$(_contexts <<< "$body")" = '[{"context":"mutation (all)","integration_id":15368}]' ]
  [ "$(jq -cS .bypass_actors <<< "$body")" = "$(jq -cS .bypass_actors "$RULESETS_DIR/code-quality.json")" ]
  [ "$(jq -c .conditions <<< "$body")" = '{"ref_name":{"include":["~DEFAULT_BRANCH"],"exclude":[]}}' ]
}

@test "apply --repo: the add-on takes strict from code-quality.json (off since the 2026-12-30 flip)" {
  # The weekly apply-repo-settings self-heal runs this path, so the strict flip
  # reaches each repo-required-checks ruleset on its next run (merge-queue ADR §6.1 step 4).
  _stub_gh
  export RULESETS_LIST="$_ORG_OWNED" DECLARED="$_mut"
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  [ "$(_put_body | jq -c '.rules[0].parameters.strict_required_status_checks_policy')" = \
    "$(jq -c '[.rules[] | select(.type == "required_status_checks")][0].parameters.strict_required_status_checks_policy' "$RULESETS_DIR/code-quality.json")" ]
  [ "$(_put_body | jq -c '.rules[0].parameters.strict_required_status_checks_policy')" = false ]
}

@test "apply --repo: the add-on PUTs by id when it already exists" {
  _stub_gh
  export DECLARED="$_mut"
  RULESETS_LIST="$(jq -c '. + [{"id":21,"name":"repo-required-checks","source_type":"Repository"}]' <<< "$_ORG_OWNED")"; export RULESETS_LIST
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  grep -q 'method PUT repos/combsmith/acme/rulesets/21' "$CALLS"
  ! grep -q 'method POST' "$CALLS"
  [ "$(_put_body | _contexts)" = '[{"context":"mutation (all)","integration_id":15368}]' ]
}

@test "apply --repo: an existing add-on with live strict true is PUT back with strict false (self-heal convergence)" {
  # The 2026-12-30 strict flip reaches a live repo-required-checks ruleset through
  # this PUT (merge-queue ADR §6.1 step 4): no floor keeps a live strict true.
  _stub_gh
  export DECLARED="$_mut"
  RULESETS_LIST="$(jq -c '. + [{"id":21,"name":"repo-required-checks","source_type":"Repository"}]' <<< "$_ORG_OWNED")"; export RULESETS_LIST
  RULESET_DETAIL='{"id":21,"name":"repo-required-checks","source_type":"Repository","rules":[{"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":true,"do_not_enforce_on_create":false,"required_status_checks":[{"context":"mutation (all)","integration_id":15368}]}}]}'
  export RULESET_DETAIL
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  grep -q 'method PUT repos/combsmith/acme/rulesets/21' "$CALLS"
  [ "$(_put_body | jq -c '.rules[0].parameters.strict_required_status_checks_policy')" = false ]
}

@test "apply --repo: the add-on is deleted once the repo declares nothing" {
  _stub_gh
  RULESETS_LIST="$(jq -c '. + [{"id":21,"name":"repo-required-checks","source_type":"Repository"}]' <<< "$_ORG_OWNED")"; export RULESETS_LIST
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  grep -q 'method DELETE repos/combsmith/acme/rulesets/21' "$CALLS"
  ! grep -q 'method POST\|method PUT' "$CALLS"
}

@test "apply --repo: declared checks that are all codified need no add-on" {
  _stub_gh
  export RULESETS_LIST="$_ORG_OWNED" DECLARED='{"version":1,"required_status_checks":[{"context":"CodeQL","integration_id":15368}]}'
  export ORG_RULES='[{"type":"required_status_checks","ruleset_source_type":"Organization","ruleset_id":12,"parameters":{"required_status_checks":[{"context":"CodeQL","integration_id":15368}]}}]'
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  [ ! -f "$CALLS" ]
}

@test "apply --repo: a declared check the live org ruleset does not enforce stays in the add-on" {
  _stub_gh
  export RULESETS_LIST="$_ORG_OWNED" DECLARED='{"version":1,"required_status_checks":[{"context":"CodeQL","integration_id":15368}]}'
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  [ "$(grep -c 'method POST repos/combsmith/acme/rulesets' "$CALLS")" -eq 1 ]
  _put_body | jq -e '.rules[0].parameters.required_status_checks | map(.context) == ["CodeQL"]'
}

@test "apply --repo: org-owned code-quality + unreadable declaration → nothing written, run fails" {
  _stub_gh
  RULESETS_LIST="$(jq -c '. + [{"id":21,"name":"repo-required-checks","source_type":"Repository"}]' <<< "$_ORG_OWNED")"; export RULESETS_LIST
  export DECLARED='FAIL'
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -ne 0 ]
  [[ "$output" == *"required-checks.json"* ]]
  [ ! -f "$CALLS" ]
}

@test "apply --repo: while the repo copy still exists, it is updated AND the add-on is created" {
  # So deleting the repo copy at cutover never drops a declared check, even
  # before the next self-heal run.
  _stub_gh
  export DECLARED="$_mut"
  RULESETS_LIST="$(jq -c '. + [{"id":7,"name":"code-quality","source_type":"Repository"}]' <<< "$_ORG_OWNED")"; export RULESETS_LIST
  RULESET_DETAIL="$(jq -c '.id = 7' "$RULESETS_DIR/code-quality.json")"; export RULESET_DETAIL
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  grep -q 'method PUT repos/combsmith/acme/rulesets/7' "$CALLS"
  grep -q 'method POST repos/combsmith/acme/rulesets' "$CALLS"
  grep -q '"name":"repo-required-checks"' "$CALLS"
}

@test "apply --repo: no org ruleset → no add-on (declared checks stay in the repo code-quality)" {
  _stub_gh
  export RULESETS_LIST='[]' DECLARED="$_mut"
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  [ "$(grep -c 'method POST' "$CALLS")" -eq 1 ]
  ! grep -q 'repo-required-checks' "$CALLS"
}

@test "apply: --dry-run on an org-owned code-quality names the add-on and writes nothing" {
  _stub_gh
  export RULESETS_LIST="$_ORG_OWNED" DECLARED="$_mut"
  run bash "$APPLY" --repo combsmith/acme --dry-run
  [ "$status" -eq 0 ]
  [ ! -f "$CALLS" ]
  [[ "$output" == *"[dry-run] POST repos/combsmith/acme/rulesets"*"repo-required-checks"* || "$output" == *"repo-required-checks"*"[dry-run] POST repos/combsmith/acme/rulesets"* ]]
  [[ "$output" == *"mutation (all)"* ]]
}

@test "apply --repo: an unreadable parent-inclusive rulesets list fails instead of guessing" {
  _stub_gh
  export RULESETS_LIST='[]' PARENTS_FAIL=1
  run bash "$APPLY" --repo combsmith/acme pr-quality
  [ "$status" -ne 0 ]
  [ ! -f "$CALLS" ]
}

@test "org_owns_ruleset: true only for an Organization-sourced entry of that name" {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality","source_type":"Repository"},{"id":11,"name":"pr-quality","source_type":"Organization"}]'
  run bash -c "source '$APPLY' && org_owns_ruleset combsmith/acme pr-quality && echo yes"
  [ "$output" = "yes" ]
  run bash -c "source '$APPLY' && org_owns_ruleset combsmith/acme code-quality || echo no"
  [ "$output" = "no" ]
}

@test "apply --repo: a disabled org ruleset does not count (rollback recreates the repo copy)" {
  _stub_gh
  export RULESETS_LIST='[{"id":11,"name":"pr-quality","source_type":"Organization","enforcement":"disabled"}]'
  run bash "$APPLY" --repo combsmith/acme pr-quality
  [ "$status" -eq 0 ]
  grep -q 'method POST repos/combsmith/acme/rulesets' "$CALLS"
}

@test "apply --repo: a same-name org ruleset that does not enforce on the default branch does not own it" {
  # Org code-quality (id 12) is active but scoped to another branch: no rule of it
  # shows up on the default branch, so the repo copy is still created.
  _stub_gh
  export RULESETS_LIST='[{"id":12,"name":"code-quality","source_type":"Organization","target":"branch"}]'
  export ORG_RULES='[]'
  run bash "$APPLY" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  [ "$(grep -c 'method POST repos/combsmith/acme/rulesets' "$CALLS")" -eq 1 ]
  _put_body | jq -e '.name == "code-quality"'
}

@test "org_owns_ruleset: an org tag ruleset owns its name without a default-branch rule" {
  _stub_gh
  export RULESETS_LIST='[{"id":30,"name":"release-channel-tags","source_type":"Organization","target":"tag"}]'
  export ORG_RULES='[]'
  run bash -c "source '$APPLY' && org_owns_ruleset combsmith/acme release-channel-tags && echo yes"
  [ "$output" = "yes" ]
}

@test "org_owns_ruleset: an unreadable default-branch rules list fails closed (2)" {
  _stub_gh
  export RULESETS_LIST='[{"id":12,"name":"code-quality","source_type":"Organization"}]'
  sed -i.bak 's|\*"/rules/branches/"\*) printf|*"/rules/branches/"*) exit 1; printf|' "$STUB_BIN/gh"
  run bash -c "source '$APPLY'; org_owns_ruleset combsmith/acme code-quality || echo rc=\$?"
  [[ "$output" == *"rc=2" ]]
}

@test "org_live_rules: a default branch with a slash is percent-encoded into one path segment" {
  cat > "$STUB_BIN/gh" <<EOS
#!/usr/bin/env bash
echo "\$*" >> "$GH_LOG"
case "\$*" in
  *"--jq .default_branch"*) echo 'release/v1' ;;
  *"/rules/branches/release%2Fv1"*) echo '[{"type":"deletion","ruleset_source_type":"Organization","ruleset_id":11}]' ;;
  *) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
esac
EOS
  chmod +x "$STUB_BIN/gh"
  run bash -c "source '$APPLY' && org_live_rules combsmith/acme"
  [ "$status" -eq 0 ]
  jq -e '.rules | length == 1' <<< "$output"
}

# ── code-quality-codeql-reusable: repos on the org CodeQL reusable (#1706) ─────
# A repo running the org CodeQL stub reports its gate as `CodeQL / CodeQL`
# (caller job / reusable job), not `CodeQL`. The repos listed in
# CODEQL_REUSABLE_RULESET_REPOS (scripts/lib/codeql-advanced.sh) get the variant
# ruleset instead of code-quality; every other repo keeps code-quality.
_VARIANT=code-quality-codeql-reusable

# _apply_listed "<space-separated list>" <args...> — run the applier's main with
# CODEQL_REUSABLE_RULESET_REPOS set to the given repos ("" → empty list).
_apply_listed() {
  local list="$1"; shift
  bash -c 'source "$1"; shift; read -ra CODEQL_REUSABLE_RULESET_REPOS <<< "$1"; shift; main "$@"' _ "$APPLY" "$list" "$@"
}
# _bodies — every write body recorded in $CALLS (the JSON lines), one per line.
_bodies() { grep '^{' "$CALLS"; }

@test "variant JSON: code-quality with only its name, the CodeQL context and the repo include changed" {
  [ "$(jq -r .name "$RULESETS_DIR/$_VARIANT.json")" = "$_VARIANT" ]
  local want got
  want="$(jq -cS '.rules |= map(if .type == "required_status_checks"
      then .parameters.required_status_checks |= map(if .context == "CodeQL" then .context = "CodeQL / CodeQL" else . end)
      else . end) | del(.name, .conditions.repository_name.include)' "$RULESETS_DIR/code-quality.json")"
  got="$(jq -cS 'del(.name, .conditions.repository_name.include)' "$RULESETS_DIR/$_VARIANT.json")"
  [ "$want" = "$got" ]
  # The applier fills the include from the list; the file targets nothing by itself.
  [ "$(jq -c .conditions.repository_name.include "$RULESETS_DIR/$_VARIANT.json")" = '[]' ]
}

@test "variant JSON: requires CodeQL / CodeQL and not CodeQL; code_scanning still uses the CodeQL tool" {
  run jq -r '[.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[].context] | map(select(test("^[Cc]ode[Qq][Ll]"))) | join(",")' "$RULESETS_DIR/$_VARIANT.json"
  [ "$output" = "CodeQL / CodeQL" ]
  run jq -c '[.rules[] | select(.type=="code_scanning") | .parameters.code_scanning_tools[]]' "$RULESETS_DIR/$_VARIANT.json"
  [ "$output" = '[{"tool":"CodeQL","security_alerts_threshold":"medium_or_higher","alerts_threshold":"errors"}]' ]
}

# Same binding as code-quality (#1793). Producers checked on combsmith/incubator#230:
# `CodeQL / CodeQL` and `agent-shield / AgentShield` come from Actions only;
# `SonarCloud` comes from Actions and GHAS (57789).
@test "variant JSON: requires 'SonarCloud' from GitHub Actions (#1793)" {
  run jq -c '[.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[] | select(.context == "SonarCloud")]' "$RULESETS_DIR/$_VARIANT.json"
  [ "$status" -eq 0 ]
  [ "$output" = '[{"context":"SonarCloud","integration_id":15368}]' ]
}

@test "variant JSON: requires 'CodeQL / CodeQL' from GitHub Actions (#1793)" {
  run jq -c '[.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[] | select(.context == "CodeQL / CodeQL")]' "$RULESETS_DIR/$_VARIANT.json"
  [ "$status" -eq 0 ]
  [ "$output" = '[{"context":"CodeQL / CodeQL","integration_id":15368}]' ]
}

@test "variant JSON: requires 'agent-shield / AgentShield' from GitHub Actions (#1793)" {
  run jq -c '[.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[] | select(.context | startswith("agent-shield"))]' "$RULESETS_DIR/$_VARIANT.json"
  [ "$status" -eq 0 ]
  [ "$output" = '[{"context":"agent-shield / AgentShield","integration_id":15368}]' ]
}

@test "CODEQL_REUSABLE_RULESET_REPOS: every listed repo is a CodeQL stub consumer" {
  run bash -c 'source "$1"; for r in "${CODEQL_REUSABLE_RULESET_REPOS[@]}"; do codeql_uses_org_stub "$r" || { echo "$r"; exit 1; }; done' _ "$SCRIPT_DIR/scripts/lib/codeql-advanced.sh"
  [ "$status" -eq 0 ] || { echo "not a stub consumer: $output"; return 1; }
}

# Pins the list (C-locale sort, so the order does not depend on the runner's
# locale: `TalkTerm` sorts first). A repo may join only once its default-branch
# stub names the caller job `CodeQL`, so runs report `CodeQL / CodeQL`;
# otherwise the variant blocks every PR there. All of ring 1 is listed: on 2026-12-15 the default-branch
# stubs of worldchest, incubator, empower-personal-dashboard and repo-template
# carried `name: CodeQL` and their runs reported `CodeQL / CodeQL` (#1752).
# Ring 2 joined the same way: on 2026-12-16 broodly, TalkTerm and
# google-app-scripts had default setup off, their named stubs merged
# (broodly#724, TalkTerm#622, google-app-scripts#753) and their default-branch
# runs reported `CodeQL / CodeQL` (#1762). Ring 3 (final) joined the same way:
# on 2026-12-16 bmad-bgreat-suite, ContentTwin and markets had default setup
# off, their named stubs merged (bmad-bgreat-suite#553, ContentTwin#546,
# markets#579) and their default-branch runs reported `CodeQL / CodeQL` (#1769).
# prettypleaseprint is listed from its stub PR (prettypleaseprint#2), which
# reported `CodeQL / CodeQL` on 2026-12-28 with default setup off: the documented
# order lists the repo and applies the rulesets before that PR merges.
# prettypleaseprint-next, the new working repository, is listed on the same
# evidence: on 2027-01-01 default setup was off and its first two pull requests
# (prettypleaseprint-next#1, prettypleaseprint-next#2) reported `CodeQL / CodeQL`.
@test "CODEQL_REUSABLE_RULESET_REPOS: pinned to the repos confirmed to report CodeQL / CodeQL" {
  run bash -c 'source "$1"; printf "%s\n" "${CODEQL_REUSABLE_RULESET_REPOS[@]}" | LC_ALL=C sort | paste -sd,' _ "$SCRIPT_DIR/scripts/lib/codeql-advanced.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "ContentTwin,TalkTerm,bmad-bgreat-suite,broodly,broodminder-data,cloudalbumsync,empower-personal-dashboard,incubator,ledgercomb,markets,organizerbot,prettypleaseprint,prettypleaseprint-next,repo-template,worldchest" ] || { echo "unexpected list: $output"; return 1; }
}

@test "codeql_reusable_ruleset: listed repos only, bare or org-qualified" {
  run bash -c 'source "$1"; CODEQL_REUSABLE_RULESET_REPOS=(worldchest)
    codeql_reusable_ruleset worldchest           || { echo bare; exit 1; }
    codeql_reusable_ruleset combsmith/worldchest || { echo qualified; exit 1; }
    codeql_reusable_ruleset incubator            && { echo unlisted; exit 1; }
    codeql_reusable_ruleset ""                   && { echo empty; exit 1; }
    CODEQL_REUSABLE_RULESET_REPOS=()
    codeql_reusable_ruleset worldchest           && { echo "empty list"; exit 1; }
    exit 0' _ "$SCRIPT_DIR/scripts/lib/codeql-advanced.sh"
  [ "$status" -eq 0 ] || { echo "failed: $output"; return 1; }
}

@test "apply --repo: a listed repo gets the variant instead of code-quality" {
  _stub_gh
  export RULESETS_LIST='[]'
  run _apply_listed "acme" --repo combsmith/acme
  [ "$status" -eq 0 ]
  [ "$(grep -c 'method POST repos/combsmith/acme/rulesets' "$CALLS")" -eq 2 ]
  [ "$(_bodies | jq -r .name | sort | paste -sd,)" = "$_VARIANT,pr-quality" ]
  _bodies | jq -e --arg v "$_VARIANT" 'select(.name == $v)
    | [.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[].context]
    | index("CodeQL / CodeQL") != null and index("CodeQL") == null'
}

@test "apply --repo: naming code-quality on a listed repo applies the variant" {
  _stub_gh
  export RULESETS_LIST='[]'
  run _apply_listed "acme" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  [ "$(_bodies | jq -r .name)" = "$_VARIANT" ]
}

@test "apply --repo: an unlisted repo gets code-quality, even when the variant is named" {
  _stub_gh
  export RULESETS_LIST='[]'
  run _apply_listed "other" --repo combsmith/acme "$_VARIANT"
  [ "$status" -eq 0 ]
  [ "$(_bodies | jq -r .name)" = "code-quality" ]
  run _apply_listed "other" --repo combsmith/acme code-quality "$_VARIANT"
  [ "$status" -eq 0 ]
  [[ "$output" != *"$_VARIANT"* ]]
}

@test "apply --repo: an empty list changes nothing (code-quality, no variant, no delete)" {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality"}]'
  RULESET_DETAIL="$(jq -c '.id = 7' "$RULESETS_DIR/code-quality.json")"; export RULESET_DETAIL
  run _apply_listed "" --repo combsmith/acme
  [ "$status" -eq 0 ]
  # The --input temp file name differs per run; the calls and bodies must not.
  local listed; listed="$(sed 's|--input [^ ]*|--input F|' "$CALLS")"
  rm -f "$CALLS"
  run bash "$APPLY" --repo combsmith/acme
  [ "$status" -eq 0 ]
  [ "$listed" = "$(sed 's|--input [^ ]*|--input F|' "$CALLS")" ]
  [ "$(grep -c 'method DELETE' "$CALLS")" -eq 0 ]
  [[ "$output" != *"$_VARIANT"* ]]
}

@test "apply --repo: a listed repo's leftover repo code-quality copy is deleted once the variant is written" {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality","source_type":"Repository"}]'
  run _apply_listed "acme" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  grep -q 'method POST repos/combsmith/acme/rulesets' "$CALLS"
  grep -q 'method DELETE repos/combsmith/acme/rulesets/7' "$CALLS"
  # The variant is written before the old copy goes, so the repo is never unprotected.
  [ "$(grep -n 'method POST' "$CALLS" | cut -d: -f1)" -lt "$(grep -n 'method DELETE' "$CALLS" | cut -d: -f1)" ]
}

@test "apply --repo: org-owned variant on a listed repo → no repo variant copy, leftover code-quality copy deleted" {
  _stub_gh
  export RULESETS_LIST='[{"id":11,"name":"pr-quality","source_type":"Organization"},{"id":12,"name":"code-quality-codeql-reusable","source_type":"Organization"},{"id":7,"name":"code-quality","source_type":"Repository"}]'
  run _apply_listed "acme" --repo combsmith/acme
  [ "$status" -eq 0 ]
  [ "$(grep -c 'method POST' "$CALLS")" -eq 0 ]
  [ "$(grep -c 'method DELETE' "$CALLS")" -eq 1 ]
  grep -q 'method DELETE repos/combsmith/acme/rulesets/7' "$CALLS"
}

@test "apply --repo: an unlisted repo's leftover repo variant copy is deleted" {
  _stub_gh
  export RULESETS_LIST='[{"id":8,"name":"code-quality-codeql-reusable","source_type":"Repository"}]'
  run _apply_listed "" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  [ "$(_bodies | jq -r .name)" = "code-quality" ]
  grep -q 'method DELETE repos/combsmith/acme/rulesets/8' "$CALLS"
}

@test "apply --repo: a failed variant write keeps the old code-quality copy" {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality","source_type":"Repository"}]'
  export WRITE_FAIL_NAME="$_VARIANT"
  run _apply_listed "acme" --repo combsmith/acme code-quality
  [ "$status" -ne 0 ]
  grep -q 'method POST repos/combsmith/acme/rulesets' "$GH_LOG"
  if grep -q 'method DELETE' "$GH_LOG"; then false; fi
}

@test "apply --repo: a listed repo's declared checks go into the variant" {
  _stub_gh
  export RULESETS_LIST='[]' DECLARED="$_mut"
  run _apply_listed "acme" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  _bodies | jq -e '[.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[].context] | index("mutation (all)") != null'
}

@test "apply --repo: org-owned variant + declared checks → the repo-required-checks add-on" {
  _stub_gh
  export RULESETS_LIST='[{"id":12,"name":"code-quality-codeql-reusable","source_type":"Organization"}]' DECLARED="$_mut"
  run _apply_listed "acme" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  [ "$(_bodies | jq -r .name)" = "repo-required-checks" ]
}

@test "apply --repo: --dry-run on a listed repo prints the swap and the delete, and writes nothing" {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality","source_type":"Repository"}]'
  run _apply_listed "acme" --repo combsmith/acme --dry-run
  [ "$status" -eq 0 ]
  [ ! -f "$CALLS" ]
  [[ "$output" == *"create ruleset '$_VARIANT' on combsmith/acme"* ]]
  [[ "$output" == *"delete ruleset 'code-quality' (id 7) on combsmith/acme"* ]]
  [[ "$output" == *"[dry-run] DELETE repos/combsmith/acme/rulesets/7"* ]]
}

@test "apply --all: the listed repo gets the variant, the others code-quality" {
  _stub_gh
  export RULESETS_LIST='[]'
  REPO_LIST="$(_repo_list "$(_repo alpha false true)" "$(_repo beta false true)")"; export REPO_LIST
  run _apply_listed "beta" --all code-quality
  [ "$status" -eq 0 ]
  [ "$(grep -A1 'method POST repos/combsmith/alpha/' "$CALLS" | tail -1 | jq -r .name)" = "code-quality" ]
  [ "$(grep -A1 'method POST repos/combsmith/beta/' "$CALLS" | tail -1 | jq -r .name)" = "$_VARIANT" ]
}

@test "apply --org: the listed repos are excluded from code-quality and included in the variant" {
  _stub_gh
  export RULESETS_LIST='[]'
  run _apply_listed "acme beta" --org code-quality "$_VARIANT"
  [ "$status" -eq 0 ]
  [ "$(grep -c 'method POST orgs/combsmith/rulesets' "$CALLS")" -eq 2 ]
  local base variant
  base="$(_bodies | jq -c 'select(.name == "code-quality")')"
  variant="$(_bodies | jq -c --arg v "$_VARIANT" 'select(.name == $v)')"
  [ "$(jq -c .conditions.repository_name.exclude <<< "$base")" = \
    "$(jq -c '.conditions.repository_name.exclude + ["acme","beta"]' "$RULESETS_DIR/code-quality.json")" ]
  [ "$(jq -c .conditions.repository_name.include <<< "$base")" = '["~ALL"]' ]
  [ "$(jq -c .conditions.repository_name.include <<< "$variant")" = '["acme","beta"]' ]
  # Everything but the targeting is the file as is.
  [ "$(jq -cS 'del(.conditions.repository_name)' <<< "$base")" = "$(jq -cS 'del(.conditions.repository_name)' "$RULESETS_DIR/code-quality.json")" ]
  [ "$(jq -cS 'del(.conditions.repository_name.include)' <<< "$variant")" = "$(jq -cS 'del(.conditions.repository_name.include)' "$RULESETS_DIR/$_VARIANT.json")" ]
}

@test "apply --org: a failed variant write leaves code-quality untouched (no coverage gap)" {
  _stub_gh
  export RULESETS_LIST='[]' WRITE_FAIL_NAME="$_VARIANT"
  run _apply_listed "acme beta" --org code-quality "$_VARIANT"
  [ "$status" -ne 0 ]
  if _bodies | jq -e 'select(.name == "code-quality")' >/dev/null; then false; fi
  [[ "$output" == *"not updating org ruleset 'code-quality'"* ]]
}

@test "apply --org: a repo leaving the list stays on the variant until code-quality covers it" {
  _stub_gh
  export RULESETS_LIST='[{"id":12,"name":"code-quality-codeql-reusable","source_type":"Organization"},{"id":11,"name":"code-quality","source_type":"Organization"}]'
  export RULESET_DETAIL='{"conditions":{"repository_name":{"include":["alpha","beta"]}},"rules":[]}'
  run _apply_listed "beta" --org code-quality "$_VARIANT"
  [ "$status" -eq 0 ]
  # variant (widened), code-quality, variant (narrowed)
  [ "$(_bodies | jq -r .name | paste -sd,)" = "$_VARIANT,code-quality,$_VARIANT" ]
  [ "$(_bodies | jq -c 'select(.name == "'"$_VARIANT"'") | .conditions.repository_name.include' | head -1)" = '["beta","alpha"]' ]
  [ "$(_bodies | jq -c 'select(.name == "'"$_VARIANT"'") | .conditions.repository_name.include' | tail -1)" = '["beta"]' ]
}

@test "apply --org: a failed code-quality write keeps the leaving repo on the variant" {
  _stub_gh
  export RULESETS_LIST='[{"id":12,"name":"code-quality-codeql-reusable","source_type":"Organization"},{"id":11,"name":"code-quality","source_type":"Organization"}]'
  export RULESET_DETAIL='{"conditions":{"repository_name":{"include":["alpha","beta"]}},"rules":[]}'
  export WRITE_FAIL_NAME="code-quality"
  run _apply_listed "beta" --org code-quality "$_VARIANT"
  [ "$status" -ne 0 ]
  [ "$(_bodies | jq -r .name | paste -sd,)" = "$_VARIANT" ]
  [ "$(_bodies | jq -c .conditions.repository_name.include)" = '["beta","alpha"]' ]
}

@test "apply --org: an empty list skips the variant and leaves code-quality as the file" {
  _stub_gh
  export RULESETS_LIST='[]'
  run _apply_listed "" --org
  [ "$status" -eq 0 ]
  # Every JSON but the variant: pr-quality, code-quality, release-channel-tags,
  # duplicate-decl-gate, instruction-hygiene.
  [ "$(grep -c 'method POST orgs/combsmith/rulesets' "$CALLS")" -eq 5 ]
  [ -z "$(_bodies | jq -c --arg v "$_VARIANT" 'select(.name == $v)')" ]
  [ "$(_bodies | jq -cS 'select(.name == "code-quality")')" = "$(jq -cS . "$RULESETS_DIR/code-quality.json")" ]
  [[ "$output" == *"skip org ruleset '$_VARIANT'"* ]]
}

@test "apply --org: an empty list deletes a live variant so former members stop requiring it" {
  _stub_gh
  export RULESETS_LIST="[{\"id\":77,\"name\":\"$_VARIANT\",\"source_type\":\"Organization\"}]"
  run _apply_listed "" --org
  [ "$status" -eq 0 ]
  grep -q 'method DELETE orgs/combsmith/rulesets/77' "$CALLS"
  [[ "$output" == *"delete org ruleset '$_VARIANT' (id 77)"* ]]
}

@test "apply --org: an empty list with --dry-run only reports the variant delete" {
  _stub_gh
  export RULESETS_LIST="[{\"id\":77,\"name\":\"$_VARIANT\",\"source_type\":\"Organization\"}]"
  run _apply_listed "" --org --dry-run
  [ "$status" -eq 0 ]
  [ ! -f "$CALLS" ]
  [[ "$output" == *"[dry-run] DELETE orgs/combsmith/rulesets/77"* ]]
}

@test "apply --org: --dry-run prints the targeting the list produces, and writes nothing" {
  _stub_gh
  export RULESETS_LIST='[]'
  run _apply_listed "acme" --org --dry-run code-quality "$_VARIANT"
  [ "$status" -eq 0 ]
  [ ! -f "$CALLS" ]
  [[ "$output" == *"create org ruleset '$_VARIANT'"* ]]
  [[ "$output" == *'targets repository_name {"include":["acme"],'* ]]
  [[ "$output" == *'"*-ghsa-????-????-????","acme"]}'* ]]
}

@test "apply --org: applying only one of the pair with a non-empty list also applies the other" {
  _stub_gh
  export RULESETS_LIST='[]'
  run _apply_listed "acme" --org --dry-run code-quality
  [ "$status" -eq 0 ]
  [[ "$output" == *"also applying '$_VARIANT'"* ]]
  [[ "$output" == *"create org ruleset '$_VARIANT'"* ]]
  [[ "$output" == *"create org ruleset 'code-quality'"* ]]
}

@test "apply --org: an unreadable live variant aborts before any write" {
  _stub_gh
  export RULESETS_LIST='[{"id":12,"name":"code-quality-codeql-reusable","source_type":"Organization"},{"id":11,"name":"code-quality","source_type":"Organization"}]'
  export RULESET_DETAIL='FAIL'
  run _apply_listed "beta" --org code-quality "$_VARIANT"
  [ "$status" -ne 0 ]
  [ ! -f "$CALLS" ]
  [[ "$output" == *"cannot read the live '$_VARIANT' org ruleset"* ]]
}

@test "apply --org: deleting the empty-list variant applies code-quality first" {
  _stub_gh
  export RULESETS_LIST="[{\"id\":77,\"name\":\"$_VARIANT\",\"source_type\":\"Organization\"},{\"id\":11,\"name\":\"code-quality\",\"source_type\":\"Organization\"}]"
  export RULESET_DETAIL='{"conditions":{"repository_name":{"include":["alpha"]}},"rules":[]}'
  run _apply_listed "" --org "$_VARIANT"
  [ "$status" -eq 0 ]
  [ "$(grep -n 'method PUT orgs/combsmith/rulesets/11' "$CALLS" | cut -d: -f1)" -lt "$(grep -n 'method DELETE orgs/combsmith/rulesets/77' "$CALLS" | cut -d: -f1)" ]
}

@test "apply --org: a failed code-quality write keeps the empty-list variant" {
  _stub_gh
  export RULESETS_LIST="[{\"id\":77,\"name\":\"$_VARIANT\",\"source_type\":\"Organization\"},{\"id\":11,\"name\":\"code-quality\",\"source_type\":\"Organization\"}]"
  export RULESET_DETAIL='{"conditions":{"repository_name":{"include":["alpha"]}},"rules":[]}'
  export WRITE_FAIL_NAME="code-quality"
  run _apply_listed "" --org "$_VARIANT"
  [ "$status" -ne 0 ]
  grep -q 'method PUT orgs/combsmith/rulesets/11' "$GH_LOG"
  if grep -q 'method DELETE' "$GH_LOG"; then false; fi
}

@test "apply --repo: the variant takes a stricter threshold from the code-quality copy it replaces" {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality","source_type":"Repository"}]'
  RULESET_DETAIL="$(_live_cq all errors_and_warnings)"; export RULESET_DETAIL
  run _apply_listed "acme" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  [ "$(_bodies | jq -r --arg v "$_VARIANT" 'select(.name == $v) | .rules[] | select(.type == "code_scanning") | .parameters.code_scanning_tools[0] | "\(.security_alerts_threshold) \(.alerts_threshold)"')" = "all errors_and_warnings" ]
}

# ── review follow-ups (#1708) ─────────────────────────────────────────────────
_cs_rule() { printf '{"type":"code_scanning","parameters":{"code_scanning_tools":[{"tool":"CodeQL","security_alerts_threshold":"%s","alerts_threshold":"errors"}]}}' "$1"; }

@test "context drift: the variant requires <caller job> / <reusable gate job>" {
  local caller gate want
  caller="$(yq -r '.jobs.codeql.name' "$SCRIPT_DIR/standards/workflows/codeql.yml")"
  gate="$(yq -r '.jobs.CodeQL.name' "$SCRIPT_DIR/.github/workflows/codeql-reusable.yml")"
  want="$caller / $gate"
  [ "$want" = "CodeQL / CodeQL" ]
  run jq -r '[.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[].context] | map(select(test(" / CodeQL$"))) | join(",")' "$RULESETS_DIR/$_VARIANT.json"
  [ "$output" = "$want" ]
}

@test "codeql_reusable_ruleset: another owner and case differences" {
  run bash -c 'source "$1"; CODEQL_REUSABLE_RULESET_REPOS=(worldchest)
    codeql_reusable_ruleset other-owner/worldchest && { echo owner; exit 1; }
    codeql_reusable_ruleset combsmith/WorldChest   || { echo case; exit 1; }
    codeql_reusable_ruleset CombSmith/worldchest   || { echo ownercase; exit 1; }
    codeql_reusable_ruleset WORLDCHEST             || { echo barecase; exit 1; }
    exit 0' _ "$SCRIPT_DIR/scripts/lib/codeql-advanced.sh"
  [ "$status" -eq 0 ] || { echo "failed: $output"; return 1; }
}

_sibling_setup() {
  _stub_gh
  export RULESETS_LIST='[{"id":7,"name":"code-quality","source_type":"Repository"},{"id":12,"name":"code-quality-codeql-reusable","source_type":"Organization"}]'
  export RULESET_DETAIL="{\"rules\":[$(_cs_rule all)]}"
  export ORG_RULES="[{\"type\":\"required_status_checks\",\"ruleset_source_type\":\"Organization\",\"ruleset_id\":12,\"parameters\":{\"required_status_checks\":[]}},$(_cs_rule "$1" | jq -c '. + {ruleset_source_type:"Organization",ruleset_id:12}')]"
}

@test "apply --repo: org-owned variant weaker than the repo's code-quality → the sibling is not deleted" {
  _sibling_setup medium_or_higher
  run _apply_listed "acme" --repo combsmith/acme code-quality
  [ "$status" -ne 0 ]
  [[ "$output" == *"weaker"* ]]
  if grep -q 'method DELETE' "$GH_LOG"; then false; fi
}

@test "apply --repo: org-owned variant as strict as the repo's code-quality → the sibling is deleted" {
  _sibling_setup all
  run _apply_listed "acme" --repo combsmith/acme code-quality
  [ "$status" -eq 0 ]
  grep -q 'method DELETE repos/combsmith/acme/rulesets/7' "$GH_LOG"
}

@test "apply --org: repos leaving a stricter variant block the weaker code-quality write" {
  _stub_gh
  export RULESETS_LIST='[{"id":12,"name":"code-quality-codeql-reusable","source_type":"Organization"},{"id":11,"name":"code-quality","source_type":"Organization"}]'
  export RULESET_DETAIL='{"rules":[]}'
  export RULESET_DETAIL_12="{\"conditions\":{\"repository_name\":{\"include\":[\"alpha\",\"beta\"]}},\"rules\":[$(_cs_rule all)]}"
  run _apply_listed "beta" --org code-quality "$_VARIANT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"alpha"* ]]
  if _bodies | jq -e 'select(.name == "code-quality")' >/dev/null; then false; fi
}

@test "apply --org: a repo left on neither ruleset by an interleaved run is put back on the variant" {
  _stub_gh
  export RULESETS_LIST='[{"id":12,"name":"code-quality-codeql-reusable","source_type":"Organization"},{"id":11,"name":"code-quality","source_type":"Organization"}]'
  export RULESET_DETAIL='{"conditions":{"repository_name":{"exclude":["beta"]}},"rules":[]}'
  export RULESET_DETAIL_12='{"name":"code-quality-codeql-reusable","target":"branch","enforcement":"active","bypass_actors":[],"conditions":{"repository_name":{"include":[]}},"rules":[]}'
  run _apply_listed "beta" --org code-quality "$_VARIANT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"neither"* ]]
  [ "$(_bodies | tail -1 | jq -c '[.name, .conditions.repository_name.include]')" = '["code-quality-codeql-reusable",["beta"]]' ]
}

@test "apply --org code-quality: an empty list deletes a live variant after the base write" {
  _stub_gh
  export RULESETS_LIST='[{"id":12,"name":"code-quality-codeql-reusable","source_type":"Organization"},{"id":11,"name":"code-quality","source_type":"Organization"}]'
  run _apply_listed "" --org code-quality
  [ "$status" -eq 0 ]
  [ "$(_bodies | jq -r .name)" = "code-quality" ]
  grep -q 'method DELETE orgs/combsmith/rulesets/12' "$GH_LOG"
  [ "$(grep -n 'method PUT orgs/combsmith/rulesets/11' "$GH_LOG" | cut -d: -f1)" -lt "$(grep -n 'method DELETE orgs/combsmith/rulesets/12' "$GH_LOG" | cut -d: -f1)" ]
}

@test "apply --org code-quality: an empty list with no live variant deletes nothing" {
  _stub_gh
  export RULESETS_LIST='[{"id":11,"name":"code-quality","source_type":"Organization"}]'
  run _apply_listed "" --org code-quality
  [ "$status" -eq 0 ]
  if grep -q 'method DELETE' "$GH_LOG"; then false; fi
}

@test "apply --org: leaving repos pass when the live base already enforces the variant's stricter threshold" {
  _stub_gh
  export RULESETS_LIST='[{"id":12,"name":"code-quality-codeql-reusable","source_type":"Organization"},{"id":11,"name":"code-quality","source_type":"Organization"}]'
  export RULESET_DETAIL="{\"rules\":[$(_cs_rule all)]}"
  export RULESET_DETAIL_12="{\"conditions\":{\"repository_name\":{\"include\":[\"alpha\",\"beta\"]}},\"rules\":[$(_cs_rule all)]}"
  run _apply_listed "beta" --org code-quality "$_VARIANT"
  [ "$status" -eq 0 ]
  _bodies | jq -e 'select(.name == "code-quality")' >/dev/null
}

@test "apply --org: deleting the empty-list variant is refused when code-quality is weaker" {
  _stub_gh
  export RULESETS_LIST='[{"id":12,"name":"code-quality-codeql-reusable","source_type":"Organization"},{"id":11,"name":"code-quality","source_type":"Organization"}]'
  export RULESET_DETAIL="{\"rules\":[$(_cs_rule medium_or_higher)]}"
  export RULESET_DETAIL_12="{\"rules\":[$(_cs_rule all)]}"
  run _apply_listed "" --org code-quality
  [ "$status" -ne 0 ]
  [[ "$output" == *"not deleting"* ]]
  if grep -q 'method DELETE' "$GH_LOG"; then false; fi
}

@test "apply --org --dry-run code-quality: an empty list plans the variant DELETE when only the variant is live" {
  _stub_gh
  export RULESETS_LIST='[{"id":12,"name":"code-quality-codeql-reusable","source_type":"Organization"}]'
  export RULESET_DETAIL_12="{\"rules\":[]}"
  run _apply_listed "" --org --dry-run code-quality
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run] POST orgs/combsmith/rulesets"* ]]
  [[ "$output" == *"[dry-run] DELETE orgs/combsmith/rulesets/12"* ]]
  if grep -q 'method DELETE' "$GH_LOG"; then false; fi
}

# ── merge-queue (merge-queue ADR §3.1, #1836) ────────────────────────────────
# Repo-level only (T1: the org API rejects a merge_queue rule on Team). A bare
# `--org` skips it, `--org merge-queue` and `--all merge-queue` refuse it, and it is
# applied per repo with `--repo <owner/repo> merge-queue` (merge-queue ADR §5).

@test "merge-queue.json: the ADR §3.1 queue parameters, exactly" {
  local f="$RULESETS_DIR/merge-queue.json"
  [ "$(jq -r .name "$f")" = "merge-queue" ]
  [ "$(jq -r .target "$f")" = "branch" ]
  [ "$(jq -r .enforcement "$f")" = "active" ]
  [ "$(jq -c .conditions.ref_name "$f")" = '{"include":["~DEFAULT_BRANCH"],"exclude":[]}' ]
  [ "$(jq -c '[.rules[].type]' "$f")" = '["merge_queue"]' ]
  [ "$(jq -cS '.rules[0].parameters' "$f")" = "$(jq -cnS '{
      merge_method: "SQUASH", grouping_strategy: "ALLGREEN",
      min_entries_to_merge: 1, min_entries_to_merge_wait_minutes: 0,
      max_entries_to_merge: 5, max_entries_to_build: 5,
      check_response_timeout_minutes: 60}')" ]
}

@test "merge-queue.json: ring 0 (.github-private, .github) and ring 1 (TalkTerm, bmad-bgreat-suite) (widened 2027-01-01)" {
  # Ring 0's second repo joined 2026-12-30 (repo ruleset 30858381 on .github); ring 1
  # joined 2027-01-01 (merge-queue ADR §6.1 step 3). A further widening edits this
  # list and this test together.
  [ "$(jq -c .conditions.repository_name "$RULESETS_DIR/merge-queue.json")" = '{"include":[".github-private",".github","TalkTerm","bmad-bgreat-suite"],"exclude":[]}' ]
}

@test "strict flip: strict is off in all three strict rulesets (applied 2026-12-30)" {
  # merge-queue ADR §3.2 / §6.1 step 4: the three flip together, or the one still
  # strict keeps every repo it targets strict (most restrictive wins). Rollback
  # (ADR §8) restores true in all three and edits this test with them.
  local f
  for f in code-quality code-quality-codeql-reusable duplicate-decl-gate; do
    [ "$(jq -c '[.rules[] | select(.type == "required_status_checks") | .parameters.strict_required_status_checks_policy]' "$RULESETS_DIR/$f.json")" = '[false]' ]
  done
}

@test "merge-queue.json: include is a literal ring list (no patterns, no ~ALL, no exclude)" {
  # The repo mode matches include entries literally (explicit_only_repo_allowed),
  # while the audit (mq_repo_targeted) also honours patterns and exclude. A literal
  # list keeps the two in agreement (merge-queue ADR §3.1, §5).
  jq -e '.conditions.repository_name
    | (.include | length > 0 and all(.[]; type == "string" and test("^[A-Za-z0-9._-]+$") and . != "~ALL"))
      and ((.exclude // []) == [])' "$RULESETS_DIR/merge-queue.json" >/dev/null
}

@test "merge-queue.json: OrganizationAdmin is the only bypass actor (no Dependabot App bypass)" {
  [ "$(jq -c '.bypass_actors' "$RULESETS_DIR/merge-queue.json")" = '[{"actor_type":"OrganizationAdmin","bypass_mode":"always"}]' ]
}

@test "apply --org with no name does not apply merge-queue (repo-level only)" {
  _stub_gh
  export RULESETS_LIST='[]'
  run _apply_listed "" --org
  [ "$status" -eq 0 ]
  if _bodies | jq -e 'select(.name == "merge-queue")' >/dev/null; then false; fi
  [[ "$output" == *"skip 'merge-queue': repo-level only"* ]]
  # The other org rulesets are still applied.
  _bodies | jq -e 'select(.name == "pr-quality")' >/dev/null
}

@test "apply --org merge-queue is refused: merge_queue is repo-level only on Team (T1)" {
  # The org API returned 422 for a merge_queue rule on Team (merge-queue ADR §6.2, T1).
  _stub_gh
  export RULESETS_LIST='[]'
  run bash "$APPLY" --org merge-queue
  [ "$status" -eq 2 ]
  [[ "$output" == *"repo-level only"* ]]
  [[ "$output" == *"--repo <owner/repo> merge-queue"* ]]
  [ ! -s "$CALLS" ]
}

@test "apply --org ./merge-queue pr-quality is refused before any write" {
  _stub_gh
  export RULESETS_LIST='[]'
  run bash "$APPLY" --org pr-quality ./merge-queue
  [ "$status" -eq 2 ]
  [[ "$output" == *"repo-level only"* ]]
  [ ! -s "$CALLS" ]
}

@test "apply --org with no name: the skip message points to the repo mode" {
  _stub_gh
  export RULESETS_LIST='[]'
  run _apply_listed "" --org
  [ "$status" -eq 0 ]
  [[ "$output" == *"--repo <owner/repo> merge-queue"* ]]
  [[ "$output" != *"--org merge-queue"* ]]
}

@test "apply --all with no name never applies merge-queue" {
  _stub_gh
  export RULESETS_LIST='[]'
  export REPO_LIST='[{"name":".github-private","isArchived":false,"isPrivate":false,"hasIssuesEnabled":true},{"name":"acme","isArchived":false,"isPrivate":false,"hasIssuesEnabled":true}]'
  run bash "$APPLY" --all
  [ "$status" -eq 0 ]
  _bodies | jq -e 'select(.name == "pr-quality")' >/dev/null
  if _bodies | jq -e 'select(.name == "merge-queue")' >/dev/null; then false; fi
}

@test "apply --all merge-queue is refused: it would copy the queue onto every repo" {
  _stub_gh
  export RULESETS_LIST='[]'
  export REPO_LIST='[{"name":"acme","isArchived":false,"isPrivate":false,"hasIssuesEnabled":true}]'
  run bash "$APPLY" --all merge-queue
  [ "$status" -eq 2 ]
  [[ "$output" == *"never applied with --all"* ]]
  [[ "$output" == *"--repo <owner/repo> merge-queue"* ]]
  [ ! -s "$CALLS" ]
}

@test "apply --all ./merge-queue is refused: a path spelling cannot bypass the guard" {
  _stub_gh
  export RULESETS_LIST='[]'
  export REPO_LIST='[{"name":"acme","isArchived":false,"isPrivate":false,"hasIssuesEnabled":true}]'
  run bash "$APPLY" --all ./merge-queue
  [ "$status" -eq 2 ]
  [[ "$output" == *"never applied with --all"* ]]
  [ ! -s "$CALLS" ]
}

@test "apply --repo merge-queue: refused for a repo its include does not name" {
  _stub_gh
  export RULESETS_LIST='[]'
  run bash "$APPLY" --repo combsmith/acme merge-queue
  [ "$status" -eq 2 ]
  [[ "$output" == *"does not target combsmith/acme"* ]]
  [[ "$output" == *"apply with --repo combsmith/acme merge-queue"* ]]
  [[ "$output" != *"--org"* ]]
  [ ! -s "$CALLS" ]
}

# A guard keyed on the token alone misses a case variant on a case-insensitive
# filesystem (macOS) or a renamed copy: detection reads the file's content.
_mq_copy() {
  MQ_DIR="$(mktemp -d)"
  cp "$RULESETS_DIR/merge-queue.json" "$MQ_DIR/MQ.json"
  cp "$RULESETS_DIR/pr-quality.json" "$MQ_DIR/pr-quality.json"
}

@test "apply --org: a renamed copy of merge-queue is refused (content, not token)" {
  _stub_gh
  export RULESETS_LIST='[]'
  _mq_copy
  RULESETS_DIR="$MQ_DIR" run bash "$APPLY" --org MQ
  rm -rf "$MQ_DIR"
  [ "$status" -eq 2 ]
  [[ "$output" == *"repo-level only"* ]]
  [ ! -s "$CALLS" ]
}

@test "apply --org: a merge_queue copy with a non-string name is still refused" {
  _stub_gh
  export RULESETS_LIST='[]'
  _mq_copy
  jq '.name = 7' "$MQ_DIR/MQ.json" > "$MQ_DIR/odd.json"
  RULESETS_DIR="$MQ_DIR" run bash "$APPLY" --org odd
  rm -rf "$MQ_DIR"
  [ "$status" -eq 2 ]
  [[ "$output" == *"repo-level only"* ]]
  [ ! -s "$CALLS" ]
}

@test "apply --org with no name skips a renamed copy of merge-queue" {
  _stub_gh
  export RULESETS_LIST='[]'
  _mq_copy
  RULESETS_DIR="$MQ_DIR" run bash "$APPLY" --org
  rm -rf "$MQ_DIR"
  [ "$status" -eq 0 ]
  [[ "$output" == *"skip 'MQ': repo-level only"* ]]
  if _bodies | jq -e 'select(.name == "merge-queue")' >/dev/null; then false; fi
}

@test "apply --all: a renamed copy of merge-queue is refused" {
  _stub_gh
  export RULESETS_LIST='[]'
  export REPO_LIST='[{"name":"acme","isArchived":false,"isPrivate":false,"hasIssuesEnabled":true}]'
  _mq_copy
  RULESETS_DIR="$MQ_DIR" run bash "$APPLY" --all MQ
  rm -rf "$MQ_DIR"
  [ "$status" -eq 2 ]
  [[ "$output" == *"never applied with --all"* ]]
  [ ! -s "$CALLS" ]
}

@test "apply --repo: a renamed copy of merge-queue is refused for a repo its include does not name" {
  _stub_gh
  export RULESETS_LIST='[]'
  _mq_copy
  RULESETS_DIR="$MQ_DIR" run bash "$APPLY" --repo combsmith/acme MQ
  rm -rf "$MQ_DIR"
  [ "$status" -eq 2 ]
  [[ "$output" == *"does not target combsmith/acme"* ]]
  [ ! -s "$CALLS" ]
}

@test "apply --repo merge-queue: refused for a repo outside \$ORG, whatever its name" {
  _stub_gh
  export RULESETS_LIST='[]'
  run bash "$APPLY" --repo otherorg/.github-private merge-queue
  [ "$status" -eq 2 ]
  [[ "$output" == *"does not target otherorg/.github-private"* ]]
  [ ! -s "$CALLS" ]
}

@test "apply --repo merge-queue: the include match ignores case, as GitHub and the audit do" {
  _stub_gh
  export RULESETS_LIST='[]'
  run bash "$APPLY" --repo combsmith/.GitHub-Private merge-queue
  [ "$status" -eq 0 ]
  _bodies | jq -e 'select(.name == "merge-queue")' >/dev/null
}

@test "apply --repo merge-queue: allowed for the pilot repo its include names" {
  _stub_gh
  export RULESETS_LIST='[]'
  run bash "$APPLY" --repo combsmith/.github-private merge-queue
  [ "$status" -eq 0 ]
  _bodies | jq -e 'select(.name == "merge-queue")' >/dev/null
}

@test "apply --repo merge-queue: allowed for .github, ring 0's second repo (2026-12-30)" {
  _stub_gh
  export RULESETS_LIST='[]'
  run bash "$APPLY" --repo combsmith/.github merge-queue
  [ "$status" -eq 0 ]
  _bodies | jq -e 'select(.name == "merge-queue") | has("conditions") and (.conditions | has("repository_name") | not)' >/dev/null
}

@test "apply --repo merge-queue: allowed for the ring-1 repos TalkTerm and bmad-bgreat-suite (2027-01-01)" {
  _stub_gh
  export RULESETS_LIST='[]'
  local r
  for r in TalkTerm bmad-bgreat-suite; do
    : > "$CALLS"
    run bash "$APPLY" --repo "combsmith/$r" merge-queue
    [ "$status" -eq 0 ]
    _bodies | jq -e 'select(.name == "merge-queue") | has("conditions") and (.conditions | has("repository_name") | not)' >/dev/null
  done
}
