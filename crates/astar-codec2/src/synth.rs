// astar-codec2 — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE
// and LICENSE-EXCEPTIONS.md (Section 7 App Store distribution exception).

//! Sinusoidal speech analyzer and synthesizer compatible with Codec 2
//! `MODE_3200` (160 samples / 20 ms at 8 kHz, two 10 ms subframes).
//!
//! Every tuned value in this file, named or written inline, has a row in
//! `docs/measurements/parameters.md` saying how it was reached.

use std::f32::consts::PI;
use std::sync::LazyLock;

use crate::fft::{FFT_SIZE, real_fft};
use crate::harmonics::{fill_turns, harmonic_count, harmonic_sum};
use crate::lpc::{
    LPC_ORDER, default_lsps, fill_lpc_window, lpc_from_windowed, lpc_response, lpc_to_lsp,
    lsp_to_lpc, stabilize_lsps,
};
use crate::quant::{SAMPLE_RATE, WO_LEVELS, WO_MAX, WO_MIN, decode_wo};

/// Samples per 20 ms `MODE_3200` frame at 8 kHz.
pub const FRAME_SAMPLES: usize = 160;

/// Samples per 40 ms `MODE_1600` frame at 8 kHz (four 10 ms subframes).
pub const FRAME_SAMPLES_1600: usize = 320;

/// Samples per 10 ms subframe at 8 kHz.
pub const SUBFRAME_SAMPLES: usize = 80;

/// Analysis history buffer length: 240-sample lookback + 160-sample current frame.
///
/// With the current frame placed at `[240..400]` (frame start at index `240`):
/// - Subframe 0 (`-80` samples) 320-sample pitch/voicing window: `[0..320]`
/// - Subframe 1 (`+0` samples) 320-sample pitch/voicing window: `[80..400]`
/// - 240-sample LPC/LSP/E window centered at `+0` samples: `[120..360]`
const ANALYSIS_WINDOW: usize = 400;

/// 320-sample analysis window for DFT pitch and voicing estimation.
const PITCH_WINDOW: usize = 320;

/// 280-sample (35 ms) Hann analysis window for 10th-order LPC / LSP / residual energy.
const LPC_WINDOW: usize = 280;

/// Bins of the [`FFT_SIZE`]-point spectrum from 0 to 4 kHz.
const HALF_BINS: usize = FFT_SIZE / 2;

/// Bins of the [`FFT_SIZE`]-point spectrum from 0 to 2 kHz, which the coarse
/// pitch search uses.
const LOW_BINS: usize = 512;

/// Scale factor converting 16-bit PCM (`i16`) to the Codec 2 `MODE_3200`
/// LPC excitation energy scale (`1 / sqrt(512)` = `-27.09 dB`, matching the
/// 512-point FFT normalization of the `[-10, +40] dB` 5-bit `E` field).
const PCM_TO_INTERNAL: f32 = 1.0 / 22.627_417;

/// Ceiling, in dB on the internal scale, on a subframe's level: the decoded
/// energy (excitation RMS) times the spectral envelope's RMS gain over the
/// harmonics. 53 dB is the lowest ceiling tried that leaves every tune
/// clip's decode unchanged (random frames reach 80 dB and more), and at it
/// our output on the garbage frames is about as loud as `c2dec`'s (4,711
/// against 4,809 RMS when chosen in phase 2 Task 3; 4,660 after Tasks 4
/// and 5). See `docs/measurements/decoder-tuning.md`.
const OUTPUT_CEILING_DB: f32 = 53.0;

/// Ceiling, in dB, on the spectral envelope's RMS gain over the harmonics
/// in a floor-energy subframe (energy index 0), unless the last subframe
/// above the floor was louder (see `limit_gain`). It keeps a run of random
/// frames with the lowest energy index quiet. The value was calibrated
/// against the bound of the `quiet_garbage_stays_quiet` test in
/// `tests/decoder_safety.rs` (twice the RMS of the mid-range sweep frame at
/// that energy, whose gain is 8.8 dB), so that test is the target it was
/// chosen to meet, not an independent check of it. When chosen (phase 2
/// Task 3) the garbage run was 15.1 RMS against 2x 9.3; after Tasks 4 and 5
/// it is 15.1 against 2x 10.6. See `docs/measurements/decoder-tuning.md`.
const FLOOR_GAIN_CEILING_DB: f32 = 14.0;

/// How fast, in dB per floor-energy subframe, the level a floor-energy
/// subframe may borrow from the last subframe above the floor dies away,
/// in frames that are not steady (see [`is_steady`]). In steady frames the
/// hold does not decay at all, so a steady tone our encoder sends at energy
/// index 0 keeps its level; this decay is the garbage protection, and
/// random frames are not steady. From the highest level a subframe can
/// have ([`OUTPUT_CEILING_DB`]) down to the floor ceiling is 49 dB, so
/// after at most 98 unsteady floor subframes (49 frames, about 1 s) the
/// hold is gone. 0.5 was chosen in phase 2, before the steadiness test
/// existed, as the fastest decay that left the tone unit tests in
/// `src/lib.rs` a wide margin (0.75 gave 1,553 RMS against a 1,500
/// minimum; 1.0 failed at 1,160). See `docs/measurements/decoder-tuning.md`.
const HOLD_DECAY_DB: f32 = 0.5;

/// How many of a frame's 10 decoded LSPs must lie within
/// [`STEADY_LSP_TOL`] of the previous frame's for the frame to count as
/// steady (see [`is_steady`]). On a steady 1 kHz tone our encoder sends,
/// the five lowest LSPs repeat exactly on every frame, while from about
/// frame 64 the sixth wanders with the top four by up to 0.2 rad, so 6
/// would let the tone fade. Only 0.14% of random frames have 5 or more
/// LSPs that close to the previous frame's. See
/// `docs/measurements/decoder-tuning.md`.
const STEADY_LSP_COUNT: usize = 5;

/// How far, in rad, a decoded LSP may move from the previous frame's and
/// still count towards [`STEADY_LSP_COUNT`]. See
/// `docs/measurements/decoder-tuning.md`.
const STEADY_LSP_TOL: f32 = 0.03;

/// Harmonics below this frequency (1 kHz, in rad/sample) are raised by
/// [`BASS_GAIN`]. On steady frames `c2dec` plays the harmonics below 1 kHz
/// 1.5 to 2.4 dB (typically 1.9 dB) louder, relative to those above, than
/// the band-power amplitudes (`band_powers`) give, at every pitch measured. See
/// `docs/measurements/decoder-tuning.md`.
const BASS_EDGE: f32 = 2.0 * PI * 1000.0 / 8000.0;

/// Amplitude gain below [`BASS_EDGE`]: 1.87 dB, the measured step.
const BASS_GAIN: f32 = 1.24;

/// When the first harmonic is below this frequency (150 Hz, in rad/sample),
/// `c2dec` all but removes it: about 29 dB down on its neighbours, measured
/// at pitches from 50 to 148 Hz; at 151 Hz and up it is not touched.
const H1_EDGE: f32 = 2.0 * PI * 150.0 / 8000.0;

/// Amplitude gain on a first harmonic below [`H1_EDGE`]: −29 dB.
const H1_GAIN: f32 = 0.0355;

/// Pole radius of the post filter `A(z/β) / A(z/γ)` that deepens the
/// envelope's valleys relative to its peaks, as `c2dec` does (see
/// [`post_filter`]). Measured with [`POST_ZERO`]: the best fit of this
/// filter to `c2dec`'s harmonics on 90 steady spectrum rows; see
/// `docs/measurements/decoder-tuning.md`.
const POST_POLE: f32 = 0.95;

/// Zero radius of the post filter (`β` in `A(z/β) / A(z/γ)`).
const POST_ZERO: f32 = 0.90;

/// Amplitude gain on unvoiced subframes above the floor energy: −0.7 dB.
/// On steady unvoiced frames `c2dec` is 0.6 to 0.7 dB quieter than our
/// decoder was, at every energy and pitch measured. See
/// `docs/measurements/decoder-tuning.md`.
const UNVOICED_GAIN: f32 = 0.923;

