// touchgate — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-or-later

//! [`AuthService`]: the in-memory store, the clock, sessions and the
//! principal a request acts as.
//!
//! The store in memory is authoritative while the server runs. Every change
//! goes through [`AuthService::mutate`], which applies it to a copy, writes
//! the copy to `auth.json` under the lock, and only then makes it current —
//! so a failed write changes nothing, in memory or on disk.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard};

use uuid::Uuid;

use crate::http::{Listener, Req, is_loopback_peer};
use crate::session;
use crate::settings::{Roles, Settings, SettingsError};
use crate::store::{self, AuditEntry, AuthData, AuthKind, Loaded, Role, Session};

/// Unix seconds, from the system clock or a test's.
pub type Clock = Arc<dyn Fn() -> u64 + Send + Sync>;

/// `last_seen` is written to disk when it has moved by this much, so a
/// page that polls does not rewrite the store every second.
pub const LAST_SEEN_FLUSH_SECS: u64 = 3600;

/// A signed-in user, as of this request.
#[derive(Clone)]
pub struct SessionUser {
    pub user_id: Uuid,
    pub name: String,
    pub role: Role,
    /// The session's list id (not the cookie).
    pub session_id: String,
    pub last_auth_at: u64,
    /// The kind of credential last used in this session; `None` when
    /// unknown (a session from before it was recorded).
    pub last_auth_kind: Option<AuthKind>,
    /// Whether `role` is the session's capped role standing in for the
    /// user's admin role (see [`Settings::totp_session_role`]).
    pub capped: bool,
}

/// Who a request acts as.
#[derive(Clone)]
pub enum Principal {
    /// A loopback peer on the local listener (astar's console): admin,
    /// step-up satisfied, audited as `console`.
    LocalPeer,
    /// A session.
    User(SessionUser),
}

impl Principal {
    /// Whether this principal may use admin routes: the local peer, or a
    /// user whose role is the one `roles` names admin.
    #[must_use]
    pub fn is_admin(&self, roles: &Roles) -> bool {
        match self {
            Self::LocalPeer => true,
            Self::User(u) => u.role.is_admin(&roles.admin),
        }
    }

    /// The name the audit records.
    #[must_use]
    pub fn audit_name(&self) -> String {
        match self {
            Self::LocalPeer => "console".to_string(),
            Self::User(u) => u.name.clone(),
        }
    }

    /// Whether a credential was used within `window` seconds of `now`.
    #[must_use]
    pub fn stepped_up(&self, now: u64, window: u64) -> bool {
        match self {
            Self::LocalPeer => true,
            Self::User(u) => now.saturating_sub(u.last_auth_at) <= window,
        }
    }

    /// [`Self::stepped_up`] under `settings`: within the step-up window,
    /// and, with [`Settings::step_up_passkey_only`] on or in a capped
    /// session, with a passkey or security key as the credential last
    /// used. An unknown kind never counts then.
    ///
    /// A capped session needs a key whatever the setting: a code that
    /// signed it in must not reach what a step-up guards (adding a passkey
    /// to the admin's account, re-enrolling, removing their keys), or the
    /// code could mint itself an uncapped admin session.
    #[must_use]
    pub fn stepped_up_under(&self, settings: &Settings, now: u64) -> bool {
        self.stepped_up(now, settings.step_up_secs)
            && match self {
                Self::LocalPeer => true,
                Self::User(u) => {
                    !needs_a_key(settings, u) || u.last_auth_kind.is_some_and(AuthKind::is_key)
                }
            }
    }
}

/// Whether only a passkey or security key steps `u` up: with
/// [`Settings::step_up_passkey_only`] on, or in a capped session.
#[must_use]
pub fn needs_a_key(settings: &Settings, u: &SessionUser) -> bool {
    settings.step_up_passkey_only || u.capped
}

/// The role a session acts as, and whether that is a cap standing in for
/// the user's admin role; `None` when the session must not act at all.
///
/// The cap applies only while the user is an admin, so a demotion still
/// takes effect at once. A session recorded as capped takes its recorded
/// role; one made over plain HTTP with no cap recorded (none should exist:
/// only codes sign in there) takes `totp_session_role` all the same when
/// that is set, and ends when it isn't (an admin's session never rides a
/// cookie that crossed the network in the clear; a user promoted while
/// signed in over plain HTTP signs in again over HTTPS). A cap that names
/// the admin role (the settings changed under a stored session) is refused
/// rather than honoured.
pub(crate) fn effective_role(settings: &Settings, s: &Session, role: Role) -> Option<(Role, bool)> {
    let admin = &settings.roles.admin;
    if !role.is_admin(admin) {
        return Some((role, false));
    }
    let cap = s
        .capped_role
        .clone()
        .or_else(|| s.plain.then(|| settings.totp_cap()).flatten());
    match cap {
        None if s.plain => None,
        None => Some((role, false)),
        Some(c) if c.is_admin(admin) => None,
        Some(c) => Some((c, true)),
    }
}

