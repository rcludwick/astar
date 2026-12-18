// touchgate — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-or-later

//! An admin's app code with a lesser role (`Settings::totp_session_role`)
//! and step-up with a passkey only (`Settings::step_up_passkey_only`): the
//! amail case, where a code that crossed the mesh in the clear must never
//! reach an admin's rights.

use serde_json::{Value, json};

use crate::http::Listener;
use crate::require::{Need, require};
use crate::service::tests::{Fixture, req};
use crate::service::{AuthService, effective_role};
use crate::settings::{Roles, Settings};
use crate::store::{self, AuthKind, Loaded, Role};
use crate::tests_e2e::Browser;
use crate::tests_totp::{code, key_and_app_user};

const TLS_COOKIE: &str = "__Host-astar_session";
const PLAIN_COOKIE: &str = "astar_session";

fn mail_roles(s: &mut Settings) {
    s.roles = Roles {
        admin: "admin".into(),
        others: vec!["mail".into()],
    };
}

/// Roles `admin` and `mail`; an admin's code signs in as `mail`.
fn capped() -> Fixture {
    Fixture::with(|s| {
        mail_roles(s);
        s.totp_session_role = Some("mail".into());
    })
}

fn error(v: &Value) -> Option<&str> {
    v["error"].as_str()
}

/// Sign `b` in with `name`'s app at the current step.
fn code_sign_in(f: &Fixture, b: &mut Browser<'_>, name: &str, secret: &str) -> (u16, Value) {
    b.call(
        "POST",
        "/auth/totp",
        &json!({ "name": name, "code": code(secret, f.svc.now()) }),
    )
}

/// The `Cookie` header for a session token, under the HTTPS name.
fn cookie(b: &Browser<'_>, name: &str) -> String {
    format!("{TLS_COOKIE}={}", b.jar[name])
}

fn refused(r: Result<crate::Principal, crate::Refusal>) -> (u16, &'static str) {
    let e = r.err().expect("refused");
    (e.status, e.code)
}

#[test]
fn admin_totp_refused_by_default() {
    let f = Fixture::with(mail_roles);
    let (_, _, secret) = key_and_app_user(&f, "ADM1", "admin");
    f.advance(30);
    let (st, v) = code_sign_in(&f, &mut Browser::new(&f.svc), "ADM1", &secret);
    assert_eq!((st, error(&v)), (401, Some("bad_code")), "{v}");
}

#[test]
fn admin_totp_session_is_capped() {
    let f = capped();
    let (mut home, _, secret) = key_and_app_user(&f, "ADM1", "admin");
    // The passkey session is an admin's, uncapped.
    let (st, me) = home.call("GET", "/auth/me", &Value::Null);
    assert_eq!(st, 200);
    assert_eq!(
        (
            me["role"].as_str(),
            me["admin"].as_bool(),
            me["capped"].as_bool()
        ),
        (Some("admin"), Some(true), Some(false)),
        "{me}"
    );
    f.advance(30);
    let mut b = Browser::new(&f.svc);
    let (st, v) = code_sign_in(&f, &mut b, "ADM1", &secret);
    assert_eq!(st, 200, "{v}");
    assert_eq!(
        (
            v["role"].as_str(),
            v["admin"].as_bool(),
            v["capped"].as_bool()
        ),
        (Some("mail"), Some(false), Some(true)),
        "{v}"
    );
    let (st, me) = b.call("GET", "/auth/me", &Value::Null);
    assert_eq!(st, 200);
    assert_eq!(
        (
            me["role"].as_str(),
            me["admin"].as_bool(),
            me["capped"].as_bool()
        ),
        (Some("mail"), Some(false), Some(true)),
        "{me}"
    );
    // The record says so, and holds no secret.
    f.svc.read(|d| {
        let s = d.sessions.last().unwrap();
        assert_eq!(s.capped_role.as_ref().map(Role::as_str), Some("mail"));
        assert_eq!(s.last_auth_kind, Some(AuthKind::Totp));
        assert!(!s.plain);
    });
    // A non-admin's code session is unchanged: their own role, not capped.
    let (_, _, vsecret) = key_and_app_user(&f, "MAIL1", "mail");
    f.advance(30);
    let mut m = Browser::new(&f.svc);
    assert_eq!(code_sign_in(&f, &mut m, "MAIL1", &vsecret).0, 200);
    let (_, me) = m.call("GET", "/auth/me", &Value::Null);
    assert_eq!(
        (me["role"].as_str(), me["capped"].as_bool()),
        (Some("mail"), Some(false)),
        "{me}"
    );
}

