// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! `AllStarLink` (ASL3) service layer (iax-53da).
//!
//! Pure services for ASL3 consumers: mint a Web Transceiver token from the
//! `AllStarLink` portal ([`mint_wt_token`]), fall back to an ASL002 `AppAuth`
//! token when that fails ([`mint_caller_name`]), and resolve a node number to its
//! IAX2 address via the DNS node directory ([`resolve_node`]).
//!
//! Design contract: **config in, values out**. This crate never reads
//! environment variables or files (except the system resolver config), and
//! never logs credentials. Callers (the inspect harness, astar) own their
//! configuration story.

mod appauth;
mod dns;
mod error;
mod mint;
mod resolve;

/// The one HTTP client shape this crate uses: 15 s for the whole request, and
/// a 4xx/5xx handed back as a response, because the API explains itself in the
/// body. `max_redirects` of `Some(0)` returns a 3xx itself, unfollowed.
fn http_agent(max_redirects: Option<u32>) -> ureq::Agent {
    let mut config = ureq::Agent::config_builder()
        .timeout_global(Some(std::time::Duration::from_secs(15)))
        .http_status_as_error(false);
    if let Some(n) = max_redirects {
        config = config.max_redirects(n);
    }
    config.build().into()
}

pub use appauth::{
    APPAUTH_API, PortalAuth, is_client_id, mint_app_token, mint_app_token_at, mint_caller_name,
    mint_caller_name_at, new_client_id,
};
pub use error::Asl3Error;
pub use mint::{
    DEFAULT_PORTAL, PortalCredentials, mint_wt_token, mint_wt_token_at, mint_wt_token_legacy_at,
};
pub use resolve::{resolve_addr, resolve_node};