/// An answer the API sends when it refuses: a status, a stable code the
/// pages switch on, and a sentence for people. Never carries a secret, so
/// it may be `Debug`.
#[derive(Debug)]
pub struct Refusal {
    pub status: u16,
    pub code: &'static str,
    pub message: String,
}

impl Refusal {
    #[must_use]
    pub fn new(status: u16, code: &'static str, message: impl Into<String>) -> Self {
        Self {
            status,
            code,
            message: message.into(),
        }
    }
}

/// What `auth.json` looked like when this service last read or wrote it: a
/// cheap stat, and the hash of its bytes for when the stat has moved.
#[derive(Clone, PartialEq, Eq, Default)]
struct Stamp {
    /// The stat; `None` when there is no file.
    stat: Option<Stat>,
    /// SHA-256 of the bytes; `None` when there is no file.
    hash: Option<String>,
}

/// Length, modified time, mode, inode and device. The inode and device
/// catch a file replaced by another of the same length and time (a rename
/// over it, a restore); off Unix they are 0.
#[derive(Clone, Copy, PartialEq, Eq)]
struct Stat {
    len: u64,
    modified: std::time::SystemTime,
    mode: u32,
    ino: u64,
    dev: u64,
}

fn file_stat(dir: &std::path::Path) -> Option<Stat> {
    let m = std::fs::metadata(store::store_path(dir)).ok()?;
    #[cfg(unix)]
    let (mode, ino, dev) = {
        use std::os::unix::fs::{MetadataExt, PermissionsExt};
        (m.permissions().mode(), m.ino(), m.dev())
    };
    #[cfg(not(unix))]
    let (mode, ino, dev) = (0, 0, 0);
    Some(Stat {
        len: m.len(),
        modified: m.modified().ok()?,
        mode,
        ino,
        dev,
    })
}

fn file_hash(dir: &std::path::Path) -> Option<String> {
    let bytes = std::fs::read(store::store_path(dir)).ok()?;
    Some(session::hash_token(&String::from_utf8_lossy(&bytes)))
}

fn stamp_of(dir: &std::path::Path) -> Stamp {
    Stamp {
        stat: file_stat(dir),
        hash: file_hash(dir),
    }
}

struct Inner {
    /// The file as this service last read or wrote it.
    stamp: Stamp,
    data: AuthData,
    /// Why sign-in is off (an unreadable or untrusted store), or `None`.
    disabled: Option<String>,
    /// Session id → last seen, in memory between flushes.
    seen: HashMap<String, u64>,
}

/// The sign-in service. One per process; every listener shares it.
pub struct AuthService {
    pub settings: Settings,
    clock: Clock,
    inner: Mutex<Inner>,
    pub(crate) ceremonies: Mutex<crate::ceremony::Table>,
    pub(crate) limits: Mutex<crate::limits::Limits>,
    /// Code lockouts for names nobody has.
    pub(crate) decoys: Mutex<crate::totp::Decoys>,
    pub(crate) webauthn: crate::webauthn::Instances,
    /// Keys the made-up credential ids an unknown name is answered with, so
    /// the same name always gets the same ones while this process runs.
    pub(crate) decoy_key: [u8; 32],
    /// The pages and their assets with the mounts and the product's name
    /// filled in, once, at start.
    pub(crate) pages: crate::pages::Rendered,
}

fn system_clock() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

impl AuthService {
    /// Open the store in `settings.state_dir`. A store that cannot be
    /// trusted leaves sign-in disabled, with the reason in [`Self::disabled`].
    ///
    /// # Panics
    /// When `settings` fails [`Settings::validate`]: a configuration error
    /// to fix before start-up, never at run time. [`Self::try_open`]
    /// returns the error instead.
    #[must_use]
    pub fn open(settings: Settings) -> Self {
        match Self::try_open(settings) {
            Ok(svc) => svc,
            Err(e) => panic!("{e}"),
        }
    }

    /// [`Self::open`], with a configuration error returned rather than a
    /// panic.
    ///
    /// # Errors
    /// What [`Settings::validate`] refuses.
    pub fn try_open(settings: Settings) -> Result<Self, SettingsError> {
        settings.validate()?;
        Ok(Self::build(settings, Arc::new(system_clock)))
    }

    /// [`Self::open`] with a clock of the caller's.
    ///
    /// # Panics
    /// When `settings` fails [`Settings::validate`] (an empty admin role
    /// name, for one, would let a stored empty role count as admin): a
    /// configuration error to fix before start-up, never at run time.
    #[must_use]
    pub fn with_clock(settings: Settings, clock: Clock) -> Self {
        if let Err(e) = settings.validate() {
            panic!("{e}");
        }
        Self::build(settings, clock)
    }

