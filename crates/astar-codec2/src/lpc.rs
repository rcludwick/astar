// astar-codec2 — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE
// and LICENSE-EXCEPTIONS.md (Section 7 App Store distribution exception).

//! 10th-order Linear Predictive Coding (LPC) and Line Spectrum Pair (LSP)
//! transforms implemented from standard signal-processing theory:
//!
//! - Hamming-windowed autocorrelation with lag-0 white-noise floor
//! - Levinson-Durbin recursion with mild bandwidth expansion
//! - Chebyshev-polynomial LPC -> LSP root finding
//! - Polynomial-product LSP -> LPC reconstruction
//! - Spectral envelope magnitude evaluation `|1 / A(e^{j w})|`
//!
//! Where `MIN_LSP_SEP`, `BW_EXPANSION` and the inline numerical guards come
//! from: `docs/measurements/parameters.md`.

use std::f32::consts::PI;
use std::sync::LazyLock;

/// LPC model order for Codec 2 `MODE_3200`.
pub const LPC_ORDER: usize = 10;

/// Minimum angular separation (radians) enforced between adjacent LSPs
/// (~12.7 Hz at 8 kHz, preventing pole collisions while preserving sharp
/// formants).
pub const MIN_LSP_SEP: f32 = 0.01;

/// Bandwidth expansion factor applied to LPC coefficients to keep all poles
/// strictly inside the unit circle.
const BW_EXPANSION: f32 = 0.994;

/// Steps from 0 to π in which [`lpc_to_lsp`] looks for roots.
const ROOT_STEPS: usize = 256;

/// The cosines of the ends of those steps, from 1 down to −1.
static ROOT_GRID: LazyLock<[f32; ROOT_STEPS + 1]> =
    LazyLock::new(|| std::array::from_fn(|step| (PI * (step as f32) / (ROOT_STEPS as f32)).cos()));

/// Computes 10th-order LPC coefficients `a[0..=10]` (`a[0] = 1.0`) from a
/// windowed speech segment using autocorrelation + Levinson-Durbin.
#[must_use]
pub fn analyze_lpc(samples: &[f32]) -> [f32; LPC_ORDER + 1] {
    analyze_lpc_with_residual(samples).0
}

/// Computes 10th-order LPC coefficients `a[0..=10]` (`a[0] = 1.0`) and the
/// normalized LPC prediction residual RMS energy from a Hann-windowed
/// speech segment using autocorrelation + Levinson-Durbin.
#[must_use]
pub fn analyze_lpc_with_residual(samples: &[f32]) -> ([f32; LPC_ORDER + 1], f32) {
    let mut windowed = vec![0.0_f64; samples.len()];
    let win_energy = fill_lpc_window(&mut windowed);
    for (w, &s) in windowed.iter_mut().zip(samples) {
        *w *= f64::from(s);
    }
    lpc_from_windowed(&windowed, win_energy)
}

/// Fills `window` with a Hann window of its length, and returns the window's
/// energy (the sum of its squares).
pub(crate) fn fill_lpc_window(window: &mut [f64]) -> f64 {
    let denom = window.len() as f64;
    let mut energy = 0.0;
    for (i, slot) in window.iter_mut().enumerate() {
        let w = 0.5 - 0.5 * (2.0 * std::f64::consts::PI * (i as f64) / denom).cos();
        *slot = w;
        energy += w * w;
    }
    energy
}

/// The LPC coefficients and residual of [`analyze_lpc_with_residual`], from a
/// segment that is already windowed, and the window's energy.
pub(crate) fn lpc_from_windowed(windowed: &[f64], win_energy: f64) -> ([f32; LPC_ORDER + 1], f32) {
    // All the lags are added up side by side. The first samples have no
    // partner at the longer lags.
    let mut r = [0.0_f64; LPC_ORDER + 1];
    for i in 0..windowed.len().min(LPC_ORDER) {
        for lag in 0..=i {
            r[lag] += windowed[i - lag] * windowed[i];
        }
    }
    for past in windowed.windows(LPC_ORDER + 1) {
        for lag in 0..=LPC_ORDER {
            r[lag] += past[LPC_ORDER - lag] * past[LPC_ORDER];
        }
    }

    // Tiny additive floor prevents division by zero on digital silence without
    // biasing high-frequency formant poles on active speech.
    r[0] += 1e-6;

    let mut a = [0.0_f64; LPC_ORDER + 1];
    a[0] = 1.0;
    let mut err = r[0];

    for m in 1..=LPC_ORDER {
        let mut acc = r[m];
        for j in 1..m {
            acc += a[j] * r[m - j];
        }
        let k = (-acc / err).clamp(-0.99999, 0.99999);
        let prev = a;
        a[m] = k;
        for j in 1..m {
            a[j] = prev[j] + k * prev[m - j];
        }
        err *= 1.0 - k * k;
        if err <= 1e-12 {
            break;
        }
    }

    // Mild bandwidth expansion guarantees strict minimum-phase stability.
    let mut af = [0.0_f32; LPC_ORDER + 1];
    af[0] = 1.0;
    let mut gamma = 1.0_f64;
    for m in 1..=LPC_ORDER {
        gamma *= f64::from(BW_EXPANSION);
        af[m] = (a[m] * gamma) as f32;
    }
    let residual_rms = if win_energy > 1e-6 {
        (err / win_energy).max(0.0).sqrt() as f32
    } else {
        0.0
    };
    (af, residual_rms)
}

