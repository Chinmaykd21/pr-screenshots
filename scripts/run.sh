#!/usr/bin/env bash
# Start mode. Called by shoot.sh; not meant to be run by hand.
#   run.sh --detect DIR   print the package manager of DIR: bun, pnpm, yarn, yarn-berry, npm or none
#   run.sh --without-secrets CMD...   run CMD without the variables below (used by shoot.sh)
#   run.sh                install, start, shoot "before"; start a fresh HEAD copy, shoot "after"
# Env: OUT_DIR (spec.json, change.patch, capture.cjs), APP_DIR (code at the fork point),
#      HEAD_ARCHIVE (tar of the pinned HEAD), START_CMD, APP_PORT, START_TIMEOUT (seconds), ENV_FILE (optional).
# Secrets: the install, the app and the browser driver run without secret variables (secret_vars), matched
#   by name, case-insensitive: *TOKEN, *TOKEN_*, *TOKENS*, *SECRET*, *PASSWORD*, *PASSWD*, *PASSPHRASE*,
#   *CREDENTIAL*, *API_KEY*/*APIKEY*, *ACCESS_KEY*, *PRIVATE_KEY*, a KEY/KEYS or PASS word (STRIPE_KEY,
#   DB_PASS), an AUTH word (npm_config__auth, *_authToken, YARN_NPM_AUTH_TOKEN/_IDENT, BUN_AUTH_TOKEN,
#   npm_config_//host/:_authToken, SSH_AUTH_SOCK), *_PAT, AWS_*, COREPACK_NPM_*, npm_config_username/email,
#   SSH_AGENT_PID, GPG_AGENT_INFO, GIT/SSH/SUDO_ASKPASS, VSCODE_GIT_IPC_HANDLE/ASKPASS_*, KRB5CCNAME;
#   and any variable whose value is a URL with a password (postgres://u:pw@..., https://u:pw@registry).
#   Not matched on purpose: PATH, HOME, USER, SHELL, TMPDIR, LANG, TERM, CI, NODE_ENV, PORT, npm_config_registry
#   and other npm_config_* settings, GIT_AUTHOR_* (AUTHOR is not AUTH), XAUTHORITY, TOKENIZERS_*, *_OAUTH flags.
#   Only the variables in ENV_FILE are set again, for the app (the one way to pass a token on purpose).
#   Files are not hidden: the PR's code runs as this user and can read ~/.npmrc, ~/.yarnrc.yml, ~/.netrc,
#   ~/.docker/config.json, gh's login and anything else this user can (see README "What it runs").
set -euo pipefail
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"   # run.sh changes folder before it calls itself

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

# Names of exported variables that hold credentials or reach an agent (ssh, gpg, git askpass). See the header.
SECRET_NAMES='TOKEN($|_|S($|_))|SECRET|PASSWORD|PASSWD|PASSPHRASE|CREDENTIAL|API_?KEY|ACCESS_?KEY|PRIVATE_?KEY|(^|_)KEYS?($|_)|(^|_)PASS($|_)|(^|_)AUTH($|_|TOKEN|IDENT)|(^|_)PAT$|^AWS_|^COREPACK_NPM_|^npm_config_(username|email)$|^SSH_AGENT_PID$|^GPG_AGENT_INFO$|^(GIT|SSH|SUDO)_ASKPASS$|^VSCODE_GIT_(IPC_HANDLE|ASKPASS_)|^KRB5CCNAME$'
URL_WITH_PASSWORD='[A-Za-z][A-Za-z0-9+.-]*://[^/@[:space:]]+:[^/@[:space:]]*@'
secret_vars() {
  local v
  compgen -e | grep -Ei "$SECRET_NAMES" || true
  for v in $(compgen -e | grep -E '^[A-Za-z_][A-Za-z0-9_]*$'); do
    [[ "${!v}" =~ $URL_WITH_PASSWORD ]] && echo "$v"
  done
  return 0
}
# Runs a command without them. env -u also removes names bash cannot unset (npm_config_//host/:_authToken).
without_secrets() {
  local v a=()
  while IFS= read -r v; do a+=(-u "$v"); done < <(secret_vars)
  exec env ${a[@]+"${a[@]}"} "$@"
}

