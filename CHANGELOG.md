# Changelog

Notable changes to Jott. Versions follow `MAJOR.MINOR.PATCH`.

## Unreleased

### The island

- The pill is now the app. Click it, press ⌃⌥J or click the menu bar icon,
  and it grows in place into a search bar: "Search or tell Jott…". Esc or a
  click anywhere else folds it away, and Jott never takes over the app you
  were using.
- Three chips above the bar: your microphone, Polish, and the app you came
  from with how Jott writes there. Each opens a panel right above the bar:
  pick a mic (with a live meter), switch Polish Off, On or Max, or see the
  same sentence in Formal, Casual and Very casual and pick one. ⋯ has every
  other setting, each opening in place.
- Everything else is under ⋯ and in search: change your shortcuts by
  clicking them, "press enter" to send, voice macros, hands-free and paste
  last, and About and Quit on the last line.
- fn while the island is open folds it and dictates into your app, as
  always.
- When you tell Jott something, it shows "Reading…" until it knows what you
  meant, instead of jumping to things you said. If it can't read the line in
  time it says so, with Try again.
- Rebuilt copies of Jott keep their Accessibility and Microphone permission
  (builds are signed with your developer certificate when you have one).
- Typing finds things at once: a setting shows up already open with its
  control, what you said shows with its app and time (Return pastes it back,
  ⌘C copies), and a name Jott doesn't know can be added to your words.
- Tell Jott things in plain words in the same field: "jott not jot",
  "formal in email", "turn the sounds off". Polish reads the line on your Mac
  and shows the change; Return makes it and the bar says what changed, with
  Undo. If Jott can't do it yet, it says so instead of guessing.
- The moment you press fn the pill shows bars that move with your voice;
  while Polish works a soft sheen runs across it.
