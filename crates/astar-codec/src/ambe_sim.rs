// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Simulated AMBE chips for the hardware-free tests: an AMBE-3000
//! ([`SimTransport`]) and an AMBE-3003 ([`Sim3003`], three of them behind
//! the channel fields and the parity gate).
//!
//! Ported from unamblify 50290f4 (`crates/unamblify-data/src/sim.rs` and the
//! `Sim3003` in `ambe3003.rs`, both AGPL-3.0-only, Rob Ludwick), trimmed to
//! what astar's tests drive: the fault knobs and the reply-bias reordering
//! are gone, and the encoder's hash is std's rather than SHA-256. What stays
//! is what the tests here lean on:
//!
//! - the control protocol (reset → Ready, PRODID, VERSTRING, RATEP → status);
//! - `speech_in` answered with a channel frame whose bit count follows the
//!   RATEP, and a frame it has seen decoding back to the PCM that made it;
//! - per-kind in-flight accounting with recorded peaks, and on the 3003 the
//!   same accounting across the whole chip, which is what the pacing tests
//!   read.
//!
//! Test-only: nothing here is compiled into a build.

use std::collections::{HashMap, VecDeque};
use std::hash::{DefaultHasher, Hash, Hasher};
use std::io;
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use ambe_thumbdv::{Deframer, FRAME_SAMPLES, RawPacket, Transport};

use crate::ambe3003::{CHANNELS, dvsi_packet, has_parity, parity_packet};

const PKT_RESET: u8 = 0x33;
const PKT_READY: u8 = 0x39;
const PKT_PRODID: u8 = 0x30;
const PKT_VERSTRING: u8 = 0x31;
const PKT_PARITYMODE: u8 = 0x3F;
const PKT_INIT: u8 = 0x0B;
const CH0: u8 = 0x40;

/// Which direction a reply belongs to.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Side {
    Control,
    Encode,
    Decode,
}

/// A simulated AMBE-3000.
pub struct SimTransport {
    deframer: Deframer,
    inbox: VecDeque<u8>,
    /// Bytes of each reply in `inbox` still to be delivered, so a side's
    /// debt clears exactly when its reply's last byte leaves.
    pending: VecDeque<(Side, usize)>,
    enc_in_flight: usize,
    dec_in_flight: usize,
    rate_bits: u8,
    codebook: HashMap<Vec<u8>, [i16; FRAME_SAMPLES]>,
    /// PRODID reply.
    pub prodid: String,
    /// VERSTRING reply.
    pub version: String,
    /// Resets seen.
    pub resets: u64,
    /// Most encode requests outstanding at once.
    pub peak_encodes_in_flight: usize,
    /// Most decode requests outstanding at once.
    pub peak_decodes_in_flight: usize,
}

impl Default for SimTransport {
    fn default() -> Self {
        Self::new()
    }
}

impl SimTransport {
    /// A fresh `AMBE3000F`.
    #[must_use]
    pub fn new() -> Self {
        Self {
            deframer: Deframer::new(),
            inbox: VecDeque::new(),
            pending: VecDeque::new(),
            enc_in_flight: 0,
            dec_in_flight: 0,
            rate_bits: 72,
            codebook: HashMap::new(),
            prodid: "AMBE3000F".to_owned(),
            version: "V120.E100.XXXX.C106.G514.R009.B0010411.C0020208".to_owned(),
            resets: 0,
            peak_encodes_in_flight: 0,
            peak_decodes_in_flight: 0,
        }
    }

    fn reply(&mut self, side: Side, bytes: &[u8]) {
        self.pending.push_back((side, bytes.len()));
        self.inbox.extend(bytes);
    }

    fn deliver(&mut self, mut n: usize) {
        while n > 0 {
            let Some((side, left)) = self.pending.front_mut() else {
                return;
            };
            let side = *side;
            if *left > n {
                *left -= n;
                return;
            }
            n -= *left;
            self.pending.pop_front();
            match side {
                Side::Encode => self.enc_in_flight = self.enc_in_flight.saturating_sub(1),
                Side::Decode => self.dec_in_flight = self.dec_in_flight.saturating_sub(1),
                Side::Control => {}
            }
        }
    }

    fn status(&mut self, field: u8) {
        self.reply(Side::Control, &dvsi_packet(0, &[field, 0x00]));
    }

    fn handle(&mut self, pkt: &RawPacket) {
        match pkt.ptype {
            0 => self.handle_control(&pkt.payload),
            1 => self.handle_channel(&pkt.payload),
            2 => self.handle_speech(&pkt.payload),
            _ => {}
        }
    }

