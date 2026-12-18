// touchgate — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-or-later

//! [`Settings`]: what the embedding app configures sign-in to do — where
//! the store lives, the product's name, its roles, where the pages and the
//! API are mounted, the cookies' names, and the session lifetimes.
//!
//! astar fills these from `node.toml`; another app fills them however it
//! likes. [`Settings::defaults`] is what a new app (or a test) starts from.

use std::path::{Path, PathBuf};

use crate::store::Role;

/// The roles an app declares: exactly one that is admin, and any others.
///
/// A user's role is a name in the store. Only the name in `admin` is ever
/// an admin; a stored name that is not declared here is a role with no
/// rights at all, never an admin.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Roles {
    /// The admin role's name (astar: `"admin"`).
    pub admin: String,
    /// Every other role's name (astar: `["viewer"]`).
    pub others: Vec<String>,
}

/// Which forwarding headers a trusted proxy is believed to set.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ProxyHeader {
    /// `X-Forwarded-For` and `X-Forwarded-Proto`; `Forwarded` is ignored.
    #[default]
    XForwardedFor,
    /// `Forwarded` (`for=`, `proto=`); the `X-Forwarded-*` pair is ignored.
    Forwarded,
}

/// A set of roles that cannot work: see [`Roles::validate`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SettingsError(pub String);

impl std::fmt::Display for SettingsError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for SettingsError {}

impl Roles {
    /// Roles with `admin` as the admin role's name and `others` as the rest,
    /// checked by [`Self::validate`].
    ///
    /// # Errors
    /// When [`Self::validate`] refuses them.
    pub fn new(admin: &str, others: &[&str]) -> Result<Self, SettingsError> {
        let r = Self {
            admin: admin.to_string(),
            others: others.iter().map(|o| (*o).to_string()).collect(),
        };
        r.validate()?;
        Ok(r)
    }

    /// Refuse an empty name, a name with whitespace, and an `others` entry equal to the admin name
    /// (which would be two roles with one name).
    ///
    /// # Errors
    /// With what is wrong.
    pub fn validate(&self) -> Result<(), SettingsError> {
        if self.admin.is_empty() {
            return Err(SettingsError("the admin role needs a name".into()));
        }
        if self.others.iter().any(String::is_empty) {
            return Err(SettingsError("a role needs a name".into()));
        }
        if std::iter::once(&self.admin)
            .chain(&self.others)
            .any(|r| r.chars().any(|c| c.is_whitespace() || c.is_control()))
        {
            return Err(SettingsError(
                "a role's name cannot hold whitespace: the users page lists them separated by spaces"
                    .into(),
            ));
        }
        if self.others.contains(&self.admin) {
            return Err(SettingsError(format!(
                "the role {:?} is declared both as admin and as another role",
                self.admin
            )));
        }
        Ok(())
    }

    /// Whether `role` is one this app declares.
    #[must_use]
    pub fn contains(&self, role: &Role) -> bool {
        role.as_str() == self.admin || self.others.iter().any(|o| o == role.as_str())
    }

    /// The declared role called `name`, or `None` for a name this app does
    /// not declare: what API input is checked against.
    #[must_use]
    pub fn parse(&self, name: &str) -> Option<Role> {
        let role = Role::new(name);
        self.contains(&role).then_some(role)
    }

    /// The admin role.
    #[must_use]
    pub fn admin_role(&self) -> Role {
        Role::new(&self.admin)
    }
}

/// Where the sign-in pages and the API are mounted.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Mounts {
    /// The pages: sign-in, account, users (default `/admin`).
    pub pages: String,
    /// The JSON API the pages call (default `/auth`).
    pub api: String,
}

impl Mounts {
    /// Refuse a mount that is not an absolute path without a trailing `/`,
    /// or that holds anything but unreserved URL characters and `/`: the
    /// mounts are written into the pages and their scripts as they are.
    /// The two must differ, and neither may be `/` alone.
    ///
    /// # Errors
    /// With what is wrong.
    pub fn validate(&self) -> Result<(), SettingsError> {
        for (what, m) in [("pages", &self.pages), ("api", &self.api)] {
            let ok = m.len() > 1
                && m.starts_with('/')
                && !m.ends_with('/')
                && !m.contains("//")
                && !m.split('/').any(|seg| seg == "." || seg == "..")
                && m.bytes().all(|b| {
                    b.is_ascii_alphanumeric() || matches!(b, b'/' | b'-' | b'_' | b'.' | b'~')
                });
            if !ok {
                return Err(SettingsError(format!(
                    "the {what} mount {m:?} must be a path like /admin: a leading /, no trailing /, letters, digits and - _ . ~"
                )));
            }
        }
        if self.pages == self.api {
            return Err(SettingsError(
                "the pages and the API need different mounts".into(),
            ));
        }
        Ok(())
    }
}

