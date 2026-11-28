#!/usr/bin/env bash
# Provides the sherpa-onnx iOS framework used by voice typing. Upstream's prebuilt iOS
# frameworks link text to speech code under the GPL, so it is built from source by
# build-sherpa-onnx.sh (pinned there). Kept as the entry point bootstrap.sh calls.
set -euo pipefail
exec "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/build-sherpa-onnx.sh" "$@"
