// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Test helpers: a sign-in service with astar's settings over a temp dir,
//! a clock the test moves, and requests to ask it about.

use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

use super::{Auth, AuthService, Listener, Req, Settings};

/// A service over a temp dir with a clock the test moves.
pub struct Fixture {
    pub svc: Auth,
    pub clock: Arc<AtomicU64>,
    pub _dir: tempfile::TempDir,
}

impl Fixture {
    pub fn new() -> Self {
        Self::with(|_| {})
    }

    /// astar's settings, the public hostname `node.example.test`, and
    /// whatever `f` changes.
    pub fn with(f: impl FnOnce(&mut Settings)) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let mut settings = super::defaults(dir.path());
        settings.public_hostnames = vec!["node.example.test".to_string()];
        f(&mut settings);
        let clock = Arc::new(AtomicU64::new(1_800_000_000));
        let c = Arc::clone(&clock);
        let svc = Auth::from(AuthService::with_clock(
            settings,
            Arc::new(move || c.load(Ordering::SeqCst)),
        ));
        Self {
            svc,
            clock,
            _dir: dir,
        }
    }

    /// The service over a copy of the store astar-server wrote before
    /// sign-in moved into touchgate (`vendor/touchgate/tests/fixtures`):
    /// admins BOSS (no credential) and W1ABC (a passkey on
    /// `node.example.test` and an app), and viewer V1EWER (an app).
    pub fn astar_store() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(super::store::STORE_FILE);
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
        let mut settings = super::defaults(dir.path());
        settings.public_hostnames = vec!["node.example.test".to_string()];
        let clock = Arc::new(AtomicU64::new(1_800_000_000));
        let c = Arc::clone(&clock);
        let svc = Auth::from(AuthService::with_clock(
            settings,
            Arc::new(move || c.load(Ordering::SeqCst)),
        ));
        assert_eq!(svc.disabled(), None);
        Self {
            svc,
            clock,
            _dir: dir,
        }
    }

    pub fn advance(&self, secs: u64) {
        self.clock.fetch_add(secs, Ordering::SeqCst);
    }

    /// A session cookie (the `__Host-` one) for a new user `name`.
    pub fn cookie(&self, name: &str, role: super::Role) -> String {
        session_cookie(&sign_in(&self.svc, name, role))
    }
}

/// Sign `name` in with no credential ceremony, making the user with `role`
/// when there is none, and return the session cookie's value: what a test
/// needs before it can reach a gated route. (touchgate's own
/// `test_sign_in` is only in touchgate's tests.)
pub fn sign_in(svc: &AuthService, name: &str, role: super::Role) -> String {
    use super::{session, store};
    let now = svc.now();
    let token = session::new_token();
    let hash = session::hash_token(&token);
    let max = svc.settings.max_secs;
    svc.mutate(|d| {
        let id = if let Some(u) = d.user_by_name(name) {
            u.id
        } else {
            let id = uuid::Uuid::new_v4();
            d.users.push(store::User {
                id,
                name: name.to_string(),
                display_name: name.to_string(),
                role,
                created: now,
                last_sign_in: None,
                totp: store::TotpFailures::default(),
                extra: serde_json::Map::new(),
            });
            id
        };
        d.sessions.push(store::Session {
            id: session::new_id(),
            hash,
            user_id: id,
            created: now,
            last_seen: now,
            expires: now + max,
            last_auth_at: now,
            user_agent: "test".to_string(),
            ip: String::new(),
            credential: None,
            last_auth_kind: None,
            plain: false,
            capped_role: None,
        });
        Ok(())
    })
    .unwrap_or_else(|r| panic!("test sign-in: {}", r.message));
    token
}

/// The TLS session cookie carrying `token`.
pub fn session_cookie(token: &str) -> String {
    format!("__Host-astar_session={token}")
}

/// A GET for `/admin/` on `listener` from a stranger on the internet, over
/// TLS on the public bind.
pub fn req(listener: Listener, cookie: Option<&str>) -> Req<'_> {
    Req {
        method: "GET",
        path: "/admin/",
        query: None,
        body: b"",
        host: Some("node.example.test"),
        origin: None,
        content_type: None,
        sec_fetch_site: None,
        cookie,
        user_agent: Some("test browser"),
        peer: Some("203.0.113.9:40000".parse().unwrap()),
        forwarded_for: None,
        forwarded_proto: None,
        forwarded: None,
        listener,
        tls: listener == Listener::Public,
    }
}
