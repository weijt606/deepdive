#!/bin/bash
# Builds build/DeepDive.app and signs it.
# Signing with a real certificate keeps the code identity stable, so the Accessibility
# permission survives rebuilds. Override with DEEPDIVE_SIGN_IDENTITY="<name or hash>".
set -euo pipefail

cd "$(dirname "$0")/.."
BUNDLE_ID="local.deepdive.DeepDive"
APP="build/DeepDive.app"
VERSION="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/DeepDive/Version.swift)"

# DEEPDIVE_UNIVERSAL=1 builds for Apple silicon and Intel in one binary (used for releases).
ARCHS=()
if [ "${DEEPDIVE_UNIVERSAL:-0}" = "1" ]; then ARCHS=(--arch arm64 --arch x86_64); fi
swift build -c release ${ARCHS[@]+"${ARCHS[@]}"}
BIN="$(swift build -c release ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)/deepdive"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/deepdive"
# The icon is drawn by scripts/make-icon.swift; rerun that after changing the design.
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleName</key><string>DeepDive</string>
    <key>CFBundleDisplayName</key><string>DeepDive</string>
    <key>CFBundleExecutable</key><string>deepdive</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSScreenCaptureUsageDescription</key><string>When you turn on screenshots, DeepDive uses them to let the model see the screen.</string>
    <key>NSMicrophoneUsageDescription</key><string>DeepDive records while you hold the talk key and turns speech into text on this Mac. Recordings never leave this Mac.</string>
    <key>NSSpeechRecognitionUsageDescription</key><string>DeepDive uses only on-device speech recognition to turn your spoken tasks into text. Recordings are never sent over the network.</string>
</dict>
</plist>
PLIST

# The app's own texts are in the code (see Localization.swift). These folders translate the permission
# prompts and tell macOS which languages the app has.
mkdir -p "$APP/Contents/Resources/en.lproj" "$APP/Contents/Resources/zh-Hans.lproj"
echo '/* English texts are in Info.plist. */' > "$APP/Contents/Resources/en.lproj/InfoPlist.strings"
cat > "$APP/Contents/Resources/zh-Hans.lproj/InfoPlist.strings" <<STRINGS
"NSScreenCaptureUsageDescription" = "DeepDive 在你开启截图功能时，用截图让模型看清屏幕。";
"NSMicrophoneUsageDescription" = "DeepDive 在你按住说话键时录音，用本机语音识别把它转成文字。录音不会离开这台 Mac。";
"NSSpeechRecognitionUsageDescription" = "DeepDive 只用本机语音识别把你说的任务转成文字，不会把录音发到网上。";
STRINGS

# Hardened runtime blocks the microphone unless the app declares it.
ENTITLEMENTS="build/DeepDive.entitlements"
cat > "$ENTITLEMENTS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.device.audio-input</key><true/>
</dict>
</plist>
PLIST

IDENTITY="${DEEPDIVE_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk 'NR==1 && $2 ~ /^[0-9A-F]{40}$/ {print $2}')}"
if [ -n "$IDENTITY" ] && [ "$IDENTITY" != "-" ]; then
    codesign --force --options runtime --timestamp=none --entitlements "$ENTITLEMENTS" --identifier "$BUNDLE_ID" --sign "$IDENTITY" "$APP"
    echo "Signed with certificate. Its name is part of the signature: share this build only if that is fine with you."
else
    codesign --force --options runtime --entitlements "$ENTITLEMENTS" --identifier "$BUNDLE_ID" --sign - "$APP"
    echo "No signing certificate found: ad-hoc signed. You will need to re-grant Accessibility after every rebuild."
fi
codesign --verify --strict "$APP"
echo "Built $APP  →  start it with: open $APP"
