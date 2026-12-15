#!/bin/bash
# Builds Backdrop and installs it to /Applications.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP=dist/Backdrop.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Backdrop "$APP/Contents/MacOS/"
cp Assets/Backdrop.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.backdrop</string>
<key>CFBundleName</key><string>Backdrop</string>
<key>CFBundleExecutable</key><string>Backdrop</string>
<key>CFBundleIconFile</key><string>Backdrop.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
P
codesign --force --sign - "$APP"
if [[ "${1:-}" != "--no-install" ]]; then
  launchctl bootout "gui/$UID/local.backdrop" 2>/dev/null || true  # or launchd restarts it mid-install
  pkill -x Backdrop || true
  sleep 1
  rm -rf /Applications/Backdrop.app
  cp -R "$APP" /Applications/
  echo "Installed /Applications/Backdrop.app"
fi
