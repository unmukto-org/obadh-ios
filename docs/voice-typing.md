# Voice typing (feature branch `feature/voice-typing`)

Offline Bangla dictation from the Obadh keyboard. Speech is recognized on the
phone; audio and text never leave it. The only network use in the feature is
the one-time model download.

## The platform constraint, and the shape it forces

* A keyboard extension cannot use the microphone (unchanged through iOS 27).
* A backgrounded app cannot start recording, only keep one running.
* Nothing returns the user from the app to the host automatically. Apple DTS:
  no public API; `suspend()` goes to the Home Screen (developer forums thread
  826851). Keyboards that seem to do it rely on private API.

So there are two options: open the app to dictate, or keep the microphone
running (the orange indicator) between dictations. Obadh does the first, the
same shape as Gboard: the keyboard's mic opens Obadh's voice screen, the user
speaks there, and the final text is inserted when they go back. The microphone
runs only while that screen is in front. Rejected along the way: warm sessions
(persistent indicator), a Control Center / Action button control with a Live
Activity (not something everyday users set up), and private-API auto-return.

## Flow

1. **Mic tap (keyboard).** Commits the word being typed, records a pending
   dictation (persisted: iOS often kills the keyboard during the trip), and
   opens `obadh://voice?d=<id>` through the responder-chain `UIApplication`
   (App Review 4.4.1 allows a keyboard to open its own app; needs Full Access).
2. **Voice screen (app).** Already listening when it appears. Cancel and Done
   at the top, the words large in the middle (committed in the primary colour,
   the one still-settling word in secondary), the voice light below.
3. **Done, a long pause, or leaving the screen** finishes the dictation. The
   microphone is released and the model unloaded the moment the text is final.
4. **◀ Back.** The keyboard inserts the final text in one append and
   acknowledges; the app then forgets it.

Nothing is written into the host's field while the user speaks, so there is
nothing to rewrite there.

## Reliability and recovery

* Only the coordinator of the **appeared** keyboard may deliver. Disappearing
  removes its snapshot observer, and even queued notifications check ownership.
  A successor re-reads the persisted pending request rather than trusting a cached
  copy. The request is consumed before proxy callbacks can reenter delivery.
* Six seconds on return is a progress notice, not a deadline that deletes speech.
  If the user starts editing before a delayed result arrives, automatic insertion
  is cancelled; the unacknowledged result remains available in Obadh for Copy.
* Each recording owns a fresh pipeline and generation. Cancel, replacement,
  background departure during permission, and completion invalidate old callbacks.
  Duplicate URLs for the current trip do not restart it or erase its final text.
* The mic tapped again before the last dictation's text arrived does not lose
  that text. See "The mic tapped again while the last dictation is finishing".
* Done allows at most 450 ms of post-roll capture. An interruption/departure clamps
  the endpoint to existing audio and stops capture immediately, including when
  already finishing. Finishing has a four-second deadline; model loading has a
  thirty-second deadline. The background-task expiration path also stops safely.
* A buffer overrun is an explicit failure, not a jump to newer audio. A long
  recording can run past the 60-second buffer capacity as long as recognition
  keeps up. Missing-audio/time-out results are **not** automatically inserted.
* Failures keep the latest recognized words, mark them incomplete, and offer Copy.
  A saved final/recovery result survives app restart until acknowledgement,
  explicit discard, or a new dictation that does not continue it. Foreground entry reads missed
  acknowledgements and exposes any remaining recovery text. Shared-file write
  failures are surfaced; if storage cannot be written, the in-memory text must
  be copied before leaving or process termination.
* Cancel publishes an empty idle tombstone for its exact trip, so a returning
  keyboard clears that request without inserting whitespace or waiting forever.
  Discarding nonempty text requires confirmation. Listening is a separate status
  capsule; finishing is explicit, and transcript text supports Dynamic Type.

### The mic tapped again while the last dictation is finishing

After Back, or after Done, the app is still recognizing the last audio for a
moment: a few milliseconds usually, longer when the model was still loading or
recognition had fallen behind. The keyboard is back on screen by then and its mic
can be tapped. That tap used to start a new dictation that ended the old one on
the spot and cancelled its recognizer. On iOS nothing of a dictation reaches the
field before it is final, so the whole of the old dictation was lost, not only
its last words. obadh-macos had the same fault in its own form and fixed it in
its commit f7186dd; this is the same design, in the shape iOS has.

