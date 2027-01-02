#!/bin/bash
# Local Xcode workflow. Upload is opt-in and restricted to internal TestFlight.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -lt 1 || $# -gt 2 || ! $1 =~ ^[1-9][0-9]*$ || ( $# -eq 2 && $2 != --upload ) ]]; then
  echo "Usage: bash scripts/testflight.sh BUILD_NUMBER [--upload]" >&2
  exit 2
fi
build="$1"
team="${DEVELOPMENT_TEAM:-}"
if [[ -z "$team" && -f .team ]]; then team="$(cat .team)"; fi
if [[ ! $team =~ ^[A-Z0-9]{10}$ ]]; then
  echo "Set DEVELOPMENT_TEAM to the paid Apple Developer team for Field Camera." >&2
  exit 1
fi
export DEVELOPMENT_TEAM="$team"
bash scripts/gen.sh
mkdir -p build
out="$(mktemp -d "$PWD/build/internal-$build.XXXXXX")"
archive="$out/FieldCamera.xcarchive"
xcodebuild -project FieldCamera.xcodeproj -scheme FieldCamera \
  -configuration Release -destination 'generic/platform=iOS' \
  -allowProvisioningUpdates -archivePath "$archive" \
  DEVELOPMENT_TEAM="$team" CURRENT_PROJECT_VERSION="$build" archive

app="$archive/Products/Applications/FieldCamera.app"
info="$app/Info.plist"
read_key() { /usr/libexec/PlistBuddy -c "Print :$1" "$info"; }
if [[ "$(read_key CFBundleIdentifier)" != com.funniebunnie.telecam ||
      "$(read_key CFBundleVersion)" != "$build" ||
      "$(read_key CFBundleShortVersionString)" != 1.0 ]]; then
  echo "Unexpected app identity or version. Stopping before upload." >&2
  exit 1
fi
test -s "$app/Assets.car"
read_key CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName | grep -qx AppIcon
plutil -lint "$app/PrivacyInfo.xcprivacy"
codesign --verify --strict "$app"
echo "Verified Field Camera 1.0 ($build) at $archive"
if [[ ${2:-} != --upload ]]; then
  echo "Archive only. Nothing was uploaded."
  exit 0
fi
if ! xcodebuild -help 2>&1 | grep 'testFlightInternalTestingOnly' >/dev/null; then
  echo "Cannot confirm internal-only distribution support in this Xcode." >&2
  exit 1
fi
cat > "$out/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$team</string>
  <key>signingStyle</key><string>automatic</string>
  <key>testFlightInternalTestingOnly</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$archive" -allowProvisioningUpdates \
  -exportOptionsPlist "$out/ExportOptions.plist" -exportPath "$out/export"
echo "Check processing and internal group access in App Store Connect before testing."
