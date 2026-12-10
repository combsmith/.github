#!/usr/bin/env bash
set -euo pipefail
# scripts/codeql-languages.sh — turn a repo's GitHub language breakdown into the
# CodeQL analysis matrix of the org-standard reusable (#1696).
#
# Usage: codeql-languages.sh [LANGUAGES_JSON]
#   LANGUAGES_JSON  the body of `GET /repos/{owner}/{repo}/languages`, a JSON
#                   object of Linguist language name -> bytes (default: stdin).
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

main() {
  [[ $# -le 1 ]] || die "usage: codeql-languages.sh [LANGUAGES_JSON]"
  local input
  if [[ $# -eq 1 ]]; then
    [[ -f "$1" && -r "$1" ]] || die "no languages file at '$1'"
    input="$(cat -- "$1")"
  else
    input="$(cat)"
  fi

  jq -e 'type == "object" and all(.[]; type == "number")' <<< "$input" > /dev/null 2>&1 \
    || die "input is not a JSON object of language name -> bytes"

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
