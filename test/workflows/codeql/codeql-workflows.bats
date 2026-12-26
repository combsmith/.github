#!/usr/bin/env bats
# combsmith/.github#1696: org-standard CodeQL advanced setup, as a reusable
# (.github/workflows/codeql-reusable.yml) plus a thin caller stub
# (standards/workflows/codeql.yml).
#
# Static guards on the contract the issue depends on:
#   - the reusable fetches its config, model pack and language map from
#     combsmith/.github at its own commit, so a caller runs what its channel pinned;
#   - it installs the first-party trusted-owner model pack before `codeql init`;
#   - it analyzes under the CodeQL tool with default setup's `/language:<id>`
#     categories, so the ruleset's `code_scanning` rule and alert history carry over;
#   - it ends in a gate that fails unless every analysis succeeded;
#   - the stub is a thin, channel-pinned caller that forwards no inputs;
#   - the reusable is registered on the canary rings like every other one;
#   - the live fixture workflow proves the exception against real CodeQL.

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
REUSABLE="$REPO_ROOT/.github/workflows/codeql-reusable.yml"
TEMPLATE="$REPO_ROOT/standards/workflows/codeql.yml"
FIXTURE_WF="$REPO_ROOT/.github/workflows/codeql-trusted-owner-tests.yml"
FIXTURE="$REPO_ROOT/test/workflows/codeql/fixtures/pins.yml.fixture"
RINGS="$REPO_ROOT/standards/canary-rings.json"
SHA_RE='@[0-9a-f]{40}([[:space:]]|$)'

steps_of() { yq -o=json -I=0 ".jobs[\"$1\"].steps" "$REUSABLE"; }

# ---------------------------------------------------------------------------
# Reusable
# ---------------------------------------------------------------------------

@test "reusable: workflow_call only, no default permissions" {
  [ -f "$REUSABLE" ]
  [ "$(yq -r '.on | keys | join(",")' "$REUSABLE")" = "workflow_call" ]
  [ "$(yq -o=json -I=0 '.permissions' "$REUSABLE")" = "{}" ]
}

@test "reusable: declares no workflow_call inputs (the stub forwards nothing)" {
  [ "$(yq -r '.on.workflow_call.inputs // {} | length' "$REUSABLE")" -eq 0 ]
}

@test "reusable: every action is pinned to a full commit SHA" {
  local bad
  bad="$(grep -E '^[[:space:]]*(-[[:space:]]+)?uses:' "$REUSABLE" | grep -vE "$SHA_RE" || true)"
  [ -z "$bad" ] || { echo "unpinned: $bad"; return 1; }
}

@test "reusable: every job has a timeout" {
  [ "$(yq -r '[.jobs[] | select(has("timeout-minutes") | not)] | length' "$REUSABLE")" -eq 0 ]
}

@test "reusable: only the analyze job may write security events" {
  [ "$(yq -r '.jobs.analyze.permissions["security-events"]' "$REUSABLE")" = "write" ]
  [ "$(yq -r '.jobs.analyze.permissions.contents' "$REUSABLE")" = "read" ]
  [ "$(yq -o=json -I=0 '.jobs' "$REUSABLE" | jq '[to_entries[] | select(.key != "analyze") | .value.permissions["security-events"] // empty] | length')" -eq 0 ]
}

@test "reusable: tooling is checked out from combsmith/.github at job.workflow_sha, never a moving ref" {
  local job n
  for job in detect analyze; do
    n="$(steps_of "$job" | jq '[.[] | select(.with.repository == "combsmith/.github")] | length')"
    [ "$n" -eq 1 ] || { echo "$job: $n tooling checkouts"; return 1; }
    steps_of "$job" | jq -e '.[] | select(.with.repository == "combsmith/.github")
      | .with.ref == "${{ job.workflow_sha }}" and .with.path == ".codeql-tooling"
        and .with["persist-credentials"] == false' > /dev/null \
      || { echo "$job: tooling checkout not at job.workflow_sha into .codeql-tooling"; return 1; }
  done
}

@test "reusable: refuses to run when job.workflow_sha is not a commit" {
  local job
  for job in detect analyze; do
    steps_of "$job" | jq -e '.[0].env.WORKFLOW_SHA == "${{ job.workflow_sha }}"
      and (.[0].run | test("\\[0-9a-f\\]\\{40\\}"))' > /dev/null \
      || { echo "$job: first step is not the workflow_sha guard"; return 1; }
  done
}

