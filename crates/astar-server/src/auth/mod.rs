// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Admin sign-in (feature `auth`): passkeys, security keys and authenticator
//! apps, sessions, invites and the audit ring.
//!
//! The sign-in itself is the vendored touchgate crate (`vendor/touchgate`,
//! extracted from this module). What stays here is astar's side of it: the
//! [`Settings`] `node.toml` asks for ([`from_config`]), the adapter between
//! astar-http and touchgate's request and response ([`adapter`]), the gate
//! in front of astar's own routes ([`gate`]), the settings-save guard rail
//! ([`guard`]) and the `astar-server admin` command line ([`cli`]).
//!
//! The design is `designs/astar/2026-10-12-server-auth-design.md` in the
//! notes; `docs/site/server/admin.md` is the operator's side of it.
//!
//! Nothing here reaches the `Station`, a snapshot, an SSE event or a log
//! line with a secret in it: cookies, invite tokens, ceremony ids, TOTP
//! secrets and codes stay inside touchgate and the one response whose
//! purpose is to hand one over.

pub mod adapter;
pub mod cli;
pub mod gate;
pub mod guard;

#[cfg(test)]
pub(crate) mod testing;

use std::path::Path;

pub use touchgate::store::Role;
pub use touchgate::{
    AuthService, Bootstrap, CookieNames, Listener, Mounts, NameField, Principal, Refusal, Req,
    RoleLabel, Roles, Settings, Wording,
};
pub use touchgate::{admin, require, session, store};

use crate::config::NodeFileConfig;
use crate::http::HttpResponse;

/// The product's name: the passkey prompt's relying party, and the issuer
/// an authenticator app shows.
pub const PRODUCT: &str = "astar";
/// The admin role's name.
pub const ADMIN: &str = "admin";
/// The one other role: a listener who may sign in to a private page.
pub const VIEWER: &str = "viewer";

/// The admin role.
#[must_use]
pub fn admin_role() -> Role {
    Role::new(ADMIN)
}

/// The viewer role.
#[must_use]
pub fn viewer_role() -> Role {
    Role::new(VIEWER)
}

/// astar's two roles, as the server and the command line declare them.
#[must_use]
pub fn roles() -> Roles {
    Roles::new(ADMIN, &[VIEWER]).expect("astar's roles are valid")
}

/// The first-admin command, as the sign-in page and the console banner
/// have always shown it.
pub const FIRST_ADMIN: &str = "astar-server admin invite --role admin";

/// What astar's pages call things, as they read before sign-in moved into
/// touchgate: "astar node" in the titles, "node" for the deployment,
/// "Listener" for a viewer, a callsign for a name, and the console command
/// for the first admin.
#[must_use]
pub fn wording() -> Wording {
    Wording {
        page_title: Some("astar node".to_string()),
        noun: Some("node".to_string()),
        realm_heading: None,
        name_field: NameField {
            label: Some("name or callsign".to_string()),
            placeholder: Some("W1ABC".to_string()),
            autocapitalize: Some("characters".to_string()),
            advice: Some("your callsign is ideal".to_string()),
        },
        role_labels: vec![
            RoleLabel {
                role: ADMIN.to_string(),
                label: "Admin".to_string(),
                plural: "admins".to_string(),
            },
            RoleLabel {
                role: VIEWER.to_string(),
                label: "Listener".to_string(),
                plural: "listeners".to_string(),
            },
        ],
        home_label: Some("Listen".to_string()),
        back_label: Some("node".to_string()),
        signed_in_note: Some("You're signed in. You can listen to this node.".to_string()),
        bootstrap: Some(Bootstrap {
            lead: "On the node, make the first admin invite and open the link it prints:"
                .to_string(),
            command: FIRST_ADMIN.to_string(),
            elsewhere: vec![(
                "In the container:".to_string(),
                format!("podman exec iaxnode {FIRST_ADMIN}"),
            )],
            banner_lead: "Or from a shell on the node:".to_string(),
        }),
        local_listener: Some("control port".to_string()),
    }
}

/// Whether `p` may use admin routes: the console, or an admin user.
#[must_use]
pub fn is_admin(svc: &AuthService, p: &Principal) -> bool {
    p.is_admin(&svc.settings.roles)
}

