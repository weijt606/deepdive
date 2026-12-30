#!/bin/bash
# Fills a form, moves a slider, drags a list item and draws on a canvas in a real window, with the agent's own
# actions. Takes over the mouse and keyboard and needs Accessibility, so it runs only on CI machines.
set -euo pipefail
[ "${CI:-}" = "true" ] || { echo "This takes over the mouse and keyboard: it runs only on CI."; exit 1; }
cd "$(dirname "$0")/.."
DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
cp scripts/check-input.swift "$DIR/main.swift"
swiftc -swift-version 5 $(ls Sources/DeepDive/*.swift | grep -v '/main.swift$') "$DIR/main.swift" -o "$DIR/check-input"
"$DIR/check-input"
