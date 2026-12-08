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

Since November 2026 a swipe is also read in its sentence: the engine's
next-word model scores the decoder's candidates after the text before the
cursor, and the previous swiped word may change when the next swipe makes
another reading clearly more likely. On held-out real sentences, swiped by the
generator, that raised first-choice accuracy from 82.9% to 85.3%. See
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
safety list checksum, and a unit test fails when `bn.fst` changes without the
vocabulary being rebuilt.

Because the Bangla text is stored with each path, decoding never calls the
engine.

To rebuild after an engine or model bump:

```sh
# in obadh-android (see its docs/bangla-glide.md)
cargo run --release --locked --features gesture-tools --bin gesture-lexicon -- \
  <bn.fst> build/bangla-gesture.tsv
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

A decode runs on the engine queue and its result comes back on the main
thread. Nothing may be typed ahead of a swiped word, so any touch that lands
while a decode is still out waits for it and applies its result first
(`SwipeTypingSession.finishPending`). With decodes taking about a millisecond
this wait is not expected to be felt; a device has to confirm it.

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

The decoder's 32 best candidates are given to the engine's next-word model with
the text before the cursor (`obadh_autosuggest_score_candidates`, see
[Where this belongs](#where-this-belongs)). For each word the model answers
with the probability it ranks its own suggestions by, or says that it does not
list the word after this context. `SwipeContextRescorer` adds a weighted sum of
nine measurements of that answer to the decoder's score: the word's log
probability when listed, how much backing off cost when it is not, the word's
frequency in the swipe vocabulary (which stands in for the unigram probability
the model does not keep for rare words), and which length of context the model
had seen the word after. The weights are fitted, as the decoder's are:
`Tools/Swipe/fit_context.py` trains them on swiped sentences of BanglaTLit's
validation split so that a softmax over one swipe's candidates puts its mass on
the intended word. The decoder's own score keeps a weight of one.

This replaces the fixed bonus that swipe typing first shipped with (1.6 for the
model's first guess, 0.15 less for each rank after, for its eight best guesses).

**Empty field.** When nothing is before the cursor, the swipe is read by the
decoder alone, exactly as before context scoring existed. The model could read
it as the first word of a sentence, and on the first words of real sentences
that helps (83.1% against 78.9% on the test split). But a lone word in an empty
field is not reliably the start of a sentence: on words drawn as often as they
are used, reading them that way lowers first-choice accuracy from 86.1% to
84.4%. Isolated-word accuracy was not allowed to fall, so the empty field is
left alone. A sentence that starts after other text does get the model's view
of sentence starts.

**Look-back.** A swipe is read with only the words before it. The next word is
evidence too. When a second swipe follows directly, the three best readings of
the first are weighed again: each reading's own score plus how likely it makes
the second swipe (summed over the second swipe's candidates). If another
reading wins the pair by more than 5.0 in the decoder's log units, the first
word is changed and the second is read after it. Only a word that a swipe
wrote and nothing has touched since is ever changed: not a tapped word, not a
word the user picked from the bar, not a word followed by a space, punctuation
or any other key, and not when the text before the cursor no longer ends with
the word and its space.

A word that the engine's safety list forbids after the previous word (the
list's context pairs) is moved to the end of the candidates.

#### How it was measured

`swipe-eval sentences` takes real sentences. Every word that the swipe
vocabulary holds is swiped by the generator and decoded with the words before
it as context. Words outside the vocabulary are taken as tapped: they are never
decoded, and they stand in the context as written. A generated path too short
to count as a swipe on the keyboard is a tapped word too. Four readers decode
the same paths: the decoder alone, the old fixed bonus, context scoring, and
context scoring with look-back. Each reader's context is its own output,
mistakes included, as for a person who never corrects a word. The first word of
every sentence is treated as typed into an empty field.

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
split. Nothing was chosen on the test split.

The test split was decoded twice. The first set of weights had been fitted on
the whole development split, Dakshina included; that was a mistake against the
rule above, caught before anything was committed. The weights were refitted on
BanglaTLit validation, the margin chosen again on the development split, and
the test split decoded again. The first run's result was 85.5% with look-back
against the 85.3% reported here; the refit was not chosen for its test score.

**The sentences are held out from the next-word model.** The model was trained
on Wikipedia, news, books and three colloquial sets (BanglaTLit's train split
among them), and its builder drops every training sentence that shares a
5-gram with a Dakshina dev or test sentence or a BanglaTLit validation or test
comment (`data/autosuggest/corpus/benchmark-exclusions.txt` in the engine,
65,793 sentences dropped). This was checked for the benchmark as prepared
here, with the engine's own hashing: all 15,741 benchmark sentences have every
5-gram on that exclusion list, and of the training corpus's 13.4 million
sentences the 17,454 that are word for word a benchmark sentence (10,008 of
them in BanglaTLit's train split) are all ones the rule drops. The model file
measured is byte for byte the one in the engine's data and in this keyboard
(SHA-256 `1c40bde1…9ec7cb`). Without that exclusion the gain below would be
inflated.

About a quarter of the running words are outside the 60,000-word swipe
vocabulary and were not swiped (27% of Dakshina's, which is full of names, 21%
of BanglaTLit's).

#### Results

Test split, 63,593 swiped words in 8,414 sentences, iPhone-sized keyboard,
generated swipes. Intervals are 95% bootstrap intervals over sentences.

| Reader | First | Top 3 |
|---|---:|---:|
| Decoder alone | 82.40% | 91.98% |
| Fixed bonus (before) | 82.90% | 92.14% |
| Context scoring | 85.02% | 92.79% |
| Context scoring with look-back | 85.28% | 92.79% |
| Intended word among the decoder's 32 best (ceiling) | 95.57% | |

| Gain in first choice over the fixed bonus | Points |
|---|---:|
| Context scoring | +2.12 (+1.94 to +2.31) |
| Context scoring with look-back | +2.38 (+2.20 to +2.57) |
| of which BanglaTLit comments (19,981 words): 77.67% to 83.14% | +5.48 (+5.09 to +5.87) |
| of which Dakshina sentences (43,612 words): 85.29% to 86.25% | +0.96 (+0.77 to +1.16) |

Top three rises by 0.65 points (0.55 to 0.75): 1.97 on BanglaTLit and 0.05
(-0.04 to 0.15) on Dakshina, where it is unchanged.

The gain is large on comments and small on Wikipedia sentences. Comments are
what the weights were fitted on and what the next-word model's colloquial data
resembles; they are also closer to what a phone keyboard is used for.

The fixed bonus missed 10,877 words. For 8,061 of them (74%) the intended word
was among the 32 candidates the model is asked about, so that is the most any
re-ranking could recover. Context scoring reads 2,317 of them right and gets
967 words wrong that the bonus had right. Net, it removes about 14% of the
errors, and most of what context could in principle fix is still unfixed.

The reason is the model, not the combination. It keeps the 32 likeliest words
after each context and the 4,096 likeliest words overall. On the development
split it had seen the intended word after the words before it for 40% of
swipes, and on those first-choice accuracy rose from 92% to 98%. For the other
60% it can only say that the word was not expected, and accuracy went from 84%
to 85%. Richer measurements (probability by context length, squares, the
decoder's score rescaled) did not help. A next-word model that keeps more of
its bigrams is what would raise this further.

Look-back changed 160 words, 0.25% of swipes: 150 from wrong to right, 2 from
right to wrong (1.2% of its changes, 3 swipes in 100,000), 8 from one wrong
word to another. On the development split, where the margin was chosen, it was
111, 5 and 5.

Other conditions, same test sentences:

| Condition | Fixed bonus | Context with look-back | Gain |
|---|---:|---:|---:|
| Context is the true text (a person who corrects every word), no look-back | 83.02% | 85.28% | +2.26 (+2.08 to +2.46) |
| A careful swiper (0.6 of the fitted scatter) | 90.36% | 92.50% | +2.14 (+1.98 to +2.30) |
| Empty field read as a sentence start (not shipped) | 82.90% | 85.67% | +2.77 (+2.57 to +2.97) |

Isolated words, 49,809 drawn as often as they are used and each swiped into an
empty field: 86.1% first and 93.2% top three with context scoring, the same as
the decoder alone, because in an empty field it is the decoder alone. The fixed
bonus it replaces scored 86.0%.

These are generated swipes. What carries over to people is unknown until
people's Bangla swipes exist; the generator's errors are scatter around the
right keys, and real mistakes may be more or less helped by context.

### Speed and memory

Measured on an Apple silicon Mac, release build, one thread: the Bangla
vocabulary decodes in 0.6 ms on average and 2.0 ms at the 99th percentile; the
159k English vocabulary in 0.8 ms and 4.4 ms. The target was 30 ms on a phone.
Isolated decodes of 30 to 150 ms appeared in long runs on a busy machine; they
do not repeat for the same swipe and look like scheduling, not the decoder.

Context adds little. On the same Mac, over the 63,593 test swipes: the decode
itself 0.56 ms on average and 1.9 ms at the 99th percentile, 2.9 ms at most;
asking the model about 32 candidates and re-ranking them 0.03 ms (0.04 ms at
the 99th percentile); with look-back, which asks up to twice more, 0.07 ms
(0.12 ms). The whole read stays under 5 ms. A phone is slower by some factor that has not
been measured; the model file is the one next-word suggestions already keep
mapped, so no memory is added.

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

# sentence context. The engine is loaded as a dynamic library:
#   (in obadh_engine, branch feature/context-scoring) cargo build --release --features cabi
python3 Tools/Swipe/prepare_sentences.py <obadh-romanization-data> sentences.tsv
C="Resources/ObadhModels/swipe/bn-swipe.bin sentences.tsv \
   --engine <obadh_engine>/target/release/libobadh_engine.dylib \
   --model Resources/ObadhModels/autosuggest/autosuggest-ngram-c64.bin"
$E sentences ${=C} --split test --results test.tsv
python3 Tools/Swipe/context_report.py test.tsv
$E sentences ${=C} --split test --context gold
$E sentences ${=C} --split test --sloppiness 0.6
$E sentences ${=C} --split test --empty-field context

# refit the context weights (BanglaTLit validation only), then choose the margin
$E sentences ${=C} --split dev --source banglatlit --features dev-context.f32
python3 Tools/Swipe/fit_context.py dev-context.f32 --swift Shared/Sources/Swipe/SwipeContextWeights.swift \
  --margin 5.0 --alternatives 3 --pool 32
$E sentences ${=C} --split dev --set lookBackMargin=4
```

