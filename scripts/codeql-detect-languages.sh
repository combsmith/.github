#!/usr/bin/env bash
set -euo pipefail
# scripts/codeql-detect-languages.sh — the CodeQL analysis matrix for
# .github/workflows/codeql-reusable.yml (#1689).
#
# Detection: maps the calling repository's languages (the GitHub
# repository-languages API object, `gh api repos/<owner>/<repo>/languages`:
# linguist names to byte counts) to CodeQL language ids, and adds `actions`
# when the repository has a .github/workflows directory. Languages CodeQL
# cannot analyze (Shell, HCL, Dockerfile, ...) are named on stderr and left out.
#
# Override: `--override LIST` replaces detection with the caller's own list,
# split on commas and whitespace (a JSON array of strings is read too), matched
# without case. CodeQL's older names (javascript, typescript, java, kotlin, c,
# cpp) map to the current id. An unknown id fails, so a typo cannot quietly
# drop a language from the scan.
#
# Build modes follow GitHub's default setup: `none` for every language except
# Go, which needs `autobuild`, and java-kotlin when Kotlin is present (detected,
# or `kotlin` or `java-kotlin` in an override): CodeQL analyzes Kotlin only with
# a build, so `none` would silently skip it. The `java-kotlin` id covers Kotlin,
# so naming it explicitly selects `autobuild`; a Java-only repository stays on
# `none` (detected, or `java` in an override). Swift is not offered: CodeQL analyzes it only on
# macOS, and the reusable (and the SARIF filter, which needs bash 4) runs on
# Ubuntu. A Swift repository stays on default setup.
#
# Usage:
#   codeql-detect-languages.sh --languages-json FILE --has-workflows true|false
#   codeql-detect-languages.sh --override LIST
#
# Output (stdout, one line): {"include":[{"language":"…","build_mode":"…"},…]},
# sorted by language and without duplicates — a GitHub Actions matrix.
#
# Fails closed: exits 2 and prints nothing on stdout when an argument is missing
# or unknown, the languages file is not a JSON object of byte counts (an API
# error body included), an override names an unknown or unsupported language,
# or the result names no language at all.

die() {
  echo "codeql-detect-languages: $*" >&2
  exit 2
}

# codeql_id_for_linguist NAME — the CodeQL id for a linguist language name, or
# nothing when CodeQL cannot analyze it here.
codeql_id_for_linguist() {
  case "$1" in
    C | C++) echo c-cpp ;;
    C#) echo csharp ;;
    Go) echo go ;;
    Java | Kotlin) echo java-kotlin ;;
    JavaScript | TypeScript | Vue) echo javascript-typescript ;;
    Python) echo python ;;
    Ruby) echo ruby ;;
    Rust) echo rust ;;
  esac
}

# codeql_id_for_override NAME — the CodeQL id for a name a caller may pass
# (lower case), or nothing when it is not one.
codeql_id_for_override() {
  case "$1" in
    actions) echo actions ;;
    c-cpp | c | cpp) echo c-cpp ;;
    csharp) echo csharp ;;
    go) echo go ;;
    java-kotlin | java | kotlin) echo java-kotlin ;;
    javascript-typescript | javascript | typescript) echo javascript-typescript ;;
    python) echo python ;;
    ruby) echo ruby ;;
    rust) echo rust ;;
  esac
}

# Set when Kotlin was detected or named in an override.
HAS_KOTLIN=false

# build_mode_for ID — the CodeQL build mode default setup uses for ID.
build_mode_for() {
  case "$1" in
    go) echo autobuild ;;
    java-kotlin) if [[ "$HAS_KOTLIN" == true ]]; then echo autobuild; else echo none; fi ;;
    *) echo none ;;
  esac
}

# emit_matrix ID... — print the matrix for the given ids (deduplicated, sorted).
emit_matrix() {
  [[ $# -gt 0 ]] || die "no language CodeQL can analyze: set the reusable's 'languages' input, or keep default setup for this repository"
  local id
  for id in "$@"; do
    printf '%s\t%s\n' "$id" "$(build_mode_for "$id")"
  done | LC_ALL=C sort -u | jq -cRn '{include: [inputs | split("\t") | {language: .[0], build_mode: .[1]}]}'
}

from_override() {
  local list="$1" word id
  local -a words=() ids=()
  if jq -e 'type == "array"' <<< "$list" > /dev/null 2>&1; then
    jq -e 'all(.[]; type == "string")' <<< "$list" > /dev/null || die "override '$list' must be an array of strings"
    mapfile -t words < <(jq -r '.[]' <<< "$list")
  else
    # Commas, newlines and other whitespace all separate; read the whole input.
    read -r -d '' -a words < <(tr ',\n\r\t' '    ' <<< "$list") || true
  fi
  for word in "${words[@]}"; do
    word="${word//[[:space:]]/}"
    [[ -n "$word" ]] || continue
    if [[ "${word,,}" == swift ]]; then
      die "override language 'swift' is not supported: CodeQL analyzes Swift only on macOS, and this workflow runs on Ubuntu"
    fi
    id="$(codeql_id_for_override "${word,,}")"
    [[ -n "$id" ]] || die "override language '$word' is not a CodeQL language id (want: actions, c-cpp, csharp, go, java-kotlin, javascript-typescript, python, ruby, rust)"
    [[ "${word,,}" == kotlin || "${word,,}" == java-kotlin ]] && HAS_KOTLIN=true
    ids+=("$id")
  done
  [[ "${#ids[@]}" -gt 0 ]] || die "override '$list' names no language"
  emit_matrix "${ids[@]}"
}

from_detection() {
  local file="$1" has_workflows="$2" name id
  local -a names=() ids=() skipped=()
  [[ -f "$file" && -r "$file" ]] || die "no languages file at '$file'"
  jq -e 'type == "object" and all(.[]; type == "number")' "$file" > /dev/null 2>&1 \
    || die "'$file' is not a repository-languages object (want linguist names mapped to byte counts)"
  mapfile -t names < <(jq -r 'keys_unsorted[]' "$file")
  for name in "${names[@]}"; do
    id="$(codeql_id_for_linguist "$name")"
    if [[ -n "$id" ]]; then
      [[ "$name" == Kotlin ]] && HAS_KOTLIN=true
      ids+=("$id")
    else
      skipped+=("$name")
    fi
  done
  [[ "$has_workflows" == true ]] && ids+=(actions)
  if [[ "${#skipped[@]}" -gt 0 ]]; then
    local joined
    joined="$(printf '%s, ' "${skipped[@]}")"
    echo "codeql-detect-languages: not analyzed (no CodeQL support here): ${joined%, }" >&2
  fi
  emit_matrix ${ids[@]+"${ids[@]}"}
}

main() {
  local file="" has_workflows="" override="" have_override=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --languages-json) [[ $# -ge 2 ]] || die "--languages-json needs a file"; file="$2"; shift 2 ;;
      --has-workflows) [[ $# -ge 2 ]] || die "--has-workflows needs true or false"; has_workflows="$2"; shift 2 ;;
      --override) [[ $# -ge 2 ]] || die "--override needs a list"; override="$2"; have_override=true; shift 2 ;;
      *) die "unknown argument '$1' (usage: --languages-json FILE --has-workflows true|false | --override LIST)" ;;
    esac
  done
  if [[ "$have_override" == true ]]; then
    from_override "$override"
    return
  fi
  [[ -n "$file" ]] || die "--languages-json is required without --override"
  [[ "$has_workflows" == true || "$has_workflows" == false ]] || die "--has-workflows must be true or false, not '$has_workflows'"
  from_detection "$file" "$has_workflows"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
