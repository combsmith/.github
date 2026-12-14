#!/usr/bin/env bats
# Regression guard for the AGENTS.md core/on-demand split (#1737, part of #1733).
#
# Every repository's AGENTS.md points at this org AGENTS.md, so an agent that
# follows the pointer loads all of it. The file is kept as a core of the rules
# that apply in every session, under 16 KB. Every other section was moved word
# for word to docs/agents/, and its old heading now holds a one-line pointer
# saying when to read the doc.
#
# These tests pin the four acceptance criteria:
#   1. AGENTS.md stays under 16 KB.
#   2. Every pre-split heading (tests/fixtures/agents-md-split/) still exists in
#      AGENTS.md or a docs/agents/ doc, so no rule is lost.
#   3. docs/agents/README.md maps every pre-split heading to its new place.
#   4. Every relative link and anchor in AGENTS.md and docs/agents/, and every
#      in-repo "AGENTS.md#<anchor>" reference, still resolves.
#
# Pure: reads files in the checkout only. Reuses the structural linter's
# heading extractor and slugifier (scripts/agents-md-lint.sh), so anchors are
# computed the same way the linter computes them.

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
  AGENTS="$REPO_ROOT/AGENTS.md"
  DOCS="$REPO_ROOT/docs/agents"
  HEADINGS="$REPO_ROOT/tests/fixtures/agents-md-split/pre-split-headings.txt"
  # shellcheck source=/dev/null
  source "$REPO_ROOT/scripts/agents-md-lint.sh"
}

# _heading_texts <file>... — the text of every heading outside code fences.
_heading_texts() {
  local f
  for f in "$@"; do
    amdl_extract_headings "$f" | cut -f3
  done
}

# _slugs <file> — every anchor slug GitHub generates for <file>, with the -N
# suffix GitHub adds to a repeated heading.
_slugs() {
  local text slug n
  declare -A seen
  while IFS= read -r text; do
    [[ -n "$text" ]] || continue
    slug="$(amdl_slugify "$text")"
    n="${seen["$slug"]:-0}"
    seen["$slug"]=$((n + 1))
    if [[ "$n" -eq 0 ]]; then
      printf '%s\n' "$slug"
    else
      printf '%s-%s\n' "$slug" "$n"
    fi
  done < <(_heading_texts "$1")
}

# _check_links <file> — print one line per relative link in <file> whose target
# file is missing or whose #anchor matches no heading in the target file.
_check_links() {
  local file="$1" base target path anchor dest
  base="$(dirname -- "$file")"
  while IFS=$'\t' read -r _ target; do
    target="${target%%[[:space:]]*}"
    [[ -n "$target" ]] || continue
    [[ "$target" =~ ^[a-zA-Z][a-zA-Z0-9+.-]*: || "$target" == //* ]] && continue
    path="${target%%#*}"
    anchor=""
    [[ "$target" == *#* ]] && anchor="${target#*#}"
    if [[ -z "$path" ]]; then
      dest="$file"
    else
      dest="$base/$path"
    fi
    if [[ ! -e "$dest" ]]; then
      printf '%s: missing target %s\n' "$file" "$target"
      continue
    fi
    if [[ -n "$anchor" && -f "$dest" && "$dest" == *.md ]]; then
      if ! _slugs "$dest" | grep -qxF -- "${anchor,,}"; then
        printf '%s: dangling anchor %s\n' "$file" "$target"
      fi
    fi
  done < <(amdl_extract_inline_targets "$file")
}

@test "agents-md-split: AGENTS.md is under 16 KB" {
  local size
  size="$(wc -c < "$AGENTS")"
  echo "AGENTS.md is $size bytes"
  [ "$size" -lt 16384 ]
}

@test "agents-md-split: the pre-split heading fixture is present and non-empty" {
  [ -s "$HEADINGS" ]
  [ "$(grep -c '^##' "$HEADINGS")" -gt 50 ]
}

@test "agents-md-split: every pre-split heading still exists in AGENTS.md or docs/agents/" {
  local all missing="" line text
  all="$(_heading_texts "$AGENTS" "$DOCS"/*.md)"
  while IFS= read -r line; do
    text="${line#"${line%%[![:space:]#]*}"}"
    text="${text# }"
    grep -qxF -- "$text" <<<"$all" || missing+="$text"$'\n'
  done < "$HEADINGS"
  if [[ -n "$missing" ]]; then
    printf 'Headings lost in the split:\n%s' "$missing"
    return 1
  fi
}

@test "agents-md-split: docs/agents/README.md maps every pre-split heading" {
  local missing="" line text
  [ -f "$DOCS/README.md" ]
  while IFS= read -r line; do
    text="${line#"${line%%[![:space:]#]*}"}"
    text="${text# }"
    grep -qF -- "| $text |" "$DOCS/README.md" || missing+="$text"$'\n'
  done < "$HEADINGS"
  if [[ -n "$missing" ]]; then
    printf 'Headings with no row in the README map:\n%s' "$missing"
    return 1
  fi
}

@test "agents-md-split: AGENTS.md links every docs/agents topic doc" {
  local doc name missing=""
  for doc in "$DOCS"/*.md; do
    name="$(basename "$doc")"
    [[ "$name" == README.md ]] && continue
    grep -qF "](docs/agents/$name" "$AGENTS" || missing+="$name"$'\n'
  done
  if [[ -n "$missing" ]]; then
    printf 'Topic docs with no pointer in AGENTS.md:\n%s' "$missing"
    return 1
  fi
}

@test "agents-md-split: every topic doc names the AGENTS.md section it came from" {
  local doc missing=""
  for doc in "$DOCS"/*.md; do
    [[ "$(basename "$doc")" == README.md ]] && continue
    grep -qF 'Moved from [`AGENTS.md`]' "$doc" || missing+="$doc"$'\n'
  done
  if [[ -n "$missing" ]]; then
    printf 'Topic docs with no provenance line:\n%s' "$missing"
    return 1
  fi
}

@test "agents-md-split: every relative link and anchor in AGENTS.md and docs/agents resolves" {
  local f out=""
  for f in "$AGENTS" "$DOCS"/*.md; do
    out+="$(_check_links "$f")"
  done
  if [[ -n "$out" ]]; then
    printf '%s\n' "$out"
    return 1
  fi
}

@test "agents-md-split: every in-repo AGENTS.md#<anchor> reference resolves" {
  local slugs refs anchor missing=""
  slugs="$(_slugs "$AGENTS")"
  refs="$(cd "$REPO_ROOT" && git grep -hoE 'AGENTS\.md#[a-z0-9-]+' -- . ':!tests/fixtures' | sort -u)"
  [ -n "$refs" ]
  while IFS= read -r ref; do
    anchor="${ref#AGENTS.md#}"
    grep -qxF -- "$anchor" <<<"$slugs" || missing+="$ref"$'\n'
  done <<<"$refs"
  if [[ -n "$missing" ]]; then
    printf 'Inbound AGENTS.md anchors that no longer resolve:\n%s' "$missing"
    return 1
  fi
}

@test "agents-md-split: AGENTS.md passes the structural linter" {
  run bash "$REPO_ROOT/scripts/agents-md-lint.sh" --scope canonical --mode failing "$AGENTS"
  echo "$output"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}
