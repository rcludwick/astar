// astar-codec2 — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE
// and LICENSE-EXCEPTIONS.md (Section 7 App Store distribution exception).

//! Fourier transforms for the encoder's spectra and the decoder's spectral
//! envelope, with their table of rotation factors.

use std::f32::consts::PI;
use std::sync::LazyLock;

/// Radix-2 FFT size for high-resolution MBE spectral pitch and voicing analysis
/// (`8000 / 2048 = 3.90625 Hz/bin`).
pub(crate) const FFT_SIZE: usize = 2048;

/// The rotation factors `e^{−2πjk/len}`, `k = 0..len/2`, of the transforms'
/// stages, `len` = 2, 4, 8, …, [`FFT_SIZE`], one stage after another (see
/// [`stage_turns`]).
///
/// Each stage's are stepped from the first by repeated turning, as the
/// transform used to do on every call, and not worked out one by one. That
/// leaves them up to about 5e-6 off, and it matters which rounding error the
/// envelope has where `|A|²` is almost 0: with exact factors the decode of
/// random frames moves by 35 dB below the signal. See
/// `docs/measurements/speed.md`.
static FFT_TURNS: LazyLock<Turns> = LazyLock::new(|| {
    let mut turns = Turns {
        cos: [1.0; FFT_SIZE - 1],
        sin: [0.0; FFT_SIZE - 1],
    };
    let mut len = 2;
    while len <= FFT_SIZE {
        let (step_sin, step_cos) = (-2.0 * PI / (len as f32)).sin_cos();
        for k in len / 2..len - 1 {
            let (cos, sin) = (turns.cos[k - 1], turns.sin[k - 1]);
            turns.cos[k] = cos * step_cos - sin * step_sin;
            turns.sin[k] = cos * step_sin + sin * step_cos;
        }
        len *= 2;
    }
    turns
});

/// The rotation factors' real and imaginary parts.
struct Turns {
    cos: [f32; FFT_SIZE - 1],
    sin: [f32; FFT_SIZE - 1],
}

/// The cosines and sines of the `len / 2` rotation factors of a transform's
/// stage of length `len`.
fn stage_turns(len: usize) -> (&'static [f32], &'static [f32]) {
    let stage = len / 2 - 1..len - 1;
    (&FFT_TURNS.cos[stage.clone()], &FFT_TURNS.sin[stage])
}

/// `(lo + turn·hi, lo − turn·hi)` for complex numbers.
#[inline]
fn butterfly(lo: (f32, f32), hi: (f32, f32), turn: (f32, f32)) -> ((f32, f32), (f32, f32)) {
    let re = hi.0 * turn.0 - hi.1 * turn.1;
    let im = hi.0 * turn.1 + hi.1 * turn.0;
    ((lo.0 + re, lo.1 + im), (lo.0 - re, lo.1 - im))
}

/// Two stages of a radix-2 Cooley-Tukey transform in one pass over the data:
/// the stage that joins pieces of `len / 2` into `len`, then the one that
/// joins those into `2·len`. The arithmetic is the same as doing them one
/// after the other; only the loads and stores between them are saved.
fn two_stages(re: &mut [f32], im: &mut [f32], len: usize) {
    let quarter = len / 2;
    let first = stage_turns(len);
    let second = stage_turns(2 * len);
    for (re, im) in re
        .chunks_exact_mut(2 * len)
        .zip(im.chunks_exact_mut(2 * len))
    {
        // Pieces of 4 are too short for the compiler to work on several
        // numbers at once unless it is told their length.
        if quarter == 4 {
            join_quarters(re, im, 4, first, second);
        } else {
            join_quarters(re, im, quarter, first, second);
        }
    }
}

/// [`two_stages`] on the four pieces of length `quarter` in `re` and `im`.
#[inline]
fn join_quarters(
    re: &mut [f32],
    im: &mut [f32],
    quarter: usize,
    (first_cos, first_sin): (&[f32], &[f32]),
    (second_cos, second_sin): (&[f32], &[f32]),
) {
    let (first_cos, first_sin) = (&first_cos[..quarter], &first_sin[..quarter]);
    let (near_cos, far_cos) = second_cos[..2 * quarter].split_at(quarter);
    let (near_sin, far_sin) = second_sin[..2 * quarter].split_at(quarter);
    let (re_lo, re_hi) = re[..4 * quarter].split_at_mut(2 * quarter);
    let (r0, r1) = re_lo.split_at_mut(quarter);
    let (r2, r3) = re_hi.split_at_mut(quarter);
    let (im_lo, im_hi) = im[..4 * quarter].split_at_mut(2 * quarter);
    let (i0, i1) = im_lo.split_at_mut(quarter);
    let (i2, i3) = im_hi.split_at_mut(quarter);
    for k in 0..quarter {
        let turn = (first_cos[k], first_sin[k]);
        let (a, b) = butterfly((r0[k], i0[k]), (r1[k], i1[k]), turn);
        let (c, d) = butterfly((r2[k], i2[k]), (r3[k], i3[k]), turn);
        ((r0[k], i0[k]), (r2[k], i2[k])) = butterfly(a, c, (near_cos[k], near_sin[k]));
        ((r1[k], i1[k]), (r3[k], i3[k])) = butterfly(b, d, (far_cos[k], far_sin[k]));
    }
}

