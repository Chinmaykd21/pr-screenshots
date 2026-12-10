#!/usr/bin/env bash
# Replace a screenshots section of a PR description with a file's contents
# (or append it if the description has none). The rest of the description is kept.
# Usage: set-section.sh --repo OWNER/NAME --pr N --file section.md [--heading "## Screenshots"] [--dry-run]
#        set-section.sh --repo OWNER/NAME --pr N --show [--heading "## Screenshots"]
set -euo pipefail

REPO="" PR="" FILE="" HEADING="## Screenshots" HEADING_SET="" DRY="" SHOW=""
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) [ -n "${2:-}" ] || { echo "--repo needs a value" >&2; exit 2; }; REPO="$2"; shift 2 ;;
    --pr) [ -n "${2:-}" ] || { echo "--pr needs a value" >&2; exit 2; }; PR="$2"; shift 2 ;;
    --file) [ -n "${2:-}" ] || { echo "--file needs a value" >&2; exit 2; }; FILE="$2"; shift 2 ;;
    --heading) [ -n "${2:-}" ] || { echo "--heading needs a value" >&2; exit 2; }; HEADING="$2"; HEADING_SET=1; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    --show) SHOW=1; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
[ -n "$REPO" ] && [ -n "$PR" ] && { [ -n "$SHOW" ] || [ -f "$FILE" ]; } || { echo "usage: set-section.sh --repo OWNER/NAME --pr N --file section.md" >&2; exit 2; }
# Only a screenshots section is ever replaced, never another part of the description.
printf '%s\n' "$HEADING" | grep -qiE '^[[:space:]]{0,3}#+[[:space:]]+.*screenshot' || { echo "--heading must be a heading containing 'Screenshot'" >&2; exit 2; }
[ -n "$SHOW" ] || head -1 "$FILE" | grep -qiE '^[[:space:]]{0,3}#+[[:space:]]+Screenshot' || { echo "section file must start with a heading whose text starts with 'Screenshot'" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pr-shots-body.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
gh pr view "$PR" --repo "$REPO" --json body --jq .body | tr -d '\r' > "$WORK/old.md"

AWK_LIB='
  function fence_kind(line, rest) {
    rest = line; sub(/^[ ]{0,3}/, "", rest)
    if (rest ~ /^```/) return "`"
    if (rest ~ /^~~~/) return "~"
    return ""
  }
  function is_close(line, kind, rest, n, tail) {
    rest = line; sub(/^[ ]{0,3}/, "", rest); n = 0
    while (substr(rest, n + 1, 1) == kind) n++
    if (n < 3) return 0
    tail = substr(rest, n + 1); return tail ~ /^[[:space:]]*$/
  }
  function heading_level(line, rest, n) {
    rest = line; sub(/^[ ]{0,3}/, "", rest)
    if (rest !~ /^#+[[:space:]]+/) return 0
    n = 0; while (substr(rest, n + 1, 1) == "#") n++
    return n
  }
  function clean(line) { sub(/[[:space:]]+$/, "", line); return line }
  function target_match(line) { return clean(line) == clean(target) }
  function screenshot_heading(line) { return heading_level(line) && line ~ /^[[:space:]]{0,3}#+[[:space:]]+[Ss][Cc][Rr][Ee][Ee][Nn][Ss][Hh][Oo][Tt]/ }
'

if [ -n "$SHOW" ]; then
  awk -v target="$HEADING" -v exact="$HEADING_SET" -f <(printf '%s\n' "$AWK_LIB" '
    !fence && (k = fence_kind($0)) { fence = k; if (on) print; next }
    fence { if (is_close($0, fence)) fence = ""; if (on) print; next }
    {
      level = heading_level($0)
      if (!on && level && ((exact && target_match($0)) || (!exact && screenshot_heading($0)))) { on = 1; stop = level; print; next }
      if (on && level && level <= stop) exit
      if (on) print
    }
  ') "$WORK/old.md"
  exit 0
fi

awk -v sec="$FILE" -v target="$HEADING" -f <(printf '%s\n' "$AWK_LIB" '
  function comment_line(line) { return line ~ /<!--[[:space:]]*/ || in_comment }
  function collect_comment(line) {
    comments[++comment_n] = line
    if (line ~ /<!--[[:space:]]*/ && line !~ /-->[[:space:]]*$/) in_comment = 1
    if (in_comment && line ~ /-->[[:space:]]*$/) in_comment = 0
  }
  function emit() {
    for (i = 1; i <= new_n; i++) {
      print new[i]
      if (i == 1) for (j = 1; j <= comment_n; j++) print comments[j]
    }
    done = 1
  }
  BEGIN {
    while ((getline line < sec) > 0) new[++new_n] = line
    close(sec)
    target_level = heading_level(target)
    if (new_n) new[1] = target
  }
  {
    if (!skipping) {
      if (!fence && (k = fence_kind($0))) { fence = k; print; next }
      if (fence) { if (is_close($0, fence)) fence = ""; print; next }
      if (!done && target_match($0)) { skipping = 1; top = 1; next }
      print; next
    }

    if (fence) { if (is_close($0, fence)) fence = ""; next }
    if (k = fence_kind($0)) { fence = k; top = 0; next }
    level = heading_level($0)
    if (level && level <= target_level) { emit(); skipping = 0; print ""; print; next }
    if (top && $0 ~ /^[[:space:]]*<!--[[:space:]]*pr-screenshots round [0-9]+[[:space:]]*-->[[:space:]]*$/) next   # the new section has its own
    if (top && comment_line($0)) { collect_comment($0); next }
    if ($0 ~ /^[[:space:]]*$/ && comment_n == 0) next
    top = 0
  }
  END {
    if (skipping) emit()
    if (!done) { print ""; emit() }
  }
') "$WORK/old.md" > "$WORK/new.md"

if [ -n "$DRY" ]; then cat "$WORK/new.md"; exit 0; fi
gh pr edit "$PR" --repo "$REPO" --body-file "$WORK/new.md" > /dev/null
echo "updated description of $REPO#$PR"
