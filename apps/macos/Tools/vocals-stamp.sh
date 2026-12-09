#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# vocals-stamp.sh — helpers, sourced by build.sh, make-dmg.sh and
# ci/test-vocals-stamp.sh, for telling a vocals xcframework from the plain one.
#
# `ASTAR_VOCALS=1 just xcframework` builds the experimental vocals vocoder
# into the library. vocals has no licence for redistribution, so such a
# library must never reach a DMG. Two independent signals say "vocals":
#
#   1. The stamp: bindings/astar-station/VOCALS_BUILD holds 1 or 0, written by
#      build-xcframework.sh after every build.
#   2. The library itself: `nm` finds the C symbol `_voc_golay23_syndrome`
#      defined in it. That symbol comes from the real vocals crate's C tables
#      (libvocals_tables) and from nowhere else: a plain build, and one with
#      every shipped feature on (codec2-static, dstar-soft-ambe, p25), has no
#      such symbol. The `astar_vocals_compiled` function is NOT usable for
#      this: it exists in every build and only returns 0 or 1. The second
#      signal catches a stale or hand-edited stamp.
#
# Either one alone refuses a DMG.

VOCALS_MARKER_SYMBOL="_voc_golay23_syndrome"
VOCALS_REFUSAL="This xcframework was built with ASTAR_VOCALS=1. vocals has no licence for redistribution yet; rebuild with plain just xcframework before making a DMG."

# vocals_stamp_value <bindings/astar-station dir>: 0 or 1; a missing stamp reads as 0
# (every build before the switch existed was plain).
vocals_stamp_value() {
  local v
  v="$(tr -d '[:space:]' <"$1/VOCALS_BUILD" 2>/dev/null || true)"
  [ "$v" = "1" ] && echo 1 || echo 0
}

# vocals_rebuild_decision <stamp> <wanted>: "rebuild" when they differ, in
# either direction, else "keep".
vocals_rebuild_decision() {
  [ "$1" = "$2" ] && echo keep || echo rebuild
}

# vocals_lib_has_vocals <astar.xcframework>: success when any static library
# in it defines the marker symbol.
vocals_lib_has_vocals() {
  local lib
  while IFS= read -r lib; do
    if nm -g "$lib" 2>/dev/null | grep -qE " [A-Za-z] ${VOCALS_MARKER_SYMBOL}\$"; then
      return 0
    fi
  done < <(find "$1" -name '*.a' 2>/dev/null)
  return 1
}

# vocals_have_value <bindings/astar-station dir>: 1 when the stamp or the library says
# vocals, else 0. build.sh decides its rebuild on this, so a stale stamp 0
# sitting on a vocals library still rebuilds for a plain run.
vocals_have_value() {
  if [ "$(vocals_stamp_value "$1")" = 1 ] || vocals_lib_has_vocals "$1/astar.xcframework"; then
    echo 1
  else
    echo 0
  fi
}

# vocals_refuse_for_dmg <bindings/astar-station dir>: print the refusal and fail when
# the stamp or the library says vocals.
vocals_refuse_for_dmg() {
  if [ "$(vocals_stamp_value "$1")" = 1 ] || vocals_lib_has_vocals "$1/astar.xcframework"; then
    echo "!! $VOCALS_REFUSAL" >&2
    return 1
  fi
  return 0
}
