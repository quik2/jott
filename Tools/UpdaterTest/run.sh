#!/bin/bash
# End-to-end test of the update helper (`make updater-test`). Needs no
# internet and touches nothing real:
#
#   - every app here is a stand-in ("JotE2E", its own bundle identifier) whose
#     executable is Tools/UpdaterTest/StubAppMain.swift; the real app is never
#     built, launched or touched;
#   - the "installed" copy lives in a temporary folder under --work, never in
#     /Applications, and the helper's Updates folder is under --work too;
#   - GitHub and Hugging Face are stood in for by Tools/UpdaterTest/server.py
#     (python3's http.server) on 127.0.0.1; the testing helper can reach
#     nothing else;
#   - `fetch-model` downloads small stand-in model files described by a
#     testing catalog into a Models folder under --work, never the real one.
#
# Each case prints PASS or FAIL with the helper's own reason; the summary is
# also written to <work>/results.txt. Exit status is the number of failures.
set -uo pipefail

usage() { echo "Usage: run.sh --release-helper P --test-helper P --stub P --work DIR --identity ID [--other-identity ID] [--bundle-id ID]" >&2; exit 64; }
RELEASE_HELPER="" TEST_HELPER="" STUB="" WORK="" IDENTITY="" OTHER_IDENTITY="" BUNDLE_ID="com.example.jot.updater-e2e"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --release-helper) RELEASE_HELPER="$2" ;;
        --test-helper) TEST_HELPER="$2" ;;
        --stub) STUB="$2" ;;
        --work) WORK="$2" ;;
        --identity) IDENTITY="$2" ;;
        --other-identity) OTHER_IDENTITY="$2" ;;
        --bundle-id) BUNDLE_ID="$2" ;;
        *) usage ;;
    esac
    shift 2
done
[[ -n "$RELEASE_HELPER" && -n "$TEST_HELPER" && -n "$STUB" && -n "$WORK" && -n "$IDENTITY" ]] || usage

SRC="$(cd "$(dirname "$0")/../.." && pwd)"
abs() { (cd "$(dirname "$1")" && echo "$(pwd)/$(basename "$1")"); }
RELEASE_HELPER="$(abs "$RELEASE_HELPER")"
TEST_HELPER="$(abs "$TEST_HELPER")"
STUB="$(abs "$STUB")"
mkdir -p "$WORK"
WORK="$(cd "$WORK" && pwd)"
case "$WORK" in /Applications*|"$HOME/Library"*) echo "Refusing to use $WORK" >&2; exit 64 ;; esac
rm -rf "$WORK"
mkdir -p "$WORK"

APP_NAME="JotE2E"
REPO="example/jot-e2e"
APPS="$WORK/Applications"          # the "installed" location
INSTALLED="$APPS/$APP_NAME.app"
UPDATES="$WORK/Updates"
SERVE="$WORK/serve"
BUILDS="$WORK/builds"
MARKER="$UPDATES/launched"
REQUEST_LOG="$WORK/requests.log"
RESULTS="$WORK/results.txt"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
mkdir -p "$APPS" "$UPDATES" "$SERVE" "$BUILDS"
: > "$REQUEST_LOG"
: > "$RESULTS"
FAILED=0
SERVER_PID=""

