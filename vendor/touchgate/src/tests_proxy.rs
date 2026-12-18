// touchgate — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Trusted proxies: forwarded headers are believed only from them.

use crate::http::{Listener, Req};
use crate::service::Principal;
use crate::service::tests::{Fixture, req};
use crate::settings::ProxyHeader;

fn behind_10() -> Fixture {
    Fixture::with(|s| s.trusted_proxies = vec!["10.0.0.0/8".parse().unwrap()])
}

fn behind_10_forwarded() -> Fixture {
    Fixture::with(|s| {
        s.trusted_proxies = vec!["10.0.0.0/8".parse().unwrap()];
        s.proxy_header = ProxyHeader::Forwarded;
    })
}

fn from<'a>(peer: &str, xff: Option<&'a str>) -> Req<'a> {
    let mut r = req(Listener::Public, None);
    r.peer = Some(format!("{peer}:4000").parse().unwrap());
    r.forwarded_for = xff;
    r
}

#[test]
fn untrusted_peer_xff_ignored() {
    let f = behind_10();
    let c = from("203.0.113.9", Some("1.1.1.1")).client(&f.svc.settings);
    assert_eq!(c.key, "203.0.113.9");
    assert!(!c.via_proxy);
}

#[test]
fn trusted_proxy_xff_used() {
    let f = behind_10();
    let c = from("10.0.0.2", Some("198.51.100.7, 10.0.0.3")).client(&f.svc.settings);
    assert_eq!(c.key, "198.51.100.7");
    assert_eq!(c.ip, Some("198.51.100.7".parse().unwrap()));
    assert!(c.via_proxy);
}

#[test]
fn a_client_cannot_prepend_its_own_xff_entry() {
    let f = behind_10();
    let c = from("10.0.0.2", Some("1.1.1.1, 198.51.100.7")).client(&f.svc.settings);
    assert_eq!(c.key, "198.51.100.7", "the rightmost untrusted wins");
}

#[test]
fn proxy_clients_get_distinct_keys() {
    let f = behind_10();
    let a = from("10.0.0.2", Some("198.51.100.7")).client(&f.svc.settings);
    let b = from("10.0.0.2", Some("198.51.100.8")).client(&f.svc.settings);
    assert_ne!(a.key, b.key);
}

#[test]
fn unparseable_xff_falls_back_to_the_proxy() {
    let f = behind_10();
    let c = from("10.0.0.2", Some("garbage")).client(&f.svc.settings);
    assert_eq!(c.key, "10.0.0.2");
    assert!(!c.via_proxy);
    let c = from("10.0.0.2", Some("1.1.1.1, garbage")).client(&f.svc.settings);
    assert_eq!(c.key, "10.0.0.2", "nothing left of a bad entry is believed");
}

#[test]
fn trusted_forwarded_header_is_parsed() {
    let f = behind_10_forwarded();
    let mut r = from("10.0.0.2", None);
    r.forwarded = Some("for=1.1.1.1, For=\"[2001:db8:1:2::9]:4711\";proto=https;by=10.0.0.2");
    let c = r.client(&f.svc.settings);
    assert_eq!(c.key, "2001:db8:1:2::/64");
    assert!(c.tls && c.via_proxy);
    r.forwarded = Some("for=198.51.100.7:1234");
    assert_eq!(r.client(&f.svc.settings).key, "198.51.100.7");
    r.forwarded = Some("for=_hidden");
    assert_eq!(r.client(&f.svc.settings).key, "10.0.0.2");
}

#[test]
fn trusted_proxy_proto_sets_tls() {
    let f = behind_10();
    let mut r = from("10.0.0.2", Some("198.51.100.7"));
    r.tls = false;
    r.forwarded_proto = Some("https");
    assert!(r.client(&f.svc.settings).tls);
    r.forwarded_proto = Some("http");
    assert!(!r.client(&f.svc.settings).tls);
}

