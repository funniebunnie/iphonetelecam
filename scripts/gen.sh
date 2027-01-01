#!/bin/bash
# Regenerates FieldCamera.xcodeproj from project.yml, keeping the signing team
# you picked in Xcode so you only have to choose it once.
set -e
cd "$(dirname "$0")/.."
PBX="FieldCamera.xcodeproj/project.pbxproj"
if [ -z "$DEVELOPMENT_TEAM" ] && [ -f .team ]; then
  DEVELOPMENT_TEAM=$(cat .team)
fi
if [ -z "$DEVELOPMENT_TEAM" ] && [ -f "$PBX" ]; then
  DEVELOPMENT_TEAM=$(grep -m1 -E 'DEVELOPMENT_TEAM = [A-Z0-9]+;' "$PBX" | sed -E 's/.*= ([A-Z0-9]+);/\1/' || true)
fi
export DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:-}"
xcodegen generate
echo "Signing team: ${DEVELOPMENT_TEAM:-not set yet (pick it once in Xcode)}"
