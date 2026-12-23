// astar-codec2 — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE
// and LICENSE-EXCEPTIONS.md (Section 7 App Store distribution exception).

//! Independent pure-Rust sinusoidal speech vocoder, compatible with Codec 2
//! `MODE_3200` (the voice mode M17 uses).
//!
//! Operates on 20 ms frames of 8 kHz 16-bit linear PCM (`160` samples) and
//! produces 64-bit (`8`-byte) compressed frames matching the `MODE_3200` bit
//! budget (`2` voicing + `7` Wo + `5` energy + `50` LSP = `64` bits).
//!
//! The [`Codec2Voice`] trait matches `astar-codec::codec2::Codec2Voice` so
//! [`Codec2`] can be dropped directly into `~/dev/astar` without adapter glue.
//!
//! `MODE_1600` is also present ([`Codec2Voice1600`]), but it is uncalibrated:
//! its tables have not been measured against the reference decoder.

#![forbid(unsafe_code)]

pub mod bitpack;
mod fft;
mod harmonics;
pub mod lpc;
pub mod quant;
pub mod synth;

use bitpack::{QuantizedFrame, QuantizedFrame1600, pack_1600, pack_3200, unpack_1600, unpack_3200};
pub use quant::{CodebookProfile, CodebookProfile1600};
pub use synth::{FRAME_SAMPLES, FRAME_SAMPLES_1600, FrameParams, FrameParams1600};

/// Drop-in voice codec trait matching `astar-codec::codec2::Codec2Voice`.
///
/// Mode is `MODE_3200`: 160 PCM samples (20 ms @ 8 kHz) <-> 8 bytes (64 bits).
pub trait Codec2Voice: Send {
    /// Encodes one 20 ms frame of 8 kHz 16-bit linear PCM into 64 bits.
    fn encode(&mut self, pcm: &[i16; FRAME_SAMPLES]) -> [u8; 8];
    /// Decodes 64 compressed bits back into one 20 ms frame of 8 kHz PCM.
    fn decode(&mut self, bits: &[u8; 8]) -> [i16; FRAME_SAMPLES];
}

/// Half-rate `MODE_1600` voice codec trait for M17 `Voice1600Data` streams.
///
/// Mode is `MODE_1600`: 320 PCM samples (40 ms @ 8 kHz) <-> 8 bytes (64 bits),
/// leaving the remaining 8 bytes of each 16-byte M17 stream payload for data.
///
/// `MODE_1600` is uncalibrated: its tables have not been measured against the
/// reference decoder.
pub trait Codec2Voice1600: Send {
    /// Encodes one 40 ms frame of 8 kHz 16-bit linear PCM into 64 bits.
    fn encode_1600(&mut self, pcm: &[i16; FRAME_SAMPLES_1600]) -> [u8; 8];
    /// Decodes 64 compressed bits back into one 40 ms frame of 8 kHz PCM.
    fn decode_1600(&mut self, bits: &[u8; 8]) -> [i16; FRAME_SAMPLES_1600];
}

/// Supported Codec 2 operating modes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Codec2Mode {
    /// 3200 bit/s full-rate M17 voice mode: 160 samples (20 ms) <-> 64 bits.
    Mode3200,
    /// 1600 bit/s half-rate M17 voice+data mode: 320 samples (40 ms) <-> 64 bits.
    Mode1600,
}

impl Codec2Mode {
    /// Number of 8 kHz PCM samples per frame (`160` for `Mode3200`, `320` for `Mode1600`).
    #[must_use]
    pub const fn samples_per_frame(self) -> usize {
        match self {
            Self::Mode3200 => FRAME_SAMPLES,
            Self::Mode1600 => FRAME_SAMPLES_1600,
        }
    }

    /// Number of compressed bits per frame (`64` for both `Mode3200` and `Mode1600`).
    #[must_use]
    pub const fn bits_per_frame(self) -> usize {
        match self {
            Self::Mode3200 | Self::Mode1600 => 64,
        }
    }

    /// Number of compressed bytes per frame (`8` for both modes).
    #[must_use]
    pub const fn bytes_per_frame(self) -> usize {
        self.bits_per_frame() / 8
    }
}

