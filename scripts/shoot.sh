#!/usr/bin/env bash
# Take before/after screenshots. Each is a separate image; labels go in the PR text, never in the image.
# Links mode:  shoot.sh --out DIR [--before-url URL] --after-url URL
# Start mode:  shoot.sh --out DIR --repo DIR --base REF --head REF --start CMD --port N [--env-file FILE] [--timeout SECONDS]
# Either mode: [--browser-url URL] connects to a browser opened by browser.sh instead of starting one.
# DIR must hold spec.json.
#
# Browser. This machine's Node drives an installed Chrome/Chromium/Edge/Brave (PW_EXECUTABLE overrides).
#   Inside an agent sandbox that cannot start a browser (Codex's, or any where macOS refuses the screen
#   query), it stops before starting one: FAILED names browser.sh, to run outside the sandbox, and --browser-url.
#   Playwright comes from the project, else playwright-core is fetched once into ~/.cache/pr-screenshots.
#   Nothing global is installed, no browser is downloaded. None found: FAILED naming what is missing.
# Stopping. Stopping this script (TERM, INT, HUP) also stops the browser and the app server it started
#   (a browser opened by browser.sh stays open).
# Cleanup. Each start deletes /tmp/pr-shots.* folders older than 3 days (runs that crashed or were not removed).
# Start mode. Copies the code at merge-base(BASE, HEAD) into DIR/app (working copy untouched), installs,
#   starts, shoots "before"; then a fresh HEAD copy reusing node_modules (reinstalls only if a lockfile or
#   package.json changed), shoots "after". Package manager: packageManager field (full version, e.g.
#   pnpm@9.0.0), else the lockfile; installed at the repo root so workspaces work. PORT is exported; put
#   $PORT in --start (single quotes) if the tool needs a flag. Stops if --port already answers; follows the
#   app to another port only if its own log names exactly one that was not listening before (NOTE line).
#   No untracked .env reaches the app unless --env-file. --timeout (default 600s) waits for the app.
#   Logs: DIR/run.log, DIR/install-*.log, DIR/server-*.log.
# Output: "RUNNER<TAB>host (browser)", then per shot:
#   name<TAB>after.png<TAB>before.png                   both worked
#   name<TAB>after.png<TAB>BEFORE-MISSING<TAB>reason    after only
#   name<TAB>FAILED<TAB>reason                          no after image (reason also in DIR/after-<name>.json)
#   NOTE<TAB>the app ran on port N, not M; used N
# or one "FAILED<TAB>reason" line when nothing could run (also the last line of DIR/run.log). Exit 0 if at least one image was made.
set -euo pipefail

PW_VERSION="1.59.1"
HERE="$(cd "$(dirname "$0")" && pwd)"
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/pr-screenshots"
# Sandboxed agents may not allow writes to the home folder: then this cache and the package managers'
# caches go to the temp folder.
if ! { mkdir -p "$CACHE" && [ -w "$CACHE" ]; } 2> /dev/null; then
  CACHE="${TMPDIR:-/tmp}/pr-screenshots-cache"
  export BUN_INSTALL_CACHE_DIR="$CACHE/bun" npm_config_cache="$CACHE/npm" YARN_CACHE_FOLDER="$CACHE/yarn" \
    npm_config_store_dir="$CACHE/pnpm-store" COREPACK_HOME="$CACHE/corepack"
fi
OUT="" BEFORE_URL="" AFTER_URL="" REPO="" BASE="" HEAD="" START="" PORT="" ENV_FILE="" TIMEOUT=600 BROWSER_URL=""

while [ $# -gt 0 ]; do
  case "$1" in
    --out|--before-url|--after-url|--repo|--base|--head|--start|--port|--env-file|--timeout|--browser-url)
      [ -n "${2:-}" ] || { echo "$1 needs a value" >&2; exit 2; }
      case "$1" in
        --out) OUT="$2" ;; --before-url) BEFORE_URL="$2" ;; --after-url) AFTER_URL="$2" ;;
        --repo) REPO="$2" ;; --base) BASE="$2" ;; --head) HEAD="$2" ;; --start) START="$2" ;;
        --port) PORT="$2" ;; --env-file) ENV_FILE="$2" ;; --timeout) TIMEOUT="$2" ;; --browser-url) BROWSER_URL="$2" ;;
      esac
      shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

[ -n "$OUT" ] && [ -f "$OUT/spec.json" ] || { echo "need --out DIR containing spec.json" >&2; exit 2; }
OUT="$(cd "$OUT" && pwd -P)"
[ -z "$ENV_FILE" ] || ENV_FILE="$(cd "$(dirname "$ENV_FILE")" && pwd -P)/$(basename "$ENV_FILE")"
if [ -n "$REPO" ]; then
  [ -n "$BASE" ] && [ -n "$HEAD" ] && [ -n "$START" ] && [ -n "$PORT" ] || { echo "start mode needs --base --head --start --port" >&2; exit 2; }
else
  [ -n "$AFTER_URL" ] || { echo "links mode needs --after-url" >&2; exit 2; }
fi
find /tmp/ -maxdepth 1 -type d -name 'pr-shots.*' -mtime +3 ! -path "$OUT" -exec rm -rf {} + 2> /dev/null || true
cp "$HERE/capture.cjs" "$HERE/run.sh" "$OUT/"
rm -f "$OUT"/server.pid "$OUT"/summary.tsv "$OUT"/before-*.png "$OUT"/after-*.png "$OUT"/before-*.json "$OUT"/after-*.json
: > "$OUT/run.log"
fail() { printf 'FAILED\t%s\n' "$1" | tee -a "$OUT/run.log"; exit 1; }

