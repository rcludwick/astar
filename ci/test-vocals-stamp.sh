#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# Tests the vocals build stamp and the DMG refusal (apps/macos/Tools/
# vocals-stamp.sh, make-dmg.sh --check-only) against fake xcframeworks. Builds
# nothing real, signs nothing, notarizes nothing.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLS="$ROOT/apps/macos/Tools"
SENTENCE="This xcframework was built with ASTAR_VOCALS=1. vocals has no licence for redistribution yet; rebuild with plain just xcframework before making a DMG."
# shellcheck source=/dev/null
source "$TOOLS/vocals-stamp.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fails=0
check() { # name, ok(0/1)
  if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}

# A fake bindings/astar-station dir: an xcframework holding one tiny static library,
# with or without the vocals marker symbol, and a stamp.
fake() { # dir stamp(0|1|none) symbol(yes|no)
  local d="$1" lib="$1/astar.xcframework/macos/libastar_sys.a"
  mkdir -p "$d/astar.xcframework/macos"
  if [ "$3" = yes ]; then
    echo "const int ${VOCALS_MARKER_SYMBOL#_} = 1;" >"$d/o.c"
  else
    echo "const int unrelated_symbol = 1;" >"$d/o.c"
  fi
  cc -c "$d/o.c" -o "$d/o.o"
  ar rcs "$lib" "$d/o.o"
  [ "$2" = none ] || echo "$2" >"$d/VOCALS_BUILD"
}
serial="$TMP/serial"
mkdir -p "$serial/astarserial.xcframework"

# The pre-flight also asks uvx for the installer window's tools, which could
# reach the network. A stand-in answers here; dmg/test_check_layout.py tests it.
mkdir -p "$TMP/bin"
printf '#!/bin/sh\nexit 0\n' >"$TMP/bin/uvx"
chmod +x "$TMP/bin/uvx"

dmg_check() { # swift dir -> sets $out, $rc
  rc=0
  out="$(PATH="$TMP/bin:$PATH" ASTAR_SWIFT_DIR="$1" ASTAR_SWIFT_SERIAL_DIR="$serial" "$TOOLS/make-dmg.sh" --check-only 2>&1)" || rc=$?
}

fake "$TMP/stamped1" 1 no
dmg_check "$TMP/stamped1"
[ "$rc" -ne 0 ] && grep -qF "$SENTENCE" <<<"$out"; check "stamp 1 refuses the DMG with the sentence" $?

fake "$TMP/symbol" 0 yes
dmg_check "$TMP/symbol"
[ "$rc" -ne 0 ] && grep -qF "$SENTENCE" <<<"$out"; check "stamp 0 but vocals symbol still refuses" $?

fake "$TMP/plain" 0 no
dmg_check "$TMP/plain"
[ "$rc" -eq 0 ]; check "stamp 0, no vocals symbol passes" $?

fake "$TMP/nostamp" none no
dmg_check "$TMP/nostamp"
[ "$rc" -eq 0 ]; check "no stamp, no vocals symbol passes" $?

[ "$(vocals_rebuild_decision 1 0)" = rebuild ]; check "stamp 1, env 0 -> rebuild" $?
[ "$(vocals_rebuild_decision 0 1)" = rebuild ]; check "stamp 0, env 1 -> rebuild" $?
[ "$(vocals_rebuild_decision 0 0)" = keep ]; check "stamp 0, env 0 -> keep" $?
[ "$(vocals_rebuild_decision 1 1)" = keep ]; check "stamp 1, env 1 -> keep" $?

# build.sh's rebuild decision reads the library as well as the stamp.
[ "$(vocals_have_value "$TMP/symbol")" = 1 ]; check "stale stamp 0 with a vocals library -> have 1" $?
[ "$(vocals_rebuild_decision "$(vocals_have_value "$TMP/symbol")" 0)" = rebuild ]; check "stale stamp 0, vocals library, plain run -> rebuild" $?
[ "$(vocals_have_value "$TMP/plain")" = 0 ]; check "stamp 0, plain library -> have 0" $?
[ "$(vocals_have_value "$TMP/stamped1")" = 1 ]; check "stamp 1 -> have 1" $?

# release.sh must refuse an ASTAR_VOCALS=1 environment before doing anything.
rc=0
out="$(ASTAR_VOCALS=1 "$ROOT/ci/release.sh" 9.9.9-beta --dry-run 2>&1)" || rc=$?
[ "$rc" -ne 0 ] && grep -qF "ASTAR_VOCALS=1" <<<"$out"; check "release.sh refuses ASTAR_VOCALS=1" $?

[ "$fails" -eq 0 ] || { echo "$fails check(s) failed" >&2; exit 1; }
echo "vocals stamp tests passed"
