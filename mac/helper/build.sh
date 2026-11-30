#!/bin/sh
# build.sh <output-folder>: builds HerdrVoiceHelper.app (release) into <output-folder>.
#
# There is no default folder: the app is never put in ~/Applications or anywhere else unasked. Nothing is opened,
# registered or installed, and no login item is made. The bundle is signed ad hoc (no keychain, no identity).
# Build products stay in the cache folder ($HERDR_VOICE_HELPER_BUILD, default
# ~/Library/Caches/herdr-voice-monorepo-build/mac-helper/build), never in the working copy.
# A bundle already at <output-folder>/HerdrVoiceHelper.app is moved to the Trash, not deleted.
set -eu
[ $# -eq 1 ] && [ -n "$1" ] || { echo "usage: build.sh <output-folder>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/../.." && pwd -P)
parent=$(dirname "$1")
mkdir -p "$parent"
out="$(cd "$parent" && pwd -P)/$(basename "$1")"
case "$out/" in
  "$repo"/*) echo "build.sh: the output folder is inside the working copy; give one outside it" >&2; exit 2;;
esac
mkdir -p "$out"
scratch=${HERDR_VOICE_HELPER_BUILD:-$HOME/Library/Caches/herdr-voice-monorepo-build/mac-helper/build}

swift build -c release --disable-keychain --package-path "$here" --scratch-path "$scratch"
bin=$(swift build -c release --disable-keychain --package-path "$here" --scratch-path "$scratch" --show-bin-path)
[ -x "$bin/HerdrVoiceHelper" ] || { echo "build.sh: no HerdrVoiceHelper in $bin" >&2; exit 3; }

name=HerdrVoiceHelper.app
stage="$out/.$name.new"
trash="$HOME/.Trash/herdr-voice-helper-$(date +%Y%m%d-%H%M%S)"
if [ -e "$stage" ]; then mkdir -p "$trash"; mv "$stage" "$trash/"; fi
mkdir -p "$stage/Contents/MacOS" "$stage/Contents/Resources"
cp "$bin/HerdrVoiceHelper" "$stage/Contents/MacOS/HerdrVoiceHelper"
# the resource bundles of the packages (the Core's host files, FluidAudio's data)
for b in "$bin"/*.bundle; do
  [ -e "$b" ] || continue
  cp -RL "$b" "$stage/Contents/Resources/"
done
cp "$here/Info.plist" "$stage/Contents/Info.plist"
plutil -lint "$stage/Contents/Info.plist" >/dev/null
codesign --force --deep --sign - "$stage"
if [ -e "$out/$name" ]; then mkdir -p "$trash"; mv "$out/$name" "$trash/"; fi
mv "$stage" "$out/$name"
echo "Built $out/$name"
