#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# make-dmg.sh — build a distributable, double-clickable astar.dmg for the macOS
# menu-bar app (au-a360, milestone M1: ad-hoc / unsigned).
#
# What it does:
#   1. Checks both Swift xcframeworks are built (gitignored, regenerable —
#      build them with `just xcframework`).
#   2. Regenerates the Xcode project from project.yml (xcodegen generate).
#   3. Builds the Release macOS app (ad-hoc signed, as the app builds today) and
#      locates the produced astar.app.
#   4. Packages astar.app and a link to /Applications into a compressed
#      astar.dmg whose window is laid out, and checks the layout is really in
#      it (Tools/dmg/package.sh).
#
# The .dmg lands at build/astar.dmg. Requires full Xcode (xcodebuild) + xcodegen,
# and uv (`brew install uv`) for the installer window. Without uv, a build that
# will be signed stops at the pre-flight, and an ad-hoc one warns and makes a
# plain image.
#
# Usage:
#   Tools/make-dmg.sh
#   Tools/make-dmg.sh --check-only   # run the pre-flight checks, then stop
#
# The pre-flight refuses an xcframework built with ASTAR_VOCALS=1 (the
# experimental vocals vocoder has no licence for redistribution); see
# Tools/vocals-stamp.sh. ASTAR_SWIFT_DIR / ASTAR_SWIFT_SERIAL_DIR point the
# checks at other xcframework folders (the tests use fakes).
#
# ---------------------------------------------------------------------------
# SIGNING (astar-43eb). What comes out depends on what this machine has, and
# the script tells you which of the three you got:
#
#   ad-hoc            no Developer ID identity in the keychain. Fine for local
#                     use; another Mac reports "damaged"/"unidentified
#                     developer" and the recipient must right-click > Open (or
#                     xattr -dr com.apple.quarantine /Applications/astar.app).
#   signed            a Developer ID Application identity was found, so the app
#                     carries the hardened runtime, a secure timestamp, and the
#                     mic entitlement. Gatekeeper still refuses it elsewhere —
#                     "Unnotarized Developer ID" — because a signature alone was
#                     never enough after macOS 10.15.
#   signed+notarized  as above plus an Apple-issued ticket, stapled to the DMG
#                     so it verifies OFFLINE. This is the only output fit for
#                     public download.
#
# Nothing here is hard-coded to one developer: the identity is discovered from
# the keychain (override: ASTAR_SIGN_IDENTITY) and the notary credentials live
# in a keychain profile (override: ASTAR_NOTARY_PROFILE, default astar-notary).
# A clone with neither still builds — it just lands on "ad-hoc".
#
# One-time notary setup, using an App Store Connect API key:
#   xcrun notarytool store-credentials "astar-notary" \
#     --key <AuthKey_XXXXXXXXXX.p8> --key-id <KEY_ID> --issuer <ISSUER_ID>
#
# The WCH CH34x serial driver (UCI150) is a separate user install per onboarding —
# it is NOT bundled in the app.
# ---------------------------------------------------------------------------
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$HERE"

SCHEME="astar (macOS)"
CONFIG="Release"
DD="build/DD"
APP_NAME="astar.app"
VOL_NAME="astar"

# Which CPU the app is built for. Default: this Mac's (arm64 on Apple Silicon),
# which is the published astar.dmg. ASTAR_DMG_ARCH=x86_64 builds the Intel app
# instead (`just dmg-intel`) into build/intel/astar-intel.dmg, so it never
# overwrites the arm64 image. (Not build/astar-*.dmg: clean-builds.sh sweeps
# that pattern as older releases' DMGs.) The release asset has the same name. It needs both xcframeworks to carry an x86_64 half:
# ASTAR_MACOS_X86=1 for astar.xcframework, and the x86_64-apple-darwin rustup
# target for astarserial (which goes universal by itself when it is installed).
ARCH="${ASTAR_DMG_ARCH:-$(uname -m)}"
case "$ARCH" in
  arm64|x86_64) ;;
  *) echo "!! ASTAR_DMG_ARCH must be arm64 or x86_64 (got '$ARCH')" >&2; exit 1 ;;
