// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

//! A VIS header reader with timing slack.
//!
//! Every SSTV picture starts with a header that names its mode: a 1900 Hz
//! leader for 300 ms, a 10 ms break at 1200 Hz, the leader again for
//! 300 ms, then a 30 ms start bit at 1200 Hz, eight 30 ms bits (1100 Hz is a
//! 1, 1300 Hz a 0; seven bits of mode code, least significant first, then a
//! parity bit) and a 30 ms stop bit at 1200 Hz.
//!
//! slowrx reads those bits on a fixed 30 ms grid. A linked station's audio
//! sometimes has a whole 20 ms frame inserted into it, and when that lands
//! in the bits the grid no longer fits, the check fails and slowrx starts
//! nothing. This reader looks at the header the other way round: it finds
//! where the bits start and stop, measures how long each run of 1s and 0s
//! lasts, and shares the eight bits out among the runs in proportion to
//! their lengths. A 20 ms insert makes one run two thirds of a bit too
//! long, which rounds away.
//!
//! It only reports; the decoder decides what to do with a header slowrx
//! missed.

use slowrx::SstvMode;

/// One analysis window, in seconds: a single tone's frequency can be told
/// to within a few hertz in this much audio.
const WINDOW_SECS: f64 = 0.010;
/// How far the window moves between estimates, in seconds.
const HOP_SECS: f64 = 0.0025;
/// The lowest and highest frequency looked for, and the spacing of the
/// frequencies tried; the peak is then interpolated between them.
const LOW_HZ: f64 = 900.0;
const STEP_HZ: f64 = 50.0;
const BINS: usize = 33; // 900 to 2500 Hz
/// A window holds a tone only when this share of its energy is at the
/// strongest frequency (1 for a pure tone).
const MIN_PURITY: f64 = 0.5;
/// A window quieter than this (RMS, in 16-bit units) holds no tone.
const MIN_RMS: f64 = 30.0;

const LEADER_HZ: f64 = 1900.0;
/// A leader may sit this far off 1900 Hz (a mistuned receiver); every
/// other tone is then read relative to the leader actually heard.
const LEADER_ACQUIRE_HZ: f64 = 150.0;
/// Once a leader is heard, its later windows stay this close to its mean.
const LEADER_HOLD_HZ: f64 = 50.0;
/// Each leader must last at least this long (nominally 300 ms each).
const MIN_LEADER_SECS: f64 = 0.18;
/// Both leaders and the break together (nominally 610 ms).
const MIN_PREAMBLE_SECS: f64 = 0.45;
const MAX_PREAMBLE_SECS: f64 = 0.90;
/// Off-leader windows in a row that a leader survives: the break, or a
/// little noise.
const MAX_LEADER_GAP: u32 = 12; // 30 ms
/// The start bit, data bits and stop bit sit this far below the leader.
const SYNC_OFFSET_HZ: f64 = -700.0; // 1200 Hz
const ONE_OFFSET_HZ: f64 = -800.0; // 1100 Hz
const ZERO_OFFSET_HZ: f64 = -600.0; // 1300 Hz
/// How far from those a window may read and still count.
const BIT_TOLERANCE_HZ: f64 = 75.0;
/// 1200 Hz windows in a row that make the stop bit. A window across the
/// edge between a 1 and a 0 reads in between, near 1200 Hz, but never for
/// more than about 5 ms of windows.
const STOP_WINDOWS: u32 = 6; // 15 ms
/// 1200 Hz windows in a row that make the start bit.
const START_WINDOWS: u32 = 4; // 10 ms
/// The eight data bits, from the end of the start bit to the start of the
/// stop bit: nominally 240 ms, accepted from this...
const MIN_BITS_SECS: f64 = 0.200;
/// ...to this.
const MAX_BITS_SECS: f64 = 0.320;
/// A bit's nominal length.
const BIT_SECS: f64 = 0.030;
/// Unreadable windows allowed among the data bits, as a share.
const MAX_UNREADABLE: f64 = 0.25;

/// A header the reader heard.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct Header {
    pub mode: SstvMode,
    /// Input sample at which the first leader began.
    pub from: u64,
    /// Input sample at which the start bit began.
    pub start_bit: u64,
    /// Input sample at which the stop bit ended (where the picture begins).
    pub stop_end: u64,
    /// The eight bits as read, parity last.
    pub bits: [bool; 8],
    /// How far the leader was from 1900 Hz (a mistuned receiver).
    pub shift_hz: f64,
}

