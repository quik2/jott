# Jott: display name and bundle ID. Change BUNDLE_ID here
# (one line) or pass BUNDLE_ID=com.example.jot on the command line. The
# Application Support folder and settings follow these values, so a build with
# another bundle ID never shares storage with an installed copy.
#
#   make setup   fetch whisper.cpp and the models (once, needs the network)
#   make         build build/Jott.app (builds whisper.cpp the first time)
#   make check   type-check, run the tests, validate plists and scripts
#   make run     build and open the app
APP_NAME ?= Jott
BUNDLE_ID ?= app.jot.Jot
BUILD_DIR = build
APP_BUNDLE = $(BUILD_DIR)/$(APP_NAME).app
# Signed with this Mac's first Apple Development identity when it has one:
# then the designated requirement is the bundle ID and the certificate, the
# same on every build, so Accessibility and Microphone grants survive
# rebuilds. Ad hoc (a hash of this very binary, new every build) only when
# there is no such identity. Tools/package.sh passes the Developer ID one.
DEV_IDENTITY := $(shell security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/{print $$2; exit}')
CODESIGN_IDENTITY ?= $(if $(DEV_IDENTITY),$(DEV_IDENTITY),-)
CONTENTS = $(APP_BUNDLE)/Contents
MACOS_DIR = $(CONTENTS)/MacOS
empty :=
space := $(empty) $(empty)
APP_EXECUTABLE = $(MACOS_DIR)/$(APP_NAME)
APP_EXECUTABLE_TARGET := $(subst $(space),\ ,$(APP_EXECUTABLE))

# The main window and first-run setup (JotUI/) are compiled in, except its
# standalone preview entry point and mock data (JotUI/Preview, JotUI/Mock).
JOTUI_DIRS = JotUI/Theme JotUI/Components JotUI/Model JotUI/Main JotUI/Settings JotUI/Setup JotUI/Windows JotUI/Island
SOURCES = $(shell find Sources $(JOTUI_DIRS) -name '*.swift' -type f | LC_ALL=C sort)
JOTUI_ART = $(shell find JotUI/Art -name '*.png' -type f | LC_ALL=C sort)
# Menu bar template images (idle and recording, @1x/@2x/@3x) from Branding/.
MENUBAR_IMAGES = $(shell find Branding/out/menubar -name '*.png' -type f | LC_ALL=C sort)
ICON_ICNS = Branding/out/AppIcon.icns
# Release builds pass SWIFT_OPT_FLAGS="-O -wmo -g" (Tools/package.sh); the
# default debug build stays unoptimized. With -g the dSYM is moved out of the
# bundle to build/$(APP_NAME).app.dSYM before signing.
SWIFT_OPT_FLAGS ?=
# Extra compile conditions; `make acceptance-app` passes -D JOT_ACCEPTANCE.
# A normal build passes none, so it contains no acceptance code at all.
SWIFT_DEFINES ?=
# Keep the build machine's folder out of the binary (#file strings and debug info).
SWIFT_PATH_FLAGS = -file-prefix-map $(CURDIR)=.
# Machine-specific settings (signing identity, ACCEPTANCE_QUIT_APPS); not committed.
-include local.mk
FONT_FILES = $(shell find Resources/Fonts -type f \( -name '*.ttf' -o -name '*.txt' \) | LC_ALL=C sort)
TEST_RUNNER = $(BUILD_DIR)/JotTests
TEST_PRODUCTION_SOURCES = \
	Sources/Accent/JotAccent.swift \
	Sources/AppDataMigration.swift \
	Sources/AppName.swift \
	Sources/AutomaticMicrophone.swift \
	Sources/Cleanup/AppKindTable.swift \
	Sources/Cleanup/Replacements.swift \
	Sources/Cleanup/RuleCleanup.swift \
	Sources/Cleanup/SpokenEmoji.swift \
	Sources/Cleanup/StyleRules.swift \
	Sources/Cleanup/StyleStep.swift \
	Sources/FlowPill/FlowPillCore.swift \
	Sources/Polish/GPUGate.swift \
	Sources/Polish/PolishDrafting.swift \
	Sources/Polish/PolishGuard.swift \
	Sources/Polish/PolishLists.swift \
	Sources/Polish/PolishPrompt.swift \
	Sources/Polish/PolishAnswer.swift \
	Sources/Polish/PolishPastWriting.swift \
	Sources/Polish/PolishProfiles.swift \
	Sources/Polish/PolishSettings.swift \
	Sources/Polish/PolishStep.swift \
	Sources/Polish/PolishText.swift \
	Sources/PersonalStyle/AttributedBodyDecoder.swift \
	Sources/PersonalStyle/MessagesDatabase.swift \
	Sources/PersonalStyle/PersonalStyle.swift \
	Sources/PersonalStyle/PersonalStyleAccessSetup.swift \
	Sources/PersonalStyle/PersonalStyleExamples.swift \
	Sources/PersonalStyle/PersonalStyleFingerprinting.swift \
	Sources/PersonalStyle/PersonalStyleLearner.swift \
	Sources/PersonalStyle/PersonalStylePrivacy.swift \
	Sources/PersonalStyle/PersonalStyleStore.swift \
	Sources/PersonalStyle/PersonalStyleSwitches.swift \
	Sources/PersonalStyle/SentMessageFilter.swift \
	Sources/HistoryRetention.swift \
	Sources/JotBridge/JotBridgeCore.swift \
	Sources/PipelineHistoryItem.swift \
	Sources/RecordingCaptureTiming.swift \
	Sources/ScreenContext/ScreenContext.swift \
	Sources/Transcription/CancelledDictation.swift \
	Sources/Transcription/ClipboardPlan.swift \
	Sources/Transcription/DeliveryQueue.swift \
	Sources/Transcription/DictationTimings.swift \
	Sources/Transcription/PasteText.swift \
	Sources/Transcription/SpeechTime.swift \
	Sources/Transcription/WhisperSettings.swift \
	Sources/ShortcutCore/DictationShortcutSessionController.swift \
	Sources/ShortcutCore/HoldTapHint.swift \
	Sources/ShortcutCore/ShortcutMatcher.swift \
	Sources/ShortcutCore/ShortcutModels.swift \
	JotUI/Island/IslandGeometry.swift \
	JotUI/Island/IslandInstruction.swift \
	JotUI/Island/IslandSearch.swift \
	JotUI/Island/IslandTickClock.swift \
	JotUI/Model/JotInsights.swift \
	JotUI/Model/JotModels.swift \
	JotUI/Model/JotPolish.swift
TEST_SOURCES = $(shell find Tests -name '*.swift' -type f | LC_ALL=C sort)
SHELL_SCRIPTS = $(shell find Tools JotUI Branding -name '*.sh' -type f -not -path '*/build/*' | LC_ALL=C sort)
RESOURCES = $(CONTENTS)/Resources
# whisper.cpp is built for arm64 only, so the app is too.
ARCH ?= arm64
# The app needs macOS 26 (the main window is Liquid Glass throughout);
# LSMinimumSystemVersion in Info.plist says the same. whisper.cpp's static
# libraries are still built for 13.0, which links fine into a 26.0 app.
MACOS_MIN = 26.0
WHISPER_MACOS_MIN = 13.0
SDK_PATH := $(shell xcrun --show-sdk-path)

# --- The engines: whisper.cpp (speech) and llama.cpp (Polish) ----------------
# The only third-party code. `make setup` (Tools/bootstrap.sh) clones both at
# pinned commits into vendor/. They are built together (Tools/Engines) as
# static libraries against ONE ggml, llama.cpp's: Metal with the shader
# library embedded, Accelerate BLAS, no dynamically loaded backends, no
# OpenMP, nothing that uses the network. So the app depends on nothing
# outside its bundle and the system, and holds a single copy of ggml
# (`make verify-engines`). WHISPER_SRC and LLAMA_SRC may be overridden with
# other checkouts of the same commits.
WHISPER_SRC ?= vendor/whisper.cpp
WHISPER_DIR := $(abspath $(WHISPER_SRC))
LLAMA_SRC ?= vendor/llama.cpp
LLAMA_DIR := $(abspath $(LLAMA_SRC))
ENGINES_BUILD ?= $(abspath vendor/build-engines)
CMAKE ?= $(firstword $(shell command -v cmake 2>/dev/null) $(wildcard /opt/homebrew/bin/cmake /usr/local/bin/cmake))
GGML_LIBS = \
	$(ENGINES_BUILD)/ggml/src/libggml.a \
	$(ENGINES_BUILD)/ggml/src/libggml-base.a \
	$(ENGINES_BUILD)/ggml/src/libggml-cpu.a \
	$(ENGINES_BUILD)/ggml/src/ggml-metal/libggml-metal.a \
	$(ENGINES_BUILD)/ggml/src/ggml-blas/libggml-blas.a
WHISPER_LIB = $(ENGINES_BUILD)/whisper/src/libwhisper.a
LLAMA_LIB = $(ENGINES_BUILD)/llama/src/libllama.a
ENGINE_LIBS = $(WHISPER_LIB) $(LLAMA_LIB) $(GGML_LIBS)
ENGINES_STAMP = $(ENGINES_BUILD)/.jot-built
# Keep the build machine's folders out of the engines' __FILE__ strings
# (both the paths as given and, if vendor/ is a link, what they resolve to).
ENGINES_PATH_FLAGS = -ffile-prefix-map=$(WHISPER_DIR)=whisper.cpp -ffile-prefix-map=$(realpath $(WHISPER_DIR))=whisper.cpp \
	-ffile-prefix-map=$(LLAMA_DIR)=llama.cpp -ffile-prefix-map=$(realpath $(LLAMA_DIR))=llama.cpp
ENGINES_CMAKE_FLAGS = \
	-DJOT_WHISPER_DIR=$(WHISPER_DIR) \
	-DJOT_LLAMA_DIR=$(LLAMA_DIR) \
	-DCMAKE_BUILD_TYPE=Release \
	-DBUILD_SHARED_LIBS=OFF \
	-DGGML_BACKEND_DL=OFF \
	-DGGML_METAL=ON \
	-DGGML_METAL_EMBED_LIBRARY=ON \
	-DGGML_ACCELERATE=ON \
	-DGGML_BLAS=ON \
	-DGGML_BLAS_VENDOR=Apple \
	-DGGML_OPENMP=OFF \
	-DGGML_NATIVE=OFF \
	-DGGML_CCACHE=OFF \
	-DWHISPER_BUILD_EXAMPLES=OFF \
	-DWHISPER_BUILD_TESTS=OFF \
	-DWHISPER_BUILD_SERVER=OFF \
	-DWHISPER_CURL=OFF \
	-DWHISPER_SDL2=OFF \
	-DLLAMA_BUILD_COMMON=OFF \
	-DLLAMA_BUILD_TESTS=OFF \
	-DLLAMA_BUILD_EXAMPLES=OFF \
	-DLLAMA_BUILD_TOOLS=OFF \
	-DLLAMA_BUILD_SERVER=OFF \
	-DLLAMA_CURL=OFF \
	-DLLAMA_OPENSSL=OFF \
	-DCMAKE_OSX_ARCHITECTURES=arm64 \
	-DCMAKE_OSX_DEPLOYMENT_TARGET=$(WHISPER_MACOS_MIN) \
	"-DCMAKE_C_FLAGS=$(ENGINES_PATH_FLAGS)" \
	"-DCMAKE_CXX_FLAGS=$(ENGINES_PATH_FLAGS)"
# Swift sees the C APIs through a generated module map: modules CWhisper and
# CLlama, over the same ggml headers.
CWHISPER_DIR = $(CURDIR)/$(BUILD_DIR)/CWhisper
CWHISPER_MODULEMAP = $(CWHISPER_DIR)/module.modulemap
WHISPER_SWIFT_FLAGS = -I $(CWHISPER_DIR) -Xcc -I$(WHISPER_DIR)/include -Xcc -I$(LLAMA_DIR)/include -Xcc -I$(LLAMA_DIR)/ggml/include
WHISPER_LINK_FLAGS = $(ENGINE_LIBS) -lc++ \
	-framework Accelerate -framework Foundation -framework Metal -framework MetalKit

# Models bundled into Contents/Resources/Models, fetched by `make setup`.
# WHISPER_MODEL is the one line to change to ship a different Whisper file
# (Tools/bootstrap.sh only knows the default ones).
MODELS_DIR ?= models
WHISPER_MODEL ?= ggml-large-v3-turbo-q8_0.bin
VAD_MODEL ?= ggml-silero-v5.1.2.bin
MODEL_FILES = $(abspath $(MODELS_DIR)/$(WHISPER_MODEL) $(MODELS_DIR)/$(VAD_MODEL))

.PHONY: all check clean run setup need-setup test typecheck validate engines engines-clean whisper whisper-clean verify-engines transcribe-test transcribe-test-build

all: $(APP_EXECUTABLE_TARGET)

# Fetches whisper.cpp into vendor/ and the models into models/, checking each
# model's SHA-256. Safe to re-run.
setup:
	@Tools/bootstrap.sh

need-setup:
	@test -f "$(WHISPER_DIR)/include/whisper.h" || { echo "whisper.cpp is not at $(WHISPER_SRC). Run: make setup"; exit 1; }
	@test -f "$(LLAMA_DIR)/include/llama.h" || { echo "llama.cpp is not at $(LLAMA_SRC). Run: make setup"; exit 1; }

# `make engines` builds only the static libraries (a few minutes the first
# time). A plain `make` does this by itself. `make whisper` is the old name.
engines: $(ENGINES_STAMP)
whisper: engines

# One stamp stands for all the libraries (macOS make has no grouped targets).
$(ENGINES_STAMP): | need-setup
$(ENGINES_STAMP): Makefile Tools/Engines/CMakeLists.txt
	@test -n "$(CMAKE)" || { echo "cmake is missing. Install it with: brew install cmake"; exit 1; }
	"$(CMAKE)" -S Tools/Engines -B "$(ENGINES_BUILD)" $(ENGINES_CMAKE_FLAGS)
	"$(CMAKE)" --build "$(ENGINES_BUILD)" --config Release -j $(shell sysctl -n hw.ncpu) --target whisper llama
	@for lib in $(ENGINE_LIBS); do test -f "$$lib" || { echo "missing $$lib"; exit 1; }; done
	@touch "$@"

engines-clean:
	rm -rf "$(ENGINES_BUILD)"
whisper-clean: engines-clean

# One ggml: whisper.cpp's and llama.cpp's libraries define no ggml or gguf
# symbols of their own (they only use them), and ggml's libraries define
# each symbol once. A second copy would link silently (the linker takes the
# first definition it finds), so this is checked rather than assumed.
verify-engines: $(ENGINES_STAMP)
	@set -e; for lib in $(WHISPER_LIB) $(LLAMA_LIB); do \
		found="$$(nm -g --defined-only "$$lib" 2>/dev/null | awk '$$3 ~ /^_(ggml|gguf)_/ {print $$3}' | head -5)"; \
		test -z "$$found" || { echo "verify-engines: FAIL: $$lib defines ggml symbols: $$found"; exit 1; }; \
	done; \
	dups="$$(for lib in $(GGML_LIBS); do nm -g --defined-only "$$lib" 2>/dev/null; done | awk '$$2 ~ /^[TDSB]$$/ && $$3 ~ /^_(ggml|gguf)_/ {print $$3}' | sort | uniq -d | head -5)"; \
	test -z "$$dups" || { echo "verify-engines: FAIL: ggml symbols defined twice: $$dups"; exit 1; }; \
	echo "verify-engines: ok: one ggml (llama.cpp $$(git -C "$(LLAMA_DIR)" rev-parse --short HEAD 2>/dev/null)), used by whisper.cpp and llama.cpp"

$(CWHISPER_MODULEMAP): Makefile | need-setup
	@mkdir -p "$(CWHISPER_DIR)"
	@printf 'module CWhisper [system] {\n    header "%s/include/whisper.h"\n    export *\n}\nmodule CLlama [system] {\n    header "%s/include/llama.h"\n    export *\n}\n' "$(WHISPER_DIR)" "$(LLAMA_DIR)" > "$@"

$(MODEL_FILES):
	@echo "Missing model file $@. Run: make setup (or pass MODELS_DIR=... / WHISPER_MODEL=...)"; exit 1

$(APP_EXECUTABLE_TARGET): $(SOURCES) $(FONT_FILES) $(JOTUI_ART) $(MENUBAR_IMAGES) Info.plist LICENSE $(ICON_ICNS) $(ENGINES_STAMP) $(CWHISPER_MODULEMAP) $(MODEL_FILES)
	@test "$(ARCH)" = arm64 || { echo "ARCH must be arm64 (whisper.cpp is built for Apple Silicon only)"; exit 1; }
	@mkdir -p "$(MACOS_DIR)" "$(RESOURCES)" "$(BUILD_DIR)/swiftc"
	@# Run from build/swiftc: with -g the compiler leaves module files in the
	@# working directory, which must not be the repository.
	cd "$(BUILD_DIR)/swiftc" && swiftc \
		-parse-as-library \
		-o "$(CURDIR)/$(MACOS_DIR)/$(APP_NAME)" \
		-sdk $(SDK_PATH) \
		-target arm64-apple-macosx$(MACOS_MIN) \
		$(SWIFT_OPT_FLAGS) \
		$(SWIFT_DEFINES) \
		$(SWIFT_PATH_FLAGS) \
		$(WHISPER_SWIFT_FLAGS) \
		$(addprefix $(CURDIR)/,$(SOURCES)) \
		$(WHISPER_LINK_FLAGS)
	@rm -rf "$(BUILD_DIR)/$(APP_NAME).app.dSYM"
	@if [ -d "$(MACOS_DIR)/$(APP_NAME).dSYM" ]; then mv "$(MACOS_DIR)/$(APP_NAME).dSYM" "$(BUILD_DIR)/$(APP_NAME).app.dSYM"; fi
	@cp Info.plist "$(CONTENTS)/"
	@plutil -replace CFBundleName -string "$(APP_NAME)" "$(CONTENTS)/Info.plist"
	@plutil -replace CFBundleDisplayName -string "$(APP_NAME)" "$(CONTENTS)/Info.plist"
	@plutil -replace CFBundleExecutable -string "$(APP_NAME)" "$(CONTENTS)/Info.plist"
	@plutil -replace CFBundleIdentifier -string "$(BUNDLE_ID)" "$(CONTENTS)/Info.plist"
	@plutil -replace JotWhisperModel -string "$(WHISPER_MODEL)" "$(CONTENTS)/Info.plist"
	@plutil -replace JotVADModel -string "$(VAD_MODEL)" "$(CONTENTS)/Info.plist"
	@cp $(ICON_ICNS) "$(RESOURCES)/AppIcon.icns"
	@mkdir -p "$(RESOURCES)/Fonts"
	@cp $(FONT_FILES) "$(RESOURCES)/Fonts/"
	@rm -rf "$(RESOURCES)/JotArt"
	@mkdir -p "$(RESOURCES)/JotArt"
	@cp $(JOTUI_ART) "$(RESOURCES)/JotArt/"
	@cp $(MENUBAR_IMAGES) "$(RESOURCES)/"
	@cp LICENSE "$(RESOURCES)/LICENSE"
	@cp "$(WHISPER_DIR)/LICENSE" "$(RESOURCES)/LICENSE-whisper.cpp"
	@cp "$(LLAMA_DIR)/LICENSE" "$(RESOURCES)/LICENSE-llama.cpp"
	@rm -rf "$(RESOURCES)/Models"
	@mkdir -p "$(RESOURCES)/Models"
	@# APFS clone when possible (instant, no extra disk), plain copy otherwise.
	@for f in $(MODEL_FILES); do cp -c "$$f" "$(RESOURCES)/Models/" 2>/dev/null || cp "$$f" "$(RESOURCES)/Models/"; done
	@plutil -replace NSMicrophoneUsageDescription -string "$(APP_NAME) uses the microphone to turn what you say into text, on this Mac." "$(CONTENTS)/Info.plist"
	@plutil -replace NSAccessibilityUsageDescription -string "$(APP_NAME) uses Accessibility to notice your dictation key, to type your words where your cursor is, and to read the text around your cursor so names come out right." "$(CONTENTS)/Info.plist"
	@$(UPDATER_EMBED)
	@codesign --force --options runtime --sign "$(CODESIGN_IDENTITY)" --entitlements Jott.entitlements "$(APP_BUNDLE)"
	@if [ "$(CODESIGN_IDENTITY)" = "-" ]; then echo "warning: signed ad hoc (no Apple Development identity): Accessibility and Microphone grants will not survive the next build"; fi
	@$(MAKE) --no-print-directory verify-signature
	@echo "Built $(APP_BUNDLE)"

check: typecheck typecheck-acceptance test validate verify-engines verify-signature

# Fails when the built app is signed ad hoc although this Mac has an Apple
# Development identity: macOS would then drop its permission grants on the
# next build (docs/DESIGN.md, "Signing").
verify-signature:
	@if [ -d "$(APP_BUNDLE)" ] && [ -n "$(DEV_IDENTITY)" ] && codesign -dr - "$(APP_BUNDLE)" 2>&1 | grep -q 'designated => cdhash'; then \
		echo "verify-signature: FAIL: $(APP_BUNDLE) is signed ad hoc although an Apple Development identity is available; its Accessibility and Microphone grants would reset"; exit 1; \
	elif [ -d "$(APP_BUNDLE)" ]; then echo "verify-signature: ok: $$(codesign -dr - "$(APP_BUNDLE)" 2>&1 | sed -n 's/^designated => //p' | cut -c1-90)"; fi

typecheck: $(CWHISPER_MODULEMAP)
	swiftc \
		-parse-as-library \
		-typecheck \
		-warnings-as-errors \
		-sdk $(SDK_PATH) \
		-target $(ARCH)-apple-macosx$(MACOS_MIN) \
		$(WHISPER_SWIFT_FLAGS) \
		$(SOURCES)

# The acceptance build's extra code (Sources/Acceptance and its hooks) and
# the runner (Tools/Acceptance) type-check too, so they cannot rot unnoticed.
typecheck-acceptance: $(CWHISPER_MODULEMAP)
	swiftc \
		-parse-as-library \
		-typecheck \
		-warnings-as-errors \
		-D JOT_ACCEPTANCE \
		-sdk $(SDK_PATH) \
		-target $(ARCH)-apple-macosx$(MACOS_MIN) \
		$(WHISPER_SWIFT_FLAGS) \
		$(SOURCES)
	swiftc \
		-parse-as-library \
		-typecheck \
		-warnings-as-errors \
		-sdk $(SDK_PATH) \
		-target $(ARCH)-apple-macosx$(MACOS_MIN) \
		$(ACCEPTANCE_RUNNER_SOURCES)

test:
	@mkdir -p "$(BUILD_DIR)"
	swiftc \
		-parse-as-library \
		-warnings-as-errors \
		-o "$(TEST_RUNNER)" \
		-sdk $(SDK_PATH) \
		-target $(ARCH)-apple-macosx$(MACOS_MIN) \
		$(TEST_PRODUCTION_SOURCES) \
		$(TEST_SOURCES)
	@$(TEST_RUNNER)

validate:
	plutil -lint Info.plist Jott.entitlements
	@set -e; for script in $(SHELL_SCRIPTS); do bash -n "$$script"; done

clean:
	rm -rf $(BUILD_DIR)

run: all
	open "$(APP_BUNDLE)"

# --- Floating pill (Sources/FlowPill, see docs/DESIGN.md) --------------------

PILL_SOURCES = $(shell find Sources/FlowPill Sources/Accent -name '*.swift' -type f | LC_ALL=C sort)
PILL_SNAPSHOT_TOOL = $(BUILD_DIR)/PillSnapshots
PILL_SNAPSHOT_DIR = $(BUILD_DIR)/pill-snapshots
PILL_PREVIEW_NAME = Jott Pill Preview
PILL_PREVIEW_APP = $(BUILD_DIR)/$(PILL_PREVIEW_NAME).app
PILL_PREVIEW_SOURCES = $(PILL_SOURCES) \
	Sources/RecordingOverlay.swift \
	Sources/LiveAudioLevelNormalizer.swift \
	Sources/ShortcutCore/ShortcutModels.swift \
	Tools/PillPreview/PillPreviewMain.swift

.PHONY: pill-snapshots pill-preview pill-preview-build

# Renders every pill state through the window server (real Liquid Glass) over a
# white document, a dark app and a photo, light and dark, @1x and @2x, plus
# live-captured frame strips of the key transitions. Captures only its own
# off-screen windows. ACCENT=rose (a preset name or "#RRGGBB") renders another
# accent; pair it with PILL_SNAPSHOT_DIR=... to keep the Lagoon set.
pill-snapshots:
	@mkdir -p "$(PILL_SNAPSHOT_DIR)"
	swiftc \
		-parse-as-library \
		-warnings-as-errors \
		-o "$(PILL_SNAPSHOT_TOOL)" \
		-sdk $(shell xcrun --show-sdk-path) \
		-target $(ARCH)-apple-macosx$(MACOS_MIN) \
		$(PILL_SOURCES) \
		Tools/PillSnapshots/PillSnapshotsMain.swift
	@"$(PILL_SNAPSHOT_TOOL)" "$(PILL_SNAPSHOT_DIR)" Resources/Fonts $(if $(ACCENT),--accent "$(ACCENT)")

# Builds a stand-alone app (no microphone or Accessibility use) that shows the
# real pill panel with a control window for stepping through every state.
pill-preview-build:
	@rm -rf "$(PILL_PREVIEW_APP)"
	@mkdir -p "$(PILL_PREVIEW_APP)/Contents/MacOS" "$(PILL_PREVIEW_APP)/Contents/Resources/Fonts"
	swiftc \
		-parse-as-library \
		-warnings-as-errors \
		-o "$(PILL_PREVIEW_APP)/Contents/MacOS/PillPreview" \
		-sdk $(shell xcrun --show-sdk-path) \
		-target $(ARCH)-apple-macosx$(MACOS_MIN) \
		$(PILL_PREVIEW_SOURCES)
	@cp Resources/Fonts/Figtree-Variable.ttf Resources/Fonts/OFL-Figtree.txt "$(PILL_PREVIEW_APP)/Contents/Resources/Fonts/"
	@/usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string $(BUNDLE_ID).pillpreview" \
		-c "Add :CFBundleName string $(PILL_PREVIEW_NAME)" \
		-c "Add :CFBundleExecutable string PillPreview" \
		-c "Add :CFBundlePackageType string APPL" \
		-c "Add :CFBundleShortVersionString string 0.1" \
		-c "Add :CFBundleVersion string 1" \
		-c "Add :LSMinimumSystemVersion string $(MACOS_MIN)" \
		-c "Add :NSHighResolutionCapable bool true" \
		"$(PILL_PREVIEW_APP)/Contents/Info.plist" > /dev/null
	@codesign --force --sign - "$(PILL_PREVIEW_APP)"
	@echo "Built $(PILL_PREVIEW_APP)"

pill-preview: pill-preview-build
	open "$(PILL_PREVIEW_APP)"

# --- Transcription test tool --------------------------------------------------
# Runs the app's LocalWhisperEngine + RuleCleanup on audio files, no GUI:
#   make transcribe-test FILE=/path/to/recording.wav [VOCABULARY="Jott, Zephyrine"]
# FILE may list several paths (without spaces). Prints timings and text to
# the terminal only.
TRANSCRIBE_TEST_TOOL = $(BUILD_DIR)/TranscribeTest
TRANSCRIBE_TEST_SOURCES = \
	Sources/AppName.swift \
	Sources/Cleanup/RuleCleanup.swift \
	Sources/Transcription/DictationTimings.swift \
	Sources/Polish/GPUGate.swift \
	Sources/Transcription/LocalWhisperEngine.swift \
	Sources/Transcription/SpeechTime.swift \
	Sources/Transcription/WhisperSettings.swift \
	Tools/TranscribeTest/TranscribeTestMain.swift

transcribe-test-build: $(ENGINES_STAMP) $(CWHISPER_MODULEMAP)
	@mkdir -p "$(BUILD_DIR)"
	swiftc \
		-parse-as-library \
		-warnings-as-errors \
		-o "$(TRANSCRIBE_TEST_TOOL)" \
		-sdk $(SDK_PATH) \
		-target arm64-apple-macosx$(MACOS_MIN) \
		$(WHISPER_SWIFT_FLAGS) \
		$(TRANSCRIBE_TEST_SOURCES) \
		$(WHISPER_LINK_FLAGS)

transcribe-test: transcribe-test-build $(MODEL_FILES)
	@test -n "$(FILE)" || { echo "Usage: make transcribe-test FILE=/path/to/audio.wav"; exit 64; }
	@"$(TRANSCRIBE_TEST_TOOL)" --model "$(word 1,$(MODEL_FILES))" --vad "$(word 2,$(MODEL_FILES))" \
		$(if $(VOCABULARY),--vocabulary "$(VOCABULARY)") $(foreach f,$(FILE),"$(f)")

# Dictionary prompt measurement (docs/DESIGN.md, "The Dictionary's prompt"):
# synthesises speech with `say -o` into $(BUILD_DIR)/vocabulary-bench (once),
# then prints names, ordinary-sentence errors, punctuation and timings for
# no Dictionary, the old prompt and the current one. About 40 minutes on an
# M2 Max; QUICK=1 uses two voices instead of four.
.PHONY: vocabulary-bench
VOCABULARY_BENCH_TOOL = $(BUILD_DIR)/VocabularyBench
vocabulary-bench: $(ENGINES_STAMP) $(CWHISPER_MODULEMAP) $(MODEL_FILES)
	swiftc -O -parse-as-library -warnings-as-errors -o "$(VOCABULARY_BENCH_TOOL)" -sdk $(SDK_PATH) \
		-target arm64-apple-macosx$(MACOS_MIN) $(WHISPER_SWIFT_FLAGS) \
		$(filter-out Tools/TranscribeTest/%,$(TRANSCRIBE_TEST_SOURCES)) Tools/VocabularyBench/VocabularyBenchMain.swift \
		$(WHISPER_LINK_FLAGS)
	@"$(VOCABULARY_BENCH_TOOL)" --model "$(word 1,$(MODEL_FILES))" --vad "$(word 2,$(MODEL_FILES))" \
		--fixtures "$(BUILD_DIR)/vocabulary-bench" $(if $(QUICK),--quick)

# --- Polish evaluation (Tools/PolishEval, see docs/DESIGN.md "Polish") --------
# Runs Jott's own Polish code (rules, the context, the model in-process and
# the guard) over a JSONL file of {"raw", "target", "app", "screen", "past"} lines and prints
# the scores the design was measured with. The repository holds no
# dictations: INPUT is a path you give.
#   make polish-eval INPUT=file.jsonl [POLISH_MODEL=dir] [GLOSSARY=file] [ARGS="--show"]
# POLISH_MODEL is a folder holding one model's files as the helper downloads
# them; by default the "On" model in this user's Application Support.
POLISH_EVAL_TOOL = $(BUILD_DIR)/PolishEval
POLISH_MODEL ?= $(HOME)/Library/Application Support/$(APP_NAME)/Models/gemma-4-e4b
POLISH_EVAL_SOURCES = \
	JotUI/Model/JotModels.swift \
	Sources/Cleanup/AppKindTable.swift \
	Sources/Cleanup/Replacements.swift \
	Sources/Cleanup/RuleCleanup.swift \
	Sources/Cleanup/SpokenEmoji.swift \
	Sources/Cleanup/StyleRules.swift \
	Sources/Cleanup/StyleStep.swift \
	Sources/Polish/PolishProfiles.swift \
	Sources/Polish/GPUGate.swift \
	Sources/Polish/PolishDrafting.swift \
	Sources/Polish/PolishGuard.swift \
	Sources/Polish/PolishLists.swift \
	Sources/Polish/PolishLlama.swift \
	Sources/Polish/PolishPrompt.swift \
	Sources/Polish/PolishPastWriting.swift \
	Sources/Polish/PolishStep.swift \
	Sources/Polish/PolishText.swift \
	Sources/PersonalStyle/PersonalStyle.swift \
	Sources/PersonalStyle/PersonalStyleExamples.swift \
	Sources/PersonalStyle/PersonalStyleFingerprinting.swift \
	Sources/PersonalStyle/PersonalStyleLearner.swift \
	Sources/PersonalStyle/PersonalStylePrivacy.swift \
	Sources/PersonalStyle/PersonalStyleStore.swift \
	Sources/PersonalStyle/PersonalStyleSwitches.swift \
	Sources/AppName.swift \
	Sources/ScreenContext/ScreenContext.swift \
	Sources/Transcription/DictationTimings.swift \
	Sources/Transcription/WhisperSettings.swift \
	Tools/PolishEval/PolishEvalMain.swift \
	Tools/PolishEval/PolishMetrics.swift

# The island's typed lines through the real models (Tools/IslandEval): how
# many become the right change, how many would wrongly change a setting
# (must be 0, the tool exits 1 otherwise), latency, and that a dictation
# polished right after is unchanged. Needs the models on this Mac.
ISLAND_EVAL_TOOL = $(BUILD_DIR)/IslandEval
POLISH_MODELS ?= $(HOME)/Library/Application Support/$(APP_NAME)/Models
ISLAND_EVAL_SOURCES = $(filter-out Tools/PolishEval/%,$(POLISH_EVAL_SOURCES)) \
	Sources/Polish/PolishAnswer.swift \
	Sources/Polish/PolishService.swift \
	Sources/Polish/PolishSettings.swift \
	Updater/Core/PolishModelStatus.swift \
	Updater/Core/PolishModelCatalog.swift \
	JotUI/Model/JotPolish.swift \
	JotUI/Island/IslandInstruction.swift \
	JotUI/Island/IslandSearch.swift \
	Tools/IslandEval/IslandEvalMain.swift

.PHONY: island-eval island-eval-build
island-eval-build: $(ENGINES_STAMP) $(CWHISPER_MODULEMAP)
	@mkdir -p "$(BUILD_DIR)"
	swiftc -O -parse-as-library -warnings-as-errors -o "$(ISLAND_EVAL_TOOL)" -sdk $(SDK_PATH) \
		-target arm64-apple-macosx$(MACOS_MIN) $(WHISPER_SWIFT_FLAGS) $(ISLAND_EVAL_SOURCES) $(WHISPER_LINK_FLAGS)

island-eval: island-eval-build
	"$(ISLAND_EVAL_TOOL)" --lines Tools/IslandEval/lines.jsonl \
		--model "$(POLISH_MODELS)/gemma-4-e4b/gemma-4-E4B-it-Q4_0.gguf" --draft "$(POLISH_MODELS)/gemma-4-e4b/mtp-gemma-4-E4B-it-Q4_0.gguf" \
		--model "$(POLISH_MODELS)/gemma-4-12b/gemma-4-12B-it-Q4_0.gguf" --draft "$(POLISH_MODELS)/gemma-4-12b/mtp-gemma-4-12B-it-Q4_0.gguf"

# The real island window (IslandController) off screen, clicked with real
# mouse events (CGEvent through the window server) while Jott is in the
# background: the closed capsule must open on a click. Exits 1 otherwise.
ISLAND_CLICK_TOOL = $(BUILD_DIR)/IslandClickCheck
ISLAND_CLICK_SOURCES = $(PILL_SOURCES) Sources/Island/IslandController.swift Sources/Cleanup/Replacements.swift \
	$(shell find JotUI/Model JotUI/Island JotUI/Theme JotUI/Components -name '*.swift' -type f | LC_ALL=C sort) \
	JotUI/Mock/JotMockServices.swift JotUI/Mock/JotMockData.swift Tools/IslandClick/IslandClickMain.swift

.PHONY: island-click
island-click:
	@mkdir -p "$(BUILD_DIR)"
	@swiftc -parse-as-library -warnings-as-errors -o "$(ISLAND_CLICK_TOOL)" -sdk $(SDK_PATH) \
		-target arm64-apple-macosx$(MACOS_MIN) $(ISLAND_CLICK_SOURCES)
	"$(ISLAND_CLICK_TOOL)"

.PHONY: polish-eval polish-eval-build site-check cases-check verify-signature
polish-eval-build: $(ENGINES_STAMP) $(CWHISPER_MODULEMAP)
	@mkdir -p "$(BUILD_DIR)"
	swiftc -O -parse-as-library -warnings-as-errors -o "$(POLISH_EVAL_TOOL)" -sdk $(SDK_PATH) \
		-target arm64-apple-macosx$(MACOS_MIN) $(WHISPER_SWIFT_FLAGS) $(POLISH_EVAL_SOURCES) $(WHISPER_LINK_FLAGS)

polish-eval: polish-eval-build
	@test -n "$(INPUT)" || { echo "Usage: make polish-eval INPUT=file.jsonl [POLISH_MODEL=dir] [GLOSSARY=file] [ARGS=...]"; exit 64; }
	@main=""; draft=""; for f in "$(POLISH_MODEL)"/*.gguf; do case "$$(basename "$$f")" in mtp-*) draft="$$f";; *) [ -f "$$f" ] && main="$$f";; esac; done; \
		test -n "$$main" || { echo "No model in $(POLISH_MODEL). Download it in Settings > Polish, or pass POLISH_MODEL=dir."; exit 1; }; \
		"$(POLISH_EVAL_TOOL)" --model "$$main" $${draft:+--draft "$$draft"} \
			--input "$(INPUT)" $(if $(GLOSSARY),--glossary "$(GLOSSARY)") $(ARGS)

# The landing site's four demos and two variants of each, through the real
# prompt with their screen context: PASS or FAIL per row, and the text.
site-check:
	@$(MAKE) --no-print-directory polish-eval INPUT=Tools/PolishEval/site-demos.jsonl ARGS="--show $(ARGS)"

# Jott's synthetic regression suite: every kind of dictation (lists,
# corrections, names, numbers, questions, code, short texts, requests for a
# message and dictations that only mention one) in the apps where it matters.
# PASS or FAIL per row, a count per category and the false-compose count.
cases-check:
	@$(MAKE) --no-print-directory polish-eval INPUT=Tools/PolishEval/cases.jsonl ARGS="--show $(ARGS)"

# --- Acceptance harness (Tools/Acceptance, see docs/DESIGN.md) ---------------
# `make acceptance-app` builds build/acceptance/Jott.app: the real app with
# -D JOT_ACCEPTANCE (event log, audio substitution, command channel; see
# Sources/Acceptance/JotAcceptance.swift), same bundle ID, signed with the
# first "Apple Development" identity in the keychain. It inherits the
# installed app's Microphone and Accessibility permissions only if the
# installed copy was signed with that same certificate (macOS matches the
# bundle ID and the signing certificate); otherwise macOS asks again or the
# run stops with "no Accessibility permission".
# `make acceptance` builds that and the runner, then drives the app with
# synthetic key presses and clicks into the runner's own window. It quits any
# running Jott first, sets the app's data and settings aside, mutes the sound
# output, and puts all of it back when it ends.
ACCEPTANCE_BUILD_DIR = $(BUILD_DIR)/acceptance
ACCEPTANCE_APP = $(ACCEPTANCE_BUILD_DIR)/$(APP_NAME).app
ACCEPTANCE_RUNNER_SOURCES = $(shell find Tools/Acceptance -name '*.swift' -type f | LC_ALL=C sort)
ACCEPTANCE_RUNNER_APP = $(ACCEPTANCE_BUILD_DIR)/JotAcceptanceRunner.app
ACCEPTANCE_RUNNER = $(ACCEPTANCE_RUNNER_APP)/Contents/MacOS/JotAcceptanceRunner
ACCEPTANCE_OTHER_APP = $(ACCEPTANCE_BUILD_DIR)/JotAcceptanceOther.app
ACCEPTANCE_IDENTITY ?= $(DEV_IDENTITY)
# Scenario filter for `make acceptance`, e.g. ONLY=hold-basic,latch
ONLY ?=
# Other apps that listen to your dictation key (fragments of their bundle
# IDs, comma-separated). They are quit for the run and reopened afterwards.
# Set it in local.mk, which is not committed.
ACCEPTANCE_QUIT_APPS ?=

.PHONY: acceptance acceptance-app acceptance-runner typecheck-acceptance

acceptance-app:
	@test -n "$(ACCEPTANCE_IDENTITY)" || { echo "No Apple Development signing identity in the keychain."; exit 1; }
	@rm -f "$(ACCEPTANCE_APP)/Contents/MacOS/$(APP_NAME)"
	@$(MAKE) --no-print-directory BUILD_DIR="$(ACCEPTANCE_BUILD_DIR)" SWIFT_DEFINES="-D JOT_ACCEPTANCE" \
		SWIFT_OPT_FLAGS="-O -wmo -g" CODESIGN_IDENTITY="$(ACCEPTANCE_IDENTITY)" all

acceptance-runner:
	@mkdir -p "$(ACCEPTANCE_RUNNER_APP)/Contents/MacOS"
	swiftc \
		-parse-as-library \
		-warnings-as-errors \
		-O \
		-o "$(ACCEPTANCE_RUNNER)" \
		-sdk $(SDK_PATH) \
		-target $(ARCH)-apple-macosx$(MACOS_MIN) \
		$(ACCEPTANCE_RUNNER_SOURCES)
	@rm -f "$(ACCEPTANCE_RUNNER_APP)/Contents/Info.plist"
	@/usr/libexec/PlistBuddy \
		-c "Add :CFBundleIdentifier string $(BUNDLE_ID).acceptance-target" \
		-c "Add :CFBundleName string Jott Acceptance" \
		-c "Add :CFBundleExecutable string JotAcceptanceRunner" \
		-c "Add :CFBundlePackageType string APPL" \
		-c "Add :LSMinimumSystemVersion string $(MACOS_MIN)" \
		-c "Add :NSHighResolutionCapable bool true" \
		"$(ACCEPTANCE_RUNNER_APP)/Contents/Info.plist" > /dev/null
	@codesign --force --sign - "$(ACCEPTANCE_RUNNER_APP)"
	@# A second app for the paste-target scenarios: the same executable under another bundle ID.
	@rm -rf "$(ACCEPTANCE_OTHER_APP)" && mkdir -p "$(ACCEPTANCE_OTHER_APP)/Contents/MacOS"
	@cp "$(ACCEPTANCE_RUNNER)" "$(ACCEPTANCE_OTHER_APP)/Contents/MacOS/JotAcceptanceRunner"
	@/usr/libexec/PlistBuddy \
		-c "Add :CFBundleIdentifier string $(BUNDLE_ID).acceptance-other" \
		-c "Add :CFBundleName string Jott Acceptance Other" \
		-c "Add :CFBundleExecutable string JotAcceptanceRunner" \
		-c "Add :CFBundlePackageType string APPL" \
		-c "Add :LSMinimumSystemVersion string $(MACOS_MIN)" \
		"$(ACCEPTANCE_OTHER_APP)/Contents/Info.plist" > /dev/null
	@codesign --force --sign - "$(ACCEPTANCE_OTHER_APP)"

# The acceptance app is unregistered and deleted at the end of every run
# (the runner does it; this line covers a runner that died), so Launch
# Services never opens it when something asks for Jott.
acceptance: acceptance-app acceptance-runner
	@status=0; JOT_ACCEPTANCE_QUIT_APPS="$(ACCEPTANCE_QUIT_APPS)" "$(ACCEPTANCE_RUNNER)" --app "$(ACCEPTANCE_APP)" --source "$(CURDIR)" $(if $(ONLY),--only "$(ONLY)") || status=$$?; \
		/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$(ACCEPTANCE_APP)" 2>/dev/null; \
		rm -rf "$(ACCEPTANCE_APP)"; \
		"$(ACCEPTANCE_RUNNER)" --where-is "$(BUNDLE_ID)"; \
		exit $$status

# The update helper: building it, embedding it, its tests and checks.
include Updater/updater.mk
