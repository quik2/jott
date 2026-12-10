<p align="center">
  <img src="Branding/out/AppIcon-1024.png" width="128" height="128" alt="Jott icon">
</p>

<h1 align="center">Jott</h1>

<p align="center">
  Say it messy. Send it clean.<br>
  Dictation for your Mac that never leaves your Mac.
</p>

Talk instead of typing, anywhere: a text, a Slack reply, an email, a document,
a prompt for Claude or a coding agent in the terminal. Hold a key, say it the
way it comes to you, let go, and Jott types it, cleaned up, wherever your cursor
is. Just jott it. Speech is turned into text on the Mac itself, so there is no
account, no subscription and nothing uploaded. Jott is free and open source.

## What it does

- **Hold to talk.** Hold fn (or a key you choose) and think out loud; let go
  and the text appears where your cursor is. Press Space while holding to keep
  listening hands-free, then press the key again to finish.
- **Fast.** A sentence is transcribed in about half a second on an Apple
  silicon Mac.
- **Tidies, never rewrites.** Filler words, repeated words and false starts are
  removed by a fixed set of rules, every time.
- **Polish (optional).** An AI model that runs on your Mac (Gemma 4) then
  writes what you meant to type: it knows which app the text goes to, what
  is on screen there and the names and terms you have typed there before,
  so it fixes misheard names and words, drops fillers and false starts,
  applies your corrections, and punctuates and paragraphs the way the place
  calls for, in your words. Say "one, … two, … three" and you get a
  numbered list. A reply that is broken (empty, an answer
  instead of your text, far too long or short) is thrown away for the
  rule-cleaned text. The model (4.7 GB) downloads in the background as soon
  as setup opens; you can dictate meanwhile. With Polish off, Jott works exactly as without it. Don't like a
  rewrite? Press ⌘Z, then the "Paste last dictation" shortcut within a
  minute, and Jott types your own words, only rule-cleaned.
- **Replies in your voice (with Polish).** In a conversation, say
  "respond", "reply" or "tell her I'm down but at 7" on the same key, and
  Jott writes the message you would send, from the conversation on screen
  (in Messages it knows who said what) and in the voice of your texts. Anything
  else you say is typed as before. If no reply can be written in time,
  nothing is typed and the pill says so.
- **Your texting style (optional).** Jott can learn, on your Mac, how you
  format the messages you send (a capital first letter or not, a period at
  the end, commas), and applies it to texts you dictate into Messages and
  other messaging apps, with or without Polish. What it measures with
  confidence wins over the Style you chose for personal messages. Your
  words stay yours: it never swaps a word you said for your slang. Replies
  you ask Jott to write take the voice of your texts.
- **Style by app.** Choose Formal, Casual or Very casual for personal messages,
  work messages, email, AI and code, and everything else. A style sets
  capitals and punctuation.
- **Dictionary.** Names and terms Jott should always spell your way, and
  replacements: when Jott hears one thing, it writes another (a name it gets
  wrong, or an address or reply you say often).
- **History.** Recent dictations, searchable, kept on the Mac for a week by
  default. Each one keeps what you actually said next to what was typed, and a
  dictation that came out empty can be tried again.
- **Yours.** Pick an accent colour (Lagoon by default, seven presets or any
  colour) in Settings, and keep Jott's windows light, dark or with the system
  from the button at the top right of the window.
- **Types like you would.** The text joins what is already in the field: a
  space after "Thanks", lower case in the middle of a sentence, no space
  before a full stop. Lists become real lists in Slack, Notion, Linear, Mail
  and browser editors, and a terminal always gets a single line.
- **Forgiving.** Cancel by mistake and you have a few seconds to undo it. A
  shortcut of your choice types the last dictation again.

## Privacy

Dictation, history and settings never leave your Mac. There is no account,
no analytics and no networking code in the app.

- **Two permissions.** Microphone, to hear you, and Accessibility, to type the
  result and read the text around your cursor. Never Screen Recording, never
  screenshots.
- **What's on screen (on by default).** When you start dictating, Jott reads
  the window you are typing into (the conversation or document, its title,
  what is already in the field) so names come out spelled as they are on
  screen and Polish can match the conversation. Right before it types, it
  also reads the few characters on either side of the cursor, to join the
  text to them. It is used for that one dictation and never written to
  history, logs or disk. Password fields,
  password managers and the Keychain are never read. Turn it off on the
  Writing page.
