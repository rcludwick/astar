// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Failures this crate can report.

use std::fmt;

/// Everything that can go wrong fetching, ingesting or querying the database.
#[derive(Debug)]
pub enum RadioIdError {
    /// The `SQLite` file could not be opened, migrated or queried, for a
    /// reason that is not itself proof the file is corrupt (a transient
    /// lock, a permissions error, disk full, ...).
    Db(String),
    /// The `SQLite` file is genuinely corrupt or is not a database at all —
    /// `SQLITE_NOTADB` or `SQLITE_CORRUPT`. This is the one case where
    /// [`crate::db::RadioIdDb::open`] deletes and recreates the file: it is a
    /// cache, so the repair costs one re-download, but nothing else earns
    /// that — a transient lock is not corruption, and deleting a live 17.9 MB
    /// database over one would cost the operator a re-download for no
    /// reason.
    Corrupt(String),
    /// The dump could not be fetched.
    Http(String),
    /// The dump was fetched but too much of it was unusable to trust.
    Malformed { accepted: usize, skipped: usize },
    /// A filesystem operation failed.
    Io(String),
}

impl fmt::Display for RadioIdError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Db(m) => write!(f, "radioid database error: {m}"),
            Self::Corrupt(m) => write!(f, "radioid database corrupt: {m}"),
            Self::Http(m) => write!(f, "radioid fetch failed: {m}"),
            Self::Malformed { accepted, skipped } => write!(
                f,
                "radioid dump rejected: {skipped} of {} rows unusable",
                accepted + skipped
            ),
            Self::Io(m) => write!(f, "radioid file error: {m}"),
        }
    }
}

impl std::error::Error for RadioIdError {}

impl From<rusqlite::Error> for RadioIdError {
    fn from(e: rusqlite::Error) -> Self {
        if is_corrupt(&e) {
            Self::Corrupt(e.to_string())
        } else {
            Self::Db(e.to_string())
        }
    }
}

/// Whether `e` is `SQLITE_NOTADB` or `SQLITE_CORRUPT` — the two codes that
/// mean the file itself is bad, as opposed to a transient failure to use it.
fn is_corrupt(e: &rusqlite::Error) -> bool {
    matches!(
        e,
        rusqlite::Error::SqliteFailure(
            rusqlite::ffi::Error {
                code: rusqlite::ErrorCode::NotADatabase | rusqlite::ErrorCode::DatabaseCorrupt,
                ..
            },
            _,
        )
    )
}

impl From<std::io::Error> for RadioIdError {
    fn from(e: std::io::Error) -> Self {
        Self::Io(e.to_string())
    }
}

/// This crate's result alias.
pub type Result<T> = std::result::Result<T, RadioIdError>;
