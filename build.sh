#!/bin/bash
# Builds build/RingDeck.app (needs only the Xcode Command Line Tools).
set -euo pipefail
cd "$(dirname "$0")"

APP=build/RingDeck.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Apple Silicon only, runs on macOS 13 and later.
swiftc -O -target arm64-apple-macos13.0 -o "$APP/Contents/MacOS/RingDeck" Sources/*.swift
cp Info.plist "$APP/Contents/Info.plist"

if [ ! -f AppIcon.icns ]; then
  TMP=$(mktemp -d)
  swift Tools/icon.swift "$TMP/icon.png"
  mkdir "$TMP/AppIcon.iconset"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$TMP/AppIcon.iconset" -o AppIcon.icns
  rm -rf "$TMP"
fi
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Sign outside ~/Documents: its cloud sync keeps putting Finder/file-provider attributes back on
# the bundle, and codesign refuses to sign over them.
STAGE=$(mktemp -d)
ditto --norsrc --noextattr "$APP" "$STAGE/RingDeck.app"
# Sign with the fixed local certificate when it's in the keychain, so macOS keeps recognising
# the app (and any permissions granted to it) across rebuilds. Falls back to ad-hoc.
IDENTITY="RingDeck Local Signing"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
  codesign --force --sign "$IDENTITY" "$STAGE/RingDeck.app"
else
  codesign --force --sign - "$STAGE/RingDeck.app"
fi
rm -rf "$APP"
ditto "$STAGE/RingDeck.app" "$APP"
rm -rf "$STAGE"
echo "Built $APP"
