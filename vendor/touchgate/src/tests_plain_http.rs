// touchgate — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-or-later

//! App codes over plain HTTP (`Settings::totp_over_plain_http`): the mesh
//! case, where a page cannot be encrypted. Only the code routes, the
//! invitation and the replacement-code routes answer there; every passkey
//! and management route still says `https_required`.

use serde_json::{Value, json};

use crate::http::{Listener, Req};
use crate::service::tests::Fixture;
use crate::tests_e2e::{Browser, invite};
use crate::tests_totp::{code, enrol_app};
use crate::totp;

const MESH: &str = "node.mesh";

fn on() -> Fixture {
    Fixture::with(|s| s.totp_over_plain_http = true)
}

/// A browser on the mesh: plain HTTP, the public listener.
fn mesh<'a>(f: &'a Fixture, ip: &'static str) -> Browser<'a> {
    let mut b = Browser::on(&f.svc, MESH);
    b.tls = false;
    b.ip = ip;
    b
}

/// One plain-HTTP POST with no cookie; the status, the body and the
/// `Set-Cookie` headers as sent.
fn raw_post(f: &Fixture, path: &str, body: &Value) -> (u16, Value, Vec<String>) {
    let bytes = serde_json::to_vec(body).unwrap();
    let req = Req {
        method: "POST",
        path,
        query: None,
        body: &bytes,
        host: Some(MESH),
        origin: Some("http://node.mesh"),
        content_type: Some("application/json"),
        sec_fetch_site: Some("same-origin"),
        cookie: None,
        user_agent: Some("SoftBrowser/1.0"),
        peer: Some("203.0.113.9:40000".parse().unwrap()),
        forwarded_for: None,
        forwarded_proto: None,
        forwarded: None,
        listener: Listener::Public,
        tls: false,
    };
    let resp = crate::handle(&f.svc, &req).expect("an /auth route");
    let v: Value = serde_json::from_slice(&resp.body).unwrap_or(Value::Null);
    let cookies = resp
        .headers
        .iter()
        .filter(|(k, _)| k == "Set-Cookie")
        .map(|(_, v)| v.clone())
        .collect();
    (resp.status, v, cookies)
}

fn error(v: &Value) -> Option<&str> {
    v["error"].as_str()
}

#[test]
fn totp_sign_in_over_plain_http_works_when_enabled() {
    let f = on();
    let secret = enrol_app(&f, "MESH1", "viewer");
    f.advance(30);
    let (st, v, cookies) = raw_post(
        &f,
        "/auth/totp",
        &json!({ "name": "MESH1", "code": code(&secret, f.svc.now()) }),
    );
    assert_eq!(st, 200, "{v}");
    let session = cookies
        .iter()
        .find(|c| c.starts_with("astar_session="))
        .unwrap_or_else(|| panic!("the plain session cookie: {cookies:?}"));
    assert!(!session.contains("Secure"), "{session}");
    assert!(
        !cookies.iter().any(|c| c.starts_with("__Host-")),
        "{cookies:?}"
    );
}

#[test]
fn totp_sign_in_over_plain_http_refused_by_default() {
    let f = Fixture::new();
    let secret = enrol_app(&f, "MESH2", "viewer");
    f.advance(30);
    let (st, v, cookies) = raw_post(
        &f,
        "/auth/totp",
        &json!({ "name": "MESH2", "code": code(&secret, f.svc.now()) }),
    );
    assert_eq!((st, error(&v)), (403, Some("https_required")), "{v}");
    assert_eq!(cookies, Vec::<String>::new());
}

