// touchgate — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Framework-neutral request and response types.

use std::fmt;
use std::net::{IpAddr, Ipv6Addr, SocketAddr};

use crate::settings::{ProxyHeader, Settings};

/// Which listener a request arrived on (astar's `Surface::{Control, Public}`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Listener {
    /// The local control port.
    Local,
    /// The public, internet-facing port.
    Public,
}

/// One HTTP request, borrowed from the caller's framework.
///
/// `Debug` is written by hand: the cookie, the query and the body can hold
/// a session token, a ceremony id or a code, so they are never printed.
#[derive(Clone, Copy)]
pub struct Req<'a> {
    pub method: &'a str,
    pub path: &'a str,
    pub query: Option<&'a str>,
    pub body: &'a [u8],
    pub host: Option<&'a str>,
    pub origin: Option<&'a str>,
    pub content_type: Option<&'a str>,
    pub sec_fetch_site: Option<&'a str>,
    pub cookie: Option<&'a str>,
    pub user_agent: Option<&'a str>,
    /// The socket peer, if known.
    pub peer: Option<SocketAddr>,
    /// Raw `X-Forwarded-For` header. Adapters join repeated header lines
    /// with ", " in arrival order.
    pub forwarded_for: Option<&'a str>,
    /// Raw `X-Forwarded-Proto` header. Repeated lines are joined with ", "
    /// in arrival order.
    pub forwarded_proto: Option<&'a str>,
    /// Raw `Forwarded` header. Repeated lines are joined with ", " in
    /// arrival order.
    pub forwarded: Option<&'a str>,
    pub listener: Listener,
    /// Whether the connection itself is TLS.
    pub tls: bool,
}

impl Req<'_> {
    /// Whether any proxy header (`Forwarded`, `X-Forwarded-For` or
    /// `X-Forwarded-Proto`) is present, whoever sent it.
    #[must_use]
    pub fn has_forwarding_header(&self) -> bool {
        self.forwarded.is_some() || self.forwarded_for.is_some() || self.forwarded_proto.is_some()
    }

    /// Who this request is from, as far as the rate limits, the audit, the
    /// session record and the scheme are concerned.
    ///
    /// The forwarded headers are believed only when the socket peer is in
    /// `s.trusted_proxies`, and then only the family `s.proxy_header`
    /// names. From anyone else they are ignored.
    #[must_use]
    pub fn client(&self, s: &Settings) -> Client {
        let peer_ip = self.peer.map(|p| p.ip());
        let trusted = peer_ip.is_some_and(|ip| is_trusted(s, ip));
        let direct = |tls: bool| Client {
            ip: peer_ip,
            key: peer_ip.map(client_key_of).unwrap_or_default(),
            tls,
            via_proxy: false,
        };
        if !trusted {
            return direct(self.tls);
        }
        // Only the configured family is read; a client can send the other
        // one through a proxy that passes it unchanged.
        let (proto, found) = match s.proxy_header {
            ProxyHeader::XForwardedFor => (
                self.forwarded_proto
                    .and_then(|p| p.rsplit(',').next())
                    .map(str::to_string),
                self.forwarded_for.and_then(|v| rightmost_untrusted(s, v)),
            ),
            ProxyHeader::Forwarded => {
                let fwd = self.forwarded.map(last_forwarded_element);
                (
                    fwd.and_then(|e| forwarded_param(e, "proto"))
                        .map(str::to_string),
                    fwd.and_then(|e| forwarded_param(e, "for"))
                        .and_then(parse_node),
                )
            }
        };
        let tls = match proto {
            Some(p) => p.trim().trim_matches('"').eq_ignore_ascii_case("https"),
            None => self.tls,
        };
        match found {
            Some(ip) => Client {
                ip: Some(ip),
                key: client_key_of(ip),
                tls,
                via_proxy: true,
            },
            // Nothing usable: fail toward the proxy, never toward loopback.
            None => direct(tls),
        }
    }

    /// The `Host` with any port removed, lower-cased.
    #[must_use]
    pub fn hostname(&self) -> String {
        normalize_host(self.host.unwrap_or_default())
    }
}

