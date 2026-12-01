// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Tells `vocals_backend` whether the real vocals crate is linked.
//!
//! The `vocals` feature always resolves to something named `vocals`: the
//! empty stub in crates/vocals-stub, or, inside a ci/vocals-overlay.sh run
//! (which exports `ASTAR_VOCALS_OVERLAY=1`), the real crate. Code that calls
//! the real crate's API is compiled only under `cfg(astar_vocals)`, which is
//! set when both hold, so `--features vocals` and `--all-features` still
//! build without the overlay.

fn main() {
    println!("cargo::rerun-if-env-changed=ASTAR_VOCALS_OVERLAY");
    println!("cargo::rerun-if-env-changed=ASTAR_VOCALS");
    println!("cargo::rustc-check-cfg=cfg(astar_vocals)");
    let feature = std::env::var_os("CARGO_FEATURE_VOCALS").is_some();
    let overlay = std::env::var_os("ASTAR_VOCALS_OVERLAY").is_some_and(|v| v == "1");
    if feature && overlay {
        println!("cargo::rustc-cfg=astar_vocals");
    } else if feature && std::env::var_os("ASTAR_VOCALS").is_some_and(|v| v == "1") {
        println!(
            "cargo::warning=astar-codec: the vocals feature is on without ci/vocals-overlay.sh, \
             so only the empty stub is linked and the vocals vocoder is unavailable. \
             Build with ASTAR_VOCALS=1 (or through ci/vocals-overlay.sh) to add it."
        );
    }
}