# #1689 AC 5: run the guard the way the reusable does — the step's own `run`
# script with WORKFLOW_SHA set as `job.workflow_sha` would set it — not a grep.
@test "reusable: the job.workflow_sha guard accepts only a full lowercase commit SHA, in every job" {
  local job script v
  for job in detect analyze CodeQL; do
    [ "$(steps_of "$job" | jq -r '.[0].env.WORKFLOW_SHA')" = '${{ job.workflow_sha }}' ] \
      || { echo "$job: first step does not read job.workflow_sha"; return 1; }
    script="$(steps_of "$job" | jq -r '.[0].run')"
    run env WORKFLOW_SHA=0123456789abcdef0123456789abcdef01234567 bash -e -c "$script"
    [ "$status" -eq 0 ] || { echo "$job: rejected a commit SHA: $output"; return 1; }
    # Empty (an unresolved expression), short, uppercase, a channel tag, a branch,
    # an unexpanded expression and a SHA with trailing text all fail closed.
    for v in "" 0123456 0123456789ABCDEF0123456789ABCDEF01234567 codeql/v1-stable main \
             '${{ job.workflow_sha }}' "0123456789abcdef0123456789abcdef01234567 x" \
             0123456789abcdef0123456789abcdef012345678; do
      run env WORKFLOW_SHA="$v" bash -e -c "$script"
      [ "$status" -ne 0 ] || { echo "$job: accepted WORKFLOW_SHA='$v'"; return 1; }
      [[ "$output" == *"::error::"* ]] || { echo "$job: no ::error:: for '$v'"; return 1; }
    done
  done
}

# #1689 AC 4/5: Dependabot (github-actions, directory "/") tracks an action pin by
# the release tag in its trailing comment. A CodeQL *bundle* tag
# (codeql-bundle-v2.x) is not an action release, so such a pin is never bumped.
@test "reusable: github/codeql-action steps share one SHA annotated with an action release tag" {
  local pins
  pins="$(grep -E '^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*github/codeql-action/' "$REUSABLE")"
  [ -n "$pins" ]
  local bad
  bad="$(grep -vE 'github/codeql-action/(init|analyze)@[0-9a-f]{40} # v[0-9]+\.[0-9]+\.[0-9]+$' <<< "$pins" || true)"
  [ -z "$bad" ] || { echo "not SHA + '# vX.Y.Z': $bad"; return 1; }
  [ "$(sed -E 's/.*@([0-9a-f]{40}) # (v[0-9.]+)$/\1 \2/' <<< "$pins" | sort -u | wc -l)" -eq 1 ]
}

@test "fixture workflow: proves the exception on the reusable's own codeql-action commit" {
  local want got
  want="$(grep -Eo 'github/codeql-action/[a-z-]+@[0-9a-f]{40} # v[0-9.]+' "$REUSABLE" | sed 's#.*@##' | sort -u)"
  got="$(grep -Eo 'github/codeql-action/[a-z-]+@[0-9a-f]{40}.*' "$FIXTURE_WF" | sed 's#.*@##' | sort -u)"
  [ -n "$want" ] && [ "$got" = "$want" ] || { echo "reusable: $want / fixture: $got"; return 1; }
}

# The CI step that checks the pin against the GitHub API, run against a fake gh.
# _pin_setup [NAME] copies every live workflow into a fresh $PIN_WORK (one per
# NAME, so a second setup in a test starts clean) and writes a fake gh that
# resolves the refs listed in $PIN_BIN/refs ("<ref> <commit>" per line) and
# knows nothing else. The live pin is registered as its own tag's commit.
_pin_setup() {
  PIN_WORK="$BATS_TEST_TMPDIR/pin-${1:-a}"
  PIN_BIN="$BATS_TEST_TMPDIR/pinbin-${1:-a}"
  [ ! -e "$PIN_WORK" ] || { echo "_pin_setup: $PIN_WORK already exists"; return 1; }
  PIN_SCRIPT="$(yq -r '.jobs[].steps[] | select(.name == "Verify the codeql-action pin against its release tag") | .run' \
    "$REPO_ROOT/.github/workflows/codeql-advanced-tests.yml")"
  [ -n "$PIN_SCRIPT" ] && [ "$PIN_SCRIPT" != "null" ] \
    || { echo "_pin_setup: 'Verify the codeql-action pin against its release tag' step not found in codeql-advanced-tests.yml"; return 1; }
  mkdir -p "$PIN_WORK/.github" "$PIN_BIN"
  cp -R "$REPO_ROOT/.github/workflows" "$PIN_WORK/.github/workflows"
  PIN_SHA="$(grep -Eo 'github/codeql-action/init@[0-9a-f]{40}' "$REUSABLE" | head -1 | sed 's#.*@##')"
  PIN_TAG="$(grep -E 'github/codeql-action/init@' "$REUSABLE" | head -1 | sed -E 's/.*# (v[0-9.]+)$/\1/')"
  printf '%s %s\n%s %s\n' "$PIN_TAG" "$PIN_SHA" "$PIN_SHA" "$PIN_SHA" > "$PIN_BIN/refs"
  cat > "$PIN_BIN/gh" <<'GH'
#!/usr/bin/env bash
dir="$(cd "$(dirname "$0")" && pwd)"
case "$1 $2" in
  "api repos/github/codeql-action/commits/"*)
    ref="${2#repos/github/codeql-action/commits/}"
    commit="$(awk -v r="$ref" '$1 == r { print $2 }' "$dir/refs")"
    [ -n "$commit" ] && { echo "$commit"; exit 0; } ;;
