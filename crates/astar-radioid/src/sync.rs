// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! When to fetch, and what happens when we do.
//!
//! # The cadence
//!
//! Weekly by default; the operator may choose daily, monthly or never. Beneath
//! all of that sits a hard 24-hour floor that applies to the manual button too
//! and is not user-adjustable, because the dumps are rebuilt once a day and
//! asking more often can only cost a volunteer service bandwidth.
//!
//! # The urgent case is not served by loosening the floor
//!
//! A ham who registered yesterday is one ~300-byte query away — see
//! [`crate::api`]. Bulk is for having answers ready; the API is for the answer
//! you need now.
//!
//! # Expect a full transfer, not a 304
//!
//! The dumps change daily, so a weekly sync moves the whole 17.9 MB.
//! Conditional GET still earns its place for the manual button and for
//! relaunch.
//!
//! # Owed: invalidating the lookup cache
//!
//! [`crate::cache::LookupCache::invalidate`] bumps its generation and clears
//! both maps, and its own doc comment says a sync calls it — but nothing in
//! this module does, because `Syncer` here has no handle to the cache that
//! sits in front of `RadioIdDb` on the C ABI side (`IaxRadioId` in
//! `astar-sys`). A caller that keeps its own handle open across a sync will
//! keep serving stale positive and negative answers until it restarts. This
//! is not this crate's wiring to build: the client integration that owns
//! both the `Syncer` and the cache handle must call `invalidate()` itself
//! after every `SyncOutcome::Updated` (and, since a 304 now advances
//! `synced_at` too, arguably after `Unchanged` as well, if it wants a
//! generation bump to double as a heartbeat). Recorded here so the next
//! author does not have to rediscover it.

use std::path::{Path, PathBuf};

use crate::db::RadioIdDb;
use crate::error::Result;
use crate::fetch::{Fetched, Fetcher};
use crate::ingest::ingest;
use crate::model::IdSource;
use crate::queries;

/// Where the dumps live.
pub const DEFAULT_BASE_URL: &str = "https://radioid.net";

/// The default automatic interval: one week.
pub const AUTOMATIC_INTERVAL_SECS: u64 = 7 * 24 * 60 * 60;

/// The hard minimum between bulk syncs, manual included: one day.
pub const MANUAL_FLOOR_SECS: u64 = 24 * 60 * 60;

/// Seconds since the Unix epoch.
#[must_use]
pub fn now_unix() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

/// The operator's automatic-sync preference.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Cadence {
    /// Check every `secs`, clamped up to [`MANUAL_FLOOR_SECS`].
    Every(u64),
    /// Never check automatically. The manual button still works.
    Never,
}

impl Default for Cadence {
    fn default() -> Self {
        Self::Every(AUTOMATIC_INTERVAL_SECS)
    }
}

impl Cadence {
    /// A cadence from a chosen number of seconds, floored.
    #[must_use]
    pub fn from_secs(secs: u64) -> Self {
        Self::Every(secs.max(MANUAL_FLOOR_SECS))
    }

    /// The effective interval. [`Cadence::Never`] reports `u64::MAX`.
    #[must_use]
    pub const fn interval_secs(self) -> u64 {
        match self {
            Self::Every(s) => {
                if s < MANUAL_FLOOR_SECS {
                    MANUAL_FLOOR_SECS
                } else {
                    s
                }
            }
            Self::Never => u64::MAX,
        }
    }
}

/// Who asked.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Trigger {
    /// The scheduled background check.
    Automatic,
    /// The operator pressed Sync Now.
    Manual,
}

/// Why a sync did not happen.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SkipReason {
    /// The cadence has not elapsed. Costs no request.
    NotDue {
        /// Seconds until the next automatic check.
        due_in: u64,
    },
    /// Inside the 24-hour floor.
    FloorNotElapsed {
        /// Seconds until the manual button will work.
        retry_after: u64,
    },
    /// The operator chose never.
    Disabled,
}

