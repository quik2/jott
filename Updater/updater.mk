# --- Update helper (Updater/, see docs/DESIGN.md) ------------------------------
# Included at the end of the Makefile.
#
# JotUpdater is a separate command-line program that ships inside the app at
# Contents/Helpers/JotUpdater and does all of the work that needs the
# network: updates, and fetching Polish's model (`fetch-model`). The app
# itself has no networking code (`make verify-privacy`).
#
#   make updater          build the helper alone
#   make updater-test     local end-to-end test: no internet, nothing real touched
#   make verify-privacy   check the app links no networking and names no model
#                         host, and the helper links no capture,
#                         Accessibility, clipboard or history code
#
# Updater/Core holds the pure parts, which the test runner compiles too.

UPDATER_NAME = JotUpdater
UPDATER_CORE_SOURCES = $(shell find Updater/Core -name '*.swift' -type f | LC_ALL=C sort)
UPDATER_HELPER_SOURCES = $(shell find Updater/Helper -name '*.swift' -type f | LC_ALL=C sort)
UPDATER_SOURCES = $(UPDATER_CORE_SOURCES) $(UPDATER_HELPER_SOURCES)
UPDATER_BUILD_DIR = $(BUILD_DIR)/updater-helper
UPDATER_BINARY = $(UPDATER_BUILD_DIR)/$(UPDATER_NAME)
UPDATER_IDENTIFIER = $(BUNDLE_ID).updater
TEST_PRODUCTION_SOURCES += $(UPDATER_CORE_SOURCES) Sources/Updates/UpdateStatusMapping.swift JotUI/Model/JotUpdates.swift

# The app reads the helper's status files and needs the model catalog, so it
# compiles these pure files from Updater/Core (no URLs, hosts or networking)
# along with Sources/. PolishModelSources.swift, which names the model hosts,
# must never be here: the app binary contains no model host
# (`make verify-privacy`).
UPDATER_APP_SOURCES = Updater/Core/UpdaterStatus.swift Updater/Core/UpdaterVersion.swift \
	Updater/Core/PolishModelCatalog.swift Updater/Core/PolishModelStatus.swift
SOURCES += $(UPDATER_APP_SOURCES)
$(APP_EXECUTABLE_TARGET): $(UPDATER_APP_SOURCES)

# swiftc invocation shared by the release and testing builds of the helper.
# $(1): output path, $(2): extra flags. The helper's Info.plist (identifier
# only) is embedded in __TEXT,__info_plist so re-signing keeps the identifier.
define UPDATER_COMPILE
	@mkdir -p "$(dir $(1))"
	@rm -f "$(1).Info.plist"
	@/usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string $(UPDATER_IDENTIFIER)" \
		-c "Add :CFBundleName string $(UPDATER_NAME)" "$(1).Info.plist" > /dev/null
	cd "$(dir $(1))" && swiftc \
		-parse-as-library \
		-warnings-as-errors \
		-O -wmo \
		-sdk $(SDK_PATH) \
		-target $(ARCH)-apple-macosx$(MACOS_MIN) \
		$(SWIFT_PATH_FLAGS) \
		$(2) \
		-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$(CURDIR)/$(1).Info.plist" \
		-o "$(CURDIR)/$(1)" \
		$(addprefix $(CURDIR)/,$(UPDATER_SOURCES))
endef

.PHONY: updater updater-test verify-privacy

updater: $(UPDATER_BINARY)

$(UPDATER_BINARY): $(UPDATER_SOURCES) Updater/updater.mk
	$(call UPDATER_COMPILE,$@,)

# The app bundle embeds the helper; the Makefile's app recipe runs
# $(UPDATER_EMBED) just before it signs the app, so the helper is signed
# first, with the same identity and the hardened runtime, as nested code.
$(APP_EXECUTABLE_TARGET): $(UPDATER_BINARY)
UPDATER_EMBED = mkdir -p "$(CONTENTS)/Helpers" \
	&& cp "$(UPDATER_BINARY)" "$(CONTENTS)/Helpers/$(UPDATER_NAME)" \
	&& codesign --force --options runtime --sign "$(CODESIGN_IDENTITY)" --identifier "$(UPDATER_IDENTIFIER)" \
		"$(CONTENTS)/Helpers/$(UPDATER_NAME)"

# A built app is checked when there is one; `make check` runs this.
verify-privacy: $(UPDATER_BINARY)
	@Tools/verify-privacy.sh "$(APP_BUNDLE)" "$(UPDATER_BINARY)"

check: verify-privacy

# --- End-to-end test --------------------------------------------------------
# Builds a testing variant of the helper (-D JOT_UPDATER_TESTING: a loopback
# server, a private Updates folder, Apple Development signatures accepted, no
# notarization check) and a tiny stub app executable, then runs
# Tools/UpdaterTest/run.sh: two or more versions of a stub app signed with the
# first Apple Development identity, served from python3's http.server on
# 127.0.0.1, installed into a temporary folder. It never builds, launches or
# touches the real app, and contacts nothing but 127.0.0.1.
UPDATER_TEST_DIR = $(BUILD_DIR)/updater-test
UPDATER_TEST_HELPER = $(UPDATER_TEST_DIR)/bin/$(UPDATER_NAME)
UPDATER_TEST_STUB = $(UPDATER_TEST_DIR)/bin/StubApp
UPDATER_TEST_IDENTITY ?= $(shell security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/{print $$2; exit}')
UPDATER_TEST_OTHER_IDENTITY ?= $(shell security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Distribution/{print $$2; exit}')

$(UPDATER_TEST_HELPER): $(UPDATER_SOURCES) Updater/updater.mk
	$(call UPDATER_COMPILE,$@,-D JOT_UPDATER_TESTING)

$(UPDATER_TEST_STUB): Tools/UpdaterTest/StubAppMain.swift
	@mkdir -p "$(dir $@)"
	swiftc -parse-as-library -warnings-as-errors -O -sdk $(SDK_PATH) -target $(ARCH)-apple-macosx$(MACOS_MIN) \
		$(SWIFT_PATH_FLAGS) -o "$@" Tools/UpdaterTest/StubAppMain.swift

updater-test: $(UPDATER_BINARY) $(UPDATER_TEST_HELPER) $(UPDATER_TEST_STUB)
	@test -n "$(UPDATER_TEST_IDENTITY)" || { echo "No Apple Development signing identity in the keychain."; exit 1; }
	@Tools/UpdaterTest/run.sh --release-helper "$(UPDATER_BINARY)" --test-helper "$(UPDATER_TEST_HELPER)" \
		--stub "$(UPDATER_TEST_STUB)" --work "$(UPDATER_TEST_DIR)/run" --identity "$(UPDATER_TEST_IDENTITY)" \
		--bundle-id "$(BUNDLE_ID).updater-e2e" \
		$(if $(UPDATER_TEST_OTHER_IDENTITY),--other-identity "$(UPDATER_TEST_OTHER_IDENTITY)")

# --- Releasing ----------------------------------------------------------------
# make release VERSION=1.2.3 [DRY_RUN=1]: build, notarize and publish a release
# that installed copies update to. See Tools/release.sh and DISTRIBUTING.md.
.PHONY: release
release:
	@test -n "$(VERSION)" || { echo "Usage: make release VERSION=1.2.3 [DRY_RUN=1]"; exit 64; }
	@Tools/release.sh $(if $(DRY_RUN),--dry-run) "$(VERSION)"
