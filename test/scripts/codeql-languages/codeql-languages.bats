#!/usr/bin/env bats
# scripts/codeql-languages.sh — maps a repo's GitHub (Linguist) language
# breakdown to the CodeQL analysis matrix the org-standard reusable runs
# (.github/workflows/codeql-reusable.yml, #1696).
#
# The matrix must cover `actions` on every repo, plus each detected language
# that CodeQL can analyze on a Linux runner. It must also fail closed on
# input it cannot read, because an empty matrix would let the `CodeQL` gate
# pass on a repo that nothing scanned.

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/codeql-languages.sh"

# map JSON: run the script on a languages JSON document passed as a file.
map() {
  printf '%s' "$1" > "$BATS_TEST_TMPDIR/languages.json"
  run bash "$SCRIPT" "$BATS_TEST_TMPDIR/languages.json"
}

languages_of() { jq -r '[.[].language] | join(",")' <<< "$1"; }
build_mode_of() { jq -r --arg l "$2" '.[] | select(.language == $l) | .["build-mode"]' <<< "$1"; }

@test "a repo with no detected languages still analyzes actions" {
  map '{}'
  [ "$status" -eq 0 ]
  [ "$(languages_of "$output")" = "actions" ]
  [ "$(build_mode_of "$output" actions)" = "none" ]
}

@test "the output is a single-line JSON array (a GITHUB_OUTPUT value)" {
  map '{"Python": 10, "Shell": 5}'
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  jq -e 'type == "array" and length > 0' <<< "$output"
}

@test "Python maps to python with build-mode none, after actions" {
  map '{"Python": 410058, "Shell": 5220}'
  [ "$status" -eq 0 ]
  [ "$(languages_of "$output")" = "actions,python" ]
  [ "$(build_mode_of "$output" python)" = "none" ]
}

@test "languages CodeQL does not analyze (Shell, HTML) add nothing" {
  map '{"Shell": 142199, "HTML": 41582, "Dockerfile": 10}'
  [ "$status" -eq 0 ]
  [ "$(languages_of "$output")" = "actions" ]
}

@test "JavaScript and TypeScript merge into one javascript-typescript entry" {
  map '{"TypeScript": 900, "JavaScript": 100, "Vue": 50}'
  [ "$status" -eq 0 ]
  [ "$(languages_of "$output")" = "actions,javascript-typescript" ]
  [ "$(build_mode_of "$output" javascript-typescript)" = "none" ]
}

@test "TSX alone (Linguist reports it apart from TypeScript) maps to javascript-typescript" {
  map '{"TSX": 900, "CSS": 10}'
  [ "$status" -eq 0 ]
  [ "$(languages_of "$output")" = "actions,javascript-typescript" ]
}

@test "Go is built with autobuild" {
  map '{"Go": 1}'
  [ "$status" -eq 0 ]
  [ "$(build_mode_of "$output" go)" = "autobuild" ]
}

@test "Java alone uses build-mode none; any Kotlin needs autobuild" {
  map '{"Java": 1}'
  [ "$status" -eq 0 ]
  [ "$(build_mode_of "$output" java-kotlin)" = "none" ]
  map '{"Java": 1, "Kotlin": 1}'
  [ "$status" -eq 0 ]
  [ "$(languages_of "$output")" = "actions,java-kotlin" ]
  [ "$(build_mode_of "$output" java-kotlin)" = "autobuild" ]
}

@test "C and C++ merge into c-cpp; C#, Ruby and Rust map to their CodeQL ids" {
  map '{"C": 1, "C++": 1, "C#": 1, "Ruby": 1, "Rust": 1}'
  [ "$status" -eq 0 ]
  [ "$(languages_of "$output")" = "actions,c-cpp,csharp,ruby,rust" ]
  [ "$(build_mode_of "$output" c-cpp)" = "none" ]
  [ "$(build_mode_of "$output" csharp)" = "none" ]
}

@test "Swift is left out with a notice (it needs a macOS runner and a manual build)" {
  printf '%s' '{"Swift": 1, "Python": 1}' > "$BATS_TEST_TMPDIR/languages.json"
  run --separate-stderr bash "$SCRIPT" "$BATS_TEST_TMPDIR/languages.json"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"Swift"* ]]
  [ "$(languages_of "$output")" = "actions,python" ]
}

@test "the order is stable: actions first, then languages sorted by id" {
  map '{"Rust": 1, "Python": 2, "Go": 3, "TypeScript": 4}'
  [ "$status" -eq 0 ]
  [ "$(languages_of "$output")" = "actions,go,javascript-typescript,python,rust" ]
}

@test "reads stdin when no file is given" {
  run bash -c 'printf "%s" "{\"Python\": 1}" | bash "$1"' _ "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(languages_of "$output")" = "actions,python" ]
}

@test "fails closed on input that is not a JSON object" {
  for bad in '[]' '"Python"' 'null' 'not json' '{"Python": "many"}' ''; do
    printf '%s' "$bad" > "$BATS_TEST_TMPDIR/languages.json"
    run --separate-stderr bash "$SCRIPT" "$BATS_TEST_TMPDIR/languages.json"
    [ "$status" -eq 2 ] || { echo "accepted: $bad"; return 1; }
    [ -z "$output" ] || { echo "printed a matrix for: $bad"; return 1; }
  done
}

@test "fails closed on a missing file" {
  run bash "$SCRIPT" "$BATS_TEST_TMPDIR/does-not-exist.json"
  [ "$status" -eq 2 ]
}

