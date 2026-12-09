#!/bin/sh
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# Run the live sign-in check (crates/astar-asl3/examples/live_mint.rs) with the
# AllStarLink account the macOS app already keeps in this Mac's login Keychain,
# so the password is never typed, pasted or put on a command line.
#
#   scripts/asl-live-mint.sh [wt-first | appauth-first | appauth-only | wt-only]
#
# The mode defaults to appauth-only. HTTPS only: it signs in, reports which
# path answered and the token's shape, and never dials a node or transmits.
#
# Where things come from:
#
# * The account: the Keychain item the app writes (service com.astar.app,
#   account allstar-portal), a JSON blob of portalUser and portalPass. macOS
#   asks once whether `security` may read it; "Always Allow" stops the asking.
# * The AppAuth client id: the app's own (`appauth.clientId` in the
#   com.aj7hr.astar preferences) when the app has made one, so the script and
#   the app share AllStarLink's per-client rate limits. Otherwise one made for
#   this script and kept in ~/.local/state/astar/live-mint-client-id.
#
# The password reaches cargo only through its environment, never argv, and is
# unset when the script exits. Each AppAuth sign-in leaves one unused token
# that expires after 24 hours, and AllStarLink allows three live tokens per
# account, so run this a few times a day at most.
#
# Exit status: live_mint's own, or 1 when the Keychain item is missing or
# unreadable, or 64 for a bad mode.

set -eu

mode=${1:-appauth-only}
case $mode in
  wt-first | appauth-first | appauth-only | wt-only) ;;
  *)
    echo "usage: $0 [wt-first | appauth-first | appauth-only | wt-only]" >&2
    exit 64
    ;;
esac

repo=$(cd "$(dirname "$0")/.." && pwd)

# Prefer rustup's toolchain over a Homebrew rust that may shadow it.
if [ -d /opt/homebrew/opt/rustup/bin ]; then
  PATH=/opt/homebrew/opt/rustup/bin:$PATH
  export PATH
fi

if ! blob=$(security find-generic-password -s com.astar.app -a allstar-portal -w 2>/dev/null); then
  echo "No AllStarLink account in the Keychain (service com.astar.app, account allstar-portal)." >&2
  echo "Save it in astar: Settings → AllStarLink account. Or the read was denied." >&2
  exit 1
fi

# `security -w` prints the item as text when it is printable, which a JSON
# blob is. plutil reads JSON on stdin and prints one field raw.
ASL_USER=$(printf '%s' "$blob" | plutil -extract portalUser raw -o - - 2>/dev/null || true)
ASL_PASS=$(printf '%s' "$blob" | plutil -extract portalPass raw -o - - 2>/dev/null || true)
unset blob
trap 'unset ASL_PASS' EXIT

if [ -z "$ASL_USER" ] || [ -z "$ASL_PASS" ]; then
  echo "The Keychain item has no callsign or no password in it. Save the account again in astar." >&2
  exit 1
fi

client_id=$(defaults read com.aj7hr.astar appauth.clientId 2>/dev/null || true)
if [ -z "$client_id" ]; then
  state="${XDG_STATE_HOME:-$HOME/.local/state}/astar"
  idfile="$state/live-mint-client-id"
  if [ ! -s "$idfile" ]; then
    mkdir -p "$state"
    uuidgen | tr '[:upper:]' '[:lower:]' >"$idfile"
  fi
  client_id=$(cat "$idfile")
fi

echo "Signing in as $ASL_USER ($mode), client id from $([ -n "${idfile:-}" ] && echo "$idfile" || echo "the astar app")"

export ASL_USER ASL_PASS
ASL_AUTH=$mode ASL_CLIENT_ID=$client_id \
  cargo run -q --manifest-path "$repo/Cargo.toml" -p astar-asl3 --example live_mint
