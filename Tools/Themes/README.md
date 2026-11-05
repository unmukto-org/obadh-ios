# Keyboard appearance

The iOS Appearance feature uses native SwiftUI navigation, materials and sheets.
System is the untouched original keyboard: the optional palette is nil, the
artwork is hidden, and its existing material, geometry and key colors remain in
use. Automatic continues to follow the host's keyboard appearance hint. Light,
Dark and key outlines are explicit user choices.

## Shared reference catalog

`android-catalog.json` contains the 71 Android theme identifiers, names and numeric
palette/gradient samples, pinned to its source revision and SHA256. Platform
renderers remain separate. The generated Swift catalog contains no Android UI
implementation. Regenerate after a deliberate catalog change:

The theme names are written in the Android source catalog and imported verbatim
to iOS. All 71 have distinct, palette-specific names. Persistent theme IDs and
groups remain stable, so renaming does not change saved selections or artwork.
The iOS detail sheet displays the full name above its preview, even when it
would be too long for the navigation bar.

```sh
python3 Tools/Themes/import_android_catalog.py --android ../obadh-android
python3 Tools/Themes/import_android_catalog.py --check
```

Linear gradients retain their explicit vertical stops. Five 17×17 color grids
use bilinear layer filtering, with the outer sample centers at the view edges.
Custom keyboard keys use `UIGlassEffect(.regular)` within the existing native
`UIGlassContainerEffect`, on iOS 26+. Earlier systems use opaque keys. Reduce
Transparency or Increase Contrast also uses opaque keys; Reduce Motion retains
its existing press behavior. Contrast calculations cover the backdrop, key ink
and action key. Palette tints and a protective scrim support readable suggestion
text, rather than trusting arbitrary photo brightness. Emoji panel artwork is
hidden so its existing native surfaces remain readable.

A selection is one versioned JSON preference snapshot with a revision UUID.
The extension reads it on presentation and Darwin notifications, never per
keystroke. Appearance changes update visuals without clearing composition; System keys and
background-only updates avoid unnecessary row rebuilds. Production notification
subscriptions are weak and cancelled with their controller.
Each view owns its palette; previews cannot change the running keyboard's colors.
The gallery separates the System and photo actions from a searchable, segmented
catalog. It initially opens the collection containing the active preset and
leads each collection with a short, intentionally varied palette selection. Cards
use the production backdrop, palette and key geometry at the same 414:280 aspect
ratio; one Core Graphics pass draws the legends and key silhouettes. These are
lightweight illustrations of the final keyboard, while the detail sheet alone
creates live native glass keys. Scrolling never instantiates a full keyboard per
card, waits for glass compositing, or captures/cache-clones view hierarchies.
Photo thumbnail decoding remains bounded and off the main actor. No thumbnail
or full preview loads the typing engine. The app
preview uses a semantic gray underlay because host-owned keyboard chrome is only
available in the actual keyboard; the extension keeps that native chrome.

## Illustrated collection

The Illustrated themes are flat, layered landscapes drawn in code with Core
Graphics (`Shared/Sources/Appearance/Illustrated`). Nothing is bundled or
downloaded: each scene is a few hundred lines of drawing, and it renders in
10 to 40 ms at full keyboard resolution in a release build (the densest,
Mirror Lake, takes about 70 ms). Every scene has a
day and a night rendition; the host's appearance picks one, and with it the
key ink.

Scenes are composed for the keyboard, not cropped to it. The sky rises out of
the system band at the top, the subject sits in the clear middle (about 28 to
52% of the height), and only expendable foreground reaches the bottom fade into
the system dock. Major forms are placed on a stage: the full width on a phone,
a capped width on wide layouts, so landscape and iPad keyboards open quiet
space around the subject instead of stretching it.

The keyboard draws a scene for its exact size off the main thread, caches it
(bounded at 20 MB, purged when the keyboard is put away), shows the scene's
average colour for the instant before the drawing is ready, and reuses the
drawing for height changes under 4 pt. Gallery cards and the detail preview use
the same view, so they match the keyboard.

