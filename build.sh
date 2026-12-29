#!/bin/bash
# Builds Lamplight.app next to this script.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP="Lamplight.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Icon/AppIcon.icns "$APP/Contents/Resources/"
cp .build/release/Lamplight "$APP/Contents/MacOS/Lamplight"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Lamplight</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIdentifier</key><string>local.lamplight.app</string>
<key>CFBundleName</key><string>Lamplight</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSAppleEventsUsageDescription</key><string>Lamplight reads the current song from Spotify and sends play, pause and skip.</string>
</dict></plist>
P
# A fixed requirement keeps the Spotify permission across rebuilds.
codesign --force --sign - -r='designated => identifier "local.lamplight.app"' "$APP"
echo "Built $PWD/$APP"