esac
if [ "$ARCH" = "$(uname -m)" ]; then
  DMG_PATH="build/astar.dmg"
else
  DMG_PATH="build/intel/astar-intel.dmg"
  [ "$ARCH" = x86_64 ] || DMG_PATH="build/$ARCH/astar-$ARCH.dmg"
fi

# 1. Preflight: both xcframeworks must exist (gitignored, regenerable), and the
#    astar one must be the plain build, never an ASTAR_VOCALS=1 one.
REPO="$(cd "$HERE/../.." && pwd)"
SWIFT_DIR="${ASTAR_SWIFT_DIR:-$REPO/bindings/astar-station}"
SERIAL_DIR="${ASTAR_SWIFT_SERIAL_DIR:-$REPO/bindings/swift-serial}"
# shellcheck source=vocals-stamp.sh
source "$HERE/Tools/vocals-stamp.sh"
missing=0
[ -e "$SWIFT_DIR/astar.xcframework" ] || { echo "!! missing $SWIFT_DIR/astar.xcframework" >&2; missing=1; }
[ -e "$SERIAL_DIR/astarserial.xcframework" ] || { echo "!! missing $SERIAL_DIR/astarserial.xcframework" >&2; missing=1; }
if [ "$missing" -ne 0 ]; then
  echo "!! run \`just xcframework\` (builds BOTH) and try again." >&2
  exit 1
fi
vocals_refuse_for_dmg "$SWIFT_DIR" || exit 1
# Every macOS static library in both xcframeworks must carry the slice we are
# about to link, or the link fails late with a pile of "undefined symbol"s.
for xcf in "$SWIFT_DIR/astar.xcframework" "$SERIAL_DIR/astarserial.xcframework"; do
  while IFS= read -r lib; do
    if ! lipo -archs "$lib" 2>/dev/null | tr ' ' '\n' | grep -qx "$ARCH"; then
      echo "!! $lib has no $ARCH slice (it has: $(lipo -archs "$lib" 2>/dev/null))." >&2
      echo "   for Intel: ASTAR_MACOS_X86=1 just xcframework (or just dmg-intel, which does it)" >&2
      exit 1
    fi
  done < <(find "$xcf" -path '*macos*' -name '*.a')
done

# The Developer ID identity, if this machine has one (see step 3b). It is looked
# up here because it decides how strict the next check is.
SIGN_IDENTITY="$("$HERE/Tools/sign-identity.sh")"

# The tools that lay out the installer window. Releases up to 0.1.38-beta went
# out with a bare window because this was missing and the script only mentioned
# it in passing, so a signed image now stops here, before the long build. An
# ad-hoc one is for this Mac only and may go on without.
STYLED=1
if ! "$HERE/Tools/dmg/package.sh" --check-tools; then
  if [ -n "$SIGN_IDENTITY" ]; then
    echo "!! this image would be signed for release, so it must have its installer window." >&2
    exit 1
  fi
  STYLED=0
  echo "!! WARNING: going on with a PLAIN image: small icons, no background." >&2
fi
if [ "${1:-}" = "--check-only" ]; then
  echo ">> pre-flight ok"
  exit 0
fi

# 2. Regenerate the Xcode project from project.yml.
echo ">> xcodegen $(xcodegen --version 2>&1 | head -1) / $(xcodebuild -version 2>&1 | head -1)"
echo ">> xcodegen generate"
xcodegen generate
# xcodegen has been observed to exit 0 without producing a project on some CI
# images; fail loudly here rather than hitting an opaque xcodebuild error.
[ -d astar.xcodeproj ] || { echo "!! xcodegen produced no astar.xcodeproj" >&2; exit 1; }

