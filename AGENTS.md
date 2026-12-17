# Notes for coding agents

Jott is a macOS menu bar dictation app: hold a key, speak, and the text is
typed into the frontmost app. Speech is transcribed on the Mac by whisper.cpp,
cleaned by fixed rules, optionally polished by a language model that runs on
the Mac (Polish), and pasted. It is built with `swiftc` and `make` only:
no Xcode project, no Swift Package Manager. Keep it that way.

Read `docs/DESIGN.md` before changing behaviour. `CONTRIBUTING.md` has the
same rules as below, written for people.

## Hard constraints

A change that breaks one of these is wrong, however small.

- **No networking in the app.** The app links no networking code: no
  `URLSession`, `Network`, sockets, analytics, crash reporting or remote
  anything. The update helper in `Updater/` is the single exception, and it
  may talk only to the release host (GitHub's API and release downloads; the
  allowlist is `UpdaterHosts` in `Updater/Core/UpdaterPolicy.swift`) and, for
  `fetch-model` only (Polish's model, downloaded when the user clicks
  Download), to the model hosts in `PolishModelHosts`
  (`Updater/Core/PolishModelSources.swift`). The two lists stay separate.
  `make verify-privacy` enforces it: the app imports no networking symbols
  and names no model host, and the helper imports no microphone,
  Accessibility, clipboard or history code. Building uses the network only
  in `make setup`.
- **No new permissions or entitlements.** Microphone and Accessibility only.
  The one exception is Full Disk Access, never requested by Jott, which the
  user may grant for the opt-in "Your texting style" only, so that Jott can
  read Messages' database (`~/Library/Messages/chat.db`, sent rows only,
  read-only, only after the user clicks Learn or "Allow access"; while it
  waits for access it only opens and closes the file once a second to see
  whether macOS allows it); nothing else may use it.
  Never Screen Recording, never screenshots.
- **What's on screen: one reader, one dictation, nothing kept.** Other apps'
  windows are read only by `Sources/ScreenContext/` ("Use what's on screen",
  UserDefaults `use_screen_context`, on by default): through Accessibility,
  when recording starts, off the main thread within 80 ms, the focused
  window's title and text (a bounded walk; in Messages, who sent each
  message, by its side and description, `MessagesTranscript`) and the focused field's text near
  the cursor and selection; and right before each paste, within 80 ms, the
  few characters on either side of the cursor (`readCursorEdges`), to join
  the text to them. Never Jott itself, never the password managers in
  `ScreenContextPolicy.deniedBundleIdentifiers`, never a secure field (nothing
  at all while one is focused). It is used for that dictation only (names in
  Whisper's prompt after the Dictionary's, and the title, names and text in
  Polish's plain-text context block) and never written to history (the legacy
  `context*` columns stay empty), logs (sizes and times only), disk or the
  acceptance event log. Nothing else reads other apps' windows, and the
  kind of app is still chosen by bundle identifier only.
- **The rules always run; the model rewrites, and only a broken reply is
  refused.** `RuleCleanup`, `ReplacementRules` and `StyleRules` are
  deterministic, tested and always applied. The optional Polish step
  (`Sources/Polish/`, Gemma 4 through llama.cpp in-process) gets Whisper's
  text (spoken emoji and replacements applied, `PolishStep.modelInput`; the
  rules' punctuation anchored it) and the context (the app, the names and
  terms typed there before, what is on screen, a code-written note about a
  spoken list) and writes what the user meant to type. The user's own
  sentences are shown only when they ask for a message, as a reference for
  its tone: shown with ordinary dictation, the model copied them. Its reply
  is typed as written (less markup and any dash the user did not dictate,
  `PolishStep.plainPunctuation`, and the speech openers "So"/"And" in mid-text,
  `withoutSpeechOpeners`) unless `PolishGuard` finds it broken (empty, an answer
  instead of a rewrite, runaway length, most of what was said dropped, a
  Dictionary replacement lost); on
  any refusal, error or missed deadline the rule-cleaned text is typed
  unchanged. When the user asks for a message instead ("respond", "tell
  her…"), the reply starts with the `<compose>` line and is the message,
  checked by `PolishGuard.checkMessage`. Code, not the model, decides
  whether the words can be such a request (`PolishStep.mayCompose`: a
  messages, work-chat or email app, and an instruction to write,
  `isRequest`); a marker reply to anything else is typed as dictation; a refused or late message (or a
  bare "respond" with no usable reply) types nothing and the pill says so,
  never the request itself. Never give the model network access, never log its input or
  output, and treat its output as untrusted data (no part of it is executed).
  For personal messages with a learned texting style, each habit it measured
  with confidence replaces that one part of the user's Style (capitals,
  final full stop, commas), and after Style `PersonalStyleSwitches` applies
  the user's measured spellings (`StyleStep`); both are fixed code and
  leave replacements' text and Dictionary words alone. The model gets one
  register line, never the user's slang or a length. Never swap a word the
  user said for another (abbreviations apply only to a message Polish
  wrote on request).