/// What astar fixes whatever `node.toml` says: its name, its two roles, the
/// mounts its pages have always been at, its cookie names, its stylesheet
/// on the sign-in pages, and the net recordings as a place to return to
/// after sign-in. No proxy is trusted: the docs say never to put one in
/// front of the control port, and the public bind takes connections
/// straight from the internet.
#[must_use]
pub fn defaults(state_dir: &Path) -> Settings {
    let mut s = Settings::defaults(state_dir, PRODUCT);
    s.roles = roles();
    s.mounts = Mounts {
        pages: "/admin".to_string(),
        api: "/auth".to_string(),
    };
    s.cookies = CookieNames {
        session_tls: "__Host-astar_session".to_string(),
        session_plain: "astar_session".to_string(),
        ceremony_tls: "__Host-astar_ceremony".to_string(),
        ceremony_plain: "astar_ceremony".to_string(),
    };
    s.trusted_proxies = Vec::new();
    s.extra_stylesheets = vec!["/style.css".to_string()];
    s.extra_next_prefixes = vec!["/nets/".to_string()];
    s.wording = wording();
    s
}

/// The settings `cfg` asks for, with the store in `state_dir`.
#[must_use]
pub fn from_config(cfg: &NodeFileConfig, state_dir: &Path) -> Settings {
    let web = cfg.web.as_ref();
    let mut s = defaults(state_dir);
    s.local_peer_login = cfg.control.loopback_login;
    s.anonymous_status = web.is_none_or(crate::config::WebCfg::anonymous_status);
    s.admin_on_public = web.is_some_and(crate::config::WebCfg::admin_on_public);
    s.rp_id = web.and_then(|w| w.rp_id().map(str::to_string));
    s.public_hostnames = web.map(|w| w.hostnames().to_vec()).unwrap_or_default();
    s.idle_secs = u64::from(web.map_or(7, |w| w.session_idle_days)) * 86_400;
    s.max_secs = u64::from(web.map_or(30, |w| w.session_max_days)) * 86_400;
    s.step_up_secs = u64::from(web.map_or(10, |w| w.step_up_minutes)) * 60;
    // "invited you as admin of node 12345", and "Node 12345 · host" over
    // the sign-in form, as the pages always said.
    s.realm_label = node_id(cfg).map(|n| format!("node {n}"));
    s.wording.realm_heading = node_id(cfg).map(|n| format!("Node {n}"));
    s
}

/// This node's number, when it has one.
#[must_use]
pub fn node_id(cfg: &NodeFileConfig) -> Option<&str> {
    cfg.register.as_ref().map(|r| r.node_id.as_str())
}

/// The sign-in service, with the node number it was opened for: the
/// settings guard expands `{node}` in a hostname with it. Everything else
/// is the service's ([`Deref`](std::ops::Deref)).
pub struct Auth {
    svc: AuthService,
    node: Option<String>,
}

impl Auth {
    /// `svc` for the node numbered `node`, when it has one.
    #[must_use]
    pub fn new(svc: AuthService, node: Option<String>) -> Self {
        Self { svc, node }
    }

    /// This node's number, when it has one.
    #[must_use]
    pub fn node(&self) -> Option<&str> {
        self.node.as_deref()
    }
}

impl From<AuthService> for Auth {
    /// A service for a node with no number.
    fn from(svc: AuthService) -> Self {
        Self::new(svc, None)
    }
}

impl std::ops::Deref for Auth {
    type Target = AuthService;
    fn deref(&self) -> &AuthService {
        &self.svc
    }
}

/// Open the sign-in store for `cfg`, as `serve` does at start-up. A store
/// that cannot be trusted leaves sign-in disabled, with the reason in
/// [`AuthService::disabled`].
///
/// # Errors
/// When the settings `cfg` produces are refused (a node id with a control
/// character, say): a configuration error to report before start-up, not a
/// panic. The message names the bad setting.
pub fn open(cfg: &NodeFileConfig, state_dir: &Path) -> Result<Auth, String> {
    if let Some(n) = node_id(cfg).filter(|n| n.chars().any(char::is_control)) {
        return Err(format!(
            "register.node_id {n:?} has a control character; use the plain node number"
        ));
    }
    let svc = AuthService::try_open(from_config(cfg, state_dir))
        .map_err(|e| format!("the sign-in settings are invalid: {e}"))?;
    Ok(Auth::new(svc, node_id(cfg).map(str::to_string)))
}

/// Answer a sign-in request — an `/auth/*` route or a sign-in page — or
/// `None` when the path is neither, for the caller to gate and route.
#[must_use]
pub fn handle(svc: &AuthService, req: &Req<'_>) -> Option<HttpResponse> {
    touchgate::handle(svc, req).map(adapter::into_http)
}

