#!/bin/bash
# Builds Field Camera and installs it on a connected iPhone, all from Terminal.
# Usage: ./scripts/install.sh            (first connected iPhone)
#        TEAM="goodsweet" ./scripts/install.sh   (choose the signing team by name)
#        ./scripts/install.sh "Sean"     (iPhone whose name contains "Sean")
# Before running: plug the iPhone in, unlock it, tap Trust if asked, and turn on
# Settings > Privacy & Security > Developer Mode.
cd "$(dirname "$0")/.."
WANT="$1"
BUNDLE_ID="com.funniebunnie.telecam"

# 1. Signing team. Order: TEAM=... on the command line, the choice saved in
#    .team, then the teams Xcode knows about (paid ones before free personal ones).
TEAM_FILE=".team"
TEAMS=$(/usr/bin/python3 - <<'PY'
import plistlib, re, subprocess

rows, seen = [], set()

def add(team_id, kind, name):
    if team_id and team_id not in seen:
        seen.add(team_id)
        rows.append("%s|%s|%s" % (team_id, kind, name))

# Teams from the accounts signed in to Xcode (key name differs between Xcode versions).
try:
    raw = subprocess.run(["defaults", "export", "com.apple.dt.Xcode", "-"],
                         capture_output=True).stdout
    data = plistlib.loads(raw)
except Exception:
    data = {}
for key in ("IDEProvisioningTeamByIdentifier", "IDEProvisioningTeams"):
    for teams in (data.get(key) or {}).values():
        for t in teams or []:
            add(t.get("teamID"), "free" if t.get("isFreeProvisioningTeam") else "paid",
                t.get("teamName", ""))

# Teams from the signing certificates already in the keychain.
try:
    pems = subprocess.run(["security", "find-certificate", "-a", "-c", "Development", "-p"],
                          capture_output=True, text=True).stdout
except Exception:
    pems = ""
for block in re.findall(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", pems, re.S):
    try:
        subject = subprocess.run(["openssl", "x509", "-noout", "-subject", "-nameopt", "RFC2253"],
                                 input=block, capture_output=True, text=True).stdout
    except Exception:
        continue
    team = re.search(r"OU=([A-Z0-9]{10})", subject)
    org = re.search(r"(?:^|,)O=((?:\\.|[^,])+)", subject)
    if team:
        add(team.group(1), "cert", org.group(1).replace("\\", "") if org else "")

print("\n".join(rows))
PY
)
if [ -n "$TEAMS" ]; then
  echo "Signing teams found on this Mac:"
  echo "$TEAMS" | sed 's/^/  /'
fi
PICK=""
if [ -n "$TEAM" ]; then
  PICK=$(echo "$TEAMS" | grep -i -- "$TEAM" | head -1)
  [ -z "$PICK" ] && { echo "STOP: no team matches \"$TEAM\"."; exit 1; }
elif [ -f "$TEAM_FILE" ]; then
  PICK=$(echo "$TEAMS" | grep -- "^$(cat "$TEAM_FILE")|" | head -1)
fi
[ -z "$PICK" ] && PICK=$(echo "$TEAMS" | grep "|paid|" | head -1)
# Otherwise keep whichever team this project was last built with.
PBX="FieldCamera.xcodeproj/project.pbxproj"
if [ -z "$PICK" ] && [ -f "$PBX" ]; then
  LAST=$(grep -m1 -E 'DEVELOPMENT_TEAM = [A-Z0-9]+;' "$PBX" | sed -E 's/.*= ([A-Z0-9]+);/\1/')
  [ -n "$LAST" ] && PICK=$(echo "$TEAMS" | grep -- "^$LAST|" | head -1)
  [ -z "$PICK" ] && [ -n "$LAST" ] && PICK="$LAST|last used|"
fi
[ -z "$PICK" ] && PICK=$(echo "$TEAMS" | head -1)
DEVELOPMENT_TEAM="${PICK%%|*}"
if [ -z "$DEVELOPMENT_TEAM" ]; then
  echo "STOP: no Apple signing team found on this Mac."
  echo "Open Xcode > Settings > Accounts, sign in with your Apple ID, then run this again."
  exit 1
fi
echo "$DEVELOPMENT_TEAM" > "$TEAM_FILE"
export DEVELOPMENT_TEAM
echo "Signing with: ${PICK#*|}"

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
