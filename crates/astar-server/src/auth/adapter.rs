// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! astar-http's requests in, touchgate's responses out.
//!
//! touchgate reads a request as a [`Req`]: borrowed strings, one per header
//! it cares about. astar-http keeps every header line as it arrived, so a
//! header sent twice is two lines. [`Headers::of`] joins them the way
//! touchgate expects: the forwarding headers with `", "` in arrival order,
//! `Cookie` with `"; "`. A header that is present is never treated as
//! absent: astar-http has already turned its bytes into text.
//!
//! touchgate answers with a [`Response`] whose header names are strings;
//! astar's [`HttpResponse`] names them with `&'static str`. [`into_http`]
//! maps the names touchgate uses, and answers 500 for any other, naming
//! only the header, rather than drop one silently.

use std::net::SocketAddr;

use touchgate::{Listener, Req, Response};

use crate::http::HttpResponse;

/// The header lines a [`Req`] borrows from, joined.
#[derive(Default)]
pub struct Headers {
    host: Option<String>,
    origin: Option<String>,
    content_type: Option<String>,
    sec_fetch_site: Option<String>,
    cookie: Option<String>,
    user_agent: Option<String>,
    forwarded_for: Option<String>,
    forwarded_proto: Option<String>,
    forwarded: Option<String>,
}

/// Every line named `name` (any case), joined with `sep`, or `None` when
/// there is none.
fn joined(lines: &[(String, String)], name: &str, sep: &str) -> Option<String> {
    let mut out: Option<String> = None;
    for (k, v) in lines {
        if k.eq_ignore_ascii_case(name) {
            match &mut out {
                Some(s) => {
                    s.push_str(sep);
                    s.push_str(v);
                }
                None => out = Some(v.clone()),
            }
        }
    }
    out
}

/// The first line named `name`, as astar-http's own `header` reads it.
fn first(lines: &[(String, String)], name: &str) -> Option<String> {
    lines
        .iter()
        .find(|(k, _)| k.eq_ignore_ascii_case(name))
        .map(|(_, v)| v.clone())
}

impl Headers {
    /// The headers touchgate reads, from astar-http's header lines.
    ///
    /// `Host`, `Origin`, `Content-Type`, `Sec-Fetch-Site` and `User-Agent`
    /// are single-valued: the first line counts, as everywhere else in
    /// astar. `Cookie` lines are joined with `"; "`, and `Forwarded`,
    /// `X-Forwarded-For` and `X-Forwarded-Proto` lines with `", "`, so a
    /// proxy header split over two lines reads as one list.
    #[must_use]
    pub fn of(lines: &[(String, String)]) -> Self {
        Self {
            host: first(lines, "Host"),
            origin: first(lines, "Origin"),
            content_type: first(lines, "Content-Type"),
            sec_fetch_site: first(lines, "Sec-Fetch-Site"),
            cookie: joined(lines, "Cookie", "; "),
            user_agent: first(lines, "User-Agent"),
            forwarded_for: joined(lines, "X-Forwarded-For", ", "),
            forwarded_proto: joined(lines, "X-Forwarded-Proto", ", "),
            forwarded: joined(lines, "Forwarded", ", "),
        }
    }

    /// Every `Cookie` line, joined.
    #[must_use]
    pub fn cookie(&self) -> Option<&str> {
        self.cookie.as_deref()
    }

    /// The same headers with `Host` replaced, for a caller that has
    /// already normalised it.
    #[must_use]
    pub fn with_host(mut self, host: Option<&str>) -> Self {
        self.host = host.map(str::to_string);
        self
    }
}

/// What a request is, apart from its headers.
#[derive(Clone, Copy)]
pub struct Line<'a> {
    pub method: &'a str,
    /// The path, without the query.
    pub path: &'a str,
    /// The query, without the `?`; empty when there is none.
    pub query: &'a str,
    pub body: &'a [u8],
    /// The socket's peer, never a header.
    pub peer: Option<SocketAddr>,
    /// `Local` for the control bind, `Public` for the public bind.
    pub listener: Listener,
    /// The connection itself is TLS.
    pub tls: bool,
}

/// The request as touchgate reads it.
#[must_use]
pub fn req_from<'a>(h: &'a Headers, line: Line<'a>) -> Req<'a> {
    Req {
        method: line.method,
        path: line.path,
        query: (!line.query.is_empty()).then_some(line.query),
        body: line.body,
        host: h.host.as_deref(),
        origin: h.origin.as_deref(),
        content_type: h.content_type.as_deref(),
        sec_fetch_site: h.sec_fetch_site.as_deref(),
        cookie: h.cookie.as_deref(),
        user_agent: h.user_agent.as_deref(),
        peer: line.peer,
        forwarded_for: h.forwarded_for.as_deref(),
        forwarded_proto: h.forwarded_proto.as_deref(),
        forwarded: h.forwarded.as_deref(),
        listener: line.listener,
        tls: line.tls,
    }
}

/// The query of `req`, empty when there is none: astar's routes take it so.
#[must_use]
pub fn query<'a>(req: &Req<'a>) -> &'a str {
    req.query.unwrap_or_default()
}

/// Whether `req` carries any proxy header.
#[must_use]
pub fn forwarded(req: &Req<'_>) -> bool {
    req.has_forwarding_header()
}

