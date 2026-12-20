//! Scores that compare the vocoder with the reference, shared by the root
//! tests and by `tools/`.
//!
//! This file is compiled twice: as `common::metrics` in the root tests and as
//! `codec2_tools::metrics` through a `#[path]` include. So it is
//! self-contained: it names only `std` and `astar_codec2` items.
//!
//! **Frame alignment.** The signal scores cut both signals into whole
//! 160-sample frames from sample 0, over the shorter of the two lengths; a
//! trailing partial frame is ignored. No delay is searched for: callers line
//! the two signals up first, with [`best_delay`] when the delay is unknown.

use std::f64::consts::TAU;

/// Samples in one 20 ms frame at 8 kHz.
pub const FRAME: usize = 160;
/// Frames quieter than this RMS in both signals are skipped by [`lsd_db`]
/// and [`level_diff_db`].
pub const SILENCE_RMS: f64 = 30.0;

/// DFT length for [`lsd_db`]; each frame is zero-padded to it.
const DFT_LEN: usize = 256;
/// First and last DFT bins scored by [`lsd_db`] (about 300 to 3400 Hz).
const LSD_BINS: std::ops::RangeInclusive<usize> = 10..=108;
/// Power floor, in squared sample units, so silent bins have a finite log.
const POWER_FLOOR: f64 = 1e-3;
/// RMS floor for [`level_diff_db`], so a silent frame has a finite log.
const RMS_FLOOR: f64 = 1e-3;

/// Whole frames shared by both signals.
fn frame_pairs<'a>(a: &'a [i16], b: &'a [i16]) -> impl Iterator<Item = (&'a [i16], &'a [i16])> {
    let (fa, fb) = (a.as_chunks::<FRAME>().0, b.as_chunks::<FRAME>().0);
    fa.iter().zip(fb).map(|(x, y)| (x.as_slice(), y.as_slice()))
}

fn rms(frame: &[i16]) -> f64 {
    let sum: f64 = frame.iter().map(|&s| f64::from(s) * f64::from(s)).sum();
    (sum / frame.len() as f64).sqrt()
}

fn is_silent_in_both(fa: &[i16], fb: &[i16]) -> bool {
    rms(fa) < SILENCE_RMS && rms(fb) < SILENCE_RMS
}

/// Mean over frames of the RMS difference, in dB, between the two log power
/// spectra: Hann window, 256-point DFT, bins 10..=108 (about 300 to 3400 Hz).
///
/// The window is a periodic Hann of length 160; the frame is zero-padded to
/// 256 points. Frames silent in both signals are skipped. Returns 0.0 when no
/// frame is scored.
#[must_use]
pub fn lsd_db(a: &[i16], b: &[i16]) -> f64 {
    let window: Vec<f64> = (0..FRAME)
        .map(|n| 0.5 - 0.5 * (TAU * n as f64 / FRAME as f64).cos())
        .collect();
    // cos and sin of each scored bin at each sample, computed once.
    let basis: Vec<Vec<(f64, f64)>> = LSD_BINS
        .map(|k| {
            (0..FRAME)
                .map(|n| {
                    let phase = TAU * (k * n) as f64 / DFT_LEN as f64;
                    (phase.cos(), phase.sin())
                })
                .collect()
        })
        .collect();
    let log_power = |frame: &[i16]| -> Vec<f64> {
        basis
            .iter()
            .map(|row| {
                let (mut re, mut im) = (0.0, 0.0);
                for ((&s, &w), &(c, si)) in frame.iter().zip(&window).zip(row) {
                    let x = f64::from(s) * w;
                    re += x * c;
                    im -= x * si;
                }
                10.0 * (re * re + im * im + POWER_FLOOR).log10()
            })
            .collect()
    };

    let mut total = 0.0;
    let mut frames = 0usize;
    for (fa, fb) in frame_pairs(a, b) {
        if is_silent_in_both(fa, fb) {
            continue;
        }
        let (pa, pb) = (log_power(fa), log_power(fb));
        let mean_sq: f64 = pa
            .iter()
            .zip(&pb)
            .map(|(x, y)| (x - y) * (x - y))
            .sum::<f64>()
            / pa.len() as f64;
        total += mean_sq.sqrt();
        frames += 1;
    }
    if frames == 0 {
        0.0
    } else {
        total / frames as f64
    }
}

