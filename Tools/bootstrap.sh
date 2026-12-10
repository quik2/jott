#!/bin/bash
# Fetches what Jott needs to build and is too large or not ours to keep in git:
#   vendor/whisper.cpp   the speech engine source, pinned to one commit
#   vendor/llama.cpp     the engine for the optional Polish step, pinned to one
#                        commit; its ggml is the one ggml both engines use
#   models/              the Whisper and Silero VAD model files
#
#   Tools/bootstrap.sh            (run by `make setup`)
#
# Safe to re-run: anything already present and correct is left alone. Every
# model is checked against the SHA-256 written below, so a partial or altered
# download never reaches the app. Uses only curl, shasum and git.
set -euo pipefail

WHISPER_REPO="https://github.com/ggml-org/whisper.cpp.git"
WHISPER_TAG="v1.9.2"
WHISPER_COMMIT="306c88f4d1286aec1bf96e544632897886af5501"

# llama.cpp has no release tags of the kind whisper.cpp has, so it is pinned by
# commit alone (master, 2026-12-07): the first with Gemma 4's MTP draft head
# in llama.cpp itself. whisper.cpp v1.9.2 builds and transcribes identically
# against this commit's ggml (docs/DESIGN.md, "One ggml").
LLAMA_REPO="https://github.com/ggml-org/llama.cpp.git"
LLAMA_COMMIT="8b8662c3707ca0b23bfb8ff69096d34e089e8b3d"

# Official sources, the same ones whisper.cpp's own models/download-ggml-model.sh
# and models/download-vad-model.sh use.
WHISPER_MODEL="ggml-large-v3-turbo-q8_0.bin"
WHISPER_MODEL_URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$WHISPER_MODEL"
WHISPER_MODEL_SHA256="317eb69c11673c9de1e1f0d459b253999804ec71ac4c23c17ecf5fbe24e259a1"
WHISPER_MODEL_SIZE="874 MB"

VAD_MODEL="ggml-silero-v5.1.2.bin"
VAD_MODEL_URL="https://huggingface.co/ggml-org/whisper-vad/resolve/main/$VAD_MODEL"
VAD_MODEL_SHA256="29940d98d42b91fbd05ce489f3ecf7c72f0a42f027e4875919a28fb4c04ea2cf"
VAD_MODEL_SIZE="1 MB"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR_DIR="$ROOT/vendor/whisper.cpp"
LLAMA_DIR="$ROOT/vendor/llama.cpp"
MODELS_DIR="$ROOT/models"

fail() { printf 'setup: %s\n' "$*" >&2; exit 1; }
say() { printf '==> %s\n' "$*"; }

command -v git >/dev/null 2>&1 || fail "git is missing. Install Xcode or its command line tools: xcode-select --install"
command -v cmake >/dev/null 2>&1 || [ -x /opt/homebrew/bin/cmake ] || [ -x /usr/local/bin/cmake ] \
    || fail "cmake is missing. Install it with: brew install cmake"

# --- whisper.cpp --------------------------------------------------------------
if [ -e "$VENDOR_DIR" ]; then
    head="$(git -C "$VENDOR_DIR" rev-parse HEAD 2>/dev/null || true)"
    [ "$head" = "$WHISPER_COMMIT" ] || fail "vendor/whisper.cpp is not at commit $WHISPER_COMMIT ($WHISPER_TAG). Delete it and run make setup again."
    say "whisper.cpp $WHISPER_TAG already present"
else
    say "Cloning whisper.cpp $WHISPER_TAG"
    mkdir -p "$ROOT/vendor"
    tmp="$ROOT/vendor/.whisper.cpp.partial"
    rm -rf "$tmp"
    git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$WHISPER_TAG" "$WHISPER_REPO" "$tmp" \
        || { rm -rf "$tmp"; fail "could not clone $WHISPER_REPO. Check your network connection and try again."; }
    head="$(git -C "$tmp" rev-parse HEAD)"
    if [ "$head" != "$WHISPER_COMMIT" ]; then
        rm -rf "$tmp"
        fail "tag $WHISPER_TAG points at $head, expected $WHISPER_COMMIT. Refusing to build from it."
    fi
    mv "$tmp" "$VENDOR_DIR"
fi

# --- llama.cpp ----------------------------------------------------------------
if [ -e "$LLAMA_DIR" ]; then
    head="$(git -C "$LLAMA_DIR" rev-parse HEAD 2>/dev/null || true)"
    [ "$head" = "$LLAMA_COMMIT" ] || fail "vendor/llama.cpp is not at commit $LLAMA_COMMIT. Delete it and run make setup again."
    say "llama.cpp ${LLAMA_COMMIT:0:7} already present"
else
    say "Fetching llama.cpp ${LLAMA_COMMIT:0:7}"
    mkdir -p "$ROOT/vendor"
    tmp="$ROOT/vendor/.llama.cpp.partial"
    rm -rf "$tmp"
    { git init --quiet "$tmp" \
        && git -C "$tmp" fetch --quiet --depth 1 "$LLAMA_REPO" "$LLAMA_COMMIT" \
        && git -C "$tmp" -c advice.detachedHead=false checkout --quiet FETCH_HEAD; } \
        || { rm -rf "$tmp"; fail "could not fetch $LLAMA_REPO at $LLAMA_COMMIT. Check your network connection and try again."; }
    head="$(git -C "$tmp" rev-parse HEAD)"
    if [ "$head" != "$LLAMA_COMMIT" ]; then
        rm -rf "$tmp"
        fail "llama.cpp checked out $head, expected $LLAMA_COMMIT. Refusing to build from it."
    fi
    mv "$tmp" "$LLAMA_DIR"
fi

# --- models -------------------------------------------------------------------
sha256_of() { shasum -a 256 "$1" | awk '{print $1}'; }

fetch_model() {
    local name="$1" url="$2" sum="$3" size="$4"
    local dest="$MODELS_DIR/$name"
    mkdir -p "$MODELS_DIR"
    if [ -e "$dest" ]; then
        say "Checking $name"
        [ "$(sha256_of "$dest")" = "$sum" ] \
            || fail "models/$name is there but its SHA-256 does not match. Delete it and run make setup again."
        echo "    ok"
        return
    fi
    say "Downloading $name ($size)"
    local part="$dest.part"
    # -C - resumes an interrupted download.
    curl --fail --location --retry 3 --progress-bar -C - -o "$part" "$url" \
        || fail "could not download $url. Check your network connection and run make setup again (it resumes)."
    if [ "$(sha256_of "$part")" != "$sum" ]; then
        rm -f "$part"
        fail "the downloaded $name does not match its SHA-256 ($sum). It was deleted; run make setup again."
    fi
    mv "$part" "$dest"
    echo "    ok"
}

fetch_model "$VAD_MODEL" "$VAD_MODEL_URL" "$VAD_MODEL_SHA256" "$VAD_MODEL_SIZE"
fetch_model "$WHISPER_MODEL" "$WHISPER_MODEL_URL" "$WHISPER_MODEL_SHA256" "$WHISPER_MODEL_SIZE"

say "Setup done. Run make to build build/Jott.app."
