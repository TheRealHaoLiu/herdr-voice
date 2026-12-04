#!/bin/sh
# build.sh <output-folder>: builds HerdrVoiceHelper.app (release) into <output-folder>.
#
# There is no default folder: the app is never put in ~/Applications or anywhere else unasked. Nothing is opened,
# registered or installed, and no login item is made. The bundle is signed ad hoc (no keychain, no identity).
# Build products stay in the cache folder ($HERDR_VOICE_HELPER_BUILD, default
# ~/Library/Caches/herdr-voice-build/mac-helper/build), never in the working copy.
# A bundle already at <output-folder>/HerdrVoiceHelper.app is moved to the Trash, not deleted.
# The bundle carries the voice server (Contents/Resources/server-kit) and, when this machine has one, its bun.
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
scratch=${HERDR_VOICE_HELPER_BUILD:-$HOME/Library/Caches/herdr-voice-build/mac-helper/build}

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

# The voice server the helper runs (Contents/Resources/server-kit), in the layout it expects: server/ (with bin/), and the
# host/ and programs/ it reads from ../. No tests. And the bun of this build machine, so nothing else has to be installed;
# without one the helper looks for a bun on the Mac it runs on.
kit="$stage/Contents/Resources/server-kit"
mkdir -p "$kit/server/bin" "$kit/host" "$kit/programs" "$kit/bin"
for f in server.ts core.ts rules.ts speech.ts index.html config.example.json; do cp "$repo/server/$f" "$kit/server/$f"; done
cp "$repo/server/bin/herdr-voice-server" "$repo/server/bin/setup" "$kit/server/bin/"
for f in say hear hooks instruction; do cp "$repo/host/$f" "$kit/host/$f"; done
for f in "$repo/programs"/*; do
  if [ -f "$f" ] && [ "$(basename "$f")" != README.md ]; then cp "$f" "$kit/programs/"; fi
done
chmod 755 "$kit/server/bin/herdr-voice-server" "$kit/server/bin/setup" "$kit/host/say" "$kit/host/hear" "$kit/host/hooks"
bun_found=$(command -v bun 2>/dev/null || true)
if [ -n "$bun_found" ] && [ -x "$bun_found" ]; then
  cp -L "$bun_found" "$kit/bin/bun"
  chmod 755 "$kit/bin/bun"
  # its own ad hoc signature, without the hardened runtime (bun's JIT needs no entitlement then)
  codesign --force --sign - "$kit/bin/bun"
  bundled=yes
else
  rmdir "$kit/bin"
  bundled=no
fi

codesign --force --deep --sign - "$stage"
if [ -e "$out/$name" ]; then mkdir -p "$trash"; mv "$out/$name" "$trash/"; fi
mv "$stage" "$out/$name"
echo "Built $out/$name"
if [ "$bundled" = yes ]; then
  v=$("$out/$name/Contents/Resources/server-kit/bin/bun" --version 2>/dev/null || true)
  if [ -n "$v" ]; then echo "The bundle carries bun $v (from $bun_found)."
  else echo "build.sh: the bundled bun does not run after signing; the helper will look for one on the Mac" >&2; fi
else
  echo "No bun on this build machine: the helper is built without a bundled runtime and looks for bun on the Mac it runs on."
fi