/// Mean over frames of 20*log10(rms(b)/rms(a)).
///
/// Frames silent in both signals are skipped; each RMS is floored at a tiny
/// value so a frame silent in only one signal gives a large but finite
/// difference. Returns 0.0 when no frame is scored.
#[must_use]
pub fn level_diff_db(a: &[i16], b: &[i16]) -> f64 {
    let mut total = 0.0;
    let mut frames = 0usize;
    for (fa, fb) in frame_pairs(a, b) {
        if is_silent_in_both(fa, fb) {
            continue;
        }
        total += 20.0 * (rms(fb).max(RMS_FLOOR) / rms(fa).max(RMS_FLOOR)).log10();
        frames += 1;
    }
    if frames == 0 {
        0.0
    } else {
        total / frames as f64
    }
}

/// Pearson correlation of the two per-frame RMS sequences.
///
/// Every shared whole frame is used, silent or not: the quiet stretches are
/// part of the envelope. Returns 0.0 when either sequence is constant or
/// there are fewer than two frames.
#[must_use]
pub fn envelope_corr(a: &[i16], b: &[i16]) -> f64 {
    let (ra, rb): (Vec<f64>, Vec<f64>) =
        frame_pairs(a, b).map(|(fa, fb)| (rms(fa), rms(fb))).unzip();
    let n = ra.len();
    if n < 2 {
        return 0.0;
    }
    let mean_a = ra.iter().sum::<f64>() / n as f64;
    let mean_b = rb.iter().sum::<f64>() / n as f64;
    let (mut cov, mut var_a, mut var_b) = (0.0, 0.0, 0.0);
    for (x, y) in ra.iter().zip(&rb) {
        let (dx, dy) = (x - mean_a, y - mean_b);
        cov += dx * dy;
        var_a += dx * dx;
        var_b += dy * dy;
    }
    if var_a == 0.0 || var_b == 0.0 {
        return 0.0;
    }
    cov / (var_a * var_b).sqrt()
}

/// Length, in samples, of the sliding window [`best_delay`] measures loudness
/// over (10 ms).
pub const DELAY_ENVELOPE_WINDOW: usize = 80;

/// Spacing, in samples, of the envelope points [`best_delay`] correlates.
const DELAY_ENVELOPE_HOP: usize = 4;

/// Fewest envelope points [`best_delay`] accepts for one lag (100 ms).
const DELAY_MIN_POINTS: usize = 200;

