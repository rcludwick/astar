// touchgate — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-or-later

//! The API routes under `settings.mounts.api`, socket-independent: every
//! listener calls [`handle`]. (astar mounts them at `/auth`.)
//!
//! Every POST here carries JSON and passes the Origin rule
//! ([`check_post`]): `Content-Type: application/json` from every caller,
//! and an `Origin`, when present, matching `Host`.

use serde::Deserialize;
use serde_json::{Value, json};

use crate::admin::{CliTarget, resolve};
use crate::flows::{body, default_lifetime, invite_record, valid_name};
use crate::http::{Listener, Req, Response};
use crate::service::{AuthService, Principal, Refusal};
use crate::session;
use crate::store::{self, AuditEntry};
use crate::{ok_json, refusal_response};

/// Answer a request under the API's mount, or `None` when `req.path` is
/// not under it.
///
/// Every handler below sees the path with the mount taken off
/// (`/passkey/begin`, `/invites/<id>`, …).
#[must_use]
pub fn handle(svc: &AuthService, req: &Req<'_>) -> Option<Response> {
    let rest = req
        .path
        .strip_prefix(svc.settings.mounts.api.as_str())
        .filter(|r| r.starts_with('/'))?;
    if (req.method == "POST" || req.method == "DELETE")
        && let Err(r) = check_post(req)
    {
        return Some(refusal_response(&r));
    }
    let mut inner = *req;
    inner.path = rest;
    if svc.settings.totp_over_plain_http
        && over_plain_http(svc, &inner)
        && !plain_http_allowed(&svc.settings, inner.method, inner.path)
    {
        return Some(refusal_response(&Refusal::new(
            403,
            "https_required",
            "That needs HTTPS; over plain HTTP only authenticator-app codes work here.",
        )));
    }
    let out = route(svc, &inner);
    Some(out.unwrap_or_else(|r| refusal_response(&r)))
}

fn route(svc: &AuthService, req: &Req<'_>) -> Result<Response, Refusal> {
    match (req.method, req.path) {
        ("GET", "/status") => Ok(status(svc, req)),
        ("GET", "/me") => me(svc, req),
        ("POST", "/signout") => signout(svc, req),
        _ => crate::flows::route(svc, req),
    }
}

/// The Origin rule for API writes.
///
/// # Errors
/// 415 without JSON; 403 for an `Origin` that does not match `Host`.
pub fn check_post(req: &Req<'_>) -> Result<(), Refusal> {
    let json = req.content_type.is_some_and(|ct| {
        ct.split(';')
            .next()
            .unwrap_or("")
            .trim()
            .eq_ignore_ascii_case("application/json")
    });
    if !json {
        return Err(Refusal::new(
            415,
            "json_required",
            format!(
                "{} {} requires Content-Type: application/json",
                req.method, req.path
            ),
        ));
    }
    if let Some(origin) = req.origin {
        let authority = origin
            .split_once("://")
            .map(|(_, rest)| rest.split('/').next().unwrap_or(""));
        let same = authority.is_some_and(|a| {
            !a.is_empty() && req.host.is_some_and(|h| a.eq_ignore_ascii_case(h.trim()))
        });
        if !same {
            return Err(Refusal::new(
                403,
                "cross_origin",
                "cross-origin requests are not accepted",
            ));
        }
    }
    Ok(())
}

/// Whether `req` is a `localhost` page from this machine: `Host` names
/// `localhost` *and* the peer is loopback with no forwarding header. The
/// `Host` alone is the client's to choose, so it proves nothing.
#[must_use]
pub fn from_localhost(req: &Req<'_>) -> bool {
    req.hostname() == "localhost"
        && crate::http::is_loopback_peer(req.peer, req.has_forwarding_header())
}