    fn handle_control(&mut self, payload: &[u8]) {
        let Some(&field) = payload.first() else {
            return;
        };
        match field {
            PKT_RESET => {
                self.resets += 1;
                self.deframer = Deframer::new();
                self.inbox.clear();
                self.pending.clear();
                self.enc_in_flight = 0;
                self.dec_in_flight = 0;
                self.reply(Side::Control, &dvsi_packet(0, &[PKT_READY]));
            }
            PKT_PRODID => {
                let mut f = vec![PKT_PRODID];
                f.extend_from_slice(self.prodid.as_bytes());
                f.push(0);
                self.reply(Side::Control, &dvsi_packet(0, &f));
            }
            PKT_VERSTRING => {
                let mut f = vec![PKT_VERSTRING];
                f.extend_from_slice(self.version.as_bytes());
                f.push(0);
                self.reply(Side::Control, &dvsi_packet(0, &f));
            }
            0x0A => {
                // RATEP: the DN word (no FEC, `70 31` checksum) is 49 bits;
                // the D-Star and DMR words are 72.
                self.rate_bits = if payload.len() >= 13 && payload[5] == 0x00 && payload[11] == 0x70
                {
                    49
                } else {
                    72
                };
                self.status(0x0A);
            }
            _ => self.status(field),
        }
    }

    fn encode_frame(&self, pcm: &[i16; FRAME_SAMPLES]) -> Vec<u8> {
        let n = usize::from(self.rate_bits).div_ceil(8);
        let mut frame = Vec::with_capacity(16);
        for salt in 0u8..2 {
            let mut h = DefaultHasher::new();
            (salt, self.rate_bits, pcm.as_slice()).hash(&mut h);
            frame.extend_from_slice(&h.finish().to_le_bytes());
        }
        frame.truncate(n);
        // MSB-first, as the chip packs them: a 49-bit frame uses only the top
        // bit of its seventh byte.
        let used = self.rate_bits % 8;
        if used != 0 {
            frame[n - 1] &= !(0xFFu8 >> used);
        }
        frame
    }

    fn handle_speech(&mut self, payload: &[u8]) {
        if payload.len() < 2 + FRAME_SAMPLES * 2 || payload[0] != 0x00 || payload[1] != 0xA0 {
            return;
        }
        self.enc_in_flight += 1;
        self.peak_encodes_in_flight = self.peak_encodes_in_flight.max(self.enc_in_flight);
        let mut pcm = [0i16; FRAME_SAMPLES];
        for (i, s) in pcm.iter_mut().enumerate() {
            *s = i16::from_be_bytes([payload[2 + 2 * i], payload[3 + 2 * i]]);
        }
        let frame = self.encode_frame(&pcm);
        self.codebook.insert(frame.clone(), pcm);
        let mut f = vec![0x01, self.rate_bits];
        f.extend_from_slice(&frame);
        self.reply(Side::Encode, &dvsi_packet(1, &f));
    }

    fn handle_channel(&mut self, payload: &[u8]) {
        if payload.len() < 2 || payload[0] != 0x01 {
            return;
        }
        self.dec_in_flight += 1;
        self.peak_decodes_in_flight = self.peak_decodes_in_flight.max(self.dec_in_flight);
        let bytes = usize::from(payload[1]).div_ceil(8);
        let frame = payload.get(2..2 + bytes).unwrap_or(&[]).to_vec();
        let pcm = self
            .codebook
            .get(&frame)
            .copied()
            .unwrap_or([0i16; FRAME_SAMPLES]);
        let mut f = vec![0x00, 0xA0];
        for s in pcm {
            f.extend_from_slice(&s.to_be_bytes());
        }
        self.reply(Side::Decode, &dvsi_packet(2, &f));
    }
}

impl Transport for SimTransport {
    fn send(&mut self, bytes: &[u8]) -> io::Result<()> {
        self.deframer.push(bytes);
        while let Some(pkt) = self.deframer.next_packet() {
            self.handle(&pkt);
        }
        Ok(())
    }

    fn recv_some(&mut self, buf: &mut [u8], timeout: Duration) -> io::Result<usize> {
        if self.inbox.is_empty() {
            std::thread::sleep(timeout.min(Duration::from_millis(1)));
            return Ok(0);
        }
        let n = buf.len().min(self.inbox.len());
        for b in &mut buf[..n] {
            *b = self.inbox.pop_front().unwrap_or(0);
        }
        self.deliver(n);
        Ok(n)
    }
}