/// The names of the four cookies: the session and the in-flight ceremony,
/// each over HTTPS (a `__Host-` name, pinned to the exact origin) and over
/// plain HTTP (which only a loopback page or `localhost` ever uses).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CookieNames {
    pub session_tls: String,
    pub session_plain: String,
    pub ceremony_tls: String,
    pub ceremony_plain: String,
}

/// What sign-in is configured to do.
// Each flag is an independent switch an app sets; an enum would not help.
#[allow(clippy::struct_excessive_bools)]
#[derive(Clone)]
pub struct Settings {
    /// Where `auth.json` lives.
    pub state_dir: PathBuf,
    /// The product's name: the relying party's name in the browser's
    /// passkey prompt, and the issuer an authenticator app shows.
    pub product_name: String,
    /// What this deployment is called in sentences such as "invited you as
    /// an admin of ...", or `None` for "this site". (astar: its node number.)
    pub realm_label: Option<String>,
    /// The roles this app declares.
    pub roles: Roles,
    /// Where the pages and the API are mounted.
    pub mounts: Mounts,
    /// The cookies' names.
    pub cookies: CookieNames,
    /// A loopback peer on the local listener must sign in like anyone else
    /// (astar's `[control] loopback_login`). Off: such a peer is the local
    /// console, an admin.
    pub local_peer_login: bool,
    /// Whether the app's status pages are open to anyone. Carried for the
    /// app's own gate (astar reads it); touchgate itself does not enforce
    /// it.
    pub anonymous_status: bool,
    /// Whether the app serves its admin pages on the public listener.
    /// Carried for the app's own gate (astar reads it); touchgate itself
    /// does not enforce it, and its pages answer on every listener the app
    /// mounts them on.
    pub admin_on_public: bool,
    /// Whether authenticator-app codes work over plain HTTP on the public
    /// listener: for a page that can't be encrypted (amail, over an
    /// amateur-radio mesh). On, the code sign-in and step-up, the
    /// invitation page's app-code enrolment and adding a replacement app
    /// code answer over plain HTTP, with the plain cookie names; every
    /// passkey, key and management route still answers `https_required`,
    /// and an invite that ends at an admin `admin_invite_needs_https`.
    /// Off by default.
    pub totp_over_plain_http: bool,
    /// The role an admin's authenticator-app sign-in gets, or `None`. Unset
    /// (the default), codes never sign an admin in. Set, they do, and that
    /// session acts with this role (a declared role other than admin) for
    /// its whole life, at every check: amail gives an app code mail rights
    /// only. Checked by [`Settings::validate`].
    pub totp_session_role: Option<String>,
    /// Whether only a passkey or security key confirms it's you. On, a code
    /// step-up is accepted but never counts, so a session signed in with
    /// a code can't reach anything behind `Need::StepUp`. Off by default.
    pub step_up_passkey_only: bool,
    /// The relying-party ID, when a parent domain is configured.
    pub rp_id: Option<String>,
    /// The normalised public hostnames. Carried for the app's own use
    /// (astar's settings checks); touchgate itself does not read it: the
    /// relying-party ID comes from the request's host, or from `rp_id`.
    pub public_hostnames: Vec<String>,
    /// A session unused for this long ends, in seconds.
    pub idle_secs: u64,
    /// A session ends this long after sign-in whatever, in seconds.
    pub max_secs: u64,
    /// How recently a credential must have been used for a sensitive
    /// change, in seconds.
    pub step_up_secs: u64,
    /// Proxies whose forwarding headers are believed. Empty by default.
    pub trusted_proxies: Vec<ipnet::IpNet>,
    /// The header family the trusted proxies set (the other is ignored for
    /// the client's address and scheme).
    pub proxy_header: ProxyHeader,
    /// Extra CSS the pages load, or `None`.
    pub app_css: Option<String>,
    /// Stylesheets of the app's own that every page links before
    /// `auth.css` (astar: `["/style.css"]`), each a path on this origin;
    /// see [`Settings::validate_extra_stylesheets`]. Empty by default:
    /// `auth.css` then styles the pages on its own.
    pub extra_stylesheets: Vec<String>,
    /// Paths outside the pages' mount that the sign-in page may send a
    /// browser to after sign-in (astar: `["/nets/"]`). Each starts and ends
    /// with `/`; see [`Settings::validate_next_prefixes`].
    pub extra_next_prefixes: Vec<String>,
    /// What the pages and messages call things: the page title, the
    /// deployment's noun, role labels, the name field, back links and the
    /// first-admin hint. Every field defaults to touchgate's own words; see
    /// [`Wording`].
    pub wording: Wording,
}

