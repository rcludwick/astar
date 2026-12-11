// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Offline tests for `Station::test_mint_token` (iax-6b58): the standalone
//! "validate WT credentials WITHOUT placing a call" path used by astar's
//! credentials Test button (astar-2fde).
//!
//! These drive the mint against a local `astar-http` stub portal (via the
//! `portal_base` config override), so no live network or real creds are needed.
//! The stub plays both halves of the mint: the documented
//! `POST /api/v2/auth-wt-legacy` the engine tries first, and — when that answers
//! 404 — the legacy login.php / webtransceiver.php scrape it falls back to.
//! They cover the success path, the failure-category mapping (bad password →
//! `Login`, unknown node → `TokenNotFound`), the no-portal-config guard, and the
//! key invariant: the mint opens NO IAX call / call socket (the session stays
//! idle and `set_ptt` still reports `NotConnected` afterward).
//!
//! The stub also plays `AllStarLink` `AppAuth` (`POST /v1/appauth/request`),
//! which the station reaches at `portal_base` when no `appauth_base` is set:
//! the second sign-in, tried when the Web Transceiver mint fails. Unless a test
//! says otherwise it answers 503, so a Web Transceiver failure costs exactly
//! one extra request and never reaches the live service.

use astar_asl3::{Asl3Error, PortalCredentials};
use astar_http::Response;
use astar_http::testing::{Stub, serve};
use astar_station::{CallStatus, Station, StationConfig, StationError};

const APPAUTH: &str = "/v1/appauth/request";

fn test_station(cfg: StationConfig) -> Station {
    Station::with_backend_factory(cfg, Box::new(|| Box::new(astar_audio::NullBackend::new())))
}

