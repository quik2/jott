#!/bin/bash
# burst.sh NAME FRAMES INTERVAL START [preview flags...] -> frame sequence NAME-00.png ...
# Captures FRAMES frames every INTERVAL seconds, starting START seconds after the window appears.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SHOTS="${SHOTS:-$HERE/build/shots}/motion"
NAME="$1"; FRAMES="$2"; INTERVAL="$3"; START="$4"; shift 4
mkdir -p "$SHOTS"
pkill -f "JotPreview.app/Contents/MacOS/JotPreview" 2>/dev/null || true; sleep 0.4
IDF="$(mktemp -t jotwin)"; rm -f "$IDF"
open -n "$HERE/build/JotPreview.app" --args --winid-file "$IDF" "$@"
for _ in $(seq 1 50); do [ -s "$IDF" ] && break; sleep 0.1; done
# Bring the preview to the front so the window renders as key (active chrome).
osascript -e 'tell application id "local.jot.ui-preview" to activate' >/dev/null 2>&1 || true
WID="$(cat "$IDF")"
sleep "$START"
for i in $(seq -f "%02g" 0 $((FRAMES - 1))); do
  screencapture -x -o -l "$WID" "$SHOTS/$NAME-$i.png" &
  sleep "$INTERVAL"
done
wait_for=0; sleep 0.5
pkill -f "winid-file $IDF" 2>/dev/null || true
rm -f "$IDF"
ls "$SHOTS/$NAME"-*.png | wc -l