- **Your texting style (off until you ask).** "Learn my texting style" reads
  the messages you sent in Messages, once, on this Mac, and keeps a short
  summary plus a few hundred of your short messages as examples. It needs
  Full Disk Access, which you grant yourself; received messages are never
  read, and messages with money, codes, links, addresses or phone numbers are
  never kept. "Forget my style" deletes all of it.
- **Updates.** One small helper (`Jott.app/Contents/Helpers/JotUpdater`) asks
  GitHub once a day for a newer release, checks that it is signed by the same
  developer and notarized by Apple, and installs it. It sends nothing about
  you. It also downloads Polish's model (setup starts it; Writing can cancel it). Turn updates
  off in Settings > Privacy & data > Advanced. Builds you make yourself have
  no update source.

`make verify-privacy` checks these claims: it fails if the app links any
networking code or if the helper links any microphone, Accessibility,
clipboard or history code.

## Install

Jott needs a Mac with Apple silicon running macOS 26 or later.

1. Download Jott from [tryjott.com](https://tryjott.com).
2. Open the download and drag Jott to Applications.
3. Open Jott from Applications.
4. Follow the steps: allow the microphone, switch Jott on under
   Accessibility, and try your first dictation. It takes about a minute.

Releases are signed and notarized by Apple, so macOS only asks once whether
to open an app from the internet. Polish's model downloads in the background
if you choose it, and Jott works while it does.

## Build it yourself

You need an Apple silicon Mac on macOS 26, Xcode 26 or its command line tools,
git, and CMake (`brew install cmake`). Allow about 3 GB of disk.

```bash
git clone <this repository's URL>
cd jott
make setup    # once: fetches whisper.cpp, llama.cpp and the speech models (about 900 MB)
make          # builds build/Jott.app
make check    # type-checks, runs the tests, checks plists, scripts and privacy
make run      # builds and opens it
```

`make setup` is the only step that uses the network. It downloads whisper.cpp
and llama.cpp at pinned versions and two model files, and checks each model
against a known checksum.

A copy you build yourself is not signed with a Developer ID. It works, but macOS
ties the Accessibility permission to the app's signature, so you may have to
switch Jott off and on again under Privacy & Security > Accessibility after a
rebuild. Signing with your own development certificate avoids that:

```bash
make CODESIGN_IDENTITY="Apple Development: Your Name (TEAMID)"
```

To give the app your own identifier, pass `BUNDLE_ID=com.example.jot` (the
default is set at the top of the `Makefile`).

Please run `make check` and `git diff --check` before sending a change;
[`CONTRIBUTING.md`](CONTRIBUTING.md) has the rules every change keeps.

## Finding your way around

| Folder | What is in it |
|---|---|
| `Sources/` | The app: recording, the Whisper engine, cleanup and style rules, pasting, history, the menu bar and the floating pill |
| `JotUI/` | The main window and the setup flow, in SwiftUI. It also builds on its own as a preview with sample data: `JotUI/build-preview.sh --run` |
| `Updater/` | The update helper, which also downloads Polish's model; the only code that uses the network |
| `Tests/` | Unit tests for the rules, the engine settings and the pill's maths |
| `Tools/` | Setup, packaging, the end-to-end acceptance harness and small command-line tools |
| `Branding/` | The icon, menu bar images, installer background and web icons, and the code that draws them |
| `docs/` | Design notes: why things are built the way they are |

Start with [`docs/DESIGN.md`](docs/DESIGN.md) for how the pieces fit, and
[`ROADMAP.md`](ROADMAP.md) for what is open. Building a release is described in
[`DISTRIBUTING.md`](DISTRIBUTING.md).

## Credits

Jott is built on:

- [whisper.cpp](https://github.com/ggml-org/whisper.cpp) by Georgi Gerganov and
  contributors
- [llama.cpp](https://github.com/ggml-org/llama.cpp) by Georgi Gerganov and
  contributors, for the optional Polish step
- the Whisper large-v3-turbo model by OpenAI
- Google's Gemma 4 models (Apache-2.0), downloaded only if you turn Polish on
- the Silero voice activity detector
- the Figtree typeface by Erik Kennedy

## License

MIT. See [`LICENSE`](LICENSE).
