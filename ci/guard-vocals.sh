#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# Merge invariant for the experimental `vocals` vocoder (Gregg Wonderly's
# clean-room MBE vocoder, Rust port in Rob's fork of CodecAll).
#
# That repository has no licence, so nobody may redistribute it. Rob,
# 2026-11-28: no committed file (no Cargo.toml, no Cargo.lock) names it or
# fetches it, and a build without ASTAR_VOCALS=1 never touches the network for
# it. The committed manifests carry only a stub crate named `vocals`
# (crates/vocals-stub, AGPL, empty); ci/vocals-overlay.sh swaps in the real
# crate at a pinned revision for one cargo run and puts Cargo.lock back after.
# Each rule below is one careless edit away from vanishing with the build
# still green:
#
#   1. The cargo feature stays EXPLICIT, never a cargo default: a plain
#      `cargo tree` of any astar crate has no `vocals` package at all.
#   3a. The overlay invariant: no committed file names CodecAll or greggwon
#      except ci/vocals-overlay.sh (which holds the pinned source) and this
#      guard; Cargo.lock has no git source for vocals; and without the
#      overlay, `--features vocals` resolves to the committed stub, so a
#      feature-on build without ASTAR_VOCALS=1 fetches nothing.
#   3. Shipped builds never carry it: astar-server's and astar-netrec's
#      `release` feature sets resolve no `vocals` package, and the only place
#      that adds the `vocals` feature to the xcframework build is the
#      ASTAR_VOCALS=1 branch of bindings/astar-station/build-xcframework.sh.
#   6. Pinned: the overlay names a `rev =`, never a `branch =`.
#   2. With the overlay, `--features vocals` resolves the real crate, from the
#      pinned git source, with none of its features on (needs the network, so it
#      runs only when ASTAR_VOCALS_GUARD_NET=1, which `just vocals-check` sets).
#   4. The AMBE+2 half stays out: nothing under crates/, apps/ or bindings/
#      names its modes (Hr49, Hr72, ambe2hr, "hr", "hr72"), and the overlay
#      never turns its `hr` feature on. AMBE+2 reads on US 8,359,197 until
#      2028-05-20.
#   5. The crate's paths (`vocals::`) appear in exactly one file,
#      crates/astar-codec/src/vocals_backend.rs.
#   7. In that file every line naming the crate is one of a few exact shapes
#      (`use vocals as _;`, a comment without a path, a log string, or code
#      using only vocals::codec::{Encoder,Decoder} and
#      vocals::codec::Mode::{Dstar,Imbe}); no stripping of strings or comments. A text check (see rule7_check); the real barrier to AMBE+2
#      is rule 4. `--self-test` runs it on fixtures, evasions included.
#
#   8. The dependency line in crates/astar-codec/Cargo.toml has
#      `default-features = false` and no `features =` (so the crate's `hr` half
#      stays off). A text check, so plain `just ci` has it; rule 2 is the
#      resolved-graph version and runs only under `just vocals-check`.
#
# Rules 1, 3a, 3 and 2 read `cargo tree`'s resolved graph (normal edges only),
# not Cargo.toml text, so feature unification through any path is caught.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

OVERLAY=ci/vocals-overlay.sh
REV=5c17942d0b8220c56b62878883f74c67558480ee
DEFAULT_CLEAN=(astar-codec astar-console astar-station astar-sys astar-server astar-netrec astar-cli astar-gui)
LINE='^vocals v'


