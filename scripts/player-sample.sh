#!/bin/bash
# The sample player app (Samples/PlayerSample), the proof that SCOUT reads any AVPlayer.
#   scripts/player-sample.sh build    compiles it into build/player-sample/PlayerSample.app
#   scripts/player-sample.sh probe    also runs it with the probe on a simulator of its own and checks what the
#                                     probe says; needs ffmpeg and scripts/build-probe.sh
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

# 40 s of a test pattern, English and Thai audio, English and Thai subtitles.
stream() { # <folder>
  local ff=(ffmpeg -nostdin -loglevel error) length=40 lang
  local hls=(-f hls -hls_time 2 -hls_playlist_type vod -hls_segment_type fmp4)
  "${ff[@]}" -f lavfi -i "testsrc2=size=640x360:rate=25:duration=$length" -pix_fmt yuv420p -g 50 \
    -c:v libx264 -preset ultrafast "${hls[@]}" -hls_fmp4_init_filename v-init.mp4 "$1/v.m3u8"
  for lang in en:440 th:660; do
    "${ff[@]}" -f lavfi -i "sine=frequency=${lang#*:}:duration=$length" -c:a aac \
      "${hls[@]}" -hls_fmp4_init_filename "${lang%:*}-init.mp4" "$1/${lang%:*}.m3u8"
  done
  for lang in en th; do
    { printf 'WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000\n'
      for ((s = 0; s < length; s += 2)); do printf '\n00:00:%02d.000 --> 00:00:%02d.900\n%s %d\n' $s $((s + 1)) $lang $s; done
    } > "$1/sub-$lang.vtt"
    printf '#EXTM3U\n#EXT-X-TARGETDURATION:%d\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXTINF:%d,\nsub-%s.vtt\n#EXT-X-ENDLIST\n' \
      $length $length $lang > "$1/sub-$lang.m3u8"
  done
  cat > "$1/master.m3u8" <<'M3U'
#EXTM3U
#EXT-X-VERSION:7
#EXT-X-INDEPENDENT-SEGMENTS
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="English",LANGUAGE="en",DEFAULT=YES,AUTOSELECT=YES,URI="en.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Thai",LANGUAGE="th",DEFAULT=NO,AUTOSELECT=YES,URI="th.m3u8"
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="s",NAME="English",LANGUAGE="en",DEFAULT=NO,AUTOSELECT=NO,FORCED=NO,URI="sub-en.m3u8"
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="s",NAME="Thai",LANGUAGE="th",DEFAULT=NO,AUTOSELECT=NO,FORCED=NO,URI="sub-th.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=640x360,FRAME-RATE=25,CODECS="avc1.42C01E,mp4a.40.2",AUDIO="a",SUBTITLES="s"
v.m3u8
M3U
}

probe() {
  local probe=$PWD/build/tvos/ScoutProbe.dylib runtime
  [ -f "$probe" ] || { echo "Couldn't find $probe — run scripts/build-probe.sh"; exit 1; }
  runtime=$(xcrun simctl list runtimes available | sed -n 's/^tvOS .* - \(com\.apple\.[^ ]*\).*/\1/p' | tail -1)
  [ -n "$runtime" ] || { echo "No tvOS Simulator runtime is installed"; exit 1; }

  # Only this name is ever deleted, and no other simulator has it.
  NAME="scout-player-sample-$$-$(date +%s)"
  TMP=$(mktemp -d "${TMPDIR:-/tmp}/scout-player-XXXXXX")
  CHECK=
  cleanup() {
    trap - EXIT INT TERM HUP
    [ -z "$CHECK" ] || kill "$CHECK" 2>/dev/null || true
    xcrun simctl shutdown "$NAME" >/dev/null 2>&1 || true
    xcrun simctl delete "$NAME" >/dev/null 2>&1 || true
    rm -rf "$TMP"
  }
  trap cleanup EXIT
  trap 'exit 130' INT TERM HUP

  build
  mkdir "$TMP/www"
  stream "$TMP/www"
  UDID=$(xcrun simctl create "$NAME" com.apple.CoreSimulator.SimDeviceType.Apple-TV-4K-3rd-generation-1080p "$runtime")
  xcrun simctl bootstatus "$UDID" -b >/dev/null
  xcrun simctl install "$UDID" "$APP"
  # In the background, so an interruption is handled at once.
  python3 scripts/player-sample-probe.py "$UDID" "$probe" "$TMP/www" &
  CHECK=$!
  wait "$CHECK"
}

case ${1:-} in
  build) build ;;
  probe) probe ;;
  *) echo "usage: scripts/player-sample.sh build|probe"; exit 2 ;;
esac
