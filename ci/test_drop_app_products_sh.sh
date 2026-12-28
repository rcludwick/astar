#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# test_drop_app_products_sh.sh — tests for ci/drop-app-products.sh, against a
# fake build folder in a temp dir with a stand-in "astar" that only sleeps.
# Runs as part of `just release-test`.
#
# What is pinned: with nothing running, every built product goes; a running
# app keeps its bundle, loses its neighbours, and leaves a marker; the next
# build of that configuration, and no other, then drops the kept app.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/astar-products-test.XXXXXX")"
pid=""
cleanup() {
  [ -z "$pid" ] || kill "$pid" 2>/dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT
# As on a Mac whose build output is linked to another drive.
mkdir -p "$TMP/repo/apps/macos" "$TMP/drive"
ln -s "$TMP/drive" "$TMP/repo/apps/macos/build"
DD="$TMP/repo/apps/macos/build/DD"
PRODUCTS="$DD/Build/Products"
failures=0

ok() { printf '  ok   %s\n' "$1"; }
bad() {
  printf '  FAIL %s\n' "$1" >&2
  failures=$((failures + 1))
}
exists() { if [ -e "$2" ]; then ok "$1"; else bad "$1 ($2 is gone)"; fi; }
gone() { if [ -e "$2" ]; then bad "$1 ($2 is still there)"; else ok "$1"; fi; }
drop() { ASTAR_PRODUCTS_ROOT="$TMP/repo" "$HERE/drop-app-products.sh" "$@" >/dev/null; }

APP_BIN=astar.app/Contents/MacOS/astar
fixture() {
  for config in Debug Release; do
    mkdir -p "$PRODUCTS/$config/astar.app/Contents/MacOS" "$PRODUCTS/$config/AstarUI.swiftmodule"
    printf '#!/bin/bash\nwhile :; do sleep 1; done\n' >"$PRODUCTS/$config/$APP_BIN"
    chmod +x "$PRODUCTS/$config/$APP_BIN"
  done
}

echo "== nothing running"
drop
ok "a checkout with nothing built is fine"
fixture
drop
gone "the Debug app goes" "$PRODUCTS/Debug"
gone "the Release app goes" "$PRODUCTS/Release"
gone "no marker is left" "$DD/relink-needed-Debug"

for spelling in real linked; do
  echo "== the Debug app is running, started by its $spelling path"
  fixture
  dir="$PRODUCTS"
  [ "$spelling" = linked ] || dir="$(cd "$PRODUCTS" && pwd -P)"
  "$dir/Debug/$APP_BIN" &
  pid=$!
  for _ in $(seq 50); do
    [[ "$(ps -ww -o command= -p "$pid")" != *"Debug/$APP_BIN"* ]] || break
    sleep 0.1
  done
  drop
  drop # both build-xcframework.sh scripts call it, one after the other
  exists "the running app keeps its bundle" "$PRODUCTS/Debug/$APP_BIN"
  gone "its neighbours go" "$PRODUCTS/Debug/AstarUI.swiftmodule"
  gone "the Release app goes" "$PRODUCTS/Release"
  exists "a marker asks for a relink" "$DD/relink-needed-Debug"
  drop --before-build Release
  exists "a Release build leaves it alone" "$PRODUCTS/Debug/$APP_BIN"
  drop --before-build Debug
  gone "the next build drops the kept app" "$PRODUCTS/Debug"
  gone "and the marker with it" "$DD/relink-needed-Debug"
  kill "$pid"
  wait "$pid" 2>/dev/null || true
  pid=""
done

echo "== an ordinary build, with no marker"
fixture
drop --before-build Debug
exists "keeps what is built" "$PRODUCTS/Debug/$APP_BIN"

[ "$failures" -eq 0 ] || {
  echo "== $failures failure(s)" >&2
  exit 1
}
echo "== all passed"
