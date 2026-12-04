#!/bin/sh
# Builds ScoutProbe.dylib for the tvOS Simulator (arm64) and scout-host for macOS.
set -eu
cd "$(dirname "$0")/.."
SDK=$(xcrun --sdk appletvsimulator --show-sdk-path)
swift build -c debug --product ScoutProbe \
  --triple arm64-apple-tvos17.0-simulator --sdk "$SDK" \
  --scratch-path .build/tvos-sim
swift build -c debug --product scout-host
mkdir -p build
cp .build/tvos-sim/debug/libScoutProbe.dylib build/ScoutProbe.dylib
codesign --force --sign - build/ScoutProbe.dylib
echo "built build/ScoutProbe.dylib and $(swift build --show-bin-path)/scout-host"