`${=C}` is zsh's word splitting; in bash write `$C`.

## Tests

- `swift test --filter SwipeDecoderTests`: the vocabulary's checksum and engine
  pin, rejection of damaged files, clean paths of common words, the same swipe
  on small and large keyboards, the tap-or-swipe rule, spacing and backspace
  bookkeeping, ordered delivery of decodes, and a regression gate of 600
  generated swipes (first choice at least 80%, top three at least 89%).
- `swift test --filter SwipeContextTests`: the engine's score records packed
  and parsed, re-ranking, the empty field read by the decoder alone, the
  look-back decision and its margin, and which swiped words are offered for
  look-back at all.
- `ObadhKeyboardLifecycleTests/KeyboardSwipeTypingTests`: the production touch
  surface and controller with a scripted finger. What stays a tap, what
  becomes a swipe, coexistence with slides, two thumbs, the space-bar cursor,
  delete and long press, the fields that are never swiped, and that the same
  taps leave the same text with the feature on and off. With the real engine
  and model: a second swipe changes the first word (`sara` then `diyeche`
  gives সাড়া দিয়েছে where `sara` alone gives সারা), leaves it when the pair
  reads no better, and never changes a tapped word, a word followed by the
  space key, a word chosen from the bar, or a word in a document that changed.
