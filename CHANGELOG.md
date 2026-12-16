# Changelog

This is a plain-language record of work since the last release. Unreleased work
is not a promise that a reported issue is fixed or that a build is on a device.
Current limitations and verification requirements live in [KNOWN-ISSUES.md](KNOWN-ISSUES.md).

## Unreleased

Nothing yet.

## v1.2 — 2026-12-15 (submitted for review)

Version: `1.2` (build `367`). Engine: `obadh_engine 1.1.0`.
Prepared, uploaded and submitted for App Review: 2026-12-15, set to release
automatically on approval. App Store publication date: pending.
Tag: `v1.2` (annotated).
Tested source commit: `bd595dd311b10fc2284243fca1aaca0256d2921a`, the last
commit of [PR #29](https://github.com/unmukto-org/obadh-ios/pull/29). Its tree
is identical to `5f2bca8`, the squash merge on `main`.
Comparison: [v1.1…v1.2](https://github.com/unmukto-org/obadh-ios/compare/v1.1...v1.2).
This metadata is recorded in a documentation commit after the tagged archive
source; the tag and binary continue to identify the tested source above.

### Release verification

- **Archive.** Release archive of build 367 from the tested commit, made with
  Xcode 27.3. Its new Metal Toolchain component had to be downloaded once
  before the archive would build. Both bundles report `1.2 (367)`. The iOS
  KLIPY key is present in the app and the extension. All six model files match
  `models.lock`. The Release executables contain no DEBUG markers, against 7 in
  the Debug extension as a positive control. The undefined required-reason API
  symbols are identical to 1.1 (329), so both privacy manifests stay as they
  were. The app declares no non-exempt encryption.
- **Upload.** `xcodebuild -exportArchive` with the App Store Connect upload
  destination reported **Upload succeeded** on 2026-12-15. After processing,
  the build's icon files were byte-identical to 329's. Build 367 was attached
  to version 1.2 and submitted for App Review the same evening, set to release
  automatically.
- **Simulator** (iPhone 17 Pro, iOS 27.2, tested commit):
  - SwiftPM: 354 tests passed.
  - Release engine tests: 39 passed.
  - Lifecycle: 262 passed, 2 skipped.
  - Voice: 37 passed.
  - UI: 17 of 22 passed in the full run. The two presentation-geometry
    failures (616.0 against 614.67) fail the same way on 1.1 (KI-001).
    `testReturnActionOnNativeTextField` is KI-005. The swiped-sentence test
    needs the DEBUG swipe switch, and it passes once the switch is written
    while Obadh is the presented keyboard. The photo-theme test assumed no
    image model; this commit fixes it, and it now passes.
- **Picker.** The Release Messages scenes for emoji search (English and Bangla)
  and the GIF panel pass. The emoji panel offers "GIFs and stickers" and Back
  to typing. Bangla search for `phul` shows ফুল with flower results.
- **iPhone 16 Pro Max, iOS 27.2.1** (Debug UI-test build):
  - The address-field swipe test passed 8 of 8 iterations.
  - The swiped-sentence test passed in every iteration where the phone was
    free.
  - Spacebar drag, smileys, native Return, landscape switching and the
    typing-sound setting passed.
  - Every other failure came from the phone being in use during the run, or
    from KI-001 and KI-005 above.
  - No Obadh crash or jetsam reports appeared.
  - The learned words were backed up first and restored afterwards (SHA-256
    match). Release 367 was left installed.
- **iPad.** Not repeated for 367. The iPad Pro M4 checks of the 1.2 work
  are in the 2026-12-13 entry below: typing timing against 1.1, and Full
  Access off with Clear Learned Words. Since then the branch has taken engine
  1.1.0, the settings wording and the picker changes.
- **Not measured:** the KI-014 swipe timing on hardware. The Instruments
  recording did not save.

### Release notes

The suggestion bar uses the sentence so far to order corrections and suggest the
next word. Swipe typing uses that context to choose a word. Bangla emoji
suggestions match phrases such as শুভ জন্মদিন. When you first use this version,
Obadh clears learned words saved by earlier versions.

### Engine

- The keyboard uses obadh_engine 1.1.0 and its pinned model set. The language model
  scores rare words in groups of eight, preserving suggestion order and scores.

### 2026-12-13: iPad typing measurement

- With Obadh 1.1 and engine 1.0.1 on an iPad Pro M4, space-to-bar median is
  2.93 and 2.03 ms respectively. The 99th percentiles are 3.60 and 3.62 ms.
  This is one matched run per build with 37 spaces each. [Timing details](docs/typing-timing.md#ipad-pro-m4)
- With Full Access off on that iPad, the keyboard reads the shared store and
  learns in memory. Clear Learned Words succeeds from the app.

### 2026-12-12: Work done while the finger is down

- A held space asks for its next words before the release. When the open
  word's commit is settled (its ranking has arrived), the space's touch-down
  queues the next-words query for the text the release will leave; the
  release's own query still runs and alone updates the bar, and finds the list
  made. With real touches on the iPhone 17 simulator, from the space's handler
  to the bar updated, held 83 ms: 4.35 ms at the median, 7.58 ms at the 95th
  percentile and 9.83 ms at the 99th, against 6.47, 9.26 and 11.55 ms in
  Obadh 1.1 in the same interleaved session; held 33 ms: 2.60, 4.14 and
  4.52 ms against 5.38, 8.18 and 9.77 ms. A release 0.5 ms after the
  touch-down, which no finger makes, finds the prefetch running and waits for
  it: 8.39, 9.70 and 10.68 ms against 3.33, 4.31 and 5.35 ms. A slide off the
  bar, its cursor drag, another key's touch, a change in the field and the
  release drop a prefetch the engine queue has not started; the bar shows the
  same words with and without it (docs/typing-timing.md).
- Signposts attribute a tapped space's 12.8 ms to the bar with engine 1.0.1:
  10.8 ms is `obadh_session_suggest` making the next-word list at the word
  boundary; nothing app-side waits ahead of it. This corrects
  docs/typing-timing.md, which put about 2 ms of engine work behind each
  space from a thread sample. DEBUG builds emit `typing-path` signposts for
  every hop from a key to the bar (docs/typing-timing.md).
- A swipe's context work happens while the finger draws. For each context
  the finger-up will read (its own, and the look-back ones after the other
  readings of the swipe before it), the engine queue scores one word of each
  of obadh-lm's rarer-word bands, which makes the session step the model and
  compute the band normalisers it keeps for the last four contexts. The
  finger-up finds them kept. On the iPhone 17 simulator, finger-up to the
  word: 4.0 to 4.2 ms at the median and 8.5 to 10.0 ms at the 99th percentile
  over three runs, against 4.5 to 4.8 ms and 9.5 to 11.1 ms for Obadh 1.1 in
  the same session, and 11.8 to 12.2 ms and 17.5 to 19.1 ms asked at the
  finger-up. The swipe's start costs the main thread about 0.1 ms more. A key
  touched meanwhile drops what has not started. Over the 63,593 test swipes
  every reading is the same (`swipe-eval sentences --prepare contexts`;
  KNOWN-ISSUES KI-014, docs/swipe-typing.md).

### 2026-12-12: Engine 1.0.1

- The keyboard builds on obadh_engine 1.0.1 from crates.io: the same C ABI 4
  and model files (`models.lock` unchanged), faster ranking and scoring, and
  the same answers as 1.0.0. Checked here: the transliteration of the 199,961
  romanization benchmark inputs, every reading of the swipe test split (63,593
  swipes; first choice 88.83%, top three 94.08%), the model fingerprint, and
  the shared typing cases, unchanged at tag v1.0.1. The swipe vocabulary's
  metadata names 1.0.1; its bytes are unchanged.
- A letter's ranking fits its budget. On the iPhone 17 simulator, engine in
  Release, it takes 0.9 ms at the median and 3.1 ms at the 99th percentile
  (`EngineBudgetTests`, budget 8 ms), against 3.4 ms and 8.6 ms with 1.0.0
  (December 11). A space (the word learned, then the next words) takes 3.4 ms
  and 4.1 to 5.7 ms. In the keyboard a letter's candidates reach the bar in
  4.9 ms at the median and 9.7 ms at the 99th percentile, against 6.0 ms and
  19.2 ms in Obadh 1.1 (docs/typing-timing.md).
- After a space the next words reach the bar in 11.1 ms at the median and
  14.2 ms at the 99th percentile, against 2.5 ms and 5.4 ms in 1.1 (12.8 ms and
  16.6 ms with 1.0.0). The main thread is held 0.4 ms in all three.
- A swipe is about 15% faster at the median and still slower than in 1.1: from
  finger-up to the word 11.8 to 12.2 ms at the median and 17.5 to 19.1 ms at
  the 99th percentile, against 14.4 ms and 20.1 to 20.4 ms with 1.0.0 and 3.4
  to 4.4 ms and 7.8 to 11.3 ms in 1.1, with the runs interleaved on one
  simulator. KNOWN-ISSUES KI-014 stays open for the swipe; its letter-ranking
  half is met by the numbers above.
- Opening the model takes 80 to 84 ms at the median, and 86 to 147 ms the
  first time in a process (`EngineBudgetTests`, budget 150 ms), as with 1.0.0.
  Over a run of typing and swiping in a Debug build the keyboard's footprint
  peaks at 48.1 MB, against 47.3 MB with 1.0.0 and 44.3 MB in 1.1.
- Not measured on a device.

### 2026-12-11: Engine 1.0.0

- The keyboard runs on obadh_engine 1.0.0 from crates.io, C ABI 4, with no
  compatibility path for the 0.x ABI. One model handle is opened off the main
  thread when the keyboard loads; the literal and smileys work before it opens
  and without it.
- The engine's six model files (the lexicon, loanwords, the learned
  transliteration model, the ranker, the obadh-lm word model and the word
  emoji) are fetched at build time from Hugging Face at the commits
  `models.lock` pins, checked by SHA-256, and bundled. They are not in git.
  The n-gram autosuggest file and the inline Bangla emoji index are gone.
- Suggestions follow the order the engine's ranker learned, with the literal
  first. Auto-insert keeps its thresholds and reads the generator's own order.
- Next words come from obadh-lm after the text before the cursor, wherever the
  cursor is; cursor moves and host edits keep the engine session in step.
- Word and phrase emoji come from the engine. An emoji for the open word alone
  replaces it; an emoji for a phrase follows it (শুভ জন্মদিন 🎂), and the open
  word is learned once, as typed.
- Smileys stay as typed, at space, Return and punctuation, with their emoji
  offered in the bar; the automatic swap to the emoji is removed. `<৩` stays
  `<৩`, with ❤️ offered.
- Learning uses the engine's events (typed, kept automatically, tapped, kept
  explicitly, undone) with receipts: undoing an automatic replacement takes
  back what it taught, and so does backspace right after a swipe. Learned data
  is one store in the App Group beside a clear marker, so Clear Learned Words
  applies to a running keyboard at once and cleared words never come back.
- Words learned by earlier releases (the learned-word list and the
  autosuggest snapshot) are not carried over: they do not import into the
  engine's store and are deleted once.
- A commit applies only a correction or exact loanword the bar shows,
  including when the open word's emoji takes the last slot. A commit that
  arrives before any answer applies an exact loanword only, so the word does
  not depend on typing speed.
- A word past the engine's bound on one word's keys (64 letters or 256 bytes)
  keeps its literal and commits it as typed, without ranking or correction.
- What the engine is given follows three gates, with 1.1's reach: reading
  (sync, next words, a swipe's context) in any field Obadh composes Bangla in,
  ranking where correction is allowed, learning in ordinary text. A secure
  field gives the engine nothing, and the first sync in a field reads that
  field. In an email, URL, password or ASCII field a letter asks the host for
  nothing; as in 1.1, only a key that may start a smiley reads the text
  before it.
- An empty or failed export never replaces the saved store. Clear Learned
  Words runs off the main thread, removes every copy of what was learned
  (aside copies, temporary files of an interrupted write, the 0.x snapshot),
  and says when it fails: when its marker cannot be read or written, or
  something it had to delete is still there.
- Every keyboard controller in the process shares the engine's one personal
  store and one sync, which loads the saved store once: a second controller
  made while the first has a save waiting keeps what the first learned.
- A keyboard that cannot reach the App Group (no container, or one it cannot
  read) keeps what it learns in memory only, and the app's clear notification
  clears it; 1.1 kept it in the keyboard's own directory, where Clear could not
  reach. Learning kept there by an earlier build is deleted. A keyboard that
  can read the group but not write it learns in memory over the group's store,
  and the group's marker clears it. Each keyboard logs which case it is in
  (`OBADH-PERSONAL`).
- A swipe is read in its sentence with obadh-lm (`obadh_session_score`): the
  decoder's 32 best readings are re-ranked by how well each follows the text
  before the cursor, and the next swipe may change the swiped word before it,
  as in 1.1. The weights were refitted on BanglaTLit validation and the
  look-back margin (4.0) chosen on the development split. On 1.1's test split
  (63,593 generated swipes in real sentences) first choice is 88.83% and top
  three 94.08%, against 85.28% and 92.79% in 1.1; look-back makes 314 words
  right and 4 wrong. A swiped word is learned after the whole text before it,
  as a tapped word is. A look-back change takes back what the first reading
  taught and teaches its replacement. A swipe takes about 13 ms from
  finger-up to its word on the simulator (15 ms at the 99th percentile,
  against 7 ms in 1.1), almost all of it obadh-lm's cost per context on the
  engine queue (KNOWN-ISSUES KI-014). A letter, symbol, space or Return that
  lands while a swipe is still being decoded waits at its release, not its
  touch-down: a space tapped at once after a swipe, the finger down 30 ms,
  holds the main thread 0.1 ms at touch-down and 0.7 ms at release (99th
  percentile, simulator), against 17.5 ms at touch-down in 1.1. The swipe
  vocabulary was rebuilt from the 1.0 `bn.fst`; its bytes are unchanged.
- The keyboard runs the engine's shared typing cases (obadh_engine v1.0.0
  `tests/typing-cases`) through the production controller.

## v1.1 — 2026-12-08 (released 2026-12-09)

Version: `1.1` (build `329`). Engine: `obadh_engine 0.12.0`.
Submitted for App Review: 2026-12-08, with automatic release. Approved and
released on the App Store: 2026-12-09.
Tag: `v1.1` (annotated).
Tested source commit: `d81e6f9888bc9a661921de8a2c1a29d9bfc5ac87` on
`release/1.1`, squash-merged to `main` as `818e9fa` (PR #28).
Comparison: [v1.0.1…v1.1](https://github.com/unmukto-org/obadh-ios/compare/v1.0.1...v1.1).
This section was added with the 1.2 release; the entries below are the ones
the `v1.1` tag listed under Unreleased.

### 2026-12-08: Emoji key glyph in dark mode

- On a dark keyboard native draws the grinning face solid, with the eyes and
  mouth cut out; Obadh drew the line face there too, so its key looked inverted
  beside native's. The key now chooses the face from its ink: light ink, as on a
  dark keyboard or a dark theme, gets the solid face. On the iOS 27.2 simulator
  it covers 2112 px to native's 2080 at the same size. Checked on the owner's
  iPhone in build 326.

### 2026-12-07: Emoji key glyph

- The emoji key drew a filled black disc with the face cut out of it, which
  read as a blob beside native's line glyphs. It now draws a line face like
  native's: a ring a sixth of its radius thick, oval eyes, and an open grin
  with a gap for the teeth. Proportions were measured from native's private
  `emoji.face.grinning` at 19pt Regular on iOS 27.2 and redrawn in Obadh's own
  code; at 3x the ink is within 1% of native's and its centre within 0.01 px.

### 2026-12-07: GIFs and stickers from KLIPY

- An opt-in picker for KLIPY GIFs and stickers, opened from a GIF button in
  the emoji panel. iOS lets a keyboard insert text only, so a tap copies the
  animation and the user pastes it.
- It exists only in a build made with the iOS KLIPY key, needs Full Access, and
  is off until the user turns it on. Search words, the copied item and a random
  per-install ID go to KLIPY; nothing else typed does. KLIPY approved the iOS
  key for production on 2026-12-02. See docs/klipy.md.

### 2026-12-07: Swipe typing, off by default

- A switch in the app's settings, off by default, turns on swipe typing for
  Bangla on the iPhone letters page: slide across the letters of a word's
  spelling and lift, and Obadh writes the word. The bar shows the gesture's
  other readings, and backspace right after removes the whole word. Tapping,
  short slides, the space-bar cursor, delete and long press are unchanged.
- The decoder is Obadh's own and open. On public recordings of people swiping
  English it reads 91% of words right first time and has the word in its top
  three 96% of the time. For Bangla there are no recordings of people; with
  generated swipes it measures 87% and 94%.
- A swipe is read in its sentence. The engine's next-word model scores the
  decoder's candidates after the text before the cursor, and a swipe that
  directly follows another may change the earlier word when the two read
  clearly better with another of its readings. On held-out real sentences
  swiped by the generator, first-choice accuracy rose from 82.9% to 85.3%
  (from 77.7% to 83.1% on social media comments); look-back changed one swipe
  in 400 and was wrong for 2 of its 160 changes. A word in an empty field is
  read as before. The scoring call is in engine 0.12.0, which this adopts.
- Tried on the owner's iPhone from a test build; not for iPad. See docs/swipe-typing.md for
  the measurements and the list of what is not known.

### 2026-11-28: Engine 0.11.0 and stricter auto-insert

- Engine 0.11.0, from an audit of 0.10.0. A damaged model file is refused at
  load instead of crashing the keyboard, and no engine call can crash the host.
  Typing follows Avro where users know it: `bishwo` gives বিশ্ব, `oncol` অঞ্চল,
  `rajniti` রাজনিতি with রাজনীতি offered (`jn` is now জ + ন; জ্ঞ is `gg`).
  Offensive words in other Unicode spellings are no longer offered; anything can
  still be typed. Personal word learning no longer stops once its store is full.
- One- and two-letter words are never auto-corrected, and neither is a word typed
  with a capital: `a` stays আ and `Na` stays ণা.
- The voice model is downloaded from its own repository,
  [obadh-speech](https://github.com/unmukto-org/obadh-speech), which builds,
  verifies and evaluates it for every Obadh app. The files and their SHA-256 are
  unchanged. The evaluation scripts moved there from `scripts/voice-eval/`.
- Voice typing: the mic tapped again while the last dictation was still
  finishing lost that dictation. Its words are now kept and inserted before the
  new one's. The app never loads more than two recognizers, and logs speech the
  recognizer writes nothing for, each dictation's id and what ended it, in
  numbers only. The pipeline changes come from obadh-macos, which fixed the same
  fault there. Not yet checked on a device. See docs/voice-typing.md.

### 2026-11-28 — Engine 0.10.0, auto-insert by default, and license cleanup

- Engine 0.10.0. A learned roman-to-Bangla model (`translit.bin`, 3.6 MB) ranks
  casual spellings against the lexicon: `valo` offers ভালো, `plz` প্লিজ. On the
  engine's open benchmark of human romanizations, top-3 suggestion accuracy rose
  from 67.6 to 95.1% on Dakshina sentences and from 59.4 to 93.0% on BanglaTLit
  comments. Next-word top-1 on casual text rose from 3.6 to 9.1%. Slurs and
  vulgar words are never offered unless typed exactly. Personal next-word data
  saved on the old model still imports.
- Auto-insert is on unless the user turned it off. It applies the learned
  model's word at confidence 900, or below that through the existing rare-word
  rule (`bondu` to বন্ধু). Backspace right after any commit that changed the typed
  word (a correction, an exact loanword or an emoticon) puts back what was typed
  and keeps that spelling from then on.
- About › Acknowledgements lists every linked component and bundled dataset with
  its license text, generated from the dependency graph; a check fails when the
  dependencies change without regenerating it.
- The speech framework is built from sherpa-onnx 1.13.8 source without text to
  speech. The previous prebuilt framework linked eSpeak NG (GPL-3.0); no GPL code
  remains in the app.
- Verified on the iOS 27.2 simulator: 233 SwiftPM, 28 engine integration and 160
  UIKit lifecycle tests.

### 2026-11-04 — Voice typing and Illustrated themes

- Voice typing: the app recognizes Bangla speech on the device with a streaming
  Zipformer model (sherpa-onnx), downloaded once when voice typing is turned on,
  and hands the text to the keyboard. Audio is never stored or sent. Off by
  default. See docs/voice-typing.md.
- Illustrated themes: ten scenes drawn in code, each with a day and night
  variant.

### 2026-11-05 — Native typing feel (branch `feature/typing-feel`)

Behaviour, timing and feedback read from Apple's own implementation (iOS 26.5
UIKitCore, TextInputUI and the iOS 27 system haptic library), rebuilt in
Obadh's code. Nothing of Apple's is bundled.

- Rollover: when a second finger lands, the held key is committed at once, so
  the new key gets its highlight, preview and haptic immediately (iPhone; iPad
  keeps true rollover). A held Shift still applies to the next letter.
- Slides: a finger re-picks its key only after 18 pt of travel, then every
  12 pt (iPad 42/34), and only letters, symbols and space can capture a slide.
  Small rolls at lift-off keep the key the finger landed on, a held delete
  keeps deleting, and feedback plays once per touch.
- Delete: 0.5 s before repeating, one character every 0.1 s, then two words
  every 0.35 s after 20 repeats, on exact one-shot timers.
- Shift: a double tap within 0.3 s locks caps (capslock.fill); Caps Lock
  survives switching to the numbers page.
- Pages: after typing on 123 or #+=, space or return goes back to letters,
  and an apostrophe does so at once (not in fields that start on numbers).
- Pressed keys show and clear instantly, held 59 ms after lift, without
  shrinking; delete shows delete.left.fill while held. The key preview
  appears and disappears instantly, and a stale fade can no longer hide it.
- Haptics: each key class plays Apple's keyboard pattern (letters 0.51/0.31,
  space 0.43/0.64, delete 0.45, repeat 0.35, word delete 0.40 at 0.313,
  function keys 0.49/0.229); suggestions play the letter pattern, password
  fields give every key the letter feedback, cursor mode starts with the
  preview pattern.
- Suggestions: a pressed suggestion is drawn as a pill (radius 19, 6 pt from
  the top) with the separators beside it hidden.
- Top-row taps that land slightly high type their key for 0.2 s after typing
  instead of picking a suggestion.
- Space bar: the language name shows 0.75 s, fades over 0.25 s and clears on
  any touch. Cursor mode starts after 0.375 s with under 16 pt of movement
  (0.4 s more right after typing), dims the keys over 0.2 s and accelerates
  quick sweeps with native's curve.
- Long press: holding a letter in Bangla prose for 0.375 s offers the Bangla
  characters that key can type, from a catalog generated from Obadh's own
  rules with the engine as the oracle. The chosen character joins the word
  being composed.
- A disabled Return ignores touches; the iPad dismiss key ignores taps within
  0.5 s of typing.
- Layout, from native's bound layout objects:
  - Phone landscape: the bottom row uses native's widths (leading block 138,
    space 426, return 138 at a 722 pt keyboard).
  - Home-button phones: the bottom row has native's five cells on every page
    (mode, globe, emoji in dictation's place, space, return).
  - iPad 123 and #+= pages follow native's structure and reuse the letter
    page's geometry cell for cell, so switching pages never moves a key edge
    (within 0.5 pt of native at 744, 834 and 1032). The 13-inch has one
    combined page. Bangla digits, ৳ on the numbers page; native's undo and
    redo cells are left empty.
  - Email, URL and social fields keep each page's own bottom-row geometry.
- iPhone control glyphs match native's rendering on a 440 pt phone: 19 pt
  Regular (was 21), native's `return` symbol, native's per-glyph offsets
  (shift and delete sit 0.67 pt lower than return and emoji), and an emoji
  key that grins. Native's grinning face is a private symbol, so Obadh draws
  its own, fitted to native's ink within 1%.
- Tooling: DEBUG-only per-contact timing (`timing:on|off|dump`,
  `scripts/analyze-typing-timing.py`, docs/typing-timing.md).
- Verification: 227 SwiftPM tests, 159 UIKit lifecycle tests and the whole UI
  suite pass on the iOS 26.5 simulator (the appearance UI tests need the
  ad-hoc signed run described in docs/testing.md). A Release build installs
  and launches on iPad. Not yet accepted on hardware (KI-013).

### 2026-10-09 — Theme names

- Gave every one of the 71 shared presets a distinct name tied to its colors,
  such as Rosewater Horizon, Honey Lavender, Violet Supernova and Ember Nebula.
  Android remains the source catalog, and iOS imports its names verbatim.
  Theme IDs, colors, groups and saved selections are unchanged.
- Display the complete name above the iOS theme preview, where the navigation
  title could truncate longer names.
- Verified 201 iOS core tests, two iPhone 11 simulator picker/preview flows,
  catalog regeneration, and Android `:keyboard:compileDebugKotlin`.
- Installed and launched signed Release **1.0.1 (200)**, engine **0.9.5**,
  source `cac090ca`, on iPhone 16 Pro Max / iOS 27.0.1. Device readback
  confirms build 200 and both signed bundles have matching source stamps.

### 2026-10-09 — Native keyboard themes

- Added Appearance with all 71 Android reference presets, including five
  bilinear multicolor gradients, and multiple saved photo themes. System
  remains the default and keeps the existing keyboard rendering, geometry,
  host appearance hints and colors. Light/Dark and outlines are opt-in.
- Theme artwork sits below native Liquid Glass keys and the existing glass
  container on iOS 26+. Opaque accessibility/older-system fallback, readable
  suggestion ink, contrast checks and the unchanged native emoji panel protect
  legibility. The app uses native navigation, Forms, sheets and toolbars.
- Corrected distorted catalog thumbnails: cards now capture the same production
  keyboard preview at its actual aspect ratio, including key shapes, legends,
  glass, gradients, outlines and photo crop. A memory-pressure-evictable snapshot
  cache releases live effects after rendering and includes photo revisions and
  accessibility traits; off-screen cards release their images. The whole card
  remains tappable. Photo edits cannot cache the previous revision's image.
- Only Add Photo Theme opens Apple's Photos picker; no broad library permission
  request or asset enumeration is used. Editing uses the saved local copy.
  Import supports cancellable iCloud loading, bounded oriented JPEG copies,
  source metadata removal, drag/pinch crop, accessible position/zoom/brightness
  controls, naming, preview and native deletion confirmation.
- The app serializes photo writes, publishes immutable image revisions before
  an atomic manifest, preserves the current theme on failures, and deletes all
  local revisions when removing a theme. The keyboard reads only the selected
  bounded render off the typing thread, rejects stale loads, retries unavailable
  images on presentation, and releases photo content while inactive.
- Appearance changes preserve composition. Palette state belongs to each view;
  production theme notifications use cancellable weak subscriptions. Existing
  System keys are reused, and a background-only update avoids a row rebuild.
- Verification: 201 SwiftPM tests, 103 UIKit lifecycle/field tests, image
  orientation/privacy tests, and real iPhone 11 / iOS 26.5 simulator UI flows
  passed. UI coverage includes color/mesh/photo keyboards with actual typing,
  preview/cancel/apply, persistence, System restoration, native Photos picker
  cancellation, crop/brightness, edit and deletion. Final loader and appearance
  changes received targeted reruns. Physical iPhone 11/A13 performance and
  memory-pressure acceptance remain separate from simulator validation.
- Thumbnail follow-up passed native snapshot/revision/cache-release tests and
  three iPhone 11 simulator UI flows. Solid, linear-gradient, mesh and photo
  cards were visually compared with their full previews; native picker,
  photo edit/delete, selection persistence and System restoration also passed.
- Installed signed Release **1.0.1 (198)**, engine **0.9.5**, source
  `80c44d06`, on iPhone 16 Pro Max / iOS 27.0.1 on October 9. Device readback
  confirms build 198; app/extension stamps match and signatures verify.
  Automatic launch was blocked by the locked phone. Compact local evidence is
  under `build/theme-thumbnail-verification-2026-10-09/`.
- Reference provenance, regeneration and storage behavior are documented in
  [Tools/Themes/README.md](Tools/Themes/README.md).


### 2026-10-09 — Engine 0.9.5 and automatic emoticons

- Updated the Rust engine to 0.9.5, rebuilt all device/simulator bridge slices,
  and bundled its release-matched loanword dictionary. Integration tests pin
  the engine version, ABI, dictionary SHA256 and existing model fingerprints.
- Prose fields now offer an emoji and the quoted exact typed emoticon before
  committing. Both `:)` and `:-)` map to 😃. Space, Return and sentence
  punctuation choose the emoji; tapping the literal keeps it. Immediate
  Backspace after Space/punctuation restores the literal without repeating
  conversion. All 322 engine aliases have a pinned, reproducible prefix index.
- Preserve bisarga spelling, ordinary smart quotes and Bangla numeral input.
  Email, URL, code, private, name, secure, numeric and correction-disabled
  fields do not convert. Faces bypass personal word learning; Bangla word
  emoji suggestions remain explicit choices.
- Corrected a Unicode composition rewrite that reused an index from another
  string and could crash when a Bangla digit became an ASCII face. Rewrites
  now compare exact scalar prefixes and use indices belonging to their string.
  Suggestion controls expose selectable choices to accessibility activation.
- Verification: 195 SwiftPM tests, 99 real-controller UIKit tests and 23
  real-engine tests passed. A final 27-test field suite covers punctuation
  undo, and the real iPhone 11 simulator UI verifies both smile spellings,
  both suggestion choices, automatic replacement and undo.
- Installed and launched signed Release **1.0.1 (195)**, engine **0.9.5**,
  source `c96c85d0`, on the owner's iPhone 16 Pro Max / iOS 27.0.1 (24A446).
  App and keyboard extension have matching version/source metadata; strict
  signature verification passed and debug tooling is absent. CoreDevice
  readback confirms the installed build. Simulator success and installation
  do not establish iPhone 11/A13 hardware acceptance.

### 2026-10-09 — Input-field context

- Integrated shared field policy and a public UIKit traits adapter with the
  production keyboard. Added email/URL/search/social shortcuts, literal Latin
  input and numeric/decimal pads while retaining Bangla prose composition.
- Honor host correction, spelling, smart punctuation, spacing, capitalization,
  Return availability and appearance hints. Credentials, identifiers and names
  have explicit assistance/learning restrictions.
- Focus changes preserve existing text and cancel stale touches, held Delete,
  suggestion work and composition ownership. Dictation records its destination
  document so a delayed result cannot enter a different identified field.
- Added pure policy/layout tests, real-controller tests and a real field-service
  harness. Single-line Return submission still differs from native on the tested
  iOS 26.5 simulator; its strict expected-failure test and native reference keep
  that acceptance gate visible in [KI-005](KNOWN-ISSUES.md#ki-005). Physical
  iPhone 11-family qualification remains pending. Device installation is recorded
  below; no App Store release is claimed by this entry.
- Verification: 192 SwiftPM and 90 UIKit tests passed. Three real field-service
  UI tests completed with one explicitly expected single-line Return failure;
  email/URL/numeric typing, an unfinished word across focus changes, Latin case,
  correction-disabled Bangla and multiline Return passed. The Release simulator
  build passed and contains neither the field harness nor its debug logging.
- Installed and launched signed Release **1.0.1 (193)**, source `94242178`, on the
  owner's iPhone 16 Pro Max running iOS 27.0.1 (24A446). App and keyboard extension
  report the same version/source; strict signature verification passed, and the
  field-test harness/logging is absent from the device binaries. Installation
  does not establish field-behavior acceptance or iPhone 11/A13 performance.

## v1.0.1 — 2026-09-25 (uploaded for release)

Version: `1.0.1` (build `168`). Engine: `0.9.4`.
Prepared and uploaded: 2026-09-25. App Store publication date: pending.
Tag: `v1.0.1` (annotated).
Tested source commit: `a254af68e39a4ddaac4da55196a971f06d9526cc`.
Comparison: [v1.0…v1.0.1](https://github.com/nsssayom/obadh-ios/compare/v1.0...v1.0.1).
This metadata is recorded in a documentation commit after the tagged archive
source; the tag and binary continue to identify the tested source above.

### Release verification

- Pushed `main` and the annotated `v1.0.1` tag to the canonical repository,
  `unmukto-org/obadh-ios`; verified the remote tag points to the tested archive
  source and preserved `v1.0`. Created a
  [GitHub release draft](https://github.com/unmukto-org/obadh-ios/releases)
  pending App Store publication. The archive and ready-to-paste App Store notes
  are retained locally under `build/Release-v1.0.1/`.

- Uploaded build 168 through Xcode's signed-in account. Xcode reported
  **Upload succeeded** and **Uploaded package is processing** on 2026-09-25.
  The owner subsequently reported submitting v1.0.1 (168) for App Review on
  2026-09-25. Review approval and App Store publication remain pending.

- Passed all 152 Swift and 54 UIKit tests on the release source. Engine 0.9.4
  had already passed the 19 real-engine integration tests before the version bump.
- Created a signed Release archive from the clean tagged source. Verified matching
  app/extension version `1.0.1`, build `168`, source `a254af68` and strict signatures.
- Corrected the build-stamping console message to read the marketing version
  from project.yml instead of reporting the obsolete hard-coded `0.1.0`.

### App Store update notes

- English loanwords now default to their Bangla spelling. Tap the quoted second
  suggestion to keep the literal transliteration.
- Type `tq` for ৎ and `qq` for ঁ, with more consistent backspace behavior.
- Added typing sounds, including distinct sounds for special keys, with an app
  setting to turn them off.
- Improved keyboard appearance, accessibility, touch handling and feedback.
- Updated the transliteration engine and added its version to About.

The open height, foreground-input and device-verification issues remain in
KNOWN-ISSUES.md; this update does not claim to resolve them.

### 2026-09-25

#### Fixes and changes

- Upgraded the linked engine from **0.9.3 to 0.9.4** and updated the Cargo lockfile;
  no other dependency changed. Rebuilt all three device/simulator Rust slices.
  The vendored C header is byte-for-byte unchanged (ABI 2). This brings the
  engine's ZWJ-based র‍্য output, productive ট্র্য-style conjuncts, joiner-free
  গ্ণ/ঙ্ক্ত/স্প্ল, live ত before ল, and stricter learned-word joiner validation.
  Bundled language artifacts are unchanged. About reads the linked version
  automatically; the installed phone build still used 0.9.3 at that point.


- Made exact English loanwords the default Bangla candidate, regardless of
  Auto-Insert Corrections. The engine already matches case-insensitively; no
  engine update or iOS case rewriting was needed. Exact matches bypass typo
  costs, frequency thresholds and learned-word protection. The preferred Bangla
  spelling leads the ribbon; the quoted, tappable literal is second. The inline
  preview stays literal, and fuzzy matches retain the existing correction rules.
  Updated Settings copy and policy documentation. This resolves KI-015.

- Removed the timing dependency for exact loanwords: Space, Return and punctuation
  resolve an unfinished query at commit. Background suggestions now use one
  detailed engine traversal for both candidates and provenance, instead of two
  traversals with auto-insert enabled. No full search runs on letter previews.
  Immediate-commit samples took 1.3–5.4 ms in the simulator; physical-device
  latency has not been measured. The phone remained on Release 162 at that point.


- Added **Engine Version** to About → Version and Copy Build Details. It reads
  the linked engine's own version function, independently of the app version and
  C ABI version, without creating an engine or loading language models. Verified
  the rendered value **0.9.3** in the simulator; rebuilt the bridge with the
  existing locked dependency and checked the portable Swift build.

- Hardened feedback without Full Access: skip sounds, haptic fallback impacts,
  preparation and engine startup. Revoking access invalidates pending engine
  callbacks and stops an existing engine asynchronously. Keystrokes never retry
  a failed engine. A failing regression confirmed 5,000 fallback impacts and
  5,001 preparations were reachable without access before this fix; this checks
  calls, not a newly reproduced device slowdown.

- Added the phone-confirmed special-key sounds: backspace and held delete use
  system sound 1155; return, space, shift, layout switches and emoji use 1156.
  Letters and suggestions retain UIKit's input click. The owner accepted the
  probe's sound and mute/settings checks before integration. The app switch and
  Full Access gate every sound type. Removed resolved KI-014. No loudness tuning
  was applied; Return's perceived level difference was not measured. Numeric IDs
  remain undocumented and need rechecking with future iOS versions.

- Removed the temporary sound-comparison app sources after testing; its code and
  findings remain in Git history. Retained regression tests and tools supporting
  the remaining open issues.

- Initially enabled UIKit keyboard clicks on the actual input view (the audio protocol was
  previously on its controller). Added an independent, persistent **Typing Sounds**
  switch in the app, on by default. Sound requests require Full Access and the app
  preference; UIKit retains control of Silent Mode, system keyboard sounds and
  volume. Updated setup and privacy copy. That initial implementation used
  `playInputClick()` exclusively; the later special-key refinement above adds
  differentiated sounds without changing the audio session.

- Removed iOS's duplicate `qq` → `^` rewrite after verifying that the bundled
  engine already handles chandrabindu. The composer preserves raw Roman input
  while treating completed `qq` as one deletion unit: `baqq` (বাঁ) → `ba` (বা).
  Single `q`, case distinctions and explicit `^` remain engine-defined.

- Corrected the initial follow-up's deletion policy after user clarification:
  removing the duplicate rewrite must not turn chandrabindu backspace into a
  stray ক. The earlier `baqq` → `baq` behavior and its test expectations were
  inappropriate. Repeated pairs now delete together; an unpaired final Q deletes
  separately. The later modifier-deletion refinement below removes the initial
  `tqq` → `tq` exception.

- Implemented the iOS `tq` / `Tq` → ৎ shortcut (KI-013) using the existing engine
  double-backtick signal. `sotq`, `utqsob` and `bidyutq` produce সৎ, উৎসব and
  বিদ্যুৎ. `qq` has precedence: `tqq` → তঁ.
  Preserved raw keystrokes and used identical canonical input for preview,
  suggestions and detailed correction queries. No engine update or global Q
  remapping was made. Removed the resolved issue from KNOWN-ISSUES.md.

- Refined modifier deletion after user testing: one backspace removes the whole
  Q modifier, so both `tqq` and `tq` return directly to `t`. The same rule applies
  inside words and after uppercase T. Repeated Q pairs retain their existing
  grouping; ordinary `qq` still deletes as one unit.

- Stabilized key-row positions during transient keyboard heights. Cancelled stale
  suggestions and touches on context changes, cleaned up held-delete timers, restored
  accessible key activation, and retained caps lock when typing.

- Fixed detached keys using the wrong appearance for their fill and updating only after
  a touch or refresh. Reset accidental debug sizing overrides that caused an extra
  18-point ribbon and isolated deliberate sizing experiments.

- Updated key overlays for Increase Contrast and Reduce Transparency, respected Reduce
  Motion for press feedback, and used a native glass primary onboarding button on iOS
  26+. Investigated host sizing without shipping an unverified height workaround.

- Adjusted modern portrait iPhone letter sizing and baselines against native captures:
  regular system font, 25 pt lowercase and 21.5 pt uppercase. Verified sampled glyph
  dimensions and baselines on the iPhone.

- Increased measured modern portrait suggestion text to 17 pt and the mode-switch
  label to 18 pt. Kept supported system fonts; exact private native font identity
  and complete device coverage are not claimed.

- Preserved overlapping contacts in touch-down order and cancelled queued input on
  emoji, globe and dismiss actions. Added a separate accuracy study app with a frozen
  Release 112 control, local exports, and reproducible metrics. Controlled regressions
  pass; human accuracy improvement remains unproven.

#### Investigation and testing

- Installed and launched signed Release **1.0 (166)** from `6ab7ab68` on the
  iPhone 16 Pro Max: engine **0.9.4** and exact-loanword defaults are now on the
  phone. Verified strict signatures, matching app/extension build and source
  stamps, and CoreDevice's installed version/build. This installation does not
  establish device acceptance for the remaining keyboard issues.


- Verified engine 0.9.4 using fresh DerivedData: 19 real-engine integration
  tests and 16 keyboard tests passed, including 14 scalar-level spelling cases,
  ABI/version checks, pinned artifact fingerprints, `tq`/`qq`, About's version,
  and all 112 loanword/case/setting combinations. Corrected two new test inputs
  to use explicit `O` for ও; the engine's vowel rules were unchanged. The unsigned
  iPhone Release build passed. No phone installation was performed.


- Verified the loanword change with 23 composer tests and 26 simulator tests
  covering the loanword policy, controller lifecycle and existing `tq`/`qq`
  shortcuts. The real-engine matrix checks 14 words × four case forms × both
  setting values (112 combinations), including protected literals. Checked
  immediate commit, quoted second-slot rendering and its registered tap action,
  stale-result invalidation, and fuzzy/unknown-source exclusion. The first tap
  test used UIControl event dispatch in a hostless bundle; corrected the test
  harness to invoke the registered target/action, then all five loanword tests
  passed. The unsigned iPhone Release build also passed; no build was installed.


- Checked 14 loanwords against engine 0.9.3 and the shipped dictionaries. All
  returned exact-loanword candidates; iOS's ordinary edit-cost ceiling blocked
  automatic insertion for 12, even with the setting enabled. Confirmed that the
  ribbon keeps the literal first and quotes it only when absent from the lexicon.
  Added a reproducible engine/composer probe and initially recorded KI-015.
  These findings describe behavior before the exact-loanword fix above.

- Installed and launched signed Release **1.0 (162)** from `1fb8c8a3` on the
  iPhone 16 Pro Max with the engine version in About and copied build details.
  Verified matching app/extension stamps, strict signatures and installed build
  162. The engine remains **0.9.3**; this change exposes its version, not an upgrade.

- Installed and launched signed Release **1.0 (159)** from `182dde0d` on the
  iPhone 16 Pro Max after merging differentiated sounds and the Full Access
  safeguards. Verified strict signatures, matching app/extension stamps and
  installed build 159. Confirmed both temporary phone apps were removed; also
  removed the simulator sound probe and its generated build directories. This
  remains an unreleased v1.0.1 development build; the `v1.0` tag is unchanged.

- Passed all 48 UIKit tests after the final sound and Full Access safeguards.
  The denial regression now observes zero sound requests, engine creations,
  fallback impacts and preparations over 5,000 events, including checks after
  revocation. A separate 1,000-key failure test confirms no per-key engine retry.

- Removed Sound Probe and Obadh Accuracy from the iPhone. Saved and parsed the
  accuracy-session JSON in `build/ReleaseAudit/AccuracyLabBackup-20260925/`
  before uninstalling the lab. Its source and measurement tools remain available
  for the still-open typing-accuracy investigation.

- Recorded the owner's Sound Probe 151 comparison: delete matches 1155;
  return/space/shift/123/emoji match 1156. Return loudness is a subjective follow-up,
  not a measured mismatch. Prepared an isolated key-specific playback candidate
  with unified app/Full Access gates and held-delete routing. It was held for
  Silent Mode and system Sound-off checks before the owner accepted integration.
  All 148 core tests and three focused UIKit sound tests passed.

- Built and signed standalone **Obadh Sound Probe 151** (`d55ee623`), inspected
  its simulator layout, and installed/launched it on the iPhone for sound/mute
  comparison. Obadh was then still on Release 149. The comparison app was a separate target;
  differentiated playback was subsequently integrated as recorded above.

- Followed up on the user's Release 149 listening report: clicks are audible, but
  special keys still use the letter sound. Audited Apple's sound-design guidance,
  current UIKit/AudioServices docs, SDK headers and KeyboardKit's implementation.
  Added a separate Release sound-comparison app to test three system sound IDs
  against UIKit and native English, including mute/settings behavior. Obadh's
  shipping playback was kept unchanged until the subsequent owner checks.

- Installed and launched signed Release **1.0 (149)** from `2f72b808` on the
  iPhone 16 Pro Max with typing sounds and the app switch. Verified strict
  signatures, matching app/extension stamps and CoreDevice's installed version.
  Listening and mute checks were pending at this point; the subsequent owner
  report supplied hardware evidence. Simulator tests are not audio acceptance.

- Verified the typing-sound protocol defect with a failing baseline, then passed
  148 core tests, 45 UIKit tests and three targeted UI checks. App sound toggling
  persists across relaunch; switching/foreground typing still passes. Emoji
  switching retains the known expected 389 → 372 → 389 pt host-height discrepancy.
  Corrected the new UI test to tap the actual trailing switch after its row-center
  tap did nothing; this was an automation error, not a settings defect.

- Installed and launched Release **1.0 (146)** from `4d6a94ec` on the iPhone 16
  Pro Max after the whole-modifier deletion refinement. The signed Release build
  passed, both app/extension stamps match, and CoreDevice confirms build 146.

- Built, signed, installed and launched Release **1.0 (143)** on the iPhone 16
  Pro Max from `1a58dc60` on 2026-09-25. Verified both bundle stamps, strict code
  signatures and absence of diagnostic trace markers; CoreDevice confirms the
  installed app's build is 143. Includes the `tq` shortcut and corrected `qq`
  deletion. This is a development-device installation, not the v1.0.1 release.

- Started a release journal and a single known-issues and research register.
  Reviewed the day's branches for sequential integration.

- Traced the retained native keyboard padding and added height regression checks.
  Confirmed that stable Obadh bounds do not imply a stable host-owned suggestion zone;
  no height fix resulted.

- Tested native-state refresh and sizing variations. Simulator-only successes did not
  transfer reliably to iOS 27 hardware; retained the unsuccessful results so they are
  not mistaken for fixes.

- Tested an isolated keyboard surface and built a standalone public UIKit reproduction
  of the height discrepancy. Added a physical-device height check; kept
  experimental/private tracing code outside shipping targets.

- Audited official keyboard APIs and investigated foreground input delivery. Reproduced
  a separate host text-mutation failure and corrected an automation false positive
  caused by selecting a retained native Return element.

- Audited the eight-round phone typing pilot with production-resolver replay, timing and
  event consistency checks. Added incomplete-export detection. The pilot did not
  demonstrate improved human typing accuracy or exercise candidate overlap handling.

- Accepted the participant-confirmed bikale/bikele dialect variants through an explicit
  session-scoped scoring policy. Preserved exact-copy scores and other errors; keyboard
  transliteration behavior did not change.

- Recorded bundled-engine suggestions for diagnostic pilot words as a portable XCTest
  attachment. This is an engine probe only; no spatial decoder or improved suggestion
  ranking was implemented.

- Corrected simulator keyboard activation and native-reference selection checks,
  and prevented detached debug controllers from consuming commands intended for
  the visible keyboard. Incomplete captures are not reported as parity passes.

- Built and installed Release 112 from `a0abe326`, with its version and signing
  checked. Later touch changes are in unreleased source, not that installed build.

- Consolidated ongoing research into the open issues in `KNOWN-ISSUES.md` and
  removed the ten standalone investigation/parity reports. Resolved work is
  recorded here; full historical reports remain in Git. Updated the reproduction
  packager to extract its height/input findings from the issue register.

- Integrated all 14 task branch tips in dependency order (12 merge commits;
  the device-validation and Release 112 branches were already included by
  ancestry). Preserved the published `v1.0` tag and the existing phone installation.

#### Integration verification

- The whole-modifier deletion regression failed before the correction; afterward,
  all 147 Swift and 43 UIKit tests passed. Coverage includes `tq` / `tqq`, uppercase
  T, modifiers inside words and repeated Q pairs against the bundled engine.

- The new `tq` word regressions failed before implementation. Afterward, 147
  Swift and 43 UIKit tests passed, including the real controller's asynchronous
  suggestion path, real-engine correction parity, whole words, commits, raw
  input preservation and forward/backward `tq` / `tqq` transitions. The Release
  iOS app/extension build also passed (compile check with signing disabled).

- The initial `qq` follow-up passed 145 Swift and 38 UIKit tests but encoded the
  wrong product expectation for deletion. Corrected semantic-deletion regressions
  failed against that change before repair. After repair, 146 Swift and 39 UIKit
  tests passed, covering paired/unpaired Qs, case, explicit `^`, suggestions and
  commit boundaries against the real engine. The future `tq` exception has a
  separate contract fixture at that stage; the later iOS mapping is now verified
  against the bundled engine's existing double-backtick signal.

- Passed 145 Swift core/metric tests, 33 UIKit lifecycle/touch tests, and 17
  real Swift/C engine integration tests on the integrated source.
- Built the app and extension in Release for iOS with signing disabled for this
  compile check. Checked that diagnostic trace/probe markers are absent. This
  was not an installation or a new physical-device acceptance run.
- Regenerated the Xcode project, checked local documentation links and Python
  syntax, and generated the standalone reproduction ZIP using only the open
  height/input findings. Branch ancestry and whitespace checks passed.
- The height discrepancy, foreground input failure and human-accuracy acceptance
  remain open. These successful integration checks do not close those issues.

## v1.0 — 2026-09-21 baseline

Version: `1.0` (build `105`). Tag: `v1.0` (annotated).
Commit: `94c8132d594a4af5beec7ec12a5ef90b0ec8b169`.
Date: 2026-09-21 (App Review submission/tag date).
Comparison: first release baseline; no earlier release recorded here.

- Prepared Obadh 1.0 (105) for App Review under `org.unmukto.obadh`.
- The existing annotated `v1.0` tag identifies `94c8132`. The pre-patch `main`
  merge commit, `9d9b890`, has exactly the same source tree. The published tag
  is preserved; this date records the submission baseline, not an independently
  verified App Store availability date.

## Maintaining this journal

- Add completed work under Unreleased, dated when it was integrated. Describe
  what changed in plain language; keep plans and unresolved symptoms in the
  issue register. Record investigations as investigations, not fixes.
- Update both files in the same change when an issue is resolved: remove it from
  KNOWN-ISSUES.md and record its ID, fix and verification here. While an issue is
  open, keep its relevant research, failed attempts and evidence in that file.
- Correct inaccurate claims explicitly. Keep released entries intact and add
  dated corrections when necessary.
- For each new release, use a `vX.Y.Z — YYYY-MM-DD` section and record the
  marketing version, build number, actual release date, annotated tag, full
  40-character release commit, and a comparison link/range from the previous
  release tag. Preserve the dated work entries below that metadata.
- Build and test the release commit first. Record that exact source SHA here in
  a following documentation commit, and point the annotated release tag at the
  tested source commit. This avoids inventing a self-referential commit hash or
  tagging a different binary source. Record the distinction if documentation
  changed after the build; never silently move an existing published tag.
- During an authorized release, move the accumulated work into its version
  section and open a fresh Unreleased section. Distinguish preparation, upload,
  review submission and actual App Store publication dates. Never label a staged
  build as publicly released or move its tested source tag after upload.
