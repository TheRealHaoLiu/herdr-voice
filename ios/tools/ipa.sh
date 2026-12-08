#!/bin/sh
# ipa.sh [output folder]: builds the phone app for a real device and packs it as HerdrVoice-<commit>.ipa, for a tool
# that signs and installs it by itself (Sideloadly, SideStore). Prints where the file is.
#
# The build is signed as Xcode signs it, with the team and bundle identifier of App/Local.xcconfig and the profile this
# Mac already has; Apple is not asked for anything. The tool signs the app again with its own profile. Nothing is
# installed on a phone. Build products and the file stay in the cache folder ($HERDR_VOICE_IPA_BUILD, default
# ~/Library/Caches/herdr-voice-build/ipa), never in the working copy. A file of the same name already there is moved to
# the Trash, not deleted. CONFIGURATION chooses Debug (the default, what Xcode's Run installs) or Release.
set -eu
here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/../.." && pwd -P)
cache=${HERDR_VOICE_IPA_BUILD:-$HOME/Library/Caches/herdr-voice-build/ipa}
out=${1:-$cache}
mkdir -p "$cache" "$out"
out=$(cd "$out" && pwd -P)
case "$out/" in
  "$repo"/*) echo "ipa.sh: the output folder is inside the working copy; give one outside it" >&2; exit 2;;
esac
[ -f "$here/../App/Local.xcconfig" ] || { echo "ipa.sh: no ios/App/Local.xcconfig (see ios/README.md)" >&2; exit 2; }
configuration=${CONFIGURATION:-Debug}

commit=$(git -C "$repo" rev-parse --short HEAD)
[ -z "$(git -C "$repo" status --porcelain --untracked-files=no)" ] || commit="$commit-changed"

xcodebuild -project "$here/../App/HerdrVoice.xcodeproj" -scheme HerdrVoice -configuration "$configuration" \
  -destination generic/platform=iOS -derivedDataPath "$cache/dd" build >"$cache/build.log" 2>&1 ||
  { echo "ipa.sh: the build failed; see $cache/build.log" >&2; exit 3; }
app="$cache/dd/Build/Products/$configuration-iphoneos/HerdrVoice.app"
[ -d "$app" ] || { echo "ipa.sh: no app at $app" >&2; exit 3; }
sh "$here/check-app.sh" "$app" >"$cache/check.log" 2>&1 || { echo "ipa.sh: the app failed check-app.sh; see $cache/check.log" >&2; exit 3; }

ipa="$out/HerdrVoice-$commit.ipa"
trash="$HOME/.Trash/herdr-voice-ipa-$(/bin/date +%Y%m%d-%H%M%S)"
if [ -e "$ipa" ]; then mkdir -p "$trash"; mv "$ipa" "$trash/"; fi
stage=$(mktemp -d "$cache/stage.XXXXXX")
mkdir "$stage/Payload"
ditto "$app" "$stage/Payload/HerdrVoice.app"
(cd "$stage" && zip -qry "$ipa" Payload)
mkdir -p "$trash"; mv "$stage" "$trash/"
echo "$ipa"
