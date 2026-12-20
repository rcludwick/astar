// astar-codec2 — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE
// and LICENSE-EXCEPTIONS.md (Section 7 App Store distribution exception).

//! Parameter quantization for Codec 2 `MODE_3200`:
//! - 7-bit fundamental frequency `Wo` (`50 Hz..400 Hz` at 8 kHz sample rate)
//! - 5-bit log-energy `E` (`-10 dB..+40 dB`)
//! - 50-bit 10th-order differential scalar LSP quantization with pluggable
//!   [`CodebookProfile`].
//!
//! The format constants here are fixed by the bitstream; how the spectrum
//! tables were checked is in `docs/measurements/parameters.md`.

use std::f32::consts::PI;

pub use crate::lpc::LPC_ORDER;
use crate::lpc::{MIN_LSP_SEP, stabilize_lsps};

/// Sample rate in Hz (fixed at 8 kHz for Codec 2).
pub const SAMPLE_RATE: f32 = 8000.0;

/// Minimum pitch period in samples (400 Hz at 8 kHz).
pub const P_MIN: f32 = 20.0;

/// Maximum pitch period in samples (50 Hz at 8 kHz).
pub const P_MAX: f32 = 160.0;

/// Minimum fundamental angular frequency `Wo` (rad/sample, 50 Hz).
pub const WO_MIN: f32 = 2.0 * PI / P_MAX;

/// Maximum fundamental angular frequency `Wo` (rad/sample, 400 Hz).
pub const WO_MAX: f32 = 2.0 * PI / P_MIN;

/// Number of bits allocated to `Wo` in `MODE_3200`.
pub const WO_BITS: u8 = 7;

/// Number of quantization levels for `Wo` (`2^7 = 128`).
pub const WO_LEVELS: usize = 1 << WO_BITS;

/// Number of bits allocated to log-energy `E` in `MODE_3200`.
pub const E_BITS: u8 = 5;

/// Number of quantization levels for energy (`2^5 = 32`).
pub const E_LEVELS: usize = 1 << E_BITS;

/// Minimum quantized frame energy in dB.
pub const E_MIN_DB: f32 = -10.0;

/// Maximum quantized frame energy in dB.
pub const E_MAX_DB: f32 = 40.0;

/// Quantizes fundamental frequency `Wo` (rad/sample) to a 7-bit index.
#[must_use]
pub fn encode_wo(wo: f32) -> u8 {
    let norm = (wo - WO_MIN) / (WO_MAX - WO_MIN);
    let idx = (norm * (WO_LEVELS as f32)).round();
    idx.clamp(0.0, (WO_LEVELS - 1) as f32) as u8
}

/// Dequantizes a 7-bit index back to fundamental frequency `Wo` (rad/sample).
#[must_use]
pub fn decode_wo(idx: u8) -> f32 {
    let clamped = usize::from(idx).min(WO_LEVELS - 1) as f32;
    WO_MIN + (clamped / (WO_LEVELS as f32)) * (WO_MAX - WO_MIN)
}

/// Quantizes linear RMS excitation energy to a 5-bit log-dB index over
/// `[-10 dB, +40 dB]` (`50 / 32 = 1.5625 dB` per step).
#[must_use]
pub fn encode_energy(rms_energy: f32) -> u8 {
    let db = 20.0 * rms_energy.max(1e-6).log10();
    let norm = (db - E_MIN_DB) / (E_MAX_DB - E_MIN_DB);
    let idx = (norm * (E_LEVELS as f32)).round();
    idx.clamp(0.0, (E_LEVELS - 1) as f32) as u8
}

/// Dequantizes a 5-bit log-dB index back to linear RMS excitation energy.
#[must_use]
pub fn decode_energy(idx: u8) -> f32 {
    let clamped = usize::from(idx).min(E_LEVELS - 1) as f32;
    let db = E_MIN_DB + (clamped / (E_LEVELS as f32)) * (E_MAX_DB - E_MIN_DB);
    10.0_f32.powf(db / 20.0)
}

