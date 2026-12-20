// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Getting a dump, and the seam that keeps tests offline.
//!
//! The trait exists so no test in this crate touches the network — the same
//! reason `astar-asl3` exposes `mint_wt_token_at(base_url, ..)`.
//!
//! # Do not trust the response's cache headers
//!
//! `RadioID` serves `Cache-Control: max-age=2592000, immutable` on files it
//! rebuilds every day. A layer that believed that would hand back a month-old
//! copy. Revalidation is driven by our own clock and the stored `ETag`.

use std::collections::HashMap;
use std::time::Duration;

use crate::error::{RadioIdError, Result};

/// The largest body a fetch will read.
///
/// `ureq` 3's `Body::read_to_string()` and `read_to_vec()` stop at a default
/// 10 MiB and return `Error::BodyExceedsLimit` above it: the read does not
/// truncate, so a body past that cap simply fails, forever, with no obvious
/// cause. The DMR dump alone is 16.2 MiB. This cap replaces that hidden one
/// with an explicit, generous ceiling (roughly 4x the current dump, with room
/// for the registry to grow), set through `Body::into_with_config().limit(..)`,
/// so a future dump that outgrows even this fails loudly with the limit named
/// rather than with a "malformed rows" error downstream.
pub const MAX_BODY_BYTES: u64 = 64 * 1024 * 1024;

/// What a conditional GET returned.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Fetched {
    /// The server answered 304: what we hold is current.
    Unchanged,
    /// A fresh body, with the validator to send next time.
    Body {
        /// The dump, as text.
        text: String,
        /// The response's `ETag`, if it sent one.
        etag: Option<String>,
    },
}

/// A conditional GET.
pub trait Fetcher {
    /// Fetch `url`, sending `etag` as `If-None-Match` when present.
    ///
    /// # Errors
    /// [`RadioIdError::Http`] for any transport or status failure.
    fn get(&self, url: &str, etag: Option<&str>) -> Result<Fetched>;
}

/// The real client, over `ureq`.
pub struct UreqFetcher {
    agent: ureq::Agent,
    user_agent: String,
}

impl UreqFetcher {
    /// A client identifying itself as astar `version`.
    ///
    /// `RadioID`'s upstreams ask that a client be identifiable so a misbehaving
    /// one can be contacted rather than blocked.
    #[must_use]
    pub fn new(version: &str) -> Self {
        let config = ureq::Agent::config_builder()
            .timeout_global(Some(Duration::from_secs(120)))
            .build();
        Self {
            agent: ureq::Agent::new_with_config(config),
            user_agent: format!("astar/{version} (+https://github.com/rcludwick/astar)"),
        }
    }
}

impl Default for UreqFetcher {
    fn default() -> Self {
        Self::new(env!("CARGO_PKG_VERSION"))
    }
}

impl Fetcher for UreqFetcher {
    fn get(&self, url: &str, etag: Option<&str>) -> Result<Fetched> {
        let mut req = self.agent.get(url).header("User-Agent", &self.user_agent);
        if let Some(tag) = etag {
            req = req.header("If-None-Match", tag);
        }
        match req.call() {
            // `ureq` only turns a response into `Err` at status >= 400 (its
            // `http_status_as_error` default), so a 304 always arrives here
            // as `Ok`, never through `Error::StatusCode(304)` below. That arm
            // is kept as defensive coverage in case that ever changes
            // upstream, but the real check has to happen here; this crate's
            // own regression test (`a_304_maps_to_unchanged`) caught this the
            // first time it ran against a real server instead of
            // `StubFetcher`.
            Ok(resp) if resp.status() == 304 => Ok(Fetched::Unchanged),
            Ok(resp) => {
                let tag = resp
                    .headers()
                    .get("ETag")
                    .and_then(|v| v.to_str().ok())
                    .map(str::to_string);
                // Read through `into_with_config().limit(..)` rather than
                // `read_to_vec()`: see `MAX_BODY_BYTES`. A body over the
                // limit comes back as `Error::BodyExceedsLimit`, never as a
                // silently shortened prefix.
                let buf = resp
                    .into_body()
                    .into_with_config()
                    .limit(MAX_BODY_BYTES)
                    .read_to_vec()
                    .map_err(|e| match e {
                        ureq::Error::BodyExceedsLimit(_) => RadioIdError::Http(format!(
                            "response exceeds the {MAX_BODY_BYTES}-byte limit"
                        )),
                        e => RadioIdError::Http(e.to_string()),
                    })?;
                // Deliberately lossy: this is also where a non-UTF-8 byte in
                // a row is decided, under code we own, rather than depending
                // on whatever `ureq` would have done with it.
                let text = String::from_utf8_lossy(&buf).into_owned();
                Ok(Fetched::Body { text, etag: tag })
            }
            Err(ureq::Error::StatusCode(304)) => Ok(Fetched::Unchanged),
            Err(e) => Err(RadioIdError::Http(e.to_string())),
        }
    }
}

/// An in-process fetcher for tests. Records what it was asked for.
///
/// # URL matching
///
/// Stubs are registered and matched on the URL **path only**, with any query
/// string stripped. This means a stub registered for `/api/dmr/user/` will
/// match requests to `/api/dmr/user/?callsign=W2ZZZ`, `/api/dmr/user/?callsign=N0CALL`,
/// and any other query string on that path.
///
/// **Important:** Only one stub per path per instance. If you register two
/// stubs for the same path with different queries, the second will never be
/// reached — the first will always match because query strings are ignored.
/// To test multiple query responses on the same path, create separate
/// `StubFetcher` instances.
#[derive(Default)]
pub struct StubFetcher {
    responses: std::sync::Mutex<HashMap<String, Fetched>>,
    failures: std::sync::Mutex<Vec<String>>,
    seen: std::sync::Mutex<Vec<(String, Option<String>)>>,
}

