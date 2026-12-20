// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Every SQL string that reads or writes `operator` or `meta` rows.
//!
//! They live in one file so that a schema change has exactly one place to
//! visit. `schema.rs` still holds the DDL and `ingest.rs` still holds
//! transaction control — that SQL has no row-shape to keep in step, which is
//! the property this file exists to protect. Nothing that reads or writes an
//! `operator` or `meta` row may contain SQL outside this file.
//!
//! # No `SELECT *`, ever
//!
//! Every statement names its columns. A newer astar may have added a column
//! that this build knows nothing about (see `schema`'s additive-migration
//! rule), and `SELECT *` would turn that harmless extra column into a decoding
//! error — defeating the one property that makes rolling a release back safe.

/// One operator by registry and number.
pub const BY_ID: &str = "SELECT source, radio_id, callsign, first, last, city, state, country
                           FROM operator WHERE source = ?1 AND radio_id = ?2";

/// Every ID registered to a callsign, in either registry.
///
/// Returns a set, never a value: a single callsign can hold 14 IDs across the
/// two dumps.
pub const BY_CALLSIGN: &str = "SELECT source, radio_id, callsign, first, last, city, state, country
                                 FROM operator WHERE callsign = ?1
                                ORDER BY source, radio_id";

/// Substring search across the human-readable columns.
///
/// A full scan of all 329k rows measures 17 ms, which is imperceptible for
/// interactive search — which is why there is no FTS5 table to keep in step.
pub const SEARCH: &str = "SELECT source, radio_id, callsign, first, last, city, state, country
                            FROM operator
                           WHERE callsign LIKE ?1 ESCAPE '\\' OR first LIKE ?2 ESCAPE '\\'
                              OR last LIKE ?2 ESCAPE '\\' OR city LIKE ?2 ESCAPE '\\'
                              OR state LIKE ?2 ESCAPE '\\'
                           ORDER BY callsign, source, radio_id
                           LIMIT ?3";

/// Row count for one registry, for the Settings line.
pub const COUNT_BY_SOURCE: &str = "SELECT count(*) FROM operator WHERE source = ?1";

/// Insert into the temporary database during ingest.
pub const INSERT_OPERATOR: &str =
    "INSERT OR REPLACE INTO operator (source, radio_id, callsign, first, last, city, state, country)
     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)";

/// Discard one registry's rows, ahead of moving fresh ones in.
pub const DELETE_OPERATORS: &str = "DELETE FROM operator WHERE source = ?1";

/// Move one registry's rows out of the attached fresh database.
///
/// The column list is spelled out on both sides deliberately: `SELECT *` across
/// two schema versions is precisely the bug additive migrations exist to be
/// immune to.
pub const MOVE_OPERATORS: &str =
    "INSERT INTO operator (source, radio_id, callsign, first, last, city, state, country)
          SELECT source, radio_id, callsign, first, last, city, state, country
            FROM fresh.operator WHERE source = ?1";

/// Read one bookkeeping value.
pub const META_GET: &str = "SELECT value FROM meta WHERE key = ?1";

/// Write one bookkeeping value.
pub const META_SET: &str = "INSERT INTO meta (key, value) VALUES (?1, ?2)
                            ON CONFLICT(key) DO UPDATE SET value = excluded.value";