/// Every admin-only route under the API, as `(method, path)`, for user
/// `uid`: the routes that call `need_admin` in flows.rs and manage.rs.
fn admin_routes(uid: &str) -> Vec<(&'static str, String)> {
    vec![
        ("GET", "/auth/invites".into()),
        ("POST", "/auth/invites".into()),
        ("DELETE", "/auth/invites/x".into()),
        ("GET", "/auth/users".into()),
        ("POST", format!("/auth/users/{uid}/role")),
        ("DELETE", format!("/auth/users/{uid}")),
        ("POST", format!("/auth/users/{uid}/signout")),
        ("DELETE", format!("/auth/users/{uid}/credentials/x")),
        ("GET", "/auth/audit".into()),
    ]
}

/// A route added with `need_admin` (or `admin_stepped_up`, which calls it
/// and serves two routes) but not listed above fails this.
#[test]
fn admin_routes_lists_every_need_admin_route() {
    let src = [include_str!("flows.rs"), include_str!("manage.rs")].concat();
    let need_admin = src.matches("need_admin(svc, req)?").count();
    let stepped_up = src.matches("admin_stepped_up(svc, req)?").count();
    // One `need_admin` call is inside `admin_stepped_up` itself.
    assert_eq!(
        need_admin - 1 + stepped_up,
        admin_routes("x").len(),
        "list the new admin route in admin_routes"
    );
}

#[test]
fn capped_session_refused_by_every_admin_route() {
    let f = capped();
    let (mut home, _, secret) = key_and_app_user(&f, "ADM1", "admin");
    let (_, _, _) = key_and_app_user(&f, "MAIL1", "mail");
    let uid = f
        .svc
        .read(|d| d.user_by_name("MAIL1").unwrap().id.to_string());
    f.advance(30);
    let mut b = Browser::new(&f.svc);
    assert_eq!(code_sign_in(&f, &mut b, "ADM1", &secret).0, 200);
    // Each checks the role before any step-up, so the refusal is the role.
    let body = json!({ "role": "mail" });
    for (method, path) in admin_routes(&uid) {
        let (st, v) = b.call(method, &path, &body);
        assert_eq!(
            (st, error(&v)),
            (403, Some("admins_only")),
            "{method} {path}: {v}"
        );
    }
    // The same admin's passkey session gets past the role check on each
    // (the reads succeed; the rest may refuse for their own reasons).
    for path in ["/auth/users", "/auth/invites", "/auth/audit"] {
        let (st, v) = home.call("GET", path, &Value::Null);
        assert_eq!(st, 200, "{path}: {v}");
    }
    for (method, path) in admin_routes(&uid) {
        let (_, v) = home.call(method, &path, &body);
        assert_ne!(error(&v), Some("admins_only"), "{method} {path}: {v}");
    }
    // And `require`, which the app's own routes use.
    let ck = cookie(&b, TLS_COOKIE);
    let request = req(Listener::Public, Some(&ck));
    assert_eq!(
        refused(require(&f.svc, &request, Need::Admin)),
        (403, "admins_only")
    );
    assert_eq!(
        refused(require(&f.svc, &request, Need::Role("admin".into()))),
        (403, "forbidden")
    );
    assert!(require(&f.svc, &request, Need::Role("mail".into())).is_ok());
    assert!(require(&f.svc, &request, Need::SignedIn).is_ok());
    let principal = f.svc.principal(&request).unwrap();
    assert!(!principal.is_admin(&f.svc.settings.roles));
}