impl Settings {
    /// Defaults for `product_name`, with the store in `state_dir`: what a
    /// new app or a test starts from.
    #[must_use]
    pub fn defaults(state_dir: &Path, product_name: &str) -> Self {
        Self {
            state_dir: state_dir.to_path_buf(),
            product_name: product_name.to_string(),
            realm_label: None,
            roles: Roles {
                admin: "admin".to_string(),
                others: vec!["viewer".to_string()],
            },
            mounts: Mounts {
                pages: "/admin".to_string(),
                api: "/auth".to_string(),
            },
            cookies: CookieNames {
                session_tls: "__Host-tg_session".to_string(),
                session_plain: "tg_session".to_string(),
                ceremony_tls: "__Host-tg_ceremony".to_string(),
                ceremony_plain: "tg_ceremony".to_string(),
            },
            local_peer_login: false,
            anonymous_status: true,
            admin_on_public: true,
            totp_over_plain_http: false,
            totp_session_role: None,
            step_up_passkey_only: false,
            rp_id: None,
            public_hostnames: Vec::new(),
            idle_secs: 7 * 86_400,
            max_secs: 30 * 86_400,
            step_up_secs: 10 * 60,
            trusted_proxies: Vec::new(),
            proxy_header: ProxyHeader::default(),
            app_css: None,
            extra_stylesheets: Vec::new(),
            extra_next_prefixes: Vec::new(),
            wording: Wording::default(),
        }
    }

    /// Every check a service runs on its settings before it opens: the
    /// roles ([`Roles::validate`]), the mounts ([`Mounts::validate`]), the
    /// next prefixes ([`Self::validate_next_prefixes`]), the wording
    /// ([`Wording::validate`]), the extra stylesheets
    /// ([`Self::validate_extra_stylesheets`]) and the app-code session role
    /// ([`Self::validate_totp_session_role`]). An app can call it while it
    /// reads its own configuration, to report a mistake its own way.
    ///
    /// # Errors
    /// The first check that fails, with what is wrong.
    pub fn validate(&self) -> Result<(), SettingsError> {
        let with = |what: &str, e: SettingsError| SettingsError(format!("invalid {what}: {e}"));
        self.roles.validate().map_err(|e| with("roles", e))?;
        self.mounts.validate().map_err(|e| with("mounts", e))?;
        self.validate_next_prefixes()
            .map_err(|e| with("next prefixes", e))?;
        self.wording
            .validate(&self.roles)
            .map_err(|e| with("wording", e))?;
        self.validate_extra_stylesheets()
            .map_err(|e| with("extra stylesheets", e))?;
        self.validate_totp_session_role()
            .map_err(|e| with("totp_session_role", e))?;
        Ok(())
    }

    /// Refuse a `totp_session_role` that is the admin role or a role the
    /// app does not declare: an app code must never act as an admin.
    ///
    /// # Errors
    /// With what is wrong.
    pub fn validate_totp_session_role(&self) -> Result<(), SettingsError> {
        let Some(name) = &self.totp_session_role else {
            return Ok(());
        };
        if *name == self.roles.admin {
            return Err(SettingsError(format!(
                "{name:?} is the admin role; an app code's session needs a lesser one"
            )));
        }
        if !self.roles.others.iter().any(|o| o == name) {
            return Err(SettingsError(format!("the role {name:?} is not declared")));
        }
        Ok(())
    }

