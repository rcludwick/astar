#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# ios-build.sh — build the astar iPhone app for the simulator, unsigned.
#
# Regenerates astar.xcodeproj from project.yml like Tools/build.sh, then builds
# scheme "astar (iOS)". Exits non-zero on any compile or link error. Nothing is
# launched and nothing is signed.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
cd "$HERE"

XCF="$REPO/bindings/astar-station/astar.xcframework"
if [ ! -e "$XCF" ] || ! grep -q "ios-arm64-simulator" "$XCF/Info.plist" 2>/dev/null; then
  echo "!! astar.xcframework has no iOS simulator slice: run \`rustup target add aarch64-apple-ios-sim aarch64-apple-ios\` then \`just xcframework\`." >&2
  exit 1
fi
[ -e "$REPO/bindings/swift-serial/astarserial.xcframework" ] || {
  echo "!! missing astarserial.xcframework: run \`just xcframework\` (builds BOTH)." >&2
  exit 1
}

xcodegen generate >/dev/null
[ -d astar.xcodeproj ] || { echo "!! xcodegen produced no astar.xcodeproj" >&2; exit 1; }

LOG="/tmp/astar-ios-build.log"
echo ">> building astar (iOS) for the simulator…"
if ! xcodebuild -project astar.xcodeproj -scheme "astar (iOS)" \
  -destination "generic/platform=iOS Simulator" -configuration Debug \
  -derivedDataPath build/DD-ios CODE_SIGNING_ALLOWED=NO build >"$LOG" 2>&1; then
  echo "!! iOS BUILD FAILED — errors from $LOG:" >&2
  grep -E "error:|ld: " "$LOG" | sort -u | head -30 >&2 || tail -30 "$LOG" >&2
  exit 1
fi
echo ">> iOS build ok"
