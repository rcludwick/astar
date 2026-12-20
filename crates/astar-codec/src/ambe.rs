// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! AMBE vocoder — the D-Star payload codec (iax-a9d4).
//!
//! The default backend, opt-in via the `ambe-hw` Cargo feature, talks to a
//! `ThumbDV` USB dongle (`ambe-thumbdv`) that runs the real DVSI AMBE3000
//! chip, over a dedicated worker thread — all serial/USB I/O stays off the
//! calling (audio) thread (iax-239a).
//!
//! A second backend exists for **D-Star only**: the software vocoder
//! ([`AmbeBackend::Software`], feature `dstar-soft-ambe`, off by default —
//! astar-dstar-perens). It is opened only when a caller names it, only for
//! [`VocoderMode::Dstar`] ([`software_backend_permitted`]), and never as a
//! fallback for a missing dongle. DMR, NXDN and System Fusion are AMBE+2
//! (US 8,359,197 until 2028-05-20) and stay hardware-only.
//!
//! # Licensing / feature story (read before touching `Cargo.toml`)
//!
//! `ambe-hw` is not in this crate's default feature set — that's what keeps a
//! plain `cargo build -p astar-codec` free of the vocoder driver. The
//! `ambe-thumbdv` dependency is a path dependency on this repo's vendored
//! copy (`vendor/ambe-thumbdv`, MIT/Apache-2.0), so the workspace builds
//! offline with no git dependency. Verify with:
//!
//! ```sh
//! cargo tree -p astar-codec                  # no ambe-thumbdv
//! cargo tree -p astar-codec --features ambe-hw
//! ```
//!
//! Frames are 9 bytes (72 bits) in, 160 PCM samples (20 ms @ 8 kHz) out —
//! the D-Star full-rate AMBE frame.

/// A live AMBE encoder/decoder instance for D-Star's full-rate frame: 160
/// PCM samples (20 ms @ 8 kHz) encode to / decode from 9 bytes.
pub trait AmbeVoice: Send {
    /// Decode one 9-byte channel frame into one 20 ms frame of 16-bit
    /// linear PCM.
    fn decode(&mut self, frame: &[u8; 9]) -> [i16; 160];
    /// Encode one 20 ms frame of 16-bit linear PCM into a 9-byte channel
    /// frame.
    fn encode(&mut self, pcm: &[i16; 160]) -> [u8; 9];
}

/// A streaming AMBE decoder (iax-b3e7 M0): frames can be submitted ahead of
/// when their decoded audio is needed, so a caller can keep several decode
/// requests working concurrently instead of waiting for each one to return
/// before submitting the next. This is what makes real-time D-Star playback
/// possible against the `ThumbDV`: `AmbeVoice::decode`'s stop-and-wait shape
/// measures ~24.5 ms mean / 27.1 ms max per frame against D-Star's 20 ms
/// cadence (cannot sustain a stream), while the same chip driven pipelined
/// measures ~7.45 ms/frame.
///
/// In-flight depth (frames submitted, not yet retrieved via
/// [`poll_decoded`](AmbeStream::poll_decoded)) is bounded at
/// [`AMBE_STREAM_MAX_IN_FLIGHT`]. Once that many are outstanding,
/// `submit_decode` drops the *incoming* frame rather than the oldest: for a
/// hardware backend, everything already submitted may already be written to
/// the device and cannot be recalled, so the newest frame is the only one
/// that can safely be dropped.
/// Which vocoder mode a stream was opened for.
///
/// The AMBE-3000 is told its rate parameters ONCE, during the init cookbook,
/// and every channel frame afterwards must match what it was told. A dongle
/// initialized for D-Star cannot decode a YSF DN frame and will not say so —
/// it will return confident noise. So the mode is chosen when the stream is
/// opened and is fixed for its lifetime, which is also the truth about the
/// hardware: one `ThumbDV` is one physical link in one configuration.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum VocoderMode {
    /// D-Star: AMBE+2 at 2400 + 1200, 72-bit channel frames, FEC on.
    ///
    /// NOT DMR. [`Self::Dmr`] is the same 72 bits at a different rate word
    /// (2450 + 1150), and five of the six RATEP words differ — a dongle
    /// initialized for one cannot decode the other's frames, and will not
    /// say so.
    #[default]
    Dstar,
    /// System Fusion DN (V/D modes 1 and 2): AMBE+2 half-rate, 49-bit
    /// channel frames, FEC off — YSF carries its own, and
    /// [`crate::ysf::unpack_dn`] has already stripped it.
    ///
    /// A DVSI stick is told this with `RATEP` ([`crate::ysf::ratep_dn`]); a
    /// xombe stick gets `RATET 34` ([`crate::ysf::ratet_dn`]) because it
    /// accepts the RATEP and then yields silence.
    YsfDn,
    /// DMR: AMBE+2 at 2450 + 1150, 72-bit channel frames, the chip's FEC
    /// included in those 72 bits — which is exactly what an MMDVM/homebrew
    /// burst carries, so nothing re-FECs and nothing permutes them. See
    /// [`crate::dmr`] for the rate word and why it is not [`Self::Dstar`]'s.
    Dmr,
}

impl VocoderMode {
    /// Bytes one channel frame occupies in this mode.
    #[must_use]
    pub const fn channel_bytes(self) -> usize {
        match self {
            Self::Dstar | Self::Dmr => 9,
            Self::YsfDn => crate::ysf::VOICE_BYTES,
        }
    }

    /// BITS one channel frame carries — what the device declares in a
    /// `Channel` response, and what it must be told to expect. Not
    /// `channel_bytes * 8`: half rate is 49 bits in seven bytes, and the
    /// seven trailing zero bits are padding rather than data.
    #[must_use]
    pub const fn channel_bits(self) -> usize {
        match self {
            Self::Dstar | Self::Dmr => 72,
            Self::YsfDn => crate::ysf::VOICE_BITS,
        }
    }

    /// A stable lowercase name, for logs and for the state JSON that crosses
    /// the C ABI.
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Dstar => "dstar",
            Self::YsfDn => "ysf-dn",
            Self::Dmr => "dmr",
        }
    }
}

/// One vocoder channel frame — the compressed bits for a single 20 ms voice
/// frame — tagged with the mode that produced it.
///
/// An enum rather than a byte slice with a length, because the two widths are
/// not interchangeable and a mismatch is silent on the wire: the AMBE-3000
/// answers a wrongly-sized channel packet with noise, or with a `Channel`
/// response the deframer reads as "rate lost". Making the caller name the
/// mode means a mismatch is a compile error where it can be, and a logged
/// drop where it cannot.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ChannelFrame {
    /// A 72-bit D-Star frame.
    Dstar([u8; 9]),
    /// A 49-bit YSF DN frame, FEC already stripped.
    YsfDn(crate::ysf::DnFrame),
    /// A 72-bit DMR frame, the chip's FEC included — the nine bytes that go
    /// into an MMDVM/homebrew burst unchanged. Same width as
    /// [`Self::Dstar`], different vocoder configuration: see [`crate::dmr`].
    Dmr([u8; 9]),
}

/// Rebuild the frame a stream in `mode` expects from a device response that
/// declared `bits` bits, or `None` when the two disagree.
#[cfg(feature = "ambe-hw")]
fn channel_frame_for(mode: VocoderMode, bits: u8, data: [u8; 9]) -> Option<ChannelFrame> {
    if usize::from(bits) != mode.channel_bits() {
        return None;
    }
    Some(match mode {
        VocoderMode::Dstar => ChannelFrame::Dstar(data),
        // Wrapped RAW, exactly as `Dstar` is, and deliberately NOT through
        // a `dn_frame_from_channel`-style permutation: `DroidStar` applies
        // `dvsi_interleave` in `ysf.cpp` and `nxdn.cpp` and never in
        // `dmr.cpp`, which `::memcpy`s the chip's nine bytes straight into
        // the burst. Permuting here would be the 2026-09-06 YSF garble in
        // reverse -- invisible on receive, audible on transmit -- which is
        // why `a_dmr_frame_off_the_chip_is_not_permuted` pins it.
        VocoderMode::Dmr => ChannelFrame::Dmr(data),
        VocoderMode::YsfDn => {
            // `dn_frame_from_channel`, not `DnFrame::from_bytes`: the chip
            // emits its 49 bits in the AMBE-3000's own order, and a
            // `DnFrame` is defined to hold them in the codec's LOGICAL
            // order -- the order `pack_dn` writes onto the air and
            // `channel_in_dn` permutes back on the way in. Wrapping the
            // wire bytes raw would label chip order as logical, so the
            // permutation would be applied twice on the round trip and 48
            // of the 49 bits would land somewhere else. That is only
            // visible on TRANSMIT: receive never loses the permutation.
            let mut seven = [0u8; crate::ysf::VOICE_BYTES];
            seven.copy_from_slice(&data[..crate::ysf::VOICE_BYTES]);
            ChannelFrame::YsfDn(crate::ysf::dn_frame_from_channel(&seven))
        }
    })
}

impl ChannelFrame {
    /// The mode this frame belongs to.
    #[must_use]
    pub const fn mode(self) -> VocoderMode {
        match self {
            Self::Dstar(_) => VocoderMode::Dstar,
            Self::YsfDn(_) => VocoderMode::YsfDn,
            Self::Dmr(_) => VocoderMode::Dmr,
        }
    }
}

impl ChannelFrame {
    /// The nine bytes of a full-rate frame, or `None` if this is not one.
    ///
    /// For callers whose wire format is fixed at 72 bits — D-Star's TX path —
    /// so a frame of the wrong width is a visible `None` to handle rather
    /// than a silent truncation.
    #[must_use]
    pub const fn as_dstar(self) -> Option<[u8; 9]> {
        match self {
            Self::Dstar(bytes) => Some(bytes),
            // A DMR frame is nine bytes too, and it is still the wrong nine
            // bytes: it came off a chip configured for 2450 + 1150. Widening
            // this to "any 72-bit frame" would put DMR audio on a D-Star
            // link, sounding like static to everyone on it.
            Self::YsfDn(_) | Self::Dmr(_) => None,
        }
    }

    /// The nine bytes of a DMR frame, or `None` if this is not one.
    ///
    /// The mirror of [`Self::as_dstar`], and mutually exclusive with it for
    /// the same reason: the widths match, the vocoder configurations do
    /// not.
    #[must_use]
    pub const fn as_dmr(self) -> Option<[u8; 9]> {
        match self {
            Self::Dmr(bytes) => Some(bytes),
            Self::Dstar(_) | Self::YsfDn(_) => None,
        }
    }

    /// The frame's bytes, whatever its width.
    #[must_use]
    pub fn as_slice(&self) -> &[u8] {
        match self {
            Self::Dstar(bytes) | Self::Dmr(bytes) => &bytes[..],
            Self::YsfDn(dn) => &dn.as_bytes()[..],
        }
    }
}

impl From<[u8; 9]> for ChannelFrame {
    fn from(bytes: [u8; 9]) -> Self {
        Self::Dstar(bytes)
    }
}

impl From<crate::ysf::DnFrame> for ChannelFrame {
    fn from(frame: crate::ysf::DnFrame) -> Self {
        Self::YsfDn(frame)
    }
}

pub trait AmbeStream: Send {
    /// Queue a frame for decoding. Never blocks on the device; when the
    /// pipeline is already at [`AMBE_STREAM_MAX_IN_FLIGHT`] this drops the
    /// incoming frame (logged via `tracing::warn!`) rather than submitting
    /// it.
    fn submit_decode(&mut self, frame: ChannelFrame);
    /// Take the next decoded frame, if one has come back yet.
    fn poll_decoded(&mut self) -> Option<[i16; 160]>;
    /// Frames currently in flight: submitted but not yet returned by
    /// `poll_decoded`.
    fn in_flight(&self) -> usize;

    /// Queue one 20 ms frame of PCM for encoding (iax-2f6b TX). Never blocks
    /// on the device; when the encode pipeline is already at
    /// [`AMBE_STREAM_MAX_IN_FLIGHT`] this drops the incoming PCM (logged via
    /// `tracing::warn!`) rather than submitting it — same drop-newest
    /// contract as [`submit_decode`](AmbeStream::submit_decode), for the same
    /// reason: once a frame is written to the device it cannot be recalled,
    /// so only the newest, not-yet-written frame is ever safe to drop. This
    /// is a distinct pipeline from the decode side, with its own bound and
    /// its own in-flight accounting ([`in_flight_encoded`](AmbeStream::in_flight_encoded)):
    /// a caller may have decode and encode requests outstanding at the same
    /// time without either affecting the other's backpressure.
    fn submit_encode(&mut self, pcm: [i16; 160]);
    /// Take the next encoded 9-byte channel frame, if one has come back yet.
    fn poll_encoded(&mut self) -> Option<ChannelFrame>;
    /// Frames currently in flight on the encode side: submitted but not yet
    /// returned by `poll_encoded`. Independent of [`in_flight`](AmbeStream::in_flight),
    /// which tracks the decode side only.
    fn in_flight_encoded(&self) -> usize;

    /// How many frames of each kind this stream accepts in flight at once
    /// ([`Pacing::max_in_flight`]). Callers that keep their own backlog feed
    /// it while `in_flight() < max_in_flight()`. The default, and every
    /// AMBE-3000, is [`AMBE_STREAM_MAX_IN_FLIGHT`]; one channel of an
    /// AMBE-3003 takes 1.
    fn max_in_flight(&self) -> usize {
        AMBE_STREAM_MAX_IN_FLIGHT
    }

    /// This stream's running counters, when its backend keeps them: frames
    /// delivered, requests the device never answered in time (each one a
    /// substituted frame — an underrun the listener hears), and frames
    /// dropped because the pipeline was full.
    fn counters(&self) -> Option<StreamCounters> {
        None
    }
}

/// How hard a stream drives one vocoder: how many requests of each kind it
/// keeps outstanding, and how long the oldest may wait before it is answered
/// with a substituted frame.
///
/// Ported from unamblify 50290f4's `Pacing` (`pipeline.rs`), where both
/// numbers were measured: an AMBE-3003 stalls beyond three encodes plus three
/// decodes in flight across the whole chip, so one of each per channel keeps
/// three busy channels inside that budget, and the longer timeout covers a
/// reply queued behind the other two channels' work.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Pacing {
    /// Outstanding requests per side (decode, and separately encode).
    pub max_in_flight: usize,
    /// Age of the oldest outstanding request at which it is answered with a
    /// substituted frame.
    pub reply_timeout: std::time::Duration,
}

impl Pacing {
    /// An AMBE-3000 (`ThumbDV`, `DVstick` 30): [`AMBE_STREAM_MAX_IN_FLIGHT`]
    /// per side and 100 ms.
    pub const AMBE3000: Pacing = Pacing {
        max_in_flight: AMBE_STREAM_MAX_IN_FLIGHT,
        reply_timeout: std::time::Duration::from_millis(100),
    };

    /// One channel of an AMBE-3003 (`DVstick` 33): 1 per side and 300 ms.
    /// A channel measured about 66 round trips a second with all three busy,
    /// against the 50 a second real time needs per active side: enough, but
    /// not by much, which is what [`AmbeStream::counters`] is for.
    pub const AMBE3003_CHANNEL: Pacing = Pacing {
        max_in_flight: 1,
        reply_timeout: std::time::Duration::from_millis(300),
    };
}

/// A snapshot of a stream's counters ([`AmbeStream::counters`]).
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct StreamCounters {
    /// Decoded frames delivered from the device.
    pub decoded: u64,
    /// Encoded frames delivered from the device.
    pub encoded: u64,
    /// Decode requests that timed out and were answered with silence.
    pub decode_timeouts: u64,
    /// Encode requests that timed out and were answered with a null frame.
    pub encode_timeouts: u64,
    /// Frames refused at submit because that side was already at
    /// [`AmbeStream::max_in_flight`].
    pub dropped_full: u64,
}

/// The live counters behind [`StreamCounters`], shared by a stream's handle,
/// its worker and the pool slot it came from.
#[derive(Debug, Default)]
pub struct StreamStats {
    decoded: std::sync::atomic::AtomicU64,
    encoded: std::sync::atomic::AtomicU64,
    decode_timeouts: std::sync::atomic::AtomicU64,
    encode_timeouts: std::sync::atomic::AtomicU64,
    dropped_full: std::sync::atomic::AtomicU64,
}

impl StreamStats {
    /// The counters as they stand.
    #[must_use]
    pub fn snapshot(&self) -> StreamCounters {
        use std::sync::atomic::Ordering::Relaxed;
        StreamCounters {
            decoded: self.decoded.load(Relaxed),
            encoded: self.encoded.load(Relaxed),
            decode_timeouts: self.decode_timeouts.load(Relaxed),
            encode_timeouts: self.encode_timeouts.load(Relaxed),
            dropped_full: self.dropped_full.load(Relaxed),
        }
    }

    fn bump(counter: &std::sync::atomic::AtomicU64) {
        counter.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    }
}

/// Bound on outstanding (submitted, not yet retrieved) frames for any
/// [`AmbeStream`] implementation. Matches this crate's measured pipeline
/// cushion for the `ThumbDV` — enough in-flight depth to keep the serial link
/// saturated (~7.45 ms/frame pipelined vs. the 20 ms D-Star cadence)
/// without unbounded growth if a consumer falls behind.
pub const AMBE_STREAM_MAX_IN_FLIGHT: usize = 4;

/// Which concrete implementation backed an [`AmbeVoice`] returned by
/// [`open_ambe`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AmbeBackend {
    /// `ThumbDV` USB hardware dongle (`ambe-hw` feature). The default, and
    /// the only backend for DMR, NXDN and System Fusion.
    Hardware,
    /// The software D-Star vocoder (Bruce Perens' AMBE 3600x2400, feature
    /// `dstar-soft-ambe`). D-Star only — see [`software_backend_permitted`].
    /// Opens no port, so vocoder trust does not apply to it.
    Software,
    /// Gregg Wonderly's vocals vocoder (EXPERIMENTAL, not shipped; D-Star
    /// only; real crate linked only in an overlay build). Opens no port, so
    /// vocoder trust does not apply to it.
    Vocals,
}

/// `true` only for the one mode a software backend may serve: D-Star.
///
/// D-Star's AMBE 3600x2400 is out of patent. DMR, NXDN and System Fusion DN
/// are AMBE+2, which still reads on US 8,359,197 until 2028-05-20, so they
/// are hardware-only and no software backend may ever be opened for them —
/// whatever a caller asks for. NXDN rides [`VocoderMode::YsfDn`].
#[must_use]
pub const fn software_backend_permitted(mode: VocoderMode) -> bool {
    matches!(mode, VocoderMode::Dstar)
}

impl AmbeBackend {
    /// A stable lowercase name for this backend.
    ///
    /// This is an ABI string, not a debug convenience: it crosses the C-ABI
    /// in the D-Star state JSON (iax-4c8e) and is matched by name in
    /// front-ends, so treat these strings as fixed even if a variant is
    /// renamed.
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            AmbeBackend::Hardware => "thumbdv",
            AmbeBackend::Software => "software",
            AmbeBackend::Vocals => "vocals",
        }
    }
}

#[cfg(feature = "ambe-hw")]
use crate::stick::{AttachedStick, StickFamily, StickKind, plan_sticks};
use crate::stick::{StickReport, stick_report};
#[cfg(test)]
use crate::vocoder_trust::enrol_vocoder_with;
pub use crate::vocoder_trust::{
    MODEL_AMBE3000, MODEL_AMBE3003, MODEL_XOMBE_3000, MODEL_XOMBE_3003, NO_TRUSTED_VOCODER,
    VOCODER_SERIALS_ENV, VocoderCandidate, VocoderEnrolment, VocoderTrust, enrol_vocoder,
    list_vocoder_candidates,
};

/// `IAX_THUMBDV_PORT` env var: pins `ThumbDV` detection to one specific serial
/// device path when several trusted sticks are attached and the scan would
/// otherwise need disambiguating (iax-b3e7 spec §4). Applied by
/// [`trusted_sticks`], which every opener in this crate walks.
///
/// # ON-AIR SAFETY — this override does NOT widen the trust list
///
/// The pinned path still has to appear among the ports whose USB serial is
/// in the [`VocoderTrust`] (and that are FTDI `0x0403`/`0x6015` or
/// `"ThumbDV"`-product devices); see [`thumbdv_candidate_ports_from`]. A path
/// that doesn't match is REFUSED (empty candidate list + a `tracing::error!`),
/// never opened. That filter is what keeps every opener in this crate away
/// from a USB radio interface's or CAT cable's serial port — opening one of
/// those asserts DTR/RTS, which on the reference `AllScan` UCI150 is the
/// transmitter keying line. So the override selects *which* trusted stick,
/// which is all spec §4 asks for; it can never be used to point this crate at
/// a radio interface (deliberately or by typo).
#[cfg(feature = "ambe-hw")]
pub(crate) fn thumbdv_port_override() -> Option<String> {
    std::env::var("IAX_THUMBDV_PORT")
        .ok()
        .filter(|s| !s.is_empty())
}

/// The sticks any hardware opener should walk, in order: the attached ports
/// whose USB serial is in `trust`, put through [`plan_sticks`] with
/// `trust.choice` (the Automatic order, or the one chosen stick), then
/// narrowed to [`thumbdv_port_override`]'s single pinned path when
/// `IAX_THUMBDV_PORT` is set. An empty `trust` returns an empty list without
/// enumerating anything.
#[cfg(feature = "ambe-hw")]
fn trusted_sticks(trust: &VocoderTrust) -> Vec<AttachedStick> {
    if trust.is_empty() {
        return Vec::new();
    }
    plan_attached(
        thumbdv_port_override().as_deref(),
        &ambe_thumbdv::SerialTransport::trusted_sticks(&trust.serials),
        trust,
    )
}

/// What [`trusted_sticks`] composes after enumeration: build each stick's
/// kind from its family and the chip recorded at enrolment, plan, warn about
/// a set-aside choice, then apply the pin to the planned list.
#[cfg(feature = "ambe-hw")]
fn plan_attached(
    pinned: Option<&str>,
    found: &[ambe_thumbdv::TrustedPort],
    trust: &VocoderTrust,
) -> Vec<AttachedStick> {
    let attached: Vec<AttachedStick> = found
        .iter()
        .map(|t| AttachedStick {
            serial: t.serial.trim().to_string(),
            port: t.path.clone(),
            kind: StickKind {
                family: t.family.into(),
                chip: trust.chip_of(&t.serial),
            },
        })
        .collect();
    let plan = plan_sticks(&attached, &trust.choice);
    if let Some(notice) = &plan.notice {
        tracing::warn!("{notice}");
    }
    let ports: Vec<String> = plan.sticks.iter().map(|s| s.port.clone()).collect();
    let allowed = thumbdv_candidate_ports_from(pinned, &ports);
    plan.sticks
        .into_iter()
        .filter(|s| allowed.contains(&s.port))
        .collect()
}

/// The whole policy over a synthetic USB listing: trust filter, plan, then
/// pin. The hardware-free seam that composes exactly what
/// [`trusted_sticks`] composes.
#[cfg(all(test, feature = "ambe-hw"))]
fn planned_sticks_from(
    pinned: Option<&str>,
    listing: &[ambe_thumbdv::UsbListing],
    trust: &VocoderTrust,
) -> Vec<AttachedStick> {
    if trust.is_empty() {
        return Vec::new();
    }
    plan_attached(
        pinned,
        &ambe_thumbdv::trusted_sticks_from(listing, &trust.serials),
        trust,
    )
}

/// The trusted sticks, what is plugged in, and which one astar will use —
/// for the settings page. Enumeration only: nothing is opened. Rows are empty
/// without the `ambe-hw` feature.
#[must_use]
pub fn vocoder_sticks(trust: &VocoderTrust) -> StickReport {
    #[cfg(feature = "ambe-hw")]
    {
        let attached: Vec<AttachedStick> =
            ambe_thumbdv::SerialTransport::trusted_sticks(&trust.serials)
                .iter()
                .map(|t| AttachedStick {
                    serial: t.serial.trim().to_string(),
                    port: t.path.clone(),
                    kind: StickKind {
                        family: t.family.into(),
                        chip: trust.chip_of(&t.serial),
                    },
                })
                .collect();
        stick_report(&trust.serials, &attached, &trust.choice)
    }
    #[cfg(not(feature = "ambe-hw"))]
    {
        stick_report(&[], &[], &trust.choice)
    }
}

/// The pin policy itself, with the override and the trusted scan both
/// injected — the hardware-free unit-test seam for
/// [`trusted_sticks`].
///
/// The override NARROWS the trusted scan, it never replaces it: a pinned path
/// is returned only if the trusted scan already found it. Anything else
/// yields an empty candidate list, so no opener in this crate ever touches
/// the pinned path. See [`thumbdv_port_override`]'s "ON-AIR SAFETY" section
/// for why that property is load-bearing and must not regress.
#[cfg(feature = "ambe-hw")]
pub(crate) fn thumbdv_candidate_ports_from(
    pinned: Option<&str>,
    scanned: &[String],
) -> Vec<String> {
    let Some(pinned) = pinned else {
        return scanned.to_vec();
    };
    if scanned.iter().any(|p| p == pinned) {
        return vec![pinned.to_string()];
    }
    tracing::error!(
        "IAX_THUMBDV_PORT={pinned} is not a trusted vocoder: no port with that path has a \
         trusted USB serial ({scanned:?}). Refusing to open it — pointing this at a USB radio \
         interface's or CAT cable's port would assert DTR/RTS and could key a transmitter."
    );
    Vec::new()
}

/// Walk `ports` and, for each at both supported baud rates (§6 fallback),
/// `open` a transport and hand it to `init`; return the first `init` that
/// succeeds. The one loop every hardware opener in this crate uses, with the
/// transport factory injected so tests can count opens.
#[cfg(feature = "ambe-hw")]
fn open_first_with<T, R, E>(
    sticks: &[AttachedStick],
    mut open: impl FnMut(&str, u32) -> std::io::Result<T>,
    mut init: impl FnMut(T, StickFamily) -> Result<R, E>,
) -> Option<R> {
    for stick in sticks {
        for baud in ambe_thumbdv::PROBE_BAUDS {
            let Ok(transport) = open(&stick.port, baud) else {
                continue;
            };
            if let Ok(r) = init(transport, stick.kind.family) {
                return Some(r);
            }
        }
    }
    None
}

/// Detect and initialize a trusted `ThumbDV`, honoring
/// [`thumbdv_port_override`]. Only [`trusted_sticks`] is walked. D-Star's
/// rate is the same for both stick families, so the family is ignored.
#[cfg(feature = "ambe-hw")]
fn detect_thumbdv(
    trust: &VocoderTrust,
) -> Result<ambe_thumbdv::ThumbDv<ambe_thumbdv::SerialTransport>, ambe_thumbdv::DeviceError> {
    let sticks = trusted_sticks(trust);
    if sticks.is_empty() {
        return Err(ambe_thumbdv::DeviceError::NoTrustedDevice);
    }
    open_first_with(
        &sticks,
        ambe_thumbdv::SerialTransport::open,
        |transport, _family| ambe_thumbdv::ThumbDv::init_with(transport),
    )
    .ok_or(ambe_thumbdv::DeviceError::Timeout(
        "no trusted ThumbDV initialized",
    ))
}