esac
echo "gh: not found: $*" >&2
exit 1
GH
  chmod +x "$PIN_BIN/gh"
}

_pin_check() { run env PATH="$PIN_BIN:$PATH" bash -e -c "cd '$PIN_WORK' && $PIN_SCRIPT"; }

# _pin_edit FILE SED — rewrite a copied workflow in place (portable sed -i).
_pin_edit() {
  local f="$PIN_WORK/.github/workflows/$1"
  sed -E "$2" "$f" > "$f.tmp" && mv "$f.tmp" "$f"
}

@test "ci: the codeql-action pin check passes on the live pins and reads every workflow that uses the action" {
  _pin_setup
  _pin_check
  [ "$status" -eq 0 ] || { echo "rejected the live pins: $output"; return 1; }
  local wf
  for wf in codeql.yml codeql-reusable.yml codeql-trusted-owner-tests.yml; do
    grep -Fq "scanned .github/workflows/$wf" <<< "$output" || { echo "did not read $wf: $output"; return 1; }
  done
}

@test "ci: the codeql-action pin check rejects a pin whose tag resolves elsewhere" {
  _pin_setup
  printf '%s %s\n%s %s\n' "$PIN_TAG" ffffffffffffffffffffffffffffffffffffffff "$PIN_SHA" "$PIN_SHA" > "$PIN_BIN/refs"
  _pin_check
  [ "$status" -ne 0 ] || { echo "accepted a pin whose tag resolves elsewhere"; return 1; }
  grep -Fq "but $PIN_TAG resolves to ffffffffffffffffffffffffffffffffffffffff" <<< "$output" \
    || { echo "failed on something other than the tag/commit comparison: $output"; return 1; }
}

@test "ci: the codeql-action pin check rejects an unannotated pin" {
  _pin_setup
  _pin_edit codeql-reusable.yml 's/(codeql-action\/init@[0-9a-f]{40}) # v[0-9.]+/\1/'
  _pin_check
  [ "$status" -ne 0 ] || { echo "accepted an unannotated pin"; return 1; }
}

# #1817: codeql.yml carried a CodeQL bundle tag, so Dependabot walked it onto
# untagged dev commits. The check must read codeql.yml and refuse that comment.
@test "ci: the codeql-action pin check rejects a codeql-bundle tag comment in codeql.yml" {
  _pin_setup
  _pin_edit codeql.yml 's/(codeql-action\/init@[0-9a-f]{40}) # v[0-9.]+/\1 # codeql-bundle-v2.27.0/'
  grep -Fq '# codeql-bundle-v2.27.0' "$PIN_WORK/.github/workflows/codeql.yml"
  _pin_check
  [ "$status" -ne 0 ] || { echo "accepted a bundle-tag comment in codeql.yml"; return 1; }
  grep -Fq "codeql-action pin is not '<sha> # vX.Y.Z': .github/workflows/codeql.yml:" <<< "$output" \
    || { echo "not rejected by the format rule: $output"; return 1; }
}

