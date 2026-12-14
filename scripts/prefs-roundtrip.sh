#!/bin/bash
# Checks that `defaults import <full path> -` round-trips typed values through
# the Simulator's preferences service. Only touches a scratch folder under $TMPDIR.
# Usage: scripts/prefs-roundtrip.sh <udid>
set -u

udid="${1:?usage: prefs-roundtrip.sh <udid>}"
dir="$(mktemp -d "${TMPDIR:-/tmp}/scout-prefs-XXXXXX")"
plist="$dir/com.example.app.plist"
cleanup() {
  xcrun simctl spawn "$udid" defaults delete "$plist" >/dev/null 2>&1
  rm -rf "$dir"
}
trap cleanup EXIT

fail() { echo "MISMATCH: $1"; exit 1; }

plutil -create xml1 "$plist" || fail "plutil create"
plutil -insert s -string a "$plist" || fail "plutil insert s"
plutil -insert i -integer 1 "$plist" || fail "plutil insert i"
plutil -insert r -float 1.5 "$plist" || fail "plutil insert r"
plutil -insert b -bool true "$plist" || fail "plutil insert b"
plutil -insert d -data "$(printf '{"x":1}' | base64)" "$plist" || fail "plutil insert d"
plutil -insert gone -string x "$plist" || fail "plutil insert gone"

original="$dir/original.plist"
edited="$dir/edited.plist"
cp "$plist" "$original"
cp "$plist" "$edited"
plutil -replace s -string b "$edited" || fail "plutil replace s"
plutil -replace i -integer 2 "$edited" || fail "plutil replace i"
plutil -remove gone "$edited" || fail "plutil remove gone"

get() { plutil -extract "$1" "${2:-raw}" -o - "$dir/out.plist" 2>&1; }
export_out() { xcrun simctl spawn "$udid" defaults export "$plist" - > "$dir/out.plist" || fail "defaults export failed"; }

# Import the original state: proves import writes.
xcrun simctl spawn "$udid" defaults import "$plist" - < "$original" || fail "defaults import (original) failed"
export_out
[ "$(get s)" = "a" ] || fail "after first import, s expected a, got: $(get s)"
[ "$(get i xml1 | grep -c '<integer>1</integer>')" = 1 ] || fail "after first import, i expected integer 1, got: $(get i xml1)"
[ "$(get gone)" = "x" ] || fail "after first import, gone expected x, got: $(get gone)"

# Import the edited state: proves a second import overwrites.
xcrun simctl spawn "$udid" defaults import "$plist" - < "$edited" || fail "defaults import (edited) failed"
export_out

# Import merges, so a deleted key is removed with `defaults delete` after the import.
xcrun simctl spawn "$udid" defaults delete "$plist" gone || fail "defaults delete gone failed"
export_out
plutil -extract gone raw -o - "$dir/out.plist" >/dev/null 2>&1 && fail "gone survived defaults delete: $(get gone)"
[ "$(get s)" = "b" ] || fail "s expected string b, got: $(get s)"
[ "$(get i xml1 | grep -c '<integer>2</integer>')" = 1 ] || fail "i expected integer 2, got: $(get i xml1)"
[ "$(get r xml1 | grep -c '<real>1.5</real>')" = 1 ] || fail "r expected real 1.5, got: $(get r xml1)"
[ "$(get b xml1 | grep -c '<true/>')" = 1 ] || fail "b expected true, got: $(get b xml1)"
[ "$(get d xml1 | grep -c '<data>')" = 1 ] || fail "d expected data, got: $(get d xml1)"
[ "$(get d raw | base64 -d 2>/dev/null)" = '{"x":1}' ] || fail "d expected data {\"x\":1}, got: $(get d raw)"

echo "ROUNDTRIP OK"
