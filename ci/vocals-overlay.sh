#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# Run one cargo command with the real `vocals` vocoder in place of the stub.
#
#   ci/vocals-overlay.sh build -p astar-codec --features vocals
#   ci/vocals-overlay.sh build -p astar-sys --target aarch64-apple-darwin --release --features vocals,...
#
# Everything after the script name is passed to cargo unchanged. This is what
# ASTAR_VOCALS=1 builds run. EXPERIMENTAL, NOT SHIPPED.
#
# vocals is Gregg Wonderly's clean-room MBE vocoder (CodecAll, greggwon), as
# ported to Rust in Rob's fork. That repository has no licence, so nobody may
# redistribute it, and no committed file other than this script and
# ci/guard-vocals.sh may name it (Rob, 2026-11-28). The committed manifests
# point the crate name `vocals` at an empty stub (crates/vocals-stub, through
# the workspace's [patch.crates-io]); this script hands cargo a `--config`
# file whose [patch.crates-io] entry names the real crate at a pinned
# revision instead. Cargo lets a `--config` patch override the same patch in
# a manifest, so nothing tracked is edited.
#
# Cargo still rewrites Cargo.lock to record the git source, and stable cargo
# has no way to put the lockfile elsewhere. So the script copies Cargo.lock
# into .vocals-overlay/ (gitignored) first and puts it back on exit, however
# the run ends. If a run is killed outright (SIGKILL, power loss), the next
# run finds the copy and restores it before it starts. While a run is in
# progress, Cargo.lock names the git source; do not commit from this checkout
# until it finishes, and do not pass --locked or --frozen (the lockfile has to
# change for the run).
#
# The crate is built with default features off (astar-codec's dependency
# says so), so its `hr` feature (AMBE+2, US 8,359,197 until 2028-05-20) never
# rides in. Moving the pin is a deliberate one-line change here plus the same
# in ci/guard-vocals.sh, which also checks that this names a rev, never a
# branch.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if [ "$#" -eq 0 ] || [ "${1#-}" != "$1" ]; then
  echo "usage: ci/vocals-overlay.sh <cargo subcommand> [cargo args...]  (the subcommand first)" >&2
  echo "  e.g. ci/vocals-overlay.sh build -p astar-codec --features vocals" >&2
  exit 2
fi
for arg in "$@"; do
  case "$arg" in
    --locked | --frozen)
      echo "vocals-overlay: $arg cannot work here: the overlay run records the vocals" >&2
      echo "  source in Cargo.lock (and puts the committed one back afterwards)." >&2
      exit 2
      ;;
  esac
done

DIR=.vocals-overlay
SAVED="$DIR/Cargo.lock.committed"
PIDFILE="$DIR/pid"
CONFIG="$DIR/config.toml"
mkdir -p "$DIR"

# A copy left by an earlier run: another run in progress, or one that died.
if [ -f "$SAVED" ]; then
  other=$(cat "$PIDFILE" 2>/dev/null || true)
  if [ -n "$other" ] && kill -0 "$other" 2>/dev/null; then
    echo "vocals-overlay: another overlay run (pid $other) is using this checkout; wait for it." >&2
    exit 1
  fi
  echo "vocals-overlay: an earlier run did not finish; restoring Cargo.lock from $SAVED." >&2
  cp -p "$SAVED" Cargo.lock
  rm -f "$SAVED" "$PIDFILE"
fi

cat >"$CONFIG" <<'EOF'
# Written by ci/vocals-overlay.sh for one cargo run; not committed.
[patch.crates-io]
vocals = { git = "https://github.com/rcludwick/CodecAll", rev = "5c17942d0b8220c56b62878883f74c67558480ee" }
EOF

echo "$$" >"$PIDFILE"
cp -p Cargo.lock "$SAVED"
restore() {
  cp -p "$SAVED" Cargo.lock
  rm -f "$SAVED" "$PIDFILE"
}
trap restore EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# ASTAR_VOCALS_OVERLAY tells astar-codec's build.rs that the real crate is in
# the graph (cfg astar_vocals), and arms the stub's compile error in case the
# patch somehow missed. `--config` goes AFTER the subcommand: an external
# subcommand such as `cargo clippy` runs cargo again with its own arguments
# and drops global options given before its name, which would build the stub.
sub=$1
shift
status=0
ASTAR_VOCALS_OVERLAY=1 cargo "$sub" --config "$CONFIG" "$@" || status=$?
exit "$status"