#[test]
fn a_plain_http_session_is_capped_under_either_cookie_name() {
    let f = Fixture::with(|s| {
        mail_roles(s);
        s.totp_session_role = Some("mail".into());
        s.totp_over_plain_http = true;
    });
    let (_, _, secret) = key_and_app_user(&f, "ADM1", "admin");
    f.advance(30);
    let mut mesh = Browser::on(&f.svc, "node.mesh");
    mesh.tls = false;
    let (st, v) = code_sign_in(&f, &mut mesh, "ADM1", &secret);
    assert_eq!(st, 200, "{v}");
    f.svc.read(|d| {
        let s = d.sessions.last().unwrap();
        assert!(s.plain, "made over plain HTTP");
        assert_eq!(s.capped_role.as_ref().map(Role::as_str), Some("mail"));
    });
    // The same token over HTTPS, under the HTTPS cookie name: still capped.
    let mut tls = Browser::new(&f.svc);
    tls.jar
        .insert(TLS_COOKIE.to_string(), mesh.jar[PLAIN_COOKIE].clone());
    let (st, me) = tls.call("GET", "/auth/me", &Value::Null);
    assert_eq!(st, 200, "{me}");
    assert_eq!(
        (me["role"].as_str(), me["capped"].as_bool()),
        (Some("mail"), Some(true)),
        "{me}"
    );
    let (st, v) = tls.call("GET", "/auth/users", &Value::Null);
    assert_eq!((st, error(&v)), (403, Some("admins_only")), "{v}");
}

#[test]
fn a_plain_admin_session_without_a_cap_is_capped_or_ends() {
    let f = capped();
    let token = f.svc.test_sign_in("BOSS", crate::service::tests::admin());
    // No such session should exist (only codes sign in over plain HTTP,
    // and they record the cap); one that does is capped all the same.
    f.svc
        .mutate(|d| {
            let sess = d.sessions.last_mut().unwrap();
            sess.plain = true;
            sess.capped_role = None;
            Ok(())
        })
        .unwrap();
    let ck = format!("{TLS_COOKIE}={token}");
    let request = req(Listener::Public, Some(&ck));
    assert_eq!(
        refused(require(&f.svc, &request, Need::Admin)),
        (403, "admins_only")
    );
    let Some(crate::Principal::User(u)) = f.svc.principal(&request) else {
        panic!("signed in")
    };
    assert_eq!((u.role.as_str(), u.capped), ("mail", true));

    // Without `totp_session_role` there is nothing to cap to, so the
    // session ends rather than act as an admin over plain HTTP.
    let g = Fixture::with(mail_roles);
    let token = g.svc.test_sign_in("BOSS", crate::service::tests::admin());
    g.svc
        .mutate(|d| {
            d.sessions.last_mut().unwrap().plain = true;
            Ok(())
        })
        .unwrap();
    let c = format!("{TLS_COOKIE}={token}");
    assert!(g.svc.principal(&req(Listener::Public, Some(&c))).is_none());
}

#[test]
fn a_cap_naming_the_admin_role_ends_the_session() {
    let f = capped();
    let token = f.svc.test_sign_in("BOSS", crate::service::tests::admin());
    f.svc
        .mutate(|d| {
            d.sessions.last_mut().unwrap().capped_role = Some(Role::new("admin"));
            Ok(())
        })
        .unwrap();
    let c = format!("{TLS_COOKIE}={token}");
    assert!(f.svc.principal(&req(Listener::Public, Some(&c))).is_none());
}

#[test]
fn a_demoted_capped_admin_takes_their_new_role() {
    let f = capped();
    let token = f.svc.test_sign_in("BOSS", crate::service::tests::admin());
    f.svc
        .mutate(|d| {
            d.sessions.last_mut().unwrap().capped_role = Some(Role::new("mail"));
            let id = d.user_by_name("BOSS").unwrap().id;
            d.user_mut(id).unwrap().role = Role::new("ghost");
            Ok(())
        })
        .unwrap();
    let c = format!("{TLS_COOKIE}={token}");
    let Some(crate::Principal::User(u)) = f.svc.principal(&req(Listener::Public, Some(&c))) else {
        panic!("signed in")
    };
    assert_eq!((u.role.as_str(), u.capped), ("ghost", false));
}

