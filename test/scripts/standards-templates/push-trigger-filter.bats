#!/usr/bin/env bats
# Guard: no workflow template under standards/workflows/ has a push trigger
# that fires on a merge queue's gh-readonly-queue/<base>/* branches
# (merge-queue ADR §7, .github-private#2998).
#
# GitHub pushes a branch per queued group, so a push trigger with no branch
# filter (a paths filter alone does not count) runs once per group on top of
# the merge_group run (the merge-queue compliance checks proposed in
# combsmith/.github#1842 warn on it). Every template's push trigger must carry a
# `branches` list of literal names (no glob that could match a queue branch)
# or be tag-only.

REPO_ROOT="$(cd -- "${BATS_TEST_DIRNAME}/../../.." && pwd)"
WF_DIR="${REPO_ROOT}/standards/workflows"

# Prints a reason and returns 1 when the file's push trigger can fire on a
# queue branch; returns 0 when there is no push trigger or it is filtered.
push_is_filtered() {
  local f="$1" kind
  kind="$(yq -r '.on | tag' "$f" 2>/dev/null)" || { echo "does not parse"; return 1; }
  case "$kind" in
    '!!str') [ "$(yq -r '.on' "$f")" != "push" ] || { echo "on: push (no filter)"; return 1; }
             return 0 ;;
    '!!seq') if yq -e '.on[] | select(. == "push")' "$f" > /dev/null 2>&1; then
               echo "on: [push] (no filter)"; return 1
             fi
             return 0 ;;
    '!!map') ;;
    '!!null') return 0 ;;
    *) echo "unreadable on: (${kind:-empty})"; return 1 ;;
  esac
  yq -e '.on | has("push")' "$f" > /dev/null 2>&1 || return 0
  if yq -e '.on.push | select(tag == "!!map") | has("branches")' "$f" > /dev/null 2>&1; then
    if yq -r '.on.push.branches | select(. != null) | (select(tag == "!!seq")[] // .)' "$f" | grep -Eq '[*?+[!]|^gh-readonly-queue/'; then
      echo "push.branches has a pattern or name that may match gh-readonly-queue/*"; return 1
    fi
    return 0
  fi
  if yq -e '.on.push | select(tag == "!!map") | (has("tags") or has("tags-ignore")) and (has("branches-ignore") | not)' "$f" > /dev/null 2>&1; then
    return 0
  fi
  echo "push has no branches filter"; return 1
}

@test "every template push trigger is filtered to named branches" {
  local violations=() f why
  for f in "$WF_DIR"/*.yml "$WF_DIR"/*.yaml; do
    [ -f "$f" ] || continue
    why="$(push_is_filtered "$f")" || violations+=("$(basename "$f"): $why")
  done
  if [ "${#violations[@]}" -ne 0 ]; then
    printf 'push trigger fires on queue branches -> %s\n' "${violations[@]}"
    return 1
  fi
}

@test "push_is_filtered rejects unfiltered and paths-only push triggers" {
  local d="${BATS_TEST_TMPDIR}"
  printf 'on: push\n' > "$d/a.yml"
  printf 'on: [push, pull_request]\n' > "$d/b.yml"
  printf 'on:\n  push:\n    paths:\n      - x.yml\n' > "$d/c.yml"
  printf 'on:\n  push:\n    branches: ["**"]\n' > "$d/d.yml"
  printf 'on:\n  push:\n' > "$d/e.yml"
  printf 'on:\n  push:\n    branches: [main+]\n' > "$d/f.yml"
  printf 'on: [push\n' > "$d/g.yml"
  printf 'on:\n  push:\n    branches: "main*"\n' > "$d/h.yml"
  printf 'on:\n  push:\n    branches: [gh-readonly-queue/main/pr-123-abcdef0]\n' > "$d/i.yml"
  printf 'on:\n  push:\n    branches: [main]\n    paths: [x.yml]\n' > "$d/ok1.yml"
  printf 'on:\n  push:\n    branches: main\n' > "$d/ok4.yml"
  printf 'on:\n  push:\n    tags: ["v*"]\n' > "$d/ok2.yml"
  printf 'on:\n  pull_request:\n' > "$d/ok3.yml"
  local f bad=()
  for f in a b c d e f g h i; do push_is_filtered "$d/$f.yml" > /dev/null && bad+=("$f accepted"); done
  for f in ok1 ok2 ok3 ok4; do push_is_filtered "$d/$f.yml" > /dev/null || bad+=("$f rejected"); done
  [ "${#bad[@]}" -eq 0 ] || { printf '%s\n' "${bad[@]}"; return 1; }
}

@test "the guard sees templates with push triggers" {
  # Positive control: the glob must find real templates, including the one
  # this guard was written for.
  [ -f "$WF_DIR/copilot-setup-steps.yml" ]
  yq -e '.on | has("push")' "$WF_DIR/copilot-setup-steps.yml" > /dev/null
}
