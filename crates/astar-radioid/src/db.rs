// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Reading the database.
//!
//! Nothing is held in memory. Measured against the real dumps, a lookup by id
//! costs 3.9 us and the process sits at 22.5 MB resident, against 60–80 MB for
//! the same 329,102 rows in a Rust map. The database *is* the index.

use std::path::{Path, PathBuf};

use rusqlite::Connection;
use serde_rusqlite::from_row;

use crate::error::Result;
use crate::model::{IdSource, Operator};
use crate::queries;
use crate::schema;

/// Counts and freshness, for the Settings line.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct DbStats {
    /// Rows from `user.csv`.
    pub dmr: usize,
    /// Rows from `nxdn.csv`.
    pub nxdn: usize,
    /// Unix seconds of the most recent successful ingest, if any.
    pub synced_at: Option<u64>,
}

/// An open, read-mostly handle to the operator database.
pub struct RadioIdDb {
    conn: Connection,
    path: PathBuf,
}

impl RadioIdDb {
    /// Open (creating and migrating if needed) the database at `path`.
    ///
    /// A path that does not exist yet is not an error: it produces an empty
    /// database whose every lookup misses, which is exactly how astar behaves
    /// before the first sync.
    pub fn open(path: &Path) -> Result<Self> {
        match schema::open(path) {
            Ok(conn) => Ok(Self {
                conn,
                path: path.to_path_buf(),
            }),
            // A file that will not open because it is genuinely corrupt is
            // not a version mismatch -- every version case is handled inside
            // `schema::migrate` without losing the file. This is a cache, so
            // the repair is to throw it away; the next sync refills it. Retry
            // exactly once, so a genuinely unwritable directory reports its
            // real error instead of looping.
            Err(crate::error::RadioIdError::Corrupt(_)) => {
                for suffix in ["", "-wal", "-shm"] {
                    let _ = std::fs::remove_file(format!("{}{suffix}", path.display()));
                }
                Ok(Self {
                    conn: schema::open(path)?,
                    path: path.to_path_buf(),
                })
            }
            // Anything else -- a transient lock, a permissions error, disk
            // full -- is not corruption. Deleting a live 17.9 MB database
            // over one of those would cost the operator a re-download for no
            // reason, so return the real error instead.
            Err(e) => Err(e),
        }
    }

    /// Where this database lives, for the sync driver.
    #[must_use]
    pub fn path(&self) -> &Path {
        &self.path
    }

    /// One operator by registry and number.
    pub fn by_id(&self, source: IdSource, id: u32) -> Result<Option<Operator>> {
        let mut stmt = self.conn.prepare_cached(queries::BY_ID)?;
        let mut rows = stmt.query(rusqlite::params![source.as_i64(), id])?;
        match rows.next()? {
            Some(row) => Ok(Some(from_row::<Operator>(row).map_err(|e| map_serde(&e))?)),
            None => Ok(None),
        }
    }

    /// Every ID registered to `callsign`, in either registry.
    ///
    /// Returns a set because the registry is one-to-many: a single callsign
    /// can hold 14 IDs across the two dumps. A caller that wants "the" ID has
    /// to choose.
    pub fn by_callsign(&self, callsign: &str) -> Result<Vec<Operator>> {
        let mut stmt = self.conn.prepare_cached(queries::BY_CALLSIGN)?;
        let mut rows = stmt.query([callsign.trim()])?;
        collect(&mut rows)
    }

    /// Substring search over callsign, name, city and state.
    pub fn search(&self, query: &str, limit: usize) -> Result<Vec<Operator>> {
        let needle = escape_like(query.trim());
        if needle.is_empty() {
            return Ok(Vec::new());
        }
        let mut stmt = self.conn.prepare_cached(queries::SEARCH)?;
        let mut rows = stmt.query(rusqlite::params![
            format!("{needle}%"),
            format!("%{needle}%"),
            i64::try_from(limit).unwrap_or(i64::MAX),
        ])?;
        collect(&mut rows)
    }

