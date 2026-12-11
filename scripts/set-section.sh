#!/usr/bin/env bash
# Replace the tool-owned screenshots block of a PR description with a file's contents.
# Usage: set-section.sh --repo OWNER/NAME --pr N --file section.md [--heading "## Screenshots"] [--dry-run]
#        set-section.sh --repo OWNER/NAME --pr N --show [--heading "## Screenshots"]
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="" PR="" FILE="" HEADING="## Screenshots" DRY="" SHOW=""
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) [ -n "${2:-}" ] || { echo "--repo needs a value" >&2; exit 2; }; REPO="$2"; shift 2 ;;
    --pr) [ -n "${2:-}" ] || { echo "--pr needs a value" >&2; exit 2; }; PR="$2"; shift 2 ;;
    --file) [ -n "${2:-}" ] || { echo "--file needs a value" >&2; exit 2; }; FILE="$2"; shift 2 ;;
    --heading) [ -n "${2:-}" ] || { echo "--heading needs a value" >&2; exit 2; }; HEADING="$2"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    --show) SHOW=1; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

[ -n "$REPO" ] && [ -n "$PR" ] && { [ -n "$SHOW" ] || [ -f "$FILE" ]; } || { echo "usage: set-section.sh --repo OWNER/NAME --pr N --file section.md" >&2; exit 2; }
# Never replace a non-screenshots section.
printf '%s\n' "$HEADING" | grep -qiE '^[[:space:]]{0,3}#+[[:space:]]+.*screenshot' || { echo "--heading must be a heading containing 'Screenshot'" >&2; exit 2; }
[ -n "$SHOW" ] || head -1 "$FILE" | grep -qiE '^[[:space:]]{0,3}#+[[:space:]]+Screenshot' || { echo "section file must start with a heading whose text starts with 'Screenshot'" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pr-shots-body.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
gh pr view "$PR" --repo "$REPO" --json body --jq .body | tr -d '\r' > "$WORK/old.md"

if [ -n "$SHOW" ]; then
  node "$HERE/update-section.cjs" show "$WORK/old.md"
  exit 0
fi

node "$HERE/update-section.cjs" replace "$WORK/old.md" "$FILE" "$HEADING" > "$WORK/new.md"

if [ -n "$DRY" ]; then cat "$WORK/new.md"; exit 0; fi
gh pr edit "$PR" --repo "$REPO" --body-file "$WORK/new.md" > /dev/null
echo "updated description of $REPO#$PR"
