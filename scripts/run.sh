#!/usr/bin/env bash
# Start mode. Called by shoot.sh; not meant to be run by hand.
#   run.sh --detect DIR   print the package manager of DIR: bun, pnpm, yarn, yarn-berry, npm or none
#   run.sh                install, start, shoot "before"; start a fresh HEAD copy, shoot "after"
# Env: OUT_DIR (spec.json, change.patch, capture.cjs), APP_DIR (code at the fork point),
#      HEAD_ARCHIVE (tar of the pinned HEAD), START_CMD, APP_PORT, START_TIMEOUT (seconds), ENV_FILE (optional).
# Secrets: the install and the app run the PR's code, so they get this environment without tokens and keys
#   (see secret_vars); only the variables in ENV_FILE are set again, for the app.
set -euo pipefail

detect_pm() {
  local d="$1" pm="" major=""
  [ -f "$d/package.json" ] || { echo none; return; }
  # "packageManager": "bun@1.2.3" wins; otherwise the lockfile decides.
  read -r pm major < <(sed -nE 's/.*"packageManager"[[:space:]]*:[[:space:]]*"([a-z]+)@([0-9]+).*/\1 \2/p' "$d/package.json" | head -1; echo)
  if [ -z "$pm" ]; then
    if [ -f "$d/bun.lock" ] || [ -f "$d/bun.lockb" ]; then pm=bun
    elif [ -f "$d/pnpm-lock.yaml" ]; then pm=pnpm
    elif [ -f "$d/yarn.lock" ]; then pm=yarn
    else pm=npm; fi
  fi
  if [ "$pm" = yarn ] && { [ -f "$d/.yarnrc.yml" ] || [ "${major:-1}" -ge 2 ]; }; then pm=yarn-berry; fi
  echo "$pm"
}

if [ "${1:-}" = --detect ]; then
  [ -n "${2:-}" ] || { echo "--detect needs a directory" >&2; exit 2; }
  detect_pm "$2"; exit 0
fi

# Names of exported variables that hold credentials. They are unset only in the install and app subshells.
secret_vars() {
  compgen -e | grep -E '^(GH_TOKEN|GITHUB_TOKEN|GH_ENTERPRISE_TOKEN|GITHUB_ENTERPRISE_TOKEN|NPM_TOKEN|NODE_AUTH_TOKEN|ANTHROPIC_API_KEY|OPENAI_API_KEY|GOOGLE_APPLICATION_CREDENTIALS|AWS_.*|.*_TOKEN|.*_SECRET|.*_API_KEY|.*_PASSWORD)$' || true
}
unset_secrets() { local v; for v in $(secret_vars); do unset "$v"; done; }

# pnpm and yarn come from corepack when they are not installed themselves.
tool() { if command -v "$1" > /dev/null; then echo "$1"; else echo "corepack $1"; fi; }

install_deps() {
  case "$(detect_pm .)" in
    none) echo "no package.json: nothing to install" ;;
    bun) if [ -f bun.lock ] || [ -f bun.lockb ]; then bun install --frozen-lockfile; else bun install; fi ;;
    pnpm) if [ -f pnpm-lock.yaml ]; then $(tool pnpm) install --frozen-lockfile; else $(tool pnpm) install; fi ;;
    yarn) if [ -f yarn.lock ]; then $(tool yarn) install --frozen-lockfile; else $(tool yarn) install; fi ;;
    yarn-berry) if [ -f yarn.lock ]; then $(tool yarn) install --immutable; else $(tool yarn) install; fi ;;
    npm) if [ -f package-lock.json ]; then npm ci --no-audit --no-fund; else npm install --no-audit --no-fund; fi ;;
  esac
}

