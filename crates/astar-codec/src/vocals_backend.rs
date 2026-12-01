// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! EXPERIMENTAL, NOT SHIPPED: Gregg Wonderly's vocals vocoder.
//!
//! This is the only file in astar that names the `vocals` crate
//! (ci/guard-vocals.sh). The crate's source has no licence yet, so it is
//! added only by `ASTAR_VOCALS=1` builds, through `ci/vocals-overlay.sh`,
//! which sets `cfg(astar_vocals)` (see this crate's build.rs). A
//! `--features vocals` build without the overlay links an empty stub instead,
//! and everything here reports the vocoder as not linked.
//!
//! D-Star (AMBE 3600x2400) and P25 Phase 1 (IMBE) only. The crate's `hr`
//! feature (AMBE+2) is never enabled, and nothing here names its modes.

// The stub has nothing to call; this marks the dependency used either way.
#[cfg(not(astar_vocals))]
use vocals as _;

/// Signal measurements the D-Star and P25 decode tests share.
#[cfg(all(test, astar_vocals))]
#[allow(dead_code)] // Each user is behind its own feature gate.
mod test_support {
    /// Root-mean-square level of `pcm`, on the i16 scale.
    pub(super) fn rms(pcm: &[i16]) -> f64 {
        #[allow(clippy::cast_precision_loss)]
        let n = pcm.len() as f64;
        (pcm.iter().map(|&s| f64::from(s).powi(2)).sum::<f64>() / n).sqrt()
    }

    /// Power of `pcm` at `hz`, for 8 kHz audio (the Goertzel recurrence).
    pub(super) fn goertzel(pcm: &[i16], hz: f64) -> f64 {
        let w = 2.0 * std::f64::consts::PI * hz / 8000.0;
        let c = 2.0 * w.cos();
        let (mut s1, mut s2) = (0.0f64, 0.0f64);
        for &x in pcm {
            let s0 = f64::from(x) + c * s1 - s2;
            s2 = s1;
            s1 = s0;
        }
        s1 * s1 + s2 * s2 - c * s1 * s2
    }
}

/// D-Star through vocals; needs the `AmbeStream` trait, so only with `ambe-hw`.
#[cfg(feature = "ambe-hw")]
mod dstar {
    #[cfg(astar_vocals)]
    use crate::ambe::{AMBE_STREAM_MAX_IN_FLIGHT, ChannelFrame};
    use crate::ambe::{AmbeStream, VocoderMode};
    #[cfg(astar_vocals)]
    use std::collections::VecDeque;

    /// One 20 ms frame at 8 kHz.
    #[cfg(astar_vocals)]
    const FRAME: usize = 160;

    /// Unpack the nine wire bytes into the 72 one-bit-per-byte values the crate
    /// takes, in the order `BIT_ORDER_MSB` names.
    #[cfg(astar_vocals)]
    fn unpack_bits(bytes: &[u8; 9]) -> [u8; 72] {
        let mut bits = [0u8; 72];
        for (i, bit) in bits.iter_mut().enumerate() {
            let b = bytes[i / 8];
            let shift = if BIT_ORDER_MSB { 7 - (i % 8) } else { i % 8 };
            *bit = (b >> shift) & 1;
        }
        bits
    }

    /// The inverse of [`unpack_bits`].
    #[cfg(astar_vocals)]
    fn pack_bits(bits: &[u8]) -> [u8; 9] {
        let mut bytes = [0u8; 9];
        for (i, &bit) in bits.iter().take(72).enumerate() {
            let shift = if BIT_ORDER_MSB { 7 - (i % 8) } else { i % 8 };
            bytes[i / 8] |= (bit & 1) << shift;
        }
        bytes
    }

    /// Which end of each wire byte the crate's first transmitted bit is. MSB
    /// first: with LSB first, D-Star's silence frame is rejected as uncorrectable
    /// (decode returns -1) every time, while MSB first decodes it with 0 errors
    /// (`silence_frame_decodes_without_channel_errors` pins this).
    #[cfg(astar_vocals)]
    const BIT_ORDER_MSB: bool = true;