/// The last stage of a transform, which joins its two halves.
fn last_stage(re: &mut [f32], im: &mut [f32]) {
    let half = re.len() / 2;
    let (cos, sin) = stage_turns(re.len());
    let (re_lo, re_hi) = re.split_at_mut(half);
    let (im_lo, im_hi) = im.split_at_mut(half);
    let (re_hi, im_hi) = (&mut re_hi[..half], &mut im_hi[..half]);
    for k in 0..half {
        ((re_lo[k], im_lo[k]), (re_hi[k], im_hi[k])) =
            butterfly((re_lo[k], im_lo[k]), (re_hi[k], im_hi[k]), (cos[k], sin[k]));
    }
}

/// Bins 0 to `M` of the Fourier transform of the real samples `x`, padded
/// with zeros to `2·M` samples, in `re` and `im`. The other bins of a real
/// signal's spectrum are the mirror image. `M` (a power of two, at most
/// `FFT_SIZE / 2`) is `re.len() − 1`.
///
/// The even samples are taken as the real parts and the odd ones as the
/// imaginary parts of `M` complex numbers, so a complex transform of half
/// the length does. It gives the even samples' spectrum `E` and the odd
/// ones' `O` mixed together. Both belong to real samples, so `E[M − k]` is
/// the conjugate of `E[k]`, which tells them apart; then bin `k` is
/// `E[k] + e^{−2πjk/2M}·O[k]`.
///
/// The padding costs nothing. The transform starts by joining numbers that
/// lie `M/2` apart, then `M/4`, and so on. While at least half of the
/// numbers are padding, each joins only zeros, which leaves two copies of
/// it. So the copies are written at once and those stages skipped.
pub(crate) fn real_fft(x: &[f32], re: &mut [f32], im: &mut [f32]) {
    let half = re.len() - 1;
    debug_assert!(half.is_power_of_two() && half >= 2 && 2 * half <= FFT_SIZE);
    debug_assert!(im.len() == half + 1 && x.len() <= 2 * half);
    let pairs = x.len().div_ceil(2);
    let mut copies = 1;
    while 2 * copies * pairs <= half && copies < half {
        copies *= 2;
    }
    {
        let (re, im) = (&mut re[..half], &mut im[..half]);
        // The transform takes its input in bit-reversed order.
        let shift = usize::BITS - half.trailing_zeros();
        for (group, (re, im)) in re
            .chunks_exact_mut(copies)
            .zip(im.chunks_exact_mut(copies))
            .enumerate()
        {
            let pair = (group * copies).reverse_bits() >> shift;
            re.fill(x.get(2 * pair).copied().unwrap_or(0.0));
            im.fill(x.get(2 * pair + 1).copied().unwrap_or(0.0));
        }
        let mut len = 2 * copies;
        while 2 * len <= half {
            two_stages(re, im, len);
            len *= 4;
        }
        if len == half {
            last_stage(re, im);
        }
    }

    separate(re, im);
}

/// The last step of [`real_fft`]: tells the even samples' spectrum from the
/// odd ones' and joins them, two bins at a time, `k` and its mirror `M − k`.
fn separate(re: &mut [f32], im: &mut [f32]) {
    let half = re.len() - 1;
    let middle = half / 2;
    let (cos, sin) = stage_turns(2 * half);
    let (even, odd) = (re[0], im[0]);
    (re[0], im[0]) = (even + odd, 0.0);
    (re[half], im[half]) = (even - odd, 0.0);
    // The middle bin is its own mirror.
    (re[middle], im[middle]) = (
        re[middle] + cos[middle] * im[middle],
        sin[middle] * im[middle],
    );
    let (re_near, re_far) = re.split_at_mut(middle + 1);
    let (im_near, im_far) = im.split_at_mut(middle + 1);
    separate_pairs(
        &mut re_near[1..middle],
        &mut im_near[1..middle],
        &mut re_far[..middle - 1],
        &mut im_far[..middle - 1],
        &cos[1..],
        &sin[1..],
    );
}

