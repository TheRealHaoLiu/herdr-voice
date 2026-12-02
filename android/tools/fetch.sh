#!/bin/sh
# fetch.sh: downloads what the app and the speech trial need into the cache folder ($HERDR_VOICE_ANDROID_BUILD,
# default ~/Library/Caches/herdr-voice-monorepo-build/android), under dl/, and unpacks the models there.
# About 1 GB of downloads, 1.3 GB unpacked. Each file is checked against the checksum written here;
# a file already there and correct is not fetched again. Nothing goes into the working copy or onto a device.
#
#   the speech library   sherpa-onnx 2.0.3 for Android (Apache-2.0)
#   speech to text       Parakeet TDT 0.6B v2, 8-bit (English; the model the phone app and the Mac helper use)
#   the app's voice      Supertonic 3, 8-bit (the app reads with its tenth speaker)
#   two voices to compare in the trial: Piper "lessac" medium, and Kokoro 0.19
#   how words are pronounced, for both voices: lexicon-en-us.txt (sherpa-onnx 2 ignores a voice's espeak-ng-data)
set -eu
cache=${HERDR_VOICE_ANDROID_BUILD:-$HOME/Library/Caches/herdr-voice-monorepo-build/android}
base=https://github.com/k2-fsa/sherpa-onnx/releases/download

get() { # get <folder> <file name> <url> <sha256>
  dir="$cache/dl/$1"; file="$dir/$2"
  mkdir -p "$dir"
  if [ ! -f "$file" ] || ! echo "$4  $file" | shasum -a 256 -c - >/dev/null 2>&1; then
    echo "fetching $2"
    curl -sSL --fail -o "$file.part" "$3"
    echo "$4  $file.part" | shasum -a 256 -c - >/dev/null || { echo "fetch.sh: wrong checksum for $3" >&2; exit 3; }
    mv "$file.part" "$file"
  fi
}
unpack() { # unpack <folder> <file name> <folder it holds>
  [ -d "$cache/dl/$1/$3" ] || (cd "$cache/dl/$1" && tar xjf "$2")
}

get aar sherpa-onnx-2.0.3.aar "$base/v2.0.3/sherpa-onnx-2.0.3.aar" \
  4c766e2e74c9d33d595338c21fe3b305c73ba45d47e96a235675c33142a2ec50
get parakeet parakeet.tar.bz2 "$base/asr-models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8.tar.bz2" \
  6fc4426b54aa549a0019b8a75b8dea59164e71790a37ac56a045ad57f915f714
get supertonic supertonic.tar.bz2 "$base/tts-models/sherpa-onnx-supertonic-3-tts-int8-2026-05-11.tar.bz2" \
  82fa96f91c4ef8abaae3a14a3f4153facf88bed821d1f7331cec2700f432c427
get piper piper.tar.bz2 "$base/tts-models/vits-piper-en_US-lessac-medium.tar.bz2" \
  9e3febfacf0abf4270172d2958bcec246032b7e88efc2720840cc80c93de334e
get kokoro kokoro.tar.bz2 "$base/tts-models/kokoro-en-v0_19.tar.bz2" \
  912804855a04745fa77a30be545b3f9a5d15c4d66db00b88cbcd4921df605ac7
get lexicon lexicon-en-us.txt "$base/tts-models/lexicon-en-us.txt" \
  8b67ae549a465eee78f92ecb74644ad90c3c58ce65f19c68baf85878a10ef73a
unpack parakeet parakeet.tar.bz2 sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8
unpack supertonic supertonic.tar.bz2 sherpa-onnx-supertonic-3-tts-int8-2026-05-11
unpack piper piper.tar.bz2 vits-piper-en_US-lessac-medium
unpack kokoro kokoro.tar.bz2 kokoro-en-v0_19
echo "$cache/dl"