#[test]
fn capped_session_survives_reload() {
    let f = capped();
    let (_, _, secret) = key_and_app_user(&f, "ADM1", "admin");
    f.advance(30);
    let mut b = Browser::new(&f.svc);
    assert_eq!(code_sign_in(&f, &mut b, "ADM1", &secret).0, 200);
    // Another process rewrites the store (the app's CLI, say): the service
    // reloads it, and the cap comes back with it.
    let dir = f.svc.settings.state_dir.clone();
    let Loaded::Ok(mut data) = store::load(&dir) else {
        panic!("loads")
    };
    data.users.iter_mut().for_each(|u| u.display_name.push('!'));
    store::save(&dir, &data).unwrap();
    let (st, me) = b.call("GET", "/auth/me", &Value::Null);
    assert_eq!(st, 200, "{me}");
    assert!(
        me["display_name"].as_str().unwrap().ends_with('!'),
        "reloaded: {me}"
    );
    assert_eq!(
        (me["role"].as_str(), me["capped"].as_bool()),
        (Some("mail"), Some(true)),
        "{me}"
    );
    let (st, v) = b.call("GET", "/auth/users", &Value::Null);
    assert_eq!((st, error(&v)), (403, Some("admins_only")), "{v}");
    // And a service opened afresh on the same directory.
    let again = AuthService::with_clock(f.svc.settings.clone(), {
        let now = f.svc.now();
        std::sync::Arc::new(move || now)
    });
    let ck = cookie(&b, TLS_COOKIE);
    let Some(crate::Principal::User(u)) = again.principal(&req(Listener::Public, Some(&ck))) else {
        panic!("signed in")
    };
    assert_eq!((u.role.as_str(), u.capped), ("mail", true));
}

#[test]
fn old_sessions_load_uncapped() {
    let dir = tempfile::tempdir().unwrap();
    let path = store::store_path(dir.path());
    std::fs::write(&path, include_str!("../tests/fixtures/astar-auth.json")).unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600)).unwrap();
    }
    let Loaded::Ok(d) = store::load(dir.path()) else {
        panic!("astar's file loads")
    };
    assert!(!d.sessions.is_empty());
    let mut s = Settings::defaults(dir.path(), "astar");
    s.roles = Roles {
        admin: "admin".into(),
        others: vec!["viewer".into()],
    };
    s.totp_session_role = Some("viewer".into());
    for sess in &d.sessions {
        assert!(sess.capped_role.is_none() && !sess.plain && sess.last_auth_kind.is_none());
        let role = d.user(sess.user_id).unwrap().role.clone();
        // Even with a cap configured, a session from before is the user's
        // own role.
        let (r, capped) = effective_role(&s, sess, role.clone()).unwrap();
        assert_eq!((r, capped), (role, false));
    }
    // Saved again, the file is byte-for-byte what it was (no new fields
    // written for an uncapped session).
    let out = tempfile::tempdir().unwrap();
    store::save(out.path(), &d).unwrap();
    let after: Value =
        serde_json::from_slice(&std::fs::read(store::store_path(out.path())).unwrap()).unwrap();
    let before: Value =
        serde_json::from_str(include_str!("../tests/fixtures/astar-auth.json")).unwrap();
    assert_eq!(before, after);
}

#[test]
fn totp_session_role_must_be_declared_non_admin() {
    let dir = tempfile::tempdir().unwrap();
    let with = |role: Option<&str>| {
        let mut s = Settings::defaults(dir.path(), "amail");
        mail_roles(&mut s);
        s.totp_session_role = role.map(str::to_string);
        s
    };
    for bad in ["admin", "ghost", ""] {
        let e = AuthService::try_open(with(Some(bad)))
            .err()
            .unwrap_or_else(|| panic!("{bad:?} refused"));
        assert!(e.0.contains("totp_session_role"), "{e}");
    }
    assert!(AuthService::try_open(with(Some("mail"))).is_ok());
    assert!(AuthService::try_open(with(None)).is_ok());
}

/// A `mail` user with a passkey and an app, signed in with the passkey,
/// with the step-up window run out; the browser, passkey and secret.
fn gone_stale(
    f: &Fixture,
) -> (
    Browser<'_>,
    crate::soft_authenticator::SoftAuthenticator,
    String,
) {
    let (b, pk, secret) = key_and_app_user(f, "MAIL1", "mail");
    f.advance(f.svc.settings.step_up_secs + 30);
    (b, pk, secret)
}

fn needs_step_up(svc: &AuthService, b: &Browser<'_>) -> Result<(), (u16, &'static str)> {
    let c = cookie(b, TLS_COOKIE);
    require(svc, &req(Listener::Public, Some(&c)), Need::StepUp)
        .map(|_| ())
        .map_err(|e| (e.status, e.code))
}