    /// The role an admin's app-code session is capped to, when one is set.
    #[must_use]
    pub fn totp_cap(&self) -> Option<Role> {
        self.totp_session_role.as_deref().map(Role::new)
    }

    /// Refuse an `extra_next_prefixes` entry that does not start and end
    /// with `/`, has a `//` or a `.`/`..` segment, or holds anything but
    /// unreserved URL characters and `/`: the list is written into the
    /// sign-in page as it is.
    ///
    /// # Errors
    /// With what is wrong.
    pub fn validate_next_prefixes(&self) -> Result<(), SettingsError> {
        for p in &self.extra_next_prefixes {
            let ok = p.len() > 1
                && p.starts_with('/')
                && p.ends_with('/')
                && !p.contains("//")
                && !p.split('/').any(|seg| seg == "." || seg == "..")
                && p.bytes().all(|b| {
                    b.is_ascii_alphanumeric() || matches!(b, b'/' | b'-' | b'_' | b'.' | b'~')
                });
            if !ok {
                return Err(SettingsError(format!(
                    "the next prefix {p:?} must be a path like /nets/: a leading and a trailing /, letters, digits and - _ . ~"
                )));
            }
        }
        Ok(())
    }

    /// Refuse an `extra_stylesheets` entry that is not a path on this
    /// origin: it must start with a single `/` and hold no quote, angle
    /// bracket, backslash, space or control character, since the list is
    /// written into every page's `href` as it is.
    ///
    /// # Errors
    /// With what is wrong.
    pub fn validate_extra_stylesheets(&self) -> Result<(), SettingsError> {
        for h in &self.extra_stylesheets {
            let ok = h.starts_with('/')
                && !h.starts_with("//")
                && h.bytes().all(|b| {
                    b.is_ascii_graphic() && !matches!(b, b'"' | b'\'' | b'<' | b'>' | b'\\' | b'`')
                });
            if !ok {
                return Err(SettingsError(format!(
                    "the stylesheet {h:?} must be a path on this origin like /style.css: a leading single /, and no quote, angle bracket, backslash or space"
                )));
            }
        }
        Ok(())
    }

    /// What a sentence calls this deployment: the realm label when one is
    /// set, otherwise "this <noun>" when [`Wording::noun`] is set, otherwise
    /// "this site".
    #[must_use]
    pub fn realm(&self) -> String {
        self.realm_label
            .clone()
            .or_else(|| self.wording.noun.as_ref().map(|n| format!("this {n}")))
            .unwrap_or_else(|| "this site".to_string())
    }

    /// "this <noun>" when [`Wording::noun`] is set, else [`Self::realm`]:
    /// what a message about the whole deployment ("Sign-in is disabled on
    /// ...") names.
    #[must_use]
    pub fn this_place(&self) -> String {
        match &self.wording.noun {
            Some(n) => format!("this {n}"),
            None => self.realm(),
        }
    }

    /// "the <noun>" when [`Wording::noun`] is set, else "the `default`":
    /// "Something went wrong on the server."
    #[must_use]
    pub fn the(&self, default: &str) -> String {
        format!("the {}", self.wording.noun.as_deref().unwrap_or(default))
    }

    /// "on this <noun>" when [`Wording::noun`] is set, else "here": "That
    /// key is already registered here."
    #[must_use]
    pub fn on_this(&self) -> String {
        match &self.wording.noun {
            Some(n) => format!("on this {n}"),
            None => "here".to_string(),
        }
    }
}

/// One role's name as people read it on the pages (astar: `viewer` is
/// "Listener", plural "listeners").
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RoleLabel {
    /// The role's name, as declared in [`Roles`].
    pub role: String,
    /// What a button shows ("Listener"); lower-cased in sentences.
    pub label: String,
    /// The plural, lower case, for sentences ("listeners").
    pub plural: String,
}

/// The name field on the sign-in, invite and users pages.
#[derive(Clone, Debug, PartialEq, Eq, Default)]
pub struct NameField {
    /// What the field asks for after "Your " (default "name"; astar "name
    /// or callsign").
    pub label: Option<String>,
    /// The users page's invite-name placeholder (astar "W1ABC"); none by
    /// default.
    pub placeholder: Option<String>,
    /// The fields' `autocapitalize` (astar "characters"); none by default.
    pub autocapitalize: Option<String>,
    /// Added to "Choose a name first" on the invite page (astar "your
    /// callsign is ideal").
    pub advice: Option<String>,
}