/// Converts 10th-order LPC coefficients `a[0..=10]` (`a[0] = 1.0`) into 10
/// ordered Line Spectrum Pair frequencies in `(0, π)`.
#[must_use]
pub fn lpc_to_lsp(a: &[f32; LPC_ORDER + 1]) -> [f32; LPC_ORDER] {
    let half = LPC_ORDER / 2; // 5

    // Form symmetric P(z) = A(z) + z^{-(p+1)} A(z^{-1})
    // and antisymmetric Q(z) = A(z) - z^{-(p+1)} A(z^{-1}),
    // then factor out the trivial roots z = -1 from P and z = +1 from Q.
    let mut p_poly = [0.0_f32; LPC_ORDER / 2 + 1];
    let mut q_poly = [0.0_f32; LPC_ORDER / 2 + 1];
    p_poly[0] = 1.0;
    q_poly[0] = 1.0;
    for i in 1..=half {
        p_poly[i] = a[i] + a[LPC_ORDER + 1 - i] - p_poly[i - 1];
        q_poly[i] = a[i] - a[LPC_ORDER + 1 - i] + q_poly[i - 1];
    }

    // Evaluate F_p(x) and F_q(x) on x = cos(w) from x = +1 down to x = -1
    // (corresponding to w from 0 to pi) using Chebyshev recurrence.
    let mut lsps = default_lsps();
    let mut found = 0usize;
    let grid: &[f32; ROOT_STEPS + 1] = &ROOT_GRID;
    let p_grid = grid.map(|x| eval_chebyshev(&p_poly, x));
    let q_grid = grid.map(|x| eval_chebyshev(&q_poly, x));
    let mut x_prev = 1.0_f32;
    let mut use_p = true;
    let mut y_prev = p_grid[0];

    for step in 1..=ROOT_STEPS {
        if found >= LPC_ORDER {
            break;
        }
        let x_curr = grid[step];
        loop {
            if found >= LPC_ORDER {
                break;
            }
            let poly = if use_p { &p_poly } else { &q_poly };
            let y_curr = if use_p { p_grid[step] } else { q_grid[step] };
            if y_prev * y_curr <= 0.0 {
                let root_x = bisect_chebyshev(poly, x_prev, x_curr, y_prev);
                lsps[found] = root_x.clamp(-1.0, 1.0).acos();
                found += 1;
                use_p = !use_p;
                let next_poly = if use_p { &p_poly } else { &q_poly };
                x_prev = root_x;
                y_prev = eval_chebyshev(next_poly, x_prev);
            } else {
                x_prev = x_curr;
                y_prev = y_curr;
                break;
            }
        }
    }

    if found < LPC_ORDER {
        // Fallback: keep any found roots and fill remaining linearly, then stabilize.
        let fallback = default_lsps();
        lsps[found..LPC_ORDER].copy_from_slice(&fallback[found..LPC_ORDER]);
    }
    stabilize_lsps(&mut lsps);
    lsps
}

