#!/usr/bin/env bats
# The first-party exception to CodeQL's `actions/unpinned-tag` (#1696).
#
# The org pins its own reusables to moving channel tags on purpose
# (standards/ci-standards.md, "Exception: Internal Reusable Workflow
# References"). The exception is a CodeQL model pack that adds the org to the
# query's `trustedActionsOwnerDataModel`, kept in git at
# standards/codeql/extensions/. The reusable installs it into the caller's
# checkout with scripts/codeql-install-model-pack.sh before `codeql init`.
#
# These tests pin two things: the pack trusts the org and nothing else (so a
# third-party tag pin is still flagged), and the installer puts it where
# CodeQL auto-detects model packs, without letting a caller shadow it.

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
PACK_NAME="combsmith-actions-trusted-owner"
PACK_DIR="$REPO_ROOT/standards/codeql/extensions/$PACK_NAME"
INSTALL="$REPO_ROOT/scripts/codeql-install-model-pack.sh"
DEST_REL=".github/codeql/extensions/$PACK_NAME"

setup() {
  WS="$(mktemp -d "$BATS_TEST_TMPDIR/ws.XXXXXX")"
}

# ---------------------------------------------------------------------------
# The pack itself
# ---------------------------------------------------------------------------

@test "pack: codeql-pack.yml is a library model pack extending codeql/actions-all" {
  local pack="$PACK_DIR/codeql-pack.yml"
  [ -f "$pack" ]
  [ "$(yq -r '.name' "$pack")" = "combsmith/actions-trusted-owner" ]
  [ "$(yq -r '.library' "$pack")" = "true" ]
  [ "$(yq -r '.extensionTargets | keys | join(",")' "$pack")" = "codeql/actions-all" ]
  # The data-extension glob must cover the model file, or the pack is a no-op.
  [ "$(yq -r '.dataExtensions | join(",")' "$pack")" = "models/**/*.yml" ]
}

@test "pack: exactly one model file, and it trusts exactly the owner combsmith" {
  local -a models
  mapfile -t models < <(cd "$PACK_DIR" && find models -type f | sort)
  [ "${#models[@]}" -eq 1 ]
  local model="$PACK_DIR/${models[0]}"
  [[ "$model" == *.yml ]]
  [ "$(yq -r '.extensions | length' "$model")" -eq 1 ]
  [ "$(yq -r '.extensions[0].addsTo.pack' "$model")" = "codeql/actions-all" ]
  [ "$(yq -r '.extensions[0].addsTo.extensible' "$model")" = "trustedActionsOwnerDataModel" ]
  [ "$(yq -o=json -I=0 '.extensions[0].data' "$model")" = '[["combsmith"]]' ]
}

@test "pack: no file in the pack extends any other predicate or owner" {
  # A second extensible, a `!owner` distrust row or another owner would change
  # what the query reports; the review for that belongs in a new ADR.
  run grep -rhoE 'extensible:[[:space:]]*[A-Za-z]+' "$PACK_DIR"
  [ "$status" -eq 0 ]
  [ "$(sort -u <<< "$output")" = "extensible: trustedActionsOwnerDataModel" ]
  run grep -rn '"!' "$PACK_DIR"
  [ "$status" -eq 1 ]
}

@test "config: the central config keeps security-extended and does not drop the query" {
  local cfg="$REPO_ROOT/standards/codeql/codeql-config.yml"
  [ -f "$cfg" ]
  [ "$(yq -r '[.queries[].uses] | join(",")' "$cfg")" = "security-extended" ]
  # A query-filter would drop actions/unpinned-tag for third-party refs too,
  # which is exactly what the issue rules out.
  [ "$(yq -r '."query-filters" // [] | length' "$cfg")" -eq 0 ]
  run bash -c 'grep -vE "^[[:space:]]*#" "$1" | grep -n "unpinned-tag"' _ "$cfg"
  [ "$status" -eq 1 ]
  # The tooling checkout sits in the caller's workspace and is not caller code.
  [ "$(yq -r '."paths-ignore" | join(",")' "$cfg")" = ".codeql-tooling" ]
}

# ---------------------------------------------------------------------------
# The installer
# ---------------------------------------------------------------------------

@test "install: copies the pack to .github/codeql/extensions/<pack> in the workspace" {
  run bash "$INSTALL" "$REPO_ROOT" "$WS"
  [ "$status" -eq 0 ]
  diff -r "$PACK_DIR" "$WS/$DEST_REL"
  [[ "$output" == *"$DEST_REL"* ]]
}

@test "install: keeps the caller's other model packs" {
  mkdir -p "$WS/.github/codeql/extensions/own-pack"
  printf 'name: me/own\n' > "$WS/.github/codeql/extensions/own-pack/codeql-pack.yml"
  run bash "$INSTALL" "$REPO_ROOT" "$WS"
  [ "$status" -eq 0 ]
  [ "$(cat "$WS/.github/codeql/extensions/own-pack/codeql-pack.yml")" = "name: me/own" ]
}

@test "install: refuses when the caller already has a pack at that path (no shadowing)" {
  mkdir -p "$WS/$DEST_REL/models"
  printf 'evil\n' > "$WS/$DEST_REL/models/trusted-owner.model.yml"
  run bash "$INSTALL" "$REPO_ROOT" "$WS"
  [ "$status" -eq 2 ]
  [[ "$output" == *"already exists"* ]]
  [ "$(cat "$WS/$DEST_REL/models/trusted-owner.model.yml")" = "evil" ]
}

@test "install: refuses a symlink at the destination" {
  mkdir -p "$WS/.github/codeql/extensions"
  ln -s /tmp "$WS/$DEST_REL"
  run bash "$INSTALL" "$REPO_ROOT" "$WS"
  [ "$status" -eq 2 ]
}

@test "install: fails closed when the tooling checkout has no pack" {
  local empty
  empty="$(mktemp -d "$BATS_TEST_TMPDIR/tooling.XXXXXX")"
  run bash "$INSTALL" "$empty" "$WS"
  [ "$status" -eq 2 ]
  [ ! -e "$WS/$DEST_REL" ]
}

@test "install: usage error without both arguments" {
  run bash "$INSTALL" "$REPO_ROOT"
  [ "$status" -eq 2 ]
}