impl StubFetcher {
    /// Answer requests whose URL, with any query string stripped, ends with
    /// `path` using `response`.
    ///
    /// Matching is on the path only; query strings are ignored. See
    /// [`StubFetcher`] for details about path-based matching and the one-stub-per-path
    /// constraint.
    pub fn set(&mut self, path: &str, response: Fetched) {
        self.responses
            .lock()
            .unwrap()
            .insert(path.to_string(), response);
        self.failures.lock().unwrap().retain(|f| f != path);
    }

    /// Make requests whose URL, with any query string stripped, ends with
    /// `path` fail.
    ///
    /// Matching is on the path only; query strings are ignored. See
    /// [`StubFetcher`] for details about path-based matching.
    pub fn fail(&mut self, path: &str) {
        self.failures.lock().unwrap().push(path.to_string());
    }

    /// How many requests have been made.
    #[must_use]
    pub fn calls(&self) -> usize {
        self.seen.lock().unwrap().len()
    }

    /// The `If-None-Match` most recently sent for `path`.
    #[must_use]
    pub fn last_etag(&self, path: &str) -> Option<String> {
        self.seen
            .lock()
            .unwrap()
            .iter()
            .rev()
            .find(|(url, _)| url.ends_with(path))
            .and_then(|(_, tag)| tag.clone())
    }
}

impl Fetcher for StubFetcher {
    fn get(&self, url: &str, etag: Option<&str>) -> Result<Fetched> {
        self.seen
            .lock()
            .unwrap()
            .push((url.to_string(), etag.map(str::to_string)));
        // Match on the path, not the full URL: a request with a query string
        // (the single-record API) is still found by the path it was
        // registered under.
        let path = url.split('?').next().unwrap_or(url);
        if self
            .failures
            .lock()
            .unwrap()
            .iter()
            .any(|p| path.ends_with(p.as_str()))
        {
            return Err(RadioIdError::Http("stubbed failure".into()));
        }
        self.responses
            .lock()
            .unwrap()
            .iter()
            .find(|(p, _)| path.ends_with(p.as_str()))
            .map(|(_, r)| r.clone())
            .ok_or_else(|| RadioIdError::Http(format!("no stub for {url}")))
    }
}

/// [`UreqFetcher`] is the only fetcher that runs in production, and it was
/// also the only one with zero test coverage — every other test in this
/// crate injects [`StubFetcher`]. That is exactly how Critical 1 (`ureq`'s
/// hidden 10 MiB body cap) survived eight task reviews. These run a real HTTP
/// server bound to `127.0.0.1` only; per the repo's on-air safety rules no
/// test may reach any other host, and none of these ever contact
/// `radioid.net`.
#[cfg(test)]
mod tests {
    use super::*;
    use astar_http::Response;
    use astar_http::testing::serve;

    #[test]
    fn a_body_larger_than_ureqs_hidden_10_mib_cap_is_read_in_full() {
        // The regression test for Critical 1. `ureq` 3's `Body::read_to_vec()`
        // and `read_to_string()` stop at a default 10 MiB and return
        // `Error::BodyExceedsLimit` above it -- they do not truncate (ureq 2's
        // `into_string()` had the same cap). The real DMR dump is 16.2 MiB,
        // so reading through the default limit makes every real sync fail
        // permanently. Against such an implementation this test fails with
        // "body exceeds limit"; against `get` (which lifts the limit to an
        // explicit 64 MiB through `into_with_config().limit(..)`) it must
        // succeed and return every byte.
        const SIZE: usize = 11 * 1024 * 1024; // > ureq's default 10 MiB body limit
        let body: String = "x".repeat(SIZE);

        let stub = serve(move |_| Response::text(200, body.clone()));

        let f = UreqFetcher::new("test");
        let fetched = f
            .get(&format!("{}/big", stub.url()), None)
            .expect("a body past ureq's hidden 10 MiB cap must still be read");
        match fetched {
            Fetched::Body { text, .. } => {
                assert_eq!(text.len(), SIZE, "the full body must survive, not a prefix");
            }
            Fetched::Unchanged => panic!("expected a body, got Unchanged"),
        }
        assert_eq!(stub.requests().len(), 1);
    }

    #[test]
    fn a_304_maps_to_unchanged() {
        let stub = serve(|_| Response::new(304));

        let f = UreqFetcher::new("test");
        let fetched = f
            .get(&format!("{}/dump", stub.url()), Some("\"etag\""))
            .unwrap();
        assert_eq!(fetched, Fetched::Unchanged);
    }

    #[test]
    fn a_500_is_reported_as_an_http_error() {
        let stub = serve(|_| Response::text(500, "boom"));

        let f = UreqFetcher::new("test");
        let err = f.get(&format!("{}/dump", stub.url()), None).unwrap_err();
        assert!(matches!(err, RadioIdError::Http(_)), "got {err:?}");
    }

    #[test]
    fn the_stored_etag_is_sent_as_if_none_match() {
        let stub = serve(|_| Response::text(200, "ok"));

        let f = UreqFetcher::new("test");
        f.get(&format!("{}/dump", stub.url()), Some("\"abc123\""))
            .unwrap();
        let seen = stub.requests();
        assert_eq!(seen.len(), 1);
        assert_eq!(
            seen[0].header("If-None-Match"),
            Some("\"abc123\""),
            "the stored ETag must round-trip as If-None-Match"
        );
    }
}