/// Encoder and decoder instance compatible with Codec 2 (`MODE_3200` and `MODE_1600`).
#[derive(Debug, Clone)]
pub struct Codec2 {
    mode: Codec2Mode,
    codebook: CodebookProfile,
    codebook_1600: CodebookProfile1600,
    analyzer: synth::AnalyzerState,
    synthesizer: synth::SynthesizerState,
}

impl Codec2 {
    /// Creates a new codec using the built-in analytical codebook profiles.
    #[must_use]
    pub fn new(mode: Codec2Mode) -> Self {
        Self {
            mode,
            codebook: CodebookProfile::analytical(),
            codebook_1600: CodebookProfile1600::analytical(),
            analyzer: synth::AnalyzerState::new(),
            synthesizer: synth::SynthesizerState::new(),
        }
    }

    /// Creates a new `MODE_3200` codec with a caller-supplied [`CodebookProfile`].
    #[must_use]
    pub fn with_codebook(mode: Codec2Mode, codebook: CodebookProfile) -> Self {
        Self {
            mode,
            codebook,
            codebook_1600: CodebookProfile1600::analytical(),
            analyzer: synth::AnalyzerState::new(),
            synthesizer: synth::SynthesizerState::new(),
        }
    }

    /// Creates a new `MODE_1600` codec with a caller-supplied [`CodebookProfile1600`].
    #[must_use]
    pub fn with_codebook_1600(codebook_1600: CodebookProfile1600) -> Self {
        Self {
            mode: Codec2Mode::Mode1600,
            codebook: CodebookProfile::analytical(),
            codebook_1600,
            analyzer: synth::AnalyzerState::new(),
            synthesizer: synth::SynthesizerState::new(),
        }
    }

    /// True when every float the analyser and the synthesiser carry from one
    /// frame to the next is finite (no NaN, no infinity).
    #[must_use]
    pub fn state_is_finite(&self) -> bool {
        self.analyzer.is_finite() && self.synthesizer.is_finite()
    }

    /// Returns the active [`Codec2Mode`].
    #[must_use]
    pub const fn mode(&self) -> Codec2Mode {
        self.mode
    }

    /// Number of PCM samples per frame (`160` for `Mode3200`).
    #[must_use]
    pub const fn samples_per_frame(&self) -> usize {
        self.mode.samples_per_frame()
    }

    /// Number of compressed bits per frame (`64` for `Mode3200`).
    #[must_use]
    pub const fn bits_per_frame(&self) -> usize {
        self.mode.bits_per_frame()
    }

    /// Analyzes and quantizes one 160-sample frame into raw bytes and returns
    /// the analyzed [`FrameParams`] alongside the 8-byte bitstream.
    pub fn encode_with_params(&mut self, pcm: &[i16; FRAME_SAMPLES]) -> ([u8; 8], FrameParams) {
        let params = self.analyzer.analyze(pcm);
        let q = QuantizedFrame {
            voiced: params.voiced,
            wo_idx: quant::encode_wo(params.wo),
            energy_idx: quant::encode_energy(params.energy),
            lsp_idx: self.codebook.encode_lsps(&params.lsps),
        };
        let bytes = pack_3200(&q, &self.codebook.lsp_bits, self.codebook.use_gray);
        (bytes, params)
    }

    /// Unpacks an 8-byte frame into dequantized [`FrameParams`] without
    /// advancing the synthesizer state.
    #[must_use]
    pub fn unpack_params(&self, bits: &[u8; 8]) -> FrameParams {
        let q = unpack_3200(bits, &self.codebook.lsp_bits, self.codebook.use_gray);
        FrameParams {
            voiced: q.voiced,
            wo: quant::decode_wo(q.wo_idx),
            energy: quant::decode_energy(q.energy_idx),
            lsps: self.codebook.decode_lsps(&q.lsp_idx),
        }
    }
    /// Analyzes and quantizes one 320-sample (40 ms) `MODE_1600` frame into
    /// 8 bytes alongside its analyzed [`FrameParams1600`].
    pub fn encode_1600_with_params(
        &mut self,
        pcm: &[i16; FRAME_SAMPLES_1600],
    ) -> ([u8; 8], FrameParams1600) {
        let params = self.analyzer.analyze_1600(pcm);
        let q = QuantizedFrame1600 {
            voiced: params.voiced,
            wo_idx: [
                quant::encode_wo(params.wo[0]),
                quant::encode_wo(params.wo[1]),
            ],
            energy_idx: [
                quant::encode_energy(params.energy[0]),
                quant::encode_energy(params.energy[1]),
            ],
            lsp_idx: self.codebook_1600.encode_lsps(&params.lsps),
        };
        let bytes = pack_1600(
            &q,
            &self.codebook_1600.lsp_bits,
            self.codebook_1600.use_gray,
        );
        (bytes, params)
    }