/// `true` when a trusted vocoder stick is attached — enumeration only, with
/// NO device open at all (nothing is initialized, no port is held, nothing
/// can be keyed). This is the right probe for a UI availability indicator:
/// it answers "is the dongle plugged in" without contending for a port a
/// live D-Star session may already own. Always `false` for an empty `trust`.
#[cfg(feature = "ambe-hw")]
#[must_use]
pub fn thumbdv_present(trust: &VocoderTrust) -> bool {
    !trusted_sticks(trust).is_empty()
}

/// Distinguishes *why* `ThumbDV` detection just failed, since the openers
/// collapse "nothing trusted", "no dongle" and "dongle busy" into the same
/// `None` (iax-b3e7 spec §4) — not useful for an operator staring at
/// `dstar-listen`'s output. An empty [`VocoderTrust`] is reported as such;
/// otherwise the trusted candidate list plus a trial open of each candidate
/// tells "no candidates" (unplugged) apart from "a candidate exists but won't
/// open because something else already has it" (busy).
#[cfg(feature = "ambe-hw")]
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ThumbDvFailure {
    /// The trust list is empty, so no hardware vocoder may be opened at all.
    /// Renders [`NO_TRUSTED_VOCODER`].
    NoTrustedVocoder,
    /// No serial port matching the `ThumbDV`'s VID/PID (or the
    /// `IAX_THUMBDV_PORT` override) was found at all.
    Unplugged,
    /// A candidate port exists but opening it failed with `EBUSY`
    /// (`io::ErrorKind::ResourceBusy`) or permission-denied — read as
    /// "something else already has it open."
    Busy {
        /// The port path that's busy, named directly in the message so an
        /// operator with several USB-serial devices knows which one.
        port: String,
    },
    /// A candidate port exists but failed to open/initialize for some other
    /// reason (wrong device, a transient I/O error, etc.) — the opener's own
    /// error is the most useful thing to log in this case, but this crate
    /// doesn't have it any more by the time this classification runs (see
    /// [`classify_thumbdv_failure`]'s doc), so this variant renders a
    /// deliberately generic message rather than fabricating specifics.
    Other,
}

#[cfg(feature = "ambe-hw")]
impl ThumbDvFailure {
    /// Human-readable, secret-free message naming the specific failure —
    /// what `dstar-listen` (and any other D-Star connect caller) should
    /// print instead of a generic "no `ThumbDV` found."
    #[must_use]
    pub fn message(&self) -> String {
        match self {
            ThumbDvFailure::NoTrustedVocoder => NO_TRUSTED_VOCODER.to_string(),
            ThumbDvFailure::Unplugged => {
                "no ThumbDV detected — plug in the dongle and try again".to_string()
            }
            ThumbDvFailure::Busy { port } => {
                format!("ThumbDV at {port} is busy — another process has it open")
            }
            ThumbDvFailure::Other => {
                "ThumbDV detected but failed to initialize (wrong device or a transient error)"
                    .to_string()
            }
        }
    }
}

/// Classify why a `detect_thumbdv()`/`open_hw_stream_from_candidate_ports`
/// call just failed, using the real [`trusted_sticks`] list plus a
/// real trial open of each candidate (immediately dropped either way — this
/// must never hold a port a moment longer than needed to observe the
/// `open()` result; the hardware-safety rule in play here is "only one
/// process may hold the device," and a classification probe is not an
/// exception to it).
#[cfg(feature = "ambe-hw")]
#[must_use]
pub fn classify_thumbdv_failure(trust: &VocoderTrust) -> ThumbDvFailure {
    if trust.is_empty() {
        return ThumbDvFailure::NoTrustedVocoder;
    }
    let candidates: Vec<String> = trusted_sticks(trust).into_iter().map(|s| s.port).collect();
    classify_thumbdv_failure_with(&candidates, |port| {
        // Deliberately a raw filesystem open, NOT `SerialTransport::open`:
        // `serialport` sets `TIOCEXCL` on every successful open (posix
        // `tty.rs`) and, when TIOCEXCL is already held by someone else,
        // maps the resulting `EBUSY` to its OWN `ErrorKind::NoDevice` (see
        // `serialport`'s `posix/error.rs` — a deliberate remap, not a bug)
        // rather than `Io`. `ambe_thumbdv`'s `map_serialport_error` only
        // preserves `serialport::ErrorKind::Io(..)`; `NoDevice` falls
        // through its `_` arm into a generic `io::Error::other(..)`, so by
        // the time `SerialTransport::open`'s `io::Result` reaches us
        // `.kind()` is `Other` — indistinguishable from any other failure.
        // A plain `OpenOptions::open` still trips the same `TIOCEXCL` lock
        // (it's enforced by the OS against ANY subsequent opener, not just
        // other `serialport` users) but goes through std's own `io::Error`
        // conversion, which maps `EBUSY` to `ResourceBusy` and `EACCES` to
        // `PermissionDenied` directly, with no crate-specific remapping in
        // the way. Confirmed against the real dongle (this spec item's
        // permitted "ONE brief real check"): opening it a second time from
        // this same process while the first handle is still held measures
        // `ErrorKind::ResourceBusy` (`raw_os_error 16`, "Resource busy")
        // through `OpenOptions::open`, vs. `ErrorKind::Other` ("Device or
        // resource busy") through `SerialTransport::open` for the identical
        // contention. The baud rate a real hardware transaction would use
        // is irrelevant here — this only asks whether the OS will let the
        // port open at all, immediately dropping the handle either way.
        trial_open(port)
    })
}

/// One non-blocking trial open of a serial device, used only by
/// [`classify_thumbdv_failure`] to observe the `open()` result and
/// immediately close again.
///
/// `O_NONBLOCK | O_NOCTTY` matter: a POSIX `open()` on a terminal device
/// without them blocks in the kernel's `tty_port_block_til_ready` until
/// carrier (DCD) is asserted. This runs on `DstarSession::connect`'s FAILURE
/// path, so a dongle whose driver never raises DCD would turn the spec §4
/// error message into an indefinite hang — exactly the "a wedged transfer
/// must surface as an error, never a UI hang" property iax-239a established.
/// `EBUSY`/`EACCES` still surface unchanged, which is all the classification
/// reads.
#[cfg(feature = "ambe-hw")]
fn trial_open(port: &str) -> std::io::Result<()> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        // The libc values for the two unix families this crate targets,
        // inlined rather than taking a `libc` dependency on a codec crate
        // for two integers. Apple/BSD: O_NONBLOCK 0x0004, O_NOCTTY 0x20000.
        // Linux (asm-generic): O_NONBLOCK 0o4000, O_NOCTTY 0o400.
        #[cfg(any(target_vendor = "apple", target_os = "freebsd", target_os = "netbsd"))]
        const FLAGS: i32 = 0x0004 | 0x0002_0000;
        #[cfg(not(any(target_vendor = "apple", target_os = "freebsd", target_os = "netbsd")))]
        const FLAGS: i32 = 0o4000 | 0o400;

        std::fs::OpenOptions::new()
            .read(true)
            .write(true)
            .custom_flags(FLAGS)
            .open(port)
            .map(drop)
    }
    #[cfg(not(unix))]
    {
        std::fs::OpenOptions::new()
            .read(true)
            .write(true)
            .open(port)
            .map(drop)
    }
}

/// The classification logic itself, with the candidate list and the "try to
/// open this port" outcome both injected — the hardware-free unit-test seam
/// for [`classify_thumbdv_failure`].
#[cfg(feature = "ambe-hw")]
fn classify_thumbdv_failure_with(
    candidates: &[String],
    mut try_open: impl FnMut(&str) -> std::io::Result<()>,
) -> ThumbDvFailure {
    if candidates.is_empty() {
        return ThumbDvFailure::Unplugged;
    }
    for port in candidates {
        if let Err(e) = try_open(port)
            && is_busy_or_permission_denied(&e)
        {
            return ThumbDvFailure::Busy { port: port.clone() };
        }
        // Either it opened fine (oddly, given the caller just had a
        // detect/open failure to diagnose) or it failed for some other
        // reason — either way, not busy; keep looking at the rest.
    }
    ThumbDvFailure::Other
}

#[cfg(feature = "ambe-hw")]
fn is_busy_or_permission_denied(e: &std::io::Error) -> bool {
    matches!(
        e.kind(),
        std::io::ErrorKind::ResourceBusy | std::io::ErrorKind::PermissionDenied
    )
}

/// Open an AMBE voice instance.
///
/// `prefer` selects a backend. `None` (no opinion) and `Some(Hardware)` both
/// mean the dongle, the default: they walk the trusted candidate ports (a
/// bounded serial probe of each) and return `None` when no trusted dongle
/// answers — immediately, with nothing enumerated or opened, when `trust` is
/// empty. `Some(Software)` returns the software D-Star vocoder in a
/// `dstar-soft-ambe` build and `None` otherwise; it never touches a port.
/// [`AmbeVoice`] is D-Star's full-rate frame by definition, so no other mode
/// can reach the software path through here. Nothing is ever silently
/// substituted for the backend the caller asked for: an operator
/// transmitting/decoding through a vocoder they did not choose, with no
/// indication anything changed, would be a much worse failure mode than a
/// visible connect error.
///
/// Returns `None` if the requested backend is not available.
#[must_use]
pub fn open_ambe(
    prefer: Option<AmbeBackend>,
    trust: &VocoderTrust,
) -> Option<(Box<dyn AmbeVoice>, AmbeBackend)> {
    // `detect_thumbdv()` walks only trusted ports, narrowed by
    // `IAX_THUMBDV_PORT`; every transaction is bounded (never hangs — see
    // ambe-thumbdv's device.rs).
    //
    // On failure there is nothing to fall back to: `None`, outright. A
    // caller must NEVER silently receive some other vocoder in place of the
    // backend it asked for (see this function's doc comment).
    // The software vocoder only when asked for by name — never as a
    // substitute for a dongle that is not there.
    // The stop-and-wait interface has no vocals adapter; asking for it
    // yields nothing, never the dongle.
    if prefer == Some(AmbeBackend::Vocals) {
        return None;
    }
    if prefer == Some(AmbeBackend::Software) {
        #[cfg(feature = "dstar-soft-ambe")]
        {
            return Some((crate::ambe_soft::open_voice(), AmbeBackend::Software));
        }
        #[cfg(not(feature = "dstar-soft-ambe"))]
        {
            return None;
        }
    }
    #[cfg(feature = "ambe-hw")]
    {
        // `None` (no opinion) means the dongle: it is the default backend.
        detect_thumbdv(trust).ok().map(|dv| {
            (
                Box::new(open_hw_with(dv)) as Box<dyn AmbeVoice>,
                AmbeBackend::Hardware,
            )
        })
    }

    // Without `ambe-hw` compiled in there is no backend at all.
    #[cfg(not(feature = "ambe-hw"))]
    {
        let _ = (prefer, trust);
        None
    }
}

/// Open an AMBE decoder as a streaming [`AmbeStream`] pipeline (iax-b3e7 M0):
/// `astar-console`'s `DstarSession` entry point, analogous to
/// [`open_ambe`] but returning the non-blocking `submit_decode`/
/// `poll_decoded` interface a real-time D-Star session needs to keep the
/// `ThumbDV` fed ahead of its 20 ms cadence, instead of the stop-and-wait
/// [`AmbeVoice`].
///
/// Backend selection mirrors [`open_ambe`] exactly — see its doc comment.
///
/// The hardware path cannot reuse an already-initialized
/// [`ambe_thumbdv::ThumbDv`], which has no way to yield its transport back
/// out for the pipelined worker to drive directly (see
/// [`open_hw_stream_with`]'s doc comment). So this walks
/// [`trusted_sticks`] itself — only ports whose USB serial is in
/// `trust`, narrowed by `IAX_THUMBDV_PORT` — and opens the first candidate
/// that both connects and passes [`open_hw_stream_with`]'s own init
/// handshake, at either supported baud rate (§6 fallback). This does not itself distinguish "no dongle" from "dongle
/// busy" — it only answers "is a working pipelined stream available now";
/// call [`classify_thumbdv_failure`] on `None` to tell those apart for an
/// error message.
///
/// Returns `None` if no backend is available.
#[must_use]
pub fn open_ambe_stream(
    prefer: Option<AmbeBackend>,
    mode: VocoderMode,
    trust: &VocoderTrust,
) -> Option<(Box<dyn AmbeStream>, AmbeBackend)> {
    // The software vocoder only when asked for by name, and only for D-Star
    // (`ambe_soft::open_stream` checks `software_backend_permitted`). Never a
    // substitute for a missing dongle, and never for an AMBE+2 mode.
    // Vocals likewise only by name, D-Star only, and never a dongle fallback.
    if prefer == Some(AmbeBackend::Vocals) {
        #[cfg(feature = "vocals")]
        {
            return crate::vocals_backend::open_stream(mode)
                .map(|stream| (stream, AmbeBackend::Vocals));
        }
        #[cfg(not(feature = "vocals"))]
        {
            let _ = mode;
            return None;
        }
    }
    if prefer == Some(AmbeBackend::Software) {
        #[cfg(feature = "dstar-soft-ambe")]
        {
            return crate::ambe_soft::open_stream(mode)
                .map(|stream| (stream, AmbeBackend::Software));
        }
        #[cfg(not(feature = "dstar-soft-ambe"))]
        {
            return None;
        }
    }
    #[cfg(feature = "ambe-hw")]
    {
        // `None` (no opinion) means the dongle: it is the default backend.
        // The pool hands out the first free slot across every trusted
        // stick: an AMBE-3000, or one channel of an AMBE-3003.
        crate::vocoder_pool::VocoderPool::open(trust)
            .acquire(mode)
            .map(|(_slot, stream)| (stream, AmbeBackend::Hardware))
    }

    #[cfg(not(feature = "ambe-hw"))]
    {
        let _ = (prefer, mode, trust);
        None
    }
}

/// Open D-Star's vocoder by the operator's [`DstarVocoder`] choice: the
/// trusted dongle for [`DstarVocoder::Dongle`], the software vocoder for
/// [`DstarVocoder::Software`]. Never one in place of the other.
///
/// # Errors
/// The sentence to show: for the dongle, [`classify_thumbdv_failure`]'s
/// (no trusted vocoder, none attached, busy); for software in a build
/// without `dstar-soft-ambe`,
/// [`SOFTWARE_DSTAR_VOCODER_NOT_COMPILED`](crate::vocoder_choice::SOFTWARE_DSTAR_VOCODER_NOT_COMPILED).
pub fn open_dstar_stream(
    choice: crate::vocoder_choice::DstarVocoder,
    trust: &VocoderTrust,
) -> Result<(Box<dyn AmbeStream>, AmbeBackend), String> {
    use crate::vocoder_choice::{
        DstarVocoder, SOFTWARE_DSTAR_VOCODER_NOT_COMPILED, VOCALS_NOT_COMPILED_DSTAR,
    };
    match choice {
        DstarVocoder::Software => {
            open_ambe_stream(Some(AmbeBackend::Software), VocoderMode::Dstar, trust)
                .ok_or_else(|| SOFTWARE_DSTAR_VOCODER_NOT_COMPILED.to_string())
        }
        DstarVocoder::Vocals => {
            open_ambe_stream(Some(AmbeBackend::Vocals), VocoderMode::Dstar, trust)
                .ok_or_else(|| VOCALS_NOT_COMPILED_DSTAR.to_string())
        }
        DstarVocoder::Dongle => {
            open_ambe_stream(Some(AmbeBackend::Hardware), VocoderMode::Dstar, trust).ok_or_else(
                || match classify_thumbdv_failure(trust) {
                    // Nothing trusted, and this build has the other way to do
                    // D-Star: say so, so it is easy to find. Still a refusal.
                    ThumbDvFailure::NoTrustedVocoder
                        if crate::vocoder_choice::software_dstar_vocoder_compiled() =>
                    {
                        crate::vocoder_choice::NO_TRUSTED_VOCODER_DSTAR.to_string()
                    }
                    failure => failure.message(),
                },
            )
        }
    }
}

// ---------------------------------------------------------------------
// Hardware backend: a ThumbDV USB dongle, driven from a dedicated worker
// thread (iax-239a rule: all serial/USB I/O stays off the calling —
// audio — thread; a wedged transfer must surface as silence, never a
// hang).
// ---------------------------------------------------------------------

/// One request/reply round trip handed to the worker thread.
#[cfg(feature = "ambe-hw")]
enum HwReq {
    Decode([u8; 9], std::sync::mpsc::SyncSender<[i16; 160]>),
    // Boxed to keep the two variants close in size (clippy::large_enum_variant):
    // a bare `[i16; 160]` here would make `Encode` ~15x the size of `Decode`.
    Encode(Box<[i16; 160]>, std::sync::mpsc::SyncSender<[u8; 9]>),
}

/// `AmbeVoice` backed by a `ThumbDV` dongle. Owns only a channel to the
/// worker thread that actually talks to the device — no serial/USB I/O
/// ever runs on the caller's (audio) thread.
///
/// `pub(crate)` (not private) only so its return type matches
/// [`open_hw_with`]'s `pub(crate)` visibility (the `private_interfaces`
/// lint requires that); it is not part of this crate's public API —
/// external callers reach it only through [`open_ambe`]'s
/// `Box<dyn AmbeVoice>`.
#[cfg(feature = "ambe-hw")]
pub(crate) struct HwAmbe {
    tx: std::sync::mpsc::Sender<HwReq>,
}

/// Bounded wait for a worker reply: long enough for a healthy round trip
/// (a real `ThumbDV` transaction completes in low single-digit ms), short
/// enough that a wedged device never stalls the audio pipeline.
#[cfg(feature = "ambe-hw")]
const HW_REPLY_TIMEOUT: std::time::Duration = std::time::Duration::from_millis(100);

#[cfg(feature = "ambe-hw")]
impl AmbeVoice for HwAmbe {
    fn decode(&mut self, frame: &[u8; 9]) -> [i16; 160] {
        let (reply_tx, reply_rx) = std::sync::mpsc::sync_channel(1);
        if self.tx.send(HwReq::Decode(*frame, reply_tx)).is_err() {
            // Worker thread is gone (channel closed): silence, not a panic.
            return [0i16; 160];
        }
        reply_rx.recv_timeout(HW_REPLY_TIMEOUT).unwrap_or_else(|_| {
            tracing::warn!(
                "ambe-hw: worker did not reply within {HW_REPLY_TIMEOUT:?}, returning silence"
            );
            [0i16; 160]
        })
    }

    fn encode(&mut self, pcm: &[i16; 160]) -> [u8; 9] {
        let (reply_tx, reply_rx) = std::sync::mpsc::sync_channel(1);
        if self
            .tx
            .send(HwReq::Encode(Box::new(*pcm), reply_tx))
            .is_err()
        {
            return [0u8; 9];
        }
        reply_rx.recv_timeout(HW_REPLY_TIMEOUT).unwrap_or_else(|_| {
            tracing::warn!(
                "ambe-hw: worker did not reply within {HW_REPLY_TIMEOUT:?}, returning a zero frame"
            );
            [0u8; 9]
        })
    }
}

/// Spawn the worker thread owning `dv` and return an `HwAmbe` that talks
/// to it. Exposed at `pub(crate)` so tests can drive it directly with a
/// `MockTransport`-backed `ThumbDv`; production callers reach it only
/// through [`open_ambe`].
///
/// The worker loops on `rx.recv()` (blocks the worker thread, never the
/// caller) until every `Sender` — held only by the returned `HwAmbe` — is
/// dropped, at which point `recv()` returns `Err` and the thread exits.
/// Each `DeviceError` from the dongle is logged via `tracing::warn!` and
/// answered with silence/a zero frame rather than propagated: the codec
/// layer has no listener recovery story, so a bad frame is better than a
/// stuck pipeline.
#[cfg(feature = "ambe-hw")]
pub(crate) fn open_hw_with<T: ambe_thumbdv::Transport + Send + 'static>(
    dv: ambe_thumbdv::ThumbDv<T>,
) -> HwAmbe {
    let (tx, rx) = std::sync::mpsc::channel::<HwReq>();
    std::thread::spawn(move || {
        let mut dv = dv;
        while let Ok(req) = rx.recv() {
            match req {
                HwReq::Decode(frame, reply) => {
                    let pcm = dv.decode_frame(&frame).unwrap_or_else(|e| {
                        tracing::warn!("ambe-hw: decode_frame failed: {e}");
                        [0i16; 160]
                    });
                    // Drop the reply if the caller already gave up on it
                    // (recv_timeout fired first) — nothing to do about that.
                    let _ = reply.send(pcm);
                }
                HwReq::Encode(pcm, reply) => {
                    let frame = dv.encode_frame(&pcm).unwrap_or_else(|e| {
                        tracing::warn!("ambe-hw: encode_frame failed: {e}");
                        [0u8; 9]
                    });
                    let _ = reply.send(frame);
                }
            }
        }
    });
    HwAmbe { tx }
}

// ---------------------------------------------------------------------
// Hardware backend, pipelined path: `AmbeStream` for the ThumbDV.
//
// `HwAmbe` above is stop-and-wait by construction: `ThumbDv::decode_frame`
// fuses "write the request" and "block until the matching response parses"
// into one call, so only one request can ever be on the wire at a time —
// exactly the ~24.5 ms/frame shape this M0 exists to fix. Reaching the
// measured ~7.45 ms/frame pipelined figure requires writing frame N+1
// before frame N's response arrives, which needs direct access to the
// serial transport — but `ThumbDv<T>` never hands its transport back out
// once constructed (no `transport_mut`/`into_transport`).
//
// So this path takes the raw `Transport` directly and replays
// `ThumbDv::init_with`'s init cookbook itself (`hw_stream_init`, below)
// using only `ambe_thumbdv`'s already-`pub` packet builders/`Deframer`/
// `parse_response` — no changes needed upstream. The worker then writes
// queued requests and reads responses independently on the same thread
// (one thread owning the one `&mut Transport` — no locking needed, and no
// second thread contending for the one serial port).
// ---------------------------------------------------------------------

/// How long the pipelined worker blocks on a single `recv_some` call. Short
/// enough that a newly-submitted frame's write doesn't wait long behind an
/// in-progress read attempt.
#[cfg(feature = "ambe-hw")]
const STREAM_READ_POLL: std::time::Duration = std::time::Duration::from_millis(5);

/// How long the pipelined worker blocks on the request channel when nothing
/// is outstanding, so it idles instead of busy-spinning the thread.
#[cfg(feature = "ambe-hw")]
const STREAM_IDLE_WAIT: std::time::Duration = std::time::Duration::from_millis(20);

/// Send one request and block (up to a 300 ms deadline, mirroring
/// `ambe_thumbdv`'s own per-transaction bound) until a full response packet
/// parses. Used only during [`hw_stream_init`]'s one-time handshake — the
/// steady-state worker loop never waits like this for a decode response.
#[cfg(feature = "ambe-hw")]
fn hw_stream_transact<T: ambe_thumbdv::Transport>(
    transport: &mut T,
    req: &[u8],
) -> Result<ambe_thumbdv::Response, ambe_thumbdv::DeviceError> {
    use ambe_thumbdv::{Deframer, DeviceError, parse_response};

    transport.send(req).map_err(DeviceError::Io)?;

    let deadline = std::time::Instant::now() + std::time::Duration::from_millis(300);
    let mut deframer = Deframer::new();
    loop {
        let remaining = deadline.saturating_duration_since(std::time::Instant::now());
        if remaining.is_zero() {
            return Err(DeviceError::Timeout("300 ms deadline expired"));
        }
        let mut buf = [0u8; 1024];
        match transport.recv_some(&mut buf, remaining) {
            Ok(0) => continue,
            Ok(n) => deframer.push(&buf[..n]),
            Err(e) => return Err(DeviceError::Io(e)),
        }
        if let Some(pkt) = deframer.next_packet() {
            return parse_response(&pkt).map_err(|e| DeviceError::Protocol(e.to_string()));
        }
    }
}

/// Mirrors `ThumbDv`'s private `check_status`: a `Status` response with a
/// nonzero status is an error; a `Status` for the wrong field is a protocol
/// error; anything else is unexpected.
#[cfg(feature = "ambe-hw")]
fn hw_stream_check_status(
    resp: &ambe_thumbdv::Response,
    expected_field: u8,
) -> Result<(), ambe_thumbdv::DeviceError> {
    use ambe_thumbdv::{DeviceError, Response};

    match resp {
        Response::Status { field, status } => {
            if *status != 0 {
                return Err(DeviceError::Status {
                    field: *field,
                    status: *status,
                });
            }
            if *field != expected_field {
                return Err(DeviceError::Protocol(format!(
                    "expected field 0x{expected_field:02X}, got 0x{field:02X}"
                )));
            }
            Ok(())
        }
        _ => Err(DeviceError::Protocol("expected Status response".into())),
    }
}

/// The rate-selection packet for a mode, and the field its status reply
/// echoes.
#[cfg(feature = "ambe-hw")]
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct RateCommand {
    pub packet: Vec<u8>,
    pub field: u8,
}

/// Which rate command a stick of `family` gets for `mode`.
///
/// D-Star and DMR use RATEP on every stick. System Fusion DN and NXDN
/// (both [`VocoderMode::YsfDn`]) use RATEP on a real DVSI stick, but a
/// xombe stick accepts that and then yields silence, so it gets `RATET 34`,
/// the same rate chosen by table index.
#[cfg(feature = "ambe-hw")]
pub(crate) fn rate_command(mode: VocoderMode, family: ambe_thumbdv::StickFamily) -> RateCommand {
    use ambe_thumbdv::StickFamily;
    match (mode, family) {
        (VocoderMode::Dstar, _) => RateCommand {
            packet: ambe_thumbdv::ratep_dstar(),
            field: 0x0A,
        },
        (VocoderMode::Dmr, _) => RateCommand {
            packet: crate::dmr::ratep_dmr(),
            field: 0x0A,
        },
        (VocoderMode::YsfDn, StickFamily::Dvsi) => RateCommand {
            packet: crate::ysf::ratep_dn(),
            field: 0x0A,
        },
        (VocoderMode::YsfDn, StickFamily::Xombe) => RateCommand {
            packet: crate::ysf::ratet_dn(),
            field: crate::ysf::RATET_FIELD,
        },
    }
}

/// Which chip a pipelined stream drives: its PRODID and its [`Pacing`].
#[cfg(feature = "ambe-hw")]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum StreamChip {
    /// A single-channel AMBE-3000 on its own port.
    Ambe3000,
    /// One channel of an AMBE-3003 (`ambe3003::ChannelTransport`).
    Ambe3003Channel,
}