@test "tree: a language present only in the checked-out ref is added to the API's (#1699)" {
  local tree="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$tree/src" "$tree/node_modules/x" "$tree/.codeql-tooling"
  touch "$tree/src/new.go" "$tree/src/a.py" "$tree/node_modules/x/vendored.rb" "$tree/.codeql-tooling/t.rs"
  echo '{"Python": 10}' > "$BATS_TEST_TMPDIR/langs.json"
  run bash "${BATS_TEST_DIRNAME}/../../../scripts/codeql-languages.sh" "$BATS_TEST_TMPDIR/langs.json" "$tree"
  [ "$status" -eq 0 ]
  [ "$output" = '[{"language":"actions","build-mode":"none"},{"language":"go","build-mode":"autobuild"},{"language":"python","build-mode":"none"}]' ]
}

@test "tree: a missing tree directory fails closed" {
  echo '{}' > "$BATS_TEST_TMPDIR/langs.json"
  run bash "${BATS_TEST_DIRNAME}/../../../scripts/codeql-languages.sh" "$BATS_TEST_TMPDIR/langs.json" "$BATS_TEST_TMPDIR/nope"
  [ "$status" -eq 2 ]
}

@test "tree: a language the checked-out ref no longer holds is dropped from the API's (#1699)" {
  local tree="$BATS_TEST_TMPDIR/tree2"
  mkdir -p "$tree/src"
  touch "$tree/src/a.py"
  echo '{"Go": 100, "Python": 10, "Shell": 3}' > "$BATS_TEST_TMPDIR/langs.json"
  run bash "${BATS_TEST_DIRNAME}/../../../scripts/codeql-languages.sh" "$BATS_TEST_TMPDIR/langs.json" "$tree"
  [ "$status" -eq 0 ]
  [ "$output" = '[{"language":"actions","build-mode":"none"},{"language":"python","build-mode":"none"}]' ]
}

@test "tree: an empty tree leaves only actions" {
  mkdir -p "$BATS_TEST_TMPDIR/empty"
  echo '{"Go": 100}' > "$BATS_TEST_TMPDIR/langs.json"
  run bash "${BATS_TEST_DIRNAME}/../../../scripts/codeql-languages.sh" "$BATS_TEST_TMPDIR/langs.json" "$BATS_TEST_TMPDIR/empty"
  [ "$output" = '[{"language":"actions","build-mode":"none"}]' ]
}

@test "tree: upper-case and c++ source suffixes keep C++ (.C, .c++)" {
  local tree="$BATS_TEST_TMPDIR/tree3"
  mkdir -p "$tree"
  touch "$tree/main.C"
  echo '{"C++": 100}' > "$BATS_TEST_TMPDIR/langs.json"
  run bash "${BATS_TEST_DIRNAME}/../../../scripts/codeql-languages.sh" "$BATS_TEST_TMPDIR/langs.json" "$tree"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"language":"c-cpp"'* ]]
  rm "$tree/main.C"; touch "$tree/main.c++"
  run bash "${BATS_TEST_DIRNAME}/../../../scripts/codeql-languages.sh" "$BATS_TEST_TMPDIR/langs.json" "$tree"
  [[ "$output" == *'"language":"c-cpp"'* ]]
}

@test "tree: an .erb template keeps Ruby when the last .rb file is gone" {
  local tree="$BATS_TEST_TMPDIR/tree4"
  mkdir -p "$tree/views"
  touch "$tree/views/index.erb"
  echo '{"Ruby": 100}' > "$BATS_TEST_TMPDIR/langs.json"
  run bash "${BATS_TEST_DIRNAME}/../../../scripts/codeql-languages.sh" "$BATS_TEST_TMPDIR/langs.json" "$tree"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"language":"ruby"'* ]]
}

@test "tree: Kotlin dropped from the checkout selects the Java-only build mode" {
  local tree="$BATS_TEST_TMPDIR/tree5"
  mkdir -p "$tree"
  touch "$tree/Main.java"
  echo '{"Java": 100, "Kotlin": 50}' > "$BATS_TEST_TMPDIR/langs.json"
  run bash "${BATS_TEST_DIRNAME}/../../../scripts/codeql-languages.sh" "$BATS_TEST_TMPDIR/langs.json" "$tree"
  [ "$status" -eq 0 ]
  [[ "$output" == *'{"language":"java-kotlin","build-mode":"none"}'* ]]
}

@test "tree: Kotlin still in the checkout keeps autobuild" {
  local tree="$BATS_TEST_TMPDIR/tree6"
  mkdir -p "$tree"
  touch "$tree/Main.java" "$tree/App.kt"
  echo '{"Java": 100, "Kotlin": 50}' > "$BATS_TEST_TMPDIR/langs.json"
  run bash "${BATS_TEST_DIRNAME}/../../../scripts/codeql-languages.sh" "$BATS_TEST_TMPDIR/langs.json" "$tree"
  [[ "$output" == *'{"language":"java-kotlin","build-mode":"autobuild"}'* ]]
}

@test "tree: an unreadable subtree fails closed instead of dropping a language" {
  [ "$(id -u)" -ne 0 ] || skip "root can read any directory"
  local tree="$BATS_TEST_TMPDIR/tree7"
  mkdir -p "$tree/locked" "$tree/src"
  touch "$tree/locked/a.go" "$tree/src/a.py"
  chmod 000 "$tree/locked"
  echo '{"Go": 100, "Python": 10}' > "$BATS_TEST_TMPDIR/langs.json"
  run bash "${BATS_TEST_DIRNAME}/../../../scripts/codeql-languages.sh" "$BATS_TEST_TMPDIR/langs.json" "$tree"
  chmod 755 "$tree/locked"
  [ "$status" -eq 2 ]
}