cleanup() {
    [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null
    chmod -R u+w "$APPS" 2>/dev/null
    # Stand-in apps must never linger in Launch Services.
    while IFS= read -r -d '' app; do "$LSREGISTER" -u "$app" 2>/dev/null; done \
        < <(find "$WORK" -name '*.app' -type d -prune -print0 2>/dev/null)
    pkill -f "$WORK/" 2>/dev/null
}
trap cleanup EXIT

pass() { printf 'PASS  %s\n' "$1" | tee -a "$RESULTS"; }
fail() { printf 'FAIL  %s: %s\n' "$1" "$2" | tee -a "$RESULTS"; FAILED=$((FAILED + 1)); }
note() { printf '      %s\n' "$1" | tee -a "$RESULTS"; }

# --- Building stand-in apps -------------------------------------------------

model_file() { # <path> <variant>
    { printf 'stand-in model %s, variant %s\n' "$(basename "$1")" "$2"; head -c 262144 /dev/zero; } > "$1"
}

# make_app <dest dir> <version> [behavior] [model variant] [bundle id] [repository or "-"]
make_app() {
    local dir="$1" version="$2" behavior="${3:-write-marker}" variant="${4:-1}" id="${5:-$BUNDLE_ID}" repo="${6:-$REPO}"
    local app="$dir/$APP_NAME.app"
    rm -rf "$app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources/Models"
    cp "$STUB" "$app/Contents/MacOS/$APP_NAME"
    cp "$TEST_HELPER" "$app/Contents/Helpers/JotUpdater"
    local plist="$app/Contents/Info.plist"
    /usr/libexec/PlistBuddy \
        -c "Add :CFBundleName string $APP_NAME" \
        -c "Add :CFBundleIdentifier string $id" \
        -c "Add :CFBundleExecutable string $APP_NAME" \
        -c "Add :CFBundlePackageType string APPL" \
        -c "Add :CFBundleShortVersionString string $version" \
        -c "Add :CFBundleVersion string $version" \
        -c "Add :LSMinimumSystemVersion string 26.0" \
        -c "Add :LSUIElement bool true" \
        -c "Add :JotUpdaterTestMarker string $MARKER" \
        -c "Add :JotUpdaterTestBehavior string $behavior" \
        "$plist" > /dev/null
    [[ "$repo" != "-" ]] && /usr/libexec/PlistBuddy -c "Add :JotUpdateRepository string $repo" "$plist" > /dev/null
    model_file "$app/Contents/Resources/Models/model-a.bin" "$variant"
    model_file "$app/Contents/Resources/Models/model-b.bin" 1
    echo "$app"
}

# sign_app <app> <identity> (identity "-" is ad-hoc); helper first, as nested code.
sign_app() {
    codesign --force --options runtime --sign "$2" --identifier "$BUNDLE_ID.updater" \
        "$1/Contents/Helpers/JotUpdater" 2>/dev/null &&
        codesign --force --options runtime --sign "$2" "$1" 2>/dev/null
}

# publish <app> <version> [zip override] : puts a release on the server,
# replacing whatever was there. Assets are built like Tools/release.sh does.
publish() {
    local app="$1" version="$2" zip_override="${3:-}"
    local out="$BUILDS/assets-$version-$RANDOM"
    mkdir -p "$out/strip"
    local zip="$out/$APP_NAME-$version.update.zip" full="$out/$APP_NAME-$version.full.zip"
    local manifest="$out/$APP_NAME-$version.update.json"
    if [[ -n "$zip_override" ]]; then
        cp "$zip_override" "$zip"
    else
        ditto "$app" "$out/strip/$APP_NAME.app"
        rm -f "$out/strip/$APP_NAME.app/Contents/Resources/Models/"*
        ditto -c -k --keepParent --norsrc --noextattr --noqtn --noacl "$out/strip/$APP_NAME.app" "$zip"
    fi
    ditto -c -k --keepParent --norsrc --noextattr --noqtn --noacl "$app" "$full"
    "$RELEASE_HELPER" manifest --app "$app" --zip "$zip" --full-zip "$full" > "$manifest" || return 1
    write_release "$version" "$zip" "$full" "$manifest"
}

# write_release <version> <small zip> <full zip> <manifest>. Also lists a
# disk image, as real releases do for new users; the helper must never fetch it.
write_release() {
    local version="$1"
    local dmg="$BUILDS/$APP_NAME-$version.dmg"
    printf 'not a disk image; the helper must never download this\n' > "$dmg"
    rm -rf "$SERVE/api" "$SERVE/example"
    mkdir -p "$SERVE/api/repos/$REPO/releases" "$SERVE/$REPO/releases/download/v$version"
    local assets="" sep="" f
    for f in "$4" "$2" "$3" "$dmg"; do
        cp "$f" "$SERVE/$REPO/releases/download/v$version/"
        assets+="$sep{\"name\":\"$(basename "$f")\",\"size\":$(stat -f %z "$f"),\"state\":\"uploaded\",\"browser_download_url\":\"https://example.invalid/ignored\"}"
        sep=","
    done
    printf '{"tag_name":"v%s","name":"%s %s","draft":false,"prerelease":false,"assets":[%s]}\n' \
        "$version" "$APP_NAME" "$version" "$assets" > "$SERVE/api/repos/$REPO/releases/latest"
}

asset_path() { echo "$SERVE/$REPO/releases/download/v$1/$2"; }

# --- Running the helper -----------------------------------------------------

PORT=""
OUT=""
CODE=0
# helper <installed app> <arguments...>: runs the testing helper inside that app.
helper() {
    local app="$1"
    shift
    OUT="$(env JOT_UPDATER_TEST_SERVER="http://127.0.0.1:$PORT" JOT_UPDATER_TEST_UPDATES_DIR="$UPDATES" \
        JOT_UPDATER_TEST_ALLOW_DEVELOPMENT="${ALLOW_DEVELOPMENT-1}" JOT_UPDATER_TEST_LAUNCH_TIMEOUT=6 \
        "$app/Contents/Helpers/JotUpdater" "$@" 2>&1)"
    CODE=$?
}
status_field() { plutil -extract "$1" raw -o - "$UPDATES/status.json" 2>/dev/null; }
installed_version() { plutil -extract CFBundleShortVersionString raw -o - "$INSTALLED/Contents/Info.plist"; }
requests() { wc -l < "$REQUEST_LOG" | tr -d ' '; }
since() { tail -n +$(($1 + 1)) "$REQUEST_LOG"; }   # log lines after a mark
downloads_since() { since "$1" | grep -c 'releases/download' || true; }
flip_byte() { # <file> <offset>: adds one to the byte at offset
    local byte
    byte="$(dd if="$1" bs=1 skip="$2" count=1 2>/dev/null | od -An -tu1 | tr -d ' ')"
    printf "$(printf '\\%03o' $(((byte + 1) % 256)))" | dd of="$1" bs=1 seek="$2" conv=notrunc 2>/dev/null
}
signature_ok() { codesign --verify --deep --strict "$1" 2>/dev/null; }
reason() { status_field lastError; }

# expect_refusal <case> <text the reason must contain>
expect_refusal() {
    local state why
    state="$(status_field state)"
    why="$(reason)"
    if [[ "$CODE" -ne 0 && "$state" == "error" && "$why" == *"$2"* && ! -e "$UPDATES/staged" ]]; then
        pass "$1"
        note "reason: $why"
    else
        fail "$1" "exit $CODE, state $state, reason: $why; output: $OUT"
    fi
}

# --- Start ------------------------------------------------------------------

