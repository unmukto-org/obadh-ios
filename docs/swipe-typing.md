# Swipe typing

Experimental. Off unless the user turns on **Swipe Typing** in the app's
settings. iPhone only, Bangla only, letters page only.

With it on, a finger that slides across the letters of a word's phonetic
spelling and lifts writes the Bangla word: across `a`, `m`, `i` gives আমি,
across `b`, `h`, `a`, `l`, `o` (or `v`, `a`, `l`, `o`) gives ভালো. Tapping is
unchanged.

This document covers what it does, how the decoder works, how accurate it
measured, and what is still unknown. The short version of the last two: on
recordings of people swiping English it reads 91% of words right first time
and has the word in its top three 96% of the time, which is close to the best
published open decoder. For Bangla there are no recordings of people yet, so
the Bangla figure (87% and 94%) is an estimate from generated swipes.

A swipe is also read in its sentence: obadh-lm, the engine's word model,
scores the decoder's candidates after the text before the cursor, and the
previous swiped word may change when the next swipe makes another reading
clearly more likely. On held-out real sentences, swiped by the generator, that
raises first-choice accuracy from 82.4% to 88.8%. See
[Sentence context](#sentence-context).

## Why it was not possible before

Swipe typing was dropped in July 2026 because the only word list, `bn.fst`, is
keyed on Bangla words. A swipe is a path over Roman keys, and nothing could
score a Roman path. obadh-android has since derived a Roman-keyed vocabulary
from that same list (see below), which removes that obstacle. What Android
does not have is a decoder that can be shared: it uses the optional gesture
library of its keyboard foundation, which is closed, is downloaded separately,
and is left out of the Play build. iOS needed a decoder of its own, with
nothing closed in it.

## Behaviour

| Touch | Result |
|---|---|
| Tap, or a tap that rolls a few points | The key, as before |
| Slide onto the next key and lift | That key, as before (drag-select) |
| Travel more than 1.15 key widths from where the finger landed | A swipe: the key highlight and preview go away, a trail follows the finger |
| Lift after a swipe | The best word is inserted, set off by a space before if needed and followed by a space |
| A path that spells nothing | The key under the finger, as a slide always typed |
| Backspace right after a swipe | The whole word and its space are removed |
| A suggestion right after a swipe | The bar holds the gesture's other readings; tapping one replaces the word |
| A swipe right after another swipe | May change the earlier word to another of its readings, when the two swipes read clearly better that way. Never a tapped word, a word chosen from the bar, or a word followed by any key |
| `।` `.` `,` `?` `!` `;` `)` right after a swipe | Takes the place of the automatic space |
| Space right after a swipe | Counts as the space already there; a quick second press still ends the sentence with `।` |
| A second finger landing during a swipe | Ends the swipe there, commits it, then types its own key |
| Touch starting on space, delete, shift or any non-letter | Never a swipe; the space-bar cursor and held delete are untouched |
| A long-press popup | Keeps the finger however far it slides |

Swipe typing is not offered where a guessed word is unwelcome: secure fields,
email and URL fields, name fields, fields that turn correction off, the number
and symbol pages, emoji search, and while VoiceOver is running. In those the
touch surface behaves exactly as it did before this feature existed, because
the swipe threshold is simply absent (`swipeStartDistance == nil`).

The distance that starts a swipe is measured in a straight line from where the
finger landed, not along its path. A finger that trembles in place through a
long press therefore never adds its way to a swipe.

## Design

Everything is in `Shared/Sources/Swipe` (pure Swift, no UIKit, built and tested
by `swift test`) apart from the trail view and the edits to the touch surface
and the controller.

| Piece | File | Role |
|---|---|---|
| Vocabulary | `SwipeLexicon.swift`, `Resources/ObadhModels/swipe/bn-swipe.bin` | Roman key paths and the Bangla text each commits. Mapped, never copied. |
| Decoder | `SwipeDecoder.swift`, `SwipeDecoderWeights.swift` | Path in, ranked words out. |
| Tap or swipe | `SwipeGestureTracker.swift`, `KeyboardTouchSurfaceView.swift` | Decides when a touch stops being a key press. |
| Context | `SwipeContext.swift`, `SwipeContextWeights.swift` | Re-ranks the decoder's candidates by the sentence so far, and decides look-back. |
| Session | `SwipeTypingSession.swift` | Decodes off the main thread and delivers results in order. |
| Trail | `SwipeTrailView.swift` | The stroke under the finger, in the theme's accent. |
| Commit | `KeyboardViewController.swift` (Swipe typing marks) | Insertion, spacing, backspace, alternatives. |

### The vocabulary

`bn-swipe.bin` holds 66,487 spellings of 59,997 Bangla words. It is built from
the list obadh-android's `gesture-lexicon` tool derives from `bn.fst`: for each
of the 60,000 most frequent words it writes the phonetic spelling, keeps it
only if the engine's `obadh_transliterate` reproduces the word exactly, and
adds the common `bh`/`v`, `ph`/`f` and `y`/`z` alternatives under the same
check. So every entry is a spelling the engine itself accepts.

`Tools/Swipe/build_swipe_lexicon.py` turns that list into the file the decoder
reads. It folds case and doubled letters (a path cannot show either), groups
entries by first and last key, and drops every word on the engine's suggestion
safety list (`data/safety/suppression.tsv`): a swipe is always a guess, so a
word the engine never offers on its own must never come out of one. The
metadata beside the file pins the engine version, the `bn.fst` checksum and the
safety list checksum, and a unit test fails when the `bn.fst` checksum in
`models.lock` differs from the one the vocabulary was built from.

Because the Bangla text is stored with each path, decoding never calls the
engine.

To rebuild after an engine or model bump:

```sh
# in obadh-android (see its docs/bangla-glide.md)
cargo run --release --locked --features gesture-tools --bin gesture-lexicon -- \
  <this repository>/Resources/ObadhEngine/bn.fst build/bangla-gesture.tsv
# in this repository
python3 Tools/Swipe/build_swipe_lexicon.py <bangla-gesture.tsv> Resources/ObadhModels/swipe/bn-swipe.bin \
  --exclude <obadh_engine>/data/safety/suppression.tsv \
  --metadata Resources/ObadhModels/swipe/bn-swipe.json \
  --note engine=<version> --note abi=<abi> \
  --note source_fst_sha256=<sha256 of bn.fst> --note safety_list_sha256=<sha256 of the list>
swift test --filter SwipeDecoderTests
```

### The decoder

The starting point is SHARK2 (Kristensson and Zhai, 2004): every word has an
ideal path through the centres of its keys, and a gesture is read as the word
whose ideal path it most resembles, weighted by how common the word is. Plain
SHARK2 is known to be weak on QWERTY, where many words trace nearly the same
path, so the decoder adds a third pass. All distances are in key widths, which
is what lets one set of numbers serve every keyboard size.

1. **Prune.** Only words whose first and last keys lie within 1.45 key widths
   of the gesture's ends, and whose ideal path is about as long as the
   gesture, are looked at. The vocabulary is stored by first and last key, so
   this is a handful of bucket reads.
2. **Rank roughly.** The gesture and each remaining ideal path are resampled
   to 48 evenly spaced points and compared point by point. The best 96 go on.
3. **Align and score.** Each of those is aligned key by key: every key of the
   word is matched to one point of the gesture, in order, and every point
   between two matched keys is measured against the straight line joining
   them. This is one small dynamic programme per word. Unlike the even
   spacing of pass 2 it does not care where along the path the finger cut a
   corner, overshot or slowed. The alignment yields 35 measurements, among
   them how far each key was missed, how far the path strayed between keys,
   where the gesture starts and ends relative to the first and last key along
   and across the direction of travel, how the gesture's length compares with
   the ideal, how fast the finger was moving at each key (it slows at the keys
   it means), turns of the gesture that no key explains, and sharp turns of
   the word that the gesture lacks. A linear model over those measurements and
   the word's log frequency gives the score.

The model's 35 weights are fitted, not chosen: `Tools/Swipe/fit_weights.py`
trains them on recordings of people so that a softmax over one swipe's
candidates puts its mass on the intended word. Each squared distance has its
square root beside it, which lets the model grow more slowly for large misses;
without that one wild sample outvotes everything else.

The decoder reads a path alone. What the sentence adds is a separate step,
described under [Sentence context](#sentence-context).

The decoder knows nothing about Bangla. It is given 26 key centres and a
vocabulary file, which is why it could be measured on English.

### Threads and order

A decode, its sentence context and its look-back run together on the engine
queue, and the result comes back on the main thread as one commit: the word,
and the change to the word before it when there is one. Nothing may be typed
ahead of a swiped word, so whatever lands while a decode is still out applies
its result first (`SwipeTypingSession.finishPending`), at the point where it
acts. A key that types at its release (a letter, a symbol, space, Return) waits
at its release, not at touch-down: the decode finishes while the finger is down
and the main thread is free meanwhile. Every other key (delete and Shift act
at touch-down, and page and panel keys) waits at touch-down; the next swipe's
finger-up, a held space, a long press and a tap on the bar wait where they
begin.
While the finger draws, the engine queue is idle, and the part of the
context scoring that depends only on the text is done then
(`SwipeTypingSession.prepare`, `SwipeLookBack.preparationOrder`): for each
context the finger-up will ask about, the look-back ones first and the
swipe's own last, one score of a word from each of obadh-lm's rarer-word
bands (read from the model file, `LanguageModelBands`), which makes the
session step the model over that text and compute the bands' normalisers.
The engine keeps the last four contexts and a finger-up asks about at most
four, so at the finger-up every one is held or kept and its 32 words cost
the projection alone. A key touched meanwhile drops what has not started,
and the answers are the bits they would be without it.
From finger-up to the word the read takes about 4 ms at the median on the
simulator, as 1.1 did (see [Speed and memory](#speed-and-memory)); a device
has to confirm it.

## Accuracy

### People, English

Two public sets of people swiping English words on phone QWERTY keyboards,
both MIT licensed, neither copied into this repository:

- **swipe.futo.org** (FUTO, 2026): over a million swipes donated through a web
  page. The weights were fitted on a third of its `dev` split. Its `test`
  split was used only to measure.
- **How We Swipe** (Leiva et al., MobileHCI 2021): 1,338 people. Never used
  for fitting, so it also checks that the weights carry over to another
  keyboard, another group of people and another collection method.

The vocabulary is the open English word list that ships with AOSP keyboards
(159,004 entries, or its 59,987 most frequent). Swipes of words outside the
vocabulary are left out, since no decoder with a fixed vocabulary can read
them: 2.8% of the FUTO test swipes and 9.5% of How We Swipe. There is no
sentence context in these numbers.

| Recordings | Vocabulary | Swipes | First | Top 3 | Top 5 |
|---|---|---:|---:|---:|---:|
| FUTO test | 159k | 40,676 | 90.9% | 96.2% | 96.8% |
| FUTO test | 60k | 40,437 | 91.1% | 96.3% | 97.0% |
| How We Swipe | 159k | 77,091 | 82.7% | 90.6% | 91.7% |
| How We Swipe | 60k | 75,946 | 83.6% | 91.1% | 92.2% |

Both sets contain touches that are not a swipe of the prompted word at all (a
second finger, a restart, a tap). How We Swipe has many more of them: in 8% of
its swipes the word is not even in the top five, against 3% for FUTO. Keeping only swipes that begin and end within a key and a half of the
word's first and last letters:

| Recordings | Vocabulary | Swipes | First | Top 3 | Top 5 |
|---|---|---:|---:|---:|---:|
| FUTO test | 159k | 39,893 | 92.6% | 98.1% | 98.7% |
| How We Swipe | 159k | 74,534 | 85.6% | 93.7% | 94.8% |

For scale, FUTO's own report (arXiv 2606.25247) gives, on its QWERTY data with
a 162k AOSP vocabulary and no context: SHARK2 80.1% first and 90.5% top three;
its neural decoder 92.9% and 97.5%. Their sample and conditions are not
identical to the first table (they add the missing words to the vocabulary
where this table drops those swipes), so the comparison is indicative only.
It places this decoder well above plain template matching and a point or two
under a current neural decoder. That neural model cannot be used here: its
weights carry a licence of their own that is not an open-source licence.

By word length on the FUTO test set, first choice: two letters 95%, three 93%,
four 88%, five 85%, six 89%, seven 90%, eight and longer 91 to 93%. Four- and
five-letter words are the weak spot: common enough to have many neighbours,
short enough to give the path little to tell them apart.

### Bangla, generated swipes

Nobody has recorded people swiping Bangla phonetic spellings, so Bangla is
measured with generated swipes. `Tools/Swipe/Support/SwipeTraceSynthesizer.swift`
draws a path for a word: it aims at each key with some scatter, overshoots the
last key, turns inside corners, bows between keys, slows at keys, and varies
its carefulness from swipe to swipe. Its numbers were set so that the decoder's
measurements of generated swipes are distributed like its measurements of
people's (start and end offsets, misses at keys, drift between keys, length).

The generator is checked against people by swiping the same English words as
the FUTO test set: generated swipes decode 89.3% first and 94.1% top three,
where people's decode 90.9% and 96.2%. So it is somewhat harder than people,
which is the safer side to err on.

On an iPhone-sized keyboard (393 pt wide, rows 54 pt apart), with the shipped
vocabulary:

| Words drawn | Swipes | First | Top 3 | Top 5 |
|---|---:|---:|---:|---:|
| As often as they are used | 50,000 | 86.6% | 93.6% | 94.6% |
| Evenly from the 1,000 most frequent | 20,000 | 89.8% | 94.7% | 95.3% |
| Evenly from the 5,000 most frequent | 20,000 | 85.4% | 93.2% | 94.3% |
| Evenly from all 59,997 | 20,000 | 70.4% | 86.9% | 90.6% |
| English, 60k, as often as used (same generator) | 50,000 | 86.8% | 93.4% | 94.4% |

Bangla phonetic spellings decode about as well as English under the same
generator, which is the main thing this table can establish. A narrower
keyboard (320 pt) gives the same result (87.6% and 93.9%), as it should when
every distance is in key widths. A careful swiper, with 0.6 of the fitted
scatter, gets 93.4% and 98.3%. The last Bangla
row is the usual cost of a large vocabulary: a rare word loses to a common
neighbour until the user picks it from the bar.

1.3% of Bangla word use cannot be decoded first by any swipe decoder without
context, because the word shares its key path with a more common one (আদা and
আড্ডা are both `a`, `d`, `a`).

### Sentence context

#### What it does

The decoder's 32 best candidates are given to obadh-lm with the text before
the cursor (`obadh_session_score`, see [Where this belongs](#where-this-belongs)).
For each word the model answers with its log probability after that text, and
says whether the word is in its vocabulary and whether the engine's safety
list hides it there. `SwipeContextRescorer` adds a weighted sum of five
measurements of that answer to the decoder's score: the log probability of a
word the model knows; for a word it does not know, a constant, the log
probability the model gives any unknown word after that text, and the word's
log frequency in the swipe vocabulary; and, for every word, that log frequency
again, since with context known it deserves a different weight than the
decoder gave it.
The weights are fitted, as the decoder's are: `Tools/Swipe/fit_context.py`
trains them on swiped sentences of BanglaTLit's validation split so that a
softmax over one swipe's candidates puts its mass on the intended word. The
decoder's own score keeps a weight of one. Adding the decoder's score, the log
probability squared, or the known flag times the log frequency did not raise
first choice on the fifth of swipes held back from the fit (93.2% to 93.5%,
against 93.5% for the five); dropping the split between known and unknown
words lowered it to 92.8%.

A word the safety list hides, alone or after the word before it, loses a fixed
12 in the decoder's log units, which moves it well down the candidates.

**Empty field.** When nothing is before the cursor, the swipe is read by the
decoder alone. The model could read it as the first word of a sentence, and on
the first words of real sentences that helps (the test split's first choice
with look-back rises from 88.8% to 89.3%). But a lone word in an empty field is
not reliably the start of a sentence: on 37,028 words drawn as often as they
are used in the test sentences, each swiped into an empty field, reading them
that way lowers first choice from 81.9% to 79.5%. Isolated-word accuracy is not
allowed to fall, so the empty field is left to the decoder. A sentence that
starts after other text does get the model's view of sentence starts.

**Look-back.** A swipe is read with only the words before it. The next word is
evidence too. When a second swipe follows directly, the three best readings of
the first are weighed again: each reading's own score plus how likely it makes
the second swipe (summed over the second swipe's candidates). If another
reading wins the pair by more than 4.0 in the decoder's log units, the first
word is changed and the second is read after it. Only a word that a swipe
wrote and nothing has touched since is ever changed: not a tapped word, not a
word the user picked from the bar, not a word followed by a space, punctuation
or any other key, and only while the text before the cursor still ends with the
word and its space. A changed word is taken back from what the engine
learned and the word it changed to is taught in its place.

#### How it was measured

`swipe-eval sentences` takes real sentences. Every word that the swipe
vocabulary holds is swiped by the generator and decoded with the words before
it as context. Words outside the vocabulary are taken as tapped: they are never
decoded, and they stand in the context as written. A generated path too short
to count as a swipe on the keyboard is a tapped word too. Four readers decode
the same paths: the decoder alone, a fixed bonus, context scoring, and context
scoring with look-back. The fixed bonus is the rule of swipe typing's first
release (1.6 for the model's first guess, 0.15 less for each rank after, for
its eight best guesses), applied to obadh-lm's next words. Each reader's
context is its own output, mistakes included, as for a person who never
corrects a word. The first word of every sentence is treated as typed into an
empty field. The engine is the keyboard's own bridge built as a Mac library,
with the bundled model files.

The sentences are public and are not copied into this repository
(`Tools/Swipe/prepare_sentences.py` reads them from their downloads):

- **Dakshina** (Roark et al., 2020), `dev` and `test`: sentences from Bangla
  Wikipedia.
- **BanglaTLit** (Fahim et al., 2024), validation and test: comments from
  social media.

Dakshina `dev` and BanglaTLit validation are the development split, Dakshina
`test` and BanglaTLit test the test split. The weights are fitted on BanglaTLit
validation alone: Dakshina is licensed CC BY-SA 4.0 and Obadh uses it only to
measure, never to train. The look-back margin was chosen on the development
split, as the smallest margin tried (2, 3, 4, 5, 6, 8) whose changes from
right to wrong there were no more than those of Obadh 1.1's look-back (5).
Nothing was chosen on the test split, which was decoded once.

**The sentences are held out from obadh-lm.** By its model card (Hugging Face
`unmukto/obadh-lm` at the commit `models.lock` pins), every training sentence
that shares a 5-gram with a Dakshina dev or test sentence or a BanglaTLit
validation or test comment was removed (13,948 benchmark sentences; the four
files read here hold 13,955 distinct lines, which agree up to normalisation),
and its BanglaTLit data is the train split only. The card records one known
overlap: 265 of the 2,493 BanglaTLit test comments begin a line of its
conversational training stream. That was not checked here with the training
data. The Dakshina numbers below have no such overlap.

About a quarter of the running words are outside the 60,000-word swipe
vocabulary and were not swiped (27% of Dakshina's, which is full of names, 21%
of BanglaTLit's).

#### Results

Test split, 63,593 swiped words in 8,414 sentences, iPhone-sized keyboard,
generated swipes. Intervals are 95% bootstrap intervals over sentences (2,000
samples, `Tools/Swipe/context_report.py`).

| Reader | First | Top 3 |
|---|---:|---:|
| Decoder alone | 82.40% (82.09 to 82.71) | 91.98% (91.77 to 92.18) |
| Fixed bonus | 83.29% (82.99 to 83.59) | 92.24% (92.04 to 92.46) |
| Context scoring | 88.31% (88.04 to 88.58) | 94.07% (93.88 to 94.27) |
| Context scoring with look-back | 88.83% (88.57 to 89.11) | 94.08% (93.89 to 94.27) |
| Intended word among the decoder's 32 best (ceiling) | 95.57% | |
| Obadh 1.1 (an n-gram next-word model), context with look-back | 85.28% | 92.79% |

| Gain in first choice over the fixed bonus | Points |
|---|---:|
| Context scoring | +5.02 (+4.80 to +5.25) |
| Context scoring with look-back | +5.54 (+5.30 to +5.76) |
| of which BanglaTLit comments (19,981 words): 78.17% to 86.75% | +8.58 (+8.08 to +9.06) |
| of which Dakshina sentences (43,612 words): 85.64% to 89.79% | +4.15 (+3.91 to +4.38) |

Top three rises by 1.83 points (1.70 to 1.95): 3.13 (2.86 to 3.39) on
BanglaTLit and 1.23 (1.11 to 1.37) on Dakshina. Obadh 1.1 measured 83.14% and
86.25% first with look-back on the same BanglaTLit and Dakshina words, so the
gain over it holds on the Wikipedia sentences alone.

The fixed bonus missed 10,624 words. For 7,808 of them (73.5%) the intended
word was among the 32 candidates the model is asked about, so that is the most
any re-ranking could recover. Context scoring reads 4,097 of them right and
gets 904 words wrong that the bonus had right. Net, it removes 30% of the
errors.

Look-back changed 353 words, 0.56% of swipes: 314 from wrong to right, 4 from
right to wrong (1.1% of its changes, 6 swipes in 100,000), 35 from one wrong
word to another. On the development split, where the margin was chosen, it was
272, 4 and 38. It also mends the first words of sentences, which the empty
field leaves to the decoder: their first choice rises from 78.95% to 80.24%
once the second swipe is read.

Other conditions, same test sentences (one decimal):

| Condition | Fixed bonus | Context with look-back |
|---|---:|---:|
| Context is the true text (a person who corrects every word), no look-back | 83.6% | 89.1% |
| A careful swiper (0.6 of the fitted scatter) | 90.7% | 94.8% |
| Empty field read as a sentence start (not shipped) | 83.3% | 89.3% |

Obadh 1.1 measured 85.28%, 92.50% and 85.67% with context in those three
conditions.

These are generated swipes. What carries over to people is unknown until
people's Bangla swipes exist; the generator's errors are scatter around the
right keys, and real mistakes may be more or less helped by context.

### Speed and memory

Measured on an Apple silicon Mac, release build, one thread: the Bangla
vocabulary decodes in 0.6 ms on average and 2.0 ms at the 99th percentile; the
159k English vocabulary in 0.8 ms and 4.4 ms. The target was 30 ms on a phone.
Isolated decodes of 30 to 150 ms appeared in long runs on a busy machine; they
do not repeat for the same swipe and look like scheduling, not the decoder.

Context costs more than the decode. obadh-lm answers per context, not per
word: a context the session has not kept costs one step of the model and the
normaliser of its rarer-word bands for that context, 3.01 ms for 32 words on
an M3 Max by the engine's notes, while a context the session kept (it keeps
the last four) answers in 0.04 ms. A swipe asks about its own context and, for
look-back, about one context for each other reading of the swipe before it:
2.4 contexts a swipe on average, each asked once. Over the 63,593 test swipes
on an M3 Max with engine 1.0.1 (two runs side by side, the other on 1.0.0):
the decode 0.60 ms on average and 2.1 ms at the 99th percentile; context
scoring 3.2 ms (7.6 ms), 3.9 ms (8.6 ms) with 1.0.0; context scoring with
look-back 8.0 ms (15.7 ms), 9.6 ms (18.2 ms) with 1.0.0. With each context
prepared first, untimed, as the keyboard does while the finger is down
(`--prepare contexts`), context scoring takes 0.08 ms (0.17 ms) and with
look-back 0.13 ms (0.29 ms), and every row of the results file but its three
timing columns is the same byte for byte.

On the simulator (iPhone 17, iOS 27.2, on the same Mac; engine in Release,
Swift optimised), from finger-up to the word in the document through the
production controller with the real engine, the points sent as a finger draws
them so the contexts are prepared while it is down (`SwipeCommitTimingTests`,
225 swipes a run, the runs of the two builds interleaved): 4.0 to 4.2 ms at
the median and 8.5 to 10.0 ms at the 99th percentile over three runs, 3.6 to
3.8 ms and 7.3 to 8.5 ms in two runs without the DEBUG signposts, as Release
has none; Obadh 1.1, whose n-gram model answered in about 0.1 ms, 4.5 to 4.8
ms and 9.5 to 11.1 ms over four runs. At the median a swipe spends about 2.1
ms on the engine queue (the decode, then the 32 words' scores in kept
contexts) and 1.8 ms on the main thread, against 1.7 ms and 2.5 ms in 1.1.
Asked at the finger-up, the same swipes took 11.8 to 12.2 ms and 17.5 to 19.1
ms, nearly all of it obadh-lm's cost per context: in `EngineBudgetTests` one
score call in a context not kept takes 3.0 ms at the median and 4.5 to 5.3 ms
at the 99th percentile. KNOWN-ISSUES KI-014 attributes the tail; a phone has
not been measured. Preparing adds about 0.1 ms to the main thread at the
swipe's start.
obadh-lm is the model next words already keep open, so the context adds no
file.

A space tapped at once after a swipe that followed fast typing finds the
engine queue still holding the typed word's ranking and the swipe's decode
(`SwipeCommitTimingTests.testASpaceRightAfterASwipe`, 155 spaces for each
time the finger stays down, 99th percentile in ms, one run each, interleaved):

| Finger down | Space touch-down | Space release | Longest while down |
|---|---:|---:|---:|
| 30 ms, Obadh 1.1 | 22.2 | 2.5 | 3.2 |
| 30 ms | 0.07 | 0.4 | 2.5 |
| 60 ms, Obadh 1.1 | 23.2 | 2.3 | 4.4 |
| 60 ms | 0.08 | 1.5 | 2.7 |
| 0 ms, Obadh 1.1 | 18.0 | 3.6 | 0 |
| 0 ms | 0.06 | 15.4 | 0 |

1.1 waited at touch-down for both. With the wait at the release, the decode
finishes while the finger is down and the longest the main thread is held is
the swipe's own commit, under 3 ms. The swipe in this test arrives whole, so
its context is prepared only just before its decode runs. A
tap with no time down at all, which no finger makes, waits at its release for
whatever is left: 15.4 ms.

The vocabulary is a 2.46 MB file that is mapped, so it adds address space but
almost no dirty memory: the process footprint grew 0.05 MB when it was mapped
and checked, and 1.2 MB over 2,000 decodes.

### Reproducing

```sh
swift build -c release --product swipe-eval
E=.build/release/swipe-eval

# recordings (download them yourself; see the header of prepare_human_traces.py)
python3 Tools/Swipe/prepare_human_traces.py futo test.jsonl futo-test.jsonl
python3 Tools/Swipe/prepare_human_traces.py howweswipe swipelogs/ hws.jsonl
python3 Tools/Swipe/read_aosp_dictionary.py main_en-US.dict english.tsv
python3 Tools/Swipe/build_swipe_lexicon.py english.tsv english.bin --frequency aosp
$E human english.bin futo-test.jsonl --lengths 1
$E human english.bin hws.jsonl --near-ends 1

# Bangla
$E synthetic Resources/ObadhModels/swipe/bn-swipe.bin --words 50000
$E synthetic Resources/ObadhModels/swipe/bn-swipe.bin --draw types --top 1000 --words 20000
$E synthetic english.bin --like futo-test.jsonl        # the generator against people
$E memory Resources/ObadhModels/swipe/bn-swipe.bin

# refit the weights
$E features english.bin futo-dev.jsonl dev.f32 --stride 2
python3 Tools/Swipe/fit_weights.py dev.f32 --swift Shared/Sources/Swipe/SwipeDecoderWeights.swift

# sentence context. The engine is the keyboard's own bridge, built as a Mac
# library from the published crate, with the bundled model files.
cargo rustc --manifest-path rust/ObadhBridge/Cargo.toml --release --locked --crate-type cdylib
python3 Tools/Swipe/prepare_sentences.py <obadh-romanization-data> sentences.tsv
C="Resources/ObadhModels/swipe/bn-swipe.bin sentences.tsv \
   --engine rust/ObadhBridge/target/release/libobadh_ios_bridge.dylib \
   --models Resources/ObadhEngine"
$E sentences ${=C} --split test --results test.tsv
python3 Tools/Swipe/context_report.py test.tsv
$E sentences ${=C} --split test --prepare contexts --results prepared.tsv
cmp <(cut -f1-12 test.tsv) <(cut -f1-12 prepared.tsv)   # timings aside, the same
$E sentences ${=C} --split test --context gold
$E sentences ${=C} --split test --sloppiness 0.6
$E sentences ${=C} --split test --empty-field context

# isolated words: 50,000 running words of the test sentences, each alone
python3 -c 'import random, sys
random.seed(7)
rows = [l.rstrip("\n").split("\t") for l in open(sys.argv[1], encoding="utf-8")]
words = [(r[1], w) for r in rows if r[0] == "test" for w in r[3].split()]
for i in range(50000):
    source, word = random.choice(words)
    print(f"test\t{source}\t{i}.0\t{word}")' sentences.tsv > isolated.tsv
I="Resources/ObadhModels/swipe/bn-swipe.bin isolated.tsv \
   --engine rust/ObadhBridge/target/release/libobadh_ios_bridge.dylib \
   --models Resources/ObadhEngine --split test"
$E sentences ${=I}
$E sentences ${=I} --empty-field context

# refit the context weights (BanglaTLit validation only), then choose the margin
$E sentences ${=C} --split dev --source banglatlit --features dev-context.f32
python3 Tools/Swipe/fit_context.py dev-context.f32 --swift Shared/Sources/Swipe/SwipeContextWeights.swift \
  --margin 4.0 --alternatives 3 --pool 32
for m in 2 3 4 5 6 8; do $E sentences ${=C} --split dev --set lookBackMargin=$m; done

# the cost of a swipe on a simulator or device: engine queue, and finger-up to commit
TEST_RUNNER_OBADH_BUDGETS=1 xcodebuild test -project Obadh.xcodeproj -scheme Obadh \
  -configuration Release -destination <device> -only-testing:ObadhEngineTests/EngineBudgetTests
TEST_RUNNER_OBADH_BUDGETS=1 xcodebuild test -project Obadh.xcodeproj \
  -scheme ObadhKeyboardLifecycleTests -destination <simulator> SWIFT_OPTIMIZATION_LEVEL=-O \
  -only-testing:ObadhKeyboardLifecycleTests/SwipeCommitTimingTests
```

`${=C}` is zsh's word splitting; in bash write `$C`.

## Tests

- `swift test --filter SwipeContextTests`: the fitted weights' direction,
  re-ranking with obadh-lm's answer and a hidden word put last, the empty field
  read by the decoder alone, the model asked about the decoder's pool after the
  whole text before the cursor, the look-back decision and its margin, and
  which swiped words are offered for look-back at all.
- `swift test --filter SwipeDecoderTests`: the vocabulary's checksum and engine
  pin, rejection of damaged files, clean paths of common words, the same swipe
  on small and large keyboards, the tap-or-swipe rule, spacing and backspace
  bookkeeping, the whole text before a swiped word as it is learned (a
  conjunct formed across the join included), ordered delivery of decodes, and
  a regression gate of 600 generated swipes (first choice at least 80%, top
  three at least 89%).
- `ObadhKeyboardLifecycleTests/KeyboardSwipeTypingTests`: the production touch
  surface and controller with a scripted finger. What stays a tap, what
  becomes a swipe, coexistence with slides, two thumbs, the space-bar cursor,
  delete and long press, the fields that are never swiped, and that the same
  taps leave the same text with the feature on and off. With the real engine
  and model: a second swipe changes the first word (`sara` then `diyeche`
  gives সাড়া দিয়েছে where `sara` alone gives সারা), leaves it when the pair
  reads no better, and never changes a tapped word, a word followed by the
  space key, a word chosen from the bar, or a word in a document that changed.
  A letter or space landing before the decode finishes waits at its release,
  not its touch-down, and still follows the swiped word; a delete waits at
  touch-down and takes the whole word back.
- `ObadhKeyboardLifecycleTests/KeyboardEngineSessionTests`: a look-back change
  takes back what the first reading taught and teaches its replacement, the
  first swipe in a field asks the model nothing, and a swipe whose finger-up
  comes before the one before it is decoded is read after it. While the
  finger is down the engine queue prepares exactly the contexts the finger-up
  reads, the swipe's own last; a key touched meanwhile drops the preparation
  not started; a space touched while a swipe is read asks nothing ahead of it.
- `swift test --filter SwipeContextTests` also checks that the preparation
  order covers exactly the contexts a finger-up asks about, the swipe's own
  last, and that they fit the four contexts the engine keeps;
  `SwipeDecoderTests`, that a preparation is taken over by its own swipe and
  dropped for anything else; `LanguageModelBandsTests`, the reading of
  obadh-lm's band edges and one word of each rarer band from its file.
- `ObadhEngineTests/ObadhEngineIntegrationTests`: the bands read from the
  bundled obadh-lm, and preparing a swipe's contexts changes no bit of the
  scores asked after it.
- `ObadhKeyboardLifecycleTests/SwipeCommitTimingTests` (finger-up to the
  word, and a space at once after a swipe) and the swipe case of
  `ObadhEngineTests/EngineBudgetTests`: the timings under
  [Speed and memory](#speed-and-memory). They run only when asked.
- `ObadhKeyboardUITests/KeyboardSwipeTypingUITests`: real touches. A
  multi-point finger path goes through the system to the extension in a host
  app's field. XCTest's public gestures only draw straight lines, so the test
  builds the event path itself. Enable Obadh on the simulator first, then turn
  the preference on in the extension with `scripts/sim-kbd.py debug swipe:on`
  (the simulator gives the app and the extension separate preferences).

The debug channel gained `swipe:on`, `swipe:off` and `swipe:<letters>`, which
swipes a straight path through those keys.

## Limits and what is not known

- **Bangla accuracy with real fingers is unknown.** Every Bangla number above
  comes from a generator fitted to English swipes. It needs people.
- **Not yet on a device.** Latency, memory under the extension's ceiling, how
  the trail looks on real glass keys, and whether the 1.15 key-width threshold
  feels right under a thumb are all unverified. The simulator and scripted
  fingers cannot settle them.
- **Two-letter words on neighbouring keys cannot be swiped.** `er` (এর) is a
  slide from one key to the next, which is drag-select and types `r`. Such
  words are tapped.
- **iPhone only.** On iPad a downward drag on a letter is the flick for its
  second glyph, and the two gestures have not been reconciled.
- **Vocabulary.** 60,000 words in the engine's own spelling plus three alias
  families. A name, a rare word, or a casual spelling the engine does not
  accept is typed by tapping. Capital-letter phonetics (`T`, `N`, `I`) share a
  path with their lower-case forms and are told apart by frequency only.
- **No English.** Obadh on iOS has no English layout, so there is nothing to
  swipe English on. The decoder itself is language neutral.
- **Context is measured on generated swipes only,** and on sentences from
  Wikipedia and social media comments. It removes about 30% of first-choice
  errors there, more on comments than on Wikipedia text. See
  [Results](#results).
- **Context costs about 3 ms a context on the simulator,** paid while the
  finger draws. A swipe drawn faster than its contexts are prepared leaves the
  rest for its finger-up (KNOWN-ISSUES KI-014); a swipe that arrives whole, as
  in `testASpaceRightAfterASwipe`, pays all of it there. Making it cheaper is
  the engine's work.
- **A look-back change is silent.** The earlier word changes with no cue, and
  the bar then holds the later swipe's readings, so the changed word can only be
  put back by retyping it. One change in eighty-eight was wrong on the test split,
  one in seventy-nine on the development split.
- **The empty field gets no context,** by decision, not by necessity. Reading
  it as a sentence start helps the first words of real sentences and costs 2.4
  points on words drawn as often as they are used.
- **Swiped words teach the engine** as automatic choices; backspace right
  after a swipe takes that back, choosing another reading takes it back and
  teaches the chosen word as a tap, and a look-back change takes back the
  first reading and teaches the word it changed to. The decoder itself does
  not learn a user's swiping.
- **No haptic or sound on commit,** and the trail's width, colour strength and
  lifetime are first guesses.
- **VoiceOver** turns the feature off; that path has no automated test.
- **Rebuilding the vocabulary depends on obadh-android's tool.**

## Where this belongs

In the engine, eventually. The decoder is geometry plus a vocabulary, with no
platform in it: it takes key centres, a path and a word list. The vocabulary is
the inverse of the engine's own transliteration rules, pinned to the engine's
word list and filtered by the engine's safety list, and the context term reads
obadh-lm's probabilities through the engine already. Android
would gain the most, since its Bangla glide typing currently rests on a closed
decoder that its Play build has to leave out.

A possible shape, additive to the C ABI: a handle opened on a vocabulary file,
and one call that takes 26 key centres, the key pitch, the samples and the
context and returns packed candidates with scores. Clients keep what is theirs:
when a touch becomes a swipe, the trail, spacing, backspace and what the bar
shows. This follows the split already in place for autocorrect, where the
engine supplies mechanism and the client owns policy.

The context term uses the engine's C ABI as it is:

```c
size_t obadh_session_score(ObadhSession *session,
                           const uint8_t *committed, size_t committed_len,
                           const uint8_t *words, size_t words_len,
                           uint8_t *out, size_t cap, uint32_t *status);
```

`words` is a packed list of up to 64 words. The session is brought to the
committed text, and the answer is one record per word: obadh-lm's log
probability of the word after the sentence so far, and flags for a word the
model knows and a word the safety list hides there. How the scores are weighed
against a path is the client's, fitted on the client's own decoder.

The Swift implementation here is the prototype; its measurements, weights,
generator and tests are meant to move with it.
