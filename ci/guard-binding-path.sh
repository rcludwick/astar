#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# The engine's Swift binding lives in bindings/astar-station. Its SwiftPM
# package identity comes from the folder name, and the old name ("swift")
# collides with a package the Skip toolchain generates. This keeps the old
# folder from coming back and keeps every tracked file from naming it.
# CHANGELOG.md and the two BACKLOG.md files describe past work and may
# still quote the old path.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
old='bindings/swift'
fail=0
# Tracked files only: an ignored build folder left behind by an older
# checkout (astar.xcframework, .swiftpm) is not a regression.
if git ls-files "$old" | grep -q .; then
  echo "FAIL: $old is tracked again; the binding is bindings/astar-station"; fail=1
elif [ -e "$old" ]; then
  echo "note: untracked $old left over from before the rename; remove it with: rm -rf $old && just xcframework"
fi
# "bindings/swift/" or "bindings/swift" at the end of a path; never
# "bindings/swift-serial".
hits=$(git grep -nE "${old}(/|[^-A-Za-z0-9_]|\$)" -- . \
  ':!CHANGELOG.md' ':!docs/BACKLOG.md' ':!docs/app/BACKLOG.md' \
  ':!ci/guard-binding-path.sh' || true)
if [ -n "$hits" ]; then
  echo "FAIL: tracked files still name $old:"; echo "$hits"; fail=1
fi
[ "$fail" = 0 ] || exit 1
echo "OK: nothing names the old bindings/swift path"
