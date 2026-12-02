#!/bin/sh
# push-models.sh [app id]: copies the models tools/fetch.sh unpacked to the device adb reaches, into the
# app's own folder on shared storage (Android/data/<app id>/files/models), about 1.3 GB. The app must
# have been opened once, so that folder exists. A model already on the device is left alone.
# ANDROID_SERIAL chooses the device when more than one is attached.
set -eu
app=${1:-com.example.herdrvoice}
cache=${HERDR_VOICE_ANDROID_BUILD:-$HOME/Library/Caches/herdr-voice-monorepo-build/android}
dest=/sdcard/Android/data/$app/files/models
adb shell "[ -d '$dest' ]" || { echo "push-models.sh: no $dest on the device; open the app once first" >&2; exit 2; }
for m in parakeet/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8 supertonic/sherpa-onnx-supertonic-3-tts-int8-2026-05-11 piper/vits-piper-en_US-lessac-medium kokoro/kokoro-en-v0_19; do
  src="$cache/dl/$m"
  [ -d "$src" ] || { echo "push-models.sh: no $src; run tools/fetch.sh first" >&2; exit 2; }
  if adb shell "[ -d '$dest/$(basename "$m")' ]"; then echo "already there: $(basename "$m")"; continue; fi
  adb push "$src" "$dest/" | tail -1
done
adb shell "[ -f '$dest/lexicon-en-us.txt' ]" || adb push "$cache/dl/lexicon/lexicon-en-us.txt" "$dest/" | tail -1
