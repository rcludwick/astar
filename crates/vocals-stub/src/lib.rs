// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! An empty stand-in for the experimental `vocals` vocoder crate.
//!
//! The real crate is added only by `ASTAR_VOCALS=1` builds, through
//! `ci/vocals-overlay.sh`. Without the overlay, astar-codec's `vocals`
//! feature links this empty library and reports the vocoder as not linked.
#![no_std]

#[cfg(vocals_overlay_missed)]
compile_error!("vocals is added only by ASTAR_VOCALS=1 builds (ci/vocals-overlay.sh)");
