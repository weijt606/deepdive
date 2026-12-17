#!/bin/bash
# Builds build/DeepDive.app and signs it.
# Signing with a real certificate keeps the code identity stable, so the Accessibility
# permission survives rebuilds. Override with DEEPDIVE_SIGN_IDENTITY="<name or hash>".
set -euo pipefail

cd "$(dirname "$0")/.."
BUNDLE_ID="local.deepdive.DeepDive"
APP="build/DeepDive.app"
VERSION="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/DeepDive/Version.swift)"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/deepdive"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/deepdive"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleName</key><string>DeepDive</string>
    <key>CFBundleDisplayName</key><string>DeepDive</string>
    <key>CFBundleExecutable</key><string>deepdive</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSScreenCaptureUsageDescription</key><string>DeepDive 在你开启截图功能时，用截图让模型看清屏幕。</string>
</dict>
</plist>
PLIST

IDENTITY="${DEEPDIVE_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk 'NR==1 && $2 ~ /^[0-9A-F]{40}$/ {print $2}')}"
if [ -n "$IDENTITY" ] && [ "$IDENTITY" != "-" ]; then
    codesign --force --options runtime --timestamp=none --identifier "$BUNDLE_ID" --sign "$IDENTITY" "$APP"
    echo "Signed with certificate."
else
    codesign --force --identifier "$BUNDLE_ID" --sign - "$APP"
    echo "No signing certificate found: ad-hoc signed. You will need to re-grant Accessibility after every rebuild."
fi
codesign --verify --strict "$APP"
echo "Built $APP  →  start it with: open $APP"
