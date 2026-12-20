// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! The schema, its version, and the rule that keeps upgrades cheap.
//!
//! # A new build never wipes an existing database
//!
//! Re-downloading 17.9 MB because astar added a column is the operator's
//! bandwidth and `RadioID`'s. `PRAGMA user_version` carries the schema version —
//! an integer in the file header, readable before a single table is opened,
//! which is why it holds this rather than a row in `meta`.
//!
//! # Migrations are additive only
//!
//! A migration may `ALTER TABLE ... ADD COLUMN`, `CREATE TABLE` or
//! `CREATE INDEX`. It may not drop, rename or retype anything. That one rule
//! makes both directions safe: forward, nothing can be lost; backward, an older
//! build meeting a newer file finds every column it knows still present and
//! unchanged, so a higher `user_version` is tolerated instead of fatal.
//!
//! This holds only because no statement in `queries` says `SELECT *`.

use std::path::Path;

use rusqlite::Connection;

use crate::error::{RadioIdError, Result};

/// The schema version this build writes and understands.
pub const CURRENT_VERSION: i32 = 1;

/// One step from the previous version to `to`.
#[derive(Clone, Copy, Debug)]
pub struct Migration {
    /// The `user_version` this step produces.
    pub to: i32,
    /// Additive DDL only. See the module docs.
    pub sql: &'static str,
}

/// Version 1: one table for both registries, because the DMR and NXDN dumps
/// carry byte-identical columns.
pub const SCHEMA_V1: &str = "
CREATE TABLE IF NOT EXISTS operator (
  source   INTEGER NOT NULL,
  radio_id INTEGER NOT NULL,
  callsign TEXT NOT NULL COLLATE NOCASE,
  first TEXT, last TEXT, city TEXT, state TEXT, country TEXT,
  PRIMARY KEY (source, radio_id)
) WITHOUT ROWID;

CREATE INDEX IF NOT EXISTS operator_callsign ON operator(callsign, source);

CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);
";

/// The migrations this build ships.
pub const MIGRATIONS: &[Migration] = &[Migration {
    to: CURRENT_VERSION,
    sql: SCHEMA_V1,
}];

/// Open the database at `path`, creating or migrating it as needed.
///
/// Migrations are applied in ascending `to` order regardless of the order
/// they appear in `migrations` — the caller does not have to get that right.
pub fn open(path: &Path) -> Result<Connection> {
    open_with(path, MIGRATIONS)
}

/// [`open`], with the migration list injected so tests can exercise a second
/// version without this crate having to ship one.
pub fn open_with(path: &Path, migrations: &[Migration]) -> Result<Connection> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let conn = Connection::open(path)?;

    // WAL lets a lookup during a sync return the previous contents rather than
    // block on the writer.
    let mode: String = conn.query_row("PRAGMA journal_mode = WAL", [], |r| r.get(0))?;
    if !mode.eq_ignore_ascii_case("wal") {
        return Err(RadioIdError::Db(format!(
            "could not enable WAL, got {mode}"
        )));
    }
    conn.execute_batch("PRAGMA foreign_keys = ON;")?;

    migrate(&conn, migrations)?;
    Ok(conn)
}