# --- Browser on this machine (Node + an installed Chrome-family browser) ------------------------
WHY_NOT_HOST="" BROWSER=""
# An agent sandbox that cannot start a browser makes it abort on start (macOS shows "quit unexpectedly").
# Codex marks its sandbox; any other is caught because macOS refuses it the screen size, which a browser needs.
sandboxed() {
  [ "${CODEX_SANDBOX:-}" = seatbelt ] && return 0
  [ "$(uname)" = Darwin ] || return 1
  ! osascript -l JavaScript -e 'ObjC.import("AppKit"); $.NSScreen.mainScreen.frame.size.width' > /dev/null 2>&1
}
host_ok() {
  if [ -n "$BROWSER_URL" ]; then
    export PW_BROWSER_URL="$BROWSER_URL"
  elif sandboxed; then
    WHY_NOT_HOST="this agent's sandbox cannot start a browser. Outside the sandbox, run: bash \"$HERE/browser.sh\" start ; then rerun with --browser-url and the BROWSER_URL it prints"
    return 1
  fi
  command -v node > /dev/null || { WHY_NOT_HOST="Node.js is not installed"; return 1; }
  export PW_SEARCH="${REPO:-$PWD}:$CACHE/pw-core-$PW_VERSION"
  local probe code=0
  probe="$(node "$OUT/capture.cjs" --probe 2>&1)" || code=$?
  if [ "$code" = 3 ]; then
    # No Playwright library in the project: put playwright-core (a few MB, no browser) in this skill's
    # own cache folder. Nothing is installed globally and the project is not touched.
    echo "fetching playwright-core@$PW_VERSION into $CACHE" >> "$OUT/run.log"
    mkdir -p "$CACHE/pw-core-$PW_VERSION"
    if command -v npm > /dev/null; then
      npm install --prefix "$CACHE/pw-core-$PW_VERSION" --cache "$CACHE/npm" --no-audit --no-fund --no-save "playwright-core@$PW_VERSION" >> "$OUT/run.log" 2>&1 || true
    elif command -v bun > /dev/null; then
      (cd "$CACHE/pw-core-$PW_VERSION" && bun add "playwright-core@$PW_VERSION") >> "$OUT/run.log" 2>&1 || true
    fi
    code=0; probe="$(node "$OUT/capture.cjs" --probe 2>&1)" || code=$?
  fi
  [ "$code" = 0 ] || { WHY_NOT_HOST="$(printf '%s' "$probe" | tail -1)"; return 1; }
  BROWSER="$(printf '%s' "$probe" | tail -1 | cut -f2)"
  if [ -n "$REPO" ]; then
    local pm; pm="$(bash "$OUT/run.sh" --detect "$REPO")"
    case "$pm" in
      bun) command -v bun > /dev/null || { WHY_NOT_HOST="this project uses bun, which is not installed"; return 1; } ;;
      pnpm|yarn|yarn-berry) command -v "${pm%-berry}" > /dev/null || command -v corepack > /dev/null || { WHY_NOT_HOST="this project uses ${pm%-berry}, which is not installed"; return 1; } ;;
      npm) command -v npm > /dev/null || { WHY_NOT_HOST="npm is not installed"; return 1; } ;;
    esac
    command -v curl > /dev/null || { WHY_NOT_HOST="curl is not installed"; return 1; }
  fi
}
host_ok || fail "cannot run on this machine: $WHY_NOT_HOST"
printf 'RUNNER\thost (%s)\n' "$BROWSER"

# --- Run ------------------------------------------------------------------------------------------
set +e
if [ -n "$REPO" ]; then
  FORK="$(git -C "$REPO" merge-base "$BASE" "$HEAD")" || fail "could not find where $HEAD branched off $BASE"
  git -C "$REPO" diff --binary "$FORK" "$HEAD" > "$OUT/change.patch"
  git -C "$REPO" archive "$HEAD" > "$OUT/head.tar"
fi

export OUT_DIR="$OUT"
# The run gets its own process group, so if this script is stopped (by the agent, a timeout or Ctrl-C),
# the browser, run.sh and the app server it started are stopped too and the port is freed.
CHILD=""
stop_run() {
  [ -f "$OUT/server.pid" ] && kill -TERM -- "-$(cat "$OUT/server.pid")" 2> /dev/null
  [ -n "$CHILD" ] && kill -TERM -- "-$CHILD" 2> /dev/null && wait "$CHILD" 2> /dev/null
  CHILD=""
}
trap 'stop_run; fail "stopped before it finished"' INT TERM HUP
set -m
if [ -n "$REPO" ]; then
  rm -rf "$OUT/app" && mkdir -p "$OUT/app"
  git -C "$REPO" archive "$FORK" | tar -x -C "$OUT/app"
  APP_DIR="$OUT/app" HEAD_ARCHIVE="$OUT/head.tar" START_CMD="$START" APP_PORT="$PORT" START_TIMEOUT="$TIMEOUT" ENV_FILE="$ENV_FILE" \
    bash "$OUT/run.sh" >> "$OUT/run.log" 2>&1 &
else
  {
    [ -z "$BEFORE_URL" ] || node "$OUT/capture.cjs" before "$BEFORE_URL"
    node "$OUT/capture.cjs" after "$AFTER_URL"
  } >> "$OUT/run.log" 2>&1 &
fi
CHILD=$!
set +m
wait "$CHILD"
CHILD=""
trap - INT TERM HUP
set -e

if [ -s "$OUT/summary.tsv" ]; then
  grep -E '^the app ran on port [0-9]+, not [0-9]+; used [0-9]+$' "$OUT/run.log" | sort -u | sed 's/^/NOTE\t/' || true
  cat "$OUT/summary.tsv"
  grep -q '\.png' "$OUT/summary.tsv" || exit 1
else
  fail "$(grep -v '^[[:space:]]*$' "$OUT/run.log" | tail -1)"
fi
