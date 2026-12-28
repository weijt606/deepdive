#!/bin/bash
# Lets the Mac say a Chinese sentence into a file, downloads the Chinese speech model the way the app does, and
# checks what is recognized. Downloads a system model, so it runs only on CI machines.
set -euo pipefail
[ "${CI:-}" = "true" ] || { echo "This downloads a speech model into macOS: it runs only on CI."; exit 1; }
cd "$(dirname "$0")/.."
DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
VOICE="$(say -v '?' | grep zh_CN | grep -E -m1 '^Tingting|^Ting-Ting' | sed -E 's/ +zh_CN.*//' || true)"
[ -n "$VOICE" ] || { echo "SKIPPED: no Chinese voice on this machine"; exit 0; }
say -v "$VOICE" -o "$DIR/said.aiff" "打开备忘录，写一条明天买牛奶"
cp scripts/check-speech.swift "$DIR/main.swift"
swiftc -swift-version 5 $(ls Sources/DeepDive/*.swift | grep -v '/main.swift$') "$DIR/main.swift" -o "$DIR/check-speech"
"$DIR/check-speech" "$DIR/said.aiff" zh-CN 备忘录 牛奶
