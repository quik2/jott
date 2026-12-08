#!/bin/bash
# shot.sh NAME [preview flags...]  -> launches the preview, waits, captures its window, quits.
# Env: WAIT (seconds before capture, default 2.2), SHOTS (output folder,
# default JotUI/build/shots).
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SHOTS="${SHOTS:-$HERE/build/shots}"
NAME="$1"; shift
mkdir -p "$SHOTS"
pkill -f "JotPreview.app/Contents/MacOS/JotPreview" 2>/dev/null || true; sleep 0.4
IDF="$(mktemp -t jotwin)"; rm -f "$IDF"
open -n "$HERE/build/JotPreview.app" --args --winid-file "$IDF" "$@"
for _ in $(seq 1 50); do [ -s "$IDF" ] && break; sleep 0.1; done
# Bring the preview to the front so the window renders as key (active chrome).
osascript -e 'tell application id "local.jot.ui-preview" to activate' >/dev/null 2>&1 || true
sleep "${WAIT:-2.2}"
for _ in 1 2 3 4; do
  screencapture -x -o -l "$(cat "$IDF")" "$SHOTS/$NAME.png" 2>/dev/null && break
  sleep 0.6
done
pkill -f "winid-file $IDF" 2>/dev/null || true
rm -f "$IDF"
sleep 0.3
echo "$SHOTS/$NAME.png"