/// What a sync did.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SyncOutcome {
    /// At least one registry was replaced.
    Updated {
        /// Rows now held across both registries.
        rows: usize,
        /// Rows the reader could not use.
        skipped: usize,
        /// Registries that failed to fetch or ingest, with the error each
        /// one raised. A partial sync is a success for one registry and a
        /// failure for the other at once, and both facts must reach the
        /// caller: `rows`/`skipped` describe what landed, `failed` names
        /// what did not and why. Empty on a clean sync of every registry —
        /// check `failed.is_empty()` rather than comparing text. Settings is
        /// the only place this surfaces; there is nothing else to throw it
        /// at from a background sync.
        failed: Vec<(IdSource, String)>,
    },
    /// Every registry answered 304.
    Unchanged,
    /// Nothing was attempted.
    Skipped(SkipReason),
}

/// Drives the cadence and the fetch.
pub struct Syncer<F: Fetcher> {
    path: PathBuf,
    fetcher: F,
    base_url: String,
    cadence: Cadence,
}

impl<F: Fetcher> Syncer<F> {
    /// A syncer for the database at `path`.
    pub fn new(path: &Path, fetcher: F) -> Self {
        Self {
            path: path.to_path_buf(),
            fetcher,
            base_url: DEFAULT_BASE_URL.to_string(),
            cadence: Cadence::default(),
        }
    }

    /// Override the automatic interval.
    #[must_use]
    pub fn with_cadence(mut self, cadence: Cadence) -> Self {
        self.cadence = cadence;
        self
    }

    /// Point at a different host. Tests use this; so would a mirror.
    #[must_use]
    pub fn with_base_url(mut self, base: &str) -> Self {
        self.base_url = base.trim_end_matches('/').to_string();
        self
    }

    /// The fetcher, for assertions.
    pub const fn fetcher(&self) -> &F {
        &self.fetcher
    }

    /// The fetcher, mutably, for test setup.
    pub fn fetcher_mut(&mut self) -> &mut F {
        &mut self.fetcher
    }

    /// Sync if policy allows.
    pub fn sync(&mut self, trigger: Trigger, now: u64) -> Result<SyncOutcome> {
        let last = self.last_sync()?;

        if let Some(last) = last {
            let since = now.saturating_sub(last);
            match trigger {
                // The floor is the manual button's own gate: "at most once a
                // day", full stop, independent of whatever cadence the
                // operator picked for the background check.
                Trigger::Manual => {
                    if since < MANUAL_FLOOR_SECS {
                        return Ok(SyncOutcome::Skipped(SkipReason::FloorNotElapsed {
                            retry_after: MANUAL_FLOOR_SECS - since,
                        }));
                    }
                }
                // The automatic check is gated by the cadence alone; the
                // floor never surfaces here because `Cadence::interval_secs`
                // already clamps every interval up to it.
                Trigger::Automatic => {
                    if self.cadence == Cadence::Never {
                        return Ok(SyncOutcome::Skipped(SkipReason::Disabled));
                    }
                    let interval = self.cadence.interval_secs();
                    if since < interval {
                        return Ok(SyncOutcome::Skipped(SkipReason::NotDue {
                            due_in: interval - since,
                        }));
                    }
                }
            }
        } else if trigger == Trigger::Automatic && self.cadence == Cadence::Never {
            return Ok(SyncOutcome::Skipped(SkipReason::Disabled));
        }

        let mut updated = false;
        let mut skipped = 0;
        let mut last_err = None;
        let mut failed = Vec::new();

        for source in IdSource::ALL {
            let url = format!("{}{}", self.base_url, source.dump_path());
            let etag = self.stored_etag(source)?;
            match self.fetcher.get(&url, etag.as_deref()) {
                Ok(Fetched::Unchanged) => {
                    // A 304 is a completed sync, not a no-op: the floor exists
                    // to keep us from hammering a volunteer-run service, and
                    // it is read from this same timestamp. Leaving it
                    // unwritten here would make every 304 fail to advance the
                    // clock, so once the last real ingest passed 24h old,
                    // every subsequent call — automatic or manual — would
                    // reach the network again forever.
                    self.mark_synced(source, now)?;
                }
                Ok(Fetched::Body { text, etag }) => {
                    match ingest(&self.path, source, &text, etag.as_deref(), now) {
                        Ok(report) => {
                            updated = true;
                            skipped += report.skipped;
                        }
                        // One registry's bad dump must not discard the other's
                        // good rows, so record and carry on.
                        Err(e) => {
                            failed.push((source, e.to_string()));
                            last_err = Some(e);
                        }
                    }
                }
                Err(e) => {
                    failed.push((source, e.to_string()));
                    last_err = Some(e);
                }
            }
        }

        if !updated {
            return match last_err {
                Some(e) => Err(e),
                None => Ok(SyncOutcome::Unchanged),
            };
        }

        let db = RadioIdDb::open(&self.path)?;
        let stats = db.stats()?;
        Ok(SyncOutcome::Updated {
            rows: stats.dmr + stats.nxdn,
            skipped,
            failed,
        })
    }

