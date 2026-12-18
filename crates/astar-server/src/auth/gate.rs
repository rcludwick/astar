// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Who may reach an admin-router route, on either bind.
//!
//! The answer comes from [`crate::access::route_class`] and the request's
//! principal, and nothing else: an unclassified route is refused, a request
//! with no principal is sent to sign in, a viewer is refused admin routes,
//! and a stale session is asked to confirm it's them before the
//! [`RouteClass::AdminStepUp`] routes.

use crate::access::{RouteClass, route_class};
use crate::http::HttpResponse;

use super::refusal_response;
use super::require::{Need, require};
use super::{Auth, Principal, Refusal, Req};

/// The admin pages: a request for one with no session is redirected to
/// sign-in rather than answered 401.
const PAGES: &[&str] = &["/", "/settings", "/discord/admin", "/recordings"];

/// The gate's answer.
pub enum Admission {
    /// Go ahead; the principal, when there is one.
    Allow(Option<Principal>),
    /// Answer this instead.
    Refuse(HttpResponse),
}

/// Admit `req` to the admin route `admin_path` (the path with any `/admin`
/// prefix already removed), or say why not. `original` is the path as the
/// browser asked for it, for the sign-in redirect.
///
/// Who may pass is touchgate's [`require`]: a viewer route needs anyone
/// signed in, an admin route an admin, and an [`RouteClass::AdminStepUp`]
/// route an admin who used a credential within the step-up window. The
/// console (a loopback peer on the control port) passes them all.
#[must_use]
pub fn admit(svc: &Auth, req: &Req<'_>, admin_path: &str, original: &str) -> Admission {
    let Some(class) = route_class(req.method, admin_path) else {
        return Admission::Refuse(refusal_response(&Refusal::new(
            403,
            "forbidden",
            "This route is not available.",
        )));
    };
    if class == RouteClass::Public {
        return Admission::Allow(svc.principal(req));
    }
    let need = if class == RouteClass::Viewer {
        Need::SignedIn
    } else {
        Need::Admin
    };
    let p = match require(svc, req, need) {
        Ok(p) => p,
        Err(r) if r.code == "signin_required" => {
            return Admission::Refuse(sign_in_needed(req.method, admin_path, original));
        }
        Err(r) => return Admission::Refuse(refusal_response(&r)),
    };
    if class == RouteClass::AdminStepUp
        && let Err(r) = require(svc, req, Need::StepUp)
    {
        return Admission::Refuse(refusal_response(&r));
    }
    // Saving the public hostnames or the RP ID must not strand credentials
    // unannounced, nor every admin at once.
    if req.method == "POST"
        && admin_path == "/settings"
        && let Some(refused) = super::guard::check_settings_save(svc, req.body)
    {
        return Admission::Refuse(refused);
    }
    // Every key from the web carries a name in the audit, and so does
    // starting or stopping a packet capture, which records other people's
    // voices, and deleting a net recording, which cannot be undone. The
    // console is curl and the CLI on the node itself, and is not a web key.
    if let Principal::User(u) = &p
        && req.method == "POST"
        && matches!(
            admin_path,
            "/key" | "/unkey" | "/packet-logs/capture" | "/nets/delete"
        )
    {
        let event = match admin_path {
            "/key" => "web_key",
            "/unkey" => "web_unkey",
            "/nets/delete" => "web_nets_delete",
            _ => "web_packet_capture",
        };
        svc.audit(event, Some(&u.name), "", &svc.client_ip(req));
    }
    Admission::Allow(Some(p))
}

/// The answer to an anonymous request for an admin route: a redirect to
/// sign-in for a page, a 401 for anything else.
#[must_use]
pub fn sign_in_needed(method: &str, admin_path: &str, original: &str) -> HttpResponse {
    if method == "GET" && PAGES.contains(&admin_path) {
        return redirect(&format!(
            "/admin/signin?next={}",
            super::require::encode_next(original)
        ));
    }
    refusal_response(&Refusal::new(401, "signin_required", "Sign in to do that."))
}

