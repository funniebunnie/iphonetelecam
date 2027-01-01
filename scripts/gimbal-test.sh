#!/bin/bash
# Harmless check of whether this Mac can talk to the Flow gimbal:
# scan, list its Bluetooth services, read battery/status, then buzz it once.
# Before running: power the gimbal on and fully close the Insta360 app on
# every phone (the gimbal only accepts one connection at a time).
# Uses the open-source insta360-flow-pro2 tool, pinned to the reviewed commit.
flow() {
  uvx --from "git+https://github.com/utkinnyc/insta360-flow-pro2@6a32fa27c1370c3579bd011f67c26334ef9c685f" \
    insta360-flow-pro2 "$@"
}
echo "== scan ==";    flow scan
echo "== gatt ==";    flow gatt
echo "== status ==";  flow status
echo "== vibrate =="; flow vibrate
