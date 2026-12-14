# Obadh-iOS: Modern Bangla Typing App for iOS

**Obadh** (অবাধ) is a project to modernize Bangla typing across all major
platforms. At its core is
[obadh_engine](https://github.com/nsssayom/obadh_engine), a deterministic
Roman-to-Bangla transliteration engine and runtime SDK written in Rust: fast,
accurate, dictionary-free at the core, with FST autocorrect, a learned ranker
and a small neural word model (obadh-lm) as separable layers. This repository
is the **iOS deliverable**: a
native keyboard for iPhone and iPad built on that engine.

You type roman, it composes Bangla live.

Letter-key shortcuts: `tq` → **ৎ**, `qq` → **ঁ**. For example, `sotq` → **সৎ**
and `baqq` → **বাঁ**.

<p align="center">
  <img src="docs/assets/typing.gif" alt="Typing Bangla with Obadh in Notes" width="330">
</p>

## What it does

- **Live transliteration as real text.** The word you are typing is ordinary
  text in the field, not an IME composition. The cursor moves freely, mid-text
  editing just works, and switching keyboards mid-word keeps the word.
  ([why](docs/text-composition.md))
- **Autocorrect that knows its place.** The ribbon shows the deterministic
  output first, then the engine's corrections in the order it has learned
  from your typing. Auto-insert commits a correction on space only when a
  strict, measurable confidence gate passes, backspace right after puts back
  what you typed, and tapping your own quoted spelling protects it.
  ([the gate](docs/autocorrect.md))
- **Next-word suggestions and personal learning** from the engine: next words
  from obadh-lm after the text before the cursor, and a personal store the
  engine keeps, shared with the app through the App Group.
- **Emoji, the way you actually say it.** Emoji for the word or phrase being
  typed (ভালোবাসা → ❤️, শুভ জন্মদিন → 🎂), smileys kept as typed with their
  emoji offered, and a full emoji panel with English and Bangla search.
  ([the pipeline](docs/emoji.md))
- **Input-field context:** email and URL syntax keys, literal ASCII input,
  numeric/decimal pads, host Return labels, capitalization, appearance and
  correction preferences. Focus changes preserve text and cancel stale edits.
  ([behavior and qualification limits](docs/input-field-context.md))
- **Bangla numerals and punctuation** on the iOS layer: ০–৯ on prose's numbers page,
  `৳` and `।` (dari) on the punctuation pages, quick double-space for dari,
  Apple-style smart punctuation.
- **Measured against the native keyboard.** Geometry and color are
  measured against Apple's keyboard across device classes, host presentations,
  and appearances, and enforced by a screenshot-measurement test suite.
  ([remaining issues and measurement limits](KNOWN-ISSUES.md#ki-007))
- **Native-feeling haptics**, tuned on device with Core Haptics.

## Getting started

```bash
git clone https://github.com/nsssayom/obadh-ios && cd obadh-ios
./scripts/bootstrap.sh
./scripts/install-device.sh   # builds Release and installs on your device
```

Requirements: Xcode 26+, [XcodeGen](https://github.com/yonaskolb/XcodeGen), a
Rust toolchain, CMake. Bootstrap fetches the engine's model files from Hugging
Face (about 44 MB, pinned in `models.lock`). The app walks you through enabling
the keyboard after install.
Full details, build configurations, and the engine-bump workflow:
[docs/build-and-release.md](docs/build-and-release.md).

<p align="center">
  <img src="docs/assets/onboarding.png" alt="Obadh setup, light and dark" width="560">
</p>

## How it's built

The engine owns transliteration, correction ranking, and suggestion lookup;
the iOS layer owns touch, layout, text-proxy mutation, haptics, and policy.
They meet at a deliberately thin C ABI that moves UTF-8 buffers and packed
records, nothing else.

| Doc | Covers |
|---|---|
| [architecture.md](docs/architecture.md) | Targets, the engine boundary, the composer boundary, state and storage |
| [text-composition.md](docs/text-composition.md) | Why not marked text, touch routing, the ribbon, space and dari, backspace |
| [input-field-context.md](docs/input-field-context.md) | Host hints, syntax/numeric layouts, opt-outs, focus and dictation safety, Return limits |
| [KNOWN-ISSUES.md](KNOWN-ISSUES.md) | Open issues, evidence, attempted fixes and remaining verification |
| [CHANGELOG.md](CHANGELOG.md) | Unreleased work and release versions, dates, tags and commits |
| [autocorrect.md](docs/autocorrect.md) | The engine/client policy split and the auto-insert confidence gate |
| [emoji.md](docs/emoji.md) | Word, phrase and smiley emoji in the bar, the emoji panel's data and search |
| [klipy.md](docs/klipy.md) | Opt-in GIF and sticker search: what it sends, KLIPY's rules, memory design |
| [swipe-typing.md](docs/swipe-typing.md) | Swipe typing, off by default: the decoder, its measured accuracy, and what is not yet known |
| [testing.md](docs/testing.md) | Unit tests, engine integration tests, the shared typing cases, the parity suite, mouse-free simulator automation |
| [build-and-release.md](docs/build-and-release.md) | Setup, the Rust bridge, the model files, device install, build stamping |

For the engine itself (the transliteration model, the artifacts, the
philosophy) read the
[obadh_engine README](https://github.com/nsssayom/obadh_engine).

## Project layout

```
ObadhApp/            The containing app (SwiftUI): first-run setup, settings
ObadhKeyboard/       The UIInputViewController keyboard extension
Shared/Sources/      Keyboard UI, composer, design tokens, emoji stores
                     (pure parts also build as the ObadhKeyboardCore SwiftPM
                     library for off-device tests)
rust/ObadhBridge/    Static Rust shim over obadh_engine's C ABI
Resources/           Emoji panel data, long-press options, swipe vocabulary;
                     ObadhEngine/ holds the engine's model files (fetched,
                     git-ignored)
models.lock          The engine's model files: Hugging Face commit and SHA-256
Tests/               Unit, engine integration, controller and UI tests
scripts/             Bootstrap, device install, parity suite, data pipeline
```

The Xcode project is generated from `project.yml`; edit that, never the
`.xcodeproj`.

## Testing

Behavior is verified against the real thing at every layer: unit tests run
against the real generated artifacts, integration tests link the real
xcframework with a pinned model fingerprint, the engine's shared typing cases
run through the production controller, and visual parity is gated by
measured screenshots, not eyeballs. Debug builds carry the instrumentation
that makes this scriptable; none of it exists in Release.
[docs/testing.md](docs/testing.md) has the map.

## License

Mozilla Public License 2.0 ([LICENSE](LICENSE)). Third-party components and
the voice models keep their own licenses; see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