/// The delay of `test` behind `reference`: the lag `d` in `0..=max` for which
/// `test[d..]` best matches `reference`.
///
/// A vocoder keeps a signal's loudness and spectrum but not its waveform:
/// unvoiced sounds come out as new noise, and voiced ones with new phases.
/// So the waveforms themselves are not compared. Instead each signal's
/// loudness contour is taken: the RMS of a sliding 10 ms window
/// ([`DELAY_ENVELOPE_WINDOW`] samples), at every sample. For each lag `d`,
/// the Pearson correlation between `reference`'s contour at sample `n` and
/// `test`'s at `n + d` is taken over every 4th `n` the two share, and the lag
/// with the highest correlation wins. Every lag is tried at a one-sample
/// step, but the contour's smoothness sets the precision: about ±20 samples
/// on real codec output. Callers that need better refine the result with
/// [`refine_delay`].
///
/// A gain difference does not matter (the correlation is normalized). Ties
/// go to the smaller lag. Lags that leave fewer than 100 ms of contour to
/// compare, or where either contour is constant (silence), are skipped;
/// when every lag is skipped the result is 0.
#[must_use]
pub fn best_delay(reference: &[i16], test: &[i16], max: usize) -> usize {
    fn envelope(pcm: &[i16]) -> Vec<f64> {
        if pcm.len() < DELAY_ENVELOPE_WINDOW {
            return Vec::new();
        }
        let mut sums = Vec::with_capacity(pcm.len() + 1);
        sums.push(0.0_f64);
        for &s in pcm {
            let last = *sums.last().unwrap_or(&0.0);
            sums.push(last + f64::from(s) * f64::from(s));
        }
        (0..=pcm.len() - DELAY_ENVELOPE_WINDOW)
            .map(|n| {
                let energy = sums[n + DELAY_ENVELOPE_WINDOW] - sums[n];
                (energy.max(0.0) / DELAY_ENVELOPE_WINDOW as f64).sqrt()
            })
            .collect()
    }

    let (er, et) = (envelope(reference), envelope(test));
    let mut best = 0;
    let mut best_corr = f64::NEG_INFINITY;
    for d in 0..=max.min(et.len()) {
        let shared = er.len().min(et.len() - d);
        let points = shared.div_ceil(DELAY_ENVELOPE_HOP);
        if points < DELAY_MIN_POINTS {
            continue;
        }
        let pairs = || {
            (0..shared)
                .step_by(DELAY_ENVELOPE_HOP)
                .map(|n| (er[n], et[n + d]))
        };
        let (mut sum_a, mut sum_b) = (0.0, 0.0);
        for (a, b) in pairs() {
            sum_a += a;
            sum_b += b;
        }
        let (mean_a, mean_b) = (sum_a / points as f64, sum_b / points as f64);
        let (mut cov, mut var_a, mut var_b) = (0.0, 0.0, 0.0);
        for (a, b) in pairs() {
            let (da, db) = (a - mean_a, b - mean_b);
            cov += da * db;
            var_a += da * da;
            var_b += db * db;
        }
        if var_a <= 0.0 || var_b <= 0.0 {
            continue;
        }
        let corr = cov / (var_a * var_b).sqrt();
        if corr > best_corr {
            best_corr = corr;
            best = d;
        }
    }
    best
}

/// The two signals lined up for a signed `delay`: for `delay >= 0`, `test`
/// is shifted left by `delay` (it lags); for `delay < 0`, `reference` is
/// shifted left by `-delay` (the test signal leads). A shift past the end
/// leaves an empty slice.
#[must_use]
pub fn aligned<'a>(reference: &'a [i16], test: &'a [i16], delay: i64) -> (&'a [i16], &'a [i16]) {
    let shift = usize::try_from(delay.unsigned_abs()).unwrap_or(usize::MAX);
    if delay >= 0 {
        (reference, test.get(shift..).unwrap_or_default())
    } else {
        (reference.get(shift..).unwrap_or_default(), test)
    }
}

/// Refines a delay: the lag within `radius` samples of `coarse` (signed, as
/// in [`aligned`]) at which [`lsd_db`] of the aligned signals is lowest.
///
/// [`best_delay`] matches loudness contours, which pins the delay down only
/// to about ±20 samples on vocoded speech; a few samples' error shows up in
/// [`lsd_db`]. This step tries every lag in `coarse - radius ..= coarse +
/// radius` and keeps the one with the lowest LSD. Ties go to the lag nearest
/// `coarse`, then to the smaller lag. Lags that leave no whole frame to
/// compare are skipped; when every lag is skipped, `coarse` is returned.
#[must_use]
pub fn refine_delay(reference: &[i16], test: &[i16], coarse: i64, radius: usize) -> i64 {
    let radius = i64::try_from(radius).unwrap_or(i64::MAX);
    let mut best = coarse;
    let mut best_key = (f64::INFINITY, u64::MAX, i64::MAX);
    for lag in coarse.saturating_sub(radius)..=coarse.saturating_add(radius) {
        let (a, b) = aligned(reference, test, lag);
        if a.len().min(b.len()) < FRAME {
            continue;
        }
        let lsd = lsd_db(a, b);
        let key = (lsd, lag.abs_diff(coarse), lag);
        let order = key.0.total_cmp(&best_key.0).then(key.1.cmp(&best_key.1));
        if order.then(key.2.cmp(&best_key.2)).is_lt() {
            best_key = key;
            best = lag;
        }
    }
    best
}