/// Reconstructs 10th-order LPC coefficients `a[0..=10]` (`a[0] = 1.0`) from 10
/// Line Spectrum Pair frequencies in `(0, π)`.
#[must_use]
pub fn lsp_to_lpc(lsps: &[f32; LPC_ORDER]) -> [f32; LPC_ORDER + 1] {
    let mut safe = *lsps;
    stabilize_lsps(&mut safe);

    let half = LPC_ORDER / 2;
    let mut f1 = [0.0_f32; LPC_ORDER + 1];
    let mut f2 = [0.0_f32; LPC_ORDER + 1];
    f1[0] = 1.0;
    f2[0] = 1.0;

    // Multiply (1 - 2 cos(w_i) z^{-1} + z^{-2}) for even (f1) and odd (f2) LSPs.
    for i in 0..half {
        let c1 = -2.0 * safe[2 * i].cos();
        let c2 = -2.0 * safe[2 * i + 1].cos();
        for j in (1..=2 * (i + 1)).rev() {
            f1[j] += c1 * f1[j - 1] + if j >= 2 { f1[j - 2] } else { 0.0 };
            f2[j] += c2 * f2[j - 1] + if j >= 2 { f2[j - 2] } else { 0.0 };
        }
    }

    // Re-introduce trivial roots (1 + z^{-1}) for P and (1 - z^{-1}) for Q,
    // and combine A(z) = 0.5 * (P(z) + Q(z)).
    let mut a = [0.0_f32; LPC_ORDER + 1];
    a[0] = 1.0;
    for k in 1..=LPC_ORDER {
        let p_k = f1[k] + f1[k - 1];
        let q_k = f2[k] - f2[k - 1];
        a[k] = f32::midpoint(p_k, q_k);
    }
    a
}

/// Enforces strict monotonic ordering and minimum separation of LSPs in `(0, π)`.
pub fn stabilize_lsps(lsps: &mut [f32; LPC_ORDER]) {
    lsps.sort_by(f32::total_cmp);
    lsps[0] = lsps[0].clamp(MIN_LSP_SEP, PI - (LPC_ORDER as f32) * MIN_LSP_SEP);
    for i in 1..LPC_ORDER {
        let lo = lsps[i - 1] + MIN_LSP_SEP;
        let hi = PI - ((LPC_ORDER - i) as f32) * MIN_LSP_SEP;
        lsps[i] = lsps[i].clamp(lo, hi.max(lo));
    }
}

/// Evaluates the all-pole LPC frequency response `1 / A(e^{j w})` at angular
/// frequency `w` (radians/sample), returning `(magnitude, minimum_phase_rad)`.
#[must_use]
pub fn lpc_response(a: &[f32; LPC_ORDER + 1], w: f32) -> (f32, f32) {
    let mut re = a[0];
    let mut im = 0.0_f32;
    for (k, &ak) in a.iter().enumerate().skip(1) {
        let angle = (k as f32) * w;
        let (sn, cs) = angle.sin_cos();
        re += ak * cs;
        im -= ak * sn;
    }
    let denom = (re * re + im * im).sqrt().max(1e-4);
    (1.0 / denom, -im.atan2(re))
}

/// Evaluates the all-pole LPC magnitude response `|1 / A(e^{j w})|` at angular
/// frequency `w` (radians/sample).
#[must_use]
pub fn lpc_magnitude(a: &[f32; LPC_ORDER + 1], w: f32) -> f32 {
    lpc_response(a, w).0
}

/// Evenly spaced neutral LSPs representing a flat spectrum.
#[must_use]
pub fn default_lsps() -> [f32; LPC_ORDER] {
    let mut out = [0.0_f32; LPC_ORDER];
    for (i, slot) in out.iter_mut().enumerate() {
        *slot = PI * ((i + 1) as f32) / ((LPC_ORDER + 1) as f32);
    }
    out
}

/// Evaluates the Chebyshev series `2*c[0]*T_5(x) + ... + c[5]` via Clenshaw.
fn eval_chebyshev(c: &[f32; LPC_ORDER / 2 + 1], x: f32) -> f32 {
    let mut b1 = 0.0_f32;
    let mut b2 = 0.0_f32;
    let two_x = 2.0 * x;
    for &coeff in &c[..LPC_ORDER / 2] {
        let b0 = two_x * b1 - b2 + coeff;
        b2 = b1;
        b1 = b0;
    }
    x * b1 - b2 + 0.5 * c[LPC_ORDER / 2]
}