# #1817: a split Dependabot bump (#1799, #1801) leaves the uses on two commits,
# each a valid release on its own. The check must refuse the mix, in codeql.yml
# and in any other workflow that starts using the action.
@test "ci: the codeql-action pin check rejects uses on more than one commit" {
  local other=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  _pin_setup
  printf 'v9.9.9 %s\n%s %s\n' "$other" "$other" "$other" >> "$PIN_BIN/refs"
  _pin_edit codeql.yml "s/(codeql-action\/analyze@)[0-9a-f]{40} # v[0-9.]+/\1$other # v9.9.9/"
  grep -Fq "analyze@$other # v9.9.9" "$PIN_WORK/.github/workflows/codeql.yml"
  _pin_check
  [ "$status" -ne 0 ] || { echo "accepted mixed SHAs in codeql.yml"; return 1; }
  grep -Fq 'more than one commit' <<< "$output" || { echo "wrong failure: $output"; return 1; }

  _pin_setup new-workflow
  grep -Fq "$other" "$PIN_WORK/.github/workflows/codeql.yml" && { echo "second setup is not clean"; return 1; }
  printf 'v9.9.9 %s\n%s %s\n' "$other" "$other" "$other" >> "$PIN_BIN/refs"
  printf 'jobs:\n  a:\n    steps:\n      - uses: github/codeql-action/init@%s # v9.9.9\n' "$other" \
    > "$PIN_WORK/.github/workflows/zz-new-codeql-user.yml"
  _pin_check
  [ "$status" -ne 0 ] || { echo "accepted a new workflow on another commit"; return 1; }
  grep -Fq 'zz-new-codeql-user.yml' <<< "$output" || { echo "did not read the new workflow: $output"; return 1; }

  # A quoted uses value is still a use.
  _pin_setup quoted
  printf 'v9.9.9 %s\n%s %s\n' "$other" "$other" "$other" >> "$PIN_BIN/refs"
  printf 'jobs:\n  a:\n    steps:\n      - uses: "github/codeql-action/init@%s" # v9.9.9\n' "$other" \
    > "$PIN_WORK/.github/workflows/zz-quoted.yml"
  _pin_check
  [ "$status" -ne 0 ] || { echo "accepted a quoted use on another commit"; return 1; }
  grep -Fq 'more than one commit' <<< "$output" || { echo "wrong failure for a quoted use: $output"; return 1; }

  # A reference that appears only inside the uses value's trailing comment is
  # not the pin: the value itself (@v4) must be rejected.
  local sha
  sha="$PIN_SHA"
  _pin_setup comment
  printf 'jobs:\n  a:\n    steps:\n      - uses: "github/codeql-action/init@v4" # github/codeql-action/init@%s # v9.9.9\n' "$sha" \
    > "$PIN_WORK/.github/workflows/zz-comment.yml"
  _pin_check
  [ "$status" -ne 0 ] || { echo "accepted a pin that exists only in a comment"; return 1; }
  grep -Fq 'not' <<< "$output" || { echo "wrong failure for comment pin: $output"; return 1; }
}

# Other valid YAML spellings of a `uses` entry are discovered and fail closed,
# not skipped. One fixture per spelling, so a regression in either is caught:
# each must be rejected by an error line that names its own file.
_pin_rejects_form() {
  local name="$1" body="$2"
  _pin_setup "$name"
  printf 'jobs:\n  a:\n    steps:\n%s\n' "$body" > "$PIN_WORK/.github/workflows/$name.yml"
  _pin_check
  [ "$status" -ne 0 ] || { echo "skipped the $name spelling of uses: $output"; return 1; }
  grep -E "^::error::.*\.github/workflows/$name\.yml:" <<< "$output" \
    || { echo "no error line names $name.yml: $output"; return 1; }
}

# A quoted key is a supported spelling: it must be discovered and parsed, so a
# quoted-key use on a second commit is refused as a mix, and @v4 as a bad pin.
@test "ci: the codeql-action pin check discovers and parses a quoted uses key" {
  local other=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  _pin_setup
  printf 'v9.9.9 %s\n%s %s\n' "$other" "$other" "$other" >> "$PIN_BIN/refs"
  printf 'jobs:\n  a:\n    steps:\n      - "uses": github/codeql-action/init@%s # v9.9.9\n' "$other" \
    > "$PIN_WORK/.github/workflows/zz-quoted-key.yml"
  _pin_check
  [ "$status" -ne 0 ] || { echo "accepted a quoted-key use on another commit"; return 1; }
  grep -Fq 'more than one commit' <<< "$output" || { echo "quoted key not parsed: $output"; return 1; }
  grep -Fq "zz-quoted-key.yml:" <<< "$output" || { echo "quoted key not listed: $output"; return 1; }
  _pin_rejects_form zz-quoted-key-v4 "      - 'uses': github/codeql-action/init@v4"
}

# The first _pin_setup only reads the live $PIN_SHA/$PIN_TAG, so the fixture
# below is a valid pin whose only fault is its spelling.
@test "ci: the codeql-action pin check discovers and rejects a flow-mapping uses" {
  _pin_setup sha
  _pin_rejects_form zz-flow-mapping "      - { uses: github/codeql-action/init@$PIN_SHA } # $PIN_TAG"
}

