// touchgate — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-or-later

//! What an app's admin command line calls: make an invite, list users, sign
//! a user out everywhere. (astar's `auth/cli.rs`, minus argument parsing,
//! its config file and its talk to a running server's control port: those
//! stay with the app.)
//!
//! An invite link is printed by the app's CLI and is the one place its token
//! leaves this crate; it never reaches a log, the audit or the store (which
//! keeps the token's hash).

use std::path::Path;

use crate::flows::{default_lifetime, invite_record};
use crate::service::{AuthService, Refusal};
use crate::session;
use crate::settings::Settings;
use crate::store::{self, AuditEntry, AuthData, CONSOLE_CREATOR, InviteTarget, Loaded, Role};

/// Who an invite from the console is for.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CliTarget {
    /// A new user with this role.
    Role(Role),
    /// Re-enrol the named user.
    User(String),
}

/// The invite target `target` names in `d`.
///
/// # Errors
/// 404 for a user nobody has.
pub fn resolve(d: &AuthData, target: &CliTarget) -> Result<InviteTarget, Refusal> {
    Ok(match target {
        CliTarget::Role(role) => InviteTarget::NewUser { role: role.clone() },
        CliTarget::User(name) => InviteTarget::User {
            user_id: d
                .user_by_name(name)
                .ok_or_else(|| Refusal::new(404, "unknown_user", format!("no user named {name}")))?
                .id,
        },
    })
}

/// The invite record for `target`, validated against `settings`.
fn console_invite(
    settings: &Settings,
    d: &AuthData,
    target: &CliTarget,
    hash: &str,
    lifetime: Option<u64>,
    now: u64,
) -> Result<store::Invite, Refusal> {
    if let CliTarget::Role(r) = target
        && !settings.roles.contains(r)
    {
        return Err(Refusal::new(
            400,
            "bad_request",
            format!("{:?} is not a role this app declares", r.as_str()),
        ));
    }
    let target = resolve(d, target)?;
    let lifetime = lifetime.unwrap_or_else(|| default_lifetime(&target, &settings.roles.admin));
    Ok(invite_record(
        hash.to_string(),
        target,
        None,
        "console",
        CONSOLE_CREATOR,
        now,
        lifetime,
    ))
}

fn console_audit(now: u64) -> AuditEntry {
    AuditEntry {
        at: now,
        event: "invite_create".into(),
        user: Some("console".into()),
        detail: "from the command line".into(),
        ip: String::new(),
        times: 0,
        since: None,
    }
}

fn link(settings: &Settings, base_url: &str, token: &str) -> String {
    format!(
        "{}{}/invite#{token}",
        base_url.trim_end_matches('/'),
        settings.mounts.pages
    )
}

/// Make an invite through a running service and return its link: the token
/// is made here, and only its hash is stored. `lifetime` is in seconds
/// (default: an hour for an admin or a re-enrolment, a day otherwise).
///
/// # Errors
/// A sentence for the operator: an undeclared role, an unknown user, a
/// store that is disabled or cannot be written.
pub fn invite(
    svc: &AuthService,
    target: &CliTarget,
    lifetime: Option<u64>,
    base_url: &str,
) -> Result<String, String> {
    let token = session::new_token();
    let hash = session::hash_token(&token);
    let now = svc.now();
    svc.mutate(|d| {
        let inv = console_invite(&svc.settings, d, target, &hash, lifetime, now)?;
        d.invites.push(inv);
        d.audit(console_audit(now));
        Ok(())
    })
    .map_err(|r| r.message)?;
    Ok(link(&svc.settings, base_url, &token))
}

/// Make an invite by writing the store itself, under the store lock, with
/// no service of this process. Safe beside a running server: the server
/// notices the changed `auth.json` on its next read or change (see
/// [`AuthService`]), so the invite is redeemable without a restart and is
/// not overwritten by the server's next write. Returns the link.
///
/// # Errors
/// As [`invite`].
pub fn invite_offline(
    state_dir: &Path,
    settings: &Settings,
    target: &CliTarget,
    lifetime: Option<u64>,
    base_url: &str,
) -> Result<String, String> {
    let token = session::new_token();
    let hash = session::hash_token(&token);
    let _held = store::lock(state_dir)?;
    let mut d = load_for_cli(state_dir)?;
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |t| t.as_secs());
    let inv = console_invite(settings, &d, target, &hash, lifetime, now).map_err(|r| r.message)?;
    d.invites.push(inv);
    d.audit(console_audit(now));
    store::write_locked(state_dir, &d)?;
    Ok(link(settings, base_url, &token))
}

/// The store for a CLI that writes it: refused when sign-in would be.
fn load_for_cli(dir: &Path) -> Result<AuthData, String> {
    match store::load(dir) {
        Loaded::Ok(d) => Ok(d),
        Loaded::Disabled(why) => Err(why),
    }
}