    fn last_sync(&self) -> Result<Option<u64>> {
        let db = RadioIdDb::open(&self.path)?;
        Ok(db.stats()?.synced_at)
    }

    fn stored_etag(&self, source: IdSource) -> Result<Option<String>> {
        let conn = crate::schema::open(&self.path)?;
        let key = format!("etag:{}", source.api_segment());
        Ok(conn
            .query_row(queries::META_GET, [key], |r| r.get::<_, String>(0))
            .ok())
    }

    /// Record that `source` was checked at `now`, whether or not its dump
    /// changed. A 304 still consumes the day: it is the fact the floor reads.
    fn mark_synced(&self, source: IdSource, now: u64) -> Result<()> {
        let conn = crate::schema::open(&self.path)?;
        conn.execute(
            queries::META_SET,
            rusqlite::params![
                format!("synced_at:{}", source.api_segment()),
                now.to_string()
            ],
        )?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fetch::{Fetched, StubFetcher};
    use crate::model::IdSource;

    const HEAD: &str = "RADIO_ID,CALLSIGN,FIRST_NAME,LAST_NAME,CITY,STATE,COUNTRY\n";

    fn tmp(name: &str) -> std::path::PathBuf {
        let mut p = std::env::temp_dir();
        p.push(format!("astar-sync-{name}-{}.sqlite3", std::process::id()));
        for s in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{}{s}", p.display()));
        }
        p
    }

    fn stub() -> StubFetcher {
        let mut f = StubFetcher::default();
        f.set(
            IdSource::Dmr.dump_path(),
            Fetched::Body {
                text: format!("{HEAD}3100001,N0CALL,Ada,Byron,Devon,England,United Kingdom\n"),
                etag: Some("dmr-v1".into()),
            },
        );
        f.set(
            IdSource::Nxdn.dump_path(),
            Fetched::Body {
                text: format!("{HEAD}5,N0CALL,Ada,Byron,Devon,England,United Kingdom\n"),
                etag: Some("nxdn-v1".into()),
            },
        );
        f
    }

    #[test]
    fn a_first_manual_sync_ingests_both_registries() {
        let p = tmp("first");
        let mut s = Syncer::new(&p, stub());
        let out = s.sync(Trigger::Manual, 1_000).unwrap();
        assert!(
            matches!(out, SyncOutcome::Updated { rows: 2, .. }),
            "got {out:?}"
        );
    }

    #[test]
    fn a_manual_sync_inside_the_floor_is_refused() {
        // "At most once a day", and the floor is not user-adjustable.
        let p = tmp("floor");
        let mut s = Syncer::new(&p, stub());
        s.sync(Trigger::Manual, 1_000).unwrap();
        let out = s
            .sync(Trigger::Manual, 1_000 + MANUAL_FLOOR_SECS - 1)
            .unwrap();
        match out {
            SyncOutcome::Skipped(SkipReason::FloorNotElapsed { retry_after }) => {
                assert_eq!(retry_after, 1);
            }
            other => panic!("expected a floor refusal, got {other:?}"),
        }
    }

