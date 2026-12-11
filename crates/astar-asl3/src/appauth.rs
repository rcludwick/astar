// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! `AllStarLink` App Authentication (ASL002, "`AppAuth`"), and the combined
//! mint every Web Transceiver-shaped dial uses.
//!
//! `AppAuth` is `AllStarLink`'s successor to the Web Transceiver token: one
//! JSON POST to `https://api.allstarlink.org/v1/appauth/request` with the
//! portal callsign and password plus a per-install `client-id` (a `UUIDv4`, for
//! rate limiting only — not a credential) returns a one-time `auth-token`. The
//! dial is the Web Transceiver dial unchanged except for `CALLING_NAME`, which
//! becomes `<auth-token>/<CALLSIGN>`: the node's dialplan cuts on the `/` and
//! validates the token against `/v1/appauth/validate`.
//!
//! Tokens are single use, live 24 hours, at most three are live per
//! `client-id` + username, and the service takes one request a second per
//! `client-id`. So a token is minted per dial and never cached or reused.
//!
//! [`mint_caller_name_at`] is what callers use: one or both sign-ins, as the
//! caller's [`PortalAuth`] mode says; in a "first" mode the second is tried
//! only when the first fails, for any reason. The Web Transceiver half is [`crate::mint_wt_token_at`],
//! unchanged. `AllStarLink` ends Web Transceiver logins on 2027-06-03; from
//! then on the fallback is the path.

use crate::{Asl3Error, PortalCredentials};

/// The production `AppAuth` API origin.
pub const APPAUTH_API: &str = "https://api.allstarlink.org";

/// The token-request endpoint, relative to the API origin.
const REQUEST_PATH: &str = "/v1/appauth/request";

/// True when `s` has the hyphenated UUID shape `8-4-4-4-12` (hex digits, either
/// case). `AppAuth` asks for a `UUIDv4`; this checks the shape, which is what
/// the service's rate limiter keys on.
#[must_use]
pub fn is_client_id(s: &str) -> bool {
    let b = s.as_bytes();
    b.len() == 36
        && b.iter().enumerate().all(|(i, c)| match i {
            8 | 13 | 18 | 23 => *c == b'-',
            _ => c.is_ascii_hexdigit(),
        })
}

/// A fresh random `UUIDv4` for use as an `AppAuth` `client-id`. Generate it once
/// per install and keep it; [`mint_app_token_at`] takes it as an argument.
#[must_use]
pub fn new_client_id() -> String {
    uuid::Uuid::new_v4().hyphenated().to_string()
}

