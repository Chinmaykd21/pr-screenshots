#!/usr/bin/env bash
# Before/after screenshots, one image each (labels go in the PR text, never the image).
# Links mode:  shoot.sh --out DIR [--before-url URL] --after-url URL   (http(s) only)
# Start mode:  shoot.sh --out DIR --repo DIR --base REF --head REF --start CMD --port N [--env-file FILE] [--timeout SECONDS]
# Either:      [--browser-url URL] use a browser from browser.sh (127.0.0.1, localhost or [::1] only)
# --out: a fresh mktemp -d holding only spec.json (not /, home or in a git repo); marked as ours, reruns replace its images and app copies.
# Browser: installed Chrome/Chromium/Edge/Brave (PW_EXECUTABLE overrides); Playwright from --repo, else playwright-core in the skill cache.
# Start mode: shoots merge-base(BASE, HEAD), then a fresh HEAD copy (reinstalls only if package.json/lockfile changed). PORT is exported
#   (put '$PORT' in --start). Install, app and capture.cjs run without secret variables (run.sh header); --env-file vars reach the app only.
# Output: "RUNNER<TAB>host (browser)", then per shot one of
#   name<TAB>after.png<TAB>before.png | name<TAB>after.png<TAB>BEFORE-MISSING<TAB>reason | name<TAB>FAILED<TAB>reason (also DIR/after-<name>.json)
# or one "FAILED<TAB>reason" line (also last in DIR/run.log; argument errors exit 2). Exit 0 if any image was made.
set -euo pipefail

PW_VERSION="1.59.1"
HERE="$(cd "$(dirname "$0")" && pwd)"
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/pr-screenshots"
# Home not writable (sandbox): this and the package managers' caches go to the temp folder.
if ! { mkdir -p "$CACHE" && [ -w "$CACHE" ]; } 2> /dev/null; then
  # Private per user: code loads from here.
  CACHE="${TMPDIR:-/tmp}"; CACHE="${CACHE%/}/pr-screenshots-cache-$(id -u)"
  mkdir -m 700 -p "$CACHE"
  [ -d "$CACHE" ] && [ ! -L "$CACHE" ] && [ -O "$CACHE" ] || { echo "$CACHE is not this user's own folder; remove it or set TMPDIR" >&2; exit 1; }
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

bad_arg() { printf 'FAILED\t%s\n' "$1"; exit 2; }
# OUT is partly wiped, so it must be scratch; checked first so the reason is the real one.
[ -n "$OUT" ] && [ -d "$OUT" ] || bad_arg "--out must be an existing scratch folder (mktemp -d) holding spec.json"
OUT="$(cd "$OUT" && pwd -P)"
case "$OUT" in /|"$(cd ~ && pwd -P)") bad_arg "--out must be a scratch folder (mktemp -d), not $OUT" ;; esac
if git -C "$OUT" rev-parse --is-inside-work-tree > /dev/null 2>&1; then bad_arg "--out must be outside any git repo (use mktemp -d), not $OUT"; fi
[ -f "$OUT/spec.json" ] || bad_arg "no spec.json in --out folder $OUT"
MARK="$OUT/.pr-screenshots-out"
if [ ! -f "$MARK" ]; then
  [ -z "$(ls -A "$OUT" | grep -vx 'spec.json')" ] || bad_arg "--out must be a new empty folder (mktemp -d) holding only spec.json; $OUT has other files"
  echo "folder of a pr-screenshots run; its contents may be replaced on the next run" > "$MARK"
fi
[ -z "$ENV_FILE" ] || ENV_FILE="$(cd "$(dirname "$ENV_FILE")" && pwd -P)/$(basename "$ENV_FILE")"
if [ -n "$REPO" ]; then
  [ -n "$BASE" ] && [ -n "$HEAD" ] && [ -n "$START" ] && [ -n "$PORT" ] || bad_arg "start mode needs --base --head --start --port"
  case "$PORT" in *[!0-9]*|0*|??????*) bad_arg "--port must be a number from 1024 to 65535, not $PORT" ;; esac
  [ "$PORT" -ge 1024 ] && [ "$PORT" -le 65535 ] || bad_arg "--port must be a number from 1024 to 65535, not $PORT"
  [ -d "$REPO" ] || bad_arg "--repo folder does not exist: $REPO"
  git -C "$REPO" rev-parse --git-dir > /dev/null 2>&1 || bad_arg "--repo is not a git repository: $REPO"
  for ref in "$BASE" "$HEAD"; do
    git -C "$REPO" rev-parse --verify -q "$ref^{commit}" > /dev/null || bad_arg "unknown git ref in $REPO: $ref (git fetch first, or check the name)"
  done