impl Header {
    /// The start bit, the eight bits and the stop bit again, each its
    /// proper 30 ms long, at the frequencies this header was heard on and
    /// a peak level of `amplitude`: the header as it was sent, before the
    /// link stretched it.
    #[allow(
        clippy::cast_possible_truncation,
        clippy::cast_sign_loss,
        clippy::cast_precision_loss
    )]
    pub(crate) fn tones(&self, rate: u32, amplitude: f64) -> Vec<i16> {
        let mut hz = vec![LEADER_HZ + SYNC_OFFSET_HZ];
        hz.extend(
            self.bits
                .iter()
                .map(|&one| LEADER_HZ + if one { ONE_OFFSET_HZ } else { ZERO_OFFSET_HZ }),
        );
        hz.push(LEADER_HZ + SYNC_OFFSET_HZ);
        let per_bit = BIT_SECS * f64::from(rate);
        let mut out = Vec::new();
        let mut phase = 0.0_f64;
        for (i, f) in hz.into_iter().enumerate() {
            let end = ((i + 1) as f64 * per_bit).round() as usize;
            let step = 2.0 * std::f64::consts::PI * (f + self.shift_hz) / f64::from(rate);
            while out.len() < end {
                phase += step;
                out.push((phase.sin() * amplitude).round().clamp(-32768.0, 32767.0) as i16);
            }
        }
        out
    }
}

/// Where the reader is in a header.
#[derive(Debug)]
enum State {
    /// Looking for, or following, a leader.
    Leader(Option<Leader>),
    /// In the start bit, which began at input sample `begun`: `sync`
    /// windows of 1200 Hz so far.
    Start {
        leader: Leader,
        begun: u64,
        sync: u32,
    },
    /// In the data bits, which began at input sample `from`.
    Bits {
        leader: Leader,
        begun: u64,
        from: u64,
        /// Each window: its centre and its frequency relative to the
        /// leader (`None` when no tone was found).
        windows: Vec<(u64, Option<f64>)>,
        /// 1200 Hz windows in a row at the end of `windows`.
        sync_run: u32,
    },
}

/// A run of leader-tone windows.
#[derive(Clone, Copy, Debug)]
struct Leader {
    /// Centre of the first window.
    from: u64,
    /// Centre of the latest window on the leader.
    last: u64,
    hits: u32,
    sum_hz: f64,
    /// Off-leader windows in a row since `last`.
    gap: u32,
    /// Centre of the first window after the break, once one was heard.
    after_break: Option<u64>,
}

impl Leader {
    fn new(at: u64, hz: f64) -> Self {
        Self {
            from: at,
            last: at,
            hits: 1,
            sum_hz: hz,
            gap: 0,
            after_break: None,
        }
    }

    fn mean_hz(&self) -> f64 {
        self.sum_hz / f64::from(self.hits)
    }
}

/// Reads VIS headers from input audio, sample by sample.
pub(crate) struct VisReader {
    rate: u32,
    window: usize,
    hop: usize,
    /// Per frequency tried, the window-weighted cosine and sine.
    table: Vec<(Vec<f32>, Vec<f32>)>,
    /// Audio not yet passed by the window, starting at input sample
    /// `origin`.
    buf: Vec<f32>,
    origin: u64,
    state: State,
}

impl std::fmt::Debug for VisReader {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("VisReader")
            .field("rate", &self.rate)
            .field("state", &self.state)
            .finish_non_exhaustive()
    }
}