/// Period of a steady signal in samples: autocorrelation peak in 20..=160,
/// refined by parabolic interpolation, over the whole slice.
///
/// The mean is removed first and the autocorrelation is unnormalized, so its
/// natural taper favors the shortest lag among equal peaks (the true period
/// over its multiples). A peak at either end of the range is returned
/// without refinement. Returns `None` when the slice is no longer than the
/// largest lag or the best autocorrelation is not positive.
#[must_use]
pub fn steady_period(pcm: &[i16]) -> Option<f64> {
    const MIN_LAG: usize = 20;
    const MAX_LAG: usize = 160;
    if pcm.len() <= MAX_LAG {
        return None;
    }
    let mean = pcm.iter().map(|&s| f64::from(s)).sum::<f64>() / pcm.len() as f64;
    let x: Vec<f64> = pcm.iter().map(|&s| f64::from(s) - mean).collect();
    let r = |lag: usize| -> f64 { x.iter().zip(&x[lag..]).map(|(p, q)| p * q).sum() };
    let corr: Vec<f64> = (MIN_LAG..=MAX_LAG).map(r).collect();
    let (best, &peak) = corr
        .iter()
        .enumerate()
        .fold((0, &f64::NEG_INFINITY), |acc, (i, v)| {
            if *v > *acc.1 { (i, v) } else { acc }
        });
    if peak <= 0.0 {
        return None;
    }
    let lag = (MIN_LAG + best) as f64;
    if best == 0 || best == corr.len() - 1 {
        return Some(lag);
    }
    let (left, right) = (corr[best - 1], corr[best + 1]);
    let denom = left - 2.0 * peak + right;
    if denom == 0.0 {
        return Some(lag);
    }
    Some(lag + 0.5 * (left - right) / denom)
}

/// How strongly a steady signal repeats after `lag` samples: the
/// normalized autocorrelation (mean removed, `-1.0..=1.0`) at the whole lag
/// on either side of `lag`, whichever is larger. Returns 0.0 when the slice
/// is too short or silent.
#[must_use]
pub fn periodicity(pcm: &[i16], lag: f64) -> f64 {
    let mean = pcm.iter().map(|&s| f64::from(s)).sum::<f64>() / pcm.len().max(1) as f64;
    let x: Vec<f64> = pcm.iter().map(|&s| f64::from(s) - mean).collect();
    let at = |l: usize| -> f64 {
        if l == 0 || l >= x.len() {
            return 0.0;
        }
        let (a, b) = (&x[..x.len() - l], &x[l..]);
        let cross: f64 = a.iter().zip(b).map(|(p, q)| p * q).sum();
        let ea: f64 = a.iter().map(|p| p * p).sum();
        let eb: f64 = b.iter().map(|q| q * q).sum();
        if ea == 0.0 || eb == 0.0 {
            0.0
        } else {
            cross / (ea * eb).sqrt()
        }
    };
    let lag = lag.max(0.0);
    at(lag.floor() as usize).max(at(lag.ceil() as usize))
}

/// [`periodicity`] at the expected period that counts as a clear period.
pub const CLEAR_PERIODICITY: f64 = 0.8;

/// [`periodicity`] at a half or a third of the expected period at or above
/// which the signal counts as pitched higher than expected.
pub const SUB_PERIODICITY: f64 = 0.5;