#[cfg(feature = "ambe-hw")]
impl StreamChip {
    pub(crate) fn prodid_prefix(self) -> &'static str {
        match self {
            StreamChip::Ambe3000 => "AMBE3000",
            StreamChip::Ambe3003Channel => "AMBE3003",
        }
    }

    pub(crate) fn pacing(self) -> Pacing {
        match self {
            StreamChip::Ambe3000 => Pacing::AMBE3000,
            StreamChip::Ambe3003Channel => Pacing::AMBE3003_CHANNEL,
        }
    }
}

/// Replays `ThumbDv::init_with`'s initialization cookbook (§8.1) directly
/// against a raw [`ambe_thumbdv::Transport`], byte-for-byte identical to
/// what `ThumbDv::init_with` does — this duplicates the *algorithm*, not the
/// wire format, using only `ambe_thumbdv`'s `pub` packet builders, and
/// exists solely because `ThumbDv<T>` cannot yield its transport back out
/// for the pipelined worker to drive directly (see the module comment
/// above).
#[cfg(feature = "ambe-hw")]
fn hw_stream_init<T: ambe_thumbdv::Transport>(
    transport: &mut T,
    mode: VocoderMode,
    chip: StreamChip,
    family: ambe_thumbdv::StickFamily,
) -> Result<(), ambe_thumbdv::DeviceError> {
    use ambe_thumbdv::{
        DeviceError, Response, dcmode_off, ecmode_off, gain_zero, init_encdec, prodid_query, reset,
    };
    // Not re-exported at the crate root (see `ambe_thumbdv::lib`'s `pub use`
    // list) — the existing `hw_tests::scripted_init` helper reaches it the
    // same way.
    use ambe_thumbdv::packet::verstring_query;

    // Step 1: drain any stale bytes left over from a previous session.
    let mut discard = [0u8; 1024];
    let _ = transport.recv_some(&mut discard, std::time::Duration::from_millis(50));

    // Step 2: reset, await Ready.
    match hw_stream_transact(transport, &reset())? {
        Response::Ready => {}
        _ => return Err(DeviceError::Protocol("expected Ready after reset".into())),
    }

    // Step 3: product ID, must be the chip this stream was opened for. On an
    // AMBE-3003 channel the reset and this query are answered by the chip's
    // own handle (`ambe3003::ChannelTransport`), never sent: a wire reset
    // would reset all three channels.
    let Response::ProdId(prodid) = hw_stream_transact(transport, &prodid_query())? else {
        return Err(DeviceError::Protocol("expected ProdId".into()));
    };
    let want = chip.prodid_prefix();
    if !prodid.starts_with(want) {
        return Err(DeviceError::WrongDevice(format!(
            "expected {want}*, got {prodid}"
        )));
    }

    // Step 4: version string (queried for parity with the cookbook; not
    // otherwise used by the streaming path).
    match hw_stream_transact(transport, &verstring_query())? {
        Response::Version(_) => {}
        _ => return Err(DeviceError::Protocol("expected Version".into())),
    }

    // Steps 5-9: rate params for the requested mode, encoder/decoder init,
    // EC/DC off, gain zero. The rate word is the ONE step that differs
    // between modes, and it is the step that decides what every subsequent
    // channel packet means to the chip.
    let rate = rate_command(mode, family);
    hw_stream_check_status(&hw_stream_transact(transport, &rate.packet)?, rate.field)?;
    hw_stream_check_status(&hw_stream_transact(transport, &init_encdec())?, 0x0B)?;
    hw_stream_check_status(&hw_stream_transact(transport, &ecmode_off())?, 0x05)?;
    hw_stream_check_status(&hw_stream_transact(transport, &dcmode_off())?, 0x06)?;
    hw_stream_check_status(&hw_stream_transact(transport, &gain_zero())?, 0x4B)?;

    Ok(())
}

/// The AMBE frame substituted for an encode request the device never
/// answered: D-Star's NULL (silence) codeword, as every reference
/// implementation transmits it (`MMDVMHost`'s `DSTAR_NULL_FRAME_SYNC_BYTES`
/// minus its trailing slow-data bytes; the same constant is re-exported as
/// `astar_dstar::NULL_AMBE`, duplicated here because this crate does not
/// depend on that one).
///
/// NOT all-zero: an all-zero payload is not silence to an AMBE decoder, it is
/// a frame whose voice parameters are all zero, which typically renders as a
/// click or noise burst — and one of these can land in the MIDDLE of a live
/// transmission, on the air.
#[cfg(feature = "ambe-hw")]
const NULL_AMBE_FRAME: [u8; 9] = [0x9E, 0x8D, 0x32, 0x88, 0x26, 0x1A, 0x3F, 0x61, 0xE8];

/// The frame substituted for an encode request the device never answered, for
/// the mode the stream is running.
///
/// Getting this wrong is an on-air fault, not a glitch: a D-Star null codeword
/// pushed onto a YSF link is not silence, it is nine bytes of the wrong
/// vocoder, transmitted. [`crate::ysf::DnFrame::MUTE`] is what the YSF
/// reference implementations send for the same purpose.
#[cfg(feature = "ambe-hw")]
fn null_frame(mode: VocoderMode) -> ChannelFrame {
    match mode {
        VocoderMode::Dstar => ChannelFrame::Dstar(NULL_AMBE_FRAME),
        VocoderMode::YsfDn => ChannelFrame::YsfDn(crate::ysf::DnFrame::MUTE),
        // A deliberate stand-in, not a verified DMR silence frame: this is
        // D-Star's null codeword handed to a chip configured for 2450 + 1150,
        // which is the cross-mode reuse the paragraph above warns about. It
        // is tolerable only because nothing transmits DMR yet. The transmit
        // task owes a silence frame read out of the reference
        // (`MMDVMHost/DMRDefines.h`'s silence pattern), and the hardware
        // session is the arbiter if the two disagree.
        VocoderMode::Dmr => ChannelFrame::Dmr(NULL_AMBE_FRAME),
    }
}

/// One direction's (decode's or encode's) outstanding-request accounting.
/// Decode and encode requests share one worker thread and one serial link
/// (§5a of the iax-2f6b scout: the `ThumbDV` is a single USB device, only one
/// thread may hold it), but a `Speech` response and a `Channel` response are
/// structurally distinct packet types on the wire (`RawPacket::ptype`), so
/// each direction gets its own `outstanding`/`pending_discard` bookkeeping —
/// a lost or late response on one side can never shift the other side's
/// queue, and the two pipelines' [`AMBE_STREAM_MAX_IN_FLIGHT`] bounds are
/// enforced independently.
#[cfg(feature = "ambe-hw")]
struct PipelineSide<Resp> {
    /// Submission timestamps, oldest first — DVSI responses carry no
    /// sequence number, but the chip answers requests OF ONE KIND in the
    /// order they were written, so "oldest outstanding of this kind" is
    /// always the correct match once the response's kind is known.
    outstanding: std::collections::VecDeque<std::time::Instant>,
    /// Responses this side's device still owes for requests already answered
    /// with a substituted value (see [`PipelineSide::substitute`]).
    pending_discard: usize,
    /// How long THIS side will wait for the surplus responses it is owed
    /// before writing them off (see [`PipelineSide::settle_debt`]).
    ///
    /// Per side, not per worker (iax-2f6b review): with one shared deadline,
    /// a decode-side deadline set minutes ago — and never cleared, because
    /// every path that leaves the idle branch leaves it set — expires
    /// instantly the next time the queues drain and wipes the ENCODE side's
    /// freshly-recorded debt with it. The encode side then delivers the next
    /// real response into the wrong request's slot and every subsequent
    /// on-air frame is shifted by one: exactly the permanent desync
    /// `pending_discard` exists to prevent.
    flush_deadline: Option<std::time::Instant>,
    resp_tx: std::sync::mpsc::Sender<Resp>,
    /// This stream's [`Pacing`]: `max_in_flight` caps `pending_discard` (there
    /// can never be more responses owed-but-unmatchable than that side's own
    /// in-flight bound, and capping keeps a permanently-erroring device —
    /// unplugged mid-QSO, every read failing — from growing the counter
    /// without limit and then swallowing good frames if it ever comes back),
    /// and `reply_timeout` bounds both a request's wait and the debt's.
    pacing: Pacing,
}

#[cfg(feature = "ambe-hw")]
impl<Resp> PipelineSide<Resp> {
    fn new(resp_tx: std::sync::mpsc::Sender<Resp>, pacing: Pacing) -> Self {
        PipelineSide {
            outstanding: std::collections::VecDeque::new(),
            pending_discard: 0,
            flush_deadline: None,
            resp_tx,
            pacing,
        }
    }

    /// `true` when the oldest outstanding request has waited past the
    /// pacing's reply timeout.
    fn oldest_timed_out(&self) -> bool {
        self.outstanding
            .front()
            .is_some_and(|t| t.elapsed() > self.pacing.reply_timeout)
    }

    /// Answer the oldest outstanding request on this side with a substituted
    /// value (a per-request timeout, or a transport read error) and record
    /// that the device *still owes* a real response for it — see
    /// `pending_discard`'s doc comment and [`hw_stream_deliver_to_side`].
    fn substitute(&mut self, value: Resp) {
        self.outstanding.pop_front();
        self.pending_discard = (self.pending_discard + 1).min(self.pacing.max_in_flight);
        // Fresh debt gets a fresh clock: any deadline still recorded here
        // belongs to an older debt and must not be allowed to expire this one
        // the instant the pipeline next goes idle.
        self.flush_deadline = None;
        let _ = self.resp_tx.send(value);
    }

    /// Idle-flush step for ONE side: `true` once this side owes nothing —
    /// either because every surplus response has been accounted for, or
    /// because its own deadline passed and the device is never going to send
    /// them. Only ever touches this side's counters.
    fn settle_debt(&mut self, now: std::time::Instant) -> bool {
        if self.pending_discard == 0 {
            self.flush_deadline = None;
            return true;
        }
        let deadline = *self
            .flush_deadline
            .get_or_insert_with(|| now + self.pacing.reply_timeout);
        if now >= deadline {
            self.pending_discard = 0;
            self.flush_deadline = None;
            return true;
        }
        false
    }
}

/// Write one decode request to the device and push its submission time onto
/// the decode side's outstanding queue, or — if the write itself fails —
/// send one silence frame immediately rather than tracking a request that
/// was never actually sent (no `pending_discard` bump: nothing was written,
/// so the device owes nothing for it).
#[cfg(feature = "ambe-hw")]
fn hw_stream_write_decode<T: ambe_thumbdv::Transport>(
    transport: &mut T,
    side: &mut PipelineSide<[i16; 160]>,
    frame: ChannelFrame,
    mode: VocoderMode,
) {
    // A frame of the wrong mode would be written as a channel packet the
    // chip is not configured to read, and the chip would answer with noise
    // rather than an error. Drop it and say so — this is an internal
    // invariant (the session that owns the stream opened it), so reaching
    // here at all is a bug, not a device fault.
    if frame.mode() != mode {
        tracing::warn!(
            expected = mode.as_str(),
            got = frame.mode().as_str(),
            "ambe-hw stream: channel frame does not match the mode this stream was opened for, dropping"
        );
        let _ = side.resp_tx.send([0i16; 160]);
        return;
    }
    let packet = match frame {
        // `channel_in` hard-codes 72 bits (`0x48`), which is what both of
        // these send; the rate word they were configured with is what makes
        // the same packet mean two different things to the chip.
        ChannelFrame::Dstar(bytes) | ChannelFrame::Dmr(bytes) => ambe_thumbdv::channel_in(&bytes),
        ChannelFrame::YsfDn(dn) => crate::ysf::channel_in_dn(dn),
    };
    match transport.send(&packet) {
        Ok(()) => side.outstanding.push_back(std::time::Instant::now()),
        Err(e) => {
            tracing::warn!("ambe-hw stream: decode write failed: {e}, substituting silence");
            let _ = side.resp_tx.send([0i16; 160]);
        }
    }
}

/// Write one encode request to the device and push its submission time onto
/// the encode side's outstanding queue, mirroring
/// [`hw_stream_write_decode`] for the encode direction (iax-2f6b).
#[cfg(feature = "ambe-hw")]
fn hw_stream_write_encode<T: ambe_thumbdv::Transport>(
    transport: &mut T,
    side: &mut PipelineSide<ChannelFrame>,
    pcm: &[i16; 160],
    mode: VocoderMode,
) {
    match transport.send(&ambe_thumbdv::speech_in(pcm)) {
        Ok(()) => side.outstanding.push_back(std::time::Instant::now()),
        Err(e) => {
            tracing::warn!("ambe-hw stream: encode write failed: {e}, substituting a null frame");
            let _ = side.resp_tx.send(null_frame(mode));
        }
    }
}

/// Deliver — or deliberately discard — one framed response packet. The
/// response's own parsed type identifies which side it belongs to: a
/// `Speech` response can only ever be answering a `channel_in` (decode)
/// request, and a `Channel` response can only ever be answering a
/// `speech_in` (encode) request — i.e. the AMBE3000 answers a DECODE request
/// (channel bits in) with a SPEECH-shaped frame (PCM out), and an ENCODE
/// request (speech in) with a CHANNEL-shaped one (AMBE bits out). See
/// `hw_decode_round_trips_through_worker`/`hw_encode_round_trips_through_worker`
/// for the scripted wire bytes that pin exactly this, and
/// [`hw_stream_deliver_to_side`] for the matching rules once the side is
/// known.
///
/// Neither side is touched for a response that identifies as neither kind (a
/// stray control packet, e.g. an unsolicited `Status`/`Ready`, or a parse
/// error): such a packet can never BE the real answer either side's device
/// still owes (an owed answer is always Speech- or Channel-shaped, matching
/// what was actually requested), so discarding it without touching either
/// side's `outstanding`/`pending_discard` is always correct.
#[cfg(feature = "ambe-hw")]
fn hw_stream_deliver_packet(
    pkt: &ambe_thumbdv::RawPacket,
    decode_side: &mut PipelineSide<[i16; 160]>,
    encode_side: &mut PipelineSide<ChannelFrame>,
    mode: VocoderMode,
    stats: &StreamStats,
) {
    use ambe_thumbdv::{Response, parse_response};

    match parse_response(pkt) {
        Ok(Response::Speech(pcm)) => {
            if hw_stream_deliver_to_side(decode_side, pcm, "decode") {
                StreamStats::bump(&stats.decoded);
            }
        }
        Ok(Response::Channel { bits, data }) => {
            // The device reports the bit count it encoded at; this stream
            // knows the count it configured. A disagreement is the "rate
            // lost" condition (§8.4) — the chip's rate configuration went
            // away — and the frame is meaningless, so it is dropped rather
            // than delivered as though it were audio.
            match channel_frame_for(mode, bits, data) {
                Some(frame) => {
                    if hw_stream_deliver_to_side(encode_side, frame, "encode") {
                        StreamStats::bump(&stats.encoded);
                    }
                }
                None => {
                    tracing::warn!(
                        expected = mode.channel_bits(),
                        got = bits,
                        "ambe-hw stream: rate lost — the device encoded at a different rate \
                         than this stream configured, discarding the frame"
                    );
                }
            }
        }
        Ok(other) => {
            tracing::warn!(
                "ambe-hw stream: unexpected response {other:?} (neither Speech nor Channel), \
                 discarding (whichever request it might have answered will time out into a \
                 substituted value)"
            );
        }
        Err(e) => {
            tracing::warn!("ambe-hw stream: response parse error: {e}, discarding the packet");
        }
    }
}

/// Match one already-identified response value **positionally** against
/// `side`'s `outstanding` queue (DVSI responses carry no sequence number;
/// the chip answers requests of one kind in order over the one serial link,
/// so "oldest outstanding of this kind" is always correct).
///
/// Two cases never reach an `outstanding` slot:
///
/// - `pending_discard > 0`: the device owes this side responses for requests
///   already answered with a substituted value. Delivering one now would
///   hand it to the NEXT request's slot and shift every following frame of
///   THIS side by one for the life of the session — the permanent desync
///   spec §1 says a lost response must not cause. Discard and decrement.
/// - nothing outstanding on this side: a stale/unsolicited packet, discarded
///   so it cannot survive into the next transmission.
///
/// Returns `true` when the value was delivered to a request.
#[cfg(feature = "ambe-hw")]
fn hw_stream_deliver_to_side<Resp>(side: &mut PipelineSide<Resp>, value: Resp, kind: &str) -> bool {
    if side.pending_discard > 0 {
        side.pending_discard -= 1;
        tracing::debug!(
            "ambe-hw stream: discarding a surplus {kind} response the device still owed"
        );
        return false;
    }
    if side.outstanding.is_empty() {
        tracing::warn!(
            "ambe-hw stream: {kind} response arrived with nothing outstanding, discarding"
        );
        return false;
    }
    side.outstanding.pop_front();
    let _ = side.resp_tx.send(value);
    true
}

/// One request handed to the pipelined worker over its single request
/// channel — decode and encode share one worker thread and one serial link
/// (§5a: exactly one process/thread may hold the `ThumbDV`), so both kinds of
/// request travel the same channel and are told apart by this tag.
///
/// `Encode`'s payload is boxed for the same reason [`HwReq::Encode`]'s is: a
/// bare `[i16; 160]` (320 bytes) would make this enum ~35x the size of its
/// `Decode` variant (`clippy::large_enum_variant`).
#[cfg(feature = "ambe-hw")]
enum StreamReq {
    Decode(ChannelFrame),
    Encode(Box<[i16; 160]>),
}

/// Write one already-dequeued request, dispatching to the decode or encode
/// side by its tag.
#[cfg(feature = "ambe-hw")]
fn hw_stream_write_req<T: ambe_thumbdv::Transport>(
    transport: &mut T,
    decode_side: &mut PipelineSide<[i16; 160]>,
    encode_side: &mut PipelineSide<ChannelFrame>,
    req: StreamReq,
    mode: VocoderMode,
) {
    match req {
        StreamReq::Decode(frame) => hw_stream_write_decode(transport, decode_side, frame, mode),
        StreamReq::Encode(pcm) => hw_stream_write_encode(transport, encode_side, &pcm, mode),
    }
}

/// The pipelined worker: writes requests as they arrive and reads responses
/// independently, matching them against the correct side's `outstanding`
/// queue by the response's own parsed type (see [`hw_stream_deliver_packet`]).
/// Decode and encode requests share this one thread and one `Transport`
/// (§5a), each with its own bookkeeping (`PipelineSide`) so a lost or late
/// response on one side never shifts the other's queue.
///
/// A device error or a per-request timeout answers exactly the oldest
/// outstanding entry of the affected side(s) with one substituted value and
/// remembers that the device still owes a real response for it
/// (`pending_discard`), so that response is discarded when it finally shows
/// up instead of being delivered against a later request's slot. A lost
/// response therefore costs one frame of audio, not a permanently
/// desynchronized stream.
///
/// Exits as soon as the request channel disconnects (every `HwAmbeStream`
/// clone dropped), even with requests still outstanding: nothing is left to
/// receive their responses either (both `resp_tx`s' `Receiver`s are owned by
/// the same handle), so there is nothing to flush.
#[cfg(feature = "ambe-hw")]
#[allow(clippy::too_many_lines)]
fn hw_stream_worker<T: ambe_thumbdv::Transport>(
    mut transport: T,
    req_rx: &std::sync::mpsc::Receiver<StreamReq>,
    decode_resp_tx: &std::sync::mpsc::Sender<[i16; 160]>,
    encode_resp_tx: &std::sync::mpsc::Sender<ChannelFrame>,
    mode: VocoderMode,
    pacing: Pacing,
    stats: &StreamStats,
) {
    use ambe_thumbdv::{Deframer, Response, parse_response};
    use std::sync::mpsc::{RecvTimeoutError, TryRecvError};

    let mut decode_side = PipelineSide::new(decode_resp_tx.clone(), pacing);
    let mut encode_side = PipelineSide::new(encode_resp_tx.clone(), pacing);
    let mut deframer = Deframer::new();

    loop {
        // 1. Drain and write everything currently queued, without blocking.
        let mut disconnected = false;
        loop {
            match req_rx.try_recv() {
                Ok(req) => {
                    hw_stream_write_req(
                        &mut transport,
                        &mut decode_side,
                        &mut encode_side,
                        req,
                        mode,
                    );
                }
                Err(TryRecvError::Empty) => break,
                Err(TryRecvError::Disconnected) => {
                    disconnected = true;
                    break;
                }
            }
        }
        if disconnected {
            return;
        }

        // 2. Deliver every packet the deframer ALREADY holds before going
        //    anywhere near another blocking read: one serial read routinely
        //    returns bytes spanning several 326-byte Speech packets (the
        //    1024-byte buffer below holds ~3.1 of them), and making packets
        //    2 and 3 each wait out a fresh `recv_some` poll would stall the
        //    consumer for no reason.
        while let Some(pkt) = deframer.next_packet() {
            hw_stream_deliver_packet(&pkt, &mut decode_side, &mut encode_side, mode, stats);
        }

        // 3. Nothing outstanding on either side.
        if decode_side.outstanding.is_empty() && encode_side.outstanding.is_empty() {
            if decode_side.pending_discard > 0 || encode_side.pending_discard > 0 {
                // At least one side's device owes responses that nothing can
                // be matched against any more. Drain and discard them HERE,
                // while the pipeline is idle and bounded by `flush_deadline`,
                // so they can never leak into the next transmission's slots
                // (the next transmission may be a different talker, minutes
                // later, or the other direction entirely).
                let mut buf = [0u8; 1024];
                match transport.recv_some(&mut buf, STREAM_READ_POLL) {
                    Ok(0) => {}
                    Ok(n) => deframer.push(&buf[..n]),
                    Err(_) => {
                        // The link itself is broken, so nothing is going to
                        // discharge either side's debt: write both off (a
                        // transport error is genuinely shared state, unlike
                        // a per-request timeout).
                        decode_side.pending_discard = 0;
                        encode_side.pending_discard = 0;
                    }
                }
                while decode_side.pending_discard > 0 || encode_side.pending_discard > 0 {
                    let Some(pkt) = deframer.next_packet() else {
                        break;
                    };
                    // Route the flushed packet by its own parsed type, same
                    // as the main delivery path — a Speech-shaped packet can
                    // only ever be discharging decode's debt, a
                    // Channel-shaped one only encode's. Anything else
                    // matches neither owed shape and is dropped in place.
                    match parse_response(&pkt) {
                        Ok(Response::Speech(_)) if decode_side.pending_discard > 0 => {
                            decode_side.pending_discard -= 1;
                        }
                        Ok(Response::Channel { .. }) if encode_side.pending_discard > 0 => {
                            encode_side.pending_discard -= 1;
                        }
                        _ => {}
                    }
                }
                // Each side settles on ITS OWN clock — one side's expired
                // deadline may never write off the other's live debt.
                let now = std::time::Instant::now();
                let decode_done = decode_side.settle_debt(now);
                let encode_done = encode_side.settle_debt(now);
                if decode_done && encode_done {
                    // Nothing is owed either way; reset the framing state too
                    // so no partial packet survives into the next
                    // transmission.
                    deframer = Deframer::new();
                }
                continue;
            }
            // Idle-wait for the next submission instead of busy-spinning the
            // worker thread on repeated empty reads.
            match req_rx.recv_timeout(STREAM_IDLE_WAIT) {
                Ok(req) => {
                    hw_stream_write_req(
                        &mut transport,
                        &mut decode_side,
                        &mut encode_side,
                        req,
                        mode,
                    );
                }
                Err(RecvTimeoutError::Timeout) => {}
                Err(RecvTimeoutError::Disconnected) => return,
            }
            continue;
        }

        // 4. Something is outstanding on at least one side: try to read. A
        //    short poll keeps this loop iteration bounded so newly-submitted
        //    frames get written promptly on the next pass; whatever is read
        //    is framed and delivered by step 2 on that same next pass.
        let mut buf = [0u8; 1024];
        match transport.recv_some(&mut buf, STREAM_READ_POLL) {
            Ok(0) => {}
            Ok(n) => {
                deframer.push(&buf[..n]);
                continue;
            }
            Err(e) => {
                // Deliberately does NOT substitute here (iax-2f6b review): a
                // read error is attributable to at most one of the two
                // transactions in flight, but nothing in it says which. The
                // old behaviour substituted on BOTH sides, so one transient
                // USB hiccup put an all-zero AMBE frame ON THE AIR for an
                // encode request the device was about to answer correctly —
                // and then swallowed that real answer as `pending_discard`
                // debt when it arrived. Step 5 below substitutes for whichever
                // side has actually blown its reply timeout, which keeps the
                // cost with the direction that really lost a response. The
                // sleep is what keeps a persistently failing transport from
                // hot-spinning this thread (`recv_some` returns its error
                // immediately, without waiting out its poll).
                tracing::warn!(
                    "ambe-hw stream: read failed: {e}, leaving it to the per-request timeout to \
                     decide which side (if any) lost a response"
                );
                std::thread::sleep(STREAM_READ_POLL);
            }
        }

        // 5. Read poll came back empty: age out either side's oldest
        //    outstanding request if it has waited longer than a healthy
        //    round trip. Independent per side — in the half-duplex steady
        //    state at most one side is ever non-empty, but nothing here
        //    assumes that.
        if decode_side.oldest_timed_out() {
            tracing::warn!("ambe-hw stream: decode response timeout, substituting silence");
            StreamStats::bump(&stats.decode_timeouts);
            decode_side.substitute([0i16; 160]);
        }
        if encode_side.oldest_timed_out() {
            tracing::warn!("ambe-hw stream: encode response timeout, substituting a null frame");
            StreamStats::bump(&stats.encode_timeouts);
            encode_side.substitute(null_frame(mode));
        }
    }
}

/// `AmbeStream` backed by a `ThumbDV` dongle's pipelined worker. Like
/// `HwAmbe`, owns only channels to the worker thread — no serial/USB I/O
/// ever runs on the caller's (audio) thread.
///
/// `in_flight` is tracked entirely on this handle, incremented the moment a
/// frame is accepted onto the request channel and decremented the moment
/// `poll_decoded` returns one back — not by asking the worker — so the
/// [`AMBE_STREAM_MAX_IN_FLIGHT`] check in `submit_decode` is synchronous and
/// race-free with respect to the worker's own progress.
#[cfg(feature = "ambe-hw")]
pub(crate) struct HwAmbeStream {
    req_tx: std::sync::mpsc::Sender<StreamReq>,
    resp_rx_decode: std::sync::mpsc::Receiver<[i16; 160]>,
    resp_rx_encode: std::sync::mpsc::Receiver<ChannelFrame>,
    in_flight: usize,
    in_flight_encode: usize,
    pacing: Pacing,
    stats: std::sync::Arc<StreamStats>,
}

#[cfg(feature = "ambe-hw")]
impl AmbeStream for HwAmbeStream {
    fn submit_decode(&mut self, frame: ChannelFrame) {
        if self.in_flight >= self.pacing.max_in_flight {
            tracing::warn!(
                "ambe-hw stream: pipeline full ({} in flight), dropping newest frame",
                self.pacing.max_in_flight
            );
            StreamStats::bump(&self.stats.dropped_full);
            return;
        }
        // If the worker is gone the frame simply never gets a reply; no
        // point tracking it as in-flight (poll_decoded would wait forever).
        if self.req_tx.send(StreamReq::Decode(frame)).is_ok() {
            self.in_flight += 1;
        }
    }