    /// Unpacks an 8-byte `MODE_1600` frame into dequantized [`FrameParams1600`]
    /// without advancing the synthesizer state.
    #[must_use]
    pub fn unpack_params_1600(&self, bits: &[u8; 8]) -> FrameParams1600 {
        let q = unpack_1600(
            bits,
            &self.codebook_1600.lsp_bits,
            self.codebook_1600.use_gray,
        );
        FrameParams1600 {
            voiced: q.voiced,
            wo: [quant::decode_wo(q.wo_idx[0]), quant::decode_wo(q.wo_idx[1])],
            energy: [
                quant::decode_energy(q.energy_idx[0]),
                quant::decode_energy(q.energy_idx[1]),
            ],
            lsps: self.codebook_1600.decode_lsps(&q.lsp_idx),
        }
    }
}

impl Codec2Voice for Codec2 {
    fn encode(&mut self, pcm: &[i16; FRAME_SAMPLES]) -> [u8; 8] {
        self.encode_with_params(pcm).0
    }

    fn decode(&mut self, bits: &[u8; 8]) -> [i16; FRAME_SAMPLES] {
        let params = self.unpack_params(bits);
        self.synthesizer.synthesize(&params)
    }
}

impl Codec2Voice1600 for Codec2 {
    fn encode_1600(&mut self, pcm: &[i16; FRAME_SAMPLES_1600]) -> [u8; 8] {
        self.encode_1600_with_params(pcm).0
    }

