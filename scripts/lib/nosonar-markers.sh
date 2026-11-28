#!/usr/bin/env bash
# nosonar-markers.sh — shared checker for inline SonarCloud suppression markers.
#
# Enforces the marker rule of the SonarCloud suppression ADR
# (docs/initiatives/sonarcloud-suppression-adr.md, #1613). The syntax table
# and examples live in the ADR and in standards/ci-standards.md; this header
# avoids spelling the keyword out, because comment text that contains it is
# itself read as a suppression by SonarCloud's IaC analyzer.
#
# An inline suppression marker is valid only when it
#   1. names a rule inside parentheses (the bare keyword is not allowed),
#   2. uses the rule-key syntax the analyzer accepts:
#        GitHub Actions / IaC YAML  analyzer-prefixed key, githubactions:S7637
#        Python                     bare rule ID, S4721
#        other languages            S1234 or repo:S1234
#   3. is followed by a reason (whitespace, then text).
# For Python the marker must also open the comment: sonar-python only reads the
# keyword at the start of a comment, and ignores any rule key that is not
# alphanumeric, so a python:S4721 key silently suppresses nothing.
#
# A "marker" is any COMMENT containing the keyword. Text in strings is not a
# comment and is ignored, so code that greps for markers is not flagged. The
# comment finder is quote-aware, tracks block comments (/* */, <!-- -->) and
# Python triple-quoted strings across lines, and otherwise works line by line.
# Files whose extension is not listed in nosonar_comment_style are not scanned
# (prose formats such as Markdown, where the keyword is documentation).
#
# Sourced by scripts/check-nosonar-markers.sh (the PR-time CI gate) and by
# scripts/compliance-audit.sh (the org-wide sweep), so both apply one rule.
#
# Public functions:
#   nosonar_comment_style <path>          echo shell|yaml|python|hash|hcl|slash|
#                                         sql|markup, or nothing when the file
#                                         is not scanned
#   nosonar_scan_content <path> <content> echo one "<path>:<line>: <message>"
#                                         per invalid marker; always returns 0
#   nosonar_scan_file <path>              same, reading the file from disk
#   nosonar_issue_ignore_lines <content>  echo "<line>: <key>" for each
#                                         sonar.issue.ignore.* key in a
#                                         sonar-project.properties body

nosonar_comment_style() {
  local base="${1##*/}"
  case "$base" in
    Dockerfile | *.dockerfile) echo hash; return 0 ;;
  esac
  case "${base##*.}" in
    sh | bash | zsh | ksh) echo shell ;;
    yml | yaml) echo yaml ;;
    py | pyi) echo python ;;
    rb | r | R) echo hash ;;
    tf | tfvars | hcl) echo hcl ;;
    sql) echo sql ;;
    html | htm | xhtml | xml | xsd | xsl | svg | vue | jsp) echo markup ;;
    js | mjs | cjs | jsx | ts | mts | cts | tsx | java | kt | kts | go | c | h | cc | cpp | hpp | cs | swift | scala | php | groovy | rs | dart | css | scss | less) echo slash ;;
    *) ;;
  esac
}

