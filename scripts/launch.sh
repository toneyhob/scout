#!/bin/sh
# Launch an app in a booted simulator with ScoutProbe injected.
# usage: scripts/launch.sh <udid> [bundle-id] [extra launch args...]
set -eu
cd "$(dirname "$0")/.."
UDID=$1; shift
BUNDLE=${1:-com.tvs.truevisionsnow.stg}; [ $# -gt 0 ] && shift
xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="$PWD/build/ScoutProbe.dylib" \
SIMCTL_CHILD_SCOUT_HOST_PORT=${SCOUT_HOST_PORT:-7420} \
  xcrun simctl launch "$UDID" "$BUNDLE" "$@"
