#!/bin/sh
# Builds ScoutProbe.dylib for the tvOS and iOS Simulators (arm64) and the scout CLI for macOS (debug, for development).
# One dylib per platform: a binary carries one platform, so tvOS and iOS cannot share one.
set -eu
cd "$(dirname "$0")/.."
build_probe() { # <sdk> <triple> <out dir>
  swift build -c debug --product ScoutProbe \
    --triple "$2" --sdk "$(xcrun --sdk "$1" --show-sdk-path)" \
    --scratch-path ".build/$3-sim"
  mkdir -p "build/$3"
  cp ".build/$3-sim/debug/libScoutProbe.dylib" "build/$3/ScoutProbe.dylib"
  codesign --force --sign - "build/$3/ScoutProbe.dylib"
}
build_probe appletvsimulator arm64-apple-tvos17.0-simulator tvos
build_probe iphonesimulator arm64-apple-ios17.0-simulator ios
swift build -c debug --product scout
echo "built build/tvos/ScoutProbe.dylib, build/ios/ScoutProbe.dylib and $(swift build --show-bin-path)/scout"
