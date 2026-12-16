# Known issues

Updated: **2026-12-12**. Only open issues and their relevant research belong here.
Resolved work belongs in [CHANGELOG.md](CHANGELOG.md). Do not create separate
research reports. Add dated evidence to the relevant issue; remove the entry when
its acceptance checks pass and record the resolution in the changelog.

**Scope:** v1.0.1 release evidence below remains unchanged except for the dated
October 9 field-context work on `feature/voice-typing` in KI-005 and the
December 12 engine 1.0.1 measurements on `feature/engine-1.0` in KI-014. Current device
install: Release **1.0.1 (200)**, engine **0.9.5** (`cac090ca`), installed and launched October 9 on
iPhone 16 Pro Max / iOS 27.0.1 (24A446). This is not a hardware acceptance pass
for the issues below or an iPhone 11/A13 qualification. Device readback confirms
build 200.
The September 25 installation was engine 0.9.4 in Release 166 (`6ab7ab68`); earlier device
observations used Release 112.
Evidence comes from iPhone 16 Pro Max / iOS 27.0 (24A435) and an iOS 26.5
simulator; simulator success does not establish a device fix. External sources
below were reviewed during the September 25 investigation unless a later review
is explicitly dated. Local evidence under `build/` is git-ignored.

| ID | Open issue | Status |
| --- | --- | --- |
| [KI-001](#ki-001) | Suggestion-zone height changes | High priority; workaround on main, switchable per release |
| [KI-002](#ki-002) | Foreground input fails to reach host | High priority; controlled device reproduction |
| [KI-003](#ki-003) | Remaining switching flashes/overlays | Exact cause and frequency not established |
| [KI-004](#ki-004) | Overlap candidate can delay input/feedback | iPhone now commits on next touchdown (native rule); hardware acceptance pending |
| [KI-005](#ki-005) | Host field traits | Implemented; single-line Return divergence and hardware acceptance open |
| [KI-006](#ki-006) | Custom globe long press | Behavioral verification needed |
| [KI-007](#ki-007) | Native appearance coverage | Incomplete verification |
| [KI-012](#ki-012) | Human typing accuracy | No demonstrated improvement yet |
| [KI-013](#ki-013) | Native typing feel (branch `feature/typing-feel`) | Simulator-verified; hardware acceptance pending |
| [KI-014](#ki-014) | Swipe context scoring latency | Contexts prepared while the finger is down; at 1.1's time on the simulator, device check pending |

<!-- feedback-draft:start -->
<a id="ki-001"></a>

## KI-001 — Suggestion-zone height changes

**Known:** Emoji → Obadh can remove roughly 17 pt above the ribbon; foregrounding
can restore it. Observed in Messenger and controlled hosts. Our actual ribbon,
key positions and requested content height can remain unchanged. Not every
reported cold-start or tall-ribbon case has been shown to share this mechanism.

| Controlled sequence: English → custom / Emoji → custom / foreground | Total host heights (pt) |
| --- | --- |
| Minimal 180 pt UIKit extension, simulator and physical phone | 316 / 299 / 316 |
| Normal Obadh, simulator | 389 / 372 / 389 |
| Normal Obadh, physical phone | 391 / 374 / 391 |

The minimal extension excludes Obadh's engine, layout and touch routing. Its root
stays 180 pt; the difference is outside that root. Simulator-only runtime tracing
found retained native keyplane top padding 7 after English and 0 after Emoji;
extra padding was respectively 17 and 0 (`24 - top` when top is nonzero).
This explains that simulator reproduction, not verified iOS 27 internals or an
Apple-confirmed diagnosis. Private tracing is excluded from shipping targets.

### Attempts and why they did not solve it

| Attempt | Result / reason rejected |
| --- | --- |
| Explicit `.keyboard` / `.default` roots; self-sizing off; required height; explicit fitting size | Minimal simulator still 316 / 299. Correct content sizing did not stabilize host padding. |
| Intrinsic size, `sizeThatFits`, preferred size only, or wholly system-chosen height | 360 / 343. Content height also differed from the requested 180; host difference remained 17. |
| Height pulses: one pixel and 180 → 197 → 180 | No recovery in completed comparisons. Physical 255 → 272 → 255 also failed after both commands were confirmed consumed. |
| Apparent device pulse recovery | False positive: reset was not consumed, leaving a larger request. Completed repeat kept outer top at 626.67 and q row at 662. |
| Replace view shell, plain UIView root, renew self-sizing/intrinsic/layout state | Margin difference remained. Async clearing/rebuilding `inputView` lost the working test key; rejected for breaking input. |
| Collapse height to zero then restore | UIKit granted 224 rather than zero, then 180; final margin difference remained. |
| Single native material surface instead of nested surfaces | Simulator 389 / 372 / 389; device 391 / 374 / 391. Native overlap also remained. Experiment removed from production; source at `2af5d8e`. |
| Language changes, early language assignment, `PrimaryLanguage` / `IsASCIICapable` metadata, dictation-key refresh | Completed simulator comparisons retained the discrepancy. |
| Zero-distance cursor move, empty insertion, supplementary lexicon request | No recovery. Empty insertion can affect editing. Lexicon probe initially used the wrong callback queue; corrected probe still failed to repair height. |
| Same-orientation scene geometry request; keyboard-type setter | Scene rejected geometry changes; proxy lacked the optional setter. These were unavailable operations, not successful refreshes. |
| Reload extension responder | No owned host responder found; proxy does not implement `reloadInputViews`. |
| Owning host calls `reloadInputViews()` | Repairs simulator height, but physical phone stays 374. Extension cannot call it on another app's editor. |
| Host resigns/reacquires first responder | Sometimes restores 391; other repeats remain 374 or switch to native English. Not reliable or seamless. |
| Detect missing band from bounds, safe areas, window, layout guide, screen conversions, public traits, input mode, lifecycle traces | Normal/short presentations exposed matching values. No reliable compensation signal established. |
| Add 17–18 pt unconditionally | Produces an oversized zone when the OS band is present. No automatic compensation is enabled. |

**Research:** Apple's [custom keyboard layout](https://developer.apple.com/documentation/uikit/configuring-a-custom-keyboard-interface)
and [self-sizing](https://developer.apple.com/documentation/uikit/uiinputview/allowsselfsizing)
APIs govern requested content sizing; they do not promise fixed outer padding.
[Host reload](https://developer.apple.com/documentation/uikit/uiresponder/reloadinputviews())
belongs to the responder owner. A [matching forum report](https://developer.apple.com/forums/thread/843093)
references FB21449121 / FB24460699, but supplies no Apple-confirmed remedy.
Checked iOS 27 release notes and KeyboardKit release notes did not establish a
fix. Compatibility mode is not universally absent on iOS 27
([Apple clarification](https://developer.apple.com/forums/thread/838637)); do not
infer Messenger's presentation from its name or enable unvalidated iOS 26 anchors.

**Reproduce/evidence:** `scripts/parity/package-margin-feedback.py` generates a
separately identified public-API keyboard and host with a 44 pt accessory;
`testHeightIsStable` asserts equal settled heights. `generate-margin-probe.py`
contains simulator variants; it replaces the simulator's Obadh, so use a dedicated
simulator and restore the normal app. `generate-margin-host.py` tests the installed
keyboard. Device tests use `-collect-test-diagnostics never`. Evidence:
`build/host-margin-investigation/`, especially `host-trace-foreground/`,
`device-verified-glass-and-pulse/`, `device-single-surface/` and `logs/`.

**2026-10-28 workaround (on main, not for release):** the band is the host's
`+[UIKeyboardImpl additionalTopPaddingForRoundedKeyboard]`, 24 minus the top
padding of the native layout the host last built; a cold host has built none.
Commit `9b1d810` posts `notify_post("AppleKeyboardsSettingsChangedNotification")`
in `viewDidLoad` so the host refreshes its keyboard defaults and builds one, then
raises the height 1 pt for 50 ms so the host places the keyboard again with the
band. It restores the band on iOS 27.0.1 hardware. It is built in by default
and compiles only under the `HOST_BAND_NUDGE` condition; see the switch below.

**Reports:** FB25352769 (public-API sample attached). DTS Case-ID 23178951
answered 2026-11-04: the keyboard team knows the issue and is working on it;
the notification name is not a public API, and whether it may ship is App
Review's decision. App Review case 30000005534507 was asked on 2026-11-04;
awaiting a reply, which would not be binding for later builds.

**Release switch:** decide per release whether to ship the workaround. To build
without it, set `OBADH_HOST_BAND_NUDGE = NO` in `Config/Workarounds.xcconfig`
(or in the git-ignored `Config/Signing.local.xcconfig`, or pass
`OBADH_HOST_BAND_NUDGE=NO` to `xcodebuild`). The code is then compiled out
entirely: verified 2026-11-04, a Release keyboard binary contains the
notification name twice with the switch on and not at all with it off
(`strings -a ObadhKeyboard.appex/ObadhKeyboard | grep -c AppleKeyboardsSettingsChangedNotification`).

**Acceptance:** Repeat cold/warm launch, English/Emoji switching and foregrounding
on hardware, including Messenger and controlled accessory hosts. Require stable
visible height, key positions, selection and text entry. An expected height
failure is still a failure to meet this requirement.

<a id="ki-002"></a>

## KI-002 — Foreground input can stop reaching the host

**Known:** On iOS 27 hardware, the minimal extension's button action runs but
`insertText("a")` does not update the focused host within three seconds. Context
length stays 6, `hasText` is true, and the public document identifier changes.
Reproduced in controlled tests of installed Obadh too. Everyday manual frequency
and the underlying mechanism remain unconfirmed.

| Control / attempt | Observation |
| --- | --- |
| Fresh minimal extension / fresh Obadh presentation | Insertion works. |
| Immediately after Emoji switch | Insertion works despite the shorter container. |
| Foreground without visiting Emoji | Fails even with unchanged total height: distinct from KI-001. |
| Native English foreground control on phone | Passes. |
| Same custom-keyboard foreground test on iOS 26.5 simulator | Passes; cannot clear the hardware failure. |
| Earlier apparently passing Obadh automation | Discarded: ambiguous query selected retained native lowercase `return`. Exact Obadh label `Return` reproduces failure. |

A delivered tap alone is not successful input. Apple documents
[`textDocumentProxy`](https://developer.apple.com/documentation/uikit/uiinputviewcontroller/textdocumentproxy)
and [`documentIdentifier`](https://developer.apple.com/documentation/uikit/uitextdocumentproxy/documentidentifier),
but the audit found no public reconnect operation. A relationship to retained
native layers is a hypothesis, not an established mechanism. Switching to marked
text would change composition semantics and is not an evidenced remedy.

**Reproduce/evidence:** Standalone `ReproTests.swift`: `testInputWorks`,
`testInputAfterEmoji`, `testInputAfterForeground`,
`testInputAfterForegroundWithoutEmoji`, `testNativeInputAfterForeground`.
Keep these separate from height assertions; captures/logs are under
`build/host-margin-investigation/`.

**Acceptance:** Human-operated confirmation plus repeated controlled device
foreground cycles verifying both Obadh action delivery and actual host mutation,
with native control, unchanged focus/selection and no lost or duplicate text.
<!-- feedback-draft:end -->

<a id="ki-003"></a>

## KI-003 — Remaining switching flashes and native overlays

**Known:** The user reported momentary key-background changes. Physical captures
also contain retained native keyplanes. The detached-key fill defect recorded in
the changelog does not establish that every flash is fixed.

**Tried / limits:** A sampled light-mode space-key patch stayed RGB 245 through
switching; this cannot rule out dark-mode or device-compositing flashes. The
single-surface experiment left physical native overlap visible. No evidence yet
justifies hiding the native backdrop or replacing it with an opaque surface.
[Apple's effect-view guidance](https://developer.apple.com/documentation/uikit/uivisualeffectview)
identifies opacity/snapshot interactions, but does not diagnose this report.
[Similar developer observations](https://developer.apple.com/forums/thread/845726)
are not an Apple-confirmed cause or workaround.

**Next / acceptance:** Capture physical English/Emoji → Obadh transitions in
light/dark and accessibility modes; distinguish key fills, backdrop and native
overlay frames. Require repeatable before/after disappearance of the identified
flash without altered settled appearance. Evidence: `build/key-color-investigation/`
and `build/host-margin-investigation/device-single-surface/`.

<a id="ki-004"></a>

## KI-004 — Overlap candidate waits behind a held finger

**Status:** The touch queue is installed in Release 166 and needs physical
acceptance. The earlier study's Release 112 control used the old handler. The
corrected dropped-contact defect is in the changelog.

**Known:** The candidate orders commits by touchdown, retaining each finger's
lift-off coordinate/flick origin. A later released contact waits for the first
finger to finish or cancel; its preview/feedback also waits. This preserves serial
delete/shift ownership, but can delay typing when a finger rests on the keyboard.

**Tried / limits:** UIKit regressions cover reverse releases, batched contacts,
retargeting, cancellation, duplicate ends, row rebuild/dismissal, commands,
delete order, iPad flicks and the real composer. These do not establish comfortable
human interaction. The pilot contained no observed candidate overlaps.
Do not infer absent physical overlap from baseline logs: UIKit may suppress the
second contact before that handler records it.

**2026-11-04, iPhone (branch `feature/typing-feel`):** adopted the native rule
read from iOS 26.5 UIKitCore (`UIKeyboardLayout touchesBegan` force-commits
preceding touches). When a new finger lands, every earlier unfinished contact is
committed at once at its current position, in touch-down order, so the new
finger gets its highlight, preview and feedback at touchdown. The commit stops
at the first held Shift, Caps Lock, 123, emoji or globe key, so a letter typed
under a held Shift keeps waiting as before. Docked iPad keeps the queue (native
does not force-commit there). Seven new `KeyboardTouchAccuracyTests` cover
order, late lifts, moved fingers, same-batch landings, held delete, held Shift
and a pending space hold.

**Acceptance:** Hardware overlap and resting-finger tasks plus natural one-thumb
and two-thumb typing, evaluating input order, latency, previews, correction burden
and speed separately. Tests: `KeyboardTouchAccuracyTests.swift`; research basis:
[UIKit multiple-touch delivery](https://developer.apple.com/documentation/uikit/uiview/ismultipletouchenabled).

<a id="ki-005"></a>

## KI-005 — Single-line Return and field-context hardware acceptance

**2026-10-09 implementation:** The controller now consumes public field hints
through a UIKit adapter and a shared, UIKit-independent policy. Email/URL and
numeric input are literal; prose retains Bangla composition. Return labels,
automatic availability, capitalization, appearance, correction/spelling/smart
punctuation preferences, learning restrictions and safe focus transitions are
integrated. Dictation is bound to its destination document when an ID is
available. See the [field-context contract](docs/input-field-context.md).

**Confirmed remaining divergence:** On an iOS 26.5 simulator configured as iPhone
11, typing `bus` and pressing Obadh Send commits `বাস`, then the public
`textDocumentProxy.insertText("\n")` becomes a space; `textFieldShouldReturn` is
not called. Native English Send in the identical UITextField does call the
delegate. Real touch routing confirms Send was activated. Word commitment and
Return are separate proxy operations. The standard public implementation is
retained; there is no public host-delegate/action dispatch on
[UITextDocumentProxy](https://developer.apple.com/documentation/uikit/uitextdocumentproxy).
This result is specific to the tested runtime/host; it does not establish behavior
in every app or on physical hardware.

**2026-12-15 (1.2, build 367 source):** the same divergence reproduces on an
iOS 27.2 iPhone 17 Pro simulator and on the iPhone 16 Pro Max with iOS 27.2.1.
`testReturnActionOnNativeTextField` commits `বাস` and the host status stays
`Ready`. The Return path is unchanged from 1.1: it commits the active word,
then sends the public `insertText("\n")`. The test's expected failure covers
only iOS 26.5, so on iOS 27 it fails as an unexpected failure, which is
deliberate. The other field-context UI tests pass on the simulator. On the
iPhone, native Return, smileys and both spacebar-drag tests pass; the field-hint
and long-press tests were interrupted because the phone was in use, and were not
repeated.

**Verification:** `KeyboardFieldContextTests` exercises the real controller and
engine against the public proxy contract; `KeyboardFieldContextUITests` crosses
the genuine service boundary using `--keyboard-field-test`. The Return-action
UI test has a strict expected failure only on iOS 26.5, alongside a native
reference. A passing suite must not be reported as resolved submission behavior.
The native web-search reference also checks that UIKit exposes Go rather than
the host's assigned Search. October 9: all **192 SwiftPM** and **90 UIKit** tests
passed; the three field-service UI tests completed with **one expected Return
failure**. The Release simulator build passed, and the field harness and metadata
logging were verified absent from app/extension binaries. Final evidence:
`/tmp/obadh-field-core-verified.log`,
`/tmp/obadh-field-lifecycle-final-90.xcresult`,
`/tmp/obadh-field-service-verified.xcresult`, and
`/tmp/obadh-field-release-final-voice.log`. Repository test source
provides the reproduction route independently of those transient diagnostics.

**Research / acceptance:** Apple's
[configuration guidance](https://developer.apple.com/documentation/uikit/configuring-a-custom-keyboard-interface)
and [UITextInputTraits](https://developer.apple.com/documentation/uikit/uitextinputtraits)
were reviewed October 9. Check Send/Next/Go/Search/Done and multiline Return on
physical iPhone 11-family devices and supported OS versions, then Safari/WebKit,
third-party editors and iPad. Qualify contextual layouts, switching during held
Delete, disabled Return, dark-in-light/light-in-dark appearance and dictation
return to a different field. Simulator geometry is not A13 performance evidence.
Supplementary lexicon support remains optional; its separate experiment did not
resolve KI-001.

<a id="ki-006"></a>

## KI-006 — Custom globe long press needs verification

**Known:** Obadh's own globe calls `advanceToNextInputMode()` on release. Apple's
[creation guide](https://developer.apple.com/documentation/uikit/creating-a-custom-keyboard)
and local template route touch events to `handleInputModeList(from:with:)`.

**Scope / acceptance:** Test tap and long press on iPad/Home-button layouts where
Obadh supplies the globe. Reproduce any missing mode-list behavior before changing
routing; then verify tap, hold and cancellation. Face ID iPhones normally use a
system-owned globe, so this observation does not diagnose their height issue.

<a id="ki-007"></a>

## KI-007 — Native appearance and accessibility coverage is incomplete

**Known:** Portrait typography has sampled native comparisons; exact private font
identity and all layout/script combinations are not established. Existing iPad
and landscape geometry gates do not prove current device appearance everywhere.

**Tried / limits:** Untinted glass on every key passed interaction tests but made
dark key faces about RGB 32 (20–21 with accessibility settings), versus native
78–79 (128–129); rejected. Native keyboard material plus thin overlays remains the
implementation. Device glass-slider endpoint checks and simulator accessibility
toggles are limited evidence, not complete Liquid Glass parity. Apple recommends
[native material adoption](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass)
and [appropriate material layering](https://developer.apple.com/design/human-interface-guidelines/materials),
not simply adding glass to every key. Named-font guessing was also rejected:
an unavailable candidate silently fell back to Times New Roman.

**Remaining checks:** Pressed colors; iPad/landscape colors and suggestion zones;
emoji panel/search; flick animation; Bengali shaping and unmeasured typography;
physical VoiceOver typing modes. Current pixel gates omit the command row;
its widths have layout tests only. Use `scripts/parity/all.sh` and the individual
phone/iPad geometry/type tools for their stated coverage, then hardware captures.
Keep public system fonts; [Apple typography guidance](https://developer.apple.com/design/human-interface-guidelines/typography)
does not publish the native keyboard's exact font recipe. Do not claim exhaustive
parity from passing geometry rectangles or sampled glyphs.

<a id="ki-012"></a>

## KI-012 — No demonstrated human typing-accuracy improvement

**Pilot:** Eight rounds, 258 delivered contacts, shared 440 × 219 key frames;
production-resolver replay, event counts and final strings agree. Two repeated
phrases, one participant and condition order limit inference. A 97-second break
before the last round is excluded from trial time, but grip/attention changes are
unknown. The first supplied export had only six rounds; analysis flags it partial.

| Posture | Control / candidate reference errors (per 64 chars each) | Control / candidate chars/min |
| --- | --- | --- |
| Two thumbs | 0 / 1 | 307.4 / 252.5 |
| One thumb | 1 / 2 | 307.2 / 145.9 |

These are descriptive, not causal estimates. Median release-to-callback was
about 20 ms in all conditions, not measured screen latency. Slower trials had
longer inter-contact gaps. No observed candidate overlaps exercised KI-004.

**What the traces support:** `bikale` and `bikele` are participant-confirmed valid
dialect choices. Do not treat their A/E difference as a targeting mistake.
K/M and J/K misses were about 0.17 pt and 2 pt across boundaries; I/O was essentially
on the boundary. The E/R miss was about 29 pt inside R. Nearest-center selection
would still choose M in the K/M example. A global offset is not justified by
these examples. The engine probe already finds several desired corrections in
existing suggestions; it does not implement a better spatial decoder.

**Research and decisions:**

- [Gboard spatial personalization](https://arxiv.org/html/2209.11311): better spatial
  fit need not improve typing; use regularized models and held-out behavioral
  outcomes. Its Android effect sizes/settings are not Obadh guarantees.
- [Bayesian Touch](https://research.google/pubs/bayesian-touch-a-statistic-criterion-of-target-selection-with-finger-touch/)
  and [transliterated input via WFSTs](https://aclanthology.org/W17-4002/): retain
  plausible Roman paths until language scoring, but preserve deliberate key
  centers, literal input, case-sensitive rules, names and dialects. Proposed only.
- [How We Type](https://userinterfaces.aalto.fi/how-we-type-mobile/) and
  [text-entry error metrics](https://www.yorku.ca/mack/CHI01a.htm): measure speed,
  final errors and correction effort, separately for each posture. Backspaces
  alone are not the formal corrected-error rate; Roman and Bangla units differ.
- [UIKit preciseLocation](https://developer.apple.com/documentation/uikit/uitouch/preciselocation(in:))
  is discouraged for hit testing; touch radius is approximate and predicted
  touches are not committed input. Raw capacitive heatmaps are not supplied by
  these public APIs. Gesture/speech/LLM studies do not validate a tap decoder.
- [Dakshina](https://github.com/google-research-datasets/dakshina) is a possible
  Bengali language benchmark, not finger data or guaranteed Obadh romanization.
  No corpus/model was imported. Any use needs reference review and attribution.

**Next / acceptance:** Practice phase, hand/grip labels, more varied prompts,
separate intentional-overlap tasks, then separate calibration and frozen held-out
sessions. Weight one-thumb/two-thumb use equally but report each. Evaluate offline
or in shadow mode first; require fewer errors without material speed/correction
regressions. Do not tune and claim success on the same two-phrase pilot.

**Reproduce:** `scripts/analyze-accuracy-pilot.py /path/to/session.json` uses native
resolver replay and the explicit session reference policy in
`Tools/TypingAccuracy/ReferencePolicies/`. It preserves exact-copy scores alongside
accepted variants; raw phone traces are not committed or used as training fixtures.
Outputs: `build/TypingAccuracyPilot/{report,replay,audit}.json` and summary charts.
The standalone lab logs prompted study input only, not everyday keyboard typing.

<a id="ki-013"></a>

## KI-013 — Native typing feel needs hardware acceptance

**Known:** `feature/typing-feel` reimplements touch, timing and feedback rules
read from iOS 26.5 UIKitCore and TextInputUI and the iOS 27 haptic library:
rollover commits, drag thresholds, delete repeat, Shift at touch-down and
double tap, page return, instant pressed states with a 59 ms hold, per-class
haptic patterns, the suggestion pill and cross-candidate tracking, the fast
typing hit buffer, space-bar cursor entry and acceleration, and long-press
Bangla choices. The changelog lists them. The full private research notes are
outside the repository.

**Verified:** SwiftPM, UIKit lifecycle and field-context UI tests on the iOS
26.5 simulator, including real-touch long press and cursor drags. A Release
build installs and launches on iPad.

**Not yet verified:** feel on hardware. Haptics never fire in the simulator,
and cursor acceleration and rollover depend on real touch timing. The iPad
flick threshold also differs: the code says 0.6 key heights, while Obadh uses a
sixth of a key height, measured earlier.

**Acceptance:** owner device sessions on iPhone and iPad with timing capture
(`timing:on`, docs/typing-timing.md): two-thumb typing, near-edge taps, held
delete, Shift chords and double taps, space-bar cursor sweeps, long press,
suggestion slides, and a comparison of each haptic class against the native
keyboard in the same app.

<a id="ki-014"></a>

## KI-014: Swipe context scoring latency

**Known:** obadh_engine 1.0.1's `obadh_session_score` costs about 3 ms on the
simulator for a context the session has not kept (its model step and the
normalisers of the rarer-word bands) and a small fraction of that for one it
kept. A swipe asks about 2.4 contexts on average: its own, then one for each
other reading of the swipe before it, for look-back. Asked at the finger-up,
that tripled 1.1's time from finger-up to word. Every one of those contexts
is known when the swipe begins, so the keyboard prepares them on the engine
queue while the finger draws (`SwipeTypingSession.prepare`,
docs/swipe-typing.md), on the session the finger-up reads, which keeps the
last four. The finger-up then finds each context kept and pays the decode,
the projection of its 32 words and the commit.

Measured December 12 on the iPhone 17 simulator (iOS 27.2), engine in
Release, Swift optimised, points sent as a finger draws them, the runs of the
builds interleaved (`SwipeCommitTimingTests.testFingerUpToCommittedWord`, 225
swipes a run), milliseconds:

| Build | Finger-up to the word, p50 | p99 | Engine queue, p50 / p99 | Main thread, p50 / p99 |
| --- | --- | --- | --- | --- |
| Engine 1.0.1, prepared (three runs) | 4.0 to 4.2 | 8.5 to 10.0 | 2.1 / 6.0 to 6.5 | 1.8 to 1.9 / 3.3 to 7.1 |
| The same without the DEBUG signposts, as Release (two runs) | 3.6 to 3.8 | 7.3 to 8.5 | 1.8 to 1.9 / 5.3 to 5.4 | 1.7 to 1.8 / 3.7 to 4.0 |
| Obadh 1.1 (four runs) | 4.5 to 4.8 | 9.5 to 11.1 | 1.7 to 1.8 / 5.1 to 5.4 | 2.5 to 2.6 / 6.4 to 8.1 |
| Engine 1.0.1, asked at the finger-up (three runs, earlier the same day) | 11.8 to 12.2 | 17.5 to 19.1 | | |

On December 13, a matched typing comparison on the iPad Pro M4 put
space-to-bar p99 at 3.62 ms with engine 1.0.1 and 3.60 ms with 1.1.
Hardware swipe timing remains open because swipe is available on iPhone.
[iPad timing results](docs/typing-timing.md#ipad-pro-m4)

The median is under 1.1's in every run; the 99th percentile is under it in
two of three and 0.6 ms over in the third. What remains on the engine queue
is the decode, the scores of the decoder's 32 words in kept contexts (about
0.5 ms, against about 0.1 ms for 1.1's n-gram model) and, in a captured run,
two things queued ahead: a preparation still running because the swipe was
drawn faster than its contexts were prepared (12 of 304 finger-ups, 5.8 ms
left at the median), and the coalesced save of the personal store (4 of 304,
2.2 ms). The capture's signposts slow every step, so its times are upper
bounds. The main thread's share is lower than 1.1's.

Preparing costs the main thread about 0.1 ms more at the swipe's start, once
per swipe, when the touch becomes a swipe (0.14 to 0.17 ms at the median, 0.5
to 1.0 ms at the 99th percentile, against 0.05 ms and 0.1 to 0.3 ms in 1.1):
reading the text before the cursor, listing the contexts and queueing one
item for each. A key touched while it is queued drops what has not started,
so no keystroke waits behind it. A letter, symbol, space or Return that lands
while a swipe is still being decoded waits at its release: with the finger
down 30 ms a space tapped at once after a swipe holds the main thread 0.07 ms
at touch-down and 0.4 ms at release (99th percentile), against 22.2 ms at
touch-down in 1.1. A tap with no time down, which no finger makes, waits 15.4
ms at its release (`testASpaceRightAfterASwipe`).

**Decision:** The keyboard does a swipe's context work while the finger is
down: for each context its finger-up will read, one score of a word from each
of obadh-lm's rarer-word bands, on the session the finger-up uses. Nothing is
skipped or debounced, and the answers are the same (`swipe-eval sentences
--prepare contexts` gives the same rows over the 63,593 test swipes, and
`ObadhEngineIntegrationTests` checks the scores bit for bit). Swipe keeps
1.1's order, one commit carrying the word and its look-back change.

**Acceptance:** finger-up to word at or under 1.1's on the oldest supported
device, measured against 1.1 in the same session.