echo "Work folder: $WORK"
python3 -I "$SRC/Tools/UpdaterTest/server.py" --root "$SERVE" --port-file "$WORK/port" --log "$REQUEST_LOG" &
SERVER_PID=$!
disown "$SERVER_PID"
for _ in $(seq 50); do [[ -s "$WORK/port" ]] && break; sleep 0.1; done
PORT="$(cat "$WORK/port")"
[[ -n "$PORT" ]] || { echo "The test server did not start." >&2; exit 1; }

# A. The testing override exists only in the testing build.
release_hits="$(strings "$RELEASE_HELPER" | grep -c -e '127\.0\.0\.1' -e 'JOT_UPDATER_TEST' || true)"
test_hits="$(strings "$TEST_HELPER" | grep -c -e '127\.0\.0\.1' -e 'JOT_UPDATER_TEST' || true)"
if [[ "$release_hits" == 0 && "$test_hits" -gt 0 ]]; then
    pass "release helper has no test override (strings: $release_hits matches; testing helper: $test_hits)"
else
    fail "test override present in the release helper" "$release_hits matches"
fi

# The installed app: version 1.0.0, signed with the development identity.
make_app "$APPS" 1.0.0 > /dev/null
sign_app "$INSTALLED" "$IDENTITY" || { echo "Could not sign with the development identity." >&2; exit 1; }
signature_ok "$INSTALLED" || { echo "The installed stand-in does not verify." >&2; exit 1; }

# B. A build without an update source does nothing.
mkdir -p "$WORK/nosource"
make_app "$WORK/nosource" 1.0.0 write-marker 1 "$BUNDLE_ID" - > /dev/null
sign_app "$WORK/nosource/$APP_NAME.app" "$IDENTITY"
before="$(requests)"
helper "$WORK/nosource/$APP_NAME.app" check
if [[ "$CODE" -eq 0 && "$(status_field state)" == "off" && "$(requests)" == "$before" ]]; then
    pass "no update source: updates off, no request made"
    note "helper: $OUT"
else
    fail "no update source" "exit $CODE, state $(status_field state), output: $OUT"
fi

# C. Without the testing allowance, a development-signed app does not check.
before="$(requests)"
ALLOW_DEVELOPMENT=0 helper "$INSTALLED" check
if [[ "$CODE" -eq 0 && "$(status_field state)" == "development" && "$(requests)" == "$before" ]]; then
    pass "development build: updates off, no request made"
    note "helper: $OUT"
else
    fail "development build" "exit $CODE, state $(status_field state), output: $OUT"
fi

# D. The same version and an older one are ignored, without downloading anything.
for version in 1.0.0 0.9.0; do
    make_app "$BUILDS/v$version" "$version" > /dev/null
    sign_app "$BUILDS/v$version/$APP_NAME.app" "$IDENTITY"
    publish "$BUILDS/v$version/$APP_NAME.app" "$version"
    m="$(requests)"
    helper "$INSTALLED" check
    downloads="$(downloads_since "$m")"
    if [[ "$CODE" -eq 0 && "$(status_field state)" == "up-to-date" && "$downloads" == 0 ]]; then
        pass "release $version against installed 1.0.0: ignored, nothing downloaded"
        note "helper: $OUT"
    else
        fail "release $version ignored" "exit $CODE, state $(status_field state), downloads $downloads, output: $OUT"
    fi
done

# The good 1.1.0 release, reused below.
GOOD="$BUILDS/v1.1.0/$APP_NAME.app"
make_app "$BUILDS/v1.1.0" 1.1.0 > /dev/null
sign_app "$GOOD" "$IDENTITY"

# E. A zip with one byte changed (the published SHA-256 unchanged).
publish "$GOOD" 1.1.0
zip="$(asset_path 1.1.0 "$APP_NAME-1.1.0.update.zip")"
flip_byte "$zip" $(($(stat -f %z "$zip") / 2))
helper "$INSTALLED" check
expect_refusal "zip with one byte changed is refused" "does not match its published SHA-256"

# F. A changed app re-zipped with a matching SHA-256 (an attacker who controls
# the release but not the signing key): the signature check catches it.
TAMPERED="$BUILDS/tampered/$APP_NAME.app"
mkdir -p "$BUILDS/tampered"
ditto "$GOOD" "$TAMPERED"
flip_byte "$TAMPERED/Contents/MacOS/$APP_NAME" 20000
rm -rf "$BUILDS/tampered-strip" && mkdir -p "$BUILDS/tampered-strip"
ditto "$TAMPERED" "$BUILDS/tampered-strip/$APP_NAME.app"
rm -f "$BUILDS/tampered-strip/$APP_NAME.app/Contents/Resources/Models/"*
ditto -c -k --keepParent --norsrc --noextattr --noqtn --noacl "$BUILDS/tampered-strip/$APP_NAME.app" "$BUILDS/tampered.zip"
publish "$GOOD" 1.1.0 "$BUILDS/tampered.zip"
helper "$INSTALLED" check
expect_refusal "changed executable with a matching published SHA-256 is refused" "signature is not valid"

# G. Signed ad hoc.
mkdir -p "$BUILDS/adhoc"
ditto "$GOOD" "$BUILDS/adhoc/$APP_NAME.app"
sign_app "$BUILDS/adhoc/$APP_NAME.app" -
publish "$BUILDS/adhoc/$APP_NAME.app" 1.1.0
helper "$INSTALLED" check
expect_refusal "ad-hoc signed update is refused" "not signed by the same developer"

