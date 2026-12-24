#!/bin/bash
# Starts a built app and fails if it does not keep running. Unit tests never start the real app, and what
# works at launch can depend on the SDK it was built with.
# Meant for CI. On your own Mac it opens a real DeepDive with your settings, and macOS may ask for
# Accessibility for that build.
# Usage: scripts/check-launch.sh [path to DeepDive.app] [seconds]
set -uo pipefail

APP="${1:-$(dirname "$0")/../build/DeepDive.app}"
SECONDS_UP="${2:-10}"
BIN="$APP/Contents/MacOS/deepdive"
[ -x "$BIN" ] || { echo "No app at $APP; build it with scripts/build-app.sh"; exit 1; }
echo "Built with the macOS SDK $(otool -l "$BIN" | awk '$1 == "sdk" { print $2; exit }')"

"$BIN" &
PID=$!
# Never leave the app running, also when this script is interrupted.
trap 'kill "$PID" 2>/dev/null' EXIT
trap 'exit 130' INT TERM
for _ in $(seq "$SECONDS_UP"); do
    sleep 1
    if ! kill -0 "$PID" 2>/dev/null; then
        wait "$PID"
        echo "$APP quit within $SECONDS_UP seconds of starting (exit code $?)"
        exit 1
    fi
done
echo "$APP starts and keeps running"