# Rule 7, on one file: a closed text rule with no comment or string stripping,
# so nothing can hide behind a quote or a `//`. Every line holding the word
# `vocals` (not inside a longer identifier) must be one of:
#   - exactly `use vocals as _;`
#   - a whole-line comment with no `vocals::` in it
#   - a log line: `tracing::warn!("vocals: ...");` or a bare `"vocals: ..."`
#     string line, with no quote or backslash inside the text
#   - code whose every `vocals` is one of the full paths
#     `vocals::codec::Encoder`, `vocals::codec::Decoder`,
#     `vocals::codec::Mode::Dstar` or `vocals::codec::Mode::Imbe` (not preceded
#     by `::`), on a line with no `extern`, `use`, `type` or `as`.
# On every line, `Mode::` must follow a word character (VocoderMode::) or
# `vocals::codec::`. Anything else fails; the offending lines are printed.
# It is a text check; the barrier that matters is rule 4 (the crate's `hr`
# feature is never on, so its half-rate modes build no encoder or decoder).
rule7_check() {
  local out
  out=$(awk '
    function word(c) { return c ~ /[A-Za-z0-9_]/ }
    {
      line=$0; t=line; sub(/^[ \t]+/, "", t); sub(/[ \t]+$/, "", t); bad=0
      u=line
      while (match(u, /Mode::/)) {
        if (RSTART>1 && word(substr(u, RSTART-1, 1))) { u=substr(u, RSTART+6); continue }
        if (RSTART>=16 && substr(u, RSTART-15, 15) == "vocals::codec::") { u=substr(u, RSTART+6); continue }
        bad=1; break
      }
      has=0; r=line
      while (match(r, /vocals/)) {
        pre=(RSTART>1) ? substr(r, RSTART-1, 1) : " "; nx=substr(r, RSTART+6, 1)
        if (!word(pre) && !word(nx)) { has=1; break }
        r=substr(r, RSTART+6)
      }
      if (has && !bad) {
        if (t == "use vocals as _;") { }
        else if (t ~ /^\/\// && line !~ /vocals::/) { }
        else if (t ~ /^tracing::(warn|info|debug)!\("vocals: [^"\\]*"\);$/ || t ~ /^"vocals: [^"\\]*"$/) { }
        else {
          if (line ~ /(^|[^A-Za-z0-9_])(extern|use|type|as)([^A-Za-z0-9_]|$)/) bad=1
          rest=line
          while (!bad && match(rest, /vocals/)) {
            pre=(RSTART>1) ? substr(rest, RSTART-1, 1) : " "; post=substr(rest, RSTART); nx=substr(post, 7, 1)
            if (word(pre) || word(nx)) { rest=substr(rest, RSTART+6); continue }
            if (pre == ":") { bad=1; break }
            if (match(post, /^vocals::codec::(Encoder|Decoder)([^A-Za-z0-9_]|$)/)) { }
            else if (match(post, /^vocals::codec::Mode::(Dstar|Imbe)([^A-Za-z0-9_]|$)/)) { }
            else { bad=1; break }
            rest=substr(rest, RSTART+RLENGTH-1)
          }
        }
      }
      if (bad) print FNR": "$0
    }' "$1" || true)
  if [ -n "$out" ]; then
    echo "FAIL: $1 may mention the vocals crate only in the allowed line shapes (see rule7_check);" >&2
    echo "      offending lines:" >&2
    echo "$out" >&2
    return 1
  fi
}

# Rule 8, on one Cargo.toml: the `vocals = ...` dependency line must carry
# `default-features = false` and no `features =`.
rule8_check() {
  local line
  line=$(grep -E '^[[:space:]]*vocals[[:space:]]*=[[:space:]]*[{]' "$1" || true)
  if [ "$(grep -c . <<<"$line")" -ne 1 ]; then
    echo "FAIL: $1 must have exactly one 'vocals = ...' dependency line." >&2
    return 1
  fi
  if ! grep -qE 'default-features[[:space:]]*=[[:space:]]*false' <<<"$line" \
    || grep -qE '(^|[^a-z-])features[[:space:]]*=' <<<"$line"; then
    echo "FAIL: $1: the vocals dependency must say default-features = false and name no features:" >&2
    echo "      $line" >&2
    return 1
  fi
}

if [ "${1:-}" = "--self-test" ]; then
  t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
  ok() { printf '%s\n' "$2" >"$t/f.rs"; rule7_check "$t/f.rs" 2>/dev/null && r=pass || r=fail
         [ "$r" = "$1" ] || { echo "self-test: expected $1: $2" >&2; exit 1; }; }
  ok pass 'let e = vocals::codec::Encoder::new(vocals::codec::Mode::Dstar)?;'
  ok pass 'let d = vocals::codec::Decoder::new(vocals::codec::Mode::Imbe);'
  ok pass 'use vocals as _;'
  ok pass '// the vocals crate, in a comment'
  ok fail '// vocals::codec::Mode::Hr72 in a comment'
  ok pass '    tracing::warn!("vocals: queue full");'
  ok fail 'let s = "\" // "; type M = vocals::codec::Mode;'
  ok fail 'let s = "\" // "; let m = vocals::codec::Mode::Hr72;'
  ok fail "let c = '\"'; let m = vocals::codec::Mode::Hr72; let d = '\"';"
  ok pass 'match mode { VocoderMode::Dmr => 1, _ => 2 }'
  ok pass 'enc: Option<vocals::codec::Encoder>, dec: Option<vocals::codec::Decoder>,'
  ok fail 'let d = vocals::codec::Decoder::new(vocals::codec::Mode::Hr72);'
  ok fail 'use vocals::codec::Mode;'
  ok fail 'use ::vocals::codec::{Encoder, Mode as M};'
  ok fail 'type M = vocals::codec::Mode;'
  ok fail 'extern crate vocals as v;'
  ok fail 'let m = v::codec::Mode::Hr72;'
  ok fail 'use vocals::codec;'
  ok fail 'let m = codec::Mode::Hr72;'
  ok fail 'let m = ::vocals::codec::Mode::Dstar;'
  ok fail 'let m = Mode::Dstar;'
  ok fail 'type M = vocals::codec::Mode; let _ = M::Hr72;'
  ok pass 'vocals::codec::Mode::Dstar => { x(); }'
  ok pass 'vocals::codec::Mode::Dstar | vocals::codec::Mode::Imbe => 1,'
  ok fail 'let m = vocals::codec::Mode::Model;'
  ok fail "$(printf 'match m {\n  vocals::codec::Mode::Dstar => {\n  }\n  vocals::codec::Mode::Hr49 => 1,\n}')"
  ok8() { printf '%s\n' "$2" >"$t/c.toml"; rule8_check "$t/c.toml" 2>/dev/null && r=pass || r=fail
          [ "$r" = "$1" ] || { echo "self-test: expected $1 (rule 8): $2" >&2; exit 1; }; }
  ok8 pass 'vocals = { version = "=0.12.0", optional = true, default-features = false }'
  ok8 fail 'vocals = { version = "=0.12.0", optional = true }'
  ok8 fail 'vocals = { version = "=0.12.0", optional = true, default-features = true }'
  ok8 fail 'vocals = { version = "=0.12.0", default-features = false, features = ["hr"] }'
  ok8 fail '# only a comment'
  echo "vocals guard self-test: ok (31 cases)"
  exit 0
fi

fail=0

# 1. Off by default.
for crate in "${DEFAULT_CLEAN[@]}"; do
  if ! output=$(cargo tree -p "$crate" -e normal --prefix none 2>&1); then
    echo "FAIL: 'cargo tree -p $crate' errored — crate name wrong or missing?" >&2
    echo "$output" >&2
    fail=1
    continue
  fi
  if grep -qE "$LINE" <<<"$output"; then
    echo "FAIL: a plain cargo build of $crate pulls in the vocals crate." >&2
    echo "      vocals stays an explicit cargo feature that only ci/vocals-overlay.sh" >&2
    echo "      builds name; see crates/astar-codec/Cargo.toml." >&2
    fail=1
  fi
done

# 3a. The overlay invariant.
#   Without the overlay, the opt-in reaches the committed stub and only the stub.
for crate in astar-codec astar-console astar-station astar-sys; do
  if ! output=$(cargo tree -p "$crate" -e normal --prefix none --features vocals 2>&1); then
    echo "FAIL: 'cargo tree -p $crate --features vocals' errored:" >&2
    echo "$output" >&2
    fail=1
    continue
  fi
  got=$(grep -E "$LINE" <<<"$output" | sort -u || true)
  case "$got" in
    "vocals v0.12.0 ("*"/crates/vocals-stub)") ;;
    *)
      echo "FAIL: $crate --features vocals, without the overlay, must resolve to the" >&2
      echo "      committed stub at crates/vocals-stub; it resolved to:" >&2
      echo "      ${got:-<no vocals package: the feature chain is broken>}" >&2
      fail=1
      ;;
  esac
done
#   No committed (or about-to-be-committed) file names the source, apart from
#   the overlay and this guard. --untracked so a new, not-yet-added file
#   counts too; ignored paths (target/, .vocals-overlay/) stay out.
named=$(git grep --untracked -l -i -e CodecAll -e greggwon || true)
named=$(grep -vxE "$OVERLAY|ci/guard-vocals.sh" <<<"$named" || true)
if [ -n "$named" ]; then
  echo "FAIL: only $OVERLAY and ci/guard-vocals.sh may name the vocals source; found it in:" >&2
  echo "$named" >&2
  fail=1
fi
if grep -niE 'CodecAll|greggwon' Cargo.lock >&2; then
  echo "FAIL: Cargo.lock names the vocals source. The overlay puts Cargo.lock back" >&2
  echo "      after its run; restore it with 'git checkout Cargo.lock'." >&2
  fail=1
fi
if awk '/^\[\[package\]\]/{n=""} /^name = "vocals"$/{n=1} n && /^source = /{print; found=1} END{exit !found}' Cargo.lock >&2; then
  echo "FAIL: Cargo.lock gives the vocals package a source; it must be the path stub." >&2
  fail=1
fi

# 3. Shipped builds never carry it.
for crate in astar-server astar-netrec; do
  if ! output=$(cargo tree -p "$crate" -e normal --prefix none --no-default-features --features release 2>&1); then
    echo "FAIL: 'cargo tree -p $crate --features release' errored:" >&2
    echo "$output" >&2
    fail=1
    continue
  fi
  if grep -qE "$LINE" <<<"$output"; then
    echo "FAIL: the $crate release feature set pulls in the vocals crate." >&2
    fail=1
  fi
done
XC=bindings/astar-station/build-xcframework.sh
if [ ! -f "$XC" ]; then
  echo "FAIL: $XC is missing." >&2
  fail=1
else
  # Every line that names the vocals feature must sit inside the
  # `if [ "${ASTAR_VOCALS:-0}" = "1" ]` branch, i.e. the overlay call.
  while IFS= read -r l; do
    case "$l" in
      *vocals-overlay.sh*"--features vocals"*) ;;
      *)
        echo "FAIL: $XC adds the vocals feature outside the overlay call: $l" >&2
        fail=1
        ;;
    esac
  done < <(grep -nE -- '--features[ =]+"?[^ ]*vocals|codec_features.*vocals' "$XC" | grep -vE '^[0-9]+:[[:space:]]*#' | sed 's/^[0-9]*://' || true)
  if ! grep -qF 'if [ "${ASTAR_VOCALS:-0}" = "1" ]; then' "$XC"; then
    echo "FAIL: $XC no longer gates vocals on ASTAR_VOCALS=1." >&2
    fail=1
  fi
  if grep -nE 'ASTAR_VOCALS:-1' "$XC" >&2; then
    echo "FAIL: ASTAR_VOCALS must default to 0 in $XC." >&2
    fail=1
  fi
