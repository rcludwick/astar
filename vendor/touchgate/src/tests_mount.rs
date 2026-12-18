// touchgate — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Sign-in under mounts other than astar's: pages at `/account`, the API
//! at `/api/auth`. Nothing in the pages, their scripts or the API answers
//! may still point at `/admin/` or `/auth/`.

use serde_json::json;

use crate::http::Listener;
use crate::service::tests::{Fixture, admin, req};
use crate::settings::Mounts;
use crate::tests_e2e::{Browser, HOST, passkey, redeem, sign_in_discoverable};

const PAGES: &str = "/account";
const API: &str = "/api/auth";

fn custom() -> Fixture {
    Fixture::with(|s| {
        s.mounts = Mounts {
            pages: PAGES.into(),
            api: API.into(),
        };
    })
}

fn api(path: &str) -> String {
    format!("{API}{path}")
}

#[test]
fn custom_mount_full_sign_in() {
    let f = custom();
    // An admin makes the invite; its link is under the pages' mount.
    let mut boss = Browser::new(&f.svc);
    let token = f.svc.test_sign_in("BOSS", admin());
    boss.jar.insert("__Host-astar_session".into(), token);
    let (st, v) = boss.call("POST", &api("/invites"), &json!({ "role": "admin" }));
    assert_eq!(st, 200, "{v}");
    let link = v["link"].as_str().unwrap();
    assert!(
        link.starts_with(&format!("https://{HOST}{PAGES}/invite#")),
        "{link}"
    );
    let token = link.split_once('#').unwrap().1.to_string();

    // Redeem it with a passkey, through the API's mount.
    let mut b = Browser::new(&f.svc);
    let (st, info) = b.call("POST", &api("/invite/info"), &json!({ "token": token }));
    assert_eq!(st, 200, "{info}");
    let mut pk = passkey();
    let (st, v, reg) = redeem_at(&mut b, &mut pk, &token);
    assert_eq!(st, 200, "{v}");
    let (st, me) = b.call("GET", &api("/me"), &json!({}));
    assert_eq!((st, me["name"].as_str()), (200, Some("W1ABC")), "{me}");

    // Sign out, then back in with the passkey button.
    assert_eq!(b.call("POST", &api("/signout"), &json!({})).0, 200);
    assert_eq!(b.call("GET", &api("/me"), &json!({})).0, 401);
    let user = f.svc.read(|d| d.user_by_name("W1ABC").unwrap().id);
    let raw_id = serde_json::to_value(reg.unwrap().raw_id).unwrap();
    let (st, v) = sign_in_discoverable_at(&mut b, &mut pk, &raw_id, user.as_bytes());
    assert_eq!(st, 200, "{v}");
    assert_eq!(b.call("GET", &api("/me"), &json!({})).0, 200);

    // astar's paths are nobody's here.
    let mut r = req(Listener::Public, None);
    r.path = "/auth/me";
    assert!(crate::handle(&f.svc, &r).is_none(), "/auth/me is not ours");
    r.path = "/admin/signin";
    assert!(
        crate::handle(&f.svc, &r).is_none(),
        "/admin/signin is not ours"
    );
}

/// [`redeem`] with the API under [`API`]: the helper calls astar's paths,
/// so the browser rewrites them.
fn redeem_at(
    b: &mut Browser<'_>,
    pk: &mut crate::soft_authenticator::SoftAuthenticator,
    token: &str,
) -> (
    u16,
    serde_json::Value,
    Option<webauthn_rs::prelude::RegisterPublicKeyCredential>,
) {
    b.prefix = Some(("/auth/", "/api/auth/"));
    let out = redeem(b, pk, token, "W1ABC", "passkey");
    b.prefix = None;
    out
}

fn sign_in_discoverable_at(
    b: &mut Browser<'_>,
    pk: &mut crate::soft_authenticator::SoftAuthenticator,
    cred_id: &serde_json::Value,
    user_handle: &[u8],
) -> (u16, serde_json::Value) {
    b.prefix = Some(("/auth/", "/api/auth/"));
    let out = sign_in_discoverable(b, pk, cred_id, user_handle);
    b.prefix = None;
    out
}

#[test]
fn custom_mount_pages_have_no_default_paths() {
    let f = custom();
    let names = [
        "signin",
        "signin.js",
        "invite",
        "invite.js",
        "account",
        "account.js",
        "users",
        "users.js",
        "auth.js",
        "auth.css",
    ];
    for name in names {
        let path = format!("{PAGES}/{name}");
        let mut r = req(Listener::Public, None);
        r.path = &path;
        let resp = crate::handle(&f.svc, &r).unwrap_or_else(|| panic!("{path} served"));
        assert_eq!(resp.status, 200, "{path}");
        let body = String::from_utf8(resp.body).unwrap();
        for bad in ["\"/admin/", "\"/auth/", "\"/admin\"", "\"/auth\""] {
            assert!(!body.contains(bad), "{path} still names {bad}");
        }
        assert!(!body.contains("{{"), "{path} has a placeholder left");
    }
    // The pages name the custom mounts instead.
    let signin = &f.svc.pages.get("signin").unwrap().body;
    assert!(signin.contains(&format!("<meta name=\"tg-api\" content=\"{API}\">")));
    let auth = &f.svc.pages.get("auth.js").unwrap().body;
    assert!(auth.contains(&format!("\"{API}\"")) && auth.contains(&format!("\"{PAGES}\"")));
}

#[test]
fn safe_next_refuses_under_custom_mount() {
    let f = custom();
    let s = &f.svc.settings;
    for ok in ["/", "/account/", "/account/users"] {
        assert!(crate::require::safe_next(s, ok), "{ok}");
    }
    for bad in [
        "//evil",
        "/account/../x",
        "/account//evil",
        "https://evil.example/",
        "/\\evil",
        "/admin/",
        "/accounts",
        "/api/auth/me",
    ] {
        assert!(!crate::require::safe_next(s, bad), "{bad}");
    }
}

/// The JSON field names an app's pages and clients read: `realm` (not a
/// node's name) and `admin` (not astar's old spelling).
#[test]
fn renamed_json_fields_are_pinned() {
    let f = Fixture::with(|s| s.realm_label = Some("NODE7".into()));
    let mut b = Browser::new(&f.svc);
    let (st, status) = b.call("GET", "/auth/status", &json!({}));
    assert_eq!(st, 200, "{status}");
    assert_eq!(status["realm"], "NODE7");

    let token = crate::tests_e2e::invite(&f.svc, &json!({ "role": "admin" }));
    let (st, info) = b.call("POST", "/auth/invite/info", &json!({ "token": token }));
    assert_eq!(st, 200, "{info}");
    assert_eq!(info["realm"], "NODE7");
    assert_eq!(info["admin"], true);

    let mut pk = passkey();
    let (st, v, _) = redeem(&mut b, &mut pk, &token, "W1ABC", "passkey");
    assert_eq!(st, 200, "{v}");
    assert_eq!(v["admin"], true, "the sign-in answer: {v}");
    let (st, me) = b.call("GET", "/auth/me", &json!({}));
    assert_eq!(st, 200, "{me}");
    assert_eq!(me["admin"], true);

    // A viewer's answers say false, not nothing.
    let vt = crate::tests_e2e::invite(&f.svc, &json!({ "role": "viewer" }));
    let (_, info) = Browser::new(&f.svc).call("POST", "/auth/invite/info", &json!({ "token": vt }));
    assert_eq!(info["admin"], false);
}