/// Whether `req` is plain HTTP from across a network: the public listener,
/// no TLS (directly or through a trusted proxy), and not [`from_localhost`].
#[must_use]
pub fn over_plain_http(svc: &AuthService, req: &Req<'_>) -> bool {
    req.listener == Listener::Public && !svc.client(req).tls && !from_localhost(req)
}

/// Whether an API route (`path_below_api`, the path with the API's mount
/// taken off) answers over plain HTTP on the public listener: only with
/// [`crate::Settings::totp_over_plain_http`] on, and then only what a mesh
/// user needs to sign in with an app code, confirm it's them with one, get
/// one from an invitation, add a replacement one, and see their own sign-in
/// methods (removing one stays HTTPS-only). Every passkey, key and
/// management route stays HTTPS-only.
#[must_use]
pub fn plain_http_allowed(s: &crate::Settings, method: &str, path_below_api: &str) -> bool {
    s.totp_over_plain_http
        && matches!(
            (method, path_below_api),
            ("GET", "/status" | "/me" | "/credentials")
                | (
                    "POST",
                    "/signout"
                        | "/totp"
                        | "/stepup/totp"
                        | "/invite/info"
                        | "/invite/totp/begin"
                        | "/invite/totp/finish"
                        | "/credentials/totp/begin"
                        | "/credentials/totp/finish"
                )
        )
}

/// Whether a ceremony may start on this request: the store is usable, and
/// the page is HTTPS (directly or through a trusted proxy), or `localhost`
/// from a loopback peer ([`from_localhost`]), or loopback on the local listener, or (with
/// [`crate::Settings::totp_over_plain_http`]) plain HTTP on an app-code
/// route ([`plain_http_allowed`]; `req.path` is below the API's mount).
///
/// # Errors
/// Why sign-in is not possible here.
pub fn check_signin_possible(svc: &AuthService, req: &Req<'_>) -> Result<(), Refusal> {
    if let Some(_why) = svc.disabled() {
        return Err(Refusal::new(
            503,
            "signin_disabled",
            format!(
                "Sign-in is disabled on {}; the admin page on {} itself says why.",
                svc.settings.this_place(),
                svc.settings.the("machine")
            ),
        ));
    }
    let local = from_localhost(req);
    match req.listener {
        Listener::Public
            if !svc.client(req).tls
                && !local
                && !plain_http_allowed(&svc.settings, req.method, req.path) =>
        {
            Err(Refusal::new(
                403,
                "https_required",
                "Sign-in needs HTTPS; the certificate is still being issued.",
            ))
        }
        Listener::Local
            if !(crate::http::host_is_loopback(req.host)
                && crate::http::is_loopback_peer(req.peer, req.has_forwarding_header())) =>
        {
            Err(Refusal::new(
                403,
                "loopback_required",
                format!(
                    "On the {}, sign in from localhost (an ssh tunnel), or use the public page.",
                    svc.settings
                        .wording
                        .local_listener
                        .as_deref()
                        .unwrap_or("local port")
                ),
            ))
        }
        _ => Ok(()),
    }
}

/// What the sign-in page needs before anyone is signed in.
fn status(svc: &AuthService, req: &Req<'_>) -> Response {
    let (admins, users) = svc.read(|d| (d.admin_count(&svc.settings.roles.admin), d.users.len()));
    let possible = check_signin_possible(svc, req);
    let mut v = json!({
        "signin": possible.is_ok(),
        "admin_exists": admins > 0,
        "users": users > 0,
        "host": req.hostname(),
        "realm": svc.settings.realm_label,
    });
    // Over plain HTTP with app codes allowed: the page offers codes only.
    if svc.settings.totp_over_plain_http && over_plain_http(svc, req) {
        v["plain_http"] = Value::Bool(true);
    }
    if let Err(r) = possible {
        v["reason"] = Value::String(r.code.to_string());
        v["message"] = Value::String(r.message);
    }
    // The local peer (the console) may read why sign-in is off; nobody
    // else learns more than that it is.
    if let (Some(why), Some(Principal::LocalPeer)) = (svc.disabled(), svc.principal(req)) {
        v["disabled_reason"] = Value::String(why);
    }
    ok_json(&v)
}

