#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-only
#
# Runs one `just ci` check with its output held back, so that the checks
# `just ci` runs side by side do not interleave their output.
#
#   ci/ci-step.sh <recipe>
#
# `just ci` starts every check at once (its `[parallel]` attribute). Each one
# goes through this script, which runs `just <recipe>` with its output going
# to target/ci-logs/<recipe>.log, then prints one line when it ends:
#
#   ✓ clippy (41 s)
#   ✗ auth-check FAILED (18 s), exit 101. Its output follows; the log is target/ci-logs/auth-check.log
#
# A failed check prints its whole log right under that line, so the failure
# reads the same as it would have run alone. just itself names only the first
# failure, and only as `ci-step`; this line names every one, by recipe.
#
# JUST names the just binary (the justfile passes its own); CI_STEP_VERBOSE=1
# prints a passing check's log too.
set -uo pipefail

recipe="${1:?usage: ci/ci-step.sh <recipe>}"
just_bin="${JUST:-just}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
logs="$root/target/ci-logs"
mkdir -p "$logs"
log="$logs/$recipe.log"

start=$SECONDS
"$just_bin" --justfile "$root/justfile" --working-directory "$root" "$recipe" >"$log" 2>&1
rc=$?
took=$((SECONDS - start))

if [ "$rc" -eq 0 ]; then
  echo "✓ $recipe (${took} s)"
  if [ "${CI_STEP_VERBOSE:-0}" = 1 ]; then cat "$log"; fi
  exit 0
fi

{
  echo "✗ $recipe FAILED (${took} s), exit $rc. Its output follows; the log is target/ci-logs/$recipe.log"
  echo "──────── $recipe ────────"
  cat "$log"
  echo "──────── end of $recipe ────────"
} >&2
exit "$rc"