impl VisReader {
    #[allow(
        clippy::cast_possible_truncation,
        clippy::cast_sign_loss,
        clippy::cast_precision_loss
    )]
    pub(crate) fn new(rate: u32) -> Self {
        let window = ((WINDOW_SECS * f64::from(rate)).round() as usize).max(4);
        let hop = ((HOP_SECS * f64::from(rate)).round() as usize).max(1);
        let hann: Vec<f64> = (0..window)
            .map(|n| {
                0.5 - 0.5 * (2.0 * std::f64::consts::PI * n as f64 / (window - 1) as f64).cos()
            })
            .collect();
        let table = (0..BINS)
            .map(|k| {
                let w =
                    2.0 * std::f64::consts::PI * (LOW_HZ + STEP_HZ * k as f64) / f64::from(rate);
                let c = (0..window)
                    .map(|n| (hann[n] * (w * n as f64).cos()) as f32)
                    .collect();
                let s = (0..window)
                    .map(|n| (hann[n] * (w * n as f64).sin()) as f32)
                    .collect();
                (c, s)
            })
            .collect();
        Self {
            rate,
            window,
            hop,
            table,
            buf: Vec::new(),
            origin: 0,
            state: State::Leader(None),
        }
    }

    /// Read `samples`, which follow every sample read before. Returns the
    /// last complete header among them, if any.
    pub(crate) fn push(&mut self, samples: &[i16]) -> Option<Header> {
        self.buf.extend(samples.iter().map(|&s| f32::from(s)));
        let mut found = None;
        let mut at = 0;
        while at + self.window <= self.buf.len() {
            let hz = self.tone(&self.buf[at..at + self.window]);
            let centre = self.origin + (at + self.window / 2) as u64;
            if let Some(h) = self.step(centre, hz) {
                found = Some(h);
            }
            at += self.hop;
        }
        self.buf.drain(..at);
        self.origin += at as u64;
        found
    }

    /// The single tone in `window`, in hertz, or `None` when it holds no
    /// clear tone between 900 and 2500 Hz.
    #[allow(clippy::cast_precision_loss)]
    fn tone(&self, window: &[f32]) -> Option<f64> {
        let energy: f64 = window.iter().map(|&x| f64::from(x) * f64::from(x)).sum();
        let len = window.len() as f64;
        if energy / len < MIN_RMS * MIN_RMS {
            return None;
        }
        let power: Vec<f64> = self
            .table
            .iter()
            .map(|(cos, sin)| {
                let (mut re, mut im) = (0.0_f32, 0.0_f32);
                for ((&x, &c), &s) in window.iter().zip(cos).zip(sin) {
                    re += x * c;
                    im += x * s;
                }
                f64::from(re).powi(2) + f64::from(im).powi(2)
            })
            .collect();
        let (best, &peak) = power.iter().enumerate().max_by(|a, b| a.1.total_cmp(b.1))?;
        // A pure tone through the Hann window puts 1/8 of N × energy at
        // its peak.
        if 8.0 * peak / (len * energy) < MIN_PURITY || best == 0 || best == BINS - 1 {
            return None;
        }
        // The peak of a Hann-windowed tone is close to a parabola in log
        // power, so three points place it between the frequencies tried.
        let (below, top, above) = (power[best - 1].ln(), peak.ln(), power[best + 1].ln());
        let bend = below - 2.0 * top + above;
        let shift = if bend < 0.0 {
            (0.5 * (below - above) / bend).clamp(-0.5, 0.5)
        } else {
            0.0
        };
        Some(LOW_HZ + STEP_HZ * (best as f64 + shift))
    }

    /// Where the start bit began, given the centre `at` of the first window
    /// to read it. Coming from the leader, 700 Hz away, a window reads
    /// 1200 Hz only once about three quarters of it holds the new tone,
    /// a quarter of a window after the edge. (Coming from a 1 or a 0, only
    /// 100 Hz away, the stop bit reads as soon as it holds half the window,
    /// so the first window to read it is centred on its edge.)
    fn start_edge(&self, at: u64) -> u64 {
        at.saturating_sub(self.window as u64 / 4)
    }

    fn secs(&self, samples: u64) -> f64 {
        #[allow(clippy::cast_precision_loss)]
        let s = samples as f64;
        s / f64::from(self.rate)
    }

    /// Take one window's tone, centred on input sample `at`.
    fn step(&mut self, at: u64, hz: Option<f64>) -> Option<Header> {
        let state = std::mem::replace(&mut self.state, State::Leader(None));
        let (next, found) = match state {
            State::Leader(run) => (self.on_leader(run, at, hz), None),
            State::Start {
                leader,
                begun,
                sync,
            } => {
                let rel = hz.map(|f| f - leader.mean_hz());
                if near(rel, SYNC_OFFSET_HZ) {
                    (
                        State::Start {
                            leader,
                            begun,
                            sync: sync + 1,
                        },
                        None,
                    )
                } else if sync >= START_WINDOWS
                    && (near(rel, ONE_OFFSET_HZ) || near(rel, ZERO_OFFSET_HZ))
                {
                    (
                        State::Bits {
                            leader,
                            begun,
                            from: at,
                            windows: vec![(at, rel)],
                            sync_run: 0,
                        },
                        None,
                    )
                } else {
                    (self.on_leader(None, at, hz), None)
                }
            }
            State::Bits {
                leader,
                begun,
                from,
                mut windows,
                mut sync_run,
            } => {
                let rel = hz.map(|f| f - leader.mean_hz());
                windows.push((at, rel));
                sync_run = if near(rel, SYNC_OFFSET_HZ) {
                    sync_run + 1
                } else {
                    0
                };
                if sync_run >= STOP_WINDOWS {
                    let data = &windows[..windows.len() - sync_run as usize];
                    let stop_from = windows[windows.len() - sync_run as usize].0;
                    let found = self.read_bits(leader, begun, from, stop_from, data);
                    (State::Leader(None), found)
                } else if self.secs(at - from) > MAX_BITS_SECS + 0.1 {
                    (self.on_leader(None, at, hz), None)
                } else {
                    (
                        State::Bits {
                            leader,
                            begun,
                            from,
                            windows,
                            sync_run,
                        },
                        None,
                    )
                }
            }
        };
        self.state = next;
        found
    }

    /// Follow the leader (or look for one) with one more window.
    fn on_leader(&self, run: Option<Leader>, at: u64, hz: Option<f64>) -> State {
        let acquire = |hz: Option<f64>| {
            State::Leader(
                hz.filter(|f| (f - LEADER_HZ).abs() < LEADER_ACQUIRE_HZ)
                    .map(|f| Leader::new(at, f)),
            )
        };
        let Some(mut run) = run else {
            return acquire(hz);
        };
        let mean = run.mean_hz();
        if let Some(f) = hz.filter(|f| (f - mean).abs() < LEADER_HOLD_HZ) {
            // Back on the leader after a short gap: that gap was the break,
            // if enough leader came before it.
            if run.gap > 0
                && run.after_break.is_none()
                && self.secs(run.last - run.from) >= MIN_LEADER_SECS
            {
                run.after_break = Some(at);
            }
            run.hits += 1;
            run.sum_hz += f;
            run.last = at;
            run.gap = 0;
            return State::Leader(Some(run));
        }
        let rel = hz.map(|f| f - mean);
        if near(rel, SYNC_OFFSET_HZ)
            && let Some(after) = run.after_break
            && self.secs(run.last - after) >= MIN_LEADER_SECS
            && (MIN_PREAMBLE_SECS..=MAX_PREAMBLE_SECS).contains(&self.secs(run.last - run.from))
            && run.gap <= MAX_LEADER_GAP
        {
            // 1200 Hz after both leaders: the start bit. (The break is
            // 1200 Hz too, but comes after only one leader.)
            return State::Start {
                leader: run,
                begun: self.start_edge(at),
                sync: 1,
            };
        }
        run.gap += 1;
        if run.gap > MAX_LEADER_GAP {
            return acquire(hz);
        }
        State::Leader(Some(run))
    }

    /// Turn the data windows between the start and stop bits into a mode.
    fn read_bits(
        &self,
        leader: Leader,
        begun: u64,
        from: u64,
        stop_from: u64,
        windows: &[(u64, Option<f64>)],
    ) -> Option<Header> {
        let span = self.secs(stop_from.saturating_sub(from));
        if !(MIN_BITS_SECS..=MAX_BITS_SECS).contains(&span) || windows.is_empty() {
            return None;
        }
        let unreadable = windows
            .iter()
            .filter(|(_, rel)| {
                ![ONE_OFFSET_HZ, SYNC_OFFSET_HZ, ZERO_OFFSET_HZ]
                    .into_iter()
                    .any(|offset| near(*rel, offset))
            })
            .count();
        #[allow(clippy::cast_precision_loss)]
        if unreadable as f64 > MAX_UNREADABLE * windows.len() as f64 {
            return None;
        }
        // Each window as a bit: below 1200 Hz is a 1. A window with no
        // tone takes the bit before it.
        let mut runs: Vec<(bool, u32)> = Vec::new();
        for (_, rel) in windows {
            let bit = match rel {
                Some(r) => *r < SYNC_OFFSET_HZ,
                None => match runs.last() {
                    Some(&(b, _)) => b,
                    None => continue,
                },
            };
            match runs.last_mut() {
                Some((b, n)) if *b == bit => *n += 1,
                _ => runs.push((bit, 1)),
            }
        }
        let bits = share_bits(&runs)?;
        let mut code = 0_u8;
        for (i, &bit) in bits[..7].iter().enumerate() {
            code |= u8::from(bit) << i;
        }
        let ones = bits[..7].iter().filter(|&&b| b).count();
        let mut parity = ones % 2 == 1;
        let spec = slowrx::lookup_vis(code)?;
        // Robot 12 B/W sends its parity bit inverted.
        if spec.mode == SstvMode::Robot12Bw {
            parity = !parity;
        }
        if parity != bits[7] {
            return None;
        }
        #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
        let bit = (BIT_SECS * f64::from(self.rate)).round() as u64;
        Some(Header {
            mode: spec.mode,
            from: leader.from,
            start_bit: begun,
            stop_end: stop_from + bit,
            bits,
            shift_hz: leader.mean_hz() - LEADER_HZ,
        })
    }
}

