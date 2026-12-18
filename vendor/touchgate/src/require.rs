// touchgate — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Protecting an app's own routes: [`require`] says who may pass,
//! [`sign_in_redirect`] sends an anonymous browser to sign in, and
//! [`safe_next`] is the rule for where it returns to. (From astar's
//! `auth/gate.rs`; astar's `admit`, which knows astar's routes, stays there.)

use crate::flows::{need_principal, need_step_up};
use crate::http::{Req, Response};
use crate::service::{AuthService, Principal, Refusal};
use crate::settings::Settings;

/// What a route needs of whoever calls it. More kinds of need may come, so
/// a `match` on it needs a wildcard arm.
#[derive(Debug, Clone, PartialEq, Eq)]
#[non_exhaustive]
pub enum Need {
    /// Any signed-in user.
    SignedIn,
    /// A user whose role is exactly this name, or an admin. A name the app
    /// never declared in `settings.roles` is satisfied by an admin only.
    Role(String),
    /// An admin.
    Admin,
    /// A signed-in user whose credential was used within
    /// `settings.step_up_secs`.
    StepUp,
}

/// Who `req` is, if that satisfies `need`. The local console
/// ([`Principal::LocalPeer`]) satisfies every need.
///
/// # Errors
/// 401 `signin_required` for nobody; 401 `reauth_required` when a step-up
/// is due; 403 `admins_only` or `forbidden` for the wrong role. (These are
/// the codes astar's pages already switch on.)
pub fn require(svc: &AuthService, req: &Req<'_>, need: Need) -> Result<Principal, Refusal> {
    let p = need_principal(svc, req)?;
    let roles = &svc.settings.roles;
    match need {
        Need::SignedIn => {}
        Need::Admin => {
            if !p.is_admin(roles) {
                return Err(Refusal::new(
                    403,
                    "admins_only",
                    "Only an admin can do that.",
                ));
            }
        }
        Need::Role(name) => {
            let allowed = p.is_admin(roles)
                || matches!(&p, Principal::User(u)
                    if u.role.as_str() == name && roles.parse(&name).is_some());
            if !allowed {
                return Err(Refusal::new(403, "forbidden", "Your role may not do that."));
            }
        }
        Need::StepUp => need_step_up(svc, &p)?,
    }
    Ok(p)
}

/// The answer for a request that needs sign-in and has none: a GET goes
/// (303) to the sign-in page with `next` set to where it was going, and
/// anything else gets the 401 JSON `signin_required`.
#[must_use]
pub fn sign_in_redirect(svc: &AuthService, req: &Req<'_>) -> Response {
    if req.method == "GET" {
        let original = match req.query {
            Some(q) if !q.is_empty() => format!("{}?{q}", req.path),
            _ => req.path.to_string(),
        };
        let signin = format!("{}/signin", svc.settings.mounts.pages);
        let to = if safe_next(&svc.settings, &original) {
            format!("{signin}?next={}", encode_next(&original))
        } else {
            signin
        };
        return Response::redirect(&to);
    }
    crate::refusal_response(&Refusal::new(401, "signin_required", "Sign in to do that."))
}

/// Percent-encode a path for the `next` parameter: unreserved characters
/// and `/` pass, everything else is escaped.
#[must_use]
pub fn encode_next(path: &str) -> String {
    use std::fmt::Write as _;
    let mut out = String::with_capacity(path.len());
    for b in path.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~' | b'/') {
            out.push(char::from(b));
        } else {
            let _ = write!(out, "%{b:02X}");
        }
    }
    out
}