#[test]
fn every_passkey_route_still_refused_over_plain_http() {
    let f = on();
    let mut b = mesh(&f, "203.0.113.9:40000");
    for path in [
        "/passkey/begin",
        "/passkey/finish",
        "/key/begin",
        "/key/finish",
        "/invite/begin",
        "/invite/finish",
        "/credentials/webauthn/begin",
        "/credentials/webauthn/finish",
        "/stepup/begin",
        "/stepup/finish",
        "/reenrol",
        "/invites",
        "/sessions/others/revoke",
    ] {
        let (st, v) = b.call("POST", &format!("/auth{path}"), &json!({ "name": "X" }));
        assert_eq!(
            (st, error(&v)),
            (403, Some("https_required")),
            "{path}: {v}"
        );
    }
    for path in ["/sessions", "/users", "/audit", "/invites"] {
        let (st, v) = b.call("GET", &format!("/auth{path}"), &Value::Null);
        assert_eq!(
            (st, error(&v)),
            (403, Some("https_required")),
            "{path}: {v}"
        );
    }
    // Your own methods list reads over plain HTTP (it needs a session);
    // removing one does not.
    let (st, v) = b.call("GET", "/auth/credentials", &Value::Null);
    assert_eq!((st, error(&v)), (401, Some("signin_required")), "{v}");
    let (st, v) = b.call("DELETE", "/auth/credentials/x", &json!({}));
    assert_eq!((st, error(&v)), (403, Some("https_required")), "{v}");
}

#[test]
fn a_signed_in_mesh_user_reaches_only_the_allowed_routes() {
    let f = on();
    let token = invite(&f.svc, &json!({ "role": "viewer" }));
    let mut b = mesh(&f, "203.0.113.9:40000");
    let (st, v) = b.call(
        "POST",
        "/auth/invite/totp/begin",
        &json!({ "token": token, "name": "MESH3" }),
    );
    assert_eq!(st, 200, "{v}");
    let secret = v["secret"].as_str().unwrap().to_string();
    let (st, v) = b.call(
        "POST",
        "/auth/invite/totp/finish",
        &json!({ "code": code(&secret, f.svc.now()) }),
    );
    assert_eq!(st, 200, "{v}");
    let (st, v) = b.call("GET", "/auth/me", &Value::Null);
    assert_eq!((st, v["name"].as_str()), (200, Some("MESH3")), "{v}");
    // Signed in: their own methods list reads, without key material.
    let (st, v) = b.call("GET", "/auth/credentials", &Value::Null);
    assert_eq!(st, 200, "{v}");
    let list = v["credentials"].as_array().unwrap();
    assert_eq!(list.len(), 1, "{v}");
    assert_eq!(list[0]["kind"], "totp");
    assert!(!v.to_string().contains(&secret), "no secret in the list");
    // With a fresh credential the management routes still say HTTPS,
    // whoever asks.
    let cred = list[0]["id"].as_str().unwrap().to_string();
    let remove = format!("/credentials/{cred}");
    let rename = format!("/credentials/{cred}/rename");
    for (m, path) in [
        ("DELETE", remove.as_str()),
        ("POST", rename.as_str()),
        ("GET", "/sessions"),
        ("POST", "/reenrol"),
        ("POST", "/credentials/webauthn/begin"),
    ] {
        let (st, v) = b.call(m, &format!("/auth{path}"), &json!({}));
        assert_eq!(
            (st, error(&v)),
            (403, Some("https_required")),
            "{path}: {v}"
        );
    }
    let (st, _) = b.call("POST", "/auth/signout", &json!({}));
    assert_eq!(st, 200);
    assert_eq!(b.call("GET", "/auth/me", &Value::Null).0, 401);
}

#[test]
fn status_over_plain_http() {
    let f = on();
    let mut b = mesh(&f, "203.0.113.9:40000");
    let (st, v) = b.call("GET", "/auth/status", &Value::Null);
    assert_eq!(st, 200);
    assert_eq!(
        (v["signin"].as_bool(), v["plain_http"].as_bool()),
        (Some(true), Some(true)),
        "{v}"
    );

    let off = Fixture::new();
    let mut b = Browser::on(&off.svc, MESH);
    b.tls = false;
    let (st, v) = b.call("GET", "/auth/status", &Value::Null);
    assert_eq!(st, 200);
    assert_eq!(v["signin"].as_bool(), Some(false), "{v}");
    assert_eq!(v["reason"].as_str(), Some("https_required"), "{v}");
    assert!(v.get("plain_http").is_none(), "unchanged when off: {v}");

    // Over HTTPS nothing changes with the setting on.
    let (st, v) = Browser::new(&f.svc).call("GET", "/auth/status", &Value::Null);
    assert_eq!((st, v["signin"].as_bool()), (200, Some(true)));
    assert!(v.get("plain_http").is_none(), "{v}");
}