# H. Signed by a different identity.
if [[ -n "$OTHER_IDENTITY" ]]; then
    mkdir -p "$BUILDS/other"
    ditto "$GOOD" "$BUILDS/other/$APP_NAME.app"
    if sign_app "$BUILDS/other/$APP_NAME.app" "$OTHER_IDENTITY"; then
        note "other identity: $(codesign -dvv "$BUILDS/other/$APP_NAME.app" 2>&1 | grep -m1 '^Authority=' | sed 's/ (.*//')"
        publish "$BUILDS/other/$APP_NAME.app" 1.1.0
        helper "$INSTALLED" check
        expect_refusal "update signed by a different identity is refused" "not signed by the same developer"
    else
        fail "different identity" "could not sign with the other identity"
    fi
else
    note "SKIP  different identity: no second signing identity in the keychain (ad-hoc case covers an unknown signer)"
fi

# I. A different bundle identifier, same signer.
mkdir -p "$BUILDS/otherid"
make_app "$BUILDS/otherid" 1.1.0 write-marker 1 "$BUNDLE_ID.other" > /dev/null
sign_app "$BUILDS/otherid/$APP_NAME.app" "$IDENTITY"
publish "$BUILDS/otherid/$APP_NAME.app" 1.1.0
helper "$INSTALLED" check
expect_refusal "update with another bundle identifier is refused" "bundle identifier is $BUNDLE_ID.other"

# J. A release labelled 1.1.0 whose app is really 1.0.5 (replaying an old build).
mkdir -p "$BUILDS/replay"
make_app "$BUILDS/replay" 1.0.5 > /dev/null
sign_app "$BUILDS/replay/$APP_NAME.app" "$IDENTITY"
publish "$BUILDS/replay/$APP_NAME.app" 1.0.5
version_dir="$SERVE/$REPO/releases/download"
mkdir -p "$BUILDS/replay-assets"
manifest_json="$(sed 's/"version" : "1.0.5"/"version" : "1.1.0"/; s/JotE2E-1.0.5/JotE2E-1.1.0/g' "$version_dir/v1.0.5/$APP_NAME-1.0.5.update.json")"
cp "$version_dir/v1.0.5/$APP_NAME-1.0.5.update.zip" "$BUILDS/replay-assets/$APP_NAME-1.1.0.update.zip"
cp "$version_dir/v1.0.5/$APP_NAME-1.0.5.full.zip" "$BUILDS/replay-assets/$APP_NAME-1.1.0.full.zip"
printf '%s\n' "$manifest_json" > "$BUILDS/replay-assets/$APP_NAME-1.1.0.update.json"
write_release 1.1.0 "$BUILDS/replay-assets/$APP_NAME-1.1.0.update.zip" "$BUILDS/replay-assets/$APP_NAME-1.1.0.full.zip" \
    "$BUILDS/replay-assets/$APP_NAME-1.1.0.update.json"
helper "$INSTALLED" check
expect_refusal "release whose app is an older version is refused" "but the app inside is 1.0.5"

# K. A redirect to a host that is not allowed.
publish "$GOOD" 1.1.0
echo "http://localhost:$PORT/elsewhere.zip" > "$(asset_path 1.1.0 "$APP_NAME-1.1.0.update.zip").redirect"
helper "$INSTALLED" check
expect_refusal "redirect to a host outside the allowlist is refused" "Refusing a redirect to localhost"
rm -f "$(asset_path 1.1.0 "$APP_NAME-1.1.0.update.zip").redirect"

# L. An install location the user cannot write: no download, a manual update.
m="$(requests)"
chmod a-w "$APPS"
helper "$INSTALLED" check
chmod u+w "$APPS"
if [[ "$CODE" -eq 0 && "$(status_field state)" == "needs-manual-update" && "$(status_field version)" == "1.1.0" \
      && "$(downloads_since "$m")" == 0 ]]; then
    pass "unwritable install location: needs manual update, nothing downloaded"
    note "reason: $(reason)"
else
    fail "unwritable install location" "exit $CODE, state $(status_field state), output: $OUT"
fi

# M. The good update: staged and verified, then installed over the running stand-in.
m="$(requests)"
helper "$INSTALLED" check
staged="$UPDATES/staged/$APP_NAME.app"
if [[ "$CODE" -eq 0 && "$(status_field state)" == "ready" && "$(status_field version)" == "1.1.0" ]] \
    && signature_ok "$staged" && cmp -s "$staged/Contents/Resources/Models/model-a.bin" "$INSTALLED/Contents/Resources/Models/model-a.bin" \
    && since "$m" | grep -q "$APP_NAME-1.1.0.update.zip" && ! since "$m" | grep -q "$APP_NAME-1.1.0.full.zip"; then
    pass "update 1.1.0 staged from the small zip (models copied from the installed app) and verified"
    note "helper: $(echo "$OUT" | tail -1)"
else
    fail "update staged" "exit $CODE, state $(status_field state), output: $OUT"
fi
m="$(requests)"
helper "$INSTALLED" check
if [[ "$CODE" -eq 0 && "$(status_field state)" == "ready" && "$(downloads_since "$m")" == 0 ]]; then
    pass "a second check keeps the staged update without downloading again"
else
    fail "second check" "exit $CODE, output: $OUT"
fi