/// What a [`Sim3003`] counted, shared so a test can read it after the sim
/// has been handed to a chip.
#[derive(Debug, Default, Clone)]
pub struct Sim3003Stats {
    /// Encode requests outstanding across all three channels right now.
    pub encodes_in_flight: usize,
    /// Decode requests outstanding across all three channels right now.
    pub decodes_in_flight: usize,
    /// Most encodes the whole chip ever held at once.
    pub peak_encodes_in_flight: usize,
    /// Most decodes the whole chip ever held at once.
    pub peak_decodes_in_flight: usize,
    /// Per channel: the most encodes and decodes it ever held at once.
    pub peak_per_channel: [(usize, usize); CHANNELS as usize],
    /// Per channel, now.
    in_flight_per_channel: [(usize, usize); CHANNELS as usize],
    /// Packets dropped for want of a parity field while parity was on.
    pub dropped_without_parity: usize,
    /// Whole-chip resets (a reset with no channel field).
    pub chip_resets: usize,
    /// Every packet that reached the chip, as `(ptype, first payload byte)`.
    pub seen: Vec<(u8, u8)>,
}

/// A simulated AMBE-3003: three [`SimTransport`]s behind the channel fields,
/// with the real chip's replies (`4n 00` on control, `4n` on data) and its
/// parity gate. A reset with no channel resets all three and turns parity
/// back on; `PKT_INIT` on a channel resets that channel's sim.
pub struct Sim3003 {
    sims: Vec<SimTransport>,
    deframers: Vec<Deframer>,
    inbound: Deframer,
    out: VecDeque<u8>,
    /// `(channel, side, bytes still to leave)` for each voice reply in `out`.
    pending: VecDeque<(usize, Side, usize)>,
    /// What a chip-wide PRODID reads back.
    pub prodid: String,
    /// On at power-up and after a reset.
    parity: bool,
    stats: Arc<Mutex<Sim3003Stats>>,
}

impl Default for Sim3003 {
    fn default() -> Self {
        Self::new()
    }
}

impl Sim3003 {
    /// Three fresh channels, PRODID `AMBE3003F`, parity on.
    #[must_use]
    pub fn new() -> Self {
        Self {
            sims: (0..CHANNELS).map(|_| SimTransport::new()).collect(),
            deframers: (0..CHANNELS).map(|_| Deframer::new()).collect(),
            inbound: Deframer::new(),
            out: VecDeque::new(),
            pending: VecDeque::new(),
            prodid: "AMBE3003F".to_owned(),
            parity: true,
            stats: Arc::default(),
        }
    }

    /// A handle on what this sim counts.
    #[must_use]
    pub fn stats(&self) -> Arc<Mutex<Sim3003Stats>> {
        Arc::clone(&self.stats)
    }

    fn with_stats<R>(&self, f: impl FnOnce(&mut Sim3003Stats) -> R) -> R {
        f(&mut self.stats.lock().unwrap_or_else(PoisonError::into_inner))
    }

    fn took(&self, ch: usize, side: Side) {
        self.with_stats(|s| {
            match side {
                Side::Encode => {
                    s.encodes_in_flight += 1;
                    s.in_flight_per_channel[ch].0 += 1;
                }
                Side::Decode => {
                    s.decodes_in_flight += 1;
                    s.in_flight_per_channel[ch].1 += 1;
                }
                Side::Control => {}
            }
            s.peak_encodes_in_flight = s.peak_encodes_in_flight.max(s.encodes_in_flight);
            s.peak_decodes_in_flight = s.peak_decodes_in_flight.max(s.decodes_in_flight);
            let (e, d) = s.in_flight_per_channel[ch];
            let peak = &mut s.peak_per_channel[ch];
            *peak = (peak.0.max(e), peak.1.max(d));
        });
    }

    fn deliver(&mut self, mut n: usize) {
        while n > 0 {
            let Some((ch, side, left)) = self.pending.front_mut() else {
                return;
            };
            let (ch, side) = (*ch, *side);
            if *left > n {
                *left -= n;
                return;
            }
            n -= *left;
            self.pending.pop_front();
            self.with_stats(|s| match side {
                Side::Encode => {
                    s.encodes_in_flight = s.encodes_in_flight.saturating_sub(1);
                    s.in_flight_per_channel[ch].0 = s.in_flight_per_channel[ch].0.saturating_sub(1);
                }
                Side::Decode => {
                    s.decodes_in_flight = s.decodes_in_flight.saturating_sub(1);
                    s.in_flight_per_channel[ch].1 = s.in_flight_per_channel[ch].1.saturating_sub(1);
                }
                Side::Control => {}
            });
        }
    }

    fn drain_sim(&mut self, ch: usize) -> io::Result<()> {
        let mut sink = [0u8; 512];
        while self.sims[ch].recv_some(&mut sink, Duration::ZERO)? > 0 {}
        Ok(())
    }