#[test]
fn invite_enrols_an_app_code_over_plain_http() {
    let f = on();
    let token = invite(&f.svc, &json!({ "role": "viewer" }));
    let mut b = mesh(&f, "203.0.113.9:40000");
    let (st, v) = b.call("POST", "/auth/invite/info", &json!({ "token": token }));
    assert_eq!(st, 200, "{v}");
    assert_eq!(v["app_allowed"].as_bool(), Some(true), "{v}");
    let (st, v) = b.call(
        "POST",
        "/auth/invite/totp/begin",
        &json!({ "token": token, "name": "MESH4" }),
    );
    assert_eq!(st, 200, "{v}");
    assert!(b.jar.contains_key("astar_ceremony"), "{:?}", b.jar);
    let secret = v["secret"].as_str().unwrap().to_string();
    let (st, v) = b.call(
        "POST",
        "/auth/invite/totp/finish",
        &json!({ "code": code(&secret, f.svc.now()) }),
    );
    assert_eq!(st, 200, "{v}");
    assert!(b.jar.contains_key("astar_session"), "{:?}", b.jar);
    let (st, v) = b.call("GET", "/auth/me", &Value::Null);
    assert_eq!((st, v["role"].as_str()), (200, Some("viewer")), "{v}");
}

#[test]
fn admin_invite_refused_over_plain_http() {
    let f = on();
    let mut b = mesh(&f, "203.0.113.9:40000");
    // A role invite read, a role invite begun, and a link that adds a
    // method to an existing admin: each ends at an admin.
    let read = invite(&f.svc, &json!({ "role": "admin" }));
    let begun = invite(&f.svc, &json!({ "role": "admin" }));
    let boss = f.svc.read(|d| d.user_by_name("BOSS").unwrap().id);
    let relink = invite(&f.svc, &json!({ "user_id": boss.to_string() }));
    let (st, v) = b.call("POST", "/auth/invite/info", &json!({ "token": read }));
    assert_eq!(
        (st, error(&v)),
        (403, Some("admin_invite_needs_https")),
        "{v}"
    );
    assert!(v["message"].as_str().unwrap().contains("new link"), "{v}");
    let (st, v) = b.call(
        "POST",
        "/auth/invite/totp/begin",
        &json!({ "token": begun, "name": "MESHADM" }),
    );
    assert_eq!(
        (st, error(&v)),
        (403, Some("admin_invite_needs_https")),
        "{v}"
    );
    let (st, v) = b.call("POST", "/auth/invite/info", &json!({ "token": relink }));
    assert_eq!(
        (st, error(&v)),
        (403, Some("admin_invite_needs_https")),
        "{v}"
    );
    // Each token crossed the network in the clear, so each was withdrawn:
    // copied, it no longer works over HTTPS either.
    for token in [&read, &begun, &relink] {
        let mut tls = Browser::new(&f.svc);
        let (st, v) = tls.call("POST", "/auth/invite/info", &json!({ "token": token }));
        assert_eq!((st, error(&v)), (410, Some("invite_revoked")), "{v}");
        let (st, v) = tls.call(
            "POST",
            "/auth/invite/begin",
            &json!({ "token": token, "name": "THIEF", "kind": "passkey" }),
        );
        assert_eq!(st, 410, "{v}");
    }
    let audited = f.svc.read(|d| {
        d.audit
            .iter()
            .filter(|e| e.event == "invite_revoke" && e.detail.contains("plain HTTP"))
            .count()
    });
    assert_eq!(audited, 3);
    assert!(f.svc.read(|d| d.user_by_name("MESHADM").is_none()));
    let stored =
        std::fs::read_to_string(crate::store::store_path(&f.svc.settings.state_dir)).unwrap();
    for token in [&read, &begun, &relink] {
        assert!(!stored.contains(token.as_str()), "no token in the store");
    }
}

#[test]
fn an_admin_invite_over_plain_http_is_untouched_with_the_setting_off() {
    let f = Fixture::new();
    let token = invite(&f.svc, &json!({ "role": "admin" }));
    let mut b = Browser::on(&f.svc, MESH);
    b.tls = false;
    let (st, v) = b.call("POST", "/auth/invite/info", &json!({ "token": token }));
    assert_eq!(st, 200, "as before: {v}");
    let (st, v) =
        Browser::new(&f.svc).call("POST", "/auth/invite/info", &json!({ "token": token }));
    assert_eq!(st, 200, "{v}");
}