# install --pid with a process that is not the app is refused.
helper "$INSTALLED" install --pid "$SERVER_PID"
if [[ "$CODE" -ne 0 && "$OUT" == *"is not $APP_NAME"* && "$(installed_version)" == "1.0.0" ]]; then
    pass "install --pid with a process that is not the app is refused"
    note "helper: $OUT"
else
    fail "install with a foreign pid" "exit $CODE, output: $OUT"
fi

# The staged copy is changed after `check` verified it: `install` verifies again and refuses.
flip_byte "$staged/Contents/MacOS/$APP_NAME" 20000
"$INSTALLED/Contents/MacOS/$APP_NAME" --stand-in &
STAND_IN=$!
rm -f "$MARKER"
helper "$INSTALLED" install --pid "$STAND_IN"
wait "$STAND_IN" 2>/dev/null
sleep 1
sides="$(find "$APPS" -maxdepth 1 -name ".$APP_NAME-update-*" | wc -l | tr -d ' ')"
if [[ "$CODE" -ne 0 && "$(installed_version)" == "1.0.0" && "$(reason)" == *"signature is not valid"* && ! -e "$UPDATES/staged" \
      && "$(cat "$MARKER" 2>/dev/null)" == "1.0.0" && "$sides" == 0 ]] && signature_ok "$INSTALLED"; then
    pass "a staged update changed after it was verified is refused at install time; the old version is relaunched"
    note "reason: $(reason)"
else
    fail "tampered staged copy" "exit $CODE, installed $(installed_version), output: $OUT"
fi
helper "$INSTALLED" check
[[ "$(status_field state)" == "ready" ]] || fail "stage 1.1.0 again" "state $(status_field state), output: $OUT"

"$INSTALLED/Contents/MacOS/$APP_NAME" --stand-in &
STAND_IN=$!
rm -f "$MARKER"
helper "$INSTALLED" install --pid "$STAND_IN"
wait "$STAND_IN" 2>/dev/null
sides="$(find "$APPS" -maxdepth 1 -name ".$APP_NAME-update-*" | wc -l | tr -d ' ')"
if [[ "$CODE" -eq 0 && "$(installed_version)" == "1.1.0" && "$(cat "$MARKER" 2>/dev/null)" == "1.1.0" \
      && "$(status_field state)" == "up-to-date" && "$sides" == 0 && ! -e "$UPDATES/staged" ]] && signature_ok "$INSTALLED"; then
    pass "install: waited for the app to quit, replaced it, relaunched 1.1.0, signature valid, backup removed"
    note "helper: $(echo "$OUT" | tail -1)"
else
    fail "install 1.1.0" "exit $CODE, installed $(installed_version), marker $(cat "$MARKER" 2>/dev/null), sides $sides, output: $OUT"
fi

# N. A release that changes a model: the helper uses the full zip (never the disk image).
make_app "$BUILDS/v1.2.0" 1.2.0 write-marker 2 > /dev/null
sign_app "$BUILDS/v1.2.0/$APP_NAME.app" "$IDENTITY"
publish "$BUILDS/v1.2.0/$APP_NAME.app" 1.2.0
m="$(requests)"
helper "$INSTALLED" check
if [[ "$CODE" -eq 0 && "$(status_field state)" == "ready" ]] && since "$m" | grep -q "$APP_NAME-1.2.0.full.zip" \
    && ! since "$m" | grep -q "$APP_NAME-1.2.0.update.zip\""; then
    pass "a release with a changed model is staged from the full zip"
    note "helper: $(echo "$OUT" | grep -m1 'full.zip')"
else
    fail "full zip for a changed model" "exit $CODE, state $(status_field state), output: $OUT"
fi
"$INSTALLED/Contents/MacOS/$APP_NAME" --stand-in &
STAND_IN=$!
helper "$INSTALLED" install --pid "$STAND_IN"
wait "$STAND_IN" 2>/dev/null
if [[ "$CODE" -eq 0 && "$(installed_version)" == "1.2.0" ]] && signature_ok "$INSTALLED" \
    && cmp -s "$INSTALLED/Contents/Resources/Models/model-a.bin" "$BUILDS/v1.2.0/$APP_NAME.app/Contents/Resources/Models/model-a.bin"; then
    pass "install 1.2.0 with the new model: signature valid"
else
    fail "install 1.2.0" "exit $CODE, installed $(installed_version), output: $OUT"
fi

# O. A version that never says it launched is rolled back.
make_app "$BUILDS/v1.3.0" 1.3.0 no-marker > /dev/null
sign_app "$BUILDS/v1.3.0/$APP_NAME.app" "$IDENTITY"
publish "$BUILDS/v1.3.0/$APP_NAME.app" 1.3.0
helper "$INSTALLED" check
[[ "$(status_field state)" == "ready" ]] || fail "stage 1.3.0" "state $(status_field state), output: $OUT"
"$INSTALLED/Contents/MacOS/$APP_NAME" --stand-in &
STAND_IN=$!
started=$(date +%s)
helper "$INSTALLED" install --pid "$STAND_IN"
wait "$STAND_IN" 2>/dev/null
took=$(( $(date +%s) - started ))
sleep 1
stray="$(pgrep -f "$INSTALLED/Contents/MacOS" || true)"
sides="$(find "$APPS" -maxdepth 1 -name ".$APP_NAME-update-*" | wc -l | tr -d ' ')"
if [[ "$CODE" -ne 0 && "$(installed_version)" == "1.2.0" && "$(status_field state)" == "error" \
      && "$(status_field failedVersion)" == "1.3.0" && "$(cat "$MARKER" 2>/dev/null)" == "1.2.0" && -z "$stray" && "$sides" == 0 ]] \
    && signature_ok "$INSTALLED"; then
    pass "a new version that never writes the launch marker is rolled back to 1.2.0 (took ${took}s with a 6 s limit), old version relaunched"
    note "reason: $(reason)"