/// Halves the interval from `lo` to `hi`, where the series `c` changes sign,
/// 16 times, and returns the middle of what is left. `y_lo` is the series at
/// `lo`.
///
/// Each halving needs the series at the middle, and waiting for one before
/// starting the next is slow. So the 15 points that the next four halvings
/// could need are worked out side by side, and then the halvings are done.
fn bisect_chebyshev(c: &[f32; LPC_ORDER / 2 + 1], mut lo: f32, mut hi: f32, mut y_lo: f32) -> f32 {
    for _ in 0..4 {
        let mut x = [lo; 17];
        x[16] = hi;
        for gap in [8, 4, 2, 1] {
            for i in (gap..16).step_by(2 * gap) {
                x[i] = f32::midpoint(x[i - gap], x[i + gap]);
            }
        }
        let y = x.map(|x| eval_chebyshev(c, x));
        let mut at = 0;
        for gap in [8, 4, 2, 1] {
            let y_mid = y[at + gap];
            if y_lo * y_mid <= 0.0 {
                continue; // the sign changes in the lower half
            }
            at += gap;
            y_lo = y_mid;
        }
        (lo, hi) = (x[at], x[at + 1]);
    }
    f32::midpoint(lo, hi)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lpc_lsp_lpc_round_trip_is_accurate() {
        // Synthesize a speech-like two-formant signal (500 Hz + 1500 Hz @ 8 kHz).
        let mut samples = [0.0_f32; 240];
        for (i, s) in samples.iter_mut().enumerate() {
            let t = (i as f32) / 8000.0;
            *s = 0.6 * (2.0 * PI * 500.0 * t).sin() + 0.35 * (2.0 * PI * 1500.0 * t).sin();
        }
        let a = analyze_lpc(&samples);
        let lsps = lpc_to_lsp(&a);

        // LSPs must be strictly increasing inside (0, pi).
        assert!(lsps[0] > 0.0);
        for pair in lsps.windows(2) {
            assert!(pair[1] > pair[0]);
        }
        assert!(lsps[LPC_ORDER - 1] < PI);

        let a_rec = lsp_to_lpc(&lsps);
        for i in 0..=LPC_ORDER {
            assert!(
                (a[i] - a_rec[i]).abs() < 1e-3,
                "coeff {i} mismatch: {} vs {}",
                a[i],
                a_rec[i]
            );
        }
    }

    /// The coefficients and the residual, worked out from lags added up side
    /// by side, solve the prediction equations of a direct autocorrelation.
    #[test]
    fn lpc_from_windowed_solves_the_normal_equations() {
        let mut windowed = [0.0_f64; 280];
        let energy = fill_lpc_window(&mut windowed);
        for (i, w) in windowed.iter_mut().enumerate() {
            let t = i as f64;
            *w *= (0.3 * t).sin() + 0.5 * (1.1 * t).sin() + 0.2 * (t * t).sin();
        }
        let r: Vec<f64> = (0..=LPC_ORDER)
            .map(|lag| {
                windowed
                    .iter()
                    .zip(&windowed[lag..])
                    .map(|(a, b)| a * b)
                    .sum()
            })
            .collect();
        let (a, residual) = lpc_from_windowed(&windowed, energy);
        // Undo the bandwidth expansion.
        let a: Vec<f64> = (0..)
            .zip(a)
            .map(|(k, a)| f64::from(a) / f64::from(BW_EXPANSION).powi(k))
            .collect();
        // The best predictor's error is uncorrelated with the past.
        for lag in 0..=LPC_ORDER {
            let left: f64 = (0..=LPC_ORDER).map(|k| a[k] * r[k.abs_diff(lag)]).sum();
            let want = if lag == 0 {
                f64::from(residual).powi(2) * energy
            } else {
                0.0
            };
            assert!(
                (left - want).abs() < 1e-5 * r[0],
                "lag {lag}: {left}, not {want}"
            );
        }
    }

    /// Doing four halvings at a time finds the same root as one at a time.
    #[test]
    fn bisection_matches_one_halving_at_a_time() {
        let c = [1.0_f32, -0.7, 0.3, 0.9, -1.1, 0.4];
        let mut roots = 0;
        for pair in ROOT_GRID.windows(2) {
            let (mut lo, mut hi) = (pair[0], pair[1]);
            let mut y_lo = eval_chebyshev(&c, lo);
            if y_lo * eval_chebyshev(&c, hi) > 0.0 {
                continue;
            }
            roots += 1;
            let got = bisect_chebyshev(&c, lo, hi, y_lo);
            for _ in 0..16 {
                let mid = f32::midpoint(lo, hi);
                let y_mid = eval_chebyshev(&c, mid);
                if y_lo * y_mid <= 0.0 {
                    hi = mid;
                } else {
                    (lo, y_lo) = (mid, y_mid);
                }
            }
            assert_eq!(got.to_bits(), f32::midpoint(lo, hi).to_bits());
        }
        assert!(roots > 0, "the series has no roots to find");
    }
}