    #[test]
    fn a_manual_sync_after_the_floor_is_allowed() {
        let p = tmp("after");
        let mut s = Syncer::new(&p, stub());
        s.sync(Trigger::Manual, 1_000).unwrap();
        let out = s.sync(Trigger::Manual, 1_000 + MANUAL_FLOOR_SECS).unwrap();
        assert!(matches!(out, SyncOutcome::Updated { .. }), "got {out:?}");
    }

    #[test]
    fn an_automatic_sync_opens_no_socket_before_it_is_due() {
        let p = tmp("notdue");
        let mut s = Syncer::new(&p, stub());
        s.sync(Trigger::Manual, 1_000).unwrap();
        let before = s.fetcher().calls();
        let out = s.sync(Trigger::Automatic, 1_000 + 60).unwrap();
        assert!(
            matches!(out, SyncOutcome::Skipped(SkipReason::NotDue { .. })),
            "got {out:?}"
        );
        assert_eq!(s.fetcher().calls(), before, "not-due must cost no request");
    }

    #[test]
    fn the_automatic_interval_defaults_to_a_week() {
        assert_eq!(AUTOMATIC_INTERVAL_SECS, 7 * 24 * 60 * 60);
        assert_eq!(MANUAL_FLOOR_SECS, 24 * 60 * 60);
    }

    #[test]
    fn a_chosen_interval_can_never_go_below_the_floor() {
        // The operator may pick daily; they may not pick hourly.
        let c = Cadence::from_secs(60);
        assert_eq!(c.interval_secs(), MANUAL_FLOOR_SECS);
        assert_eq!(
            Cadence::from_secs(30 * 24 * 3_600).interval_secs(),
            30 * 24 * 3_600
        );
    }

    #[test]
    fn never_means_never() {
        let p = tmp("never");
        let mut s = Syncer::new(&p, stub()).with_cadence(Cadence::Never);
        let out = s.sync(Trigger::Automatic, 10_000_000).unwrap();
        assert!(
            matches!(out, SyncOutcome::Skipped(SkipReason::Disabled)),
            "got {out:?}"
        );
    }

    #[test]
    fn a_304_leaves_the_database_alone_and_is_reported_as_unchanged() {
        let p = tmp("304");
        let mut s = Syncer::new(&p, stub());
        s.sync(Trigger::Manual, 1_000).unwrap();
        s.fetcher_mut()
            .set(IdSource::Dmr.dump_path(), Fetched::Unchanged);
        s.fetcher_mut()
            .set(IdSource::Nxdn.dump_path(), Fetched::Unchanged);
        let out = s.sync(Trigger::Manual, 1_000 + MANUAL_FLOOR_SECS).unwrap();
        assert!(matches!(out, SyncOutcome::Unchanged), "got {out:?}");
    }

    #[test]
    fn a_304_advances_the_sync_clock_so_the_floor_still_applies() {
        // A 304 is a completed sync, not a no-op. If it left `synced_at`
        // alone, the floor would keep reading the time of the last real
        // ingest, and once that passed 24h old every subsequent call -- 304
        // or not -- would reach the network again forever.
        let p = tmp("304-floor");
        let mut s = Syncer::new(&p, stub());
        s.sync(Trigger::Manual, 1_000).unwrap();
        s.fetcher_mut()
            .set(IdSource::Dmr.dump_path(), Fetched::Unchanged);
        s.fetcher_mut()
            .set(IdSource::Nxdn.dump_path(), Fetched::Unchanged);
        let unchanged_at = 1_000 + MANUAL_FLOOR_SECS;
        let out = s.sync(Trigger::Manual, unchanged_at).unwrap();
        assert!(matches!(out, SyncOutcome::Unchanged), "got {out:?}");

        // A manual sync one second later, still inside the floor measured
        // from the 304, must be refused.
        let out = s.sync(Trigger::Manual, unchanged_at + 1).unwrap();
        match out {
            SyncOutcome::Skipped(SkipReason::FloorNotElapsed { retry_after }) => {
                assert_eq!(retry_after, MANUAL_FLOOR_SECS - 1);
            }
            other => panic!("expected a floor refusal after the 304, got {other:?}"),
        }
    }

