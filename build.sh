#!/bin/zsh
# Builds PlugBar.app into ./build. Pass "install" to copy it to ~/Applications.
set -euo pipefail
cd "${0:A:h}"

swift build -c release
app="build/PlugBar.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/PlugBar" "$app/Contents/MacOS/PlugBar"

cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>PlugBar</string>
  <key>CFBundleIdentifier</key><string>local.plugbar</string>
  <key>CFBundleName</key><string>PlugBar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSLocalNetworkUsageDescription</key>
  <string>PlugBar talks to your Tapo smart plug on the local network.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$app"

if [[ "${1:-}" == "install" ]]; then
  pkill -x PlugBar || true
  rm -rf ~/Applications/PlugBar.app
  cp -R "$app" ~/Applications/PlugBar.app
  open ~/Applications/PlugBar.app
fi