    fn poll_decoded(&mut self) -> Option<[i16; 160]> {
        match self.resp_rx_decode.try_recv() {
            Ok(pcm) => {
                self.in_flight = self.in_flight.saturating_sub(1);
                Some(pcm)
            }
            Err(std::sync::mpsc::TryRecvError::Empty) => None,
            Err(std::sync::mpsc::TryRecvError::Disconnected) => {
                // The worker thread is GONE — it returned, or it panicked
                // somewhere inside the transport/deframer. Nothing will ever
                // answer the outstanding requests, so zero the counter:
                // otherwise `in_flight()` stays pinned above zero forever and
                // any `while in_flight() > 0` drain spins on a `None` that
                // can never change (iax-239a: a wedged or dead device must
                // surface as an error, never a hang).
                if self.in_flight > 0 {
                    tracing::warn!(
                        "ambe-hw stream: worker gone, abandoning {} in-flight decode frame(s)",
                        self.in_flight
                    );
                    self.in_flight = 0;
                }
                None
            }
        }
    }

    fn in_flight(&self) -> usize {
        self.in_flight
    }

    fn submit_encode(&mut self, pcm: [i16; 160]) {
        if self.in_flight_encode >= self.pacing.max_in_flight {
            tracing::warn!(
                "ambe-hw stream: encode pipeline full ({} in flight), dropping newest frame",
                self.pacing.max_in_flight
            );
            StreamStats::bump(&self.stats.dropped_full);
            return;
        }
        if self.req_tx.send(StreamReq::Encode(Box::new(pcm))).is_ok() {
            self.in_flight_encode += 1;
        } else {
            // The worker is gone (panicked, or the port was yanked). Nothing
            // will ever answer, so the frame is simply lost — say so rather
            // than silently swallowing every mic frame handed to us from here
            // on (iax-239a: a dead device surfaces as an error, never as
            // silence).
            tracing::warn!(
                "ambe-hw stream: worker gone, discarding a mic frame that can never be encoded"
            );
        }
    }

    fn poll_encoded(&mut self) -> Option<ChannelFrame> {
        match self.resp_rx_encode.try_recv() {
            Ok(frame) => {
                self.in_flight_encode = self.in_flight_encode.saturating_sub(1);
                Some(frame)
            }
            Err(std::sync::mpsc::TryRecvError::Empty) => None,
            Err(std::sync::mpsc::TryRecvError::Disconnected) => {
                if self.in_flight_encode > 0 {
                    tracing::warn!(
                        "ambe-hw stream: worker gone, abandoning {} in-flight encode frame(s)",
                        self.in_flight_encode
                    );
                    self.in_flight_encode = 0;
                }
                None
            }
        }
    }

    fn in_flight_encoded(&self) -> usize {
        self.in_flight_encode
    }

    fn max_in_flight(&self) -> usize {
        self.pacing.max_in_flight
    }

    fn counters(&self) -> Option<StreamCounters> {
        Some(self.stats.snapshot())
    }
}

/// Initialize `transport` and spawn the pipelined worker, returning both
/// the [`HwAmbeStream`] handle and the worker's `JoinHandle` — the handle is
/// `pub(crate)` (needed by tests, which verify clean shutdown by joining
/// it); production callers go through [`open_hw_stream_with`], which
/// discards it (matching [`open_hw_with`]'s fire-and-forget worker thread).
#[cfg(feature = "ambe-hw")]
pub(crate) fn open_hw_stream_with_handle<T: ambe_thumbdv::Transport + Send + 'static>(
    transport: T,
    mode: VocoderMode,
    family: ambe_thumbdv::StickFamily,
) -> Result<(HwAmbeStream, std::thread::JoinHandle<()>), ambe_thumbdv::DeviceError> {
    open_hw_stream_for_chip(transport, mode, StreamChip::Ambe3000, family)
}

/// [`open_hw_stream_with_handle`] for a given chip and stick family: its
/// PRODID is what the init handshake accepts, its [`Pacing`] bounds the
/// stream, and the family picks the rate command ([`rate_command`]).
#[cfg(feature = "ambe-hw")]
pub(crate) fn open_hw_stream_for_chip<T: ambe_thumbdv::Transport + Send + 'static>(
    mut transport: T,
    mode: VocoderMode,
    chip: StreamChip,
    family: ambe_thumbdv::StickFamily,
) -> Result<(HwAmbeStream, std::thread::JoinHandle<()>), ambe_thumbdv::DeviceError> {
    hw_stream_init(&mut transport, mode, chip, family)?;
    let pacing = chip.pacing();
    let stats = std::sync::Arc::new(StreamStats::default());
    let (req_tx, req_rx) = std::sync::mpsc::channel::<StreamReq>();
    let (decode_resp_tx, resp_rx_decode) = std::sync::mpsc::channel::<[i16; 160]>();
    let (encode_resp_tx, resp_rx_encode) = std::sync::mpsc::channel::<ChannelFrame>();
    let worker_stats = std::sync::Arc::clone(&stats);
    let handle = std::thread::spawn(move || {
        hw_stream_worker(
            transport,
            &req_rx,
            &decode_resp_tx,
            &encode_resp_tx,
            mode,
            pacing,
            &worker_stats,
        );
    });
    Ok((
        HwAmbeStream {
            req_tx,
            resp_rx_decode,
            resp_rx_encode,
            in_flight: 0,
            in_flight_encode: 0,
            pacing,
            stats,
        },
        handle,
    ))
}

#[cfg(feature = "ambe-hw")]
impl HwAmbeStream {
    /// The counters this stream shares with its worker.
    pub(crate) fn stats(&self) -> std::sync::Arc<StreamStats> {
        std::sync::Arc::clone(&self.stats)
    }
}

/// Open a pipelined [`AmbeStream`] against a raw `ThumbDV` transport.
///
/// Unlike [`open_hw_with`] (which takes an already-initialized
/// [`ambe_thumbdv::ThumbDv`]), this takes the raw transport directly and
/// performs its own copy of the init cookbook ([`hw_stream_init`]) before
/// starting the pipelined worker — see this module's "Hardware backend,
/// pipelined path" comment for why that duplication is necessary and
/// sanctioned (zero changes needed in `ambe-thumbdv` itself).
///
/// # Errors
/// Returns the [`ambe_thumbdv::DeviceError`] from the init handshake if it
/// fails (wrong device, protocol error, timeout, I/O error).
#[cfg(feature = "ambe-hw")]
pub fn open_hw_stream_with<T: ambe_thumbdv::Transport + Send + 'static>(
    transport: T,
    mode: VocoderMode,
) -> Result<Box<dyn AmbeStream>, ambe_thumbdv::DeviceError> {
    open_hw_stream_for(transport, mode, ambe_thumbdv::StickFamily::Dvsi)
}

/// [`open_hw_stream_with`] for a stick of a known `family`: a xombe stick
/// gets `RATET 34` for System Fusion and NXDN (see [`rate_command`]).
///
/// # Errors
/// As [`open_hw_stream_with`].
#[cfg(feature = "ambe-hw")]
pub fn open_hw_stream_for<T: ambe_thumbdv::Transport + Send + 'static>(
    transport: T,
    mode: VocoderMode,
    family: ambe_thumbdv::StickFamily,
) -> Result<Box<dyn AmbeStream>, ambe_thumbdv::DeviceError> {
    let (stream, _worker) = open_hw_stream_with_handle(transport, mode, family)?;
    Ok(Box::new(stream))
}

// ---------------------------------------------------------------------
// Shared test scaffolding for every `ambe-hw` test module below. Two
// process-global exclusions live here rather than inside one submodule,
// because `hw_tests`, `hw_hardware_tests` and `thumbdv_failure_tests` all
// compile into the SAME test binary and `cargo test` runs a binary's tests
// on N threads by default:
//
// - `hardware_lock()`: only one process (let alone one thread) may hold the
//   real ThumbDV. Every test that opens it — or that deliberately holds the
//   port to make something else fail — takes this for its whole body.
// - `env_lock()`: `IAX_THUMBDV_PORT` is process-global mutable state.
// ---------------------------------------------------------------------

#[cfg(all(test, feature = "ambe-hw"))]
pub(crate) mod test_support {
    use std::sync::{Mutex, MutexGuard, PoisonError};
    use std::time::Duration;

    /// How long to let a just-dropped `HwAmbeStream`'s worker actually close
    /// the serial fd before the next test may open it. Dropping the handle
    /// only closes `req_tx`; the worker notices on its next loop pass, up to
    /// `STREAM_IDLE_WAIT` (20 ms) later, and only then drops the transport.
    /// Without this settle the next test's open races a port that is still
    /// held and fails spuriously.
    const PORT_SETTLE: Duration = Duration::from_millis(40);

    /// Held for the whole body of any test that touches the real dongle. Its
    /// `Drop` settles first (see [`PORT_SETTLE`]) so the port is genuinely
    /// closed by the time the next waiter wakes.
    pub(crate) struct HardwareGuard(Option<MutexGuard<'static, ()>>);

    impl Drop for HardwareGuard {
        fn drop(&mut self) {
            std::thread::sleep(PORT_SETTLE);
            drop(self.0.take());
        }
    }

    /// Serializes every hardware-touching test in this binary.
    /// `unwrap_or_else(PoisonError::into_inner)` recovers from a prior test
    /// panicking while holding it — mutual exclusion is all that is wanted
    /// here, and there is no data to be poisoned.
    pub(crate) fn hardware_lock() -> HardwareGuard {
        static LOCK: Mutex<()> = Mutex::new(());
        HardwareGuard(Some(LOCK.lock().unwrap_or_else(PoisonError::into_inner)))
    }

    /// Serializes every test that sets/reads `IAX_THUMBDV_PORT` (mirrors
    /// `codec2.rs`'s `IAX_CODEC2_PATH` precedent).
    pub(crate) fn env_lock() -> MutexGuard<'static, ()> {
        static LOCK: Mutex<()> = Mutex::new(());
        LOCK.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// `true` (and, on stderr, why) when a test may actually touch hardware:
    /// the single `IAX_THUMBDV_TESTS=1` gate spec §5 requires, so a machine
    /// with no dongle — and plain CI — stays green.
    /// The trust list a hardware-gated test runs with: whatever the
    /// operator exported in `ASTAR_VOCODER_SERIALS`. Never a serial baked
    /// into the source.
    pub(crate) fn hardware_trust() -> super::VocoderTrust {
        super::VocoderTrust::from_env()
    }

    pub(crate) fn hardware_opted_in() -> bool {
        if std::env::var("IAX_THUMBDV_TESTS").ok().as_deref() == Some("1") {
            return true;
        }
        eprintln!(
            "skipping hardware ThumbDV test (set IAX_THUMBDV_TESTS=1 with a real dongle attached)"
        );
        false
    }

    /// Runs `f` with `IAX_THUMBDV_PORT` pinned to a path the VID/PID scan can
    /// never return, so any code under test takes its "no candidate ports"
    /// path and physically opens NOTHING. This is what lets the strict
    /// no-fallback tests assert against real entry points without going
    /// anywhere near the dongle.
    pub(crate) fn with_no_thumbdv<R>(f: impl FnOnce() -> R) -> R {
        let _guard = env_lock();
        // SAFETY: serialized by `env_lock`; no other thread reads or writes
        // `IAX_THUMBDV_PORT` while the guard is held.
        unsafe {
            std::env::set_var("IAX_THUMBDV_PORT", "/dev/cu.usbserial-NOSUCHDEVICE");
        }
        let out = f();
        // SAFETY: same serialization as the `set_var` above.
        unsafe {
            std::env::remove_var("IAX_THUMBDV_PORT");
        }
        out
    }
}

// ---------------------------------------------------------------------
// Hardware backend tests: ThumbDV worker thread, driven via MockTransport.
// ---------------------------------------------------------------------

#[cfg(all(test, feature = "ambe-hw"))]
mod hw_tests {
    use super::test_support::with_no_thumbdv;
    use super::{
        AmbeBackend, AmbeStream, AmbeVoice, ChannelFrame, NULL_AMBE_FRAME, VocoderMode,
        VocoderTrust, channel_frame_for, open_ambe, open_ambe_stream, open_hw_stream_with,
        open_hw_stream_with_handle, open_hw_with, rate_command,
    };
    use ambe_thumbdv::{
        DeviceError, MockTransport, StickFamily, ThumbDv, channel_in, dcmode_off, ecmode_off,
        gain_zero, init_encdec, prodid_query, ratep_dstar, reset, speech_in,
    };
    use std::time::{Duration, Instant};

    fn hex(s: &str) -> Vec<u8> {
        s.split_whitespace()
            .map(|b| u8::from_str_radix(b, 16).unwrap())
            .collect()
    }

    /// One complete Speech response packet with every sample set to `value`
    /// — matches the wire format `hw_decode_round_trips_through_worker`
    /// already pins (`61 01 42 02 00 A0` header + 160 big-endian samples).
    fn speech_response(value: i16) -> Vec<u8> {
        let mut r = hex("61 01 42 02 00 A0");
        for _ in 0..160 {
            r.extend_from_slice(&value.to_be_bytes());
        }
        r
    }

    /// One complete Channel response packet carrying `frame` — matches the
    /// wire format `hw_encode_round_trips_through_worker` already pins
    /// (`61 00 0B 01 01 48` header + 9 raw bytes).
    fn channel_response(frame: [u8; 9]) -> Vec<u8> {
        let mut r = hex("61 00 0B 01 01 48");
        r.extend_from_slice(&frame);
        r
    }

    /// Busy-poll `poll_decoded` (it's non-blocking and the worker replies on
    /// its own thread) up to `timeout`, matching this file's existing
    /// "no sleep-then-assert" convention for latency-sensitive waits.
    fn poll_until<S: AmbeStream + ?Sized>(stream: &mut S, timeout: Duration) -> Option<[i16; 160]> {
        let deadline = Instant::now() + timeout;
        loop {
            if let Some(pcm) = stream.poll_decoded() {
                return Some(pcm);
            }
            if Instant::now() >= deadline {
                return None;
            }
            std::thread::yield_now();
        }
    }

    /// Same as [`poll_until`] but for the encode side's `poll_encoded`.
    fn poll_encoded_until<S: AmbeStream + ?Sized>(
        stream: &mut S,
        timeout: Duration,
    ) -> Option<ChannelFrame> {
        let deadline = Instant::now() + timeout;
        loop {
            if let Some(frame) = stream.poll_encoded() {
                return Some(frame);
            }
            if Instant::now() >= deadline {
                return None;
            }
            std::thread::yield_now();
        }
    }

    /// Join a worker thread with a bound, so a hung/leaked worker fails the
    /// test loudly instead of hanging the whole suite.
    fn join_with_timeout(handle: std::thread::JoinHandle<()>, timeout: Duration) -> bool {
        let (done_tx, done_rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let result = handle.join();
            let _ = done_tx.send(result.is_ok());
        });
        done_rx.recv_timeout(timeout) == Ok(true)
    }

    /// Scripts the `ThumbDv::init_with` cookbook exchange (§8.1) on a
    /// `MockTransport` — mirrors ambe-thumbdv's own `device.rs` test
    /// fixture (`scripted_init`), which isn't exported for reuse here.
    fn scripted_init() -> MockTransport {
        scripted_init_mode(VocoderMode::Dstar)
    }

    /// [`scripted_init`] for an explicit mode: the rate word is the only
    /// step of the cookbook that differs between them.
    fn scripted_init_mode(mode: VocoderMode) -> MockTransport {
        let mut m = MockTransport::new();
        m.expect(reset(), vec![hex("61 00 01 00 39")]);
        let mut prod = hex("61 00 0B 00 30");
        prod.extend_from_slice(b"AMBE3000R\0");
        m.expect(prodid_query(), vec![prod]);
        let mut ver = hex("61 00 07 00 31");
        ver.extend_from_slice(b"V120A\0");
        m.expect(ambe_thumbdv::packet::verstring_query(), vec![ver]);
        let ratep = match mode {
            VocoderMode::Dstar => ratep_dstar(),
            VocoderMode::YsfDn => crate::ysf::ratep_dn(),
            VocoderMode::Dmr => crate::dmr::ratep_dmr(),
        };
        m.expect(ratep, vec![hex("61 00 02 00 0A 00")]);
        m.expect(init_encdec(), vec![hex("61 00 02 00 0B 00")]);
        m.expect(ecmode_off(), vec![hex("61 00 02 00 05 00")]);
        m.expect(dcmode_off(), vec![hex("61 00 02 00 06 00")]);
        m.expect(gain_zero(), vec![hex("61 00 02 00 4B 00")]);
        m
    }

    /// A xombe stick's reply: the usual packet with its length raised by 2
    /// and a `2F` + XOR tail appended (XOR over bytes `1..`, length included).
    fn with_parity(mut reply: Vec<u8>) -> Vec<u8> {
        let len = u16::from_be_bytes([reply[1], reply[2]]) + 2;
        reply[1..3].copy_from_slice(&len.to_be_bytes());
        reply.push(0x2F);
        let x = reply[1..].iter().fold(0u8, |a, b| a ^ b);
        reply.push(x);
        reply
    }

    fn xombe_prefix(prodid: &[u8]) -> MockTransport {
        let mut m = MockTransport::new();
        m.expect(reset(), vec![with_parity(hex("61 00 01 00 39"))]);
        let mut prod = hex("61 00 0B 00 30");
        prod.extend_from_slice(prodid);
        prod.push(0);
        m.expect(prodid_query(), vec![with_parity(prod)]);
        let mut ver = hex("61 00 31 00 31");
        ver.extend_from_slice(b"V120.E100.XXXX.C106.G514.R009.B0010411.C0020208\0");
        m.expect(
            ambe_thumbdv::packet::verstring_query(),
            vec![with_parity(ver)],
        );
        m
    }

    fn scripted_xombe_init(mode: VocoderMode) -> MockTransport {
        let mut m = xombe_prefix(b"AMBE3000R");
        let rate = rate_command(mode, StickFamily::Xombe);
        m.expect(
            rate.packet,
            vec![with_parity(vec![0x61, 0, 2, 0, rate.field, 0])],
        );
        m.expect(init_encdec(), vec![with_parity(hex("61 00 02 00 0B 00"))]);
        m.expect(ecmode_off(), vec![with_parity(hex("61 00 02 00 05 00"))]);
        m.expect(dcmode_off(), vec![with_parity(hex("61 00 02 00 06 00"))]);
        m.expect(gain_zero(), vec![with_parity(hex("61 00 02 00 4B 00"))]);
        m
    }

