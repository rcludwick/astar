// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Live diagnostic: sign in to the REAL `AllStarLink` services with your
//! account and report whether a token came back, by which path. HTTPS only:
//! it never dials a node and never transmits. Examples may read env (the
//! library itself never does):
//!
//! ```text
//! ASL_USER=<callsign> ASL_PASS=<portal password> \
//!   cargo run -p astar-asl3 --example live_mint
//! ```
//!
//! Optional:
//!
//! * `ASL_AUTH` — which sign-in, the same four modes as the engine's
//!   `PortalAuth` and `astar-server`'s `[portal] auth`: `wt-first` (the
//!   default), `appauth-first`, `appauth-only`, `wt-only`. Spelled `wt` /
//!   `appauth` for short, meaning `wt-only` / `appauth-only`.
//! * `ASL_CLIENT_ID` — the `AppAuth` client id (a UUID). Unset, a fresh one is
//!   generated and printed once; pass it back on later runs, since
//!   `AllStarLink` rate-limits per client id (one request a second, three
//!   live tokens per account).
//! * `ASL_NODE` — a node the account owns; used only by the Web Transceiver
//!   legacy scrape, which runs when the documented API is unreachable.
//!
//! Prints which path minted and the token's SHAPE only (its length, and
//! whether it carries the `/CALLSIGN` suffix of an `AppAuth` caller name),
//! never the token or the password. An `AppAuth` token minted here is
//! single-use and never used; it expires after 24 hours.

use astar_asl3::PortalAuth;

fn env(k: &str) -> Option<String> {
    std::env::var(k)
        .ok()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
}

fn need(k: &str) -> String {
    env(k).unwrap_or_else(|| {
        eprintln!("set {k}");
        std::process::exit(2);
    })
}

fn main() {
    let mode = match env("ASL_AUTH").as_deref() {
        None => PortalAuth::WtFirst,
        Some("wt") => PortalAuth::WtOnly,
        Some("appauth") => PortalAuth::AppAuthOnly,
        Some(s) => s.parse().unwrap_or_else(|e| {
            eprintln!("ASL_AUTH: {e}");
            std::process::exit(2);
        }),
    };
    let client_id = match env("ASL_CLIENT_ID") {
        Some(id) if astar_asl3::is_client_id(&id) => id,
        Some(_) => {
            eprintln!("ASL_CLIENT_ID is not a UUID");
            std::process::exit(2);
        }
        None => {
            let id = astar_asl3::new_client_id();
            eprintln!("generated client id {id} (set ASL_CLIENT_ID={id} to reuse it)");
            id
        }
    };
    let creds = astar_asl3::PortalCredentials {
        user: need("ASL_USER"),
        password: need("ASL_PASS"),
        node: env("ASL_NODE").unwrap_or_default(),
    };
    let callsign = creds.user.to_ascii_uppercase();
    eprintln!("signing in as {callsign}, method {mode}");
    match astar_asl3::mint_caller_name(&creds, &client_id, mode) {
        Ok(name) => {
            let suffix = format!("/{callsign}");
            let appauth = name.ends_with(&suffix);
            let token_len = if appauth {
                name.len() - suffix.len()
            } else {
                name.len()
            };
            println!(
                "ok: {} token, {token_len} characters{}",
                if appauth {
                    "AppAuth"
                } else {
                    "Web Transceiver"
                },
                if appauth {
                    format!(", caller name ends in {suffix}")
                } else {
                    String::new()
                }
            );
        }
        Err(e) => {
            eprintln!("sign-in failed: {e}");
            std::process::exit(1);
        }
    }
}
