#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# phone-call.sh — one listen-only call from the iPhone simulator, to prove the
# phone's wiring drives the real engine.
#
# Usage:
#   ASTAR_DEV_NODE=<node> Tools/phone-call.sh
#
# ASTAR_DEV_NODE has no default and the script refuses to run without it.
# Agents may pass only the radio-less test node Rob named; any other node is
# Rob's to dial by hand.
#
# What it does: builds the Debug app for the simulator, boots the simulator
# (and shuts it down again only if this run booted it), signs the app in with
# the account from this Mac's own Keychain item, launches it so that it dials
# the node once, listen-only, waits, takes a simulator screenshot, reads the
# app's log, and terminates the app. The call never keys and sends no audio.
#
# The portal password is read from the Keychain, parsed without being shown,
# and handed to the app only through SIMCTL_CHILD_ASTAR_DEV_PORTAL_PASS. It is
# never printed, never written to a file, and the app clears it from its own
# environment at launch. Only a Debug build in the simulator reads it. Do not
# run this with `bash -x`.
#
# Simulator.app is never opened, so nothing appears on screen.
set -euo pipefail
set +x

NODE="${ASTAR_DEV_NODE:-}"
[ -n "$NODE" ] || { echo "!! set ASTAR_DEV_NODE to the radio-less test node" >&2; exit 2; }
case "$NODE" in
  *[!0-9]*) echo "!! ASTAR_DEV_NODE must be a node number" >&2; exit 2 ;;
esac

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$HERE"
BUNDLE_ID="com.aj7hr.astar"
DEVICE="${ASTAR_IOS_SIM:-iPhone 17}"
WAIT="${ASTAR_CALL_WAIT:-15}"
OUT="${ASTAR_CALL_OUT:-$HERE/build/phone-call}"
mkdir -p "$OUT"

UDID="$(xcrun simctl list devices available -j | /usr/bin/python3 -I -c '
import json, sys
name = sys.argv[1]
data = json.load(sys.stdin)["devices"]
for runtime in sorted(data, reverse=True):
    for d in data[runtime]:
        if d["name"] == name and d.get("isAvailable", True):
            print(d["udid"]); sys.exit(0)
sys.exit(1)' "$DEVICE")" || { echo "!! no available simulator named \"$DEVICE\"" >&2; exit 1; }

# The account, from the Mac's Keychain. Nothing here is echoed.
BLOB="$(security find-generic-password -s com.astar.app -a allstar-portal -w 2>/dev/null)" ||
  { echo "!! no astar account in this Mac's Keychain (service com.astar.app, account allstar-portal)" >&2; exit 1; }
PORTAL_USER="$(printf '%s' "$BLOB" | /usr/bin/python3 -I -c 'import json,sys; print(json.load(sys.stdin)["portalUser"])')" ||
  { echo "!! the Keychain item has no portalUser" >&2; exit 1; }
PORTAL_PASS="$(printf '%s' "$BLOB" | /usr/bin/python3 -I -c 'import json,sys; print(json.load(sys.stdin)["portalPass"])')" ||
  { echo "!! the Keychain item has no portalPass" >&2; exit 1; }
unset BLOB
[ -n "$PORTAL_USER" ] && [ -n "$PORTAL_PASS" ] || { echo "!! the Keychain account is empty" >&2; exit 1; }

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
  xcrun simctl terminate "$UDID" "$BUNDLE_ID" >/dev/null 2>&1 || true
  if [ "$BOOTED_BY_US" -eq 1 ]; then xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true; fi
}
trap cleanup EXIT
xcrun simctl bootstatus "$UDID" -b >/dev/null 2>&1 || true

echo ">> installing"
xcrun simctl install "$UDID" "$APP"
# The microphone question would otherwise put a dialog on the simulator.
xcrun simctl privacy "$UDID" grant microphone "$BUNDLE_ID" >/dev/null 2>&1 || true
xcrun simctl terminate "$UDID" "$BUNDLE_ID" >/dev/null 2>&1 || true

echo ">> launching: one listen-only call"
START="$(date '+%Y-%m-%d %H:%M:%S')"
SIMCTL_CHILD_ASTAR_DEV_PORTAL_USER="$PORTAL_USER" \
  SIMCTL_CHILD_ASTAR_DEV_PORTAL_PASS="$PORTAL_PASS" \
  SIMCTL_CHILD_ASTAR_DEV_DIAL="$NODE" \
  xcrun simctl launch "$UDID" "$BUNDLE_ID" >/dev/null
unset PORTAL_PASS PORTAL_USER

echo ">> waiting ${WAIT}s"
sleep "$WAIT"
SHOT="$OUT/phone-call.png"
# On this simulator the call sometimes waits for ever when run from here
# (it works by hand), so it gets 30 seconds, then is stopped, and the run
# goes on to the log, which is the proof that matters.
xcrun simctl io "$UDID" screenshot --display=internal --type=png "$SHOT" >"$OUT/screenshot.out" 2>&1 &
SHOT_PID=$!
for _ in $(seq 1 30); do kill -0 "$SHOT_PID" 2>/dev/null || break; sleep 1; done
if kill -0 "$SHOT_PID" 2>/dev/null; then
  kill "$SHOT_PID" 2>/dev/null || true
  echo "!! the screenshot did not finish in 30s" >&2
fi
wait "$SHOT_PID" 2>/dev/null || true
[ -s "$SHOT" ] && echo ">> screenshot: $SHOT"

echo ">> the app's log"
# Only the app's own "[astar]" lines, and never one that mentions a portal
# secret by name.
xcrun simctl spawn "$UDID" log show --start "$START" --style compact \
  --predicate "process == \"astar\" AND eventMessage CONTAINS \"[astar]\"" 2>/dev/null |
  grep -viE 'pass|secret|token' | tee "$OUT/phone-call.log" | tail -40
