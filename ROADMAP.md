# Roadmap

What is known to be imperfect, what could come next, and what still needs
trying on more Macs. Anything here is open for a pull request; if it changes
behaviour, open an issue first so the approach can be agreed. Every item must
keep the rules in [`CONTRIBUTING.md`](CONTRIBUTING.md): on-device only, no
new permissions, the rules always run, and a model may only polish their
result through the projection and the meaning guard.

## Known limits

- **English only.** `WhisperSettings.language` is fixed to `en`, and the
  cleanup and style rules are written for English.
- **The Dictionary is a strong hint, not a guarantee.** Whisper is shown the
  terms in its prompt and usually spells them as written (96.8% to 100% on
  synthetic tests), but nothing forces it: a word said unclearly can still
  come out as a sound-alike, and a short name like "Jot" is the easiest to
  lose. Only the first 40 terms (400 characters) are used. A term that is
  also an ordinary word ("Slack", "Linear") is sometimes capitalised where
  the ordinary word was meant. The measurements are on synthetic voices and
  one person's recordings, none of which say "Jot"; more real voices would
  help (`make vocabulary-bench`, `docs/DESIGN.md`).
- **Invented phrases still get through sometimes.** The stock-phrase filter is
  tuned never to drop real speech. On synthetic tests, 5 of 12 phrases Whisper
  invented from non-speech still pass: for example "Bye." after some chords
  (Whisper is too sure of its first word) and a lone "you" (a single token
  leaves nothing to judge). See `docs/DESIGN.md`.
- **The Replacements "Write" field is one line.** A replacement whose text
  contains a line break works if stored, but it cannot be typed in the window;
  longer text scrolls sideways. A field that grows with its text sat a few
  points off the other field's baseline, which is why it is one line today.
- **Web apps count as "everything else".** Style is chosen from the
  frontmost app's bundle identifier only, so a mail or chat site in a browser
  gets the browser's style. Telling them apart would mean reading the
  browser's address, which Jot does not do.
- **Self-corrections are typed as said, unless Polish applies them.** The
  rules leave "Tuesday, no wait, Wednesday" alone; they cannot tell a
  correction from a sentence. Polish (E4B) applies an explicit correction when
  the guard can see it is one, but never one that drops a negation.
- **Polish is measured on one person's dictations.** Its numbers (docs/DESIGN.md,
  "Polish") come from 300 held-out dictations of one English speaker and 18
  synthetic traps. Max (Gemma 4 12B) is slower and was not measured on the
  full set.
- **Polish's Dictionary rule is strict.** A word becomes a Dictionary term only
  when it sounds or is spelled like it, so some real mis-hearings ("chachi
  PT" for ChatGPT) are left as heard rather than risk "what not" becoming
  "Notion".
- **Some settings have no control in the window.** These still work with
  their stored values: voice macros, pressing Enter after a dictation, sound
  volume, keeping dictations in clipboard history, muting audio while
  dictating, and a start delay. The hands-free shortcut can be changed only
  from the menu bar. Each needs a decision: a quiet control in Settings, or
  removal.
- **The notice card can move under the pointer.** A card such as "Dictation
  cancelled / Undo" sits on the pill, and when the pill shrinks back to rest
  the card moves with it, so a click on Undo in that instant can miss.
- **"Err", "Eh" and "Ah" are left in.** Cleanup removes "um", "uh", "uhm",
  "er" and "erm", but not these spellings Whisper sometimes uses for a spoken
  "er".
- **Apple silicon and macOS 26 only.** whisper.cpp is built for arm64, and the
  window uses Liquid Glass.
- **The first launch on a Mac takes about 10 seconds** before the first
  dictation can finish, while Metal compiles its shaders. Later launches are
  quick.
- **Updates need a Developer ID release.** Development and ad-hoc builds
  never update; copies from a disk image update once a release made with
  `Tools/release.sh` is installed. A Jot that cannot replace itself (run from
  the disk image or Downloads, or installed by another user) says so and
  links to the releases page.

## Ideas not built

- **Pause music while dictating.** Jot can mute audio output during a
  dictation; pausing whatever is playing, and resuming it after, would be
  kinder. It must use only local system interfaces.
- **Spoken "new line" and "new paragraph".** A trailing "press enter" is
  already recognised (`AppState.parseTranscriptCommands`); line breaks in
  the middle of a dictation are not.
- **Match capitalisation to the text around the cursor**, so a dictation in
  the middle of a sentence does not start with a capital. "Use what's on
  screen" already reads the focused field's text near the cursor
  (`ScreenContext.draft`); Style would need the cursor's position in it too.
- **Other languages.** The bundled model is multilingual. A language setting
  would also need per-language cleanup rules, or cleanup turned off for
  languages without them.
- **A clearer microphone menu.** The menu bar says "Automatic" without naming
  the microphone it picks; show "Automatic (name)" as Settings does, and mark
  Bluetooth inputs.

## Needs testing on other hardware

Jot has been tried on few Macs so far. Reports from other setups are welcome,
especially:

- M1 Macs and Macs with 8 GB of memory: transcription time and memory use
  with the large model.
- Macs with no built-in microphone (Mac mini, Mac Studio, a laptop with its
  lid closed), where Automatic falls back to the system default.
- Bluetooth headsets, including ones other than AirPods, both on Automatic
  and chosen by name.
- USB and audio-interface microphones, and unplugging one mid-dictation.
- Keyboard layouts other than US English, for the paste keystroke and for
  shortcut keycaps.
- The pill on several displays, in full-screen apps, and with Stage Manager.
- Reduce Motion, Reduce Transparency and Increase Contrast.
- Pasting into a password field, where macOS blocks synthetic keystrokes and
  Jot should leave the text on the clipboard instead.
- **The first real update**, from one notarized release to the next: that
  Xcode's Developer ID export and the notary service accept the nested
  helper, that GitHub still redirects downloads to the hosts in
  `UpdaterHosts`, and that macOS lets the helper replace the app in
  /Applications for a standard and an administrator account.
