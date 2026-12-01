#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# publish-intel.sh <version> — attach the Intel Mac DMG to a release that
# `just publish` has already created on the public repo.
#
# The arm64 astar.dmg is the release's main asset and `just publish` creates
# the release with it. The Intel build is a second asset, astar-intel.dmg,
# built by `just dmg-intel` into apps/macos/build/intel/astar-intel.dmg. Before
# uploading, this checks the same things publish.sh checks for astar.dmg, plus
# two of its own:
#
#   1. Gatekeeper accepts the disk image (signed + notarized Developer ID).
#   2. A notarization ticket is stapled to it, so it opens offline.
#   3. The app inside is x86_64, and its version is <version>.
#   4. The release exists and does not already carry astar-intel.dmg
#      (it never overwrites; delete the asset on GitHub first to replace it).
#
# Publishing is Rob's call: this runs only when he runs it.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
cd "$ROOT"

PUBLIC_REPO="rcludwick/astar"
DMG_PATH="apps/macos/build/intel/astar-intel.dmg"
ASSET="astar-intel.dmg"

die() {
  echo "FAIL: $*" >&2
  exit 1
}

VERSION="${1:-}"
[ -n "$VERSION" ] || die "usage: ci/publish-intel.sh <version>   (e.g. 0.1.26-beta)"
TAG="v$VERSION"

[ -f "$DMG_PATH" ] || die "no $DMG_PATH. Build it with \`just dmg-intel\`."

echo ">> verifying $DMG_PATH the way a downloader's Mac will"
spctl --assess --type open --context context:primary-signature -v "$DMG_PATH" 2>&1 | sed 's/^/   /' ||
  die "Gatekeeper rejects $DMG_PATH. Rebuild with \`just dmg-intel\` on a machine with the Developer ID identity and the notary profile."
xcrun stapler validate "$DMG_PATH" >/dev/null 2>&1 ||
  die "$DMG_PATH has no stapled ticket."
echo "   stapled ticket present"

MNT="$(mktemp -d)"
cleanup() { hdiutil detach "$MNT" -quiet >/dev/null 2>&1 || true; rmdir "$MNT" 2>/dev/null || true; }
trap cleanup EXIT
hdiutil attach "$DMG_PATH" -nobrowse -readonly -mountpoint "$MNT" -quiet
APP="$MNT/astar.app"
[ -d "$APP" ] || die "no astar.app inside $DMG_PATH"
archs="$(lipo -archs "$APP/Contents/MacOS/astar")"
[ "$archs" = x86_64 ] || die "the app inside $DMG_PATH is '$archs', not x86_64"
app_version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
[ "$app_version" = "$VERSION" ] || die "the app inside $DMG_PATH is version $app_version, not $VERSION"
echo "   app: x86_64, version $app_version"
cleanup
trap - EXIT

assets="$(gh release view "$TAG" -R "$PUBLIC_REPO" --json assets -q '.assets[].name')" ||
  die "no release $TAG on $PUBLIC_REPO. Run \`just publish $VERSION\` first."
if printf '%s\n' "$assets" | grep -qx "$ASSET"; then
  die "$TAG already has $ASSET. Delete it on GitHub first if you mean to replace it."
fi

STAGE="$(mktemp -d)"
cp "$DMG_PATH" "$STAGE/$ASSET"
echo ">> uploading $ASSET to $PUBLIC_REPO $TAG"
gh release upload "$TAG" -R "$PUBLIC_REPO" "$STAGE/$ASSET#astar.dmg for Intel Macs (x86_64)"
rm -rf "$STAGE"

gh release view "$TAG" -R "$PUBLIC_REPO" --json assets -q '.assets[].name' | grep -qx "$ASSET" ||
  die "GitHub does not list $ASSET on $TAG after the upload."
echo ">> OK — $TAG carries $ASSET"
