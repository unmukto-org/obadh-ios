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
(`obadh_session_suggest`). A sample of the keyboard's threads while typing
puts about 2 ms of engine work behind each space with 1.0.1; the rest of a
space's time to the bar is spent outside the engine call and is not
attributed.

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