/// The signed-in user, or 401.
fn me(svc: &AuthService, req: &Req<'_>) -> Result<Response, Refusal> {
    let Some(p) = svc.principal(req) else {
        return Err(Refusal::new(401, "signin_required", "Not signed in."));
    };
    let now = svc.now();
    let window = svc.settings.step_up_secs;
    let mut v = match &p {
        Principal::LocalPeer => json!({
            "console": true,
            "name": "console",
            "role": svc.settings.roles.admin,
            "admin": true,
            "capped": false,
            "stepped_up": true,
            "signin_disabled": svc.disabled(),
        }),
        Principal::User(u) => {
            let host = req.hostname();
            let rp = crate::webauthn::rp_id_for(svc.settings.rp_id.as_deref(), &host);
            let (display, failed, kinds, here, elsewhere) = svc.read(|d| {
                let user = d.user(u.user_id);
                let creds: Vec<_> = d.credentials_of(u.user_id).collect();
                let here = creds.iter().any(|c| c.kind.rp_id() == Some(rp.as_str()));
                let mut elsewhere: Vec<String> = creds
                    .iter()
                    .filter_map(|c| c.kind.rp_id())
                    .filter(|r| *r != rp)
                    .map(str::to_string)
                    .collect();
                elsewhere.sort();
                elsewhere.dedup();
                let kinds: Vec<&'static str> = creds.iter().map(|c| c.kind.name()).collect();
                (
                    user.map(|x| x.display_name.clone()).unwrap_or_default(),
                    user.map_or(0, |x| x.totp.since_sign_in),
                    kinds,
                    here,
                    elsewhere,
                )
            });
            let totp_only = !kinds.is_empty() && kinds.iter().all(|k| *k == "totp");
            let stepped_up = p.stepped_up_under(&svc.settings, now);
            let step_up_left = if stepped_up {
                window.saturating_sub(now.saturating_sub(u.last_auth_at))
            } else {
                0
            };
            json!({
                "console": false,
                "id": u.user_id.to_string(),
                "name": u.name,
                "display_name": display,
                "role": u.role.as_str(),
                "admin": u.role.is_admin(&svc.settings.roles.admin),
                "capped": u.capped,
                "stepped_up": stepped_up,
                "step_up_left": step_up_left,
                "host": host,
                "rp_id": rp,
                "host_has_webauthn": here,
                "webauthn_elsewhere": elsewhere,
                "totp_only": totp_only,
                "failed_codes": failed,
            })
        }
    };
    if svc.settings.totp_over_plain_http && over_plain_http(svc, req) {
        v["plain_http"] = Value::Bool(true);
    }
    Ok(ok_json(&v))
}

/// End this session.
fn signout(svc: &AuthService, req: &Req<'_>) -> Result<Response, Refusal> {
    let token = session::cookie_value(
        req.cookie,
        session::session_cookie(&svc.settings.cookies, svc.client(req).tls),
    );
    let name = match svc.principal(req) {
        Some(Principal::User(u)) => Some(u.name),
        _ => None,
    };
    if let Some(token) = token.filter(|t| session::is_token(t)) {
        let hash = session::hash_token(token);
        svc.mutate(|d| {
            d.sessions.retain(|s| s.hash != hash);
            Ok(())
        })?;
    }
    if let Some(name) = name {
        svc.audit("sign_out", Some(&name), "", &svc.client_ip(req));
    }
    Ok(ok_json(&json!({ "ok": true })).with_header(
        "Set-Cookie",
        &session::clear_cookie(
            session::session_cookie(&svc.settings.cookies, svc.client(req).tls),
            svc.client(req).tls,
        ),
    ))
}

// ---- the CLI's way in -----------------------------------------------------------

