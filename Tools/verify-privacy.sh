#!/bin/bash
# Checks the split between the app and its update helper (docs/DESIGN.md,
# "Privacy invariants" and "Updates"):
#
#   - the app's executable imports no networking: no URLSession or
#     NSURLConnection, no CFNetwork HTTP or socket calls, no Network.framework,
#     no BSD sockets or name lookups, no WebKit; and links none of those
#     frameworks;
#   - the app's executable names no model host (`strings` finds no
#     huggingface.co, hf.co or xethub; llama.cpp's GGUF key names such as
#     "general.source.huggingface.repository" are not hosts and do not
#     match): only the helper downloads Polish's model,
#     from the hosts in Updater/Core/PolishModelSources.swift, which the app
#     does not compile;
#   - the helper (Contents/Helpers/JotUpdater, and any standalone helper
#     binary given) links only Foundation, CoreFoundation, CFNetwork, Security,
#     libSystem and the Swift runtime, and imports no audio capture,
#     Accessibility, clipboard, Core Data or event code;
#   - the bundle holds no other executable code.
#
#   Tools/verify-privacy.sh <App.app> [<helper binary>...]
#
# A missing app is skipped (nothing built yet), not a failure. `make check`
# runs this through `make verify-privacy`.
set -euo pipefail

[[ $# -ge 1 ]] || { echo "Usage: Tools/verify-privacy.sh <App.app> [<helper binary>...]" >&2; exit 64; }
APP="$1"
shift
HELPER_NAME="JotUpdater"
failures=0

fail() { echo "verify-privacy: FAIL: $*" >&2; failures=$((failures + 1)); }

# Imported symbols that mean networking, as extended regular expressions
# matched against `nm -u` output (one symbol per line).
APP_FORBIDDEN_SYMBOLS='URLSession|NSURLConnection|NSURLDownload|^_CF(HTTP|Network|Socket|Host|URLConnection|StreamCreatePairWith|ReadStreamCreateForHTTP)|^_nw_|7Network|NWConnection|NWListener|NWEndpoint|NWPathMonitor|NWBrowser|WKWebView|^_(socket|connect|bind|listen|accept|getaddrinfo|getnameinfo|gethostbyname|gethostbyname2|sendto|recvfrom|sendmsg|recvmsg)$'
APP_FORBIDDEN_LIBRARIES='/(CFNetwork|Network|WebKit)\.framework/'
# Model host names, matched case-insensitively against `strings` output.
APP_FORBIDDEN_STRINGS='huggingface\.co|(^|[^a-z0-9.-])hf\.co([^a-z0-9.-]|$)|[a-z0-9-]+\.hf\.co|xethub'

# What the helper must never contain: capture, Accessibility, the clipboard,
# Core Data (history), synthetic events, HID.
HELPER_FORBIDDEN_SYMBOLS='AVAudio|AVCapture|AudioUnit|AudioQueue|AudioObject|AudioDevice|AudioComponent|^_AX|NSPasteboard|NSPersistent|NSManagedObject|PipelineHistory|CGEvent|IOHID|NSWorkspace'
HELPER_ALLOWED_LIBRARIES='^[[:space:]]+(/System/Library/Frameworks/(Foundation|CoreFoundation|CFNetwork|Security)\.framework/|/usr/lib/libSystem\.B\.dylib|/usr/lib/libobjc\.A\.dylib|/usr/lib/swift/libswift[A-Za-z0-9_]+\.dylib)'

check_app_binary() {
    local binary="$1" found
    found="$(nm -u "$binary" | grep -E "$APP_FORBIDDEN_SYMBOLS" || true)"
    [[ -z "$found" ]] || fail "the app imports networking symbols:"$'\n'"$found"
    found="$(otool -L "$binary" | tail -n +2 | grep -E "$APP_FORBIDDEN_LIBRARIES" || true)"
    [[ -z "$found" ]] || fail "the app links a networking framework:"$'\n'"$found"
    found="$(strings -a "$binary" | grep -Ei "$APP_FORBIDDEN_STRINGS" || true)"
    [[ -z "$found" ]] || fail "the app names a model host (only the helper may):"$'\n'"$found"
}

check_helper_binary() {
    local binary="$1" found
    found="$(nm -u "$binary" | grep -E "$HELPER_FORBIDDEN_SYMBOLS" || true)"
    [[ -z "$found" ]] || fail "the helper $binary imports capture, Accessibility, clipboard or history symbols:"$'\n'"$found"
    found="$(otool -L "$binary" | tail -n +2 | grep -vE "$HELPER_ALLOWED_LIBRARIES" || true)"
    [[ -z "$found" ]] || fail "the helper $binary links a library outside its allowlist:"$'\n'"$found"
}

checked=()
if [[ -d "$APP" ]]; then
    executable="$(plutil -extract CFBundleExecutable raw "$APP/Contents/Info.plist")"
    main="$APP/Contents/MacOS/$executable"
    helper="$APP/Contents/Helpers/$HELPER_NAME"
    check_app_binary "$main"
    checked+=("$main")
    if [[ -f "$helper" ]]; then
        check_helper_binary "$helper"
        checked+=("$helper")
    else
        echo "verify-privacy: note: $APP has no Contents/Helpers/$HELPER_NAME (built before the update helper existed)."
    fi
    # No other executable code anywhere in the bundle.
    while IFS= read -r -d '' file; do
        [[ "$file" == "$main" || "$file" == "$helper" ]] && continue
        if file -b "$file" | grep -q 'Mach-O'; then fail "unexpected executable code in the bundle: $file"; fi
    done < <(find "$APP/Contents" -type f -perm +111 -print0)
else
    echo "verify-privacy: no app at $APP; app checks skipped (run make first)."
fi

for binary in "$@"; do
    if [[ -f "$binary" ]]; then
        check_helper_binary "$binary"
        checked+=("$binary")
    fi
done

if [[ $failures -gt 0 ]]; then
    exit 1
fi
for item in "${checked[@]+"${checked[@]}"}"; do echo "verify-privacy: ok: ${item#"$PWD/"}"; done
