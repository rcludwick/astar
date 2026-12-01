#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# run.sh — kill any running astar, (re)build the macOS app, and launch it.
#
# Usage:
#   Tools/run.sh                       # build ad-hoc + run (any developer)
#   Tools/run.sh --signed              # build with the Developer ID + run
#   Tools/run.sh --no-build            # just kill + relaunch the existing build
#
# An ad-hoc build is a new app to the Keychain each time, so it asks again
# for each saved password after every rebuild. --signed (`just run-signed`)
# makes the signature stable so "Always Allow" sticks; it needs a
# "Developer ID Application" identity and fails without one.
#
# Requires full Xcode. Building is Tools/build.sh's job (it checks the
# xcframeworks from `just xcframework`, regenerates the gitignored
# astar.xcodeproj and signs the app); this script only adds kill and launch.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$HERE"

APP="build/DD/Build/Products/Debug/astar.app"
BIN_GLOB="astar.app/Contents/MacOS/astar"

# 1. Kill any running astar (graceful, then force).
if pgrep -f "$BIN_GLOB" >/dev/null 2>&1; then
  osascript -e 'tell application "astar" to quit' >/dev/null 2>&1 || true
  pkill -f "$BIN_GLOB" 2>/dev/null || true
  echo ">> killed running astar"
fi

BUILD=1
SIGN_FLAG="--adhoc"
for arg in "$@"; do
  case "$arg" in
    --no-build) BUILD=0 ;;
    --signed)   SIGN_FLAG="--signed" ;;
    *) echo "!! unknown option: $arg (try --signed or --no-build)" >&2; exit 2 ;;
  esac
done

if [ "$BUILD" = 1 ]; then
  # 2. Build through Tools/build.sh, the one place that builds the app: it
  #    checks both xcframeworks, regenerates the project, stamps the build and
  #    re-signs it with the Developer ID when this Mac has one. run.sh used to
  #    carry its own xcodebuild call, which skipped the re-sign, so every
  #    `just run` launched an ad-hoc build that macOS treated as a new app and
  #    asked about the Keychain again.
  "$HERE/Tools/build.sh" "$SIGN_FLAG"
fi

# 3. Launch.
[ -d "$APP" ] || { echo "!! app not found at $APP (run without --no-build first)" >&2; exit 1; }
open "$APP"
echo ">> launched astar (menu-bar — look for the asterisk in your menu bar)"