#[test]
fn an_admin_cannot_add_an_app_code_over_plain_http() {
    let f = on();
    // An admin session carried over plain HTTP (how it got there doesn't
    // matter: the stored role is what counts).
    let token = f.svc.test_sign_in("BOSS", crate::service::tests::admin());
    let mut boss = mesh(&f, "203.0.113.9:40000");
    boss.jar.insert("astar_session".to_string(), token);
    let (st, v) = boss.call("POST", "/auth/credentials/totp/begin", &json!({}));
    assert_eq!((st, error(&v)), (403, Some("admin_needs_https")), "{v}");

    // A viewer signed in over the mesh, then promoted: the stored role. With
    // no `totp_session_role` the promotion ends the plain session outright
    // (see `a_plain_session_promoted_to_admin_without_a_cap_ends`), so this
    // half runs with a cap, where the session lives on, capped.
    let f = Fixture::with(|s| {
        s.totp_over_plain_http = true;
        s.totp_session_role = Some("viewer".into());
    });
    let invited = invite(&f.svc, &json!({ "role": "viewer" }));
    let mut riser = mesh(&f, "203.0.113.10:40000");
    let (_, v) = riser.call(
        "POST",
        "/auth/invite/totp/begin",
        &json!({ "token": invited, "name": "RISER" }),
    );
    let secret = v["secret"].as_str().unwrap().to_string();
    let (st, _) = riser.call(
        "POST",
        "/auth/invite/totp/finish",
        &json!({ "code": code(&secret, f.svc.now()) }),
    );
    assert_eq!(st, 200);
    // Begun as a viewer, promoted before it finishes.
    let (st, v) = riser.call("POST", "/auth/credentials/totp/begin", &json!({}));
    assert_eq!(st, 200, "{v}");
    let second = v["secret"].as_str().unwrap().to_string();
    f.svc
        .mutate(|d| {
            let id = d.user_by_name("RISER").unwrap().id;
            d.user_mut(id).unwrap().role = crate::service::tests::admin();
            Ok(())
        })
        .unwrap();
    let (st, v) = riser.call(
        "POST",
        "/auth/credentials/totp/finish",
        &json!({ "code": code(&second, f.svc.now()) }),
    );
    assert_eq!((st, error(&v)), (403, Some("admin_needs_https")), "{v}");
    let (st, v) = riser.call("POST", "/auth/credentials/totp/begin", &json!({}));
    assert_eq!((st, error(&v)), (403, Some("admin_needs_https")), "{v}");
    let n = f.svc.read(|d| {
        let id = d.user_by_name("RISER").unwrap().id;
        d.credentials_of(id).count()
    });
    assert_eq!(n, 1);
}

#[test]
fn a_cross_origin_code_over_plain_http_is_refused() {
    let f = on();
    let secret = enrol_app(&f, "XORIG", "viewer");
    f.advance(30);
    let bytes = serde_json::to_vec(&json!({ "name": "XORIG", "code": code(&secret, f.svc.now()) }))
        .unwrap();
    let req = Req {
        method: "POST",
        path: "/auth/totp",
        query: None,
        body: &bytes,
        host: Some(MESH),
        origin: Some("http://evil.mesh"),
        content_type: Some("application/json"),
        sec_fetch_site: Some("cross-site"),
        cookie: None,
        user_agent: Some("SoftBrowser/1.0"),
        peer: Some("203.0.113.9:40000".parse().unwrap()),
        forwarded_for: None,
        forwarded_proto: None,
        forwarded: None,
        listener: Listener::Public,
        tls: false,
    };
    let resp = crate::handle(&f.svc, &req).unwrap();
    let v: Value = serde_json::from_slice(&resp.body).unwrap();
    assert_eq!((resp.status, error(&v)), (403, Some("cross_origin")), "{v}");
    assert!(!resp.headers.iter().any(|(k, _)| k == "Set-Cookie"));
}

