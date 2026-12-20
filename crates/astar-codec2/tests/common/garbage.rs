//! Random "garbage" frames, the decoder's answer to a long burst of bit
//! errors, and the two scores the garbage marks use.
//!
//! This file is compiled twice: as `common::garbage` in the root tests and
//! as `codec2_tools::garbage` through a `#[path]` include. So it is
//! self-contained: it names only `std` items.

/// Seed of the xorshift stream the garbage frames come from.
pub const GARBAGE_SEED: u64 = 0x9E37_79B9_7F4A_7C15;

/// Garbage frames in the stream: 400 seconds of audio.
pub const GARBAGE_FRAMES: usize = 20_000;

/// `c2dec 3200`'s output RMS on [`garbage_frames`], post filter on (as for
/// the golden files).
///
/// Measured on 2026-12-18 with Homebrew `codec2` 1.3.0: the frames written
/// to a file, decoded by `c2dec 3200` with its post filter on, then [`rms`]
/// of the whole output (`marks::c2dec_garbage_rms` in `tools/`), which gave
/// 4809.0. The `tools/` test `c2dec_garbage_rms_constant_is_current` checks
/// it stays within 0.5 dB.
pub const C2DEC_GARBAGE_RMS: f64 = 4809.0;

/// One step of the xorshift64 generator (Marsaglia's 13, 7, 17 shifts), the
/// same as `common::XorShift64`.
fn xorshift(x: &mut u64) -> u64 {
    *x ^= *x << 13;
    *x ^= *x >> 7;
    *x ^= *x << 17;
    *x
}

/// [`GARBAGE_FRAMES`] frames of random bytes: each frame is the next
/// xorshift64 value from [`GARBAGE_SEED`], in little-endian byte order.
#[must_use]
pub fn garbage_frames() -> Vec<[u8; 8]> {
    let mut x = GARBAGE_SEED;
    (0..GARBAGE_FRAMES)
        .map(|_| xorshift(&mut x).to_le_bytes())
        .collect()
}

/// Root mean square of the samples, in sample units (0 for no samples).
#[must_use]
pub fn rms(pcm: &[i16]) -> f64 {
    if pcm.is_empty() {
        return 0.0;
    }
    let sum: f64 = pcm.iter().map(|&s| f64::from(s) * f64::from(s)).sum();
    (sum / pcm.len() as f64).sqrt()
}

/// The share of samples at `i16::MIN` or `i16::MAX` (0 for no samples).
#[must_use]
pub fn clipped_share(pcm: &[i16]) -> f64 {
    if pcm.is_empty() {
        return 0.0;
    }
    let clipped = pcm
        .iter()
        .filter(|&&s| s == i16::MIN || s == i16::MAX)
        .count();
    clipped as f64 / pcm.len() as f64
}