impl fmt::Debug for Req<'_> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Req")
            .field("method", &self.method)
            .field("path", &self.path)
            .field("query", &self.query.map(|_| "<redacted>"))
            .field("body", &format_args!("<{} bytes>", self.body.len()))
            .field("host", &self.host)
            .field("origin", &self.origin)
            .field("cookie", &self.cookie.map(|_| "<redacted>"))
            .field("peer", &self.peer)
            .field("listener", &self.listener)
            .field("tls", &self.tls)
            .finish_non_exhaustive()
    }
}

/// Who a request is from; see [`Req::client`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Client {
    /// The client's address, or `None` when there is no peer.
    pub ip: Option<IpAddr>,
    /// The rate-limit key: [`client_key_of`] of `ip`, or empty.
    pub key: String,
    /// Whether the client reached the site over TLS.
    pub tls: bool,
    /// Whether `ip` came from a trusted proxy's forwarded headers.
    pub via_proxy: bool,
}

/// An address with an IPv4-mapped IPv6 address turned into the IPv4 one.
fn canon(ip: IpAddr) -> IpAddr {
    match ip {
        IpAddr::V4(_) => ip,
        IpAddr::V6(v6) => v6.to_ipv4_mapped().map_or(ip, IpAddr::V4),
    }
}

fn is_trusted(s: &Settings, ip: IpAddr) -> bool {
    let ip = canon(ip);
    s.trusted_proxies.iter().any(|n| n.contains(&ip))
}

/// The last comma-separated element of a `Forwarded` header: the one the
/// nearest proxy added.
fn last_forwarded_element(h: &str) -> &str {
    h.rsplit(',').next().unwrap_or_default()
}

/// The value of parameter `key` (any case) in one `Forwarded` element,
/// without quotes.
fn forwarded_param<'a>(element: &'a str, key: &str) -> Option<&'a str> {
    element.split(';').find_map(|pair| {
        let (k, v) = pair.split_once('=')?;
        k.trim()
            .eq_ignore_ascii_case(key)
            .then(|| v.trim().trim_matches('"'))
    })
}

/// An address from a `for=` value or an `X-Forwarded-For` entry: `1.2.3.4`,
/// `1.2.3.4:80`, `2001:db8::1`, `[2001:db8::1]` or `[2001:db8::1]:80`.
fn parse_node(v: &str) -> Option<IpAddr> {
    let v = v.trim().trim_matches('"');
    let host = if let Some(rest) = v.strip_prefix('[') {
        rest.split_once(']')?.0
    } else if v.matches(':').count() == 1 {
        v.split_once(':')?.0
    } else {
        v
    };
    host.parse().ok().map(canon)
}

/// The rightmost `X-Forwarded-For` entry that is not a trusted proxy. An
/// entry that is not an address ends the search: nothing to its left is
/// believed.
fn rightmost_untrusted(s: &Settings, header: &str) -> Option<IpAddr> {
    for entry in header.rsplit(',') {
        let ip = parse_node(entry)?;
        if !is_trusted(s, ip) {
            return Some(ip);
        }
    }
    None
}

/// Whether a request is from a loopback peer: a loopback address, and no
/// sign that a proxy on this box relayed it from somewhere else.
///
/// A reverse proxy on the same machine makes every request look like it
/// came from `127.0.0.1`. Proxies that say so (`Forwarded`,
/// `X-Forwarded-For`) lose the bypass.
#[must_use]
pub fn is_loopback_peer(peer: Option<SocketAddr>, forwarded: bool) -> bool {
    !forwarded && peer.is_some_and(|p| is_loopback_ip(p.ip()))
}

/// Loopback, IPv4-mapped IPv6 loopback included (`::ffff:127.0.0.1`).
fn is_loopback_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => v4.is_loopback(),
        IpAddr::V6(v6) => {
            v6.is_loopback() || v6.to_ipv4_mapped().is_some_and(|v4| v4.is_loopback())
        }
    }
}

/// Whether `Host` names this machine's loopback: `localhost` or a loopback
/// address, with any port. A name that merely starts with one
/// (`127.0.0.1.evil.example`) is not.
#[must_use]
pub fn host_is_loopback(host: Option<&str>) -> bool {
    let Some(name) = host.map(str::trim).and_then(host_without_port) else {
        return false;
    };
    name.eq_ignore_ascii_case("localhost")
        || name
            .parse::<std::net::IpAddr>()
            .is_ok_and(|ip| ip.is_loopback())
}

