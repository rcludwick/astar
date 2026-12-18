// touchgate — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-or-later

//! touchgate: passkey sign-in, extracted from astar-server.

//!
//! Nothing here reaches a log line, an error, the audit or the store with a
//! secret in it: cookies, invite tokens, ceremony ids, TOTP secrets and
//! codes stay inside the crate and the one response whose purpose is to
//! hand one over.

pub mod aaguid;
pub mod admin;
pub mod ceremony;
pub mod flows;
pub mod http;
pub mod limits;
pub mod manage;
pub mod pages;
pub mod require;
pub mod routes;
pub mod service;
pub mod session;
pub mod settings;
#[cfg(feature = "soft-authenticator")]
pub mod soft_authenticator;
pub mod store;
pub mod totp;
pub mod webauthn;

#[cfg(test)]
mod tests_capped;
#[cfg(test)]
mod tests_e2e;
#[cfg(test)]
mod tests_manage;
#[cfg(test)]
mod tests_mount;
#[cfg(test)]
mod tests_plain_http;
#[cfg(test)]
mod tests_proxy;
#[cfg(test)]
mod tests_secrets;
#[cfg(test)]
mod tests_totp;

pub use http::{Client, Listener, Req, Response, client_key_of, normalize_host};
pub use service::{AuthService, Clock, Principal, Refusal, SessionUser, remove_user};
pub use settings::{
    Bootstrap, CookieNames, Mounts, NameField, ProxyHeader, RoleLabel, Roles, Settings,
    SettingsError, Wording,
};

/// Answer a sign-in request — an API route under `settings.mounts.api` or a
/// page under `settings.mounts.pages` — or `None` when the path is neither,
/// for the caller to gate and route.
#[must_use]
pub fn handle(svc: &AuthService, req: &Req<'_>) -> Option<Response> {
    pages::handle(svc, req).or_else(|| routes::handle(svc, req))
}

/// A 200 JSON answer that no cache keeps.
#[must_use]
pub fn ok_json(v: &serde_json::Value) -> Response {
    Response::json(200, v).with_header("Cache-Control", "no-store")
}

/// A refusal as `{"error": <code>, "message": <sentence>}`.
#[must_use]
pub fn refusal_response(r: &Refusal) -> Response {
    Response::json(
        r.status,
        &serde_json::json!({ "error": r.code, "message": r.message }),
    )
    .with_header("Cache-Control", "no-store")
}