    #[test]
    fn a_xombe_stick_gets_ratet_34_for_system_fusion() {
        let (stream, handle) = open_hw_stream_with_handle(
            scripted_xombe_init(VocoderMode::YsfDn),
            VocoderMode::YsfDn,
            StickFamily::Xombe,
        )
        .expect("xombe init with RATET 34");
        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(2)));
    }

    #[test]
    fn a_dvsi_stick_still_gets_ratep_for_system_fusion() {
        let (stream, handle) = open_hw_stream_with_handle(
            scripted_init_mode(VocoderMode::YsfDn),
            VocoderMode::YsfDn,
            StickFamily::Dvsi,
        )
        .expect("dvsi init with RATEP");
        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(2)));
    }

    #[test]
    fn a_xombe_stick_gets_the_same_ratep_as_a_dvstick_for_dstar_and_dmr() {
        for mode in [VocoderMode::Dstar, VocoderMode::Dmr] {
            assert_eq!(
                rate_command(mode, StickFamily::Xombe),
                rate_command(mode, StickFamily::Dvsi)
            );
        }
        assert_ne!(
            rate_command(VocoderMode::YsfDn, StickFamily::Xombe),
            rate_command(VocoderMode::YsfDn, StickFamily::Dvsi)
        );
    }

    #[test]
    fn a_xombe_round_trip_parses_through_parity_tails() {
        // System Fusion DN: 49-bit channel packets (length field 0x09).
        let mut mock = scripted_xombe_init(VocoderMode::YsfDn);
        let frame = crate::ysf::DnFrame::from_bytes([0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC, 0x00]);
        mock.expect(
            crate::ysf::channel_in_dn(frame),
            vec![with_parity(speech_response(500))],
        );
        let mut resp = hex("61 00 09 01 01 31");
        resp.extend_from_slice(&[0x5A; 7]);
        mock.expect(
            ambe_thumbdv::speech_in(&[0i16; 160]),
            vec![with_parity(resp)],
        );
        let (mut stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::YsfDn, StickFamily::Xombe).unwrap();
        stream.submit_decode(ChannelFrame::YsfDn(frame));
        let pcm = poll_until(&mut stream, Duration::from_secs(2)).expect("decode");
        assert!(pcm.iter().all(|&s| s == 500));
        stream.submit_encode([0i16; 160]);
        let enc = poll_encoded_until(&mut stream, Duration::from_secs(2)).expect("encode");
        assert_eq!(
            enc,
            ChannelFrame::YsfDn(crate::ysf::dn_frame_from_channel(&[0x5A; 7]))
        );
        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(2)));

        // D-Star: 72-bit channel packets.
        let mut mock = scripted_xombe_init(VocoderMode::Dstar);
        mock.expect(
            channel_in(&[0x11; 9]),
            vec![with_parity(speech_response(500))],
        );
        mock.expect(
            ambe_thumbdv::speech_in(&[0i16; 160]),
            vec![with_parity(channel_response([0x22; 9]))],
        );
        let (mut stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::Dstar, StickFamily::Xombe).unwrap();
        stream.submit_decode(ChannelFrame::Dstar([0x11; 9]));
        let pcm = poll_until(&mut stream, Duration::from_secs(2)).expect("decode");
        assert!(pcm.iter().all(|&s| s == 500));
        stream.submit_encode([0i16; 160]);
        let enc = poll_encoded_until(&mut stream, Duration::from_secs(2)).expect("encode");
        assert_eq!(enc, ChannelFrame::Dstar([0x22; 9]));
        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(2)));
    }

    #[test]
    fn a_xombe_3003_build_is_refused_at_init() {
        // Nothing past the version-less PRODID is scripted: a rate packet
        // would panic the mock.
        let mut m = MockTransport::new();
        m.expect(reset(), vec![with_parity(hex("61 00 01 00 39"))]);
        let mut prod = hex("61 00 0B 00 30");
        prod.extend_from_slice(b"AMBE3003\0\0");
        m.expect(prodid_query(), vec![with_parity(prod)]);
        let err = open_hw_stream_with_handle(m, VocoderMode::YsfDn, StickFamily::Xombe)
            .map(|_| ())
            .unwrap_err();
        match err {
            DeviceError::WrongDevice(m) => assert!(m.contains("AMBE3003"), "{m}"),
            other => panic!("expected WrongDevice, got {other:?}"),
        }
    }

    #[test]
    fn hw_decode_round_trips_through_worker() {
        let mut mock = scripted_init();
        let frame = [0u8; 9];
        let mut resp = hex("61 01 42 02 00 A0");
        for _ in 0..160 {
            resp.extend_from_slice(&1234i16.to_be_bytes());
        }
        mock.expect(channel_in(&frame), vec![resp]);

        let dv = ThumbDv::init_with(mock).unwrap();
        let mut hw = open_hw_with(dv);
        let out = hw.decode(&frame);
        assert_eq!(out.len(), 160);
        assert_eq!(out, [1234i16; 160]);
    }

    #[test]
    fn hw_encode_round_trips_through_worker() {
        let mut mock = scripted_init();
        let pcm = [777i16; 160];
        let mut resp = hex("61 00 0B 01 01 48");
        resp.extend_from_slice(&[0x5Au8; 9]);
        mock.expect(speech_in(&pcm), vec![resp]);

        let dv = ThumbDv::init_with(mock).unwrap();
        let mut hw = open_hw_with(dv);
        let out = hw.encode(&pcm);
        assert_eq!(out, [0x5Au8; 9]);
    }

    #[test]
    fn hw_worker_error_returns_silence_not_hang() {
        let mut mock = scripted_init();
        let frame = [0u8; 9];
        // Respond to the channel_in request with a control Ready packet
        // instead of the expected Speech response: decode_frame() surfaces
        // this as DeviceError::Protocol, which the worker must translate
        // into silence rather than propagating a hang or a panic to the
        // audio thread.
        mock.expect(channel_in(&frame), vec![hex("61 00 01 00 39")]);

        let dv = ThumbDv::init_with(mock).unwrap();
        let mut hw = open_hw_with(dv);
        let t0 = std::time::Instant::now();
        let out = hw.decode(&frame);
        assert_eq!(out, [0i16; 160]);
        assert!(
            t0.elapsed() < std::time::Duration::from_secs(1),
            "decode() must not hang on a worker error"
        );
    }

    #[test]
    fn open_ambe_strict_hardware_never_silently_substitutes_soft() {
        // Regression test (whole-branch review finding 3, IMPORTANT):
        // `open_ambe` used to fall through to `Soft` on `detect()` failure
        // even for an explicit `Some(Hardware)` request — silently handing
        // an operator who asked for hardware a different backend, with no
        // indication anything changed. This must never happen.
        //
        // `with_no_thumbdv` pins `IAX_THUMBDV_PORT` at a path the VID/PID
        // scan can never return, so this runs the strict-failure path
        // deterministically and — critically — opens NO serial device at
        // all, whether or not a real dongle happens to be attached to the
        // machine running the suite (this repo's rule: never open the
        // ThumbDV outside a task that says to). Without that pin the
        // assertion went vacuous on a dongle-equipped machine, since
        // `Some(Hardware)` also satisfies `assert_ne!(.., Some(Soft))`.
        let result = with_no_thumbdv(|| {
            open_ambe(
                Some(AmbeBackend::Hardware),
                &VocoderTrust::new(["TESTSER1"]),
            )
            .map(|(_, b)| b)
        });
        assert_eq!(
            result, None,
            "an explicit Hardware preference with no hardware available must return None, never \
             a silently substituted Soft backend"
        );
    }

    #[test]
    fn open_ambe_stream_strict_hardware_never_silently_substitutes_soft() {
        // Streaming counterpart of `open_ambe_strict_hardware_never_silently_
        // substitutes_soft` above: same contract, same reasoning, just
        // exercised through `open_ambe_stream`'s own candidate-port scan
        // instead of `ambe_thumbdv::detect()`.
        let result = with_no_thumbdv(|| {
            open_ambe_stream(
                Some(AmbeBackend::Hardware),
                VocoderMode::Dstar,
                &VocoderTrust::new(["TESTSER1"]),
            )
            .map(|(_, b)| b)
        });
        assert_eq!(
            result, None,
            "an explicit Hardware preference with no hardware available must return None, never \
             a silently substituted Soft backend"
        );
    }

    // -------------------------------------------------------------------
    // Pipelined AmbeStream tests (iax-b3e7 M0).
    // -------------------------------------------------------------------

    // -------------------------------------------------------------------
    // Vocoder modes (astar-e7b3 §2). A ThumbDV is told its rate parameters
    // once and never again, so the mode a stream is opened for decides what
    // every channel packet afterwards MEANS to the chip. Getting it wrong is
    // silent: the chip answers with confident noise, not an error.
    // -------------------------------------------------------------------

    #[test]
    fn a_ysf_stream_initializes_the_chip_for_half_rate_not_dstar() {
        // `scripted_init_mode` scripts `ratep_dn()`, and `MockTransport`
        // panics on any send that is not the one it expects next. Init runs
        // on THIS thread (before the worker is spawned), so sending
        // `ratep_dstar()` here would fail the test rather than quietly
        // wedging a background thread.
        let mock = scripted_init_mode(VocoderMode::YsfDn);
        let (stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::YsfDn, ambe_thumbdv::StickFamily::Dvsi)
                .expect("the YSF init cookbook must complete");
        drop(stream);
        assert!(
            join_with_timeout(handle, Duration::from_secs(2)),
            "worker must exit once the handle is dropped"
        );
    }

    #[test]
    fn a_ysf_stream_sends_a_49_bit_channel_packet_not_a_72_bit_one() {
        // The whole point of the mode: `channel_in_dn` writes 0x31 (49 bits)
        // where `channel_in` writes 0x48 (72). If the worker built the
        // D-Star packet the mock would panic, the worker would die, and no
        // PCM would ever come back — so a successful round trip IS the
        // assertion that the right packet went out.
        let mut mock = scripted_init_mode(VocoderMode::YsfDn);
        let frame = crate::ysf::DnFrame::from_bytes([0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC, 0x00]);
        mock.expect(crate::ysf::channel_in_dn(frame), vec![speech_response(777)]);

        let (mut stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::YsfDn, ambe_thumbdv::StickFamily::Dvsi)
                .expect("YSF init");
        stream.submit_decode(frame.into());
        let pcm =
            poll_until(&mut stream, Duration::from_secs(2)).expect("the decoded frame must return");
        assert_eq!(pcm[0], 777, "the worker must return the scripted PCM");
        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(2)));
    }

    #[test]
    fn a_frame_of_the_wrong_mode_is_dropped_and_never_written() {
        // A D-Star frame reaching a YSF stream is an internal bug, not a
        // device fault. It must never be written — the chip is configured
        // for half rate and would answer 72 bits of D-Star with noise. No
        // expectation is scripted past the init, so any write at all panics
        // the worker; the substituted silence proves the caller is answered
        // rather than left waiting forever.
        let mock = scripted_init_mode(VocoderMode::YsfDn);
        let (mut stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::YsfDn, ambe_thumbdv::StickFamily::Dvsi)
                .expect("YSF init");
        stream.submit_decode(ChannelFrame::Dstar([0x11; 9]));
        let pcm = poll_until(&mut stream, Duration::from_secs(2))
            .expect("a dropped frame must still answer its caller, or the pipeline stalls");
        assert_eq!(
            pcm, [0i16; 160],
            "a mode mismatch is answered with silence, not the wrong vocoder's noise"
        );
        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(2)));
    }

    /// A YSF stream encodes, and the frame comes back at 49 bits.
    ///
    /// This test used to assert the opposite. `vendor/ambe-thumbdv`'s
    /// `parse_channel` rejected any bit count but 0x48 as "rate lost", so a
    /// half-rate encode reply was discarded, the request timed out, and the
    /// substituted value was a D-STAR null codeword — the wrong vocoder's
    /// noise on a YSF link. That check now lives in the caller that knows
    /// which rate it configured, which is what makes this reachable.
    #[test]
    fn a_ysf_stream_encodes_at_half_rate() {
        let mut mock = scripted_init_mode(VocoderMode::YsfDn);
        // Length counts the payload after it: field + count + 7 data = 9.
        let mut resp = hex("61 00 09 01 01 31");
        resp.extend_from_slice(&[0x5A; 7]);
        mock.expect(ambe_thumbdv::speech_in(&[0i16; 160]), vec![resp]);

        let (mut stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::YsfDn, ambe_thumbdv::StickFamily::Dvsi)
                .expect("YSF init");
        stream.submit_encode([0i16; 160]);
        assert_eq!(stream.in_flight_encoded(), 1, "the request must be tracked");

        let frame = poll_encoded_until(&mut stream, Duration::from_secs(2))
            .expect("the encoded frame must come back");
        assert_eq!(
            frame,
            ChannelFrame::YsfDn(crate::ysf::dn_frame_from_channel(&[0x5A; 7])),
            "a 49-bit reply is a DN frame -- in the codec's LOGICAL bit order, not the \
             AMBE-3000's wire order, which is what `dn_frame_from_channel` undoes. This \
             assertion used to wrap the wire bytes raw; see \
             `an_encoded_frame_goes_back_to_the_chip_bit_for_bit` for why that garbled \
             every transmission"
        );
        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(2)));
    }

    /// The 49 bits that came off the chip must be the 49 bits that go back
    /// to it.
    ///
    /// The AMBE-3000 emits a channel frame in the CHIP's bit order, and
    /// [`crate::ysf::channel_in_dn`] puts a `DnFrame` back on the wire by
    /// applying the logical -> chip permutation. So the encode side owes the
    /// inverse, [`crate::ysf::dn_frame_from_channel`]. Without it the bytes
    /// handed to `pack_dn` are the chip's order mislabelled as logical, the
    /// permutation is applied a second time on the way back in, and 48 of
    /// the 49 bits land somewhere else. RECEIVE stays clean because that
    /// direction never lost its permutation -- which is exactly what made
    /// this look like a transmit-only fault.
    #[test]
    fn an_encoded_frame_goes_back_to_the_chip_bit_for_bit() {
        use astar_ysf::DataType;

        const WIRE: [u8; 7] = [0xA0, 0x2C, 0xC6, 0x70, 0x90, 0xE4, 0x00];

        let mut mock = scripted_init_mode(VocoderMode::YsfDn);
        let mut resp = hex("61 00 09 01 01 31");
        resp.extend_from_slice(&WIRE);
        mock.expect(ambe_thumbdv::speech_in(&[0i16; 160]), vec![resp]);

        let (mut stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::YsfDn, ambe_thumbdv::StickFamily::Dvsi)
                .expect("YSF init");
        stream.submit_encode([0i16; 160]);
        let frame = poll_encoded_until(&mut stream, Duration::from_secs(2))
            .expect("the encoded frame must come back");
        let ChannelFrame::YsfDn(dn) = frame else {
            panic!("a YSF stream must never produce a D-Star frame");
        };

        // What the TX path puts on the air, then what any YSF receiver --
        // ours, a parrot's echo, a Yaesu radio -- hands back to a chip.
        let mut payload = [0u8; crate::ysf::PAYLOAD_LEN];
        let voice = [dn; crate::ysf::FRAMES_PER_PAYLOAD];
        crate::ysf::pack_dn(DataType::VDMode2, &voice, &mut payload).expect("pack");
        let back = crate::ysf::unpack_dn(DataType::VDMode2, &payload).expect("unpack");
        let packet = crate::ysf::channel_in_dn(back[0]);

        assert_eq!(
            &packet[6..],
            &WIRE[..],
            "the chip was sent {:02X?} but emitted {:02X?}: the encode side is not undoing \
             the AMBE-3000 bit order, so transmitted audio is permuted twice",
            &packet[6..],
            &WIRE[..]
        );
        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(2)));
    }

    /// A reply at the WRONG rate is discarded rather than delivered. That is
    /// the real "rate lost" condition (§8.4): the chip's rate configuration
    /// went away, so the frame means nothing, and handing it on as audio
    /// would put the wrong vocoder's bits on the air.
    #[test]
    fn a_reply_at_the_wrong_rate_is_discarded_not_delivered() {
        let mut mock = scripted_init_mode(VocoderMode::YsfDn);
        let mut resp = hex("61 00 0B 01 01 48");
        resp.extend_from_slice(&[0x11; 9]);
        mock.expect(ambe_thumbdv::speech_in(&[0i16; 160]), vec![resp]);

        let (mut stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::YsfDn, ambe_thumbdv::StickFamily::Dvsi)
                .expect("YSF init");
        stream.submit_encode([0i16; 160]);
        // The reply is dropped, so the request goes unanswered and times out
        // into the substitute — which for a YSF stream is DN's mute frame.
        // Silence is the right answer to a lost rate; what must never happen
        // is the wrong-rate bytes arriving dressed as audio.
        let got = poll_encoded_until(&mut stream, Duration::from_secs(3));
        assert_eq!(
            got,
            Some(ChannelFrame::YsfDn(crate::ysf::DnFrame::MUTE)),
            "a lost rate must yield silence, never the frame the device actually sent"
        );
        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(2)));
    }

    #[test]
    fn channel_frames_carry_their_own_mode() {
        assert_eq!(ChannelFrame::from([0u8; 9]).mode(), VocoderMode::Dstar);
        assert_eq!(
            ChannelFrame::from(crate::ysf::DnFrame::default()).mode(),
            VocoderMode::YsfDn
        );
        assert_eq!(VocoderMode::Dstar.channel_bytes(), 9);
        assert_eq!(VocoderMode::YsfDn.channel_bytes(), crate::ysf::VOICE_BYTES);
        assert_eq!(ChannelFrame::from([7u8; 9]).as_slice().len(), 9);
        assert_eq!(
            ChannelFrame::from(crate::ysf::DnFrame::default())
                .as_slice()
                .len(),
            crate::ysf::VOICE_BYTES
        );
    }

    #[test]
    fn dmr_is_a_seventy_two_bit_mode_of_its_own() {
        assert_eq!(VocoderMode::Dmr.channel_bytes(), 9);
        assert_eq!(VocoderMode::Dmr.channel_bits(), 72);
        assert_eq!(VocoderMode::Dmr.as_str(), "dmr");
        assert_eq!(ChannelFrame::Dmr([0u8; 9]).mode(), VocoderMode::Dmr);
        assert_eq!(ChannelFrame::Dmr([1u8; 9]).as_dmr(), Some([1u8; 9]));
        assert_eq!(ChannelFrame::Dstar([1u8; 9]).as_dmr(), None);
        assert_eq!(ChannelFrame::Dmr([1u8; 9]).as_dstar(), None);
    }

    #[test]
    fn a_dmr_stream_is_initialised_with_the_dmr_rate_word() {
        // `scripted_init_mode` scripts `crate::dmr::ratep_dmr()` and
        // `MockTransport` panics on any send that is not the one it expects
        // next. Init runs on THIS thread (before the worker is spawned), so
        // a `ratep_for` arm that silently reused `ratep_dstar()` fails here
        // rather than in a garbled QSO.
        let mock = scripted_init_mode(VocoderMode::Dmr);
        let (stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::Dmr, ambe_thumbdv::StickFamily::Dvsi)
                .expect("the DMR init cookbook must complete");
        drop(stream);
        assert!(
            join_with_timeout(handle, Duration::from_secs(2)),
            "worker must exit once the handle is dropped"
        );
    }

    #[test]
    fn a_dmr_frame_off_the_chip_is_not_permuted() {
        // The 2026-09-06 YSF root cause was `channel_frame_for` wrapping the
        // chip's wire bytes without undoing the AMBE-3000 channel-bit
        // permutation, so the permutation was applied twice on the round
        // trip. DMR's 72-bit path has NO permutation -- DroidStar's ysf.cpp
        // applies `dvsi_interleave` and its dmr.cpp never does -- so the
        // bytes must survive the round trip untouched. Invisible on receive;
        // audible as garble on transmit, which is why it is pinned here.
        let wire: [u8; 9] = [0xDA, 0x40, 0x80, 0x13, 0x37, 0x00, 0xC3, 0x3C, 0x5A];
        let frame = channel_frame_for(VocoderMode::Dmr, 72, wire).expect("a 72-bit frame");
        assert_eq!(frame, ChannelFrame::Dmr(wire));

        // ...and the same bytes go back out to the chip untouched, in a
        // 72-bit (`0x48`) channel packet, the way D-Star's do.
        let mut mock = scripted_init_mode(VocoderMode::Dmr);
        mock.expect(channel_in(&wire), vec![speech_response(4242)]);
        let (mut stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::Dmr, ambe_thumbdv::StickFamily::Dvsi)
                .expect("DMR init");
        stream.submit_decode(frame);
        let pcm =
            poll_until(&mut stream, Duration::from_secs(2)).expect("the decoded frame must return");
        assert_eq!(pcm[0], 4242, "the chip must get its own bytes back");
        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(2)));
    }

    #[test]
    fn a_forty_nine_bit_response_is_refused_by_a_dmr_stream() {
        // A mode mismatch is silent on this chip. `channel_frame_for`
        // returning None is the only thing that makes it loud.
        assert_eq!(channel_frame_for(VocoderMode::Dmr, 49, [0u8; 9]), None);
        assert_eq!(channel_frame_for(VocoderMode::YsfDn, 72, [0u8; 9]), None);
    }

    #[test]
    fn hw_stream_fifo_orders_responses_under_a_full_pipeline() {
        // Four requests fill the pipeline to its bound before any response
        // is available -- MockTransport only ever serves the *last* send's
        // response queue (ties recv_some to the most recent send), so
        // expectations 0-2 get no responses and all four real packets are
        // stacked, in submission order, on expectation 3. Positional
        // matching must still hand them back in the order they were
        // submitted: 100, 101, 102, 103.
        let mut mock = scripted_init();
        let frames: [[u8; 9]; 4] = core::array::from_fn(|i| [u8::try_from(i).unwrap(); 9]);
        mock.expect(channel_in(&frames[0]), vec![]);
        mock.expect(channel_in(&frames[1]), vec![]);
        mock.expect(channel_in(&frames[2]), vec![]);
        mock.expect(
            channel_in(&frames[3]),
            vec![
                speech_response(100),
                speech_response(101),
                speech_response(102),
                speech_response(103),
            ],
        );

        let (mut stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::Dstar, ambe_thumbdv::StickFamily::Dvsi)
                .unwrap();
        for f in frames {
            stream.submit_decode(f.into());
        }
        assert_eq!(
            stream.in_flight(),
            4,
            "all four submissions must be accepted"
        );

        for (i, expected) in [100i16, 101, 102, 103].into_iter().enumerate() {
            let pcm = poll_until(&mut stream, Duration::from_secs(2))
                .unwrap_or_else(|| panic!("frame {i} never decoded"));
            assert_eq!(
                pcm, [expected; 160],
                "frame {i} out of order: expected all-{expected}, positional FIFO matching broke"
            );
        }
        assert_eq!(stream.in_flight(), 0);

        drop(stream);
        assert!(
            join_with_timeout(handle, Duration::from_secs(1)),
            "worker did not shut down cleanly"
        );
    }

    #[test]
    fn hw_stream_drops_newest_frame_when_pipeline_full() {
        let mut mock = scripted_init();
        let frames: [[u8; 9]; 4] = core::array::from_fn(|i| [u8::try_from(i).unwrap(); 9]);
        for f in &frames {
            mock.expect(channel_in(f), vec![]);
        }
        // Deliberately no 5th expectation: if submit_decode incorrectly
        // wrote the dropped frame anyway, the worker's send() call would
        // panic here ("unexpected send() after all expectations consumed")
        // instead of this test silently passing.

        let (mut stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::Dstar, ambe_thumbdv::StickFamily::Dvsi)
                .unwrap();
        for f in frames {
            stream.submit_decode(f.into());
        }
        assert_eq!(stream.in_flight(), 4);

        stream.submit_decode([0xFFu8; 9].into());
        assert_eq!(
            stream.in_flight(),
            4,
            "submit_decode must drop the newest frame once the pipeline is full, not grow past it"
        );

        drop(stream);
        assert!(
            join_with_timeout(handle, Duration::from_secs(1)),
            "worker did not shut down cleanly (a stray write would have panicked the mock first)"
        );
    }

    #[test]
    fn hw_stream_in_flight_tracks_submissions_and_polls() {
        let mut mock = scripted_init();
        let frame = [3u8; 9];
        mock.expect(channel_in(&frame), vec![speech_response(42)]);

        let (mut stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::Dstar, ambe_thumbdv::StickFamily::Dvsi)
                .unwrap();
        assert_eq!(stream.in_flight(), 0);
        stream.submit_decode(frame.into());
        assert_eq!(
            stream.in_flight(),
            1,
            "submit must increment in_flight immediately"
        );

        let pcm = poll_until(&mut stream, Duration::from_secs(2)).expect("decode must arrive");
        assert_eq!(pcm, [42i16; 160]);
        assert_eq!(
            stream.in_flight(),
            0,
            "poll_decoded must decrement in_flight on delivery"
        );

        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(1)));
    }

    // -------------------------------------------------------------------
    // Encode-direction mirrors of the decode tests above (iax-2f6b): same
    // FIFO/drop/in-flight contracts, driven through `submit_encode`/
    // `poll_encoded` instead, against `speech_in`/`Response::Channel` on the
    // wire instead of `channel_in`/`Response::Speech`.
    // -------------------------------------------------------------------

    #[test]
    fn hw_stream_encode_fifo_orders_responses_under_a_full_pipeline() {
        let mut mock = scripted_init();
        let pcms: [[i16; 160]; 4] = core::array::from_fn(|i| [i16::try_from(i).unwrap(); 160]);
        mock.expect(speech_in(&pcms[0]), vec![]);
        mock.expect(speech_in(&pcms[1]), vec![]);
        mock.expect(speech_in(&pcms[2]), vec![]);
        mock.expect(
            speech_in(&pcms[3]),
            vec![
                channel_response([100u8; 9]),
                channel_response([101u8; 9]),
                channel_response([102u8; 9]),
                channel_response([103u8; 9]),
            ],
        );

        let (mut stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::Dstar, ambe_thumbdv::StickFamily::Dvsi)
                .unwrap();
        for pcm in pcms {
            stream.submit_encode(pcm);
        }
        assert_eq!(
            stream.in_flight_encoded(),
            4,
            "all four submissions must be accepted"
        );

        for (i, expected) in [100u8, 101, 102, 103].into_iter().enumerate() {
            let frame = poll_encoded_until(&mut stream, Duration::from_secs(2))
                .unwrap_or_else(|| panic!("frame {i} never encoded"));
            assert_eq!(
                frame,
                ChannelFrame::Dstar([expected; 9]),
                "frame {i} out of order: expected all-{expected}, positional FIFO matching broke"
            );
        }
        assert_eq!(stream.in_flight_encoded(), 0);

        drop(stream);
        assert!(
            join_with_timeout(handle, Duration::from_secs(1)),
            "worker did not shut down cleanly"
        );
    }

    #[test]
    fn hw_stream_drops_newest_encode_frame_when_pipeline_full() {
        let mut mock = scripted_init();
        let pcms: [[i16; 160]; 4] = core::array::from_fn(|i| [i16::try_from(i).unwrap(); 160]);
        for pcm in &pcms {
            mock.expect(speech_in(pcm), vec![]);
        }
        // Deliberately no 5th expectation: if submit_encode incorrectly
        // wrote the dropped frame anyway, the worker's send() call would
        // panic here instead of this test silently passing.

        let (mut stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::Dstar, ambe_thumbdv::StickFamily::Dvsi)
                .unwrap();
        for pcm in pcms {
            stream.submit_encode(pcm);
        }
        assert_eq!(stream.in_flight_encoded(), 4);

        stream.submit_encode([0x7FFFi16; 160]);
        assert_eq!(
            stream.in_flight_encoded(),
            4,
            "submit_encode must drop the newest frame once the pipeline is full, not grow past it"
        );

        drop(stream);
        assert!(
            join_with_timeout(handle, Duration::from_secs(1)),
            "worker did not shut down cleanly (a stray write would have panicked the mock first)"
        );
    }

    #[test]
    fn hw_stream_encode_in_flight_tracks_submissions_and_polls() {
        let mut mock = scripted_init();
        let pcm = [3i16; 160];
        mock.expect(speech_in(&pcm), vec![channel_response([42u8; 9])]);

        let (mut stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::Dstar, ambe_thumbdv::StickFamily::Dvsi)
                .unwrap();
        assert_eq!(stream.in_flight_encoded(), 0);
        stream.submit_encode(pcm);
        assert_eq!(
            stream.in_flight_encoded(),
            1,
            "submit must increment in_flight_encoded immediately"
        );

        let frame =
            poll_encoded_until(&mut stream, Duration::from_secs(2)).expect("encode must arrive");
        assert_eq!(frame, ChannelFrame::Dstar([42u8; 9]));
        assert_eq!(
            stream.in_flight_encoded(),
            0,
            "poll_encoded must decrement in_flight_encoded on delivery"
        );

        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(1)));
    }

    #[test]
    fn hw_stream_encode_response_timeout_yields_a_null_frame_for_the_oldest_outstanding_request() {
        let mut mock = scripted_init();
        let pcm = [5i16; 160];
        mock.expect(speech_in(&pcm), vec![]); // never answered: must time out

        let (mut stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::Dstar, ambe_thumbdv::StickFamily::Dvsi)
                .unwrap();
        stream.submit_encode(pcm);
        assert_eq!(stream.in_flight_encoded(), 1);

        let t0 = Instant::now();
        let out = poll_encoded_until(&mut stream, Duration::from_millis(500))
            .expect("a lost response must eventually manufacture a filler frame, not hang forever");
        assert_eq!(
            out,
            ChannelFrame::Dstar(NULL_AMBE_FRAME),
            "the substituted frame goes ON THE AIR: it must be D-Star's null codeword, not \
             all-zero (which is a click, not silence)"
        );
        assert_eq!(stream.in_flight_encoded(), 0);
        assert!(
            t0.elapsed() < Duration::from_millis(500),
            "timeout substitution took too long: {:?}",
            t0.elapsed()
        );

        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(1)));
    }

    #[test]
    fn hw_stream_worker_shuts_down_cleanly_with_both_queues_outstanding() {
        let mut mock = scripted_init();
        let frame = [9u8; 9];
        let pcm = [3i16; 160];
        mock.expect(channel_in(&frame), vec![]); // never answered
        mock.expect(speech_in(&pcm), vec![]); // never answered

        let (mut stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::Dstar, ambe_thumbdv::StickFamily::Dvsi)
                .unwrap();
        stream.submit_decode(frame.into());
        stream.submit_encode(pcm);
        assert_eq!(stream.in_flight(), 1);
        assert_eq!(stream.in_flight_encoded(), 1);

        // Drop while both requests are still outstanding -- the worker must
        // exit promptly rather than spin forever waiting for replies nobody
        // is listening for anymore.
        drop(stream);
        assert!(
            join_with_timeout(handle, Duration::from_secs(1)),
            "worker must shut down cleanly even with both queues outstanding"
        );
    }

    // -------------------------------------------------------------------
    // A transport whose response stream is scripted INDEPENDENTLY of send
    // ordering. `MockTransport` cannot express this: it only ever serves the
    // response queue attached to the MOST RECENT `send`, so it can never
    // model a device that answers late (after the worker already gave up on
    // a request), nor a read that returns several packets at once. Both are
    // the mechanisms behind the desync bug this section pins down.
    // -------------------------------------------------------------------

    struct ScriptedTransport {
        /// Served one-per-`recv_some`, in order, to satisfy
        /// `hw_stream_init`'s stop-and-wait cookbook.
        init: std::collections::VecDeque<Vec<u8>>,
        /// `(due after init finished, bytes)` — the steady-state script.
        chunks: std::collections::VecDeque<(Duration, Vec<u8>)>,
        /// Bytes handed out across several `recv_some` calls when a chunk is
        /// bigger than the caller's buffer.
        carry: std::collections::VecDeque<u8>,
        sends: usize,
        start: Option<Instant>,
    }

    impl ScriptedTransport {
        fn new(chunks: Vec<(Duration, Vec<u8>)>) -> Self {
            let mut init = std::collections::VecDeque::new();
            let mut prod = hex("61 00 0B 00 30");
            prod.extend_from_slice(b"AMBE3000R\0");
            let mut ver = hex("61 00 07 00 31");
            ver.extend_from_slice(b"V120A\0");
            init.push_back(hex("61 00 01 00 39")); // Ready, after reset
            init.push_back(prod);
            init.push_back(ver);
            for field in ["0A", "0B", "05", "06", "4B"] {
                init.push_back(hex(&format!("61 00 02 00 {field} 00")));
            }
            ScriptedTransport {
                init,
                chunks: chunks.into(),
                carry: std::collections::VecDeque::new(),
                sends: 0,
                start: None,
            }
        }
    }

    impl ambe_thumbdv::Transport for ScriptedTransport {
        fn send(&mut self, _bytes: &[u8]) -> std::io::Result<()> {
            self.sends += 1;
            Ok(())
        }

        fn recv_some(&mut self, buf: &mut [u8], timeout: Duration) -> std::io::Result<usize> {
            // `hw_stream_init` drains stale bytes BEFORE its first send:
            // answering that drain would shift the whole cookbook by one.
            if self.sends == 0 {
                std::thread::sleep(timeout.min(Duration::from_millis(1)));
                return Ok(0);
            }
            if let Some(resp) = self.init.pop_front() {
                let n = resp.len().min(buf.len());
                buf[..n].copy_from_slice(&resp[..n]);
                return Ok(n);
            }
            let start = *self.start.get_or_insert_with(Instant::now);
            let deadline = Instant::now() + timeout;
            loop {
                while self
                    .chunks
                    .front()
                    .is_some_and(|(at, _)| start.elapsed() >= *at)
                {
                    let (_, bytes) = self.chunks.pop_front().expect("checked above");
                    self.carry.extend(bytes);
                }
                if !self.carry.is_empty() {
                    let n = self.carry.len().min(buf.len());
                    for slot in buf.iter_mut().take(n) {
                        *slot = self.carry.pop_front().expect("checked above");
                    }
                    return Ok(n);
                }
                if Instant::now() >= deadline {
                    return Ok(0);
                }
                std::thread::sleep(Duration::from_millis(1));
            }
        }
    }

    #[test]
    fn hw_stream_unexpected_response_type_costs_one_silence_frame_not_desync() {
        // An out-of-band control packet (the chip can emit one unsolicited)
        // must NOT consume an outstanding slot: consuming one would hand the
        // NEXT request's real response to this request and shift the whole
        // stream by one frame permanently. Discarding the stray packet
        // instead costs at most one frame — whichever request ends up
        // without an answer times out into silence — and the response count
        // stays 1:1 with the request count either way.
        let frames = 2usize;
        let mut bytes = hex("61 00 01 00 39"); // stray Ready
        bytes.extend(speech_response(77));
        let transport = ScriptedTransport::new(vec![(Duration::from_millis(10), bytes)]);

        let (mut stream, handle) = open_hw_stream_with_handle(
            transport,
            VocoderMode::Dstar,
            ambe_thumbdv::StickFamily::Dvsi,
        )
        .unwrap();
        stream.submit_decode([1u8; 9].into());
        stream.submit_decode([2u8; 9].into());

        let first = poll_until(&mut stream, Duration::from_secs(2)).expect("first response");
        assert_eq!(
            first, [77i16; 160],
            "the one real Speech response must reach the OLDEST outstanding request, not be \
             thrown away because a stray control packet arrived ahead of it"
        );
        let second = poll_until(&mut stream, Duration::from_secs(2)).expect("second response");
        assert_eq!(
            second, [0i16; 160],
            "the request left without an answer must time out into exactly one silence frame"
        );
        assert_eq!(
            stream.in_flight(),
            0,
            "responses must stay 1:1 with the {frames} submitted requests"
        );

        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(1)));
    }

    #[test]
    fn hw_stream_a_late_response_after_a_timeout_never_shifts_the_following_frames() {
        // THE DESYNC REGRESSION GUARD (spec §1: "a lost response costs one
        // frame of audio instead of permanently desynchronizing the stream").
        //
        // Frame A is submitted and the device stalls past HW_REPLY_TIMEOUT,
        // so the worker substitutes one silence frame for it. The device then
        // answers A anyway, LATE — while nothing is outstanding. Frame B is
        // submitted afterwards and the device answers it normally.
        //
        // Before the fix the worker had no memory that A's response was still
        // owed: A's late 111 was delivered against B's slot and every
        // subsequent frame stayed shifted by one for the life of the session
        // (possibly across a talker change, minutes later). B must get 222.
        let transport = ScriptedTransport::new(vec![
            (Duration::from_millis(150), speech_response(111)), // A's, far too late
            (Duration::from_millis(400), speech_response(222)), // B's, on time
        ]);

        let (mut stream, handle) = open_hw_stream_with_handle(
            transport,
            VocoderMode::Dstar,
            ambe_thumbdv::StickFamily::Dvsi,
        )
        .unwrap();
        stream.submit_decode([0xAAu8; 9].into());
        let substituted =
            poll_until(&mut stream, Duration::from_secs(2)).expect("A must time out into silence");
        assert_eq!(substituted, [0i16; 160]);

        // Let A's late response actually arrive and be reconciled while the
        // pipeline is idle, then start "the next transmission".
        std::thread::sleep(Duration::from_millis(250));
        stream.submit_decode([0xBBu8; 9].into());

        let b = poll_until(&mut stream, Duration::from_secs(2)).expect("B must decode");
        assert_eq!(
            b, [222i16; 160],
            "B got the PREVIOUS request's late response — the stream is permanently offset by \
             one frame, which is exactly what spec §1 forbids"
        );

        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(1)));
    }

    #[test]
    fn hw_stream_interleaved_decode_and_encode_route_by_response_type_not_submission_order() {
        // THE CORE iax-2f6b GUARANTEE: decode and encode requests share one
        // worker/one transport, and their responses must stay unambiguous
        // even when both are outstanding at once. Submit a decode request
        // FIRST and an encode request SECOND, but script the ENCODE side's
        // (Channel-shaped) response to arrive first and the DECODE side's
        // (Speech-shaped) response second — the opposite of submission
        // order. Positional-per-kind matching (via the response's own wire
        // type, not "whichever request is next overall") must still route
        // each response to its own queue correctly.
        let mut bytes = channel_response([0x77u8; 9]); // encode's answer, arrives first
        bytes.extend(speech_response(4242)); // decode's answer, arrives second
        let transport = ScriptedTransport::new(vec![(Duration::from_millis(10), bytes)]);

        let (mut stream, handle) = open_hw_stream_with_handle(
            transport,
            VocoderMode::Dstar,
            ambe_thumbdv::StickFamily::Dvsi,
        )
        .unwrap();
        stream.submit_decode([1u8; 9].into());
        stream.submit_encode([2i16; 160]);
        assert_eq!(stream.in_flight(), 1);
        assert_eq!(stream.in_flight_encoded(), 1);

        let encoded =
            poll_encoded_until(&mut stream, Duration::from_secs(2)).expect("encode response");
        assert_eq!(
            encoded,
            ChannelFrame::Dstar([0x77u8; 9]),
            "the Channel-typed response must reach the encode queue even though the decode \
             request was submitted first"
        );
        let decoded = poll_until(&mut stream, Duration::from_secs(2)).expect("decode response");
        assert_eq!(
            decoded, [4242i16; 160],
            "the Speech-typed response must reach the decode queue"
        );
        assert_eq!(stream.in_flight(), 0);
        assert_eq!(stream.in_flight_encoded(), 0);

        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(1)));
    }

    /// A transport that fails ONE `recv_some` — the transient USB read error
    /// a busy bus produces — and otherwise replays a time-based script like
    /// [`ScriptedTransport`].
    struct FlakyReadTransport {
        inner: ScriptedTransport,
        fail_at: Duration,
        failed: bool,
    }

    impl FlakyReadTransport {
        fn new(fail_at: Duration, chunks: Vec<(Duration, Vec<u8>)>) -> Self {
            FlakyReadTransport {
                inner: ScriptedTransport::new(chunks),
                fail_at,
                failed: false,
            }
        }
    }

    impl ambe_thumbdv::Transport for FlakyReadTransport {
        fn send(&mut self, bytes: &[u8]) -> std::io::Result<()> {
            self.inner.send(bytes)
        }

        fn recv_some(&mut self, buf: &mut [u8], timeout: Duration) -> std::io::Result<usize> {
            if !self.failed
                && self
                    .inner
                    .start
                    .is_some_and(|start| start.elapsed() >= self.fail_at)
            {
                self.failed = true;
                return Err(std::io::Error::other("transient USB read error"));
            }
            self.inner.recv_some(buf, timeout)
        }
    }

    #[test]
    fn hw_stream_one_read_error_does_not_corrupt_both_directions() {
        // iax-2f6b review: a read error is attributable to at most ONE of the
        // two transactions in flight, and nothing in it says which. The old
        // worker substituted for BOTH — so a single transient USB hiccup put
        // an all-zero AMBE frame ON THE AIR for an encode request the device
        // was about to answer correctly, and then swallowed that real answer
        // as `pending_discard` debt when it arrived ~5 ms later. The innocent
        // direction lost a frame and picked up a spurious debt on the
        // strength of the other direction's error.
        //
        // Both requests are outstanding when the error lands, and both real
        // responses arrive well inside HW_REPLY_TIMEOUT: both must be
        // delivered intact.
        let transport = FlakyReadTransport::new(
            Duration::from_millis(10),
            vec![
                (Duration::from_millis(40), speech_response(123)),
                (Duration::from_millis(50), channel_response([0x77u8; 9])),
            ],
        );

        let (mut stream, handle) = open_hw_stream_with_handle(
            transport,
            VocoderMode::Dstar,
            ambe_thumbdv::StickFamily::Dvsi,
        )
        .unwrap();
        stream.submit_decode([0xAAu8; 9].into());
        stream.submit_encode([0xBBi16; 160]);

        let decoded = poll_until(&mut stream, Duration::from_secs(2)).expect("decode must arrive");
        assert_eq!(
            decoded, [123i16; 160],
            "a read error attributable to at most one transaction must not substitute silence for \
             a decode the device answered correctly"
        );
        let encoded =
            poll_encoded_until(&mut stream, Duration::from_secs(2)).expect("encode must arrive");
        assert_eq!(
            encoded,
            ChannelFrame::Dstar([0x77u8; 9]),
            "the encode direction was innocent: substituting a filler frame for it puts fabricated \
             audio ON THE AIR and desyncs the queue when the real answer lands"
        );

        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(1)));
    }

    #[test]
    fn hw_stream_an_expired_decode_deadline_never_writes_off_the_encode_sides_debt() {
        // iax-2f6b review: `flush_deadline` used to be ONE worker-level
        // value shared by two independent debt counters, and it was only ever
        // cleared inside the idle branch — so a decode-side deadline set
        // minutes ago survived, expired, and the next time both queues
        // drained it zeroed BOTH sides' `pending_discard`. The encode side's
        // genuine debt vanished, its owed straggler was then delivered
        // against the NEXT request's slot, and every following on-air frame
        // was shifted by one for the rest of the transmission.
        //
        // The interleaving: decode A times out (decode debt + a deadline);
        // encode B is submitted immediately, keeping the queues non-empty
        // until that deadline is stale; B times out (fresh ENCODE debt); B's
        // real response then arrives while encode C is outstanding. C must
        // never receive B's answer.
        let transport = ScriptedTransport::new(vec![
            // B's real Channel response, far too late for B — and landing
            // while C is outstanding, which is the whole point.
            (Duration::from_millis(240), channel_response([0x11u8; 9])),
            (Duration::from_millis(270), channel_response([0x22u8; 9])),
        ]);

        let (mut stream, handle) = open_hw_stream_with_handle(
            transport,
            VocoderMode::Dstar,
            ambe_thumbdv::StickFamily::Dvsi,
        )
        .unwrap();
        stream.submit_decode([0xAAu8; 9].into()); // A: never answered
        let substituted_a =
            poll_until(&mut stream, Duration::from_secs(2)).expect("A must time out into silence");
        assert_eq!(substituted_a, [0i16; 160]);

        stream.submit_encode([0x0Bi16; 160]); // B: answered far too late
        let substituted_b = poll_encoded_until(&mut stream, Duration::from_secs(2))
            .expect("B must time out into a filler frame");
        assert_eq!(substituted_b, ChannelFrame::Dstar(NULL_AMBE_FRAME));

        stream.submit_encode([0x0Ci16; 160]); // C
        let c = poll_encoded_until(&mut stream, Duration::from_secs(2)).expect("C must answer");
        assert_ne!(
            c,
            ChannelFrame::Dstar([0x11u8; 9]),
            "C received B's owed straggler: the encode side's debt was written off by the DECODE \
             side's stale deadline, and the on-air stream is now permanently offset by one frame"
        );

        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(1)));
    }

    #[test]
    fn hw_stream_a_lost_decode_response_never_desyncs_the_encode_queue() {
        // Cross-queue variant of `hw_stream_a_late_response_after_a_timeout_
        // never_shifts_the_following_frames`: decode request A times out and
        // is substituted with silence; A's real (Speech-shaped) response
        // then arrives LATE, while an encode request B is outstanding on the
        // OTHER queue. The late Speech response must be recognized as
        // decode-shaped and discarded as A's owed straggler — it must never
        // be mistaken for B's Channel-shaped answer — and B's real response
        // must still reach the encode queue intact.
        let transport = ScriptedTransport::new(vec![
            (Duration::from_millis(150), speech_response(111)), // A's, far too late
            (Duration::from_millis(400), channel_response([0x55u8; 9])), // B's, on time
        ]);

        let (mut stream, handle) = open_hw_stream_with_handle(
            transport,
            VocoderMode::Dstar,
            ambe_thumbdv::StickFamily::Dvsi,
        )
        .unwrap();
        stream.submit_decode([0xAAu8; 9].into()); // A
        let substituted =
            poll_until(&mut stream, Duration::from_secs(2)).expect("A must time out into silence");
        assert_eq!(substituted, [0i16; 160]);

        // Let A's late response actually arrive and be reconciled while the
        // pipeline is idle, then submit B on the OTHER (encode) queue.
        std::thread::sleep(Duration::from_millis(250));
        stream.submit_encode([0xBBi16; 160]); // B

        let b = poll_encoded_until(&mut stream, Duration::from_secs(2)).expect("B must encode");
        assert_eq!(
            b,
            ChannelFrame::Dstar([0x55u8; 9]),
            "B's real Channel response must reach the encode queue, not be swallowed as A's \
             owed decode straggler (or vice versa)"
        );

        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(1)));
    }

    #[test]
    fn hw_stream_delivers_every_packet_from_a_single_read() {
        // One serial read routinely spans several 326-byte Speech packets.
        // The worker must drain the deframer completely rather than
        // extracting one packet and then blocking on another `recv_some`
        // that has nothing left to read (5 ms of avoidable stall per extra
        // packet, right when the run loop is draining a stream's tail).
        let mut bytes = Vec::new();
        for v in [10i16, 11, 12, 13] {
            bytes.extend(speech_response(v));
        }
        let transport = ScriptedTransport::new(vec![(Duration::from_millis(5), bytes)]);

        let (mut stream, handle) = open_hw_stream_with_handle(
            transport,
            VocoderMode::Dstar,
            ambe_thumbdv::StickFamily::Dvsi,
        )
        .unwrap();
        for f in 0..4u8 {
            stream.submit_decode([f; 9].into());
        }
        for expected in [10i16, 11, 12, 13] {
            let pcm = poll_until(&mut stream, Duration::from_secs(2))
                .unwrap_or_else(|| panic!("frame {expected} never decoded"));
            assert_eq!(pcm, [expected; 160], "positional FIFO order must hold");
        }
        assert_eq!(stream.in_flight(), 0);

        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(1)));
    }

    #[test]
    fn hw_stream_delivers_every_encode_packet_from_a_single_read() {
        // Encode-direction mirror of `hw_stream_delivers_every_packet_from_
        // a_single_read`: one serial read can span several Channel response
        // packets too.
        let mut bytes = Vec::new();
        for v in [20u8, 21, 22, 23] {
            bytes.extend(channel_response([v; 9]));
        }
        let transport = ScriptedTransport::new(vec![(Duration::from_millis(5), bytes)]);

        let (mut stream, handle) = open_hw_stream_with_handle(
            transport,
            VocoderMode::Dstar,
            ambe_thumbdv::StickFamily::Dvsi,
        )
        .unwrap();
        for f in 0..4u8 {
            stream.submit_encode([i16::from(f); 160]);
        }
        for expected in [20u8, 21, 22, 23] {
            let frame = poll_encoded_until(&mut stream, Duration::from_secs(2))
                .unwrap_or_else(|| panic!("frame {expected} never encoded"));
            assert_eq!(
                frame,
                ChannelFrame::Dstar([expected; 9]),
                "positional FIFO order must hold"
            );
        }
        assert_eq!(stream.in_flight_encoded(), 0);

        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(1)));
    }

    #[test]
    fn hw_stream_response_timeout_yields_silence_for_the_oldest_outstanding_request() {
        let mut mock = scripted_init();
        let frame = [5u8; 9];
        mock.expect(channel_in(&frame), vec![]); // never answered: must time out

        let (mut stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::Dstar, ambe_thumbdv::StickFamily::Dvsi)
                .unwrap();
        stream.submit_decode(frame.into());
        assert_eq!(stream.in_flight(), 1);

        let t0 = Instant::now();
        let out = poll_until(&mut stream, Duration::from_millis(500)).expect(
            "a lost response must eventually manufacture a silence frame, not hang forever",
        );
        assert_eq!(out, [0i16; 160]);
        assert_eq!(stream.in_flight(), 0);
        assert!(
            t0.elapsed() < Duration::from_millis(500),
            "timeout substitution took too long: {:?}",
            t0.elapsed()
        );

        drop(stream);
        assert!(join_with_timeout(handle, Duration::from_secs(1)));
    }

    #[test]
    fn hw_stream_worker_shuts_down_cleanly_with_a_request_still_outstanding() {
        let mut mock = scripted_init();
        let frame = [9u8; 9];
        mock.expect(channel_in(&frame), vec![]); // never answered

        let (mut stream, handle) =
            open_hw_stream_with_handle(mock, VocoderMode::Dstar, ambe_thumbdv::StickFamily::Dvsi)
                .unwrap();
        stream.submit_decode(frame.into());
        assert_eq!(stream.in_flight(), 1);

        // Drop while the request is still outstanding (no response, and the
        // 100 ms per-request timeout hasn't fired yet) -- the worker must
        // exit promptly rather than spin forever waiting for a reply nobody
        // is listening for anymore.
        drop(stream);
        assert!(
            join_with_timeout(handle, Duration::from_secs(1)),
            "worker must shut down cleanly even with a request still outstanding"
        );
    }

    #[test]
    fn open_hw_stream_with_round_trips_through_the_public_entry_point() {
        // Exercises the public `Box<dyn AmbeStream>`-returning wrapper
        // directly, not just the pub(crate) handle-returning constructor
        // the other tests use.
        let mut mock = scripted_init();
        let frame = [4u8; 9];
        mock.expect(channel_in(&frame), vec![speech_response(9)]);

        let mut stream = open_hw_stream_with(mock, VocoderMode::Dstar).unwrap();
        stream.submit_decode(frame.into());
        let pcm = poll_until(stream.as_mut(), Duration::from_secs(2)).expect("decode must arrive");
        assert_eq!(pcm, [9i16; 160]);
    }
}