/// Grid for the envelope in [`band_powers`]: 512 points (15.6 Hz apart).
/// `c2dec`'s harmonics follow a band sum on this grid: at a 50 Hz pitch the
/// harmonics at multiples of 250 Hz, whose bands take 4 grid points instead
/// of 3, are 1.25 dB louder than their neighbours.
const ENVELOPE_GRID: usize = 512;

/// Decoded excitation RMS at or below which a subframe is a floor-energy
/// subframe (energy index 0 decodes to 0.316; index 1 to 0.376).
const FLOOR_ENERGY: f32 = 0.32;

/// Coefficient of the mild 1-pole high-frequency de-emphasis on the harmonic
/// amplitudes (see [`tilt`]).
const TILT_B: f32 = 0.16;

/// `|A|²` at or below which [`post_filter`] works a harmonic's phase out
/// afresh instead of from its stepped cosines and sines. There the
/// polynomial's terms cancel almost completely, and what is left is so small
/// that the stepping's rounding error can turn the phase right round. Only
/// near-singular frames, such as random ones, get there. See
/// `docs/measurements/speed.md`.
const STEPPED_PHASE_MIN: f32 = 1e-4;

/// The 160-sample Hann window each 10 ms step is faded in and out with.
/// Steps start 80 samples apart, where two such windows add up to 1.
static STEP_WINDOW: LazyLock<[f32; FRAME_SAMPLES]> = LazyLock::new(hann);

/// The Hann window of the encoder's pitch and voicing spectra.
static PITCH_HANN: LazyLock<[f32; PITCH_WINDOW]> = LazyLock::new(hann);

/// The Hann window of the encoder's spectrum of the squared signal.
static NLP_HANN: LazyLock<[f32; ANALYSIS_WINDOW]> = LazyLock::new(hann);

/// The Hann window of the encoder's LPC analysis, and its energy.
static LPC_HANN: LazyLock<([f64; LPC_WINDOW], f64)> = LazyLock::new(|| {
    let mut window = [0.0; LPC_WINDOW];
    let energy = fill_lpc_window(&mut window);
    (window, energy)
});

/// A Hann window of `N` samples that starts at 0 and would repeat every `N`.
fn hann<const N: usize>() -> [f32; N] {
    std::array::from_fn(|i| 0.5 * (1.0 - (2.0 * PI * (i as f32) / (N as f32)).cos()))
}

/// [`tilt`] at the harmonics of [`WO_MIN`], the pitch of every unvoiced step.
static UNVOICED_TILT: LazyLock<[f32; 80]> =
    LazyLock::new(|| std::array::from_fn(|i| tilt(((i + 1) as f32 * WO_MIN).cos())));

/// Unquantized/dequantized sinusoidal model parameters for one 20 ms frame.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct FrameParams {
    /// Voicing decision for each 10 ms subframe (`[0..80, 80..160]`).
    pub voiced: [bool; 2],
    /// Fundamental angular frequency `Wo` in radians/sample.
    pub wo: f32,
    /// Linear RMS LPC excitation energy (on the internal `[-10, +40] dB` scale).
    pub energy: f32,
    /// 10th-order Line Spectrum Pair frequencies in `(0, π)`.
    pub lsps: [f32; LPC_ORDER],
}

impl Default for FrameParams {
    fn default() -> Self {
        Self {
            voiced: [false, false],
            wo: 2.0 * PI * 125.0 / SAMPLE_RATE,
            energy: 0.316,
            lsps: default_lsps(),
        }
    }
}

/// Unquantized/dequantized sinusoidal model parameters for one 40 ms
/// `MODE_1600` frame (four 10 ms subframes).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct FrameParams1600 {
    /// Voicing decision for each 10 ms subframe (`[sub0, sub1, sub2, sub3]`).
    pub voiced: [bool; 4],
    /// Fundamental angular frequency `Wo` for each 20 ms half-frame.
    pub wo: [f32; 2],
    /// Linear RMS excitation energy for each 20 ms half-frame.
    pub energy: [f32; 2],
    /// 10th-order Line Spectrum Pair frequencies in `(0, π)` for the 40 ms frame.
    pub lsps: [f32; LPC_ORDER],
}

impl Default for FrameParams1600 {
    fn default() -> Self {
        Self {
            voiced: [false; 4],
            wo: [2.0 * PI * 125.0 / SAMPLE_RATE; 2],
            energy: [0.316; 2],
            lsps: default_lsps(),
        }
    }
}

/// Encoder DSP state (maintains 240-sample lookback history, pitch tracking,
/// and previous-subframe voicing continuity).
#[derive(Debug, Clone)]
pub struct AnalyzerState {
    history: [f32; ANALYSIS_WINDOW],
    prev_wo: f32,
    prev_v1: bool,
}

impl AnalyzerState {
    /// Creates a zero-initialized analyzer.
    #[must_use]
    pub fn new() -> Self {
        Self {
            history: [0.0; ANALYSIS_WINDOW],
            prev_wo: WO_MIN,
            prev_v1: false,
        }
    }

    /// Analyzes one 160-sample (20 ms) 8 kHz PCM frame into [`FrameParams`].
    pub fn analyze(&mut self, pcm: &[i16; FRAME_SAMPLES]) -> FrameParams {
        // Shift 240-sample lookback history and append the new 160 samples at [240..400].
        self.history.copy_within(FRAME_SAMPLES..ANALYSIS_WINDOW, 0);
        for (dst, &src) in self.history[ANALYSIS_WINDOW - FRAME_SAMPLES..]
            .iter_mut()
            .zip(pcm.iter())
        {
            *dst = f32::from(src) * PCM_TO_INTERNAL;
        }

        // 10th-order LPC -> LSP spectral envelope and LPC residual RMS energy on
        // the 280-sample Hann window centered at index 240 ([100..380]).
        let lpc_start = ANALYSIS_WINDOW - FRAME_SAMPLES - (LPC_WINDOW / 2);
        let lpc_slice = &self.history[lpc_start..lpc_start + LPC_WINDOW];
        let lpc_energy: f32 = lpc_slice.iter().map(|&x| x * x).sum();
        if lpc_energy <= 1e-6 {
            // Digital silence convention: unvoiced, neutral i * pi / 10 LSP grid.
            // The grid starts at 0, which is not a valid LSP, so stabilizing
            // lifts the first one to `MIN_LSP_SEP`. Both quantize to the same
            // index, so the bits are unchanged.
            let mut lsps = std::array::from_fn(|i| (i as f32) * PI / (LPC_ORDER as f32));
            stabilize_lsps(&mut lsps);
            let wo = decode_wo(3);
            self.prev_wo = wo;
            self.prev_v1 = false;
            return FrameParams {
                voiced: [false, false],
                wo,
                energy: 0.0,
                lsps,
            };
        }

        // Estimate fundamental pitch `Wo` and causal 400-sample NLP prominence
        // for subframe 1 (+0 samples), plus spectral/temporal voicing features
        // for subframe 0 (-80 samples) and subframe 1 (+0 samples).
        let mut scratch = Spectrum {
            re: [0.0; HALF_BINS + 1],
            im: [0.0; HALF_BINS + 1],
        };
        let (window0, _) = self.history.split_first_chunk().expect("400 samples");
        let (_, window1) = self.history.split_last_chunk().expect("400 samples");
        let (wo1, nlp_prom, vf1) = estimate_pitch_and_sub1(
            window1,
            &self.history,
            self.prev_wo,
            self.prev_v1,
            &mut scratch,
        );
        let vf0 = extract_voicing_features(window0, nlp_prom, &mut scratch);

        let v0 = classify_voicing(&vf0, self.prev_v1, vf1.lh2k);
        let v1 = classify_voicing(&vf1, v0, vf0.lh2k);

        let wo = if vf1.rms > 1e-4 { wo1 } else { decode_wo(3) };
        self.prev_wo = wo;
        self.prev_v1 = v1;

        let windowed: [f64; LPC_WINDOW] =
            std::array::from_fn(|i| f64::from(lpc_slice[i]) * LPC_HANN.0[i]);
        let (lpc, energy) = lpc_from_windowed(&windowed, LPC_HANN.1);
        let lsps = lpc_to_lsp(&lpc);

        FrameParams {
            voiced: [v0, v1],
            wo: wo.clamp(WO_MIN, WO_MAX),
            energy,
            lsps,
        }
    }