    /// Row counts and the last successful sync time.
    pub fn stats(&self) -> Result<DbStats> {
        let count = |s: IdSource| -> Result<usize> {
            let n: i64 = self
                .conn
                .query_row(queries::COUNT_BY_SOURCE, [s.as_i64()], |r| r.get(0))?;
            Ok(usize::try_from(n).unwrap_or(0))
        };
        let mut synced_at = None;
        for s in IdSource::ALL {
            let key = format!("synced_at:{}", s.api_segment());
            let got: Option<String> = self
                .conn
                .query_row(queries::META_GET, [key], |r| r.get(0))
                .ok();
            if let Some(v) = got.and_then(|v| v.parse::<u64>().ok()) {
                synced_at = Some(synced_at.map_or(v, |cur: u64| cur.max(v)));
            }
        }
        Ok(DbStats {
            dmr: count(IdSource::Dmr)?,
            nxdn: count(IdSource::Nxdn)?,
            synced_at,
        })
    }
}

/// Counts and freshness of the database at `path`, without creating it.
///
/// A file that does not exist reads as [`DbStats::default`] and stays absent:
/// [`RadioIdDb::open`] would create it, and the Settings line must not leave a
/// database behind just by being drawn.
///
/// # Errors
/// [`crate::RadioIdError`] when an existing file cannot be opened or read.
pub fn stats_at(path: &Path) -> Result<DbStats> {
    match path.try_exists() {
        Ok(false) => return Ok(DbStats::default()),
        Ok(true) => {}
        Err(e) => return Err(crate::error::RadioIdError::Io(e.to_string())),
    }
    RadioIdDb::open(path)?.stats()
}

/// Delete the database at `path` and its `-wal`, `-shm` and `-journal`
/// siblings. A file that is already gone counts as removed.
///
/// # Errors
/// [`crate::RadioIdError::Io`] for any failure other than `NotFound`.
pub fn remove_database(path: &Path) -> Result<()> {
    let base = path.as_os_str().to_os_string();
    for suffix in ["", "-wal", "-shm", "-journal"] {
        let mut name = base.clone();
        name.push(suffix);
        match std::fs::remove_file(PathBuf::from(name)) {
            Ok(()) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(crate::error::RadioIdError::Io(e.to_string())),
        }
    }
    Ok(())
}

fn collect(rows: &mut rusqlite::Rows<'_>) -> Result<Vec<Operator>> {
    let mut out = Vec::new();
    while let Some(row) = rows.next()? {
        out.push(from_row::<Operator>(row).map_err(|e| map_serde(&e))?);
    }
    Ok(out)
}

fn map_serde(e: &serde_rusqlite::Error) -> crate::error::RadioIdError {
    crate::error::RadioIdError::Db(e.to_string())
}

