// astar-codec2 — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE
// and LICENSE-EXCEPTIONS.md (Section 7 App Store distribution exception).

//! The decoder's sum of harmonics: cosine waves at whole multiples of the
//! pitch, added up for one 160-sample step of sound.

use std::f32::consts::PI;

use crate::quant::WO_MIN;
use crate::synth::{FRAME_SAMPLES, SUBFRAME_SAMPLES};

/// Number of harmonics of `wo` strictly below Nyquist (π rad/sample).
///
/// At the longest period, 160 samples, that is 79 harmonics, as the
/// reference's pitch sweep measured (`floor` gave 80, the last at π).
pub(crate) fn harmonic_count(wo: f32) -> usize {
    ((PI / wo).ceil() as usize).saturating_sub(1).clamp(1, 80)
}

/// Fills `cos` and `sin` with the cosine and sine of `first + i·step`, for
/// `i = 0, 1, 2, …`.
///
/// It works by doubling: turning the first 1, 2, 4, … entries by 1, 2, 4, …
/// steps gives the next 1, 2, 4, …. So 80 entries take 8 calls to `sin_cos`
/// instead of 80, and each entry is at most 7 turns from an exact one, which
/// keeps the rounding error small.
///
/// The two slices must be the same length and not empty.
pub(crate) fn fill_turns(first: f32, step: f32, cos: &mut [f32], sin: &mut [f32]) {
    let n = cos.len();
    debug_assert!(
        n > 0 && sin.len() == n,
        "{n} cosines and {} sines asked for",
        sin.len()
    );
    // Finding both places before working out the values keeps the sine and
    // the cosine one library call. With a bounds check between them the
    // compiler may make two calls, which can round differently (seen on
    // arm64).
    let (Some(sin_0), Some(cos_0)) = (sin.first_mut(), cos.first_mut()) else {
        return;
    };
    (*sin_0, *cos_0) = first.sin_cos();
    let mut done = 1;
    while done < n {
        let (turn_sin, turn_cos) = (done as f32 * step).sin_cos();
        let (cos_done, cos_next) = cos.split_at_mut(done);
        let (sin_done, sin_next) = sin.split_at_mut(done);
        for (((c, s), c0), s0) in cos_next
            .iter_mut()
            .zip(sin_next)
            .zip(cos_done)
            .zip(sin_done)
        {
            *c = *c0 * turn_cos - *s0 * turn_sin;
            *s = *c0 * turn_sin + *s0 * turn_cos;
        }
        done *= 2;
    }
}

/// The 160 samples `Σ amps·cos(m·(start + wo·n) + phase)` over the harmonics
/// `m = 1, 2, …`, before the window. Each harmonic's phase comes as its
/// cosine and sine. An unvoiced step's `wo` must be [`WO_MIN`].
///
/// Both sums below work outwards from the middle of the step, sample 79.5.
/// With the phase taken there, a harmonic is `a·cos θ − b·sin θ`, where `θ`
/// is `m·wo` times the distance from the middle. The cosine part is the same
/// on both sides of the middle and the sine part changes sign, so summing
/// the two parts separately gives two samples for the work of one.
pub(crate) fn harmonic_sum(
    amps: &[f32],
    cos_phases: &[f32],
    sin_phases: &[f32],
    start: f32,
    wo: f32,
    voiced: bool,
) -> [f32; FRAME_SAMPLES] {
    debug_assert!(
        voiced || wo.to_bits() == WO_MIN.to_bits(),
        "an unvoiced step's pitch must be WO_MIN, not {wo}"
    );
    let count = amps.len();
    let middle = start + wo * (0.5 * (FRAME_SAMPLES as f32 - 1.0));
    let mut turn_cos = [0.0_f32; 80];
    let mut turn_sin = [0.0_f32; 80];
    fill_turns(
        middle,
        middle,
        &mut turn_cos[..count],
        &mut turn_sin[..count],
    );
    let mut a = [0.0_f32; 80];
    let mut b = [0.0_f32; 80];
    for m in 0..count {
        a[m] = amps[m] * (cos_phases[m] * turn_cos[m] - sin_phases[m] * turn_sin[m]);
        b[m] = amps[m] * (cos_phases[m] * turn_sin[m] + sin_phases[m] * turn_cos[m]);
    }
    if voiced {
        voiced_sum(&a[..count], &b[..count], wo)
    } else {
        unvoiced_sum(&a[..count], &b[..count])
    }
}

