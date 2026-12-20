// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! The row shape shared by both dumps.

use serde::{Deserialize, Serialize};

/// Which registry a numeric ID belongs to.
///
/// `RadioID` issues DMR and NXDN numbers and nothing else. D-Star has no numeric
/// ID at all — it puts the callsign on the air — so there is deliberately no
/// `Dstar` variant here. See the design's §1.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[repr(u8)]
pub enum IdSource {
    /// `user.csv` — the DMR registry.
    Dmr = 0,
    /// `nxdn.csv` — the NXDN registry.
    Nxdn = 1,
}

impl serde::Serialize for IdSource {
    fn serialize<S: serde::Serializer>(&self, s: S) -> std::result::Result<S::Ok, S::Error> {
        // IMPORTANT: This implementation must match Deserialize. The wire format is the integer
        // discriminant (0 or 1), not the variant name, because the `source INTEGER NOT NULL`
        // column is read as i64 by serde_rusqlite. A derived Serialize would emit the variant
        // name as a string, breaking the round-trip. Changing one without the other silently
        // breaks serde_json round-trips.
        s.serialize_i64(self.as_i64())
    }
}

impl<'de> serde::Deserialize<'de> for IdSource {
    fn deserialize<D: serde::Deserializer<'de>>(d: D) -> std::result::Result<Self, D::Error> {
        // IMPORTANT: This implementation must match Serialize. The wire format is the integer
        // discriminant (0 or 1) because the `source INTEGER NOT NULL` column is read as i64 by
        // serde_rusqlite. A derived Deserialize would expect variant names as strings, breaking
        // the round-trip. Changing one without the other silently breaks serde_json round-trips.
        let v = i64::deserialize(d)?;
        Self::from_i64(v).ok_or_else(|| serde::de::Error::custom(format!("unknown source {v}")))
    }
}

impl IdSource {
    /// Every source, for iterating a full sync.
    pub const ALL: [Self; 2] = [Self::Dmr, Self::Nxdn];

    /// The dump's path under the site root.
    #[must_use]
    pub const fn dump_path(self) -> &'static str {
        match self {
            Self::Dmr => "/static/user.csv",
            Self::Nxdn => "/static/nxdn.csv",
        }
    }

    /// The single-record API's path segment.
    #[must_use]
    pub const fn api_segment(self) -> &'static str {
        match self {
            Self::Dmr => "dmr",
            Self::Nxdn => "nxdn",
        }
    }

    /// The integer stored in `operator.source`.
    #[must_use]
    pub const fn as_i64(self) -> i64 {
        self as i64
    }

    /// Recover a source from the stored integer.
    #[must_use]
    pub const fn from_i64(v: i64) -> Option<Self> {
        match v {
            0 => Some(Self::Dmr),
            1 => Some(Self::Nxdn),
            _ => None,
        }
    }
}

/// One registered operator.
///
/// Field names match the database's column names exactly, because
/// `serde_rusqlite` maps rows onto this struct **by name**. Renaming a field
/// without renaming the column is therefore a compile-time-silent, run-time-loud
/// error — keep them in step.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Operator {
    pub source: IdSource,
    pub radio_id: u32,
    pub callsign: String,
    pub first: String,
    pub last: String,
    pub city: String,
    pub state: String,
    pub country: String,
}

impl Operator {
    /// `"Ada Byron"`, or the callsign when the registry holds no name.
    ///
    /// This is what a client shows under a talker callsign, so it must never
    /// be empty: a blank line under a callsign reads as a bug, and a great many
    /// rows upstream carry an empty `LAST_NAME`.
    #[must_use]
    pub fn display_name(&self) -> String {
        let name = format!("{} {}", self.first.trim(), self.last.trim());
        let name = name.trim();
        if name.is_empty() {
            self.callsign.clone()
        } else {
            name.to_string()
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn idsource_round_trips_through_json_as_integer() {
        for source in IdSource::ALL {
            let json = serde_json::to_string(&source).expect("serialize");
            // Verify the JSON is the integer discriminant, not the variant name
            assert!(
                json == "0" || json == "1",
                "JSON should be integer (0 or 1), not variant name; got: {json}"
            );
            let round_trip: IdSource = serde_json::from_str(&json).expect("deserialize");
            assert_eq!(
                round_trip, source,
                "round-trip through JSON failed for {source:?}"
            );
        }
    }

    #[test]
    fn idsource_dmr_json_is_zero() {
        let json = serde_json::to_string(&IdSource::Dmr).expect("serialize");
        assert_eq!(json, "0", "Dmr should serialize as integer 0");
    }

    #[test]
    fn idsource_nxdn_json_is_one() {
        let json = serde_json::to_string(&IdSource::Nxdn).expect("serialize");
        assert_eq!(json, "1", "Nxdn should serialize as integer 1");
    }

    #[test]
    fn idsource_unknown_discriminant_is_error() {
        let result: Result<IdSource, _> = serde_json::from_str("7");
        assert!(result.is_err(), "unknown discriminant 7 should error");
        let err = result.unwrap_err();
        assert!(
            err.to_string().contains("unknown source"),
            "error should mention unknown source, got: {err}"
        );
    }
}
