#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# build-xcframework.sh — build astar.xcframework for the AstarStation Swift
# package (Task 5.1 of iax-dedb).
#
# What it does:
#   1. Builds the astar-sys Rust *staticlib* (.a) for every available Apple
#      target. It always builds the host slice (aarch64-apple-darwin) and, if
#      rustup has them installed, also aarch64-apple-ios and the iOS-simulator
#      slice (aarch64-apple-ios-sim). Missing cross-targets are skipped with a
#      warning — the script degrades gracefully to a host-only xcframework.
#   2. Bundles each static lib + the committed C header
#      (crates/astar-sys/include/astar.h) into a single
#      astar.xcframework via `xcodebuild -create-xcframework`.
#
# The produced .xcframework is a GENERATED artifact — it is gitignored and this
# script regenerates it. SwiftPM's binaryTarget consumes it (see Package.swift).
#
# Requirements: a full Xcode (`xcodebuild`) + `rustup`. If you only have the
# Command Line Tools (no `xcodebuild`), you cannot create an xcframework; use
# the plain `swift build` path instead (it links target/<profile>/libastar_sys.a
# directly — see README.md).
#
# Usage:
#   bindings/astar-station/build-xcframework.sh            # debug
#   PROFILE=release bindings/astar-station/build-xcframework.sh
#   bindings/astar-station/build-xcframework.sh --check-ios-features <list>
#                                    # validate an iPhone feature list, build nothing
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
PROFILE="${PROFILE:-debug}"
OUT_XCFRAMEWORK="$HERE/astar.xcframework"
HEADER="$REPO/crates/astar-sys/include/astar.h"
LIB_NAME="libastar_sys.a"

# The iPhone slices' astar-sys features (see build_slice for why they differ
# from the Mac's). ASTAR_SYS_FEATURES_IOS replaces the list, but only with
# plain names from astar-sys's own [features] table: no `crate/feature` form,
# so a transmit-capable or server-only feature of another crate (astar-station's
# picture sending, astar-server's MP3 stream) can never be switched on here.
IOS_FEATURES="${ASTAR_SYS_FEATURES_IOS:-m17,echolink,sstv,p25}"

# ASTAR_P25_SOFT_IMBE=0 leaves P25, and with it the GPL IMBE vocoder, out of
# the phone slices as well (CLAUDE.md): drop `p25` from the list.
drop_p25_if_off() {
  if [ "${ASTAR_P25_SOFT_IMBE:-1}" = "0" ]; then
    printf '%s' "$1" | tr ',' '\n' | grep -vx p25 | paste -sd, - || true
  else
    printf '%s' "$1"
  fi
}

validate_ios_features() {
  local list="$1" allowed f
  allowed="$(sed -n '/^\[features\]/,/^\[/p' "$REPO/crates/astar-sys/Cargo.toml" |
    sed -n 's/^\([a-z0-9-]*\)[[:space:]]*=.*/\1/p' | grep -vx default)"
  for f in $(printf '%s' "$list" | tr ',' ' '); do
    if ! grep -qx -- "$f" <<<"$allowed"; then
      echo "error: ASTAR_SYS_FEATURES_IOS names '$f', which is not one of astar-sys's own" >&2
      echo "       features ($(printf '%s' "$allowed" | tr '\n' ' ' | sed 's/ $//'))." >&2
      return 1
    fi
  done
}

if [ "${1:-}" = "--check-ios-features" ]; then
  validate_ios_features "${2:-}" || exit 1
  drop_p25_if_off "${2:-}"; echo   # the list the phone slices would get
  exit 0
fi
validate_ios_features "$IOS_FEATURES"
IOS_FEATURES="$(drop_p25_if_off "$IOS_FEATURES")"

# Honor the rustup-shim workaround from MEMORY.md: prepend the real toolchain bin.
TOOLCHAIN_BIN="/Users/rob/.rustup/toolchains/stable-aarch64-apple-darwin/bin"
if [ -d "$TOOLCHAIN_BIN" ]; then
  export PATH="$TOOLCHAIN_BIN:$PATH"
fi

