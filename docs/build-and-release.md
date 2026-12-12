# Building, installing, releasing

## Setup

```bash
./scripts/bootstrap.sh
open Obadh.xcodeproj
```

If `xcodebuild` still points at Command Line Tools:

```bash
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
```

The Xcode project is **generated**: edit `project.yml`, then
`xcodegen generate`. Requirements: Xcode 26+, [XcodeGen](https://github.com/yonaskolb/XcodeGen),
a Rust toolchain with the iOS targets (bootstrap installs what it can), CMake
for the speech framework, and network access to Hugging Face for the model
files.

## The Rust bridge

```bash
./scripts/build-rust-xcframework.sh   # device + simulator slices
```

Rerun after any change under `rust/`. The engine is `obadh_engine` from
crates.io at an exact version (`=1.0.1` in `rust/ObadhBridge/Cargo.toml`, and
`Cargo.lock` names the crates.io registry as its source); never a path or git
dependency on a local checkout. This script vendors two files from the
resolved crate so they cannot drift from the linked engine: its C header into
`rust/ObadhBridge/include/obadh.h`, and its `models.lock` into the repository
root.

**Engine version bumps** follow a fixed recipe: branch → bump the
`obadh_engine` dependency → rebuild the xcframework → `scripts/fetch-models.sh`
→ **wipe DerivedData** (`rm -rf build/DerivedData`; stale archives otherwise
link silently) → run the integration tests (the pinned engine version, ABI and
model fingerprint catch a silent swap) → commit. Adding a new engine call
also means adding its symbol to the shim's `#[used]` table in
`rust/ObadhBridge/src/lib.rs`: the staticlib dead-strips unreferenced
dependency symbols.

## The model files

```bash
./scripts/fetch-models.sh           # bootstrap runs it; so does every build
./scripts/fetch-models.sh --check   # verify only; exit 1 on a missing or wrong file
```

The engine reads six files, opened as one directory by `obadh_model_open`:
`bn.fst`, `en_bn_loanwords.fst`, `translit.bin`, `ranker.obrank`,
`obadh-lm.obnlm` and `bn_emoji.bin`, about 44 MB together. `models.lock` pins
each to a Hugging Face commit and a SHA-256. The script downloads what is
missing into `Resources/ObadhEngine/`, checks every hash, and keeps files that
already match, so a build that has them makes no request. The directory is
git-ignored: the files are never committed, and the repository uses no Git
LFS. The keyboard target runs the script before it builds and declares the
files as its outputs; the test bundles run the same script on every build (a
checksum check when the files are there). The keyboard bundles the files;
there is no download path at run time.

## The speech framework

```bash
./scripts/build-sherpa-onnx.sh   # bootstrap runs it; --force to rebuild
```

Voice typing links `Frameworks/SherpaOnnxC.xcframework` (app only). It is
built from source because upstream's prebuilt iOS frameworks include text to
speech, which links eSpeak NG (GPL-3.0). The script pins the sherpa-onnx tag
and commit and the ONNX Runtime checksum, turns off text to speech and speaker
diarization, and fails if any eSpeak NG or piper string reaches the binary.
Needs Xcode and CMake (`brew install cmake`); about 3 minutes on an M-series
Mac, plus downloads. Work files go to `build/sherpa-onnx`. After a version
bump, regenerate the acknowledgements.

## Device install

Signing lives in `Config/Signing.local.xcconfig` (git-ignored). The install
script infers `DEVELOPMENT_TEAM` from your Apple Development certificate,
stamps the build, regenerates the project, builds with automatic
provisioning, and installs:

```bash
./scripts/install-device.sh                 # Release (default)
DEVICE_ID=<udid> ./scripts/install-device.sh
CONFIG=Debug ./scripts/install-device.sh    # only when debug tooling is needed
```

Phones run **Release** by default: it excludes every `#if DEBUG` surface (the
test screen, the probe overlay, the control channel). With a free Personal
Team, provisioning profiles expire after 7 days. "Obadh is not available
anymore" on the device means the profile lapsed, not a code failure.

## Build configurations

| Config | Purpose |
|---|---|
| `Debug` | Development: the Release app and keyboard, plus the test screens (by launch argument), the probe overlay and the control channel. It opens on onboarding like Release. |
| `Debug-Legacy` | Debug, with the container app opted out of the modern system design (`UIDesignRequiresCompatibility`); reproduces the legacy keyboard presentation for parity work. iOS 26 SDK builds only. |
| `Release` | What users run. No debug surface, no text input in the app. |

## Build stamping

Every build is stamped with the git commit count, short SHA, and a UTC
timestamp (`scripts/stamp-build.sh` → `Config/BuildInfo.xcconfig`, generated
and git-ignored). The version shows in the app and is logged by the extension
on appear: a keyboard extension will otherwise happily keep serving a cached
old binary, so always confirm the stamp when testing on device.

## App Store builds

An App Store archive must carry the iOS KLIPY key, or GIFs and stickers vanish
from the release without any error. Before archiving:

```bash
scripts/configure-klipy.sh   # reads ~/.config/obadh/klipy-ios-key
xcodegen generate
```

After archiving, confirm that `OBADHKlipyAppKey` is non-empty in the Info.plist
of both `Obadh.app` and `ObadhKeyboard.appex`, and that its SHA-256 matches the
Obadh-iOS key's (never print the key itself).

## Store screenshots

`scripts/store-screenshots.sh` runs one scene of
`Tests/ObadhKeyboardUITests/StoreScreenshotUITests.swift` on a simulator and
captures it with `simctl io screenshot`; `scripts/store-screenshots-post.py`
paints the Dynamic Island back, resizes the 6.9" captures to the 6.5" slot
(1284x2778) and cuts the detail cards. Release builds with ad-hoc signing only:
unsigned builds have no App Group, so a chosen theme never reaches the keyboard.
The scenes skip unless `SHOTS_DIR` is set, so the UI test suite is unaffected.

## Release journal

[CHANGELOG.md](../CHANGELOG.md) records completed work under Unreleased until a
release is actually made. Each release section records version, build, release
date, annotated Git tag, full tested source commit, and the comparison range from
the previous tag. Preserve existing published tags.

Before release, review [KNOWN-ISSUES.md](../KNOWN-ISSUES.md) and complete the relevant
device checks. That is the sole open-issue/research register; move resolved items
into the changelog rather than retaining resolved entries or separate reports.
The changelog's maintenance section defines how to record the final source SHA
in a following documentation commit without changing the tested release tag.

Temporary workarounds for system bugs live in `Config/Workarounds.xcconfig`. Each
is built in by default and has a YES/NO switch that compiles it out entirely,
so a release can ship without one. Decide each per release; KNOWN-ISSUES.md
records why each exists and its review status.
