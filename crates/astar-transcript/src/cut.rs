// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Cutting a long over into pieces the engine can take, at most 30 s each.
//!
//! A piece is measured in 20 ms frames by their RMS level. Once it is over
//! 25 s long it is cut in the middle of the first pause that ends after that
//! moment: 10 frames in a row (200 ms), each at or below a tenth of the
//! piece's 90th-percentile frame level. With no such pause it is cut at 30 s.
//! Only audio up to the end of the pause is looked at, so the pieces do not
//! depend on how the audio arrives.

/// 20 ms frames in a second.
const FRAMES_A_SECOND: u32 = 50;
/// A pause ends after this many frames of its piece: 25 s.
const LONG_ENOUGH: usize = 25 * FRAMES_A_SECOND as usize;
/// A piece is never longer than this many frames: 30 s.
const LONGEST: usize = 30 * FRAMES_A_SECOND as usize;
/// Quiet frames in a row that make a pause.
const PAUSE: usize = 10;

/// A stretch of an over, short enough for the engine.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Piece {
    /// Where it starts, from the start of the over.
    pub start_ms: u64,
    pub samples: Vec<i16>,
}

/// Takes an over as it arrives and hands it back in [`Piece`]s.
#[derive(Debug)]
pub struct Cutter {
    rate: u32,
    /// Samples in a frame.
    frame: usize,
    /// The piece so far.
    samples: Vec<i16>,
    /// The energy of each whole frame of `samples`: the sum of the squares,
    /// which orders frames as their RMS level does, and needs no rounding.
    energies: Vec<u64>,
    /// Samples of the over in earlier pieces.
    start: u64,
}

impl Cutter {
    /// A cutter for one over at `rate` samples a second.
    ///
    /// # Panics
    ///
    /// If a 20 ms frame is not a whole number of samples at `rate`.
    #[must_use]
    pub fn new(rate: u32) -> Self {
        assert!(
            rate > 0 && rate.is_multiple_of(FRAMES_A_SECOND),
            "no whole 20 ms frames at {rate} samples a second"
        );
        Cutter {
            rate,
            frame: (rate / FRAMES_A_SECOND) as usize,
            samples: Vec::new(),
            energies: Vec::new(),
            start: 0,
        }
    }

    /// Take more of the over, and return the pieces it completed.
    pub fn push(&mut self, mut samples: &[i16]) -> Vec<Piece> {
        let mut pieces = Vec::new();
        while !samples.is_empty() {
            let measured = self.energies.len() * self.frame;
            let wanted = measured + self.frame - self.samples.len();
            let (now, later) = samples.split_at(wanted.min(samples.len()));
            self.samples.extend_from_slice(now);
            samples = later;
            if now.len() == wanted {
                let energy = self.samples[measured..]
                    .iter()
                    .map(|&s| u64::from(s.unsigned_abs()).pow(2))
                    .sum();
                self.energies.push(energy);
                if let Some(frames) = self.cut_after() {
                    pieces.push(self.cut(frames));
                }
            }
        }
        pieces
    }

    /// What is left of the over; `None` when nothing is.
    #[must_use]
    pub fn finish(self) -> Option<Piece> {
        let start_ms = self.start_ms();
        (!self.samples.is_empty()).then_some(Piece {
            start_ms,
            samples: self.samples,
        })
    }

    /// How many frames to cut off, now that another one is in.
    fn cut_after(&self) -> Option<usize> {
        let frames = self.energies.len();
        if frames > LONG_ENOUGH && self.ends_in_pause() {
            Some(frames - PAUSE / 2)
        } else {
            (frames == LONGEST).then_some(LONGEST)
        }
    }

    /// Whether the last [`PAUSE`] frames are all quiet.
    fn ends_in_pause(&self) -> bool {
        let mut sorted = self.energies.clone();
        // The 90th percentile by nearest rank.
        let rank = (sorted.len() * 9).div_ceil(10) - 1;
        let loud = *sorted.select_nth_unstable(rank).1;
        // A tenth of the level is a hundredth of the energy.
        self.energies[self.energies.len() - PAUSE..]
            .iter()
            .all(|&energy| energy * 100 <= loud)
    }

