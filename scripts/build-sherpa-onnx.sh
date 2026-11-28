#!/usr/bin/env bash
# Builds Frameworks/SherpaOnnxC.xcframework from source, for voice typing (containing
# app only; the keyboard never links it).
#
# Same layout as upstream's ios-shared-onnxruntime-static asset (one dynamic framework,
# ONNX Runtime linked in statically, C API header only), but with text to speech and
# speaker diarization compiled out. Upstream's prebuilt asset has TTS on, which links
# eSpeak NG (GPL-3.0-or-later) and piper-phonemize into the binary. Obadh only uses
# speech recognition, so we build without them.
#
# Pinned by tag AND commit for sherpa-onnx and by checksum for ONNX Runtime. The other
# C++ dependencies are fetched by sherpa-onnx's CMake, which pins each by URL hash.
#
# Prerequisites: Xcode, cmake (brew install cmake). About 3 minutes on Apple silicon.
# Work files go to build/sherpa-onnx (override with SHERPA_ONNX_BUILD_DIR).
#
# Usage: scripts/build-sherpa-onnx.sh [--force]   (skips work when already installed)
set -euo pipefail

VERSION="1.13.8"
COMMIT="11afbd009a7f8c08f4bcf2fc1b265d0df4670fbf"
ORT_VERSION="1.28.2"
ORT_ASSET="onnxruntime-ios-static-xcframework-${ORT_VERSION}.xcframework.zip"
ORT_URL="https://github.com/csukuangfj/onnxruntime-libs/releases/download/v${ORT_VERSION}/${ORT_ASSET}"
ORT_SHA256="2c2299acbb461d26d4bac4bc85985d40e7c7177ed6072703ae0846d88b0b4599"
DEPLOYMENT_TARGET="13.0"
# Bumped whenever the build recipe changes, so fetch-sherpa-onnx.sh rebuilds stale copies.
STAMP_VALUE="${VERSION}-asr-only-1"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="${SHERPA_ONNX_BUILD_DIR:-$ROOT_DIR/build/sherpa-onnx}"
DEST="$ROOT_DIR/Frameworks/SherpaOnnxC.xcframework"
SRC="$WORK/src"
ORT_DIR="$WORK/onnxruntime-$ORT_VERSION"
JOBS="$(sysctl -n hw.ncpu)"

if [[ "${1:-}" != "--force" && -f "$DEST/.obadh-version" && "$(cat "$DEST/.obadh-version")" == "$STAMP_VALUE" ]]; then
  echo "sherpa-onnx $STAMP_VALUE already present"
  exit 0
fi

for tool in cmake xcodebuild git curl lipo; do
  command -v "$tool" >/dev/null 2>&1 || { echo "$tool is required (for cmake: brew install cmake)" >&2; exit 1; }
done

mkdir -p "$WORK"

# Source at the pinned tag, checked against the pinned commit.
if [[ ! -d "$SRC/.git" || "$(git -C "$SRC" rev-parse HEAD)" != "$COMMIT" ]]; then
  rm -rf "$SRC"
  echo "Cloning sherpa-onnx v$VERSION"
  git -c advice.detachedHead=false clone --quiet --depth 1 --branch "v$VERSION" https://github.com/k2-fsa/sherpa-onnx.git "$SRC"
fi
actual="$(git -C "$SRC" rev-parse HEAD)"
if [[ "$actual" != "$COMMIT" ]]; then
  echo "sherpa-onnx v$VERSION is $actual, expected $COMMIT" >&2
  exit 1
fi

# Static ONNX Runtime, the same build upstream links into its asset.
if [[ ! -f "$ORT_DIR/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/onnxruntime" ]]; then
  rm -rf "$ORT_DIR"
  mkdir -p "$ORT_DIR"
  echo "Downloading ONNX Runtime $ORT_VERSION"
  curl -fsSL -o "$ORT_DIR/$ORT_ASSET" "$ORT_URL"
  echo "$ORT_SHA256  $ORT_DIR/$ORT_ASSET" | shasum -a 256 -c -
  unzip -q "$ORT_DIR/$ORT_ASSET" -d "$ORT_DIR"
  rm "$ORT_DIR/$ORT_ASSET"
fi

# Compiled slices are reused across runs, but only for the same recipe.
if [[ "$(cat "$WORK/build/.recipe" 2>/dev/null)" != "$STAMP_VALUE" ]]; then
  rm -rf "$WORK/build"
  mkdir -p "$WORK/build"
  echo "$STAMP_VALUE" > "$WORK/build/.recipe"
fi