#[test]
fn replacement_app_code_over_plain_http() {
    let f = on();
    let token = invite(&f.svc, &json!({ "role": "viewer" }));
    let mut b = mesh(&f, "203.0.113.9:40000");
    let (_, v) = b.call(
        "POST",
        "/auth/invite/totp/begin",
        &json!({ "token": token, "name": "MESH5" }),
    );
    let first = v["secret"].as_str().unwrap().to_string();
    let (st, v) = b.call(
        "POST",
        "/auth/invite/totp/finish",
        &json!({ "code": code(&first, f.svc.now()) }),
    );
    assert_eq!(st, 200, "{v}");
    // Past the step-up window, adding a code asks for a fresh one first,
    // as it does over HTTPS.
    f.advance(f.svc.settings.step_up_secs + 30);
    let (st, v) = b.call("POST", "/auth/credentials/totp/begin", &json!({}));
    assert_eq!((st, error(&v)), (401, Some("reauth_required")), "{v}");
    let (st, v) = b.call(
        "POST",
        "/auth/stepup/totp",
        &json!({ "code": code(&first, f.svc.now()) }),
    );
    assert_eq!(st, 200, "{v}");
    let (st, v) = b.call("POST", "/auth/credentials/totp/begin", &json!({}));
    assert_eq!(st, 200, "{v}");
    let second = v["secret"].as_str().unwrap().to_string();
    let (st, v) = b.call(
        "POST",
        "/auth/credentials/totp/finish",
        &json!({ "code": code(&second, f.svc.now()), "nickname": "New phone" }),
    );
    assert_eq!(st, 200, "{v}");
    let n = f.svc.read(|d| {
        let id = d.user_by_name("MESH5").unwrap().id;
        d.credentials_of(id).count()
    });
    assert_eq!(n, 2);
}

#[test]
fn replacement_app_code_from_an_admins_link_over_plain_http() {
    let f = on();
    let secret = enrol_app(&f, "MESH6", "viewer");
    let id = f.svc.read(|d| d.user_by_name("MESH6").unwrap().id);
    // The phone is lost: an admin makes a link that adds a method.
    let token = invite(&f.svc, &json!({ "user_id": id.to_string() }));
    let mut b = mesh(&f, "203.0.113.9:40000");
    let (st, v) = b.call("POST", "/auth/invite/info", &json!({ "token": token }));
    assert_eq!((st, v["for_user"].as_str()), (200, Some("MESH6")), "{v}");
    let (st, v) = b.call(
        "POST",
        "/auth/invite/totp/begin",
        &json!({ "token": token }),
    );
    assert_eq!(st, 200, "{v}");
    let fresh = v["secret"].as_str().unwrap().to_string();
    assert_ne!(fresh, secret);
    f.advance(30);
    let (st, v) = b.call(
        "POST",
        "/auth/invite/totp/finish",
        &json!({ "code": code(&fresh, f.svc.now()) }),
    );
    assert_eq!((st, v["name"].as_str()), (200, Some("MESH6")), "{v}");
    assert_eq!(f.svc.read(|d| d.credentials_of(id).count()), 2);
}

#[test]
fn plain_http_lockout_still_per_source() {
    let f = on();
    let token = invite(&f.svc, &json!({ "role": "viewer" }));
    // Enrolled from home, which is then trusted.
    let mut home = mesh(&f, "198.51.100.20:5000");
    let (_, v) = home.call(
        "POST",
        "/auth/invite/totp/begin",
        &json!({ "token": token, "name": "MESH7" }),
    );
    let secret = v["secret"].as_str().unwrap().to_string();
    let (st, v) = home.call(
        "POST",
        "/auth/invite/totp/finish",
        &json!({ "code": code(&secret, f.svc.now()) }),
    );
    assert_eq!(st, 200, "{v}");
    let attempt = |ip: &'static str, c: &str| {
        mesh(&f, ip).call("POST", "/auth/totp", &json!({ "name": "MESH7", "code": c }))
    };
    for _ in 0..totp::FAILURES_PER_LOCKOUT {
        assert_eq!(attempt("203.0.113.50:1", "000000").0, 401);
    }
    f.advance(30);
    let (st, v) = attempt("203.0.113.50:1", &code(&secret, f.svc.now()));
    assert_eq!((st, error(&v)), (429, Some("too_many_codes")), "{v}");
    // Home is not held back by the stranger's failures.
    let (st, v) = attempt("198.51.100.20:5001", "000000");
    assert_eq!((st, error(&v)), (401, Some("bad_code")), "{v}");
    let (st, v) = attempt("198.51.100.20:5001", &code(&secret, f.svc.now()));
    assert_eq!(st, 200, "{v}");
}