- No check mark after every dictation. The pill only speaks up when your
  words would be lost ("Copied ⌘V") or something failed ("Didn't catch that
  · Retry"), and it never shows what you said on its own, in case your screen
  is shared.
- The resting pill shows a small dot when Jott can't work and a lock when
  another app has locked the keyboard.
- Clicks just next to the pill open it too, and Jott does nothing in the
  background while you're not using it.

## 0.4.0 - 2026-12-10

### Setup

- Setup starts Polish's download (4.7 GB) by itself as soon as it opens, so
  it is usually ready when setup is. You can dictate while it runs, and
  cancel it on "Make it yours" or the Writing page.

### Jot is now Jott

- The app is called Jott. Your history, recordings, learned texting style,
  downloaded Polish models and settings come along: the first launch moves
  the old `Application Support/Jot` folder to `Application Support/Jott`
  (a rename, so nothing is downloaded again), and settings and permissions
  stay with the same bundle ID. Quit the old app before opening Jott.

### Settings

- Settings opens over the main window, which blurs behind it, with four
  sections in a sidebar: General (shortcuts, including the hands-free one,
  sounds, open at login), Look, Microphone, and Privacy & data. Open it from
  the sidebar's Settings, ⌘, the menu bar or the pill; close it with Esc,
  its ×, or a click outside it.
- The Style page is now Writing, in the main window's sidebar: Polish, "Use
  what's on screen", your texting style, and the style for each kind of app.
- Look shows your choices on a small screen: the accent and appearance on a
  miniature Jott window, and the pill where it sits. Click a spot to move it.
- Opening Settings no longer turns on the microphone, which switched
  Bluetooth headphones such as AirPods to call mode and cut your music.
  Microphone has a Test button instead: five seconds, or until you click
  Stop, then it says whether Jott heard you.
- Privacy & data starts with one plain summary of what stays on your Mac.
  Updates have "Check Now"; the switch is under Advanced.
- The version and credits sit small at the bottom of the Settings sidebar;
  the About section is gone.
- An expanded History row shows the names Jott read on screen and listened
  for ("From screen: Maya, Priya"), for dictations since Jott started. They
  are kept in memory only.

### Setup

- A new, optional "Make it yours" step: learn your texting style, "Use
  what's on screen", Polish's model download (with its size), and a tip that
  the pill can be dragged. The Accessibility step now says Jott also reads the
  text around your cursor. The "Try it" step no longer keeps the microphone
  open while you are not dictating.

### What's on screen

- Names come out spelled the way they are on screen. When you start
  dictating, Jott reads the text around your cursor in that app through
  Accessibility (the conversation, the window's title and what you have
  already typed): names, product terms and @handles from it join your
  Dictionary words in Whisper's prompt, and Polish sees the conversation for
  spelling and tone (it still cannot add anything to what you said). It is
  used for that one dictation and never saved; password fields, password
  managers and the Keychain are never read. Writing > "Use what's
  on screen" turns it off.

### The pill

- Drag the pill to any of six spots: the top or bottom of the screen, left,
  centre or right. It snaps to the nearest spot and stays there; cards and
  hints open toward the middle of the screen. Also in Settings > Look, and "Reset to bottom centre" in the pill's right-click menu.
- The pill is always dark glass. It no longer turns white over a bright
  window, after switching between full-screen Spaces, or in Light mode.
- Opening and closing stay centred: the bars no longer slide to the bottom
  right as the pill shrinks back to rest.

### Your texting style

- Optional, on the Writing page: "Learn my texting style" reads the messages you
  sent in Messages, once and on this Mac, and learns how you text (capitals,
  full stops, abbreviations such as "rn", your emoji, how long your messages
  are). Dictations into messaging apps then follow it: fixed rules apply
  your formatting habits ("dont", a lower-case "i", no final full stop, no
  commas) after Style, with Polish on or off. Words you said are never
  swapped for your slang ("you" stays "you"); your abbreviations and a few
  of your own messages are used only for replies you ask Jott to write.
  Your replacements and Dictionary words are never changed by it.
- Jott keeps only a short summary and a few hundred of your own short messages
  as examples, in `Application Support/Jott/Style/`; messages with money,
  codes, links, addresses or phone numbers are never kept. "Show examples"
  lets you remove any; "Forget my style" deletes it all.
- Reading Messages needs Full Disk Access, which you turn on yourself. "Allow
  access" opens the right place in System Settings with Jott's icon in a small
  panel beside it: drag it into the list, switch it on, and Jott starts
  learning by itself, even if macOS makes Jott restart first. Jott never asks
  on its own. Received messages are never read.

### Replies

- Say "respond", "reply", "answer him" or "tell her I'm down but at 7" in a
  conversation, on the same key, and Polish writes the message you would
  send: a reply to what was said, in your voice and texting style, about as
  short as you text. Jott itself decides whether your words can be a
  request: only in Messages, work chat and email, and only a short
  instruction to write ("respond", "tell her…"). Anything long, anything
  addressed to the reader ("tell me when you're outside") and anything in
  another app is typed as you said it, whatever the model thinks.
- In Messages, Jott now reads who said what (your messages on the right,
  everyone else's on the left, with their names in a group chat), so Polish
  sees "Maya: …" and "Me: …" instead of bare text.
- A reply that is chatter ("Here's a reply:"), several options, in quotes,
  or late types nothing, and the pill says "Couldn't write the reply.
  Nothing was typed." A bare "respond" is never typed.
- Polish with Max no longer sometimes types the rule-cleaned text after
  writing empty thought channels over and over.

### Polish

- Long dictations (120 words or more) come out in paragraphs, and a "So"
  or "And" that only carries speech from one sentence to the next is
  dropped, as Wispr Flow does.
- Polish's guard now refuses a rewrite that drops most of what you said, so
  an instruction you dictated is typed, never answered.
- Say "one, … two, … three" (or "first … second", "number one", "bullet
  point") and Polish writes a numbered or bulleted list. Jott finds the list
  itself, tells the model how many items, and writes the list by code if the
  model doesn't.
- Your earlier texts in an app now give Polish only the names and terms you
  typed there, for spelling. Whole texts were copied: their format (prose
  over a spoken list) and, in messages, your slang.

- An optional step after the rules: Polish lets an AI model that runs on the
  Mac (Gemma 4 E4B through llama.cpp, in the app's own process) write what
  you meant to type. Settings > Polish: Off, On or Max (Gemma 4 12B, on Macs
  with 32 GB of memory). It is on for new installs but does nothing until
  you click Download (4.7 GB; Max 7.5 GB); until then Jott works exactly as
  before.
- The model is briefed like an editor and given the context of each
  dictation: the app and the kind of place it is (a text to a friend, work
  chat, an email, a prompt for an AI or code, a document), what is on screen
  there (the window's title, names, the conversation, the field's draft),
  the names and terms you dictated into that app before (from History,
  never codes, links or money), and your Dictionary. It fixes misheard names
  and words from that context, drops fillers ("like", "you know", "I
  mean"…) and false starts, applies your corrections, and punctuates,
  paragraphs and lists the way the place calls for, in your words.
- Its reply is typed unless it is broken: empty, an answer to what you said
  instead of your text, far longer or shorter than what you said, or a
  Dictionary replacement changed. Then the rule-cleaned text is typed.
- Polish has a deadline (1 s plus 12 ms a word from when it starts; 2 s plus
  25 ms a word for Max; at most 5 s); a late reply is dropped and the rule-cleaned text typed. Whisper and
  the model take turns on the GPU. History shows what Polish did and how long
  it took in each row's timings; the original text stays under "Original".
  Retry in history goes through Polish too, like a dictation into the
  row's app.
- The model is downloaded by the update helper (`JotUpdater fetch-model`),
  from Hugging Face files pinned by URL and SHA-256, resumably, with a free
  space check. The app still contains no networking code and names no model
  host (`make verify-privacy`).
- whisper.cpp and llama.cpp now share one ggml, llama.cpp's
  (`make verify-engines`); Whisper's text is unchanged on the test set and it
  runs about 3 to 10% slower with this ggml.
- Polish is faster with the same text: it also drafts from what you said
  (a rewrite is mostly a copy), processes the app and screen context while
  you speak, and keeps the context between the pieces of a long dictation.
  Max takes about 1.2 s instead of 1.7 s for 21 to 80 words, On about 0.4 s.
- Polish's model stays loaded whenever Polish is on and installed (from
  launch and after waking) instead of being freed after five idle minutes,
  so a dictation after a pause is polished. It is freed when macOS is short
  of memory and loaded again later. A dictation that finds it not ready is
  typed at once instead of waiting out the deadline.
- When Polish cannot finish in time it says so early instead of waiting out
  the deadline, and a long dictation keeps the pieces that were done.
- Quitting with Polish's model loaded no longer crashes.
- `make polish-eval` runs the real Polish code, context included, over a
  JSONL file of your own and prints the scores Polish was measured with;
  `make site-check` runs the landing site's demos and variants of them and
  says which pass.

### Updates

- Jott keeps itself up to date. Once a day a small helper inside the app
  (`Contents/Helpers/JotUpdater`) asks GitHub for the latest release,
  downloads it, checks that it is signed by the same developer and notarized,
  and installs it when you restart Jott or at its next launch, never during a
  dictation. If a new version does not start, Jott goes back to the one you
  had.
- Settings > Privacy & data has a "Keep Jott up to date" switch and one line saying
  where updates stand; the menu bar menu shows "Restart to Update" when one is
  ready.
- The app itself still has no networking code; only the helper talks to
  GitHub, and it sends nothing about you. `make verify-privacy` checks both.
- Releases are made with `Tools/release.sh` (`make release`).

### New icon

- Jott has a new icon: one handwritten ink stroke and an aqua dot on a cream
  tile. The menu bar icon is the same mark; while Jott listens it turns into a
  filled tile with the mark cut out.

## 0.3.0 - 2026-12-07

The first public release.

### Dictation

- Hold fn (or another key you choose), speak, and let go: the text is typed
  into the app in front.
- Press Space while holding the key to keep listening hands-free; press the
  key again to finish. A hands-free shortcut and a click on the pill also
  work.
- A floating pill above the Dock shows when Jott is listening and working, with
  cancel and finish buttons in hands-free.
- You can start a new dictation while the last one is still being
  transcribed; results are typed one at a time, in the order you finished
  them, each into the app that was in front when you let go. If another app
  is in front by then, the text is left on the clipboard instead.
- Cancel by mistake and Undo brings the dictation back for a few seconds.
- "Paste last dictation": a shortcut that types your most recent dictation
  again.
- A quick tap of the key does nothing, and the first few times Jott shows how
  to hold it.

### Speech to text

- Whisper large-v3-turbo (whisper.cpp v1.9.2) with Silero voice detection,
  running on the Mac. About half a second for a sentence on Apple silicon.
- Filler words, repeats and false starts are removed by fixed rules. There is
  no language model.
- Common phrases Whisper invents from background sound, such as "Thank you.",
  are dropped when the signs show they were not spoken.
- Microphone set to Automatic uses the built-in microphone rather than a
  Bluetooth headset, which would cut off the start of each dictation.

### Dictionary and Style

- Dictionary: names and terms Jott should spell your way.
- Replacements: when Jott hears one thing, it writes another.
- Style: Formal, Casual or Very casual for personal messages, work messages,
  email and everything else, chosen by the app you are typing into. A style
  changes capitals and punctuation only.

### Appearance

- An Appearance button at the top right of the Jott window: Light, Dark or
  System for Jott's windows. The floating pill always follows the system.
- Settings > Appearance > Accent colour: Lagoon (the default), seven other
  presets, or any colour from the system colour picker. It changes buttons,
  highlights, the setup and the pill at once. Jott adjusts its shades so
  text in the accent stays readable in light and dark.

### History

- Recent dictations on the Home page, searchable, kept for 1 day, 7 days (the
  default), 30 days or forever.
- Each dictation keeps what Whisper heard next to what was typed.
- A dictation that came out empty can be tried again.
- Recordings are kept only for the 20 newest dictations and for any that can
  still be tried again, so history stays small on disk.

### Privacy

- No networking code, no account, no analytics, no update check.
- Two permissions only: Microphone and Accessibility. Never Screen
  Recording.
- Audio, transcripts and settings stay in your user folder.

### Requirements

- A Mac with Apple silicon and macOS 26 or later.
