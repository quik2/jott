#!/bin/bash
# Builds, notarizes and publishes a Jott release in one go, so that installed
# copies update themselves (docs/DESIGN.md, "Updates"; DISTRIBUTING.md).
#
#   Tools/release.sh [--dry-run] [--repo owner/name] <version>
#   make release VERSION=<version> [DRY_RUN=1]
#
# In order:
#   1. Refuses to run with uncommitted changes, a version that is not greater
#      than the latest v* tag, an existing tag for it, or no CHANGELOG.md
#      section for it.
#   2. Builds an optimized app signed with the Apple Development identity,
#      with the update helper nested in Contents/Helpers, and checks it
#      (arm64 only, system libraries only, models present, verify-privacy).
#   3. Stamps the version and the repository (`gh repo view`) into Info.plist
#      as CFBundleShortVersionString, CFBundleVersion and JotUpdateRepository.
#   4. Makes an .xcarchive by hand and has Xcode sign it with the account's
#      Developer ID and upload it for notarization (`xcodebuild -exportArchive`,
#      destination upload), then polls `xcodebuild -exportNotarizedApp` for
#      the stapled app (DISTRIBUTING.md, "Through the Xcode account").
#   5. Verifies the notarized app and its nested helper (codesign, spctl).
#   6. Builds the release files from it: Jott-<v>.dmg for new users
#      (Tools/make-dmg.sh, also uploaded as Jott.dmg for the website's
#      /download link), and for updates Jott-<v>.update.zip (the app
#      without its model files), Jott-<v>.full.zip (the whole app, used when
#      the models change) and Jott-<v>.update.json (`JotUpdater manifest`).
#      The updater never downloads the disk image.
#   7. Runs the update checks against its own output (`JotUpdater verify-release`).
#   8. Tags v<version>, pushes the tag and creates the GitHub release with the
#      files and the changelog section as notes.
#
# --dry-run does all of this except what leaves the Mac: it does not contact
# Apple (no notarization; Xcode re-signs the archive locally with the
# Apple Development identity instead, which also exercises how the archive
# and the nested helper are re-signed), does not call gh, and does not tag,
# push or publish. Uncommitted changes and a missing changelog section are
# reported instead of stopping it. Its self-test is expected to fail exactly
# the Developer ID and notarization checks.
#
# Environment: DEV_IDENTITY (default: the first "Apple Development" identity
# in the keychain), TEAM_ID (default: that certificate's team).
set -euo pipefail

usage() { echo "Usage: Tools/release.sh [--dry-run] [--repo owner/name] <version>" >&2; exit 64; }
DRY_RUN=0
REPO=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        --repo) [[ $# -ge 2 ]] || usage; REPO="$2"; shift 2 ;;
        -*) usage ;;
        *) break ;;
    esac