if [ "${1:-}" = --without-secrets ]; then shift; without_secrets "$@"; fi
if [ "${1:-}" = --detect ]; then
  [ -n "${2:-}" ] || { echo "--detect needs a directory" >&2; exit 2; }
  detect_pm "$2"; exit 0
fi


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
if [ "${1:-}" = --install ]; then install_deps; exit; fi

# Same rule as capture.cjs: a path starting with one "/" stays on localhost; anything else checks "/".
FIRST_PATH="$(node -p 'const p = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).shots[0].path; typeof p === "string" && /^\/(?![\/\\])/.test(p) ? p : "/"' "$OUT_DIR/spec.json")"
status_for() { curl -s -o /dev/null -m 10 -w '%{http_code}' "http://localhost:$1$FIRST_PATH" || true; }
status() { status_for "$APP_PORT"; }
# Busy if anything listens on the port (even a program that never answers HTTP), or it answers.
port_busy() {
  if command -v lsof > /dev/null && [ -n "$(lsof -nP -iTCP:"$APP_PORT" -sTCP:LISTEN -t 2> /dev/null)" ]; then return 0; fi
  [ "$(status)" != 000 ]
}
listening_ports() {
  if command -v lsof > /dev/null; then
    lsof -nP -iTCP -sTCP:LISTEN 2> /dev/null | sed -nE 's/.*:([0-9]+) \(LISTEN\).*/\1/p' | sort -nu
  elif command -v ss > /dev/null; then
    ss -ltnH 2> /dev/null | sed -nE 's/.*:([0-9]+)($|[[:space:]])/\1/p' | sort -nu
  fi
}
last_log_line() { grep -v '^[[:space:]]*$' "$1" | tail -1 | cut -c1-300 || true; }
# The line that says why the app stopped: the first error line, else the last line.
error_line() {
  local l; l="$(grep -m1 -E 'EADDRINUSE|EACCES|[A-Za-z]*Error: |ERR!|error:' "$1" | cut -c1-300 || true)"
  [ -n "$l" ] && echo "$l" || last_log_line "$1"
}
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
  # ENV_FILE is loaded after the secrets are removed, so its variables reach the app.
  without_secrets bash -c 'if [ -n "${ENV_FILE:-}" ]; then set -a; . "$ENV_FILE"; set +a; fi; PORT="$1" exec bash -c "$START_CMD"' app "$APP_PORT" \
    < /dev/null > "$OUT_DIR/server-$1.log" 2>&1 &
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
          # Never follow it: a port nobody asked for may be another program's. Stop with a clear reason.
          echo "the app started on port $real_port, not $REQUESTED_PORT: make the start command use \$PORT, or pass --port $real_port"
          return 1
        fi
        ;;
      *) return 0 ;;
    esac
    if ! kill -0 "$SERVER_PID" 2> /dev/null; then
      if grep -qE 'EMFILE|too many open files' "$OUT_DIR/server-$1.log"; then
        echo "the app's dev server cannot watch files here (too many open files, usual inside an agent sandbox); use a build + preview start command instead"
      else
        local rc=0 why; wait "$SERVER_PID" 2> /dev/null || rc=$?
        why="$(error_line "$OUT_DIR/server-$1.log")"
        echo "the app stopped (exit code $rc) before it answered on port $APP_PORT${why:+: $why}"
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

( without_secrets bash "$SELF" --install ) > "$OUT_DIR/install-before.log" 2>&1 || { echo "install failed: $(tail -1 "$OUT_DIR/install-before.log"); see install-before.log"; exit 1; }
start_app before
( without_secrets node "$OUT_DIR/capture.cjs" before "http://localhost:$APP_PORT" ) || true
stop_app

AFTER_APP_DIR="$OUT_DIR/app-after"
rm -rf "$AFTER_APP_DIR"   # a fresh HEAD copy: no files from an earlier run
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
  ( without_secrets bash "$SELF" --install ) > "$OUT_DIR/install-after.log" 2>&1 || { echo "install failed: $(tail -1 "$OUT_DIR/install-after.log"); see install-after.log"; exit 1; }
fi
start_app after
( without_secrets node "$OUT_DIR/capture.cjs" after "http://localhost:$APP_PORT" )
stop_app
