#!/bin/bash
# Compiles the app without signing and prints only errors plus the final result.
cd "$(dirname "$0")/.."
./scripts/gen.sh >/dev/null
xcodebuild -project FieldCamera.xcodeproj -scheme FieldCamera \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build 2>&1 \
  | grep -E "error:|BUILD (SUCCEEDED|FAILED)" | sort -u
