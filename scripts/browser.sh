#!/usr/bin/env bash
# A separate browser for agents whose sandbox cannot start one (shoot.sh then stops with a FAILED line
# naming this script). Run it OUTSIDE the sandbox: the person's own terminal, or one approved command.
#   browser.sh start [--port N]   prints "BROWSER_URL<TAB>http://127.0.0.1:N" and, on macOS, "SCREEN<TAB>W H"
#   browser.sh stop               closes it and deletes its profile
# Then pass --browser-url URL to shoot.sh. The browser is headless, listens on 127.0.0.1 only and uses its
# own empty profile (no sign-ins, cookies or history). Any program on this machine can drive it while it
# runs, so stop it when done; it stops itself after 8 hours. Browser: $PW_EXECUTABLE, else the first
# installed Chrome, Chromium, Edge or Brave (the same one shoot.sh would use).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
DIR="/tmp/pr-screenshots-browser"
CMD="${1:-}"; shift || true
PORT=9333
while [ $# -gt 0 ]; do
  case "$1" in
    --port) [ -n "${2:-}" ] || { echo "--port needs a value" >&2; exit 2; }; PORT="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

alive() { [ -f "$DIR/pid" ] && kill -0 "$(cat "$DIR/pid")" 2> /dev/null; }
answers() { curl -s -m 2 -o /dev/null "http://127.0.0.1:$1/json/version"; }
report() {
  printf 'BROWSER_URL\thttp://127.0.0.1:%s\n' "$(cat "$DIR/port")"
  if [ "$(uname)" = Darwin ]; then
    printf 'SCREEN\t%s\n' "$(osascript -l JavaScript -e 'ObjC.import("AppKit"); var s = $.NSScreen.mainScreen.frame.size; s.width + " " + s.height' 2> /dev/null || echo unknown)"
  fi
}

case "$CMD" in
  start)
    if alive && answers "$(cat "$DIR/port")"; then report; exit 0; fi
    if answers "$PORT"; then echo "port $PORT is already in use by another program; pick another with --port" >&2; exit 1; fi
    EXE="${PW_EXECUTABLE:-$(node "$HERE/capture.cjs" --find-browser)}"
    [ -n "$EXE" ] || { echo "no browser found: install Google Chrome (or Chromium/Edge/Brave), or set PW_EXECUTABLE" >&2; exit 1; }
    if [ -f "$DIR/timer" ]; then pkill -P "$(cat "$DIR/timer")" 2> /dev/null || true; fi
    rm -rf "$DIR" && mkdir -p "$DIR/profile"
    nohup "$EXE" --headless --remote-debugging-address=127.0.0.1 --remote-debugging-port="$PORT" \
      --user-data-dir="$DIR/profile" --no-first-run --no-default-browser-check --disable-extensions about:blank \
      > "$DIR/browser.log" 2>&1 < /dev/null &
    PID=$!
    echo "$PID" > "$DIR/pid"; echo "$PORT" > "$DIR/port"
    nohup bash -c "sleep 28800; kill $PID 2> /dev/null" > /dev/null 2>&1 < /dev/null &
    echo $! > "$DIR/timer"
    for _ in $(seq 1 40); do
      answers "$PORT" && { report; exit 0; }
      kill -0 "$PID" 2> /dev/null || break
      sleep 0.5
    done
    echo "the browser did not start: $(tail -1 "$DIR/browser.log" 2> /dev/null)" >&2; exit 1 ;;
  stop)
    if alive; then
      PID="$(cat "$DIR/pid")"; kill "$PID" 2> /dev/null || true
      for _ in $(seq 1 20); do kill -0 "$PID" 2> /dev/null || break; sleep 0.5; done
      kill -9 "$PID" 2> /dev/null || true
    fi
    # Stop the 8-hour timer too (killing its sleep ends it), so it can never kill an unrelated program.
    if [ -f "$DIR/timer" ]; then pkill -P "$(cat "$DIR/timer")" 2> /dev/null || true; fi
    rm -rf "$DIR"; echo "stopped" ;;
  *) echo "usage: browser.sh start [--port N] | stop" >&2; exit 2 ;;
esac