#[test]
fn plain_http_unknown_names_are_decoys() {
    let f = on();
    for _ in 0..totp::FAILURES_PER_LOCKOUT {
        let (st, v) = mesh(&f, "203.0.113.60:1").call(
            "POST",
            "/auth/totp",
            &json!({ "name": "NOBODY", "code": "123456" }),
        );
        assert_eq!((st, error(&v)), (401, Some("bad_code")), "{v}");
    }
    let (st, v) = mesh(&f, "203.0.113.60:1").call(
        "POST",
        "/auth/totp",
        &json!({ "name": "NOBODY", "code": "123456" }),
    );
    assert_eq!((st, error(&v)), (429, Some("too_many_codes")), "{v}");
}

#[test]
fn the_pages_carry_a_hidden_plain_http_warning() {
    let f = on();
    for name in ["signin", "invite"] {
        let body = &f.svc.pages.get(name).unwrap().body;
        assert!(
            body.contains(r#"id="plain-http" hidden"#),
            "{name} has the warning, hidden until its script shows it"
        );
        assert!(
            body.contains(
                "This connection isn't encrypted. Anyone on the network can watch this \
                 session and take it over.</p>"
            ),
            "{name}"
        );
        // True in every configuration: no promise of limited rights, which
        // hold only for a capped session.
        assert!(!body.contains("give limited rights"), "{name}");
    }
    for js in ["signin.js", "invite.js"] {
        let body = &f.svc.pages.get(js).unwrap().body;
        assert!(body.contains("location.protocol"), "{js}");
        assert!(body.contains("plain-http"), "{js}");
    }
}

/// A plain-HTTP request on the public listener from `peer` naming `host`.
fn plain_from(
    f: &Fixture,
    method: &'static str,
    path: &'static str,
    host: &'static str,
    peer: &'static str,
) -> (u16, Value) {
    let bytes = if method == "GET" {
        Vec::new()
    } else {
        b"{}".to_vec()
    };
    let req = Req {
        method,
        path,
        query: None,
        body: &bytes,
        host: Some(host),
        origin: None,
        content_type: Some("application/json"),
        sec_fetch_site: Some("same-origin"),
        cookie: None,
        user_agent: Some("SoftBrowser/1.0"),
        peer: Some(peer.parse().unwrap()),
        forwarded_for: None,
        forwarded_proto: None,
        forwarded: None,
        listener: Listener::Public,
        tls: false,
    };
    let resp = crate::handle(&f.svc, &req).expect("an /auth route");
    (
        resp.status,
        serde_json::from_slice(&resp.body).unwrap_or(Value::Null),
    )
}

/// `Host: localhost` is the client's to send: from a mesh peer it is still
/// plain HTTP across a network, with the setting on or off.
#[test]
fn a_spoofed_localhost_host_is_still_plain_http() {
    for f in [on(), Fixture::new()] {
        for host in ["localhost", "localhost:8080"] {
            let (st, v) = plain_from(&f, "POST", "/auth/passkey/begin", host, "203.0.113.9:1");
            assert_eq!(
                (st, error(&v)),
                (403, Some("https_required")),
                "{host}: {v}"
            );
            let (st, v) = plain_from(&f, "GET", "/auth/status", host, "203.0.113.9:1");
            assert_eq!(st, 200);
            assert_eq!(
                v["signin"].as_bool(),
                Some(f.svc.settings.totp_over_plain_http),
                "{v}"
            );
        }
    }
    let (st, v) = plain_from(&on(), "GET", "/auth/sessions", "localhost", "203.0.113.9:1");
    assert_eq!((st, error(&v)), (403, Some("https_required")), "{v}");
}

/// A real `localhost` page, from a loopback peer, still signs in over plain
/// HTTP as it always has.
#[test]
fn a_real_localhost_page_still_works() {
    for f in [on(), Fixture::new()] {
        for peer in ["127.0.0.1:5000", "[::1]:5000"] {
            let (st, v) = plain_from(&f, "POST", "/auth/passkey/begin", "localhost:8080", peer);
            assert_eq!(st, 200, "{peer}: {v}");
            let (st, v) = plain_from(&f, "GET", "/auth/status", "localhost", peer);
            assert_eq!((st, v["signin"].as_bool()), (200, Some(true)), "{v}");
            assert!(v.get("plain_http").is_none(), "{v}");
        }
    }
}

/// `invite/info` takes any token from anyone: only a live admin invite is
/// worth a store write. Any other token over plain HTTP leaves `auth.json`
/// as it was, byte for byte and untouched on disk.
#[test]
fn a_plain_http_invite_read_that_withdraws_nothing_writes_nothing() {
    let f = on();
    let viewer = invite(&f.svc, &json!({ "role": "viewer" }));
    let path = crate::store::store_path(&f.svc.settings.state_dir);
    let before = (
        std::fs::read(&path).unwrap(),
        std::fs::metadata(&path).unwrap().modified().unwrap(),
    );
    std::thread::sleep(std::time::Duration::from_millis(20));
    let mut b = mesh(&f, "203.0.113.9:40000");
    let unknown = crate::session::new_token();
    let (st, v) = b.call("POST", "/auth/invite/info", &json!({ "token": unknown }));
    assert_eq!((st, error(&v)), (404, Some("invite_unknown")), "{v}");
    let (st, v) = b.call("POST", "/auth/invite/info", &json!({ "token": viewer }));
    assert_eq!(st, 200, "{v}");
    let after = (
        std::fs::read(&path).unwrap(),
        std::fs::metadata(&path).unwrap().modified().unwrap(),
    );
    assert!(before == after, "auth.json was rewritten");
}

/// A store that can't be trusted disables sign-in; reading an invite over
/// plain HTTP still answers as a read did (nothing to find), not 503.
#[test]
fn a_plain_http_invite_read_on_a_disabled_store_is_still_a_read() {
    let dir = tempfile::tempdir().unwrap();
    let path = crate::store::store_path(dir.path());
    std::fs::write(&path, b"{\"version\": 9}").unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600)).unwrap();
    }
    let mut settings = crate::service::tests::astar_settings(dir.path());
    settings.totp_over_plain_http = true;
    let svc = crate::AuthService::open(settings);
    assert!(svc.disabled().is_some());
    let token = crate::session::new_token();
    let mut b = Browser::on(&svc, MESH);
    b.tls = false;
    let (st, v) = b.call("POST", "/auth/invite/info", &json!({ "token": token }));
    assert_eq!((st, error(&v)), (404, Some("invite_unknown")), "{v}");
    let (st_tls, _) =
        Browser::new(&svc).call("POST", "/auth/invite/info", &json!({ "token": token }));
    assert_eq!(st_tls, st, "the same answer as over HTTPS");
}