else
    fail "rollback" "exit $CODE, installed $(installed_version), state $(status_field state), stray '$stray', sides $sides, output: $OUT"
fi
helper "$INSTALLED" check
if [[ "$CODE" -eq 0 && "$OUT" == *"Skipping 1.3.0"* && ! -e "$UPDATES/staged" ]]; then
    pass "the rolled-back version is not staged again"
else
    fail "failed version skipped" "exit $CODE, output: $OUT"
fi

# P. What the helper sent: GET only, no query strings, no cookies, only these
# headers (Cache-Control: no-cache comes from the no-cache request policy).
allowed='^(Host|User-Agent|Accept|Accept-Language|Accept-Encoding|Cache-Control|Connection|Priority)$'
methods="$(python3 -I -c 'import json,sys; print(sorted({json.loads(l)["method"] for l in open(sys.argv[1])}))' "$REQUEST_LOG")"
headers="$(python3 -I -c 'import json,sys; print("\n".join(sorted({k for l in open(sys.argv[1]) for k,v in json.loads(l)["headers"]})))' "$REQUEST_LOG")"
agents="$(python3 -I -c 'import json,sys; print(sorted({v for l in open(sys.argv[1]) for k,v in json.loads(l)["headers"] if k.lower()=="user-agent"}))' "$REQUEST_LOG")"
languages="$(python3 -I -c 'import json,sys; print(sorted({v for l in open(sys.argv[1]) for k,v in json.loads(l)["headers"] if k.lower()=="accept-language"}))' "$REQUEST_LOG")"
unexpected="$(echo "$headers" | grep -vE "$allowed" || true)"
dmg_requests="$(grep -c '\.dmg"' "$REQUEST_LOG" || true)"
if [[ "$dmg_requests" == 0 && "$methods" == "['GET']" && -z "$unexpected" && "$agents" == "['$APP_NAME-Updater/1.0.0', '$APP_NAME-Updater/1.1.0', '$APP_NAME-Updater/1.2.0']" && "$languages" == "['en']" ]] \
    && ! grep -q '?' <(python3 -I -c 'import json,sys; print("\n".join(json.loads(l)["path"] for l in open(sys.argv[1])))' "$REQUEST_LOG"); then
    pass "requests: GET only, no disk image ever fetched, no query strings or cookies; headers $(echo "$headers" | tr '\n' ' ')"
    note "User-Agent $agents, Accept-Language $languages"
else
    fail "request audit" "disk image requests $dmg_requests, methods $methods, unexpected headers '$unexpected', agents $agents, languages $languages"
fi

# --- fetch-model --------------------------------------------------------------
# Stand-in models from a testing catalog, served under /hf/ as Hugging Face
# would (resolve/<revision>/<file>, ranges answered with 206). Run from the
# build with no update source, signed for development: fetch-model must work
# in any build.
MODELS="$WORK/Models"
CATALOG="$WORK/catalog.json"
NOSOURCE="$WORK/nosource/$APP_NAME.app"
REV="0123456789abcdef0123456789abcdef01234567"
HF="$SERVE/hf/example/test-model/resolve/$REV"
mkdir -p "$HF"
head -c 3145728 /dev/urandom > "$HF/test-weights.gguf"   # 3 MiB
head -c 307200 /dev/urandom > "$HF/test-draft.gguf"      # 300 KiB
head -c 65536 /dev/urandom > "$HF/test-bad.gguf"
head -c 65536 /dev/urandom > "$HF/test-moved.gguf"
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
size() { stat -f %z "$1"; }
WEIGHTS_SHA="$(sha "$HF/test-weights.gguf")"
DRAFT_SHA="$(sha "$HF/test-draft.gguf")"
TOTAL=$((3145728 + 307200))
cat > "$CATALOG" <<JSON
[{"name": "test-model", "repository": "example/test-model", "revision": "$REV",
  "files": [{"name": "test-weights.gguf", "size": 3145728, "sha256": "$WEIGHTS_SHA"},
            {"name": "test-draft.gguf", "size": 307200, "sha256": "$DRAFT_SHA"}]},
 {"name": "test-bad", "repository": "example/test-model", "revision": "$REV",
  "files": [{"name": "test-bad.gguf", "size": 65536, "sha256": "$(sha "$HF/test-weights.gguf")"}]},
 {"name": "test-moved", "repository": "example/test-model", "revision": "$REV",
  "files": [{"name": "test-moved.gguf", "size": 65536, "sha256": "$(sha "$HF/test-moved.gguf")"}]}]
