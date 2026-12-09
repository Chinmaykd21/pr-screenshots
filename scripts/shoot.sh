#!/usr/bin/env bash
# Take before/after screenshots. Each is a separate image; labels go in the PR text, never in the image.
# Links mode:  shoot.sh --out DIR [--before-url URL] --after-url URL
# Start mode:  shoot.sh --out DIR --repo DIR --base REF --head REF --start CMD --port N [--env-file FILE] [--timeout SECONDS]
# Either mode: [--runner auto|host|docker]
# DIR must hold spec.json.
#
# Runner. host: this machine's Node drives an installed Chrome/Chromium/Edge/Brave (PW_EXECUTABLE overrides).
#   Playwright comes from the project, else playwright-core is fetched once into ~/.cache/pr-screenshots.
#   Nothing global is installed, no browser is downloaded. docker: Playwright's image (~4 GB first run);
#   localhost links are forwarded on the same port, so the server must listen on 127.0.0.1 or all interfaces.
#   auto (default): host, else Docker if running, else FAILED naming what is missing.
# Start mode. Copies the code at merge-base(BASE, HEAD) into DIR/app (working copy untouched), installs,
#   starts, shoots "before"; then a fresh HEAD copy reusing node_modules (reinstalls only if a lockfile or
#   package.json changed), shoots "after". Package manager: packageManager field (full version, e.g.
#   pnpm@9.0.0), else the lockfile; installed at the repo root so workspaces work. PORT is exported; put
#   $PORT in --start (single quotes) if the tool needs a flag. Stops if --port already answers; follows the
#   app to another port only if its own log names exactly one that was not listening before (NOTE line).
#   No untracked .env reaches the app unless --env-file. --timeout (default 600s) waits for the app.
#   Logs: DIR/run.log, DIR/install-*.log, DIR/server-*.log.
# Output: "RUNNER<TAB>host (browser)" or "RUNNER<TAB>docker (image)", then per shot:
#   name<TAB>after.png<TAB>before.png                   both worked
#   name<TAB>after.png<TAB>BEFORE-MISSING<TAB>reason    after only
#   name<TAB>FAILED<TAB>reason                          no after image (reason also in DIR/after-<name>.json)
#   NOTE<TAB>the app ran on port N, not M; used N
# or one "FAILED<TAB>reason" line when nothing could run. Exit 0 if at least one image was made.
set -euo pipefail

IMAGE="mcr.microsoft.com/playwright:v1.59.1-noble"
PW_VERSION="1.59.1"
HERE="$(cd "$(dirname "$0")" && pwd)"
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/pr-screenshots"
OUT="" BEFORE_URL="" AFTER_URL="" REPO="" BASE="" HEAD="" START="" PORT="" ENV_FILE="" RUNNER=auto TIMEOUT=600

while [ $# -gt 0 ]; do
  case "$1" in
    --out|--before-url|--after-url|--repo|--base|--head|--start|--port|--env-file|--runner|--timeout)
      [ -n "${2:-}" ] || { echo "$1 needs a value" >&2; exit 2; }
      case "$1" in
        --out) OUT="$2" ;; --before-url) BEFORE_URL="$2" ;; --after-url) AFTER_URL="$2" ;;
        --repo) REPO="$2" ;; --base) BASE="$2" ;; --head) HEAD="$2" ;; --start) START="$2" ;;
        --port) PORT="$2" ;; --env-file) ENV_FILE="$2" ;; --runner) RUNNER="$2" ;; --timeout) TIMEOUT="$2" ;;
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
cp "$HERE/capture.cjs" "$HERE/run.sh" "$HERE/in-container.sh" "$OUT/"
rm -f "$OUT"/summary.tsv "$OUT"/before-*.png "$OUT"/after-*.png "$OUT"/before-*.json "$OUT"/after-*.json
: > "$OUT/run.log"

