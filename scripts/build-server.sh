#!/usr/bin/env bash
# Builds the modified scrcpy server (see server-src/CHANGES.md) without gradle.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
export ANDROID_PLATFORM="${ANDROID_PLATFORM:-36}" ANDROID_BUILD_TOOLS="${ANDROID_BUILD_TOOLS:-36.0.0}"
if [[ -z "${JAVA_HOME:-}" ]]; then
  for j in "$HOME"/.local/share/jdks/temurin-17*/Contents/Home "$HOME"/.local/share/jdks/temurin-17*; do
    [[ -x "$j/bin/javac" ]] && JAVA_HOME="$j" && break
  done
fi
export JAVA_HOME; export PATH="$JAVA_HOME/bin:$PATH"
BUILD="$ROOT/.build-server"; mkdir -p "$BUILD" "$ROOT/Resources"
(cd "$ROOT/server-src/server" && BUILD_DIR="$BUILD" ./build_without_gradle.sh)
# Fixed timestamps/permissions make the archive reproducible
(cd "$BUILD" && rm -rf x && mkdir x && cd x && unzip -q ../scrcpy-server && touch -t 202601010000 classes*.dex && TZ=UTC zip -X -q -9 ../server.zip classes*.dex)
mv "$BUILD/server.zip" "$ROOT/Resources/scrcpy-server"; rm -rf "$BUILD"
shasum -a 256 "$ROOT/Resources/scrcpy-server"
