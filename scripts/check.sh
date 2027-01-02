#!/bin/bash
# Preserve the build's exit status, including when xcodebuild fails before
# emitting a BUILD FAILED line. Keep the full log locally for investigation.
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/gen.sh
mkdir -p build
xcodebuild -project FieldCamera.xcodeproj -scheme FieldCamera \
  -configuration Release -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build 2>&1 | tee build/check.log | \
  awk '/error:|warning:|BUILD (SUCCEEDED|FAILED)/ {print}'