# 3. Build the Release macOS app (ad-hoc signed so it runs locally).
#
# Pin ARCHS to one architecture ($ARCH, above): the xcframeworks carry an
# x86_64 half only when built for it, so an unpinned build that resolves to
# universal fails to link. The pre-flight above checked the slice is there.
"$REPO/ci/drop-app-products.sh" --before-build "$CONFIG"
echo ">> building astar (macOS) [$CONFIG, $ARCH]…"
if ! xcodebuild -project astar.xcodeproj -scheme "$SCHEME" -configuration "$CONFIG" \
      -derivedDataPath "$DD" -destination "platform=macOS,arch=$ARCH" \
      ARCHS="$ARCH" ONLY_ACTIVE_ARCH=YES \
      CODE_SIGN_IDENTITY="-" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="" \
      build >/tmp/astar-dmg-build.log 2>&1; then
  echo "!! BUILD FAILED — last lines of /tmp/astar-dmg-build.log:" >&2
  grep -iE "error:" /tmp/astar-dmg-build.log | tail -20 >&2 || tail -20 /tmp/astar-dmg-build.log >&2
  exit 1
fi
echo ">> build ok"

# Locate the produced astar.app.
APP="$DD/Build/Products/$CONFIG/$APP_NAME"
[ -d "$APP" ] || { echo "!! app not found at $APP" >&2; exit 1; }

# ---------------------------------------------------------------------------
# 3b. Developer ID signing (astar-43eb).
#
# xcodebuild above signs ad-hoc so a build from source works for anyone. If a
# "Developer ID Application" identity is on this machine we re-sign properly on
# top of that: hardened runtime (notarization refuses anything without it), a
# secure timestamp (without one the signature stops validating when the cert
# eventually expires), and the mic entitlement.
#
# The identity is DISCOVERED, never hard-coded — a contributor with their own
# Developer ID gets their own, and someone with none still gets a working
# ad-hoc DMG instead of a build failure. Override with ASTAR_SIGN_IDENTITY.
# The pre-flight above already looked it up, into SIGN_IDENTITY.
# ---------------------------------------------------------------------------
ENTITLEMENTS="astar.entitlements"
SIGNED=0

if [ -n "$SIGN_IDENTITY" ]; then
  [ -f "$ENTITLEMENTS" ] || { echo "!! missing $ENTITLEMENTS" >&2; exit 1; }
  echo ">> signing as: $SIGN_IDENTITY"
  # Inside-out: nested Mach-O first, then the bundle. (`--deep` is the lazy
  # equivalent and Apple advises against it — it cannot apply per-binary
  # entitlements and silently re-signs things you did not mean to.)
  while IFS= read -r -d '' nested; do
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$nested"
  done < <(find "$APP/Contents" -type f \( -name '*.dylib' -o -name '*.so' \) -print0)

  codesign --force --options runtime --timestamp \
    --entitlements "$ENTITLEMENTS" --sign "$SIGN_IDENTITY" "$APP"

  codesign --verify --deep --strict --verbose=2 "$APP" 2>&1 | sed 's/^/   /'
  SIGNED=1
else
  echo ">> no Developer ID Application identity found — leaving the ad-hoc signature"
  echo "   (set ASTAR_SIGN_IDENTITY, or see the M2 notes at the top of this script)"
fi

