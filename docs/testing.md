# Testing and verification

Several layers, each aimed at a different failure class. The shared principle:
behavior is verified with real artifacts, input paths, and screenshots.
Measurements are paired with visual inspection; a passing subset does not prove
complete native parity.

## Unit tests (SwiftPM, off-device)

The pure logic (composer, text composition controller, emoji stores,
resolvers, the engine's record decoders, the personal store) builds as the
`ObadhKeyboardCore` SwiftPM library and is unit-tested against the *real
generated artifacts* without a simulator. `KeyboardComposerTests` drive the
composer against a fixture engine (smileys, the ranked merge, word emoji, the
gate on the generator's order); `PreeditBoundTests` cover the engine's bound
on one word's keys and the escape the unbounded literal needs;
`PersonalStoreTests` cover the clear marker, unreadable and read-only stores,
a clear that cannot write, cannot read its marker or cannot delete the store,
an empty export that must not replace the store, removal of every leftover
copy (aside copies, interrupted-write temporary files, data the engine does
not import, learning in the process's own directory), one sync per engine
that loads once, and how a clear reaches the keyboard with the container
writable, readable only, unreachable or absent.

## Engine integration tests (`Tests/ObadhEngineTests`)

This target links the actual `ObadhBridge.xcframework` and bundles the real
model files (`Resources/ObadhEngine`, as `models.lock` pins them), so it
exercises the true Swift↔C boundary: opaque-handle lifecycle, packed-record
decoding, snprintf-style sizing. The engine version (1.0.1), the C ABI (4) and
the model set's fingerprint (`obadh_model_fingerprint`) are **pinned** so an
engine or model bump that silently changes behavior fails loudly here; a
missing model directory must still give the literal. The auto-insert gate's
thresholds are calibrated by these tests against the real lexicon (see
[autocorrect.md](autocorrect.md)). `PersonalLearningTests` run learning,
protection, undo, saving and loading across two clients, and a clear from the
app against a running keyboard, on the real engine with a temporary store.

Run: `xcodebuild test -scheme Obadh -destination 'platform=iOS Simulator,...'`

`EngineBudgetTests` measure the engine's share of the per-key budgets (letter
p99 at most 8 ms, space p99 at most 16 ms, cold open at most 150 ms) with the
calls the keyboard makes, in its order, on sentences typed key by key, and
time a swipe's decode and its obadh-lm score calls, as they come and with
each context prepared first, as the keyboard does while the finger is down. The
budgets hold on the oldest supported device, so the suite prints
`OBADH-BUDGET` lines instead of failing, and runs only when asked, in Release
to measure what ships:

```sh
TEST_RUNNER_OBADH_BUDGETS=1 xcodebuild test -project Obadh.xcodeproj -scheme Obadh \
  -configuration Release -destination <device> \
  -only-testing:ObadhEngineTests/EngineBudgetTests
```

## Controller lifecycle and real UI tests

`ObadhKeyboardLifecycleTests` compiles the actual controller, UIKit views, and
engine. It covers transient root sizes, stable ribbon height, async suggestion
invalidation, caps lock, held delete, cancelled touches, and accessible activation.
`ObadhKeyboardUITests` enables Obadh through Settings and exercises genuine
keyboard-menu switching, foregrounding, accessory views, system Emoji, landscape,
and finger input, and the app's Clear Learned Words. Use a dedicated simulator;
it changes its keyboard settings.

```sh
scripts/stamp-build.sh
xcodegen generate
xcodebuild test -scheme ObadhKeyboardLifecycleTests -destination 'platform=iOS Simulator,id=<UDID>' -jobs 2 CODE_SIGNING_ALLOWED=NO
xcodebuild test -scheme ObadhKeyboardUITests -destination 'platform=iOS Simulator,id=<UDID>' -parallel-testing-enabled NO -jobs 2 CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES
```

UI tests use ad-hoc signing (`CODE_SIGN_IDENTITY=-`). Unsigned simulator builds
get no App Group, so the app and the keyboard each fall back to their own
container: the appearance tests then fail because a theme chosen in the app
never reaches the keyboard (the live keyboard stays System gray), and the photo
theme flow cannot complete. Use a separate `-derivedDataPath` for signed and
unsigned builds.

The Emoji/accessory test has an explicit expected failure for the system-owned
17-point margin discrepancy. Do not report that issue as fixed when the suite
passes. See [the September investigation](../KNOWN-ISSUES.md#ki-001) for evidence,
font audit tooling, and the remaining iOS 27 device checks.

`KeyboardMediaPanelTests` runs the experimental GIF and sticker picker inside
the controller against a DEBUG stand-in for KLIPY, with no network and no key;
see [klipy.md](klipy.md#testing).

`KeyboardFieldContextTests` supplies the public proxy contract to the production
controller and engine, including silent focus changes, stale suggestions, held
Delete, literal syntax, correction opt-outs, smileys, case and appearance. Voice
delivery tests verify destination binding across recreation and late results.
Controllers under test learn into an engine and a store of their own
(`IsolatedPersonalData`), so nothing reaches the App Group and no test changes
another's suggestions.

`KeyboardEngineSessionTests` run the production controller on the real engine
and models: a word emoji tap and a phrase emoji tap, an emoji picked after a
commit, next words after a newline, a danda and a full stop (and none at the
field start or without host context), the session synced on cursor moves and
host edits, with the sync's duration measured, and the first sync in the next
field reading that field. They also type words of 65, 100 and 300 letters past
the engine's bound and back under it, check that a password field hands the
engine none of its text and that a name field is read but neither ranked nor
learned from, and post the app's clear to a running keyboard. Two
controllers on one engine share its sync: the second one's load keeps what
the first learned and has not saved, the app's clear reaches both once, by
notification and by the marker on appearance, and without a container the
notification clears memory once. A held space asks its next words at
touch-down when its commit is settled: two controllers on engines pinned to
one clock, one tapping each space and one holding it, show the same bar after
every key and give the same rankings byte for byte; a prefetch the finger
cancels changes no ranking typed after it; each way a held space can end
(slide off, cursor drag, another key, a field change, a cancelled touch)
drops a prefetch not started; a space touched before its word's ranking waits
for it, and one touched while a swipe is read asks nothing.

`SharedTypingCasesTests` runs the engine's shared typing cases through the
production controller. `TypingCases/cases.json` is `tests/typing-cases/cases.json`
of obadh_engine at tag v1.0.1, unchanged and pinned by SHA-256. Each case
carries the engine's answers, so the controller types against a stub that
answers from them, and the cases check what the keyboard does with those
answers: the field's text and cursor, the open word, the bar and its quoted
entry, and every learn and unlearn call with its context and receipt. Two of
the 151 iOS cases are not driven: a held backspace's word unit has no
single-step entry point, and the six-slot case needs an iPad layout. The word
emoji cases, which name only the web, run for the record: they print what
differs and do not fail.

The DEBUG launch argument `--keyboard-field-test` opens actual email, URL,
numeric/decimal, search, OTP, Latin, uncorrected Bangla and multiline editors;
`--focus=<name>` (`--focus=email`) starts in that one instead of the first.
`KeyboardFieldContextUITests` types through the touch surface and real keyboard
service, compares native Return, and verifies text preservation across fields.
Enable Obadh first through the existing Settings presentation test; use the same
dedicated simulator for subsequent field tests.

```sh
xcodebuild test -scheme ObadhKeyboardUITests -destination 'platform=iOS Simulator,id=<UDID>' -only-testing:ObadhKeyboardUITests/KeyboardFieldContextUITests -parallel-testing-enabled NO -jobs 2 CODE_SIGNING_ALLOWED=NO
```

The custom single-line Return test has a **strict expected failure only on iOS
26.5**: its public proxy newline becomes a space while native Send invokes the
host delegate. Other runtimes must satisfy the normal assertion. Do not count
an expected failure as evidence of native submission parity; see
[KI-005](../KNOWN-ISSUES.md#ki-005) and the
[field-context contract](input-field-context.md). A simulator named iPhone 11
does not qualify A13 latency or physical-device behavior.

## Swipe typing

Swipe typing has its own three layers, described with their limits in
[swipe-typing.md](swipe-typing.md#tests): `SwipeDecoderTests` under `swift test`
(the decoder against the shipped vocabulary, with generated finger paths),
`KeyboardSwipeTypingTests` in the lifecycle target (what stays a tap and what
becomes a swipe, through the production touch surface and controller), and
`KeyboardSwipeTypingUITests`, which sends a multi-point finger path through the
system to the extension. `SwipeContextTests` under `swift test` cover the
sentence context and look-back. Accuracy on recordings of people and on
swiped sentences is measured offline with `swipe-eval`, not in a test: the
recordings and sentences are not in the repository. `SwipeCommitTimingTests`
in the lifecycle target times a swipe from finger-up to its word, split into
main-thread and engine-queue time, with the points sent as a finger draws
them so the contexts are prepared while it is down, and runs only with
`OBADH_BUDGETS` set, so the same test can compare two releases on one
simulator. `TypingTimingUITests/testRealSpacesForTiming` types sentences with
real touches and a space held as long as `OBADH_SPACE_HOLD_MS` asks, for the
DEBUG signposts (docs/typing-timing.md).

## The parity suite (`scripts/parity/`)

Screenshot-measurement verification that the keyboard is geometrically and
chromatically identical to native, across device width classes, host
presentations (modern and legacy), and appearances:

```bash
scripts/parity/run.sh                    # full matrix, PASS/FAIL, exit code
scripts/parity/run.sh "iPhone 17 Pro"    # one device
```

It builds both simulator configs, boots fresh simulators per device class,
captures native and Obadh in the same session, and gates geometry (suggestion
zone, key-row position) and color (key fill, panel, glyphs, strip) against
explicit tolerances. Obadh's cells are self-certified by the probe overlay's
fiducial hairlines; native's are measured by pixel-run analysis. See
[`scripts/parity/README.md`](../scripts/parity/README.md) for the full
contract and its honest limits (simulator runtime only; landscape, iPad, and
pressed-state colors not yet covered).

## Mouse-free simulator automation

Simulator interaction uses XCTest, simctl, and the DEBUG channel without moving
the Mac mouse. `simctl` has no tap primitive; XCTest supplies actual UI gestures.
The pieces are:

- **`ObadhKeyboardUITests`**: enables Obadh through the actual Settings UI.
  Preference writes alone did not register it on fresh iOS 26.5 simulators.
- **`scripts/sim-kbd.py`**: selects an already-enabled Obadh using preference
  hints and relaunch, verifies presentation, takes screenshots, and drives the
  debug channel. Selection failure returns a nonzero exit status.
- **The DEBUG control channel**: a file the extension polls in its own
  sandbox, giving scripted access to the *production* input path:
  `tap:<keys>`, `sym:<symbol>`, `swipe:on/off/<letters>`, `cursor:<offset>`,
  `context` (log the document around the cursor), `pick:<slot>`,
  `pickemoji`, `preview:<key>`, `autoinsert:on/off`, `mode:<page>`,
  `emoji[:close]`, `media:<action>` ([KLIPY](klipy.md)), `timing:<action>`
  ([contact timing](typing-timing.md)), `probe:on/off` (the parity
  fiducials), `advance` and `dump`. Input-behavior bugs are reproduced and
  verified end-to-end through the same code a finger would hit.

All debug tooling is `#if DEBUG`, verified absent from Release binaries.

For opt-in DEBUG per-contact timing, dump analysis, real XCTest touch sampling,
overhead limits and Debug/Release binary checks, see [contact timing](typing-timing.md).
