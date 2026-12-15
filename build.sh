#!/bin/bash
# Builds HyprMac.app (release) into ./build
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
APP=build/HyprMac.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/HyprMac "$APP/Contents/MacOS/HyprMac"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.hyprmac</string>
  <key>CFBundleName</key><string>HyprMac</string>
  <key>CFBundleExecutable</key><string>HyprMac</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
# Sign with a real identity when available so macOS keeps the Accessibility permission across
# rebuilds (ad-hoc signatures change every build). Override with SIGN_IDENTITY=... if needed.
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
if [ -n "$IDENTITY" ]; then
  codesign --force --sign "$IDENTITY" "$APP"
  echo "Signed with: $IDENTITY"
else
  codesign --force --sign - "$APP"
  echo "Signed ad-hoc (Accessibility must be re-granted after each rebuild)"
fi
echo "Built $APP"