    /// The service over settings already validated.
    fn build(settings: Settings, clock: Clock) -> Self {
        // The stamp first: a write that lands between it and the load makes
        // the next read reload, rather than go unseen.
        let stamp = stamp_of(&settings.state_dir);
        let (data, disabled) = match store::load(&settings.state_dir) {
            Loaded::Ok(d) => (d, None),
            Loaded::Disabled(why) => (AuthData::default(), Some(why)),
        };
        // Admins sign in with a passkey or key; one from before that rule
        // with only codes keeps them (see `AuthData::codes_sign_in`), so
        // the operator is told here, by name and nothing else.
        let legacy = data.admins_without_a_key(&settings.roles.admin);
        if !legacy.is_empty() {
            tracing::warn!(
                target: "touchgate",
                "admin(s) {} sign in with authenticator-app codes only; codes will stop signing an admin in once they add a passkey or security key, so ask them to add one (account page, or an invite to re-enrol)",
                legacy.join(", ")
            );
        }
        let pages = crate::pages::Rendered::new(&settings);
        Self {
            settings,
            clock,
            inner: Mutex::new(Inner {
                stamp,
                data,
                disabled,
                seen: HashMap::new(),
            }),
            ceremonies: Mutex::new(crate::ceremony::Table::default()),
            limits: Mutex::new(crate::limits::Limits::default()),
            decoys: Mutex::new(crate::totp::Decoys::default()),
            webauthn: crate::webauthn::Instances::default(),
            decoy_key: crate::session::random_bytes::<32>(),
            pages,
        }
    }

    /// Now, in Unix seconds.
    #[must_use]
    pub fn now(&self) -> u64 {
        (self.clock)()
    }