/// `Host` with any `:port` removed, IPv6 literals included — or `None` when
/// what follows the name is not a port.
///
/// `[::1]:8730` → `::1`, `[::1]` → `::1`, `::1` → `::1`,
/// `localhost:8730` → `localhost`. The remainder is checked rather than
/// discarded, so `localhost:8730@evil.example` is not `localhost`.
fn host_without_port(host: &str) -> Option<&str> {
    if let Some(rest) = host.strip_prefix('[') {
        let (literal, after) = rest.split_once(']')?;
        return port_suffix_ok(after).then_some(literal);
    }
    // More than one colon means a bare IPv6 literal, which carries no port.
    if host.matches(':').count() > 1 {
        return Some(host);
    }
    match host.split_once(':') {
        Some((name, port)) => is_port(port).then_some(name),
        None => Some(host),
    }
}

/// What may follow a bracketed IPv6 literal: nothing, or a real `:port`.
fn port_suffix_ok(suffix: &str) -> bool {
    match suffix.strip_prefix(':') {
        Some(port) => is_port(port),
        None => suffix.is_empty(),
    }
}

/// One to five ASCII digits: the only shape a port has.
fn is_port(port: &str) -> bool {
    (1..=5).contains(&port.len()) && port.bytes().all(|b| b.is_ascii_digit())
}

/// The policy every page and asset is served under: no inline script or
/// style, no other origin, no framing. A string from the wire can never
/// become script on these pages.
pub const CSP: &str = "default-src 'self'; style-src 'self'; script-src 'self'; \
                   base-uri 'none'; frame-ancestors 'none'";

/// A fully-formed HTTP response: status, headers (in order, `Content-Type`
/// among them) and body bytes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Response {
    pub status: u16,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

impl Response {
    /// Serialise `v` to JSON and return with `status`.
    #[must_use]
    pub fn json(status: u16, v: &serde_json::Value) -> Self {
        Self {
            status,
            headers: vec![("Content-Type".into(), "application/json".into())],
            body: serde_json::to_vec(v).unwrap_or_else(|_| b"{}".to_vec()),
        }
    }

    /// A 200 HTML page.
    #[must_use]
    pub fn html(page: &'static str) -> Self {
        Self {
            status: 200,
            headers: vec![("Content-Type".into(), "text/html; charset=utf-8".into())],
            body: page.as_bytes().to_vec(),
        }
    }

    /// A 200 static asset (a page, a script, a stylesheet) under [`CSP`],
    /// with `nosniff` so no browser decides it is something else.
    #[must_use]
    pub fn asset(content_type: &str, body: &[u8]) -> Self {
        Self {
            status: 200,
            headers: vec![
                ("Content-Type".into(), content_type.to_string()),
                ("Content-Security-Policy".into(), CSP.to_string()),
                ("X-Content-Type-Options".into(), "nosniff".into()),
            ],
            body: body.to_vec(),
        }
    }

    /// Add one response header.
    #[must_use]
    pub fn with_header(mut self, k: &str, v: &str) -> Self {
        self.headers.push((k.to_string(), v.to_string()));
        self
    }

    /// A 303 to `to`.
    #[must_use]
    pub fn redirect(to: &str) -> Self {
        Self {
            status: 303,
            headers: vec![
                ("Content-Type".into(), "text/plain; charset=utf-8".into()),
                ("Location".into(), to.to_string()),
                ("Cache-Control".into(), "no-store".into()),
            ],
            body: b"See Other\n".to_vec(),
        }
    }
}

/// `Host` as compared: lower-cased, a trailing dot and a port stripped. An
/// IPv6 literal keeps its brackets and so never matches a name.
#[must_use]
pub fn normalize_host(host: &str) -> String {
    let h = host.trim().to_ascii_lowercase();
    let h = h.strip_suffix('.').unwrap_or(&h);
    let h = match h.rsplit_once(':') {
        Some((name, port))
            if !name.contains(':')
                && !port.is_empty()
                && port.bytes().all(|b| b.is_ascii_digit()) =>
        {
            name
        }
        _ => h,
    };
    h.strip_suffix('.').unwrap_or(h).to_string()
}