done
[[ $# -eq 1 ]] || usage
VERSION="$1"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || { echo "Version must look like 1.0 or 1.0.0" >&2; exit 64; }
[[ "$VERSION" =~ (^|\.)0[0-9] ]] && { echo "Version parts must not have leading zeros" >&2; exit 64; }

SRC="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SRC"
APP_NAME="Jott"
BUNDLE_ID="${BUNDLE_ID:-app.jot.Jot}"
OUT="build/release-$VERSION"
BUILD_DIR="$OUT/build"
ARCHIVE="$OUT/$APP_NAME.xcarchive"
DMG="$OUT/$APP_NAME-$VERSION.dmg"
# The same disk image under a name that never changes: the website's
# /download link points at releases/latest/download/<this name>.
STABLE_DMG="$OUT/$APP_NAME.dmg"
ZIP="$OUT/$APP_NAME-$VERSION.update.zip"
FULL_ZIP="$OUT/$APP_NAME-$VERSION.full.zip"
MANIFEST="$OUT/$APP_NAME-$VERSION.update.json"
NOTES="$OUT/notes.md"
TAG="v$VERSION"

step() { printf '\n==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'release: %s\n' "$*" >&2; exit 1; }
would() { printf 'dry run, not running:'; printf ' %q' "$@"; printf '\n'; }

# a > b for dotted numeric versions, missing parts zero (as the helper compares).
version_gt() {
    local IFS=. i
    local -a a=($1) b=($2)
    for ((i = 0; i < 4; i++)); do
        local x="${a[i]:-0}" y="${b[i]:-0}"
        ((10#$x > 10#$y)) && return 0
        ((10#$x < 10#$y)) && return 1
    done
    return 1
}

step "Checking the tree and the version"
if [[ -n "$(git status --porcelain)" ]]; then
    [[ $DRY_RUN -eq 1 ]] || die "there are uncommitted changes; commit or stash them first."
    warn "there are uncommitted changes (a real release would stop here)."
fi
latest=""
for tag in $(git tag --list 'v*'); do
    candidate="${tag#v}"
    [[ "$candidate" =~ ^[0-9]+(\.[0-9]+)*$ ]] || continue
    if [[ -z "$latest" ]] || version_gt "$candidate" "$latest"; then latest="$candidate"; fi
done
if [[ -n "$latest" ]]; then
    version_gt "$VERSION" "$latest" || die "$VERSION is not greater than the latest tag v$latest."
    echo "Latest tag: v$latest; releasing $VERSION."
else
    echo "No v* tag yet; releasing $VERSION."
fi
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && die "tag $TAG already exists."
CHANGES="$(awk -v v="$VERSION" '$0 ~ "^## "v"( |$)" {on=1; next} on && /^## / {exit} on {print}' CHANGELOG.md)"
if [[ -z "${CHANGES//[[:space:]]/}" ]]; then
    [[ $DRY_RUN -eq 1 ]] || die "CHANGELOG.md has no section \"## $VERSION\"."
    warn "CHANGELOG.md has no section \"## $VERSION\" (a real release would stop here)."
    CHANGES="(No changelog section for $VERSION yet.)"
fi

step "Finding the repository and signing identity"
if [[ -z "$REPO" ]]; then
    if [[ $DRY_RUN -eq 1 ]]; then
        # No network in a dry run: read the origin remote if there is one.
        origin="$(git remote get-url origin 2>/dev/null || true)"
        REPO="$(printf '%s' "$origin" | sed -nE 's#^(https://github\.com/|git@github\.com:)([^/]+/[^/]+)$#\2#p' | sed 's/\.git$//')"
        [[ -n "$REPO" ]] || { REPO="example/jot"; warn "no GitHub remote; using the placeholder $REPO."; }
    else
        REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner)"
    fi
fi
[[ "$REPO" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100}$ && "$REPO" != */. && "$REPO" != */.. ]] \
    || die "\"$REPO\" is not a GitHub owner/name."
echo "Repository: $REPO"
DEV_IDENTITY="${DEV_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ && !found {print $2; found=1}')}"
[[ -n "$DEV_IDENTITY" ]] || die "no Apple Development identity in the keychain (Xcode > Settings > Accounts)."
if [[ -z "${TEAM_ID:-}" ]]; then
    TEAM_ID="$(security find-certificate -a -Z -p 2>/dev/null | awk -v h="$DEV_IDENTITY" '
        /^SHA-1 hash:/ {on = ($3 == h && !done)} on && /BEGIN CERTIFICATE/ {p=1} p && on {print} /END CERTIFICATE/ {if (p && on) done=1; p=0}' \
        | openssl x509 -noout -subject 2>/dev/null | sed -nE 's/.*OU ?= ?([A-Z0-9]{10}).*/\1/p')"
fi
[[ "$TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || die "could not tell the team; set TEAM_ID."
echo "Team: $TEAM_ID"

step "Building $APP_NAME $VERSION (optimized)"
rm -rf "$OUT"
mkdir -p "$OUT"
make BUILD_DIR="$BUILD_DIR" BUNDLE_ID="$BUNDLE_ID" CODESIGN_IDENTITY="$DEV_IDENTITY" SWIFT_OPT_FLAGS="-O -wmo -g" >/dev/null
APP="$BUILD_DIR/$APP_NAME.app"
[[ -x "$APP/Contents/Helpers/JotUpdater" ]] || die "the build has no Contents/Helpers/JotUpdater."
[[ "$(lipo -archs "$APP/Contents/MacOS/$APP_NAME")" == arm64 ]] || die "expected an arm64-only binary."
if otool -L "$APP/Contents/MacOS/$APP_NAME" | tail -n +2 | grep -vE '^[[:space:]]+(/System/Library/|/usr/lib/)'; then
    die "the binary links a library outside the system (listed above)."
fi
for key in JotWhisperModel JotVADModel; do
    model="$(plutil -extract "$key" raw "$APP/Contents/Info.plist")"
    [[ -s "$APP/Contents/Resources/Models/$model" ]] || die "bundled model $model ($key) is missing."
done
Tools/verify-privacy.sh "$APP"

step "Stamping version $VERSION and repository $REPO"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace JotUpdateRepository -string "$REPO" "$APP/Contents/Info.plist"
# Re-seal the app only; the nested helper keeps its own signature.
codesign --force --options runtime --entitlements Jott.entitlements --sign "$DEV_IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"

step "Making the archive"
mkdir -p "$ARCHIVE/Products/Applications"
ditto "$APP" "$ARCHIVE/Products/Applications/$APP_NAME.app"
/usr/libexec/PlistBuddy \
    -c "Add :ArchiveVersion integer 2" \
    -c "Add :Name string $APP_NAME" \
    -c "Add :SchemeName string $APP_NAME" \
    -c "Add :CreationDate date $(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    -c "Add :ApplicationProperties dict" \
    -c "Add :ApplicationProperties:ApplicationPath string Applications/$APP_NAME.app" \
    -c "Add :ApplicationProperties:CFBundleIdentifier string $BUNDLE_ID" \
    -c "Add :ApplicationProperties:CFBundleShortVersionString string $VERSION" \
    -c "Add :ApplicationProperties:CFBundleVersion string $VERSION" \
    -c "Add :ApplicationProperties:SigningIdentity string Apple Development" \
    -c "Add :ApplicationProperties:Team string $TEAM_ID" \
    "$ARCHIVE/Info.plist" >/dev/null

if [[ $DRY_RUN -eq 0 ]]; then
    step "Signing with Developer ID and uploading for notarization"
    /usr/libexec/PlistBuddy -c "Add :method string developer-id" -c "Add :signingStyle string automatic" \
        -c "Add :teamID string $TEAM_ID" -c "Add :destination string upload" "$OUT/upload.plist" >/dev/null
    xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$OUT/upload.plist" \
        -exportPath "$OUT/upload" -allowProvisioningUpdates
    step "Waiting for the notarized app (up to 30 minutes)"
    for attempt in $(seq 60); do
        if xcodebuild -exportNotarizedApp -archivePath "$ARCHIVE" -exportPath "$OUT/notarized" >/dev/null 2>&1; then break; fi
        [[ $attempt -lt 60 ]] || die "Apple did not return a notarized app; see xcodebuild -exportNotarizedApp."
        sleep 30
    done
    FINAL="$OUT/notarized/$APP_NAME.app"
else
    step "Dry run: re-signing the archive locally instead of notarizing"
    # Same export machinery, local only: manual signing with the development
    # identity, no account access (-allowProvisioningUpdates is not passed).
    /usr/libexec/PlistBuddy -c "Add :method string debugging" -c "Add :signingStyle string manual" \
        -c "Add :signingCertificate string Apple Development" -c "Add :teamID string $TEAM_ID" \
        -c "Add :destination string export" "$OUT/export.plist" >/dev/null
    would xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist upload.plist -exportPath "$OUT/upload" -allowProvisioningUpdates
    xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$OUT/export.plist" -exportPath "$OUT/exported" >/dev/null
    FINAL="$OUT/exported/$APP_NAME.app"
fi
[[ -d "$FINAL" ]] || die "no app at $FINAL."

step "Verifying the app and its nested helper"
HELPER="$FINAL/Contents/Helpers/JotUpdater"
codesign --verify --deep --strict --verbose=2 "$FINAL"
codesign --verify --strict --verbose=2 "$HELPER"
app_team="$(codesign -dvv "$FINAL" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
helper_team="$(codesign -dvv "$HELPER" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
helper_id="$(codesign -dvv "$HELPER" 2>&1 | sed -n 's/^Identifier=//p')"
helper_flags="$(codesign -dvv "$HELPER" 2>&1 | sed -n 's/^CodeDirectory .*flags=\([^ ]*\).*/\1/p')"
echo "app team $app_team; helper $helper_id, team $helper_team, flags $helper_flags"
[[ "$helper_team" == "$app_team" && -n "$app_team" ]] || die "the helper's team differs from the app's."
[[ "$helper_id" == "$BUNDLE_ID.updater" ]] || die "the helper's identifier is $helper_id."
[[ "$helper_flags" == *runtime* ]] || die "the helper lost the hardened runtime."
if [[ $DRY_RUN -eq 0 ]]; then
    spctl -a -vv "$FINAL" 2>&1 | tee "$OUT/spctl.txt"
    grep -q '^source=Notarized Developer ID' "$OUT/spctl.txt" || die "Gatekeeper does not accept the app as notarized."
    xcrun stapler validate "$FINAL"
else
    spctl -a -vv "$FINAL" 2>&1 || echo "(spctl rejects the dry-run app, as expected: it is not Developer ID signed or notarized)"
fi

step "Building $(basename "$DMG")"
Tools/make-dmg.sh "$FINAL" "$DMG" "$APP_NAME $VERSION"
cp "$DMG" "$STABLE_DMG"

step "Building $(basename "$ZIP") (the app without its model files)"
STRIP="$OUT/update-zip"
mkdir -p "$STRIP"
ditto "$FINAL" "$STRIP/$APP_NAME.app"
rm -f "$STRIP/$APP_NAME.app/Contents/Resources/Models/"*
ditto -c -k --keepParent --norsrc --noextattr --noqtn --noacl "$STRIP/$APP_NAME.app" "$ZIP"
rm -rf "$STRIP"
ls -l "$ZIP" | awk '{print $5, "bytes"}'

step "Building $(basename "$FULL_ZIP") (the whole app, for a release whose models changed)"
ditto -c -k --keepParent --norsrc --noextattr --noqtn --noacl "$FINAL" "$FULL_ZIP"
ls -l "$FULL_ZIP" | awk '{print $5, "bytes"}'

step "Writing $(basename "$MANIFEST")"
"$HELPER" manifest --app "$FINAL" --zip "$ZIP" --full-zip "$FULL_ZIP" > "$MANIFEST"
cat "$MANIFEST"

step "Self-test: the update checks against this release"
set +e
"$HELPER" verify-release --app "$FINAL" --manifest "$MANIFEST" --zip "$ZIP" --full-zip "$FULL_ZIP" | tee "$OUT/self-test.txt"
self_test=${PIPESTATUS[0]}
set -e
if [[ $DRY_RUN -eq 0 ]]; then
    [[ $self_test -eq 0 ]] || die "the self-test failed (above); nothing was published."
else
    # A dry run is signed for development and not notarized, so exactly the
    # Developer ID (4) and notarization (5) checks must fail.
    unexpected="$(grep '^FAIL' "$OUT/self-test.txt" | grep -vE 'Developer ID \(4\)|notarized' || true)"
    [[ -z "$unexpected" ]] || die "the self-test failed checks a dry run should pass:"$'\n'"$unexpected"
    grep -q '^FAIL.*(4)' "$OUT/self-test.txt" && grep -q '^FAIL.*(5)' "$OUT/self-test.txt" \
        || die "the self-test did not flag the development signature; the checks are not working."
    echo "Self-test: every check passes except Developer ID and notarization, as expected in a dry run."
fi

step "Keeping the dSYM"
ditto "$BUILD_DIR/$APP_NAME.app.dSYM" "$OUT/$APP_NAME-$VERSION.dSYM"

{
    printf '%s\n\n' "$CHANGES"
    printf 'SHA-256:\n\n```\n'
    (cd "$OUT" && shasum -a 256 "$(basename "$DMG")" "$(basename "$STABLE_DMG")" "$(basename "$ZIP")" "$(basename "$FULL_ZIP")" "$(basename "$MANIFEST")")
    printf '```\n'
} > "$NOTES"

step "Publishing $TAG"
if [[ $DRY_RUN -eq 0 ]]; then
    git tag -a "$TAG" -m "$APP_NAME $VERSION"
    git push origin "$TAG"
    gh release create "$TAG" "$DMG" "$STABLE_DMG" "$ZIP" "$FULL_ZIP" "$MANIFEST" --verify-tag --title "$APP_NAME $VERSION" --notes-file "$NOTES"
    echo "Published $TAG. Download the disk image on another Mac and check that it opens without a warning."
else
    would git tag -a "$TAG" -m "$APP_NAME $VERSION"
    would git push origin "$TAG"
    would gh release create "$TAG" "$DMG" "$STABLE_DMG" "$ZIP" "$FULL_ZIP" "$MANIFEST" --verify-tag --title "$APP_NAME $VERSION" --notes-file "$NOTES"
    echo "Dry run finished. Everything is in $SRC/$OUT"
fi