# ---------------------------------------------------------------------------
# 3b. Notarize + staple THE APP, before it is sealed into the DMG (astar-43eb).
#
#     Why the app and not just the DMG: stapling attaches the ticket to the
#     thing you staple, and nothing else. A ticket on the DMG covers the DMG;
#     the moment a user drags astar.app to /Applications the copy they run has
#     no ticket of its own, and Gatekeeper falls back to asking Apple over the
#     network. That works — until the machine is offline or Apple is
#     unreachable, and then a first launch is refused. Stapling the app here is
#     what makes the install work with the network unplugged.
#
#     The app is read-only once it is inside the DMG, so this has to happen
#     before packaging. That is why notarization runs twice: once for the app,
#     once for the finished DMG. Apple's "Customizing the notarization
#     workflow" describes this same order.
#
#     Credentials live in the keychain, never in this repo or its environment:
#       xcrun notarytool store-credentials "astar-notary" \
#         --key <AuthKey_XXX.p8> --key-id <KEY_ID> --issuer <ISSUER_ID>
#
#     The probe is a `notarytool history` round trip rather than a keychain
#     poke: `store-credentials` leaves no item `security find-generic-password`
#     can find by service or account, so guessing at its storage silently
#     skipped notarization on a correctly configured machine. `history`
#     succeeds only if the profile exists AND Apple accepts the credentials,
#     which also means an offline machine correctly declines to try.
# ---------------------------------------------------------------------------
NOTARY_PROFILE="${ASTAR_NOTARY_PROFILE:-astar-notary}"
NOTARIZED=0
APP_STAPLED=0

# stapler writes the stapled copy in a temp folder on the volume it thinks
# the file lives on, then renames it over the original. Given a path through
# a symlink (`just link-builds` makes build/ one, onto another drive) it picks
# the boot volume, the rename fails with EXDEV ("Cross-device link"), and it
# reports "the written data did not validate", Error 73. The real path keeps
# the temp file on the same drive.
real_path() {
  echo "$(cd "$(dirname "$1")" && pwd -P)/$(basename "$1")"
}

can_notarize() {
  [ "$SIGNED" = 1 ] && [ "${ASTAR_SKIP_NOTARIZE:-0}" != 1 ] &&
    xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1
}

if can_notarize; then
  echo ">> notarizing the app (profile: $NOTARY_PROFILE) — Apple's scan usually takes a few minutes…"
  APP_ZIP="$(mktemp -d)/astar.zip"
  # ditto, not `zip`: it is the only archiver that preserves the bundle's
  # symlinks and extended attributes, and notarytool rejects a mangled bundle.
  ditto -c -k --keepParent "$APP" "$APP_ZIP"
  if xcrun notarytool submit "$APP_ZIP" --keychain-profile "$NOTARY_PROFILE" --wait; then
    xcrun stapler staple "$(real_path "$APP")"
    APP_STAPLED=1
  else
    echo "!! app notarization failed — continuing; the DMG pass below will report the damage." >&2
    echo "   'xcrun notarytool log <submission-id> --keychain-profile $NOTARY_PROFILE' explains why." >&2
  fi
  rm -rf "$(dirname "$APP_ZIP")"
elif [ "$SIGNED" = 1 ]; then
  echo ">> skipping notarization (no '$NOTARY_PROFILE' keychain profile, or ASTAR_SKIP_NOTARIZE=1)"
fi

# 4. Package the DMG. package.sh lays out the window (astar on the left,
#    Applications on the right, large icons, an arrow between them) without
#    opening Finder, then opens the finished image and fails unless the layout
#    is in it. It runs before the signing and notarization below, so a bad image
#    never gets that far. The plain image is only for the ad-hoc build the
#    pre-flight warned about.
mkdir -p "$(dirname "$DMG_PATH")"
rm -f "$DMG_PATH"

if [ "$STYLED" = 1 ]; then
  echo ">> creating $DMG_PATH"
  Tools/dmg/package.sh "$APP" "$DMG_PATH"
else
  echo "!! WARNING: $DMG_PATH is a PLAIN image (no layout tools; see the pre-flight)" >&2
  STAGE="$(mktemp -d)"
  trap 'rm -rf "$STAGE"' EXIT
  echo ">> staging $APP_NAME + /Applications symlink"
  cp -R "$APP" "$STAGE/$APP_NAME"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -volname "$VOL_NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG_PATH" >/dev/null
fi

