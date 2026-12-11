#!/usr/bin/env bash
# Headless browser for agents whose sandbox can't start one. Run OUTSIDE the sandbox, then pass --browser-url to shoot.sh.
#   browser.sh start [--port N]   prints "BROWSER_URL<TAB>http://127.0.0.1:N" (+ "SCREEN<TAB>W H" on macOS); random free port by default
#   browser.sh stop               closes it, deletes its profile
# 127.0.0.1 only, empty private profile, stops after 1h. Any local user can drive it: not for shared machines.
set -euo pipefail
umask 077

HERE="$(cd "$(dirname "$0")" && pwd)"
# Per-user folder, never a shared fixed /tmp path.
DIR="${TMPDIR:-/tmp}"; DIR="${DIR%/}/pr-screenshots-browser-$(id -u)"
CMD="${1:-}"; shift || true
PORT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --port) [ -n "${2:-}" ] || { echo "--port needs a value" >&2; exit 2; }; PORT="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
if [ -n "$PORT" ]; then
  case "$PORT" in *[!0-9]*) echo "--port must be a number" >&2; exit 2 ;; esac
  [ "$PORT" -ge 1024 ] && [ "$PORT" -le 65535 ] || { echo "--port must be 1024-65535" >&2; exit 2; }
fi

if [ -e "$DIR" ] || [ -L "$DIR" ]; then
  [ -d "$DIR" ] && [ ! -L "$DIR" ] && [ -O "$DIR" ] || { echo "$DIR is not this user's own folder; remove it or set TMPDIR" >&2; exit 1; }
fi

# PID from pid file $1, only if its command line still has $2 (never kill a reused PID).
pid_of() {
  local pid cmd
  pid="$(cat "$DIR/$1" 2> /dev/null)" || return 1
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  cmd="$(ps -ww -o command= -p "$pid" 2> /dev/null)" || return 1
  case "$cmd" in *"$2"*) echo "$pid" ;; *) return 1 ;; esac
}
browser_pid() { pid_of pid "--user-data-dir=$DIR/profile"; }

# mkdir is atomic; a dead run's lock is removed.
LOCK="$DIR.lock"
unlock() { rm -rf "$LOCK"; }
lock() {
  local end=$(( SECONDS + 60 )) holder
  while ! mkdir -m 700 "$LOCK" 2> /dev/null; do
    if [ -e "$LOCK" ] || [ -L "$LOCK" ]; then
      [ -d "$LOCK" ] && [ ! -L "$LOCK" ] && [ -O "$LOCK" ] || { echo "$LOCK is not this user's own folder; remove it" >&2; exit 1; }
    fi
    holder="$(cat "$LOCK/pid" 2> /dev/null || true)"
    case "$holder" in
      ''|*[!0-9]*) [ "$SECONDS" -lt "$end" ] || unlock ;;
      *) kill -0 "$holder" 2> /dev/null || unlock ;;
    esac
    [ "$SECONDS" -lt $(( end + 5 )) ] || { echo "another browser.sh start or stop is still running; try again" >&2; exit 1; }
    sleep 0.3
  done
  echo $$ > "$LOCK/pid"
  trap unlock EXIT
}
port_taken() {
  if command -v lsof > /dev/null; then [ -n "$(lsof -nP -iTCP:"$1" -sTCP:LISTEN -t 2> /dev/null)" ] && return 0
  elif command -v ss > /dev/null; then [ -n "$(ss -ltnH "sport = :$1" 2> /dev/null)" ] && return 0; fi
  answers "$1"
}
listeners() {
  if command -v lsof > /dev/null; then lsof -nP -iTCP@127.0.0.1:"$1" -sTCP:LISTEN -t 2> /dev/null || true
  elif command -v ss > /dev/null; then ss -ltnpH "sport = :$1" 2> /dev/null | grep -o 'pid=[0-9]*' | cut -d= -f2 || true
  else return 2; fi
}
# Port $1 is served by our browser's PID (never reuse another's endpoint); without lsof/ss: alive + answering.
ours() {
  local pid l rc=0
  pid="$(browser_pid)" || return 1
  answers "$1" || return 1
  l="$(listeners "$1")" || rc=$?
  [ "$rc" -eq 2 ] && return 0
  printf '%s\n' "$l" | grep -qx "$pid"
}
answers() { curl -s -m 1 -o /dev/null "http://127.0.0.1:$1/json/version"; }
report() {
  printf 'BROWSER_URL\thttp://127.0.0.1:%s\n' "$(cat "$DIR/port")"
  if [ "$(uname)" = Darwin ]; then
    printf 'SCREEN\t%s\n' "$(osascript -l JavaScript -e 'ObjC.import("AppKit"); var s = $.NSScreen.mainScreen.frame.size; s.width + " " + s.height' 2> /dev/null || echo unknown)"
  fi
}
stop_procs() {
  local pid
  if pid="$(pid_of timer "$DIR")"; then kill "$pid" 2> /dev/null || true; fi
  if pid="$(browser_pid)"; then
    kill "$pid" 2> /dev/null || true
    for _ in $(seq 1 20); do kill -0 "$pid" 2> /dev/null || return 0; sleep 0.5; done
    if browser_pid > /dev/null; then kill -9 "$pid" 2> /dev/null || true; fi
  fi
}