/// Adds harmonic `m`'s two parts, `a·cos(m·w·x)` to `cos_sum` and
/// `b·sin(m·w·x)` to `sin_sum`, at `N` distances `x` from the middle, and
/// turns `cos` and `sin` from harmonic `m` on to the harmonic `step` turns
/// for.
///
/// This is the innermost loop of the decoder: a rotating pair per sample
/// instead of a cosine. A pair is turned at most 79 times before the next
/// step starts it afresh, so its error stays near 100 dB down.
#[inline]
fn add_harmonic<const N: usize>(
    (a, b): (f32, f32),
    (cos, sin): (&mut [f32; N], &mut [f32; N]),
    (step_cos, step_sin): (&[f32; N], &[f32; N]),
    (cos_sum, sin_sum): (&mut [f32; N], &mut [f32; N]),
) {
    for k in 0..N {
        let (c, s) = (cos[k], sin[k]);
        cos_sum[k] += a * c;
        sin_sum[k] += b * s;
        cos[k] = c * step_cos[k] - s * step_sin[k];
        sin[k] = c * step_sin[k] + s * step_cos[k];
    }
}

/// `Σ a·cos(m·wo·x) − b·sin(m·wo·x)` at the 160 distances `x` = −79.5 to
/// 79.5 from the middle of the step, for any pitch. Each half of the step is
/// [`SUBFRAME_SAMPLES`] long.
fn voiced_sum(a: &[f32], b: &[f32], wo: f32) -> [f32; FRAME_SAMPLES] {
    let mut step_cos = [0.0_f32; SUBFRAME_SAMPLES];
    let mut step_sin = [0.0_f32; SUBFRAME_SAMPLES];
    fill_turns(0.5 * wo, wo, &mut step_cos, &mut step_sin);
    let (mut cos, mut sin) = (step_cos, step_sin);
    let mut cos_sum = [0.0_f32; SUBFRAME_SAMPLES];
    let mut sin_sum = [0.0_f32; SUBFRAME_SAMPLES];
    for (&a, &b) in a.iter().zip(b) {
        add_harmonic(
            (a, b),
            (&mut cos, &mut sin),
            (&step_cos, &step_sin),
            (&mut cos_sum, &mut sin_sum),
        );
    }
    let mut out = [0.0_f32; FRAME_SAMPLES];
    for k in 0..SUBFRAME_SAMPLES {
        out[SUBFRAME_SAMPLES + k] = cos_sum[k] - sin_sum[k];
        out[SUBFRAME_SAMPLES - 1 - k] = cos_sum[k] + sin_sum[k];
    }
    out
}