@test "ci: the codeql-action pin check discovers flow mappings past a '#' and in flow sequences" {
  _pin_setup sha
  _pin_rejects_form zz-flow-hash "      - { name: \"C# init\", uses: github/codeql-action/init@$PIN_SHA } # $PIN_TAG"
  _pin_rejects_form zz-flow-seq "      - [uses: github/codeql-action/autobuild@$PIN_SHA] # $PIN_TAG"
}

# A YAML anchor holding the action, aliased into `uses`, is a use the check
# cannot read; the anchor line is discovered and rejected.
@test "ci: the codeql-action pin check discovers and rejects an anchored action aliased into uses" {
  _pin_setup sha
  _pin_rejects_form zz-anchor "      - env: { PIN: &init github/codeql-action/init@$PIN_SHA }
        run: 'true'
      - uses: *init"
  _pin_rejects_form zz-anchor-next "      - env:
          PIN: &init
            github/codeql-action/init@$PIN_SHA
        run: 'true'
      - uses: *init"
}

# An explicit `? uses` key with its value on the next line is still a use.
@test "ci: the codeql-action pin check discovers and rejects an explicit-key uses" {
  _pin_setup sha
  _pin_rejects_form zz-explicit-key "      - ? uses
        : github/codeql-action/init@$PIN_SHA # $PIN_TAG"
}

# GitHub resolves owner/repo case-insensitively: a mixed-case use is a use.
@test "ci: the codeql-action pin check discovers and rejects a mixed-case action name" {
  _pin_setup sha
  _pin_rejects_form zz-case "      - uses: GitHub/CodeQL-Action/analyze@$PIN_SHA # $PIN_TAG"
}

@test "ci: the codeql-action pin check discovers and rejects a multiline uses value" {
  _pin_setup sha
  _pin_rejects_form zz-multiline-plain "      - uses:
          github/codeql-action/init@$PIN_SHA # $PIN_TAG"
  _pin_rejects_form zz-multiline-folded "      - uses: >-
          github/codeql-action/init@$PIN_SHA"
}

# A step name or run line that only mentions the action is not a use: it must
# not be discovered, so the strict pin check does not reject a valid workflow.
@test "ci: the codeql-action pin check ignores lines that only mention the action" {
  _pin_setup
  printf 'jobs:\n  a:\n    steps:\n      - name: Pin github/codeql-action/init@v4 check\n        run: echo github/codeql-action/init@v4\n      - run: |\n          echo "github/codeql-action/analyze@v4"\n' \
    > "$PIN_WORK/.github/workflows/zz-mention.yml"
  _pin_check
  [ "$status" -eq 0 ] || { echo "a mention-only line failed the check: $output"; return 1; }
  grep -Fq 'zz-mention.yml' <<< "$output" && { echo "discovered a mention-only workflow: $output"; return 1; }
  grep -Fq 'scanned .github/workflows/codeql.yml' <<< "$output" || { echo "did not read codeql.yml: $output"; return 1; }
}

# YAML-escaped spellings decode to a `uses` the check cannot read: fail closed.
@test "ci: the codeql-action pin check discovers and rejects YAML-escaped uses spellings" {
  _pin_setup sha
  _pin_rejects_form zz-esc-key "      - \"\\x75ses\": github/codeql-action/init@$PIN_SHA # $PIN_TAG"
  _pin_rejects_form zz-esc-value "      - uses: \"github\\/codeql-action/init@$PIN_SHA\" # $PIN_TAG"
}

@test "ci: the codeql-action pin check rejects an escaped continuation value and a multiline flow mapping" {
  _pin_setup sha
  _pin_rejects_form zz-esc-cont "      - uses:
          \"github\\/codeql-action/init@$PIN_SHA\" # $PIN_TAG"
  _pin_rejects_form zz-flow-multiline "      - { name: x,
          other: y, uses: github/codeql-action/init@$PIN_SHA } # $PIN_TAG"
}

# Script text in a block scalar is not a YAML key; a uses key whose value is a
# block scalar still fails closed.
@test "ci: the codeql-action pin check ignores uses text inside run block scalars" {
  _pin_setup
  printf 'jobs:\n  a:\n    steps:\n      - run: |\n          cat <<EOF\n            uses: github/codeql-action/init@v4\n          EOF\n      - name: after\n        run: "true"\n' \
    > "$PIN_WORK/.github/workflows/zz-heredoc.yml"
  _pin_check
  [ "$status" -eq 0 ] || { echo "block-scalar script text failed the check: $output"; return 1; }
  grep -Fq 'zz-heredoc.yml' <<< "$output" && { echo "discovered script text: $output"; return 1; }
  _pin_rejects_form zz-uses-block "      - uses: |
          github/codeql-action/init@$PIN_SHA"
}

