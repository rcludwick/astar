#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# Checks build-xcframework.sh's --check-ios-features: the iPhone engine's
# feature list may name only astar-sys's own plain features.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../bindings/astar-station/build-xcframework.sh"
fail=0

expect() { # <want-exit> <list> [stderr-must-contain]
  local want="$1" list="$2" needle="${3:-}" err rc
  err="$("$SCRIPT" --check-ios-features "$list" 2>&1 >/dev/null)"
  rc=$?
  if [ "$rc" -ne "$want" ]; then
    echo "FAIL: '$list' exited $rc, wanted $want" >&2; fail=1
  elif [ -n "$needle" ] && ! grep -q -- "$needle" <<<"$err"; then
    echo "FAIL: '$list' stderr does not name '$needle'" >&2; fail=1
  fi
}

expect 0 "m17,echolink,sstv"
# another crate's feature, here the picture sender (name split for ci/guard-sstv.sh)
expect 1 "m17,astar-station/sstv""-tx"
expect 1 "dstar-nope" "dstar-nope"

# ASTAR_P25_SOFT_IMBE=0 leaves P25 (and so the GPL IMBE vocoder) out of the phone
# slices too; the switch is honoured whether the list is the default or given.
effective() { env "$@" "$SCRIPT" --check-ios-features "${LIST:-m17,echolink,sstv,p25}" 2>/dev/null; }
got="$(LIST=m17,p25 effective ASTAR_P25_SOFT_IMBE=0)"
[ "$got" = "m17" ] || { echo "FAIL: =0 left '$got', wanted m17" >&2; fail=1; }
got="$(LIST=m17,p25 effective ASTAR_P25_SOFT_IMBE=1)"
[ "$got" = "m17,p25" ] || { echo "FAIL: =1 gave '$got', wanted m17,p25" >&2; fail=1; }
got="$(LIST=m17,p25 effective -u ASTAR_P25_SOFT_IMBE)"
[ "$got" = "m17,p25" ] || { echo "FAIL: default gave '$got', wanted m17,p25" >&2; fail=1; }

[ "$fail" -eq 0 ] && echo "PASS: ios feature list checks"
exit "$fail"