    fn cut(&mut self, frames: usize) -> Piece {
        let start_ms = self.start_ms();
        let rest = self.samples.split_off(frames * self.frame);
        let samples = std::mem::replace(&mut self.samples, rest);
        self.energies.drain(..frames);
        self.start += samples.len() as u64;
        Piece { start_ms, samples }
    }

    fn start_ms(&self) -> u64 {
        self.start * 1000 / u64::from(self.rate)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    const SPEECH: f64 = 8000.0;

    /// A 440 Hz tone for each `(milliseconds, amplitude)`, one after another;
    /// amplitude 0 is silence.
    #[allow(
        clippy::cast_precision_loss,
        clippy::cast_possible_truncation,
        reason = "a few million samples, none louder than an i16"
    )]
    fn audio(rate: u32, parts: &[(u32, f64)]) -> Vec<i16> {
        let mut samples = Vec::new();
        for &(ms, amplitude) in parts {
            for _ in 0..u64::from(ms) * u64::from(rate) / 1000 {
                let t = samples.len() as f64 / f64::from(rate);
                let tone = amplitude * (std::f64::consts::TAU * 440.0 * t).sin();
                samples.push(tone as i16);
            }
        }
        samples
    }

    fn cut(rate: u32, samples: &[i16], chunk: usize) -> Vec<Piece> {
        let mut cutter = Cutter::new(rate);
        let mut pieces: Vec<Piece> = samples
            .chunks(chunk)
            .flat_map(|chunk| cutter.push(chunk))
            .collect();
        pieces.extend(cutter.finish());
        pieces
    }

    fn ms(rate: u32, piece: &Piece) -> u64 {
        piece.samples.len() as u64 * 1000 / u64::from(rate)
    }

    /// The `(start, length)` of each piece in milliseconds, at both rates,
    /// which must agree.
    fn spans(parts: &[(u32, f64)]) -> Vec<(u64, u64)> {
        let [low, high] = [8000, 16_000].map(|rate| {
            cut(rate, &audio(rate, parts), 160)
                .iter()
                .map(|piece| (piece.start_ms, ms(rate, piece)))
                .collect::<Vec<_>>()
        });
        assert_eq!(low, high);
        low
    }

    #[test]
    fn short_over_is_one_piece() {
        for rate in [8000, 16_000] {
            let samples = audio(rate, &[(24_000, SPEECH)]);
            let mut cutter = Cutter::new(rate);
            assert_eq!(cutter.push(&samples), []);
            let piece = cutter.finish().unwrap();
            assert_eq!(piece.start_ms, 0);
            assert_eq!(piece.samples, samples);
        }
    }

    #[test]
    fn nothing_in_nothing_out() {
        let mut cutter = Cutter::new(8000);
        assert_eq!(cutter.push(&[]), []);
        assert_eq!(cutter.finish(), None);
    }

    #[test]
    fn cuts_in_a_pause_after_25_s() {
        let parts = [(26_000, SPEECH), (400, 0.0), (3000, SPEECH)];
        // The middle of the pause's first 200 ms.
        assert_eq!(spans(&parts), [(0, 26_100), (26_100, 3300)]);
    }

    #[test]
    fn a_pause_must_end_after_25_s() {
        let ends_at_25 = [(24_800, SPEECH), (200, 0.0), (4000, SPEECH)];
        assert_eq!(spans(&ends_at_25), [(0, 29_000)]);
        let ends_after = [(24_820, SPEECH), (200, 0.0), (4000, SPEECH)];
        assert_eq!(spans(&ends_after), [(0, 24_920), (24_920, 4100)]);
    }

    #[test]
    fn nine_quiet_frames_are_not_a_pause() {
        let parts = [(26_000, SPEECH), (180, 0.0), (2000, SPEECH)];
        assert_eq!(spans(&parts), [(0, 28_180)]);
    }

    #[test]
    fn ignores_pauses_before_25_s() {
        let parts = [
            (5000, SPEECH),
            (400, 0.0),
            (4600, SPEECH),
            (400, 0.0),
            (9600, SPEECH),
            (400, 0.0),
            (8600, SPEECH),
        ];
        assert_eq!(spans(&parts), [(0, 29_000)]);
    }

    #[test]
    fn cuts_at_30_s_without_a_pause() {
        assert_eq!(
            spans(&[(70_000, SPEECH)]),
            [(0, 30_000), (30_000, 30_000), (60_000, 10_000)]
        );
    }

    #[test]
    fn noise_floor_is_still_a_pause() {
        let parts = [(26_000, SPEECH), (400, 100.0), (3000, SPEECH)];
        assert_eq!(spans(&parts), [(0, 26_100), (26_100, 3300)]);
    }

    #[test]
    fn a_pause_is_at_or_below_a_tenth_of_the_level() {
        // A tenth of SPEECH is 800.
        let under = [(26_000, SPEECH), (400, 780.0), (3000, SPEECH)];
        assert_eq!(spans(&under), [(0, 26_100), (26_100, 3300)]);
        let over = [(26_000, SPEECH), (400, 820.0), (3000, SPEECH)];
        assert_eq!(spans(&over), [(0, 29_400)]);
    }

    #[test]
    fn a_few_loud_frames_do_not_set_the_level() {
        // 8 % of the frames at the pause are very loud. Against them the 500
        // would be a pause; against the talk it is not.
        let parts = [
            (2100, 32_000.0),
            (23_900, 3000.0),
            (400, 500.0),
            (3000, 3000.0),
        ];
        assert_eq!(spans(&parts), [(0, 29_400)]);
    }

    #[test]
    fn the_loudest_12_percent_set_the_level() {
        // Most of the piece is quiet talk, but the level is the 90th
        // percentile, so it comes from the 12 % that is louder.
        let parts = [
            (3200, SPEECH),
            (22_800, 1000.0),
            (400, 500.0),
            (3000, 1000.0),
        ];
        assert_eq!(spans(&parts), [(0, 26_100), (26_100, 3300)]);
    }

    #[test]
    fn each_piece_has_its_own_level() {
        // Quiet talk after a loud first piece. Measured against that piece it
        // would all be pause.
        let parts = [
            (26_000, SPEECH),
            (400, 0.0),
            (26_000, 500.0),
            (400, 0.0),
            (1000, 500.0),
        ];
        assert_eq!(
            spans(&parts),
            [(0, 26_100), (26_100, 26_400), (52_500, 1300)]
        );
    }

    #[test]
    fn silence_never_panics() {
        assert_eq!(
            spans(&[(60_000, 0.0)]),
            [(0, 24_920), (24_920, 24_920), (49_840, 10_160)]
        );
    }

    #[test]
    fn chunk_size_does_not_matter() {
        for rate in [8000, 16_000] {
            let samples = audio(
                rate,
                &[
                    (27_000, SPEECH),
                    (300, 0.0),
                    (31_000, SPEECH),
                    (8000, 300.0),
                    (500, 0.0),
                    (3000, SPEECH),
                ],
            );
            let whole = cut(rate, &samples, samples.len());
            assert!(whole.len() > 2);
            assert_eq!(cut(rate, &samples, 1), whole);
            assert_eq!(cut(rate, &samples, 160), whole);
        }
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(32))]

        #[test]
        fn nothing_is_lost(
            parts in prop::collection::vec(
                (0..20_000_u32, prop_oneof![Just(0.0), Just(100.0), Just(SPEECH)]),
                0..10,
            ),
            chunks in prop::collection::vec(1..100_000_usize, 1..20),
        ) {
            for rate in [8000, 16_000] {
                let samples = audio(rate, &parts);
                let mut cutter = Cutter::new(rate);
                let mut pieces = Vec::new();
                let mut rest = &samples[..];
                for &chunk in chunks.iter().cycle() {
                    if rest.is_empty() {
                        break;
                    }
                    let (now, later) = rest.split_at(chunk.min(rest.len()));
                    pieces.extend(cutter.push(now));
                    rest = later;
                }
                pieces.extend(cutter.finish());

                let mut joined = Vec::new();
                for piece in &pieces {
                    prop_assert_eq!(piece.start_ms, joined.len() as u64 * 1000 / u64::from(rate));
                    prop_assert!(!piece.samples.is_empty());
                    prop_assert!(piece.samples.len() <= 30 * rate as usize);
                    joined.extend_from_slice(&piece.samples);
                }
                prop_assert_eq!(joined, samples);
            }
        }
    }
}
