#!/bin/bash
# Builds a signed, notarized Jott DMG for Apple Silicon Macs (macOS 26 or later).
#
#   Tools/package.sh <version> <build-number>
#   Tools/package.sh --adhoc-test <version> <build-number>
#
# Release mode needs:
#   SIGN_IDENTITY   a "Developer ID Application: ..." certificate in your keychain
#   NOTARY_PROFILE  a keychain profile saved with `xcrun notarytool store-credentials`
#
# --adhoc-test signs ad-hoc, skips notarization and names the DMG as not for
# distribution. Use it to check the build and packaging steps on any Mac.
#
# The app is self-contained: whisper.cpp is linked statically and the speech
# models are bundled in Contents/Resources/Models (WHISPER_MODEL, VAD_MODEL and
# MODELS_DIR in the Makefile; override them in the environment).
#
# Release builds are optimized (-O -wmo) with debug info (-g); the dSYM is kept
# next to the DMG as build/release/Jott-<version>.dSYM for reading crash logs.
# It is never put in the DMG.
#
# The DMG window (660 x 400, 128 pt icons, app at 170,196, Applications at
# 490,196, background Branding/out/dmg-background{,@2x}.png) is written by
# Tools/DMGLayout without scripting Finder.
#
# Credentials are never printed: the script does not echo the identity or the
# notary profile and never runs with `set -x`.
set -euo pipefail

APP_NAME="Jott"
BUNDLE_ID="${BUNDLE_ID:-app.jot.Jot}"
ARCH="arm64"

usage() {
    echo "Usage: Tools/package.sh [--adhoc-test] <version> <build-number>" >&2
    echo "Example: Tools/package.sh 1.0.0 1" >&2
    exit 64
}

ADHOC=0
if [[ "${1:-}" == "--adhoc-test" ]]; then
    ADHOC=1
    shift