/// The CLI's way in: a loopback peer on the local listener, with no proxy
/// header and a loopback `Host`, whatever `local_peer_login` says (it is the
/// recovery path). This is the peer [`Principal::LocalPeer`] stands for; it
/// is checked here directly so that `local_peer_login` cannot lock the
/// operator out. The `Host` check stops a DNS-rebinding page, which arrives
/// from a loopback peer with its own name in `Host`. Absent everywhere else,
/// as a 404.
fn from_the_local_peer(req: &Req<'_>) -> Result<(), Refusal> {
    if req.listener == Listener::Local
        && crate::http::host_is_loopback(req.host)
        && crate::http::is_loopback_peer(req.peer, req.has_forwarding_header())
    {
        Ok(())
    } else {
        Err(Refusal::new(404, "not_found", "not found"))
    }
}

#[derive(Deserialize)]
struct CliInvite {
    hash: String,
    #[serde(default)]
    role: Option<String>,
    #[serde(default)]
    user: Option<String>,
    #[serde(default)]
    name: Option<String>,
    #[serde(default)]
    lifetime: Option<u64>,
}

/// `POST <api>/cli/invite` and `POST <api>/cli/revoke-sessions`: what an
/// app's command line calls while the server runs (astar's `cli.rs`
/// `server_route`). `req.path` is below the API's mount.
///
/// # Errors
/// 404 to anyone but the local peer; the refusal otherwise.
pub fn cli_route(svc: &AuthService, req: &Req<'_>) -> Result<Response, Refusal> {
    from_the_local_peer(req)?;
    match req.path {
        "/cli/invite" => cli_invite(svc, req),
        "/cli/revoke-sessions" => cli_revoke(svc, req),
        _ => Err(Refusal::new(404, "not_found", "not found")),
    }
}

fn cli_invite(svc: &AuthService, req: &Req<'_>) -> Result<Response, Refusal> {
    let b: CliInvite = body(req)?;
    let bad = |m: &str| Refusal::new(400, "bad_request", m.to_string());
    if b.hash.len() != 64 || !b.hash.bytes().all(|c| c.is_ascii_hexdigit()) {
        return Err(bad("hash is a hex SHA-256"));
    }
    let target = match (b.role.as_deref(), b.user) {
        (Some(r), None) => CliTarget::Role(
            svc.settings
                .roles
                .parse(r)
                .ok_or_else(|| bad("role is not one this app declares"))?,
        ),
        (None, Some(u)) => CliTarget::User(u),
        _ => return Err(bad("role or user")),
    };
    if let Some(n) = &b.name
        && !valid_name(n)
    {
        return Err(bad("bad name"));
    }
    let now = svc.now();
    let ip = svc.client_ip(req);
    let admin = svc.settings.roles.admin.clone();
    let expires = svc.mutate(|d| {
        let target = resolve(d, &target)?;
        let lifetime = b
            .lifetime
            .unwrap_or_else(|| default_lifetime(&target, &admin));
        let inv = invite_record(
            b.hash.to_ascii_lowercase(),
            target,
            b.name.clone(),
            "console",
            store::CONSOLE_CREATOR,
            now,
            lifetime,
        );
        let expires = inv.expires;
        d.invites.push(inv);
        d.audit(AuditEntry {
            at: now,
            event: "invite_create".into(),
            user: Some("console".into()),
            detail: "from the command line".into(),
            ip,
            times: 0,
            since: None,
        });
        Ok(expires)
    })?;
    Ok(ok_json(&json!({ "ok": true, "expires": expires })))
}

#[derive(Deserialize)]
struct CliRevoke {
    user: String,
}