# 4b. Sign the DMG itself (astar-43eb). The disk image is a separate object from
#     the app inside it: signing the app leaves the container unsigned, and
#     Gatekeeper assesses the container first when someone opens a download.
#     An unsigned DMG fails that assessment —
#       spctl -a -t open --context context:primary-signature astar.dmg
#       -> rejected (source=no usable signature)
#     — even when the app inside is perfectly signed and notarized, which is
#     exactly the state this script used to ship. Notarizing an unsigned DMG
#     still returns "Accepted", because the notary service scans the *contents*;
#     that success is not evidence the container is distributable.
#
#     No --options runtime and no entitlements here: a DMG is a container, not
#     executable code. The hardened runtime applies to the app, and was applied
#     above.
if [ "$SIGNED" = 1 ]; then
  echo ">> signing $DMG_PATH"
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
fi

# ---------------------------------------------------------------------------
# 5. Notarize + staple (astar-43eb). Apple scans the DMG and issues a ticket;
#    stapling attaches it so Gatekeeper clears the app OFFLINE, on a machine
#    that has never seen it. Skipped unless the app was really signed AND a
#    notarytool keychain profile exists — an ad-hoc DMG cannot be notarized,
#    and a missing profile is a setup gap, not a build error.
#
#    The keychain profile and the `can_notarize` probe are set up at step 3b.
# ---------------------------------------------------------------------------
if can_notarize; then
  echo ">> notarizing the DMG (profile: $NOTARY_PROFILE) — Apple's scan usually takes a few minutes…"
  if xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait; then
    xcrun stapler staple "$(real_path "$DMG_PATH")"
    NOTARIZED=1
  else
    echo "!! notarization failed — the DMG is signed but NOT notarized." >&2
    echo "   'xcrun notarytool log <submission-id> --keychain-profile $NOTARY_PROFILE' explains why." >&2
  fi
fi

echo ""
echo ">> DONE — $DMG_PATH"
ls -lh "$DMG_PATH"
if [ "$NOTARIZED" = 1 ]; then
  # Assert, do not merely narrate. This block used to print "signed + notarized
  # + stapled" directly above spctl's own "rejected" line, because it reported
  # what the script had *attempted* rather than what Gatekeeper actually said.
  # Every claim below is now the exit status of the command that proves it.
  echo ">> verifying the artifact the way a downloader's Mac will:"
  ok=1

  # The container, as assessed when someone opens the download.
  if spctl -a -vvv -t open --context context:primary-signature "$DMG_PATH" 2>&1 |
       sed 's/^/   dmg:  /'; then :; else ok=0; fi

  # The ticket that makes an OFFLINE first launch work. `stapler validate`
  # reads the ticket off the disk image; it never asks Apple, which is the
  # whole point of checking it.
  if xcrun stapler validate "$DMG_PATH" >/dev/null 2>&1; then
    echo "   dmg:  stapled ticket present (works offline)"
  else
    echo "   dmg:  NO stapled ticket" >&2; ok=0
  fi

  if [ "$APP_STAPLED" = 1 ]; then
    echo "   app:  stapled before packaging (survives the drag to /Applications)"
  else
    echo "   app:  NOT stapled — a copied-out app needs Apple reachable on first launch" >&2
    ok=0
  fi

  if [ "$ok" = 1 ]; then
    echo ">> OK — signed, notarized and stapled. Safe to distribute."
  else
    echo "!! NOT distributable: a check above failed. Do not ship this DMG." >&2
    exit 3
  fi
elif [ "$SIGNED" = 1 ]; then
  echo ">> signed with Developer ID, NOT notarized — other Macs will still refuse it"
  echo "   ('spctl' reports: Unnotarized Developer ID). Set up the notary profile above."
else
  echo ">> NOTE: ad-hoc signed (M1). On another Mac, recipients must right-click > Open"
  echo "         (or: xattr -dr com.apple.quarantine /Applications/astar.app). See M2 notes in this script."
fi
