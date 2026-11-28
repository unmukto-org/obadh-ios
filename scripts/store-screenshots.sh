#!/bin/bash
# Runs one StoreScreenshotUITests scene on a simulator and captures the
# screenshots it asks for with `simctl io screenshot` (status bar override and
# exact device frame included).
#
#   scripts/store-screenshots.sh <udid> <raw-dir> <test> [VAR=value ...]
#
# VAR=value pairs reach the test as environment (SHOT_SUFFIX, SHOT_CONTACT,
# SHOT_SENTENCE, SHOT_THEME, ...). Build first, Release only:
#
#   xcodebuild build-for-testing -scheme ObadhKeyboardUITests -configuration Release \
#     -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData-shots \
#     CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES
#
# Ad-hoc signing matters: unsigned builds get no App Group, so a theme chosen
# in the app never reaches the keyboard.
#
# Environment: DISPLAY_ARG (e.g. --display=primary for a foldable's outer
# display), DERIVED (default build/DerivedData-shots).
set -euo pipefail
udid=$1 raw=$2 test=$3
shift 3
root=$(cd "$(dirname "$0")/.." && pwd)
derived=${DERIVED:-$root/build/DerivedData-shots}
xctestrun=$(ls "$derived"/Build/Products/*.xctestrun | head -1)
mkdir -p "$raw"
raw=$(cd "$raw" && pwd)

watch() {
  while true; do
    for ready in "$raw"/*.ready; do
      [ -e "$ready" ] || continue
      name=$(basename "$ready" .ready)
      delay=$(cat "$ready")
      rm -f "$ready"
      sleep "$delay"
      # Two captures of the same frame: the full framebuffer (content into the
      # rounded corners) and the masked one, whose black Dynamic Island the
      # post-processing step paints back onto the first.
      # BURST=n adds n more frames (name.bK.png), for a blinking host caret.
      for k in $(seq 1 "${BURST:-0}"); do
        xcrun simctl io "$udid" screenshot ${DISPLAY_ARG:-} --mask=ignored "$raw/$name.b$k.png" >/dev/null 2>&1
        xcrun simctl io "$udid" screenshot ${DISPLAY_ARG:-} --mask=alpha "$raw/$name.b$k.mask.png" >/dev/null 2>&1
        sleep 0.15
      done
      xcrun simctl io "$udid" screenshot ${DISPLAY_ARG:-} --mask=ignored "$raw/$name.tmp.png" >/dev/null 2>&1
      xcrun simctl io "$udid" screenshot ${DISPLAY_ARG:-} --mask=alpha "$raw/$name.mask.png" >/dev/null 2>&1
      mv "$raw/$name.tmp.png" "$raw/$name.png"
      echo "captured $name"
    done
    sleep 0.2
  done
}
watch &
watcher=$!
trap 'kill $watcher 2>/dev/null || true' EXIT

envs=(env "TEST_RUNNER_SHOTS_DIR=$raw")
for pair in "$@"; do envs+=("TEST_RUNNER_$pair"); done
log="$raw/$test-$(date +%H%M%S).log"
if "${envs[@]}" xcodebuild test-without-building -xctestrun "$xctestrun" \
  -destination "id=$udid" -parallel-testing-enabled NO \
  -only-testing:"ObadhKeyboardUITests/StoreScreenshotUITests/$test" >"$log" 2>&1; then
  echo "$test passed"
else
  echo "$test FAILED, see $log"
  grep -E "error|failed" "$log" | head -5
  exit 1
fi
