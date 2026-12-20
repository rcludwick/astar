//! The comparison scores in `tests/common/metrics.rs`, checked on synthetic
//! signals whose right answers are known.

mod common;

use std::f32::consts::TAU;

use astar_codec2::FrameParams;
use common::XorShift64;
use common::metrics::{
    aligned, best_delay, fundamental_period, has_clear_period, level_diff_db, lsd_db,
    measured_lsps_hz, periodicity, pitch_voicing, refine_delay, steady_period,
};

/// White noise, uniform in `-amp..=amp`, `frames` whole frames long.
fn noise(frames: usize, amp: i32, seed: u64) -> Vec<i16> {
    let mut rng = XorShift64(seed);
    let span = (2 * amp + 1) as u64;
    (0..frames * 160)
        .map(|_| (i64::try_from(rng.next_u64() % span).unwrap() - i64::from(amp)) as i16)
        .collect()
}

/// A unit-free pulse train with pulses at the given positions.
fn pulses(len: usize, positions: impl Iterator<Item = usize>) -> Vec<i16> {
    let mut pcm = vec![0i16; len];
    for p in positions.take_while(|&p| p < len) {
        pcm[p] = 10_000;
    }
    pcm
}

fn frame(voiced: bool, period: f32) -> FrameParams {
    FrameParams {
        voiced: [voiced, voiced],
        wo: TAU / period,
        energy: 1.0,
        lsps: [0.0; 10],
    }
}

#[test]
fn lsd_of_identical_signals_is_zero() {
    let x = noise(50, 3000, 0x1234_5678);
    assert!(lsd_db(&x, &x) < 1e-9);
}

#[test]
fn lsd_sees_a_tilt() {
    let x = noise(50, 3000, 0x9abc_def0);
    let y: Vec<i16> = (0..x.len())
        .map(|n| {
            let prev = if n == 0 { 0.0 } else { f64::from(x[n - 1]) };
            (f64::from(x[n]) - 0.9 * prev).round() as i16
        })
        .collect();
    let lsd = lsd_db(&x, &y);
    assert!(lsd > 3.0, "lsd {lsd}");
}

#[test]
fn level_diff_of_half_amplitude() {
    let a = noise(50, 8000, 0x0bad_cafe);
    let b: Vec<i16> = a.iter().map(|&s| s / 2).collect();
    let d = level_diff_db(&a, &b);
    assert!((d + 6.02).abs() < 0.05, "level diff {d}");
}

#[test]
fn steady_period_of_a_pulse_train() {
    let pcm = pulses(8000, (0..).map(|k| k * 57));
    let p = steady_period(&pcm).expect("a period");
    assert!((p - 57.0).abs() < 0.05, "period {p}");

    // Alternate gaps of 100 and 101 samples: 201 samples per two pulses.
    let pcm = pulses(8000, (0..).map(|k| (k / 2) * 201 + (k % 2) * 100));
    let p = steady_period(&pcm).expect("a period");
    assert!((p - 100.5).abs() < 0.2, "period {p}");
}

#[test]
fn clear_period_needs_a_strong_repeat() {
    // A sine with a period of 35.5 samples: strongly periodic.
    let sine: Vec<i16> = (0..4000)
        .map(|n| (8000.0 * (TAU * n as f32 / 35.5).sin()) as i16)
        .collect();
    assert!(periodicity(&sine, 35.5) > 0.95);
    assert!(has_clear_period(&sine, 35.5));
    assert!(!has_clear_period(&sine, 50.0));
    // White noise has no clear period.
    let n = noise(25, 5000, 7);
    assert!(periodicity(&n, 35.5) < 0.2);
    assert!(!has_clear_period(&n, 35.5));
}

/// Equal-amplitude cosine harmonics of a `period`-sample fundamental, every
/// harmonic below 4 kHz: a band-limited pulse train, like voiced output.
fn harmonics(len: usize, period: f32) -> Vec<i16> {
    let count = (period / 2.0).ceil() as usize - 1;
    (0..len)
        .map(|n| {
            let s: f32 = (1..=count)
                .map(|k| (TAU * k as f32 * n as f32 / period).cos())
                .sum();
            (20_000.0 * s / count as f32) as i16
        })
        .collect()
}