    /// The in-memory state, brought up to date with `auth.json` first: a
    /// write by another process (the app's CLI making an invite while this
    /// server runs) is seen by the next read or change. A stat per call; the
    /// bytes are hashed, and the file reloaded, only when the stat moved. A
    /// file that has become untrusted disables sign-in, as at start-up.
    /// `last_seen` times held in memory are kept.
    fn lock(&self) -> MutexGuard<'_, Inner> {
        let mut inner = self.inner.lock().expect("auth store poisoned");
        let dir = &self.settings.state_dir;
        let stat = file_stat(dir);
        if stat != inner.stamp.stat {
            let hash = file_hash(dir);
            let same = hash == inner.stamp.hash
                && stat.map(|s| s.mode) == inner.stamp.stat.map(|s| s.mode)
                && inner.disabled.is_none();
            if !same {
                match store::load(dir) {
                    Loaded::Ok(d) => {
                        inner.data = d;
                        inner.disabled = None;
                    }
                    Loaded::Disabled(why) => inner.disabled = Some(why),
                }
            }
            inner.stamp = Stamp { stat, hash };
        }
        inner
    }

    /// Why sign-in is disabled, or `None`.
    #[must_use]
    pub fn disabled(&self) -> Option<String> {
        self.lock().disabled.clone()
    }

    /// Read the store.
    pub fn read<R>(&self, f: impl FnOnce(&AuthData) -> R) -> R {
        f(&self.lock().data)
    }

    /// Change the store: `f` runs on a copy, the copy is written under the
    /// lock, and only then does it become current.
    ///
    /// # Errors
    /// `f`'s refusal, a disabled store (503), or a failed write (500).
    pub fn mutate<R>(
        &self,
        f: impl FnOnce(&mut AuthData) -> Result<R, Refusal>,
    ) -> Result<R, Refusal> {
        // The file lock for the whole read-modify-write, so an offline
        // writer's change is read before ours is made and never overwritten.
        let _held = store::lock(&self.settings.state_dir).map_err(|e| {
            tracing::warn!(target: "touchgate", "auth store not locked: {e}");
            Refusal::new(
                500,
                "store_write_failed",
                "The sign-in store could not be saved.",
            )
        })?;
        let mut inner = self.lock();
        if inner.disabled.is_some() {
            return Err(Refusal::new(
                503,
                "signin_disabled",
                format!(
                    "Sign-in is disabled on {}; the admin page on {} itself says why.",
                    self.settings.this_place(),
                    self.settings.the("machine")
                ),
            ));
        }
        let mut copy = inner.data.clone();
        let out = f(&mut copy)?;
        let now = self.now();
        copy.sessions.retain(|s| {
            s.expires > now && !idle_expired(s, &inner.seen, now, self.settings.idle_secs)
        });
        store::write_locked(&self.settings.state_dir, &copy).map_err(|e| {
            // The path and the OS's reason, which name nothing secret.
            tracing::warn!(target: "touchgate", "auth store not saved: {e}");
            Refusal::new(
                500,
                "store_write_failed",
                "The sign-in store could not be saved.",
            )
        })?;
        inner.data = copy;
        inner.stamp = stamp_of(&self.settings.state_dir);
        Ok(out)
    }

    /// Who `req` is from, under these settings' trusted proxies.
    #[must_use]
    pub fn client(&self, req: &Req<'_>) -> crate::http::Client {
        req.client(&self.settings)
    }

    /// The client's address as text, for the audit and the session record
    /// (empty when there is no peer).
    #[must_use]
    pub fn client_ip(&self, req: &Req<'_>) -> String {
        self.client(req)
            .ip
            .map(|i| i.to_string())
            .unwrap_or_default()
    }

    /// Append to the audit ring and save.
    pub fn audit(&self, event: &str, user: Option<&str>, detail: &str, ip: &str) {
        let at = self.now();
        let entry = AuditEntry {
            at,
            event: event.to_string(),
            user: user.map(str::to_string),
            detail: detail.to_string(),
            ip: ip.to_string(),
            times: 0,
            since: None,
        };
        let _ = self.mutate(|d| {
            d.audit(entry);
            Ok(())
        });
    }

    /// Record a failed sign-in or step-up, rolled up per source (see
    /// [`AuthData::audit_failure`]), and save.
    pub fn audit_failure(&self, event: &str, user: Option<&str>, detail: &str, req: &Req<'_>) {
        let entry = AuditEntry {
            at: self.now(),
            event: event.to_string(),
            user: user.map(str::to_string),
            detail: detail.to_string(),
            ip: req.client(&self.settings).key,
            times: 0,
            since: None,
        };
        let _ = self.mutate(|d| {
            d.audit_failure(entry);
            Ok(())
        });
    }

    /// The principal a request acts as, or `None` for nobody.
    ///
    /// A loopback peer on the local listener is the local peer (astar's
    /// console) unless `local_peer_login` is on, a proxy header is present,
    /// or `Host` does not name loopback. The `Host` check stops DNS
    /// rebinding: a page whose name an attacker re-points at 127.0.0.1
    /// arrives from a loopback peer, but with its own name in `Host`.
    /// Anything else needs a live session cookie of the right name for the
    /// scheme.
    #[must_use]
    pub fn principal(&self, req: &Req<'_>) -> Option<Principal> {
        if req.listener == Listener::Local
            && !self.settings.local_peer_login
            && crate::http::host_is_loopback(req.host)
            && is_loopback_peer(req.peer, req.has_forwarding_header())
        {
            return Some(Principal::LocalPeer);
        }
        let token = session::cookie_value(
            req.cookie,
            session::session_cookie(&self.settings.cookies, req.client(&self.settings).tls),
        )?;
        self.session_user(token)
    }

    /// The user behind a session cookie value, touching its last-seen time.
    #[must_use]
    pub fn session_user(&self, token: &str) -> Option<Principal> {
        self.lookup_session(token, true)
    }

    /// [`Self::session_user`] without touching the last-seen time: what an
    /// open stream re-checks, so a forgotten tab does not keep an idle
    /// session alive.
    #[must_use]
    pub fn session_still_valid(&self, token: &str) -> Option<Principal> {
        self.lookup_session(token, false)
    }

    fn lookup_session(&self, token: &str, touch: bool) -> Option<Principal> {
        if !session::is_token(token) {
            return None;
        }
        let hash = session::hash_token(token);
        let now = self.now();
        let idle = self.settings.idle_secs;
        let (principal, flush) = {
            let mut inner = self.lock();
            if inner.disabled.is_some() {
                return None;
            }
            let s = inner.data.sessions.iter().find(|s| s.hash == hash)?.clone();
            if s.expires <= now || idle_expired(&s, &inner.seen, now, idle) {
                return None;
            }
            // The role is read from the user record on every request, so a
            // demotion or deletion takes effect at once.
            let user = inner.data.user(s.user_id)?.clone();
            let (role, capped) = effective_role(&self.settings, &s, user.role)?;
            if touch {
                inner.seen.insert(s.id.clone(), now);
            }
            let flush = touch && now.saturating_sub(s.last_seen) >= LAST_SEEN_FLUSH_SECS;
            (
                Principal::User(SessionUser {
                    user_id: user.id,
                    name: user.name,
                    role,
                    session_id: s.id,
                    last_auth_at: s.last_auth_at,
                    last_auth_kind: s.last_auth_kind,
                    capped,
                }),
                flush,
            )
        };
        if flush {
            self.flush_last_seen();
        }
        Some(principal)
    }

    /// A session's last-seen time held in memory since the last flush.
    #[must_use]
    pub fn last_seen(&self, session_id: &str) -> Option<u64> {
        self.lock().seen.get(session_id).copied()
    }

    /// Write every in-memory last-seen time to the store: when one has moved
    /// by an hour, and at shutdown.
    pub fn flush_last_seen(&self) {
        let seen = self.lock().seen.clone();
        if seen.is_empty() {
            return;
        }
        let _ = self.mutate(|d| {
            for s in &mut d.sessions {
                if let Some(&t) = seen.get(&s.id) {
                    s.last_seen = s.last_seen.max(t);
                }
            }
            Ok(())
        });
    }

    /// Start a session for `user_id`, signed in with `credential`, inside a
    /// [`Self::mutate`] closure, and return the cookie value. The caller
    /// sets the cookie.
    ///
    /// The session records the credential's kind, whether it was made over
    /// plain HTTP, and, when an authenticator app made it and
    /// [`Settings::totp_session_role`] is set, that role as its cap: the
    /// role it acts as whenever its user is an admin.
    pub(crate) fn new_session(
        &self,
        d: &mut AuthData,
        user_id: Uuid,
        credential: Option<String>,
        req: &Req<'_>,
    ) -> String {
        let now = self.now();
        let token = session::new_token();
        let kind = credential
            .as_deref()
            .and_then(|id| d.credentials.iter().find(|c| c.id == id))
            .map(|c| AuthKind::of(&c.kind));
        let capped_role = (kind == Some(AuthKind::Totp))
            .then(|| self.settings.totp_cap())
            .flatten();
        let plain = crate::routes::over_plain_http(self, req);
        d.sessions.push(Session {
            id: session::new_id(),
            hash: session::hash_token(&token),
            user_id,
            created: now,
            last_seen: now,
            expires: now + self.settings.max_secs,
            last_auth_at: now,
            user_agent: req
                .user_agent
                .unwrap_or_default()
                .chars()
                .take(200)
                .collect(),
            ip: req
                .client(&self.settings)
                .ip
                .map(|i| i.to_string())
                .unwrap_or_default(),
            credential,
            last_auth_kind: kind,
            plain,
            capped_role,
        });
        token
    }

    /// The `Set-Cookie` for a new session.
    #[must_use]
    pub fn session_set_cookie(&self, token: &str, tls: bool) -> String {
        session::set_cookie(
            session::session_cookie(&self.settings.cookies, tls),
            token,
            tls,
            Some(self.settings.max_secs),
        )
    }

    /// Sign a user in for tests that need a session before any credential
    /// ceremony exists: creates the user if needed and returns the cookie
    /// value.
    #[cfg(test)]
    pub fn test_sign_in(&self, name: &str, role: Role) -> String {
        let req = Req {
            method: "POST",
            path: "/",
            query: None,
            body: b"",
            host: None,
            origin: None,
            content_type: None,
            sec_fetch_site: None,
            cookie: None,
            user_agent: Some("test"),
            peer: None,
            forwarded_for: None,
            forwarded_proto: None,
            forwarded: None,
            listener: Listener::Public,
            tls: true,
        };
        let now = self.now();
        self.mutate(|d| {
            let id = if let Some(u) = d.user_by_name(name) {
                u.id
            } else {
                let id = Uuid::new_v4();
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
            Ok(self.new_session(d, id, None, &req))
        })
        .unwrap_or_else(|r| panic!("test sign-in: {}", r.message))
    }
}

