#!/usr/bin/env bash
# Packages build/Faders.app into a styled drag-to-install DMG.
#   ./Scripts/make-dmg.sh [version]    → build/Faders-<version>.dmg
# Requires create-dmg (brew install create-dmg).
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Faders.app"
VERSION="${1:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")}"
VERSION="${VERSION#v}"
DMG="build/Faders-$VERSION.dmg"
WORK="build/dmg"

[ -d "$APP" ] || { echo "Missing $APP — run ./Scripts/build.sh first" >&2; exit 1; }
command -v create-dmg >/dev/null || { echo "create-dmg not found — brew install create-dmg" >&2; exit 1; }

echo "▸ Rendering DMG background"
rm -rf "$WORK" "$DMG"
mkdir -p "$WORK/source"
swift Scripts/make-dmg-background.swift "$WORK" >/dev/null
tiffutil -cathidpicheck "$WORK/dmg-background.png" "$WORK/dmg-background@2x.png" -out "$WORK/background.tiff" >/dev/null 2>&1
ditto "$APP" "$WORK/source/Faders.app"

echo "▸ Building $DMG"
# Finder scripting on CI runners is occasionally flaky; retry a couple of times.
for attempt in 1 2 3; do
  if create-dmg \
      --volname "Faders" \
      --volicon "Resources/AppIcon.icns" \
      --background "$WORK/background.tiff" \
      --window-pos 200 120 \
      --window-size 660 400 \
      --icon-size 112 \
      --text-size 13 \
      --icon "Faders.app" 170 190 \
      --hide-extension "Faders.app" \
      --app-drop-link 490 190 \
      --hdiutil-quiet \
      "$DMG" "$WORK/source" >/dev/null; then
    break
  fi
  echo "  create-dmg attempt $attempt failed, retrying…" >&2
  rm -f "$DMG" build/rw.*.dmg
  [ "$attempt" = 3 ] && exit 1
  sleep 3
done

rm -rf "$WORK"
echo "✓ Built $DMG ($(du -h "$DMG" | cut -f1 | xargs))"