#[test]
fn clear_period_accepts_a_peak_at_four_periods() {
    // With a period of 24.73 samples, whole lag 99 sits nearer 4P (98.92)
    // than 25 does to P, so the autocorrelation peaks at 4P.
    let pcm = harmonics(4000, 24.73);
    let found = steady_period(&pcm).expect("a period");
    assert!((found - 4.0 * 24.73).abs() < 1.0, "peak at {found}");
    assert!(has_clear_period(&pcm, 24.73));
}

#[test]
fn clear_period_rejects_half_the_period() {
    // A signal at half the expected period repeats after the expected period
    // too, but it is an octave up, not the expected pitch.
    let sine: Vec<i16> = (0..4000)
        .map(|n| (8000.0 * (TAU * n as f32 / 17.78).sin()) as i16)
        .collect();
    assert!(!has_clear_period(&sine, 35.56));
    let pulses = harmonics(4000, 17.78);
    assert!(!has_clear_period(&pulses, 35.56));
    // A third of the period is an octave and a fifth up: also rejected.
    let third = harmonics(4000, 35.56 / 3.0);
    assert!(!has_clear_period(&third, 35.56));
}

#[test]
fn fundamental_is_found_where_the_peak_is_a_multiple() {
    // steady_period peaks at 4P here (see the test above); the fundamental
    // is P itself, to a small fraction of a sample.
    for period in [24.73_f32, 35.56, 57.0, 100.5] {
        let pcm = harmonics(4000, period);
        let found = fundamental_period(&pcm).expect("a period");
        let err = (found - f64::from(period)).abs();
        assert!(
            err < 0.002 * f64::from(period),
            "period {period}: found {found}"
        );
    }
}

#[test]
fn fundamental_covers_both_ends_of_the_pitch_range() {
    // Periods just under 20 and over 160 samples are outside steady_period's
    // lag range; the fundamental is still found, not clipped to an edge.
    for period in [16.0_f32, 19.5, 20.0, 160.0, 170.3, 200.0] {
        let pcm = harmonics(4000, period);
        let found = fundamental_period(&pcm).expect("a period");
        let err = (found - f64::from(period)).abs();
        assert!(
            err < 0.002 * f64::from(period),
            "period {period}: found {found}"
        );
    }
}

#[test]
fn fundamental_of_noise_is_none_or_unclear() {
    let n = noise(25, 5000, 99);
    if let Some(p) = fundamental_period(&n) {
        assert!(!has_clear_period(&n, p), "noise gave a clear period {p}");
    }
}

#[test]
fn pitch_voicing_counts() {
    let reference: Vec<FrameParams> = (0..100).map(|_| frame(true, 80.0)).collect();
    let mut test = reference.clone();
    for f in &mut test[20..30] {
        *f = frame(true, 40.0);
    }
    for f in &mut test[50..55] {
        *f = frame(false, 80.0);
    }
    let pv = pitch_voicing(&reference, &test);
    assert_eq!(pv.offset, 0);
    assert_eq!(pv.frames, 100);
    assert!((pv.gross_pitch_error - 10.0 / 95.0).abs() < 1e-12);
    assert!((pv.voiced_as_unvoiced - 0.05).abs() < 1e-12);
    assert!(pv.unvoiced_as_voiced.abs() < 1e-12);
    // The counts behind each share.
    assert_eq!((pv.gross_count, pv.both_voiced), (10, 95));
    assert_eq!((pv.voiced_as_unvoiced_count, pv.ref_voiced), (5, 100));
    assert_eq!((pv.unvoiced_as_voiced_count, pv.ref_unvoiced), (0, 0));
}