@test "reusable: languages come from scripts/codeql-languages.sh into a matrix" {
  [ "$(yq -r '.jobs.detect.outputs.matrix' "$REUSABLE")" = '${{ steps.languages.outputs.matrix }}' ]
  steps_of detect | jq -e '.[] | select(.id == "languages") | .run | test("codeql-languages\\.sh")' > /dev/null
  [ "$(yq -r '.jobs.analyze.strategy.matrix.include' "$REUSABLE")" = '${{ fromJSON(needs.detect.outputs.matrix) }}' ]
  [ "$(yq -r '.jobs.analyze.strategy["fail-fast"]' "$REUSABLE")" = "false" ]
}

@test "reusable: the model pack is installed before codeql init, with the shared installer" {
  local steps install_idx init_idx
  steps="$(steps_of analyze)"
  install_idx="$(jq '[.[] | (.run // "") | test("codeql-install-model-pack\\.sh")] | index(true)' <<< "$steps")"
  init_idx="$(jq '[.[] | (.uses // "") | startswith("github/codeql-action/init@")] | index(true)' <<< "$steps")"
  [ "$install_idx" != "null" ] && [ "$init_idx" != "null" ]
  [ "$install_idx" -lt "$init_idx" ]
}

@test "reusable: init uses the central config and the matrix language and build mode" {
  steps_of analyze | jq -e '.[] | select((.uses // "") | startswith("github/codeql-action/init@")) | .with
    | .languages == "${{ matrix.language }}"
      and .["build-mode"] == "${{ matrix.build-mode }}"
      and .["config-file"] == "./.codeql-tooling/standards/codeql/codeql-config.yml"
      and (has("queries") | not)' > /dev/null
}

@test "reusable: analyze uploads under default setup's /language:<id> category" {
  steps_of analyze | jq -e '.[] | select((.uses // "") | startswith("github/codeql-action/analyze@")) | .with
    | .category == "/language:${{ matrix.language }}"' > /dev/null
}

@test "reusable: a CodeQL gate job fails unless detect and analyze both succeeded" {
  [ "$(yq -r '.jobs.CodeQL.name' "$REUSABLE")" = "CodeQL" ]
  [ "$(yq -r '.jobs.CodeQL.if' "$REUSABLE")" = "always()" ]
  [ "$(yq -r '.jobs.CodeQL.needs | join(",")' "$REUSABLE")" = "detect,analyze" ]
  # The verdict is a sourceable function; the step sources it and passes the facts.
  local run
  run="$(yq -o=json -I=0 '.jobs.CodeQL.steps[]' "$REPO_ROOT/.github/workflows/codeql-reusable.yml" | jq -r 'select(.id == "gate") | .run')"
  [[ "$run" == *"source .codeql-tooling/scripts/lib/codeql-gate.sh"* ]]
  [[ "$run" == *'codeql_gate_verdict "${DETECT_RESULT}" "${ANALYZE_RESULT}"'* ]]
  local work="$BATS_TEST_TMPDIR/gate" d a want got
  mkdir -p "$work"
  ln -s "$REPO_ROOT" "$work/.codeql-tooling"
  for d in success failure cancelled skipped; do
    for a in success failure cancelled skipped; do
      want=1; [ "$d" = success ] && [ "$a" = success ] && want=0
      (cd "$work" && DETECT_RESULT="$d" ANALYZE_RESULT="$a" bash -e -c "$run" > /dev/null 2>&1) && got=0 || got=1
      [ "$got" -eq "$want" ] || { echo "detect=$d analyze=$a → $got (want $want)"; return 1; }
    done
  done
}

@test "reusable: the detect step's script runs the language map on the API response" {
  # Run the real step against a fake gh and a tooling dir pointing at this repo.
  local work="$BATS_TEST_TMPDIR/detect" bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$work" "$bin"
  ln -s "$REPO_ROOT" "$work/.codeql-tooling"
  touch "$work/app.py"  # the analyzed tree holds Python, as the API says
  cat > "$bin/gh" <<'GH'
#!/usr/bin/env bash
[ "$1 $2" = "api repos/combsmith/worldchest/languages" ] || { echo "unexpected: $*" >&2; exit 1; }
echo '{"Python": 10, "Shell": 2}'
GH
  chmod +x "$bin/gh"
  local script
  script="$(steps_of detect | jq -r '.[] | select(.id == "languages") | .run')"
  : > "$work/out"
  (cd "$work" && PATH="$bin:$PATH" REPO=combsmith/worldchest RUNNER_TEMP="$work" GITHUB_OUTPUT="$work/out" bash -e -c "$script")
  grep -qx 'matrix=\[{"language":"actions","build-mode":"none"},{"language":"python","build-mode":"none"}\]' "$work/out"
}