    /// D-Star through vocals, as an [`AmbeStream`]. Synchronous like the software
    /// vocoder: a frame submitted is decoded on the spot and waits for the next
    /// poll, with the same drop-newest bound. D-Star frames only.
    #[cfg(astar_vocals)]
    pub(crate) struct VocalsDstarStream {
        encoder: vocals::codec::Encoder,
        decoder: vocals::codec::Decoder,
        decoded: VecDeque<[i16; FRAME]>,
        encoded: VecDeque<ChannelFrame>,
    }

    #[cfg(astar_vocals)]
    impl VocalsDstarStream {
        fn new() -> Option<Self> {
            Some(Self {
                encoder: vocals::codec::Encoder::new(vocals::codec::Mode::Dstar)?,
                decoder: vocals::codec::Decoder::new(vocals::codec::Mode::Dstar)?,
                decoded: VecDeque::new(),
                encoded: VecDeque::new(),
            })
        }
    }

    #[cfg(astar_vocals)]
    impl AmbeStream for VocalsDstarStream {
        fn submit_decode(&mut self, frame: ChannelFrame) {
            let Some(bytes) = frame.as_dstar() else {
                tracing::warn!(
                    mode = frame.mode().as_str(),
                    "vocals: refusing a non-D-Star frame (vocals runs D-Star only)"
                );
                return;
            };
            if self.decoded.len() >= AMBE_STREAM_MAX_IN_FLIGHT {
                tracing::warn!("vocals: decode queue full, dropping the incoming frame");
                return;
            }
            let mut pcm = [0i16; FRAME];
            // Negative: unusable frame; the crate has already concealed it, but
            // say so explicitly with an erasure so the repeat/fade is its own.
            if self.decoder.decode(&unpack_bits(&bytes), &mut pcm) < 0 {
                self.decoder.decode_erasure(&mut pcm);
            }
            self.decoded.push_back(pcm);
        }

        fn poll_decoded(&mut self) -> Option<[i16; FRAME]> {
            self.decoded.pop_front()
        }

        fn in_flight(&self) -> usize {
            self.decoded.len()
        }

        fn submit_encode(&mut self, pcm: [i16; FRAME]) {
            if self.encoded.len() >= AMBE_STREAM_MAX_IN_FLIGHT {
                tracing::warn!("vocals: encode queue full, dropping the incoming PCM");
                return;
            }
            let mut bits = [0u8; 72];
            self.encoder.encode(&pcm, &mut bits);
            self.encoded
                .push_back(ChannelFrame::Dstar(pack_bits(&bits)));
        }

        fn poll_encoded(&mut self) -> Option<ChannelFrame> {
            self.encoded.pop_front()
        }

        fn in_flight_encoded(&self) -> usize {
            self.encoded.len()
        }
    }