/// Neutralise `LIKE`'s wildcards so a typed `%` matches a literal `%`.
///
/// Without this, one `%` in the search box scans the entire database and
/// returns everything.
fn escape_like(s: &str) -> String {
    s.replace('\\', "\\\\")
        .replace('%', "\\%")
        .replace('_', "\\_")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ingest::ingest;

    fn seeded(name: &str) -> (std::path::PathBuf, RadioIdDb) {
        let mut p = std::env::temp_dir();
        p.push(format!("astar-db-{name}-{}.sqlite3", std::process::id()));
        for s in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{}{s}", p.display()));
        }
        let head = "RADIO_ID,CALLSIGN,FIRST_NAME,LAST_NAME,CITY,STATE,COUNTRY\n";
        let dmr = format!(
            "{head}\
             3100001,N0CALL,Ada,Byron,Devon,England,United Kingdom\n\
             3100002,N0CALL,Ada,Byron,Devon,England,United Kingdom\n\
             3100003,W2ZZZ,Grace,,Baltimore,Maryland,United States\n"
        );
        let nxdn = format!("{head}5,N0CALL,Ada,Byron,Devon,England,United Kingdom\n");
        ingest(&p, IdSource::Dmr, &dmr, None, 1_000).unwrap();
        ingest(&p, IdSource::Nxdn, &nxdn, None, 1_000).unwrap();
        let db = RadioIdDb::open(&p).unwrap();
        (p, db)
    }

    fn fresh_dir(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("astar-db-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn stats_at_a_missing_file_is_empty_and_creates_nothing() {
        let p = fresh_dir("statsat").join("radioid.sqlite3");
        assert_eq!(stats_at(&p).unwrap(), DbStats::default());
        assert!(!p.exists());
    }

    #[test]
    fn remove_database_deletes_the_file_and_its_siblings() {
        let p = fresh_dir("remove").join("radioid.sqlite3");
        drop(RadioIdDb::open(&p).unwrap());
        let sibs: Vec<PathBuf> = ["-wal", "-shm", "-journal"]
            .iter()
            .map(|s| PathBuf::from(format!("{}{s}", p.display())))
            .collect();
        for s in &sibs {
            std::fs::write(s, b"x").unwrap();
        }
        assert!(p.exists());
        remove_database(&p).unwrap();
        assert!(!p.exists());
        assert!(sibs.iter().all(|s| !s.exists()));
        remove_database(&p).unwrap();
    }

    #[test]
    fn by_id_finds_the_operator() {
        let (_p, db) = seeded("byid");
        let op = db.by_id(IdSource::Dmr, 3_100_003).unwrap().unwrap();
        assert_eq!(op.callsign, "W2ZZZ");
        assert_eq!(
            op.display_name(),
            "Grace",
            "a blank surname must not leave a trailing space"
        );
    }

    #[test]
    fn by_id_is_scoped_to_its_registry() {
        let (_p, db) = seeded("scoped");
        // NXDN id 5 exists; DMR id 5 does not. The number alone is not an address.
        assert!(db.by_id(IdSource::Nxdn, 5).unwrap().is_some());
        assert!(db.by_id(IdSource::Dmr, 5).unwrap().is_none());
    }

    #[test]
    fn by_callsign_returns_every_id_across_both_registries() {
        let (_p, db) = seeded("multi");
        let ops = db.by_callsign("N0CALL").unwrap();
        assert_eq!(ops.len(), 3, "two DMR ids and one NXDN id");
        assert!(ops.iter().any(|o| o.source == IdSource::Nxdn));
    }

    #[test]
    fn callsign_lookup_ignores_case() {
        let (_p, db) = seeded("case");
        assert_eq!(db.by_callsign("n0call").unwrap().len(), 3);
        assert_eq!(db.by_callsign("N0Call").unwrap().len(), 3);
    }

    #[test]
    fn a_miss_is_none_not_an_error() {
        let (_p, db) = seeded("miss");
        assert!(db.by_id(IdSource::Dmr, 9_999_999).unwrap().is_none());
        assert_eq!(db.by_callsign("ZZ9ZZZ").unwrap(), [] as [Operator; 0]);
    }

    #[test]
    fn search_matches_callsign_prefix_and_free_text() {
        let (_p, db) = seeded("search");
        assert!(!db.search("W2Z", 20).unwrap().is_empty(), "callsign prefix");
        assert!(
            !db.search("Baltimore", 20).unwrap().is_empty(),
            "city substring"
        );
        assert!(
            !db.search("Byron", 20).unwrap().is_empty(),
            "surname substring"
        );
    }

    #[test]
    fn search_honours_its_limit() {
        let (_p, db) = seeded("limit");
        assert_eq!(db.search("N0CALL", 2).unwrap().len(), 2);
    }

    #[test]
    fn search_treats_percent_as_text_not_a_wildcard() {
        // Otherwise typing "%" in the UI scans and returns the whole database.
        let (_p, db) = seeded("wild");
        assert_eq!(db.search("%", 20).unwrap(), [] as [Operator; 0]);
    }

    #[test]
    fn stats_counts_each_registry() {
        let (_p, db) = seeded("stats");
        let s = db.stats().unwrap();
        assert_eq!(s.dmr, 3);
        assert_eq!(s.nxdn, 1);
        assert!(s.synced_at.is_some(), "ingest records when it ran");
    }

    #[test]
    fn a_corrupt_file_is_discarded_and_recreated_rather_than_failing_forever() {
        // Spec 9: a database that will not open is deleted and re-synced. It is
        // a cache -- rebuilding costs one download, and refusing to start
        // because of it would strand the operator with no way out.
        let mut p = std::env::temp_dir();
        p.push(format!("astar-db-corrupt-{}.sqlite3", std::process::id()));
        std::fs::write(&p, b"this is emphatically not a sqlite file").unwrap();
        let db = RadioIdDb::open(&p).expect("a corrupt cache must not be fatal");
        assert_eq!(db.stats().unwrap().dmr, 0);
        assert_eq!(db.by_callsign("N0CALL").unwrap(), [] as [Operator; 0]);
    }

    #[test]
    fn opening_a_database_that_was_never_synced_answers_none_rather_than_failing() {
        let mut p = std::env::temp_dir();
        p.push(format!("astar-db-empty-{}.sqlite3", std::process::id()));
        for s in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{}{s}", p.display()));
        }
        let db = RadioIdDb::open(&p).unwrap();
        assert_eq!(db.by_callsign("N0CALL").unwrap(), [] as [Operator; 0]);
        assert_eq!(db.stats().unwrap().dmr, 0);
    }
}
