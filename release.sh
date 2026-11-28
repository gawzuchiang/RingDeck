#!/bin/bash
# Publishes a new version: ./release.sh 1.2.0 "這版改了什麼"
# Sets the version, builds, installs it here, commits, tags and creates a GitHub release
# with RingDeck.zip, which the app's "檢查更新" downloads.
set -euo pipefail
cd "$(dirname "$0")"
VERSION="$1"
NOTES="${2:-}"

BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Info.plist)
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $((BUILD + 1))" Info.plist
./build.sh

TMP=$(mktemp -d)
ditto -c -k --norsrc --noextattr --keepParent build/RingDeck.app "$TMP/RingDeck.zip"

git add -A
git commit -m "RingDeck $VERSION" -m "$NOTES" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>" || true
git tag "v$VERSION"
git push origin HEAD --tags
gh release create "v$VERSION" "$TMP/RingDeck.zip" --title "RingDeck $VERSION" --notes "$NOTES"
rm -rf "$TMP"
echo "Released $VERSION"