# ---------------------------------------------------------------------------
# Caller stub template
# ---------------------------------------------------------------------------

@test "stub: calls the reusable at the codeql/v1-stable channel with the first-party marker" {
  [ -f "$TEMPLATE" ]
  grep -qE '^    uses: combsmith/\.github/\.github/workflows/codeql-reusable\.yml@codeql/v1-stable  # NOSONAR\(githubactions:S7637\) first-party channel ref$' "$TEMPLATE"
  [ "$(grep -cE '^[[:space:]]*(-[[:space:]]+)?uses:' "$TEMPLATE")" -eq 1 ]
}

# Maintainer decision 2026-12-10 (#1689): the caller job is named `CodeQL` and
# the reusable's final job is `CodeQL`, so the check context is `CodeQL / CodeQL`.
@test "stub: the caller job is named CodeQL, so the gate reports as 'CodeQL / CodeQL'" {
  [ "$(yq -r '.jobs.codeql.name' "$TEMPLATE")" = "CodeQL" ]
  [ "$(yq -r '.jobs.CodeQL.name' "$REUSABLE")" = "CodeQL" ]
  grep -qF 'CodeQL / CodeQL' "$TEMPLATE"
}

@test "stub: forwards no inputs and no secrets (channel-skew guardrail)" {
  [ "$(yq -r '.jobs.codeql | has("with")' "$TEMPLATE")" = "false" ]
  [ "$(yq -r '.jobs.codeql | has("secrets")' "$TEMPLATE")" = "false" ]
}

@test "stub: triggers on push to main, pull_request, merge_group and a weekly schedule" {
  [ "$(yq -r '.on | keys | sort | join(",")' "$TEMPLATE")" = "merge_group,pull_request,push,schedule" ]
  [ "$(yq -r '.on.push.branches | join(",")' "$TEMPLATE")" = "main" ]
  [ "$(yq -r '.on.schedule | length' "$TEMPLATE")" -eq 1 ]
  # No paths filter: the required CodeQL context must always report.
  [ "$(yq -r '[.on[] | select(type == "!!map") | has("paths")] | any' "$TEMPLATE")" = "false" ]
}

@test "stub: top-level permissions {} and job permissions that cover the reusable" {
  [ "$(yq -o=json -I=0 '.permissions' "$TEMPLATE")" = "{}" ]
  [ "$(yq -o=json -I=0 '.jobs.codeql.permissions' "$TEMPLATE")" = '{"actions":"read","contents":"read","security-events":"write"}' ]
}

@test "stub: the schedule minute is not on the hour" {
  local cron
  cron="$(yq -r '.on.schedule[0].cron' "$TEMPLATE")"
  [ "${cron%% *}" != "0" ]
}

# ---------------------------------------------------------------------------
# Canary-ring registration
# ---------------------------------------------------------------------------

@test "rings: codeql is a registered agent hosted in combsmith/.github" {
  [ "$(jq -r '.agents.codeql.host' "$RINGS")" = "combsmith/.github" ]
  [ "$(jq -r '.agents.codeql.reusable' "$RINGS")" = ".github/workflows/codeql-reusable.yml" ]
  [ "$(jq -r '.agents.codeql.rings | map(.channel) | join(",")' "$RINGS")" = "next,ring0,ring1,stable" ]
  # Everything the reusable fetches at job.workflow_sha is part of the agent ref.
  local p
  for p in scripts/codeql-languages.sh scripts/codeql-install-model-pack.sh standards/codeql/; do
    jq -e --arg p "$p" '.agents.codeql.agent_ref_paths | index($p) != null' "$RINGS" > /dev/null \
      || { echo "missing agent_ref_path $p"; return 1; }
  done
}