#[test]
fn untrusted_proto_does_not_set_tls() {
    let f = behind_10();
    let mut r = from("203.0.113.9", None);
    r.tls = false;
    r.forwarded_proto = Some("https");
    r.forwarded = Some("proto=https");
    assert!(!r.client(&f.svc.settings).tls);
}

#[test]
fn forwarded_header_never_local_peer() {
    // Even from a trusted proxy on loopback, a forwarded header ends the bypass.
    let f = Fixture::with(|s| s.trusted_proxies = vec!["127.0.0.0/8".parse().unwrap()]);
    let mut r = req(Listener::Local, None);
    r.peer = Some("127.0.0.1:5555".parse().unwrap());
    r.host = Some("localhost:8730");
    assert!(matches!(f.svc.principal(&r), Some(Principal::LocalPeer)));
    let mut fwd = r;
    fwd.forwarded = Some("for=198.51.100.7");
    assert!(f.svc.principal(&fwd).is_none(), "Forwarded header");
    let mut xff = r;
    xff.forwarded_for = Some("198.51.100.7");
    assert!(f.svc.principal(&xff).is_none(), "X-Forwarded-For header");
    let mut loopback_xff = r;
    loopback_xff.forwarded_for = Some("127.0.0.1");
    assert!(f.svc.principal(&loopback_xff).is_none());
}

#[test]
fn req_debug_hides_cookie_and_body() {
    let mut r = req(Listener::Public, Some("tg_session=SECRETTOKEN123"));
    r.body = b"{\"code\":\"BODYSECRET987\"}";
    r.query = Some("t=QUERYSECRET555");
    let s = format!("{r:?}");
    for secret in ["SECRETTOKEN123", "BODYSECRET987", "QUERYSECRET555"] {
        assert!(!s.contains(secret), "{s}");
    }
    assert!(s.contains("/admin/"));
}

#[test]
fn client_sent_forwarded_ignored_in_xff_mode() {
    let f = behind_10();
    let mut r = from("10.0.0.2", Some("198.51.100.7"));
    r.forwarded = Some("for=1.2.3.4");
    assert_eq!(r.client(&f.svc.settings).key, "198.51.100.7");
}

#[test]
fn client_sent_xff_ignored_in_forwarded_mode() {
    let f = behind_10_forwarded();
    let mut r = from("10.0.0.2", Some("1.2.3.4"));
    r.forwarded = Some("for=198.51.100.7");
    assert_eq!(r.client(&f.svc.settings).key, "198.51.100.7");
}

#[test]
fn unparseable_forwarded_does_not_fall_through_to_xff() {
    let f = behind_10_forwarded();
    let mut r = from("10.0.0.2", Some("1.2.3.4"));
    r.forwarded = Some("for=unknown");
    let c = r.client(&f.svc.settings);
    assert_eq!(c.key, "10.0.0.2");
    assert!(!c.via_proxy);
}

#[test]
fn client_forwarded_proto_ignored_in_xff_mode() {
    let f = behind_10();
    let mut r = from("10.0.0.2", Some("198.51.100.7"));
    r.tls = false;
    r.forwarded = Some("proto=https");
    assert!(!r.client(&f.svc.settings).tls);
    let g = behind_10_forwarded();
    let mut r = from("10.0.0.2", Some("198.51.100.7"));
    r.tls = false;
    r.forwarded = Some("for=198.51.100.7");
    r.forwarded_proto = Some("https");
    assert!(!r.client(&g.svc.settings).tls, "and the mirror");
}

#[test]
fn forwarded_proto_alone_is_not_a_local_peer() {
    let f = Fixture::new();
    let mut r = req(Listener::Local, None);
    r.peer = Some("127.0.0.1:5555".parse().unwrap());
    r.host = Some("localhost:8730");
    r.forwarded_proto = Some("https");
    assert!(f.svc.principal(&r).is_none());
}