command -v xcodebuild >/dev/null 2>&1 || {
  echo "error: xcodebuild not found. A full Xcode is required to create an" >&2
  echo "       xcframework (the Command Line Tools alone are not enough)." >&2
  echo "       Install Xcode and run: sudo xcode-select -s /Applications/Xcode.app" >&2
  echo "       Or use the plain 'swift build' path documented in README.md." >&2
  exit 1
}
command -v rustup >/dev/null 2>&1 || { echo "error: rustup not found" >&2; exit 1; }

cargo_profile_flag=""
profile_dir="debug"
if [ "$PROFILE" = "release" ]; then
  cargo_profile_flag="--release"
  profile_dir="release"
fi

# Apple targets to attempt. The host slice is mandatory; the rest are optional
# and skipped if the rustup target isn't installed.
HOST_TARGET="aarch64-apple-darwin"
OPTIONAL_TARGETS=("aarch64-apple-ios" "aarch64-apple-ios-sim")

installed_targets="$(rustup target list --installed)"

is_installed() { grep -qx "$1" <<<"$installed_targets"; }

build_slice() {
  local target="$1"
  # Progress goes to stderr; ONLY the library path is written to stdout, because
  # the caller captures it via `LIB="$(build_slice ...)"`. (cargo already logs to
  # stderr.) Mixing the progress line into stdout corrupts the captured path and
  # makes `xcodebuild -create-xcframework` reject it as "not a valid library".
  echo ">> building $LIB_NAME for $target ($PROFILE)" >&2
  # Pin the macOS host slice's deployment target to the Package.swift platform
  # floor (.macOS(.v12)) so the object file isn't tagged "built for newer macOS
  # version" when linked into an app deploying to macOS 12/13.
  local dep_env=()
  if [ "$target" = "$HOST_TARGET" ] || [ "$target" = "x86_64-apple-darwin" ]; then
    dep_env=(MACOSX_DEPLOYMENT_TARGET=12.0)
  fi
  # ASTAR_CODEC2 selects whether the Codec 2 REFERENCE is linked in for M17
  # (astar-8c4d). M17's default codec is astar's own (crates/astar-codec2,
  # AGPL), which every build has; the reference is the alternative a user
  # picks in Settings → Vocoders. Default `static` links it in, so that
  # choice works on a Mac with no Homebrew libcodec2. The reference opener
  # still tries a system library first and only falls back to the linked
  # one, so a user who does have the C library keeps it.
  #
  # LICENSING: the `codec2` crate is LGPL-2.1-only AND MIT, so this feature is
  # never a default anywhere in the workspace; turning it on here is a
  # deliberate act for the shipped app, and it is what the Codec 2 notices and
  # written offer in LICENSE-EXCEPTIONS.md cover. Set ASTAR_CODEC2=runtime to
  # build without any LGPL code linked in (an App Store build must): M17 then
  # runs on astar's own codec, and the reference needs a system libcodec2.
  local codec_features=()
  if [ "${ASTAR_CODEC2:-static}" = "static" ]; then
    codec_features=(--features codec2-static)
  fi
  # The iPhone slices (device and simulator) leave out what cannot link on iOS.
  # dstar, ysf, nxdn and dmr each pull astar-codec's `ambe-hw`, the ThumbDV
  # dongle driver, and with it the `serialport` crate, whose port enumeration
  # calls IOKit. iOS has no IOKit, so the app fails to link on
  # `_IOIteratorNext` and nine more IOKit symbols. dstar-soft-ambe goes too: it
  # turns on `ambe-hw` and reaches no network without `dstar`. So a phone slice
  # takes IOS_FEATURES (above) in place of astar-sys's defaults, and the two
  # switches below for D-Star's software vocoder and P25 do not apply to it
  # (P25 is a name in IOS_FEATURES). Codec 2 and picture sending keep their
  # own switches. The slices record the list in ios-engine-features.txt.
  local phone=0
  if [ "$target" != "$HOST_TARGET" ] && [ "$target" != "x86_64-apple-darwin" ]; then
    phone=1
    codec_features=(--no-default-features --features "$IOS_FEATURES")
    if [ "${ASTAR_CODEC2:-static}" = "static" ]; then
      codec_features+=(--features codec2-static)
    fi
  fi
  # The software D-Star vocoder (astar-dstar-perens; Bruce Perens' AMBE
  # 3600x2400, LGPL-3.0-or-later, LICENSE-EXCEPTIONS.md section 9). Built in by
  # default — Rob, 2026-11-01: every shipped app carries it, and the operator
  # picks dongle or software (or, in an ASTAR_VOCALS=1 build only, the
  # experimental vocals vocoder) for D-Star in Settings → Vocoders (the dongle
  # stays the default choice). LICENSING: like Codec 2 above, this links LGPL
  # code statically, which the notices and written offer in
  # LICENSE-EXCEPTIONS.md cover. ASTAR_DSTAR_SOFT_AMBE=0 builds without it;
  # Settings → Vocoders then shows Software greyed out.
  if [ "$phone" = 0 ] && [ "${ASTAR_DSTAR_SOFT_AMBE:-1}" = "1" ]; then
    codec_features+=(--features dstar-soft-ambe)
  fi
  # P25 Phase 1 receive with the software IMBE vocoder (vendor/imbe-vocoder,
  # GPL-3.0-or-later, LICENSE-EXCEPTIONS.md section 15). Built in by default;
  # ASTAR_P25_SOFT_IMBE=0 leaves both the network and the codec out, and the
  # app then lists P25 rows without offering to dial them. Rob decided on
  # 2026-11-21 to ship it in the iPhone App Store build too, accepting the
  # risk recorded in LICENSE-EXCEPTIONS.md section 15.
  if [ "$phone" = 0 ] && [ "${ASTAR_P25_SOFT_IMBE:-1}" = "1" ]; then
    codec_features+=(--features p25)
  fi
  # Sending SSTV pictures (astar-station's `sstv-tx`), which keys a
  # transmitter. Built in by default, and off until Settings → SSTV →
  # Advanced → Show Send Picture is on. Every slice gets it, iOS included,
  # though there is no control for it there yet. ASTAR_SSTV_TX=0 leaves it
  # out, and the app then hides Advanced. This is the only shipped build that
  # carries it, and ci/guard-sstv.sh checks these three lines word for word.
  if [ "${ASTAR_SSTV_TX:-1}" = "1" ]; then
    codec_features+=(--features sstv-tx)
  fi
  # EXPERIMENTAL, NOT SHIPPED: ASTAR_VOCALS=1 builds the vocals vocoder in
  # (Gregg Wonderly's, no licence for redistribution), through
  # ci/vocals-overlay.sh, which swaps the committed stub crate for the real
  # one for this one cargo run. Default 0. A library built this way is
  # stamped VOCALS_BUILD=1 below and make-dmg.sh refuses it.
  if [ "${ASTAR_VOCALS:-0}" = "1" ]; then
    ( cd "$REPO" && env "${dep_env[@]}" ci/vocals-overlay.sh build -p astar-sys --target "$target" $cargo_profile_flag "${codec_features[@]}" --features vocals )
  else
    ( cd "$REPO" && env "${dep_env[@]}" cargo build -p astar-sys --target "$target" $cargo_profile_flag "${codec_features[@]}" )
  fi
  echo "$REPO/target/$target/$profile_dir/$LIB_NAME"
}

