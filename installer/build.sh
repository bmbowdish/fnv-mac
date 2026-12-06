#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Braden Bowdish
# Builds build/FNV Mac Installer.app (needs the Xcode command line tools, macOS 14 or later).
# The app holds nothing of the game: it can be handed to people who don't have the tools yet (it installs them).
set -e
cd "$(dirname "$0")"
swift build -c release
APP="build/FNV Mac Installer.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/FNVInstaller "$APP/Contents/MacOS/FNV Mac Installer"
# The logo (Resources/Logo.png) is the sidebar's picture and, inset to the 824 px of Apple's 1024 icon grid, the icon
cp Resources/Logo.png "$APP/Contents/Resources/Logo.png"
ICON_KEY=""
if sips -z 824 824 Resources/Logo.png --out build/AppIcon.png >/dev/null \
  && sips --padToHeightWidth 1024 1024 build/AppIcon.png >/dev/null; then
  SET="build/AppIcon.iconset"; rm -rf "$SET"; mkdir -p "$SET"
  for s in 16 32 128 256 512; do
    sips -z $s $s build/AppIcon.png --out "$SET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) build/AppIcon.png --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$SET" -o "$APP/Contents/Resources/AppIcon.icns" && ICON_KEY="    <key>CFBundleIconFile</key><string>AppIcon</string>"
  rm -rf "$SET"
fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>FNV Mac Installer</string>
    <key>CFBundleDisplayName</key><string>FNV Mac Installer</string>
    <key>CFBundleIdentifier</key><string>com.bmbowdish.fnv-mac-installer</string>
    <key>CFBundleExecutable</key><string>FNV Mac Installer</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
$ICON_KEY
</dict>
</plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
# a zip to hand out (ditto keeps the app's signature and attributes)
ditto -c -k --keepParent "$APP" "build/FNV Mac Installer.zip"
echo "built $APP"
