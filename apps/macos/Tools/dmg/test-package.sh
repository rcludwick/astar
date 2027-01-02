#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# test-package.sh — package.sh and check-layout.py against real disk images,
# made from a tiny stand-in astar.app in a temp folder: the packaged image must
# pass, and a plain one (what releases used to get) must be refused.
#
# Run through `just dmg-layout-test`. Not in `just ci`: it makes and mounts disk
# images, and the first run fetches dmgbuild from the network.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/plain/astar.app/Contents"
echo "stand-in" >"$TMP/plain/astar.app/Contents/Info.plist"
ln -s /Applications "$TMP/plain/Applications"

"$HERE/package.sh" "$TMP/plain/astar.app" "$TMP/astar.dmg"
echo "ok   a packaged image has the layout"

hdiutil create -volname astar -srcfolder "$TMP/plain" -format UDZO "$TMP/plain.dmg" >/dev/null 2>&1
if said="$("$HERE/package.sh" --check "$TMP/plain.dmg" 2>&1)"; then
  echo "FAIL a plain image passed the check" >&2
  exit 1
fi
grep -qF "no window layout" <<<"$said" || { echo "FAIL unexpected: $said" >&2; exit 1; }
echo "ok   a plain image is refused"
