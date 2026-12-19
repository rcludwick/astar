#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# Keeps the xombe stick rules in place. A xombe stick is a third-party
# AMBE-emulating USB device (a Pico 2). astar talks to it over serial and
# carries none of its code.
#
#   1. No build fetches xombe code and no xombe vocoder source is tracked:
#      no tracked file outside docs/ and CLAUDE.md names github.com/x0rro,
#      and no tracked file at all matches xombe_(enc|dec|fec|tone)_ or
#      #include "xombe.h".
#   2. `ratet_dn` is named, in the non-test part of
#      crates/astar-codec/src/ambe.rs, only in a match arm for
#      StickFamily::Xombe (a real DVSI stick must never get RATET).
#   3. vendor/ambe-thumbdv/src/transport.rs keeps BOOTLOADER_BAUD and its
#      refusal in `open` (1200 baud reboots a xombe stick into its bootloader).
#   4. software_backend_permitted still reads matches!(mode, VocoderMode::Dstar).
#
# `--self-test` plants a violation of rules 1-3 in a temp copy and expects
# each to fail. Takes ROOT from the environment (default: the repo root).
set -euo pipefail

SELF="ci/guard-xombe.sh"

# check_tree <root>: prints FAIL lines, returns 1 if any rule broke.
check_tree() {
  local root="$1" rc=0 hits files f
  cd "$root"

  # Rule 1
  files=$(git ls-files | grep -vE '^(docs/|CLAUDE\.md$)' | grep -vxF "$SELF" || true)
  hits=""
  while IFS= read -r f; do
    [ -f "$f" ] || continue
    if grep -Iq 'github\.com[/:]x0rro' "$f" 2>/dev/null; then hits="$hits $f"; fi
  done <<<"$files"
  if [ -n "$hits" ]; then
    echo "FAIL: [1] tracked file(s) name github.com/x0rro (no build may fetch xombe code):$hits"
    rc=1
  fi
  hits=""
  while IFS= read -r f; do
    [ -f "$f" ] || continue
    if grep -IEq 'xombe_(enc|dec|fec|tone)_|#include "xombe\.h"' "$f" 2>/dev/null; then hits="$hits $f"; fi
  done <<<"$(git ls-files | grep -vxF "$SELF")"
  if [ -n "$hits" ]; then
    echo "FAIL: [1] xombe vocoder source is tracked (astar carries none):$hits"
    rc=1
  fi

  # Rule 2: every non-comment ratet_dn call before `mod hw_tests` sits in an
  # arm that names StickFamily::Xombe (on its line or one of the two before).
  local ambe=crates/astar-codec/src/ambe.rs
  if [ ! -f "$ambe" ]; then
    echo "FAIL: [2] $ambe is missing"; rc=1
  else
    local bad
    bad=$(awk '
      /^mod hw_tests/ { exit }
      { l[NR] = $0 }
      /ratet_dn([^A-Za-z0-9_]|$)/ && $0 !~ /^[[:space:]]*\/\// {
        ok = 0
        for (i = NR; i >= NR - 2 && i >= 1; i--) if (l[i] ~ /StickFamily::Xombe/) ok = 1
        if (!ok) print NR ": " $0
      }' "$ambe")
    if [ -n "$bad" ]; then
      echo "FAIL: [2] ratet_dn() called outside a StickFamily::Xombe arm in $ambe:"
      echo "$bad"
      rc=1
    fi
  fi

  # Rule 3
  local tr=vendor/ambe-thumbdv/src/transport.rs
  if [ ! -f "$tr" ] || ! grep -q 'pub const BOOTLOADER_BAUD' "$tr" \
     || ! grep -Eq 'if baud == BOOTLOADER_BAUD' "$tr"; then
    echo "FAIL: [3] $tr lost BOOTLOADER_BAUD or the refusal in open (1200 baud reboots a xombe stick)"
    rc=1
  fi

  # Rule 4
  if ! grep -Eq 'matches!\(mode, VocoderMode::Dstar\)' "$ambe" 2>/dev/null \
     || ! grep -q 'fn software_backend_permitted' "$ambe" 2>/dev/null; then
    echo "FAIL: [4] software_backend_permitted no longer reads matches!(mode, VocoderMode::Dstar)"
    rc=1
  fi
  return $rc
}

self_test() {
  local repo rc=0
  repo=$(git rev-parse --show-toplevel)
  tmp=$(mktemp -d)  # global: the EXIT trap runs after this function returns
  trap 'rm -rf "$tmp"' EXIT
  expect_fail() { # name, setup-command
    local d="$tmp/$1"
    mkdir -p "$d"
    (cd "$repo" && git ls-files -z | grep -zE '^(ci/guard-xombe\.sh|crates/astar-codec/src/ambe\.rs|vendor/ambe-thumbdv/src/transport\.rs|justfile)$' \
        | xargs -0 -I{} sh -c 'mkdir -p "$1/$(dirname "$2")" && cp "$2" "$1/$2"' _ "$d" {})
    git -C "$d" init -q
    git -C "$d" add -A
    (cd "$d" && eval "$2")
    git -C "$d" add -A
    if (check_tree "$d" >"$tmp/$1.out" 2>&1); then
      echo "SELF-TEST FAIL: planted violation '$1' was not caught"; rc=1
    else
      echo "self-test ok: $1 -> $(head -1 "$tmp/$1.out")"
    fi
  }
  # clean copy must pass
  mkdir -p "$tmp/clean"
  (cd "$repo" && git ls-files -z | grep -zE '^(crates/astar-codec/src/ambe\.rs|vendor/ambe-thumbdv/src/transport\.rs)$' \
      | xargs -0 -I{} sh -c 'mkdir -p "$1/$(dirname "$2")" && cp "$2" "$1/$2"' _ "$tmp/clean" {})
  git -C "$tmp/clean" init -q && git -C "$tmp/clean" add -A
  if ! (check_tree "$tmp/clean" >"$tmp/clean.out" 2>&1); then
    echo "SELF-TEST FAIL: clean copy did not pass"; cat "$tmp/clean.out"; rc=1
  fi
  expect_fail rule1-url 'mkdir -p src && echo "https://github.com/x0rro/xombe" > src/fetch.sh'
  expect_fail rule1-source 'echo "int xombe_enc_frame(void);" > vocoder.c'
  expect_fail rule2-ratet 'printf "fn f() {\n    let p = crate::ysf::ratet_dn();\n}\n" >> crates/astar-codec/src/ambe.rs.new && sed -i.bak "1r crates/astar-codec/src/ambe.rs.new" crates/astar-codec/src/ambe.rs'
  expect_fail rule2-bare 'printf "fn f() {\n    let p = crate::ysf::ratet_dn;\n}\n" >> crates/astar-codec/src/ambe.rs.new && sed -i.bak "1r crates/astar-codec/src/ambe.rs.new" crates/astar-codec/src/ambe.rs'
  expect_fail rule3-baud 'sed -i.bak "s/BOOTLOADER_BAUD/OTHER_BAUD/g" vendor/ambe-thumbdv/src/transport.rs'
  [ "$rc" -eq 0 ] && echo "guard-xombe self-test: OK"
  return $rc
}

if [ "${1-}" = "--self-test" ]; then
  self_test
  exit $?
fi

ROOT=$(git -C "$(cd "$(dirname "$0")" && pwd)" rev-parse --show-toplevel)
if check_tree "$ROOT"; then
  echo "guard-xombe: OK (no xombe source or fetch, RATET only for xombe, 1200 baud refused, software AMBE D-Star only)"
else
  echo "guard-xombe: FAILED" >&2
  exit 1
fi