/// Two people behind one trusted proxy are two sources: one of them
/// failing codes until locked out does not lock the other out.
#[test]
fn lockout_buckets_split_behind_proxy() {
    use crate::tests_e2e::{Browser, invite};
    use crate::tests_totp::code;
    use serde_json::json;

    let f = behind_10();
    let via = |xff: &'static str| {
        let mut b = Browser::new(&f.svc);
        b.ip = "10.0.0.2:40000";
        b.forwarded_for = Some(xff);
        b
    };
    let sign_in = |b: &mut Browser<'_>, c: &str| {
        b.call(
            "POST",
            "/auth/totp",
            &json!({ "name": "SHARED", "code": c }),
        )
    };

    // Alice enrols an app through the proxy; that signs her in, so her
    // address is one the user has signed in from.
    let token = invite(&f.svc, &json!({ "role": "viewer" }));
    let mut alice = via("198.51.100.7");
    let (st, v) = alice.call(
        "POST",
        "/auth/invite/totp/begin",
        &json!({ "token": token, "name": "SHARED" }),
    );
    assert_eq!(st, 200, "{v}");
    let secret = v["secret"].as_str().unwrap().to_string();
    let (st, v) = alice.call(
        "POST",
        "/auth/invite/totp/finish",
        &json!({ "code": code(&secret, f.svc.now()) }),
    );
    assert_eq!(st, 200, "{v}");
    // Bob signs in as the same user from his own address, through the same
    // proxy.
    f.advance(30);
    let mut bob = via("198.51.100.8");
    let (st, v) = sign_in(&mut bob, &code(&secret, f.svc.now()));
    assert_eq!(st, 200, "{v}");

    // Alice gets her code wrong until she is locked out.
    for _ in 0..crate::totp::FAILURES_PER_LOCKOUT {
        let (st, v) = sign_in(&mut via("198.51.100.7"), "000000");
        assert_eq!(st, 401, "{v}");
    }
    f.advance(30);
    let (st, v) = sign_in(&mut via("198.51.100.7"), &code(&secret, f.svc.now()));
    assert_eq!(
        (st, v["error"].as_str()),
        (429, Some("too_many_codes")),
        "{v}"
    );
    // Bob, behind the same proxy, is not.
    f.advance(30);
    let (st, v) = sign_in(&mut via("198.51.100.8"), &code(&secret, f.svc.now()));
    assert_eq!(st, 200, "Bob shares Alice's proxy, not her lockout: {v}");
    // And the audit names Alice's address, not the proxy's.
    let ips = f.svc.read(|d| {
        d.audit
            .iter()
            .filter(|e| e.event == "sign_in_failed")
            .map(|e| e.ip.clone())
            .collect::<Vec<_>>()
    });
    assert!(
        !ips.is_empty() && ips.iter().all(|ip| ip == "198.51.100.7"),
        "{ips:?}"
    );
}

/// DNS rebinding: a page on `evil.example` whose name the attacker re-points
/// at 127.0.0.1 reaches the local listener from a loopback peer, but its
/// `Host` still names the attacker's site. That is not the local console.
#[test]
fn a_rebinding_host_on_the_local_listener_is_not_the_local_peer() {
    let f = Fixture::new();
    let mut r = req(Listener::Local, None);
    r.peer = Some("127.0.0.1:5555".parse().unwrap());
    r.tls = false;
    for host in ["localhost:8730", "127.0.0.1:8730", "[::1]:8730"] {
        r.host = Some(host);
        assert!(
            matches!(f.svc.principal(&r), Some(Principal::LocalPeer)),
            "{host}"
        );
    }
    for host in [
        "evil.example:8730",
        "node.example.test",
        "127.0.0.1.evil.example",
    ] {
        r.host = Some(host);
        assert!(f.svc.principal(&r).is_none(), "{host}");
    }
    r.host = None;
    assert!(f.svc.principal(&r).is_none(), "no Host");
}
