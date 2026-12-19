#!/bin/bash
# Builds Explorer.app and installs it into ~/Applications.
# Environment: UNIVERSAL=1 builds for Apple silicon and Intel; NO_INSTALL=1 only builds build/Explorer.app;
# VERSION=x.y.z sets the version shown in About.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${VERSION:-1.0.0}"
ARCHS=()
if [ "${UNIVERSAL:-0}" = 1 ]; then ARCHS=(--arch arm64 --arch x86_64); fi
swift build -c release ${ARCHS[@]+"${ARCHS[@]}"}
BIN="$(swift build -c release ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)"
APP="build/Explorer.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Explorer" "$APP/Contents/MacOS/Explorer"
if [ ! -f build/AppIcon.icns ]; then swift scripts/make-icon.swift build/AppIcon.iconset && iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns; fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Explorer</string>
  <key>CFBundleDisplayName</key><string>Explorer</string>
  <key>CFBundleIdentifier</key><string>local.winexplorer.Explorer</string>
  <key>CFBundleExecutable</key><string>Explorer</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Folder</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.folder</string><string>public.volume</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
if [ "${NO_INSTALL:-0}" = 1 ]; then echo "Built: $APP"; exit 0; fi
mkdir -p "$HOME/Applications"
rm -rf "$HOME/Applications/Explorer.app"
cp -R "$APP" "$HOME/Applications/Explorer.app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$HOME/Applications/Explorer.app" >/dev/null 2>&1 || true
echo "Installed: $HOME/Applications/Explorer.app"
# Restart the app if it is running, so the new build is what you get.
if pgrep -f "Applications/Explorer.app/Contents/MacOS/Explorer" >/dev/null; then
  pkill -f "Applications/Explorer.app/Contents/MacOS/Explorer"
  for i in $(seq 1 20); do pgrep -f "Applications/Explorer.app/Contents/MacOS/Explorer" >/dev/null || break; sleep 0.2; done
  open "$HOME/Applications/Explorer.app"
  echo "Restarted Explorer"
fi
