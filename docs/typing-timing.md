# DEBUG contact timing

This is opt-in timing of delivery, queue ownership, model changes and requests.
It measures neither physical visibility nor sound/vibration onset. It is compiled
out of Release, including the recorder, runtime command and every call site.

With a Debug keyboard presented:

```sh
scripts/sim-kbd.py debug timing:on
# Type real touches, including deliberate rollover/held-delete tasks.
scripts/sim-kbd.py debug timing:off
scripts/sim-kbd.py debug timing:benchmark
scripts/sim-kbd.py debug timing:dump
```

`on` starts a fresh recording, off by default. `off` retains its buffer. A dump
writes `Library/Caches/obadh-debug/typing-timing-<recording UUID>-<dump>.json`
inside the extension's own container; the simulator debug command uses the same
Caches fallback. The `OBADH-TIMING exported` log supplies the exact path. JSON
encoding and atomic writing run on a utility queue, only on explicit dump. There
is no per-key disk I/O. UUIDs prevent exports from different extension processes
or before/after runs overwriting each other.

```sh
python3 scripts/analyze-typing-timing.py /path/to/dump.json --output report.json
python3 -m unittest discover -s scripts/tests -p test_typing_timing.py
```

The ring holds 8,192 events, overwrites its oldest entries, and reports loss. At
60 frame callbacks/sec plus typing this is a short experiment, not an unlimited
trace. Dump/stop between tasks. Missing endpoints after truncation are unavailable,
not zero latency. Active raw-touch identities are bounded separately (128) and
never exported. No key text, document text, coordinates or raw object pointers are
saved. Enable only for a controlled typing study; the artifact still contains
timing, contact identifiers, feedback gates and input activity.

## Endpoints and attribution

A touch receives a session-scoped ID before key eligibility/hit testing. Its
origin follows announcement and synchronous commit delegate calls; released
queued contacts retain it, including when several commit in one drain. Delete
repeat callbacks retain the original contact. Suggestion generation completions
retain their originating session/contact; results from an older recording cannot
contaminate a new one. Anonymous host callbacks have no contact ID. Cancelling
tracking emits a separate terminal marker from a hardware cancellation.

- `touch_down`, `touch_up`, `touch_cancel`: handler receipt in media time plus
  UITouch hardware timestamp; receipt is sampled before identity allocation,
  host synchronization and hit testing. `queue_enter`, `announce`, `commit_dispatch` separate
  a held-contact queue wait from handler work. No insertion ahead of release is
  introduced by instrumentation.
- `highlight_request` and `highlight_model`: request and assignment, not pixels.
  `highlight_clear_model` marks replacement. `preview_show_request`, `preview_model`
  and hide-schedule/request/completion likewise describe callout/model activity.
- `feedback_request`: separate haptic/click request with a suppression flag. An
  allowed request does not prove the system played it or that hardware felt it.
- `insert_return`, `delete_return`: proxy method returned, not host document paint.
  `commit_handler_start/end` only bracket that synchronous handler; touch-down,
  repeat work, later host callbacks and async work have separate endpoints. The
  handler includes the wait for a swiped word still being decoded, which a
  typing key makes at its release (see swipe-typing.md, Threads and order).
- `suggestion_generation_start`, `suggestion_sync_end`, generation end and its
  `applied`/`stale_or_detached` detail separate synchronous work and async delivery.
  Cancelled queued work may never execute; a missing end is reported as such.
- `frame_opportunity`: EVERY existing display-link callback while recording,
  including its last-frame/target timestamps. It does not create another display
  link or change its preferred frame rate. A next target after a model change is
  only an estimate. If the highlight is cleared/replaced first, the analyzer
  marks it superseded instead of fabricating a displayed frame.

The start samples system uptime and CACurrentMediaTime to estimate their offset.
Restart after sleep/resume; do not subtract wall-clock log times from hardware
uptime. All millisecond deltas are signed, allowing future early-commit policies
to show commits before lift-off. The analyzer reports per-stage p50/p95/p99/max,
per-contact announcement/release queue waits, feedback suppression, suggestion
completion coverage and frame intervals. It does not infer user intent or errors.
`queue_wait_ms` starts at the release handler's receipt; the separate
`release_to_commit_dispatch` includes hardware-to-handler delivery delay.

