# Autocorrect, auto-insert, and learning

The [engine](https://github.com/nsssayom/obadh_engine) supplies *signals*;
this client owns *policy*. A data-dependent policy that the engine's CI cannot
test (it runs without the model files) does not live in the engine. The engine
ships provenance instead: for every correction the generator's channel, costs,
frequency and confidence (`obadh_model_detailed`, and the gate section of
`obadh_session_rank`), and the literal's lexicon frequency
(`obadh_model_frequency`). The engine README states the result plainly:
whether to silently apply a correction "is a client decision."

## The suggestion flow

The inline composition remains the deterministic transliteration
(`obadh_transliterate_keys`, which needs no model). One background
`obadh_session_rank` query, with the text before the word as context, supplies
both lists the keyboard needs:

- **the bar's order:** every candidate once, best first in the order the
  engine's ranker learned (the literal always shows first, the rest follow in
  that order);
- **the generator's own list,** in the generator's order, which the auto-insert
  gate and the exact-loanword default read whatever order the bar shows.

Stale generations are discarded. Without a ranker the bar keeps the
generator's order; without a lexicon there is no ranking and the bar shows the
literal.

The engine bounds the keys of one word at 64 scalars or 256 bytes:
`obadh_transliterate_keys`, `obadh_model_detailed` and `obadh_session_rank`
answer status 5 and nothing past it. A longer word (a long run of "haha", a
pasted string) keeps its literal, taken from `obadh_transliterate` after the
same khanda-ta escape (`PreeditBound`), and gets no ranking or correction;
space commits it as shown. Backspacing back within the bound ranks it again.

**Exact English loanwords are the exception to literal-first behavior.** The
engine already matches them case-insensitively (source 9, Roman repair cost 0).
The highest-ranked exact match leads the ribbon and commits on Space, Return or
punctuation, even with Auto-Insert Corrections off. The literal is the quoted,
tappable second entry, including when it is a dictionary word. Identical entries
are deduplicated. Exact matches bypass typo costs, frequency thresholds and learned
spelling protection; explicitly tapping the literal still commits that spelling
for this occurrence. Fuzzy loanwords never receive this exception.

Other input retains literal-first ordering, quoting non-dictionary literals.
Keeping a spelling still protects it from ordinary auto-insertion.

## The auto-insert gate

Auto-insert is on unless the user turns it off (Settings → Autocorrect). After
the exact-loanword policy above, space commits the top correction of the
generator's list instead of the literal only when **every** hurdle passes
(`AutoInsertGate` in `Shared/Sources/Engine/`):

1. **Typed length and case.** The keys hold at least three characters and no
   capital letter. One- and two-letter words are complete as typed, and in
   Obadh a capital names a different letter (`Na` is ণা).
2. **Not user-protected.** Neither the literal nor the correction is a
   spelling the engine protects for this user.
