#!/bin/bash
# The sample player app (Samples/PlayerSample), the proof that SCOUT reads any AVPlayer.
#   scripts/player-sample.sh build             compiles it into build/player-sample/PlayerSample.app
#   scripts/player-sample.sh probe [version]   also runs it with the probe, playing assets/player-clip, and checks what
#                                              the probe says
#   scripts/player-sample.sh test [version]    plays Samples/PlayerSample/tests in a SCOUT of its own, records a test,
#                                              controls the app live, and checks every result
#   scripts/player-sample.sh live [version]    only the live control of `test`
# probe, test and live need scripts/build-probe.sh first. Each runs on simulators it makes and deletes: one with the
# newest tvOS and one with tvOS 18.5 when that is installed, or only the version given, such as 18.5.
set -euo pipefail
cd "$(dirname "$0")/.."
BUILT=build/player-sample
FAILED=build/player-sample/failed

build() { # <folder>
  APP=$1/PlayerSample.app
  rm -rf "$APP"
  mkdir -p "$APP"
  cp Samples/PlayerSample/Info.plist "$APP/"
  xcrun --sdk appletvsimulator swiftc -parse-as-library -swift-version 5 \
    -target arm64-apple-tvos17.0-simulator -module-cache-path build/player-sample/modules \
    Samples/PlayerSample/PlayerSample.swift -o "$APP/PlayerSample"
  codesign --force --sign - "$APP"
}

# The identifiers of the runtimes to run on.
runtimes() { # [version]
  local all
  all=$(xcrun simctl list runtimes available | sed -n 's/^tvOS .* - \(com\.apple\.[^ ]*\).*/\1/p')
  if [ -n "${1:-}" ]; then
    grep -x "com.apple.CoreSimulator.SimRuntime.tvOS-${1//./-}" <<<"$all" || true
  else
    { tail -1 <<<"$all"; grep -x 'com.apple.CoreSimulator.SimRuntime.tvOS-18-5' <<<"$all" || true; } | awk 'NF && !seen[$0]++'
  fi
}

# Ends the processes and waits until they are gone.
end() { # <pid>...
  local pid
  for pid in "$@"; do kill "$pid" 2>/dev/null || true; done
  for pid in "$@"; do
    for _ in $(seq 100); do kill -0 "$pid" 2>/dev/null || continue 2; sleep 0.1; done
    kill -9 "$pid" 2>/dev/null || true
    for _ in $(seq 20); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
  done
}

NAME= UDID= CHECK= HOST= ROOT= WORK=
# Ends what the current simulator needed. Only a simulator, processes and a folder made here are touched.
finish() {
  end $CHECK $HOST
  # A driver's xcodebuild outlives what started it, and writes its results as it ends. It is known by the folder.
  [ -z "$ROOT" ] || end $(pgrep -f "${ROOT##*/}" || true)
  if [ -n "$NAME" ]; then
    xcrun simctl shutdown "$NAME" >/dev/null 2>&1 || true
    xcrun simctl delete "$NAME" >/dev/null 2>&1 || true
  fi
  [ -z "$ROOT" ] || rm -rf "$ROOT"
  NAME= UDID= CHECK= HOST= ROOT=
}

simulator() { # <runtime>
  # Only this name is ever deleted, and no other simulator has it.
  NAME="scout-player-sample-$$-$(date +%s)"
  UDID=$(xcrun simctl create "$NAME" com.apple.CoreSimulator.SimDeviceType.Apple-TV-4K-3rd-generation-1080p "$1")
  xcrun simctl bootstatus "$UDID" -b >/dev/null
  xcrun simctl install "$UDID" "$APP"
}

# In the background, so an interruption is handled at once.
check() {
  python3 -B "$@" &
  CHECK=$!
  local status=0
  wait "$CHECK" || status=$?
  CHECK=
  return "$status"
}

check_probe() { check scripts/player-sample-probe.py "$UDID" "$PROBE" assets/player-clip "$SCOUT"; }

check_live() { check_test "$1" live; }

check_test() { # <tvOS version> [live]
  local port status=0 failed="$FAILED/$1"
  ROOT=$(mktemp -d "${TMPDIR:-/tmp}/scout-player-sample.XXXXXX") || return 1
  # Not 7420, where the user's own SCOUT may be.
  port=$(python3 -c 'import socket; s = socket.create_server(("127.0.0.1", 0)); print(s.getsockname()[1])')
  [ "$port" != 7420 ] || return 1
  "$SCOUT" run --port "$port" --no-open --test-root "$ROOT/scout" --clip-dir assets/player-clip \
    >"$ROOT/host.log" 2>&1 &
  HOST=$!
  curl -s -o /dev/null --retry 50 --retry-delay 0 --retry-connrefused --max-time 20 "http://127.0.0.1:$port/" ||
    { echo "SCOUT didn't start:"; cat "$ROOT/host.log"; return 1; }
  check scripts/player-sample-test.py "$UDID" "$port" "$ROOT/scout" Samples/PlayerSample/tests assets/player-clip ${2:-} ||
    status=$?
  if [ "$status" -ne 0 ]; then
    rm -rf "$failed"
    mkdir -p "$FAILED"
    cp -R "$ROOT" "$failed"
    echo "The tests, runs and logs are in $failed"
  fi
  return "$status"
}

run() { # <probe|test|live> [version]
  local runtime all status=0
  PROBE=$PWD/build/tvos/ScoutProbe.dylib
  SCOUT=$(swift build --show-bin-path)/scout
  for file in "$PROBE" "$SCOUT"; do
    [ -e "$file" ] || { echo "Couldn't find $file — run scripts/build-probe.sh"; exit 1; }
  done
  all=$(runtimes "${2:-}")
  [ -n "$all" ] || { echo "No tvOS ${2:+$2 }Simulator runtime is installed"; exit 1; }
  trap 'trap - EXIT INT TERM HUP; finish; [ -z "$WORK" ] || rm -rf "$WORK"' EXIT
  trap 'exit 130' INT TERM HUP
  # An app of its own: runs for two versions can go side by side.
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/scout-player-app.XXXXXX")
  build "$WORK"
  for runtime in $all; do
    echo "== ${runtime##*.}"
    simulator "$runtime"
    "check_$1" "${runtime##*.}" || status=1
    finish
  done
  return "$status"
}

case ${1:-} in
  build) build "$BUILT" ;;
  probe | test | live) run "$@" ;;
  *) echo "usage: scripts/player-sample.sh build | probe [version] | test [version] | live [version]"; exit 2 ;;
esac