JSON
model_env() {
    echo JOT_UPDATER_TEST_SERVER="http://127.0.0.1:$PORT" JOT_UPDATER_TEST_UPDATES_DIR="$UPDATES" \
        JOT_UPDATER_TEST_MODELS_DIR="$MODELS" JOT_UPDATER_TEST_MODEL_CATALOG="$CATALOG" \
        ${FREE_BYTES:+JOT_UPDATER_TEST_FREE_BYTES=$FREE_BYTES}
}
# fetch <arguments...>: runs `fetch-model` in the build with no update source.
fetch() {
    OUT="$(env $(model_env) "$NOSOURCE/Contents/Helpers/JotUpdater" fetch-model "$@" 2>&1)"
    CODE=$?
}
mstatus() { plutil -extract "$1" raw -o - "$MODELS/status.json" 2>/dev/null; }
model_requests_since() { since "$1" | grep -c '"/hf/' || true; }
installed_ok() { # every test-model file in place with its SHA-256, no partial files
    [[ "$(sha "$MODELS/test-model/test-weights.gguf" 2>/dev/null)" == "$WEIGHTS_SHA" \
        && "$(sha "$MODELS/test-model/test-draft.gguf" 2>/dev/null)" == "$DRAFT_SHA" \
        && -z "$(find "$MODELS" -name '*.part')" ]]
}
MODEL_LOG_START="$(requests)"

# Q. Usage: a name is required and must be a plain name.
codes=""
for args in "" "../test-model" "test-model extra"; do
    # shellcheck disable=SC2086
    fetch $args
    codes+="$CODE "
done
if [[ "$codes" == "64 64 64 " && ! -e "$MODELS" ]]; then
    pass "fetch-model usage errors exit 64 and touch nothing"
else
    fail "fetch-model usage" "exit codes $codes"
fi

# R. An unknown model.
m="$(requests)"
fetch no-such-model
if [[ "$CODE" -eq 1 && "$(mstatus state)" == "failed" && "$(mstatus reason)" == "unknown-model" \
      && "$(mstatus model)" == "no-such-model" && "$(model_requests_since "$m")" == 0 ]]; then
    pass "unknown model: failed, unknown-model, nothing requested"
else
    fail "unknown model" "exit $CODE, status $(cat "$MODELS/status.json" 2>/dev/null), output: $OUT"
fi

# S. Not enough free space: needs the bytes to download plus 2 GB; downloads nothing.
m="$(requests)"
FREE_BYTES=$((2000000000 + TOTAL - 1)) fetch test-model
if [[ "$CODE" -eq 1 && "$(mstatus state)" == "failed" && "$(mstatus reason)" == "not-enough-space" \
      && "$(mstatus bytesNeeded)" == "$((2000000000 + TOTAL))" && "$(model_requests_since "$m")" == 0 \
      && -z "$(find "$MODELS/test-model" -type f 2>/dev/null)" ]]; then
    pass "not enough space: failed, not-enough-space, bytesNeeded $(mstatus bytesNeeded), nothing downloaded"
else
    fail "not enough space" "exit $CODE, status $(cat "$MODELS/status.json" 2>/dev/null), output: $OUT"
fi

# T. The connection drops part way: failed (network), the partial file stays.
echo 1048576 > "$HF/test-weights.gguf.truncate"
fetch test-model
rm -f "$HF/test-weights.gguf.truncate"
part="$MODELS/test-model/test-weights.gguf.part"
if [[ "$CODE" -eq 1 && "$(mstatus state)" == "failed" && "$(mstatus reason)" == "network" \
      && "$(size "$part" 2>/dev/null)" == 1048576 && ! -e "$MODELS/test-model/test-weights.gguf" ]]; then
    pass "dropped connection: failed (network), 1048576 bytes kept in the .part file"
    note "helper: $(echo "$OUT" | tail -1)"
else
    fail "dropped connection" "exit $CODE, part $(size "$part" 2>/dev/null), status $(cat "$MODELS/status.json" 2>/dev/null), output: $OUT"
fi

# U. The next fetch resumes with a range request, verifies and installs both files.
m="$(requests)"
fetch test-model
if [[ "$CODE" -eq 0 && "$(mstatus state)" == "ready" && "$(mstatus bytesDone)" == "$TOTAL" && "$(mstatus bytesTotal)" == "$TOTAL" ]] \
    && installed_ok && since "$m" | grep 'test-weights.gguf"' | grep -q '"Range", "bytes=1048576-"' \
    && ! since "$m" | grep 'test-draft.gguf"' | grep -q '"Range"'; then
    pass "resumed at byte 1048576 with Range, both files verified and in place, ready"
else
    fail "resume" "exit $CODE, status $(cat "$MODELS/status.json" 2>/dev/null), output: $OUT"
fi

# V. Already installed: nothing is requested.
m="$(requests)"
fetch test-model
if [[ "$CODE" -eq 0 && "$(mstatus state)" == "ready" && "$(model_requests_since "$m")" == 0 ]] && installed_ok; then
    pass "already installed: ready, nothing requested"
else
    fail "already installed" "exit $CODE, output: $OUT"
fi

# W. A file that does not match its SHA-256 is deleted, never installed.
fetch test-bad
if [[ "$CODE" -eq 1 && "$(mstatus state)" == "failed" && "$(mstatus reason)" == "checksum" \
      && -z "$(find "$MODELS/test-bad" -type f 2>/dev/null)" ]]; then
    pass "checksum mismatch: failed (checksum), nothing left on disk"
    note "helper: $(echo "$OUT" | tail -1)"
else
    fail "checksum mismatch" "exit $CODE, status $(cat "$MODELS/status.json" 2>/dev/null), files $(find "$MODELS/test-bad" -type f), output: $OUT"
fi