    /// Analyzes one 320-sample (40 ms) 8 kHz PCM frame into [`FrameParams1600`].
    pub fn analyze_1600(&mut self, pcm: &[i16; FRAME_SAMPLES_1600]) -> FrameParams1600 {
        let mut half0 = [0i16; FRAME_SAMPLES];
        let mut half1 = [0i16; FRAME_SAMPLES];
        half0.copy_from_slice(&pcm[0..FRAME_SAMPLES]);
        half1.copy_from_slice(&pcm[FRAME_SAMPLES..FRAME_SAMPLES_1600]);

        let p0 = self.analyze(&half0);
        let p1 = self.analyze(&half1);

        // Use the second half's LPC envelope (the final 20 ms frame of the 40 ms
        // block, matching Codec 2 MODE_1600's interpolation boundary).
        FrameParams1600 {
            voiced: [p0.voiced[0], p0.voiced[1], p1.voiced[0], p1.voiced[1]],
            wo: [p0.wo, p1.wo],
            energy: [p0.energy, p1.energy],
            lsps: p1.lsps,
        }
    }
}

impl AnalyzerState {
    /// True when every float carried to the next frame is finite: the
    /// lookback history and the previous pitch.
    #[must_use]
    pub fn is_finite(&self) -> bool {
        self.prev_wo.is_finite() && self.history.iter().all(|x| x.is_finite())
    }
}

impl Default for AnalyzerState {
    fn default() -> Self {
        Self::new()
    }
}

/// Decoder DSP state (maintains frame interpolation memory, 10 ms overlap-add
/// tail buffer, phase accumulator, and deterministic unvoiced phase PRNG).
#[derive(Debug, Clone)]
pub struct SynthesizerState {
    prev_params: FrameParams,
    ola_tail: [f32; SUBFRAME_SAMPLES],
    /// Level (excitation RMS times envelope gain) of the last subframe that
    /// was not floor-energy, decayed by [`HOLD_DECAY_DB`] per floor-energy
    /// subframe since from a frame that was not steady; 0 until there has
    /// been one.
    last_level: f32,
    phase: f32,
    rng_state: u32,
}

impl SynthesizerState {
    /// Creates a freshly initialized synthesizer.
    #[must_use]
    pub fn new() -> Self {
        Self {
            prev_params: FrameParams::default(),
            ola_tail: [0.0; SUBFRAME_SAMPLES],
            phase: 0.0,
            rng_state: 0x6D17_3200,
            last_level: 0.0,
        }
    }

    /// Synthesizes one 160-sample (20 ms) 8 kHz PCM frame from [`FrameParams`].
    pub fn synthesize(&mut self, params: &FrameParams) -> [i16; FRAME_SAMPLES] {
        let mut out = [0i16; FRAME_SAMPLES];
        let steady = is_steady(&self.prev_params.lsps, &params.lsps);

        // Synthesize two 10 ms (80-sample) subframes with linear parameter
        // interpolation from `prev_params` to `params` and 160-sample COLA Hann
        // overlap-add windowing across adjacent subframes.
        for sub in 0..2 {
            let alpha = if sub == 0 { 0.5 } else { 1.0 };
            let mut lsps = [0.0_f32; LPC_ORDER];
            for i in 0..LPC_ORDER {
                lsps[i] = self.prev_params.lsps[i] * (1.0 - alpha) + params.lsps[i] * alpha;
            }
            let wo =
                (self.prev_params.wo * (1.0 - alpha) + params.wo * alpha).clamp(WO_MIN, WO_MAX);
            let energy = self.prev_params.energy * (1.0 - alpha) + params.energy * alpha;
            // The reference plays a frame voiced only when both voicing
            // bits are set; `1 0` and `0 1` decode like `0 0`.
            let voiced = params.voiced[0] && params.voiced[1];

            let lpc = lsp_to_lpc(&lsps);
            let sub_out = &mut out[sub * SUBFRAME_SAMPLES..(sub + 1) * SUBFRAME_SAMPLES];
            self.synthesize_subframe_ola(sub_out, &lpc, wo, energy, voiced, steady);
        }

        self.prev_params = *params;
        out
    }

    /// Synthesizes one 320-sample (40 ms) 8 kHz PCM frame from [`FrameParams1600`]
    /// by linearly interpolating LSPs across the two 20 ms halves.
    pub fn synthesize_1600(&mut self, params: &FrameParams1600) -> [i16; FRAME_SAMPLES_1600] {
        let mut mid_lsps = [0.0_f32; LPC_ORDER];
        for i in 0..LPC_ORDER {
            mid_lsps[i] = f32::midpoint(self.prev_params.lsps[i], params.lsps[i]);
        }
        let first_half = FrameParams {
            voiced: [params.voiced[0], params.voiced[1]],
            wo: params.wo[0],
            energy: params.energy[0],
            lsps: mid_lsps,
        };
        let second_half = FrameParams {
            voiced: [params.voiced[2], params.voiced[3]],
            wo: params.wo[1],
            energy: params.energy[1],
            lsps: params.lsps,
        };

        let out0 = self.synthesize(&first_half);
        let out1 = self.synthesize(&second_half);
        let mut out = [0i16; FRAME_SAMPLES_1600];
        out[0..FRAME_SAMPLES].copy_from_slice(&out0);
        out[FRAME_SAMPLES..FRAME_SAMPLES_1600].copy_from_slice(&out1);
        out
    }

