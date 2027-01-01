#!/bin/bash
# Builds Field Camera and installs it on a connected iPhone, all from Terminal.
# Usage: ./scripts/install.sh            (first connected iPhone)
#        ./scripts/install.sh "Sean"     (iPhone whose name contains "Sean")
# Before running: plug the iPhone in, unlock it, tap Trust if asked, and turn on
# Settings > Privacy & Security > Developer Mode.
cd "$(dirname "$0")/.."
WANT="$1"
BUNDLE_ID="com.funniebunnie.fieldcamera"

# 1. Signing team: environment, then the existing project, then the keychain.
PBX="FieldCamera.xcodeproj/project.pbxproj"
if [ -z "$DEVELOPMENT_TEAM" ] && [ -f "$PBX" ]; then
  DEVELOPMENT_TEAM=$(grep -m1 -E 'DEVELOPMENT_TEAM = [A-Z0-9]+;' "$PBX" | sed -E 's/.*= ([A-Z0-9]+);/\1/')
fi
if [ -z "$DEVELOPMENT_TEAM" ]; then
  DEVELOPMENT_TEAM=$(security find-certificate -a -c "Apple Development" -p 2>/dev/null \
    | openssl x509 -noout -subject 2>/dev/null | sed -nE 's/.*OU ?= ?([A-Z0-9]{10}).*/\1/p' | head -1)
fi
if [ -z "$DEVELOPMENT_TEAM" ]; then
  echo "STOP: no Apple signing team found on this Mac."
  echo "Open Xcode > Settings > Accounts, sign in with your Apple ID, then run this again."
  exit 1
fi
export DEVELOPMENT_TEAM
echo "Signing team: $DEVELOPMENT_TEAM"

# 2. Find the iPhone.
JSON=$(mktemp)
xcrun devicectl list devices --json-output "$JSON" >/dev/null 2>&1
DEVICE=$(/usr/bin/python3 - "$JSON" "$WANT" <<'PY'
import json, sys
try:
    devices = json.load(open(sys.argv[1]))["result"]["devices"]
except Exception:
    devices = []
want = sys.argv[2].lower()
rows = []
for d in devices:
    hw = d.get("hardwareProperties", {})
    conn = d.get("connectionProperties", {})
    name = d.get("deviceProperties", {}).get("name", "")
    if hw.get("deviceType") != "iPhone" or not hw.get("udid"):
        continue
    if conn.get("tunnelState") == "unavailable":
        continue
    if want and want not in name.lower():
        continue
    rank = 0 if conn.get("transportType") == "wired" else 1
    rows.append((rank, hw["udid"], name))
rows.sort()
if rows:
    print(rows[0][1] + "|" + rows[0][2])
PY
)
rm -f "$JSON"
if [ -z "$DEVICE" ]; then
  echo "STOP: no connected iPhone found."
  echo "Plug it in with a cable, unlock it, tap Trust, and turn on Developer Mode. Devices this Mac sees:"
  xcrun devicectl list devices 2>&1 | tail -n +1
  exit 1
fi
UDID="${DEVICE%%|*}"
echo "Installing on: ${DEVICE#*|}"

# 3. Build and sign.
./scripts/gen.sh >/dev/null || { echo "STOP: could not generate the Xcode project (is xcodegen installed?)"; exit 1; }
LOG=$(mktemp)
xcodebuild -project FieldCamera.xcodeproj -scheme FieldCamera -configuration Debug \
  -destination "id=$UDID" -derivedDataPath build \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" build >"$LOG" 2>&1
if ! grep -q "BUILD SUCCEEDED" "$LOG"; then
  echo "BUILD FAILED. Errors:"
  grep -E "error:|Signing|provisioning|No profiles|requires a development team" "$LOG" | sort -u | head -30
  rm -f "$LOG"
  exit 1
fi
rm -f "$LOG"
echo "Build succeeded"

# 4. Install and open.
APP="build/Build/Products/Debug-iphoneos/FieldCamera.app"
xcrun devicectl device install app --device "$UDID" "$APP" 2>&1 | tail -3 || exit 1
xcrun devicectl device process launch --device "$UDID" "$BUNDLE_ID" 2>&1 | tail -2
echo "Done. If the app did not open, unlock the phone and tap Field Camera."