# build_slice <name> <toolchain platform> <onnxruntime slice>
build_slice() {
  local name=$1 platform=$2 ort_slice=$3
  local out="$WORK/build/$name"
  if [[ -f "$out/install/lib/libsherpa-onnx-c-api.dylib" ]]; then
    echo "Reusing $name"
    return
  fi
  echo "Building $name (log: $out.log)"
  SHERPA_ONNXRUNTIME_LIB_DIR="$ORT_DIR/onnxruntime.xcframework/$ort_slice" \
  SHERPA_ONNXRUNTIME_INCLUDE_DIR="$ORT_DIR/onnxruntime.xcframework/$ort_slice/onnxruntime.framework/Headers" \
  cmake -S "$SRC" -B "$out" \
    -DCMAKE_TOOLCHAIN_FILE="$SRC/toolchains/ios.toolchain.cmake" \
    -DPLATFORM="$platform" \
    -DDEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
    -DENABLE_BITCODE=0 \
    -DENABLE_ARC=1 \
    -DENABLE_VISIBILITY=1 \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$out/install" \
    -DBUILD_SHARED_LIBS=ON \
    -DSHERPA_ONNX_ENABLE_C_API=ON \
    -DSHERPA_ONNX_ENABLE_TTS=OFF \
    -DSHERPA_ONNX_ENABLE_SPEAKER_DIARIZATION=OFF \
    -DSHERPA_ONNX_ENABLE_BINARY=OFF \
    -DSHERPA_ONNX_BUILD_C_API_EXAMPLES=OFF \
    -DSHERPA_ONNX_ENABLE_PYTHON=OFF \
    -DSHERPA_ONNX_ENABLE_TESTS=OFF \
    -DSHERPA_ONNX_ENABLE_CHECK=OFF \
    -DSHERPA_ONNX_ENABLE_PORTAUDIO=OFF \
    -DSHERPA_ONNX_ENABLE_JNI=OFF \
    -DSHERPA_ONNX_ENABLE_WEBSOCKET=OFF \
    > "$out.log" 2>&1 \
  && cmake --build "$out" -j "$JOBS" --target install >> "$out.log" 2>&1 \
  || { tail -40 "$out.log" >&2; echo "Building $name failed, see $out.log" >&2; exit 1; }
}

build_slice os64 OS64 ios-arm64
build_slice simulator_arm64 SIMULATORARM64 ios-arm64_x86_64-simulator
build_slice simulator_x86_64 SIMULATOR64 ios-arm64_x86_64-simulator

STAGE="$WORK/stage"
rm -rf "$STAGE"
mkdir -p "$STAGE/ios-arm64" "$STAGE/ios-arm64_x86_64-simulator"

cp "$WORK/build/os64/install/lib/libsherpa-onnx-c-api.dylib" "$STAGE/ios-arm64/lib.dylib"
lipo -create \
  "$WORK/build/simulator_arm64/install/lib/libsherpa-onnx-c-api.dylib" \
  "$WORK/build/simulator_x86_64/install/lib/libsherpa-onnx-c-api.dylib" \
  -output "$STAGE/ios-arm64_x86_64-simulator/lib.dylib"

# make_framework <slice dir>
make_framework() {
  local slice=$1
  local fw="$slice/SherpaOnnxC.framework"
  mkdir -p "$fw/Headers/sherpa-onnx/c-api" "$fw/Modules"
  mv "$slice/lib.dylib" "$fw/SherpaOnnxC"
  strip -x "$fw/SherpaOnnxC"
  cp "$WORK/build/os64/install/include/sherpa-onnx/c-api/c-api.h" "$fw/Headers/sherpa-onnx/c-api/"
  cat > "$fw/Modules/module.modulemap" <<'EOF'
framework module SherpaOnnxC {
  header "sherpa-onnx/c-api/c-api.h"
  export *
}
EOF
  cat > "$fw/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key>
  <string>com.k2-fsa.sherpa-onnx</string>
  <key>CFBundleName</key>
  <string>SherpaOnnxC</string>
  <key>CFBundlePackageType</key>
  <string>FMWK</string>
  <key>CFBundleExecutable</key>
  <string>SherpaOnnxC</string>
  <key>CFBundleVersion</key>
  <string>$VERSION</string>
  <key>CFBundleShortVersionString</key>
  <string>$VERSION</string>
  <key>MinimumOSVersion</key>
  <string>$DEPLOYMENT_TARGET</string>
  <key>CFBundleSupportedPlatforms</key>
  <array>
    <string>iPhoneOS</string>
  </array>
</dict>
</plist>
EOF
  install_name_tool -id @rpath/SherpaOnnxC.framework/SherpaOnnxC "$fw/SherpaOnnxC"
  codesign --force --sign - "$fw/SherpaOnnxC"

  # Guard: nothing from eSpeak NG or piper-phonemize may reach the binary. Upstream's
  # TTS build carries dozens of these strings. ("wespeaker" is a speaker embedding
  # model name in sherpa-onnx itself, hence the [^w].)
  local hits
  hits="$(strings -a "$fw/SherpaOnnxC" | grep -E '(^|[^w])espeak|ESPEAK|eSpeak[- ]?[Nn][Gg]|[Pp]iper|phontab|phonindex|phondata' || true)"
  if [[ -n "$hits" ]]; then
    echo "$fw still contains text to speech code:" >&2
    echo "$hits" | head -5 >&2
    exit 1
  fi
}

make_framework "$STAGE/ios-arm64"
make_framework "$STAGE/ios-arm64_x86_64-simulator"

xcodebuild -create-xcframework \
  -framework "$STAGE/ios-arm64/SherpaOnnxC.framework" \
  -framework "$STAGE/ios-arm64_x86_64-simulator/SherpaOnnxC.framework" \
  -output "$STAGE/SherpaOnnxC.xcframework" >/dev/null

rm -rf "$DEST"
mkdir -p "$ROOT_DIR/Frameworks"
mv "$STAGE/SherpaOnnxC.xcframework" "$DEST"
echo "$STAMP_VALUE" > "$DEST/.obadh-version"
echo "Installed $DEST"