3. **Confident channel.** The candidate must come from a typo-shaped channel:
   edit-distance, diacritic edit, orthographic vowel-length, consonant
   confusion, roman-repair-exact, or loanword-exact. Completion and fuzzy
   channels never fire; *unknown channel codes never fire* (the codes are
   frozen and append-only, so a future engine can add channels without
   changing this client's behavior).
4. **Per-channel cost ceiling.** The engine's costs are channel-specific
   weighted distances, not grapheme counts: মানুস→মানুষ reports edit cost 3
   through consonant-confusion for a single swap. Ceilings: confusion ≤ 3,
   everything else ≤ 1, roman repair ≤ 1.
5. **Frequency floor** (40): the correction must be a common-enough real word.
6. **Baseline rule.** The typed literal must be a non-word, *or* a rare
   lexicon word that the correction out-frequencies **50×** (the ratio rule).
   The ratio is what fixes `manus`→মানুষ (baseline frequency 49 vs 95,278)
   and `bondu`→বন্ধু, whose typed forms are themselves lexicon entries and so
   are invisible to any non-word gate.

The learned transliteration channel (source 12) is judged on its calibrated
confidence instead of steps 3 to 6: at 900 thousandths or more it fires; from
500 the ratio rule and the frequency floor still apply; below 500 it never
fires. The integration tests pin `valo`→ভালো, `plz`→প্লিজ, `jonno`→জন্য and
`banhla`→বাংলা among the words it corrects.

Only the first correction that differs from the literal is judged, and the bar
must show it (next section).

Every constant is calibrated by integration tests that run against the real
model files with a pinned model fingerprint; see [testing.md](testing.md). If a
threshold needs to move, the tests move with it or fail loudly. The engine's
shared typing cases state the same rule as data (`gate.json` beside
`cases.json` in the engine's `tests/typing-cases`), and the keyboard runs every
case that applies to iOS.

## What a commit may insert

Space, Return and punctuation insert what the bar shows, by two rules:

- Once the bar shows the engine's answer for the open word, a target the bar
  does not show is never applied. That holds for the exact loanword, for the
  gate's correction, and for a correction in the last slot when the open
  word's emoji take that slot.
- A commit that arrives before any answer finds nothing shown for the word.
  The composer then asks the engine for the generator's list once
  (`obadh_model_detailed`) and applies an exact loanword only, so a loanword
  does not depend on typing speed (shared typing case
  `loanword-before-answer`). Letter previews remain synchronous
  transliteration only, and a resolved word reuses its result.

## Undo

Backspace right after a commit that changed the typed word (a correction or an
exact loanword) puts back what was typed. Any other key ends that chance.

## Next-word suggestions

At a word boundary the ribbon offers next words from `obadh_session_suggest`:
obadh-lm's predictions after the text before the cursor, with what the user
taught the engine merged in. Wherever the cursor is, the text before it is the
context. At the start of a field, or in a host that gives no context, there is
no text to follow and no next word is offered, as on the web. The engine session
is kept in step with the field: after a cursor move, a host edit or the
keyboard's appearance it calls `obadh_session_sync` with the text before the
cursor on the engine queue, so the next query starts warm. It never syncs from
`textWillChange`, when the proxy can still describe the field being left, so
the first sync in the next field reads that field.

Three gates decide what the engine is given (see
[input-field-context.md](input-field-context.md#what-the-engine-is-given)):
reading (sync, next words, a swipe's context) in any field Obadh composes
Bangla in, names included; ranking where correction is allowed, so not in a
name field; learning in ordinary text only. A secure field opens none of them,
and no text of it reaches the engine.

## Personal learning

Learning is the engine's (`obadh_personal_learn`). Each commit teaches one
event with the text before the word as context, and returns a receipt:

| Event | When |
|---|---|
| typed (0) | A commit trigger committed the literal |
| automatic kept (1) | A commit trigger committed a gate correction or an exact loanword; a swipe committed its word, or the next swipe changed it to another reading |
| tapped (2) | A tap on a correction, a correction for the word at the cursor, a next word, or another reading of a swipe |
| explicit keep (3) | A tap on the quoted literal |
| undo (4) | Backspace put the literal back after an automatic replacement |

An undo also unlearns the replacement's receipt (`obadh_personal_unlearn`), and
so does backspace right after a swipe, a tap on another reading of it, or
the next swipe changing it. The
engine decides what a keep or an undo protects. Nothing is learned from a
smiley, a word emoji that replaces the open word, literal-mode input (email,
URL and the like), a field that does not learn, or keys without a Roman
letter. An emoji for a phrase commits the open word as typed and learns it
once (see [emoji.md](emoji.md)).

## Saving and clearing

The keyboard is the one writer of the personal store. `PersonalStore` keeps it
in the App Group (`Library/Application Support/ObadhKeyboard`): the engine's
exported store, a clear marker holding a generation number, and a lock file
that serializes the app and the keyboard. The engine's personal store is one
per process, and so is `PersonalSync`: every keyboard controller in the
process gets the same one, and it serializes calls from their engine queues on
its own lock.

- It loads the store against the marker once per process, when the model
  first opens. A controller made later (iOS can make a second one while the
  first still has a save waiting) loads nothing, so an older snapshot never
  replaces what was learned since. A snapshot is never newer than the marker,
  so the marker is the one thing on disk that can be ahead of the engine. A
  store older than the marker loads empty. A store the engine refuses
  (damaged, from a newer engine, newer than the marker, too large) is moved
  aside as `personal.obpersonal.unreadable-<time>`, never overwritten, and
  typing starts fresh.
- A store that cannot be read (before the first unlock) is left alone and
  nothing is saved; the next appearance of the keyboard loads it.
- It saves two seconds after the first learn of a burst, and when the keyboard
  goes away. Before every save it reads the marker under the lock: if the app
  cleared since, the keyboard clears too and writes nothing. An empty export
  is a failed one and never replaces the file; the next save tries again.

Clear Learned Words in the app raises the marker and, in the same locked
step, deletes everything else in the directory: the store, its aside copies,
the 0.x snapshot and any temporary file an interrupted atomic write left
(`<name>.sb-…`, a hidden `.dat…` file, a "(A Document Being Saved By …)"
folder), since each can hold learned words. It then posts a Darwin
notification. The work runs off the main thread. If the marker is there but
cannot be read (before the first unlock, or not a number), or cannot be
written (a full disk), the screen says the clear failed and nothing is
deleted. If something it had to delete is still there afterwards, the screen
says the clear failed too: the marker has moved, so no keyboard loads or saves
those words again, and the next clear deletes them.
A running keyboard clears at once on the notification and checks the marker
again whenever it appears, so cleared words are never offered or saved again.

Learned data in formats the engine does not import (a learned-word list in the
shared defaults and an autosuggest snapshot beside the store) is deleted once
by the app and the keyboard, off the main thread and under the lock, with the
temporary files of an interrupted write.

### Where the keyboard stands with the App Group

When the model opens the keyboard probes the group and logs one line,
`OBADH-PERSONAL container=… store=… access=… state=… clear=…`, so a device
log shows which case it is in. Without Full Access a keyboard is in the second
or the third; the line shows which.

| Case | Store | How the app's clear reaches it |
|---|---|---|
| Container writable (`access=writable`) | The group snapshot, saved as above | The marker (`clear=marker`) |
| Container readable only (`access=readOnly`) | In memory, loaded from the group snapshot; saves fail and are retried at the next appearance | The marker (`clear=marker`) |
| No container, or one the keyboard cannot list (`container=absent` or `access=unreachable`) | In memory only, starting empty | The notification alone (`clear=notification-memory`) |

On December 13, 2026, the iPad Pro M4 on iPadOS 27.2.1 reported
`container=present store=appGroup access=readOnly state=ready clear=marker`
with Full Access off. The keyboard typed in the prose field and the app's
Clear Learned Words check reported success. With Full Access on, the same
device reported `access=writable`.

In the last case nothing the app writes reaches the keyboard: the marker and
the snapshot look absent. The keyboard keeps nothing on disk, so what Clear
cannot reach does not exist. A running keyboard drops what it holds on the
notification; one that is not running holds nothing. Learning lasts only as
long as the keyboard's process. `PersonalStore.keepsLearningWhereTheAppCannotClear`
is the one switch for this: on, learning is kept in the keyboard's own
Application Support instead (`clear=notification-private`). Clear then
reaches only a running keyboard, which deletes those files on the
notification; a keyboard that was not running loads the words again the next
time it opens. It is off.

Learning an earlier build kept in the process's own
`Application Support/ObadhKeyboard` is out of the app's reach, so it is
deleted with the data in formats the engine does not import.