/// A refusal as `{"error": <code>, "message": <sentence>}`.
#[must_use]
pub fn refusal_response(r: &Refusal) -> HttpResponse {
    adapter::into_http(touchgate::refusal_response(r))
}

#[cfg(test)]
mod tests {
    use super::*;

    const BASE: &str = "[listener]\nbind = \"127.0.0.1:4569\"\nanswer = \"auto\"\nmax_calls = 2\nauth = \"optional\"\n[secrets]\nsource = \"env\"\n";

    fn cfg(extra: &str) -> NodeFileConfig {
        NodeFileConfig::from_toml_str(&format!("{BASE}{extra}")).expect("loads")
    }

    #[test]
    fn a_node_id_with_a_control_character_is_an_error_not_a_panic() {
        let dir = tempfile::tempdir().unwrap();
        let mut c = cfg("[control]\nbind = \"127.0.0.1:8730\"\n");
        c.register = Some(crate::config::RegisterCfg {
            peer: "127.0.0.1:9".to_string(),
            node_id: "12\n345".to_string(),
        });
        let err = open(&c, dir.path()).err().expect("refused");
        assert!(err.contains("register.node_id"), "{err}");
    }

    #[test]
    fn settings_carry_astars_names() {
        let dir = tempfile::tempdir().unwrap();
        let s = defaults(dir.path());
        assert_eq!(s.product_name, "astar");
        assert_eq!(s.roles.admin, "admin");
        assert_eq!(s.roles.others, vec!["viewer".to_string()]);
        assert_eq!(
            (s.mounts.pages.as_str(), s.mounts.api.as_str()),
            ("/admin", "/auth")
        );
        assert_eq!(s.cookies.session_tls, "__Host-astar_session");
        assert_eq!(s.cookies.session_plain, "astar_session");
        assert_eq!(s.cookies.ceremony_tls, "__Host-astar_ceremony");
        assert_eq!(s.cookies.ceremony_plain, "astar_ceremony");
        assert_eq!(s.trusted_proxies.len(), 0, "no proxy is trusted");
        assert_eq!(s.extra_stylesheets, vec!["/style.css".to_string()]);
        // A browser sent to sign in from a net recording goes back to it.
        assert!(require::safe_next(&s, "/nets/2026-11-19/"));
        assert!(!require::safe_next(&s, "/nets/../admin/"));
    }

    #[test]
    fn from_config_reads_node_toml() {
        let dir = tempfile::tempdir().unwrap();
        let c = cfg(
            "[register]\npeer = \"127.0.0.1:9\"\nnode_id = \"1999\"\n[control]\nbind = \"127.0.0.1:8730\"\nloopback_login = true\n",
        );
        let s = from_config(&c, dir.path());
        assert!(s.local_peer_login);
        assert_eq!(s.realm(), "node 1999");
        assert_eq!(s.wording.realm_heading.as_deref(), Some("Node 1999"));
        assert_eq!(s.this_place(), "this node");
        assert!(s.anonymous_status, "no [web]: the status page is open");
        assert!(!s.admin_on_public, "no [web]: no public admin");
        assert_eq!(s.idle_secs, 7 * 86_400);
        assert_eq!(s.max_secs, 30 * 86_400);
        assert_eq!(s.step_up_secs, 10 * 60);
        let none = from_config(&cfg("[control]\nbind = \"127.0.0.1:8730\"\n"), dir.path());
        assert_eq!(none.realm_label, None);
        assert_eq!(none.wording.realm_heading, None);
    }