/// `rel` (a frequency relative to the leader) is closer to `offset` than
/// to either of the other two header tones below the leader, and within
/// the tolerance of it.
fn near(rel: Option<f64>, offset: f64) -> bool {
    let Some(r) = rel else {
        return false;
    };
    let closest = [ONE_OFFSET_HZ, SYNC_OFFSET_HZ, ZERO_OFFSET_HZ]
        .into_iter()
        .min_by(|a, b| (r - a).abs().total_cmp(&(r - b).abs()));
    closest == Some(offset) && (r - offset).abs() <= BIT_TOLERANCE_HZ
}

/// Share exactly eight bits among `runs` (each a bit value and its length
/// in windows) in proportion to their lengths, each run getting at least
/// one: largest remainder first. `None` when there are more than eight
/// runs.
#[allow(
    clippy::cast_precision_loss,
    clippy::cast_possible_truncation,
    clippy::cast_sign_loss
)]
fn share_bits(runs: &[(bool, u32)]) -> Option<[bool; 8]> {
    if runs.is_empty() || runs.len() > 8 {
        return None;
    }
    let total: u32 = runs.iter().map(|r| r.1).sum();
    let quota: Vec<f64> = runs
        .iter()
        .map(|r| 8.0 * f64::from(r.1) / f64::from(total))
        .collect();
    let mut given: Vec<usize> = quota.iter().map(|q| (q.floor() as usize).max(1)).collect();
    while given.iter().sum::<usize>() < 8 {
        let k = (0..runs.len()).max_by(|&a, &b| {
            (quota[a] - given[a] as f64).total_cmp(&(quota[b] - given[b] as f64))
        })?;
        given[k] += 1;
    }
    while given.iter().sum::<usize>() > 8 {
        let k = (0..runs.len()).filter(|&k| given[k] > 1).min_by(|&a, &b| {
            (quota[a] - given[a] as f64).total_cmp(&(quota[b] - given[b] as f64))
        })?;
        given[k] -= 1;
    }
    let mut bits = [false; 8];
    let mut at = 0;
    for (run, n) in runs.iter().zip(given) {
        bits[at..at + n].fill(run.0);
        at += n;
    }
    Some(bits)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_inserted_frame_rounds_away() {
        // Robot 36 (0 0 0 1 0 0 0 | 1) with 20 ms more of the first zeros,
        // in 2.5 ms windows.
        let runs = [(false, 44), (true, 12), (false, 36), (true, 12)];
        assert_eq!(
            share_bits(&runs),
            Some([false, false, false, true, false, false, false, true])
        );
        // The lone 1 stretched instead.
        let runs = [(false, 36), (true, 20), (false, 36), (true, 12)];
        assert_eq!(
            share_bits(&runs),
            Some([false, false, false, true, false, false, false, true])
        );
    }

    /// A VIS header for `code` at `rate`, every tone `shift` Hz off, with
    /// `extra` seconds more of the data bit `stretch` (0 to 7), and its
    /// stop bit's end in samples.
    #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
    fn header(code: u8, rate: u32, shift: f64, stretch: usize, extra: f64) -> (Vec<i16>, u64) {
        let ones = (code & 0x7f).count_ones();
        let mut tones = vec![(0.0, 0.2), (1900.0, 0.3), (1200.0, 0.01), (1900.0, 0.3)];
        tones.push((1200.0, 0.03));
        for i in 0..8 {
            let bit = if i < 7 {
                code >> i & 1 == 1
            } else {
                ones % 2 == 1
            };
            let secs = if i == stretch { 0.03 + extra } else { 0.03 };
            tones.push((if bit { 1100.0 } else { 1300.0 }, secs));
        }
        tones.push((1200.0, 0.03));
        let mut out = Vec::new();
        let mut phase = 0.0_f64;
        let mut t = 0.0;
        let mut stop_end = 0;
        for (hz, secs) in tones {
            t += secs;
            let end = (t * f64::from(rate)).round() as usize;
            while out.len() < end {
                if hz > 0.0 {
                    phase += 2.0 * std::f64::consts::PI * (hz + shift) / f64::from(rate);
                    out.push((phase.sin() * 12_000.0) as i16);
                } else {
                    out.push(0);
                }
            }
            stop_end = out.len() as u64;
        }
        out.extend(std::iter::repeat_n(0, rate as usize / 5));
        (out, stop_end)
    }

    fn read(rate: u32, audio: &[i16]) -> Option<Header> {
        let mut reader = VisReader::new(rate);
        let mut found = None;
        for piece in audio.chunks(rate as usize / 50) {
            found = reader.push(piece).or(found);
        }
        found
    }

    #[test]
    #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
    fn reads_clean_stretched_and_mistuned_headers_at_every_rate() {
        for rate in [8_000, 11_025, 16_000, 48_000] {
            for (shift, stretch, extra) in [(0.0, 0, 0.0), (60.0, 0, 0.02), (-80.0, 3, 0.02)] {
                let (audio, stop_end) = header(8, rate, shift, stretch, extra);
                let h = read(rate, &audio).unwrap_or_else(|| {
                    panic!("{rate} Hz, shift {shift}, bit {stretch} +{extra}: no header")
                });
                assert_eq!(h.mode, SstvMode::Robot36);
                let off = h.stop_end.abs_diff(stop_end);
                assert!(
                    off <= u64::from(rate / 400),
                    "{rate} Hz: stop end {off} off"
                );
                assert!(h.from < u64::from(rate / 4), "{rate} Hz: from {}", h.from);
                let start_bit = stop_end - ((0.30 + extra) * f64::from(rate)).round() as u64;
                let off = h.start_bit.abs_diff(start_bit);
                assert!(
                    off <= u64::from(rate / 400),
                    "{rate} Hz: start bit {off} off"
                );
                assert!(
                    (h.shift_hz - shift).abs() < 10.0,
                    "{rate} Hz: shift {}",
                    h.shift_hz
                );
                assert_eq!(
                    h.tones(rate, 10_000.0).len(),
                    (0.30 * f64::from(rate)).round() as usize
                );
            }
        }
    }

    #[test]
    fn robot12_bw_parity_is_inverted() {
        // Robot 12 B/W is code 6; sent with ordinary parity it is refused.
        let (audio, _) = header(6, 8_000, 0.0, 0, 0.0);
        assert_eq!(read(8_000, &audio), None);
    }

    #[test]
    fn unknown_codes_and_bits_too_long_are_refused() {
        // Code 1 is no mode.
        let (audio, _) = header(1, 8_000, 0.0, 0, 0.0);
        assert_eq!(read(8_000, &audio), None);
        // Bits 120 ms too long.
        let (audio, _) = header(8, 8_000, 0.0, 0, 0.12);
        assert_eq!(read(8_000, &audio), None);
    }

    #[test]
    fn too_many_runs_are_refused() {
        let runs: Vec<(bool, u32)> = (0..9).map(|i| (i % 2 == 0, 3)).collect();
        assert_eq!(share_bits(&runs), None);
    }
}
