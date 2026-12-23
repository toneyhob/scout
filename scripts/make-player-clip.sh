#!/bin/bash
# Makes the test video SCOUT can play in place of an app's own: assets/player-clip, one minute of HLS.
#   360p, 720p and 1080p with the time and the quality in the picture
#   audio English (low tone) and ไทย (high tone), subtitles English and ไทย that name their second
# Run by hand; the result is committed. Needs ffmpeg with drawtext, and macOS for the font.
# usage: scripts/make-player-clip.sh
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=assets/player-clip
LENGTH=60
SEGMENT=2  # short, as an app that seeks without tolerances may land at the start of one
FPS=25
FONT=/System/Library/Fonts/Menlo.ttc

TMP=$(mktemp -d "${TMPDIR:-/tmp}/scout-clip-XXXXXX")
trap 'rm -rf "$TMP"' EXIT

hls() { # <name> <ffmpeg input and codec options...>
  local name=$1
  shift
  ffmpeg -nostdin -loglevel error "$@" -map_metadata -1 -fflags +bitexact -flags:v +bitexact -flags:a +bitexact \
    -f hls -hls_time $SEGMENT -hls_playlist_type vod -hls_segment_type fmp4 -hls_flags independent_segments \
    -hls_fmp4_init_filename "$name-init.mp4" -hls_segment_filename "$TMP/$name-%d.m4s" "$TMP/$name.m3u8"
}

video() { # <width> <height> <level>
  # Counted in frames, as a time in seconds may round to just below a whole one.
  local clock="%{eif\:trunc(n/$FPS/60)\:d}\:%{eif\:mod(trunc(n/$FPS)\,60)\:d\:2}"
  local text="drawtext=fontfile=$FONT:fontcolor=white:box=1:boxcolor=black"
  # Every quality has its key frames at the same times: where the segments start.
  # Without B-frames, which would show the first picture 0.08 s late.
  hls "v$2" -f lavfi -i "smptehdbars=size=$1x$2:rate=$FPS:duration=$LENGTH" \
    -f lavfi -i "testsrc2=size=$(($1 / 4))x$(($2 / 4)):rate=$FPS:duration=$LENGTH" \
    -filter_complex "[0][1]overlay=x='(W-w)*(1-abs(mod(t/6\,2)-1))':y=H-h:shortest=1,
      $text:text='$clock':fontsize=h*0.36:boxborderw=h/36:x=(w-text_w)/2:y=h*0.26,
      $text:text='$2p':fontsize=h*0.1:boxborderw=h/60:x=w*0.04:y=h*0.06,format=yuv420p" \
    -c:v libx264 -preset slow -crf 25 -profile:v main -level:v "$3" \
    -g $((FPS * SEGMENT)) -keyint_min $((FPS * SEGMENT)) -sc_threshold 0 -bf 0
}

audio() { # <language> <tone in Hz>
  # Whole AAC frames that fit in the length; one more would be a segment of its own.
  hls "audio-$1" -f lavfi -i "sine=frequency=$2:sample_rate=48000:duration=$LENGTH" \
    -frames:a $((LENGTH * 48000 / 1024)) -c:a aac -b:a 64k
}

subtitles() { # <language> <word>
  local playlist="$TMP/sub-$1.m3u8" start second file
  printf '#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:%d\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n' \
    $SEGMENT > "$playlist"
  for ((start = 0; start < LENGTH; start += SEGMENT)); do
    file="sub-$1-$((start / SEGMENT)).vtt"
    printf '#EXTINF:%d.000000,\n%s\n' $SEGMENT "$file" >> "$playlist"
    printf 'WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000\n' > "$TMP/$file"
    for ((second = start; second < start + SEGMENT; second++)); do
      printf '\n00:%02d:%02d.000 --> 00:%02d:%02d.000\n%s %d\n' $((second / 60)) $((second % 60)) \
        $(((second + 1) / 60)) $(((second + 1) % 60)) "$2" $second >> "$TMP/$file"
    done
  done
  echo '#EXT-X-ENDLIST' >> "$playlist"
}

# Bits per second: of the largest segment, and of all of them.
rates() { # <name>
  awk -F '[:,]' '/^#EXTINF/ { seconds = $2 } /^[^#]/ { print $0, seconds }' "$TMP/$1.m3u8" |
    while read -r file seconds; do echo "$(stat -f %z "$TMP/$file") $seconds"; done |
    awk '{ rate = $1 * 8 / $2; if (rate > peak) peak = rate; bytes += $1; total += $2 }
         END { printf "%d %d\n", peak + 1, bytes * 8 / total + 1 }'
}

variant() { # <width> <height> <H.264 codec string>
  local video audio peak average
  video=$(rates "v$2")
  audio=$(rates audio-en)
  peak=$((${video% *} + ${audio% *}))
  average=$((${video#* } + ${audio#* }))
  printf '#EXT-X-STREAM-INF:BANDWIDTH=%d,AVERAGE-BANDWIDTH=%d,RESOLUTION=%s,FRAME-RATE=%d.000,' \
    $peak $average "$1x$2" $FPS
  printf 'CODECS="%s,mp4a.40.2",AUDIO="audio",SUBTITLES="subtitles"\nv%s.m3u8\n' "$3" "$2"
}

video 640 360 3.0
video 1280 720 3.1
video 1920 1080 4.0
audio en 440
audio th 660
subtitles en English
subtitles th ไทย
{
  cat <<'M3U'
#EXTM3U
#EXT-X-VERSION:7
#EXT-X-INDEPENDENT-SEGMENTS
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="English",LANGUAGE="en",DEFAULT=YES,AUTOSELECT=YES,CHANNELS="1",URI="audio-en.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="ไทย",LANGUAGE="th",DEFAULT=NO,AUTOSELECT=YES,CHANNELS="1",URI="audio-th.m3u8"
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subtitles",NAME="English",LANGUAGE="en",DEFAULT=NO,AUTOSELECT=NO,FORCED=NO,URI="sub-en.m3u8"
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subtitles",NAME="ไทย",LANGUAGE="th",DEFAULT=NO,AUTOSELECT=NO,FORCED=NO,URI="sub-th.m3u8"
M3U
  variant 640 360 avc1.4D401E
  variant 1280 720 avc1.4D401F
  variant 1920 1080 avc1.4D4028
} > "$TMP/master.m3u8"

rm -rf "$OUT"
mkdir -p "$OUT"
cp "$TMP"/* "$OUT/"
echo "made $OUT: $(ls "$OUT" | wc -l | tr -d ' ') files, $(($(cat "$OUT"/* | wc -c) / 1024)) KB"
