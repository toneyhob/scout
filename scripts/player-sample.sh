#!/bin/bash
# The sample player app (Samples/PlayerSample), the proof that SCOUT reads any AVPlayer.
#   scripts/player-sample.sh build    compiles it into build/player-sample/PlayerSample.app
#   scripts/player-sample.sh probe    also runs it with the probe on a simulator of its own, playing
#                                     assets/player-clip, and checks what the probe says; needs scripts/build-probe.sh
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build/player-sample/PlayerSample.app

build() {
  rm -rf "$APP"
  mkdir -p "$APP"
  cp Samples/PlayerSample/Info.plist "$APP/"
  xcrun --sdk appletvsimulator swiftc -parse-as-library -swift-version 5 \
    -target arm64-apple-tvos17.0-simulator -module-cache-path build/player-sample/modules \
    Samples/PlayerSample/PlayerSample.swift -o "$APP/PlayerSample"
  codesign --force --sign - "$APP"
}

probe() {
  local probe=$PWD/build/tvos/ScoutProbe.dylib scout runtime
  scout=$(swift build --show-bin-path)/scout
  [ -f "$probe" ] || { echo "Couldn't find $probe — run scripts/build-probe.sh"; exit 1; }
  [ -x "$scout" ] || { echo "Couldn't find $scout — run scripts/build-probe.sh"; exit 1; }
  runtime=$(xcrun simctl list runtimes available | sed -n 's/^tvOS .* - \(com\.apple\.[^ ]*\).*/\1/p' | tail -1)
  [ -n "$runtime" ] || { echo "No tvOS Simulator runtime is installed"; exit 1; }

  # Only this name is ever deleted, and no other simulator has it.
  NAME="scout-player-sample-$$-$(date +%s)"
  CHECK=
  cleanup() {
    trap - EXIT INT TERM HUP
    [ -z "$CHECK" ] || kill "$CHECK" 2>/dev/null || true
    xcrun simctl shutdown "$NAME" >/dev/null 2>&1 || true
    xcrun simctl delete "$NAME" >/dev/null 2>&1 || true
  }
  trap cleanup EXIT
  trap 'exit 130' INT TERM HUP

  build
  UDID=$(xcrun simctl create "$NAME" com.apple.CoreSimulator.SimDeviceType.Apple-TV-4K-3rd-generation-1080p "$runtime")
  xcrun simctl bootstatus "$UDID" -b >/dev/null
  xcrun simctl install "$UDID" "$APP"
  # In the background, so an interruption is handled at once.
  python3 scripts/player-sample-probe.py "$UDID" "$probe" assets/player-clip "$scout" &
  CHECK=$!
  wait "$CHECK"
}

case ${1:-} in
  build) build ;;
  probe) probe ;;
  *) echo "usage: scripts/player-sample.sh build|probe"; exit 2 ;;
esac
