#!/usr/bin/env bash
set -euo pipefail
# scripts/codeql-install-model-pack.sh — install the org's first-party
# trusted-owner model pack into a checkout, where CodeQL picks it up (#1696).
#
# Usage: codeql-install-model-pack.sh TOOLING_ROOT WORKSPACE
#   TOOLING_ROOT  a checkout of combsmith/.github (the reusable checks it out
#                 at its own `job.workflow_sha` into .codeql-tooling)
#   WORKSPACE     the caller's checkout (GITHUB_WORKSPACE)
#
# Copies standards/codeql/extensions/combsmith-actions-trusted-owner from
# TOOLING_ROOT to WORKSPACE/.github/codeql/extensions/. CodeQL, in default and
# advanced setup alike, uses every model pack in that directory. The pack adds
# `combsmith` to `trustedActionsOwnerDataModel`, so `actions/unpinned-tag` skips
# the org's own channel-pinned refs and still flags every third-party tag pin.
# The decision and its limits: docs/initiatives/codeql-first-party-pin-exception-adr.md.
#
# Refuses (exit 2) when the destination already exists, symlink included. A
# caller's file at that path would otherwise replace or merge with the org's
# reviewed exception. The caller's other model packs are left as they are.

PACK_NAME="combsmith-actions-trusted-owner"

die() {
  echo "codeql-install-model-pack: $*" >&2
  exit 2
}

main() {
  [[ $# -eq 2 ]] || die "usage: codeql-install-model-pack.sh TOOLING_ROOT WORKSPACE"
  local tooling="$1" workspace="$2"
  local src="$tooling/standards/codeql/extensions/$PACK_NAME"
  local dest_rel=".github/codeql/extensions/$PACK_NAME"
  local dest="$workspace/$dest_rel"

  [[ -d "$workspace" ]] || die "no workspace at '$workspace'"
  [[ -f "$src/codeql-pack.yml" ]] || die "no model pack at '$src' (is the tooling checkout complete?)"
  if [[ -e "$dest" || -L "$dest" ]]; then
    die "'$dest_rel' already exists in the caller's checkout; the org's trusted-owner pack is installed by the reusable and must not be shadowed. Remove it from the repo."
  fi

  mkdir -p "$(dirname "$dest")"
  cp -R -- "$src" "$dest"
  echo "codeql-install-model-pack: installed $PACK_NAME at $dest_rel"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
