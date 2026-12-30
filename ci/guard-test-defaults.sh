#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# Merge invariant: tests and picture checks leave no settings files behind.
#
# A preferences suite with an ordinary name gets its file in
# ~/Library/Preferences, and clearing it leaves an empty file there. About
# 197,000 of those piled up before the tests moved to suites named by a path
# in the temporary folder (the ScratchSuite helper, in
# apps/macos/Packages/AstarCore/Sources/AstarTestSupport).
#
# So in every Swift file under a Tests/ or Shots/ folder:
#
#   1. no `UserDefaults(suiteName:`, `UserDefaults.init(suiteName:` or
#      `.init(suiteName:`; use `ScratchSuite("label")`;
#   2. no `isolate(suiteName:` either, since it opens the suite it is given.
#
# A call that is right anyway (it passes a path in the temporary folder, or a
# ScratchSuite's `name`) says so with a comment on the same line, or on a
# comment-only line just above:  // suite-guard-ok: <why>
#
# Usage: guard-test-defaults.sh [--self-test]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Print "file:line: text" for each call in the named files that has no
# suite-guard-ok comment. The match may span lines, since a formatter often
# puts `suiteName:` on its own line.
scan() {
  perl -0777 -ne '
    my @lines = split /\n/, $_, -1;
    while (/(?:\bUserDefaults|\.\s*init\b|\bisolate)\s*\(\s*suiteName\s*:/g) {
      my $n = () = substr($_, 0, $-[0]) =~ /\n/g;
      my $last = () = substr($_, 0, $+[0]) =~ /\n/g;
      # The line above counts only when it is nothing but a comment; a marker
      # after code there belongs to that code.
      my @near = @lines[$n .. $last];
      push @near, $lines[$n - 1] if $n > 0 && $lines[$n - 1] =~ m{^\s*//};
      next if grep { m{//.*suite-guard-ok:\s*\S} } @near;
      (my $text = $lines[$n]) =~ s/^\s+//;
      print "$ARGV:", $n + 1, ": $text\n";
    }
  ' "$@" </dev/null
}

if [ "${1:-}" = "--self-test" ]; then
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  printf 'let d = UserDefaults(suiteName: "astar.tests.x")!\n' >"$tmp/one-line.swift"
  printf 'let d = UserDefaults(\n    suiteName: name)!\n' >"$tmp/two-lines.swift"
  printf 'ProcessStorage.isolate(suiteName: "astar.shots.x")\n' >"$tmp/isolate.swift"
  printf '// suite-guard-ok:\nlet d = UserDefaults(suiteName: name)\n' >"$tmp/no-reason.swift"
  printf '// suite-guard-ok: a path\nlet d = UserDefaults(suiteName: path)\n' >"$tmp/allowed.swift"
  printf 'let d = ScratchSuite("x").defaults\n' >"$tmp/helper.swift"
  printf 'let d: UserDefaults = .init(suiteName: "x")!\n' >"$tmp/shorthand.swift"
  printf 'let d = UserDefaults.init(suiteName: "x")!\n' >"$tmp/explicit-init.swift"
  # A marker after code excuses its own line only, not the one below.
  printf 'let a = UserDefaults(suiteName: p) // suite-guard-ok: a path\nlet b = UserDefaults(suiteName: name)\n' \
    >"$tmp/trailing-marker.swift"
  printf 'let d = UserDefaults(suiteName: path) // suite-guard-ok: a path\n' >"$tmp/same-line.swift"
  for bad in one-line two-lines isolate no-reason shorthand explicit-init trailing-marker; do
    [ -n "$(scan "$tmp/$bad.swift")" ] ||
      { echo "FAIL: guard-test-defaults self-test missed $bad" >&2; exit 1; }
  done
  for good in allowed helper same-line; do
    [ -z "$(scan "$tmp/$good.swift")" ] ||
      { echo "FAIL: guard-test-defaults self-test refused $good" >&2; exit 1; }
  done
  echo "OK: guard-test-defaults self-test"
  exit 0
fi

cd "$ROOT"
# Outside a work tree git ls-files lists nothing and the check would pass
# vacuously, so refuse to run there.
git rev-parse --is-inside-work-tree >/dev/null

files=()
while IFS= read -r f; do
  [ -f "$f" ] && files+=("$f")
done < <(git ls-files --cached --others --exclude-standard -- '*Tests/*.swift' '*Shots/*.swift' ':!vendor')
[ "${#files[@]}" -gt 0 ] || { echo "FAIL: found no test or picture-check sources" >&2; exit 1; }

hits="$(scan "${files[@]}")"
if [ -n "$hits" ]; then
  echo "FAIL: a test or picture check names its own preferences suite:"
  echo "$hits"
  echo
  echo "Use ScratchSuite(\"label\") from AstarTestSupport, or see the header of"
  echo "ci/guard-test-defaults.sh for how to allow a justified call."
  exit 1
fi

echo "OK: tests and picture checks make their preferences suites in the temporary folder"
