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
</dict>
</plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
# a zip to hand out (ditto keeps the app's signature and attributes)
ditto -c -k --keepParent "$APP" "build/FNV Mac Installer.zip"
echo "built $APP"
