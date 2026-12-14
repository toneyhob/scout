#!/bin/bash
# Checks that `defaults import <full path> -` round-trips typed values through
# the Simulator's preferences service. Only touches a scratch folder under $TMPDIR.
# Usage: scripts/prefs-roundtrip.sh <udid>
set -u

udid="${1:?usage: prefs-roundtrip.sh <udid>}"
dir="$(mktemp -d "${TMPDIR:-/tmp}/scout-prefs-XXXXXX")"
trap 'rm -rf "$dir"' EXIT
plist="$dir/com.example.app.plist"

fail() { echo "MISMATCH: $1"; exit 1; }

plutil -create xml1 "$plist" || fail "create plist"
plutil -insert s -string a "$plist"
plutil -insert i -integer 1 "$plist"
plutil -insert r -float 1.5 "$plist"
plutil -insert b -bool true "$plist"
plutil -insert d -data "$(printf '{"x":1}' | base64)" "$plist"

edited="$dir/edited.plist"
cp "$plist" "$edited"
plutil -replace s -string b "$edited"
plutil -replace i -integer 2 "$edited"

xcrun simctl spawn "$udid" defaults import "$plist" - < "$edited" || fail "defaults import failed"
xcrun simctl spawn "$udid" defaults export "$plist" - > "$dir/out.plist" || fail "defaults export failed"

get() { plutil -extract "$1" "${2:-raw}" -o - "$dir/out.plist" 2>&1; }

[ "$(get s)" = "b" ] || fail "s expected string b, got: $(get s)"
[ "$(get i xml1 | grep -c '<integer>2</integer>')" = 1 ] || fail "i expected integer 2, got: $(get i xml1)"
[ "$(get r xml1 | grep -c '<real>1.5</real>')" = 1 ] || fail "r expected real 1.5, got: $(get r xml1)"
[ "$(get b xml1 | grep -c '<true/>')" = 1 ] || fail "b expected true, got: $(get b xml1)"
[ "$(get d xml1 | grep -c '<data>')" = 1 ] || fail "d expected data, got: $(get d xml1)"
[ "$(get d raw | base64 -d 2>/dev/null)" = '{"x":1}' ] || fail "d expected data {\"x\":1}, got: $(get d raw)"

echo "ROUNDTRIP OK"