    fn synthesize_subframe_ola(
        &mut self,
        out: &mut [i16],
        lpc: &[f32; LPC_ORDER + 1],
        wo: f32,
        target_exc_rms: f32,
        voiced: bool,
        steady: bool,
    ) {
        // Gain calibration factor aligning synthesized RMS with MODE_3200 wire level.
        const SYNTH_GAIN: f32 = 1.135;
        let inv_scale = SYNTH_GAIN / PCM_TO_INTERNAL;

        // For unvoiced subframes (or minimum-energy floor frames), use dense
        // harmonic spacing (`WO_MIN` = 50 Hz, 79 harmonics) with random phases
        // so fricatives and silence floors synthesize smoothly without a
        // phase-locked impulse peak.
        let floor = target_exc_rms <= FLOOR_ENERGY;
        let synth_voiced = voiced && !floor;
        let synth_wo = if synth_voiced { wo } else { WO_MIN };

        let num_harmonics = harmonic_count(synth_wo);

        // Each harmonic's amplitude is the square root of the envelope's
        // power `|1 / A|²` summed over the harmonic's band and divided by the
        // band's nominal width (`band_powers`), not `|1 / A|` at the
        // harmonic's frequency alone: so a sharp formant peak gives the same
        // loudness wherever the harmonics fall, as on the reference. It is
        // scaled by the LPC excitation RMS `target_exc_rms * sqrt(2 / L)`
        // (halved in floor-energy subframes), a mild 1-pole high-frequency
        // de-emphasis tilt, the reference's low-frequency shaping
        // (`BASS_GAIN`, `H1_GAIN`) and, on unvoiced subframes above the
        // floor energy, `UNVOICED_GAIN`; then by the post filter
        // (`post_filter`) above the floor energy. The phase is the envelope's
        // minimum phase at the harmonic's frequency. Where each value comes
        // from: `docs/measurements/parameters.md`.
        let mut amps = [0.0_f32; 80];
        let floor_scale = if floor { 0.5 } else { 1.0 };
        let exc_scale = target_exc_rms * floor_scale * (2.0 / (num_harmonics as f32)).sqrt();
        let band_power = band_powers(lpc, synth_wo, num_harmonics);
        let shape_gain = if synth_voiced || floor {
            1.0
        } else {
            UNVOICED_GAIN
        };
        // Cosine and sine of each harmonic's frequency.
        let mut turn_cos = [0.0_f32; 80];
        let mut turn_sin = [0.0_f32; 80];
        let turn_cos = &mut turn_cos[..num_harmonics];
        let turn_sin = &mut turn_sin[..num_harmonics];
        fill_turns(synth_wo, synth_wo, turn_cos, turn_sin);
        for idx in 0..num_harmonics {
            let w = ((idx + 1) as f32) * synth_wo;
            let tilt = if synth_voiced {
                tilt(turn_cos[idx])
            } else {
                UNVOICED_TILT[idx]
            };
            let mut low_gain = if w < BASS_EDGE { BASS_GAIN } else { 1.0 };
            if idx == 0 && w < H1_EDGE {
                low_gain *= H1_GAIN;
            }
            amps[idx] = exc_scale * band_power[idx].sqrt() * tilt * low_gain * shape_gain;
        }
        let mut post = [1.0_f32; 80];
        let mut cos_phases = [0.0_f32; 80];
        let mut sin_phases = [0.0_f32; 80];
        if !floor {
            post_filter(
                lpc,
                synth_wo,
                (turn_cos, turn_sin),
                &mut post[..num_harmonics],
                &mut cos_phases[..num_harmonics],
                &mut sin_phases[..num_harmonics],
            );
        }
        if !synth_voiced {
            for idx in 0..num_harmonics {
                (sin_phases[idx], cos_phases[idx]) = self.next_phase().sin_cos();
            }
        }
        if !floor {
            // The post filter reshapes the harmonics but keeps their total
            // power, so the level is set by the energy field alone.
            let before: f32 = amps[..num_harmonics].iter().map(|a| a * a).sum();
            for (a, p) in amps[..num_harmonics].iter_mut().zip(&post) {
                *a *= p;
            }
            let after: f32 = amps[..num_harmonics].iter().map(|a| a * a).sum();
            if after > 0.0 {
                let k = (before / after).sqrt();
                for a in &mut amps[..num_harmonics] {
                    *a *= k;
                }
            }
        }
        let level = limit_gain(
            &mut amps[..num_harmonics],
            exc_scale,
            target_exc_rms,
            self.last_level,
        );
        if floor {
            // A floor-energy subframe is silence (or near it), synthesised
            // with random phases, so the running phase is free to restart
            // here. Restarting it makes the next voiced stretch independent
            // of whatever came before the silence: speech or garbage.
            self.phase = 0.0;
            if !steady {
                self.last_level *= 10f32.powf(-HOLD_DECAY_DB / 20.0);
            }
        } else {
            self.last_level = level;
        }

        // Synthesize a 160-sample Hann-windowed subframe (50% COLA overlap):
        // first 80 samples add to `ola_tail` and emit; second 80 become the new `ola_tail`.
        let base_phase = self.phase;
        let mut synth = harmonic_sum(
            &amps[..num_harmonics],
            &cos_phases[..num_harmonics],
            &sin_phases[..num_harmonics],
            base_phase,
            synth_wo,
            synth_voiced,
        );
        for (sample, window) in synth.iter_mut().zip(STEP_WINDOW.iter()) {
            *sample *= window;
        }

        // Advance phase by exactly one 80-sample hop so voiced harmonics stay phase-coherent.
        self.phase = (base_phase + synth_wo * (SUBFRAME_SAMPLES as f32)).rem_euclid(2.0 * PI);

        for (i, slot) in out.iter_mut().enumerate() {
            let mixed = self.ola_tail[i] + synth[i];
            let pcm_f = (mixed * inv_scale).clamp(f32::from(i16::MIN), f32::from(i16::MAX));
            *slot = pcm_f.round() as i16;
            self.ola_tail[i] = synth[SUBFRAME_SAMPLES + i];
        }
    }

    fn next_phase(&mut self) -> f32 {
        // Xorshift32 deterministic PRNG for unvoiced harmonic phase randomization.
        let mut x = self.rng_state;
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
        self.rng_state = x;
        ((x as f32) / (u32::MAX as f32)) * 2.0 * PI
    }
}

/// Scales the harmonic amplitudes down, keeping their shape, when the
/// spectral envelope's RMS gain over the harmonics (`amps` RMS over
/// `exc_scale`) is above its ceiling, and returns the subframe's level
/// (`target_exc_rms` times the gain, after the scaling).
///
/// - A subframe above the floor energy is held to [`OUTPUT_CEILING_DB`] of
///   level.
/// - A floor-energy subframe (energy index 0) says only that the energy is
///   at or below the floor, not how far below, so its level is unknown. It
///   may be as loud as `last_level`: the level of the last subframe above
///   the floor, lowered by [`HOLD_DECAY_DB`] for each floor subframe since
///   that came from a frame that was not steady ([`is_steady`]). Otherwise
///   its gain is held to [`FLOOR_GAIN_CEILING_DB`]. So a steady tone whose
///   LPC residual is tiny keeps the level it started at for as long as it
///   stays steady, and a run of random floor-energy frames is quiet within
///   about a second whatever came before. The hold is a ceiling, not a
///   target: a steady quiet frame stays as quiet as its own envelope.
///
/// No tune-clip frame reaches the first ceiling. The second does touch real
/// speech, but only index-0 frames before any louder frame (the start of a
/// stream), which cost 0.08 dB of same-bits LSD on the tune clips.
fn limit_gain(amps: &mut [f32], exc_scale: f32, target_exc_rms: f32, last_level: f32) -> f32 {
    if amps.is_empty() || exc_scale <= 0.0 {
        return 0.0;
    }
    // Both ceilings are expressed as limits on the envelope gain.
    let ceiling = if target_exc_rms <= FLOOR_ENERGY {
        10f32
            .powf(FLOOR_GAIN_CEILING_DB / 20.0)
            .max(last_level / target_exc_rms)
    } else {
        10f32.powf(OUTPUT_CEILING_DB / 20.0) / target_exc_rms
    };
    let power = amps.iter().map(|a| a * a).sum::<f32>() / (amps.len() as f32);
    let gain = power.sqrt() / exc_scale;
    if gain > ceiling {
        let k = ceiling / gain;
        for a in amps {
            *a *= k;
        }
        target_exc_rms * ceiling
    } else {
        target_exc_rms * gain
    }
}

/// True when a frame's spectrum is the same as the previous frame's: at
/// least [`STEADY_LSP_COUNT`] of its decoded LSPs are within
/// [`STEADY_LSP_TOL`] rad of the previous frame's. A steady tone is
/// steady; a run of random frames almost never is.
fn is_steady(prev: &[f32; LPC_ORDER], cur: &[f32; LPC_ORDER]) -> bool {
    prev.iter()
        .zip(cur)
        .filter(|(p, c)| (*p - *c).abs() <= STEADY_LSP_TOL)
        .count()
        >= STEADY_LSP_COUNT
}

impl SynthesizerState {
    /// True when every float carried to the next frame is finite: the
    /// previous frame's pitch, energy and LSPs, the overlap-add tail, the
    /// phase accumulator and the last level above the floor energy.
    #[must_use]
    pub fn is_finite(&self) -> bool {
        let p = &self.prev_params;
        p.wo.is_finite()
            && p.energy.is_finite()
            && p.lsps.iter().all(|x| x.is_finite())
            && self.ola_tail.iter().all(|x| x.is_finite())
            && self.phase.is_finite()
            && self.last_level.is_finite()
    }
}

impl Default for SynthesizerState {
    fn default() -> Self {
        Self::new()
    }
}

/// Gain of a 1-pole de-emphasis with coefficient [`TILT_B`], at the frequency
/// whose cosine is `cos_w`; 1 at 0 Hz.
fn tilt(cos_w: f32) -> f32 {
    (1.0 - TILT_B) / (1.0 + TILT_B * TILT_B - 2.0 * TILT_B * cos_w).sqrt()
}