#[test]
fn passkey_only_step_up_ignores_totp() {
    let f = capped();
    let (stale, mut pk, secret) = gone_stale(&f);
    // The same store and clock, opened with the setting on.
    let mut settings = f.svc.settings.clone();
    settings.step_up_passkey_only = true;
    let clock = std::sync::Arc::clone(&f.clock);
    let svc = AuthService::with_clock(
        settings,
        std::sync::Arc::new(move || clock.load(std::sync::atomic::Ordering::SeqCst)),
    );
    let mut b = Browser::new(&svc);
    b.jar = stale.jar.clone();
    assert_eq!(needs_step_up(&svc, &b), Err((401, "reauth_required")));
    // A right code is accepted, but counts for nothing, and says so.
    let (st, v) = b.call(
        "POST",
        "/auth/stepup/totp",
        &json!({ "code": code(&secret, svc.now()) }),
    );
    assert_eq!(st, 200, "{v}");
    assert_eq!(v["stepped_up"], false, "{v}");
    assert_eq!(needs_step_up(&svc, &b), Err((401, "reauth_required")));
    let (_, me) = b.call("GET", "/auth/me", &Value::Null);
    assert_eq!(
        (me["stepped_up"].as_bool(), me["step_up_left"].as_u64()),
        (Some(false), Some(0)),
        "{me}"
    );
    // touchgate's own step-up routes refuse too.
    let (st, v) = b.call("POST", "/auth/credentials/totp/begin", &json!({}));
    assert_eq!((st, error(&v)), (401, Some("reauth_required")), "{v}");
    // A passkey step-up counts.
    let (st, v) = b.call("POST", "/auth/stepup/begin", &json!({}));
    assert_eq!(st, 200, "{v}");
    let cred = pk.sign_in(&b.origin(), &v["options"]).unwrap();
    let (st, v) = b.call(
        "POST",
        "/auth/stepup/finish",
        &json!({ "credential": cred }),
    );
    assert_eq!(st, 200, "{v}");
    assert_eq!(needs_step_up(&svc, &b), Ok(()));
    // A code after it is accepted and audited, but doesn't overwrite the
    // key's step-up.
    f.advance(30);
    let (st, v) = b.call(
        "POST",
        "/auth/stepup/totp",
        &json!({ "code": code(&secret, svc.now()) }),
    );
    assert_eq!(st, 200, "{v}");
    assert_eq!(v["stepped_up"], true, "the key's step-up still counts: {v}");
    assert_eq!(needs_step_up(&svc, &b), Ok(()));
    assert_eq!(
        svc.read(|d| d
            .sessions
            .iter()
            .filter_map(|s| s.last_auth_kind)
            .collect::<Vec<_>>()),
        vec![AuthKind::Passkey],
    );
    let audited = svc.read(|d| {
        d.audit
            .iter()
            .filter(|e| e.event == "step_up" && e.detail == "authenticator app")
            .count()
    });
    assert_eq!(audited, 2, "both code step-ups are in the audit");
    // A fresh code sign-in is not a step-up either.
    f.advance(30);
    let mut fresh = Browser::new(&svc);
    let (st, v) = fresh.call(
        "POST",
        "/auth/totp",
        &json!({ "name": "MAIL1", "code": code(&secret, svc.now()) }),
    );
    assert_eq!(st, 200, "{v}");
    assert_eq!(needs_step_up(&svc, &fresh), Err((401, "reauth_required")));
    // Nor is a session whose credential kind is unknown (from before it
    // was recorded).
    let token = svc.test_sign_in("OLD1", Role::new("mail"));
    let old = format!("{TLS_COOKIE}={token}");
    assert_eq!(
        refused(require(
            &svc,
            &req(Listener::Public, Some(&old)),
            Need::StepUp
        )),
        (401, "reauth_required")
    );
}

#[test]
fn step_up_default_accepts_totp() {
    let f = capped();
    let (mut b, _, secret) = gone_stale(&f);
    assert_eq!(needs_step_up(&f.svc, &b), Err((401, "reauth_required")));
    let (st, v) = b.call(
        "POST",
        "/auth/stepup/totp",
        &json!({ "code": code(&secret, f.svc.now()) }),
    );
    assert_eq!(st, 200, "{v}");
    assert_eq!(v["stepped_up"], true, "{v}");
    assert_eq!(needs_step_up(&f.svc, &b), Ok(()));
    // A fresh code sign-in counts, and so does a session of unknown kind.
    f.advance(30);
    let mut c = Browser::new(&f.svc);
    assert_eq!(code_sign_in(&f, &mut c, "MAIL1", &secret).0, 200);
    assert_eq!(needs_step_up(&f.svc, &c), Ok(()));
    let token = f.svc.test_sign_in("OLD1", Role::new("mail"));
    let old = format!("{TLS_COOKIE}={token}");
    assert!(require(&f.svc, &req(Listener::Public, Some(&old)), Need::StepUp).is_ok());
}