# X. A half-written .part, and a server that ignores the range: restart from zero.
rm -f "$MODELS/test-model/test-weights.gguf"
head -c 1500000 "$HF/test-weights.gguf" > "$MODELS/test-model/test-weights.gguf.part"
touch "$HF/test-weights.gguf.norange"
m="$(requests)"
fetch test-model
rm -f "$HF/test-weights.gguf.norange"
if [[ "$CODE" -eq 0 && "$(mstatus state)" == "ready" ]] && installed_ok \
    && since "$m" | grep -q '"Range", "bytes=1500000-"'; then
    pass "server ignored the range (200): the file restarted from zero and verified"
else
    fail "range ignored" "exit $CODE, status $(cat "$MODELS/status.json" 2>/dev/null), output: $OUT"
fi

# Y. Cancel with SIGTERM: exit 0, cancelled, the .part kept; a second fetch
# meanwhile is refused as busy and leaves the status alone; then a resume.
rm -f "$MODELS/test-model/test-weights.gguf"
echo 0.1 > "$HF/test-weights.gguf.slow"
env $(model_env) "$NOSOURCE/Contents/Helpers/JotUpdater" fetch-model test-model > "$WORK/fetch-bg.out" 2>&1 &
BG=$!
for _ in $(seq 100); do
    [[ "$(mstatus state)" == "downloading" && "$(mstatus bytesDone)" -gt 307200 ]] 2>/dev/null && break
    sleep 0.1
done
fetch test-model
busy_code=$CODE busy_out="$OUT" busy_state="$(mstatus state)"
kill -TERM "$BG"
wait "$BG"
bg_code=$?
rm -f "$HF/test-weights.gguf.slow"
kept="$(size "$MODELS/test-model/test-weights.gguf.part" 2>/dev/null || echo 0)"
if [[ "$busy_code" -eq 1 && "$busy_out" == *"already running"* && "$busy_state" == "downloading" ]]; then
    pass "a second fetch while one runs is refused (exit 1) and leaves the status to the running one"
else
    fail "busy" "exit $busy_code, state $busy_state, output: $busy_out"
fi
if [[ "$bg_code" -eq 0 && "$(mstatus state)" == "cancelled" && "$kept" -gt 0 && "$kept" -lt 3145728 ]]; then
    pass "SIGTERM: exit 0, cancelled, $kept bytes kept in the .part file"
else
    fail "cancel" "exit $bg_code, state $(mstatus state), part $kept, output: $(cat "$WORK/fetch-bg.out")"
fi
m="$(requests)"
fetch test-model
if [[ "$CODE" -eq 0 && "$(mstatus state)" == "ready" ]] && installed_ok \
    && since "$m" | grep -q "\"Range\", \"bytes=$kept-\""; then
    pass "after a cancel, the next fetch resumes at byte $kept and finishes"
else
    fail "resume after cancel" "exit $CODE, status $(cat "$MODELS/status.json" 2>/dev/null), output: $OUT"
fi

# Z. A redirect to a host off the model allowlist is refused.
echo "http://localhost:$PORT/elsewhere.gguf" > "$HF/test-moved.gguf.redirect"
fetch test-moved
if [[ "$CODE" -eq 1 && "$(mstatus state)" == "failed" && "$(mstatus reason)" == "server" \
      && "$OUT" == *"Refusing a redirect to localhost"* && ! -e "$MODELS/test-moved/test-moved.gguf" ]]; then
    pass "model redirect to a host outside the allowlist is refused (server)"
else
    fail "model redirect" "exit $CODE, status $(cat "$MODELS/status.json" 2>/dev/null), output: $OUT"
fi

# What fetch-model sent: GET only, only these headers, Range only to resume,
# the User-Agent of the build it ran from, paths only resolve/<revision>/<file>.
model_log="$WORK/model-requests.log"
since "$MODEL_LOG_START" | grep '"/hf/' > "$model_log"
allowed_model='^(Host|User-Agent|Accept|Accept-Language|Accept-Encoding|Cache-Control|Connection|Priority|Range)$'
m_methods="$(python3 -I -c 'import json,sys; print(sorted({json.loads(l)["method"] for l in open(sys.argv[1])}))' "$model_log")"
m_headers="$(python3 -I -c 'import json,sys; print("\n".join(sorted({k for l in open(sys.argv[1]) for k,v in json.loads(l)["headers"]})))' "$model_log")"
m_agents="$(python3 -I -c 'import json,sys; print(sorted({v for l in open(sys.argv[1]) for k,v in json.loads(l)["headers"] if k.lower()=="user-agent"}))' "$model_log")"
m_paths="$(python3 -I -c 'import json,sys; print("\n".join(json.loads(l)["path"] for l in open(sys.argv[1])))' "$model_log" \
    | grep -vcE "^/hf/example/test-model/resolve/$REV/test-(weights|draft|bad|moved)\.gguf$" || true)"
m_unexpected="$(echo "$m_headers" | grep -vE "$allowed_model" || true)"
if [[ -s "$model_log" && "$m_methods" == "['GET']" && -z "$m_unexpected" && "$m_agents" == "['$APP_NAME-Updater/1.0.0']" \
      && "$m_paths" == 0 ]]; then
    pass "model requests: GET only, resolve/<revision>/<file> paths only; headers $(echo "$m_headers" | tr '\n' ' ')"
else
    fail "model request audit" "methods $m_methods, unexpected headers '$m_unexpected', agents $m_agents, other paths $m_paths"
fi

echo
if [[ $FAILED -eq 0 ]]; then
    echo "updater-test: all cases passed ($RESULTS)"
else
    echo "updater-test: $FAILED case(s) failed ($RESULTS)"
fi
exit "$FAILED"