#[test]
fn pitch_voicing_finds_a_one_frame_shift() {
    // A varied voicing pattern and pitch track, so a shift is visible.
    let mut rng = XorShift64(0x5eed_5eed);
    let reference: Vec<FrameParams> = (0..100)
        .map(|_| {
            let r = rng.next_u64();
            frame(!r.is_multiple_of(3), 40.0 + (r >> 8) as f32 % 100.0)
        })
        .collect();
    let mut test = vec![frame(false, 80.0)];
    test.extend_from_slice(&reference[..99]);
    let pv = pitch_voicing(&reference, &test);
    assert_eq!(pv.offset, 1);
    assert_eq!(pv.frames, 99);
    assert!(pv.gross_pitch_error.abs() < 1e-12);
    assert!(pv.voiced_as_unvoiced.abs() < 1e-12);
    assert!(pv.unvoiced_as_voiced.abs() < 1e-12);
}

/// A pulse train with a period of 160 samples (50 Hz) through the all-pole
/// filter of a known set of ten line spectral frequencies, scaled so its
/// peak is 10,000.
fn filtered_pulses(lsps_hz: &[f32; 10], len: usize) -> Vec<i16> {
    let lsps = lsps_hz.map(|f| f * TAU / 8000.0);
    let a = astar_codec2::lpc::lsp_to_lpc(&lsps);
    let mut y = vec![0.0_f64; len];
    for n in 0..len {
        let mut v = if n % 160 == 0 { 1.0 } else { 0.0 };
        for k in 1..=10 {
            if n >= k {
                v -= f64::from(a[k]) * y[n - k];
            }
        }
        y[n] = v;
    }
    let peak = y.iter().fold(0.0_f64, |m, v| m.max(v.abs()));
    y.iter()
        .map(|v| (v / peak * 10_000.0).round() as i16)
        .collect()
}

#[test]
fn measured_lsps_recover_a_known_filter() {
    let sets: [[f32; 10]; 3] = [
        [
            300.0, 600.0, 900.0, 1250.0, 1600.0, 2000.0, 2400.0, 2800.0, 3200.0, 3550.0,
        ],
        [
            250.0, 400.0, 800.0, 1000.0, 1500.0, 1700.0, 2300.0, 2500.0, 3000.0, 3300.0,
        ],
        [
            350.0, 700.0, 1050.0, 1400.0, 1750.0, 2100.0, 2450.0, 2800.0, 3150.0, 3500.0,
        ],
    ];
    let mut worst = 0.0_f64;
    for set in sets {
        // Measure the last 4,000 samples, as the sweeps do.
        let pcm = filtered_pulses(&set, 8000);
        let got = measured_lsps_hz(&pcm[4000..]);
        for (want, got) in set.iter().zip(got) {
            let err = (f64::from(*want) - got).abs();
            worst = worst.max(err);
            assert!(
                err <= 15.0,
                "want {set:?}, got {got:?}: {want} Hz off by {err:.2} Hz"
            );
        }
    }
    eprintln!("measured_lsps_hz: worst error {worst:.2} Hz");
}

/// Noise in bursts, like syllables: each 400-sample block gets an amplitude
/// from `envelope_seed`, filled with noise from `noise_seed`. Two signals with
/// the same envelope seed and different noise seeds have the same loudness
/// contour but unrelated waveforms, the way unvoiced speech decoded by a
/// vocoder keeps its loudness but not its phase.
fn bursts(len: usize, envelope_seed: u64, noise_seed: u64) -> Vec<i16> {
    const LEVELS: [i64; 4] = [0, 400, 2500, 8000];
    let mut env = XorShift64(envelope_seed);
    let mut rng = XorShift64(noise_seed);
    let mut amp = 0;
    (0..len)
        .map(|n| {
            if n % 400 == 0 {
                amp = LEVELS[(env.next_u64() % 4) as usize];
            }
            let r = (rng.next_u64() % 2001).cast_signed() - 1000;
            (r * amp / 1000) as i16
        })
        .collect()
}

/// `pcm` delayed by `delay` samples: `delay` zeros in front.
fn delayed(pcm: &[i16], delay: usize) -> Vec<i16> {
    let mut out = vec![0i16; delay];
    out.extend_from_slice(pcm);
    out
}