if [ ! -f "$HEADER" ]; then
  echo "error: header not found at $HEADER" >&2
  exit 1
fi

# Stage a headers dir holding the committed C header *and* a module map, so each
# xcframework slice ships an importable Clang module (SwiftPM's binaryTarget
# treats Headers/<dir>/module.modulemap as the module definition). The module is
# named `CAstarStation` — the SAME name as the path-A systemLibrary target — so
# the Swift wrapper's `import CAstarStation` is identical whether it links the
# raw .a or the xcframework.
#
# The header + module map go in a subdirectory NAMED FOR THE MODULE, not at the
# top of Headers/. Xcode copies each consumed xcframework's headers into the
# shared Products/<Config>/include/ dir; two frameworks that both put a bare
# `module.modulemap` there collide with "Multiple commands produce
# .../include/module.modulemap" in any app that links both this and
# astarserial.xcframework (the macOS app does). Keep the nesting.
STAGE_ROOT="$(mktemp -d)"
UNIVERSAL_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_ROOT" "$UNIVERSAL_DIR"' EXIT
STAGE_HEADERS="$STAGE_ROOT/CAstarStation"
mkdir -p "$STAGE_HEADERS"
cp "$HEADER" "$STAGE_HEADERS/astar.h"
cat >"$STAGE_HEADERS/module.modulemap" <<'EOF'
module CAstarStation {
    umbrella header "astar.h"
    export *
}
EOF