fi

# 6. Pinned, never a branch.
if [ ! -f "$OVERLAY" ]; then
  echo "FAIL: $OVERLAY is missing." >&2
  fail=1
else
  if ! grep -qF "rev = \"$REV\"" "$OVERLAY"; then
    echo "FAIL: $OVERLAY must pin the vocals source with rev = \"$REV\"." >&2
    echo "      Moving the pin is a deliberate commit that updates this guard too." >&2
    fail=1
  fi
  if grep -nE '(^|[^a-z_])branch[[:space:]]*=' "$OVERLAY" >&2; then
    echo "FAIL: $OVERLAY names a branch; the vocals source is pinned by rev only." >&2
    fail=1
  fi
fi

# 4. No AMBE+2 anywhere.
hits=$(git grep --untracked -n -E 'Hr49|Hr72|ambe2hr|"hr72"|"hr"' -- crates apps bindings || true)
if [ -n "$hits" ]; then
  echo "FAIL: AMBE+2 (hr) names found; vocals is D-Star and P25 Phase 1 only:" >&2
  echo "$hits" >&2
  fail=1
fi
if [ -f "$OVERLAY" ] && grep -nE 'features[[:space:]]*=|(^|[^a-z_])hr([^a-z_]|$)' "$OVERLAY" | grep -vE '^[0-9]+:[[:space:]]*#' >&2; then
  echo "FAIL: $OVERLAY must not name features of the vocals crate, nor 'hr'." >&2
  fail=1