* **Keyboard.** On a mic tap it first inserts the waiting dictation if its text
  is final by now (the snapshot is in the file, its notification not handled
  yet). If it is not final, and the field is still the one that dictation began
  in, the new URL names it: `obadh://voice?d=<new>&after=<old>`. The keyboard
  then waits for the new id only. A tap in another field names nothing.
* **App.** `after` naming the dictation it has is a hand-over. The old
  dictation's microphone closes and its recognizer is told to end at the audio
  it has, which it then reads to the end with its own recognizer. The new
  dictation starts at once with its own pipeline. The two are told apart by the
  generation their callbacks were wired under.
* **Order.** The old words come first in the text, on the voice screen and in
  the final text, and the text is not final until the old dictation has ended.
  The keyboard inserts both in one append under the new id. A mark tapped
  before the first new word attaches to the old words.
* **Bounds.** Never more than two dictations: a third tap ends the oldest with
  what it has shown. An old dictation not done 0.4 s after handing over
  (`VoiceSessionController.handOverDeadline`, the figure obadh-macos uses) ends
  the same way. The new one finishing first also ends it. The pipeline holds the
  whole process to two loaded recognizers whatever calls it; a third waits up to
  two seconds for one to be freed, with its audio in its ring meanwhile.
* **Not carried.** A dictation that failed (its words stay in the app for Copy
  until the new one starts, as before), and a new dictation whose URL does not
  name the one here. A final text the keyboard had not inserted is carried the
  same way as a finishing one, without a second recognizer.
* Cancel on the voice screen discards the earlier words too, after the usual
  confirmation.

obadh-macos also ignores a second key down within 50 ms as key bounce. That is
about a key's contacts and has no counterpart on a touch screen. A second tap
before the app has opened starts a second trip that replaces the first, which
has heard nothing yet.

The host's `insertText` API has no transactional receipt: a crash across the
pending-state/proxy-edit/acknowledgement boundary cannot be made exactly-once
across processes. We prevent duplicate attempts by live controllers, and keep the
app's recovery copy until acknowledgement; we do not promise that every host will
accept arbitrarily long text or that crash-time insertion can be verified.

Regression commands (no microphone or model download required):

```sh
swift test
xcodebuild test -scheme ObadhKeyboardLifecycleTests -destination 'platform=iOS Simulator,id=F6869131-DA8E-4E6D-B984-A7CCBB299818'
xcodebuild test -scheme ObadhVoiceTests -destination 'platform=iOS Simulator,id=F6869131-DA8E-4E6D-B984-A7CCBB299818'
```

Coverage includes startup/cancel/replacement races, the mic tapped again while
the last dictation is finishing (with fakes and with the real pipeline), the
two-recognizer limit, the unrecognized-speech report, stale recognizer callbacks,
post-roll interruption, finish deadlines, audio overflow, unavailable/write-failed
IPC, hidden/successor/reentrant delivery, slow final arrival, cancellation and
empty results, missed acknowledgements, 10,000-word serialization/insertion,
100 closed transcript segments, and 20 minutes of simulated ring consumption.
These deterministic tests complement, not replace, physical-microphone endurance,
Bluetooth/call interruption, and real-host acceptance tests.

## Recognition pipeline (app)

```
mic tap ─▶ VoiceAudioRing ─▶ worker (own cursor) ─▶ streaming recognizer
                                                    └▶ VoiceTranscriptBuilder
                                                         committed | tentative
```

* **Capture.** AVAudioEngine tap, converted to 16 kHz mono into a buffer
  allocated once; no per-buffer allocation. A route change rebuilds the tap and
  converter; a watchdog rebuilds a stalled engine once, then fails honestly.
* **Ring buffer.** Bounded single-producer / single-consumer ring (60 s) with
  monotonic 64-bit sample indices. A dictation is a span of positions taken at
  request time: 0.35 s of pre-roll before the tap, 0.45 s of post-roll after
  Done (none when the app is leaving). Audio that arrives while the model loads
  is read once it has. When not dictating only the last second is kept.
* **Worker.** Woken by a coalescing `DispatchSourceUserDataAdd`; reads in 100 ms
  steps. The recognizer runs continuously through a dictation: a pause commits
  words, it does not reset the stream. Four pause strategies measured on
  concatenated Bangladeshi speech were within about 1 WER point of each other;
  the continuous stream is deterministic and has no cold-start risk.
* **Commit policy.** The standard stable-prefix scheme: the last word is held
  back, a word commits once two consecutive hypotheses agree on it (local
  agreement, LA-2), and a pause or the end commits everything. Committed words
  are frozen.
* **Silence.** Energy voice-activity detection against an adaptive noise floor,
  with onset / offset hysteresis and a hangover. Eight seconds without voice
  ends the dictation.