nosonar_scan_content() {
  local path="$1" content="$2" style
  style=$(nosonar_comment_style "$path")
  [[ -z "$style" ]] && return 0
  # Cheap pre-filter: most files never mention the word.
  [[ "$content" == *NOSONAR* ]] || return 0
  printf '%s\n' "$content" | awk -v path="$path" -v style="$style" '
    function report(msg) { printf "%s:%d: %s\n", path, NR, msg }

    function check(cmt,    pos, rest, inner, tmp, nk, np) {
      if (index(cmt, "NOSONAR") == 0) return
      if (style == "python" && cmt !~ /^#[ \t]*NOSONAR/) {
        report("NOSONAR must open the comment in Python (sonar-python ignores it anywhere else)")
        return
      }
      # Every occurrence must be a parenthesized marker: a bare or prose mention
      # ahead of a valid one must not pass.
      tmp = cmt; nk = 0; np = 0
      while ((pos = index(tmp, "NOSONAR")) > 0) {
        nk++
        tmp = substr(tmp, pos + 7)
        if (tmp ~ /^\([^)]*\)/) np++
      }
      if (np > 0 && nk > np) {
        report("bare NOSONAR: every mention must name the rule, e.g. NOSONAR(" (style == "python" ? "S1234" : style == "yaml" ? "githubactions:S1234" : "S1234") ") <reason>")
        return
      }
      # Validate every parenthesized marker, each with its own reason (the text up
      # to the next marker), so a valid first marker cannot shelter a later one.
      tmp = cmt
      while ((pos = index(tmp, "NOSONAR")) > 0) {
        tmp = substr(tmp, pos + 7)
        if (!match(tmp, /^\([^)]*\)/)) {
          report("bare NOSONAR: name the rule, e.g. NOSONAR(" (style == "python" ? "S1234" : style == "yaml" ? "githubactions:S1234" : "S1234") ") <reason>")
          return
        }
        inner = substr(tmp, 2, RLENGTH - 2)
        rest = substr(tmp, RLENGTH + 1)
        pos = index(rest, "NOSONAR")
        if (pos > 0) rest = substr(rest, 1, pos - 1)
        if (validate(inner, rest)) return
      }
    }

    # Returns 1 after reporting when one marker is invalid.
    function validate(inner, rest,    keys, n, i, k) {
      n = split(inner, keys, ",")
      if (n == 0) { report("bare NOSONAR(): name the rule inside the parentheses"); return 1 }
      for (i = 1; i <= n; i++) {
        k = keys[i]; gsub(/^[ \t]+|[ \t]+$/, "", k)
        if (k == "") { report("empty rule key in NOSONAR(" inner ")"); return 1 }
        if (style == "python") {
          if (k !~ /^[A-Za-z0-9]+$/) { report("Python rule keys are bare IDs: use NOSONAR(S1234), not NOSONAR(" k ") (sonar-python ignores an invalid key)"); return 1 }
        } else if (style == "yaml") {
          if (k !~ /^[A-Za-z0-9_-]+:[A-Za-z0-9]+$/) { report("YAML rule keys need the analyzer prefix: NOSONAR(githubactions:S1234), not NOSONAR(" k ")"); return 1 }
        } else if (k !~ /^([A-Za-z0-9_-]+:)?[A-Za-z0-9]+$/) {
          report("invalid rule key \"" k "\" in NOSONAR(" inner ")"); return 1
        }
      }
      sub(/\*\/.*$/, "", rest)
      if (style == "markup") sub(/-->.*$/, "", rest)
      # Outside Python a marker quoted in prose (`# NOSONAR(x:S1)` marker ...) is
      # read the same way, so closing quote/backtick characters may come first.
      if (style != "python") sub(/^[`\047"]+/, "", rest)
      if (rest !~ /^[ \t]/ || rest !~ /[A-Za-z0-9]/) {
        report("NOSONAR(" inner ") needs a reason after it, e.g. NOSONAR(" inner ") <why this is safe>")
        return 1
      }
      return 0
    }

    BEGIN {
      in_block = 0; tq = ""; hd = ""; carryq = ""; intag = 0
      # Comment tokens per style: a line-comment token, a block open/close pair,
      # and whether # starts a comment.
      lc = (style == "slash" || style == "hcl") ? "//" : (style == "sql") ? "--" : ""
      if (style == "slash" || style == "hcl" || style == "sql") { bo = "/*"; bc = "*/" }
      else if (style == "markup") { bo = "<!--"; bc = "-->" }
      else { bo = ""; bc = "" }
      hashc = (style == "shell" || style == "yaml" || style == "python" || style == "hash" || style == "hcl")
    }
    {
      if (hd != "") {
        # Inside a Terraform heredoc: text is string content until the terminator.
        t = $0; gsub(/^[ \t]+|[ \t]+$/, "", t)
        if (t == hd) hd = ""
        next
      }
      line = $0; len = length(line); q = carryq; i = 1; esc = 0
      if (in_block) {
        e = index(line, bc)
        if (e == 0) { check(line); next }
        check(substr(line, 1, e - 1)); in_block = 0; i = e + length(bc)
      }
      if (tq != "") {
        # Inside a Python triple-quoted string carried over from an earlier line.
        e = index(line, tq)
        if (e == 0) next
        i = e + length(tq); tq = ""
      }
      for (; i <= len; i++) {
        c = substr(line, i, 1)
        p = (i > 1) ? substr(line, i - 1, 1) : ""
        if (q != "") {
          if (c == "\\" && style != "sql" && style != "markup" && !(style == "shell" && q == "\047")) { i++; continue }
          if (c == q) q = ""
          continue
        }
        # Unquoted shell backslash escapes the next char, so an escaped operator
        # (value\;#x) leaves the following # inside the word, not a comment.
        if (style == "shell" && c == "\\") { esc = i + 1; i++; continue }
        if (style == "markup") {
          # Quotes only delimit attribute values inside a tag; elsewhere they are text.
          if (!intag) {
            if (c == "<" && substr(line, i, 4) != "<!--" && substr(line, i + 1, 1) ~ /[A-Za-z\/]/) intag = 1
          } else if (c == "\"" || c == "\047") { q = c; continue }
          else if (c == ">") intag = 0
        }
        if (style == "sql" && c == "$" && match(substr(line, i), /^\$[A-Za-z_]*\$/)) {
          # Dollar-quoted string: opaque until the same tag closes it.
          tag = substr(line, i, RLENGTH)
          e = index(substr(line, i + RLENGTH), tag)
          if (e == 0) { tq = tag; break }
          i = i + RLENGTH + e + length(tag) - 2; continue
        }
        if (style == "hcl" && c == "<" && match(substr(line, i), /^<<-?[A-Za-z_][A-Za-z0-9_]*/)) {
          hd = substr(line, i + 2, RLENGTH - 2); sub(/^-/, "", hd)
          i = i + RLENGTH - 1; continue
        }
        if (style != "markup" && (c == "\"" || c == "\047" || (style == "slash" && c == "`"))) {
          # A YAML quote only opens a scalar at a token start; mid-word it is text.
          if (style == "yaml" && i > 1 && p !~ /[ \t:\[{,-]/) continue
          if (style == "python" && substr(line, i, 3) == c c c) {
            e = index(substr(line, i + 3), c c c)
            if (e == 0) { tq = c c c; break }
            i = i + e + 4; continue
          }
          q = c; continue
        }
        if (lc != "" && substr(line, i, length(lc)) == lc) { check(substr(line, i)); break }
        if (bo != "" && substr(line, i, length(bo)) == bo) {
          e = index(substr(line, i + length(bo)), bc)
          if (e == 0) { check(substr(line, i)); in_block = 1; break }
          check(substr(line, i, length(bo) + e - 1 + length(bc))); i = i + length(bo) + e + length(bc) - 2; continue
        }
        if (hashc && c == "#" && (style == "python" || i == 1 || p ~ /[ \t]/ || (style == "shell" && p ~ /[;&|()]/ && esc != i - 1))) {
          check(substr(line, i)); break
        }
      }
      carryq = (style == "sql" || style == "markup") ? q : ""
    }
  '
  return 0
}

nosonar_scan_file() {
  local path="$1"
  [[ -f "$path" ]] || return 0
  [[ -n "$(nosonar_comment_style "$path")" ]] || return 0
  nosonar_scan_content "$path" "$(cat "$path")"
}

nosonar_issue_ignore_lines() {
  printf '%s\n' "$1" | awk '
    /^[ \t]*[#!]/ { next }
    match($0, /^[ \t]*sonar\.issue\.ignore\.[^= \t:]*/) {
      k = substr($0, RSTART, RLENGTH); sub(/^[ \t]+/, "", k)
      printf "%d: %s\n", NR, k
    }
  '
}