/// Pluggable LSP differential scalar quantization profile for `MODE_3200`.
///
/// The 10 per-order bit widths must sum to exactly 50 bits so the full frame
/// occupies `2 (voicing) + 7 (Wo) + 5 (E) + 50 (LSP) = 64` bits.
///
/// By default, [`CodebookProfile::analytical`] provides independently
/// derived, mathematical differential scalar quantization tables. Operators
/// wishing to load externally validated interoperability tables may use
/// [`CodebookProfile::custom`].
#[derive(Debug, Clone)]
pub struct CodebookProfile {
    /// Bit width allocated to each of the 10 LSP differential quantizers.
    pub lsp_bits: [u8; LPC_ORDER],
    /// Quantization levels (in radians) for each of the 10 LSP differentials.
    /// `lsp_tables[0]` quantizes `lsp[0]` directly; `lsp_tables[i]` (`i >= 1`)
    /// quantizes `lsp[i] - lsp[i - 1]`.
    pub lsp_tables: [Vec<f32>; LPC_ORDER],
    /// Whether Gray coding is applied to `Wo`, `E`, and LSP indices on the wire.
    pub use_gray: bool,
}

impl CodebookProfile {
    /// Wire-compatible analytical differential LSP codebook for `MODE_3200`
    /// (5 bits per LSP = 50 bits total, Gray-coded):
    ///
    /// - Orders `0, 1, 2, 6, 7, 8, 9`: uniform `25 Hz` steps (`25..=800 Hz`)
    /// - Orders `3, 4, 5`: `25 Hz` steps for `0..8` (`25..=200 Hz`), then
    ///   `50 Hz` steps for `8..32` (`250..=1400 Hz`)
    #[must_use]
    pub fn analytical() -> Self {
        let lsp_bits = [5u8; LPC_ORDER];
        let hz_to_rad = 2.0 * PI / SAMPLE_RATE;
        let lsp_tables = std::array::from_fn(|i| {
            let levels = 1usize << lsp_bits[i];
            let wide_upper = matches!(i, 3..=5);
            (0..levels)
                .map(|k| {
                    let hz = if wide_upper && k >= 8 {
                        200.0 + ((k - 7) * 50) as f32
                    } else {
                        ((k + 1) * 25) as f32
                    };
                    hz * hz_to_rad
                })
                .collect()
        });
        Self {
            lsp_bits,
            lsp_tables,
            use_gray: true,
        }
    }

    /// Constructs a validated custom codebook profile.
    ///
    /// Returns `None` if the bit widths do not sum to 50, if any table's
    /// length does not match `1 << lsp_bits[i]`, or if any table value is
    /// not finite.
    #[must_use]
    pub fn custom(
        lsp_bits: [u8; LPC_ORDER],
        lsp_tables: [Vec<f32>; LPC_ORDER],
        use_gray: bool,
    ) -> Option<Self> {
        let total_bits: u32 = lsp_bits.iter().map(|&b| u32::from(b)).sum();
        if total_bits != 50 {
            return None;
        }
        for i in 0..LPC_ORDER {
            if lsp_bits[i] == 0 || lsp_bits[i] > 8 {
                return None;
            }
            if lsp_tables[i].len() != (1usize << lsp_bits[i]) {
                return None;
            }
            if !lsp_tables[i].iter().all(|v| v.is_finite()) {
                return None;
            }
        }
        Some(Self {
            lsp_bits,
            lsp_tables,
            use_gray,
        })
    }

    /// Differential scalar quantization of 10 LSP frequencies (radians).
    #[must_use]
    pub fn encode_lsps(&self, lsps: &[f32; LPC_ORDER]) -> [u8; LPC_ORDER] {
        let mut indices = [0u8; LPC_ORDER];
        let mut prev_q = 0.0_f32;
        for i in 0..LPC_ORDER {
            let target_delta = lsps[i] - prev_q;
            let idx = nearest_index(&self.lsp_tables[i], target_delta);
            indices[i] = idx as u8;
            prev_q += self.lsp_tables[i][idx];
        }
        indices
    }

