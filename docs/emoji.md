# Emoji: suggestions, search, and the data pipeline

Emoji reach the bar in two ways, both answered by the engine: emoji for the
word or phrase being typed, and the emoji of a smiley. The emoji panel, with
its catalog and search, is the app's own data.

## Word and phrase emoji

While a Bangla word is being composed, up to three emoji appear in the
ribbon's last slot (the top two text candidates always survive), matching the
native keyboard. They come from `obadh_model_word_emoji`, asked about the text
before the caret with the open word's literal at its end. Of the last three
words the longest key wins, so a phrase of two or three words (শুভ জন্মদিন)
matches before its last word alone. A line break or punctuation ends a phrase.
Emoji are offered only for a whole word: nothing word-like may touch the open
word on either side.

What a tap does depends on what the emoji was offered for:

- **The open word alone.** The emoji **replaces** the word, because the typed
  text was the emoji's query ("rag" + tap on 😡 gives 😡, not the word plus
  the emoji). Nothing is learned.
- **A phrase of two or three words.** The phrase stays as it shows, and the
  emoji follows it after a space (with no space where the host turns off
  smart spacing): শুভ কামনা 🍀. The open word commits as its
  literal (a correction never changes the phrase the emoji was offered for)
  and is learned once, as typed.
- **After a commit.** The committed word's emoji stay offered beside the next
  words until the next letter, a cursor move or a field change, and a tap puts
  the emoji in at the caret: রাগ 😠. They are the emoji of the word as typed;
  when the gate replaced it, they are not looked up again for the
  replacement.

A tap ends the offer and adds the emoji to the panel's recents.

The engine's `bn_emoji.bin` is built from its reviewed word and phrase map
(`data/emoji/map.tsv` in the engine) with CLDR's Bengali annotations; see the
engine's documentation for how it is made. Without that file the model opens
without word emoji, and everything else works.

## Smileys

`obadh_smiley` recognises smileys (`:)`, `:-)`, `:D`, `<3`, and the rest of the
engine's table) as tokens at a visible word boundary, in prose fields that
allow corrections and are not name fields. A recognised smiley:

- stays exactly as typed in the field, at every commit: space, Return,
  punctuation;
- offers its emoji in the bar, with the smiley as typed beside it, quoted;
- is replaced by its emoji when that is tapped, followed by a space;
- teaches the engine nothing.

A Bangla digit typed on the numbers page finishes a smiley as typed: `<৩` stays
`<৩`, with ❤️ offered. A Bangla digit never starts one, and the field never
gets an ASCII digit the user did not type. Inside a word, a URL or an
unfinished alias nothing matches.

## The data pipeline

The emoji panel's data is built offline by `scripts/generate-emoji-data.py`
from Unicode's `emoji-test.txt` and CLDR's English annotations (the catalog,
`emoji.bin`), and CLDR's Bengali annotations (the Bangla search index,
`emoji-bn-search.bin`). Bangla search candidates are ranked by
name-centrality first (an emoji whose *primary name* is the word beats one
that merely mentions it, so নাক → 👃, not 😤), then by Unicode usage
frequency, which is used at build time only and never ships.

## Search

The emoji key opens a local Unicode/CLDR panel with categories, recents, and
search. Search runs in English by default with an in-bar EN⇄BN toggle (the
default lives in the app's settings). Tapping the field reveals the search
keyboard and its caret. **Search** hides the keys and keeps the results.
**Back to typing** returns to the draft. The Bangla side transliterates the query
with the engine, then reads `emoji-bn-search.bin` with prefix and multi-term
matching, plus a fuzzy fallback: grapheme edit-distance against the closed
keyword vocabulary, which is safe to be aggressive with because the only
candidates are emoji keywords. Skin tones are picked by long-press and
remembered per-emoji.

## Performance discipline

The typing path never touches the ~1 MB emoji catalog; word emoji are a lookup
in the engine's memory-mapped `bn_emoji.bin` (about 100 KB). The Bangla search
index (and its fuzzy fallback) load only when search is switched to Bangla, so
the English default pays nothing.
