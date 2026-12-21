#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# phone-shots.sh — draw every shared app screen on the iPhone simulator, and
# put each beside the Mac's picture of it.
#
# Usage:
#   Tools/phone-shots.sh [--phone-only] <dir>
#
# Writes <dir>/mac/ (from Tools/shots.sh), <dir>/phone/ (from the simulator)
# and <dir>/index.html (one row per state, Mac beside iPhone, light and
# dark). `--phone-only` skips the Mac half and the page: the baseline and the
# check only look at the phone pictures.
#
# The iPhone half boots the simulator named by ASTAR_IOS_SIM (default
# "iPhone 17"), installs the Debug build, runs it with
# `--render-shots <folder inside the app's own container>`, waits for it to
# exit, copies the PNGs out, and shuts the simulator down again if this run
# booted it. Simulator.app is never opened, so nothing appears on screen. The
# render makes no network connection and signs in nowhere: no
# SIMCTL_CHILD_ASTAR_DEV_* variable is passed.
set -euo pipefail

# The render signs in nowhere: drop any dev-login variables inherited from a
# shell that ran phone-call.sh, so none reaches the simulator.
for name in $(compgen -e | grep '^SIMCTL_CHILD_ASTAR_DEV_' || true); do unset "$name"; done

PHONE_ONLY=0
if [ "${1:-}" = "--phone-only" ]; then PHONE_ONLY=1; shift; fi
[ $# -eq 1 ] || { echo "usage: $0 [--phone-only] <dir>" >&2; exit 2; }
case "$1" in
  /*) OUT="$1" ;;
  *) OUT="$PWD/$1" ;;
esac

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$HERE"
BUNDLE_ID="com.aj7hr.astar"
DEVICE="${ASTAR_IOS_SIM:-iPhone 17}"

# Clear only what this script wrote, and refuse anything else.
if [ -d "$OUT/phone" ]; then
  for entry in "$OUT/phone"/* "$OUT/phone"/.[!.]*; do
    [ -e "$entry" ] || continue
    case "$(basename "$entry")" in
      *.png|.DS_Store) ;;
      *) echo "!! refusing $OUT/phone: it holds $(basename "$entry")" >&2; exit 2 ;;
    esac
  done
fi

# The device: an exact name among the available ones, newest runtime first.
UDID="$(xcrun simctl list devices available -j | /usr/bin/python3 -I -c '
import json, sys
name = sys.argv[1]
data = json.load(sys.stdin)["devices"]
for runtime in sorted(data, reverse=True):
    for d in data[runtime]:
        if d["name"] == name and d.get("isAvailable", True):
            print(d["udid"]); sys.exit(0)
sys.exit(1)' "$DEVICE")" || { echo "!! no available simulator named \"$DEVICE\"" >&2; exit 1; }

if [ "$PHONE_ONLY" -eq 0 ]; then
  "$HERE/Tools/shots.sh" "$OUT/mac"
fi

"$HERE/Tools/ios-build.sh"
APP="$HERE/build/DD-ios/Build/Products/Debug-iphonesimulator/astar.app"
[ -d "$APP" ] || { echo "!! no built iPhone app at $APP" >&2; exit 1; }

BOOTED_BY_US=0
if ! xcrun simctl list devices | grep "$UDID" | grep -q "(Booted)"; then
  echo ">> booting $DEVICE ($UDID)"
  xcrun simctl boot "$UDID"
  BOOTED_BY_US=1
fi
cleanup() {
  if [ "$BOOTED_BY_US" -eq 1 ]; then xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true; fi
}
trap cleanup EXIT
xcrun simctl bootstatus "$UDID" -b >/dev/null 2>&1 || true

echo ">> installing"
xcrun simctl install "$UDID" "$APP"
DATA="$(xcrun simctl get_app_container "$UDID" "$BUNDLE_ID" data)"
SHOTS="$DATA/Documents/shots"
rm -rf "$SHOTS"
mkdir -p "$SHOTS"

echo ">> rendering on $DEVICE"
LOG="$(mktemp -t astar-phone-shots)"
set +e
xcrun simctl launch --console-pty --terminate-running-process "$UDID" "$BUNDLE_ID" \
  --render-shots "$SHOTS" >"$LOG" 2>&1
STATUS=$?
set -e
# The app writes what it said to report.txt next to the pictures: the
# console can lose its last lines on exit. A run with no report, or one that
# did not end "render-shots: ok", did not finish (a terminated app exits 0).
REPORT="$SHOTS/report.txt"
if [ -f "$REPORT" ]; then grep -E '^(render-shots|change check|inert)' "$REPORT" || true; fi
if [ "$STATUS" -ne 0 ] || [ ! -f "$REPORT" ] || ! grep -qx 'render-shots: ok' "$REPORT" ||
  grep -qE 'FAILED|UNCHANGED|WRONG|never held still|could not' "$REPORT"; then
  tail -30 "$LOG" >&2
  rm -f "$LOG"
  echo "!! iPhone rendering failed (exit $STATUS)" >&2
  exit 1
fi
rm -f "$LOG"

DRAWN="$(sed -n 's/^render-shots: \([0-9]*\) pictures.*/\1/p' "$REPORT")"
HAVE="$(ls "$SHOTS"/*.png | wc -l | tr -d ' ')"
[ "$DRAWN" = "$HAVE" ] || { echo "!! the app drew $DRAWN pictures but $HAVE files came out" >&2; exit 1; }
mkdir -p "$OUT/phone"
find "$OUT/phone" -maxdepth 1 -type f \( -name '*.png' -o -name .DS_Store \) -delete
rm -rf "$OUT/phone/diff"
cp "$SHOTS"/*.png "$OUT/phone/"
echo ">> $(ls "$OUT/phone"/*.png | wc -l | tr -d ' ') iPhone pictures in $OUT/phone"

if [ "$PHONE_ONLY" -eq 0 ]; then
  /usr/bin/python3 -I "$HERE/Tools/phone-shots-page.py" "$OUT"
fi