@test "rings: every named codeql ring member is a stub consumer (no inline-workflow repos)" {
  # A member that does not run the stub (an inline meta-repo, or a repo still on
  # default setup) never executes the candidate. The inline repos' workflow is
  # also named `CodeQL`, so it would give the gate a baseline the candidate can
  # never sample, and promotion would stall.
  local members m
  members="$(jq -r '.agents.codeql.rings[].members[] | select(. != "*")' "$RINGS")"
  [ -n "$members" ]
  while IFS= read -r m; do
    bash -c 'source "$1"; codeql_uses_org_stub "$2"' _ "$REPO_ROOT/scripts/lib/codeql-advanced.sh" "$m" \
      || { echo "ring member $m is not a CodeQL stub consumer"; return 1; }
  done <<< "$members"
}

@test "rings: canary-rollout.yml offers codeql in its agent enum" {
  yq -r '.on.workflow_dispatch.inputs.agent.options[]' "$REPO_ROOT/.github/workflows/canary-rollout.yml" | grep -qx codeql
}

# ---------------------------------------------------------------------------
# Live fixture proof (AC 2)
# ---------------------------------------------------------------------------

@test "fixture: holds first-party and third-party tag pins, as steps and reusable jobs" {
  [ -f "$FIXTURE" ]
  grep -qE 'uses: combsmith/[^@]+\.yml@' "$FIXTURE"
  grep -qE 'uses: combsmith/[^/@]+@v' "$FIXTURE"
  grep -qE 'uses: octo-third-party/[^@]+\.yml@' "$FIXTURE"
  grep -qE 'uses: octo-third-party/[^/@]+@v' "$FIXTURE"
}

@test "fixture workflow: runs with and without the pack and installs it with the shared installer" {
  [ -f "$FIXTURE_WF" ]
  [ "$(yq -r '.jobs.prove.strategy.matrix.pack | join(",")' "$FIXTURE_WF")" = "with,without" ]
  yq -o=json -I=0 '.jobs.prove.steps' "$FIXTURE_WF" \
    | jq -e '.[] | select((.run // "") | test("codeql-install-model-pack\\.sh")) | .if == "matrix.pack == '"'"'with'"'"'"' > /dev/null
  yq -o=json -I=0 '.jobs.prove.steps' "$FIXTURE_WF" \
    | jq -e '.[] | select((.uses // "") | startswith("github/codeql-action/init@")) | .with["config-file"] == "./.codeql-tooling/standards/codeql/codeql-config.yml"' > /dev/null
}

@test "fixture workflow: diff-informed analysis is off, so the PR diff cannot drop fixture results" {
  # The fixture is copied into the workspace and is never in a PR's diff. With
  # diff-informed analysis on, the CodeQL Action could filter out every result.
  [ "$(yq -r '.jobs.prove.env.CODEQL_ACTION_DIFF_INFORMED_QUERIES' "$FIXTURE_WF")" = "false" ]
}

@test "fixture workflow: the assertion step accepts the expected SARIF and rejects the rest" {
  local script
  script="$(yq -r '.jobs.prove.steps[] | select(.name == "Assert which unpinned-tag results fired") | .run' "$FIXTURE_WF")"
  [ -n "$script" ] && [ "$script" != "null" ]
  sarif() {  # <file> <owner>...
    local f="$1"; shift
    jq -n --args '{runs: [{results: [$ARGS.positional[] | {ruleId: "actions/unpinned-tag",
      message: {text: ("Unpinned 3rd party Action '"'"'f'"'"' step [Uses Step](1) uses '"'"'" + . + "/x'"'"' with ref '"'"'v1'"'"', not a pinned commit hash")}}]}]}' "$@" > "$f"
  }
  local s="$BATS_TEST_TMPDIR/s.sarif"
  check() {  # <pack> <want-status> <owner>...
    local pack="$1" want="$2"; shift 2
    sarif "$s" "$@"
    run env PACK="$pack" SARIF="$s" bash -e -c "$script"
    if [ "$want" = pass ]; then [ "$status" -eq 0 ]; else [ "$status" -ne 0 ]; fi \
      || { echo "pack=$pack owners=[$*] → status $status (want $want): $output"; return 1; }
  }
  # with: both third-party pins fire and no first-party one → pass.
  check with pass octo-third-party octo-third-party
  check with fail octo-third-party octo-third-party combsmith
  check with fail octo-third-party
  check with fail
  # A case-variant owner is the same GitHub owner and must not slip through.
  check with fail octo-third-party octo-third-party CombSmith
  # without: both kinds fire (the control proves the fixture triggers the query).
  check without pass octo-third-party octo-third-party combsmith combsmith
  check without fail octo-third-party octo-third-party combsmith
  check without fail octo-third-party octo-third-party
  check bogus fail octo-third-party octo-third-party
}