/// Whether a steady signal has a clear period of `period` samples:
/// [`periodicity`] at `period` is at least [`CLEAR_PERIODICITY`], and at
/// `period / 2` and `period / 3` it is below [`SUB_PERIODICITY`].
///
/// The first part rejects weakly periodic signals. A sum of harmonics whose
/// phases change every few milliseconds (the way unvoiced speech is often
/// synthesised) still repeats a little after `period`, but only weakly.
///
/// The second part rejects signals pitched higher than expected. A signal
/// whose period is `period / 2` or `period / 3` repeats after `period` too,
/// but it also repeats after its own, shorter period; a signal truly at
/// `period` does not.
///
/// [`steady_period`] is deliberately not used: when the period is not a
/// whole number of samples, its peak can land on any multiple of the
/// period (2× and 4× have been seen), whichever is nearest a whole lag.
#[must_use]
pub fn has_clear_period(pcm: &[i16], period: f64) -> bool {
    periodicity(pcm, period) >= CLEAR_PERIODICITY
        && [2.0, 3.0]
            .iter()
            .all(|k| periodicity(pcm, period / k) < SUB_PERIODICITY)
}

/// Longest lag [`fundamental_period`] searches, in samples.
pub const FUNDAMENTAL_MAX_LAG: usize = 400;

/// The fundamental period of a steady signal in samples: the true period,
/// not whichever multiple of it the autocorrelation peaks at.
///
/// It works in two steps.
///
/// 1. **Find the strongest repeat.** The autocorrelation (mean removed,
///    unnormalized) is searched from the first lag where it drops to zero
///    or below, up to [`FUNDAMENTAL_MAX_LAG`]. Its highest point is refined
///    by parabolic interpolation. When the period is not a whole number of
///    samples, this peak often sits at 2, 3 or 4 periods, whichever is
///    nearest a whole lag (see [`has_clear_period`]).
/// 2. **Divide it down.** For k from the largest that keeps peak / k at or
///    above that first zero lag, down to 1, the candidate is peak / k. The
///    first candidate after which the signal repeats at all clearly
///    ([`periodicity`] at least [`SUB_PERIODICITY`], the level at which
///    [`has_clear_period`] calls a signal pitched higher) is the answer.
///    A fraction of the true period repeats weakly or not at all.
///
/// No period can be shorter than that first zero lag: with the mean
/// removed, the autocorrelation averages zero over one period, so it drops
/// to zero or below somewhere inside the first period.
///
/// Dividing the refined peak keeps its precision: an error of a tenth of a
/// sample at 4 periods is a fortieth of a sample per period.
///
/// One failure is silent. If a signal truly at period P repeats at P/2
/// with [`periodicity`] of at least [`SUB_PERIODICITY`] there (as with a
/// very strong second harmonic), step 2 returns P/2. When that periodicity
/// is also at least [`CLEAR_PERIODICITY`], [`has_clear_period`] at P/2
/// passes too, since it only checks P/2 itself and shorter periods, so the
/// wrong answer goes unflagged.
///
/// Returns `None` when the slice is no longer than twice the largest lag,
/// the autocorrelation never drops to zero, its best value is not positive,
/// or the best value is at [`FUNDAMENTAL_MAX_LAG`] itself (the period may
/// lie past the search, and no value is better than a wrong one).
#[must_use]
pub fn fundamental_period(pcm: &[i16]) -> Option<f64> {
    if pcm.len() <= 2 * FUNDAMENTAL_MAX_LAG {
        return None;
    }
    let mean = pcm.iter().map(|&s| f64::from(s)).sum::<f64>() / pcm.len() as f64;
    let x: Vec<f64> = pcm.iter().map(|&s| f64::from(s) - mean).collect();
    let corr: Vec<f64> = (0..=FUNDAMENTAL_MAX_LAG)
        .map(|lag| x.iter().zip(&x[lag..]).map(|(p, q)| p * q).sum())
        .collect();
    let start = (1..corr.len()).find(|&lag| corr[lag] <= 0.0)?;
    let mut best = start;
    for lag in start..corr.len() {
        if corr[lag] > corr[best] {
            best = lag;
        }
    }
    let peak = corr[best];
    if peak <= 0.0 || best == FUNDAMENTAL_MAX_LAG {
        return None;
    }
    // corr[start] <= 0 < peak, so best > start and both neighbours exist.
    let (left, right) = (corr[best - 1], corr[best + 1]);
    let denom = left - 2.0 * peak + right;
    let lag = if denom == 0.0 {
        best as f64
    } else {
        best as f64 + 0.5 * (left - right) / denom
    };
    let k_max = (lag / start as f64).floor().max(1.0) as usize;
    let k = (1..=k_max)
        .rev()
        .find(|&k| periodicity(pcm, lag / k as f64) >= SUB_PERIODICITY)
        .unwrap_or(1);
    Some(lag / k as f64)
}