    fn decode_1600(&mut self, bits: &[u8; 8]) -> [i16; FRAME_SAMPLES_1600] {
        let params = self.unpack_params_1600(bits);
        self.synthesizer.synthesize_1600(&params)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::f32::consts::PI;

    #[test]
    fn silence_encodes_and_decodes_quietly() {
        let mut enc = Codec2::new(Codec2Mode::Mode3200);
        let mut dec = Codec2::new(Codec2Mode::Mode3200);
        let silence = [0i16; FRAME_SAMPLES];
        for _ in 0..4 {
            let bits = enc.encode(&silence);
            let out = dec.decode(&bits);
            let peak = out.iter().map(|&s| s.unsigned_abs()).max().unwrap_or(0);
            assert!(peak < 50, "silence decoded with unexpected peak {peak}");
        }
    }

    #[test]
    fn voiced_vowel_like_tone_preserves_pitch_voicing_and_energy() {
        let mut enc = Codec2::new(Codec2Mode::Mode3200);
        let mut dec = Codec2::new(Codec2Mode::Mode3200);

        let f0 = 160.0_f32; // 160 Hz fundamental (period = 50 samples @ 8 kHz)
        let mut last_out = [0i16; FRAME_SAMPLES];
        let mut last_bits = [0u8; 8];

        for frame_idx in 0..6 {
            let mut pcm = [0i16; FRAME_SAMPLES];
            for (i, slot) in pcm.iter_mut().enumerate() {
                let n = (frame_idx * FRAME_SAMPLES + i) as f32;
                let t = n / 8000.0;
                // Fundamental + 2nd + 3rd harmonic (speech-like voiced vowel)
                let sig = 0.55 * (2.0 * PI * f0 * t).sin()
                    + 0.30 * (2.0 * PI * 2.0 * f0 * t).sin()
                    + 0.15 * (2.0 * PI * 3.0 * f0 * t).sin();
                *slot = (sig * 12000.0) as i16;
            }
            last_bits = enc.encode(&pcm);
            last_out = dec.decode(&last_bits);
        }

        let decoded_params = dec.unpack_params(&last_bits);
        assert!(decoded_params.voiced[0] && decoded_params.voiced[1]);
        let decoded_hz = decoded_params.wo * 8000.0 / (2.0 * PI);
        assert!(
            (decoded_hz - f0).abs() < 12.0,
            "decoded pitch {decoded_hz:.1} Hz drifted from {f0} Hz"
        );

        let rms = (last_out
            .iter()
            .map(|&s| f32::from(s) * f32::from(s))
            .sum::<f32>()
            / (FRAME_SAMPLES as f32))
            .sqrt();
        assert!(
            rms > 1500.0,
            "synthesized voiced frame too quiet: RMS={rms}"
        );
    }

    #[test]
    fn mode_1600_voiced_round_trip_preserves_pitch_voicing_and_energy() {
        let mut enc = Codec2::new(Codec2Mode::Mode1600);
        let mut dec = Codec2::new(Codec2Mode::Mode1600);
        assert_eq!(enc.samples_per_frame(), 320);
        assert_eq!(enc.bits_per_frame(), 64);

        let f0 = 150.0_f32;
        let mut last_bits = [0u8; 8];
        let mut last_out = [0i16; FRAME_SAMPLES_1600];

        for frame_idx in 0..4 {
            let mut pcm = [0i16; FRAME_SAMPLES_1600];
            for (i, slot) in pcm.iter_mut().enumerate() {
                let t = ((frame_idx * FRAME_SAMPLES_1600 + i) as f32) / 8000.0;
                let sig = 0.6 * (2.0 * PI * f0 * t).sin()
                    + 0.25 * (2.0 * PI * 2.0 * f0 * t).sin()
                    + 0.15 * (2.0 * PI * 3.0 * f0 * t).sin();
                *slot = (sig * 12000.0) as i16;
            }
            last_bits = enc.encode_1600(&pcm);
            last_out = dec.decode_1600(&last_bits);
        }

        let params = dec.unpack_params_1600(&last_bits);
        assert!(params.voiced.iter().all(|&v| v));
        for &wo in &params.wo {
            let hz = wo * 8000.0 / (2.0 * PI);
            assert!(
                (hz - f0).abs() < 12.0,
                "1600 bps decoded pitch {hz:.1} Hz drifted from {f0} Hz"
            );
        }

        let rms = (last_out
            .iter()
            .map(|&s| f32::from(s) * f32::from(s))
            .sum::<f32>()
            / (FRAME_SAMPLES_1600 as f32))
            .sqrt();
        assert!(
            rms > 1500.0,
            "1600 bps synthesized audio too quiet: RMS={rms}"
        );
    }

    /// A steady 1 kHz tone at 1,600 RMS keeps its level through the
    /// decoder. Our encoder sends it at energy index 0 (a pure sine leaves
    /// almost no LPC residual), so this checks that the decoder's garbage
    /// protection (the decaying hold on floor-energy frames) does not fade a
    /// tone whose spectrum stays the same frame after frame.
    #[test]
    fn steady_sine_keeps_its_level() {
        let mut enc = Codec2::new(Codec2Mode::Mode3200);
        let mut dec = Codec2::new(Codec2Mode::Mode3200);
        // The phase is computed in f64: in f32, `2π·1000·n/8000` loses
        // enough precision by n = 24,000 to perturb the encoder's LSPs, and
        // then even `c2dec` plays the bits below this test's bound.
        let amplitude = 1600.0 * std::f64::consts::SQRT_2;
        let mut rms_per_frame = Vec::with_capacity(150);
        for frame_idx in 0..150 {
            let mut pcm = [0i16; FRAME_SAMPLES];
            for (i, slot) in pcm.iter_mut().enumerate() {
                let n = (frame_idx * FRAME_SAMPLES + i) as f64;
                let phase = 2.0 * std::f64::consts::PI * 1000.0 * n / 8000.0;
                *slot = (amplitude * phase.sin()).round() as i16;
            }
            let out = dec.decode(&enc.encode(&pcm));
            let rms = (out
                .iter()
                .map(|&s| f32::from(s) * f32::from(s))
                .sum::<f32>()
                / (FRAME_SAMPLES as f32))
                .sqrt();
            rms_per_frame.push(rms);
        }
        for (frame, &rms) in rms_per_frame.iter().enumerate().skip(10) {
            assert!(
                rms >= 400.0,
                "steady tone faded: frame {frame} RMS {rms:.0} (< 400)"
            );
        }
    }
}
