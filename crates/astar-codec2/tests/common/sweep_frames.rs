//! The frames the field sweeps decode, shared by the root tests and by
//! `tools/`, so the two can't drift apart.
//!
//! This file is compiled twice: as `common::sweep_frames` in the root tests
//! and as `codec2_tools::sweep_frames` through a `#[path]` include. So it is
//! self-contained: it names only `std` and `astar_codec2` items.

use astar_codec2::bitpack::QuantizedFrame;

/// Copies of one frame sent to the decoder in a sweep.
pub const STEADY_FRAMES: usize = 50;
/// Frames at the end that are measured (4,000 samples).
pub const TAIL_FRAMES: usize = 25;

/// A mid-range frame every sweep starts from; one field is then changed.
///
/// Both halves voiced, pitch index 64 (the middle of the 7-bit range, about
/// 225 Hz), energy index 16 (the middle of the 5-bit range) and spectrum
/// indices that put the ten line spectral frequencies roughly 300 Hz apart
/// under this crate's tables.
#[must_use]
pub fn base_frame() -> QuantizedFrame {
    QuantizedFrame {
        voiced: [true, true],
        wo_idx: 64,
        energy_idx: 16,
        lsp_idx: [11, 11, 11, 9, 9, 9, 11, 11, 11, 11],
    }
}

/// The frame the spectrum sweep decodes: voicing `1 1`, pitch index 0 (the
/// longest period, 160 samples, so the most harmonics: 79 below 4 kHz),
/// energy index 16, and the spectrum at `baseline` except `field`, which is
/// `index`.
#[must_use]
pub fn lsp_frame(baseline: [u8; 10], field: usize, index: u8) -> QuantizedFrame {
    let mut lsp_idx = baseline;
    lsp_idx[field] = index;
    QuantizedFrame {
        voiced: [true, true],
        wo_idx: 0,
        energy_idx: 16,
        lsp_idx,
    }
}
