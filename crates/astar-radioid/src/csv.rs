// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! A streaming reader for `RadioID`'s dumps.
//!
//! Both dumps carry the identical seven columns:
//!
//! ```text
//! RADIO_ID,CALLSIGN,FIRST_NAME,LAST_NAME,CITY,STATE,COUNTRY
//! ```
//!
//! # Why this is hand-written
//!
//! The whole grammar is RFC 4180 minus everything the dumps do not use, which
//! is about sixty lines — cheaper than a dependency, and the workspace counts
//! dependencies (see the `nnnoiseless` note in the root `Cargo.toml`).
//!
//! # Why it streams
//!
//! [`for_each_row`] hands each row to a closure instead of returning a `Vec`.
//! The DMR dump is 311,631 rows; materialising them all costs tens of megabytes
//! for no reason, when the only consumer feeds them straight into a prepared
//! `INSERT`.
//!
//! # A record is not a line
//!
//! A quoted field may contain a newline. Splitting the input on `'\n'` would
//! corrupt such a row *and every row after it*, so this walks characters and
//! tracks whether it is inside quotes.

use crate::model::{IdSource, Operator};

/// How a parse went. A bad row is not a bad file — the caller decides whether
/// `skipped` is too high to trust (see `ingest::MAX_SKIPPED_FRACTION`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct ParseStats {
    /// Rows that became an [`Operator`].
    pub accepted: usize,
    /// Rows rejected for a missing field count or an unparsable ID.
    pub skipped: usize,
}

const COLUMNS: usize = 7;

/// Call `f` once per usable row.
///
/// The header line is skipped unconditionally: `RadioID` has served these seven
/// columns in this order for years, and a positional read that is wrong would
/// be caught immediately by the `RADIO_ID` parse.
pub fn for_each_row<F: FnMut(Operator)>(input: &str, source: IdSource, mut f: F) -> ParseStats {
    let mut stats = ParseStats::default();
    let mut fields: Vec<String> = Vec::with_capacity(COLUMNS);
    let mut field = String::new();
    let mut quoted = false;
    let mut first_row = true;
    let mut chars = input.chars().peekable();

    let mut finish_row = |fields: &mut Vec<String>, stats: &mut ParseStats, f: &mut F| {
        if first_row {
            first_row = false;
            fields.clear();
            return;
        }
        match row_to_operator(fields, source) {
            Some(op) => {
                stats.accepted += 1;
                f(op);
            }
            None => stats.skipped += 1,
        }
        fields.clear();
    };

    while let Some(c) = chars.next() {
        match c {
            '"' if quoted && chars.peek() == Some(&'"') => {
                chars.next();
                field.push('"');
            }
            '"' => quoted = !quoted,
            ',' if !quoted => fields.push(std::mem::take(&mut field)),
            '\r' if !quoted => {}
            '\n' if !quoted => {
                fields.push(std::mem::take(&mut field));
                // A blank line is not a row.
                if fields.len() == 1 && fields[0].is_empty() {
                    fields.clear();
                } else {
                    finish_row(&mut fields, &mut stats, &mut f);
                }
            }
            _ => field.push(c),
        }
    }

    // A final row with no trailing newline.
    if !field.is_empty() || !fields.is_empty() {
        fields.push(std::mem::take(&mut field));
        if !(fields.len() == 1 && fields[0].is_empty()) {
            finish_row(&mut fields, &mut stats, &mut f);
        }
    }

    stats
}

