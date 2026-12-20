// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Turning a fetched dump into rows in the live database.
//!
//! # Why this is a transaction and not a file rename
//!
//! Swapping the file is the obvious design, and it is wrong on one of the three
//! platforms astar ships to: on Windows, replacing a file another handle has
//! open fails outright, where POSIX would have let the reader keep its unlinked
//! inode. So the fresh rows are built in a temporary database, that database is
//! `ATTACH`ed, and one transaction moves them across. In WAL mode a concurrent
//! lookup sees the previous contents right up to the `COMMIT`.
//!
//! # Why a partial ingest is worse here than for the reflector directory
//!
//! There, a bad payload failed at the JSON parse before it could overwrite
//! anything. A half-inserted table is perfectly valid `SQLite`: it is simply
//! missing people, silently, until the next sync. Nothing downstream could
//! tell. Hence [`MAX_SKIPPED_FRACTION`] and the all-or-nothing transaction.

use std::path::Path;

use crate::csv::for_each_row;
use crate::error::{RadioIdError, Result};
use crate::model::IdSource;
use crate::queries;
use crate::schema;

/// Reject a dump when more than this fraction of its rows are unusable.
///
/// One bad row is upstream noise. One row in a hundred is a changed format, a
/// truncated transfer, or an error page with a 200 on it.
pub const MAX_SKIPPED_FRACTION: f64 = 0.01;

/// What an ingest did.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct IngestReport {
    /// Rows written.
    pub accepted: usize,
    /// Rows the reader could not use.
    pub skipped: usize,
}

/// Replace `source`'s rows in the database at `live` with the contents of
/// `csv_text`, recording `etag` for the next conditional fetch and `now` as
/// the sync time.
///
/// `now` is a parameter rather than a call to the system clock because the
/// cadence in [`crate::sync`] is tested against an injected clock: if this
/// wrote wall-clock time while the caller reasoned in test seconds, every
/// cadence decision after the first sync would compare against a timestamp
/// from a different universe and refuse forever.
///
/// The other source's rows are untouched: the two dumps are fetched and
/// ingested independently, so a failure on one must not cost the other.
pub fn ingest(
    live: &Path,
    source: IdSource,
    csv_text: &str,
    etag: Option<&str>,
    now: u64,
) -> Result<IngestReport> {
    let fresh_path = live.with_extension("tmp");
    cleanup(&fresh_path);

    let report = build_fresh(&fresh_path, source, csv_text);
    let report = match report {
        Ok(r) => r,
        Err(e) => {
            cleanup(&fresh_path);
            return Err(e);
        }
    };

    let result = move_in(live, &fresh_path, source, etag, now);
    cleanup(&fresh_path);
    result.map(|()| report)
}

fn cleanup(fresh: &Path) {
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{suffix}", fresh.display()));
    }
}

fn build_fresh(fresh: &Path, source: IdSource, csv_text: &str) -> Result<IngestReport> {
    let conn = schema::open(fresh)?;
    conn.execute_batch("PRAGMA synchronous = OFF; BEGIN IMMEDIATE;")?;

    let stats = {
        let mut stmt = conn.prepare(queries::INSERT_OPERATOR)?;
        let mut failed: Option<rusqlite::Error> = None;
        let stats = for_each_row(csv_text, source, |op| {
            if failed.is_some() {
                return;
            }
            let r = stmt.execute(rusqlite::params![
                op.source.as_i64(),
                op.radio_id,
                op.callsign,
                op.first,
                op.last,
                op.city,
                op.state,
                op.country,
            ]);
            if let Err(e) = r {
                failed = Some(e);
            }
        });
        if let Some(e) = failed {
            // Ignore the rollback's own result: reporting it would replace the
            // insert failure that actually explains what went wrong.
            let _ = conn.execute_batch("ROLLBACK;");
            return Err(e.into());
        }
        stats
    };

    conn.execute_batch("COMMIT;")?;

    let total = stats.accepted + stats.skipped;
    #[allow(clippy::cast_precision_loss)]
    let bad = if total == 0 {
        0.0
    } else {
        stats.skipped as f64 / total as f64
    };
    if total == 0 || bad > MAX_SKIPPED_FRACTION {
        return Err(RadioIdError::Malformed {
            accepted: stats.accepted,
            skipped: stats.skipped,
        });
    }

    Ok(IngestReport {
        accepted: stats.accepted,
        skipped: stats.skipped,
    })
}