# 1h timer kills the PID only if it's still our browser; TERM also stops its sleep.
# shellcheck disable=SC2016
TIMER='trap "kill \$s 2> /dev/null; exit 0" TERM
sleep 3600 & s=$!; wait "$s"
case "$(ps -ww -o command= -p "$1" 2> /dev/null)" in *"--user-data-dir=$2/profile"*) kill "$1" ;; esac'

case "$CMD" in
  start)
    lock
    if [ -f "$DIR/port" ] && browser_pid > /dev/null && ours "$(cat "$DIR/port")"; then report; exit 0; fi
    # Random port, so the browser isn't at a well-known address.
    if [ -z "$PORT" ]; then
      PORT="$(node -e 'const s = require("net").createServer().listen(0, "127.0.0.1", () => { console.log(s.address().port); s.close(); })')" \
        && [ -n "$PORT" ] || { echo "could not pick a free port (is Node.js installed?); pass --port N" >&2; exit 1; }
    fi
    if port_taken "$PORT"; then echo "port $PORT is already in use by another program; pick another with --port" >&2; exit 1; fi
    EXE="${PW_EXECUTABLE:-$(node "$HERE/capture.cjs" --find-browser)}"
    [ -n "$EXE" ] || { echo "no browser found: install Google Chrome (or Chromium/Edge/Brave), or set PW_EXECUTABLE" >&2; exit 1; }
    stop_procs   # our stale browser (lock held)
    rm -rf "$DIR" && mkdir -m 700 "$DIR" && mkdir "$DIR/profile"
    nohup "$EXE" --user-data-dir="$DIR/profile" --headless --remote-debugging-address=127.0.0.1 --remote-debugging-port="$PORT" \
      --no-first-run --no-default-browser-check --disable-extensions about:blank \
      > "$DIR/browser.log" 2>&1 < /dev/null &
    PID=$!
    echo "$PID" > "$DIR/pid"; echo "$PORT" > "$DIR/port"
    nohup bash -c "$TIMER" pr-screenshots-timer "$PID" "$DIR" > /dev/null 2>&1 < /dev/null &
    TPID=$!; echo "$TPID" > "$DIR/timer"
    WHY="it did not answer on port $PORT within 20 seconds"
    end=$(( SECONDS + 20 ))
    while [ "$SECONDS" -lt "$end" ]; do
      ours "$PORT" && { report; exit 0; }
      kill -0 "$PID" 2> /dev/null || { WHY="it exited: $(tail -1 "$DIR/browser.log" 2> /dev/null || true)"; break; }
      sleep 0.5
    done
    if [ "${WHY#it exited}" = "$WHY" ] && answers "$PORT"; then WHY="port $PORT answers, but not from the browser started here"; fi
    kill "$TPID" 2> /dev/null || true
    kill "$PID" 2> /dev/null || true
    for _ in $(seq 1 20); do kill -0 "$PID" 2> /dev/null || break; sleep 0.5; done
    kill -9 "$PID" 2> /dev/null || true
    rm -rf "$DIR"
    echo "the browser did not start: $WHY" >&2; exit 1 ;;
  stop)
    lock
    stop_procs
    rm -rf "$DIR"; echo "stopped" ;;
  *) echo "usage: browser.sh start [--port N] | stop" >&2; exit 2 ;;
esac