    /// Reconstructs 10 stabilized LSP frequencies (radians) from their
    /// differential scalar indices.
    #[must_use]
    pub fn decode_lsps(&self, indices: &[u8; LPC_ORDER]) -> [f32; LPC_ORDER] {
        let mut lsps = [0.0_f32; LPC_ORDER];
        let mut acc = 0.0_f32;
        for i in 0..LPC_ORDER {
            let table = &self.lsp_tables[i];
            let idx = usize::from(indices[i]).min(table.len() - 1);
            acc += table[idx];
            lsps[i] = fold_into_band(acc);
        }
        stabilize_lsps(&mut lsps);
        lsps
    }
}

/// Folds an LSP that the differential sum carried past π back into
/// `[0, π]`. An LSP at `ω` enters the filter only through `cos ω`, and
/// `cos(2π − ω) = cos ω`, so the folded value builds the same factor of the
/// filter polynomial; folding (then sorting) keeps that factor instead of
/// piling every overflowing LSP up against π.
fn fold_into_band(w: f32) -> f32 {
    let w = w.rem_euclid(2.0 * PI);
    if w > PI { 2.0 * PI - w } else { w }
}

impl Default for CodebookProfile {
    fn default() -> Self {
        Self::analytical()
    }
}

/// Pluggable 36-bit LSP differential scalar quantization profile for
/// `MODE_1600` (`4b` voicing + `14b` Wo + `10b` E + `36b` LSP = `64` bits).
///
/// `MODE_1600` is uncalibrated: its tables have not been measured against the
/// reference decoder.
#[derive(Debug, Clone)]
pub struct CodebookProfile1600 {
    /// Bit width allocated to each of the 10 LSP differential quantizers
    /// (must sum to 36).
    pub lsp_bits: [u8; LPC_ORDER],
    /// Quantization levels (in radians) for each of the 10 LSP differentials.
    pub lsp_tables: [Vec<f32>; LPC_ORDER],
    /// Whether Gray coding is applied to `Wo`, `E`, and LSP indices on the wire.
    pub use_gray: bool,
}

impl CodebookProfile1600 {
    /// Analytical 36-bit differential LSP codebook
    /// (`[4, 4, 4, 4, 4, 4, 3, 3, 3, 3]` bits = 36 bits total, allocating
    /// finer resolution to the lower 6 formants).
    #[must_use]
    pub fn analytical() -> Self {
        let lsp_bits: [u8; LPC_ORDER] = [4, 4, 4, 4, 4, 4, 3, 3, 3, 3];
        let max_deltas: [f32; LPC_ORDER] =
            [0.55, 0.55, 0.60, 0.65, 0.70, 0.70, 0.75, 0.75, 0.80, 0.80];
        let lsp_tables = std::array::from_fn(|i| {
            let levels = 1usize << lsp_bits[i];
            let lo = MIN_LSP_SEP;
            let hi = max_deltas[i];
            (0..levels)
                .map(|k| {
                    let t = (k as f32) / ((levels - 1) as f32);
                    lo + (hi - lo) * (0.4 * t + 0.6 * t * t)
                })
                .collect()
        });
        Self {
            lsp_bits,
            lsp_tables,
            use_gray: true,
        }
    }

    /// Constructs a validated custom 36-bit codebook profile for `MODE_1600`.
    ///
    /// Returns `None` if the bit widths do not sum to 36, if any table's
    /// length does not match `1 << lsp_bits[i]`, or if any table value is
    /// not finite.
    #[must_use]
    pub fn custom(
        lsp_bits: [u8; LPC_ORDER],
        lsp_tables: [Vec<f32>; LPC_ORDER],
        use_gray: bool,
    ) -> Option<Self> {
        let total_bits: u32 = lsp_bits.iter().map(|&b| u32::from(b)).sum();
        if total_bits != 36 {
            return None;
        }
        for i in 0..LPC_ORDER {
            if lsp_bits[i] == 0 || lsp_bits[i] > 8 {
                return None;
            }
            if lsp_tables[i].len() != (1usize << lsp_bits[i]) {
                return None;
            }
            if !lsp_tables[i].iter().all(|v| v.is_finite()) {
                return None;
            }
        }
        Some(Self {
            lsp_bits,
            lsp_tables,
            use_gray,
        })
    }

