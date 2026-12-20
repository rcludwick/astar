// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! One row, on demand.
//!
//! ```text
//! GET /api/dmr/user/?callsign=W2ZZZ
//! GET /api/nxdn/user/?callsign=W2ZZZ
//! ```
//!
//! # What this is for
//!
//! Exactly two situations: an operator looking up their own ID while the
//! database is stale or absent, and a callsign heard on the air that the last
//! dump does not contain. It is the reason the 24-hour bulk floor never has to
//! bend for the urgent case.
//!
//! # Results are never written to the database
//!
//! A row that arrived out of band would vanish at the next rebuild, and its
//! absence would look like data loss. Cache it (with a TTL) and leave the file
//! alone.
//!
//! # Never queried on a hit, never without a cache miss first
//!
//! The response carries more than astar uses — `account_validation_status`,
//! `lastheard`, `lastmaster`, `lasttg`. Only the fields matching [`Operator`]
//! are read; the live-state fields are deliberately ignored, because a weekly
//! cache gets exactly those wrong.

use serde::Deserialize;

use crate::error::{RadioIdError, Result};
use crate::fetch::{Fetched, Fetcher};
use crate::model::{IdSource, Operator};

#[derive(Deserialize)]
struct ApiEnvelope {
    results: Vec<ApiRow>,
}

#[derive(Deserialize)]
struct ApiRow {
    radio_id: u32,
    callsign: String,
    #[serde(default)]
    fname: String,
    #[serde(default)]
    surname: String,
    #[serde(default)]
    city: String,
    #[serde(default)]
    state: String,
    #[serde(default)]
    country: String,
}

/// Look one callsign up at the registry.
pub fn lookup_callsign(
    fetcher: &dyn Fetcher,
    base_url: &str,
    source: IdSource,
    callsign: &str,
) -> Result<Vec<Operator>> {
    let url = format!(
        "{}/api/{}/user/?callsign={}",
        base_url.trim_end_matches('/'),
        source.api_segment(),
        encode(callsign.trim())
    );
    let text = match fetcher.get(&url, None)? {
        Fetched::Body { text, .. } => text,
        // A conditional GET is never sent here, so this cannot happen; treat
        // it as "nothing to report" rather than panicking on it.
        Fetched::Unchanged => return Ok(Vec::new()),
    };

    let env: ApiEnvelope = serde_json::from_str(&text)
        .map_err(|e| RadioIdError::Http(format!("bad API body: {e}")))?;

    Ok(env
        .results
        .into_iter()
        .map(|r| Operator {
            source,
            radio_id: r.radio_id,
            callsign: r.callsign,
            first: r.fname,
            last: r.surname,
            city: r.city,
            state: r.state,
            country: r.country,
        })
        .collect())
}

/// Percent-encode everything that is not unreserved.
///
/// Hand-written to avoid a dependency for one query parameter.
fn encode(s: &str) -> String {
    use std::fmt::Write as _;

    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char);
            }
            _ => {
                let _ = write!(out, "%{b:02X}");
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fetch::{Fetched, StubFetcher};

    const ONE: &str = r#"{"count":1,"results":[{"callsign":"W2ZZZ","city":"Baltimore",
      "country":"United States","fname":"Grace","id":3100010,"radio_id":3100010,
      "state":"Maryland","surname":""}]}"#;

    #[test]
    fn a_single_result_becomes_an_operator() {
        let mut f = StubFetcher::default();
        f.set(
            "/api/dmr/user/",
            Fetched::Body {
                text: ONE.into(),
                etag: None,
            },
        );
        let ops = lookup_callsign(&f, "https://example.test", IdSource::Dmr, "W2ZZZ").unwrap();
        assert_eq!(ops.len(), 1);
        assert_eq!(ops[0].radio_id, 3_100_010);
        assert_eq!(ops[0].callsign, "W2ZZZ");
        assert_eq!(ops[0].first, "Grace");
        assert_eq!(ops[0].city, "Baltimore");
        assert_eq!(ops[0].source, IdSource::Dmr);
    }

    #[test]
    fn an_empty_result_set_is_not_an_error() {
        let mut f = StubFetcher::default();
        f.set(
            "/api/dmr/user/",
            Fetched::Body {
                text: r#"{"count":0,"results":[]}"#.into(),
                etag: None,
            },
        );
        assert_eq!(
            lookup_callsign(&f, "https://example.test", IdSource::Dmr, "ZZ9ZZZ").unwrap(),
            [] as [Operator; 0]
        );
    }

    #[test]
    fn several_results_all_come_back() {
        // A single callsign can hold many NXDN ids in the live data.
        let body = r#"{"count":2,"results":[
          {"callsign":"W2ZZZ","city":"X","country":"Y","fname":"H","id":2,"radio_id":2,"state":"S","surname":""},
          {"callsign":"W2ZZZ","city":"X","country":"Y","fname":"H","id":4,"radio_id":4,"state":"S","surname":""}]}"#;
        let mut f = StubFetcher::default();
        f.set(
            "/api/nxdn/user/",
            Fetched::Body {
                text: body.into(),
                etag: None,
            },
        );
        let ops = lookup_callsign(&f, "https://example.test", IdSource::Nxdn, "W2ZZZ").unwrap();
        assert_eq!(ops.len(), 2);
        assert!(ops.iter().all(|o| o.source == IdSource::Nxdn));
    }

    #[test]
    fn a_malformed_body_is_an_error_not_a_panic() {
        let mut f = StubFetcher::default();
        f.set(
            "/api/dmr/user/",
            Fetched::Body {
                text: "<html>nope</html>".into(),
                etag: None,
            },
        );
        assert!(lookup_callsign(&f, "https://example.test", IdSource::Dmr, "W2ZZZ").is_err());
    }

    #[test]
    fn the_callsign_is_url_encoded() {
        // Nothing personal ever reaches a query string except the callsign the
        // caller asked for, and it is escaped.
        assert_eq!(encode("W2ZZZ"), "W2ZZZ");
        assert_eq!(encode("A B&C=D"), "A%20B%26C%3DD");

        // Query string escapes: ensure these special characters cannot break
        // out of the query parameter context.
        assert_eq!(encode("#"), "%23"); // fragment start
        assert_eq!(encode("/"), "%2F"); // path traversal
        assert_eq!(encode("?"), "%3F"); // query start
        assert_eq!(encode("&"), "%26"); // query parameter separator
        assert_eq!(encode("="), "%3D"); // query parameter value separator
        assert_eq!(encode("%"), "%25"); // percent itself (double-encoding guard)

        // Multi-byte UTF-8: encode per byte, not per char. U+00E9 (é)
        // encodes in UTF-8 as bytes [0xC3, 0xA9], becoming %C3%A9.
        assert_eq!(encode("é"), "%C3%A9");
    }
}
