// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! `RadioID` user database, designed in
//! `docs/superpowers/specs/2026-08-31-radioid-user-database-design.md`.
//!
//! A local `SQLite` copy of `RadioID`'s daily DMR and NXDN dumps, so a
//! callsign or a radio ID heard on the air can be turned into a person
//! without a network round trip.
//!
//! # The data is not ours to redistribute
//!
//! `RadioID`'s dumps are **non-commercial use only**. astar is AGPL-3.0-only,
//! which carries no field-of-use restriction, so the two cannot be combined in
//! one distribution. Nothing here is ever bundled, vendored or committed: the
//! operator's machine fetches from `RadioID` under `RadioID`'s terms, and this
//! crate only ever performs that fetch on request. Do not add a dump — or a
//! fixture cut from one — to this repository.

pub mod api;
pub mod cache;
pub mod csv;
pub mod db;
pub mod error;
pub mod fetch;
pub mod ingest;
pub mod model;
pub mod queries;
pub mod schema;
pub mod sync;

pub use cache::LookupCache;
pub use db::{DbStats, RadioIdDb, remove_database, stats_at};
pub use error::{RadioIdError, Result};
pub use fetch::{Fetched, Fetcher, StubFetcher, UreqFetcher};
pub use model::{IdSource, Operator};
pub use sync::{
    AUTOMATIC_INTERVAL_SECS, Cadence, DEFAULT_BASE_URL, MANUAL_FLOOR_SECS, SkipReason, SyncOutcome,
    Syncer, Trigger, now_unix,
};
