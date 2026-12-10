#!/usr/bin/env bash
# Take before/after screenshots. Each is a separate image; labels go in the PR text, never in the image.
# Links mode:  shoot.sh --out DIR [--before-url URL] --after-url URL   (http:// or https:// URLs only)
# Start mode:  shoot.sh --out DIR --repo DIR --base REF --head REF --start CMD --port N [--env-file FILE] [--timeout SECONDS]
# Either mode: [--browser-url URL] connects to a browser opened by browser.sh instead of starting one
#   (127.0.0.1, localhost or [::1] only).
# DIR must hold spec.json.
#
# Browser. This machine's Node drives an installed Chrome/Chromium/Edge/Brave (PW_EXECUTABLE overrides).
#   Inside an agent sandbox that cannot start a browser (Codex's, or any where macOS refuses the screen
#   query), it stops before starting one: FAILED names browser.sh, to run outside the sandbox, and --browser-url.
#   Playwright comes from --repo's node_modules (start mode only), else playwright-core is fetched once into
#   ~/.cache/pr-screenshots. Links mode never loads code from the current folder. The browser driver
#   (capture.cjs) runs without secret variables, like the app.
#   Nothing global is installed, no browser is downloaded. None found: FAILED naming what is missing.
# Stopping. Stopping this script (TERM, INT, HUP) also stops the browser and the app server it started
#   (a browser opened by browser.sh stays open).
# Cleanup. Each start deletes this user's ${TMPDIR:-/tmp}/pr-shots.* folders older than 3 days (crashed or not removed).
# --out must be a scratch folder (mktemp -d): not /, not home, not inside a git repo, and holding only
#   spec.json the first time. The run marks it as its own (.pr-screenshots-out); a marked folder can be reused:
#   its old images, notes and app copies (app/, app-after/) are replaced. Any other non-empty folder is refused.
# Start mode. Copies the code at merge-base(BASE, HEAD) into DIR/app (working copy untouched), installs,
#   starts, shoots "before"; then a fresh HEAD copy reusing node_modules (reinstalls only if a lockfile or
#   package.json changed), shoots "after". Package manager: packageManager field (full version, e.g.
#   pnpm@9.0.0), else the lockfile; installed at the repo root so workspaces work. PORT is exported; put
#   $PORT in --start (single quotes) if the tool needs a flag. --port must be 1024-65535. Stops if --port
#   already answers, and stops (FAILED, naming the port) if the app's log says it started on another port.
#   No untracked .env reaches the app unless --env-file. --timeout (default 600s) waits for the app.
#   The install and the app run the PR's code as this user, without secret variables: tokens, keys, passwords,
#   registry auth for npm, pnpm, yarn, bun and corepack, URLs with a password, SSH/GPG agent sockets
#   (full list and what is kept: run.sh header). Variables in --env-file still reach the app: that is the
#   one way to pass a token on purpose (e.g. NPM_TOKEN for a private registry; it does not reach the install).
#   Files such as ~/.npmrc are not hidden: the PR's code can read whatever this user can.
#   Logs: DIR/run.log, DIR/install-*.log, DIR/server-*.log.
# Output: "RUNNER<TAB>host (browser)", then per shot:
#   name<TAB>after.png<TAB>before.png                   both worked
#   name<TAB>after.png<TAB>BEFORE-MISSING<TAB>reason    after only
#   name<TAB>FAILED<TAB>reason                          no after image (reason also in DIR/after-<name>.json)
# or one "FAILED<TAB>reason" line when nothing could run (also the last line of DIR/run.log; argument errors
# such as a bad --out or --port give a FAILED line too, exit 2). Exit 0 if at least one image was made.
set -euo pipefail

PW_VERSION="1.59.1"
HERE="$(cd "$(dirname "$0")" && pwd)"
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/pr-screenshots"
# Sandboxed agents may not allow writes to the home folder: then this cache and the package managers'
# caches go to the temp folder.
if ! { mkdir -p "$CACHE" && [ -w "$CACHE" ]; } 2> /dev/null; then
  # Per user and private: code is loaded from here, so another user must never be able to plant it.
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
# OUT is wiped in part (app/, app-after/, old images), so it must be a scratch folder: not /, not home, not in a git repo.
# Checked before anything else, so the reason is always the real one.
[ -n "$OUT" ] && [ -d "$OUT" ] || bad_arg "--out must be an existing scratch folder (mktemp -d) holding spec.json"
OUT="$(cd "$OUT" && pwd -P)"
case "$OUT" in /|"$(cd ~ && pwd -P)") bad_arg "--out must be a scratch folder (mktemp -d), not $OUT" ;; esac
if git -C "$OUT" rev-parse --is-inside-work-tree > /dev/null 2>&1; then bad_arg "--out must be outside any git repo (use mktemp -d), not $OUT"; fi
[ -f "$OUT/spec.json" ] || bad_arg "no spec.json in --out folder $OUT"
# Old images and app copies in OUT are deleted below, so only a folder this skill made its own is reused.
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
touch "$OUT"   # this run's folder is never "older than 3 days", even when the temp folder is a link (macOS)
find "$TMP/" -maxdepth 1 -type d -name 'pr-shots.*' -user "$(id -u)" -mtime +3 ! -path "$OUT" -exec rm -rf {} + 2> /dev/null || true
cp "$HERE/capture.cjs" "$HERE/run.sh" "$OUT/"
rm -f "$OUT"/server.pid "$OUT"/summary.tsv "$OUT"/before-*.png "$OUT"/after-*.png "$OUT"/before-*.json "$OUT"/after-*.json
: > "$OUT/run.log"
clean() { bash "$OUT/run.sh" --without-secrets "$@"; }   # no tokens or keys for the browser driver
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
  # Only trusted folders: the repo being shot (start mode runs its code anyway) and this skill's cache.
  # Never the current folder: in links mode it may be any folder, even a shared one like /tmp.
  export PW_SEARCH="${REPO:+$REPO:}$CACHE/pw-core-$PW_VERSION"
  local probe code=0
  probe="$(clean node "$OUT/capture.cjs" --probe 2>&1)" || code=$?
  if [ "$code" = 3 ]; then
    # No Playwright library in the project: put playwright-core (a few MB, no browser) in this skill's
    # own cache folder. Nothing is installed globally and the project is not touched.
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

# --- Run ------------------------------------------------------------------------------------------
set +e
if [ -n "$REPO" ]; then
  FORK="$(git -C "$REPO" merge-base "$BASE" "$HEAD")" || fail "$BASE and $HEAD have no common history (no merge base)"
  git -C "$REPO" diff --binary "$FORK" "$HEAD" > "$OUT/change.patch"
  git -C "$REPO" archive "$HEAD" > "$OUT/head.tar"
fi

export OUT_DIR="$OUT"
# The run gets its own process group, so if this script is stopped (by the agent, a timeout or Ctrl-C),
# the browser, run.sh and the app server it started are stopped too and the port is freed.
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