/// A 303 to `to`.
#[must_use]
pub fn redirect(to: &str) -> HttpResponse {
    HttpResponse {
        status: 303,
        content_type: "text/plain; charset=utf-8",
        body: b"See Other\n".to_vec(),
        headers: vec![
            ("Location", to.to_string()),
            ("Cache-Control", "no-store".to_string()),
        ],
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::testing::{Fixture, req};
    use crate::auth::{Listener, admin_role, viewer_role};

    fn status(a: &Admission) -> u16 {
        match a {
            Admission::Allow(_) => 200,
            Admission::Refuse(r) => r.status,
        }
    }

    fn body(a: &Admission) -> serde_json::Value {
        match a {
            Admission::Allow(_) => serde_json::Value::Null,
            Admission::Refuse(r) => serde_json::from_slice(&r.body).unwrap_or_default(),
        }
    }

    #[test]
    fn anonymous_pages_redirect_and_api_calls_get_401() {
        let f = Fixture::new();
        let mut r = req(Listener::Public, None);
        let a = admit(&f.svc, &r, "/settings", "/admin/settings");
        let Admission::Refuse(resp) = &a else {
            panic!()
        };
        assert_eq!(resp.status, 303);
        assert!(
            resp.headers
                .iter()
                .any(|(k, v)| *k == "Location" && v == "/admin/signin?next=/admin/settings")
        );
        r.method = "POST";
        let a = admit(&f.svc, &r, "/key", "/admin/key");
        assert_eq!(status(&a), 401);
        assert_eq!(body(&a)["error"], "signin_required");
    }

    #[test]
    fn a_viewer_is_refused_and_an_admin_admitted() {
        let f = Fixture::new();
        let viewer = f.cookie("V1EW", viewer_role());
        let admin = f.cookie("A1DM", admin_role());
        let mut r = req(Listener::Public, Some(&viewer));
        r.method = "POST";
        assert_eq!(status(&admit(&f.svc, &r, "/key", "/admin/key")), 403);
        r.cookie = Some(&admin);
        assert_eq!(status(&admit(&f.svc, &r, "/key", "/admin/key")), 200);
        let audit = f.svc.read(|d| {
            d.audit
                .iter()
                .map(|e| (e.event.clone(), e.user.clone()))
                .collect::<Vec<_>>()
        });
        assert!(
            audit.contains(&("web_key".to_string(), Some("A1DM".to_string()))),
            "{:?}",
            audit.len()
        );
    }

    #[test]
    fn a_web_capture_names_the_admin_in_the_audit() {
        let f = Fixture::new();
        let admin = f.cookie("A1DM", admin_role());
        let mut r = req(Listener::Public, Some(&admin));
        r.method = "POST";
        let route = "/packet-logs/capture";
        assert_eq!(
            status(&admit(&f.svc, &r, route, "/admin/packet-logs/capture")),
            200
        );
        let audit = f.svc.read(|d| {
            d.audit
                .iter()
                .map(|e| (e.event.clone(), e.user.clone()))
                .collect::<Vec<_>>()
        });
        assert!(
            audit.contains(&("web_packet_capture".to_string(), Some("A1DM".to_string()))),
            "{audit:?}"
        );
    }

    #[test]
    fn every_step_up_route_needs_a_fresh_credential() {
        let f = Fixture::new();
        let admin = f.cookie("A1DM", admin_role());
        let mut r = req(Listener::Public, Some(&admin));
        r.method = "POST";
        let step_up: Vec<&str> = crate::access::ADMIN_ROUTES
            .iter()
            .filter(|(m, p)| route_class(m, p) == Some(RouteClass::AdminStepUp))
            .map(|(_, p)| *p)
            .collect();
        assert_eq!(step_up.len(), 5);
        for p in &step_up {
            assert_eq!(status(&admit(&f.svc, &r, p, p)), 200, "fresh: {p}");
        }
        f.advance(f.svc.settings.step_up_secs + 1);
        for p in &step_up {
            let a = admit(&f.svc, &r, p, p);
            assert_eq!(status(&a), 401, "stale: {p}");
            assert_eq!(body(&a)["error"], "reauth_required");
        }
        assert_eq!(
            status(&admit(&f.svc, &r, "/key", "/key")),
            200,
            "keying needs no step-up"
        );
    }

    #[test]
    fn recordings_refuse_viewers_and_anonymous() {
        let f = Fixture::new();
        let viewer = f.cookie("V1EW", viewer_role());
        let admin = f.cookie("A1DM", admin_role());
        let routes = [
            ("GET", "/recordings"),
            ("GET", "/recordings.js"),
            ("GET", "/recordings/state"),
            ("GET", "/recordings/file"),
            ("POST", "/recordings/delete"),
            ("GET", "/recordings.tar"),
            ("GET", "/packet-logs/state"),
            ("GET", "/packet-logs/file"),
            ("POST", "/packet-logs/delete"),
            ("POST", "/packet-logs/capture"),
        ];
        for (m, p) in routes {
            let original = format!("/admin{p}");
            let mut r = req(Listener::Public, Some(&viewer));
            r.method = m;
            let a = admit(&f.svc, &r, p, &original);
            assert_eq!(status(&a), 403, "viewer: {m} {p}");
            assert_eq!(body(&a)["error"], "admins_only", "viewer: {m} {p}");

            let mut r = req(Listener::Public, None);
            r.method = m;
            let a = admit(&f.svc, &r, p, &original);
            if p == "/recordings" {
                let Admission::Refuse(resp) = &a else {
                    panic!("anonymous page admitted")
                };
                assert_eq!(resp.status, 303);
                assert!(
                    resp.headers
                        .iter()
                        .any(|(k, v)| *k == "Location"
                            && v == "/admin/signin?next=/admin/recordings")
                );
            } else {
                assert_eq!(status(&a), 401, "anonymous: {m} {p}");
                assert_eq!(body(&a)["error"], "signin_required", "anonymous: {m} {p}");
            }

            let mut r = req(Listener::Public, Some(&admin));
            r.method = m;
            assert_eq!(
                status(&admit(&f.svc, &r, p, &original)),
                200,
                "admin: {m} {p}"
            );
        }
    }

    #[test]
    fn an_unclassified_route_is_refused() {
        let f = Fixture::new();
        let mut r = req(Listener::Local, None);
        r.peer = Some("127.0.0.1:1".parse().unwrap());
        // The console is a loopback peer that also names a loopback Host.
        r.host = Some("localhost");
        assert_eq!(status(&admit(&f.svc, &r, "/nope", "/nope")), 403);
        assert_eq!(
            status(&admit(&f.svc, &r, "/status", "/status")),
            200,
            "console"
        );
    }

    #[test]
    fn a_web_nets_delete_names_the_admin_in_the_audit() {
        let f = Fixture::new();
        let admin = f.cookie("A1DM", admin_role());
        let mut r = req(Listener::Public, Some(&admin));
        r.method = "POST";
        assert_eq!(
            status(&admit(&f.svc, &r, "/nets/delete", "/admin/nets/delete")),
            200
        );
        let audit = f.svc.read(|d| {
            d.audit
                .iter()
                .map(|e| (e.event.clone(), e.user.clone()))
                .collect::<Vec<_>>()
        });
        assert!(
            audit.contains(&("web_nets_delete".to_string(), Some("A1DM".to_string()))),
            "{audit:?}"
        );
    }
}
