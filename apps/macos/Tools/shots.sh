#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# shots.sh — draw every app screen offscreen into a folder of PNGs.
#
# Usage:
#   Tools/shots.sh <dir>
#
# Builds the Debug app, runs its render-mode self-test, then runs the binary
# directly with `--render-shots <dir>`. Never through `open`, and nothing on
# screen: the render mode sets the activation policy to "prohibited" and draws
# into bitmaps, from windows that are never ordered in. It touches no device, no Keychain item, no network and none of
# the real preferences; the self-test proves the objects it draws with are the
# inert ones and this script stops if it fails.
#
# The pictures are drawn by a copy of the app whose build stamp is fixed, so
# the footer reads the same whichever commit or minute the build came from.
# `<dir>`'s old PNGs and diff/ are removed first, so a picture that is no
# longer drawn cannot linger. A folder holding anything else is refused.
set -euo pipefail

[ $# -eq 1 ] || { echo "usage: $0 <dir>" >&2; exit 2; }
# Absolute, because this script changes directory below.
case "$1" in
  /*) OUT="$1" ;;
  *) OUT="$PWD/$1" ;;
esac

# The run empties <dir> of its old pictures, so <dir> must be a pictures
# folder: missing, empty, or holding only PNGs and a diff/ folder of PNGs
# (what this script and compare-shots.py write). A stray `.DS_Store`, which
# Finder leaves in any folder it has shown, is tolerated and deleted with the
# pictures. Anything else, such as
# `apps`, `docs`, `/tmp` or `~/Documents`, is refused before any file is
# touched or anything is built.
refuse() { echo "!! refusing $OUT: $1 (pass an empty or pictures-only folder)" >&2; exit 2; }
if [ -e "$OUT" ] && [ ! -d "$OUT" ]; then refuse "not a folder"; fi
if [ -d "$OUT" ]; then
  for entry in "$OUT"/* "$OUT"/.[!.]*; do
    [ -e "$entry" ] || [ -L "$entry" ] || continue
    name="$(basename "$entry")"
    if [ "$name" = "diff" ] && [ -d "$entry" ] && [ ! -L "$entry" ]; then
      for inner in "$entry"/* "$entry"/.[!.]*; do
        [ -e "$inner" ] || [ -L "$inner" ] || continue
        case "$inner" in
          */.DS_Store) [ -f "$inner" ] && [ ! -L "$inner" ] || refuse "diff/ holds .DS_Store" ;;
          *.png) [ -f "$inner" ] && [ ! -L "$inner" ] || refuse "diff/ holds $(basename "$inner")" ;;
          *) refuse "diff/ holds $(basename "$inner")" ;;
        esac
      done
    else
      case "$name" in
        .DS_Store) [ -f "$entry" ] && [ ! -L "$entry" ] || refuse "it holds .DS_Store" ;;
        *.png) [ -f "$entry" ] && [ ! -L "$entry" ] || refuse "it holds $name" ;;
        *) refuse "it holds $name" ;;
      esac
    fi
  done
fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$HERE"

"$HERE/Tools/build.sh"

# The copy that draws. Same binary; only Info.plist's AstarBuildStamp differs,
# so the copy is signed again (ad hoc: it reads no Keychain item).
BUILT="build/DD/Build/Products/Debug/astar.app"
APP="build/shots/app/astar.app"
mkdir -p "$(dirname "$APP")"
rsync -a --delete "$BUILT/" "$APP/"
PLIST="$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Delete :AstarBuildStamp" "$PLIST" >/dev/null 2>&1 || true
/usr/libexec/PlistBuddy -c "Add :AstarBuildStamp string dev 2026-01-01 12:00 UTC · shots" "$PLIST"
codesign --force --sign - --entitlements astar.entitlements "$APP" >/dev/null 2>&1 ||
  { echo "!! signing the picture copy failed" >&2; exit 1; }
BIN="$APP/Contents/MacOS/astar"

# Each picture's preferences suite is deleted as it finishes; the preferences
# daemon can leave the emptied file behind, so sweep those too.
# The daemon writes asynchronously, so a sweep at exit can miss a file it
# writes a moment later; sweep before starting too, to catch the last run's.
sweep() { rm -f "$HOME"/Library/Preferences/astar.shots.*.plist; }
sweep
trap sweep EXIT

echo ">> render-mode self-test"
if ! "$BIN" --render-shots-selftest 2>/dev/null; then
  echo "!! self-test failed: the picture check is not inert; nothing rendered" >&2
  exit 1
fi

# Clear the last run's pictures: only PNGs, a stray .DS_Store and the diff/
# folder, never the folder itself (the guard above has already refused
# anything else).
mkdir -p "$OUT"
find "$OUT" -maxdepth 1 -type f \( -name '*.png' -o -name .DS_Store \) -delete
rm -rf "$OUT/diff"
echo ">> rendering into $OUT"
# stderr carries the app's own log lines (dial traces from the fake station);
# keep them out of the way unless the run fails.
LOG="$(mktemp -t astar-shots)"
if ! "$BIN" --render-shots "$OUT" 2>"$LOG"; then
  tail -20 "$LOG" >&2
  rm -f "$LOG"
  echo "!! rendering failed" >&2
  exit 1
fi
rm -f "$LOG"
