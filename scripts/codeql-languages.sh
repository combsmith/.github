#!/usr/bin/env bash
set -euo pipefail
# scripts/codeql-languages.sh — turn a repo's GitHub language breakdown into the
# CodeQL analysis matrix of the org-standard reusable (#1696).
#
# Usage: codeql-languages.sh [LANGUAGES_JSON [TREE_DIR]]
#   LANGUAGES_JSON  the body of `GET /repos/{owner}/{repo}/languages`, a JSON
#                   object of Linguist language name -> bytes (default: stdin).
#                   That endpoint reports the DEFAULT branch, not the ref under
#                   analysis.
#   TREE_DIR        a checkout of the ref under analysis. Languages whose source
#                   files it holds are added to the API's, so a PR that introduces
#                   a language is scanned for it too.
#
# Prints one line: a JSON array of {"language", "build-mode"} objects, for
# `strategy.matrix.include` in .github/workflows/codeql-reusable.yml.
#   - `actions` is always first: every repo that carries the org's workflows
#     has something for it to scan, as default setup does.
#   - Each other entry is a detected language CodeQL can analyze on a Linux
#     runner, under its CodeQL id, sorted by id and listed once (TypeScript and
#     JavaScript are one entry, C and C++ are one entry).
#   - Swift is left out with a notice on stderr: it needs a macOS runner and a
#     manual build, which a fleet-wide reusable cannot supply.
#
# Fails closed (exit 2, nothing on stdout) when the input is not a JSON object
# of numbers. An empty matrix would let the CodeQL gate pass on a repo that
# nothing scanned.

die() {
  echo "codeql-languages: $*" >&2
  exit 2
}

# tree_languages <dir> — print a JSON object (name -> 1) of the Linguist names of
# the CodeQL-supported languages whose source files <dir> holds, by extension.
# Vendored and tooling directories are not read.
tree_languages() {
  local dir="$1" paths exts
  # Capture find on its own so a traversal failure (an unreadable subtree) fails
  # closed instead of yielding a partial map that would drop a held language.
  paths="$(find "$dir" \( -name .git -o -name node_modules -o -name .codeql-tooling -o -name vendor \) -prune -o -type f -name '*.*' -print 2> /dev/null)" \
    || return 1
  exts="$(sed -E 's/.*\.([^./]+)$/\1/' <<< "$paths" | tr 'A-Z' 'a-z' | sort -u)" || return 1
  jq -Rn -c '
    {c:"C", h:"C", cpp:"C++", cc:"C++", cxx:"C++", hpp:"C++", "c++":"C++", "h++":"C++", hh:"C++", hxx:"C++", cp:"C++", tpp:"C++", ipp:"C++", cs:"C#", go:"Go",
     java:"Java", kt:"Kotlin", kts:"Kotlin", js:"JavaScript", jsx:"JavaScript",
     mjs:"JavaScript", cjs:"JavaScript", ts:"TypeScript", tsx:"TSX", vue:"Vue",
     py:"Python", rb:"Ruby", erb:"Ruby", rs:"Rust", swift:"Swift"} as $map
    | [inputs | select(. != "") | $map[.] // empty] | unique | map({key: ., value: 1}) | from_entries' <<< "$exts"
}

main() {
  [[ $# -le 2 ]] || die "usage: codeql-languages.sh [LANGUAGES_JSON [TREE_DIR]]"
  local input tree=""
  if [[ $# -eq 2 ]]; then
    tree="$2"
    [[ -d "$tree" ]] || die "no tree directory at '$tree'"
  fi
  if [[ $# -ge 1 ]]; then
    [[ -f "$1" && -r "$1" ]] || die "no languages file at '$1'"
    input="$(cat -- "$1")"
  else
    input="$(cat)"
  fi

  jq -e 'type == "object" and all(.[]; type == "number")' <<< "$input" > /dev/null 2>&1 \
    || die "input is not a JSON object of language name -> bytes"

  if [[ -n "$tree" ]]; then
    # The ref under analysis wins: an API language whose CodeQL id the tree no
    # longer holds (a PR removed its last source file) is dropped, since an
    # analysis with nothing to extract fails. Names CodeQL does not map are kept
    # (they add nothing to the matrix).
    local held_json
    held_json="$(tree_languages "$tree")" || die "could not read the source tree at '$tree'"
    input="$(jq -c --argjson tree "$held_json" '
      def cid: {"C":"c-cpp","C++":"c-cpp","C#":"csharp","Go":"go","Java":"java-kotlin",
        "Kotlin":"java-kotlin","JavaScript":"js","TypeScript":"js","TSX":"js","Vue":"js",
        "Python":"python","Ruby":"ruby","Rust":"rust","Swift":"swift"}[.];
      ($tree | keys | map(cid)) as $held
      | with_entries(select(
          ((.key | cid) as $i | $i == null or ($held | index($i) != null))
          and (.key != "Kotlin" or ($tree | has("Kotlin")))))
        + $tree' <<< "$input")"
  fi

  if jq -e 'has("Swift")' <<< "$input" > /dev/null; then
    echo "::notice::codeql-languages: Swift detected but not analyzed (it needs a macOS runner and a manual build)" >&2
  fi

  # Linguist name -> CodeQL id. Build modes: interpreted languages and the
  # compiled ones CodeQL can extract without a build use `none`; Go always
  # builds; Java uses `none` unless Kotlin is present, which needs a build.
  jq -c '
    . as $langs
    | def has_any($names): any($names[]; . as $n | $langs | has($n));
    [ { language: "actions", "build-mode": "none" } ]
    + ([
        (if has_any(["C", "C++"]) then { language: "c-cpp", "build-mode": "none" } else empty end),
        (if has_any(["C#"]) then { language: "csharp", "build-mode": "none" } else empty end),
        (if has_any(["Go"]) then { language: "go", "build-mode": "autobuild" } else empty end),
        (if has_any(["Java", "Kotlin"]) then
           { language: "java-kotlin", "build-mode": (if has_any(["Kotlin"]) then "autobuild" else "none" end) }
         else empty end),
        (if has_any(["JavaScript", "TypeScript", "TSX", "Vue"]) then { language: "javascript-typescript", "build-mode": "none" } else empty end),
        (if has_any(["Python"]) then { language: "python", "build-mode": "none" } else empty end),
        (if has_any(["Ruby"]) then { language: "ruby", "build-mode": "none" } else empty end),
        (if has_any(["Rust"]) then { language: "rust", "build-mode": "none" } else empty end)
      ] | sort_by(.language))' <<< "$input"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
