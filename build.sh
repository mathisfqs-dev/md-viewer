#!/bin/bash
# Builds build/MDViewer.app
set -euo pipefail
cd "$(dirname "$0")"

APP=build/MDViewer.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -o "$APP/Contents/MacOS/MDViewer" Sources/*.swift
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/mermaid.min.js "$APP/Contents/Resources/"  # Mermaid 11.4.1, for ```mermaid blocks

# App icon: icon/AppIcon.png (1024px) → AppIcon.icns
ICONSET=build/AppIcon.iconset
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s icon/AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) icon/AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP" >/dev/null 2>&1

echo "Built $APP"
