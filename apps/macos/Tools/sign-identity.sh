#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# sign-identity.sh — print the Developer ID identity a disk image will be signed
# with, or nothing when it will be ad-hoc. ASTAR_SIGN_IDENTITY wins over the
# keychain. make-dmg.sh and ci/release.sh both ask here, so they agree on
# whether an image is going to be signed.
set -euo pipefail

if [ -n "${ASTAR_SIGN_IDENTITY:-}" ]; then
  printf '%s\n' "$ASTAR_SIGN_IDENTITY"
  exit 0
fi
found="$(security find-identity -v -p codesigning 2>/dev/null || true)"
sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' <<<"$found" | sed -n 1p
