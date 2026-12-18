// touchgate — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-or-later

//! The sign-in pages, embedded: static shells that call the API. Each is
//! served to anyone (the API behind it decides what they may see), under
//! [`crate::http::CSP`]: no inline script or style, no other origin, no
//! framing.
//!
//! The pages live under `settings.mounts.pages` and call the API under
//! `settings.mounts.api`. Both mounts and the product's name are written
//! into the files once, when the service starts ([`Rendered::new`]):
//! `{{PAGES}}`, `{{API}}` and `{{PRODUCT}}` in the sources. The scripts
//! read the API's base from `<meta name="tg-api">` when the page has one.
//!
//! The shared script and stylesheet (`auth.js`, `auth.css`) are served
//! here too, under the pages' mount, so an app's own pages can load them
//! for the user chip and the "Confirm it's you" sheet, with `passkey.js` (the
//! browser's WebAuthn ceremonies, built from `web/passkey.ts`). Every page
//! loads each of `settings.extra_stylesheets` before `auth.css`, which
//! styles a page readably on its own and gives way to the app's rules.
//! When `settings.app_css` is set it is served as `app.css` and every page
//! loads it after `auth.css`.

use crate::http::{Req, Response};
use crate::service::AuthService;
use crate::settings::Settings;

const SIGNIN_HTML: &str = include_str!("../assets/signin.html");
const SIGNIN_JS: &str = include_str!("../assets/signin.js");
const INVITE_HTML: &str = include_str!("../assets/invite.html");
const INVITE_JS: &str = include_str!("../assets/invite.js");
const ACCOUNT_HTML: &str = include_str!("../assets/account.html");
const ACCOUNT_JS: &str = include_str!("../assets/account.js");
const USERS_HTML: &str = include_str!("../assets/users.html");
const USERS_JS: &str = include_str!("../assets/users.js");
const PASSKEY_JS: &str = include_str!("../assets/passkey.js");
const AUTH_JS: &str = include_str!("../assets/auth.js");
const AUTH_CSS: &str = include_str!("../assets/auth.css");
const BASE_CSS: &str = include_str!("../assets/base.css");

const HTML: &str = "text/html; charset=utf-8";
const JS: &str = "application/javascript; charset=utf-8";
const CSS: &str = "text/css; charset=utf-8";

/// Every page and asset, by its name under the pages' mount.
const SOURCES: &[(&str, &str, &str)] = &[
    ("signin", HTML, SIGNIN_HTML),
    ("signin.js", JS, SIGNIN_JS),
    ("invite", HTML, INVITE_HTML),
    ("invite.js", JS, INVITE_JS),
    ("account", HTML, ACCOUNT_HTML),
    ("account.js", JS, ACCOUNT_JS),
    ("users", HTML, USERS_HTML),
    ("users.js", JS, USERS_JS),
    ("auth.js", JS, AUTH_JS),
    ("passkey.js", JS, PASSKEY_JS),
    ("auth.css", CSS, AUTH_CSS),
    ("base.css", CSS, BASE_CSS),
];

/// The line every page loads `auth.css` with; `app.css` follows it.
const AUTH_CSS_LINK: &str = "<link rel=\"stylesheet\" href=\"auth.css\">";

/// One served file: its name under the mount, its type and its body.
pub struct File {
    pub name: &'static str,
    pub content_type: &'static str,
    pub body: String,
}

/// The pages and assets with the mounts and the product's name filled in.
pub struct Rendered {
    files: Vec<File>,
}

/// `s` with `&`, `<`, `>`, `"` and `'` escaped, for HTML text and attributes.
fn escape_html(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            _ => out.push(c),
        }
    }
    out
}