/// Make `name` an admin, as an admin promoting them would.
fn promote(f: &Fixture, name: &str) {
    f.svc
        .mutate(|d| {
            let id = d.user_by_name(name).unwrap().id;
            d.user_mut(id).unwrap().role = crate::service::tests::admin();
            Ok(())
        })
        .unwrap();
}

/// The keyless admin (app codes only, an admin from before admins needed a
/// key): with no `totp_session_role` there is nothing to cap their session
/// to, so over plain HTTP their code is refused rather than signing in a
/// full admin whose cookie crossed the network in the clear.
#[test]
fn a_keyless_admin_code_sign_in_over_plain_http_is_refused() {
    let f = on();
    let secret = enrol_app(&f, "KEYLESS", "viewer");
    promote(&f, "KEYLESS");
    f.advance(30);
    let now_code = code(&secret, f.svc.now());
    // A wrong code answers as it does for anyone.
    let (st, v, _) = raw_post(
        &f,
        "/auth/totp",
        &json!({ "name": "KEYLESS", "code": "000000" }),
    );
    assert_eq!((st, error(&v)), (401, Some("bad_code")), "{v}");
    let sessions = f.svc.read(|d| d.sessions.len());
    let (st, v, cookies) = raw_post(
        &f,
        "/auth/totp",
        &json!({ "name": "KEYLESS", "code": now_code }),
    );
    assert_eq!((st, error(&v)), (403, Some("admin_needs_https")), "{v}");
    assert!(v["message"].as_str().unwrap().contains("HTTPS"), "{v}");
    assert_eq!(cookies, Vec::<String>::new());
    assert_eq!(f.svc.read(|d| d.sessions.len()), sessions, "no session");
    let audited = f.svc.read(|d| {
        d.audit.iter().any(|e| {
            e.event == "sign_in_failed"
                && e.user.as_deref() == Some("KEYLESS")
                && e.detail.contains("plain HTTP")
        })
    });
    assert!(audited, "the refusal is audited");
    // The code crossed in the clear, so its step is spent: replayed over
    // HTTPS it no longer works.
    let mut tls = Browser::new(&f.svc);
    let (st, v) = tls.call(
        "POST",
        "/auth/totp",
        &json!({ "name": "KEYLESS", "code": now_code }),
    );
    assert_eq!((st, error(&v)), (401, Some("bad_code")), "{v}");
    // Over HTTPS, the next code signs them in as before: a full admin.
    f.advance(30);
    let (st, v) = tls.call(
        "POST",
        "/auth/totp",
        &json!({ "name": "KEYLESS", "code": code(&secret, f.svc.now()) }),
    );
    assert_eq!(st, 200, "{v}");
    assert_eq!(
        (
            v["role"].as_str(),
            v["admin"].as_bool(),
            v["capped"].as_bool()
        ),
        (Some("admin"), Some(true), Some(false)),
        "{v}"
    );
}