/// Mint an `AppAuth` token against an explicit API origin and return the
/// ready-to-dial `CALLING_NAME`: `<auth-token>/<CALLSIGN>`, the callsign
/// upper-cased and the token exactly as the service returned it. Public so a
/// test or harness can point it at a stub; production uses
/// [`mint_app_token`].
///
/// Never logs; no error carries the password or the token.
///
/// # Errors
/// [`Asl3Error::Login`] when the service refuses the credentials (HTTP 200,
/// `status: false`); [`Asl3Error::RateLimited`] on HTTP 429;
/// [`Asl3Error::NoToken`] for a success that carried no usable token;
/// [`Asl3Error::Http`] for a malformed `client_id`, a transport failure, a
/// non-JSON body, or any other status.
pub fn mint_app_token_at(
    api_base: &str,
    creds: &PortalCredentials,
    client_id: &str,
) -> Result<String, Asl3Error> {
    if !is_client_id(client_id) {
        return Err(Asl3Error::Http(format!(
            "POST {REQUEST_PATH}: the client-id is not a UUID"
        )));
    }
    let callsign = creds.user.trim().to_ascii_uppercase();
    if callsign.is_empty() {
        return Err(Asl3Error::Login);
    }
    let url = format!("{}{REQUEST_PATH}", api_base.trim().trim_end_matches('/'));
    let agent = ureq::AgentBuilder::new()
        .timeout(std::time::Duration::from_secs(15))
        .build();
    // serde_json, never format!: the password is arbitrary text.
    let body = serde_json::json!({
        "username": callsign,
        "password": creds.password,
        "client-id": client_id,
    })
    .to_string();

    let (status, text) = match agent
        .post(&url)
        .set("Content-Type", "application/json")
        .send_string(&body)
    {
        Ok(resp) => {
            let status = resp.status();
            match resp.into_string() {
                Ok(text) => (status, text),
                Err(e) => {
                    return Err(Asl3Error::Http(format!(
                        "POST {REQUEST_PATH}: HTTP {status}, unreadable body: {e}"
                    )));
                }
            }
        }
        Err(ureq::Error::Status(code, resp)) => (code, resp.into_string().unwrap_or_default()),
        Err(e) => return Err(Asl3Error::Http(format!("POST {REQUEST_PATH}: {e}"))),
    };

    if status == 429 {
        return Err(Asl3Error::RateLimited);
    }
    if status != 200 {
        return Err(Asl3Error::Http(format!(
            "POST {REQUEST_PATH}: HTTP {status}"
        )));
    }
    let Ok(json) = serde_json::from_str::<serde_json::Value>(&text) else {
        return Err(Asl3Error::Http(format!(
            "POST {REQUEST_PATH}: HTTP {status}, response was not JSON"
        )));
    };
    // Bad credentials are a 200 with `status: false`: read the body, not the
    // HTTP status.
    if json.get("status").and_then(serde_json::Value::as_bool) != Some(true) {
        return Err(Asl3Error::Login);
    }
    let token = json
        .get("auth-token")
        .and_then(serde_json::Value::as_str)
        .unwrap_or_default();
    // The dialplan splits CALLING_NAME on '/', so a token holding one (or
    // whitespace or a control character) cannot be dialled as given.
    if token.is_empty()
        || token
            .chars()
            .any(|c| c == '/' || c.is_whitespace() || c.is_control())
    {
        return Err(Asl3Error::NoToken(format!(
            "POST {REQUEST_PATH}: HTTP {status}, no usable auth-token in the response"
        )));
    }
    Ok(format!("{token}/{callsign}"))
}

/// [`mint_app_token_at`] against the live `AllStarLink` API.
///
/// # Errors
/// As [`mint_app_token_at`].
pub fn mint_app_token(creds: &PortalCredentials, client_id: &str) -> Result<String, Asl3Error> {
    mint_app_token_at(APPAUTH_API, creds, client_id)
}

/// How [`mint_caller_name_at`] signs in to `AllStarLink`: which of the two
/// sign-ins it uses, and whether the other is a fallback. A user-facing
/// setting: the macOS app's Settings → `AllStarLink` → Advanced, and
/// `astar-server`'s `[portal] auth`.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum PortalAuth {
    /// The Web Transceiver token, falling back to `AppAuth`. The engine
    /// default, and the macOS app's.
    #[default]
    WtFirst,
    /// `AppAuth`, falling back to the Web Transceiver token. `astar-server`'s
    /// default.
    AppAuthFirst,
    /// `AppAuth` alone: the Web Transceiver endpoints are never contacted.
    AppAuthOnly,
    /// The Web Transceiver token alone: `AppAuth` is never contacted.
    WtOnly,
}

impl PortalAuth {
    /// Every mode, in the order a picker lists them.
    pub const ALL: [Self; 4] = [
        Self::WtFirst,
        Self::AppAuthFirst,
        Self::AppAuthOnly,
        Self::WtOnly,
    ];

    /// The config spelling: `wt-first`, `appauth-first`, `appauth-only`,
    /// `wt-only` (`node.toml`, the app's preferences, `live_mint`).
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::WtFirst => "wt-first",
            Self::AppAuthFirst => "appauth-first",
            Self::AppAuthOnly => "appauth-only",
            Self::WtOnly => "wt-only",
        }
    }
}