/// The pages' wording placeholders and their HTML, from `s.wording`.
fn html_words(s: &Settings, product: &str) -> Vec<(&'static str, String)> {
    use std::fmt::Write as _;
    let w = &s.wording;
    let esc = |o: Option<&String>, d: &str| o.map_or_else(|| d.to_string(), |v| escape_html(v));
    let attr = |name: &str, v: Option<&String>| {
        v.map_or_else(String::new, |v| format!(" {name}=\"{}\"", escape_html(v)))
    };
    let this = w.noun.as_ref().map_or_else(
        || "this site".to_string(),
        |n| format!("this {}", escape_html(n)),
    );
    let subject = w.noun.as_ref().map_or_else(
        || product.to_string(),
        |n| format!("this {}", escape_html(n)),
    );
    let no_admin = w.noun.as_ref().map_or_else(
        || "There is".to_string(),
        |n| format!("This {} has", escape_html(n)),
    );
    // "listeners" when the one other role has a label, else "other users".
    let others = match s.roles.others.as_slice() {
        [one] => w
            .role_label(one)
            .map_or_else(|| "other users".to_string(), |l| escape_html(&l.plural)),
        _ => "other users".to_string(),
    };
    let bootstrap = match &w.bootstrap {
        None => format!(
            "      <p class=\"hint\">On the machine {product} runs on, make the first admin invite with its admin command, and open the link it prints.</p>"
        ),
        Some(b) => {
            let mut out = format!(
                "      <p class=\"hint\">{}</p>\n      <p class=\"code-block\">{}</p>",
                escape_html(&b.lead),
                escape_html(&b.command)
            );
            for (lead, cmd) in &b.elsewhere {
                let _ = write!(
                    out,
                    "\n      <p class=\"hint\">{} <code>{}</code></p>",
                    escape_html(lead),
                    escape_html(cmd)
                );
            }
            out
        }
    };
    vec![
        ("{{TITLE}}", esc(w.page_title.as_ref(), product)),
        ("{{NO_ADMIN}}", no_admin),
        ("{{BOOTSTRAP}}", bootstrap),
        ("{{NAME_LABEL}}", esc(w.name_field.label.as_ref(), "name")),
        (
            "{{NAME_CAPS}}",
            attr("autocapitalize", w.name_field.autocapitalize.as_ref()),
        ),
        (
            "{{NAME_PLACEHOLDER}}",
            attr("placeholder", w.name_field.placeholder.as_ref()),
        ),
        ("{{HOME}}", esc(w.home_label.as_ref(), "Back")),
        ("{{BACK}}", esc(w.back_label.as_ref(), product)),
        ("{{THIS}}", this),
        ("{{SUBJECT}}", subject),
        ("{{OTHERS}}", others),
    ]
}

/// The wording the scripts read, as a JSON object; `{}` for touchgate's
/// own words. JSON is a JavaScript expression, so it goes into `auth.js` as
/// it is.
fn js_words(s: &Settings) -> String {
    let w = &s.wording;
    let mut v = serde_json::Map::new();
    let mut put = |k: &str, o: Option<&String>| {
        if let Some(x) = o {
            v.insert(k.to_string(), serde_json::Value::String(x.clone()));
        }
    };
    put("noun", w.noun.as_ref());
    put("realm_heading", w.realm_heading.as_ref());
    put("name_advice", w.name_field.advice.as_ref());
    put("signed_in_note", w.signed_in_note.as_ref());
    if !w.role_labels.is_empty() {
        let roles: serde_json::Map<String, serde_json::Value> = w
            .role_labels
            .iter()
            .map(|l| {
                (
                    l.role.clone(),
                    serde_json::json!({ "label": l.label, "plural": l.plural }),
                )
            })
            .collect();
        v.insert("roles".into(), serde_json::Value::Object(roles));
    }
    if let Some(b) = &w.bootstrap {
        v.insert(
            "bootstrap".into(),
            serde_json::json!({ "banner_lead": b.banner_lead, "command": b.command }),
        );
    }
    // Inside a script, "</" could only matter inline; these files are
    // served on their own, but escape it anyway, and the two line
    // separators older engines did not take in a string.
    serde_json::Value::Object(v)
        .to_string()
        .replace("</", "<\\/")
        .replace('\u{2028}', "\\u2028")
        .replace('\u{2029}', "\\u2029")
}

