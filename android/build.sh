#!/bin/sh
# build.sh [gradle task…]: builds the debug app (default task: assembleDebug) and prints where the APK is.
#
# Nothing is installed on a device. Build products, Gradle's own downloads and its project cache all
# stay in the cache folder ($HERDR_VOICE_ANDROID_BUILD, default
# ~/Library/Caches/herdr-voice-monorepo-build/android), never in the working copy.
# Needs a JDK (17 or newer) and the Android SDK with platform 36 and its build tools; JAVA_HOME and
# ANDROID_HOME are used when set, otherwise the places Homebrew puts them. Run tools/fetch.sh first.
set -eu
here=$(cd "$(dirname "$0")" && pwd -P)
cache=${HERDR_VOICE_ANDROID_BUILD:-$HOME/Library/Caches/herdr-voice-monorepo-build/android}
export HERDR_VOICE_ANDROID_BUILD="$cache"
if [ -z "${JAVA_HOME:-}" ] && [ -d /opt/homebrew/opt/openjdk@21 ]; then export JAVA_HOME=/opt/homebrew/opt/openjdk@21; fi
if [ -z "${ANDROID_HOME:-}" ] && [ -d /opt/homebrew/share/android-commandlinetools ]; then
  export ANDROID_HOME=/opt/homebrew/share/android-commandlinetools
fi
[ -n "${ANDROID_HOME:-}" ] || { echo "build.sh: set ANDROID_HOME to the Android SDK" >&2; exit 2; }
export GRADLE_USER_HOME="${GRADLE_USER_HOME:-$cache/gradle-home}"
[ -f "$cache/dl/aar/sherpa-onnx-2.0.3.aar" ] || { echo "build.sh: run tools/fetch.sh first" >&2; exit 2; }

[ $# -gt 0 ] || set -- assembleDebug
"$here/gradlew" -p "$here" --project-cache-dir "$cache/gradle-project" -Pkotlin.project.persistent.dir="$cache/kotlin" "$@"
apk="$cache/build/app/outputs/apk/debug/app-debug.apk"
[ ! -f "$apk" ] || echo "$apk"