- `ObadhEngineTests`: `obadh_autosuggest_score_candidates` through the bridge
  against the shipped model.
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
  Wikipedia and social media comments. It removes about 14% of first-choice
  errors there, far more on comments than on Wikipedia text. The next-word model keeps too few words per context to do
  more; see [Results](#results).
- **A look-back change is silent.** The earlier word changes with no cue, and
  the bar then holds the new swipe's readings, so the changed word can only be
  put back by retyping it. One change in eighty was wrong on the test split,
  one in twenty-four on the development split.
- **The empty field gets no context,** by decision, not by necessity. Reading
  it as a sentence start gains 4.2 points on the first words of real sentences
  and loses 1.7 on words drawn by frequency.
- **The engine it needs is not published.** `obadh_autosuggest_score_candidates`
  is on the engine's `feature/context-scoring` branch.
  `rust/ObadhBridge/Cargo.toml` patches the engine to a checkout of that
  branch beside this repository until a release carries it.
- **Swiped words are fed to the engine's learning** like tapped ones, and so is
  a word that look-back changes, but the decoder does not learn a user's
  swiping. Words the user has taught the engine do not yet count as context:
  the scores come from the shipped model alone.
- **No haptic or sound on commit,** and the trail's width, colour strength and
  lifetime are first guesses.
- **VoiceOver** turns the feature off; that path has no automated test.
- **Rebuilding the vocabulary depends on obadh-android's tool.**

## Where this belongs

In the engine, eventually. The decoder is geometry plus a vocabulary, with no
platform in it: it takes key centres, a path and a word list. The vocabulary is
the inverse of the engine's own transliteration rules, pinned to the engine's
word list and filtered by the engine's safety list, and the context term wants
the next-word model's probabilities, not the ranks a client can see. Android
would gain the most, since its Bangla glide typing currently rests on a closed
decoder that its Play build has to leave out.

A possible shape, additive to the C ABI: a handle opened on a vocabulary file,
and one call that takes 26 key centres, the key pitch, the samples and the
context and returns packed candidates with scores. Clients keep what is theirs:
when a touch becomes a swipe, the trail, spacing, backspace and what the bar
shows. This follows the split already in place for autocorrect, where the
engine supplies mechanism and the client owns policy.

The first piece of that is in the engine now, on its
`feature/context-scoring` branch, unpublished:

```c
size_t obadh_autosuggest_score_candidates(const ObadhAutosuggest *autosuggest,
                                          const uint8_t *context, size_t context_len,
                                          const uint8_t *candidates, size_t candidates_len,
                                          uint8_t *out, size_t cap);
```

`candidates` is a packed string list of up to 256 words. The answer is one
10-byte record per word: the cost (`-ln P` times 2048) on the scale the model
ranks its own suggestions by, the word's unigram cost when the model lists it,
the longest n-gram that lists the word after the context (0 when none does,
and the cost is then only what backing off cost), and flags for words outside
the model's vocabulary and words the safety list forbids here. It is additive
(the ABI version stays 3), stateless, and takes about 0.03 ms for 32 words.
How the scores are weighed against a path is the client's, fitted on the
client's own decoder.

The decoder itself has not moved. The Swift implementation here is the
prototype; its measurements, weights, generator and tests are meant to move
with it.