/// The envelope's power `|1 / A(e^{jω})|²` over each harmonic's band, for
/// harmonics `m = 1..=count`, as a band sum on the [`ENVELOPE_GRID`]-point
/// grid divided by the band's nominal width in grid points (`Wo` in points).
///
/// The band of harmonic `m` takes the grid points from `round((m − ½)·Wo)`
/// up to, but not including, `round((m + ½)·Wo)`, so a band takes a whole
/// number of points and some bands take one more than their neighbours, as
/// on the reference. Each band takes at least one point, and none goes past
/// π. `|A|²` is floored at 1e-8, the square of `lpc_response`'s floor.
///
/// A band cut short at π is still divided by the full nominal width, so the
/// top harmonic, when its band reaches past π, comes out low: by up to about
/// 3 dB, when only half its band lies below π. The top harmonic is always
/// within `Wo` of π, so at 3.6 kHz or above, outside the 300 to 3,400 Hz
/// band the LSD marks score. This is how the code behaves, not a measured
/// property of the reference; see `docs/measurements/decoder-tuning.md`.
fn band_powers(lpc: &[f32; LPC_ORDER + 1], wo: f32, count: usize) -> [f32; 80] {
    let half = ENVELOPE_GRID / 2;
    let mut re = [0.0_f32; ENVELOPE_GRID / 2 + 1];
    let mut im = [0.0_f32; ENVELOPE_GRID / 2 + 1];
    real_fft(lpc, &mut re, &mut im);
    let points_per_rad = ENVELOPE_GRID as f32 / (2.0 * PI);
    let width = wo * points_per_rad;
    let mut out = [0.0_f32; 80];
    for (m, slot) in out.iter_mut().enumerate().take(count) {
        let centre = (m + 1) as f32 * wo;
        let lo = (((centre - 0.5 * wo) * points_per_rad).round() as usize).min(half);
        let hi = (((centre + 0.5 * wo) * points_per_rad).round() as usize).clamp(lo + 1, half + 1);
        let sum: f32 = (lo..hi)
            .map(|k| 1.0 / (re[k] * re[k] + im[k] * im[k]).max(1e-8))
            .sum();
        *slot = sum / width;
    }
    out
}

/// For each harmonic frequency `ω`, given as its cosine and sine in `turns`:
/// the post filter's gain `|A(e^{jω}/β)| / |A(e^{jω}/γ)|` (`β` =
/// [`POST_ZERO`], `γ` = [`POST_POLE`]) in `post`, and the cosine and sine of
/// the envelope's minimum phase `arg 1/A(e^{jω})` in
/// `cos_phases` and `sin_phases`. The frequencies are `wo`'s harmonics.
///
/// This is the pole-zero form of the classic LPC post filter (Chen and
/// Gersho, 1995). With `β < γ < 1` it raises the envelope's peaks against its
/// valleys: on steady frames `c2dec`'s harmonics more than 10 dB below the
/// frame's mean power come out 1 to 6 dB further down than the plain
/// envelope gives, and its strongest a little higher. The three polynomials
/// share each harmonic's `cos kω` and `sin kω`, which are stepped from one
/// `k` to the next by turning them by `ω`, for all the harmonics at once.
fn post_filter(
    lpc: &[f32; LPC_ORDER + 1],
    wo: f32,
    turns: (&[f32], &[f32]),
    post: &mut [f32],
    cos_phases: &mut [f32],
    sin_phases: &mut [f32],
) {
    let count = post.len();
    let (turn_cos, turn_sin) = (&turns.0[..count], &turns.1[..count]);
    let (mut cos, mut sin) = ([0.0_f32; 80], [0.0_f32; 80]);
    cos[..count].copy_from_slice(turn_cos);
    sin[..count].copy_from_slice(turn_sin);
    let (cos, sin) = (&mut cos[..count], &mut sin[..count]);
    // Real and imaginary parts of A(e^{jω}), A(e^{jω}/β) and A(e^{jω}/γ),
    // starting from their constant term.
    let mut re = [[lpc[0]; 80]; 3];
    let mut im = [[0.0_f32; 80]; 3];
    let (mut gz, mut gp) = (1.0_f32, 1.0_f32);
    for &a in &lpc[1..] {
        gz *= POST_ZERO;
        gp *= POST_POLE;
        for ((re, im), coeff) in re.iter_mut().zip(&mut im).zip([a, a * gz, a * gp]) {
            for (((re, im), c), s) in re.iter_mut().zip(im).zip(&*cos).zip(&*sin) {
                *re += coeff * c;
                *im -= coeff * s;
            }
        }
        for m in 0..count {
            let (c, s) = (cos[m], sin[m]);
            cos[m] = c * turn_cos[m] - s * turn_sin[m];
            sin[m] = c * turn_sin[m] + s * turn_cos[m];
        }
    }
    let power = |i: usize, m: usize| re[i][m] * re[i][m] + im[i][m] * im[i][m];
    for m in 0..count {
        post[m] = (power(1, m) / power(2, m).max(1e-12)).sqrt();
        // 1/A has the opposite angle to A.
        let power = power(0, m);
        (cos_phases[m], sin_phases[m]) = if power > STEPPED_PHASE_MIN {
            let size = power.sqrt();
            (re[0][m] / size, -im[0][m] / size)
        } else {
            let (_, phase) = lpc_response(lpc, (m + 1) as f32 * wo);
            (phase.cos(), phase.sin())
        };
    }
}

/// Per-subframe spectral and time-domain features used for voicing classification.
struct VoicingFeatures {
    rms: f32,
    lh2k: f32,       // 0..2 kHz vs 2..4 kHz energy ratio (dB)
    lh1k: f32,       // 0..1 kHz vs 1..4 kHz energy ratio (dB)
    zcr: f32,        // zero-crossing rate (0..1)
    r1_r0: f32,      // normalized 1-lag autocorrelation (-1..1)
    log_rms: f32,    // log10(rms + 1e-4)
    peak_ratio: f32, // log10(max_p_1k / mean_p_1k)
    nlp_prom: f32,   // causal NLP peak prominence (max / mean)
}

/// Linear voicing classifier over spectral tilt, ZCR, 1-lag correlation,
/// energy, NLP peak prominence, and 10 ms subframe continuity. The weights
/// and threshold are inherited from the first session, not re-derived; see
/// `docs/measurements/parameters.md`.
fn classify_voicing(vf: &VoicingFeatures, prev_voiced: bool, other_lh2k: f32) -> bool {
    if vf.rms <= 1e-3 {
        return false;
    }
    let prev_v = if prev_voiced { 1.0_f32 } else { -1.0_f32 };
    let score = 0.58 * vf.lh2k + 0.69 * vf.lh1k - 5.32 * vf.zcr - 7.22 * vf.r1_r0
        + 0.78 * vf.log_rms
        - 2.36 * vf.peak_ratio
        + 2.14 * vf.nlp_prom
        + 1.04 * prev_v
        + 0.15 * other_lh2k;
    score > 8.0
}

/// The voicing features that come from a window's samples alone.
struct WaveFeatures {
    rms: f32,
    zcr: f32,
    r1_r0: f32,
}

/// Computes the [`WaveFeatures`] of a pitch window.
fn wave_features(buf: &[f32; PITCH_WINDOW]) -> WaveFeatures {
    let mut sum_sq = buf[0] * buf[0];
    let (mut r1, mut crossings) = (0.0_f32, 0_u32);
    for (&prev, &v) in buf.iter().zip(&buf[1..]) {
        sum_sq += v * v;
        r1 += v * prev;
        crossings += u32::from((v >= 0.0) != (prev >= 0.0));
    }
    WaveFeatures {
        rms: (sum_sq / (PITCH_WINDOW as f32)).sqrt(),
        zcr: crossings as f32 / ((PITCH_WINDOW - 1) as f32),
        r1_r0: if sum_sq > 1e-9 { r1 / sum_sq } else { 0.0 },
    }
}

