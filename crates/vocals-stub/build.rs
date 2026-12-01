// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Arms the stub's compile error only inside an overlay run.
//!
//! ci/vocals-overlay.sh exports `ASTAR_VOCALS_OVERLAY=1` and patches this
//! stub out. If the stub is compiled anyway with that set, the patch missed,
//! and astar-codec would go on to name an API the stub does not have; the
//! error below says so first. A plain `--features vocals` (or
//! `--all-features`) build compiles the stub as an empty library.

fn main() {
    println!("cargo::rerun-if-env-changed=ASTAR_VOCALS_OVERLAY");
    println!("cargo::rustc-check-cfg=cfg(vocals_overlay_missed)");
    if std::env::var_os("ASTAR_VOCALS_OVERLAY").is_some_and(|v| v == "1") {
        println!("cargo::rustc-cfg=vocals_overlay_missed");
    }
}
