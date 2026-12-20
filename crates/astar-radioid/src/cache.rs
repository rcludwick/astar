// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! A bounded cache in front of the database.
//!
//! # It is not here for speed
//!
//! A lookup by id costs 3.9 us; that needs no help. It is here because the
//! talker line re-renders on every UI tick and must not reach the disk at
//! 10 Hz — and, far more importantly, because a **miss** must not fire a
//! network request on every one of those ticks. Negative caching is the point.
//!
//! # Two kinds of negative
//!
//! A local miss never expires: the file cannot change underneath us without a
//! sync, and a sync must call [`LookupCache::invalidate`] — see the note in
//! [`crate::sync`] on who owes that wiring. An API miss expires after
//! [`NEGATIVE_API_TTL_SECS`], so a ham who registers today becomes visible
//! without a relaunch.
//!
//! # Eviction is "clear when full"
//!
//! A session sees perhaps a dozen distinct talkers, so a couple of hundred
//! entries will not fill. A real LRU would be a dependency bought for a case
//! that does not arise.

use std::collections::HashMap;

use crate::model::{IdSource, Operator};

/// How long a *remote* miss is remembered.
pub const NEGATIVE_API_TTL_SECS: u64 = 3_600;

#[derive(Clone, Debug)]
struct Entry<T> {
    value: T,
    /// Unix second after which this entry is stale, or `None` for forever.
    expires_at: Option<u64>,
}

impl<T> Entry<T> {
    fn live(&self, now: u64) -> bool {
        self.expires_at.is_none_or(|t| now < t)
    }
}

/// Positive and negative lookup results, bounded and generation-tagged.
pub struct LookupCache {
    by_id: HashMap<(IdSource, u32), Entry<Option<Operator>>>,
    by_call: HashMap<String, Entry<Vec<Operator>>>,
    capacity: usize,
    generation: u64,
}

impl LookupCache {
    /// A cache holding at most `capacity` entries of each kind.
    #[must_use]
    pub fn new(capacity: usize) -> Self {
        Self {
            by_id: HashMap::new(),
            by_call: HashMap::new(),
            capacity: capacity.max(1),
            generation: 0,
        }
    }

    /// How many entries are held, across both maps.
    ///
    /// The two maps are bounded independently, each up to `capacity`, so the
    /// total can reach `2 × capacity`.
    #[must_use]
    pub fn len(&self) -> usize {
        self.by_id.len() + self.by_call.len()
    }

    /// Whether anything is cached.
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.by_id.is_empty() && self.by_call.is_empty()
    }

    /// Which rebuild this cache belongs to.
    #[must_use]
    pub const fn generation(&self) -> u64 {
        self.generation
    }

    /// Drop everything. Call this after every successful sync.
    pub fn invalidate(&mut self) {
        self.by_id.clear();
        self.by_call.clear();
        self.generation = self.generation.wrapping_add(1);
    }

    /// `None` = never asked. `Some(None)` = known absent.
    #[must_use]
    pub fn get_id(&self, source: IdSource, id: u32, now: u64) -> Option<Option<Operator>> {
        self.by_id
            .get(&(source, id))
            .filter(|e| e.live(now))
            .map(|e| e.value.clone())
    }

    /// Record a lookup. `ttl` is `None` for a local answer, `Some(secs)` for a
    /// remote one.
    pub fn put_id(
        &mut self,
        source: IdSource,
        id: u32,
        value: Option<Operator>,
        ttl: Option<u64>,
        now: u64,
    ) {
        if self.by_id.len() >= self.capacity {
            self.by_id.clear();
        }
        self.by_id.insert(
            (source, id),
            Entry {
                value,
                expires_at: ttl.map(|t| now + t),
            },
        );
    }

    /// `None` = never asked. `Some(vec)` = the answer, possibly empty.
    #[must_use]
    pub fn get_callsign(&self, callsign: &str, now: u64) -> Option<Vec<Operator>> {
        self.by_call
            .get(&key(callsign))
            .filter(|e| e.live(now))
            .map(|e| e.value.clone())
    }

    /// Record a callsign lookup.
    pub fn put_callsign(
        &mut self,
        callsign: &str,
        value: Vec<Operator>,
        ttl: Option<u64>,
        now: u64,
    ) {
        if self.by_call.len() >= self.capacity {
            self.by_call.clear();
        }
        self.by_call.insert(
            key(callsign),
            Entry {
                value,
                expires_at: ttl.map(|t| now + t),
            },
        );
    }
}