* **Unrecognized speech.** Four seconds of speech-level audio with no new text
  is logged once per such stretch, in numbers only (see "Reading the log").

## Reading the log

`idevicesyslog -m OBADH-VOICE` on a device, or Console filtered to subsystem
`org.unmukto.obadh`, category `voice` (`org.unmukto.obadh.keyboard` for the
keyboard). No line holds text or audio, only numbers and dictation ids, which
are random.

- `dictation started as <id>` and `dictation ended (Done), 42 characters final,
  <id>; microphone released`: every dictation, with what stopped it (Done,
  silence, leaving the screen, an interruption) and how much it wrote.
  `dictation failed (<failure>), N characters kept for Copy, <id>` and
  `dictation cancelled, <id>` for the other endings.
- `mic tapped while still waiting for the last dictation; the app keeps its
  words` (keyboard), then `dictation <old> hands over to <new>` and `dictation
  <old> ended (it wrote its last words), N characters shown` (app): a tap during
  the last dictation's ending. The reason reads `not done 400 ms after handing
  over` when the old one ran out of time. `2 recognizers loaded` is the same
  moment seen from the pipeline.
- `dictation <old> was not inserted yet; its N characters go before <new>`: the
  old text was final and the keyboard had not inserted it.
- `unrecognized speech: 4.0 s of speech-level audio and no new text for 7.3 s
  (peak, rms, zero crossings, noise floor, chars so far, lag). Recognizer: N
  samples fed this dictation at rms R, stream took N samples in D decode steps,
  R resets, flushed as finished: false, stop requested: false`: a dictation that
  hears someone talking and writes nothing. It says whether audio reached the
  recognizer, whether it was decoded (about one decode step per 0.32 s of audio
  when healthy), and whether the stream had been closed. A voice has zero
  crossings near 0.05 to 0.15 per sample; hiss is toward 0.5, a hum or thumps
  near 0.
- `streaming model not loaded: 2 recognizers are still loaded`: a third
  recognizer waited two seconds for a slot and got none.

## Shared with obadh-macos

obadh-macos keeps copies of these files in its `Sources/Voice/Shared/`. Change
them here first, then copy them there. The copies are byte-identical unless the
table says otherwise.

| File | Here | In obadh-macos |
| --- | --- | --- |
| `VoiceAudioRing.swift` | `Shared/Sources/Voice/` | identical |
| `VoiceTranscript.swift` | `Shared/Sources/Voice/` | identical |
| `VoicePunctuation.swift` | `Shared/Sources/Voice/` | identical |
| `VoicePhraseArbiter.swift` | `Shared/Sources/Voice/` | identical |
| `VoiceDraftReconciler.swift` | `Shared/Sources/Voice/` | `VoiceDraftWriter` removed (it edits an iOS document proxy) |
| `SherpaRecognizers.swift` | `ObadhApp/Sources/Voice/` | identical |
| `VoiceRecognitionPipeline.swift` | `ObadhApp/Sources/Voice/` | identical |
| `VoiceSessionProtocol.swift`, `VoiceSessionDependencies.swift` | `Shared/Sources/Voice/`, `ObadhApp/Sources/Voice/` | not copied: `VoiceSessionTypes.swift` there holds only the types the files above need (`VoiceStreamingRecognizing` and `VoiceStreamActivity` among them, which must match) |

The unrecognized-speech report, the stream's `activity` counts and the limit of
two loaded recognizers were written in obadh-macos (its commit 39db417) and
copied here unchanged. What surrounds these files is each platform's own:
`VoiceSessionController` and `VoiceKeyboardCoordinator` here,
`VoiceTypingCoordinator` there.

## App ↔ keyboard (App Group `group.org.unmukto.obadh`)

| Channel | Direction | Carries |
|---|---|---|
| `session.json` + Darwin notification | app → keyboard | the dictation id, its final text once final, a failure |
| `command.json` + Darwin notification | keyboard → app | acknowledge (inserted), cancel |
| `levels.bin` (mmap) | app → app | audio level and spectrum for the light, written from the audio thread |

The voice URL is the third message: `obadh://voice?d=<id>`, with `&after=<id>`
when the keyboard was still waiting for an earlier dictation in the same field.

Snapshots are written only when the keyboard needs something (a dictation
started, its text became final), never per partial. Messages carry monotonic
sequence numbers, so duplicated or coalesced notifications are harmless.