impl std::fmt::Display for PortalAuth {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.as_str())
    }
}

impl std::str::FromStr for PortalAuth {
    type Err = String;

    /// Exactly the four [`PortalAuth::as_str`] spellings; anything else is an
    /// error naming them.
    fn from_str(s: &str) -> Result<Self, Self::Err> {
        Self::ALL
            .into_iter()
            .find(|m| m.as_str() == s)
            .ok_or_else(|| {
                format!(
                    "unknown sign-in method {s:?}: use \"wt-first\", \"appauth-first\", \"appauth-only\" or \"wt-only\""
                )
            })
    }
}

/// The `CALLING_NAME` for a Web Transceiver-shaped dial, minted fresh, by the
/// sign-in(s) `mode` names: the Web Transceiver token from the portal at
/// `portal_base` (a bare token; [`crate::mint_wt_token_at`], itself the
/// documented API then the legacy scrape), and/or an `AppAuth` token from
/// `appauth_base` (`TOKEN/CALLSIGN`). In a "first" mode the second runs only
/// when the first fails, for any reason; an "only" mode never contacts the
/// other service. Either result is good for one dial only; never cache it.
///
/// An "only" mode returns its one sign-in's error as is. When both sign-ins of
/// a "first" mode fail, the error keeps a category a front end can act on:
/// * either sign-in refusing the login → [`Asl3Error::Login`];
/// * otherwise `AppAuth` rate-limited → [`Asl3Error::RateLimited`];
/// * otherwise [`Asl3Error::Http`] naming both attempts and why each failed.
///
/// # Errors
/// As above.
pub fn mint_caller_name_at(
    portal_base: &str,
    appauth_base: &str,
    creds: &PortalCredentials,
    client_id: &str,
    mode: PortalAuth,
) -> Result<String, Asl3Error> {
    let wt = || crate::mint_wt_token_at(portal_base, creds);
    let app = || mint_app_token_at(appauth_base, creds, client_id);
    let (wt_err, app_err) = match mode {
        PortalAuth::WtOnly => return wt(),
        PortalAuth::AppAuthOnly => return app(),
        PortalAuth::WtFirst => {
            let w = match wt() {
                Ok(name) => return Ok(name),
                Err(e) => e,
            };
            match app() {
                Ok(name) => return Ok(name),
                Err(a) => (w, a),
            }
        }
        PortalAuth::AppAuthFirst => {
            let a = match app() {
                Ok(name) => return Ok(name),
                Err(e) => e,
            };
            match wt() {
                Ok(name) => return Ok(name),
                Err(w) => (w, a),
            }
        }
    };
    Err(match (wt_err, app_err) {
        (_, Asl3Error::Login) | (Asl3Error::Login, _) => Asl3Error::Login,
        (_, Asl3Error::RateLimited) => Asl3Error::RateLimited,
        (w, a) => Asl3Error::Http(if mode == PortalAuth::AppAuthFirst {
            format!("both sign-in paths failed. AppAuth: {a}. Web Transceiver: {w}")
        } else {
            format!("both sign-in paths failed. Web Transceiver: {w}. AppAuth: {a}")
        }),
    })
}