impl Rendered {
    /// Fill in every source for `s`. The mounts are plain paths
    /// ([`crate::settings::Mounts::validate`]), so they go in as they are;
    /// the product's name and [`Settings::wording`] are escaped for HTML on
    /// the pages, and the wording reaches the scripts as JSON
    /// (`{{WORDS}}` in `auth.js`, read by the others as `touchgate.words`).
    #[must_use]
    pub fn new(s: &Settings) -> Self {
        let product = escape_html(&s.product_name);
        // The admin role first, then the rest: the users page's choices.
        let roles = escape_html(&format!("{} {}", s.roles.admin, s.roles.others.join(" ")));
        let roles = roles.trim_end().to_string();
        let mut sheets = String::new();
        for h in &s.extra_stylesheets {
            sheets.push_str("<link rel=\"stylesheet\" href=\"");
            sheets.push_str(&escape_html(h));
            sheets.push_str("\">\n");
        }
        // No stylesheet of the app's own: base.css furnishes the page.
        if sheets.is_empty() {
            sheets.push_str("<link rel=\"stylesheet\" href=\"base.css\">\n");
        }
        let html = html_words(s, &product);
        let words = js_words(s);
        let mut files: Vec<File> = SOURCES
            .iter()
            .map(|&(name, content_type, src)| {
                let mut body = src
                    .replace("{{PAGES}}", &s.mounts.pages)
                    .replace("{{API}}", &s.mounts.api)
                    .replace("{{NEXT_PREFIXES}}", &s.extra_next_prefixes.join(" "));
                if content_type == JS {
                    body = body.replace("{{WORDS}}", &words);
                }
                if content_type == HTML {
                    for (k, v) in &html {
                        body = body.replace(k, v);
                    }
                    body = body
                        .replace("{{PRODUCT}}", &product)
                        .replace("{{ROLES}}", &roles)
                        .replace(AUTH_CSS_LINK, &format!("{sheets}{AUTH_CSS_LINK}"));
                    if s.app_css.is_some() {
                        body = body.replace(
                            AUTH_CSS_LINK,
                            &format!("{AUTH_CSS_LINK}\n<link rel=\"stylesheet\" href=\"app.css\">"),
                        );
                    }
                }
                File {
                    name,
                    content_type,
                    body,
                }
            })
            .collect();
        if let Some(css) = &s.app_css {
            files.push(File {
                name: "app.css",
                content_type: CSS,
                body: css.clone(),
            });
        }
        Self { files }
    }

    /// Every file, for an app that serves some of them itself (an app's own
    /// pages loading `auth.js` from another path, say).
    #[must_use]
    pub fn files(&self) -> &[File] {
        &self.files
    }

    /// The file called `name` (`"auth.js"`, `"signin"`, …), if there is one.
    #[must_use]
    pub fn get(&self, name: &str) -> Option<&File> {
        self.files.iter().find(|f| f.name == name)
    }
}

/// The rendered file called `name`, as a response: what [`handle`] serves
/// under the pages' mount, for an app that also serves it elsewhere.
#[must_use]
pub fn asset(svc: &AuthService, name: &str) -> Option<Response> {
    let f = svc.pages.get(name)?;
    Some(
        Response::asset(f.content_type, f.body.as_bytes()).with_header("Cache-Control", "no-cache"),
    )
}