Readability is checked on what the keyboard shows, not on raw colours: the
drawing is sampled into the same columns as the catalog themes, faded by the
same mask over the native material, and must hold 4.5:1 against the ink
everywhere except small accents (a moon, a lit sail: at most 2% of the area,
never below 1.6:1). `IllustratedSceneRenderTests` renders every scene; set
`SCENE_DUMP` to a directory to write PNGs of each for review.

The drawing toolkit uses only open techniques: gradient noise in the style of
Ken Perlin's, OKLab colour mixing (Björn Ottosson, public domain), SplitMix64
for seeded placement, and midpoint displacement for natural edges.

## Photos and permission

Only **Create from a Photo** opens Apple's Photos picker. There is no broad Photos
permission request, permission probe, asset enumeration, upload or network code
in this feature. The system picker handles access restrictions and explicitly
shares the selected item. Editing a saved theme uses Obadh's local copy.
Keyboard Full Access is not required for read-only shared theme files.
The app's privacy manifest declares file metadata reasons C617.1 for its own
containers and 3B52.1 for size checks on the explicitly selected picker file.

A file-based Transferable downscales the selected image before retaining bytes:
100 MB compressed / 100 megapixel source limits; 2048-pixel source, 1280-pixel
render and 240-pixel thumbnail. EXIF orientation is applied and JPEG reencoding
removes source EXIF/GPS metadata; the encoder may add color-space and pixel
dimension tags. The editor offers direct drag/pinch framing, a compact frame
options menu and VoiceOver actions for gesture-free adjustment, reset,
brightness, naming and a real keyboard preview. The
photo/keyboard switch keeps one preview visible above a scrolling adjustment
panel; it collapses while the user names the theme so the text field stays
usable above the keyboard. Crop and brightness
changes update the on-screen Core Animation layer immediately; there is no
debounce, repeated image encoding or native-key relayout while dragging. Final full-resolution JPEG
rendering happens off the main actor at save time. Import cancellation cancels
Photos' Progress, and generation checks reject
late results. iCloud, invalid format, failed decode and save errors leave the
active selection intact.

`ThemePhotoLibrary` is the containing app's sole writer actor.
`KeyboardPhotoThemeStore` writes immutable revision images before atomically
publishing `catalog.json` under the shared `KeyboardThemes` directory. Invalid or
unreadable manifests fail closed for mutations and cleanup. Edits retain the
bounded original. Failed publication removes only newly created files. Deletion
requires the native confirmation dialog, preserves the Photos asset, publishes
removal before changing an active selection to System, and releases the local source
and all revisions of that photo. Unreferenced revisions are reclaimed after one day to protect
concurrent keyboard reads. Files use protection until first authentication.
The extension looks up only the selected record and reads its bounded render
off the typing thread, rejects stale loads, retries failed reads on presentation,
falls back to System for unavailable artwork and sheds images when inactive.

## Validation

Run `swift test` for catalog, contrast, crop, preference and atomic-store tests.
`ObadhKeyboardLifecycleTests` covers the unchanged System renderer, real glass,
opaque accessibility fallback, artwork release and live changes during typing.
`ObadhVoiceTests/ThemePhotoProcessingTests` checks bounded JPEG processing and
metadata removal (the app-hosted test target also owns these app-only utilities).
`ObadhVoiceTests/ThemeThumbnailTests` checks edited photo revisions, that cards
allocate no live glass keys, and immediate crop/brightness updates in the editor.
`ObadhKeyboardUITests/KeyboardAppearanceUITests` exercises preview/cancel/apply,
persistence, restoring System, native picker cancellation and photo editing.
Its thumbnail fidelity flow captures solid, gradient and mesh cards beside
their full previews for visual review.
Simulator photo tests require ad-hoc signing (`CODE_SIGNING_ALLOWED=YES
CODE_SIGN_IDENTITY=-`) so the app and extension receive their real App Group
entitlements; an unsigned simulator build deliberately cannot save shared themes.
The photo test expects at least one photo in its dedicated simulator; use
`xcrun simctl addmedia DEVICE_ID /path/to/a/synthetic-fixture.jpg`.

Simulator results do not qualify iPhone 11/A13 glass performance or physical
keyboard memory pressure. Keep those hardware acceptance checks separate from
functional and installation evidence in the changelog.