    /// Move every reply the channel sims have ready to the output, each with
    /// its channel field.
    fn collect(&mut self) -> io::Result<()> {
        let mut buf = [0u8; 2048];
        for ch in 0..self.sims.len() {
            loop {
                let n = self.sims[ch].recv_some(&mut buf, Duration::ZERO)?;
                if n == 0 {
                    break;
                }
                self.deframers[ch].push(&buf[..n]);
            }
            while let Some(pkt) = self.deframers[ch].next_packet() {
                let tag = CH0 + u8::try_from(ch).unwrap_or(0);
                let mut fields = vec![tag];
                if pkt.ptype == 0 {
                    fields.push(0);
                }
                fields.extend_from_slice(&pkt.payload);
                let bytes = dvsi_packet(pkt.ptype, &fields);
                let side = match pkt.ptype {
                    1 => Side::Encode,
                    2 => Side::Decode,
                    _ => Side::Control,
                };
                self.pending.push_back((ch, side, bytes.len()));
                self.out.extend(bytes);
            }
        }
        Ok(())
    }

    fn push_control_reply(&mut self, bytes: &[u8]) {
        self.pending.push_back((0, Side::Control, bytes.len()));
        self.out.extend(bytes);
    }
}

impl Transport for Sim3003 {
    fn send(&mut self, bytes: &[u8]) -> io::Result<()> {
        self.inbound.push(bytes);
        while let Some(pkt) = self.inbound.next_packet() {
            let first = pkt.payload.first().copied().unwrap_or(0);
            self.with_stats(|s| s.seen.push((pkt.ptype, first)));
            if self.parity && !has_parity(&pkt) {
                self.with_stats(|s| s.dropped_without_parity += 1);
                continue;
            }
            if (CH0..CH0 + CHANNELS).contains(&first) {
                let ch = usize::from(first - CH0);
                let inner = dvsi_packet(pkt.ptype, &pkt.payload[1..]);
                if pkt.ptype == 0 && pkt.payload.get(1) == Some(&PKT_INIT) {
                    // PKT_INIT: the channel starts over, like a reset of it.
                    self.sims[ch].send(&dvsi_packet(0, &[PKT_RESET]))?;
                    self.drain_sim(ch)?;
                }
                match pkt.ptype {
                    1 => self.took(ch, Side::Decode),
                    2 => self.took(ch, Side::Encode),
                    _ => {}
                }
                self.sims[ch].send(&inner)?;
            } else if pkt.ptype == 0 {
                match first {
                    PKT_RESET => {
                        for ch in 0..self.sims.len() {
                            self.sims[ch].send(&dvsi_packet(0, &[PKT_RESET]))?;
                            self.drain_sim(ch)?;
                            self.deframers[ch] = Deframer::new();
                        }
                        self.out.clear();
                        self.pending.clear();
                        self.with_stats(|s| {
                            s.chip_resets += 1;
                            s.encodes_in_flight = 0;
                            s.decodes_in_flight = 0;
                            s.in_flight_per_channel = Default::default();
                        });
                        self.parity = true;
                        self.push_control_reply(&parity_packet(0, &[PKT_READY]));
                    }
                    PKT_PARITYMODE => {
                        self.parity = pkt.payload.get(1) != Some(&0);
                        self.push_control_reply(&dvsi_packet(0, &[PKT_PARITYMODE, 0]));
                    }
                    PKT_PRODID => {
                        let mut f = vec![PKT_PRODID];
                        f.extend_from_slice(self.prodid.as_bytes());
                        f.push(0);
                        self.push_control_reply(&dvsi_packet(0, &f));
                    }
                    PKT_VERSTRING => {
                        let mut f = vec![PKT_VERSTRING];
                        f.extend_from_slice(self.sims[0].version.as_bytes());
                        f.push(0);
                        self.push_control_reply(&dvsi_packet(0, &f));
                    }
                    _ => {}
                }
            }
            // Zero bytes and data with no channel field: ignored, as the
            // parser on the chip resyncs on them.
        }
        Ok(())
    }

    fn recv_some(&mut self, buf: &mut [u8], timeout: Duration) -> io::Result<usize> {
        if self.out.is_empty() {
            self.collect()?;
        }
        if self.out.is_empty() {
            std::thread::sleep(timeout.min(Duration::from_millis(1)));
            return Ok(0);
        }
        let n = buf.len().min(self.out.len());
        for (b, v) in buf.iter_mut().zip(self.out.drain(..n)) {
            *b = v;
        }
        self.deliver(n);
        Ok(n)
    }
}