// ---------------------------------------------------------------------
// Real-hardware validation (iax-b3e7 spec §5). Every test here is a no-op
// unless `IAX_THUMBDV_TESTS=1` is set in the environment AND a real ThumbDV
// is attached: normal `cargo test --features ambe-hw` runs on a machine
// with no dongle (or plain CI) must stay green. The env-var check is the
// FIRST statement in each `#[test]` fn (no `#[ignore]` — this codebase
// doesn't use it, see `mint_token.rs`'s `IAX_PORTAL_LIVE` precedent), so
// `cargo test` always runs the function; it just does nothing observable
// without the opt-in.
//
// These tests physically open the trusted stick (`ASTAR_VOCODER_SERIALS`,
// narrowed by `IAX_THUMBDV_PORT`) and must not be run
// concurrently with anything else touching the port — that's the caller's
// responsibility (only one process may hold the dongle).
// ---------------------------------------------------------------------

#[cfg(all(test, feature = "ambe-hw"))]
mod hw_hardware_tests {
    use super::test_support::{hardware_lock, hardware_opted_in, hardware_trust};
    use super::{AmbeBackend, ChannelFrame, VocoderMode, open_ambe_stream};
    use std::time::{Duration, Instant};

    #[test]
    fn hardware_detect_finds_the_real_dongle_and_reports_its_prodid() {
        if !hardware_opted_in() {
            return;
        }
        let _hw = hardware_lock();
        // `super::detect_thumbdv`, the crate's own entry point: it honors the
        // trust list (`ASTAR_VOCODER_SERIALS` here) and `IAX_THUMBDV_PORT`,
        // so this test probes the SAME device the rest of the suite does.
        let dv = super::detect_thumbdv(&hardware_trust())
            .expect("a real ThumbDV must be detected when IAX_THUMBDV_TESTS=1 is set");
        assert_eq!(
            dv.prodid(),
            "AMBE3000F",
            "measured hardware fact (M0 spec): this chip reports AMBE3000F, got {:?}",
            dv.prodid()
        );
    }

    #[test]
    fn hardware_open_ambe_stream_strict_hardware_returns_a_hardware_backed_stream() {
        if !hardware_opted_in() {
            return;
        }
        let _hw = hardware_lock();
        let (_stream, backend) = open_ambe_stream(
            Some(AmbeBackend::Hardware),
            VocoderMode::Dstar,
            &hardware_trust(),
        )
        .expect(
            "strict Hardware open must succeed when IAX_THUMBDV_TESTS=1 and a dongle is attached",
        );
        assert_eq!(
            backend,
            AmbeBackend::Hardware,
            "D-Star's open path must never silently substitute another backend"
        );
    }

    /// THROUGHPUT REGRESSION GUARD — this is the empirical proof M0 exists
    /// for. The stop-and-wait `AmbeVoice::decode` path this milestone
    /// replaces measured 24.5 ms mean / 27.1 ms max per frame against
    /// D-Star's 20 ms cadence (cannot sustain a stream); the pipelined path
    /// measured 7.45 ms/frame with 50 in flight. This test keeps exactly
    /// [`super::AMBE_STREAM_MAX_IN_FLIGHT`] frames in flight throughout (a
    /// naive submit-all-then-drain loop would submit far faster than the
    /// chip replies and drop almost every frame — a test-shape bug, not a
    /// throughput measurement) and busy-polls `poll_decoded` rather than
    /// sleeping between checks, since a fixed sleep would pad the very
    /// per-frame latency being measured.
    #[test]
    fn hardware_ambe_stream_sustains_100_frames_under_20ms_each() {
        // A LITERAL 4, deliberately not `super::AMBE_STREAM_MAX_IN_FLIGHT`:
        // deriving the test's pipeline depth from the constant under test
        // means a regression of that constant to 1 reshapes the measurement
        // into stop-and-wait (~16 ms/frame — still under budget) instead of
        // failing. The assert below pins the two together so the constant
        // can't drift silently either.
        const IN_FLIGHT: usize = 4;
        const N: usize = 100;
        const BUDGET: Duration = Duration::from_millis(20);
        /// A stall bound on any single frame. Pipelined delivery is bursty
        /// by nature (several responses can land in one read), so this is
        /// deliberately looser than the mean budget — it exists to catch a
        /// pipeline that periodically wedges, which a mean cannot see.
        const MAX_BUDGET: Duration = Duration::from_millis(60);

        if !hardware_opted_in() {
            return;
        }
        assert_eq!(
            super::AMBE_STREAM_MAX_IN_FLIGHT,
            IN_FLIGHT,
            "this guard measures a pipeline {IN_FLIGHT} deep; the shipped bound changed"
        );
        let _hw = hardware_lock();

        // NOT `[0u8; 9]`: an all-zero channel frame decodes to digital
        // silence, which would make the non-silence assertion below vacuous.
        // These are the same bytes the console/station end-to-end tests feed.
        let frame = [0xA5u8, 0x3C, 0x91, 0x77, 0x2E, 0xC4, 0x58, 0xDA, 0x0F];

        let (mut stream, backend) = open_ambe_stream(
            Some(AmbeBackend::Hardware),
            VocoderMode::Dstar,
            &hardware_trust(),
        )
        .expect("dongle required for this test");
        assert_eq!(backend, AmbeBackend::Hardware);

        // Prime the pipeline (mirrors DstarSession's own priming, spec item
        // 2) before starting the clock, so warm-up isn't counted in the
        // measured mean.
        for _ in 0..IN_FLIGHT {
            stream.submit_decode(frame.into());
        }

        let hang_guard = Instant::now() + Duration::from_secs(10);
        let mut submitted = IN_FLIGHT;
        let mut decoded = 0usize;
        let mut nonsilent = 0usize;
        let mut max_gap = Duration::ZERO;
        let t0 = Instant::now();
        let mut last = t0;
        while decoded < N {
            assert!(
                Instant::now() < hang_guard,
                "pipeline stalled: only {decoded}/{N} frames decoded within the hang guard"
            );
            if let Some(pcm) = stream.poll_decoded() {
                decoded += 1;
                max_gap = max_gap.max(last.elapsed());
                last = Instant::now();
                if pcm.iter().any(|s| *s != 0) {
                    nonsilent += 1;
                }
                if submitted < N {
                    stream.submit_decode(frame.into());
                    submitted += 1;
                }
            } else {
                std::thread::yield_now();
            }
        }
        let elapsed = t0.elapsed();
        let mean_per_frame = elapsed / u32::try_from(N).unwrap();

        // Without this the guard passes vacuously against a wedged device:
        // `hw_stream_write_decode` substitutes a silence frame the instant
        // `transport.send` fails, so a chip that decodes NOTHING reports a
        // sub-millisecond "throughput".
        assert!(
            nonsilent > 0,
            "every one of the {N} decoded frames was digital silence — the device is not actually \
             decoding, so this measurement is meaningless"
        );
        assert!(
            mean_per_frame < BUDGET,
            "mean {mean_per_frame:?}/frame over {N} frames must sustain under D-Star's \
             {BUDGET:?} cadence budget (measured baseline for the fixed pipelined path: \
             7.45ms/frame; the bug this milestone fixes was 24.5ms mean stop-and-wait) — got \
             {mean_per_frame:?}"
        );
        assert!(
            max_gap < MAX_BUDGET,
            "worst single-frame gap {max_gap:?} exceeded {MAX_BUDGET:?}: the pipeline wedges \
             periodically even though the mean ({mean_per_frame:?}) looks healthy"
        );
        eprintln!(
            "hardware_ambe_stream_sustains_100_frames_under_20ms_each: mean {mean_per_frame:?}/frame \
             over {N} frames ({elapsed:?} total, max gap {max_gap:?}, {nonsilent}/{N} non-silent), \
             budget {BUDGET:?}"
        );
    }

    /// The ENCODE twin of the guard above (iax-2f6b): the TX direction has
    /// the tightest real-time margin in the system — a measured ~15.9 ms per
    /// frame against the same 20 ms budget, roughly 4 ms of headroom, versus
    /// decode's 7.3 ms.
    ///
    /// Without this, a change to `hw_stream_write_encode`/`hw_stream_write_req`
    /// that adds a round trip or a retry could push encode to 40 ms/frame —
    /// halving the frames a live transmission gets on the air, since mic
    /// frames arrive every 20 ms and `MAX_PENDING_TX_FRAMES` then starts
    /// discarding them — while the whole suite, INCLUDING the D-Star TX
    /// round trip (which allows 400 ms per frame), stayed green.
    #[test]
    fn hardware_ambe_stream_encodes_100_frames_under_20ms_each() {
        const IN_FLIGHT: usize = 4;
        const N: usize = 100;
        const BUDGET: Duration = Duration::from_millis(20);
        /// Same reasoning as the decode guard's: pipelined delivery is
        /// bursty, so the per-frame stall bound is looser than the mean.
        const MAX_BUDGET: Duration = Duration::from_millis(60);

        if !hardware_opted_in() {
            return;
        }
        assert_eq!(
            super::AMBE_STREAM_MAX_IN_FLIGHT,
            IN_FLIGHT,
            "this guard measures a pipeline {IN_FLIGHT} deep; the shipped bound changed"
        );
        let _hw = hardware_lock();

        // A real 400 Hz tone, not silence: an all-zero PCM frame is exactly
        // the input a broken encode path would also produce, which would make
        // the non-null assertion below vacuous.
        let mut pcm = [0i16; 160];
        for (i, s) in pcm.iter_mut().enumerate() {
            #[allow(clippy::cast_possible_truncation, clippy::cast_precision_loss)]
            let v = (0.6
                * f32::from(i16::MAX)
                * (std::f32::consts::TAU * 400.0 * i as f32 / 8_000.0).sin())
                as i16;
            *s = v;
        }

        let (mut stream, backend) = open_ambe_stream(
            Some(AmbeBackend::Hardware),
            VocoderMode::Dstar,
            &hardware_trust(),
        )
        .expect("dongle required for this test");
        assert_eq!(backend, AmbeBackend::Hardware);

        for _ in 0..IN_FLIGHT {
            stream.submit_encode(pcm);
        }

        let hang_guard = Instant::now() + Duration::from_secs(10);
        let mut submitted = IN_FLIGHT;
        let mut encoded = 0usize;
        let mut nontrivial = 0usize;
        let mut max_gap = Duration::ZERO;
        let t0 = Instant::now();
        let mut last = t0;
        while encoded < N {
            assert!(
                Instant::now() < hang_guard,
                "encode pipeline stalled: only {encoded}/{N} frames encoded within the hang guard"
            );
            if let Some(frame) = stream.poll_encoded() {
                encoded += 1;
                max_gap = max_gap.max(last.elapsed());
                last = Instant::now();
                // Neither all-zero (a write failure's substitute) nor the
                // null codeword (a response timeout's substitute).
                if frame != super::ChannelFrame::Dstar([0u8; 9])
                    && frame != super::ChannelFrame::Dstar(super::NULL_AMBE_FRAME)
                {
                    nontrivial += 1;
                }
                if submitted < N {
                    stream.submit_encode(pcm);
                    submitted += 1;
                }
            } else {
                std::thread::yield_now();
            }
        }
        let elapsed = t0.elapsed();
        let mean_per_frame = elapsed / u32::try_from(N).unwrap();

        // Vacuity guard, exactly as on the decode side: `hw_stream_write_encode`
        // substitutes a filler frame the instant `transport.send` fails, so a
        // chip that encodes NOTHING would otherwise report a sub-millisecond
        // "throughput".
        assert!(
            nontrivial > 0,
            "every one of the {N} encoded frames was a substituted filler — the device is not \
             actually encoding, so this measurement is meaningless"
        );
        assert!(
            mean_per_frame < BUDGET,
            "mean {mean_per_frame:?}/frame over {N} encodes must sustain under D-Star's \
             {BUDGET:?} cadence budget (measured baseline: ~15.9ms/frame — the tightest margin \
             in the system) — got {mean_per_frame:?}"
        );
        assert!(
            max_gap < MAX_BUDGET,
            "worst single-frame encode gap {max_gap:?} exceeded {MAX_BUDGET:?}: the pipeline \
             wedges periodically even though the mean ({mean_per_frame:?}) looks healthy"
        );
        eprintln!(
            "hardware_ambe_stream_encodes_100_frames_under_20ms_each: mean {mean_per_frame:?}/frame \
             over {N} frames ({elapsed:?} total, max gap {max_gap:?}, {nontrivial}/{N} \
             non-substituted), budget {BUDGET:?}"
        );
    }

