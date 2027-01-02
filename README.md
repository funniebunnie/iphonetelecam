# Field Camera

iPhone camera with a voice-following teleprompter and Insta360 Flow gimbal control.
Personal project; built for an iPhone 17 and a regular Flow 2.

## Testing the camera changes

- In portrait the current line sits under the front camera. In landscape choose a side or the top in Settings.
- Tap the crossed-out eye for a clear preview. Hold it for **Script only** when the script is visible. Tap anywhere to restore the controls. The gimbal button list also includes **Hide / restore controls**. Recording continues in either view and the timer is hidden. Restore controls to check the timer before ending a take.
- Open **Settings → Open Field Camera with Flow 2** for the one-time Shortcuts instructions. If the gimbal appears in the Bluetooth device list, choose its connection as the trigger, use Run Immediately and add Open App → Field Camera. Test while unlocked. Opening the camera does not start recording or rewrite the NFC tag.

## Internal testing with Xcode

Confirm the App Store Connect record for `com.funniebunnie.telecam`, the paid team and an unused build number for version 1.0. Use a clean checkout and an Xcode account with signing and upload access. Set `DEVELOPMENT_TEAM` locally or use the ignored `.team` file.

- `bash scripts/check.sh` runs an unsigned Release build.
- `bash scripts/testflight.sh BUILD_NUMBER` makes a signed local archive and checks its identity, icon and privacy manifest. Substitute the unused number.
- Adding `--upload` to that command builds and uploads for internal TestFlight only. Verify processing, compliance and internal group access in App Store Connect. No GitHub Actions are required.

On the actual phone, test the shutter, zoom, restore gesture, voice following, gimbal power cycle and SSD destination with disposable footage before relying on a long take.

## Camera features

- 4K 30 fps HEVC recording, 0.5× / 1× / front lenses, zoom, exposure, focus/exposure lock
- Records to the phone (Files > Field Camera > Recordings) or to a folder you pick on an external drive
- Teleprompter over the camera that follows your voice (uses on-device speech recognition when available)
- Photo and video modes; photos and phone-stored videos go to the Photos library
- Gimbal over Bluetooth (mapping confirmed on a regular Flow 2): shutter = take photo / record, wheel = zoom,
  trigger = tracking on/off, double trigger = recenter, switch = photo/video, double switch = front/back
- Face tracking: the app finds your face and steers the gimbal; tap the picture to choose where your face should sit
- Full-sensor recording (Settings > Recording): one tall take with on-screen guides for the 16:9 and 9:16 cuts
- Format list (Settings): every video format the current lens reports on this phone
- Second screen (AirPlay or cable): clean camera feed, script, or both, with rotate and mirror

## Not verified yet

Nothing here has been run on real hardware. Still to test on the actual phone and gear:

- Whether the regular Flow 2 accepts the Flow 2 Pro Bluetooth protocol at all
- Tracking direction and speed (reverse/speed settings are in Settings > Gimbal)
- Sustained 4K recording straight to the external SSD
- Whether the SYNCO monitor shows up as a second screen rather than a mirror
- Which full-sensor formats the iPhone 17 offers to third-party apps, and whether they record cleanly
- Voice following while recording, and with the DJI mic as the input

## Build

```
brew install xcodegen
./scripts/check.sh        # compile check, prints errors only
./scripts/gen.sh && open FieldCamera.xcodeproj
```

In Xcode: pick your Team under Signing & Capabilities (once), choose the iPhone, press Run.

Or install from Terminal with the iPhone plugged in: `./scripts/install.sh`

## Gimbal check from the Mac

```
brew install uv
./scripts/gimbal-test.sh
```

## Credits

The gimbal protocol is ported from [insta360-flow-pro2](https://github.com/utkinnyc/insta360-flow-pro2) (MIT).
Not affiliated with Insta360.
