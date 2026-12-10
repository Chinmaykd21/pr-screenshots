#!/usr/bin/env bash
# Upload PNGs to this PR's secret gist (created on first use; never a public one) and print pinned raw URLs.
# Usage: upload.sh --repo OWNER/NAME --pr N file.png [file.png ...]
# Prints "round<TAB>N", then "file<TAB>url" per image.
set -euo pipefail

REPO="" PR=""
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) [ -n "${2:-}" ] || { echo "--repo needs a value" >&2; exit 2; }; REPO="$2"; shift 2 ;;
    --pr) [ -n "${2:-}" ] || { echo "--pr needs a value" >&2; exit 2; }; PR="$2"; shift 2 ;;
    --) shift; break ;;
    -*) echo "unknown argument: $1" >&2; exit 2 ;;
    *) break ;;
  esac
done
[ -n "$REPO" ] && [ -n "$PR" ] && [ $# -gt 0 ] || { echo "usage: upload.sh --repo OWNER/NAME --pr N file.png..." >&2; exit 2; }
FILES=()
for f in "$@"; do
  case "$f" in *.png) ;; *) echo "only .png screenshots can be uploaded: $f" >&2; exit 2 ;; esac
  [ -f "$f" ] || { echo "no such file: $f" >&2; exit 2; }
  FILES+=("$(cd "$(dirname "$f")" && pwd -P)/$(basename "$f")")
done

DESC="PR screenshots: $REPO#$PR"
USER_LOGIN="$(gh api user --jq .login)"
ID="$(gh api --paginate /gists --jq '.[] | select(.public == false) | [.id, .description] | @tsv' | awk -F'\t' -v d="$DESC" '$2 == d { print $1; exit }')"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pr-shots-gist.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

if [ -z "$ID" ]; then
  printf 'Screenshots for %s pull request #%s.\n' "$REPO" "$PR" > "$WORK/README.md"
  URL="$(gh gist create --desc "$DESC" "$WORK/README.md")"   # secret by default
  ID="${URL##*/}"
fi

gh gist clone "$ID" "$WORK/gist" -- --quiet
cd "$WORK/gist"
LAST="$(ls r*-*.png 2> /dev/null | sed -E 's/^r([0-9]+)-.*/\1/' | sort -n | tail -1 || true)"
ROUND=$(( ${LAST:-0} + 1 ))

NAMES=()
for f in "${FILES[@]}"; do
  base="$(basename "$f")"
  name="r$ROUND-$base"
  cp "$f" "$name"; NAMES+=("$name")
done
git add -- "${NAMES[@]}"
git commit --quiet -m "Round $ROUND screenshots"
git push --quiet
SHA="$(git rev-parse HEAD)"

printf 'round\t%s\n' "$ROUND"
for n in "${NAMES[@]}"; do
  printf '%s\thttps://gist.githubusercontent.com/%s/%s/raw/%s/%s\n' "$n" "$USER_LOGIN" "$ID" "$SHA" "$n"
done
printf 'gist\thttps://gist.github.com/%s/%s\n' "$USER_LOGIN" "$ID"
