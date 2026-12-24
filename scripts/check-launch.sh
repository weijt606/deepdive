#!/bin/bash
# Starts a built app and fails if it does not keep running. Unit tests never start the real app, and what
# works at launch can depend on the SDK it was built with.
# Usage: scripts/check-launch.sh [path to DeepDive.app] [seconds]
set -uo pipefail

APP="${1:-build/DeepDive.app}"
SECONDS_UP="${2:-10}"

"$APP/Contents/MacOS/deepdive" &
PID=$!
for _ in $(seq "$SECONDS_UP"); do
    sleep 1
    if ! kill -0 "$PID" 2>/dev/null; then
        wait "$PID"
        echo "$APP quit within $SECONDS_UP seconds of starting (exit code $?)"
        exit 1
    fi
done
kill "$PID"
wait "$PID" 2>/dev/null
echo "$APP starts and keeps running"
