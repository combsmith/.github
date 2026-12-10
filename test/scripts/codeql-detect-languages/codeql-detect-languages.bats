#!/usr/bin/env bats
# scripts/codeql-detect-languages.sh — turns a repository's languages (the
# GitHub repository-languages API object) into the CodeQL analysis matrix that
# codeql-reusable.yml runs, or validates a caller's `languages` override. Fails
# closed on input it cannot read and on an empty or unknown language set.

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
DETECT="$REPO_ROOT/scripts/codeql-detect-languages.sh"

setup() {
  SANDBOX="$(mktemp -d)"
  LANGS="$SANDBOX/languages.json"
}

teardown() {
  rm -rf "$SANDBOX"
}

# _detect JSON HAS_WORKFLOWS [OVERRIDE] — run detection on a languages object.
_detect() {
  printf '%s\n' "$1" > "$LANGS"
  if [[ $# -ge 3 ]]; then
    run --separate-stderr "$DETECT" --languages-json "$LANGS" --has-workflows "$2" --override "$3"
  else
    run --separate-stderr "$DETECT" --languages-json "$LANGS" --has-workflows "$2"
  fi
}

# _langs — the matrix's languages, comma-joined, in output order.
_langs() {
  jq -r '[.include[].language] | join(",")' <<< "$output"
}

# _field LANGUAGE KEY — one matrix entry's field.
_field() {
  jq -r --arg l "$1" --arg k "$2" '.include[] | select(.language == $l) | .[$k]' <<< "$output"
}

# ── detection ───────────────────────────────────────────────────────────────

@test "maps repository languages to CodeQL ids and adds actions when workflows exist" {
  _detect '{"Python": 1000, "Shell": 200, "TypeScript": 50, "JavaScript": 10, "HCL": 5}' true
  [ "$status" -eq 0 ]
  [ "$(_langs)" = "actions,javascript-typescript,python" ]
}

@test "no actions entry when the repository has no .github/workflows" {
  _detect '{"Go": 10}' false
  [ "$status" -eq 0 ]
  [ "$(_langs)" = "go" ]
}

@test "the output is one line of JSON with a matrix include list" {
  _detect '{"Python": 1}' true
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 1 ]
  jq -e '.include | type == "array" and length == 2' <<< "$output" > /dev/null
}

@test "every CodeQL language that runs on Ubuntu is recognised, each once, with its linguist aliases merged" {
  _detect '{"C": 1, "C++": 1, "C#": 1, "Go": 1, "Java": 1, "Kotlin": 1, "JavaScript": 1, "TypeScript": 1, "Vue": 1, "Python": 1, "Ruby": 1, "Rust": 1}' true
  [ "$status" -eq 0 ]
  [ "$(_langs)" = "actions,c-cpp,csharp,go,java-kotlin,javascript-typescript,python,ruby,rust" ]
}

@test "build mode follows default setup: none, except autobuild for go" {
  _detect '{"C": 1, "C#": 1, "Go": 1, "Java": 1, "JavaScript": 1, "Python": 1, "Ruby": 1, "Rust": 1}' true
  [ "$status" -eq 0 ]
  local l
  for l in actions c-cpp csharp java-kotlin javascript-typescript python ruby rust; do
    [ "$(_field "$l" build_mode)" = "none" ] || { echo "$l: $(_field "$l" build_mode)"; return 1; }
  done
  [ "$(_field go build_mode)" = "autobuild" ]
  [ "$(jq -c '[.include[] | keys] | unique' <<< "$output")" = '[["build_mode","language"]]' ]
}

@test "build mode: java-kotlin is none for Java alone, autobuild once Kotlin is detected" {
  _detect '{"Java": 1}' false
  [ "$(_field java-kotlin build_mode)" = "none" ]
  _detect '{"Kotlin": 1}' false
  [ "$(_field java-kotlin build_mode)" = "autobuild" ]
  _detect '{"Java": 1, "Kotlin": 1}' false
  [ "$(_langs)" = "java-kotlin" ]
  [ "$(_field java-kotlin build_mode)" = "autobuild" ]
}

@test "build mode: a kotlin override selects autobuild, a java override keeps none" {
  _detect '{}' false 'kotlin'
  [ "$(_field java-kotlin build_mode)" = "autobuild" ]
  _detect '{}' false 'java python'
  [ "$(_field java-kotlin build_mode)" = "none" ]
  _detect '{}' false 'java kotlin'
  [ "$(_field java-kotlin build_mode)" = "autobuild" ]
}

@test "build mode: an explicit java-kotlin override selects autobuild, so Kotlin is never skipped" {
  _detect '{}' false 'java-kotlin'
  [ "$(_field java-kotlin build_mode)" = "autobuild" ]
  _detect '{}' false '["java-kotlin"]'
  [ "$(_field java-kotlin build_mode)" = "autobuild" ]
  _detect '{}' false 'java'
  [ "$(_field java-kotlin build_mode)" = "none" ]
}

@test "swift (macOS-only analysis) is not detected, and is named on stderr" {
  _detect '{"Swift": 5, "Python": 1}' true
  [ "$status" -eq 0 ]
  [ "$(_langs)" = "actions,python" ]
  [[ "$stderr" == *"Swift"* ]]
}

@test "languages CodeQL cannot analyze are listed on stderr and left out" {
  _detect '{"Shell": 9, "Dockerfile": 3, "Python": 1}' false
  [ "$status" -eq 0 ]
  [ "$(_langs)" = "python" ]
  [[ "$stderr" == *"Dockerfile"* ]]
  [[ "$stderr" == *"Shell"* ]]
}

@test "a repository with only workflows analyzes actions" {
  _detect '{}' true
  [ "$status" -eq 0 ]
  [ "$(_langs)" = "actions" ]
}

# ── override ────────────────────────────────────────────────────────────────

@test "an override replaces detection, split on commas and spaces, deduplicated and sorted" {
  _detect '{"Go": 1}' true 'python, actions  python,javascript-typescript'
  [ "$status" -eq 0 ]
  [ "$(_langs)" = "actions,javascript-typescript,python" ]
}

@test "an override does not need the languages file" {
  run --separate-stderr "$DETECT" --override 'go'
  [ "$status" -eq 0 ]
  [ "$(_langs)" = "go" ]
  [ "$(_field go build_mode)" = "autobuild" ]
}

@test "an override accepts CodeQL's older language names and maps them to the current id" {
  _detect '{}' false 'javascript typescript java kotlin c cpp'
  [ "$status" -eq 0 ]
  [ "$(_langs)" = "c-cpp,java-kotlin,javascript-typescript" ]
}

@test "an override may also be a JSON array" {
  _detect '{}' false '["python","actions"]'
  [ "$status" -eq 0 ]
  [ "$(_langs)" = "actions,python" ]
}

@test "an override reads every line of a multiline list" {
  _detect '{}' false $'python\ngo'
  [ "$status" -eq 0 ]
  [ "$(_langs)" = "go,python" ]
}

@test "fails closed: a bad token on a later line of an override" {
  _detect '{}' false $'python\nbogus'
  [ "$status" -eq 2 ]
  [ -z "$output" ]
}

@test "an override is matched without case" {
  _detect '{}' false 'Python'
  [ "$status" -eq 0 ]
  [ "$(_langs)" = "python" ]
}

# ── fails closed ────────────────────────────────────────────────────────────

@test "fails closed: an unknown override language exits 2 and prints nothing" {
  _detect '{}' true 'python,cobol'
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [[ "$stderr" == *"cobol"* ]]
}

@test "fails closed: a swift override exits 2 (this workflow runs on Ubuntu only)" {
  _detect '{}' true 'swift'
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [[ "$stderr" == *"swift"* ]]
}

@test "fails closed: an override that names no language exits 2" {
  run --separate-stderr "$DETECT" --override ' , '
  [ "$status" -eq 2 ]
  [ -z "$output" ]
}

@test "fails closed: no supported language and no workflows exits 2" {
  _detect '{"Shell": 1}' false
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [[ "$stderr" == *"no language CodeQL can analyze"* ]]
}

@test "fails closed: a languages file that is not a JSON object exits 2" {
  local bad
  for bad in 'not json' '[]' '"x"' 'null' '{"message":"Not Found"' ; do
    _detect "$bad" true
    [ "$status" -eq 2 ] || { echo "accepted: $bad"; return 1; }
    [ -z "$output" ] || { echo "printed output for: $bad"; return 1; }
  done
}

@test "fails closed: an API error body (an object with a message, not languages) exits 2" {
  _detect '{"message": "Not Found", "documentation_url": "https://docs.github.com"}' true
  [ "$status" -eq 2 ]
  [ -z "$output" ]
}

@test "fails closed: a missing languages file exits 2" {
  run --separate-stderr "$DETECT" --languages-json "$SANDBOX/none.json" --has-workflows true
  [ "$status" -eq 2 ]
  [ -z "$output" ]
}

@test "fails closed: has-workflows must be true or false, and an unknown flag is refused" {
  _detect '{"Python": 1}' yes
  [ "$status" -eq 2 ]
  run --separate-stderr "$DETECT" --languages-json "$LANGS"
  [ "$status" -eq 2 ]
  run --separate-stderr "$DETECT" --bogus
  [ "$status" -eq 2 ]
  run --separate-stderr "$DETECT"
  [ "$status" -eq 2 ]
}