/// How the stub answers the documented auth API the engine tries first.
#[derive(Clone, Copy)]
enum ApiStub {
    /// Issue this token — the mint stops there and the scrape never runs.
    Token(&'static str),
    /// Answer 200 with an empty token: the engine treats that as the API
    /// having issued nothing, not as a final refusal.
    NoToken,
    /// Endpoint absent (404): the engine falls back to the scrape below.
    Gone,
}

/// Start a stub portal that plays the auth API and, behind it, the `AllStar`
/// login.php / webtransceiver.php flow. `good_node` is the node number the
/// scrape will issue a token for; any other node (or a missing cookie) yields
/// "Node not found". It stops when the returned stub is dropped.
fn spawn_stub_portal(api: ApiStub, good_node: &'static str) -> Stub {
    serve(move |rq| {
        let url = &rq.target;
        if url.starts_with(APPAUTH) {
            Response::text(503, "unavailable")
        } else if url.starts_with("/api/v2/auth-wt-legacy") {
            match api {
                ApiStub::Token(t) => Response::text(
                    200,
                    format!(r#"{{"status":"OK","auth":1,"token":"{t}","msg":"ok"}}"#),
                ),
                ApiStub::NoToken => {
                    Response::text(200, r#"{"status":"OK","auth":1,"token":"","msg":"ok"}"#)
                }
                ApiStub::Gone => Response::text(404, "not found"),
            }
        } else if url.starts_with("/login.php") {
            Response::text(200, "ok")
                .header("Set-Cookie", "PHPSESSID=stub123; path=/")
                .header("Set-Cookie", "allstar_token=jwt-abc; path=/")
        } else {
            let authed = rq
                .header("Cookie")
                .is_some_and(|c| c.contains("PHPSESSID=stub123"));
            let node_q = format!("node={good_node}");
            Response::text(
                200,
                if authed && url.contains(&node_q) {
                    r#"<param name="callingName" value="tok-abcdef"/>"#
                } else {
                    "Node not found"
                },
            )
        }
    })
}

fn portal_cfg(base: String, node: &str) -> StationConfig {
    StationConfig {
        portal: Some(PortalCredentials {
            user: "AJ7HR".into(),
            password: "not-a-real-password".into(),
            node: node.into(),
        }),
        portal_base: Some(base),
        ..StationConfig::default()
    }
}

#[test]
fn test_mint_token_succeeds_against_stub_portal() {
    let stub = spawn_stub_portal(ApiStub::Token("tok-api"), "77777");
    let s = test_station(portal_cfg(stub.url(), "77777"));
    s.test_mint_token().expect("mint succeeds");
    assert_eq!(
        stub.requests().len(),
        1,
        "one API request only: an extra request means the mint fell back to the scrape: {:?}",
        stub.requests()
    );
}

/// No portal config at all → a clean Portal error (no panic, no call).
#[test]
fn test_mint_token_without_portal_is_portal_error() {
    let s = test_station(StationConfig::default()); // portal = None
    let err = s.test_mint_token().unwrap_err();
    assert!(matches!(err, StationError::Portal(_)));
}

/// Bad password (no session cookie) maps to the `Login` category.
#[test]
fn test_mint_token_bad_password_maps_to_login() {
    let stub = serve(|_| {
        // The live API's refusal shape => Asl3Error::Login, and no fallback
        // to the scrape (wrong credentials are wrong on both paths).
        Response::text(
            401,
            r#"{"status":"ERR","auth":0,"token":"","msg":"login failed"}"#,
        )
    });
    let s = test_station(portal_cfg(stub.url(), "77777"));
    let err = s.test_mint_token().unwrap_err();
    let targets: Vec<String> = stub.requests().into_iter().map(|r| r.target).collect();
    assert_eq!(
        targets,
        vec!["/api/v2/auth-wt-legacy".to_string(), APPAUTH.to_string()],
        "the WT API, then AppAuth; never the scrape"
    );
    assert!(
        matches!(err, StationError::Portal(Asl3Error::Login)),
        "bad password should map to Login, got {err:?}"
    );
}

/// Unknown node (login OK, but no token in the WT page), with `AppAuth`
/// unavailable too: an `Http` error naming both sign-ins.
#[test]
fn test_mint_token_unknown_node_and_no_appauth_names_both() {
    // The API is absent, so the mint falls back to the scrape; the stub only
    // issues a token for 77777, and we ask for a node the account doesn't own.
    let stub = spawn_stub_portal(ApiStub::Gone, "77777");
    let s = test_station(portal_cfg(stub.url(), "00000"));
    let err = s.test_mint_token().unwrap_err();
    assert_eq!(
        stub.requests().len(),
        4,
        "API 404, login, page, AppAuth: exactly four requests: {:?}",
        stub.requests()
    );
    match err {
        StationError::Portal(Asl3Error::Http(msg)) => {
            assert!(msg.contains("Web Transceiver"), "{msg}");
            assert!(msg.contains("AppAuth"), "{msg}");
        }
        other => panic!("expected Http naming both, got {other:?}"),
    }
}

/// The API answered but issued no token, and the account has no node to fall
/// back with: a clean `Http` naming the API — and, as everywhere else here, no
/// IAX call is opened.
#[test]
fn test_mint_token_api_without_token_or_node_is_http_and_opens_no_call() {
    let stub = spawn_stub_portal(ApiStub::NoToken, "77777");
    let s = test_station(portal_cfg(stub.url(), "")); // no node → no scrape fallback
    let err = s.test_mint_token().unwrap_err();
    let targets: Vec<String> = stub.requests().into_iter().map(|r| r.target).collect();
    assert_eq!(
        targets,
        vec!["/api/v2/auth-wt-legacy".to_string(), APPAUTH.to_string()],
        "the WT API, then AppAuth; never the scrape"
    );
    assert!(
        matches!(err, StationError::Portal(Asl3Error::Http(_))),
        "an API with no token and no node should map to Http, got {err:?}"
    );
    assert!(matches!(s.snapshot().status, CallStatus::Idle));
    assert!(matches!(s.set_ptt(true), Err(StationError::NotConnected)));
}

/// Network error (nothing listening) maps to the `Http` category.
#[test]
fn test_mint_token_network_error_maps_to_http() {
    // Reserve a port, then drop the listener so the connect is refused.
    let probe = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = probe.local_addr().unwrap();
    drop(probe);
    let base = format!("http://{addr}");
    let s = test_station(portal_cfg(base, "77777"));
    let err = s.test_mint_token().unwrap_err();
    assert!(
        matches!(err, StationError::Portal(Asl3Error::Http(_))),
        "network failure should map to Http, got {err:?}"
    );
}

/// The mint opens NO IAX call / call socket: the session stays Idle and
/// transmit still reports `NotConnected` after a successful mint.
#[test]
fn test_mint_token_opens_no_call() {
    let stub = spawn_stub_portal(ApiStub::Token("tok-api"), "77777");
    let s = test_station(portal_cfg(stub.url(), "77777"));
    s.test_mint_token().expect("mint succeeds");
    assert_eq!(
        stub.requests().len(),
        1,
        "one API request only: an extra request means the mint fell back to the scrape: {:?}",
        stub.requests()
    );
    // No call was placed: status is Idle, and PTT is rejected (no active call).
    assert!(matches!(s.snapshot().status, CallStatus::Idle));
    assert!(matches!(s.set_ptt(true), Err(StationError::NotConnected)));
    s.disconnect(); // idempotent no-op
    assert!(matches!(s.snapshot().status, CallStatus::Idle));
}

/// Secret-free invariant: neither the portal password nor the minted token
/// appears in any surfaced error (success path returns no token at all).
#[test]
fn test_mint_token_error_carries_no_secret() {
    let password = "super-secret-portal-pw";
    let stub = serve(|_| {
        // The live API's refusal shape => Asl3Error::Login, and no fallback
        // to the scrape (wrong credentials are wrong on both paths).
        Response::text(
            401,
            r#"{"status":"ERR","auth":0,"token":"","msg":"login failed"}"#,
        )
    });
    let cfg = StationConfig {
        portal: Some(PortalCredentials {
            user: "AJ7HR".into(),
            password: password.into(),
            node: "77777".into(),
        }),
        portal_base: Some(stub.url()),
        ..StationConfig::default()
    };
    let s = test_station(cfg);
    let err = s.test_mint_token().unwrap_err();
    assert_eq!(
        stub.requests().len(),
        2,
        "the WT API, then AppAuth; never the scrape: {:?}",
        stub.requests()
    );
    assert!(!err.to_string().contains(password));
    assert!(!format!("{err:?}").contains(password));
}

/// A stub where the Web Transceiver mint is gone and `AppAuth` issues
/// `apptok`; it records nothing else.
fn spawn_appauth_only() -> Stub {
    serve(|rq| {
        if rq.target.starts_with(APPAUTH) {
            Response::text(200, r#"{"status":true,"auth-token":"apptok"}"#)
        } else {
            Response::text(404, "not found")
        }
    })
}

const CLIENT_ID: &str = "0b6d1c5e-2f3a-4b8c-9d0e-1f2a3b4c5d6e";

/// The Web Transceiver mint failing falls back to `AppAuth`, which yields the
/// `TOKEN/CALLSIGN` caller name and carries the configured client id.
#[test]
fn mint_falls_back_to_appauth_with_the_configured_client_id() {
    let stub = spawn_appauth_only();
    let s = test_station(StationConfig {
        app_client_id: Some(CLIENT_ID.into()),
        ..portal_cfg(stub.url(), "")
    });
    assert_eq!(s.mint_caller_name().unwrap(), "apptok/AJ7HR");
    s.test_mint_token()
        .expect("the Test button passes on AppAuth");
    let seen = stub.requests();
    let app = seen
        .iter()
        .find(|r| r.target == APPAUTH)
        .expect("AppAuth asked");
    let body: serde_json::Value = serde_json::from_str(app.body_str()).unwrap();
    assert_eq!(body["client-id"], CLIENT_ID);
    assert_eq!(body["username"], "AJ7HR");
}

/// No client id, or a malformed one: the station makes its own UUID, and keeps
/// using that same one for its lifetime.
#[test]
fn a_missing_or_malformed_client_id_is_replaced_by_a_stable_one() {
    for given in [None, Some("not-a-uuid".to_string())] {
        let stub = spawn_appauth_only();
        let s = test_station(StationConfig {
            app_client_id: given.clone(),
            ..portal_cfg(stub.url(), "")
        });
        s.mint_caller_name().unwrap();
        s.mint_caller_name().unwrap();
        let ids: Vec<String> = stub
            .requests()
            .iter()
            .filter(|r| r.target == APPAUTH)
            .map(|r| {
                let v: serde_json::Value = serde_json::from_str(r.body_str()).unwrap();
                v["client-id"].as_str().unwrap().to_string()
            })
            .collect();
        assert_eq!(ids.len(), 2, "{given:?}");
        assert!(
            astar_station::is_client_id(&ids[0]),
            "{given:?}: {}",
            ids[0]
        );
        assert_eq!(ids[0], ids[1], "{given:?}: stable for the station's life");
    }
}

/// `AppAuthFirst` (astar-server's order): an `AppAuth` success never touches
/// the Web Transceiver endpoints.
#[test]
fn appauth_first_never_touches_wt_on_success() {
    let stub = serve(|rq| {
        if rq.target.starts_with(APPAUTH) {
            Response::text(200, r#"{"status":true,"auth-token":"apptok"}"#)
        } else {
            Response::text(
                200,
                r#"{"status":"OK","auth":1,"token":"wttok","msg":"ok"}"#,
            )
        }
    });
    let s = test_station(StationConfig {
        portal_auth: astar_station::PortalAuth::AppAuthFirst,
        ..portal_cfg(stub.url(), "")
    });
    assert_eq!(s.mint_caller_name().unwrap(), "apptok/AJ7HR");
    let targets: Vec<String> = stub.requests().into_iter().map(|r| r.target).collect();
    assert_eq!(targets, vec![APPAUTH.to_string()]);
}

/// `AppAuthFirst` with `AppAuth` unavailable falls back to the Web Transceiver
/// token.
#[test]
fn appauth_first_falls_back_to_wt() {
    let stub = spawn_stub_portal(ApiStub::Token("tok-api"), "77777");
    let s = test_station(StationConfig {
        portal_auth: astar_station::PortalAuth::AppAuthFirst,
        ..portal_cfg(stub.url(), "")
    });
    assert_eq!(s.mint_caller_name().unwrap(), "tok-api");
    let targets: Vec<String> = stub.requests().into_iter().map(|r| r.target).collect();
    assert_eq!(
        targets,
        vec![APPAUTH.to_string(), "/api/v2/auth-wt-legacy".to_string()]
    );
}

/// A stub where both sign-ins succeed, so which one was asked is the only
/// thing a test can tell apart.
fn spawn_both_ok() -> Stub {
    serve(|rq| {
        if rq.target.starts_with(APPAUTH) {
            Response::text(200, r#"{"status":true,"auth-token":"apptok"}"#)
        } else {
            Response::text(
                200,
                r#"{"status":"OK","auth":1,"token":"wttok","msg":"ok"}"#,
            )
        }
    })
}

/// `test_sign_in` asks exactly the service it is told to, whatever method the
/// station is set to, and leaves that setting alone.
#[test]
fn test_sign_in_asks_only_the_named_service_and_keeps_the_stations_method() {
    use astar_station::PortalAuth;
    for (mode, path) in [
        (PortalAuth::WtOnly, "/api/v2/auth-wt-legacy"),
        (PortalAuth::AppAuthOnly, APPAUTH),
    ] {
        for own in PortalAuth::ALL {
            let stub = spawn_both_ok();
            let s = test_station(StationConfig {
                portal_auth: own,
                ..portal_cfg(stub.url(), "")
            });
            s.test_sign_in(mode).expect("the stub signs everyone in");
            let targets: Vec<String> = stub.requests().into_iter().map(|r| r.target).collect();
            assert_eq!(targets, vec![path.to_string()], "{mode} on a {own} station");
            assert_eq!(s.portal_auth(), own, "{mode}");
            assert!(matches!(s.snapshot().status, CallStatus::Idle));
        }
    }
}

/// An "only" mode that fails does not fall back to the service that would have
/// worked, its category survives, and the password is in neither rendering.
#[test]
fn test_sign_in_reports_a_refusal_without_trying_the_other_service() {
    use astar_station::PortalAuth;
    let stub = serve(|rq| {
        if rq.target.starts_with(APPAUTH) {
            Response::text(200, r#"{"status":false,"auth-token":null}"#)
        } else {
            Response::text(
                200,
                r#"{"status":"OK","auth":1,"token":"wttok","msg":"ok"}"#,
            )
        }
    });
    let s = test_station(portal_cfg(stub.url(), ""));
    let err = s.test_sign_in(PortalAuth::AppAuthOnly).unwrap_err();
    assert!(
        matches!(err, StationError::Portal(Asl3Error::Login)),
        "{err:?}"
    );
    assert!(!format!("{err} {err:?}").contains("not-a-real-password"));
    let targets: Vec<String> = stub.requests().into_iter().map(|r| r.target).collect();
    assert_eq!(targets, vec![APPAUTH.to_string()]);
}

/// With no credentials there is nothing to test: an error, and
/// `has_portal_credentials` tells it from a portal that issued no token.
#[test]
fn test_sign_in_without_credentials_is_an_error() {
    let s = test_station(StationConfig::default());
    assert!(!s.has_portal_credentials());
    assert!(matches!(
        s.test_sign_in(astar_station::PortalAuth::WtOnly),
        Err(StationError::Portal(_))
    ));
    let stub = spawn_both_ok();
    assert!(test_station(portal_cfg(stub.url(), "")).has_portal_credentials());
}

/// LIVE end-to-end mint against the real `AllStarLink` portal — opt-in only,
/// mirroring the `IAX_PARROT_LIVE` gating used elsewhere for network/hardware
/// paths. Set `IAX_PORTAL_LIVE=1` plus `ASL_USER` / `ASL_PASS` / `ASL_NODE`
/// (same env names as the `live_mint` example) to exercise it; otherwise it is
/// a no-op. `ASL_NODE` only matters if the API path is unreachable and the
/// mint falls back to the scrape. The library itself never reads env — the test (not the lib) does.
#[test]
fn test_mint_token_live_when_opted_in() {
    if std::env::var("IAX_PORTAL_LIVE").ok().as_deref() != Some("1") {
        eprintln!("skipping live portal mint (set IAX_PORTAL_LIVE=1 + ASL_USER/ASL_PASS/ASL_NODE)");
        return;
    }
    let var = |k: &str| std::env::var(k).expect("set the live portal env var");
    let cfg = StationConfig {
        portal: Some(PortalCredentials {
            user: var("ASL_USER"),
            password: var("ASL_PASS"),
            node: var("ASL_NODE"),
        }),
        // portal_base = None → the real portal.
        ..StationConfig::default()
    };
    let s = test_station(cfg);
    // Validates credentials with no call placed; the token is discarded.
    s.test_mint_token().expect("live portal mint succeeds");
    assert!(matches!(s.snapshot().status, CallStatus::Idle));
}