/// Joins a window's [`WaveFeatures`] with the features that come from its
/// spectrum: `powers` are the 256 bins from 15.625 Hz to 4 kHz, 15.625 Hz
/// apart.
fn voicing_features(
    wave: &WaveFeatures,
    powers: impl Iterator<Item = f32>,
    nlp_prom: f32,
) -> VoicingFeatures {
    let (mut e1, mut e2, mut e4, mut max_p) = (0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32);
    for (k, p) in (1..=256).zip(powers) {
        if k <= 64 {
            e1 += p;
            if p > max_p {
                max_p = p;
            }
        }
        if k <= 128 {
            e2 += p;
        } else {
            e4 += p;
        }
    }
    VoicingFeatures {
        rms: wave.rms,
        lh2k: 10.0 * (e2 / e4.max(1e-9)).log10(),
        lh1k: 10.0 * (e1 / ((e2 - e1) + e4).max(1e-9)).log10(),
        zcr: wave.zcr,
        r1_r0: wave.r1_r0,
        log_rms: (wave.rms + 1e-4).log10(),
        peak_ratio: if e1 > 1e-9 {
            (max_p / (e1 / 64.0)).log10()
        } else {
            0.0
        },
        nlp_prom,
    }
}

/// Computes `VoicingFeatures` for subframe 0's window.
///
/// They read every fourth bin of the 2,048-point spectrum. Those bins are
/// exactly the spectrum at a quarter of the length, 512 points, which still
/// holds the whole window.
fn extract_voicing_features(
    buf: &[f32; PITCH_WINDOW],
    nlp_prom: f32,
    scratch: &mut Spectrum,
) -> VoicingFeatures {
    let windowed: [f32; PITCH_WINDOW] = std::array::from_fn(|i| buf[i] * PITCH_HANN[i]);
    let (re, im) = (&mut scratch.re[..=256], &mut scratch.im[..=256]);
    real_fft(&windowed, re, im);
    let powers = re[1..].iter().zip(&im[1..]).map(|(r, i)| r * r + i * i);
    voicing_features(&wave_features(buf), powers, nlp_prom)
}

/// Working space for a transform's bins from 0 to 4 kHz. The encoder's three
/// transforms share one, since it is by far the largest thing on its stack.
struct Spectrum {
    re: [f32; HALF_BINS + 1],
    im: [f32; HALF_BINS + 1],
}

/// Computes normalized time-domain autocorrelation for pitch lags `18..=162`.
///
/// Each lag needs the products of samples that far apart, and the energies
/// of the two stretches they come from. The energies are running sums over
/// the window, from its start and from its end, so they are added up once
/// for all lags.
fn compute_lag_autocorr(buf: &[f32; PITCH_WINDOW]) -> [f32; 165] {
    /// Products added up side by side.
    const LANES: usize = 16;
    const MIN_LAG: usize = 18;
    const MAX_LAG: usize = 162;

    // `head[t]` and `tail[t]`: the energy of all but the last, and all but
    // the first, `t` samples.
    let mut head = [0.0_f32; MAX_LAG + 1];
    let mut tail = [0.0_f32; MAX_LAG + 1];
    let (mut from_start, mut from_end) = (0.0_f32, 0.0_f32);
    for i in 0..PITCH_WINDOW - MIN_LAG {
        let left_out = PITCH_WINDOW - 1 - i;
        from_start += buf[i] * buf[i];
        from_end += buf[left_out] * buf[left_out];
        if left_out <= MAX_LAG {
            head[left_out] = from_start;
            tail[left_out] = from_end;
        }
    }

    // Zeros after the window, so that every lag takes whole groups of lanes.
    let mut padded = [0.0_f32; PITCH_WINDOW + LANES];
    padded[..PITCH_WINDOW].copy_from_slice(buf);
    let mut ac = [0.0_f32; 165];
    for lag in MIN_LAG..=MAX_LAG {
        let groups = (PITCH_WINDOW - lag).div_ceil(LANES);
        let (early, _) = padded.as_chunks::<LANES>();
        let (late, _) = padded[lag..].as_chunks::<LANES>();
        let mut sums = [0.0_f32; LANES];
        for (a, b) in early[..groups].iter().zip(&late[..groups]) {
            for ((sum, a), b) in sums.iter_mut().zip(a).zip(b) {
                *sum += a * b;
            }
        }
        // The lanes are added in pairs, then the pairs, and so on.
        for width in [8, 4, 2, 1] {
            let (near, far) = sums.split_at_mut(width);
            for (a, b) in near.iter_mut().zip(far) {
                *a += *b;
            }
        }
        ac[lag] = sums[0] / (head[lag] * tail[lag]).sqrt().max(1e-9);
    }
    ac
}

/// Stage 1 coarse pitch search: joint causal NLP magnitude spectrum (with
/// in-band 2nd & 3rd harmonic reinforcement up to 400 Hz) + decaying
/// Subharmonic Summation (SHS) + normalized lag autocorrelation + voiced-gated
/// Gaussian pitch continuity over all 128 `MODE_3200` `Wo` levels. Its
/// weights are inherited from the first session, not re-derived; see
/// `docs/measurements/parameters.md`.
fn coarse_nlp_shs_ac_wo(
    shs_sums: &[f32; WO_LEVELS],
    low_e: f32,
    nlp_mag: &[f32; 110],
    max_nlp: f32,
    ac_lag: &[f32; 165],
    prev_wo: f32,
    prev_voiced: bool,
) -> usize {
    const CONT_SIGMA: f32 = 0.045;
    let inv_2sig2 = 0.5 / (CONT_SIGMA * CONT_SIGMA);
    let cont_amp = if prev_voiced { 0.055_f32 } else { 0.016_f32 };

    let nlp_at = |b: usize| -> f32 {
        if (12..=105).contains(&b) {
            nlp_mag[b] / max_nlp
        } else {
            0.0
        }
    };
    let mut coarse_idx = 0usize;
    let mut best_score = -1e9_f32;
    for (idx, &shs_sum) in shs_sums.iter().enumerate() {
        let wo = decode_wo(idx as u8);
        let f0_bin = wo * (FFT_SIZE as f32) / (2.0 * PI);
        let b0 = nearest_bin(f0_bin);
        let b2 = nearest_bin(f0_bin * 2.0);
        let b3 = nearest_bin(f0_bin * 3.0);
        let nlp_val = nlp_at(b0) + 0.30 * nlp_at(b2) + 0.13 * nlp_at(b3);
        let shs = shs_sum / low_e.max(1e-9);

        let tau_f = 2.0 * PI / wo;
        let t0 = (tau_f as usize).clamp(18, 161);
        let frac_t = (tau_f - t0 as f32).clamp(0.0, 1.0);
        let ac_val = (ac_lag[t0] * (1.0 - frac_t) + ac_lag[t0 + 1] * frac_t).max(0.0);

        let dw = wo - prev_wo;
        let continuity = 1.0 + cont_amp * (-dw * dw * inv_2sig2).exp();
        let score = (0.15 * shs + nlp_val + 0.16 * ac_val) * continuity;
        if score > best_score {
            best_score = score;
            coarse_idx = idx;
        }
    }
    coarse_idx
}

/// The bin nearest to `x`, a position on the bin axis (never negative).
fn nearest_bin(x: f32) -> usize {
    (x + 0.5) as usize
}

/// The subharmonic sum of each pitch level: the power at its harmonics below
/// 2 kHz, minus some of the power halfway between them, with weights that
/// decay from harmonic to harmonic.
///
/// The power at a bin is a sum over 5 bins, and between harmonics over 3.
/// Different levels read the same bins, so these sums are worked out once and
/// kept in `work`, whose contents don't matter. A sum that would reach past
/// 2 kHz is 0.
fn subharmonic_sums(
    mag2: &[f32; HALF_BINS + 1],
    work: &mut [f32; HALF_BINS + 1],
) -> [f32; WO_LEVELS] {
    const SHS_DECAY: f32 = 0.93;
    work.fill(0.0);
    let (peaks, troughs) = work.split_at_mut(LOW_BINS);
    for (slot, bins) in peaks[2..LOW_BINS - 1].iter_mut().zip(mag2.windows(5)) {
        *slot = bins[0] + bins[1] + bins[2] + bins[3] + bins[4];
    }
    for (slot, bins) in troughs[1..LOW_BINS].iter_mut().zip(mag2.windows(3)) {
        *slot = bins[0] + bins[1] + bins[2];
    }

    let f0_bins: [f32; WO_LEVELS] =
        std::array::from_fn(|idx| decode_wo(idx as u8) * (FFT_SIZE as f32) / (2.0 * PI));
    let mut sums = [0.0_f32; WO_LEVELS];
    let mut hm = 1.0_f32;
    for m in 1..=24 {
        for (sum, &f0_bin) in sums.iter_mut().zip(&f0_bins) {
            let harmonic = (m as f32) * f0_bin;
            if harmonic > LOW_BINS as f32 {
                break; // the levels rise, so the rest are past 2 kHz too
            }
            let b = nearest_bin(harmonic).min(LOW_BINS - 1);
            let bt = nearest_bin(((m as f32) + 0.5) * f0_bin).min(LOW_BINS);
            *sum += hm * peaks[b];
            *sum -= 0.35 * hm * troughs[bt];
        }
        hm *= SHS_DECAY;
    }
    sums
}