    // -----------------------------------------------------------------
    // Vocoder loopback (iax-ysfgarble). The ONE measurement that separates
    // "the bits we put on the air are the bits we meant" from "they are a
    // permutation of them": encode real audio on the real chip, feed every
    // channel frame straight back to the same chip for decoding, and look
    // at what comes out. No network, no reflector, nothing keyed -- the
    // dongle is the whole loop.
    //
    // A bit-order fault in one direction only (which is what garbled every
    // YSF transmission before `channel_frame_for` learned to call
    // `dn_frame_from_channel`) shows up here and nowhere else in the
    // hardware-free suite, because a fake vocoder round-trips any order.
    //
    //   IAX_THUMBDV_TESTS=1 cargo test -p astar-codec --features ambe-hw \
    //       hardware_dn_encode_decode_loopback_preserves_a_tone -- --nocapture
    //   IAX_THUMBDV_TESTS=1 cargo test -p astar-codec --features ambe-hw \
    //       hardware_dstar_encode_decode_loopback_preserves_a_tone -- --nocapture
    //
    // Run them one at a time: only one process may hold the dongle, and
    // `hardware_lock` only serializes within a single test binary.
    // -----------------------------------------------------------------

    /// Sample rate every AMBE-3000 path in this crate runs at.
    const SAMPLE_RATE: usize = 8_000;
    /// Samples in one 20 ms vocoder frame.
    const FRAME: usize = 160;
    /// The tone put in, and the tone that must come back.
    const TONE_HZ: f64 = 1_000.0;
    /// Roughly one second of speech.
    const TONE_FRAMES: usize = 50;
    /// Frames of vocoder warm-up ignored before measuring: AMBE+2 needs a
    /// few frames to lock onto a pitch, and the first are legitimately
    /// rubbish in both modes.
    const WARMUP_FRAMES: usize = 10;

    /// Counts as an `f64` without a lossy `as` cast: every count here is a
    /// sample index or a frame number, far inside `u32`.
    fn count(n: usize) -> f64 {
        f64::from(u32::try_from(n).expect("loopback counts fit in a u32"))
    }

    /// A 1 kHz sine at a third of full scale, in 20 ms frames.
    fn tone_frames() -> Vec<[i16; FRAME]> {
        (0..TONE_FRAMES)
            .map(|f| {
                let mut frame = [0i16; FRAME];
                for (i, sample) in frame.iter_mut().enumerate() {
                    let n = count(f * FRAME + i);
                    let phase = 2.0 * std::f64::consts::PI * TONE_HZ * n / count(SAMPLE_RATE);
                    #[allow(clippy::cast_possible_truncation)]
                    {
                        *sample = (10_000.0 * phase.sin()) as i16;
                    }
                }
                frame
            })
            .collect()
    }

    /// Root-mean-square amplitude of a PCM run.
    fn rms(pcm: &[i16]) -> f64 {
        if pcm.is_empty() {
            return 0.0;
        }
        let sum: f64 = pcm.iter().map(|s| f64::from(*s) * f64::from(*s)).sum();
        (sum / count(pcm.len())).sqrt()
    }

    /// Dominant frequency by zero-crossing rate. Crude, and that is the
    /// point: it needs no FFT dependency and it cannot be fooled by the
    /// kind of failure being hunted, which turns a tone into broadband
    /// noise (a very HIGH crossing rate) or into silence (none at all).
    fn zero_crossing_hz(pcm: &[i16]) -> f64 {
        if pcm.len() < 2 {
            return 0.0;
        }
        let crossings = pcm.windows(2).filter(|w| (w[0] < 0) != (w[1] < 0)).count();
        (count(crossings) / 2.0) * (count(SAMPLE_RATE) / count(pcm.len()))
    }

    /// Encodes `tone_frames()` on the real chip, feeds every channel frame
    /// straight back for decoding, and returns the decoded PCM together
    /// with the first channel frame's bytes (for the failure message).
    fn hardware_vocoder_loopback(mode: VocoderMode) -> (Vec<i16>, Vec<u8>) {
        let (mut stream, backend) =
            open_ambe_stream(Some(AmbeBackend::Hardware), mode, &hardware_trust())
                .expect("a real ThumbDV is required for this test");
        assert_eq!(
            backend,
            AmbeBackend::Hardware,
            "{} loopback must run on the dongle, never a substitute backend",
            mode.as_str()
        );

        let mut mic = tone_frames().into_iter();
        let mut channel: std::collections::VecDeque<ChannelFrame> =
            std::collections::VecDeque::new();
        let mut first_channel: Vec<u8> = Vec::new();
        let mut out: Vec<i16> = Vec::new();
        let mut encoded = 0usize;
        let mut mic_done = false;

        let hang_guard = Instant::now() + Duration::from_secs(30);
        while out.len() < TONE_FRAMES * FRAME {
            assert!(
                Instant::now() < hang_guard,
                "{} loopback stalled: {} of {} channel frames encoded, {} of {} PCM samples \
                 decoded",
                mode.as_str(),
                encoded,
                TONE_FRAMES,
                out.len(),
                TONE_FRAMES * FRAME
            );

            // Keep the encode side fed, never past its in-flight bound.
            while !mic_done && stream.in_flight_encoded() < super::AMBE_STREAM_MAX_IN_FLIGHT {
                match mic.next() {
                    Some(frame) => stream.submit_encode(frame),
                    None => mic_done = true,
                }
            }
            while let Some(frame) = stream.poll_encoded() {
                if first_channel.is_empty() {
                    first_channel = frame.as_slice().to_vec();
                }
                encoded += 1;
                channel.push_back(frame);
            }
            // ...and hand what came back straight to the decode side. The
            // bound matters: `submit_decode` DROPS past it, which would
            // silently shorten the measurement instead of failing it.
            while stream.in_flight() < super::AMBE_STREAM_MAX_IN_FLIGHT {
                let Some(frame) = channel.pop_front() else {
                    break;
                };
                stream.submit_decode(frame);
            }
            match stream.poll_decoded() {
                Some(pcm) => out.extend_from_slice(&pcm),
                None => std::thread::yield_now(),
            }
            if mic_done && encoded >= TONE_FRAMES && channel.is_empty() && stream.in_flight() == 0 {
                break;
            }
        }
        (out, first_channel)
    }

    /// Asserts the decoded PCM is still the tone that went in.
    fn assert_loopback_is_a_tone(mode: VocoderMode, out: &[i16], first_channel: &[u8]) {
        /// The band a 1 kHz tone must land in after a round trip through a
        /// lossy vocoder. Wide on purpose: AMBE+2 is a parametric coder and
        /// a pure tone is not what it was designed for, so a few per cent
        /// of pitch error is expected. Bit-order damage is not a few per
        /// cent -- it scatters the pitch and gain parameters and the
        /// crossing rate lands in the thousands or at zero.
        const MIN_HZ: f64 = 600.0;
        const MAX_HZ: f64 = 1_600.0;
        /// The tone goes in at 10,000 peak (~7,071 RMS). Anything under
        /// this is the chip emitting silence or near-silence.
        const MIN_RMS: f64 = 300.0;

        let measured = &out[(WARMUP_FRAMES * FRAME).min(out.len())..];
        assert!(
            measured.len() >= (TONE_FRAMES - WARMUP_FRAMES - 5) * FRAME,
            "{} loopback returned only {} samples, too few to measure",
            mode.as_str(),
            out.len()
        );
        let hz = zero_crossing_hz(measured);
        let level = rms(measured);
        eprintln!(
            "{} encode->decode loopback: {hz:.0} Hz, RMS {level:.0}, {} samples, first channel \
             frame {:02X?}",
            mode.as_str(),
            measured.len(),
            first_channel
        );
        assert!(
            level >= MIN_RMS,
            "{} loopback came back at RMS {level:.0} (needs >= {MIN_RMS}): the chip decoded \
             silence, not the {TONE_HZ:.0} Hz tone it was given. First channel frame {:02X?}",
            mode.as_str(),
            first_channel
        );
        assert!(
            (MIN_HZ..=MAX_HZ).contains(&hz),
            "{} loopback came back at {hz:.0} Hz (needs {MIN_HZ}..={MAX_HZ}), RMS {level:.0}: \
             the {TONE_HZ:.0} Hz tone did not survive its own vocoder. That is the signature \
             of channel bits being handed back in a different order than they were emitted \
             in -- see `an_encoded_frame_goes_back_to_the_chip_bit_for_bit`. First channel \
             frame {:02X?}",
            mode.as_str(),
            first_channel
        );
    }

    /// YSF DN: 49-bit half-rate channel frames, whose wire order is NOT the
    /// codec's logical order. This is the test that fails if
    /// `channel_frame_for` stops undoing the AMBE-3000 permutation.
    #[test]
    fn hardware_dn_encode_decode_loopback_preserves_a_tone() {
        if !hardware_opted_in() {
            return;
        }
        let _hw = hardware_lock();
        let (out, first) = hardware_vocoder_loopback(VocoderMode::YsfDn);
        assert_loopback_is_a_tone(VocoderMode::YsfDn, &out, &first);
    }

    /// The D-Star twin, and the control in the experiment: 72-bit full-rate
    /// frames go to and from the chip in one order with no permutation at
    /// all, and D-Star transmit is verified on the air. DN failing while
    /// this passes localises the fault to the half-rate bit order rather
    /// than to the dongle, the audio path or the pipeline.
    #[test]
    fn hardware_dstar_encode_decode_loopback_preserves_a_tone() {
        if !hardware_opted_in() {
            return;
        }
        let _hw = hardware_lock();
        let (out, first) = hardware_vocoder_loopback(VocoderMode::Dstar);
        assert_loopback_is_a_tone(VocoderMode::Dstar, &out, &first);
    }

    /// DMR: 72-bit full-rate frames at a rate word of their own (2450 +
    /// 1150), and — like D-Star, unlike DN — no channel-bit permutation on
    /// the way back. Both claims are only observable on transmit, so this
    /// is where a wrong `ratep_for` arm or a stray permutation shows up as
    /// something other than a garbled QSO.
    #[test]
    fn hardware_dmr_encode_decode_loopback_preserves_a_tone() {
        if !hardware_opted_in() {
            return;
        }
        let _hw = hardware_lock();
        let (out, first) = hardware_vocoder_loopback(VocoderMode::Dmr);
        assert_loopback_is_a_tone(VocoderMode::Dmr, &out, &first);
    }
}

// ---------------------------------------------------------------------
// ThumbDV busy/absent classification tests (iax-b3e7 spec §4). Hardware-free
// seam: `classify_thumbdv_failure_with` takes the candidate list and the
// "try to open this port" outcome as plain arguments, so every branch is
// exercisable without a real dongle (or even the `MockTransport`/
// `ThumbDv`/`DVSI`-packet machinery `hw_tests` above needs — this logic
// never speaks the wire protocol at all, it only reasons about `io::Error`
// kinds).
// ---------------------------------------------------------------------

#[cfg(all(test, feature = "ambe-hw"))]
mod thumbdv_failure_tests {
    use super::test_support::{env_lock, hardware_lock, hardware_opted_in, hardware_trust};
    use super::{
        ThumbDvFailure, classify_thumbdv_failure, classify_thumbdv_failure_with,
        thumbdv_candidate_ports_from, thumbdv_port_override, trusted_sticks,
    };
    use std::io;

    #[test]
    fn no_candidates_means_unplugged() {
        let got = classify_thumbdv_failure_with(&[], |_| Ok(()));
        assert_eq!(got, ThumbDvFailure::Unplugged);
    }

    #[test]
    fn candidate_busy_names_the_port() {
        let port = "/dev/cu.usbserial-TESTSER1".to_string();
        let got = classify_thumbdv_failure_with(std::slice::from_ref(&port), |p| {
            assert_eq!(p, port, "must trial-open the candidate it was given");
            Err(io::Error::from(io::ErrorKind::ResourceBusy))
        });
        assert_eq!(got, ThumbDvFailure::Busy { port: port.clone() });
        assert_eq!(
            got.message(),
            format!("ThumbDV at {port} is busy — another process has it open")
        );
    }

    #[test]
    fn candidate_permission_denied_also_counts_as_busy() {
        // Some setups (e.g. a udev rule that hasn't granted access yet)
        // surface a held-by-someone-else port as permission-denied rather
        // than EBUSY -- both read the same to an operator: "I can't have
        // this port, something else does."
        let port = "/dev/cu.usbserial-XYZ".to_string();
        let got = classify_thumbdv_failure_with(std::slice::from_ref(&port), |_| {
            Err(io::Error::from(io::ErrorKind::PermissionDenied))
        });
        assert_eq!(got, ThumbDvFailure::Busy { port });
    }

    #[test]
    fn candidate_present_but_other_error_is_not_busy() {
        // A candidate that fails to open for some unrelated reason (e.g. it
        // briefly vanished, or a transient I/O error) is neither
        // "unplugged" (a candidate DID show up) nor "busy" (nothing said
        // someone else has it) -- `Other` is the honest answer.
        let got = classify_thumbdv_failure_with(&["/dev/cu.usbserial-GHOST".to_string()], |_| {
            Err(io::Error::from(io::ErrorKind::NotFound))
        });
        assert_eq!(got, ThumbDvFailure::Other);
    }

    #[test]
    fn first_candidate_free_second_busy_still_finds_the_busy_one() {
        // Real machines can have more than one FTDI VID/PID-matching serial
        // device attached; the busy one might not be first in the scan.
        let free = "/dev/cu.usbserial-FREE".to_string();
        let busy = "/dev/cu.usbserial-BUSY".to_string();
        let candidates = [free, busy.clone()];
        let got = classify_thumbdv_failure_with(&candidates, |p| {
            if p == busy {
                Err(io::Error::from(io::ErrorKind::ResourceBusy))
            } else {
                Ok(())
            }
        });
        assert_eq!(got, ThumbDvFailure::Busy { port: busy });
    }

    #[test]
    fn every_candidate_opens_fine_is_other_not_busy_or_unplugged() {
        // Pathological (detect() just failed, yet every candidate opens
        // clean here) -- can't be "unplugged" (a candidate exists) or "busy"
        // (nothing refused to open); `Other` is the only honest answer.
        let got = classify_thumbdv_failure_with(&["/dev/cu.usbserial-OK".to_string()], |_| Ok(()));
        assert_eq!(got, ThumbDvFailure::Other);
    }

    #[test]
    fn unplugged_message_matches_the_spec_wording() {
        assert_eq!(
            ThumbDvFailure::Unplugged.message(),
            "no ThumbDV detected — plug in the dongle and try again"
        );
    }

    // ---- IAX_THUMBDV_PORT: narrows the trusted scan, never widens it ----
    //
    // ON-AIR SAFETY. The trusted-serial filter in
    // `SerialTransport::candidate_ports_trusted()` is the only thing keeping
    // every opener in this crate away from a USB radio interface's or CAT
    // cable's serial port (opening one asserts DTR/RTS, which on the
    // reference AllScan UCI150 is the transmitter keying line). The env override must therefore be able to
    // SELECT among scanned candidates and nothing else; the tests below pin
    // that. They use the injected `thumbdv_candidate_ports_from` seam, so
    // they assert the policy without depending on what is plugged into the
    // machine running them.

    #[test]
    fn env_override_narrows_the_scan_to_the_pinned_candidate() {
        let scanned = [
            "/dev/cu.usbserial-AAA".to_string(),
            "/dev/cu.usbserial-BBB".to_string(),
        ];
        assert_eq!(
            thumbdv_candidate_ports_from(Some("/dev/cu.usbserial-BBB"), &scanned),
            vec!["/dev/cu.usbserial-BBB".to_string()],
            "the override must pick WHICH scanned ThumbDV to use — spec §4's whole purpose"
        );
    }

    #[test]
    fn env_override_naming_an_unscanned_port_yields_no_candidates() {
        // The hazard case: an operator with several USB-serial devices sets
        // IAX_THUMBDV_PORT to the wrong one — the UCI150's WCH CH343 port,
        // which the VID/PID scan deliberately excludes. Every opener in this
        // crate walks this candidate list (including
        // `classify_thumbdv_failure`'s trial open, which runs on the FAILURE
        // path), so a non-empty result here means a radio interface's tty
        // gets opened and its transmitter keyed. It must be empty.
        let scanned = ["/dev/cu.usbserial-TESTSER1".to_string()];
        assert!(
            thumbdv_candidate_ports_from(Some("/dev/cu.wchusbserial5B210098201"), &scanned)
                .is_empty(),
            "IAX_THUMBDV_PORT must NEVER be able to name a port the FTDI VID/PID scan rejected"
        );
    }

    #[test]
    fn no_env_override_returns_the_scan_verbatim() {
        let scanned = ["/dev/cu.usbserial-TESTSER1".to_string()];
        assert_eq!(
            thumbdv_candidate_ports_from(None, &scanned),
            scanned.to_vec(),
            "with no override the VID/PID scan is used exactly as-is"
        );
    }

    #[test]
    fn env_override_is_read_from_the_environment() {
        let _guard = env_lock();
        // SAFETY: serialized by `env_lock`; no other thread reads or writes
        // `IAX_THUMBDV_PORT` while the guard is held.
        unsafe {
            std::env::set_var("IAX_THUMBDV_PORT", "/dev/cu.usbserial-PINNED");
        }
        let override_val = thumbdv_port_override();
        // A path no scan can return, under a made-up trusted serial, so this
        // also proves the end-to-end refusal (it enumerates; it opens
        // nothing).
        let candidates = trusted_sticks(&super::VocoderTrust::new(["TESTSER1"]));
        // SAFETY: same serialization as the `set_var` above.
        unsafe {
            std::env::remove_var("IAX_THUMBDV_PORT");
        }

        assert_eq!(override_val, Some("/dev/cu.usbserial-PINNED".to_string()));
        assert!(
            candidates.is_empty(),
            "a pinned path the scan never produced must be refused, got {candidates:?}"
        );
    }

    #[test]
    fn empty_env_override_is_treated_as_unset() {
        let _guard = env_lock();
        // SAFETY: serialized by `env_lock`.
        unsafe {
            std::env::set_var("IAX_THUMBDV_PORT", "");
        }
        let override_val = thumbdv_port_override();
        // SAFETY: same serialization as the `set_var` above.
        unsafe {
            std::env::remove_var("IAX_THUMBDV_PORT");
        }
        assert_eq!(
            override_val, None,
            "an empty IAX_THUMBDV_PORT must not pin to an empty path"
        );
    }

    #[test]
    fn classify_thumbdv_failure_is_callable_and_does_not_panic() {
        // Smoke test of the real (non-injected) entry point. It walks
        // `thumbdv_candidate_ports()` and TRIAL-OPENS each match, i.e. it
        // physically opens the real dongle when one is attached — so it sits
        // behind the same `IAX_THUMBDV_TESTS` gate spec §5 requires of every
        // hardware-touching test, and takes the hardware lock. Full branch
        // coverage of the logic itself comes from the
        // `classify_thumbdv_failure_with` seam above, with no I/O at all.
        if !hardware_opted_in() {
            return;
        }
        let _hw = hardware_lock();
        let _ = classify_thumbdv_failure(&hardware_trust());
    }

    #[test]
    fn hardware_busy_classification_names_the_held_port() {
        // The ONE brief real check this task's instructions allow: hold the
        // real ThumbDV ourselves (standing in for "another process already
        // has it"), confirm `classify_thumbdv_failure` reports it as `Busy`
        // and names the exact port, then release it immediately -- the
        // `drop` happens BEFORE any assertion that could panic, so the port
        // is left closed and free even if this test fails.
        if !hardware_opted_in() {
            return;
        }
        let _hw = hardware_lock();
        let candidates: Vec<String> = trusted_sticks(&hardware_trust())
            .into_iter()
            .map(|s| s.port)
            .collect();
        assert!(
            !candidates.is_empty(),
            "IAX_THUMBDV_TESTS=1 requires a ThumbDV attached"
        );
        let port = candidates[0].clone();
        let held = ambe_thumbdv::SerialTransport::open(&port, 460_800)
            .expect("port must be free for this check to mean anything");

        let failure = classify_thumbdv_failure(&hardware_trust());
        drop(held); // release BEFORE asserting, so a failed assertion never leaves it held

        assert_eq!(failure, ThumbDvFailure::Busy { port: port.clone() });
        assert_eq!(
            failure.message(),
            format!("ThumbDV at {port} is busy — another process has it open")
        );
    }
}

// ---------------------------------------------------------------------
// Vocoder trust (on-air safety). Every listing is synthetic and every
// transport is a counting fake: nothing here enumerates or opens a real
// serial port. The serials are made up.
// ---------------------------------------------------------------------

#[cfg(all(test, feature = "ambe-hw"))]
mod vocoder_trust_hw_tests {
    use super::test_support::with_no_thumbdv;
    use super::{
        AmbeBackend, MODEL_AMBE3000, MODEL_AMBE3003, NO_TRUSTED_VOCODER, ThumbDvFailure,
        VocoderCandidate, VocoderEnrolment, VocoderMode, VocoderTrust, classify_thumbdv_failure,
        enrol_vocoder_with, open_ambe, open_ambe_stream, open_first_with, planned_sticks_from,
        thumbdv_present,
    };
    use crate::stick::{AttachedStick, StickChoice, StickFamily};
    use ambe_thumbdv::{
        FT_X_PID, FTDI_VID, MockTransport, Transport, UsbListing, XOMBE_CDC_PID, XOMBE_VID,
    };
    use std::cell::Cell;
    use std::io;
    use std::time::Duration;

    fn ftx(port: &str, serial: &str, product: &str) -> UsbListing {
        UsbListing {
            port_name: port.to_string(),
            vid: FTDI_VID,
            pid: FT_X_PID,
            serial_number: Some(serial.to_string()),
            product: Some(product.to_string()),
            manufacturer: None,
        }
    }

    const XOMBE_PORT: &str = "/dev/cu.usbmodem-XOMBE1";

    fn xombe(serial: &str) -> UsbListing {
        UsbListing {
            port_name: XOMBE_PORT.to_string(),
            vid: XOMBE_VID,
            pid: XOMBE_CDC_PID,
            serial_number: Some(serial.to_string()),
            product: Some("xombe-stick".to_string()),
            manufacturer: Some("x0rro".to_string()),
        }
    }

    /// The ports a plan names, in order.
    fn trusted_candidate_ports_from(
        pinned: Option<&str>,
        listing: &[UsbListing],
        trust: &VocoderTrust,
    ) -> Vec<String> {
        planned_sticks_from(pinned, listing, trust)
            .into_iter()
            .map(|s| s.port)
            .collect()
    }

    fn stick_listing_with_xombe_first() -> Vec<UsbListing> {
        vec![
            xombe("XOMBE1"),
            ftx(STICK1, "TESTSER1", "FT230X Basic UART"),
        ]
    }

    const CAT: &str = "/dev/cu.usbserial-CATCABLE";
    const STICK1: &str = "/dev/cu.usbserial-TESTSER1";
    const STICK2: &str = "/dev/cu.usbserial-TESTSER2";

    fn bench() -> Vec<UsbListing> {
        vec![
            ftx(STICK1, "TESTSER1", "FT230X Basic UART"),
            ftx(CAT, "CATCABLE", "FT231X USB UART"),
            ftx(STICK2, "TESTSER2", "FT230X Basic UART"),
        ]
    }

    // ---- The rule: only trusted serials are candidates --------------------

    #[test]
    fn an_untrusted_cat_cable_is_never_a_candidate() {
        let alone = [ftx(CAT, "CATCABLE", "FT231X USB UART")];
        let trust = VocoderTrust::new(["TESTSER1"]);
        assert_eq!(
            trusted_candidate_ports_from(None, &alone, &trust),
            [] as [std::string::String; 0]
        );
        assert!(
            trusted_candidate_ports_from(Some(CAT), &alone, &trust).is_empty(),
            "IAX_THUMBDV_PORT naming the cable must not make it a candidate"
        );
        assert_eq!(
            trusted_candidate_ports_from(Some(CAT), &bench(), &trust),
            [] as [std::string::String; 0]
        );
    }

    #[test]
    fn empty_trust_means_no_candidates_and_no_open_attempt() {
        let opens = Cell::new(0usize);
        let ports = planned_sticks_from(None, &bench(), &VocoderTrust::none());
        let got = open_first_with(
            &ports,
            |_p, _b| {
                opens.set(opens.get() + 1);
                Ok(MockTransport::new())
            },
            |_t, _f| Ok::<(), ()>(()),
        );
        assert_eq!(ports, [] as [AttachedStick; 0]);
        assert!(got.is_none());
        assert_eq!(
            opens.get(),
            0,
            "an empty trust list must never open anything"
        );
        // Pinned, too: a pin cannot conjure a candidate out of empty trust.
        assert_eq!(
            trusted_candidate_ports_from(Some(STICK1), &bench(), &VocoderTrust::none()),
            [] as [std::string::String; 0]
        );
    }

    #[test]
    fn only_trusted_ports_are_ever_opened() {
        let opened = std::cell::RefCell::new(Vec::new());
        let trust = VocoderTrust::new(["TESTSER2"]);
        let ports = planned_sticks_from(None, &bench(), &trust);
        let _ = open_first_with(
            &ports,
            |p, _b| {
                opened.borrow_mut().push(p.to_string());
                Err::<MockTransport, _>(io::Error::from(io::ErrorKind::NotFound))
            },
            |_t, _f| Ok::<(), ()>(()),
        );
        let opened = opened.into_inner();
        assert_ne!(opened, [] as [std::string::String; 0]);
        assert!(
            opened.iter().all(|p| p == STICK2),
            "only the trusted stick may be opened, got {opened:?}"
        );
    }