/// Whether `next` is a path the sign-in page may send a browser to: this
/// origin's `/`, or a path under the pages' mount. Nothing with a scheme,
/// a host, a backslash, a `//` or a `/../`. `assets/signin.js` applies the
/// same rule.
///
/// A path under one of `settings.extra_next_prefixes` (astar: `/nets/`)
/// passes too, with the same refusals.
#[must_use]
pub fn safe_next(s: &Settings, next: &str) -> bool {
    let under = next
        .strip_prefix(s.mounts.pages.as_str())
        .is_some_and(|rest| rest.starts_with('/'))
        || s.extra_next_prefixes
            .iter()
            .any(|p| next.starts_with(p.as_str()));
    (next == "/" || under)
        && !next.contains("//")
        && !next.contains('\\')
        && !next.contains("/../")
        && next.bytes().all(|b| b.is_ascii_graphic())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    #[test]
    fn next_is_validated() {
        let s = crate::service::tests::astar_settings(Path::new("/tmp/x"));
        for ok in ["/", "/admin/", "/admin/settings", "/admin/discord/admin"] {
            assert!(safe_next(&s, ok), "{ok}");
        }
        for bad in [
            "https://evil.example/",
            "//evil.example",
            "/admin//evil",
            "/\\evil",
            "/admin/../x",
            "/other",
            "/administrator",
            "",
            "/admin/ x",
        ] {
            assert!(!safe_next(&s, bad), "{bad}");
        }
        assert_eq!(encode_next("/admin/a b?c"), "/admin/a%20b%3Fc");
    }

    fn with_prefix(p: &str) -> Settings {
        let mut s = crate::service::tests::astar_settings(Path::new("/tmp/x"));
        s.extra_next_prefixes = vec![p.to_string()];
        s
    }

    #[test]
    fn extra_next_prefix_accepted() {
        let s = with_prefix("/nets/");
        for ok in ["/nets/", "/nets/w1abc", "/admin/x", "/"] {
            assert!(safe_next(&s, ok), "{ok}");
        }
        assert!(!safe_next(&s, "/nets"), "the prefix is a directory");
        assert!(!safe_next(&s, "/netsx/"));
        // Without the prefix listed, /nets/ is refused.
        let plain = crate::service::tests::astar_settings(Path::new("/tmp/x"));
        assert!(!safe_next(&plain, "/nets/w1abc"));
    }

    #[test]
    fn extra_next_prefix_still_refuses_dotdot() {
        let s = with_prefix("/nets/");
        for bad in [
            "/nets/../admin/",
            "/nets//evil",
            "/nets/\\evil",
            "/nets/a b",
            "/nets/a\nb",
        ] {
            assert!(!safe_next(&s, bad), "{bad:?}");
        }
    }

    use crate::http::Listener;
    use crate::service::tests::{Fixture, admin, req, viewer};

    fn cookie(token: &str) -> String {
        format!("__Host-astar_session={token}")
    }

    fn signed_in(f: &Fixture, name: &str, role: crate::store::Role) -> String {
        cookie(&f.svc.test_sign_in(name, role))
    }

    fn refused(r: Result<crate::Principal, crate::Refusal>) -> (u16, &'static str) {
        let e = r.err().expect("refused");
        (e.status, e.code)
    }

    #[test]
    fn require_signed_in_refuses_anonymous() {
        let f = Fixture::new();
        let r = req(Listener::Public, None);
        assert_eq!(
            refused(require(&f.svc, &r, Need::SignedIn)),
            (401, "signin_required")
        );
        let c = signed_in(&f, "W1ABC", viewer());
        let r = req(Listener::Public, Some(&c));
        assert!(require(&f.svc, &r, Need::SignedIn).is_ok());
    }

    #[test]
    fn require_admin_refuses_viewer() {
        let f = Fixture::new();
        let c = signed_in(&f, "V1", viewer());
        let r = req(Listener::Public, Some(&c));
        assert_eq!(
            refused(require(&f.svc, &r, Need::Admin)),
            (403, "admins_only")
        );
        let c = signed_in(&f, "A1", admin());
        let r = req(Listener::Public, Some(&c));
        assert!(require(&f.svc, &r, Need::Admin).is_ok());
        let r = req(Listener::Public, None);
        assert_eq!(
            refused(require(&f.svc, &r, Need::Admin)),
            (401, "signin_required")
        );
    }

    #[test]
    fn require_role_is_exact_or_admin_and_only_for_declared_roles() {
        let f = Fixture::with(|s| s.roles.others.push("editor".into()));
        let ed = signed_in(&f, "E1", crate::store::Role::new("editor"));
        let vw = signed_in(&f, "V1", viewer());
        let ad = signed_in(&f, "A1", admin());
        let r = |c: &str| {
            require(
                &f.svc,
                &req(Listener::Public, Some(c)),
                Need::Role("editor".into()),
            )
        };
        assert!(r(&ed).is_ok());
        assert!(r(&ad).is_ok(), "an admin satisfies any role");
        assert_eq!(refused(r(&vw)), (403, "forbidden"));
        // A name the app never declared satisfies nobody but an admin or the console.
        let g = |c: &str| {
            require(
                &f.svc,
                &req(Listener::Public, Some(c)),
                Need::Role("ghost".into()),
            )
        };
        assert_eq!(refused(g(&ed)), (403, "forbidden"));
        // A stored role that is no longer declared has no rights.
        f.svc
            .mutate(|d| {
                d.users.iter_mut().find(|u| u.name == "E1").unwrap().role =
                    crate::store::Role::new("ghost");
                Ok(())
            })
            .unwrap();
        assert_eq!(refused(g(&ed)), (403, "forbidden"));
    }

    #[test]
    fn require_step_up_after_window() {
        let f = Fixture::new();
        let c = signed_in(&f, "A1", admin());
        let w = f.svc.settings.step_up_secs;
        let r = req(Listener::Public, Some(&c));
        f.advance(w);
        assert!(
            require(&f.svc, &r, Need::StepUp).is_ok(),
            "at the window's edge"
        );
        f.advance(1);
        assert_eq!(
            refused(require(&f.svc, &r, Need::StepUp)),
            (401, "reauth_required")
        );
        // Plain sign-in is still satisfied.
        assert!(require(&f.svc, &r, Need::SignedIn).is_ok());
    }

    #[test]
    fn local_peer_satisfies_all() {
        let f = Fixture::new();
        let mut r = req(Listener::Local, None);
        r.peer = Some("127.0.0.1:5000".parse().unwrap());
        r.host = Some("localhost");
        for need in [
            Need::SignedIn,
            Need::Role("ghost".into()),
            Need::Admin,
            Need::StepUp,
        ] {
            let p = require(&f.svc, &r, need).expect("the console");
            assert!(matches!(p, crate::Principal::LocalPeer));
        }
    }

    #[test]
    fn sign_in_redirect_sends_a_get_to_the_sign_in_page_and_refuses_the_rest() {
        let f = Fixture::new();
        let mut r = req(Listener::Public, None);
        r.path = "/admin/users";
        let resp = sign_in_redirect(&f.svc, &r);
        assert_eq!(resp.status, 303);
        let loc = resp.headers.iter().find(|(k, _)| k == "Location").unwrap();
        assert_eq!(loc.1, "/admin/signin?next=/admin/users");
        // A path the sign-in page would not follow is not offered to it.
        r.path = "/other/page";
        let resp = sign_in_redirect(&f.svc, &r);
        let loc = resp.headers.iter().find(|(k, _)| k == "Location").unwrap();
        assert_eq!(loc.1, "/admin/signin");
        let mut p = req(Listener::Public, None);
        p.method = "POST";
        let resp = sign_in_redirect(&f.svc, &p);
        assert_eq!(resp.status, 401);
        let v: serde_json::Value = serde_json::from_slice(&resp.body).unwrap();
        assert_eq!(v["error"], "signin_required");
    }

    #[test]
    fn sign_in_redirect_keeps_the_query_in_next() {
        let mut m = Fixture::with(|s| {
            s.mounts = crate::settings::Mounts {
                pages: "/account".into(),
                api: "/api/auth".into(),
            }
        });
        let _ = &mut m;
        let mut r = req(Listener::Public, None);
        r.path = "/account/x";
        r.query = Some("a=1");
        let resp = sign_in_redirect(&m.svc, &r);
        let loc = &resp
            .headers
            .iter()
            .find(|(k, _)| k == "Location")
            .unwrap()
            .1;
        assert_eq!(loc, "/account/signin?next=/account/x%3Fa%3D1");
    }
}