    #[test]
    fn the_stored_etag_is_sent_on_the_next_request() {
        // Held in the meta table, not in memory: otherwise every launch
        // re-downloads 17 MB.
        let p = tmp("etag");
        {
            let mut s = Syncer::new(&p, stub());
            s.sync(Trigger::Manual, 1_000).unwrap();
        }
        let mut s = Syncer::new(&p, stub());
        s.sync(Trigger::Manual, 1_000 + MANUAL_FLOOR_SECS).unwrap();
        assert_eq!(
            s.fetcher().last_etag(IdSource::Dmr.dump_path()).as_deref(),
            Some("dmr-v1"),
            "a relaunched astar must revalidate rather than refetch"
        );
    }

    #[test]
    fn a_failure_on_one_registry_does_not_discard_the_other() {
        let p = tmp("partial");
        let mut s = Syncer::new(&p, stub());
        s.sync(Trigger::Manual, 1_000).unwrap();
        s.fetcher_mut().fail(IdSource::Dmr.dump_path());
        let _ = s.sync(Trigger::Manual, 1_000 + MANUAL_FLOOR_SECS);
        let db = crate::db::RadioIdDb::open(&p).unwrap();
        assert_eq!(db.stats().unwrap().nxdn, 1, "NXDN survives a DMR failure");
        assert_eq!(
            db.stats().unwrap().dmr,
            1,
            "and the old DMR rows survive too"
        );
    }

    #[test]
    fn a_partial_sync_records_which_registry_failed_and_why() {
        // DMR succeeds, NXDN fails: Settings must learn NXDN is stale, not
        // just that "something" failed, and the DMR rows must genuinely be
        // in the database — not just claimed by the outcome.
        let p = tmp("partial-nxdn");
        let mut s = Syncer::new(&p, stub());
        s.fetcher_mut().fail(IdSource::Nxdn.dump_path());
        let out = s.sync(Trigger::Manual, 1_000).unwrap();
        match out {
            SyncOutcome::Updated { failed, .. } => {
                assert_eq!(failed.len(), 1, "exactly one registry failed");
                assert_eq!(
                    failed[0].0,
                    IdSource::Nxdn,
                    "the failure must name NXDN, not just report a count"
                );
                assert!(
                    failed[0].1.contains("stubbed failure"),
                    "the real error text must survive, got {:?}",
                    failed[0].1
                );
            }
            other => panic!("expected a partial Updated, got {other:?}"),
        }
        let db = crate::db::RadioIdDb::open(&p).unwrap();
        assert_eq!(db.stats().unwrap().dmr, 1, "DMR rows genuinely landed");
    }

    #[test]
    fn a_clean_sync_of_both_registries_reports_no_failures() {
        let p = tmp("clean");
        let mut s = Syncer::new(&p, stub());
        let out = s.sync(Trigger::Manual, 1_000).unwrap();
        match out {
            SyncOutcome::Updated { failed, .. } => {
                assert!(failed.is_empty(), "a clean sync must report no failures");
            }
            other => panic!("expected Updated, got {other:?}"),
        }
    }

    #[test]
    fn every_registry_failing_is_still_an_error() {
        // The all-failed path is unchanged: no partial database, no
        // `Updated` with an empty rows count standing in for a real error.
        let p = tmp("allfail");
        let mut s = Syncer::new(&p, stub());
        s.fetcher_mut().fail(IdSource::Dmr.dump_path());
        s.fetcher_mut().fail(IdSource::Nxdn.dump_path());
        let err = s.sync(Trigger::Manual, 1_000).unwrap_err();
        assert!(matches!(err, crate::error::RadioIdError::Http(_)));
    }
}
