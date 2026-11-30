#!/bin/sh
# Checks that a built app holds the files it installs on every machine, each byte for byte its source copy: host/say,
# host/hear and host/instruction at the repo root, every description in programs/ (not its README), and ios/tour.md.
# A stale build folder once shipped an app without the tour script; this fails on that.
# Usage: sh tools/check-app.sh <path to HerdrVoice.app>
D="$(cd "$(dirname "$0")" && pwd)"
ROOT="$D/../.."
APP=${1:-}
[ -n "$APP" ] && [ -d "$APP" ] || { echo "usage: check-app.sh <path to the .app>" >&2; exit 2; }
BUNDLE="$APP/HerdrVoiceCore_HerdrVoiceCore.bundle"
rc=0
[ -d "$BUNDLE" ] || { echo "FAIL: no resource bundle HerdrVoiceCore_HerdrVoiceCore.bundle in the app"; exit 1; }
# check <path in the bundle> <source>
check() {
  if [ -L "$BUNDLE/$1" ]; then echo "FAIL: $1 in the app is a link, not a file"; rc=1
  elif [ ! -f "$BUNDLE/$1" ]; then echo "FAIL: $1 is missing from the app's resource bundle"; rc=1
  elif ! cmp -s "$BUNDLE/$1" "$2"; then echo "FAIL: $1 in the app differs from its source"; rc=1
  else echo "ok: $1 is in the app and identical to the source"; fi
}
check say "$ROOT/host/say"
check hear "$ROOT/host/hear"
check instruction "$ROOT/host/instruction"
n=0
for f in "$ROOT/programs"/*; do
  [ -f "$f" ] || continue
  b=$(basename "$f")
  [ "$b" = README.md ] && continue
  check "programs/$b" "$f"; n=$((n + 1))
done
[ $n -gt 0 ] || { echo "FAIL: no program descriptions found in programs/"; rc=1; }
check tour.md "$D/../tour.md"
[ $rc = 0 ] && echo "PASS" || echo "FAILED"
exit $rc