No CATransaction completion is labelled “visible”: animation completion is a
different endpoint. No forced transaction flush, per-key screenshot, animation
change, display-rate request or text insertion is added by the recorder. Actual
first visible highlight/text requires Instruments correlation and a controlled
host/high-speed video measurement.

## Overhead and real-touch sample

The dump reports the interval between two media-time samples around each enabled
bounded append. This excludes surrounding call and cost-accounting overhead.
`timing:benchmark` separately reports
mean disabled/enabled call time across 20,000 calls on a separate recorder; it
preserves the real trace. This excludes touch-identity/scoping hooks, UI/GPU
observer effects, export costs and total instrumented-path overhead. It is a
microbenchmark, not a device responsiveness claim. Compare instrumentation off/on
under the same real-touch workload before interpreting small effects.

`TypingTimingUITests/testRealTouchesForTiming` provides 18 coordinate press/release
XCTest gestures in the Debug host's Keyboard Test. It logs
`OBADH-TIMING-SAMPLE ready`, waits five seconds for an external debug-channel mode
selection, types, then keeps an eight-second export window for
`timing:off|benchmark|dump`. XCTest may terminate the host when the test ends,
so export during that window.
These are simulator XCTest touches, not human/device acceptance. Enable Obadh on
the dedicated simulator first. Run that one test through the ObadhKeyboardUITests
scheme; do not substitute debug `tap`, which bypasses touch delivery.