/// [`separate`] for the bins on either side of the middle. The far ones pair
/// up with the near ones from their other end. `cos` and `sin` are the
/// rotation factors from bin 1 on.
///
/// Each slice is an argument of its own, which tells the compiler that they
/// don't overlap; otherwise it works through the bins one at a time.
fn separate_pairs(
    re_near: &mut [f32],
    im_near: &mut [f32],
    re_far: &mut [f32],
    im_far: &mut [f32],
    cos: &[f32],
    sin: &[f32],
) {
    let n = re_near.len();
    let (im_near, re_far, im_far) = (&mut im_near[..n], &mut re_far[..n], &mut im_far[..n]);
    let (cos_near, sin_near) = (&cos[..n], &sin[..n]);
    let (cos_far, sin_far) = (&cos[n + 1..][..n], &sin[n + 1..][..n]);
    for k in 0..n {
        let mirror = n - 1 - k;
        let (re_k, im_k) = (re_near[k], im_near[k]);
        let (re_m, im_m) = (re_far[mirror], im_far[mirror]);
        let (even_re, even_im) = (half_sum(re_k, re_m), 0.5 * (im_k - im_m));
        let (odd_re, odd_im) = (half_sum(im_k, im_m), 0.5 * (re_m - re_k));
        let (cos, sin) = (cos_far[mirror], sin_far[mirror]);
        re_far[mirror] = even_re + (cos * odd_re + sin * odd_im);
        im_far[mirror] = -even_im + (sin * odd_re - cos * odd_im);
        let (cos, sin) = (cos_near[k], sin_near[k]);
        re_near[k] = even_re + (cos * odd_re - sin * odd_im);
        im_near[k] = even_im + (sin * odd_re + cos * odd_im);
    }
}

/// `(a + b) / 2`. `f32::midpoint` gives the same number for any sample, but
/// goes through `f64`, which is slower.
#[allow(clippy::manual_midpoint)]
fn half_sum(a: f32, b: f32) -> f32 {
    0.5 * (a + b)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::f64::consts::PI as PI64;

    /// The table's rotation factors match the formula they stand for.
    #[test]
    fn stage_turns_match_their_formula() {
        let mut len = 2;
        while len <= FFT_SIZE {
            let (cos, sin) = stage_turns(len);
            assert_eq!((cos.len(), sin.len()), (len / 2, len / 2));
            for (k, (&c, &s)) in cos.iter().zip(sin).enumerate() {
                let angle = -2.0 * PI64 * k as f64 / len as f64;
                let error = (f64::from(c) - angle.cos()).hypot(f64::from(s) - angle.sin());
                assert!(error < 1e-5, "turn {k} of {len}: off by {error:e}");
            }
            len *= 2;
        }
    }

    /// The transform matches a direct one in `f64`, with no padding, a little
    /// or a lot. The lengths used are the decoder's envelope (11 of 512) and
    /// the encoder's windows (320 of 512, 320 and 400 of 2,048).
    #[test]
    fn real_fft_matches_a_direct_transform() {
        for (used, n) in [
            (4_usize, 4_usize),
            (1, 4),
            (1, 16),
            (16, 16),
            (15, 32),
            (11, 512),
            (320, 512),
            (512, 512),
            (320, FFT_SIZE),
            (400, FFT_SIZE),
            (FFT_SIZE, FFT_SIZE),
        ] {
            let x: Vec<f32> = (0..used)
                .map(|i| ((i * i) as f32 * 0.7).sin() + 0.1)
                .collect();
            let half = n / 2;
            // Whatever the buffers held before must not matter.
            let mut re = vec![f32::NAN; half + 1];
            let mut im = vec![f32::NAN; half + 1];
            real_fft(&x, &mut re, &mut im);
            let (mut signal, mut error) = (0.0_f64, 0.0_f64);
            for k in 0..=half {
                let (mut want_re, mut want_im) = (0.0_f64, 0.0_f64);
                for (i, &v) in x.iter().enumerate() {
                    let angle = -2.0 * PI64 * ((i * k) % n) as f64 / n as f64;
                    want_re += f64::from(v) * angle.cos();
                    want_im += f64::from(v) * angle.sin();
                }
                signal += want_re.powi(2) + want_im.powi(2);
                error += (want_re - f64::from(re[k])).powi(2);
                error += (want_im - f64::from(im[k])).powi(2);
            }
            let snr = 10.0 * (signal / error.max(1e-30)).log10();
            assert!(
                snr >= 90.0,
                "{used} of {n} points: error only {snr:.1} dB down"
            );
        }
    }
}
