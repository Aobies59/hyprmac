#!/bin/bash
# Builds HyprMac.app (release) into ./build and installs it into /Applications.
# Set INSTALL_DIR to install elsewhere, or INSTALL_DIR= (empty) to skip installing.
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

# Install. If HyprMac is running, quit it first (it puts every window back on screen as it quits)
# and start the installed copy afterwards.
INSTALL_DIR="${INSTALL_DIR-/Applications}"
if [ -n "$INSTALL_DIR" ]; then
  DEST="$INSTALL_DIR/HyprMac.app"
  WAS_RUNNING=0
  if pgrep -f "HyprMac.app/Contents/MacOS/HyprMac" >/dev/null; then
    WAS_RUNNING=1
    pkill -TERM -f "HyprMac.app/Contents/MacOS/HyprMac" || true
    for _ in $(seq 1 50); do pgrep -f "HyprMac.app/Contents/MacOS/HyprMac" >/dev/null || break; sleep 0.1; done
  fi
  rm -rf "$DEST"
  ditto "$APP" "$DEST"
  echo "Installed $DEST"
  if [ "$WAS_RUNNING" = 1 ]; then
    open "$DEST"
    echo "Restarted HyprMac"
  fi
fi