fi
[[ $# -eq 2 ]] || usage
VERSION="$1"
BUILD_NUMBER="$2"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || { echo "Version must look like 1.0 or 1.0.0" >&2; exit 64; }
[[ "$BUILD_NUMBER" =~ ^[0-9]+(\.[0-9]+)*$ ]] || { echo "Build number must be numeric, like 1 or 1.0.3" >&2; exit 64; }

if [[ $ADHOC -eq 0 ]]; then
    if [[ -z "${SIGN_IDENTITY:-}" ]]; then
        cat >&2 <<'EOF'
SIGN_IDENTITY is not set, so there is nothing to sign a release with.
This script never falls back to ad-hoc signing for a release.

One-time setup (see DISTRIBUTING.md):
  1. Create a "Developer ID Application" certificate:
     Xcode > Settings > Accounts > (your team) > Manage Certificates > + > Developer ID Application
     (only the Apple Developer account holder can create one).
  2. Save notary credentials:
     xcrun notarytool store-credentials jot-notary --apple-id <apple id> --team-id <team id>
     (it asks for an app-specific password; type it yourself).
Then run:
  SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=jot-notary \
    Tools/package.sh <version> <build-number>

To test the build and packaging without a certificate, use --adhoc-test.
EOF
        exit 1
    fi
    if [[ -z "${NOTARY_PROFILE:-}" ]]; then
        echo "NOTARY_PROFILE is not set. Save credentials with 'xcrun notarytool store-credentials <profile>' (see DISTRIBUTING.md) and set NOTARY_PROFILE to that profile name." >&2
        exit 1
    fi
    if ! security find-identity -v -p codesigning | grep -Fq -- "$SIGN_IDENTITY"; then
        echo "The certificate named in SIGN_IDENTITY is not in your keychain (security find-identity -v -p codesigning lists what is)." >&2
        exit 1
    fi
    if [[ "$SIGN_IDENTITY" != "Developer ID Application:"* ]]; then
        echo "Note: SIGN_IDENTITY does not start with \"Developer ID Application:\". Only that certificate type passes Gatekeeper outside the App Store." >&2
    fi
    IDENTITY="$SIGN_IDENTITY"
else
    IDENTITY="-"
fi

SRC="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SRC"
APP="build/$APP_NAME.app"
OUT_DIR="build/release"
ENTITLEMENTS="Jott.entitlements"
if [[ $ADHOC -eq 1 ]]; then
    DMG_NAME="$APP_NAME-$VERSION-ADHOC-TEST-NOT-FOR-DISTRIBUTION.dmg"
    VOLUME_NAME="$APP_NAME $VERSION (NOT FOR DISTRIBUTION)"
else
    DMG_NAME="$APP_NAME-$VERSION.dmg"
    VOLUME_NAME="$APP_NAME $VERSION"
fi
DMG="$OUT_DIR/$DMG_NAME"

step() { printf '\n==> %s\n' "$*"; }

step "Building $APP_NAME $VERSION ($BUILD_NUMBER) for $ARCH"
rm -rf "$APP"
rm -rf "build/$APP_NAME.app.dSYM"
make ARCH="$ARCH" APP_NAME="$APP_NAME" BUNDLE_ID="$BUNDLE_ID" CODESIGN_IDENTITY=- \
    SWIFT_OPT_FLAGS="-O -wmo -g" >/dev/null
DSYM="build/$APP_NAME.app.dSYM"
[[ -d "$DSYM" ]] || { echo "The release build did not produce $DSYM." >&2; exit 1; }
archs="$(lipo -archs "$APP/Contents/MacOS/$APP_NAME")"
[[ "$archs" == "arm64" ]] || { echo "Expected an arm64-only binary, got: $archs" >&2; exit 1; }

step "Checking the app is self-contained"
# Only system libraries may be linked: nothing from Homebrew or elsewhere.
if otool -L "$APP/Contents/MacOS/$APP_NAME" | tail -n +2 | grep -vE '^[[:space:]]+(/System/Library/|/usr/lib/)'; then
    echo "The binary links a library outside the system (listed above)." >&2
    exit 1
fi
for key in JotWhisperModel JotVADModel; do
    model="$(plutil -extract "$key" raw "$APP/Contents/Info.plist")"
    [[ -s "$APP/Contents/Resources/Models/$model" ]] || { echo "Bundled model $model ($key) is missing." >&2; exit 1; }
    echo "$key: $model"
done

step "Stamping version"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$BUILD_NUMBER" "$APP/Contents/Info.plist"

step "Signing ($([[ $ADHOC -eq 1 ]] && echo "ad-hoc test" || echo "Developer ID"), hardened runtime)"
if [[ $ADHOC -eq 1 ]]; then
    codesign --force --options runtime --timestamp=none \
        --entitlements "$ENTITLEMENTS" --sign - "$APP"
else
    codesign --force --options runtime --timestamp \
        --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP"
fi

step "Verifying signature"
codesign --verify --strict --deep --verbose=2 "$APP"
if [[ $ADHOC -eq 1 ]]; then
    # Gatekeeper always rejects ad-hoc code; run it so the step is exercised.
    if spctl -a -vv "$APP"; then
        echo "spctl accepted the app (unexpected for an ad-hoc build)."
    else
        echo "spctl rejected the ad-hoc app, as expected. A Developer ID build must pass this step."
    fi
else
    # Before notarization spctl may say "Unnotarized Developer ID"; that is
    # expected here. The stapled DMG is checked again at the end.
    spctl -a -vv "$APP" || echo "spctl: not yet notarized (expected before notarization)."
fi

step "Creating $DMG_NAME"
mkdir -p "$OUT_DIR"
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
mkdir -p "$STAGING/.background" "$MOUNT"
ditto "$APP" "$STAGING/$APP_NAME.app"
ln -s /Applications "$STAGING/Applications"
# One TIFF holding the 1x and 2x backgrounds, so Retina screens get the sharp one.
tiffutil -cathidpicheck Branding/out/dmg-background.png Branding/out/dmg-background@2x.png \
    -out "$STAGING/.background/background.tiff" >/dev/null 2>&1
ITEMS=(--item "$APP_NAME.app=170,196" --item "Applications=490,196")
if [[ $ADHOC -eq 1 ]]; then
    printf 'This is an ad-hoc test build of %s %s.\nIt is not signed with a Developer ID or notarized. Do not distribute it.\n' \
        "$APP_NAME" "$VERSION" > "$STAGING/NOT FOR DISTRIBUTION.txt"
    ITEMS+=(--item "NOT FOR DISTRIBUTION.txt=560,330")
fi
hdiutil create -volname "$VOLUME_NAME" -srcfolder "$STAGING" -fs HFS+ \
    -format UDRW -ov "$RW_DMG" >/dev/null
hdiutil attach "$RW_DMG" -readwrite -noverify -noautoopen -nobrowse -mountpoint "$MOUNT" >/dev/null
swiftc -O -sdk "$(xcrun --show-sdk-path)" Tools/DMGLayout/DMGLayoutMain.swift -o "$WORK/DMGLayout"
"$WORK/DMGLayout" --volume "$MOUNT" --volume-name "$VOLUME_NAME" \
    --background .background/background.tiff \
    --window 660x400 --window-origin 200,120 --icon-size 128 "${ITEMS[@]}"
hdiutil detach "$MOUNT" -quiet
rm -f "$DMG"
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null

step "Keeping the dSYM"
DSYM_OUT="$OUT_DIR/$APP_NAME-$VERSION.dSYM"
rm -rf "$DSYM_OUT"
ditto "$DSYM" "$DSYM_OUT"
dwarfdump --uuid "$APP/Contents/MacOS/$APP_NAME" | awk '{print "binary", $2}'
dwarfdump --uuid "$DSYM_OUT" | awk '{print "dSYM  ", $2}'

if [[ $ADHOC -eq 1 ]]; then
    step "Skipping DMG signing, notarization and stapling (--adhoc-test)"
    hdiutil verify "$DMG" >/dev/null && echo "DMG checksum verified."
else
    step "Signing DMG"
    codesign --force --timestamp --sign "$IDENTITY" "$DMG"
    codesign --verify --strict --verbose=2 "$DMG"

    step "Notarizing (this can take a few minutes)"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait

    step "Stapling"
    xcrun stapler staple "$DMG"
    xcrun stapler validate "$DMG"
    spctl -a -t open --context context:primary-signature -vv "$DMG"
fi

step "Done"
echo "DMG:  $SRC/$DMG"
echo "dSYM: $SRC/$DSYM_OUT"
shasum -a 256 "$DMG"