fn migrate(conn: &Connection, migrations: &[Migration]) -> Result<()> {
    let have: i32 = conn.query_row("PRAGMA user_version", [], |r| r.get(0))?;
    let want = migrations.iter().map(|m| m.to).max().unwrap_or(0);

    // A file from a newer build. Additive-only migrations make its extra
    // columns invisible to us, so use it as it is and leave the stamp alone.
    if have >= want {
        return Ok(());
    }

    // Sorted by `to` rather than trusting slice order: `want` is already
    // derived from `max(to)`, so applying out of order would let a caller's
    // mis-ordered list violate that invariant silently.
    let mut ordered: Vec<&Migration> = migrations.iter().filter(|m| m.to > have).collect();
    ordered.sort_by_key(|m| m.to);

    conn.execute_batch("BEGIN IMMEDIATE;")?;
    let applied = (|| -> Result<()> {
        for m in ordered {
            conn.execute_batch(m.sql)?;
        }
        // PRAGMA will not take a bound parameter.
        conn.execute_batch(&format!("PRAGMA user_version = {want};"))?;
        Ok(())
    })();

    match applied {
        Ok(()) => {
            conn.execute_batch("COMMIT;")?;
            Ok(())
        }
        Err(e) => {
            // Ignore the rollback's own result: reporting it would replace the
            // migration error that actually explains what went wrong. Mirrors
            // `ingest.rs`'s rollback sites.
            let _ = conn.execute_batch("ROLLBACK;");
            Err(e)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rusqlite::Connection;

    fn tmp(name: &str) -> std::path::PathBuf {
        let mut p = std::env::temp_dir();
        p.push(format!(
            "astar-radioid-{name}-{}.sqlite3",
            std::process::id()
        ));
        let _ = std::fs::remove_file(&p);
        p
    }

    fn user_version(c: &Connection) -> i32 {
        c.query_row("PRAGMA user_version", [], |r| r.get(0))
            .unwrap()
    }

    #[test]
    fn a_fresh_database_is_stamped_with_the_current_version() {
        let p = tmp("fresh");
        let c = open(&p).unwrap();
        assert_eq!(user_version(&c), CURRENT_VERSION);
    }

    #[test]
    fn the_callsign_index_is_case_insensitive() {
        // Not cosmetic: SQLite's LIKE is case-insensitive by default and so
        // cannot use a BINARY-collated index. Measured at 11,068 us without
        // NOCASE and 52.7 us with it -- a 210x difference.
        let p = tmp("nocase");
        let c = open(&p).unwrap();
        c.execute(
            "INSERT INTO operator (source, radio_id, callsign, first, last, city, state, country)
             VALUES (0, 3100001, 'W2ZZZ', 'Grace', '', 'Baltimore', 'Maryland', 'United States')",
            [],
        )
        .unwrap();
        let n: i64 = c
            .query_row(
                "SELECT count(*) FROM operator WHERE callsign = 'w2zzz'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(n, 1, "a lowercase callsign must find an uppercase row");
    }

    #[test]
    fn prefix_search_uses_the_index_rather_than_scanning() {
        // This assertion is the whole point of COLLATE NOCASE. A regression
        // here is silent -- the query still returns the right rows, 210x
        // slower -- so the query PLAN is the only thing that can catch it.
        let p = tmp("plan");
        let c = open(&p).unwrap();
        let plan: String = c
            .query_row(
                "EXPLAIN QUERY PLAN SELECT radio_id FROM operator WHERE callsign LIKE 'W2F%'",
                [],
                |r| r.get(3),
            )
            .unwrap();
        // `operator` is `WITHOUT ROWID`, so every secondary index implicitly
        // carries the primary key (source, radio_id) as its lookup key. That
        // makes this particular query -- it selects only radio_id, which is
        // part of the primary key -- answerable from the index alone, so
        // SQLite reports "USING COVERING INDEX" rather than plain "USING
        // INDEX". Either wording is the property under test: the search
        // reached the index, not the table.
        assert!(
            plan.contains("INDEX operator_callsign"),
            "prefix search must use operator_callsign, got: {plan}"
        );
        assert!(
            !plan.contains("SCAN operator"),
            "must not be a table scan, got: {plan}"
        );
    }

    #[test]
    fn reopening_an_existing_database_preserves_its_rows() {
        let p = tmp("reopen");
        {
            let c = open(&p).unwrap();
            c.execute(
                "INSERT INTO operator (source, radio_id, callsign, first, last, city, state, country)
                 VALUES (0, 42, 'N0CALL', 'A', 'B', 'C', 'D', 'E')",
                [],
            )
            .unwrap();
        }
        let c = open(&p).unwrap();
        let n: i64 = c
            .query_row("SELECT count(*) FROM operator", [], |r| r.get(0))
            .unwrap();
        assert_eq!(n, 1, "opening an existing database must never wipe it");
    }

    #[test]
    fn an_older_database_is_migrated_forward_without_losing_rows() {
        let p = tmp("migrate");
        {
            let c = open(&p).unwrap();
            c.execute(
                "INSERT INTO operator (source, radio_id, callsign, first, last, city, state, country)
                 VALUES (0, 7, 'N0CALL', 'Keep', 'Me', 'Town', 'State', 'Country')",
                [],
            )
            .unwrap();
        }
        // A hypothetical version 2 that only adds a column -- the additive
        // rule the design fixes in place.
        let migrations = [
            Migration {
                to: 1,
                sql: SCHEMA_V1,
            },
            Migration {
                to: 2,
                sql: "ALTER TABLE operator ADD COLUMN grid TEXT;",
            },
        ];
        let c = open_with(&p, &migrations).unwrap();
        assert_eq!(user_version(&c), 2);
        let kept: String = c
            .query_row("SELECT first FROM operator WHERE radio_id = 7", [], |r| {
                r.get(0)
            })
            .unwrap();
        assert_eq!(
            kept, "Keep",
            "a migration must not cost the operator 17.9 MB"
        );
        let grid: Option<String> = c
            .query_row("SELECT grid FROM operator WHERE radio_id = 7", [], |r| {
                r.get(0)
            })
            .unwrap();
        assert!(grid.is_none(), "an added column starts NULL");
    }

    #[test]
    fn a_newer_database_opens_rather_than_being_destroyed() {
        // An operator who rolls back a release keeps their database. This is
        // only safe because migrations are additive and no query says SELECT *.
        let p = tmp("newer");
        {
            let migrations = [
                Migration {
                    to: 1,
                    sql: SCHEMA_V1,
                },
                Migration {
                    to: 2,
                    sql: "ALTER TABLE operator ADD COLUMN grid TEXT;",
                },
            ];
            let c = open_with(&p, &migrations).unwrap();
            c.execute(
                "INSERT INTO operator (source, radio_id, callsign, first, last, city, state, country)
                 VALUES (0, 9, 'N0CALL', 'Still', 'Here', 'C', 'D', 'E')",
                [],
            )
            .unwrap();
        }
        // Now open with the version-1 build.
        let c = open_with(
            &p,
            &[Migration {
                to: 1,
                sql: SCHEMA_V1,
            }],
        )
        .unwrap();
        assert_eq!(user_version(&c), 2, "the newer stamp is left alone");
        let n: i64 = c
            .query_row("SELECT count(*) FROM operator", [], |r| r.get(0))
            .unwrap();
        assert_eq!(n, 1, "an older build must not wipe a newer file");
    }

    #[test]
    fn a_failed_migration_leaves_the_rows_and_the_stamp_untouched() {
        // "A new build never wipes an existing database" (module docs) is
        // proven only for the success path elsewhere in this file. This is
        // the failure-path counterpart: a migration whose SQL cannot run must
        // not cost the operator their 17.9 MB database, so both the rows and
        // `user_version` must survive exactly as they were before the
        // attempt. Mirrors `ingest.rs`'s
        // `a_fault_inside_move_in_leaves_the_live_database_untouched`.
        let p = tmp("badmigration");
        {
            let c = open(&p).unwrap();
            c.execute(
                "INSERT INTO operator (source, radio_id, callsign, first, last, city, state, country)
                 VALUES (0, 7, 'N0CALL', 'Keep', 'Me', 'Town', 'State', 'Country')",
                [],
            )
            .unwrap();
        }

        let bad_migrations = [
            Migration {
                to: 1,
                sql: SCHEMA_V1,
            },
            Migration {
                to: 2,
                // Deliberately invalid: no such table.
                sql: "ALTER TABLE nonexistent_table ADD COLUMN grid TEXT;",
            },
        ];
        let err = open_with(&p, &bad_migrations).unwrap_err();
        assert!(
            matches!(err, RadioIdError::Db(_)),
            "the bad migration must surface as a database error, got: {err:?}"
        );

        // Reopen with the known-good version-1 migration list and check
        // nothing was lost.
        let c = open(&p).unwrap();
        assert_eq!(
            user_version(&c),
            1,
            "a failed migration must not bump the stamp"
        );
        let kept: String = c
            .query_row("SELECT first FROM operator WHERE radio_id = 7", [], |r| {
                r.get(0)
            })
            .unwrap();
        assert_eq!(
            kept, "Keep",
            "a failed migration must not cost the operator 17.9 MB"
        );
    }

    #[test]
    fn wal_is_enabled_so_a_lookup_during_a_sync_does_not_block() {
        let p = tmp("wal");
        let c = open(&p).unwrap();
        let mode: String = c
            .query_row("PRAGMA journal_mode", [], |r| r.get(0))
            .unwrap();
        assert_eq!(mode.to_lowercase(), "wal");
    }
}