/// Every user's name and role, in the order the store holds them.
#[must_use]
pub fn users(svc: &AuthService) -> Vec<(String, Role)> {
    svc.read(|d| {
        d.users
            .iter()
            .map(|u| (u.name.clone(), u.role.clone()))
            .collect()
    })
}

/// Sign `user` out of every session and withdraw the invites they made;
/// the number of sessions ended. Audited as `session_revoke` by the
/// console, as the `cli/revoke-sessions` route is.
///
/// # Errors
/// An unknown user, or a store that cannot be written.
pub fn revoke_sessions(svc: &AuthService, user: &str) -> Result<usize, String> {
    let now = svc.now();
    svc.mutate(|d| {
        let (id, name) = d
            .user_by_name(user)
            .map(|u| (u.id, u.name.clone()))
            .ok_or_else(|| Refusal::new(404, "unknown_user", format!("no user named {user}")))?;
        let before = d.sessions.len();
        d.sessions.retain(|s| s.user_id != id);
        let n = before - d.sessions.len();
        let invites = d.withdraw_invites_by(id, false);
        d.audit(AuditEntry {
            at: now,
            event: "session_revoke".into(),
            user: Some("console".into()),
            detail: format!("{name}: everywhere ({n}), {invites} pending invite(s) withdrawn"),
            ip: String::new(),
            times: 0,
            since: None,
        });
        Ok(n)
    })
    .map_err(|r| r.message)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::service::tests::{Fixture, admin, viewer};

    const BASE: &str = "https://node.example.test";

    fn token_of(link: &str) -> &str {
        link.split_once('#').expect("a fragment").1
    }

    #[test]
    fn invite_offline_writes_store_and_returns_link() {
        let f = Fixture::new();
        let link = invite_offline(
            &f.svc.settings.state_dir,
            &f.svc.settings,
            &CliTarget::Role(admin()),
            None,
            BASE,
        )
        .unwrap();
        assert!(link.starts_with(&format!("{BASE}/admin/invite#")), "{link}");
        let hash = crate::session::hash_token(token_of(&link));
        let d = match crate::store::load(&f.svc.settings.state_dir) {
            crate::store::Loaded::Ok(d) => d,
            crate::store::Loaded::Disabled(w) => panic!("{w}"),
        };
        let inv = d
            .invites
            .iter()
            .find(|i| i.hash == hash)
            .expect("stored by hash");
        assert_eq!(inv.created_by, "console");
        assert_eq!(
            inv.expires - inv.created,
            3600,
            "an admin invite lives an hour"
        );
        assert!(d.audit.iter().any(|e| e.event == "invite_create"));
        let on_disk =
            std::fs::read_to_string(crate::store::store_path(&f.svc.settings.state_dir)).unwrap();
        assert!(
            !on_disk.contains(token_of(&link)),
            "the token is never stored"
        );
    }

    #[test]
    fn invite_offline_uses_the_pages_mount_and_trims_the_base() {
        let f = Fixture::with(|s| {
            s.mounts = crate::settings::Mounts {
                pages: "/account".into(),
                api: "/api/auth".into(),
            };
        });
        let link = invite_offline(
            &f.svc.settings.state_dir,
            &f.svc.settings,
            &CliTarget::Role(viewer()),
            Some(7200),
            &format!("{BASE}/"),
        )
        .unwrap();
        assert!(
            link.starts_with(&format!("{BASE}/account/invite#")),
            "{link}"
        );
    }

    #[test]
    fn invite_refuses_an_undeclared_role_and_an_unknown_user() {
        let f = Fixture::new();
        let (dir, s) = (&f.svc.settings.state_dir, &f.svc.settings);
        let e = invite_offline(
            dir,
            s,
            &CliTarget::Role(crate::store::Role::new("ghost")),
            None,
            BASE,
        )
        .unwrap_err();
        assert!(e.contains("ghost"), "{e}");
        let e = invite_offline(dir, s, &CliTarget::User("NOBODY".into()), None, BASE).unwrap_err();
        assert!(e.contains("NOBODY"), "{e}");
        assert!(invite(&f.svc, &CliTarget::User("NOBODY".into()), None, BASE).is_err());
    }

    #[test]
    fn invite_through_the_service_is_redeemable_state() {
        let f = Fixture::new();
        f.svc.test_sign_in("W1ABC", viewer());
        let link = invite(&f.svc, &CliTarget::User("w1abc".into()), None, BASE).unwrap();
        let hash = crate::session::hash_token(token_of(&link));
        assert!(f.svc.read(|d| d.invites.iter().any(|i| i.hash == hash)));
        assert!(
            f.svc
                .read(|d| d.audit.iter().any(|e| e.event == "invite_create"))
        );
    }

    #[test]
    fn users_lists_names_and_roles_and_revoke_signs_them_out() {
        let f = Fixture::new();
        let t = f.svc.test_sign_in("W1ABC", admin());
        f.svc.test_sign_in("V1", viewer());
        let mut list = users(&f.svc);
        list.sort_by(|a, b| a.0.cmp(&b.0));
        assert_eq!(
            list,
            vec![("V1".to_string(), viewer()), ("W1ABC".to_string(), admin())]
        );
        assert!(f.svc.session_user(&t).is_some());
        assert_eq!(revoke_sessions(&f.svc, "w1abc"), Ok(1));
        assert!(f.svc.session_user(&t).is_none());
        let entry = f.svc.read(|d| d.audit.back().cloned()).expect("audited");
        assert_eq!(entry.event, "session_revoke");
        assert_eq!(entry.user.as_deref(), Some("console"));
        assert!(
            entry.detail.starts_with("W1ABC: everywhere (1)"),
            "{}",
            entry.detail
        );
        assert_eq!(revoke_sessions(&f.svc, "w1abc"), Ok(0));
        assert!(
            revoke_sessions(&f.svc, "nobody")
                .unwrap_err()
                .contains("nobody")
        );
    }

    #[test]
    fn invite_offline_waits_for_the_store_lock() {
        let f = Fixture::new();
        let dir = f.svc.settings.state_dir.clone();
        let held = crate::store::lock(&dir).unwrap();
        let done = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
        let d2 = std::sync::Arc::clone(&done);
        let s = f.svc.settings.clone();
        let h = std::thread::spawn(move || {
            let r = invite_offline(&s.state_dir, &s, &CliTarget::Role(viewer()), None, BASE);
            d2.store(true, std::sync::atomic::Ordering::SeqCst);
            r
        });
        std::thread::sleep(std::time::Duration::from_millis(300));
        assert!(
            !done.load(std::sync::atomic::Ordering::SeqCst),
            "blocked on the lock"
        );
        drop(held);
        assert!(h.join().unwrap().is_ok());
    }

    fn invite_of(f: &Fixture, link: &str) -> Option<crate::store::Invite> {
        let hash = crate::session::hash_token(token_of(link));
        f.svc
            .read(|d| d.invites.iter().find(|i| i.hash == hash).cloned())
    }

    #[test]
    fn offline_invite_survives_service_mutation() {
        let f = Fixture::new();
        f.svc.test_sign_in("W1ABC", viewer());
        let link = invite_offline(
            &f.svc.settings.state_dir,
            &f.svc.settings,
            &CliTarget::Role(viewer()),
            None,
            BASE,
        )
        .unwrap();
        // An unrelated change by the running service.
        f.svc.test_sign_in("V2", viewer());
        let d = match crate::store::load(&f.svc.settings.state_dir) {
            crate::store::Loaded::Ok(d) => d,
            crate::store::Loaded::Disabled(w) => panic!("{w}"),
        };
        let hash = crate::session::hash_token(token_of(&link));
        assert!(
            d.invites.iter().any(|i| i.hash == hash),
            "the invite is on disk"
        );
        assert!(d.user_by_name("V2").is_some(), "and so is the change");
        assert!(invite_of(&f, &link).is_some());
    }

    #[test]
    fn offline_invite_redeemable_by_running_service() {
        let f = Fixture::new();
        // The offline writer uses the real clock, so the service must too.
        let real = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_secs();
        f.clock.store(real, std::sync::atomic::Ordering::SeqCst);
        f.svc.test_sign_in("BOSS", crate::service::tests::admin());
        let link = invite_offline(
            &f.svc.settings.state_dir,
            &f.svc.settings,
            &CliTarget::Role(viewer()),
            None,
            BASE,
        )
        .unwrap();
        let mut b = crate::tests_e2e::Browser::new(&f.svc);
        let token = token_of(&link).to_string();
        let (st, info) = b.call(
            "POST",
            "/auth/invite/info",
            &serde_json::json!({ "token": token }),
        );
        assert_eq!(st, 200, "{info}");
        assert_eq!(info["role"], "viewer");
        let mut pk = crate::tests_e2e::passkey();
        let (st, v, _) = crate::tests_e2e::redeem(&mut b, &mut pk, &token, "NEWBIE", "passkey");
        assert_eq!(st, 200, "{v}");
    }

    #[test]
    fn an_untrusted_file_written_behind_the_service_disables_it() {
        let f = Fixture::new();
        f.svc.test_sign_in("W1ABC", viewer());
        let path = crate::store::store_path(&f.svc.settings.state_dir);
        std::fs::write(&path, b"{ not json").unwrap();
        assert!(f.svc.disabled().is_some());
        let err = f.svc.mutate(|_| Ok(())).unwrap_err();
        assert_eq!(err.status, 503);
        assert_eq!(
            std::fs::read(&path).unwrap(),
            b"{ not json",
            "never overwritten"
        );
    }
}