/// Pitch and voicing agreement between two frame tracks.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PitchVoicing {
    /// Share of frames both call voiced whose periods differ by more than 20%.
    pub gross_pitch_error: f64,
    /// Share of the reference's voiced frames that `test` calls unvoiced.
    pub voiced_as_unvoiced: f64,
    /// Share of the reference's unvoiced frames that `test` calls voiced.
    pub unvoiced_as_voiced: f64,
    /// Frame pairs compared at the chosen offset.
    pub frames: usize,
    /// The chosen shift: `reference[i]` is compared with `test[i + offset]`.
    pub offset: i32,
    /// Frames both call voiced whose periods differ by more than 20%
    /// (the numerator of `gross_pitch_error`).
    pub gross_count: usize,
    /// Frames both call voiced (the denominator of `gross_pitch_error`).
    pub both_voiced: usize,
    /// The reference's voiced frames `test` calls unvoiced.
    pub voiced_as_unvoiced_count: usize,
    /// The reference's voiced frames (the denominator of
    /// `voiced_as_unvoiced`).
    pub ref_voiced: usize,
    /// The reference's unvoiced frames `test` calls voiced.
    pub unvoiced_as_voiced_count: usize,
    /// The reference's unvoiced frames (the denominator of
    /// `unvoiced_as_voiced`).
    pub ref_unvoiced: usize,
}

fn is_voiced(f: &astar_codec2::FrameParams) -> bool {
    f.voiced[0] || f.voiced[1]
}

/// The frame pairs `(reference[i], test[i + offset])` that both exist.
fn shifted_pairs<'a>(
    reference: &'a [astar_codec2::FrameParams],
    test: &'a [astar_codec2::FrameParams],
    offset: i32,
) -> impl Iterator<Item = (&'a astar_codec2::FrameParams, &'a astar_codec2::FrameParams)> {
    let skip_ref = usize::try_from(-offset).unwrap_or(0);
    let skip_test = usize::try_from(offset).unwrap_or(0);
    reference
        .iter()
        .skip(skip_ref)
        .zip(test.iter().skip(skip_test))
}