Insertion uses `VoiceDraftReconciler` and `VoiceDraftWriter`: a separator
decided from the text before the cursor, scalar-exact anchors, and deletion only
while the document still ends with the exact text being replaced. For a final,
append-only delivery that reduces to one insert.

## Models

Downloaded on demand into the app's Application Support (never the App Group),
excluded from backup, verified file by file (SHA-256), committed by a receipt.
The catalog (`ObadhApp/Resources/VoiceModelCatalog.json`) supports several
models per role; one per role is active.

| Role | Model | Size | License |
|---|---|---|---|
| streaming | `alphacep/vosk-model-small-streaming-bn` 0.60 (Zipformer2 transducer), int8 encoder and joiner, sherpa-onnx 1.13.8, CPU, greedy search; served from release `bn-streaming-int8-1` of [unmukto-org/obadh-speech](https://github.com/unmukto-org/obadh-speech) | 28.6 MB | Apache-2.0 |

### How it was chosen

Same normalization, 150 utterances each of FLEURS bn (Indian, read) and
SUBAK.KO test (Bangladeshi, read). Harness: `eval/` in
[obadh-speech](https://github.com/unmukto-org/obadh-speech), which also builds and
verifies the model.

| Model | FLEURS WER / CER | SUBAK.KO WER / CER | Notes |
|---|---|---|---|
| Streaming Zipformer (int8) | 20.4 / 6.8 | 26.8 / 10.8 | shipped, greedy search as the app runs it (beam: 20.4 / 6.6 and 26.4 / 10.4); float is 20.4 / 6.7 and 26.3 / 10.5 greedy |
| IndicConformer bn (int8) | 15.7 / 4.2 | 28.7 / 11.3 | tried as a second pass; broke case endings on real clips (অফিসে became ওফিস এ) |
| Hishab Conformer-large | 13.9 / 4.5 | 14.1 / 7.2 | CC-BY-NC-4.0, evaluation only; collapsed on a 1 s real clip without silence around it |
| Mozilla Whisper large-v3-bn | 24.5 / 8.5 | | autoregressive, ~19 tokens per second of speech |
| Mozilla Whisper large-v3-turbo-bn | 27.8 / 10.1 | | |
| Gemma 4 E2B (speech-LLM) | 26.6 / 8.3 | 30.0 / 10.8 | 40 utterances; Latin digits, stray tokens |
| Meta Omnilingual CTC 300M | 36.5 / 9.4 | 53.6 / 21.9 | |

A third set is synthetic conversational speech: 200 sentences (160 casual
BanglaTLit messages, 40 Dakshina Wikipedia sentences) spoken by 16 ElevenLabs
`eleven_v3` voices, 10.8 minutes, built with obadh-speech's `eval/sets/make_tts_text.py`.
The shipped model, greedy, scores WER 33.2 / CER 12.2 on it: 36.6 / 13.8 on the
messages and 22.3 / 8.3 on the Wikipedia sentences; 31.3 on Bangladeshi voices and
36.8 on West Bengal ones. Many counted errors are spelling variants of informal
references (করবো and করব, কিভাবে and কীভাবে); the real misses are mostly English
loanwords (ব্রো, প্লিজ, নাইস). Synthetic voices are cleaner than people, so this
set ranks models and finds error classes; it does not predict real accuracy.

Read speech flatters every model. Recordings of real people typing by voice are
the benchmark that decides.
Better Bangladeshi accuracy (own fine-tune, or a streaming FastConformer on a
GH200) is parked for now.

## Keyboard UI

The mic leads the suggestion strip (a fixed 44 pt slot in the strip's text
colour and pressed highlight). The keyboard draws no dictation UI: the only
voice words it shows are problems the user must act on (Full Access, the
download, the microphone permission).

## Privacy

No audio is written to storage. The ring holds at most the dictation plus a
second, only while the voice screen is open. The text crosses to the keyboard
once, when final, and is deleted on acknowledgement. No analytics or remote
configuration. The model download carries no identifiers (no cookies, no cache,
fixed User-Agent) and goes only to the catalog's pinned URLs.

## Open items

1. Device verification of the one-shot flow across hosts (Messages, WhatsApp,
   Notes, Messenger), including leaving mid-dictation.
2. Device verification of the mic tapped again while the last dictation is
   finishing: dictate a long sentence, go Back mid-word and tap the mic at once;
   both dictations should be in the field after the second trip, in order, and
   the log should show the hand-over lines. The window is short on a fast
   phone; it is widest right after a cold start, while the model loads. The
   tests cover the logic with a fake microphone, not the real audio session
   being closed and opened in quick succession.
3. The owner's real-recording benchmark grown to a few hundred clips.