fn row_to_operator(fields: &[String], source: IdSource) -> Option<Operator> {
    if fields.len() < COLUMNS {
        return None;
    }
    let radio_id: u32 = fields[0].trim().parse().ok()?;
    Some(Operator {
        source,
        radio_id,
        callsign: fields[1].trim().to_string(),
        first: fields[2].trim().to_string(),
        last: fields[3].trim().to_string(),
        city: fields[4].trim().to_string(),
        state: fields[5].trim().to_string(),
        country: fields[6].trim().to_string(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn collect(input: &str) -> (Vec<Operator>, ParseStats) {
        let mut rows = Vec::new();
        let stats = for_each_row(input, IdSource::Dmr, |op| rows.push(op));
        (rows, stats)
    }

    const HEADER: &str = "RADIO_ID,CALLSIGN,FIRST_NAME,LAST_NAME,CITY,STATE,COUNTRY\n";

    #[test]
    fn reads_a_plain_row() {
        let (rows, stats) = collect(&format!(
            "{HEADER}3100001,N0CALL,Ada,Byron,Devon,England,United Kingdom\n"
        ));
        assert_eq!(stats.accepted, 1);
        assert_eq!(stats.skipped, 0);
        assert_eq!(rows[0].radio_id, 3_100_001);
        assert_eq!(rows[0].callsign, "N0CALL");
        assert_eq!(rows[0].first, "Ada");
        assert_eq!(rows[0].country, "United Kingdom");
    }

    #[test]
    fn blank_surname_is_a_value_not_an_error() {
        // Extremely common upstream: LAST_NAME empty.
        let (rows, stats) = collect(&format!(
            "{HEADER}3100002,N0CALL,Grace,,Baltimore,Maryland,United States\n"
        ));
        assert_eq!(stats.accepted, 1);
        assert_eq!(rows[0].last, "");
    }

    #[test]
    fn quoted_field_may_contain_a_comma() {
        let (rows, _) = collect(&format!(
            "{HEADER}3100003,N0CALL,Alan,\"Turing, Jr\",London,,United Kingdom\n"
        ));
        assert_eq!(rows[0].last, "Turing, Jr");
        assert_eq!(rows[0].state, "");
    }

    #[test]
    fn doubled_quote_inside_a_quoted_field_is_one_quote() {
        let (rows, _) = collect(&format!(
            "{HEADER}3100004,N0CALL,\"Ann \"\"Annie\"\"\",Lee,Perth,,Australia\n"
        ));
        assert_eq!(rows[0].first, "Ann \"Annie\"");
    }

    #[test]
    fn quoted_field_may_contain_a_newline() {
        // A record is not a line. Splitting on '\n' would corrupt this row and
        // every row after it.
        let (rows, stats) = collect(&format!(
            "{HEADER}3100005,N0CALL,Bo,Peep,\"Nowhere\nMuch\",,Ireland\n3100006,N1CALL,Cy,,Cork,,Ireland\n"
        ));
        assert_eq!(stats.accepted, 2);
        assert_eq!(rows[0].city, "Nowhere\nMuch");
        assert_eq!(rows[1].radio_id, 3_100_006);
    }

    #[test]
    fn crlf_is_accepted() {
        let (rows, stats) = collect(
            "RADIO_ID,CALLSIGN,FIRST_NAME,LAST_NAME,CITY,STATE,COUNTRY\r\n3100007,N0CALL,Ida,,Chicago,Illinois,United States\r\n",
        );
        assert_eq!(stats.accepted, 1);
        assert_eq!(rows[0].country, "United States");
    }

    #[test]
    fn bad_rows_are_skipped_and_counted_not_fatal() {
        let input = format!(
            "{HEADER}\
             notanumber,N0CALL,A,B,C,D,E\n\
             3100008,N0CALL,Ok,Row,City,State,Country\n\
             3100009,N0CALL,too,few\n"
        );
        let (rows, stats) = collect(&input);
        assert_eq!(stats.accepted, 1, "only the well-formed row is kept");
        assert_eq!(stats.skipped, 2, "a bad row is not a bad file");
        assert_eq!(rows[0].radio_id, 3_100_008);
    }

    #[test]
    fn empty_input_and_header_only_yield_nothing() {
        assert_eq!(collect("").1.accepted, 0);
        assert_eq!(collect(HEADER).1.accepted, 0);
    }

    #[test]
    fn source_is_carried_onto_every_row() {
        let mut rows = Vec::new();
        for_each_row(
            &format!("{HEADER}7,N0CALL,X,,Y,,Z\n"),
            IdSource::Nxdn,
            |op| rows.push(op),
        );
        assert_eq!(rows[0].source, IdSource::Nxdn);
    }
}