# --- Which runner: this machine (Node + an installed browser) or Docker -------------------------
WHY_NOT_HOST="" BROWSER=""
host_ok() {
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
      npm install --prefix "$CACHE/pw-core-$PW_VERSION" --no-audit --no-fund --no-save "playwright-core@$PW_VERSION" >> "$OUT/run.log" 2>&1 || true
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
WHY_NOT_DOCKER=""
docker_ok() {
  command -v docker > /dev/null || { WHY_NOT_DOCKER="Docker is not installed"; return 1; }
  docker info > /dev/null 2>&1 || { WHY_NOT_DOCKER="Docker is not running"; return 1; }
}

case "$RUNNER" in
  host) host_ok || { printf 'FAILED\tcannot run on this machine: %s\n' "$WHY_NOT_HOST"; exit 1; } ;;
  docker) docker_ok || { printf 'FAILED\t%s\n' "$WHY_NOT_DOCKER"; exit 1; } ;;
  auto)
    if host_ok; then RUNNER=host
    elif docker_ok; then RUNNER=docker
    else printf 'FAILED\tno way to run a browser: %s, and %s\n' "$WHY_NOT_HOST" "$WHY_NOT_DOCKER"; exit 1; fi ;;
  *) echo "--runner must be auto, host or docker" >&2; exit 2 ;;
esac
if [ "$RUNNER" = host ]; then printf 'RUNNER\thost (%s)\n' "$BROWSER"; else printf 'RUNNER\tdocker (%s)\n' "$IMAGE"; fi

# --- Run ------------------------------------------------------------------------------------------
set +e
if [ -n "$REPO" ]; then
  FORK="$(git -C "$REPO" merge-base "$BASE" "$HEAD")" || { printf 'FAILED\tcould not find where %s branched off %s\n' "$HEAD" "$BASE"; exit 1; }
  git -C "$REPO" diff --binary "$FORK" "$HEAD" > "$OUT/change.patch"
  git -C "$REPO" archive "$HEAD" > "$OUT/head.tar"
fi

if [ "$RUNNER" = host ]; then
  export OUT_DIR="$OUT"
  if [ -n "$REPO" ]; then
    rm -rf "$OUT/app" && mkdir -p "$OUT/app"
    git -C "$REPO" archive "$FORK" | tar -x -C "$OUT/app"
    APP_DIR="$OUT/app" HEAD_ARCHIVE="$OUT/head.tar" START_CMD="$START" APP_PORT="$PORT" START_TIMEOUT="$TIMEOUT" ENV_FILE="$ENV_FILE" \
      bash "$OUT/run.sh" >> "$OUT/run.log" 2>&1
  else
    {
      [ -z "$BEFORE_URL" ] || node "$OUT/capture.cjs" before "$BEFORE_URL"
      node "$OUT/capture.cjs" after "$AFTER_URL"
    } >> "$OUT/run.log" 2>&1
  fi
else
  docker_args=(--rm -i -v "$OUT:/out" -v pr-screenshots-cache:/cache -e "PW_VERSION=$PW_VERSION")
  if [ -n "$REPO" ]; then
    [ -n "$ENV_FILE" ] && docker_args+=(--env-file "$ENV_FILE")
    git -C "$REPO" archive "$FORK" | docker run "${docker_args[@]}" \
      -e MODE=start -e "HEAD_ARCHIVE=/out/head.tar" -e "START_CMD=$START" -e "APP_PORT=$PORT" -e "START_TIMEOUT=$TIMEOUT" \
      "$IMAGE" bash /out/in-container.sh >> "$OUT/run.log" 2>&1
  else
    docker run "${docker_args[@]}" -e MODE=links -e "BEFORE_URL=$BEFORE_URL" -e "AFTER_URL=$AFTER_URL" \
      "$IMAGE" bash /out/in-container.sh < /dev/null >> "$OUT/run.log" 2>&1
  fi
fi
set -e

if [ -s "$OUT/summary.tsv" ]; then
  grep -E '^the app ran on port [0-9]+, not [0-9]+; used [0-9]+$' "$OUT/run.log" | sort -u | sed 's/^/NOTE\t/' || true
  sed "s#	/out/#	$OUT/#g" "$OUT/summary.tsv"
  grep -q '\.png' "$OUT/summary.tsv" || exit 1
else
  printf 'FAILED\t%s\n' "$(grep -v '^[[:space:]]*$' "$OUT/run.log" | tail -1)"
  exit 1
fi