/// How to make the first admin invite, shown when there is no admin yet:
/// on the sign-in page, and in the first-admin banner the app's own page
/// shows on the local listener.
///
/// The sign-in page shows `lead`, then `command` as a code block, then one
/// line per `elsewhere` entry: its lead-in, then its command as code. The
/// banner shows `banner_lead`, then `command` as code.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Bootstrap {
    /// Before the command on the sign-in page (astar: "On the node, make
    /// the first admin invite and open the link it prints:").
    pub lead: String,
    /// The command that makes the first admin invite.
    pub command: String,
    /// Other places to run it: a lead-in and a command line (astar: "In the
    /// container:" and its `podman exec` line).
    pub elsewhere: Vec<(String, String)>,
    /// Before the command in the banner (astar: "Or from a shell on the
    /// node:").
    pub banner_lead: String,
}

/// What the pages and the messages call things. Every field is optional,
/// and an empty `Wording` (the default) is touchgate's own words. Text is
/// HTML-escaped on the pages and JSON-encoded for the scripts, so any text
/// is safe; [`Wording::validate`] refuses only control characters, an
/// `autocapitalize` browsers do not know, and a label for an undeclared
/// role.
#[derive(Clone, Debug, PartialEq, Eq, Default)]
pub struct Wording {
    /// The pages' `<title>` name and the sign-in page's heading before the
    /// status loads (default: the product's name; astar "astar node").
    pub page_title: Option<String>,
    /// What sentences call the deployment, as a noun (astar "node"): "This
    /// node has no admin yet", "Can't reach the node.", "registered on
    /// this node". `None` keeps touchgate's own words ("this site",
    /// "the server", "here").
    pub noun: Option<String>,
    /// The sign-in page's heading for this deployment, before the host
    /// (astar "Node 12345"); default the realm label.
    pub realm_heading: Option<String>,
    /// The name field.
    pub name_field: NameField,
    /// Labels for roles; a role without one shows its name.
    pub role_labels: Vec<RoleLabel>,
    /// The sign-in and invite pages' link to the app's home page, "/"
    /// (default "Back"; astar "Listen").
    pub home_label: Option<String>,
    /// The account and users pages' link back to the admin pages (default
    /// the product's name; astar "node").
    pub back_label: Option<String>,
    /// What the invite page says to someone signed in who is not an admin
    /// (default "You're signed in to <realm>."; astar "You're signed in.
    /// You can listen to this node.").
    pub signed_in_note: Option<String>,
    /// How to make the first admin invite; default a sentence naming no
    /// command.
    pub bootstrap: Option<Bootstrap>,
    /// What sentences call the local listener (default "local port"; astar
    /// "control port"): "On the control port, sign in from localhost".
    pub local_listener: Option<String>,
}

impl Wording {
    /// Refuse text with control characters, an unknown `autocapitalize`,
    /// and a label for a role `roles` does not declare.
    ///
    /// # Errors
    /// With what is wrong.
    pub fn validate(&self, roles: &Roles) -> Result<(), SettingsError> {
        let mut texts: Vec<&str> = Vec::new();
        texts.extend(self.page_title.as_deref());
        texts.extend(self.noun.as_deref());
        texts.extend(self.realm_heading.as_deref());
        texts.extend(self.name_field.label.as_deref());
        texts.extend(self.name_field.placeholder.as_deref());
        texts.extend(self.name_field.advice.as_deref());
        texts.extend(self.home_label.as_deref());
        texts.extend(self.back_label.as_deref());
        texts.extend(self.signed_in_note.as_deref());
        texts.extend(self.local_listener.as_deref());
        for l in &self.role_labels {
            texts.extend([l.role.as_str(), l.label.as_str(), l.plural.as_str()]);
        }
        if let Some(b) = &self.bootstrap {
            texts.extend([b.lead.as_str(), b.command.as_str(), b.banner_lead.as_str()]);
            for (a, c) in &b.elsewhere {
                texts.extend([a.as_str(), c.as_str()]);
            }
        }
        if let Some(t) = texts.iter().find(|t| t.chars().any(char::is_control)) {
            return Err(SettingsError(format!(
                "the wording {t:?} has a control character"
            )));
        }
        if let Some(a) = &self.name_field.autocapitalize
            && !["off", "none", "on", "sentences", "words", "characters"].contains(&a.as_str())
        {
            return Err(SettingsError(format!(
                "autocapitalize {a:?} is not one browsers know"
            )));
        }
        for l in &self.role_labels {
            if roles.parse(&l.role).is_none() {
                return Err(SettingsError(format!(
                    "a label for the role {:?}, which is not declared",
                    l.role
                )));
            }
        }
        Ok(())
    }

