# GIFs and stickers (KLIPY)

Status: ships in 1.1. KLIPY approved the iOS key (Obadh-iOS) for production on
2026-12-02. It has run against the live KLIPY service on the simulator, in Debug
and Release, and on the owner's iPhone from a test build. Open questions are in
[What is not yet known](#what-is-not-yet-known).

The feature is an optional online picker for GIFs and stickers from
[KLIPY](https://klipy.com). Android Obadh already has one; this is the iOS
counterpart, with the same provider rules and a different delivery method,
because iOS gives a keyboard no way to insert media.

## What the user sees

- The emoji panel gets a **GIFs & Stickers** button beside its search field. It is there
  only in builds made with a KLIPY key, and never in a secure field.
- The first time, the panel asks: "Search GIFs and stickers online?" with what
  is sent. **Turn On** enables it; **Not Now** returns to the keyboard. The same
  switch is in the app under **GIFs & Stickers**. Without Full Access the panel
  explains where to grant it, and requests nothing.
- The panel is laid out like the emoji panel and has the same height, so moving
  between them does not resize the keyboard: a **Search KLIPY** field carrying
  the official *Powered by KLIPY* mark, an **Emoji** button, a two-row grid that scrolls sideways, and
  a bar with **ABC**, recents, **GIFs**, **Stickers** and delete.
- Tapping the field brings up the letter keys under one row of results. Typing
  goes to the search field, not the document. The EN/বাং button searches in
  Bangla through the engine's transliteration. **Search** puts the keys away and
  shows the results in the full grid. **Back to typing** returns to the draft.
- Tapping a tile copies the animation, then returns to the typing keyboard with
  "Copied. Paste in your message." VoiceOver hears the same announcement.
- Loading shows placeholder tiles, then KLIPY's blurred preview, then the
  animation. Empty results, no connection, the rate limit and a refused key each
  have their own message; all but the last offer **Try Again**.

## Why copy and paste

`UITextDocumentProxy` inserts text and nothing else. There is no iOS
counterpart to Android's `commitContent`, no way for a keyboard to insert an
`NSAdaptiveImageGlyph`, and no way to start a drag from a keyboard. Every iOS
keyboard with GIFs (Gboard, SwiftKey, GIPHY Keys, Bitmoji) copies to the
pasteboard and asks the user to paste. SwiftKey's help page says so in those
words: "This will copy it to your Clipboard. Tap into your conversation and
select 'Paste'."

What Obadh writes: one pasteboard item, type `com.compuserve.gif`, holding the
GIF exactly as KLIPY served it. One representation only: when an item also
offers a PNG, hosts tend to take the PNG and the animation is lost. The item is
marked local-only (it does not travel to the user's other devices through
Universal Clipboard) and expires after ten minutes.

Stickers are copied as animated GIFs too. Transparency survives; whether the
host shows it as a sticker or as an image is the host's choice.

### What hosts do with it

| Host | Result | Evidence |
|---|---|---|
| Messages | Pasted as an attachment. The draft shows the first frame; the sent bubble animates. | Run on the iOS 26.5 simulator, 2026-11-29, end to end with live KLIPY: the picker, open over a Messages conversation, copied a trending GIF; Paste from the field's menu attached it; it was sent and marked Delivered; captures 0.4 s apart show the bubble's frames changing. Repeated with a Release build and real touches. |
| Telegram | Reads `com.compuserve.gif` first and sends it as a GIF. | Telegram's published source (`ChatControllerPaste.swift`). Not run. |
| Signal | Prefers the non-text media type; its code says "We want to paste the animated GIF itself". | Signal's published source (`PasteboardAttachment.swift`). Not run. |
| WhatsApp, Instagram, Messenger, Slack, Discord, X | Unknown. Reports vary between animated, first frame only, and no paste offered. | Forum anecdotes only. Must be tested on a device. |
| Notes, Mail | Unknown on current iOS. Notes is not in the simulator. | Old reports only. Must be tested on a device. |

The keyboard cannot improve a host that flattens or refuses a pasted GIF, and it
cannot tell whether a paste happened. That is the weakest part of this design
and it is the same for every iOS keyboard.

## Privacy

Today's iOS keyboard makes no network requests. A build with this feature
changes that, so the change is narrow and explicit.

- **Off by default**, and absent entirely from a build with no key.
- **Needs Full Access.** iOS requires it for both the network and the
  pasteboard. Without it nothing is requested.
- **No request until the panel is opened** by a user who has turned the feature
  on. Ordinary typing never contacts anything.

What is sent to `api.klipy.com`:

| When | What |
|---|---|
| Opening the panel, switching tab, scrolling | A trending request: page number, `per_page=24`, `locale=bd`, `content_filter=high`, `format_filter=gif,webp`, the app key, and `customer_id`. |
| Searching | The same, plus `q`: the words typed in the search field. |
| Copying an item | A share report: the item's slug, the search that found it (empty for trending and recents), and `customer_id`. |

What is fetched from `static.klipy.com`: the thumbnails on screen, and the one
animation the user copies. As with any web request, KLIPY sees the device's IP
address and the `User-Agent` (`Obadh-iOS/<version>`).

`customer_id` is a random UUID created on the device when the feature is first
turned on. It is derived from nothing, is stored in the app's own container, and
is deleted when the feature is turned off; turning it on again makes a new one.

Never sent: anything typed outside the search field, the host app, the text
around the cursor, the clipboard, contacts, the device region or language, any
device or advertising identifier. There are no cookies, no ad SDK and no ads
(ad entries in a response are dropped).

What is stored on the device: the on/off switch, the random ID, and up to 20
recents per tab (slug, title, credit, and the returned file URLs and sizes). No
image is written to disk by Obadh. Thumbnails live in memory while the panel is
open. The copied GIF is on the system pasteboard until it expires, is replaced,
or ten minutes pass.

### What must change before this ships

- **In-app privacy text**: done on this branch, and shown only in a build with
  a key (`PrivacyView`, the new `MediaSettingsView`).
- **App Store privacy labels**: currently "Data Not Collected". Search words
  sent to a third party that may retain them count as collection. Expected new
  entries, all *not linked to identity* and *not used for tracking*, purpose
  *App Functionality*: **Search History**, **Product Interaction** (the share
  report), and **Device ID or Other Identifier** only if Apple treats the random
  per-install ID as one (ask KLIPY how long it is kept; see below).
- **`PrivacyInfo.xcprivacy`** in both the app and the keyboard:
  `NSPrivacyCollectedDataTypes` must list the same types. It is left unchanged
  on this branch because a build without a key still collects nothing.
- **App Review notes**: they say the keyboard has no network access. Replace
  with: the keyboard contacts KLIPY only when the user has turned on GIFs and
  stickers and opens that panel; it works fully without Full Access and without
  a network (guideline 4.4.1).
- **Website privacy page**: the same paragraph, with a link to KLIPY's privacy
  policy.
- **Age rating and content**: KLIPY's terms exclude users under 13 (16 in the
  EEA). Reviewers do test GIF search with offensive words. `content_filter=high`
  is fixed in code; blocked terms can be added in the KLIPY Partner Panel. A
  report action (KLIPY has a report endpoint) is not built and may be asked for
  under guideline 1.2.

## KLIPY's requirements

Sources, read 2026-11-29: `docs.klipy.com/attribution`,
`docs.klipy.com/integration-requirements`, the GIF API pages, and
`klipy.com/support/api-terms` (updated 2026-06-23). The Android notes in
`obadh-android/docs/play-store/klipy-production.md` cover the same rules.

| Requirement | iOS status |
|---|---|
| "Search KLIPY" as the search placeholder (required) | Done. `MediaPanelView` sets it for GIFs and stickers, and VoiceOver reads it. |
| "Powered by KLIPY" where content is shown (optional) | Done. The official marks, unmodified, inside the search field; black or white by appearance. |
| Brand attribution; say the app is independent (API Terms 3, 4) | Done in the app's GIFs & Stickers screen. No KLIPY mark in the app name or icon. Not yet in the generated acknowledgements. |
| Show creator or source when supplied (5) | Done. On GIF tiles, spoken by VoiceOver, and shown with the "Copied" message. |
| Use URLs as returned; load directly from KLIPY; no proxy (requirements 1 to 3) | Done. Requests go from the device to `api.klipy.com`; media only from `static.klipy.com` URLs, unaltered; redirects refused. |
| No caching except search-result thumbnails (1, requirement 2) | Stricter than allowed: thumbnails are cached in memory only and dropped when the panel closes. **The pasteboard copy needs written confirmation**, below. |
| Results in the order and composition returned; KLIPY content in its own section (4, 5) | Order kept; the picker shows only KLIPY content. Two exceptions to raise with KLIPY, as on Android: ad entries are dropped, and an item whose files fail the safety bounds is skipped. |
| Share trigger on send | `POST /{kind}/share/{slug}` with `customer_id` and `q`, sent once the item is on the pasteboard. iOS cannot observe the paste or the send, so this fires on copy. Raised in the note below. |
| `customer_id` stable per user | A random UUID per opt-in. It changes if the user turns the feature off and on. |
| Content filter | `content_filter=high`, `locale=bd`. |
| Report endpoint | Not built. Optional for KLIPY; possibly wanted by App Review. |
| Minimum age | 13 (16 in the EEA) under KLIPY's Terms of Service. Check against the App Store age rating. |

### The point to confirm with KLIPY in writing

The integration requirements say not to "store, mirror, re-host, rewrite, or
retain copies of KLIPY media unless KLIPY has approved a different delivery
method in writing". Copying to the pasteboard is a different delivery method.
Android's in-memory content URI is the same kind of question and has its own
note. Draft for the production request or an email to `developers@klipy.com`
(not sent):

> Obadh is a Bangla keyboard for iOS (org.unmukto.obadh), the counterpart of
> our Android keyboard. iOS gives a third-party keyboard no way to insert an
> image into the app the user is typing in; a keyboard can only insert text. So,
> like other iOS keyboards, Obadh delivers a GIF or sticker through the system
> clipboard: when the user taps one, Obadh downloads that file directly from the
> static.klipy.com URL in your response, places it on the clipboard unmodified
> as a GIF, and asks the user to paste it into their message. The clipboard item
> is restricted to that device, expires after ten minutes, and is replaced by
> whatever the user copies next. Obadh writes nothing to storage, does not
> re-host or reuse the file, and fetches it again for every use. Search-result
> thumbnails are held in memory only, while the picker is open.
>
> Three related points. First, iOS does not tell a keyboard whether the user
> pasted or sent the item, so Obadh calls your share endpoint when the item is
> copied. Second, Obadh skips results whose media fails our safety checks, and
> any ad entries, since monetization is off. Third, your customer_id is a random
> value we create per installation; we delete it if the user turns the feature
> off. Please confirm this delivery method and these three points are approved
> for production, and tell us how long search queries and customer_id values
> are retained, which we need for Apple's privacy disclosure.

Keep KLIPY's reply with the project records.

## The app key

KLIPY keys are per platform, and the key belongs to the owner's partner account.
The Android key must not be reused: until 2026-12-07 the local iOS key file held
the Android key by mistake, which is why `configure-klipy.sh` now reads a new
file name. Nothing in the repository contains a key. To check which key a file
holds without printing it, compare `shasum -a 256` of its trimmed contents with
the same digest of the key shown in the Partner Panel.

```sh
# Copy the Obadh-iOS key from the KLIPY Partner Panel, then:
install -m 600 /dev/stdin ~/.config/obadh/klipy-ios-key   # paste the key, Ctrl-D
scripts/configure-klipy.sh        # writes the untracked Config/Klipy.local.xcconfig
xcodegen generate
```

`Config/Signing.xcconfig` defines `OBADH_KLIPY_APP_KEY` as empty and includes
the local file if it exists. The value reaches both targets as the
`OBADHKlipyAppKey` Info.plist entry. With it empty, the GIFs & Stickers button, the settings
row and the privacy paragraph do not appear, no panel is created and no network
code runs. `scripts/configure-klipy.sh --clear` removes the key again.

A key in an app bundle can be read by anyone who has the app. That is true on
Android as well, and it is why KLIPY's limits are per key and enforced by KLIPY.
A testing key allows 100 requests per hour; one search session uses a handful.

## How it is built

| Piece | File | Notes |
|---|---|---|
| Requests and parsing | `Keyboard/Media/KlipyAPI.swift` | Pure functions. Fixed locale and filter. |
| Client and transport | `Keyboard/Media/KlipyClient.swift` | `URLSession` is ephemeral: no cookies, no credential store, no URL cache. Redirects refused. A body is abandoned when it passes its cap. Errors never carry the URL, which contains the key. |
| Bounds and container checks | `Keyboard/Media/MediaSafety.swift` | HTTPS and host checks; GIF and WebP structure, canvas and frame counts validated before decoding or copying. |
| Search and paging state | `Keyboard/Media/MediaBrowserModel.swift` | 600 ms debounce, stale responses dropped, 24 per page, 120 items at most. |
| Copy | `Keyboard/Media/MediaCopyPipeline.swift` | Download, validate, pasteboard, recents, share report, in that order. A failure at any step records and reports nothing. |
| Decoding | `Keyboard/Media/MediaFramePlayer.swift` | See below. |
| The panel | `Keyboard/Media/MediaPanelView.swift` and neighbours | UIKit, colors from the emoji panel's tokens. |
| Controller wiring | `KeyboardViewController` | The panel is created on first open. Search reuses the emoji search key path. |
| Stand-in for KLIPY | `Keyboard/Media/MediaFixtureTransport.swift` | DEBUG only. Draws its own animations; no provider artwork exists in the repository. |

### Memory

A keyboard extension is ended by the system when it uses too much memory. Apple
publishes no figure; reports range from about 48 to 70 MB and vary by device.
GIFs are the usual way a keyboard gets there: `UIImage.animatedImage` decodes
every frame, so one 220-pixel, 40-frame GIF is about 8 MB and a screenful is
more than the whole allowance.

The picker avoids that by design:

- A tile keeps its compressed bytes and **one** decoded frame. Frames are
  decoded one at a time with `CGImageSourceCreateThumbnailAtIndex`, off the main
  thread, at the size on screen. ImageIO composites partial frames correctly
  this way, in and out of order (checked with an optimized GIF whose later
  frames are 46 by 31 patches).
- One display link drives every tile, at 30 frames a second at most, and stops
  when nothing is animating.
- Only tiles on screen load, and at most 12 animate. A tile that leaves the
  screen cancels its download and frees its frame.
- The thumbnail cache is in memory, at most 40 entries or 4 MB, least recently
  used out first.
- Results stop at 120 items. A thumbnail is at most 320 pixels and 512 KB. A
  copied GIF is at most 5 MB and 1024 pixels, and one of 3 MB or less is
  preferred even when a sharper one exists.
- The pasteboard keeps a copied GIF in the keyboard's own process until it is
  replaced or expires. Measured live: about one times the file size, with the
  previous copy lingering for a while. That is why copies are kept light.
- When the system reports how much memory is left, a copy picks the largest GIF
  that fits a third of it after an 8 MB margin (the download and the
  pasteboard's copy coexist briefly), and the grid shows stills when less than
  10 MB remains.
- A memory warning drops the cache and stops animation. Closing the panel,
  switching field, or the keyboard going away cancels every request and frees
  everything; the hidden keyboard discards the panel itself.
- KLIPY's "Powered by" marks are 4867 pixels wide. They are downsampled when
  loaded; decoded whole they would cost 16 MB each.

Measured on the iPhone 17 Pro simulator (iOS 26.5) on 2026-11-29 with live
KLIPY content: 120 trending items, scrolled end to end and back, 7 to 10 tiles
animating.

Debug build, in the app's test field, `phys_footprint` sampled every 50 ms
through the DEBUG channel (`media:sweep=<passes>`):

| | Footprint |
|---|---|
| Keyboard, no panel | 40.3 MB |
| Picker open on live trending | 42.0 MB |
| GIFs, after each of five passes | 41.2 to 46.4 MB |
| Stickers, after each of ten further passes | 46.6 to 47.0 MB |
| Highest sample in all fifteen passes | 48.5 MB |

Release build, inside Messages, driven by real touches from an XCUITest and
measured from the Mac with `footprint` (1 MB resolution):

| | Footprint |
|---|---|
| Keyboard | 44 to 45 MB |
| Emoji panel | 50 to 51 MB (54 for a moment while opening) |
| Picker, across four passes of 120 live GIFs | 51 to 53 MB |

So the picker settles about 6 MB above the plain keyboard, most of it the
thumbnail cache, and about 2 MB above the emoji panel it replaces on screen. It
did not grow over fifteen passes. The cache was 6 MB during the Debug run and
has since been lowered to 4 MB, which the Release run used.

On the 13-inch iPad simulator the keyboard alone is 66 to 84 MB in a Debug
build, before the picker is opened. Opening and using the picker did not raise
it. That baseline is not new, but it is worth a look on a real iPad.

Limits of this measurement: the simulator reports no memory limit, and its
baseline is not a device's. The device numbers that matter are still to be
taken: `idevicesyslog -m OBADH-MEM` on an iPhone with a keyed build, while
scrolling and copying.

### Accessibility

Tiles are buttons labelled with the item's title, kind and credit, with a hint
that it will be copied. The search field, the tabs (with their selected state)
and the mark are labelled. Reduce Motion, or Auto-Play turned off, shows stills
and removes the tile and confirmation animations; a tap still copies the
animation. Message text follows Dynamic Type up to XXL, which is what fits a
keyboard-height panel; the search field keeps the keyboard's fixed size, as the
emoji search field does.

## Testing

- `swift test`: 42 unit tests cover request building, parsing, ad and unsafe
  entry filtering, container validation, cache bounds, copy and share ordering,
  recents, the opt-in identifier, and the search and paging state machine.
- `ObadhKeyboardLifecycleTests/KeyboardMediaPanelTests`: 13 tests drive the
  production controller against the stand-in. They check that nothing is
  requested before opt-in or without Full Access, that typing five letters sends
  one search and never reaches the document, that a copy is an animated GIF and
  precedes the share report, that a long scroll stays inside the animation and
  cache bounds, and that leaving the panel or a memory warning releases
  everything.
- On the simulator, the DEBUG channel drives the real extension without touches:
  `media:fixtures`, `media:fixtures=consent`, `media:fixtures=noaccess`,
  `media:gifs`, `media:stickers`, `media:recents`, `media:search=<text>`,
  `media:enter`, `media:scroll=<0-100>`, `media:copy=<index>`,
  `media:sweep=<passes>`, `media:close`. The stand-in understands the searches
  `empty`, `offline`, `limit` and `denied`. Without `media:fixtures`, the same
  commands drive the live service in a keyed build (`media:open`,
  `media:consent`, `media:lang`, `media:item=<index>`).
- A simulator keyboard has no Full Access by default. For a live run, shut the
  simulator down and add a `kTCCServiceKeyboardNetwork` row for
  `org.unmukto.obadh.keyboard` to its `data/Library/TCC/TCC.db`
  (`auth_value` 2), then boot it.

## What is not yet known

1. **Live KLIPY: done on the simulator.** Trending, English and Bangla
   search, paging to 120 items, both tabs, recents, copy and the share call all
   worked against the live service. What the live run changed:
   - Loops of 300 frames and more exist, and were refused as thumbnails by a
     frame limit inherited from Android. Tiles decode one frame at a time, so
     the limit was raised to a sanity bound.
   - A 220-pixel-wide rendition is often taller than 256 pixels, so those items
     fell back to a blurry 90-pixel preview. The bound is now 320, and
     sharpness is ranked before format.
   - Some items offer only a 4 to 5 MB GIF at full size. The copy now prefers a
     rendition of 3 MB or less.
   - A tile whose preview cannot be used tries one fallback rendition, then
     shows a placeholder glyph instead of staying blank.
   - The recents tab left a finished search in the field.
   Not exercised live: the rate-limit and offline messages (covered by the
   stand-in and unit tests), and KLIPY's creator fields, which none of the
   sampled results carried.
2. **A physical device.** Memory headroom, scrolling smoothness, haptics and the
   real pasteboard behaviour with and without Full Access are unmeasured.
3. **Third-party hosts.** Whether WhatsApp, Instagram, Messenger and others keep
   the animation on paste. This decides how good the feature feels more than
   anything in Obadh's code, and only a device test can answer it.
4. **KLIPY's answer** on pasteboard delivery, share-on-copy, and retention.
5. **Entry point.** The GIFs & Stickers button sits in the emoji panel. A
   suggestion-bar control, as on Android, would be more visible and is a design
   choice for the owner.
6. **Bangla search spelling.** The search field transliterates like the
   keyboard does but shows no suggestions, so `bhalobasha` searches ভালবাশা,
   not ভালোবাসা, and finds little. Offering the engine's corrections there
   would help.
7. **Paste friction.** Two extra taps after choosing a GIF is inherent to iOS.
   It will not feel as direct as Android or as Apple's own #images.