fn cli_revoke(svc: &AuthService, req: &Req<'_>) -> Result<Response, Refusal> {
    let b: CliRevoke = body(req)?;
    let now = svc.now();
    let ip = svc.client_ip(req);
    let n = svc.mutate(|d| {
        let id = d
            .user_by_name(&b.user)
            .ok_or_else(|| Refusal::new(404, "unknown_user", format!("no user named {}", b.user)))?
            .id;
        let before = d.sessions.len();
        d.sessions.retain(|s| s.user_id != id);
        let n = before - d.sessions.len();
        let invites = d.withdraw_invites_by(id, false);
        d.audit(AuditEntry {
            at: now,
            event: "session_revoke".into(),
            user: Some("console".into()),
            detail: format!(
                "{}: everywhere ({n}), {invites} pending invite(s) withdrawn",
                b.user
            ),
            ip,
            times: 0,
            since: None,
        });
        Ok(n)
    })?;
    Ok(ok_json(&json!({ "ok": true, "revoked": n })))
}

#[cfg(test)]
mod tests {
    use crate::http::{Listener, Req};
    use crate::service::tests::Fixture;

    #[test]
    fn the_cli_route_is_only_for_a_loopback_peer_on_the_local_listener() {
        let body = serde_json::json!({ "hash": "a".repeat(64), "role": "admin" }).to_string();
        let mk = |listener: Listener, peer: &'static str, forwarded: bool| Req {
            method: "POST",
            path: "/auth/cli/invite",
            query: None,
            body: body.as_bytes(),
            host: Some("localhost"),
            origin: None,
            content_type: Some("application/json"),
            sec_fetch_site: None,
            cookie: None,
            user_agent: None,
            peer: Some(peer.parse().unwrap()),
            forwarded_for: forwarded.then_some("198.51.100.7"),
            forwarded_proto: None,
            forwarded: None,
            listener,
            tls: false,
        };
        let f = Fixture::new();
        let status = |r: &Req<'_>| crate::handle(&f.svc, r).unwrap().status;
        assert_eq!(status(&mk(Listener::Public, "127.0.0.1:1", false)), 404);
        assert_eq!(status(&mk(Listener::Local, "192.168.1.2:1", false)), 404);
        assert_eq!(status(&mk(Listener::Local, "127.0.0.1:1", true)), 404);
        assert_eq!(status(&mk(Listener::Local, "127.0.0.1:1", false)), 200);
        // And it still works with local_peer_login on: it is the recovery
        // path.
        let strict = Fixture::with(|s| s.local_peer_login = true);
        let r = mk(Listener::Local, "127.0.0.1:1", false);
        assert_eq!(crate::handle(&strict.svc, &r).unwrap().status, 200);
    }

    /// DNS rebinding: a browser page whose name now resolves to 127.0.0.1
    /// reaches the local listener from a loopback peer, with its own name in
    /// `Host`. It must not mint an invite.
    #[test]
    fn the_cli_route_refuses_a_rebinding_host() {
        let body = serde_json::json!({ "hash": "a".repeat(64), "role": "admin" }).to_string();
        let mk = |host: &'static str, origin: &'static str| Req {
            method: "POST",
            path: "/auth/cli/invite",
            query: None,
            body: body.as_bytes(),
            host: Some(host),
            origin: Some(origin),
            content_type: Some("application/json"),
            sec_fetch_site: None,
            cookie: None,
            user_agent: None,
            peer: Some("127.0.0.1:1".parse().unwrap()),
            forwarded_for: None,
            forwarded_proto: None,
            forwarded: None,
            listener: Listener::Local,
            tls: false,
        };
        let f = Fixture::new();
        let status = |r: &Req<'_>| crate::handle(&f.svc, r).unwrap().status;
        assert_eq!(
            status(&mk("evil.example:8730", "http://evil.example:8730")),
            404
        );
        assert_eq!(
            status(&mk(
                "127.0.0.1.evil.example",
                "http://127.0.0.1.evil.example"
            )),
            404
        );
        assert_eq!(status(&mk("127.0.0.1:8730", "http://127.0.0.1:8730")), 200);
        assert_eq!(
            f.svc.read(|d| d.invites.len()),
            1,
            "only the real console made one"
        );
    }
}
