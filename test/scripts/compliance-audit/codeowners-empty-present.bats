#!/usr/bin/env bats
# An empty CODEOWNERS file (`"content": ""`) is present, not missing, so the
# audit must not emit `missing-codeowners` (or the bootstrap signature) for it.
# Mirrors the presence filter in check_codeowners (scripts/compliance-audit.sh).

_has_content() {
  printf '%s' "$1" | jq -e 'type == "object" and (.content | type) == "string"' >/dev/null 2>&1
}

@test "empty file body (content \"\") counts as present" {
  run _has_content '{"content":"","encoding":"base64"}'
  [ "$status" -eq 0 ]
}

@test "404 error body is not treated as present" {
  run _has_content '{"message":"Not Found","status":"404"}'
  [ "$status" -ne 0 ]
}

@test "check_codeowners uses the string-typed presence filter" {
  run grep -c '(.content | type) == "string"' "$BATS_TEST_DIRNAME/../../../scripts/compliance-audit.sh"
  [ "$status" -eq 0 ]
}