LIB_ARGS=()

# Host slice (mandatory).
if ! is_installed "$HOST_TARGET"; then
  echo "error: host target $HOST_TARGET not installed; run: rustup target add $HOST_TARGET" >&2
  exit 1
fi
HOST_LIB="$(build_slice "$HOST_TARGET")"

# Intel (opt-in). ASTAR_MACOS_X86=1 also builds x86_64-apple-darwin and lipos
# it into the macOS slice, which then carries arm64 + x86_64. That is what
# `just dmg-intel` needs. It is off by default because it doubles the Rust
# build for every everyday `just xcframework`. (The serial xcframework is small
# enough that it always goes universal when the target is installed.)
MACOS_LIB="$HOST_LIB"
if [ "${ASTAR_MACOS_X86:-0}" = "1" ]; then
  X86_TARGET="x86_64-apple-darwin"
  if ! is_installed "$X86_TARGET"; then
    echo "error: ASTAR_MACOS_X86=1 but $X86_TARGET is not installed; run: rustup target add $X86_TARGET" >&2
    exit 1
  fi
  X86_LIB="$(build_slice "$X86_TARGET")"
  MACOS_LIB="$UNIVERSAL_DIR/$LIB_NAME"
  lipo -create "$HOST_LIB" "$X86_LIB" -output "$MACOS_LIB"
  echo ">> universal macOS slice (arm64 + x86_64)" >&2
fi
LIB_ARGS+=(-library "$MACOS_LIB" -headers "$STAGE_ROOT")

# Optional cross slices.
for t in "${OPTIONAL_TARGETS[@]}"; do
  if is_installed "$t"; then
    L="$(build_slice "$t")"
    LIB_ARGS+=(-library "$L" -headers "$STAGE_ROOT")
  else
    echo ">> skipping $t (not installed; \`rustup target add $t\` to include it)"
  fi
done

echo ">> assembling $OUT_XCFRAMEWORK"
rm -rf "$OUT_XCFRAMEWORK"
xcodebuild -create-xcframework "${LIB_ARGS[@]}" -output "$OUT_XCFRAMEWORK"

# The build stamp: 1 for an ASTAR_VOCALS=1 build, 0 for the plain one. Beside
# (not inside) the xcframework, which is deleted and recreated above.
if [ "${ASTAR_VOCALS:-0}" = "1" ]; then echo 1 >"$HERE/VOCALS_BUILD"; else echo 0 >"$HERE/VOCALS_BUILD"; fi

# Record what the iPhone slices were built with, beside them.
ios_stamp="$IOS_FEATURES"
if [ "${ASTAR_CODEC2:-static}" = "static" ]; then ios_stamp="$ios_stamp,codec2-static"; fi
printf '%s\n' "$ios_stamp" >"$OUT_XCFRAMEWORK/ios-engine-features.txt"

echo "built: $OUT_XCFRAMEWORK (VOCALS_BUILD=$(cat "$HERE/VOCALS_BUILD"))"
echo
echo "NOTE: the xcframework bundles the astar-sys static lib + header +"
echo "module map (module CAstarStation) per slice. When you link it into an app you"
echo "must also add the Core Audio frameworks the cpal backend pulls in (macOS"
echo "and iOS — no IOKit, since serial PTT is not part of this library):"
echo "  -framework CoreFoundation -framework CoreAudio -framework AudioUnit \\"
echo "  -framework AudioToolbox"
echo "The AstarStation SwiftPM target declares these via linkerSettings already."

# Force the next macOS app build to relink + re-embed the framework. An
# incremental xcodebuild does not reliably notice that the gitignored
# xcframework binary was swapped underneath it, which can leave the app linked
# against a STALE core (the astar-ec79 parrot-TX bug). Removing the built
# products forces a fresh link/embed; compiled intermediates in
# apps/macos/build/DD are reused, so this is cheap.
rm -rf "$REPO/apps/macos/build/DD/Build/Products"