# Same rule as capture.cjs: a path starting with one "/" stays on localhost; anything else checks "/".
FIRST_PATH="$(node -p 'const p = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).shots[0].path; typeof p === "string" && /^\/(?![\/\\])/.test(p) ? p : "/"' "$OUT_DIR/spec.json")"
status_for() { curl -s -o /dev/null -m 10 -w '%{http_code}' "http://localhost:$1$FIRST_PATH" || true; }
status() { status_for "$APP_PORT"; }
port_busy() { [ "$(status)" != 000 ]; }
listening_ports() {
  if command -v lsof > /dev/null; then
    lsof -nP -iTCP -sTCP:LISTEN 2> /dev/null | sed -nE 's/.*:([0-9]+) \(LISTEN\).*/\1/p' | sort -nu
  elif command -v ss > /dev/null; then
    ss -ltnH 2> /dev/null | sed -nE 's/.*:([0-9]+)($|[[:space:]])/\1/p' | sort -nu
  fi
}
last_log_line() { grep -v '^[[:space:]]*$' "$1" | tail -1 | cut -c1-300 || true; }
readiness_port() {
  local log="$1" ports
  ports="$(sed "s/$(printf '\033')\[[0-9;]*m//g" "$log" | grep -Eio '(ready|local|listening).*https?://(localhost|127\.0\.0\.1|\[::1\]):[0-9]+' | grep -Eo 'https?://(localhost|127\.0\.0\.1|\[::1\]):[0-9]+' | sed -E 's#.*:([0-9]+)$#\1#' | sort -nu || true)"
  [ "$(printf '%s\n' "$ports" | grep -c .)" = 1 ] || return 1
  printf '%s\n' "$ports"
}

SERVER_PID="" REQUESTED_PORT="$APP_PORT" PORTS_BEFORE="" PORTS_SNAPSHOT_OK=0
start_app() {
  APP_PORT="$REQUESTED_PORT"
  set -m   # the app gets its own process group, so stopping it stops everything it started
  (
    unset_secrets
    if [ -n "${ENV_FILE:-}" ]; then set -a; . "$ENV_FILE"; set +a; fi
    PORT="$APP_PORT" exec bash -c "$START_CMD"
  ) < /dev/null > "$OUT_DIR/server-$1.log" 2>&1 &
  SERVER_PID=$!
  set +m
  echo "$SERVER_PID" > "$OUT_DIR/server.pid"   # lets shoot.sh stop the app if it is itself stopped
  local deadline=$(( SECONDS + START_TIMEOUT )) code real_port
  while [ "$SECONDS" -lt "$deadline" ]; do
    code="$(status)"
    # 502/503/504 are what dev servers answer while they are still building.
    case "$code" in
      000|502|503|504)
        if [ "$code" = 000 ] && real_port="$(readiness_port "$OUT_DIR/server-$1.log")" && [ "$real_port" != "$REQUESTED_PORT" ] && [ "$PORTS_SNAPSHOT_OK" = 1 ] && ! printf '%s\n' "$PORTS_BEFORE" | grep -qx "$real_port" && [ "$(status_for "$real_port")" != 000 ]; then
          APP_PORT="$real_port"
          echo "the app ran on port $APP_PORT, not $REQUESTED_PORT; used $APP_PORT"
          return 0
        fi
        ;;
      *) return 0 ;;
    esac
    if ! kill -0 "$SERVER_PID" 2> /dev/null; then
      if grep -qE 'EMFILE|too many open files' "$OUT_DIR/server-$1.log"; then
        echo "the app's dev server cannot watch files here (too many open files, usual inside an agent sandbox); use a build + preview start command instead"
      else
        echo "the app stopped before it answered on port $APP_PORT: $(last_log_line "$OUT_DIR/server-$1.log")"
      fi
      return 1
    fi
    sleep 2
  done
  echo "the app did not answer on port $APP_PORT within $START_TIMEOUT seconds; last log line: $(last_log_line "$OUT_DIR/server-$1.log")"; return 1
}
stop_app() {
  [ -n "$SERVER_PID" ] || return 0
  kill -TERM -- "-$SERVER_PID" 2> /dev/null || kill -TERM "$SERVER_PID" 2> /dev/null || true
  for _ in $(seq 1 30); do kill -0 "$SERVER_PID" 2> /dev/null || break; sleep 1; done
  kill -KILL -- "-$SERVER_PID" 2> /dev/null || true
  SERVER_PID=""
  rm -f "$OUT_DIR/server.pid"
  for _ in $(seq 1 15); do port_busy || return 0; sleep 1; done
}
trap stop_app EXIT
trap 'exit 130' INT TERM

cd "$APP_DIR"
export COREPACK_ENABLE_DOWNLOAD_PROMPT=0 CI=1

[ -n "${HEAD_ARCHIVE:-}" ] && [ -f "$HEAD_ARCHIVE" ] || { echo "HEAD_ARCHIVE is required for start mode" >&2; exit 2; }

if port_busy; then echo "port $APP_PORT is already in use by another program; stop it or pick another port"; exit 1; fi
command -v lsof > /dev/null || command -v ss > /dev/null && PORTS_SNAPSHOT_OK=1
PORTS_BEFORE="$(listening_ports)"

( unset_secrets; install_deps ) > "$OUT_DIR/install-before.log" 2>&1 || { echo "install failed: $(tail -1 "$OUT_DIR/install-before.log"); see install-before.log"; exit 1; }
start_app before
node "$OUT_DIR/capture.cjs" before "http://localhost:$APP_PORT" || true
stop_app

AFTER_APP_DIR="$OUT_DIR/app-after"
mkdir -p "$AFTER_APP_DIR"
tar -xf "$HEAD_ARCHIVE" -C "$AFTER_APP_DIR"
while IFS= read -r deps; do
  rel="${deps#"$APP_DIR/"}"
  mkdir -p "$AFTER_APP_DIR/$(dirname "$rel")"
  mv "$deps" "$AFTER_APP_DIR/$rel"
  rm -rf "$AFTER_APP_DIR/$rel/.cache"
done < <(find "$APP_DIR" -type d -name node_modules -prune -print)
APP_DIR="$AFTER_APP_DIR"
cd "$APP_DIR"
if grep -qE '^diff --git a/(.*/)?(package\.json|pnpm-lock\.yaml|yarn\.lock|package-lock\.json|bun\.lockb?) ' "$OUT_DIR/change.patch"; then
  ( unset_secrets; install_deps ) > "$OUT_DIR/install-after.log" 2>&1 || { echo "install failed: $(tail -1 "$OUT_DIR/install-after.log"); see install-after.log"; exit 1; }
fi
start_app after
node "$OUT_DIR/capture.cjs" after "http://localhost:$APP_PORT"
stop_app