    /// Differential scalar quantization of 10 LSP frequencies (radians).
    #[must_use]
    pub fn encode_lsps(&self, lsps: &[f32; LPC_ORDER]) -> [u8; LPC_ORDER] {
        let mut indices = [0u8; LPC_ORDER];
        let mut prev_q = 0.0_f32;
        for i in 0..LPC_ORDER {
            let target_delta = lsps[i] - prev_q;
            let idx = nearest_index(&self.lsp_tables[i], target_delta);
            indices[i] = idx as u8;
            prev_q += self.lsp_tables[i][idx];
        }
        indices
    }

    /// Reconstructs 10 stabilized LSP frequencies (radians) from their
    /// differential scalar indices.
    #[must_use]
    pub fn decode_lsps(&self, indices: &[u8; LPC_ORDER]) -> [f32; LPC_ORDER] {
        let mut lsps = [0.0_f32; LPC_ORDER];
        let mut acc = 0.0_f32;
        for i in 0..LPC_ORDER {
            let table = &self.lsp_tables[i];
            let idx = usize::from(indices[i]).min(table.len() - 1);
            acc += table[idx];
            lsps[i] = acc;
        }
        stabilize_lsps(&mut lsps);
        lsps
    }
}

impl Default for CodebookProfile1600 {
    fn default() -> Self {
        Self::analytical()
    }
}

fn nearest_index(table: &[f32], value: f32) -> usize {
    let mut best_idx = 0usize;
    let mut best_err = f32::INFINITY;
    for (i, &entry) in table.iter().enumerate() {
        let err = (value - entry).abs();
        if err < best_err {
            best_err = err;
            best_idx = i;
        }
    }
    best_idx
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::lpc::default_lsps;

    #[test]
    fn wo_and_energy_quantizers_round_trip() {
        let wo = 2.0 * PI * 150.0 / SAMPLE_RATE;
        let wo_q = decode_wo(encode_wo(wo));
        assert!((wo - wo_q).abs() < 0.005);

        let e = 25.0_f32; // ~28 dB
        let e_q = decode_energy(encode_energy(e));
        let db_err = (20.0 * (e_q / e).log10()).abs();
        assert!(db_err < 1.0, "energy dB error too high: {db_err}");
    }

    #[test]
    fn custom_rejects_non_finite_values() {
        let valid = CodebookProfile::analytical();
        assert!(
            CodebookProfile::custom(valid.lsp_bits, valid.lsp_tables.clone(), valid.use_gray)
                .is_some()
        );
        for bad in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY] {
            let mut tables = valid.lsp_tables.clone();
            tables[4][7] = bad;
            assert!(
                CodebookProfile::custom(valid.lsp_bits, tables, valid.use_gray).is_none(),
                "custom accepted a table holding {bad}"
            );
        }
    }

    #[test]
    fn custom_1600_rejects_non_finite_values() {
        let valid = CodebookProfile1600::analytical();
        assert!(
            CodebookProfile1600::custom(valid.lsp_bits, valid.lsp_tables.clone(), valid.use_gray)
                .is_some()
        );
        for bad in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY] {
            let mut tables = valid.lsp_tables.clone();
            tables[4][7] = bad;
            assert!(
                CodebookProfile1600::custom(valid.lsp_bits, tables, valid.use_gray).is_none(),
                "custom accepted a table holding {bad}"
            );
        }
    }

    #[test]
    fn analytical_lsp_codebook_round_trip() {
        let cb = CodebookProfile::analytical();
        let lsps = default_lsps();
        let idx = cb.encode_lsps(&lsps);
        let rec = cb.decode_lsps(&idx);
        for i in 0..LPC_ORDER {
            assert!(
                (lsps[i] - rec[i]).abs() < 0.06,
                "LSP[{i}] quantization error too large: {} vs {}",
                lsps[i],
                rec[i]
            );
        }
    }
}