fi

# 5. One file uses the crate.
VB=crates/astar-codec/src/vocals_backend.rs
users=$(git grep --untracked -l 'vocals::' -- . ':!ci/guard-vocals.sh' || true)
if [ "$users" != "$VB" ]; then
  echo "FAIL: 'vocals::' must appear only in $VB; found in:" >&2
  echo "${users:-<nowhere>}" >&2
  fail=1
fi

# 7. Only the two allowed modes, only as constructor arguments.
if [ -f "$VB" ]; then
  if ! rule7_check "$VB"; then fail=1; fi
fi

# 8. The dependency keeps its default features off (text check).
if ! rule8_check crates/astar-codec/Cargo.toml; then fail=1; fi

# 2. With the overlay, the real crate resolves (network).
ran="1, 3, 3a, 4, 5, 6, 7, 8"
if [ "${ASTAR_VOCALS_GUARD_NET:-0}" = "1" ]; then
  ran="1, 2, 3, 3a, 4, 5, 6, 7, 8"
  for crate in astar-codec astar-console astar-station astar-sys; do
    if ! output=$(./ci/vocals-overlay.sh tree -p "$crate" -e normal --prefix none --features vocals -f '{p} [{f}]' 2>&1); then
      echo "FAIL: overlay 'cargo tree -p $crate --features vocals' errored:" >&2
      echo "$output" >&2
      fail=1
      continue
    fi
    got=$(grep -E "$LINE" <<<"$output" | sort -u || true)
    case "$got" in
      "vocals v"*"(https://"*"#"*) ;;
      *)
        echo "FAIL: $crate --features vocals under the overlay must resolve the pinned git source; got:" >&2
        echo "      ${got:-<no vocals package>}" >&2
        fail=1
        continue
        ;;
    esac
    case "$got" in
      *" []") ;;
      *)
        echo "FAIL: $crate: the vocals crate must build with no features of its own; got: $got" >&2
        fail=1
        ;;
    esac
  done
  if git status --porcelain Cargo.lock | grep -q .; then
    echo "FAIL: Cargo.lock differs after the overlay runs." >&2
    fail=1
  fi
fi

[ "$fail" -eq 0 ] || exit 1
echo "vocals guard: rules $ran ok (explicit feature, stub-only without the overlay, source named only by the overlay, pinned by rev, no AMBE+2, one user file, Dstar/Imbe only, default features off)."
