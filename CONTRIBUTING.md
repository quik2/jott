# Contributing to Jott

Thank you for helping. This page covers building, the rules every change must
keep, and what a good pull request looks like. For how the code fits
together, read [`docs/DESIGN.md`](docs/DESIGN.md); for open work, see
[`ROADMAP.md`](ROADMAP.md).

## Build and check

You need an Apple silicon Mac on macOS 26, Xcode 26 or its command line tools,
git, and CMake (`brew install cmake`).

```bash
make setup    # once: fetches whisper.cpp and the two model files
make          # builds build/Jott.app
make run      # builds and opens it
make check    # type-checks, runs the tests, validates plists and scripts, verify-privacy
```

`make check` must pass before you open a pull request. It needs `make setup`
to have run, because the type-check reads whisper.cpp's headers. Also run
`git diff --check`.

To keep the Microphone and Accessibility permissions across rebuilds, sign
with your own development certificate:

```bash
make CODESIGN_IDENTITY="Apple Development: Your Name (TEAMID)"
```

With the default ad-hoc signature, macOS treats each build as a new app, and
you may have to switch Jott off and on again under Privacy & Security.

## Rules a change must keep

These are not preferences. A pull request that breaks one will not be merged.

- **Everything stays on the Mac.** The app links no networking code: no
  analytics, crash reporting or remote configuration. The update helper in
  `Updater/` is the single exception, and it may talk only to the release
  host (GitHub). `make verify-privacy` enforces both: the app imports no
  networking symbols, and the helper imports no microphone, Accessibility,
  clipboard or history code. `make setup` is the only build step that uses the
  network.
- **No new permissions.** Jott asks for Microphone and Accessibility, nothing
  else. Full Disk Access is used only by the opt-in "Your texting style", only
  to read Messages' database, and only after the user grants it themselves.
  It never asks for Screen Recording and never takes screenshots.
- **What's on screen is read only one way, and never kept.** With "Use
  what's on screen" on (the default), `Sources/ScreenContext/` reads the
  focused window's title and text and the focused field's text near the
  cursor, through Accessibility, when recording starts, within a fixed time
  budget. It never reads a secure field (nothing at all while one is
  focused), Jott itself or the password managers in
  `ScreenContextPolicy.deniedBundleIdentifiers`. The text is used for that one
  dictation (names for Whisper's prompt, and the context block Polish
  sees) and is never written to history, logs, disk or test fixtures; logs
  give its size and time only. No other code reads other apps' windows.
- **The rules always run; a model may rewrite, and a broken reply is never typed.**
  The order is fixed: Whisper, then `RuleCleanup` (fillers, repeats, false
  starts), then `ReplacementRules` (the user's own "hear X, write Y"), then
  the optional Polish, then `StyleRules` (capitals and punctuation only), then,
  for personal messages once the user has learned their texting style,
  its measured habits in place of the Style's (capitals, final full stop,
  commas) and `PersonalStyleSwitches` (the user's measured spellings: "rn",
  "dont", a lower-case "i"). Everything but Polish is fixed, tested code, and a rule
  that is unsure leaves the text alone; no later step changes a replacement's
  text. Polish may let a language model running on the Mac rewrite the text
  as the user meant it, given where it goes (`Sources/Polish/`); its reply is
  typed unless the guard finds it broken (empty, an answer instead of a
  rewrite, runaway length, a replacement's text lost), and then the
  rule-cleaned text is typed. The model has no network
  access, is downloaded by the update helper only when the user clicks
  Download, and Jott types exactly the rule-cleaned text whenever Polish is
  off, missing, late or refused. A change that lets the model's text reach the
  user any other way is wrong.
- **Nothing needs an account.** No sign-in, key or server.
- **Visual restraint.** One accent colour, used sparingly and only through the
  roles in `JotUI/Theme/JotTheme.swift` (and `FlowPillPalette` in the pill).
  The accent is the user's choice, so a literal accent shade anywhere
  else is a bug: it would stay aqua when someone picks pink. New accent uses
  take an existing role; a new role is added to `JotAccentPalette`
  (`Sources/Accent/JotAccent.swift`), derived there and tested. Native
  controls where they exist. No decoration for its own sake, nothing cute.
  Sizes, colours and spacing come from the theme, never from a literal in a
  view.
- **Persisted names do not change.** UserDefaults keys, the history store and
  the bundle ID are read by installed copies; renaming them loses users' data
  and permissions.

## Seeing UI changes

The main window and setup build on their own with sample data, so you can see
a change without permissions or dictating:

```bash
JotUI/build-preview.sh --run --screen home
JotUI/build-preview.sh --run --screen settings --appearance dark
```

The script's header lists every flag (screens, data sets, Reduce Motion,
window size and more). After a build, `JotUI/scripts/shot.sh NAME [flags]`
captures the preview window to `JotUI/build/shots/NAME.png`, and
`JotUI/scripts/burst.sh` captures a sequence of frames for checking motion.

For the floating pill:

```bash
make pill-snapshots   # every state, light and dark, into build/pill-snapshots/
make pill-preview     # a stand-alone pill you can step through
```

Check light and dark, Reduce Motion and Reduce Transparency, and include
before and after images in the pull request.

## The acceptance harness

`make acceptance` builds a test variant of the app (compiled with
`JOT_ACCEPTANCE`) and drives it end to end with simulated key presses and
pill clicks, using prepared speech files in place of the microphone, then
checks the app's event log. It needs an Apple Development signing identity in
your keychain, the Microphone and Accessibility permissions for that build,
and Accessibility for the terminal you run it from, because it posts key
events. It quits any running Jott, mutes the sound output and sets your
history and settings aside for the run, then puts them all back. Run one
scenario with `ONLY=name`; the scenario names are in `Scenarios.all` in
`Tools/Acceptance/Scenarios.swift`, and the results are written to
`build/acceptance/results.json`.

Do not use the keyboard or mouse while it runs. If another app on your Mac
also listens to your dictation key, it would react to the simulated presses
too. Name it in a file called `local.mk` next to the `Makefile` (the file is
not committed) and the harness quits it for the run and reopens it afterwards:

```make
ACCEPTANCE_QUIT_APPS = part-of-its-bundle-id
```

Run it for changes to shortcuts, recording, pasting or the pill. It does not
replace trying the change by hand in the real app.

## A good pull request

- Does one thing. Unrelated clean-ups go in their own pull request.
- Says what changed and why, and links the issue if there is one.
- Adds or updates a test in `Tests/` for any behaviour that can be made
  deterministic. A new production file used by tests must be listed in
  `TEST_PRODUCTION_SOURCES` in the `Makefile` and must not import `CWhisper`.
- Says how it was tried by hand. Changes to microphone capture, shortcuts,
  Accessibility, the clipboard or pasting, the bundled models, or signing
  need a manual test in the real app; list the exact steps.
- Runs `make updater-test` for any change in `Updater/` or `Sources/Updates/`
  (it builds stand-in apps and a local server; it never contacts GitHub or
  touches your installed Jott).
- Calls out anything touching storage, permissions, the clipboard or signing.
- Includes screenshots for visual changes, with made-up content only.
- Updates `docs/DESIGN.md` when it changes a decision described there.

Never put real audio, transcripts, clipboard contents or screenshots of
personal data in tests, issues or pull requests.

## Reporting a problem

Open an issue with your Jott version (shown in Settings), macOS version, Mac
model, the microphone you use, what you expected and what happened.

## License

By contributing you agree that your work is licensed under the MIT license in
[`LICENSE`](LICENSE).