else
  [ -n "$AFTER_URL" ] || bad_arg "links mode needs --after-url"
  for u in "$BEFORE_URL" "$AFTER_URL"; do
    case "$u" in ''|http://?*|https://?*) ;; *) printf 'FAILED\tlinks mode takes only http:// or https:// URLs, not %s\n' "$u"; exit 1 ;; esac
  done
fi
TMP="${TMPDIR:-/tmp}"; TMP="${TMP%/}"
touch "$OUT"   # spare this run's folder from cleanup (TMPDIR may be a link on macOS)
find "$TMP/" -maxdepth 1 -type d -name 'pr-shots.*' -user "$(id -u)" -mtime +3 ! -path "$OUT" -exec rm -rf {} + 2> /dev/null || true
cp "$HERE/capture.cjs" "$HERE/run.sh" "$OUT/"
rm -f "$OUT"/server.pid "$OUT"/summary.tsv "$OUT"/before-*.png "$OUT"/after-*.png "$OUT"/before-*.json "$OUT"/after-*.json
: > "$OUT/run.log"
clean() { bash "$OUT/run.sh" --without-secrets "$@"; }
fail() { printf 'FAILED\t%s\n' "$1" | tee -a "$OUT/run.log"; exit 1; }

WHY_NOT_HOST="" BROWSER=""
# Sandboxed browsers abort on start. Codex sets CODEX_SANDBOX; others: macOS refuses them the screen size.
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
  # Trusted dirs only (repo, skill cache); never cwd, which may be shared like /tmp.
  export PW_SEARCH="${REPO:+$REPO:}$CACHE/pw-core-$PW_VERSION"
  local probe code=0
  probe="$(clean node "$OUT/capture.cjs" --probe 2>&1)" || code=$?
  if [ "$code" = 3 ]; then
    echo "fetching playwright-core@$PW_VERSION into $CACHE" >> "$OUT/run.log"
    mkdir -p "$CACHE/pw-core-$PW_VERSION"
    if command -v npm > /dev/null; then
      npm install --prefix "$CACHE/pw-core-$PW_VERSION" --cache "$CACHE/npm" --no-audit --no-fund --no-save --ignore-scripts "playwright-core@$PW_VERSION" >> "$OUT/run.log" 2>&1 || true
    elif command -v bun > /dev/null; then
      (cd "$CACHE/pw-core-$PW_VERSION" && bun add "playwright-core@$PW_VERSION") >> "$OUT/run.log" 2>&1 || true
    fi
    code=0; probe="$(clean node "$OUT/capture.cjs" --probe 2>&1)" || code=$?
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

set +e
if [ -n "$REPO" ]; then
  FORK="$(git -C "$REPO" merge-base "$BASE" "$HEAD")" || fail "$BASE and $HEAD have no common history (no merge base)"
  git -C "$REPO" diff --binary "$FORK" "$HEAD" > "$OUT/change.patch"
  git -C "$REPO" archive "$HEAD" > "$OUT/head.tar"
fi

export OUT_DIR="$OUT"
# Own process group: stopping this script stops browser, run.sh and app, freeing the port.
CHILD=""
stop_run() {
  local spid; spid="$(cat "$OUT/server.pid" 2> /dev/null || true)"
  case "$spid" in ''|*[!0-9]*|0|1) ;; *) kill -TERM -- "-$spid" 2> /dev/null ;; esac
  [ -n "$CHILD" ] && kill -TERM -- "-$CHILD" 2> /dev/null && wait "$CHILD" 2> /dev/null
  CHILD=""
}
trap 'stop_run; fail "stopped before it finished"' INT TERM HUP
set -m
if [ -n "$REPO" ]; then
  rm -rf "$OUT/app" "$OUT/app-after" && mkdir -p "$OUT/app"
  git -C "$REPO" archive "$FORK" | tar -x -C "$OUT/app"
  APP_DIR="$OUT/app" HEAD_ARCHIVE="$OUT/head.tar" START_CMD="$START" APP_PORT="$PORT" START_TIMEOUT="$TIMEOUT" ENV_FILE="$ENV_FILE" \
    bash "$OUT/run.sh" >> "$OUT/run.log" 2>&1 &
else
  {
    [ -z "$BEFORE_URL" ] || clean node "$OUT/capture.cjs" before "$BEFORE_URL"
    clean node "$OUT/capture.cjs" after "$AFTER_URL"
  } >> "$OUT/run.log" 2>&1 &
fi
CHILD=$!
set +m
wait "$CHILD"
CHILD=""
trap - INT TERM HUP
set -e

if [ -s "$OUT/summary.tsv" ]; then
  cat "$OUT/summary.tsv"
  grep -q '\.png' "$OUT/summary.tsv" || exit 1
else
  fail "$(grep -v '^[[:space:]]*$' "$OUT/run.log" | tail -1)"
fi