/// Whether a session has gone unused for longer than `idle`.
fn idle_expired(s: &Session, seen: &HashMap<String, u64>, now: u64, idle: u64) -> bool {
    let last = seen.get(&s.id).copied().unwrap_or(0).max(s.last_seen);
    now.saturating_sub(last) > idle
}

/// Remove a user with everything that hangs off them: credentials,
/// sessions, their pending re-enrol invites, and the pending invites they
/// made (withdrawn, so the list still shows them).
pub fn remove_user(d: &mut AuthData, id: Uuid) {
    d.withdraw_invites_by(id, false);
    d.users.retain(|u| u.id != id);
    d.credentials.retain(|c| c.user_id != id);
    d.sessions.retain(|s| s.user_id != id);
    d.invites.retain(|i| {
        !matches!(i.target, store::InviteTarget::User { user_id } if user_id == id)
            || i.used_at.is_some()
    });
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::path::Path;
    use std::sync::atomic::{AtomicU64, Ordering};

    /// A service over a temp dir with a clock the test moves.
    pub(crate) struct Fixture {
        pub svc: AuthService,
        pub clock: Arc<AtomicU64>,
        pub _dir: tempfile::TempDir,
    }

    impl Fixture {
        pub(crate) fn new() -> Self {
            Self::with(|_| {})
        }

        pub(crate) fn with(f: impl FnOnce(&mut Settings)) -> Self {
            let dir = tempfile::tempdir().unwrap();
            let mut settings = astar_settings(dir.path());
            settings.public_hostnames = vec!["node.example.test".to_string()];
            f(&mut settings);
            let clock = Arc::new(AtomicU64::new(1_800_000_000));
            let c = Arc::clone(&clock);
            let svc = AuthService::with_clock(settings, Arc::new(move || c.load(Ordering::SeqCst)));
            Self {
                svc,
                clock,
                _dir: dir,
            }
        }

        pub(crate) fn advance(&self, secs: u64) {
            self.clock.fetch_add(secs, Ordering::SeqCst);
        }
    }

    /// Settings shaped as astar passes them: its mounts, its cookie names,
    /// its product name and its roles.
    pub(crate) fn astar_settings(dir: &Path) -> Settings {
        let mut s = Settings::defaults(dir, "astar");
        s.roles = Roles {
            admin: "admin".into(),
            others: vec!["viewer".into()],
        };
        s.mounts = crate::settings::Mounts {
            pages: "/admin".into(),
            api: "/auth".into(),
        };
        s.cookies = crate::settings::CookieNames {
            session_tls: "__Host-astar_session".into(),
            session_plain: "astar_session".into(),
            ceremony_tls: "__Host-astar_ceremony".into(),
            ceremony_plain: "astar_ceremony".into(),
        };
        s
    }

    pub(crate) fn admin() -> Role {
        Role::new("admin")
    }

    pub(crate) fn viewer() -> Role {
        Role::new("viewer")
    }

    pub(crate) fn req(listener: Listener, cookie: Option<&str>) -> Req<'_> {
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

    fn cookie_for(token: &str) -> String {
        format!("__Host-astar_session={token}")
    }

    #[test]
    fn a_session_is_found_by_its_cookie_and_stored_hashed() {
        let f = Fixture::new();
        let token = f.svc.test_sign_in("W1ABC", admin());
        let c = cookie_for(&token);
        let p = f
            .svc
            .principal(&req(Listener::Public, Some(&c)))
            .expect("signed in");
        assert!(p.is_admin(&f.svc.settings.roles));
        assert_eq!(p.audit_name(), "W1ABC");
        let on_disk =
            std::fs::read_to_string(store::store_path(&f.svc.settings.state_dir)).unwrap();
        assert!(!on_disk.contains(&token), "the cookie is never stored");
        assert!(on_disk.contains(&session::hash_token(&token)));
    }

    #[test]
    fn a_wrong_or_misnamed_cookie_is_nobody() {
        let f = Fixture::new();
        let token = f.svc.test_sign_in("W1ABC", admin());
        let plain = format!("astar_session={token}");
        assert!(
            f.svc
                .principal(&req(Listener::Public, Some(&plain)))
                .is_none(),
            "over TLS only the __Host- cookie counts"
        );
        let other = cookie_for(&session::new_token());
        assert!(
            f.svc
                .principal(&req(Listener::Public, Some(&other)))
                .is_none()
        );
        assert!(
            f.svc
                .principal(&req(Listener::Public, Some("garbage")))
                .is_none()
        );
    }

    #[test]
    fn idle_and_absolute_expiry() {
        let f = Fixture::new();
        let token = f.svc.test_sign_in("W1ABC", admin());
        let c = cookie_for(&token);
        // Used every six days, it lives past the seven-day idle limit...
        for _ in 0..4 {
            f.advance(6 * 86_400);
            assert!(f.svc.principal(&req(Listener::Public, Some(&c))).is_some());
        }
        // ...but not past the 30-day absolute cap.
        f.advance(6 * 86_400 + 1);
        assert!(f.svc.principal(&req(Listener::Public, Some(&c))).is_none());

        let token = f.svc.test_sign_in("W2DEF", admin());
        let c = cookie_for(&token);
        f.advance(7 * 86_400 + 1);
        assert!(
            f.svc.principal(&req(Listener::Public, Some(&c))).is_none(),
            "idle for more than seven days"
        );
    }

    #[test]
    fn last_seen_is_flushed_hourly_not_per_request() {
        let f = Fixture::new();
        let token = f.svc.test_sign_in("W1ABC", admin());
        let c = cookie_for(&token);
        let path = store::store_path(&f.svc.settings.state_dir);
        let before = std::fs::read(&path).unwrap();
        f.advance(60);
        assert!(f.svc.principal(&req(Listener::Public, Some(&c))).is_some());
        assert_eq!(
            std::fs::read(&path).unwrap(),
            before,
            "a minute later: no write"
        );
        f.advance(LAST_SEEN_FLUSH_SECS);
        assert!(f.svc.principal(&req(Listener::Public, Some(&c))).is_some());
        assert_ne!(
            std::fs::read(&path).unwrap(),
            before,
            "an hour later: written"
        );
    }

    #[test]
    fn the_role_is_read_per_request_and_deleting_a_user_ends_their_sessions() {
        let f = Fixture::new();
        let token = f.svc.test_sign_in("W1ABC", admin());
        let c = cookie_for(&token);
        let id = f.svc.read(|d| d.user_by_name("W1ABC").unwrap().id);
        f.svc
            .mutate(|d| {
                d.user_mut(id).unwrap().role = viewer();
                Ok(())
            })
            .ok()
            .unwrap();
        let p = f.svc.principal(&req(Listener::Public, Some(&c))).unwrap();
        assert!(!p.is_admin(&f.svc.settings.roles), "demoted at once");
        f.svc
            .mutate(|d| {
                remove_user(d, id);
                Ok(())
            })
            .ok()
            .unwrap();
        assert!(f.svc.principal(&req(Listener::Public, Some(&c))).is_none());
        assert!(f.svc.read(|d| d.sessions.is_empty()));
    }

    /// A store replaced by another file of the same length, mode and
    /// modified time (a rename over it, a restore that keeps times) is still
    /// seen: the inode is part of the stamp.
    #[cfg(unix)]
    #[test]
    fn a_store_renamed_over_with_the_same_stat_is_reloaded() {
        use std::os::unix::fs::PermissionsExt;
        let f = Fixture::new();
        f.svc.test_sign_in("W1ABC", admin());
        let path = store::store_path(&f.svc.settings.state_dir);
        let meta = std::fs::metadata(&path).unwrap();
        let swapped = std::fs::read_to_string(&path)
            .unwrap()
            .replace("W1ABC", "W1ABD");
        let tmp = path.with_extension("swap");
        std::fs::write(&tmp, swapped).unwrap();
        std::fs::set_permissions(
            &tmp,
            std::fs::Permissions::from_mode(meta.permissions().mode()),
        )
        .unwrap();
        std::fs::File::options()
            .write(true)
            .open(&tmp)
            .unwrap()
            .set_modified(meta.modified().unwrap())
            .unwrap();
        std::fs::rename(&tmp, &path).unwrap();
        let names: Vec<String> = crate::admin::users(&f.svc)
            .into_iter()
            .map(|(n, _)| n)
            .collect();
        assert_eq!(names, vec!["W1ABD".to_string()]);
    }

    #[test]
    fn a_loopback_peer_on_the_local_listener_is_the_local_peer() {
        let f = Fixture::new();
        let mut r = req(Listener::Local, None);
        r.peer = Some("127.0.0.1:5555".parse().unwrap());
        r.host = Some("localhost:8730");
        assert!(matches!(f.svc.principal(&r), Some(Principal::LocalPeer)));
        let mut fwd = r;
        fwd.forwarded_for = Some("198.51.100.7");
        assert!(
            f.svc.principal(&fwd).is_none(),
            "a proxy header ends the bypass"
        );
        let mut public = r;
        public.listener = Listener::Public;
        assert!(
            f.svc.principal(&public).is_none(),
            "never on the public bind"
        );
        let mut lan = r;
        lan.peer = Some("192.168.1.9:5555".parse().unwrap());
        assert!(
            f.svc.principal(&lan).is_none(),
            "a LAN peer needs a session"
        );

        let strict = Fixture::with(|s| s.local_peer_login = true);
        assert!(
            strict.svc.principal(&r).is_none(),
            "local_peer_login = true"
        );
    }

    #[test]
    fn a_disabled_store_trusts_no_session_but_the_local_peer_still_works() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(store::store_path(dir.path()), b"{\"version\": 9}").unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(
                store::store_path(dir.path()),
                std::fs::Permissions::from_mode(0o600),
            )
            .unwrap();
        }
        let svc = AuthService::open(astar_settings(dir.path()));
        assert!(svc.disabled().unwrap().contains("version 9"));
        let mut r = req(Listener::Local, None);
        r.peer = Some("127.0.0.1:5555".parse().unwrap());
        r.host = Some("localhost:8730");
        assert!(matches!(svc.principal(&r), Some(Principal::LocalPeer)));
        assert!(svc.mutate(|_| Ok(())).is_err(), "and nothing is written");
    }

    #[test]
    fn the_client_key_is_an_ipv4_address_or_an_ipv6_64() {
        let key = |p: &str| {
            let mut r = req(Listener::Public, None);
            r.peer = Some(p.parse().unwrap());
            r.client(&Settings::defaults(Path::new("/tmp/x"), "t")).key
        };
        assert_eq!(key("203.0.113.9:1"), "203.0.113.9");
        assert_eq!(key("[2001:db8:1:2:aaaa::1]:1"), "2001:db8:1:2::/64");
        assert_eq!(
            key("[2001:db8:1:2:ffff:ffff:ffff:ffff]:1"),
            "2001:db8:1:2::/64",
            "anywhere in one /64 is one client"
        );
        assert_ne!(key("[2001:db8:1:3::1]:1"), key("[2001:db8:1:2::1]:1"));
        assert_eq!(
            key("[::ffff:203.0.113.9]:1"),
            "203.0.113.9",
            "mapped v4 is v4"
        );
        let mut none = req(Listener::Public, None);
        none.peer = None;
        assert_eq!(
            none.client(&Settings::defaults(Path::new("/tmp/x"), "t"))
                .key,
            ""
        );
    }

    #[test]
    fn step_up_freshness() {
        let f = Fixture::new();
        let token = f.svc.test_sign_in("W1ABC", admin());
        let c = cookie_for(&token);
        let p = f.svc.principal(&req(Listener::Public, Some(&c))).unwrap();
        assert!(p.stepped_up(f.svc.now(), f.svc.settings.step_up_secs));
        f.advance(f.svc.settings.step_up_secs + 1);
        let p = f.svc.principal(&req(Listener::Public, Some(&c))).unwrap();
        assert!(!p.stepped_up(f.svc.now(), f.svc.settings.step_up_secs));
        assert!(Principal::LocalPeer.stepped_up(f.svc.now(), 0));
    }

    #[test]
    fn only_admin_role_is_admin() {
        let roles = Roles {
            admin: "owner".into(),
            others: vec!["viewer".into(), "editor".into()],
        };
        let f = Fixture::with(|s| s.roles = roles.clone());
        let editor = f.svc.test_sign_in("ED1TOR", Role::new("editor"));
        let owner = f.svc.test_sign_in("0WNER", Role::new("owner"));
        let p = f
            .svc
            .principal(&req(Listener::Public, Some(&cookie_for(&editor))))
            .unwrap();
        assert!(!p.is_admin(&roles), "an editor is not admin");
        let p = f
            .svc
            .principal(&req(Listener::Public, Some(&cookie_for(&owner))))
            .unwrap();
        assert!(p.is_admin(&roles), "the owner is");
        assert!(Principal::LocalPeer.is_admin(&roles));
    }

    #[test]
    fn a_stored_role_not_declared_is_never_admin() {
        let f = Fixture::new();
        let token = f.svc.test_sign_in("R00T", Role::new("superuser"));
        let p = f
            .svc
            .principal(&req(Listener::Public, Some(&cookie_for(&token))))
            .expect("an undeclared role still signs in");
        assert!(!f.svc.settings.roles.contains(&Role::new("superuser")));
        assert!(!p.is_admin(&f.svc.settings.roles));
        // Nor does a name differing only in case count.
        let token = f.svc.test_sign_in("ADM1N", Role::new("Admin"));
        let p = f
            .svc
            .principal(&req(Listener::Public, Some(&cookie_for(&token))))
            .unwrap();
        assert!(!p.is_admin(&f.svc.settings.roles));
    }

    #[test]
    fn astar_settings_keep_astar_cookie_names() {
        let f = Fixture::new();
        assert_eq!(
            session::session_cookie(&f.svc.settings.cookies, true),
            "__Host-astar_session"
        );
        assert_eq!(
            session::session_cookie(&f.svc.settings.cookies, false),
            "astar_session"
        );
        assert_eq!(f.svc.settings.product_name, "astar");
        let token = f.svc.test_sign_in("W1ABC", admin());
        let set = f.svc.session_set_cookie(&token, true);
        assert!(set.starts_with("__Host-astar_session="), "{set}");
    }

    #[test]
    fn the_local_peer_is_audited_as_console() {
        assert_eq!(Principal::LocalPeer.audit_name(), "console");
    }

    #[test]
    fn a_disabled_store_names_the_realm() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(store::store_path(dir.path()), b"{\"version\": 9}").unwrap();
        let mut s = astar_settings(dir.path());
        let r = AuthService::open(s.clone()).mutate(|_| Ok(())).unwrap_err();
        assert!(r.message.contains("this site"), "{}", r.message);
        s.realm_label = Some("node 12345".into());
        let r = AuthService::open(s.clone()).mutate(|_| Ok(())).unwrap_err();
        assert!(r.message.contains("node 12345"), "{}", r.message);
        // With a noun, as astar always said it.
        s.wording.noun = Some("node".into());
        let r = AuthService::open(s).mutate(|_| Ok(())).unwrap_err();
        assert_eq!(
            r.message,
            "Sign-in is disabled on this node; the admin page on the node itself says why."
        );
    }

    #[test]
    fn limits_match_astar() {
        assert_eq!(LAST_SEEN_FLUSH_SECS, 3600);
        assert_eq!(crate::ceremony::CAP, 1024);
        assert_eq!(crate::ceremony::PER_CLIENT, 8);
        assert_eq!(crate::ceremony::TTL_SECS, 300);
        assert_eq!(crate::limits::BEGINS_PER_MINUTE, 20);
        assert_eq!(crate::limits::TOTP_FAILURES_PER_HOUR, 30);
        assert_eq!(crate::limits::MAX_IPS, 4096);
        assert_eq!(crate::totp::FAILURES_PER_LOCKOUT, 5);
        assert_eq!(crate::totp::FIRST_LOCKOUT_SECS, 900);
        assert_eq!(crate::totp::MAX_LOCKOUT_SECS, 86_400);
        assert_eq!(crate::totp::STRANGER_LOCKOUT_SECS, 900);
        assert_eq!(crate::totp::MAX_SOURCES, 16);
        assert_eq!(crate::totp::MAX_DECOYS, 4096);
        assert_eq!(crate::flows::INVITE_MAX_SECS, 7 * 86_400);
        assert_eq!(crate::flows::INVITE_MIN_SECS, 300);
        assert_eq!(crate::flows::INVITE_KEEP_SECS, 7 * 86_400);
        assert_eq!(crate::manage::REENROL_SECS, 900);
        assert_eq!(crate::totp::ENROL_ATTEMPTS, 5);
    }
}