    /// `vendor/touchgate/tests/fixtures/astar-auth.json` was written by
    /// astar-server before sign-in moved into touchgate: two admins (one
    /// with a passkey and an app), a viewer, sessions, a pending invite and
    /// the audit. Opened the way `serve` opens the store, it still loads.
    #[test]
    fn astar_store_still_loads() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(store::STORE_FILE);
        std::fs::write(
            &path,
            include_str!("../../../../vendor/touchgate/tests/fixtures/astar-auth.json"),
        )
        .unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600)).unwrap();
        }
        let c = cfg(
            "[register]\npeer = \"127.0.0.1:9\"\nnode_id = \"1999\"\n[control]\nbind = \"127.0.0.1:8730\"\n",
        );
        let svc = open(&c, dir.path()).expect("opens");
        assert_eq!(svc.disabled(), None, "the store is trusted");
        let (users, admins, creds, sessions, invites) = svc.read(|d| {
            (
                d.users
                    .iter()
                    .map(|u| (u.name.clone(), u.role.as_str().to_string()))
                    .collect::<Vec<_>>(),
                d.admin_count(ADMIN),
                d.credentials.len(),
                d.sessions.len(),
                d.invites.len(),
            )
        });
        assert_eq!(
            users,
            vec![
                ("BOSS".to_string(), "admin".to_string()),
                ("W1ABC".to_string(), "admin".to_string()),
                ("V1EWER".to_string(), "viewer".to_string()),
            ]
        );
        assert_eq!(admins, 2);
        assert_eq!(creds, 3);
        assert!(sessions > 0 && invites > 0);
        // Every stored role is one astar declares.
        assert!(svc.read(|d| d.users.iter().all(|u| svc.settings.roles.contains(&u.role))));
        // And it is writable: a change goes through and lands on disk.
        svc.audit("test_marker", None, "", "");
        assert!(
            std::fs::read_to_string(&path)
                .unwrap()
                .contains("test_marker")
        );
    }

    /// The store holds webauthn-rs's own JSON, so a webauthn-rs upgrade that
    /// stopped reading it would lock everyone out. astar's Cargo.lock picks
    /// the webauthn-rs that touchgate builds with, so the check lives here.
    /// The fixtures were written by webauthn-rs 0.5.5, with its software
    /// authenticators.
    #[test]
    fn credentials_saved_by_webauthn_rs_0_5_still_load() {
        use webauthn_rs::prelude::{Passkey, SecurityKey};

        let saved = include_str!("../../tests/fixtures/webauthn-0.5-passkey.json");
        let before: serde_json::Value = serde_json::from_str(saved).unwrap();
        let passkey: Passkey = serde_json::from_str(saved).expect("a 0.5 passkey loads");
        let after = serde_json::to_value(&passkey).unwrap();
        for field in ["cred_id", "cred", "counter", "user_verified"] {
            assert_eq!(after["cred"][field], before["cred"][field], "{field}");
        }

        // Windows Hello makes RSA keys, which the authenticators here cannot.
        let mut rsa = before;
        rsa["cred"]["cred"] = serde_json::json!({
            "type_": "RS256", "key": { "RSA": { "n": "AQIDBA", "e": [1, 0, 1] } }
        });
        let passkey: Passkey = serde_json::from_value(rsa.clone()).expect("a 0.5 RSA key loads");
        assert_eq!(
            serde_json::to_value(&passkey).unwrap()["cred"]["cred"],
            rsa["cred"]["cred"]
        );

        let saved = include_str!("../../tests/fixtures/webauthn-0.5-security-key.json");
        let before: serde_json::Value = serde_json::from_str(saved).unwrap();
        let key: SecurityKey = serde_json::from_str(saved).expect("a 0.5 security key loads");
        let after = serde_json::to_value(&key).unwrap();
        for field in ["cred_id", "cred", "counter"] {
            assert_eq!(after["cred"][field], before["cred"][field], "{field}");
        }
    }

    /// The sign-in pages read as astar's did before touchgate: the titles,
    /// the first-admin command, the callsign field, the back links and the
    /// Listener role.
    #[test]
    fn pages_read_as_astars() {
        let dir = tempfile::tempdir().unwrap();
        let pages = touchgate::pages::Rendered::new(&defaults(dir.path()));
        let get = |n: &str| pages.get(n).unwrap().body.clone();
        let signin = get("signin");
        for want in [
            "<title>Sign in — astar node</title>",
            "This node has no admin yet",
            "<p class=\"code-block\">astar-server admin invite --role admin</p>",
            "In the container: <code>podman exec iaxnode astar-server admin invite --role admin</code>",
            "Your name or callsign",
            "autocapitalize=\"characters\"",
            "&larr; Listen</a>",
            "href=\"/style.css\"",
        ] {
            assert!(signin.contains(want), "signin lacks {want}");
        }
        assert!(!signin.contains("base.css"), "astar's style.css styles it");
        let users = get("users");
        for want in [
            "← node</a>",
            "who can sign in to this node, and how",
            "sign in listeners only",
            "placeholder=\"W1ABC\"",
        ] {
            assert!(users.contains(want), "users lacks {want}");
        }
        assert!(get("account").contains("this node's copy"));
        let js = get("auth.js");
        for want in [
            r#""noun":"node""#,
            r#""label":"Listener""#,
            r#""banner_lead":"Or from a shell on the node:""#,
        ] {
            assert!(js.contains(want), "auth.js lacks {want}");
        }
    }
}
