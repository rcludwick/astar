#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# package.sh — put a built astar.app into a disk image whose window is laid out
# (dmg-settings.py), then open the image and check the layout is really in it
# (check-layout.py).
#
#   Tools/dmg/package.sh <astar.app> <out.dmg>
#   Tools/dmg/package.sh --check-tools       # can the layout tools be had here?
#   Tools/dmg/package.sh --check <some.dmg>  # only check an image's layout
#
# The tools are Python packages, pinned in requirements.txt. uvx (part of uv,
# `brew install uv`) fetches them into its own cache the first time, which
# needs the network once; nothing is installed globally.
#
# make-dmg.sh runs the first two, and ci/release.sh the second. This script
# signs and notarizes nothing.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REQUIREMENTS="$HERE/requirements.txt"
DMGBUILD="$(grep '^dmgbuild==' "$REQUIREMENTS")"
UVX=(uvx --quiet)

# Run a command with the pinned packages on hand.
with_tools() {
  "${UVX[@]}" --from "$DMGBUILD" --with-requirements "$REQUIREMENTS" "$@"
}

# Settle whether uvx works from its cache or from the network, or stop. uvx
# asks the network again once its index is some minutes old, even with every
# package cached, so the cache is tried on its own first. Only `--version` is
# tried both ways. The real work then runs once, in the mode that worked, so an
# error of dmgbuild's own is never taken for a missing package.
find_tools() {
  if ! command -v uvx >/dev/null 2>&1; then
    echo "!! uvx is not installed, and it runs the tool that lays out the installer window." >&2
    echo "   Fix: brew install uv" >&2
    exit 1
  fi
  UVX=(uvx --quiet --offline)
  with_tools dmgbuild --version >/dev/null 2>&1 && return
  UVX=(uvx --quiet)
  with_tools dmgbuild --version >/dev/null && return
  echo "!! uvx could not run $DMGBUILD, which lays out the installer window." >&2
  echo "   It is not in uv's cache, and fetching it failed (uv's reason is above)." >&2
  echo "   Fix: connect to the network and try again. Once fetched, it works offline." >&2
  exit 1
}

check_layout() {
  with_tools python -I "$HERE/check-layout.py" "$1"
}

case "${1:-}" in
  --check-tools)
    find_tools
    exit 0
    ;;
  --check)
    [ $# -eq 2 ] || { echo "usage: package.sh --check <some.dmg>" >&2; exit 2; }
    find_tools
    check_layout "$2"
    exit 0
    ;;
esac

[ $# -eq 2 ] || { echo "usage: package.sh <astar.app> <out.dmg> | --check-tools | --check <some.dmg>" >&2; exit 2; }
APP="${1%/}"
DMG="$2"
[ -d "$APP" ] || { echo "!! no app at $APP" >&2; exit 1; }

find_tools
with_tools dmgbuild -s "$HERE/dmg-settings.py" \
  -D app="$APP" -D background="$HERE/background.png" astar "$DMG"
check_layout "$DMG"
