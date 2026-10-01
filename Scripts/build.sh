#!/usr/bin/env bash
# Builds Faders.app into ./build.
#   CONFIG=debug        build unoptimized
#   SIGN_IDENTITY=-     force ad-hoc signing (the audio permission then resets on every rebuild)
#   VERSION=1.2.0       stamp a marketing version (CI passes the tag)
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
APP="build/Faders.app"

echo "▸ Compiling ($CONFIG)"
ARCHS=(--arch arm64 --arch x86_64)   # universal binary; falls back to the native arch
swift build -c "$CONFIG" "${ARCHS[@]}" >/dev/null 2>&1 || true
if [ ! -x "$(swift build -c "$CONFIG" "${ARCHS[@]}" --show-bin-path)/Faders" ]; then
  ARCHS=()
  swift build -c "$CONFIG"
fi
BIN_DIR="$(swift build -c "$CONFIG" ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)"

if [ ! -f Resources/AppIcon.icns ]; then
  echo "▸ Rendering icon"
  swift Scripts/make-icon.swift Resources/AppIcon.icns >/dev/null
fi

echo "▸ Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Faders" "$APP/Contents/MacOS/Faders"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# VERSION / BUILD_NUMBER let CI stamp the release tag into the bundle.
if [ -n "${VERSION:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION#v}" "$APP/Contents/Info.plist"
fi
if [ -n "${BUILD_NUMBER:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
fi

# A stable signing identity keeps the System Audio Recording grant across rebuilds.
if [ -z "${SIGN_IDENTITY:-}" ]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')"
  SIGN_IDENTITY="${SIGN_IDENTITY:--}"
fi
echo "▸ Signing with: $SIGN_IDENTITY"
codesign --force --timestamp=none --sign "$SIGN_IDENTITY" "$APP" >/dev/null

echo "✓ Built $APP"