/// The step-up routes that could turn a capped session into an admin's:
/// adding a passkey, re-enrolling, removing the admin's keys.
fn escalations(passkey_id: &str) -> Vec<(&'static str, String)> {
    vec![
        ("POST", "/auth/credentials/webauthn/begin".into()),
        ("POST", "/auth/reenrol".into()),
        ("DELETE", format!("/auth/credentials/{passkey_id}")),
    ]
}

#[test]
fn a_capped_session_steps_up_only_with_a_key() {
    let f = capped();
    let (mut home, mut pk, secret) = key_and_app_user(&f, "ADM1", "admin");
    // Its only passkey: what a code must never get to remove.
    let passkey_id = f.svc.read(|d| {
        let id = d.user_by_name("ADM1").unwrap().id;
        d.credentials_of(id)
            .find(|c| c.kind.name() == "passkey")
            .unwrap()
            .id
            .clone()
    });
    f.advance(30);
    let mut b = Browser::new(&f.svc);
    assert_eq!(code_sign_in(&f, &mut b, "ADM1", &secret).0, 200);
    // Right after the code sign-in: not stepped up.
    for (method, path) in escalations(&passkey_id) {
        let (st, v) = b.call(method, &path, &json!({}));
        assert_eq!(
            (st, error(&v)),
            (401, Some("reauth_required")),
            "fresh: {method} {path}: {v}"
        );
    }
    let (_, me) = b.call("GET", "/auth/me", &Value::Null);
    assert_eq!(me["stepped_up"], false, "{me}");
    // Nor after a right code at step-up.
    f.advance(30);
    let (st, v) = b.call(
        "POST",
        "/auth/stepup/totp",
        &json!({ "code": code(&secret, f.svc.now()) }),
    );
    assert_eq!(st, 200, "{v}");
    assert_eq!(v["stepped_up"], false, "{v}");
    for (method, path) in escalations(&passkey_id) {
        let (st, v) = b.call(method, &path, &json!({}));
        assert_eq!(
            (st, error(&v)),
            (401, Some("reauth_required")),
            "after a code: {method} {path}: {v}"
        );
    }
    // The admin's own key steps the capped session up (whoever holds it
    // could sign in uncapped anyway), and a code after it doesn't undo it.
    let (st, v) = b.call("POST", "/auth/stepup/begin", &json!({}));
    assert_eq!(st, 200, "{v}");
    let cred = pk.sign_in(&b.origin(), &v["options"]).unwrap();
    let (st, v) = b.call(
        "POST",
        "/auth/stepup/finish",
        &json!({ "credential": cred }),
    );
    assert_eq!(st, 200, "{v}");
    f.advance(30);
    let (st, v) = b.call(
        "POST",
        "/auth/stepup/totp",
        &json!({ "code": code(&secret, f.svc.now()) }),
    );
    assert_eq!((st, v["stepped_up"].as_bool()), (200, Some(true)), "{v}");
    let (st, v) = b.call("POST", "/auth/credentials/webauthn/begin", &json!({}));
    assert_eq!(st, 200, "{v}");
    // Still capped: the role is the session's for life.
    let (st, v) = b.call("GET", "/auth/users", &Value::Null);
    assert_eq!((st, error(&v)), (403, Some("admins_only")), "{v}");

    // The same admin signed in with a passkey is uncapped, and freshly
    // stepped up, so each of these goes through.
    let (_, me) = home.call("GET", "/auth/me", &Value::Null);
    assert_eq!(
        (me["capped"].as_bool(), me["stepped_up"].as_bool()),
        (Some(false), Some(true)),
        "{me}"
    );
    let (st, v) = home.call("POST", "/auth/credentials/webauthn/begin", &json!({}));
    assert_eq!(st, 200, "{v}");
    let (st, v) = home.call("POST", "/auth/reenrol", &json!({}));
    assert_eq!(st, 200, "{v}");
    let app_id = f.svc.read(|d| {
        let id = d.user_by_name("ADM1").unwrap().id;
        d.credentials_of(id)
            .find(|c| c.kind.name() == "totp")
            .unwrap()
            .id
            .clone()
    });
    let (st, v) = home.call("DELETE", &format!("/auth/credentials/{app_id}"), &json!({}));
    assert_eq!(st, 200, "{v}");
}
