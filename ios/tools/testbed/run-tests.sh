#!/bin/sh
# Start the test bed, run the Core tests against it, stop the test bed (even when tests fail).
# Everything it builds goes under ~/Library/Caches/herdr-voice-build/.
D="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$D/../.." && pwd)"
CACHE="$HOME/Library/Caches/herdr-voice-build"
sh "$D/start.sh" >/dev/null || exit 1
# The voice server the client tests start beside the bed (android/tools/testbed-server.sh) stops with it.
trap 'sh "$ROOT/../android/tools/testbed-server.sh" stop >/dev/null 2>&1; sh "$D/stop.sh"' EXIT
cd "$ROOT/Core" && swift test --scratch-path "$CACHE/core-build" "$@"