/// With `totp_session_role` set the same sign-in is capped, as before.
#[test]
fn a_keyless_admin_code_sign_in_over_plain_http_is_capped_with_a_session_role() {
    let f = Fixture::with(|s| {
        s.totp_over_plain_http = true;
        s.totp_session_role = Some("viewer".into());
    });
    let secret = enrol_app(&f, "KEYLESS", "viewer");
    promote(&f, "KEYLESS");
    f.advance(30);
    let (st, v, _) = raw_post(
        &f,
        "/auth/totp",
        &json!({ "name": "KEYLESS", "code": code(&secret, f.svc.now()) }),
    );
    assert_eq!(st, 200, "{v}");
    assert_eq!(
        (
            v["role"].as_str(),
            v["admin"].as_bool(),
            v["capped"].as_bool()
        ),
        (Some("viewer"), Some(false), Some(true)),
        "{v}"
    );
}

/// A plain-HTTP session whose user becomes an admin, with no cap to fall
/// back on, ends rather than acting as an admin.
#[test]
fn a_plain_session_promoted_to_admin_without_a_cap_ends() {
    let f = on();
    let secret = enrol_app(&f, "RISER2", "viewer");
    f.advance(30);
    let mut b = mesh(&f, "203.0.113.11:40000");
    let (st, v) = b.call(
        "POST",
        "/auth/totp",
        &json!({ "name": "RISER2", "code": code(&secret, f.svc.now()) }),
    );
    assert_eq!(st, 200, "{v}");
    let (st, _) = b.call("GET", "/auth/me", &Value::Null);
    assert_eq!(st, 200);
    promote(&f, "RISER2");
    let (st, v) = b.call("GET", "/auth/me", &Value::Null);
    assert_eq!(st, 401, "{v}");
}

/// A rate-limited plain-HTTP attempt to begin an admin invite still
/// withdraws it: the token crossed the network whatever the answer.
#[test]
fn a_rate_limited_admin_invite_over_plain_http_is_still_withdrawn() {
    let f = on();
    let token = invite(&f.svc, &json!({ "role": "admin" }));
    let mut b = mesh(&f, "203.0.113.12:40000");
    // Spend the begin budget on viewer invites until it says 429.
    let mut limited = false;
    for i in 0..200 {
        let other = invite(&f.svc, &json!({ "role": "viewer" }));
        let (st, _) = b.call(
            "POST",
            "/auth/invite/totp/begin",
            &json!({ "token": other, "name": format!("FILL{i}") }),
        );
        if st == 429 {
            limited = true;
            break;
        }
    }
    assert!(limited, "begin is rate-limited");
    let (st, v) = b.call(
        "POST",
        "/auth/invite/totp/begin",
        &json!({ "token": token, "name": "MESHADM" }),
    );
    assert_eq!(
        (st, error(&v)),
        (403, Some("admin_invite_needs_https")),
        "{v}"
    );
    let (st, v) =
        Browser::new(&f.svc).call("POST", "/auth/invite/info", &json!({ "token": token }));
    assert_eq!((st, error(&v)), (410, Some("invite_revoked")), "{v}");
}