    #[test]
    fn the_pin_narrows_within_the_trusted_list() {
        let trust = VocoderTrust::new(["TESTSER1", "TESTSER2"]);
        assert_eq!(
            trusted_candidate_ports_from(Some(STICK2), &bench(), &trust),
            vec![STICK2.to_string()]
        );
        assert_eq!(
            trusted_candidate_ports_from(None, &bench(), &trust),
            vec![STICK1.to_string(), STICK2.to_string()]
        );
    }

    #[test]
    fn a_pin_outside_the_trusted_list_is_refused() {
        let trust = VocoderTrust::new(["TESTSER1"]);
        // A real FT-X stick, but not a trusted one.
        assert_eq!(
            trusted_candidate_ports_from(Some(STICK2), &bench(), &trust),
            [] as [std::string::String; 0]
        );
        // Something that is not even enumerated.
        assert_eq!(
            trusted_candidate_ports_from(Some("/dev/cu.wchusbserialRADIO"), &bench(), &trust),
            [] as [std::string::String; 0]
        );
    }

    // ---- The plan: Automatic order, the chosen stick, the pin --------------

    #[test]
    fn planned_sticks_follow_the_automatic_order() {
        let trust = VocoderTrust::new(["XOMBE1", "TESTSER1"]);
        let plan = planned_sticks_from(None, &stick_listing_with_xombe_first(), &trust);
        let got: Vec<(&str, StickFamily)> = plan
            .iter()
            .map(|s| (s.port.as_str(), s.kind.family))
            .collect();
        assert_eq!(
            got,
            vec![
                (STICK1, StickFamily::Dvsi),
                (XOMBE_PORT, StickFamily::Xombe)
            ],
            "the DVstick goes first even though the xombe is listed first"
        );
    }

    #[test]
    fn a_chosen_xombe_is_the_only_planned_stick() {
        let trust = VocoderTrust::new(["XOMBE1", "TESTSER1"])
            .with_choice(StickChoice::Serial("XOMBE1".into()));
        let plan = planned_sticks_from(None, &stick_listing_with_xombe_first(), &trust);
        assert_eq!(plan.len(), 1);
        assert_eq!(plan[0].port, XOMBE_PORT);
        assert_eq!(plan[0].kind.family, StickFamily::Xombe);
    }

    #[test]
    fn the_pin_still_narrows_the_plan_and_never_widens_it() {
        let trust = VocoderTrust::new(["XOMBE1", "TESTSER1"]);
        let mut listing = stick_listing_with_xombe_first();
        listing.push(ftx(CAT, "CATCABLE", "FT231X USB UART"));
        let plan = planned_sticks_from(Some(XOMBE_PORT), &listing, &trust);
        assert_eq!(plan.len(), 1);
        assert_eq!(plan[0].port, XOMBE_PORT);
        assert!(
            planned_sticks_from(Some(CAT), &listing, &trust).is_empty(),
            "a pin naming an untrusted CAT cable yields nothing"
        );
    }

    #[test]
    fn open_first_with_hands_each_stick_its_family() {
        let trust = VocoderTrust::new(["XOMBE1", "TESTSER1"]);
        let plan = planned_sticks_from(None, &stick_listing_with_xombe_first(), &trust);
        let opens = Cell::new(0usize);
        let seen = std::cell::RefCell::new(Vec::new());
        let got = open_first_with(
            &plan,
            |_p, _b| {
                opens.set(opens.get() + 1);
                Ok(MockTransport::new())
            },
            |_t, fam| {
                seen.borrow_mut().push(fam);
                Ok::<(), ()>(())
            },
        );
        assert!(got.is_some());
        assert_eq!(seen.into_inner(), vec![StickFamily::Dvsi]);
        assert_eq!(opens.get(), 1);

        // The DVstick fails at both bauds, so the xombe is tried next.
        let seen = std::cell::RefCell::new(Vec::new());
        let got = open_first_with(
            &plan,
            |_p, _b| Ok(MockTransport::new()),
            |_t, fam| {
                seen.borrow_mut().push(fam);
                if fam == StickFamily::Dvsi {
                    Err(())
                } else {
                    Ok(())
                }
            },
        );
        assert!(got.is_some());
        assert_eq!(
            seen.into_inner(),
            vec![StickFamily::Dvsi, StickFamily::Dvsi, StickFamily::Xombe]
        );
    }

    #[test]
    fn a_chosen_busy_stick_is_not_replaced_by_another() {
        let trust = VocoderTrust::new(["XOMBE1", "TESTSER1"])
            .with_choice(StickChoice::Serial("XOMBE1".into()));
        let plan = planned_sticks_from(None, &stick_listing_with_xombe_first(), &trust);
        let opened = std::cell::RefCell::new(Vec::new());
        let got = open_first_with(
            &plan,
            |p, _b| {
                opened.borrow_mut().push(p.to_string());
                Err::<MockTransport, _>(io::Error::from(io::ErrorKind::PermissionDenied))
            },
            |_t, _f| Ok::<(), ()>(()),
        );
        assert!(got.is_none());
        let opened = opened.into_inner();
        assert_ne!(opened, [] as [std::string::String; 0]);
        assert!(
            opened.iter().all(|p| p == XOMBE_PORT),
            "the DVstick must never be opened, got {opened:?}"
        );
    }

    // ---- Real entry points with an empty trust list -----------------------
    //
    // An empty list returns before enumeration, so these are safe on a
    // machine with sticks and radio cables attached.

    #[test]
    fn real_openers_refuse_with_empty_trust() {
        let none = VocoderTrust::none();
        assert!(open_ambe(Some(AmbeBackend::Hardware), &none).is_none());
        assert!(open_ambe_stream(Some(AmbeBackend::Hardware), VocoderMode::Dstar, &none).is_none());
        assert!(open_ambe_stream(None, VocoderMode::Dmr, &none).is_none());
        assert!(!thumbdv_present(&none));
    }

    #[test]
    fn empty_trust_classifies_as_no_trusted_vocoder() {
        let f = classify_thumbdv_failure(&VocoderTrust::none());
        assert_eq!(f, ThumbDvFailure::NoTrustedVocoder);
        assert_eq!(f.message(), NO_TRUSTED_VOCODER);
        assert_eq!(
            NO_TRUSTED_VOCODER,
            "No trusted vocoder — add one in Settings → Hardware"
        );
    }

    #[test]
    fn a_trusted_but_pinned_away_list_opens_nothing() {
        // A trusted serial that is not attached, plus a pin at a path that
        // is not enumerated: the strict path, end to end, opening nothing.
        let r = with_no_thumbdv(|| {
            open_ambe_stream(None, VocoderMode::Dstar, &VocoderTrust::new(["TESTSER9"]))
                .map(|(_, b)| b)
        });
        assert_eq!(r, None);
    }

    // ---- Enrolment against a fake transport -------------------------------

    struct Fake {
        replies: Vec<Vec<u8>>,
        pending: Option<Vec<u8>>,
        log: std::rc::Rc<std::cell::RefCell<Vec<&'static str>>>,
    }

    // `Transport: Send`; the tests are single-threaded, and the `Rc` never
    // leaves this thread.
    unsafe impl Send for Fake {}

    impl Transport for Fake {
        fn send(&mut self, _b: &[u8]) -> io::Result<()> {
            self.log.borrow_mut().push("send");
            self.pending = (!self.replies.is_empty()).then(|| self.replies.remove(0));
            Ok(())
        }
        fn recv_some(&mut self, buf: &mut [u8], _t: Duration) -> io::Result<usize> {
            Ok(self.pending.take().map_or(0, |r| {
                buf[..r.len()].copy_from_slice(&r);
                r.len()
            }))
        }
        fn deassert_control_lines(&mut self) -> io::Result<()> {
            self.log.borrow_mut().push("deassert");
            Ok(())
        }
    }

    impl Drop for Fake {
        fn drop(&mut self) {
            self.log.borrow_mut().push("close");
        }
    }

    fn prodid(s: &[u8]) -> Vec<u8> {
        let len = u16::try_from(1 + s.len()).unwrap();
        let mut v = vec![0x61];
        v.extend_from_slice(&len.to_be_bytes());
        v.extend_from_slice(&[0x00, 0x30]);
        v.extend_from_slice(s);
        v
    }

    const READY: [u8; 5] = [0x61, 0x00, 0x01, 0x00, 0x39];

    fn candidates() -> Vec<VocoderCandidate> {
        vec![
            VocoderCandidate {
                serial: "TESTSER1".into(),
                port: STICK1.into(),
                product: None,
                vid: 0x0403,
                pid: 0x6015,
                family: StickFamily::Dvsi,
            },
            VocoderCandidate {
                serial: "CATCABLE".into(),
                port: CAT.into(),
                product: None,
                vid: 0x0403,
                pid: 0x6015,
                family: StickFamily::Dvsi,
            },
        ]
    }

    fn enrol(
        serial: &str,
        replies: &[Vec<u8>],
    ) -> (VocoderEnrolment, Vec<&'static str>, Vec<String>) {
        let log = std::rc::Rc::new(std::cell::RefCell::new(Vec::new()));
        let opened = std::cell::RefCell::new(Vec::new());
        let out = enrol_vocoder_with(serial, &candidates(), |p, baud| {
            opened.borrow_mut().push(p.to_string());
            // Scripted replies come at the AMBE-3000's rates; at the
            // AMBE-3003's 921 600 the port is silent, as a DVstick 30 is.
            let replies = if baud == crate::ambe3003::BAUD_3003 {
                Vec::new()
            } else {
                replies.to_vec()
            };
            Ok(Fake {
                replies,
                pending: None,
                log: std::rc::Rc::clone(&log),
            })
        });
        let ops = log.borrow().clone();
        (out, ops, opened.into_inner())
    }

    #[test]
    fn enrolling_an_ambe3000_trusts_it() {
        let (out, ops, opened) = enrol("TESTSER1", &[READY.to_vec(), prodid(b"AMBE3000R\0")]);
        assert_eq!(
            out,
            VocoderEnrolment::Trusted {
                serial: "TESTSER1".into(),
                port: STICK1.into(),
                prodid: "AMBE3000R".into(),
                model: MODEL_AMBE3000.into(),
            }
        );
        assert!(out.is_trusted());
        assert!(
            opened.iter().all(|p| p == STICK1),
            "only the chosen port is opened: {opened:?}"
        );
        assert_eq!(
            ops.first(),
            Some(&"deassert"),
            "DTR/RTS low before any write: {ops:?}"
        );
        assert_eq!(ops.last(), Some(&"close"));
    }

    #[test]
    fn an_ambe3003_answering_the_3000_probe_is_trusted_as_a_3003() {
        let (out, _, _) = enrol("TESTSER1", &[READY.to_vec(), prodid(b"AMBE3003F\0")]);
        assert!(out.is_trusted());
        assert_eq!(out.model(), Some(MODEL_AMBE3003));
        assert_eq!(out.trust_entry().as_deref(), Some("TESTSER1=AMBE3003"));
    }

    /// `b` as lower-case hex, for the send log.
    fn hex_bytes(b: &[u8]) -> String {
        use std::fmt::Write as _;
        b.iter().fold(String::new(), |mut out, x| {
            let _ = write!(out, "{x:02x}");
            out
        })
    }

    /// A port that is a simulated `DVstick` 33 at 921 600 baud (or an AMBE-3000
    /// at 460 800, with `ambe3000`) and silent at every other rate, logging
    /// what happens to it.
    struct ByBaud {
        sim3003: Option<crate::ambe_sim::Sim3003>,
        sim3000: Option<crate::ambe_sim::SimTransport>,
        log: std::rc::Rc<std::cell::RefCell<Vec<String>>>,
    }

    // As `Fake`: single-threaded tests, the `Rc` never leaves this thread.
    unsafe impl Send for ByBaud {}

    impl Transport for ByBaud {
        fn send(&mut self, b: &[u8]) -> io::Result<()> {
            let hex = hex_bytes(b);
            self.log.borrow_mut().push(format!("send {hex}"));
            if let Some(s) = &mut self.sim3003 {
                s.send(b)?;
            }
            if let Some(s) = &mut self.sim3000 {
                s.send(b)?;
            }
            Ok(())
        }
        fn recv_some(&mut self, buf: &mut [u8], t: Duration) -> io::Result<usize> {
            if let Some(s) = &mut self.sim3003 {
                return s.recv_some(buf, t);
            }
            if let Some(s) = &mut self.sim3000 {
                return s.recv_some(buf, t);
            }
            std::thread::sleep(t.min(Duration::from_millis(1)));
            Ok(0)
        }
        fn deassert_control_lines(&mut self) -> io::Result<()> {
            self.log.borrow_mut().push("deassert".into());
            Ok(())
        }
    }

    impl Drop for ByBaud {
        fn drop(&mut self) {
            self.log.borrow_mut().push("close".into());
        }
    }

    fn enrol_by_baud(
        ambe3000: bool,
    ) -> (
        VocoderEnrolment,
        Vec<String>,
        Vec<std::sync::Arc<std::sync::Mutex<crate::ambe_sim::Sim3003Stats>>>,
    ) {
        let log = std::rc::Rc::new(std::cell::RefCell::new(Vec::new()));
        let stats = std::cell::RefCell::new(Vec::new());
        let cands = vec![VocoderCandidate {
            serial: "TESTSER3".into(),
            port: "/dev/cu.usbserial-TESTSER3".into(),
            product: None,
            vid: 0x0403,
            pid: 0x6015,
            family: crate::stick::StickFamily::Dvsi,
        }];
        let out = enrol_vocoder_with("TESTSER3", &cands, |_p, baud| {
            log.borrow_mut().push(format!("open {baud}"));
            let sim3003 = (!ambe3000 && baud == crate::ambe3003::BAUD_3003).then(|| {
                let s = crate::ambe_sim::Sim3003::new();
                stats.borrow_mut().push(s.stats());
                s
            });
            let sim3000 = (ambe3000 && baud == 460_800).then(crate::ambe_sim::SimTransport::new);
            Ok(ByBaud {
                sim3003,
                sim3000,
                log: std::rc::Rc::clone(&log),
            })
        });
        let ops = log.borrow().clone();
        (out, ops, stats.into_inner())
    }

    #[test]
    fn enrolling_a_dvstick_33_at_921600_with_parity_trusts_it_as_an_ambe3003() {
        let (out, ops, stats) = enrol_by_baud(false);
        assert_eq!(
            out,
            VocoderEnrolment::Trusted {
                serial: "TESTSER3".into(),
                port: "/dev/cu.usbserial-TESTSER3".into(),
                prodid: "AMBE3003F".into(),
                model: MODEL_AMBE3003.into(),
            }
        );
        assert_eq!(out.trust_entry().as_deref(), Some("TESTSER3=AMBE3003"));
        // The 3003's own rate only: a PRODID question, then the handshake.
        // A DVstick 33 never hears 460 800 or 230 400 (iax-dv33deaf).
        let opens: Vec<&String> = ops.iter().filter(|o| o.starts_with("open")).collect();
        assert_eq!(opens, ["open 921600", "open 921600"]);
        // Every open is followed at once by DTR/RTS low, before any write,
        // and closed again.
        for (i, o) in ops.iter().enumerate() {
            if o.starts_with("open") {
                assert_eq!(ops[i + 1], "deassert", "{ops:?}");
            }
        }
        let closes = ops.iter().filter(|o| *o == "close").count();
        assert_eq!(closes, 2, "{ops:?}");
        assert_eq!(ops.last().map(String::as_str), Some("close"));
        // The question reset nothing; the handshake reset the chip and reset
        // it again before closing, which leaves it with parity back on, as it
        // powered up.
        assert_eq!(stats.len(), 2);
        let q = stats[0].lock().unwrap().clone();
        assert_eq!(q.chip_resets, 0, "{q:?}");
        assert_eq!(q.seen, [(0, 0x30)], "only PRODID before an answer: {q:?}");
        let s = stats[1].lock().unwrap().clone();
        assert_eq!(s.chip_resets, 2, "{s:?}");
        assert!(
            s.dropped_without_parity == 0,
            "every packet reached it: {s:?}"
        );
    }

    #[test]
    fn an_ambe3000_is_asked_at_921600_without_a_reset_then_trusted_at_460800() {
        let (out, ops, _) = enrol_by_baud(true);
        assert_eq!(out.model(), Some(MODEL_AMBE3000));
        assert_eq!(out.trust_entry().as_deref(), Some("TESTSER3"));
        let opens: Vec<&String> = ops.iter().filter(|o| o.starts_with("open")).collect();
        assert_eq!(opens, ["open 921600", "open 460800"]);
        // At 921 600, before anything answered: two PRODID requests (with and
        // without the parity field) and nothing else — no zero flush and no
        // reset, either of which a stick at another rate could read as a
        // serial break.
        let at_921600: Vec<&String> = ops
            .iter()
            .skip_while(|o| *o != "open 921600")
            .take_while(|o| *o != "open 460800")
            .filter(|o| o.starts_with("send"))
            .collect();
        let parity_prodid = crate::ambe3003::parity_packet(0, &[0x30]);
        let plain_prodid = crate::ambe3003::dvsi_packet(0, &[0x30]);
        let hex = |b: &[u8]| -> String { format!("send {}", hex_bytes(b)) };
        assert_eq!(at_921600, [&hex(&parity_prodid), &hex(&plain_prodid)]);
    }

    #[test]
    fn a_33_that_answered_at_921600_is_never_tried_at_a_slower_rate() {
        // It answers the PRODID question, then goes quiet for the handshake:
        // the outcome is "no answer", and the AMBE-3000 probe, whose bytes a
        // 33 can read as a serial break, is never run.
        let log = std::rc::Rc::new(std::cell::RefCell::new(Vec::new()));
        let opens = std::cell::Cell::new(0);
        let cands = vec![VocoderCandidate {
            serial: "TESTSER3".into(),
            port: "/dev/cu.usbserial-TESTSER3".into(),
            product: None,
            vid: 0x0403,
            pid: 0x6015,
            family: crate::stick::StickFamily::Dvsi,
        }];
        let out = enrol_vocoder_with("TESTSER3", &cands, |_p, baud| {
            log.borrow_mut().push(format!("open {baud}"));
            opens.set(opens.get() + 1);
            Ok(ByBaud {
                sim3003: (opens.get() == 1).then(crate::ambe_sim::Sim3003::new),
                sim3000: None,
                log: std::rc::Rc::clone(&log),
            })
        });
        assert_eq!(out.as_str(), "no_answer");
        let ops = log.borrow().clone();
        let opened: Vec<&String> = ops.iter().filter(|o| o.starts_with("open")).collect();
        assert_eq!(opened, ["open 921600", "open 921600"], "{ops:?}");
    }

    #[test]
    fn no_reset_is_written_at_921600_before_a_stick_answers_there() {
        // Silent everywhere: the PRODID questions at 921 600, then the
        // AMBE-3000 probe. No RESET (field 0x33) and no zero run goes out at
        // 921 600, because nothing answered there.
        let log = std::rc::Rc::new(std::cell::RefCell::new(Vec::new()));
        let cands = vec![VocoderCandidate {
            serial: "TESTSER3".into(),
            port: "/dev/cu.usbserial-TESTSER3".into(),
            product: None,
            vid: 0x0403,
            pid: 0x6015,
            family: crate::stick::StickFamily::Dvsi,
        }];
        let out = enrol_vocoder_with("TESTSER3", &cands, |_p, baud| {
            log.borrow_mut().push(format!("open {baud}"));
            Ok(ByBaud {
                sim3003: None,
                sim3000: None,
                log: std::rc::Rc::clone(&log),
            })
        });
        assert_eq!(out.as_str(), "no_answer");
        let ops = log.borrow().clone();
        let opens: Vec<&String> = ops.iter().filter(|o| o.starts_with("open")).collect();
        assert_eq!(opens, ["open 921600", "open 460800", "open 230400"]);
        let sent_at_921600: Vec<&String> = ops
            .iter()
            .skip_while(|o| *o != "open 921600")
            .take_while(|o| *o != "open 460800")
            .filter(|o| o.starts_with("send"))
            .collect();
        let hex = |b: &[u8]| -> String { format!("send {}", hex_bytes(b)) };
        let parity_prodid = hex(&crate::ambe3003::parity_packet(0, &[0x30]));
        let plain_prodid = hex(&crate::ambe3003::dvsi_packet(0, &[0x30]));
        assert_eq!(sent_at_921600, [&parity_prodid, &plain_prodid], "{ops:?}");
    }

    #[test]
    fn enrolling_a_garbage_replier_is_refused_and_closed() {
        let (out, ops, _) = enrol("CATCABLE", &[b"?;".to_vec(), b"?;".to_vec()]);
        assert_eq!(
            out,
            VocoderEnrolment::NoAnswer {
                serial: "CATCABLE".into(),
                port: CAT.into()
            }
        );
        assert!(out.message().contains("CAT/PTT cable"), "{}", out.message());
        let opens = ops.iter().filter(|o| **o == "deassert").count();
        let closes = ops.iter().filter(|o| **o == "close").count();
        assert_eq!(opens, closes, "every open is closed: {ops:?}");
        assert_eq!(opens, 3, "the 3003 question, then both 3000 rates: {ops:?}");
    }

    #[test]
    fn enrolling_a_silent_port_times_out_and_is_refused() {
        let (out, ops, _) = enrol("TESTSER1", &[]);
        assert_eq!(out.as_str(), "no_answer");
        assert_eq!(ops.last(), Some(&"close"));
    }

    #[test]
    fn enrolling_another_dvsi_part_is_unsupported_and_anything_else_wrong_device() {
        for part in [&b"AMBE4020\0"[..], b"AMBE2000\0"] {
            let (out, _, _) = enrol("TESTSER1", &[READY.to_vec(), prodid(part)]);
            assert_eq!(out.as_str(), "unsupported", "{out:?}");
            assert!(!out.is_trusted());
            assert_eq!(out.trust_entry(), None);
            assert!(out.message().contains("cannot drive"), "{}", out.message());
        }
        let (out, _, _) = enrol("TESTSER1", &[READY.to_vec(), prodid(b"XR5000\0")]);
        assert_eq!(out.as_str(), "wrong_device");
        assert!(!out.is_trusted());
    }

    #[test]
    fn enrolling_an_absent_serial_opens_nothing() {
        let (out, ops, opened) = enrol("TESTSER9", &[]);
        assert_eq!(
            out,
            VocoderEnrolment::NotFound {
                serial: "TESTSER9".into()
            }
        );
        assert!(opened.is_empty() && ops.is_empty());
    }

    #[test]
    fn enrolling_a_busy_port_is_open_failed() {
        let out = enrol_vocoder_with::<Fake, _>("TESTSER1", &candidates(), |_, _| {
            Err(io::Error::from(io::ErrorKind::ResourceBusy))
        });
        assert_eq!(out.as_str(), "open_failed");
    }
}

/// Backend selection (astar-dstar-perens): the software vocoder is D-Star
/// only, opened only by name, and the dongle stays the default. Every test
/// here runs with an EMPTY trust list, so nothing is enumerated or opened.
#[cfg(test)]
mod backend_selection_tests {
    use super::*;
    use crate::vocoder_choice::{
        DstarVocoder, SOFTWARE_DSTAR_VOCODER_NOT_COMPILED, software_dstar_vocoder_compiled,
    };

    #[test]
    fn only_dstar_may_have_a_software_backend() {
        assert!(software_backend_permitted(VocoderMode::Dstar));
        // AMBE+2 (US 8,359,197 until 2028-05-20): DMR, and System Fusion DN,
        // which NXDN shares. Hardware only, whatever the build.
        assert!(!software_backend_permitted(VocoderMode::Dmr));
        assert!(!software_backend_permitted(VocoderMode::YsfDn));
    }

    #[test]
    fn asking_for_software_never_opens_an_ambe_plus_2_mode() {
        let none = VocoderTrust::none();
        for mode in [VocoderMode::Dmr, VocoderMode::YsfDn] {
            assert!(
                open_ambe_stream(Some(AmbeBackend::Software), mode, &none).is_none(),
                "{mode:?} must never get a software vocoder"
            );
        }
    }

    #[test]
    fn no_preference_never_lands_on_software() {
        // Empty trust: no dongle can be found, and the answer is "nothing",
        // not a quiet software substitute.
        let none = VocoderTrust::none();
        assert!(open_ambe_stream(None, VocoderMode::Dstar, &none).is_none());
        assert!(open_ambe(None, &none).is_none());
        assert!(
            open_dstar_stream(DstarVocoder::Dongle, &none).is_err(),
            "the dongle choice with nothing trusted must fail, not fall back"
        );
    }

    #[test]
    fn software_for_dstar_follows_the_feature() {
        let none = VocoderTrust::none();
        let opened = open_ambe_stream(Some(AmbeBackend::Software), VocoderMode::Dstar, &none);
        assert_eq!(opened.is_some(), software_dstar_vocoder_compiled());
        if let Some((_, backend)) = opened {
            assert_eq!(backend, AmbeBackend::Software);
            assert_eq!(backend.as_str(), "software");
        }
        match open_dstar_stream(DstarVocoder::Software, &none) {
            Ok((_, backend)) => {
                assert!(software_dstar_vocoder_compiled());
                assert_eq!(backend, AmbeBackend::Software);
            }
            Err(message) => {
                assert!(!software_dstar_vocoder_compiled());
                assert_eq!(message, SOFTWARE_DSTAR_VOCODER_NOT_COMPILED);
            }
        }
        assert_eq!(
            open_ambe(Some(AmbeBackend::Software), &none).is_some(),
            software_dstar_vocoder_compiled()
        );
    }

    #[cfg(not(astar_vocals))]
    #[test]
    fn vocals_choice_without_the_crate_refuses_with_the_sentence() {
        let none = VocoderTrust::none();
        let err = open_dstar_stream(DstarVocoder::Vocals, &none)
            .err()
            .expect("no vocals crate, no stream");
        assert_eq!(err, crate::vocoder_choice::VOCALS_NOT_COMPILED_DSTAR);
        // Never a quiet substitute either.
        assert!(open_ambe_stream(Some(AmbeBackend::Vocals), VocoderMode::Dstar, &none).is_none());
        assert!(open_ambe(Some(AmbeBackend::Vocals), &none).is_none());
    }

    #[cfg(astar_vocals)]
    #[test]
    fn vocals_choice_with_the_crate_opens_without_a_dongle() {
        let none = VocoderTrust::none();
        let (_, backend) = open_dstar_stream(DstarVocoder::Vocals, &none).expect("opens");
        assert_eq!(backend, AmbeBackend::Vocals);
        assert!(open_ambe_stream(Some(AmbeBackend::Vocals), VocoderMode::Dmr, &none).is_none());
    }

    #[test]
    fn backend_abi_strings_are_fixed() {
        assert_eq!(AmbeBackend::Vocals.as_str(), "vocals");
        assert_eq!(AmbeBackend::Hardware.as_str(), "thumbdv");
        assert_eq!(AmbeBackend::Software.as_str(), "software");
    }
}