#[test]
fn best_delay_of_identical_signals_is_zero() {
    let x = bursts(16_000, 0x1111, 0x2222);
    assert_eq!(best_delay(&x, &x, 640), 0);
}

#[test]
fn best_delay_finds_a_pure_shift() {
    let x = bursts(16_000, 0x3333, 0x4444);
    for delay in [1, 80, 237, 639, 640] {
        assert_eq!(
            best_delay(&x, &delayed(&x, delay), 640),
            delay,
            "delay {delay}"
        );
    }
}

#[test]
fn best_delay_ignores_level() {
    let x = bursts(16_000, 0x5555, 0x6666);
    let quiet: Vec<i16> = delayed(&x, 160).iter().map(|&s| s / 4).collect();
    assert_eq!(best_delay(&x, &quiet, 640), 160);
}

#[test]
fn best_delay_ignores_unvoiced_phase() {
    // Same loudness contour, unrelated noise: the waveforms do not correlate
    // at any lag, but the envelopes do.
    for (delay, noise_seed) in [(0, 0x7777), (300, 0x8888), (517, 0x9999)] {
        let x = bursts(16_000, 0xabcd, 0x1357);
        let y = delayed(&bursts(16_000, 0xabcd, noise_seed), delay);
        let got = best_delay(&x, &y, 640);
        assert!(got.abs_diff(delay) <= 8, "delay {delay}: got {got}");
    }
}

#[test]
fn best_delay_stays_in_range() {
    let x = bursts(16_000, 0x2468, 0x1359);
    let got = best_delay(&x, &delayed(&x, 900), 640);
    assert!(got <= 640, "got {got}");
    // Silence, and signals too short to compare, give 0.
    assert_eq!(best_delay(&[0; 4000], &[0; 4000], 640), 0);
    assert_eq!(best_delay(&x[..10], &x[..10], 640), 0);
    assert_eq!(best_delay(&[], &x, 640), 0);
}

#[test]
fn aligned_shifts_the_right_signal() {
    let a: Vec<i16> = (0..10).collect();
    let b: Vec<i16> = (100..110).collect();
    assert_eq!(aligned(&a, &b, 0), (&a[..], &b[..]));
    assert_eq!(aligned(&a, &b, 3), (&a[..], &b[3..]));
    assert_eq!(aligned(&a, &b, -2), (&a[2..], &b[..]));
    // A shift past the end leaves nothing.
    assert_eq!(aligned(&a, &b, 20).1.len(), 0);
    assert_eq!(aligned(&a, &b, -20).0.len(), 0);
}

/// Signal length for the `refine_delay` tests: 30 frames. Each tries 81
/// lags of a full LSD, so the signals are kept short for debug builds.
const REFINE_LEN: usize = 4800;

#[test]
fn refine_delay_finds_the_exact_lag_nearby() {
    let x = bursts(REFINE_LEN, 0x4321, 0x8765);
    let y = delayed(&x, 300);
    // From either side of the true lag, within the radius.
    for coarse in [262, 300, 339] {
        assert_eq!(refine_delay(&x, &y, coarse, 40), 300, "coarse {coarse}");
    }
}

#[test]
fn refine_delay_handles_a_negative_lag() {
    // The reference is the later one: the test signal leads by 25 samples.
    let x = bursts(REFINE_LEN, 0x1212, 0x3434);
    assert_eq!(refine_delay(&delayed(&x, 25), &x, 0, 40), -25);
    assert_eq!(refine_delay(&delayed(&x, 25), &x, -30, 40), -25);
}

#[test]
fn refine_delay_stays_within_the_radius() {
    let x = bursts(REFINE_LEN, 0x5656, 0x7878);
    let y = delayed(&x, 300);
    let got = refine_delay(&x, &y, 200, 40);
    assert!((160..=240).contains(&got), "got {got}");
    // Identical signals: the coarse lag of 0 is kept.
    assert_eq!(refine_delay(&x, &x, 0, 40), 0);
}
