#!/bin/bash
# Regenerates every Jott brand asset from generator/JotArt.swift.
#   ./build.sh            -> out/ (icon, icns, Jott.icon, menu bar, site icons, DMG) + review sheets
#   ./build.sh icon       -> the app icon only
#   ./build.sh dmg        -> out/dmg-background{,@2x}.png only (+ preview sheet)
# out/ is committed and used by the app build. The comparison sheets in
# explorations/ are for review only and are not committed (some show macOS
# system icons).
set -euo pipefail
cd "$(dirname "$0")"
DIR="$(pwd)"
mkdir -p .build/sys out explorations

swiftc -O generator/JotArt.swift -o .build/jotart

# Reference system icons for the comparison sheet (read-only conversion).
for app in Notes "Voice Memos" Calculator Weather Freeform; do
  [ -f ".build/sys/$app.png" ] || sips -s format png -z 1024 1024 \
    "/System/Applications/$app.app/Contents/Resources/AppIcon.icns" --out ".build/sys/$app.png" >/dev/null 2>&1 || true
done
[ -f .build/sys/Applications.png ] || sips -s format png -z 512 512 \
  /System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/ApplicationsFolderIcon.icns \
  --out .build/sys/Applications.png >/dev/null 2>&1 || true

MODE="${1:-all}"
.build/jotart "$MODE" "$DIR"

if [ "$MODE" = "all" ] || [ "$MODE" = "icon" ]; then
  iconutil -c icns .build/AppIcon.iconset -o out/AppIcon.icns
  echo "out/AppIcon.icns written"
fi

# Icon Composer bundle (macOS 26): the stroke and the dot as two SVG layers
# over a cream fill, with a dark appearance; the generator writes all of
# out/Jott.icon. Verify with:
#   xcrun actool out/Jott.icon --compile <tmpdir> --platform macosx --minimum-deployment-target 26.0 \
#     --app-icon Jott --output-partial-info-plist <tmpdir>/p.plist