/// Compares pitch and voicing fields frame by frame. `test` is shifted by
/// each offset in -2..=2 frames and the offset with the fewest voicing
/// disagreements is used and reported. A gross pitch error is a frame both
/// call voiced where the periods differ by more than 20%.
///
/// A frame counts as voiced when either `voiced` flag is set. Disagreements
/// are raw counts. Ties go to the smallest |offset|, and between -1 and +1
/// (or -2 and +2) to the negative one. The period is 2π/`wo`; "differ by
/// more than 20%" is relative to the reference's period, and a non-finite
/// period on either side counts as a gross error. Each share is 0.0 when its
/// denominator is zero.
#[must_use]
pub fn pitch_voicing(
    reference: &[astar_codec2::FrameParams],
    test: &[astar_codec2::FrameParams],
) -> PitchVoicing {
    let disagreements = |offset: i32| {
        shifted_pairs(reference, test, offset)
            .filter(|(r, t)| is_voiced(r) != is_voiced(t))
            .count()
    };
    let mut offset = 0;
    let mut fewest = disagreements(0);
    for candidate in [-1, 1, -2, 2] {
        let d = disagreements(candidate);
        if d < fewest {
            fewest = d;
            offset = candidate;
        }
    }

    let period = |f: &astar_codec2::FrameParams| f64::from(std::f32::consts::TAU / f.wo);
    let (mut frames, mut ref_voiced, mut ref_unvoiced, mut both_voiced) = (0, 0, 0, 0);
    let (mut gross, mut v_as_uv, mut uv_as_v) = (0, 0, 0);
    for (r, t) in shifted_pairs(reference, test, offset) {
        frames += 1;
        match (is_voiced(r), is_voiced(t)) {
            (true, true) => {
                ref_voiced += 1;
                both_voiced += 1;
                let (pr, pt) = (period(r), period(t));
                let close = pr.is_finite() && pt.is_finite() && (pt - pr).abs() <= 0.2 * pr;
                if !close {
                    gross += 1;
                }
            }
            (true, false) => {
                ref_voiced += 1;
                v_as_uv += 1;
            }
            (false, true) => {
                ref_unvoiced += 1;
                uv_as_v += 1;
            }
            (false, false) => ref_unvoiced += 1,
        }
    }
    let share = |n: usize, d: usize| if d == 0 { 0.0 } else { n as f64 / d as f64 };
    PitchVoicing {
        gross_pitch_error: share(gross, both_voiced),
        voiced_as_unvoiced: share(v_as_uv, ref_voiced),
        unvoiced_as_voiced: share(uv_as_v, ref_unvoiced),
        frames,
        offset,
        gross_count: gross,
        both_voiced,
        voiced_as_unvoiced_count: v_as_uv,
        ref_voiced,
        unvoiced_as_voiced_count: uv_as_v,
        ref_unvoiced,
    }
}

/// The 10 line spectral frequencies, in Hz, of a 10th-order all-pole fit to
/// a steady signal.
///
/// The fit is the autocorrelation method over the whole slice: the slice is
/// Hann-windowed, its autocorrelation up to lag 10 is taken in `f64`, and
/// the Levinson-Durbin recursion gives the predictor. Unlike the crate's own
/// `lpc::analyze_lpc`, no bandwidth expansion is applied, so a known filter
/// is recovered without bias. The predictor is turned into frequencies by
/// the crate's `lpc::lpc_to_lsp`.
///
/// On a pulse train with a 160-sample period through a known filter it is
/// within a few hertz of the true values (see `tests/metrics.rs`).
#[must_use]
pub fn measured_lsps_hz(pcm: &[i16]) -> [f64; 10] {
    use astar_codec2::lpc::{LPC_ORDER, lpc_to_lsp};
    let len = pcm.len() as f64;
    let windowed: Vec<f64> = pcm
        .iter()
        .enumerate()
        .map(|(i, &s)| f64::from(s) * (0.5 - 0.5 * (TAU * i as f64 / len).cos()))
        .collect();
    let mut acf = [0.0_f64; LPC_ORDER + 1];
    for (lag, slot) in acf.iter_mut().enumerate() {
        *slot = windowed
            .iter()
            .zip(windowed.iter().skip(lag))
            .map(|(a, b)| a * b)
            .sum();
    }
    // A floor so digital silence still gives a finite fit.
    acf[0] = acf[0].max(1e-9) * (1.0 + 1e-9);
    let mut pred = [0.0_f64; LPC_ORDER + 1];
    pred[0] = 1.0;
    let mut err = acf[0];
    for m in 1..=LPC_ORDER {
        let acc: f64 = acf[m] + (1..m).map(|j| pred[j] * acf[m - j]).sum::<f64>();
        let k = -acc / err;
        let last = pred;
        pred[m] = k;
        for j in 1..m {
            pred[j] = last[j] + k * last[m - j];
        }
        err *= 1.0 - k * k;
    }
    let af: [f32; LPC_ORDER + 1] = pred.map(|v| v as f32);
    lpc_to_lsp(&af).map(|w| f64::from(w) * 8000.0 / TAU)
}