/// The header names touchgate sets.
const NAMES: &[&str] = &[
    "Cache-Control",
    "Content-Security-Policy",
    "X-Content-Type-Options",
    "Location",
    "Set-Cookie",
    "Retry-After",
];

/// The content types touchgate answers with.
const TYPES: &[&str] = &[
    "application/json",
    "text/html; charset=utf-8",
    "application/javascript; charset=utf-8",
    "text/css; charset=utf-8",
    "text/plain; charset=utf-8",
];

fn known(list: &'static [&'static str], s: &str) -> Option<&'static str> {
    list.iter().copied().find(|k| k.eq_ignore_ascii_case(s))
}

/// touchgate's answer as astar's.
#[must_use]
pub fn into_http(r: Response) -> HttpResponse {
    let mut content_type = "application/octet-stream";
    let mut headers = Vec::with_capacity(r.headers.len());
    for (k, v) in r.headers {
        if k.eq_ignore_ascii_case("Content-Type") {
            match known(TYPES, &v) {
                Some(t) => content_type = t,
                None => return unmapped("Content-Type"),
            }
        } else {
            match known(NAMES, &k) {
                Some(name) => headers.push((name, v)),
                None => return unmapped(&k),
            }
        }
    }
    HttpResponse {
        status: r.status,
        content_type,
        body: r.body,
        headers,
    }
}

/// A header this adapter does not know: a 500, and a log line naming only
/// the header (its value can be a cookie).
fn unmapped(name: &str) -> HttpResponse {
    tracing::error!(
        target: "astar_server::auth",
        "touchgate answered with a header astar's adapter does not map: {name}"
    );
    HttpResponse::error_json(500, "internal error")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn lines(pairs: &[(&str, &str)]) -> Vec<(String, String)> {
        pairs
            .iter()
            .map(|(k, v)| ((*k).to_string(), (*v).to_string()))
            .collect()
    }

    fn line(listener: Listener) -> Line<'static> {
        Line {
            method: "GET",
            path: "/auth/me",
            query: "",
            body: b"",
            peer: Some("203.0.113.9:4000".parse().unwrap()),
            listener,
            tls: true,
        }
    }

    #[test]
    fn repeated_lines_are_joined() {
        let h = Headers::of(&lines(&[
            ("Cookie", "a=1"),
            ("X-Forwarded-For", "198.51.100.1"),
            ("cookie", "b=2"),
            ("x-forwarded-for", "198.51.100.2"),
            ("Forwarded", "for=1.2.3.4"),
            ("Forwarded", "for=5.6.7.8"),
            ("X-Forwarded-Proto", "http"),
            ("X-Forwarded-Proto", "https"),
            ("Host", "a.example"),
            ("Host", "b.example"),
        ]));
        let r = req_from(&h, line(Listener::Public));
        assert_eq!(r.cookie, Some("a=1; b=2"));
        assert_eq!(r.forwarded_for, Some("198.51.100.1, 198.51.100.2"));
        assert_eq!(r.forwarded, Some("for=1.2.3.4, for=5.6.7.8"));
        assert_eq!(r.forwarded_proto, Some("http, https"));
        assert_eq!(r.host, Some("a.example"), "the first Host, as astar-http");
        assert!(forwarded(&r));
        assert_eq!(r.query, None);
        assert_eq!(query(&r), "");
    }

    /// A proxy header with an empty value is still a proxy header: a
    /// loopback peer that sends one is not the console.
    #[test]
    fn a_present_header_is_never_absent() {
        let h = Headers::of(&lines(&[("Host", "localhost"), ("X-Forwarded-Proto", "")]));
        let mut l = line(Listener::Local);
        l.peer = Some("127.0.0.1:4000".parse().unwrap());
        let r = req_from(&h, l);
        assert_eq!(r.forwarded_proto, Some(""));
        assert!(forwarded(&r));
        let dir = tempfile::tempdir().unwrap();
        let svc = touchgate::AuthService::open(crate::auth::defaults(dir.path()));
        assert!(svc.principal(&r).is_none(), "not the console");
        // The console also needs a loopback Host (touchgate 0.1.4 on).
        let clean = Headers::of(&lines(&[("Host", "localhost")]));
        let r = req_from(&clean, l);
        assert!(matches!(
            svc.principal(&r),
            Some(touchgate::Principal::LocalPeer)
        ));
    }

    #[test]
    fn every_touchgate_response_maps() {
        let dir = tempfile::tempdir().unwrap();
        let svc = touchgate::AuthService::open(crate::auth::defaults(dir.path()));
        for f in [
            "signin",
            "signin.js",
            "auth.js",
            "auth.css",
            "passkey.js",
            "users",
        ] {
            let r = into_http(touchgate::pages::asset(&svc, f).expect(f));
            assert_eq!(r.status, 200, "{f}");
            assert!(
                r.headers
                    .iter()
                    .any(|(k, _)| *k == "Content-Security-Policy")
            );
        }
        let r = into_http(Response::redirect("/admin/"));
        assert_eq!(r.status, 303);
        assert!(r.headers.contains(&("Location", "/admin/".to_string())));
        let r =
            into_http(touchgate::ok_json(&serde_json::json!({})).with_header("Set-Cookie", "x=1"));
        assert_eq!((r.status, r.content_type), (200, "application/json"));
        let r = into_http(Response::json(200, &serde_json::json!({})).with_header("X-Odd", "v"));
        assert_eq!(r.status, 500, "an unknown header is not dropped silently");
    }
}
