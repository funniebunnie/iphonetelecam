#!/bin/bash
# Runs the one-connection gimbal check. Wake the gimbal first (power it off and
# on, unfolded) and keep every phone's Bluetooth off while this runs.
cd "$(dirname "$0")/.."
uv run --no-project \
  --with "git+https://github.com/utkinnyc/insta360-flow-pro2@6a32fa27c1370c3579bd011f67c26334ef9c685f" \
  python scripts/gimbal_session.py
