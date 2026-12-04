#!/bin/sh
# testbed-server.sh start|stop: a herdr-voice server of its own beside the test bed of ios/tools/testbed, for the
# tests of android/client and for trying the app's client mode. It talks to the test bed's isolated herdr-core,
# keeps its state (a throwaway key and certificate) under the test bed's folder in the cache, and listens on
# this computer's loopback address only: port 28443, and the plain door for its certificate on 28444. It is in
# the network mode, so that it hands out pairing codes, with 127.0.0.1 as its "network" address, and with the test
# hook that makes it ask for approval even for requests from this computer (as it does for a phone).
# `start` prints PORT= and STATE= lines. Never touches the real server's state or the real account's core.
set -eu
D="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$D/../.." && pwd)"
. "$REPO/ios/tools/testbed/env.sh"
STATE="$TB/voice-server"
PORT="${HV_BED_SERVER_PORT:-28443}"
up() { [ -f "$STATE/pid" ] && kill -0 "$(cat "$STATE/pid")" 2>/dev/null; }
# The server itself: the bun that listens on the port (the process started below is a wrapper around it).
listener() { /usr/sbin/lsof -nP -a -c bun -tiTCP:"$PORT" -sTCP:LISTEN 2>/dev/null | head -1; }
case "${1:-}" in
start)
  tb_core_up || { echo "testbed-server: the test bed is not running (sh ios/tools/testbed/start.sh)" >&2; exit 1; }
  BUN="$(command -v bun)" || { echo "testbed-server: bun is not installed" >&2; exit 1; }
  mkdir -p "$STATE"
  HERDR_VOICE_STATE="$STATE" "$REPO/server/bin/setup" >/dev/null
  [ -f "$STATE/config.json" ] || echo '{}' > "$STATE/config.json"
  if ! up; then
    # The whole background job, not only its last command, gets the log for stdout and stderr and /dev/null for stdin:
    # otherwise the subshell keeps the caller's pipe open and a caller that reads until it closes never returns.
    ( cd "$REPO/server" && tb_env /usr/bin/env PATH="$TB_PATH:$(dirname "$BUN")" HERDR_VOICE_STATE="$STATE" HERDR_VOICE_PORT="$PORT" \
        HERDR_VOICE_MODE=network HERDR_VOICE_BIND=127.0.0.1 HERDR_VOICE_PAIR_APPROVAL=always HERDR_VOICE_CONFIG="$STATE/config.json" \
        nohup "$BUN" run server.ts ) >"$STATE/log" 2>&1 </dev/null &
    echo $! > "$STATE/pid"
    i=0
    until /usr/bin/nc -z 127.0.0.1 "$PORT" 2>/dev/null; do
      i=$((i + 1)); [ $i -lt 50 ] || { echo "testbed-server: the server did not start; see $STATE/log" >&2; exit 1; }
      up || { echo "testbed-server: the server stopped at once; see $STATE/log" >&2; exit 1; }
      sleep 0.2
    done
    L="$(listener)"; [ -z "$L" ] || echo "$L" > "$STATE/pid"
  fi
  echo "PORT=$PORT"; echo "STATE=$STATE" ;;
stop)
  if up; then kill "$(cat "$STATE/pid")" 2>/dev/null || true; fi
  L="$(listener)"; [ -z "$L" ] || kill "$L" 2>/dev/null || true
  i=0; while /usr/bin/nc -z 127.0.0.1 "$PORT" 2>/dev/null && [ $i -lt 25 ]; do i=$((i + 1)); sleep 0.2; done
  rm -f "$STATE/pid"; echo "testbed-server stopped" ;;
*) echo "usage: testbed-server.sh start|stop" >&2; exit 2 ;;
esac