/// Computes the causal Non-Linear Pitch (NLP) squared-waveform envelope
/// magnitude spectrum in 50..400 Hz (bins `12..=106`), its maximum, and its
/// peak-to-mean prominence ratio.
fn compute_nlp_spectrum(
    history: &[f32; ANALYSIS_WINDOW],
    scratch: &mut Spectrum,
) -> ([f32; 110], f32, f32) {
    let mut sq = history.map(|x| x * x);
    let mean_sq = sq.iter().sum::<f32>() / (ANALYSIS_WINDOW as f32);
    for (x, w) in sq.iter_mut().zip(NLP_HANN.iter()) {
        *x = (*x - mean_sq) * w;
    }
    let Spectrum { re, im } = scratch;
    real_fft(&sq, re, im);
    let mut nlp_mag = [0.0_f32; 110];
    let mut max_nlp = 1e-9_f32;
    let mut sum_nlp = 0.0_f32;
    for k in 12..=106 {
        let v = (re[k] * re[k] + im[k] * im[k]).sqrt();
        nlp_mag[k] = v;
        sum_nlp += v;
        if v > max_nlp {
            max_nlp = v;
        }
    }
    let nlp_prom = max_nlp / (sum_nlp / 95.0).max(1e-9);
    (nlp_mag, max_nlp, nlp_prom)
}

/// Stage 2 fine pitch refinement: full-band (`0..4 kHz`) 2048-point linearly
/// interpolated harmonic power comb within `±3` indices of `coarse_idx`.
fn fine_comb_wo(mag2: &[f32; HALF_BINS + 1], coarse_idx: usize) -> usize {
    const FINE_RADIUS: usize = 3;
    let lo = coarse_idx.saturating_sub(FINE_RADIUS);
    let hi = (coarse_idx + FINE_RADIUS).min(WO_LEVELS - 1);
    let mut best_idx = coarse_idx;
    let mut best_comb = -1.0_f32;
    for idx in lo..=hi {
        let wo = decode_wo(idx as u8);
        let f0 = wo * (FFT_SIZE as f32) / (2.0 * PI);
        let max_m = ((HALF_BINS as f32 / f0) as usize).clamp(1, 80);
        let mut energy = 0.0_f32;
        for m in 1..=max_m {
            let c = (m as f32) * f0;
            let b0 = c as usize;
            let frac = c - (b0 as f32);
            if b0 < HALF_BINS {
                energy += mag2[b0] * (1.0 - frac) + mag2[b0 + 1] * frac;
            }
        }
        if energy > best_comb {
            best_comb = energy;
            best_idx = idx;
        }
    }
    best_idx
}