    /// A vocals stream for `mode`: `None` unless `mode` is D-Star and the real
    /// crate is linked.
    #[cfg_attr(astar_vocals, allow(clippy::unnecessary_wraps))]
    pub(crate) fn open_stream(mode: VocoderMode) -> Option<Box<dyn AmbeStream>> {
        #[cfg(astar_vocals)]
        {
            if mode != VocoderMode::Dstar {
                return None;
            }
            VocalsDstarStream::new().map(|s| Box::new(s) as Box<dyn AmbeStream>)
        }
        #[cfg(not(astar_vocals))]
        {
            let _ = mode;
            None
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;
        use crate::vocals_backend::test_support::{goertzel, rms};

        #[cfg(astar_vocals)]
        const SILENCE: [u8; 9] = [0x9E, 0x8D, 0x32, 0x88, 0x26, 0x1A, 0x3F, 0x61, 0xE8];

        #[cfg(astar_vocals)]
        #[test]
        fn dstar_silence_decodes_quiet() {
            let mut s = VocalsDstarStream::new().expect("dstar mode");
            let mut out = Vec::new();
            for _ in 0..50 {
                s.submit_decode(ChannelFrame::Dstar(SILENCE));
                out.extend_from_slice(&s.poll_decoded().expect("one frame out per frame in"));
            }
            // -40 dBFS is 327.68 on a 32768 scale.
            let r = rms(&out[10 * FRAME..]);
            assert!(r < 327.68, "silence decoded at rms {r}");
        }

        /// A quiet decode alone cannot prove the bit order: a frame rejected as
        /// uncorrectable is concealed to silence too. A clean decode (0 corrected
        /// errors) of a known-good frame can.
        #[cfg(astar_vocals)]
        #[test]
        fn silence_frame_decodes_without_channel_errors() {
            let mut d =
                vocals::codec::Decoder::new(vocals::codec::Mode::Dstar).expect("dstar mode");
            let mut pcm = [0i16; FRAME];
            assert_eq!(d.decode(&unpack_bits(&SILENCE), &mut pcm), 0);
            assert_eq!(pack_bits(&unpack_bits(&SILENCE)), SILENCE);
        }

        #[cfg(astar_vocals)]
        #[test]
        fn dstar_tone_round_trips() {
            let mut enc = VocalsDstarStream::new().expect("dstar mode");
            let mut dec = VocalsDstarStream::new().expect("dstar mode");
            let mut out = Vec::new();
            for f in 0..100 {
                let mut pcm = [0i16; FRAME];
                for (i, s) in pcm.iter_mut().enumerate() {
                    #[allow(clippy::cast_precision_loss)]
                    let t = (f * FRAME + i) as f64 / 8000.0;
                    #[allow(clippy::cast_possible_truncation)]
                    {
                        *s = (3276.8 * (2.0 * std::f64::consts::PI * 1000.0 * t).sin()) as i16;
                    }
                }
                enc.submit_encode(pcm);
                dec.submit_decode(enc.poll_encoded().expect("a frame out per frame in"));
                out.extend_from_slice(&dec.poll_decoded().expect("decoded"));
            }
            let tail = &out[10 * FRAME..];
            let at = goertzel(tail, 1000.0);
            assert!(at >= 10.0 * goertzel(tail, 500.0), "1k vs 500");
            assert!(at >= 10.0 * goertzel(tail, 2000.0), "1k vs 2k");
        }

        #[cfg(astar_vocals)]
        #[test]
        fn dstar_refuses_other_modes() {
            let mut s = VocalsDstarStream::new().expect("dstar mode");
            s.submit_decode(ChannelFrame::Dmr(SILENCE));
            assert_eq!(s.in_flight(), 0);
            assert!(s.poll_decoded().is_none());
            assert!(open_stream(VocoderMode::Dmr).is_none());
            assert!(open_stream(VocoderMode::YsfDn).is_none());
        }

        #[cfg(astar_vocals)]
        #[test]
        fn decode_keeps_the_drop_newest_bound() {
            let mut s = VocalsDstarStream::new().expect("dstar mode");
            for _ in 0..AMBE_STREAM_MAX_IN_FLIGHT + 3 {
                s.submit_decode(ChannelFrame::Dstar(SILENCE));
            }
            assert_eq!(s.in_flight(), AMBE_STREAM_MAX_IN_FLIGHT);
        }

        #[cfg(not(astar_vocals))]
        #[test]
        fn nothing_opens_without_the_crate() {
            assert!(open_stream(VocoderMode::Dstar).is_none());
        }
    }
}
#[cfg(feature = "ambe-hw")]
pub(crate) use dstar::open_stream;

/// P25 Phase 1 through vocals, as an [`ImbeVoice`](crate::p25::ImbeVoice).
/// Receive only: no encoder is exported from here.
#[cfg(all(astar_vocals, feature = "p25-soft-imbe"))]
mod p25 {
    use crate::p25::{FRAME_BYTES, FRAME_SAMPLES, ImbeVoice, trim};

    /// IMBE is 88 bits, sent as 11 bytes, first bit the top bit of byte 0.
    const BITS: usize = FRAME_BYTES * 8;

    fn unpack(frame: &[u8; FRAME_BYTES]) -> [u8; BITS] {
        std::array::from_fn(|i| (frame[i / 8] >> (7 - (i % 8))) & 1)
    }

    pub(crate) struct VocalsImbe {
        decoder: vocals::codec::Decoder,
    }

    impl VocalsImbe {
        /// `None` only if the crate declines to build an IMBE decoder, which
        /// it does not do for a mode it ships; the caller then falls back to
        /// OP25 IMBE and says so in the link's notice.
        pub(crate) fn new() -> Option<Self> {
            Some(Self {
                decoder: vocals::codec::Decoder::new(vocals::codec::Mode::Imbe)?,
            })
        }
    }

