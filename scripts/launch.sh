#!/bin/sh
# Launch an app in a booted simulator with ScoutProbe injected.
# usage: [SCOUT_PLATFORM=tvos|ios] scripts/launch.sh <udid> <bundle-id> [extra launch args...]
set -eu
cd "$(dirname "$0")/.."
UDID=$1; shift
BUNDLE=${1:?usage: scripts/launch.sh <udid> <bundle-id> [extra launch args...]}; shift
xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="$PWD/build/${SCOUT_PLATFORM:-tvos}/ScoutProbe.dylib" \
SIMCTL_CHILD_SCOUT_HOST_PORT=${SCOUT_HOST_PORT:-7420} \
  xcrun simctl launch "$UDID" "$BUNDLE" "$@"