    /// The label for `role`, if one is set.
    #[must_use]
    pub fn role_label(&self, role: &str) -> Option<&RoleLabel> {
        self.role_labels.iter().find(|l| l.role == role)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::session;

    #[test]
    fn defaults_use_tg_cookie_names() {
        let s = Settings::defaults(Path::new("/tmp/x"), "hamlog");
        assert_eq!(s.cookies.session_tls, "__Host-tg_session");
        assert_eq!(s.cookies.session_plain, "tg_session");
        assert_eq!(s.cookies.ceremony_tls, "__Host-tg_ceremony");
        assert_eq!(s.cookies.ceremony_plain, "tg_ceremony");
        assert_eq!(
            session::session_cookie(&s.cookies, true),
            "__Host-tg_session"
        );
        assert_eq!(s.mounts.pages, "/admin");
        assert_eq!(s.mounts.api, "/auth");
        assert_eq!(s.trusted_proxies, Vec::<ipnet::IpNet>::new());
        assert_eq!(s.app_css, None);
        assert_eq!(s.realm(), "this site");
    }

    #[test]
    fn roles_refuse_empty_and_duplicate_names() {
        assert!(Roles::new("admin", &["viewer"]).is_ok());
        assert!(Roles::new("", &["viewer"]).is_err());
        assert!(Roles::new("admin", &[""]).is_err());
        assert!(Roles::new("admin", &["viewer", "admin"]).is_err());
        assert!(Roles::new("admin", &["a b"]).is_err());
        assert!(Roles::new("ad min", &[]).is_err());
    }

    #[test]
    #[should_panic(expected = "admin role needs a name")]
    fn a_service_cannot_be_built_with_an_empty_admin_name() {
        let dir = tempfile::tempdir().unwrap();
        let mut s = Settings::defaults(dir.path(), "t");
        s.roles.admin = String::new();
        let _ = crate::service::AuthService::open(s);
    }

    #[test]
    fn mounts_must_be_plain_paths() {
        let m = |p: &str, a: &str| Mounts {
            pages: p.into(),
            api: a.into(),
        };
        assert!(m("/admin", "/auth").validate().is_ok());
        assert!(m("/account", "/api/auth").validate().is_ok());
        for (p, a) in [
            ("/", "/auth"),
            ("/admin/", "/auth"),
            ("admin", "/auth"),
            ("/admin", "/a\"b"),
            ("/admin", "/admin"),
            ("/a/../b", "/auth"),
            ("/a//b", "/auth"),
            ("", "/auth"),
        ] {
            assert!(m(p, a).validate().is_err(), "{p} {a}");
        }
    }

    #[test]
    fn next_prefixes_must_be_plain_directories() {
        let with = |p: &str| {
            let mut s = Settings::defaults(Path::new("/tmp/x"), "t");
            s.extra_next_prefixes = vec![p.to_string()];
            s.validate_next_prefixes()
        };
        assert!(with("/nets/").is_ok());
        assert!(with("/a/b/").is_ok());
        for bad in [
            "/", "", "nets/", "/nets", "/a//b/", "/a/../", "/a b/", "/a\\b/", "/a\"b/",
        ] {
            assert!(with(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn roles_parse_only_declared_names() {
        let r = Roles {
            admin: "owner".into(),
            others: vec!["viewer".into(), "editor".into()],
        };
        assert_eq!(r.parse("owner"), Some(Role::new("owner")));
        assert_eq!(r.parse("editor"), Some(Role::new("editor")));
        assert_eq!(r.parse("admin"), None);
        assert_eq!(r.parse(""), None);
        assert!(r.contains(&Role::new("viewer")));
        assert!(!r.contains(&Role::new("Viewer")), "names are exact");
    }

    #[test]
    fn extra_stylesheets_must_be_plain_paths() {
        let with = |h: &str| {
            let mut s = Settings::defaults(Path::new("/tmp/x"), "t");
            s.extra_stylesheets = vec![h.to_string()];
            s.validate_extra_stylesheets()
        };
        assert!(with("/style.css").is_ok());
        assert!(with("/a/b.css?v=2").is_ok());
        for bad in [
            "",
            "style.css",
            "//evil.example/x.css",
            "https://e/x.css",
            "/a\"b.css",
            "/a'b",
            "/a<b",
            "/a>b",
            "/a b",
            "/a\\b",
        ] {
            assert!(with(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn wording_nouns() {
        let mut s = Settings::defaults(Path::new("/tmp/x"), "t");
        assert_eq!(s.this_place(), "this site");
        assert_eq!(s.the("server"), "the server");
        assert_eq!(s.on_this(), "here");
        s.realm_label = Some("node 12345".into());
        assert_eq!(s.this_place(), "node 12345");
        s.wording.noun = Some("node".into());
        assert_eq!(s.this_place(), "this node");
        assert_eq!(s.the("server"), "the node");
        assert_eq!(s.on_this(), "on this node");
        assert_eq!(s.realm(), "node 12345", "the label still names it");
        s.realm_label = None;
        assert_eq!(s.realm(), "this node");
    }

    #[test]
    fn role_names_read_as_a_list() {
        let two = Roles::new("admin", &["viewer"]).unwrap();
        assert_eq!(crate::flows::role_names(&two), "admin or viewer");
        let three = Roles::new("owner", &["editor", "guest"]).unwrap();
        assert_eq!(crate::flows::role_names(&three), "owner, editor or guest");
        let one = Roles::new("admin", &[]).unwrap();
        assert_eq!(crate::flows::role_names(&one), "admin");
    }

    #[test]
    fn wording_is_validated() {
        let roles = Roles::new("admin", &["viewer"]).unwrap();
        let ok = Wording::default();
        assert!(ok.validate(&roles).is_ok());
        let w = Wording {
            noun: Some("no\nde".into()),
            ..Wording::default()
        };
        assert!(w.validate(&roles).is_err(), "a control character");
        let mut w = Wording {
            name_field: NameField {
                autocapitalize: Some("shout".into()),
                ..NameField::default()
            },
            ..Wording::default()
        };
        assert!(w.validate(&roles).is_err());
        w.name_field.autocapitalize = Some("characters".into());
        assert!(w.validate(&roles).is_ok());
        w.role_labels = vec![RoleLabel {
            role: "ghost".into(),
            label: "Ghost".into(),
            plural: "ghosts".into(),
        }];
        assert!(w.validate(&roles).is_err(), "an undeclared role");
    }

    #[test]
    fn validate_runs_every_check_and_try_open_returns_its_error() {
        let dir = tempfile::tempdir().unwrap();
        let good = Settings::defaults(dir.path(), "t");
        assert!(good.validate().is_ok());
        let bad: [fn(&mut Settings); 5] = [
            |s| s.roles.admin = String::new(),
            |s| s.mounts.pages = "admin/".into(),
            |s| s.extra_next_prefixes = vec!["nets".into()],
            |s| s.wording.name_field.autocapitalize = Some("shout".into()),
            |s| s.extra_stylesheets = vec!["//evil.example/x.css".into()],
        ];
        for (i, f) in bad.iter().enumerate() {
            let mut s = good.clone();
            f(&mut s);
            assert!(s.validate().is_err(), "case {i}");
            let Err(e) = crate::service::AuthService::try_open(s) else {
                panic!("case {i}: try_open accepted it");
            };
            assert!(e.to_string().starts_with("invalid "), "case {i}: {e}");
        }
        assert!(crate::service::AuthService::try_open(good).is_ok());
    }

    #[test]
    #[should_panic(expected = "invalid wording")]
    fn a_service_refuses_bad_wording() {
        let dir = tempfile::tempdir().unwrap();
        let mut s = Settings::defaults(dir.path(), "t");
        s.wording.name_field.autocapitalize = Some("shout".into());
        let _ = crate::service::AuthService::open(s);
    }
}
