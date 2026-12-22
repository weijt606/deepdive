#!/bin/bash
# Clicks the buttons of real, invisible dialogs shown by AlertRunner. Not part of `swift test`: closing a
# modal dialog also stops the run loop of the test process, which then exits early with code 0.
set -euo pipefail
cd "$(dirname "$0")/.."
DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
cp scripts/check-dialogs.swift "$DIR/main.swift"
swiftc -swift-version 5 Sources/DeepDive/AlertRunner.swift "$DIR/main.swift" -o "$DIR/check-dialogs"
"$DIR/check-dialogs" | tee "$DIR/out"
grep -q '^All dialog checks passed' "$DIR/out"