/// Answer a request for a sign-in page or one of its assets, or `None`.
#[must_use]
pub fn handle(svc: &AuthService, req: &Req<'_>) -> Option<Response> {
    if req.method != "GET" && req.method != "HEAD" {
        return None;
    }
    let name = req
        .path
        .strip_prefix(svc.settings.mounts.pages.as_str())?
        .strip_prefix('/')?;
    asset(svc, name)
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::http::Listener;
    use crate::service::tests::{Fixture, req};

    #[test]
    fn signin_page_lists_the_extra_next_prefixes() {
        fn get(f: &Fixture, path: &str) -> String {
            let mut r = req(Listener::Public, None);
            r.path = path;
            String::from_utf8(crate::handle(&f.svc, &r).expect("served").body).unwrap()
        }
        let f = Fixture::with(|s| s.extra_next_prefixes = vec!["/nets/".into(), "/x/".into()]);
        assert!(
            get(&f, "/admin/signin")
                .contains(r#"<meta name="tg-next-prefixes" content="/nets/ /x/">"#)
        );
        assert!(get(&f, "/admin/signin.js").contains("tg-next-prefixes"));
        let none = Fixture::new();
        assert!(
            get(&none, "/admin/signin").contains(r#"<meta name="tg-next-prefixes" content="">"#)
        );
    }

    /// The sign-in pages keep the CSP's bargain: no inline script or
    /// style, no handler attributes, and no script that parses a string as
    /// HTML. Network strings (names, nicknames, user agents) are the input
    /// that matters, and they only ever reach `textContent`.
    fn check_no_markup(f: &File) {
        let path = f.name;
        let body = f.body.as_str();
        assert!(!body.contains("{{"), "{path} has a placeholder left");
        if f.content_type == CSS {
            return;
        }
        if f.content_type == JS {
            for sink in [
                "innerHTML",
                "outerHTML",
                "insertAdjacentHTML",
                "document.write",
                "createContextualFragment",
                "eval(",
                "new Function",
            ] {
                assert!(!body.contains(sink), "{path} reaches for {sink}");
            }
            return;
        }
        assert!(!body.contains(" style=\""), "{path} has an inline style");
        assert!(!body.contains("<style"), "{path} has a style block");
        for (i, _) in body.match_indices("<script") {
            let tag = &body[i..];
            let end = tag.find("</script>").expect("closed");
            assert!(
                tag.starts_with("<script src=\"") && tag[..end].ends_with("\">"),
                "{path}: inline script near byte {i}"
            );
        }
        for (i, _) in body.match_indices(" on") {
            let rest = &body[i + 3..];
            let n = rest.chars().take_while(char::is_ascii_lowercase).count();
            assert!(
                n == 0 || !rest[n..].starts_with('='),
                "{path}: inline handler near byte {i}"
            );
        }
        for asset in ["auth.css", "auth.js"] {
            assert!(
                body.contains(&format!("\"{asset}\"")),
                "{path} loads {asset}"
            );
        }
        assert!(
            !body.contains("http://") && !body.contains("https://"),
            "{path} names no other origin"
        );
    }

    #[test]
    fn the_sign_in_pages_never_build_markup() {
        let f = Fixture::new();
        for file in f.svc.pages.files() {
            check_no_markup(file);
        }
    }

    /// Every colour in auth.css is a token, as in the app's style.css.
    #[test]
    fn auth_css_names_colours_only_as_tokens() {
        let (_, rest) = AUTH_CSS
            .split_once("/* ---- end of tokens ---- */")
            .expect("the token block ends at the marker");
        // `rgba(var(--x-rgb), a)` is a token; a literal number after the
        // parenthesis is not.
        for bad in [
            "#", "rgb(0", "rgb(1", "rgb(2", "rgba(0", "rgba(1", "rgba(2", "hsl(",
        ] {
            assert!(!rest.contains(bad), "auth.css names a colour: {bad}");
        }
    }

    #[test]
    fn pages_are_served_by_get_only() {
        let f = Fixture::new();
        let mut req = req(Listener::Public, None);
        req.path = "/admin/signin";
        let r = handle(&f.svc, &req).expect("served");
        assert_eq!(r.status, 200);
        assert!(
            r.headers
                .iter()
                .any(|(k, _)| *k == "Content-Security-Policy")
        );
        req.method = "POST";
        assert!(handle(&f.svc, &req).is_none());
        req.method = "GET";
        req.path = "/admin/nope";
        assert!(handle(&f.svc, &req).is_none());
        req.path = "/adminsignin";
        assert!(handle(&f.svc, &req).is_none());
        req.path = "/admin/app.css";
        assert!(handle(&f.svc, &req).is_none(), "no app.css unless set");
    }

    #[test]
    fn pages_name_the_product_and_the_mounts() {
        let f = Fixture::with(|s| s.product_name = "Ham <Log>".into());
        let signin = f.svc.pages.get("signin").unwrap();
        assert!(signin.body.contains("Ham &lt;Log&gt;"), "{}", signin.body);
        assert!(
            signin
                .body
                .contains("<meta name=\"tg-api\" content=\"/auth\">")
        );
        let js = f.svc.pages.get("auth.js").unwrap();
        assert!(
            js.body.contains("\"/auth\""),
            "the API's base as a fallback"
        );
    }

    #[test]
    fn app_css_linked_and_served() {
        let css = ".card { border-radius: 2px; }";
        let f = Fixture::with(|s| s.app_css = Some(css.into()));
        let mut r = req(Listener::Public, None);
        r.path = "/admin/app.css";
        let resp = handle(&f.svc, &r).expect("app.css served");
        assert_eq!(resp.status, 200);
        assert_eq!(resp.body, css.as_bytes());
        assert!(
            resp.headers
                .iter()
                .any(|(k, v)| k == "Content-Type" && v.starts_with("text/css"))
        );
        for page in ["signin", "invite", "account", "users"] {
            let body = &f.svc.pages.get(page).unwrap().body;
            let auth = body.find("href=\"auth.css\"").expect("auth.css");
            let app = body
                .find("href=\"app.css\"")
                .unwrap_or_else(|| panic!("{page} links app.css"));
            assert!(app > auth, "{page}: app.css comes after auth.css");
        }
        // And without it, no page asks for it.
        let plain = Fixture::new();
        for page in ["signin", "invite", "account", "users"] {
            assert!(!plain.svc.pages.get(page).unwrap().body.contains("app.css"));
        }
    }

    const PAGE_NAMES: [&str; 4] = ["signin", "invite", "account", "users"];

    #[test]
    fn extra_stylesheets_linked_before_auth_css() {
        let f = Fixture::with(|s| s.extra_stylesheets = vec!["/style.css".into(), "/b.css".into()]);
        for page in PAGE_NAMES {
            let body = &f.svc.pages.get(page).unwrap().body;
            let a = body.find("href=\"/style.css\"").expect("style.css linked");
            let b = body.find("href=\"/b.css\"").expect("b.css linked");
            let auth = body.find("href=\"auth.css\"").expect("auth.css");
            assert!(
                a < b && b < auth,
                "{page}: app sheets, in order, then auth.css"
            );
        }
    }

    #[test]
    fn no_style_css_by_default() {
        let f = Fixture::new();
        for page in PAGE_NAMES {
            let body = &f.svc.pages.get(page).unwrap().body;
            assert!(!body.contains("style.css"), "{page} asks for style.css");
        }
    }

    #[test]
    fn users_page_lists_the_configured_roles() {
        let f = Fixture::with(|s| {
            s.roles = crate::settings::Roles::new("owner", &["editor", "guest"]).unwrap();
        });
        let users = &f.svc.pages.get("users").unwrap().body;
        assert!(
            users.contains(r#"<meta name="tg-roles" content="owner editor guest">"#),
            "{users}"
        );
        for word in ["viewer", "listener", "callsign", "listen<"] {
            for name in [
                "users",
                "users.js",
                "signin",
                "signin.js",
                "invite",
                "invite.js",
            ] {
                let body = f.svc.pages.get(name).unwrap().body.to_lowercase();
                let body = body.replace("eventlistener", "");
                assert!(!body.contains(word), "{name} still says {word}");
            }
        }
    }

    #[test]
    fn auth_js_takes_the_api_meta_only_as_a_path() {
        let f = Fixture::new();
        let js = &f.svc.pages.get("auth.js").unwrap().body;
        assert!(js.contains("startsWith(\"/\")") && js.contains("startsWith(\"//\")"));
    }

    #[test]
    fn passkey_js_served_and_pages_load_it_after_auth_js() {
        let f = Fixture::new();
        let js = f.svc.pages.get("passkey.js").expect("served");
        assert!(js.body.starts_with("// touchgate"));
        for page in PAGE_NAMES {
            let body = &f.svc.pages.get(page).unwrap().body;
            let a = body.find("src=\"auth.js\"").expect("auth.js");
            let p = body.find("src=\"passkey.js\"").expect("passkey.js");
            assert!(a < p, "{page}");
        }
    }

    fn page(f: &Fixture, name: &str) -> String {
        f.svc.pages.get(name).unwrap().body.clone()
    }

    /// The wording astar-server sets, to check each setting renders.
    fn astar_wording(s: &mut Settings) {
        use crate::settings::{Bootstrap, NameField, RoleLabel, Wording};
        s.product_name = "astar".into();
        s.wording = Wording {
            page_title: Some("astar node".into()),
            noun: Some("node".into()),
            realm_heading: Some("Node 12345".into()),
            name_field: NameField {
                label: Some("name or callsign".into()),
                placeholder: Some("W1ABC".into()),
                autocapitalize: Some("characters".into()),
                advice: Some("your callsign is ideal".into()),
            },
            role_labels: vec![
                RoleLabel {
                    role: "admin".into(),
                    label: "Admin".into(),
                    plural: "admins".into(),
                },
                RoleLabel {
                    role: "viewer".into(),
                    label: "Listener".into(),
                    plural: "listeners".into(),
                },
            ],
            home_label: Some("Listen".into()),
            back_label: Some("node".into()),
            signed_in_note: Some("You're signed in. You can listen to this node.".into()),
            bootstrap: Some(Bootstrap {
                lead: "On the node, make the first admin invite and open the link it prints:"
                    .into(),
                command: "astar-server admin invite --role admin".into(),
                elsewhere: vec![(
                    "In the container:".into(),
                    "podman exec iaxnode astar-server admin invite --role admin".into(),
                )],
                banner_lead: "Or from a shell on the node:".into(),
            }),
            local_listener: Some("control port".into()),
        };
    }

    /// With no wording set, the pages read as touchgate's own.
    #[test]
    fn default_wording_is_touchgates_own() {
        let f = Fixture::with(|s| s.product_name = "hamlog".into());
        let signin = page(&f, "signin");
        for want in [
            "<title>Sign in — hamlog</title>",
            "id=\"host\">hamlog</p>",
            "There is no admin yet",
            "On the machine hamlog runs on, make the first admin invite with its admin command",
            "<label for=\"name\">Your name</label>",
            "autocomplete=\"username webauthn\" spellcheck",
            "&larr; Back</a>",
        ] {
            assert!(signin.contains(want), "signin lacks {want}");
        }
        assert!(!signin.contains("code-block"));
        let users = page(&f, "users");
        assert!(users.contains("who can sign in to hamlog, and how"));
        assert!(users.contains("so they sign in other users only."));
        assert!(users.contains("<input id=\"inv-name\" maxlength=\"32\" spellcheck=\"false\">"));
        assert!(users.contains("← hamlog</a>"));
        assert!(page(&f, "account").contains("removes this site's copy"));
        assert!(page(&f, "auth.js").contains("const WORDS = {};"));
    }

    #[test]
    fn every_wording_setting_renders() {
        let f = Fixture::with(astar_wording);
        let signin = page(&f, "signin");
        for want in [
            "<title>Sign in — astar node</title>",
            "id=\"host\">astar node</p>",
            "<p class=\"lead\">This node has no admin yet, so there is nobody to sign in as.</p>",
            "      <p class=\"hint\">On the node, make the first admin invite and open the link it prints:</p>\n      <p class=\"code-block\">astar-server admin invite --role admin</p>\n      <p class=\"hint\">In the container: <code>podman exec iaxnode astar-server admin invite --role admin</code></p>",
            "<label for=\"name\">Your name or callsign</label>",
            "autocomplete=\"username webauthn\" autocapitalize=\"characters\" spellcheck=\"false\"",
            "<a href=\"/\">&larr; Listen</a>",
        ] {
            assert!(signin.contains(want), "signin lacks {want}\n{signin}");
        }
        let invite = page(&f, "invite");
        assert!(invite.contains("<title>Invitation — astar node</title>"));
        assert!(
            invite.contains("autocomplete=\"username\" autocapitalize=\"characters\" spellcheck")
        );
        assert!(invite.contains("&larr; Listen</a>"));
        let account = page(&f, "account");
        assert!(account.contains("← node</a>"));
        assert!(account.contains("removes this node's copy"));
        assert!(account.contains("search the vault for this node's name"));
        let users = page(&f, "users");
        for want in [
            "<title>Users &amp; invites — astar node</title>",
            "← node</a>",
            "who can sign in to this node, and how",
            "so they sign in listeners only.",
            "<input id=\"inv-name\" maxlength=\"32\" autocapitalize=\"characters\" spellcheck=\"false\" placeholder=\"W1ABC\">",
        ] {
            assert!(users.contains(want), "users lacks {want}");
        }
        let js = page(&f, "auth.js");
        let start = js.find("const WORDS = ").unwrap() + "const WORDS = ".len();
        let end = start + js[start..].find(";\n").unwrap();
        let w: serde_json::Value = serde_json::from_str(&js[start..end]).unwrap();
        assert_eq!(w["noun"], "node");
        assert_eq!(w["realm_heading"], "Node 12345");
        assert_eq!(w["name_advice"], "your callsign is ideal");
        assert_eq!(w["roles"]["viewer"]["label"], "Listener");
        assert_eq!(
            w["bootstrap"]["banner_lead"],
            "Or from a shell on the node:"
        );
        assert_eq!(
            w["bootstrap"]["command"],
            "astar-server admin invite --role admin"
        );
        assert_eq!(
            w["signed_in_note"],
            "You're signed in. You can listen to this node."
        );
    }

    #[test]
    fn wording_is_escaped() {
        let f = Fixture::with(|s| {
            s.wording.page_title = Some("<b>\"x\" & 'y'".into());
            s.wording.name_field.placeholder = Some("\"><script>".into());
            s.wording.noun = Some("</script><x>".into());
        });
        let signin = page(&f, "signin");
        assert!(signin.contains("&lt;b&gt;&quot;x&quot; &amp; &#39;y&#39;"));
        assert!(!signin.contains("<b>"));
        let users = page(&f, "users");
        assert!(users.contains("placeholder=\"&quot;&gt;&lt;script&gt;\""));
        let js = page(&f, "auth.js");
        assert!(js.contains(r#""noun":"<\/script><x>""#), "{js}");
        for file in f.svc.pages.files() {
            check_no_markup(file);
        }
    }

    /// base.css furnishes a page only for an app with no stylesheet of its
    /// own, so it can never change how such an app looks.
    #[test]
    fn base_css_only_without_an_app_stylesheet() {
        let plain = Fixture::new();
        let styled = Fixture::with(|s| s.extra_stylesheets = vec!["/style.css".into()]);
        for name in PAGE_NAMES {
            let p = page(&plain, name);
            let base = p.find("href=\"base.css\"").expect("base.css");
            assert!(base < p.find("href=\"auth.css\"").unwrap(), "{name}");
            assert!(!page(&styled, name).contains("base.css"), "{name}");
        }
        let (_, rest) = BASE_CSS
            .split_once("/* ---- end of tokens ---- */")
            .expect("the token block ends at the marker");
        for bad in [
            "#", "rgb(0", "rgb(1", "rgb(2", "rgba(0", "rgba(1", "rgba(2", "hsl(",
        ] {
            assert!(!rest.contains(bad), "base.css names a colour: {bad}");
        }
        assert!(!AUTH_CSS.contains(":where("), "auth.css has no furniture");
    }

    /// auth.css defines the tokens it uses that an app's stylesheet does
    /// not: the QR code's colours, the sheet's scrim and background.
    #[test]
    fn auth_css_defines_its_own_tokens() {
        let (tokens, _) = AUTH_CSS
            .split_once("/* ---- end of tokens ---- */")
            .unwrap();
        for t in ["--qr-fg:", "--qr-bg:", "--scrim:", "--sheet-bg:"] {
            assert!(tokens.contains(t), "auth.css lacks {t}");
        }
        assert!(tokens.contains(":root { --qr-fg"));
    }
}