/// The same sum as [`voiced_sum`] at the unvoiced pitch, [`WO_MIN`], which
/// repeats every 160 samples.
///
/// Half a repeat (80 samples) away, the even harmonics are the same and the
/// odd ones have the opposite sign. So the even and odd harmonics are summed
/// separately at 40 distances, and each distance gives four samples: either
/// side of the middle, and 80 samples back towards it from each.
fn unvoiced_sum(a: &[f32], b: &[f32]) -> [f32; FRAME_SAMPLES] {
    let mut step_cos = [0.0_f32; SUBFRAME_SAMPLES / 2];
    let mut step_sin = [0.0_f32; SUBFRAME_SAMPLES / 2];
    fill_turns(0.5 * WO_MIN, WO_MIN, &mut step_cos, &mut step_sin);
    let (mut cos, mut sin) = (step_cos, step_sin);
    // Index 0 holds the odd harmonics' sums, index 1 the even ones'.
    let mut cos_sums = [[0.0_f32; SUBFRAME_SAMPLES / 2]; 2];
    let mut sin_sums = [[0.0_f32; SUBFRAME_SAMPLES / 2]; 2];
    for (i, (&a, &b)) in a.iter().zip(b).enumerate() {
        add_harmonic(
            (a, b),
            (&mut cos, &mut sin),
            (&step_cos, &step_sin),
            (&mut cos_sums[i % 2], &mut sin_sums[i % 2]),
        );
    }
    let mut out = [0.0_f32; FRAME_SAMPLES];
    for k in 0..SUBFRAME_SAMPLES / 2 {
        let (cos_odd, cos_even) = (cos_sums[0][k], cos_sums[1][k]);
        let (sin_odd, sin_even) = (sin_sums[0][k], sin_sums[1][k]);
        let (cos_near, sin_near) = (cos_even + cos_odd, sin_even + sin_odd);
        let (cos_far, sin_far) = (cos_even - cos_odd, sin_even - sin_odd);
        out[SUBFRAME_SAMPLES + k] = cos_near - sin_near;
        out[SUBFRAME_SAMPLES - 1 - k] = cos_near + sin_near;
        out[k] = cos_far - sin_far;
        out[FRAME_SAMPLES - 1 - k] = cos_far + sin_far;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::quant::SAMPLE_RATE;
    use std::f64::consts::PI as PI64;

    /// Amplitudes and phases for `count` harmonics: a spectrum that falls
    /// with frequency, as speech does, and phases spread over the circle.
    fn test_harmonics(count: usize) -> (Vec<f32>, Vec<f32>) {
        let amps = (0..count).map(|m| 1000.0 / (m as f32 + 4.0)).collect();
        let phases = (0..count).map(|m| (m as f32 * 2.4) % (2.0 * PI)).collect();
        (amps, phases)
    }

    /// `Σ amps[m−1]·cos(m·(start + wo·n) + phases[m−1])` in `f64`, one
    /// cosine per harmonic per sample.
    fn direct_sum(amps: &[f32], phases: &[f32], start: f64, wo: f64) -> Vec<f64> {
        (0..FRAME_SAMPLES)
            .map(|n| {
                let ph = start + wo * n as f64;
                amps.iter()
                    .zip(phases)
                    .enumerate()
                    .map(|(i, (&a, &p))| f64::from(a) * ((i + 1) as f64 * ph + f64::from(p)).cos())
                    .sum()
            })
            .collect()
    }

    /// How far, in dB, `got`'s error lies below the signal `want`.
    fn snr_db(want: &[f64], got: &[f32]) -> f64 {
        assert_eq!(want.len(), got.len());
        let signal: f64 = want.iter().map(|x| x * x).sum();
        let error: f64 = want
            .iter()
            .zip(got)
            .map(|(w, g)| (w - f64::from(*g)).powi(2))
            .sum();
        10.0 * (signal / error.max(1e-30)).log10()
    }

    /// The harmonic sum's error is at least 60 dB below the signal.
    fn check_harmonic_sum(hz: f32, start: f32, voiced: bool) {
        let wo = if voiced {
            2.0 * PI * hz / SAMPLE_RATE
        } else {
            WO_MIN
        };
        let (amps, phases) = test_harmonics(harmonic_count(wo));
        let cos_sin: Vec<(f32, f32)> = phases.iter().map(|p| (p.cos(), p.sin())).collect();
        let (cos, sin): (Vec<f32>, Vec<f32>) = cos_sin.into_iter().unzip();
        let got = harmonic_sum(&amps, &cos, &sin, start, wo, voiced);
        let want = direct_sum(&amps, &phases, f64::from(start), f64::from(wo));
        let snr = snr_db(&want, &got);
        println!("{hz} Hz, start {start}, voiced {voiced}: {snr:.1} dB");
        assert!(
            snr >= 60.0,
            "{hz} Hz, start {start}, voiced {voiced}: error only {snr:.1} dB down"
        );
    }

    #[test]
    fn voiced_harmonic_sum_matches_a_direct_sum() {
        for hz in [50.0, 50.4, 101.0, 200.0, 399.0] {
            for start in [0.0, 6.2] {
                check_harmonic_sum(hz, start, true);
            }
        }
    }

    /// An unvoiced step always uses the 50 Hz pitch, whatever the frame's.
    #[test]
    fn unvoiced_harmonic_sum_matches_a_direct_sum() {
        for start in [0.0, 6.2] {
            check_harmonic_sum(50.0, start, false);
        }
    }

    /// The 50 Hz spacing repeats every 160 samples, which the unvoiced sum
    /// relies on.
    #[test]
    fn unvoiced_pitch_repeats_every_160_samples() {
        assert!((f64::from(WO_MIN) * FRAME_SAMPLES as f64 - 2.0 * PI64).abs() < 1e-6);
    }

    /// The unvoiced sum is only right at the 50 Hz pitch, so debug builds
    /// refuse any other.
    #[test]
    #[cfg(debug_assertions)]
    #[should_panic(expected = "an unvoiced step's pitch must be WO_MIN")]
    fn an_unvoiced_step_at_another_pitch_is_refused() {
        let _ = harmonic_sum(&[1.0], &[1.0], &[0.0], 0.0, 2.0 * WO_MIN, false);
    }
}
