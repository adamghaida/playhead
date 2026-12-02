#!/bin/bash
# Builds Playhead.app with nothing but the Swift toolchain (no Xcode project needed).
#   ./build.sh            build into ./build/Playhead.app
#   ./build.sh run        build, then launch
#   ./build.sh install    build, then copy to /Applications
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Playhead.app"
ARCH="$(uname -m)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "› Compiling"
swiftc -O -parse-as-library -swift-version 5 \
  -target "${ARCH}-apple-macos15.0" \
  -o "$APP/Contents/MacOS/Playhead" \
  Sources/Playhead/*.swift

if [ ! -f Resources/AppIcon.icns ]; then
  echo "› Rendering icon"
  swiftc -O -o build/make-icon scripts/make-icon.swift
  build/make-icon build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
fi

cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

echo "› Signing"
codesign --force --sign - "$APP" >/dev/null 2>&1

echo "✓ $APP"

case "${1:-}" in
  run) open "$APP" ;;
  install)
    rm -rf /Applications/Playhead.app
    cp -R "$APP" /Applications/Playhead.app
    echo "✓ Installed to /Applications/Playhead.app" ;;
esac