`TypingTimingUITests/testRealSpacesForTiming` types ten sentences the same way
for the signposts, with the space held as long as `OBADH_SPACE_HOLD_MS` asks
(see [Space to the next-word bar](#space-to-the-next-word-bar)):

```sh
xcrun simctl spawn <udid> log stream --signpost --style ndjson \
  --predicate 'category == "typing-path"' > capture.ndjson &
TEST_RUNNER_OBADH_SPACE_HOLD_MS=80 xcodebuild test -project Obadh.xcodeproj \
  -scheme ObadhKeyboardUITests -destination 'id=<udid>' SWIFT_OPTIMIZATION_LEVEL=-O \
  -only-testing:ObadhKeyboardUITests/TypingTimingUITests/testRealSpacesForTiming
```

## Signposts on the typing path

DEBUG builds also emit os_signpost intervals in the category `typing-path`
(`TypingSignposts`), always on, for Instruments or the log:

```sh
xcrun simctl spawn <udid> log stream --signpost --style ndjson \
  --predicate 'category == "typing-path"' > capture.ndjson
```

- `touch_down` and `touch_up`: events as the touch surface receives them.
- `touch_handler` and `key_handler`: a key's touch-down and release handlers on
  the main thread, with the kind of key (`letter`, `space`, `delete`,
  `return`, `other`), never its text.
- Work for the engine queue: an `engine_wait` interval from the moment it is
  queued until it starts, whose message names the work, then an interval with
  that name while it runs, under the same signpost ID. A wait that never ends
  was cancelled before it started. The names are `rank`, `next_words`,
  `next_words_prefetch`, `alternatives`, `learn`, `unlearn`, `sync`,
  `personal_save`, `personal_reload`, `open`, and for a swipe `swipe_map`,
  `swipe_prepare` and `swipe_decode`.
- Each engine call by its C name without the `obadh_` prefix
  (`session_suggest`, `session_rank`, `personal_learn` and so on), and
  `engine_lock` while a call waits for the session's lock.
- `main_hop` from a result's hand-off on the engine queue until the main
  thread runs it, `bar_update` while the bar takes it, and a `bar_frame`
  event at the next display-link callback after that, with the frame's
  target time.
- `next_words_prefetch` as an event at a space's own next-words query: `same
  text` when the held space's prefetch asked after the text the release
  left.

Release builds run the bare work: every `TypingSignposts` function passes its
work through.

## Measured on the simulator: engine 1.0.1 and Obadh 1.1

December 12, iPhone 17 simulator (iOS 27.2) on an M3 Max, Debug builds with
Swift optimised, in the prose field of the Debug host's Keyboard Test, swipe
off. Ten romanized sentences (168 letters, 38 spaces) go in key by key through
the debug channel, `tap:<key>` 0.45 s apart, one recording per sentence so the
ring never wraps. `tap` enters `handleKeyPress` directly, so these numbers
leave out touch delivery and say nothing about it. Main thread is
`commit_handler_start` to `commit_handler_end`; to the bar is a key's
`suggestion_generation_start` to the first `applied` or `synchronous` end of
that generation. Engine 1.0.0 is the same keyboard with the 1.0.0 library
linked. One run each, milliseconds, p50 / p99:

| Build | Letter, main thread | Letter, to the bar | Space, main thread | Space, to the bar |
|---|---:|---:|---:|---:|
| Engine 1.0.1 | 1.3 / 2.6 | 4.9 / 9.7 | 0.4 / 0.9 | 11.1 / 14.2 |
| Engine 1.0.0 | 1.3 / 3.8 | 10.4 / 18.1 | 0.4 / 0.8 | 12.8 / 16.6 |
| Obadh 1.1 | 1.4 / 3.2 | 6.0 / 19.2 | 0.4 / 0.9 | 2.5 / 5.4 |

A letter's bar waits for `obadh_session_rank`, a space's for the next words
(`obadh_session_suggest`). Debug channel taps never touch down, so a space
here asks no next words while held; the next section shows where its time
goes and what the held space's prefetch does with real touches.

## Space to the next-word bar

### Where a tapped space's time goes

The same sentences through the debug channel, with the signposts above
captured: two interleaved runs of each build, 74 spaces each, from the
space's `key_handler` start, milliseconds, p50 / p95 / p99:

| Step | Engine 1.0.1 | Obadh 1.1 |
|---|---:|---:|
| Handler on the main thread | 0.64 / 0.99 / 1.41 | 0.71 / 1.07 / 1.53 |
| Query queued | 0.56 / 0.94 / 1.28 | 0.62 / 1.01 / 1.17 |
| Wait in the engine queue | 0.06 / 0.66 / 3.34 | 1.89 / 4.99 / 6.04 |
| Of which work queued ahead | 0.00 / 0.51 / 2.08 | 1.87 / 3.72 / 6.02 |
| Query run | 11.04 / 13.08 / 14.39 | 0.24 / 1.28 / 4.25 |
| Of which the engine call | 10.76 / 12.85 / 14.25 | 0.11 / 0.24 / 0.71 |
| Hop back to the main thread | 0.05 / 0.08 / 0.24 | 0.05 / 0.13 / 0.37 |
| Bar update | 0.86 / 1.08 / 1.10 | 1.27 / 1.94 / 2.35 |
| Handler start to bar updated | 12.78 / 15.64 / 17.72 | 4.21 / 7.94 / 9.59 |

With 1.0.1 nothing app-side stands in the way: the only work ever queued
ahead of the query is the word's `learn` (0.36 ms at the median, in 15 of 74
spaces), there is one hop each way and no debounce. The time is
`obadh_session_suggest` itself: at a word boundary the session steps the
model over the committed word, computes its output head and makes the
400-word list both rarer-word bands contribute to, which the next word's
ranking reads in turn. The same calls on the Mac library built from the
crate take 3.3 ms back to back (the step 1.0 ms, the head and list 2.25 ms,
a repeat 0.01 ms), and 5.95 ms at the median and 15.1 ms at the 95th
percentile with a 0.45 s pause before each, as typing leaves the session.
Obadh 1.1's n-gram answer took 0.1 ms; its space waited
instead behind its own `learn`, which exported and saved its store on every
space (1.9 ms at the median).

### A held space asks early

While a space is held, the keyboard queues the same next-words query for the
text its release will leave (`prefetchNextWords`): the text the word began
after, what the commit inserts, and a space. It asks only when that text is
settled: a word is open and its commit needs nothing more from the engine
(`KeyboardComposer.settledCommit`; a space touched before the word's ranking
arrives asks when it lands, if still held). Nothing is asked while a swipe is
being read, in a field the engine may not read, or without obadh-lm. A slide
off the bar, the bar's cursor drag, another key's touch, a change in the
field, a cancelled touch and the release itself drop a prefetch the engine
queue has not started. The release's own query still runs and alone updates
the bar; the prefetch only leaves the session synced and the list made, and
the engine gives the same bytes either way (`ObadhEngineIntegrationTests`,
`KeyboardEngineSessionTests`).

Measured with real touches (`TypingTimingUITests/testRealSpacesForTiming`,
letters held 60 ms, 250 ms from one touch-down to the next), Debug builds
with Swift optimised, Obadh 1.1 built from its tag with the same helper and
signposts, the two builds' runs interleaved. XCTest delivers a press in steps
of about one frame, so the space's time down is given as delivered (from the
`touch_down` and `touch_up` events) with what was asked in brackets. From the
space's `key_handler` start to the bar updated, milliseconds, p50 / p95 / p99:

| Space held | Spaces | Engine 1.0.1 | Obadh 1.1 |
|---|---:|---:|---:|
| 83 ms (80) | 74 | 4.35 / 7.58 / 9.83 | 6.47 / 9.26 / 11.55 |
| 66 ms (50) | 37 | 3.84 / 8.04 / 8.17 | 6.62 / 9.44 / 10.19 |
| 33 ms (20, 30) | 74 | 2.60 / 4.14 / 4.52 | 5.38 / 8.18 / 9.77 |
| 0.5 ms (10, 15) | 111 | 8.39 / 9.70 / 10.68 | 3.33 / 4.31 / 5.35 |

Every prefetch asked after the text its release left (`same text` at every
space). Held 15 ms or longer, every prefetch had finished by the release: the
release's query waited 0.5 ms at the median (held 83 ms) and ran in 0.7 ms,
the engine call 0.35 ms, and the rest is the handler and the bar. The tail
there is a `personal_save` that happened to run just before the query (11 of
74 spaces, 3.4 ms at the median, a coalesced save every two seconds while
typing); 1.1 saved on every space, which is its wait in every row. The rows
come from different rounds of one session, so compare the builds within a
row.

A press asked to last 10 or 15 ms arrives as a touch-down and a release about
0.5 ms apart, which no finger makes. There the release finds the prefetch
still running (101 of 111 spaces): its query waits for the rest of it,
6.76 ms at the median, then takes 0.25 ms. That remaining time is the
engine's cost at a word boundary (`obadh_session_suggest` ran 6.66 ms at the
median as a prefetch), started half a millisecond early. At 8 of the 111 the
queue had not started the prefetch when the release dropped it, and the
release's own query made the list (10.25 ms at the median).

#### iPad Pro M4

On December 13, 2026, the same ten Bangla sentences and 80 ms space presses
ran through XCTest on an 11-inch iPad Pro (M4, iPadOS 27.2.1) with Full Access
on. Both builds used the optimized Rust engine and Swift `-O`. Temporary
Debug instrumentation recorded elapsed time from the space handler to the
next-word bar update, and footprint just after that update.

| Build | Spaces | Space-to-bar p50 / p95 / p99 (ms) | Peak footprint sampled at the bar (MiB) |
| --- | ---: | --- | ---: |
| Obadh 1.1, build 329 | 37 | 2.93 / 3.57 / 3.60 | 48.92 |
| Engine 1.0.1 | 37 | 2.03 / 3.45 / 3.62 | 49.97 |

These are one matched pair of runs. With 37 samples per build, p99 is the
slowest observed space. Swipe support is specific to iPhone, so this run
measures hardware typing only.

The three hosted `EngineBudgetTests` also pass on this iPad. Letter work from
the test's engine path is 2.54 ms at p99, learning and giving next words after
space is 2.95 ms at p99, and the first model open takes 68.28 ms. Preparing
the swipe contexts brings the engine's synthetic swipe batch from 10.22 to
1.53 ms at p99. The synthetic batch does not include an iPhone gesture or
the keyboard's presentation and commit work.

The space's touch-down handler, which decides and queues the prefetch, took
0.16 ms at the median and 0.24 ms at most on the main thread (`touch_handler`,
148 spaces), against 0.22 ms for a letter's.

## Release verification

Build Debug and Release, then inspect BOTH symbols and printable strings of the
app and embedded extension executables (including `.debug.dylib` implementations
when Xcode uses stub Debug executables). Debug must contain the recorder markers
as a positive control; Release must contain neither `TypingTiming` nor
`OBADH-TIMING`, `typing-timing-`, `frame_opportunity`, `preview_show_request` or the
runtime timing command string. This verifies the actual shipped executables, not
only build flags. Do not use dSYM/source paths as the symbol-free test.

Run the actual lifecycle suite on the dedicated simulator:

```sh
xcodebuild test -scheme ObadhKeyboardLifecycleTests \
  -destination 'platform=iOS Simulator,id=8998C3BD-6041-4623-9141-88E8F0AF6A30' \
  -jobs 2 CODE_SIGNING_ALLOWED=NO
```
