#!/bin/sh
# Builds the npm package (release, Apple silicon) into dist/npm and packs it to dist/*.tgz:
#   bin/scout                                  the CLI and Host
#   share/scout/probes/{tvos,ios}/ScoutProbe.dylib
#   share/scout/web                            the built Web UI
#   share/scout/driver                         the XCUITest source the Host compiles for replay
#   share/scout/player                         SCOUT's own test video
#   MCP.md                                     how to use SCOUT with an AI
#   licenses/                                  licenses of the bundled fonts (SIL OFL 1.1) and CodeMirror (MIT)
# The CLI finds share/scout next to its own binary, so `npx <name> run` works from any folder.
# usage: [SCOUT_NPM_NAME=@scope/scout] scripts/package.sh
set -eu
cd "$(dirname "$0")/.."
NAME=${SCOUT_NPM_NAME:-@toneyhob/scout}
VERSION=$(sed -n 's/^let version = "\([^"]*\)".*/\1/p' Sources/Host/main.swift)
OUT=dist/npm
rm -rf "$OUT"
mkdir -p "$OUT/bin" "$OUT/share/scout/probes"

probe() { # <sdk> <triple> <platform dir>
  swift build -c release --product ScoutProbe \
    --triple "$2" --sdk "$(xcrun --sdk "$1" --show-sdk-path)" \
    --scratch-path ".build/$3-sim"
  mkdir -p "$OUT/share/scout/probes/$3"
  cp ".build/$3-sim/release/libScoutProbe.dylib" "$OUT/share/scout/probes/$3/ScoutProbe.dylib"
  codesign --force --sign - "$OUT/share/scout/probes/$3/ScoutProbe.dylib"
}
probe appletvsimulator arm64-apple-tvos17.0-simulator tvos
probe iphonesimulator arm64-apple-ios17.0-simulator ios

swift build -c release --product scout --arch arm64
cp "$(swift build -c release --arch arm64 --show-bin-path)/scout" "$OUT/bin/scout"
# Swift's back-deployment shim is found through @rpath (/usr/lib/swift on recent macOS,
# else the Xcode toolchain). Ship it next to the binary (@loader_path) so neither is needed.
SPAN=$(ls "$(xcode-select -p)"/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift-*/macosx/libswiftCompatibilitySpan.dylib | tail -1)
cp "$SPAN" "$OUT/bin/"
codesign --force --sign - "$OUT/bin/scout" "$OUT/bin/libswiftCompatibilitySpan.dylib"

(cd web && npm ci && npm run build)
cp -R web/dist "$OUT/share/scout/web"
cp -R driver "$OUT/share/scout/driver"
cp -R assets/player-clip "$OUT/share/scout/player"
cp LICENSE MCP.md "$OUT/"
cp -R licenses "$OUT/licenses"

cat > "$OUT/package.json" <<JSON
{
  "name": "$NAME",
  "version": "$VERSION",
  "description": "Watch the network requests and Firebase events of a tvOS or iOS Simulator app live, and record and play UI tests on tvOS, without changing the app's code. Works with AI apps over MCP.",
  "keywords": ["ios", "tvos", "simulator", "network", "firebase", "qa", "inspector", "ui-testing", "mcp"],
  "bin": { "scout": "bin/scout" },
  "files": ["bin", "share", "licenses", "MCP.md"],
  "os": ["darwin"],
  "cpu": ["arm64"],
  "license": "MIT",
  "repository": { "type": "git", "url": "git+https://github.com/toneyhob/scout.git" },
  "homepage": "https://github.com/toneyhob/scout#readme",
  "bugs": { "url": "https://github.com/toneyhob/scout/issues" }
}
JSON

cat > "$OUT/README.md" <<MD
# SCOUT

Watch the network requests and Firebase events of a tvOS or iOS Simulator app live, and record and play UI tests on tvOS, without changing the app's code.

\`\`\`bash
npx $NAME run          # or: npm i -g $NAME && scout run
\`\`\`

SCOUT opens http://127.0.0.1:7420 in your browser (add --no-open to skip). Pick a simulator and an app, and launch it through SCOUT.

## Use it with an AI

An AI app such as Claude Code or Codex can open your app, read the screen, record and play tests, and make reports through SCOUT:

\`\`\`bash
npm i -g $NAME
claude mcp add scout -- scout mcp
codex mcp add scout -- scout mcp
\`\`\`

[MCP.md](https://github.com/toneyhob/scout/blob/main/MCP.md) has the setup for other apps, all tools, and what the AI gets to see.

## Requirements

Requires a Mac with Apple silicon and Xcode with the tvOS or iOS Simulator. Run \`scout help\` for all commands.

Documentation, source and issues: https://github.com/toneyhob/scout

SCOUT is MIT licensed. The bundled fonts, IBM Plex Sans Thai and JetBrains Mono, are under the SIL Open Font License 1.1, and the bundled CodeMirror editor is under the MIT License: see \`licenses/\`.
MD

npm pack "./$OUT" --pack-destination dist >/dev/null
echo "packed dist/$(ls -t dist | grep '\.tgz$' | head -1) ($NAME $VERSION)"