fn move_in(
    live: &Path,
    fresh: &Path,
    source: IdSource,
    etag: Option<&str>,
    now: u64,
) -> Result<()> {
    let conn = schema::open(live)?;
    conn.execute("ATTACH DATABASE ?1 AS fresh", [fresh.to_string_lossy()])?;

    let moved = (|| -> Result<()> {
        conn.execute_batch("BEGIN IMMEDIATE;")?;
        conn.execute(queries::DELETE_OPERATORS, [source.as_i64()])?;
        conn.execute(queries::MOVE_OPERATORS, [source.as_i64()])?;
        if let Some(tag) = etag {
            conn.execute(
                queries::META_SET,
                rusqlite::params![format!("etag:{}", source.api_segment()), tag],
            )?;
        }
        conn.execute(
            queries::META_SET,
            rusqlite::params![
                format!("synced_at:{}", source.api_segment()),
                now.to_string()
            ],
        )?;
        conn.execute_batch("COMMIT;")?;
        Ok(())
    })();

    if moved.is_err() {
        let _ = conn.execute_batch("ROLLBACK;");
    }
    let _ = conn.execute_batch("DETACH DATABASE fresh;");
    moved
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::schema::open;

    fn tmp(name: &str) -> std::path::PathBuf {
        let mut p = std::env::temp_dir();
        p.push(format!(
            "astar-ingest-{name}-{}.sqlite3",
            std::process::id()
        ));
        for suffix in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{}{suffix}", p.display()));
        }
        p
    }

    const HEADER: &str = "RADIO_ID,CALLSIGN,FIRST_NAME,LAST_NAME,CITY,STATE,COUNTRY\n";

    fn dump(rows: &[(u32, &str)]) -> String {
        use std::fmt::Write as _;

        let mut s = String::from(HEADER);
        for (id, call) in rows {
            let _ = writeln!(s, "{id},{call},First,Last,City,State,Country");
        }
        s
    }

    #[test]
    fn rows_land_in_the_live_database() {
        let p = tmp("land");
        let r = ingest(
            &p,
            IdSource::Dmr,
            &dump(&[(1, "N0CALL"), (2, "N1CALL")]),
            None,
            1_000,
        )
        .unwrap();
        assert_eq!(r.accepted, 2);
        let c = open(&p).unwrap();
        let n: i64 = c
            .query_row("SELECT count(*) FROM operator", [], |x| x.get(0))
            .unwrap();
        assert_eq!(n, 2);
    }

    #[test]
    fn a_second_ingest_replaces_that_source_wholesale() {
        let p = tmp("replace");
        ingest(
            &p,
            IdSource::Dmr,
            &dump(&[(1, "OLD"), (2, "GONE")]),
            None,
            1_000,
        )
        .unwrap();
        ingest(&p, IdSource::Dmr, &dump(&[(1, "NEW")]), None, 1_000).unwrap();
        let c = open(&p).unwrap();
        let n: i64 = c
            .query_row("SELECT count(*) FROM operator", [], |x| x.get(0))
            .unwrap();
        assert_eq!(n, 1, "a departed registration must not linger");
        let call: String = c
            .query_row(
                "SELECT callsign FROM operator WHERE radio_id = 1",
                [],
                |x| x.get(0),
            )
            .unwrap();
        assert_eq!(call, "NEW");
    }

    #[test]
    fn ingesting_one_source_leaves_the_other_alone() {
        let p = tmp("isolate");
        ingest(&p, IdSource::Nxdn, &dump(&[(5, "NX")]), None, 1_000).unwrap();
        ingest(&p, IdSource::Dmr, &dump(&[(6, "DM")]), None, 1_000).unwrap();
        ingest(&p, IdSource::Dmr, &dump(&[(7, "DM2")]), None, 1_000).unwrap();
        let c = open(&p).unwrap();
        let nxdn: i64 = c
            .query_row("SELECT count(*) FROM operator WHERE source = 1", [], |x| {
                x.get(0)
            })
            .unwrap();
        assert_eq!(nxdn, 1, "re-ingesting DMR must not touch NXDN");
    }

    #[test]
    fn a_dump_that_is_mostly_rubbish_is_rejected_and_the_old_data_survives() {
        let p = tmp("rubbish");
        ingest(
            &p,
            IdSource::Dmr,
            &dump(&[(1, "GOOD"), (2, "ALSOGOOD")]),
            None,
            1_000,
        )
        .unwrap();

        // An error page, a truncated transfer, a schema change upstream.
        let junk = format!("{HEADER}{}", "<html>not a csv</html>\n".repeat(50));
        let err = ingest(&p, IdSource::Dmr, &junk, None, 1_000).unwrap_err();
        assert!(matches!(err, RadioIdError::Malformed { .. }));

        let c = open(&p).unwrap();
        let n: i64 = c
            .query_row("SELECT count(*) FROM operator", [], |x| x.get(0))
            .unwrap();
        assert_eq!(n, 2, "a rejected dump must leave the previous one intact");
    }

    #[test]
    fn the_etag_is_recorded_so_the_cadence_survives_a_relaunch() {
        let p = tmp("etag");
        ingest(
            &p,
            IdSource::Dmr,
            &dump(&[(1, "N0CALL")]),
            Some("\"6a950abd-10293c2\""),
            1_000,
        )
        .unwrap();
        let c = open(&p).unwrap();
        let tag: String = c
            .query_row("SELECT value FROM meta WHERE key = 'etag:dmr'", [], |x| {
                x.get(0)
            })
            .unwrap();
        assert_eq!(tag, "\"6a950abd-10293c2\"");
    }

    #[test]
    fn a_fault_inside_move_in_leaves_the_live_database_untouched() {
        // No existing test forces a failure *inside* move_in's transaction:
        // every other test either succeeds end to end or fails during
        // build_fresh, before move_in is ever entered. This is the one that
        // proves the property the BEGIN IMMEDIATE / COMMIT design exists for
        // -- that a failure after the rows have moved but before COMMIT
        // leaves the live database exactly as it was.
        let p = tmp("rollback");
        ingest(
            &p,
            IdSource::Dmr,
            &dump(&[(1, "FIRST"), (2, "KEEPME")]),
            Some("\"first-etag\""),
            1_000,
        )
        .unwrap();

        // Inject a fault on the live database that fires on move_in's last
        // writes. META_SET (queries.rs) is `INSERT ... ON CONFLICT(key) DO
        // UPDATE`, and by both the SQLite docs and a direct check with the
        // sqlite3 CLI, a BEFORE INSERT trigger fires on that statement even
        // when it resolves through the DO UPDATE arm -- so this trigger
        // reliably aborts move_in's transaction after DELETE_OPERATORS and
        // MOVE_OPERATORS have already run, but before COMMIT.
        {
            let c = open(&p).unwrap();
            c.execute_batch(
                "CREATE TRIGGER fault BEFORE INSERT ON meta
                 BEGIN SELECT RAISE(ABORT, 'injected'); END;",
            )
            .unwrap();
        }

        let err = ingest(
            &p,
            IdSource::Dmr,
            &dump(&[(9, "INTRUDER")]),
            Some("\"second-etag\""),
            2_000,
        )
        .unwrap_err();
        assert!(
            matches!(err, RadioIdError::Db(_)),
            "the injected trigger must surface as a database error, got: {err:?}"
        );

        let c = open(&p).unwrap();
        let n: i64 = c
            .query_row("SELECT count(*) FROM operator", [], |x| x.get(0))
            .unwrap();
        assert_eq!(
            n, 2,
            "a rolled-back move_in must neither add the new rows nor drop the old ones"
        );
        let call: String = c
            .query_row(
                "SELECT callsign FROM operator WHERE radio_id = 1",
                [],
                |x| x.get(0),
            )
            .unwrap();
        assert_eq!(call, "FIRST", "the first dump's row must survive intact");
        let intruder: i64 = c
            .query_row(
                "SELECT count(*) FROM operator WHERE radio_id = 9",
                [],
                |x| x.get(0),
            )
            .unwrap();
        assert_eq!(intruder, 0, "the second dump's row must not have landed");

        let etag: String = c
            .query_row("SELECT value FROM meta WHERE key = 'etag:dmr'", [], |x| {
                x.get(0)
            })
            .unwrap();
        assert_eq!(
            etag, "\"first-etag\"",
            "meta must still reflect the first dump, not the failed second one"
        );
        let synced: String = c
            .query_row(
                "SELECT value FROM meta WHERE key = 'synced_at:dmr'",
                [],
                |x| x.get(0),
            )
            .unwrap();
        assert_eq!(synced, "1000");

        // The trigger, and only the trigger, made move_in fail; with it gone
        // the database must still be perfectly usable.
        c.execute_batch("DROP TRIGGER fault;").unwrap();
        drop(c);
        let r = ingest(
            &p,
            IdSource::Dmr,
            &dump(&[(9, "INTRUDER")]),
            Some("\"second-etag\""),
            2_000,
        )
        .unwrap();
        assert_eq!(r.accepted, 1);
        let c = open(&p).unwrap();
        let n: i64 = c
            .query_row("SELECT count(*) FROM operator", [], |x| x.get(0))
            .unwrap();
        assert_eq!(n, 1, "a normal ingest after the fault is removed must work");
    }

    #[test]
    fn no_temporary_file_is_left_behind() {
        let p = tmp("notemp");
        ingest(&p, IdSource::Dmr, &dump(&[(1, "N0CALL")]), None, 1_000).unwrap();
        let temp = p.with_extension("tmp");
        assert!(!temp.exists(), "the fresh database must be cleaned up");
    }
}