- **No account, key or server.**
- **No user content in logs, tests or fixtures.** No real audio, transcripts,
  clipboard contents or screenshots. Log timings and states, never text.
- **Visual restraint.** One accent colour (the user's; Lagoon by default)
  through the roles in `JotUI/Theme/JotTheme.swift` (`fill`, `ink`, tints,
  `vivid`) and `FlowPillPalette`, all derived in `Sources/Accent/`; never an
  accent hex literal elsewhere. Sizes from
  `JotTextSize`, spacing from `JotMetric`; every page in `JotPage`. Native
  controls. No literal colours or font sizes in views, nothing decorative.
- **whisper.cpp and llama.cpp are the only third-party code**, both MIT,
  pinned in `Tools/bootstrap.sh` and built against one ggml (llama.cpp's;
  `make verify-engines`). Do not add dependencies or link anything from
  Homebrew.

## Commands

```bash
make setup                 # once: whisper.cpp and llama.cpp source and the Whisper models (network)
make                       # build build/Jott.app
make check                 # type-check (also the acceptance build), tests, plist and script checks, verify-privacy
make verify-privacy        # the app links no networking; the helper no capture/AX/clipboard/history
make updater-test          # the update helper end to end, against a local server (about 90 s)
git diff --check
make test                  # tests only
make transcribe-test FILE=path.wav   # engine and rules on audio files
make verify-engines        # whisper.cpp and llama.cpp share one ggml (part of make check)
make polish-eval INPUT=file.jsonl    # the real Polish code over your own {"raw","target","app","screen","past"} lines
make island-click          # the real island window clicked with real mouse events at rest, hovered and beside it; above the Dock (not in make check: its clicks are timing-dependent and fail at random; run it a few times)
make island-eval           # the island's typed lines through E4B and 12B: first the app's own path (cold engine, idle, the 4 s deadline), then right changes, wrongly offered (must be 0), latency
make site-check            # the landing site's demos through the real Polish prompt: PASS/FAIL per row
make cases-check           # Tools/PolishEval/cases.jsonl, the synthetic suite: PASS/FAIL, per category, false compose
JotUI/build-preview.sh --run --screen home   # the window with sample data
JotUI/build-preview.sh --run --island open   # the island on sample data (states: IslandPreview.states)
JotUI/build-preview.sh && open -g -W -n JotUI/build/JotPreview.app --args --island-all DIR --background
                           # every island state off screen into DIR (--backdrop image:PATH draws
                           # them over a screenshot, e.g. the prototype's, for side-by-side pairs;
                           # --island-states a,b only some; --shot PATH one state; --island-frames DIR strips; --island-perf frame
                           # times, per-keystroke typing time, and a rest check that exits 1 if
                           # anything runs at rest; --island-hit: every point of the pill's
                           # 120×36 target takes the click)
make pill-snapshots        # every pill state into build/pill-snapshots/
make pill-preview          # the real pill panel with a control window (PILL_PREVIEW_SCRIPT=dir: scripted frames)
make acceptance            # end-to-end run of the real app (see below)
```

Run `make check` and `git diff --check` before handing off any change.

`make acceptance` builds a variant compiled with `JOT_ACCEPTANCE`, drives it
with simulated key presses and pill clicks, substitutes prepared speech files
for the recorded audio, and asserts on an event log (43 scenarios;
`ONLY=name,name` runs a few). It needs an Apple Development identity and
Accessibility for the terminal; do not run it unless asked, because it quits
running copies of Jott, mutes the sound output and moves the app's data aside
for the run.

## Where things live

- `Sources/AppState.swift`: the pipeline and shared state. Record, transcribe,
  clean, replace, style, write history, deliver. Each dictation has an ID
  (`DictationOwnership`); a dictation no longer in flight may not change
  shared state. Results go out one at a time, in stop order, through
  `DictationDeliveryQueue`.
- `Sources/AudioRecorder.swift`, `Sources/AutomaticMicrophone.swift`: capture,
  and the single decision of which microphone to use.
- `Sources/Transcription/`: `LocalWhisperEngine` (the only file importing
  `CWhisper`), `WhisperSettings` (settings and the stock-phrase filter),
  timings, the delivery line (`DeliveryQueue.swift`), the clipboard rule
  (`ClipboardPlan.swift`), speech time (`SpeechTime.swift`), undo after
  cancel.
- `Sources/Cleanup/`: `RuleCleanup`, `Replacements`, `StyleRules`,
  `StyleStep` (Style, then the texting style's switches), `AppKindTable`.
- `Sources/Polish/`: the optional Polish step. Pure and tested: `PolishText`,
  `PolishGuard`, `PolishPrompt` (the brief, the examples, the context's sections),
  `PolishPastWriting` (names and terms from the user's past texts in the same
  app, and a reference for a requested message), `PolishLists` (spoken lists),
  `PolishStep`, `PolishProfiles`, `PolishSettings`, `GPUGate`. App only: `PolishLlama`
  (llama.cpp; the only file importing `CLlama`) and
  `PolishService` (the engine queue, the setting, the download through the
  helper). `Tools/PolishEval/` measures it; `Tools/Engines/` builds both
  engines against one ggml.
- `Sources/ShortcutCore/`: shortcut matching, the session state machine, tap
  detection. `Sources/GlobalShortcutBackend.swift`: the event tap.
- `Sources/FlowPill/` and `Sources/RecordingOverlay.swift`: the floating pill.
  With `island_enabled` (on in this branch) `RecordingOverlayManager` mirrors
  the pill's state into the island instead: `JotUI/Island/` (views and
  `IslandModel`, against `JotServices` only) and `Sources/Island/IslandController.swift`
  (the window). See "The island" in `docs/DESIGN.md`. Panels and typed
  results are one view each (`IslandPanels.swift`, `IslandResultsView.swift`)
  so a setting looks the same wherever it is found; the open content is laid
  out from the bar up and revealed by the glass's mask (`IslandCardLayer`).
  Island captures go to a folder outside the repo, never into it.
- `Sources/PipelineHistoryStore.swift`, `Sources/HistoryRetention.swift`:
  history.
- `Sources/ScreenContext/`: "Use what's on screen". `ScreenContext.swift` is
  pure and tested (what is never read, the bounded walk over an
  Accessibility tree, the names for Whisper, the block for Polish);
  `ScreenContextReader.swift` is the app-only Accessibility reader.
- `Sources/PersonalStyle/`: "Your texting style" (the Writing page): reading sent
  messages from Messages' database (`MessagesDatabase`, the only code that
  touches `~/Library/Messages`), the fingerprint, the example bank, the store,
  and `PersonalStyleProviding`, the hint Polish asks for. The controller is
  app-only; everything else is pure and tested.
- `Sources/JotBridge/`: adapters that conform the app to the window's
  protocols, and their tested mappings.
- `JotUI/`: the main window (Home, Dictionary, Writing), Settings (a modal
  over the main window, `JotUI/Settings/`) and setup in SwiftUI, written only against
  `JotUI/Model/JotProtocols.swift`. `JotUI/Mock/` and `JotUI/Preview/` are for
  the preview only.
- `Sources/Acceptance/`, `Tools/Acceptance/`: the acceptance build's hooks
  and its runner.
- `Tests/`: an executable test runner, not XCTest.
- `Updater/`: the update helper `JotUpdater` (its own program, shipped at
  `Contents/Helpers/JotUpdater`), which also downloads Polish's model
  (`fetch-model`, `Updater/Helper/ModelFetcher.swift`). `Updater/Core` is pure
  and tested; `Updater/Helper` does the network, signing and install work.
  `Sources/Updates/` is the app's side: it starts the helper, reads its status
  file and writes the launch marker; it never uses the network.
- `Tools/bootstrap.sh`: setup. `Tools/release.sh` (`make release`): a release
  that installed copies update to. `Tools/package.sh`: the older
  notarytool route, kept for a local disk image.

## Gotchas

- **`make` does not rebuild when only flags change.** The app target depends
  on sources, not on `SWIFT_OPT_FLAGS`, `SWIFT_DEFINES` or
  `CODESIGN_IDENTITY`. After a debug build, delete
  `build/Jott.app/Contents/MacOS/Jott` before building with other flags.
- **`make check` needs `make setup` first.** The type-check reads whisper.cpp's
  headers through a generated module map. `make test` does not.
- **Warnings are errors** in `make check`, `make test` and the tools.
- **Tests compile a fixed list of production files.** A file used by tests
  must be added to `TEST_PRODUCTION_SOURCES` in the `Makefile` and must not
  import `CWhisper` or depend on `AppState`. A new test suite must also be
  called from `Tests/TestMain.swift`, or it never runs.
- **The preview compiles some app files.** `JotUI/build-preview.sh` also
  builds `Sources/Cleanup/StyleRules.swift`, `AppKindTable.swift` and
  `Replacements.swift`; keep them free of app-only types.
- **`JotUI` never sees `AppState`.** Add to a protocol in
  `JotUI/Model/JotProtocols.swift`, implement it in
  `Sources/JotBridge/JotAdapters.swift`, and give the mock in `JotUI/Mock/` a
  value. `FlowPillModel` likewise holds no reference to `AppState`.
- **Pages are kept once opened** (main window and the Settings modal,
  `JotKeptPages`; Settings keeps its pages while closed).
  `onAppear` runs once per page; anything that must stop while its page is
  not shown (microphone, polling, focus) also checks `jotPageShown`.
- **Settings never opens the microphone by itself.** Only Microphone's Test
  (five seconds or Stop) and setup's microphone step meter it: opening a
  Bluetooth headset's mic switches it to call mode. No page may set or remove a toolbar
  item or title. See "Pages are kept" in `docs/DESIGN.md`; measure with
  `JotUI/build-preview.sh --run --bench --state huge`.
- **Updater test code stays behind its flag.** The loopback server, the
  private Updates and Models folders, the stand-in model catalog and
  accepting development signatures exist only under
  `#if JOT_UPDATER_TESTING` (`Updater/Helper/Testing.swift`);
  `make updater-test` checks with `strings` that the release helper has none.
- **The app compiles only some of `Updater/Core`.** `UPDATER_APP_SOURCES` in
  `Updater/updater.mk` lists them (status files, versions, the model
  catalog); none may hold a URL or host. Never add
  `PolishModelSources.swift` there.
- **Acceptance code stays behind the flag.** Anything for the acceptance build
  goes inside `#if JOT_ACCEPTANCE`; a normal build must contain none of it.
- **Persisted names must not change.** Installed copies read them, and
  renaming loses users' data or permissions:
  - UserDefaults keys, for example `hasCompletedSetup`, `custom_vocabulary`,
    `dictionary_replacements`, `dictation_style_personal` (and `_work`,
    `_email`, `_other`), `history_retention`, `selected_microphone_id`,
    `hold_shortcut`, `toggle_shortcut`, `copy_again_shortcut`,
    `accent_color`, `window_appearance`, `pill_position`, `automatic_updates`, `polish_mode`,
    `polish_profiles` (and its `version`), `dictation_style_ai`, `use_screen_context`,
    `personal_style_access_requested_at` and the `hold_hint_*` keys. Search with `rg -i 'forKey|key = "' Sources JotUI`
    before renaming any setting.
  - The Core Data store `PipelineHistory.sqlite` and the entity
    `PipelineHistoryEntry`. Its attribute list in
    `PipelineHistoryStore.makeModel()` is frozen; old columns are reused
    rather than added or removed.
  - The bundle ID (`BUNDLE_ID` in the `Makefile`, `Info.plist`,
    `Tools/package.sh` and `Tools/release.sh`) and
    the app name (`APP_NAME`): the Application Support folder, preferences and
    permission grants all follow them. The app was called Jot until it became
    Jott; `Sources/AppDataMigration.swift` moves `Application Support/Jot` to
    `Application Support/Jott` once, as the app delegate's first property,
    before anything opens the folder (never in the acceptance build).
  - The two `Info.plist` keys that name the bundled models
    (`WhisperSettings.modelInfoKey` and `vadModelInfoKey`); the `Makefile`
    and `Tools/package.sh` write and check the same keys.
  - Everything an installed copy and the update helper share: the
    `JotUpdateRepository` Info.plist key, the helper's path
    (`Contents/Helpers/JotUpdater`) and identifier (`<bundle ID>.updater`),
    the `Updates/` folder and its `status.json` (states and fields in
    `UpdaterStatus`), `launched` and `staged/`, and the release asset names
    (`<App>-<version>.update.json`, `.update.zip`, `.full.zip`). Old copies
    run their own helper against new releases.
  - What the app and `fetch-model` share: the `Models/<model name>/` folders
    and file names, `.part` files, `Models/.lock`, and `Models/status.json`
    (states, reasons and fields in `PolishModelStatus`).
- **Log subsystems and queue labels come from the running bundle identifier**
  (`AppName.bundleIdentifier`), and the pill preview's and acceptance apps'
  identifiers are derived from `BUNDLE_ID` in the `Makefile`. Do not hard-code
  an identifier.
- **Permissions follow the signature.** An ad-hoc build is a new app to macOS
  each time, so Accessibility may stop applying after a rebuild. Do not reset
  permissions or trigger permission prompts without the user's approval.
- **Type-checking is not testing.** Changes to capture, shortcuts,
  Accessibility, the clipboard or pasting, the models or signing need a manual
  test in the real app. Say so plainly when it has not been done.

## Working rules

- Search with `rg` before editing. Keep changes narrow; no unrelated edits.
- Work on a branch. Do not push to `main`, merge, tag or publish a release
  unless asked.
- Do not change the version, signing, notarization or release steps during
  ordinary work.
- Add a focused regression test for every bug fix that can be made
  deterministic.
- Update `docs/DESIGN.md` when a decision it describes changes.
