#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# drop-app-products.sh — make the next macOS app build link the engine again.
#
# An incremental xcodebuild does not reliably notice that the gitignored
# xcframework binary was swapped underneath it, which can leave the app linked
# against a STALE core (the astar-ec79 parrot-TX bug). Removing the built
# products forces a fresh link and embed; the compiled intermediates in
# apps/macos/build/DD stay, so this is cheap.
#
# A running astar is the exception. macOS checks the app's bundle on disk
# before it hands over the microphone, so deleting the bundle under a running
# copy gives it silence from then on. An app that is running stays where it
# is, and a marker file asks the next build to drop it instead.
#
# Usage:
#   ci/drop-app-products.sh                      # after swapping an xcframework
#   ci/drop-app-products.sh --before-build Debug # drop a kept Debug app
#
# The marker is per configuration, so building a Release DMG leaves a running
# Debug app alone.
#
# ASTAR_PRODUCTS_ROOT points it at another checkout; the tests use it.
set -euo pipefail

ROOT="${ASTAR_PRODUCTS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DD="$ROOT/apps/macos/build/DD"
PRODUCTS="$DD/Build/Products"
MARKER="$DD/relink-needed" # plus -<configuration>

case "${1:-}" in
  "") ;;
  --before-build)
    config="${2:-}"
    case "$config" in
      Debug | Release) ;;
      *)
        echo "!! --before-build needs Debug or Release" >&2
        exit 2
        ;;
    esac
    [ -e "$MARKER-$config" ] || exit 0
    rm -rf "${PRODUCTS:?}/$config"
    rm -f "$MARKER-$config"
    exit 0
    ;;
  *)
    echo "!! unknown option: $1 (try --before-build Debug)" >&2
    exit 2
    ;;
esac

[ -d "$PRODUCTS" ] || exit 0

# build/ is often a symlink to another drive, and a process shows the path it
# was started by, so look for both spellings.
REAL="$(cd "$PRODUCTS" && pwd -P)"
COMMANDS="$(ps -axww -o command=)"

for config in "$PRODUCTS"/*; do
  [ -e "$config" ] || continue
  name="$(basename "$config")"
  if [[ "$COMMANDS" == *"$REAL/$name/astar.app/Contents/MacOS/astar"* ||
    "$COMMANDS" == *"$PRODUCTS/$name/astar.app/Contents/MacOS/astar"* ]]; then
    find "$config" -mindepth 1 -maxdepth 1 ! -name astar.app -exec rm -rf {} +
    : >"$MARKER-$name"
    echo ">> kept the running $name astar.app; the next build replaces it"
  else
    rm -rf "$config"
    rm -f "$MARKER-$name"
  fi
done