    impl ImbeVoice for VocalsImbe {
        fn decode(&mut self, frame: &[u8; FRAME_BYTES]) -> [i16; FRAME_SAMPLES] {
            let mut pcm = [0i16; FRAME_SAMPLES];
            // Negative: an unusable frame. The crate has concealed it already;
            // an explicit erasure makes the repeat/fade its own.
            if self.decoder.decode(&unpack(frame), &mut pcm) < 0 {
                self.decoder.decode_erasure(&mut pcm);
            }
            pcm.map(trim)
        }

        fn reset(&mut self) {
            // Building a fresh decoder is not expected to fail (see `new`);
            // if it ever did, the old decoder stays rather than leaving
            // none, which at worst carries a little stale state into the
            // next call.
            if let Some(d) = vocals::codec::Decoder::new(vocals::codec::Mode::Imbe) {
                self.decoder = d;
            }
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;
        use crate::p25::{ImbeEncoder, NULL_FRAME};
        use crate::vocals_backend::test_support::{goertzel, rms};

        #[test]
        fn p25_null_frame_decodes_quiet() {
            let mut d = VocalsImbe::new().expect("imbe mode");
            let mut out = Vec::new();
            for _ in 0..50 {
                out.extend_from_slice(&d.decode(&NULL_FRAME));
            }
            // -40 dBFS is 327.68 on a 32768 scale.
            let r = rms(&out[10 * FRAME_SAMPLES..]);
            assert!(r < 327.68, "null frame decoded at rms {r}");
        }

        /// A quiet decode alone does not prove the frame was accepted (a
        /// rejected one is concealed to silence too), so this checks for zero
        /// errors. It does not tell the bit orders apart (`NULL_FRAME` decodes
        /// clean either way); `p25_tone_through_op25_encoder_decodes_in_vocals`
        /// does, and fails with LSB first.
        #[test]
        fn null_frame_decodes_without_channel_errors() {
            let mut d = vocals::codec::Decoder::new(vocals::codec::Mode::Imbe).expect("imbe mode");
            let mut pcm = [0i16; FRAME_SAMPLES];
            assert_eq!(d.decode(&unpack(&NULL_FRAME), &mut pcm), 0);
        }

        /// 1 kHz at -20 dBFS RMS, through the OP25 encoder.
        fn tone_frames(frames: usize) -> Vec<[u8; FRAME_BYTES]> {
            let mut enc = ImbeEncoder::new();
            (0..frames)
                .map(|f| {
                    let mut pcm = [0i16; FRAME_SAMPLES];
                    for (i, s) in pcm.iter_mut().enumerate() {
                        #[allow(clippy::cast_precision_loss)]
                        let t = (f * FRAME_SAMPLES + i) as f64 / 8000.0;
                        #[allow(clippy::cast_possible_truncation)]
                        {
                            *s = (4634.0 * (2.0 * std::f64::consts::PI * 1000.0 * t).sin()) as i16;
                        }
                    }
                    enc.encode(&pcm)
                })
                .collect()
        }

        #[test]
        fn p25_tone_through_op25_encoder_decodes_in_vocals() {
            let mut d = VocalsImbe::new().expect("imbe mode");
            let mut out = Vec::new();
            for f in tone_frames(100) {
                out.extend_from_slice(&d.decode(&f));
            }
            let tail = &out[10 * FRAME_SAMPLES..];
            let at = goertzel(tail, 1000.0);
            assert!(at >= 10.0 * goertzel(tail, 500.0), "1k vs 500");
            assert!(at >= 10.0 * goertzel(tail, 2000.0), "1k vs 2k");
        }

        #[test]
        fn p25_reset_forgets_state() {
            let mut d = VocalsImbe::new().expect("imbe mode");
            for f in tone_frames(20) {
                let _ = d.decode(&f);
            }
            d.reset();
            let mut out = Vec::new();
            for _ in 0..13 {
                out.extend_from_slice(&d.decode(&NULL_FRAME));
            }
            let r = rms(&out[3 * FRAME_SAMPLES..]);
            assert!(r < 327.68, "decoded at rms {r} after reset");
        }
    }
}

#[cfg(all(astar_vocals, feature = "p25-soft-imbe"))]
pub(crate) use p25::VocalsImbe;
