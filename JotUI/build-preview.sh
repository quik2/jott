#!/bin/bash
# Builds JotPreview.app: every JotUI/**/*.swift plus the preview entry point,
# compiled with swiftc against the macOS 26 SDK for arm64 (deployment target 26).
#
#   ./build-preview.sh            # build only
#   ./build-preview.sh --run ARGS # build, then launch with preview flags
#
# Preview flags (all optional):
#   --screen home|dictionary|writing|settings|setup   which window/page to open
#        (settings: Home with the Settings modal up)
#        (access-helper: the Full Disk Access drag panel on its own)
#   --section general|look|microphone|privacy  Settings section (with --screen settings)
#   --mic-test                                Settings > Microphone: start a test as it opens
#   --state new|typical|heavy|huge            mock data set (default typical; huge: ~5,000
#                                             dictations over a year, for measuring speed)
#   --appearance light|dark                   force an appearance
#   --step 0-5                                setup step (welcome, microphone, accessibility,
#                                             try it, make it yours, done)
#   --period today|week|all                   Home time filter
#   --size 1000x700                           window content size
#   --search TEXT / --dict-search TEXT        prefill search
#   --expand-first / --select-first           expand / select a history row
#   --reduce-motion                           force Reduce Motion behaviour
#   --mic granted|notDetermined|denied        mock microphone permission
#   --ax granted|notDetermined                mock Accessibility permission
#   --level 0..1                              freeze the mock input level
#   --pressed                                 hold the dictation key down
#   --tried                                   setup Try-it already succeeded
#   --hour H                                  pretend it is H o'clock (greeting)
#   --demo NAME [--demo-delay S]              scripted motion: sidebar, period,
#        expand, copy, delete, search, add-word, dictate, settings (main);
#        next, grant-ax, grant-mic, dictate (setup)
#   --winid-file PATH                         write the window number for screencapture
#   --font rounded|figtree                    typeface (default figtree)
#   --backdrop photo|dark|text                draw a stand-in "app behind the window"
#   --reduce-transparency                     force the solid fallback
#   --playful                                 turn on the playful extras (off by default)
#   --expand-original                         expand the newest entry that has an original (ORIGINAL shows)
#   --expand-screen                           expand the entry with names "From screen"
#   --from-dmg                                setup's Welcome as when opened from the disk image
#   --paste-last                              Settings > General: "Paste last dictation" already set (⌃⌥V)
#   --accent NAME|#RRGGBB                     accent colour (a preset name, or any colour)
#   --window-appearance system|light|dark     the Appearance setting (window only)
#   --background                              never activate (captures while you work)
#   --updates <state>                         Settings > Privacy & data > Updates: none, off,
#                                             up-to-date (default), ready, development,
#                                             failed, manual, rolled-back
#   --polish <state>                          Writing > Polish: none (no row), off,
#                                             needs-download (default), downloading,
#                                             verifying, no-space, failed, memory,
#                                             could-not-start, ready
#   --personal-style <state>                  Writing > Texting style: none (no group),
#                                             not-learned (default), needs-permission,
#                                             waiting (with the drag panel), waiting-restart,
#                                             learning, learned, learned-examples, failed
#   --scroll-end                              open the page scrolled to its bottom
#   (--screen style still works: it opens the Writing page)
#   --screen island / --island STATE          the island (Liquid Glass card at the pill) on sample
#                                             data; STATE is one of IslandPreview.states
#                                             (rest, listening, recent, jott, search, sheet-polish ...)
#   --shot PATH                               render that state off screen into PATH and quit
#   --island-all DIR                          every island state into DIR (--backdrop image:PATH to draw over a screenshot)
#   --bench                                   measure main-thread time for page switches,
#                                             History scrolling and pointer moves, print
#                                             it and quit (BENCH_ONLY=switch|scroll|pointer
#                                             runs one part; pair with --state huge)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$HERE/build"
APP="$OUT/JotPreview.app"
SDK="$(xcrun --sdk macosx --show-sdk-path)"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
SOURCES=$(find "$HERE" -name '*.swift' -not -path "$OUT/*" -not -path "$HERE/scripts/*")
# The style engine, so the window's style examples are rendered exactly as the app does.
SOURCES="$SOURCES $HERE/../Sources/Cleanup/StyleRules.swift $HERE/../Sources/Cleanup/AppKindTable.swift"
# The replacement rules, so the mock Dictionary validates exactly as the app does.
SOURCES="$SOURCES $HERE/../Sources/Cleanup/Replacements.swift"
# The accent palette and the shared current accent, as the app has them.
SOURCES="$SOURCES $HERE/../Sources/Accent/JotAccent.swift $HERE/../Sources/Accent/JotAccentStore.swift"
# The pill's tick math, so the island's ticks move exactly as the app's.
SOURCES="$SOURCES $HERE/../Sources/FlowPill/FlowPillCore.swift"

swiftc \
  -sdk "$SDK" \
  -target arm64-apple-macosx26.0 \
  -swift-version 5 \
  -O \
  -module-name JotPreview \
  -framework AppKit -framework SwiftUI \
  $SOURCES \
  -o "$APP/Contents/MacOS/JotPreview"

# Borrow the brand icon and the pill's Figtree font (read-only copies), and ship the art.
ICON="$HERE/../Branding/out/AppIcon.icns"
[ -f "$ICON" ] || ICON="$HERE/../Resources/AppIcon.icns"
[ -f "$ICON" ] && cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"
mkdir -p "$APP/Contents/Resources/Fonts" "$APP/Contents/Resources/JotArt"
cp "$HERE/../Resources/Fonts/"*.ttf "$APP/Contents/Resources/Fonts/" 2>/dev/null || true
cp "$HERE/Art/"*.png "$APP/Contents/Resources/JotArt/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.jot.ui-preview</string>
  <key>CFBundleName</key><string>Jott</string>
  <key>CFBundleDisplayName</key><string>Jott</string>
  <key>CFBundleExecutable</key><string>JotPreview</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.3.0</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $APP"

if [ "${1:-}" = "--run" ]; then
  shift
  "$APP/Contents/MacOS/JotPreview" "$@" &
fi
