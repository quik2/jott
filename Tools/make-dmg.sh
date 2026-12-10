#!/bin/bash
# Builds the Jott disk image from an app, with the same steps as
# Tools/package.sh: a staging folder with the app and an Applications link,
# the background from Branding/out (1x and 2x in one TIFF), the window layout
# written by Tools/DMGLayout (no Finder scripting), then `hdiutil convert` to a
# compressed read-only image.
#
#   Tools/make-dmg.sh <App.app> <output.dmg> <volume name>
set -euo pipefail

[[ $# -eq 3 ]] || { echo "Usage: Tools/make-dmg.sh <App.app> <output.dmg> <volume name>" >&2; exit 64; }
APP="$1"
DMG="$2"
VOLUME_NAME="$3"
SRC="$(cd "$(dirname "$0")/.." && pwd)"
APP_FOLDER="$(basename "$APP")"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/jot-dmg.XXXXXX")"
STAGING="$WORK/staging"
MOUNT="$WORK/mount"
RW_DMG="$WORK/rw.dmg"
cleanup() {
    if [[ -d "$MOUNT" ]] && mount | grep -Fq " on $MOUNT "; then
        hdiutil detach "$MOUNT" -quiet || hdiutil detach "$MOUNT" -force -quiet || true
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT

mkdir -p "$STAGING/.background" "$MOUNT" "$(dirname "$DMG")"
ditto "$APP" "$STAGING/$APP_FOLDER"
ln -s /Applications "$STAGING/Applications"
tiffutil -cathidpicheck "$SRC/Branding/out/dmg-background.png" "$SRC/Branding/out/dmg-background@2x.png" \
    -out "$STAGING/.background/background.tiff" >/dev/null 2>&1
hdiutil create -volname "$VOLUME_NAME" -srcfolder "$STAGING" -fs HFS+ -format UDRW -ov "$RW_DMG" >/dev/null
hdiutil attach "$RW_DMG" -readwrite -noverify -noautoopen -nobrowse -mountpoint "$MOUNT" >/dev/null
swiftc -O -sdk "$(xcrun --show-sdk-path)" "$SRC/Tools/DMGLayout/DMGLayoutMain.swift" -o "$WORK/DMGLayout"
"$WORK/DMGLayout" --volume "$MOUNT" --volume-name "$VOLUME_NAME" \
    --background .background/background.tiff \
    --window 660x400 --window-origin 200,120 --icon-size 128 \
    --item "$APP_FOLDER=170,196" --item "Applications=490,196"
hdiutil detach "$MOUNT" -quiet
rm -f "$DMG"
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null
echo "Built $DMG"