/// [`mint_caller_name_at`] against the live portal and the live `AppAuth` API.
///
/// # Errors
/// As [`mint_caller_name_at`].
pub fn mint_caller_name(
    creds: &PortalCredentials,
    client_id: &str,
    mode: PortalAuth,
) -> Result<String, Asl3Error> {
    mint_caller_name_at(
        crate::mint::DEFAULT_PORTAL,
        APPAUTH_API,
        creds,
        client_id,
        mode,
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use astar_http::Response;
    use astar_http::testing::{Recorded, serve};

    const CID: &str = "3f2b8c1e-9d4a-4e7b-8a6c-1b2d3e4f5a6b";

    fn creds(user: &str) -> PortalCredentials {
        PortalCredentials {
            user: user.into(),
            password: "not-a-real-password".into(),
            node: String::new(),
        }
    }

    #[test]
    fn client_id_shape() {
        assert!(is_client_id(CID));
        assert!(is_client_id(&CID.to_ascii_uppercase()));
        assert!(is_client_id(&new_client_id()));
        assert_ne!(new_client_id(), new_client_id());
        for bad in [
            "",
            "not-a-uuid",
            "3f2b8c1e9d4a4e7b8a6c1b2d3e4f5a6b",
            "{3f2b8c1e-9d4a-4e7b-8a6c-1b2d3e4f5a6b}",
            "3f2b8c1e-9d4a-4e7b-8a6c-1b2d3e4f5a6g",
        ] {
            assert!(!is_client_id(bad), "{bad:?}");
        }
    }

    /// One POST to the documented path, hyphenated keys, the client id sent,
    /// and the answer turned into `TOKEN/CALLSIGN` with the callsign upper-cased.
    #[test]
    fn request_shape_and_success() {
        let stub = serve(|_| Response::text(200, r#"{"status":true,"auth-token":"Ab3dE6fG9h"}"#));
        let name = mint_app_token_at(&stub.url(), &creds("aj7hr"), CID).expect("mint");
        assert_eq!(name, "Ab3dE6fG9h/AJ7HR");
        let seen = stub.requests();
        assert_eq!(seen.len(), 1, "{seen:?}");
        assert_eq!(seen[0].method, "POST");
        assert_eq!(seen[0].target, "/v1/appauth/request");
        let ctype = seen[0].header("Content-Type").unwrap_or_default();
        assert!(ctype.starts_with("application/json"), "{ctype}");
        let sent: serde_json::Value = serde_json::from_str(seen[0].body_str()).expect("JSON");
        assert_eq!(
            sent,
            serde_json::json!({
                "username": "AJ7HR",
                "password": "not-a-real-password",
                "client-id": CID,
            })
        );
    }

    #[test]
    fn status_false_is_login() {
        let stub = serve(|_| Response::text(200, r#"{"status":false,"auth-token":null}"#));
        assert!(matches!(
            mint_app_token_at(&stub.url(), &creds("AJ7HR"), CID),
            Err(Asl3Error::Login)
        ));
    }

    #[test]
    fn http_429_is_rate_limited() {
        let stub = serve(|_| Response::text(429, r#"{"status":false,"auth-token":null}"#));
        assert!(matches!(
            mint_app_token_at(&stub.url(), &creds("AJ7HR"), CID),
            Err(Asl3Error::RateLimited)
        ));
    }

    #[test]
    fn other_failures_are_http_naming_the_path() {
        for (code, body) in [
            (400, r#"{"status":false}"#),
            (500, "oops"),
            (200, "<html>not json</html>"),
        ] {
            let stub = serve(move |_| Response::text(code, body));
            match mint_app_token_at(&stub.url(), &creds("AJ7HR"), CID) {
                Err(Asl3Error::Http(msg)) => {
                    assert!(msg.contains(REQUEST_PATH), "{code} {body}: {msg}");
                    assert!(!msg.contains("not-a-real-password"), "{msg}");
                }
                other => panic!("{code} {body}: expected Http, got {other:?}"),
            }
        }
    }

    /// Signed in, but nothing that can be dialled: its own category, naming
    /// the path. The unusable token itself is not repeated.
    #[test]
    fn a_success_without_a_usable_token_is_no_token() {
        for body in [
            r#"{"status":true,"auth-token":null}"#,
            r#"{"status":true}"#,
            r#"{"status":true,"auth-token":"odd/tok"}"#,
        ] {
            let stub = serve(move |_| Response::text(200, body));
            match mint_app_token_at(&stub.url(), &creds("AJ7HR"), CID) {
                Err(Asl3Error::NoToken(msg)) => {
                    assert!(msg.contains(REQUEST_PATH), "{body}: {msg}");
                    assert!(!msg.contains("not-a-real-password"), "{msg}");
                    assert!(!msg.contains("odd/tok"), "{msg}");
                }
                other => panic!("{body}: expected NoToken, got {other:?}"),
            }
        }
    }

    /// A sign-in that gave no token is a failure like any other to a "first"
    /// mode: the other one is tried, and when both fail the precedence holds.
    #[test]
    fn no_token_falls_through_and_keeps_the_precedence() {
        let wt_empty = (200, r#"{"status":"OK","auth":1,"token":"","msg":"ok"}"#);
        let app_empty = (200, r#"{"status":true,"auth-token":null}"#);
        assert_eq!(
            mint(&both(wt_empty, APP_OK), PortalAuth::WtFirst).unwrap(),
            "apptok/AJ7HR"
        );
        assert_eq!(
            mint(&both(WT_OK, app_empty), PortalAuth::AppAuthFirst).unwrap(),
            "wttok"
        );
        for mode in [PortalAuth::WtFirst, PortalAuth::AppAuthFirst] {
            for (wt, app) in [(wt_empty, APP_NO), (WT_NO, app_empty)] {
                let got = mint(&both(wt, app), mode);
                assert!(matches!(got, Err(Asl3Error::Login)), "{mode}: {got:?}");
            }
            let got = mint(&both(wt_empty, (429, "{}")), mode);
            assert!(
                matches!(got, Err(Asl3Error::RateLimited)),
                "{mode}: {got:?}"
            );
            match mint(&both(wt_empty, app_empty), mode) {
                Err(Asl3Error::Http(msg)) => {
                    assert!(msg.contains("/api/v2/auth-wt-legacy"), "{msg}");
                    assert!(msg.contains(REQUEST_PATH), "{msg}");
                }
                other => panic!("{mode}: expected Http naming both, got {other:?}"),
            }
        }
    }

    #[test]
    fn a_malformed_client_id_is_refused_before_any_request() {
        let stub = serve(|_| Response::text(200, r#"{"status":true,"auth-token":"x"}"#));
        assert!(matches!(
            mint_app_token_at(&stub.url(), &creds("AJ7HR"), "nope"),
            Err(Asl3Error::Http(_))
        ));
        assert_eq!(stub.requests().len(), 0);
    }

    /// A stub that plays both services on one origin: the Web Transceiver API
    /// (and its scrape) answer `wt`, `AppAuth` answers `app`.
    fn both(wt: (u16, &'static str), app: (u16, &'static str)) -> astar_http::testing::Stub {
        serve(move |rq: &Recorded| {
            if rq.target.starts_with(REQUEST_PATH) {
                Response::text(app.0, app.1)
            } else {
                Response::text(wt.0, wt.1)
            }
        })
    }

    const APP_OK: (u16, &str) = (200, r#"{"status":true,"auth-token":"apptok"}"#);
    const APP_NO: (u16, &str) = (200, r#"{"status":false,"auth-token":null}"#);
    const WT_GONE: (u16, &str) = (404, "not found");
    const WT_NO: (u16, &str) = (
        401,
        r#"{"status":"ERR","auth":0,"token":"","msg":"login failed"}"#,
    );

    fn paths(stub: &astar_http::testing::Stub) -> Vec<String> {
        stub.requests().into_iter().map(|r| r.target).collect()
    }

    #[test]
    fn wt_success_never_calls_appauth() {
        let stub = both(
            (
                200,
                r#"{"status":"OK","auth":1,"token":"wttok","msg":"ok"}"#,
            ),
            APP_OK,
        );
        let name = mint_caller_name_at(
            &stub.url(),
            &stub.url(),
            &creds("aj7hr"),
            CID,
            PortalAuth::WtFirst,
        )
        .unwrap();
        assert_eq!(name, "wttok");
        assert_eq!(paths(&stub), vec!["/api/v2/auth-wt-legacy".to_string()]);
    }

    #[test]
    fn wt_missing_falls_back_to_appauth() {
        let stub = both(WT_GONE, APP_OK);
        let name = mint_caller_name_at(
            &stub.url(),
            &stub.url(),
            &creds("aj7hr"),
            CID,
            PortalAuth::WtFirst,
        )
        .unwrap();
        assert_eq!(name, "apptok/AJ7HR");
        assert_eq!(
            paths(&stub),
            vec![
                "/api/v2/auth-wt-legacy".to_string(),
                "/v1/appauth/request".to_string()
            ]
        );
    }

    /// The legacy scrape gone too (a node configured, both WT paths 404).
    #[test]
    fn both_wt_paths_missing_falls_back_to_appauth() {
        let stub = both(WT_GONE, APP_OK);
        let mut c = creds("AJ7HR");
        c.node = "77777".into();
        let name =
            mint_caller_name_at(&stub.url(), &stub.url(), &c, CID, PortalAuth::WtFirst).unwrap();
        assert_eq!(name, "apptok/AJ7HR");
        let seen = paths(&stub);
        assert_eq!(
            seen.first().map(String::as_str),
            Some("/api/v2/auth-wt-legacy")
        );
        assert!(seen.iter().any(|p| p.starts_with("/login.php")), "{seen:?}");
        assert_eq!(seen.last().map(String::as_str), Some("/v1/appauth/request"));
    }

    #[test]
    fn wt_refusal_falls_back_to_appauth() {
        let stub = both(WT_NO, APP_OK);
        let name = mint_caller_name_at(
            &stub.url(),
            &stub.url(),
            &creds("AJ7HR"),
            CID,
            PortalAuth::WtFirst,
        )
        .unwrap();
        assert_eq!(name, "apptok/AJ7HR");
    }

    #[test]
    fn both_refusing_is_login() {
        let stub = both(WT_NO, APP_NO);
        assert!(matches!(
            mint_caller_name_at(
                &stub.url(),
                &stub.url(),
                &creds("AJ7HR"),
                CID,
                PortalAuth::WtFirst
            ),
            Err(Asl3Error::Login)
        ));
    }

    #[test]
    fn wt_refusal_with_appauth_down_keeps_login() {
        let stub = both(WT_NO, (503, "down"));
        assert!(matches!(
            mint_caller_name_at(
                &stub.url(),
                &stub.url(),
                &creds("AJ7HR"),
                CID,
                PortalAuth::WtFirst
            ),
            Err(Asl3Error::Login)
        ));
    }

    #[test]
    fn wt_missing_and_appauth_rate_limited_is_rate_limited() {
        let stub = both(WT_GONE, (429, r#"{"status":false}"#));
        assert!(matches!(
            mint_caller_name_at(
                &stub.url(),
                &stub.url(),
                &creds("AJ7HR"),
                CID,
                PortalAuth::WtFirst
            ),
            Err(Asl3Error::RateLimited)
        ));
    }

    #[test]
    fn both_unavailable_names_both_paths() {
        let stub = both(WT_GONE, (503, "down"));
        match mint_caller_name_at(
            &stub.url(),
            &stub.url(),
            &creds("AJ7HR"),
            CID,
            PortalAuth::WtFirst,
        ) {
            Err(Asl3Error::Http(msg)) => {
                assert!(msg.contains("Web Transceiver"), "{msg}");
                assert!(msg.contains("AppAuth"), "{msg}");
                assert!(msg.contains("/api/v2/auth-wt-legacy"), "{msg}");
                assert!(msg.contains(REQUEST_PATH), "{msg}");
                assert!(!msg.contains("not-a-real-password"), "{msg}");
            }
            other => panic!("expected Http, got {other:?}"),
        }
    }

    const WT_OK: (u16, &str) = (
        200,
        r#"{"status":"OK","auth":1,"token":"wttok","msg":"ok"}"#,
    );

    fn app_first(stub: &astar_http::testing::Stub) -> Result<String, Asl3Error> {
        mint_caller_name_at(
            &stub.url(),
            &stub.url(),
            &creds("aj7hr"),
            CID,
            PortalAuth::AppAuthFirst,
        )
    }

    #[test]
    fn app_first_success_never_touches_wt() {
        let stub = both(WT_OK, APP_OK);
        assert_eq!(app_first(&stub).unwrap(), "apptok/AJ7HR");
        assert_eq!(paths(&stub), vec!["/v1/appauth/request".to_string()]);
    }

    #[test]
    fn app_first_failure_falls_back_to_wt() {
        for app in [APP_NO, (429, r#"{"status":false}"#), (503, "down")] {
            let stub = both(WT_OK, app);
            assert_eq!(app_first(&stub).unwrap(), "wttok", "{app:?}");
            assert_eq!(
                paths(&stub),
                vec![
                    "/v1/appauth/request".to_string(),
                    "/api/v2/auth-wt-legacy".to_string()
                ],
                "{app:?}"
            );
        }
    }

    #[test]
    fn app_first_both_failing_keeps_the_categories() {
        let stub = both(WT_GONE, APP_NO);
        assert!(matches!(app_first(&stub), Err(Asl3Error::Login)));
        let stub = both(WT_NO, (503, "down"));
        assert!(matches!(app_first(&stub), Err(Asl3Error::Login)));
        let stub = both(WT_GONE, (429, "{}"));
        assert!(matches!(app_first(&stub), Err(Asl3Error::RateLimited)));
        let stub = both(WT_GONE, (503, "down"));
        match app_first(&stub) {
            Err(Asl3Error::Http(msg)) => {
                let a = msg.find("AppAuth").expect("names AppAuth");
                let w = msg.find("Web Transceiver").expect("names WT");
                assert!(a < w, "tried order: {msg}");
            }
            other => panic!("expected Http, got {other:?}"),
        }
    }

    fn mint(stub: &astar_http::testing::Stub, mode: PortalAuth) -> Result<String, Asl3Error> {
        mint_caller_name_at(&stub.url(), &stub.url(), &creds("aj7hr"), CID, mode)
    }

    #[test]
    fn appauth_only_never_touches_wt() {
        for app in [APP_OK, APP_NO, (503, "down")] {
            let stub = both(WT_OK, app);
            let got = mint(&stub, PortalAuth::AppAuthOnly);
            if app == APP_OK {
                assert_eq!(got.unwrap(), "apptok/AJ7HR");
            } else {
                assert!(got.is_err(), "{app:?}");
            }
            assert_eq!(paths(&stub), vec![REQUEST_PATH.to_string()], "{app:?}");
        }
    }

    #[test]
    fn wt_only_never_touches_appauth() {
        for wt in [WT_OK, WT_NO, WT_GONE] {
            let stub = both(wt, APP_OK);
            let got = mint(&stub, PortalAuth::WtOnly);
            if wt == WT_OK {
                assert_eq!(got.unwrap(), "wttok");
            } else {
                assert!(got.is_err(), "{wt:?}");
            }
            assert!(
                paths(&stub).iter().all(|p| !p.starts_with(REQUEST_PATH)),
                "{wt:?}: {:?}",
                paths(&stub)
            );
        }
        // A refusal is the WT error itself.
        let stub = both(WT_NO, APP_OK);
        assert!(matches!(
            mint(&stub, PortalAuth::WtOnly),
            Err(Asl3Error::Login)
        ));
    }

    #[test]
    fn portal_auth_spellings_round_trip() {
        for m in PortalAuth::ALL {
            assert_eq!(m.as_str().parse::<PortalAuth>().unwrap(), m);
        }
        assert_eq!(PortalAuth::default(), PortalAuth::WtFirst);
        for bad in ["", "WT-FIRST", "appauth", "wt_first", "appauth-first "] {
            assert!(bad.parse::<PortalAuth>().is_err(), "{bad:?}");
        }
    }
}