/// Estimates fundamental angular frequency `Wo`, causal NLP peak prominence,
/// and `VoicingFeatures` for subframe 1 using a two-stage pipeline:
/// 1. Coarse search: joint causal NLP magnitude spectrum + decaying SHS +
///    normalized lag autocorrelation + voiced-gated Gaussian continuity.
/// 2. Fine refinement: full-band (`0..4 kHz`) 2048-point linearly interpolated
///    harmonic power comb within `±3` indices around the coarse candidate.
fn estimate_pitch_and_sub1(
    buf: &[f32; PITCH_WINDOW],
    history: &[f32; ANALYSIS_WINDOW],
    prev_wo: f32,
    prev_voiced: bool,
    scratch: &mut Spectrum,
) -> (f32, f32, VoicingFeatures) {
    let wave = wave_features(buf);
    if wave.rms < 1e-4 {
        let vf = VoicingFeatures {
            rms: 0.0,
            lh2k: -20.0,
            lh1k: -20.0,
            zcr: wave.zcr,
            r1_r0: wave.r1_r0,
            log_rms: -4.0,
            peak_ratio: 0.0,
            nlp_prom: 0.0,
        };
        return (decode_wo(3), 0.0, vf);
    }

    let (nlp_mag, max_nlp, nlp_prom) = compute_nlp_spectrum(history, scratch);

    // 1. Speech power spectrum via 2048-pt FFT, left in the space that held
    // the transform's real parts.
    let windowed: [f32; PITCH_WINDOW] = std::array::from_fn(|i| buf[i] * PITCH_HANN[i]);
    let Spectrum { re: mag2, im } = scratch;
    real_fft(&windowed, mag2, im);
    for (re, im) in mag2.iter_mut().zip(im.iter()) {
        *re = *re * *re + im * im;
    }
    // The search leaves out the constant part of the signal.
    mag2[0] = 0.0;
    let low_e: f32 = mag2[1..=LOW_BINS].iter().sum();
    let vf = voicing_features(&wave, mag2[4..].iter().step_by(4).copied(), nlp_prom);
    if low_e < 1e-6 {
        return (decode_wo(3), nlp_prom, vf);
    }

    // 2. Stage 1 (Coarse): Joint NLP + decaying SHS + lag autocorrelation.
    let ac_lag = compute_lag_autocorr(buf);
    // The transform's imaginary parts are done with, so the sums use their space.
    let shs_sums = subharmonic_sums(mag2, im);
    let coarse_idx = coarse_nlp_shs_ac_wo(
        &shs_sums,
        low_e,
        &nlp_mag,
        max_nlp,
        &ac_lag,
        prev_wo,
        prev_voiced,
    );

    // 3. Stage 2 (Fine): full-band 2048-pt interpolated harmonic power comb.
    let best_idx = fine_comb_wo(mag2, coarse_idx);
    (
        decode_wo(best_idx as u8).clamp(WO_MIN, WO_MAX),
        nlp_prom,
        vf,
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::f64::consts::PI as PI64;

    /// Each table worked out once matches the formula it replaces.
    #[test]
    fn tables_match_their_formulas() {
        for (n, &w) in STEP_WINDOW.iter().enumerate() {
            let want = 0.5 * (1.0 - (2.0 * PI64 * n as f64 / 160.0).cos());
            assert!((f64::from(w) - want).abs() < 1e-6, "window[{n}] = {w}");
        }
        for (n, &w) in PITCH_HANN.iter().enumerate() {
            let want = 0.5 * (1.0 - (2.0 * PI64 * n as f64 / 320.0).cos());
            assert!(
                (f64::from(w) - want).abs() < 1e-6,
                "pitch window[{n}] = {w}"
            );
        }
        for (n, &w) in NLP_HANN.iter().enumerate() {
            let want = 0.5 * (1.0 - (2.0 * PI64 * n as f64 / 400.0).cos());
            assert!((f64::from(w) - want).abs() < 1e-6, "NLP window[{n}] = {w}");
        }
        let (window, energy) = &*LPC_HANN;
        for (n, &w) in window.iter().enumerate() {
            let want = 0.5 * (1.0 - (2.0 * PI64 * n as f64 / 280.0).cos());
            assert!((w - want).abs() < 1e-12, "LPC window[{n}] = {w}");
        }
        // The squares of a Hann window of length N add up to 3N/8.
        assert!((energy - 105.0).abs() < 1e-9, "LPC window energy {energy}");
        for (i, &t) in UNVOICED_TILT.iter().enumerate() {
            let w = (i + 1) as f64 * 2.0 * PI64 * 50.0 / 8000.0;
            let want = 0.84 / (1.0 + 0.16 * 0.16 - 0.32 * w.cos()).sqrt();
            assert!((f64::from(t) - want).abs() < 1e-6, "tilt[{i}] = {t}");
        }
    }

    /// A made-up voiced window: a few harmonics of `hz` and some noise.
    fn test_window(hz: f32) -> [f32; PITCH_WINDOW] {
        let mut noise = 0x1234_5678_u32;
        std::array::from_fn(|i| {
            let t = 2.0 * PI * hz * (i as f32) / SAMPLE_RATE;
            noise = noise.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            let hiss = (noise >> 16) as f32 / 65_536.0 - 0.5;
            100.0 * t.sin() + 60.0 * (2.0 * t + 1.0).sin() + 30.0 * (5.0 * t).cos() + 20.0 * hiss
        })
    }

    /// The lag autocorrelation's shared sums give the same values as direct
    /// sums in `f64` for each lag.
    #[test]
    fn lag_autocorrelation_matches_direct_sums() {
        for hz in [55.0, 123.0, 390.0] {
            let buf = test_window(hz);
            let ac = compute_lag_autocorr(&buf);
            for (lag, &got) in ac.iter().enumerate() {
                let (mut num, mut d1, mut d2) = (0.0_f64, 0.0_f64, 0.0_f64);
                for (&a, &b) in buf.iter().zip(&buf[lag..]) {
                    num += f64::from(a) * f64::from(b);
                    d1 += f64::from(a).powi(2);
                    d2 += f64::from(b).powi(2);
                }
                let want = if (18..=162).contains(&lag) {
                    num / (d1 * d2).sqrt()
                } else {
                    0.0
                };
                assert!(
                    (f64::from(got) - want).abs() < 1e-5,
                    "{hz} Hz, lag {lag}: {got} against {want}"
                );
            }
        }
    }

    /// The subharmonic sums from shared bin sums match sums done afresh for
    /// each pitch level.
    #[test]
    fn subharmonic_sums_match_direct_sums() {
        let mag2: [f32; HALF_BINS + 1] = std::array::from_fn(|k| {
            if k == 0 {
                0.0
            } else {
                ((k * k) as f32).sin() + 1.5
            }
        });
        let mut work = [f32::NAN; HALF_BINS + 1];
        let sums = subharmonic_sums(&mag2, &mut work);
        let total = |bins: std::ops::RangeInclusive<usize>| -> f64 {
            mag2[bins].iter().map(|&p| f64::from(p)).sum()
        };
        for (idx, &got) in sums.iter().enumerate() {
            // Some harmonics lie exactly between two bins, so the positions
            // are in `f32` here too, with the library's `round`.
            let f0 = decode_wo(idx as u8) * 2048.0 / (2.0 * PI);
            let mut want = 0.0_f64;
            for m in 1..=((512.0 / f0).floor() as i32).min(24) {
                let weight = 0.93_f64.powi(m - 1);
                let b = (m as f32 * f0).round() as usize;
                if b <= 510 {
                    want += weight * total(b - 2..=b + 2);
                }
                let bt = ((m as f32 + 0.5) * f0).round() as usize;
                if bt <= 511 {
                    want -= 0.35 * weight * total(bt - 1..=bt + 1);
                }
            }
            assert!(
                (f64::from(got) - want).abs() < 1e-4 * want.abs().max(1.0),
                "level {idx}: {got} against {want}"
            );
        }
    }

    /// Subframe 0's voicing features, from a 512-point spectrum, match the
    /// ones from every fourth bin of a 2,048-point spectrum.
    #[test]
    fn short_spectrum_gives_the_same_voicing_features() {
        let buf = test_window(140.0);
        let mut scratch = Spectrum {
            re: [f32::NAN; HALF_BINS + 1],
            im: [f32::NAN; HALF_BINS + 1],
        };
        let got = extract_voicing_features(&buf, 3.0, &mut scratch);
        let windowed: Vec<f32> = buf
            .iter()
            .zip(PITCH_HANN.iter())
            .map(|(x, w)| x * w)
            .collect();
        let Spectrum { re, im } = &mut scratch;
        real_fft(&windowed, re, im);
        let powers = (1..=256).map(|k| re[4 * k] * re[4 * k] + im[4 * k] * im[4 * k]);
        let want = voicing_features(&wave_features(&buf), powers, 3.0);
        for (name, got, want) in [
            ("lh2k", got.lh2k, want.lh2k),
            ("lh1k", got.lh1k, want.lh1k),
            ("peak_ratio", got.peak_ratio, want.peak_ratio),
        ] {
            assert!((got - want).abs() < 1e-4, "{name}: {got} against {want}");
        }
    }

    /// The post filter's stepped cosines and sines give the same gains and
    /// phases as evaluating the polynomials directly in `f64`.
    #[test]
    fn post_filter_matches_direct_polynomials() {
        let lsps = [0.2, 0.35, 0.6, 0.9, 1.2, 1.5, 1.8, 2.1, 2.5, 2.8];
        let lpc = lsp_to_lpc(&lsps);
        for hz in [50.0_f32, 101.0, 399.0] {
            let wo = 2.0 * PI * hz / SAMPLE_RATE;
            let count = harmonic_count(wo);
            let (mut turn_cos, mut turn_sin) = (vec![0.0; count], vec![0.0; count]);
            fill_turns(wo, wo, &mut turn_cos, &mut turn_sin);
            let mut post = vec![0.0; count];
            let (mut cos, mut sin) = (vec![0.0; count], vec![0.0; count]);
            post_filter(
                &lpc,
                wo,
                (&turn_cos, &turn_sin),
                &mut post,
                &mut cos,
                &mut sin,
            );
            for m in 0..count {
                let w = (m + 1) as f64 * f64::from(wo);
                // (size, angle) of A at radius `r`.
                let polar = |r: f64| {
                    let (mut re, mut im) = (0.0_f64, 0.0_f64);
                    for (k, &a) in lpc.iter().enumerate() {
                        let a = f64::from(a) * r.powf(k as f64);
                        re += a * (k as f64 * w).cos();
                        im -= a * (k as f64 * w).sin();
                    }
                    (re.hypot(im), im.atan2(re))
                };
                let gain = polar(0.90).0 / polar(0.95).0;
                let angle = -polar(1.0).1;
                let at = format!("{hz} Hz, harmonic {}", m + 1);
                assert!((f64::from(post[m]) / gain - 1.0).abs() < 1e-3, "{at}: gain");
                assert!((f64::from(cos[m]) - angle.cos()).abs() < 1e-3, "{at}: cos");
                assert!((f64::from(sin[m]) - angle.sin()).abs() < 1e-3, "{at}: sin");
            }
        }
    }

    /// Where `|A|²` is nearly 0, the phase is `lpc_response`'s, not one from
    /// stepped cosines and sines.
    #[test]
    fn nearly_cancelled_harmonics_get_a_fresh_phase() {
        // Eight LSPs crowded round 1 kHz (π/4), the 20th harmonic of 50 Hz.
        let lsps = [0.75, 0.76, 0.77, 0.78, 0.79, 0.80, 0.81, 0.82, 1.5, 2.5];
        let lpc = lsp_to_lpc(&lsps);
        let count = harmonic_count(WO_MIN);
        let (mut turn_cos, mut turn_sin) = (vec![0.0; count], vec![0.0; count]);
        fill_turns(WO_MIN, WO_MIN, &mut turn_cos, &mut turn_sin);
        let mut post = vec![0.0; count];
        let (mut cos, mut sin) = (vec![0.0; count], vec![0.0; count]);
        post_filter(
            &lpc,
            WO_MIN,
            (&turn_cos, &turn_sin),
            &mut post,
            &mut cos,
            &mut sin,
        );
        let (gain, phase) = lpc_response(&lpc, 20.0 * WO_MIN);
        assert!(
            gain >= 100.0,
            "|1/A| is only {gain}, not a near-cancelling harmonic"
        );
        assert!((cos[19] - phase.cos()).abs() < 1e-6, "cos {}", cos[19]);
        assert!((sin[19] - phase.sin()).abs() < 1e-6, "sin {}", sin[19]);
    }
}