/// The rate-limit key for an address: an IPv4 address as itself, a mapped
/// IPv4 as that IPv4, and any other IPv6 address as its /64.
#[must_use]
pub fn client_key_of(ip: IpAddr) -> String {
    match ip {
        IpAddr::V4(v4) => v4.to_string(),
        IpAddr::V6(v6) => {
            if let Some(v4) = v6.to_ipv4_mapped() {
                return v4.to_string();
            }
            let s = v6.segments();
            let prefix = Ipv6Addr::new(s[0], s[1], s[2], s[3], 0, 0, 0, 0);
            format!("{prefix}/64")
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::IpAddr;

    fn key(s: &str) -> String {
        client_key_of(s.parse::<IpAddr>().unwrap())
    }

    #[test]
    fn client_key_ipv4_is_itself() {
        assert_eq!(key("1.2.3.4"), "1.2.3.4");
    }

    #[test]
    fn client_key_ipv6_is_its_64() {
        assert_eq!(key("2001:db8:1:2:aa::1"), "2001:db8:1:2::/64");
        assert_eq!(key("2001:db8:1:2:ffff:ffff:ffff:ffff"), "2001:db8:1:2::/64");
        assert_ne!(key("2001:db8:1:3::1"), key("2001:db8:1:2::1"));
    }

    #[test]
    fn client_key_mapped_v4_is_v4() {
        assert_eq!(key("::ffff:203.0.113.9"), "203.0.113.9");
    }

    #[test]
    fn loopback_peers() {
        let at = |s: &str| Some(s.parse::<SocketAddr>().unwrap());
        assert!(is_loopback_peer(at("127.0.0.1:5000"), false));
        assert!(is_loopback_peer(at("127.8.9.1:5000"), false));
        assert!(is_loopback_peer(at("[::1]:5000"), false));
        assert!(is_loopback_peer(at("[::ffff:127.0.0.1]:5000"), false));
        assert!(!is_loopback_peer(at("127.0.0.1:5000"), true));
        assert!(!is_loopback_peer(at("192.168.1.5:5000"), false));
        assert!(!is_loopback_peer(at("[::ffff:10.0.0.1]:5000"), false));
        assert!(!is_loopback_peer(None, false));
    }

    #[test]
    fn host_is_loopback_reads_only_the_name() {
        for yes in [
            "localhost",
            "localhost:8730",
            "127.0.0.1:1",
            "[::1]:8730",
            "[::1]",
            "::1",
            "LOCALHOST",
        ] {
            assert!(host_is_loopback(Some(yes)), "{yes}");
        }
        for no in [
            "127.0.0.1.evil.example",
            "localhost:8730@evil.example",
            "localhost:",
            "node.example",
            "[::1]x",
        ] {
            assert!(!host_is_loopback(Some(no)), "{no}");
        }
        assert!(!host_is_loopback(None));
    }

    #[test]
    fn normalize_host_strips_port_and_lowercases() {
        assert_eq!(normalize_host("Node.Example:8443"), "node.example");
        assert_eq!(normalize_host("node.example."), "node.example");
        assert_eq!(normalize_host("Node.Example:8443."), "node.example");
        // An IPv6 literal keeps its brackets and port, as in astar.
        assert_eq!(normalize_host("[::1]:80"), "[::1]:80");
    }

    #[test]
    fn response_builders() {
        let r = Response::json(201, &serde_json::json!({"a": 1})).with_header("X-A", "b");
        assert_eq!(r.status, 201);
        assert_eq!(r.body, br#"{"a":1}"#);
        assert!(
            r.headers
                .contains(&("Content-Type".into(), "application/json".into()))
        );
        assert!(r.headers.contains(&("X-A".into(), "b".into())));
        let h = Response::html("<p>hi</p>");
        assert_eq!(h.status, 200);
        assert!(
            h.headers
                .iter()
                .any(|(k, v)| k == "Content-Type" && v.starts_with("text/html"))
        );
        let d = Response::redirect("/x");
        assert_eq!(d.status, 303);
        assert!(d.headers.contains(&("Location".into(), "/x".into())));
    }
}