/// The database's `callsign` column is `COLLATE NOCASE`, so the cache must key
/// the same way or `n0call` and `N0CALL` become two entries with one answer.
fn key(callsign: &str) -> String {
    callsign.trim().to_ascii_uppercase()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{IdSource, Operator};

    fn op(id: u32, call: &str) -> Operator {
        Operator {
            source: IdSource::Dmr,
            radio_id: id,
            callsign: call.into(),
            first: "A".into(),
            last: "B".into(),
            city: "C".into(),
            state: "D".into(),
            country: "E".into(),
        }
    }

    #[test]
    fn a_hit_is_returned_without_reaching_the_database() {
        let mut c = LookupCache::new(8);
        c.put_id(IdSource::Dmr, 1, Some(op(1, "N0CALL")), None, 0);
        let got = c.get_id(IdSource::Dmr, 1, 0).expect("cached");
        assert_eq!(got.unwrap().callsign, "N0CALL");
    }

    #[test]
    fn an_unknown_key_is_a_cache_miss_not_a_cached_none() {
        // Some(None) means "known absent"; None means "never asked".
        let c = LookupCache::new(8);
        assert!(c.get_id(IdSource::Dmr, 1, 0).is_none());
    }

    #[test]
    fn a_local_negative_is_remembered_forever() {
        // The file cannot change under us without a sync, and a sync bumps the
        // generation -- so a local miss never needs to expire.
        let mut c = LookupCache::new(8);
        c.put_id(IdSource::Dmr, 7, None, None, 0);
        let huge = 10_000_000_000;
        assert_eq!(c.get_id(IdSource::Dmr, 7, huge), Some(None));
    }

    #[test]
    fn an_api_negative_expires() {
        // Otherwise a ham who registers today is invisible until relaunch.
        let mut c = LookupCache::new(8);
        c.put_id(IdSource::Dmr, 7, None, Some(NEGATIVE_API_TTL_SECS), 1_000);
        assert_eq!(
            c.get_id(IdSource::Dmr, 7, 1_000 + NEGATIVE_API_TTL_SECS - 1),
            Some(None)
        );
        assert!(
            c.get_id(IdSource::Dmr, 7, 1_000 + NEGATIVE_API_TTL_SECS + 1)
                .is_none()
        );
    }

    #[test]
    fn ttl_expiry_exact_boundary() {
        // Entry::live uses strict `now < t`, so an entry is live over
        // [put_time, put_time + ttl) and stale exactly at put_time + ttl.
        let mut c = LookupCache::new(8);
        let put_time = 1_000;
        let ttl = 100;
        c.put_id(IdSource::Dmr, 7, None, Some(ttl), put_time);
        let expiry_time = put_time + ttl;
        // One second before expiry: still live
        assert_eq!(c.get_id(IdSource::Dmr, 7, expiry_time - 1), Some(None));
        // Exactly at expiry: expired
        assert!(c.get_id(IdSource::Dmr, 7, expiry_time).is_none());
        // One second after expiry: expired
        assert!(c.get_id(IdSource::Dmr, 7, expiry_time + 1).is_none());
    }

    #[test]
    fn a_sync_clears_everything_and_bumps_the_generation() {
        // A cache that survives a rebuild serves rows the database no longer has.
        let mut c = LookupCache::new(8);
        c.put_id(IdSource::Dmr, 1, Some(op(1, "OLD")), None, 0);
        let before = c.generation();
        c.invalidate();
        assert!(c.get_id(IdSource::Dmr, 1, 0).is_none());
        assert!(c.generation() > before);
    }

    #[test]
    fn the_cache_is_bounded() {
        let mut c = LookupCache::new(4);
        for i in 0..50 {
            c.put_id(IdSource::Dmr, i, Some(op(i, "N0CALL")), None, 0);
        }
        assert!(c.len() <= 4, "must not grow without bound, got {}", c.len());
    }

    #[test]
    fn both_maps_can_reach_capacity_independently() {
        // Each map is bounded to capacity; total len can reach 2 × capacity.
        let mut c = LookupCache::new(4);
        // Fill by_id to capacity
        for i in 0..4 {
            c.put_id(IdSource::Dmr, i, Some(op(i, "N0CALL")), None, 0);
        }
        let len_after_ids = c.len();
        assert_eq!(len_after_ids, 4);
        // Fill by_call to capacity (independent of by_id)
        for i in 0..4 {
            c.put_callsign(
                &format!("N{i}CALL"),
                vec![op(i, &format!("N{i}CALL"))],
                None,
                0,
            );
        }
        let len_after_calls = c.len();
        assert_eq!(
            len_after_calls, 8,
            "both maps at capacity should give 2 × capacity, got {len_after_calls}",
        );
        // Total must not exceed 2 × capacity even if we keep adding
        for i in 4..10 {
            c.put_callsign(
                &format!("N{i}CALL"),
                vec![op(i, &format!("N{i}CALL"))],
                None,
                0,
            );
        }
        let final_len = c.len();
        assert!(
            final_len <= 8,
            "must not exceed 2 × capacity = 8, got {final_len}",
        );
    }

    #[test]
    fn callsign_entries_are_cached_case_insensitively() {
        let mut c = LookupCache::new(8);
        c.put_callsign("N0CALL", vec![op(1, "N0CALL")], None, 0);
        assert!(
            c.get_callsign("n0call", 0).is_some(),
            "the db is NOCASE; the cache must agree"
        );
    }

    #[test]
    fn a_callsign_negative_with_ttl_expires() {
        // Empty vec is a known-absent answer; it should expire just like an id negative.
        let mut c = LookupCache::new(8);
        c.put_callsign("NONEXIST", vec![], Some(NEGATIVE_API_TTL_SECS), 1_000);
        assert_eq!(
            c.get_callsign("NONEXIST", 1_000 + NEGATIVE_API_TTL_SECS - 1),
            Some(vec![])
        );
        assert!(
            c.get_callsign("NONEXIST", 1_000 + NEGATIVE_API_TTL_SECS + 1)
                .is_none()
        );
    }

    #[test]
    fn a_callsign_negative_with_ttl_expires_at_exact_boundary() {
        // Verify the boundary: expired exactly at put_time + ttl.
        let mut c = LookupCache::new(8);
        let put_time = 1_000;
        let ttl = 100;
        c.put_callsign("NONEXIST", vec![], Some(ttl), put_time);
        let expiry_time = put_time + ttl;
        // One second before expiry: still live
        assert_eq!(c.get_callsign("NONEXIST", expiry_time - 1), Some(vec![]));
        // Exactly at expiry: expired
        assert!(c.get_callsign("NONEXIST", expiry_time).is_none());
        // One second after expiry: expired
        assert!(c.get_callsign("NONEXIST", expiry_time + 1).is_none());
    }

    #[test]
    fn an_empty_callsign_vec_is_cached_as_known_absent() {
        // An empty result from the database is meaningful: the callsign exists
        // but has no matching operators. It should be cached and returned, not
        // read as a cache miss.
        let mut c = LookupCache::new(8);
        c.put_callsign("NOCALL", vec![], None, 0);
        let got = c.get_callsign("NOCALL", 0);
        assert_eq!(got, Some(vec![]), "empty vec should be cached and returned");
    }
}
