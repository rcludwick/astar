// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! The C-ABI surface. Every `extern "C"` function is `#[no_mangle]`, wraps its
//! body in `catch_unwind`, and null-checks its handle/out-pointer arguments.
//!
//! cbindgen reads this module (via `lib.rs`) to emit `include/astar.h`.

#![allow(clippy::missing_safety_doc)]

use std::ffi::{CStr, CString, c_char, c_float, c_int, c_uint, c_void};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::Mutex;
use std::time::Duration;

use zeroize::Zeroize;

use astar_station::LinkMode;
use astar_station::{
    AnswerPolicy, Asl3Error, CallMode, CallStatus, CodecPolicy, DmrLoginOutcome, DtmfMode,
    ForcedReason, HeardEntry, InboundConfig, IncomingAuthPolicy, IncomingCallPolicy, Layout,
    MIN_PACKET_LOG_BYTES, MonitorState, NodeConfig, OperatingMode, PacketLogConfig, PortalAuth,
    PortalCredentials, PttSnapshot, PttSource, RecordRequest, RegisterConfig, Station,
    StationConfig, StationError, StationEvent, VocoderEnrolment, VocoderTrust, VoiceFormat,
    WgConfigError, WgLinkConfig,
};

// ---------------------------------------------------------------------------
// Opaque handle
// ---------------------------------------------------------------------------

/// Opaque station handle. Heap-allocated by [`iax_station_new`], freed by
/// [`iax_station_free`]. The only cross-boundary heap object; treat it as a
/// pointer you must not dereference, copy-and-free twice, or use after free.
pub struct IaxStation {
    inner: Station,
    /// The caller id of the most recently drained [`IaxEventKind::Incoming`]
    /// event, exposed via [`iax_station_incoming_from`]. Kept here (rather than
    /// embedded in the fixed-size [`IaxEvent`]) so the poll loop stays simple
    /// and bindings get a clean string accessor. Secret-free (a node id).
    last_incoming: Mutex<String>,
    /// The node label of the most recently drained link event, exposed via
    /// [`iax_station_link_event_node`] (iax-1075). Mirrors `last_incoming`.
    last_link_node: Mutex<String>,
    /// Detail text of the most recent failed call on this station, exposed
    /// via [`iax_station_last_error`].
    ///
    /// `IAX_ERR_*` codes are coarse by design — `IAX_ERR_AUDIO` alone covers
    /// a missing device, an unsupported config and a cpal build failure — so
    /// the code tells a caller which family failed and this tells them what
    /// actually happened.
    ///
    /// Secret-free by construction: it is `StationError`'s own `Display`,
    /// which renders `Portal` and `Resolve` as generic text with no
    /// underlying source precisely so a portal password embedded in an
    /// `Asl3Error` can never reach here. Every other variant's message is
    /// documented secret-free at its definition.
    last_error: Mutex<String>,
    /// The output device the most recent snapshot reported stopped, empty
    /// when none — read back by [`iax_station_speaker_stopped`]. Kept here
    /// rather than in the fixed-size [`IaxState`], which carries only the
    /// flag, exactly as `last_incoming` is. A device name, secret-free.
    speaker_stopped: Mutex<String>,
    /// The input device the most recent snapshot reported stopped, empty
    /// when none — read back by [`iax_station_mic_stopped`].
    mic_stopped: Mutex<String>,
    /// The `iax_station_picture_*` state: the pending picture, the picture
    /// on the air or last ended, and the last refusal. In memory only.
    #[cfg(feature = "sstv-tx")]
    picture: Mutex<PictureCell>,
}

/// What the `iax_station_picture_*` functions remember between calls. Only
/// with `sstv-tx`: without it those functions only refuse.
#[cfg(feature = "sstv-tx")]
#[derive(Default)]
struct PictureCell {
    /// The picture the last successful [`iax_station_picture_prepare`] made,
    /// with its index in the mode menu: exactly what the caller previewed,
    /// and what [`iax_station_picture_send`] sends.
    pending: Option<(astar_station::SstvPicture, usize)>,
    /// The picture on the air, or the last one to end, with its mode's name.
    current: Option<(std::sync::Arc<astar_station::PictureSend>, &'static str)>,
    /// Why the last send was refused, until the next prepare or send.
    refused: Option<astar_station::SendPictureError>,
    /// Bumped by every [`iax_station_picture_prepare`] as it starts: a
    /// prepare whose number is no longer current when its fit is done was
    /// overtaken by a newer one, and keeps nothing.
    generation: u64,
    /// Whether the last thing to bump `generation` was a discard rather
    /// than a newer prepare: it only changes what the overtaken prepare's
    /// last error says.
    discarded: bool,
    /// Test-only: the next prepare stops here after taking its number.
    #[cfg(feature = "test-hooks")]
    pause_next: Option<std::sync::Arc<PreparePause>>,
}

/// Test-only: holds one [`iax_station_picture_prepare`] after it has taken
/// its number and before it fits its image, so a test can start a second
/// prepare at exactly that moment. From
/// [`iax_station_pause_next_prepare_for_test`].
#[cfg(all(feature = "sstv-tx", feature = "test-hooks"))]
#[doc(hidden)]
pub struct PreparePause {
    reached: std::sync::Barrier,
    release: std::sync::Barrier,
}

#[cfg(all(feature = "sstv-tx", feature = "test-hooks"))]
impl PreparePause {
    /// Wait until the held prepare has reached the pause.
    pub fn wait_until_held(&self) {
        self.reached.wait();
    }

    /// Let the held prepare go on.
    pub fn release(&self) {
        self.release.wait();
    }
}

impl IaxStation {
    /// The handle around `inner`, with every remembered string empty.
    fn wrap(inner: Station) -> Self {
        Self {
            inner,
            last_incoming: Mutex::new(String::new()),
            last_link_node: Mutex::new(String::new()),
            last_error: Mutex::new(String::new()),
            speaker_stopped: Mutex::new(String::new()),
            mic_stopped: Mutex::new(String::new()),
            #[cfg(feature = "sstv-tx")]
            picture: Mutex::default(),
        }
    }

    /// Record `text` for [`iax_station_last_error`] and return `code`: the
    /// funnel for a failure that is not a `StationError`.
    #[cfg(feature = "sstv-tx")]
    fn fail_with(&self, code: c_int, text: &str) -> c_int {
        if let Ok(mut slot) = self.last_error.lock() {
            slot.clear();
            slot.push_str(text);
        }
        code
    }

    /// Remember which devices `s` reports stopped, so the string getters
    /// answer for the same snapshot the caller's flags came from.
    fn remember_stopped(&self, s: &astar_station::ConsoleState) {
        for (slot, name) in [
            (&self.speaker_stopped, &s.speaker_stopped),
            (&self.mic_stopped, &s.mic_stopped),
        ] {
            if let Ok(mut slot) = slot.lock() {
                let name = name.as_deref().unwrap_or("");
                if *slot != name {
                    slot.clear();
                    slot.push_str(name);
                }
            }
        }
    }

    /// Record `e`'s detail and return its code. The single funnel through
    /// which a `StationError` becomes an FFI result.
    fn fail(&self, e: &StationError) -> c_int {
        if let Ok(mut slot) = self.last_error.lock() {
            slot.clear();
            slot.push_str(&e.to_string());
        }
        err_code(e)
    }
}

// ---------------------------------------------------------------------------
// repr(C) types
// ---------------------------------------------------------------------------

/// Station configuration passed to [`iax_station_new`]. All fields are
/// **borrowed** `const char*` (the library copies what it needs; the caller
/// keeps ownership and may free them right after the call returns).
///
/// A NULL pointer means "unset": NULL `input`/`output` selects the system
/// default device; NULL `secret` defaults to the guest secret `"allstar"`; the
/// three `portal_*` fields enable the WT path only when **all three** are
/// non-NULL.
///
/// Note: there is intentionally no `secret`-in-snapshot field anywhere; the
/// `secret` here is an in-param consumed into the station, never echoed back.
#[repr(C)]
pub struct IaxConfig {
    /// Capture device name substring, or NULL for the system default.
    pub input: *const c_char,
    /// Playback device name substring, or NULL for the system default.
    pub output: *const c_char,
    /// `AllStar` portal user (WT path), or NULL.
    pub portal_user: *const c_char,
    /// `AllStar` portal password (WT path), or NULL. Consumed into the station's
    /// `PortalCredentials`; never stored in any out-struct or logged.
    pub portal_pass: *const c_char,
    /// `AllStar` node selector for token minting (WT path), or NULL. Optional:
    /// the portal mints without one, so NULL (or empty) means "no node" and
    /// the WT path is enabled by `portal_user` + `portal_pass` alone.
    pub portal_node: *const c_char,
    /// Guest secret, or NULL for the default `"allstar"`.
    pub secret: *const c_char,
    /// Codec negotiation policy for OUTBOUND calls placed by this station
    /// (iax-4348/iax-3e53), as a config string: `"ulaw_only"` (the library
    /// default), `"allow_slin"`, `"prefer_slin"`, or `"prefer_slin16"`
    /// (16 kHz wideband). NULL, empty, or `"default"` selects the library
    /// default. Any other string fails construction ([`iax_station_new`]
    /// returns NULL) rather than silently defaulting.
    ///
    /// Construction-time only — the station's audio pipeline rate is pinned
    /// by this policy when the engine is built, so there is deliberately no
    /// runtime setter; changing the policy means rebuilding the station.
    pub codec_policy: *const c_char,
    /// The ASL002 `AppAuth` `client-id` (a hyphenated UUID), or NULL. Generate
    /// it once per install and pass the same one every time: `AllStarLink`
    /// rate-limits on it. Not a credential. NULL, empty or not UUID-shaped
    /// makes the station generate one that lasts only as long as the station.
    pub app_client_id: *const c_char,
    /// How the station signs in to `AllStarLink` for a Web Transceiver-shaped
    /// dial: one of the `IAX_PORTAL_AUTH_*` values. 0
    /// ([`IAX_PORTAL_AUTH_WT_FIRST`]) is the default, so a zeroed struct keeps
    /// the Web Transceiver-then-`AppAuth` behaviour. Any other value fails
    /// construction ([`iax_station_new`] returns NULL).
    pub portal_auth: c_int,
}

/// `IaxConfig.portal_auth`: the Web Transceiver token, falling back to
/// `AppAuth`. The default (0).
pub const IAX_PORTAL_AUTH_WT_FIRST: c_int = 0;
/// `IaxConfig.portal_auth`: `AppAuth`, falling back to the Web Transceiver
/// token.
pub const IAX_PORTAL_AUTH_APPAUTH_FIRST: c_int = 1;
/// `IaxConfig.portal_auth`: `AppAuth` alone; the Web Transceiver endpoints are
/// never contacted.
pub const IAX_PORTAL_AUTH_APPAUTH_ONLY: c_int = 2;
/// `IaxConfig.portal_auth`: the Web Transceiver token alone; `AppAuth` is never
/// contacted.
pub const IAX_PORTAL_AUTH_WT_ONLY: c_int = 3;

/// The [`PortalAuth`] an `IaxConfig.portal_auth` value names, or `None`.
fn portal_auth_from_c(v: c_int) -> Option<PortalAuth> {
    match v {
        IAX_PORTAL_AUTH_WT_FIRST => Some(PortalAuth::WtFirst),
        IAX_PORTAL_AUTH_APPAUTH_FIRST => Some(PortalAuth::AppAuthFirst),
        IAX_PORTAL_AUTH_APPAUTH_ONLY => Some(PortalAuth::AppAuthOnly),
        IAX_PORTAL_AUTH_WT_ONLY => Some(PortalAuth::WtOnly),
        _ => None,
    }
}

/// Top-level operating mode. Mirrors `astar_station::OperatingMode`.
#[repr(C)]
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum IaxMode {
    /// Dial-out Web-Transceiver client (default).
    Wt = 0,
    /// Inbound IAX2 node (accept calls, bridge to the local handset).
    Node = 1,
}

/// Which mic noise-reduction chain is live. Mirrors
/// `astar_audio::DenoiseChain` (`docs/design/noise-suppression.md`).
///
/// Read-only. It exists because the 48 kHz guard is otherwise invisible: a
/// capture device that cannot offer 48 kHz silently gets the classical
/// chain, and that is indistinguishable from a bug without being told.
/// Discriminants are stable and mirrored on the Rust and Swift sides; add
/// variants at the end.
#[repr(C)]
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum IaxDenoiseChain {
    /// No mic lane is open, so no chain is running.
    NotCapturing = 0,
    /// Capturing, but noise reduction is switched off.
    Off = 1,
    /// Neural (RNNoise) at device rate, hum filter after it, no gate.
    Neural = 2,
    /// The classical hum filter + noise gate. Either the device could not
    /// give 48 kHz, or `ASTAR_MIC_DENOISE=legacy` asked for it.
    FilterGate = 3,
}

/// How [`iax_station_send_dtmf`] emits digits on the active call. Mirrors
/// `astar_station::DtmfMode` (iax-7fff).
#[repr(C)]
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum IaxDtmfMode {
    /// Synthesize the dual-tone waveform into the call's TX audio path
    /// (in-band; default) — for nodes/paths that only decode audio tones.
    InBand = 0,
    /// Send out-of-band IAX2 protocol DTMF frames (`DTMF BEGIN`/`DTMF END`) —
    /// what Asterisk/`AllStar` expects by default. The tone duration does not
    /// apply; the frame pair carries the digit only.
    Protocol = 1,
}

/// How a node answers inbound calls. Mirrors `astar_station::AnswerPolicy`.
#[repr(C)]
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum IaxAnswerPolicy {
    /// Auto-accept the inbound offer and bridge it to the local handset.
    Auto = 0,
    /// Surface the offer as an [`IaxEventKind::Incoming`] event; the operator
    /// then calls [`iax_station_answer`] / [`iax_station_reject`].
    Manual = 1,
}

/// Inbound-authentication policy for a node listener. Mirrors
/// `astar_iax::IncomingAuthPolicy`. Note: per-user credentials for `Required`
/// are not yet configurable across this ABI (a future revision); `Required`
/// with no credentials rejects everyone, so use `Off` for an open dev dial-in.
#[repr(C)]
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum IaxAuthPolicy {
    /// Every inbound NEW must authenticate (unknown user → REJECT).
    Required = 0,
    /// Challenge only if the peer's username maps to a held credential.
    Optional = 1,
    /// Never challenge (accept anonymous). Permissive — dev dial-in only.
    Off = 2,
}

/// Node-mode configuration passed to [`iax_station_set_node_config`].
///
/// **Secret-free by construction**: there is no password field anywhere here.
/// The registrar password (for `registrar`/`register_user`) is supplied only at
/// runtime through the callback registered via
/// [`iax_station_set_credential_resolver`]. All `const char*` are borrowed for
/// the duration of the call.
#[repr(C)]
pub struct IaxNodeConfig {
    /// Listener bind address `"host:port"`, or NULL for `"0.0.0.0:4569"`.
    pub bind: *const c_char,
    /// Auto vs manual answer.
    pub answer: IaxAnswerPolicy,
    /// Inbound auth policy.
    pub auth: IaxAuthPolicy,
    /// Upstream registrar `"host:port"` to register AS a node, or NULL to only
    /// listen (no registration). Resolve the node→host:port yourself.
    pub registrar: *const c_char,
    /// The node id to register AS (e.g. `"77777"`), required when `registrar`
    /// is non-NULL, otherwise ignored. May be NULL when not registering.
    pub register_user: *const c_char,
    /// Requested registration refresh interval in seconds, or `0` for `60`.
    pub refresh_secs: u32,
}

/// Resolve a registrar/auth username to its secret. Registered via
/// [`iax_station_set_credential_resolver`] and invoked by the library when it
/// needs the password (e.g. to answer a registrar's MD5 challenge).
///
/// Contract: write the NUL-terminated secret for `user` into `out` (a buffer of
/// `cap` bytes) and return [`IAX_OK`]; return any non-zero value to signal "no
/// secret" (the library treats the secret as empty). `user_data` is the opaque
/// pointer passed at registration time. The callback may be invoked from a
/// background thread, so whatever `user_data` points at must be thread-safe.
pub type IaxCredentialResolver = extern "C" fn(
    user: *const c_char,
    out: *mut c_char,
    cap: usize,
    user_data: *mut c_void,
) -> c_int;

/// Call lifecycle status. Mirrors `astar_station::CallStatus`, collapsing
/// `Hangup`/`Failed` into a single [`IaxStatus::Hangup`] (the human-readable
/// reason is available via [`iax_station_next_event`], not this enum).
#[repr(C)]
pub enum IaxStatus {
    /// No call in progress.
    Idle = 0,
    /// NEW sent, awaiting answer.
    Dialing = 1,
    /// Peer answered; media flowing.
    Answered = 2,
    /// Call ended (normal hangup or failed dial).
    Hangup = 3,
}

/// A snapshot of live call state. Caller-allocated; filled by
/// [`iax_station_snapshot`].
#[repr(C)]
pub struct IaxState {
    /// Current lifecycle status.
    pub status: IaxStatus,
    /// Local transmit (PTT) state.
    pub ptt: bool,
    /// Remote-keyed state.
    pub remote_ptt: bool,
    /// TX (transmitted, post-DSP) level in dBFS, `-60.0..=0.0`. Meters only
    /// while keyed; floors to -60 when unkeyed.
    pub tx_db: c_float,
    /// RX (decoded node audio) level in dBFS, `-60.0..=0.0`.
    pub rx_db: c_float,
    /// Continuous mic INPUT level in dBFS, `-60.0..=0.0`, metered even while
    /// unkeyed (post-gain, pre-noise-reduction). Drive VOX from this field, not
    /// `tx_db` (iax-5c30). A plain dBFS float, carrying no sensitive data.
    pub input_db: c_float,
    /// Smoothed round-trip estimate in milliseconds, or `-1` if unknown.
    pub rtt_ms: c_int,
    /// Current top-level operating mode (WT dial-out vs inbound Node).
    pub mode: IaxMode,
    /// Cumulative voice-ts-ladder re-anchors (>80 ms TX-clock drift events;
    /// iax-5530/iax-9e55). A growing value signals choppy TX. A plain `u64`
    /// health counter, credential-free.
    pub tx_reanchors: u64,
    /// Cumulative cpal capture overruns (dropped input buffers — holes in the
    /// captured mic PCM; iax-9e55) on the active call's routed mic. The lead
    /// suspect for choppy TX; `0` when monitor-only. A plain `u64` health
    /// counter, credential-free.
    pub tx_capture_overruns: u64,
    /// Cumulative RX underruns on the active call's output bus (iax-rxjb):
    /// device callbacks that got no audio at all while somebody was still
    /// talking. The receive-side counterpart of `tx_capture_overruns` — the
    /// number that grows while received audio stutters. `0` when idle. A plain
    /// `u64` health counter, credential-free.
    pub rx_underruns: u64,
    /// Estimated network jitter on the active call's receive path, ms
    /// (iax-rxjb). `0` when idle, or with the jitter buffer switched off.
    pub rx_jitter_ms: c_uint,
    /// Current RX jitter-buffer depth in ms (iax-rxjb): how much received
    /// audio is being held back to ride out the network. `0` when the buffer
    /// isn't running.
    pub rx_jb_depth_ms: c_uint,
    /// `jitterbuf.c`'s own `frames_lost`: frames the RX jitter buffer expected
    /// and did not play (iax-rxjb). Usually an interpolation over a frame that
    /// never arrived, but it also counts one the buffer chose to skip to
    /// shrink an over-deep cushion, and a late arrival gives one back.
    /// `0` when idle.
    pub rx_frames_lost: u64,
    /// Frames that arrived after their play time and were thrown away
    /// (iax-rxjb). `0` when idle.
    pub rx_frames_late: u64,
    /// Frames that arrived out of timestamp order (iax-rxjb). `0` when idle.
    pub rx_frames_ooo: u64,
    /// `true` while the RX jitter buffer is running (iax-rxjb). Reported so a
    /// client renders what the engine is doing, not what it last asked for.
    pub rx_jb_enabled: bool,
    /// Floor of the RX jitter buffer's adaptive depth in ms — the effective,
    /// clamped value (iax-rxjb).
    pub rx_jb_min_ms: c_uint,
    /// Ceiling of the RX jitter buffer's adaptive depth in ms — the effective,
    /// clamped value (iax-rxjb).
    pub rx_jb_max_ms: c_uint,
    /// Which mic noise-reduction chain is live (`IaxDenoiseChain`). A plain
    /// enum, credential-free.
    pub denoise_chain: IaxDenoiseChain,
    /// The rate the capture stream opened at, in Hz, or `0` when no mic lane
    /// is open. Pair it with `denoise_chain`: at 48000 the neural stage can
    /// run, below that it cannot and the classical chain is used instead. A
    /// plain sample rate, credential-free.
    pub denoise_device_rate: c_uint,
    /// `true` when `denoise_chain` was MEASURED from a running capture
    /// stream; `false` when it is a prediction of what the next one will do,
    /// from the current settings and the selected device's advertised rates.
    ///
    /// The idle prediction is why a UI can show this before anything is
    /// capturing, which is when it gets configured — but a prediction must
    /// not be presented as an observation, so render it differently.
    pub denoise_live: bool,
    /// Negotiated voice codec of the active call as its IAX2 format bit
    /// (iax-3e53): `0` = none (idle or still negotiating), `4` = G.711 µ-law,
    /// `8` = G.711 A-law, `64` = slin (8 kHz linear), `32768` = slin16
    /// (16 kHz wideband). A plain codec id, credential-free.
    pub negotiated_format: c_uint,
    /// Digits already sent of the active [`iax_station_send_dtmf_string`]
    /// sequence (iax-4b7a); `0` when no sequence is playing. A plain progress
    /// counter, credential-free.
    pub dtmf_played: c_uint,
    /// Total digits of the active sequence; `0` when no sequence is playing.
    /// A plain progress counter, credential-free.
    pub dtmf_total: c_uint,
    /// `true` when M17 voice is available: the `m17` feature is compiled in
    /// AND a working Codec 2 backend was found, probed against the current
    /// [`iax_station_set_codec_dirs`] value (iax-f2b8 Task 5). Gate a UI's
    /// M17 connect affordance on this rather than calling
    /// [`iax_station_connect_m17`] speculatively.
    pub m17_available: bool,
    /// `true` while an M17 session is live (mutually exclusive with an
    /// active IAX2 call — see [`iax_station_connect_m17`]).
    pub m17_active: bool,
    /// `true` when D-Star voice is available: the `dstar` feature is compiled
    /// in AND a `ThumbDV` is attached RIGHT NOW (iax-4c8e). D-Star has no
    /// software vocoder, so unlike [`Self::m17_available`] this tracks
    /// HOTPLUG — it flips within ~500 ms of the dongle being plugged in or
    /// pulled out. Gate a UI's D-Star affordance on this (grey it out when
    /// `false`) rather than calling [`iax_station_connect_dstar`]
    /// speculatively.
    pub dstar_available: bool,
    /// `true` while a D-Star session is live — mutually exclusive with both
    /// an active IAX2 call and an M17 session (see
    /// [`iax_station_connect_dstar`]).
    pub dstar_active: bool,
    /// `true` when System Fusion voice is available: the `ysf` feature is
    /// compiled in AND a `ThumbDV` is attached right now. The same probe
    /// [`Self::dstar_available`] reads — one dongle, one answer — so the two
    /// flags move together and a UI can trust that they agree.
    pub ysf_available: bool,
    /// `true` while a YSF link is live — mutually exclusive with an IAX2
    /// call, an M17 session and a D-Star session (see
    /// [`iax_station_connect_ysf`]). Transceive: key it with
    /// `iax_station_set_ptt`, exactly as D-Star.
    pub ysf_active: bool,
    /// `true` when NXDN voice is available: the `nxdn` feature is compiled in
    /// AND a `ThumbDV` is attached right now. NXDN voice is AMBE+2 — the same
    /// 49-bit frame YSF DN carries, off the same dongle — so this is the same
    /// cached probe [`Self::dstar_available`] and [`Self::ysf_available`]
    /// read, and all three move together.
    pub nxdn_available: bool,
    /// `true` while an NXDN link is live — mutually exclusive with an IAX2
    /// call, an M17 session, a D-Star session and a YSF link (see
    /// [`iax_station_connect_nxdn`]).
    ///
    /// RECEIVE ONLY: there is no NXDN transmit path, so a key is refused
    /// rather than queued and a UI must not offer PTT while this is set.
    ///
    /// Feature-INDEPENDENT, exactly as [`Self::dstar_active`] and
    /// [`Self::ysf_active`] are: `astar-server` refuses remote keying while a
    /// digital-voice link holds the dongle and must read that without
    /// compiling the feature.
    pub nxdn_active: bool,
    /// `true` when DMR voice is available: the `dmr` feature is compiled in
    /// AND a `ThumbDV` is attached right now. DMR voice is AMBE+2 — the same
    /// 49-bit frame YSF DN and NXDN carry, off the same dongle — so this is
    /// the same cached probe [`Self::dstar_available`],
    /// [`Self::ysf_available`] and [`Self::nxdn_available`] read, and all
    /// four move together.
    pub dmr_available: bool,
    /// `true` while a DMR link is live — mutually exclusive with an IAX2
    /// call, an M17 session, a D-Star session, a YSF link and an NXDN link
    /// (see [`iax_station_connect_dmr`]).
    ///
    /// RECEIVE ONLY: there is no DMR transmit path, so a key is refused
    /// rather than queued and a UI must not offer PTT while this is set.
    ///
    /// Feature-INDEPENDENT, exactly as [`Self::dstar_active`],
    /// [`Self::ysf_active`] and [`Self::nxdn_active`] are: `astar-server`
    /// refuses remote keying while a digital-voice link holds the dongle and
    /// must read that without compiling the feature.
    pub dmr_active: bool,
    /// `true` when P25 Phase 1 receive is compiled in (the `p25` feature).
    /// P25's vocoder is software IMBE and needs no dongle, so nothing else
    /// goes into it; it is the same answer as [`astar_p25_compiled`].
    pub p25_available: bool,
    /// `true` while a P25 link is live, including one that ended `failed`
    /// and has not been disconnected (so a UI can say the link was lost).
    /// Mutually exclusive with every other network (see
    /// [`iax_station_connect_p25`]).
    ///
    /// RECEIVE ONLY: there is no P25 transmit path, so a key is refused
    /// rather than queued and a UI must not offer PTT while this is set.
    ///
    /// Feature-INDEPENDENT, exactly as [`Self::dmr_active`] is.
    pub p25_active: bool,
    /// `true` when this library was built with its `echolink` feature, so
    /// the `iax_station_echolink_*` calls do something. `EchoLink` needs no
    /// hardware, so nothing else goes into it.
    pub echolink_available: bool,
    /// `true` while an `EchoLink` call is connecting or connected, or while
    /// any station is on the node's `EchoLink` leg — mutually exclusive with
    /// every other network (see [`iax_station_echolink_connect`]).
    ///
    /// Feature-INDEPENDENT, exactly as [`Self::dmr_active`] is: a reader
    /// that must know whether `EchoLink` holds the station can read it
    /// without compiling the feature.
    pub echolink_active: bool,
    /// `true` while logged in to the `EchoLink` directory (see
    /// [`iax_station_echolink_login`]). A login still running or one that
    /// failed is `false`; [`iax_station_echolink_state`] says which.
    /// Feature-independent, like [`Self::echolink_active`].
    pub echolink_logged_in: bool,
    /// `true` when the speaker's stream stopped and could not be rebuilt —
    /// the call is deaf. The engine rebuilds a stream whose device changes
    /// under it (a Bluetooth headset switching to hands-free) by itself; this
    /// is set only once that has failed. Read the device's name with
    /// [`iax_station_speaker_stopped`] and say so.
    pub speaker_stopped: bool,
    /// `true` when the mic's stream stopped and could not be rebuilt. Read
    /// the device's name with [`iax_station_mic_stopped`].
    pub mic_stopped: bool,
    /// Mask of the PTT sources holding the key right now, bit
    /// `1 << IAX_PTT_*`. The radio is on air while any held source is
    /// unlatched, so a UI that wants to know who is keying reads this
    /// instead of guessing from its own button state. `0` while nothing
    /// holds.
    pub ptt_sources: u32,
    /// Mask of the sources latched by a forced stop, a stop-all, a hang-up
    /// or a refused press (same bits as [`Self::ptt_sources`]). The Legacy
    /// bit latches only on the transmit time-out and on a stop-all. A latched
    /// source keys again only after it releases, so a UI can say "let go and
    /// press again" instead of showing a refusal it cannot explain.
    pub ptt_latched: u32,
    /// Sequence number of the last forced stop (transmit time-out or
    /// Bluetooth lease expiry); `0` before the first. A UI announces a forced
    /// stop once per change of this value, not once per poll.
    pub ptt_forced_seq: u32,
    /// Mask of the sources the last forced stop released (same bits as
    /// [`Self::ptt_sources`]).
    pub ptt_forced_sources: u32,
    /// Why the last forced stop happened: [`IAX_PTT_FORCED_LEASE_EXPIRED`] or
    /// [`IAX_PTT_FORCED_TX_TIMEOUT`], and [`IAX_PTT_FORCED_NONE`] before the
    /// first.
    pub ptt_forced_reason: u32,
    /// The transmit time-out in force, in milliseconds: `120000` on a new
    /// station, and `60000..=600000` after any accepted
    /// [`iax_station_set_tx_timeout_ms`]. Never `0`, because the time-out
    /// cannot be turned off.
    pub ptt_tx_timeout_ms: u32,
    /// The loudness VOX judges, in dBFS `-60.0..=0.0`: the mean power of the
    /// same input as [`Self::input_db`] over the last 50 ms. A single click
    /// barely moves it, so drive VOX and its calibration meter from this
    /// field; `input_db` stays the peak for level meters.
    pub vox_db: c_float,
}

/// The kind of a drained lifecycle event (see [`iax_station_next_event`]).
#[repr(C)]
pub enum IaxEventKind {
    /// No event was queued.
    None = 0,
    /// The peer answered; media is flowing.
    Answered = 1,
    /// The remote end keyed/unkeyed (see [`IaxEvent::remote_ptt`]).
    RemotePtt = 2,
    /// The call ended (normal hangup or failed dial).
    Hangup = 3,
    /// The operating mode changed (Wt <-> Node). The new mode is not carried
    /// across this ABI yet; read it from a status query.
    ModeChanged = 4,
    /// An inbound call is ringing (Node/Manual); read the caller id from a
    /// status query.
    Incoming = 5,
    /// Outbound node registration succeeded (Phase 7). Secret-free.
    Registered = 6,
    /// Outbound node registration failed (Phase 7). The reason string is not
    /// carried across the ABI here; it is secret-free.
    RegisterFailed = 7,
}

/// A drained lifecycle event. Caller-allocated; filled by
/// [`iax_station_next_event`]. The hangup *reason* string is not carried here
/// (it is secret-free but variable-length); callers that want it read it from a
/// status-text buffer in a future revision — the kind alone suffices for the
/// poll loop.
#[repr(C)]
pub struct IaxEvent {
    /// What happened.
    pub kind: IaxEventKind,
    /// For [`IaxEventKind::RemotePtt`]: the new remote-keyed state.
    pub remote_ptt: bool,
}

// ---------------------------------------------------------------------------
// Error codes
// ---------------------------------------------------------------------------

/// Success.
pub const IAX_OK: c_int = 0;
/// A Rust panic was caught at the boundary (should never happen; a bug).
pub const IAX_ERR_PANIC: c_int = -1;
/// A required handle or out-pointer argument was NULL.
pub const IAX_ERR_NULL: c_int = -2;
/// Operation needs an active call but none exists.
pub const IAX_ERR_NOT_CONNECTED: c_int = -3;
/// `connect`/`connect_wt` while a call is already live.
pub const IAX_ERR_ALREADY_CONNECTED: c_int = -4;
/// Portal/token-mint problem (no portal config, login failure, etc.).
pub const IAX_ERR_PORTAL: c_int = -5;
/// Node resolution (DNS) failed.
pub const IAX_ERR_RESOLVE: c_int = -6;
/// Audio enumeration / device error.
pub const IAX_ERR_AUDIO: c_int = -7;
/// Underlying IAX client error.
pub const IAX_ERR_IAX: c_int = -8;
/// Serial-PTT wiring error.
pub const IAX_ERR_SERIAL: c_int = -9;
/// A `const char*` argument was not valid UTF-8.
pub const IAX_ERR_UTF8: c_int = -10;
/// Operation not supported in the current mode (e.g. switching to an
/// unimplemented mode).
pub const IAX_ERR_UNSUPPORTED: c_int = -11;
/// Operation not valid in the current operating mode (e.g. `connect` while in
/// Node mode).
pub const IAX_ERR_MODE_MISMATCH: c_int = -12;
/// Inbound listener failed to bind (port in use, permission denied, etc.).
pub const IAX_ERR_LISTEN: c_int = -13;
/// Node is at its maximum inbound call capacity; the offer was rejected.
pub const IAX_ERR_AT_CAPACITY: c_int = -14;
/// `iax_station_send_dtmf` was given a character that is not a valid DTMF
/// key (`0-9`, `*`, `#`, `A-D`).
pub const IAX_ERR_INVALID_DIGIT: c_int = -15;
/// A link-layer operation failed (no such link, dial failure, bad address).
pub const IAX_ERR_LINK: c_int = -16;
/// `iax_station_send_dtmf_string` while a previous sequence is still playing
/// (iax-4b7a). Cancel it or wait for it to finish.
pub const IAX_ERR_DTMF_BUSY: c_int = -17;
/// M17 error (iax-f2b8 Task 4/5) — an invalid module/callsign, a link/device
/// failure, or the `m17` feature isn't compiled in. Returned by
/// [`iax_station_connect_m17`].
pub const IAX_ERR_M17: c_int = -18;
/// D-Star error (iax-a9d4 Task 6 built RX; iax-2f6b added TX; iax-4c8e
/// exposed both here) — an invalid module/callsign, a link failure, no
/// `ThumbDV` attached, or the `dstar` feature isn't compiled in. D-Star is
/// full-transceive: a live session keys/unkeys like any other call, so this
/// is not returned for a PTT/key attempt. Returned by
/// [`iax_station_connect_dstar`].
pub const IAX_ERR_DSTAR: c_int = -19;

/// YSF error (iax-e8a4): a link that could not be made, or the `ysf` feature
/// not being compiled in. Read `iax_station_last_error` for which.
pub const IAX_ERR_YSF: c_int = -20;

/// NXDN error (iax-b9c2): a link that could not be made, a callsign/radio
/// id/talkgroup the wire cannot carry, a refused key (NXDN is receive-only —
/// see `astar_console::nxdn`'s Transmit section), or the `nxdn` feature not
/// being compiled in. Read `iax_station_last_error` for which.
pub const IAX_ERR_NXDN: c_int = -21;

/// DMR error (iax-d4f7): an unknown network slug, a network the operator has
/// not opted in to, a radio id/callsign/talkgroup/timeslot the wire cannot
/// carry, an empty master password, a login the master refused, a refused key
/// (DMR is receive-only — see `astar_console::dmr`'s Transmit section), or the
/// `dmr` feature not being compiled in. Read `iax_station_last_error` for
/// which — it never carries the password.
pub const IAX_ERR_DMR: c_int = -22;

/// Recording error: already recording, the server's frame tap in use, a
/// recordings folder that cannot be used, or a disk with less than 500 MB
/// free. Read `iax_station_last_error` for which.
pub const IAX_ERR_RECORD: c_int = -23;

/// `EchoLink` error: a login with an empty callsign, an empty password or no
/// directory server; a call with an empty target, while not logged in, or to
/// a station the directory does not list; an empty chat line; an empty node
/// target or callsign; UDP ports that could not be opened; or the `echolink`
/// feature not being compiled in. Read `iax_station_last_error` for which —
/// it never carries the password.
pub const IAX_ERR_ECHOLINK: c_int = -24;

/// A lease renew on a PTT source that holds no lease: never pressed with one,
/// released, or latched by a forced stop (lease expiry, transmit time-out,
/// stop-all, call end). Renew never presses; a client seeing this must drop
/// its own key-down and wait for a fresh press.
pub const IAX_ERR_NOT_LEASED: c_int = -25;

/// An argument outside its documented range: a NULL or malformed stick-choice
/// JSON, an unknown PTT source, a lease
/// TTL of 0 or above 5000 ms, a lease on a source other than Bluetooth, a
/// Bluetooth press without a lease (Bluetooth keys only with one, so the
/// engine bounds every Bluetooth hold), or a
/// transmit time-out below 60 000 ms (including 0) or above 600 000 ms. The
/// value already in force is kept, so no caller can disable the time-out.
pub const IAX_ERR_INVALID: c_int = -26;

/// A press on a PTT source that a forced stop latched. Release that source
/// first, then press again.
pub const IAX_ERR_PTT_LATCHED: c_int = -27;

/// P25 error: an empty reflector address or a malformed port, a callsign the
/// wire cannot carry (empty, longer than 10, or not printable ASCII), a
/// resolve or bind failure, a refused key (P25 is receive-only), or the `p25`
/// feature not being compiled in. Read `iax_station_last_error` for which.
pub const IAX_ERR_P25: c_int = -28;

/// [`iax_station_picture_send`] was refused by the engine: sending pictures
/// is not allowed, there is no call, the call's network cannot carry a
/// picture, the picture is longer than the transmit time-out, something is
/// already on the air, or the engine could not start it. Nothing was keyed.
/// [`iax_station_picture_state_json`]'s `refused` says which, and
/// `iax_station_last_error` says it in words.
pub const IAX_ERR_PICTURE: c_int = -29;

/// [`iax_station_picture_prepare`] was overtaken: another prepare on the same
/// station started while this one was fitting its image, and that newer one
/// owns the pending picture. Nothing of this call was kept, and its
/// `rgb_out`, `w` and `h` were not written. Show the newer call's preview,
/// not this one's.
pub const IAX_ERR_SUPERSEDED: c_int = -30;

/// `RadioID` database error — open, migrate, query or fetch failed.
pub const IAX_ERR_RADIOID: c_int = -31;

/// Number of log-spaced dBFS bins [`iax_station_mic_spectrum`] writes when
/// monitoring (iax-e73e). Size the `out` array to (at least) this; a larger
/// buffer is fine (the extra entries are left untouched). A literal here so
/// cbindgen can emit it as a `#define`; a `const` assert below keeps it pinned
/// to the engine's [`astar_station::SPECTRUM_BINS`].
pub const IAX_SPECTRUM_BINS: usize = 256;

const _: () = assert!(
    IAX_SPECTRUM_BINS == astar_station::SPECTRUM_BINS,
    "IAX_SPECTRUM_BINS must match astar_audio::SPECTRUM_BINS"
);

/// The most frames one call of [`iax_station_mic_spectrum_frames`],
/// [`iax_station_tx_spectrum_frames`] or [`iax_station_rx_spectrum_frames`]
/// writes: as many as the engine keeps. An `out` array with room for this many
/// frames of [`IAX_SPECTRUM_BINS`] floats never misses one that is still kept.
/// A literal for the same reason as there.
pub const IAX_SPECTRUM_FRAMES_KEPT: usize = 64;

const _: () = assert!(
    IAX_SPECTRUM_FRAMES_KEPT == astar_station::SPECTRUM_FRAMES_KEPT,
    "IAX_SPECTRUM_FRAMES_KEPT must match astar_audio::SPECTRUM_FRAMES_KEPT"
);

/// [`iax_station_ptt_source`] id for the on-screen button and Space. They
/// are one source because they are the same hand on the same Mac.
pub const IAX_PTT_MANUAL: u32 = 0;
/// VOX: the voice-operated gate a client drives from
/// [`IaxState::vox_db`].
pub const IAX_PTT_VOX: u32 = 1;
/// A USB radio interface's PTT line (raw USB or tty).
pub const IAX_PTT_SERIAL: u32 = 2;
/// A Bluetooth LE PTT button. The only source that may hold a lease
/// ([`iax_station_ptt_lease_press`]), because it is the only one whose
/// release can be lost in the air.
pub const IAX_PTT_BLUETOOTH: u32 = 3;
/// [`iax_station_set_ptt`]'s callers: `astar-server`, the CLI, Python and
/// the Iced client.
pub const IAX_PTT_LEGACY: u32 = 4;
/// An SSTV picture the engine is sending. Only the engine presses it: a
/// press through [`iax_station_ptt_source`] is [`IAX_ERR_INVALID`]. It shows
/// in the snapshot's masks while a picture is on the air; a client that does
/// not know it can treat it like any other source holding the key.
pub const IAX_PTT_PICTURE: u32 = 5;
/// [`IaxState::ptt_forced_reason`] before the first forced stop.
pub const IAX_PTT_FORCED_NONE: u32 = 0;
/// The Bluetooth lease ran out without a renew: the button's link went
/// quiet while it held the key, so the engine unkeyed it.
pub const IAX_PTT_FORCED_LEASE_EXPIRED: u32 = 1;
/// The transmit time-out fired: the radio was on air continuously for the
/// whole time-out, so every source was stopped and latched.
pub const IAX_PTT_FORCED_TX_TIMEOUT: u32 = 2;

// The C ids are the engine's own discriminants: literals above (so cbindgen
// emits `#define`s) and compile-time checks here (so the two can never
// drift). One `const _` per check, in the same shape as the
// `IAX_SPECTRUM_BINS` assertion, which cbindgen already skips.
const _: () = assert!(IAX_PTT_MANUAL == PttSource::Manual as u32);
const _: () = assert!(IAX_PTT_VOX == PttSource::Vox as u32);
const _: () = assert!(IAX_PTT_SERIAL == PttSource::Serial as u32);
const _: () = assert!(IAX_PTT_BLUETOOTH == PttSource::Bluetooth as u32);
const _: () = assert!(IAX_PTT_LEGACY == PttSource::Legacy as u32);
const _: () = assert!(IAX_PTT_PICTURE == PttSource::Picture as u32);
const _: () = assert!(IAX_PTT_FORCED_LEASE_EXPIRED == ForcedReason::LeaseExpired as u32);
const _: () = assert!(IAX_PTT_FORCED_TX_TIMEOUT == ForcedReason::TxTimeout as u32);

// ---------------------------------------------------------------------------
// Internal helpers (not exported to C)
// ---------------------------------------------------------------------------

/// Borrow a `const char*` as `Option<String>`. NULL → `None`.
unsafe fn opt_str(p: *const c_char) -> Option<String> {
    if p.is_null() {
        None
    } else {
        Some(unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned())
    }
}

/// Borrow a required `const char*` as `&str`, erroring on NULL or non-UTF-8.
/// (Used where a lossy conversion could silently corrupt a node/name.)
unsafe fn req_str<'a>(p: *const c_char) -> Result<&'a str, c_int> {
    if p.is_null() {
        return Err(IAX_ERR_NULL);
    }
    unsafe { CStr::from_ptr(p) }
        .to_str()
        .map_err(|_| IAX_ERR_UTF8)
}

fn err_code(e: &StationError) -> c_int {
    match e {
        StationError::NotConnected | StationError::NoPendingCall => IAX_ERR_NOT_CONNECTED,
        StationError::AlreadyConnected => IAX_ERR_ALREADY_CONNECTED,
        StationError::Portal(_) => IAX_ERR_PORTAL,
        StationError::Resolve(_) => IAX_ERR_RESOLVE,
        StationError::Audio(_) => IAX_ERR_AUDIO,
        StationError::Iax(_) => IAX_ERR_IAX,
        StationError::Serial(_) => IAX_ERR_SERIAL,
        StationError::Unsupported => IAX_ERR_UNSUPPORTED,
        StationError::Listen(_) => IAX_ERR_LISTEN,
        StationError::AtCapacity => IAX_ERR_AT_CAPACITY,
        StationError::InvalidDigit => IAX_ERR_INVALID_DIGIT,
        StationError::Link(_) => IAX_ERR_LINK,
        StationError::EchoLink(_) => IAX_ERR_ECHOLINK,
        StationError::DtmfBusy => IAX_ERR_DTMF_BUSY,
        StationError::M17(_) => IAX_ERR_M17,
        StationError::Dstar(_) => IAX_ERR_DSTAR,
        StationError::Ysf(_) => IAX_ERR_YSF,
        StationError::Nxdn(_) => IAX_ERR_NXDN,
        StationError::Dmr(_) => IAX_ERR_DMR,
        StationError::P25(_) => IAX_ERR_P25,
        StationError::Record(_) => IAX_ERR_RECORD,
        StationError::NotLeased => IAX_ERR_NOT_LEASED,
        StationError::InvalidArgument(_) => IAX_ERR_INVALID,
        StationError::PttLatched => IAX_ERR_PTT_LATCHED,
    }
}

/// Build the C snapshot from the console's state and the PTT arbiter's.
/// The two come from separate locks (arbiter, then session, never the
/// reverse), so the caller reads the console first and the arbiter second:
/// a latch the console snapshot caused (`observe_call`) is then already
/// visible here.
///
/// `echolink_available` is passed in rather than read from `s`: see
/// [`echolink_gate`] for why it must be this library's feature AND the
/// station's.
fn fill_state(
    s: &astar_station::ConsoleState,
    echolink_available: bool,
    ptt: &PttSnapshot,
) -> IaxState {
    let status = match &s.status {
        CallStatus::Idle => IaxStatus::Idle,
        CallStatus::Dialing => IaxStatus::Dialing,
        CallStatus::Answered => IaxStatus::Answered,
        CallStatus::Hangup { .. } | CallStatus::Failed { .. } => IaxStatus::Hangup,
    };
    IaxState {
        status,
        ptt: s.ptt,
        remote_ptt: s.remote_ptt,
        tx_db: s.tx_level_db,
        rx_db: s.rx_level_db,
        input_db: s.input_level_db,
        rtt_ms: s
            .rtt_ms
            .map_or(-1, |v| c_int::try_from(v).unwrap_or(c_int::MAX)),
        mode: mode_to_ffi(s.mode),
        tx_reanchors: s.tx_reanchors,
        tx_capture_overruns: s.tx_capture_overruns,
        rx_underruns: s.rx_underruns,
        rx_jitter_ms: s.rx_jitter_ms,
        rx_jb_depth_ms: s.rx_jb_depth_ms,
        rx_frames_lost: s.rx_frames_lost,
        rx_frames_late: s.rx_frames_late,
        rx_frames_ooo: s.rx_frames_ooo,
        rx_jb_enabled: s.rx_jb_enabled,
        rx_jb_min_ms: s.rx_jb_min_ms,
        rx_jb_max_ms: s.rx_jb_max_ms,
        denoise_chain: match s.denoise_status.chain {
            astar_station::DenoiseChain::Off => IaxDenoiseChain::Off,
            astar_station::DenoiseChain::Neural => IaxDenoiseChain::Neural,
            astar_station::DenoiseChain::FilterGate => IaxDenoiseChain::FilterGate,
            astar_station::DenoiseChain::NotCapturing => IaxDenoiseChain::NotCapturing,
        },
        denoise_device_rate: s.denoise_status.device_rate,
        denoise_live: s.denoise_status.live,
        negotiated_format: s.negotiated_format.map_or(0, VoiceFormat::as_u32),
        dtmf_played: s.dtmf_played,
        dtmf_total: s.dtmf_total,
        m17_available: s.m17_available,
        m17_active: s.m17_active,
        dstar_available: s.dstar_available,
        dstar_active: s.dstar_active,
        ysf_available: s.ysf_available,
        ysf_active: s.ysf_active,
        nxdn_available: s.nxdn_available,
        nxdn_active: s.nxdn_active,
        dmr_available: s.dmr_available,
        dmr_active: s.dmr_active,
        p25_available: s.p25_available,
        p25_active: s.p25_active,
        echolink_available,
        echolink_active: s.echolink_active,
        echolink_logged_in: s.echolink_logged_in,
        speaker_stopped: s.speaker_stopped.is_some(),
        mic_stopped: s.mic_stopped.is_some(),
        ptt_sources: ptt.sources,
        ptt_latched: ptt.latched,
        ptt_forced_seq: ptt.forced.seq,
        ptt_forced_sources: ptt.forced.sources,
        ptt_forced_reason: forced_reason_to_ffi(ptt.forced.reason),
        ptt_tx_timeout_ms: u32::try_from(ptt.tx_timeout.as_millis()).unwrap_or(u32::MAX),
        vox_db: s.vox_level_db,
    }
}

/// Map the arbiter's forced-stop reason to its `IAX_PTT_FORCED_*` id.
fn forced_reason_to_ffi(reason: Option<ForcedReason>) -> u32 {
    match reason {
        None => IAX_PTT_FORCED_NONE,
        Some(ForcedReason::LeaseExpired) => IAX_PTT_FORCED_LEASE_EXPIRED,
        Some(ForcedReason::TxTimeout) => IAX_PTT_FORCED_TX_TIMEOUT,
    }
}

/// Map the station's operating mode to the C-ABI enum.
fn mode_to_ffi(m: OperatingMode) -> IaxMode {
    match m {
        OperatingMode::Wt => IaxMode::Wt,
        OperatingMode::Node => IaxMode::Node,
    }
}

/// Map a `Result<(), StationError>` to an integer code, recording the error's
/// detail on `station` for [`iax_station_last_error`].
fn result_code(station: &IaxStation, r: Result<(), StationError>) -> c_int {
    match r {
        Ok(()) => IAX_OK,
        Err(e) => station.fail(&e),
    }
}

/// Write `text` into a caller buffer of `len` bytes, NUL-terminated and
/// truncate-safe. Returns the number of bytes (excluding the NUL) that the full
/// text *would* need, so the caller can detect truncation. `buf` may be NULL
/// only if `len == 0` (a sizing query).
unsafe fn fill_buf(text: &str, buf: *mut c_char, len: usize) -> c_int {
    let bytes = text.as_bytes();
    let needed = bytes.len();
    // Saturate the "needed" report to c_int::MAX; a list that long is absurd
    // but must never wrap into a negative (error-looking) value.
    let needed_c = c_int::try_from(needed).unwrap_or(c_int::MAX);
    if len == 0 || buf.is_null() {
        return needed_c;
    }
    // Reserve one byte for the trailing NUL.
    let copy = needed.min(len - 1);
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), buf.cast::<u8>(), copy);
        *buf.add(copy) = 0;
    }
    needed_c
}

// ---------------------------------------------------------------------------
// Lifecycle: new / free
// ---------------------------------------------------------------------------

/// Create a station. Returns a non-NULL `IaxStation*` on success, or NULL if
/// `cfg` is NULL or a panic was caught. The returned handle must be released
/// with [`iax_station_free`]. The `cfg` pointer and its strings are borrowed
/// for the duration of the call only.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_new(cfg: *const IaxConfig) -> *mut IaxStation {
    catch_unwind(AssertUnwindSafe(|| {
        if cfg.is_null() {
            return std::ptr::null_mut();
        }
        let cfg = unsafe { &*cfg };
        // User + password enable the WT path; the node is an optional
        // selector (the portal mints without one), so NULL reads as empty.
        let portal = match (
            unsafe { opt_str(cfg.portal_user) },
            unsafe { opt_str(cfg.portal_pass) },
            unsafe { opt_str(cfg.portal_node) },
        ) {
            (Some(user), Some(password), node) => Some(PortalCredentials {
                user,
                password,
                node: node.unwrap_or_default(),
            }),
            _ => None,
        };
        // Parse the codec-policy config string (iax-3e53): NULL/empty/"default"
        // = the library default; anything else must be a documented policy
        // string (iax-4348's `CodecPolicy::from_str`) or construction fails
        // (NULL), never a silent fallback.
        let codec_policy = match unsafe { opt_str(cfg.codec_policy) }.as_deref() {
            None | Some("" | "default") => CodecPolicy::default(),
            Some(s) => match s.parse::<CodecPolicy>() {
                Ok(p) => p,
                Err(_) => return std::ptr::null_mut(),
            },
        };
        // The sign-in method: an unknown value fails construction, like an
        // unknown codec policy, rather than silently defaulting.
        let Some(portal_auth) = portal_auth_from_c(cfg.portal_auth) else {
            return std::ptr::null_mut();
        };
        let sc = StationConfig {
            input: unsafe { opt_str(cfg.input) },
            output: unsafe { opt_str(cfg.output) },
            portal,
            secret: unsafe { opt_str(cfg.secret) }.unwrap_or_else(|| "allstar".to_string()),
            codec_policy,
            app_client_id: unsafe { opt_str(cfg.app_client_id) },
            portal_auth,
            ..StationConfig::default()
        };
        Box::into_raw(Box::new(IaxStation::wrap(Station::new(sc))))
    }))
    .unwrap_or(std::ptr::null_mut())
}

/// Free a station created by [`iax_station_new`]. NULL is a no-op. Tears down
/// any active call (via `Station`'s `Drop`).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_free(st: *mut IaxStation) {
    if st.is_null() {
        return;
    }
    let _ = catch_unwind(AssertUnwindSafe(|| {
        drop(unsafe { Box::from_raw(st) });
    }));
}

// ---------------------------------------------------------------------------
// Connect / disconnect
// ---------------------------------------------------------------------------

/// Manual / non-WT connect (the vendor-neutral generic IAX2 path). `dest`,
/// `calling`, and `name` are required `const char*`; `secret` may be NULL (the
/// configured guest secret is used). The `secret` is consumed immediately and
/// never stored or echoed. Returns [`IAX_OK`] or an `IAX_ERR_*` code.
///
/// NOTE: this performs blocking network I/O (DNS resolve + dial); call it off
/// any UI thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_connect(
    st: *mut IaxStation,
    dest: *const c_char,
    calling: *const c_char,
    secret: *const c_char,
    name: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let dest = match unsafe { req_str(dest) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let calling = match unsafe { req_str(calling) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let name = match unsafe { req_str(name) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        // secret defaults to the configured guest secret when NULL.
        let secret_owned = unsafe { opt_str(secret) };
        let secret = secret_owned.as_deref().unwrap_or("allstar");
        result_code(station, station.inner.connect(dest, calling, secret, name))
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Web-Transceiver connect (the `AllStar` convenience path): mints a token from
/// the configured portal credentials, resolves `dest_node`, and dials. Requires
/// the three `portal_*` fields to have been set in [`IaxConfig`]; otherwise
/// returns [`IAX_ERR_PORTAL`]. Returns [`IAX_OK`] or an `IAX_ERR_*` code.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_connect_wt(
    st: *mut IaxStation,
    dest_node: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let dest = match unsafe { req_str(dest_node) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        result_code(station, station.inner.connect_wt(dest))
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Web-Transceiver connect to an EXPLICIT address (astar's manual-address path):
/// mints a token from the configured portal credentials exactly like
/// [`iax_station_connect_wt`], but dials `addr` (`host:port`, or a bare `host`
/// defaulting to the IAX2 port 4569; `host` may be an IP literal or a DNS name)
/// instead of the registrar-resolved node address. Use this for the
/// NAT-hairpin / localhost / LAN case where the registrar's public IP is
/// unreachable.
///
/// `addr` must be non-NULL ([`IAX_ERR_NULL`]) and non-empty/parseable
/// ([`IAX_ERR_RESOLVE`]); for the registrar-resolved path use
/// [`iax_station_connect_wt`]. Requires the `portal_*` config fields
/// ([`IAX_ERR_PORTAL`] otherwise). Returns [`IAX_OK`] or an `IAX_ERR_*` code.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_connect_wt_addr(
    st: *mut IaxStation,
    dest_node: *const c_char,
    addr: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let dest = match unsafe { req_str(dest_node) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let addr = match unsafe { req_str(addr) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        // An empty address is rejected by `connect_wt_at` (→ `IAX_ERR_RESOLVE`),
        // so callers fall back to `iax_station_connect_wt` for the no-override path.
        result_code(station, station.inner.connect_wt_at(dest, addr))
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Validate the configured Web-Transceiver credentials WITHOUT placing a call:
/// run the portal login + WT-token mint from the held portal credentials, then
/// **discard** the minted token (it is never returned, stored, or logged). This
/// is the front-end "Test credentials" path; it opens **no** IAX call and **no**
/// UDP call socket.
///
/// Takes **no secret argument** — it reuses the portal credentials supplied via
/// the three `portal_*` fields of [`IaxConfig`] at [`iax_station_new`]. Requires
/// those fields to have been set; otherwise returns [`IAX_ERR_PORTAL`]. Returns
/// [`IAX_OK`] on success, or an `IAX_ERR_*` code — [`IAX_ERR_PORTAL`] for a
/// login/token/network failure (the category is not carried across this ABI; the
/// message from [`iax_error_text`] is generic and secret-free).
///
/// NOTE: this performs blocking network I/O (HTTPS to the portal); call it off
/// any UI thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_mint_token(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        result_code(station, station.inner.test_mint_token())
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// [`iax_station_test_sign_in`]: signed in.
pub const IAX_SIGN_IN_OK: c_int = 0;
/// [`iax_station_test_sign_in`]: the callsign or password was refused.
pub const IAX_SIGN_IN_REFUSED: c_int = 1;
/// [`iax_station_test_sign_in`]: the service answered and did not refuse the
/// login, but gave no token a call could use.
pub const IAX_SIGN_IN_NO_TOKEN: c_int = 2;
/// [`iax_station_test_sign_in`]: too many requests; wait and try again.
pub const IAX_SIGN_IN_RATE_LIMITED: c_int = 3;
/// [`iax_station_test_sign_in`]: the service could not be reached, or answered
/// with an error status or something that was not its own reply.
pub const IAX_SIGN_IN_UNREACHABLE: c_int = 4;

/// The `IAX_SIGN_IN_*` code for a sign-in that failed with `e`.
fn sign_in_code(e: &Asl3Error) -> c_int {
    match e {
        Asl3Error::Login => IAX_SIGN_IN_REFUSED,
        Asl3Error::TokenNotFound | Asl3Error::NoToken(_) => IAX_SIGN_IN_NO_TOKEN,
        Asl3Error::RateLimited => IAX_SIGN_IN_RATE_LIMITED,
        Asl3Error::Http(_) | Asl3Error::Dns(_) | Asl3Error::NoRecords { .. } => {
            IAX_SIGN_IN_UNREACHABLE
        }
    }
}

/// Test one `AllStarLink` sign-in method WITHOUT placing a call: sign in by
/// `mode` (one of the `IAX_PORTAL_AUTH_*` values) with the portal credentials
/// given in [`IaxConfig`], then discard the token.
/// [`IAX_PORTAL_AUTH_WT_ONLY`] and [`IAX_PORTAL_AUTH_APPAUTH_ONLY`] contact
/// that one service and no other. The method the station's own calls use
/// ([`iax_station_set_portal_auth`]) is neither read nor changed.
///
/// Returns an outcome, one of the `IAX_SIGN_IN_*` values (all >= 0), or a
/// negative code when nothing was tested: [`IAX_ERR_PORTAL`] when the station
/// has no portal credentials, [`IAX_ERR_INVALID`] for an unknown `mode`,
/// [`IAX_ERR_NULL`] or [`IAX_ERR_PANIC`].
///
/// NOTE: this performs blocking network I/O (HTTPS); call it off any UI
/// thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_test_sign_in(st: *mut IaxStation, mode: c_int) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let Some(mode) = portal_auth_from_c(mode) else {
            return IAX_ERR_INVALID;
        };
        match station.inner.test_sign_in(mode) {
            Ok(()) => IAX_SIGN_IN_OK,
            // Without credentials the error is the same `TokenNotFound` a
            // portal can answer with, and nothing was tested.
            Err(StationError::Portal(e)) if station.inner.has_portal_credentials() => {
                sign_in_code(&e)
            }
            Err(e) => station.fail(&e),
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// [`iax_station_test_sign_in`] with the credentials passed here, for this one
/// call. `portal_user` and `pass` are copied for the length of the call and
/// stored nowhere (not on the station, not in a snapshot, error or log); the
/// caller's own buffer is the caller's to scrub. The station's portal settings
/// and its sign-in method are otherwise as in [`iax_station_test_sign_in`].
///
/// Returns the same codes, plus [`IAX_ERR_NULL`] for a NULL station, user or
/// password and [`IAX_ERR_UTF8`] for a string that is not UTF-8.
///
/// NOTE: this performs blocking network I/O (HTTPS); call it off any UI
/// thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_test_sign_in_with(
    st: *mut IaxStation,
    mode: c_int,
    portal_user: *const c_char,
    pass: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let user = match unsafe { req_str(portal_user) } {
            Ok(s) => s.to_string(),
            Err(c) => return c,
        };
        let password = match unsafe { req_str(pass) } {
            Ok(s) => s.to_string(),
            Err(c) => return c,
        };
        let Some(mode) = portal_auth_from_c(mode) else {
            return IAX_ERR_INVALID;
        };
        // Owned here and dropped at the end of this call; the node is empty,
        // so only the API sign-ins run (the legacy scrape needs a node).
        let creds = PortalCredentials {
            user,
            password,
            node: String::new(),
        };
        match station.inner.test_sign_in_with(mode, &creds) {
            Ok(()) => IAX_SIGN_IN_OK,
            Err(StationError::Portal(e)) => sign_in_code(&e),
            Err(e) => station.fail(&e),
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Tear down any active call. Idempotent (no-op while idle). Returns
/// [`IAX_OK`], [`IAX_ERR_NULL`], or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_disconnect(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.disconnect();
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

// ---------------------------------------------------------------------------
// Operating mode + node
// ---------------------------------------------------------------------------

fn mode_from_ffi(m: IaxMode) -> OperatingMode {
    match m {
        IaxMode::Wt => OperatingMode::Wt,
        IaxMode::Node => OperatingMode::Node,
    }
}

fn answer_from_ffi(a: IaxAnswerPolicy) -> AnswerPolicy {
    match a {
        IaxAnswerPolicy::Auto => AnswerPolicy::Auto,
        IaxAnswerPolicy::Manual => AnswerPolicy::Manual,
    }
}

fn auth_from_ffi(a: IaxAuthPolicy) -> IncomingAuthPolicy {
    match a {
        IaxAuthPolicy::Required => IncomingAuthPolicy::Required,
        IaxAuthPolicy::Optional => IncomingAuthPolicy::Optional,
        IaxAuthPolicy::Off => IncomingAuthPolicy::Off,
    }
}

/// Switch the operating mode (WT dial-out ↔ inbound Node). Entering Node mode
/// starts the listener (and fires registration if a registrar was configured
/// via [`iax_station_set_node_config`] and a resolver is set); leaving it tears
/// the node down and deregisters. Returns [`IAX_OK`] or an `IAX_ERR_*` code
/// ([`IAX_ERR_UNSUPPORTED`] for unsupported switches).
///
/// NOTE: this performs blocking work (device + socket setup, registration);
/// call it off any UI thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_mode(st: *mut IaxStation, mode: IaxMode) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        result_code(station, station.inner.set_mode(mode_from_ffi(mode)))
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the current operating mode into `out`. Returns [`IAX_OK`],
/// [`IAX_ERR_NULL`] (NULL `st`/`out`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_mode(st: *mut IaxStation, out: *mut IaxMode) -> c_int {
    if st.is_null() || out.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let m = mode_to_ffi(station.inner.mode());
        unsafe {
            *out = m;
        }
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Configure Node mode (listener bind, answer/auth policy, optional
/// register-as-node). Takes effect on the next switch to Node mode. The config
/// is **secret-free**; the registrar password is supplied only through the
/// resolver set by [`iax_station_set_credential_resolver`]. `cfg` and its
/// strings are borrowed for the duration of the call. Returns [`IAX_OK`],
/// [`IAX_ERR_NULL`] (NULL `st`/`cfg`, or `registrar` set without
/// `register_user`), [`IAX_ERR_RESOLVE`] (unparseable `bind`/`registrar`
/// address), [`IAX_ERR_UTF8`], or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_node_config(
    st: *mut IaxStation,
    cfg: *const IaxNodeConfig,
) -> c_int {
    if st.is_null() || cfg.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    let cfg = unsafe { &*cfg };
    catch_unwind(AssertUnwindSafe(|| {
        let bind = match unsafe { opt_str(cfg.bind) } {
            Some(s) => match s.parse() {
                Ok(addr) => addr,
                Err(_) => return IAX_ERR_RESOLVE,
            },
            None => NodeConfig::default().bind,
        };
        let register = if cfg.registrar.is_null() {
            None
        } else {
            let peer_s = match unsafe { req_str(cfg.registrar) } {
                Ok(s) => s,
                Err(c) => return c,
            };
            let Ok(peer) = peer_s.parse() else {
                return IAX_ERR_RESOLVE;
            };
            let username = match unsafe { req_str(cfg.register_user) } {
                Ok(s) => s.to_string(),
                Err(c) => return c,
            };
            let refresh = Duration::from_secs(if cfg.refresh_secs == 0 {
                60
            } else {
                u64::from(cfg.refresh_secs)
            });
            Some(RegisterConfig {
                fallbacks: Vec::new(),
                peer,
                username,
                refresh,
            })
        };
        let policy = IncomingCallPolicy {
            auth: auth_from_ffi(cfg.auth),
            ..IncomingCallPolicy::default()
        };
        station.inner.set_node_config(NodeConfig {
            bind,
            policy,
            answer: answer_from_ffi(cfg.answer),
            register,
            max_calls: 20,
            ..NodeConfig::default()
        });
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Start the inbound IAX2 listener with the given node configuration.
///
/// Binds the UDP listener to `cfg.bind` (defaulting to `0.0.0.0:4569` when
/// `bind` is NULL), and configures the auth/answer policy from `cfg`. The
/// station's operating mode is **not** changed — the listener runs
/// independently of the WT/Node mode flag. Call this to bring up the
/// always-on inbound path without switching modes.
///
/// The registrar credential for any future authentication challenge is
/// supplied only via the resolver registered with
/// [`iax_station_set_credential_resolver`] — no credential is passed here.
///
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL `st` or `cfg`),
/// [`IAX_ERR_RESOLVE`] (unparseable `bind`), [`IAX_ERR_LISTEN`] (bind
/// failed — port in use, permission denied, etc.), [`IAX_ERR_UTF8`], or
/// [`IAX_ERR_PANIC`].
///
/// NOTE: binds a UDP socket; call it off any UI thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_enable_inbound(
    st: *mut IaxStation,
    cfg: *const IaxNodeConfig,
) -> c_int {
    if st.is_null() || cfg.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    let cfg = unsafe { &*cfg };
    catch_unwind(AssertUnwindSafe(|| {
        let bind = match unsafe { opt_str(cfg.bind) } {
            Some(s) => match s.parse() {
                Ok(addr) => addr,
                Err(_) => return IAX_ERR_RESOLVE,
            },
            None => InboundConfig::default().bind,
        };
        let policy = IncomingCallPolicy {
            auth: auth_from_ffi(cfg.auth),
            ..IncomingCallPolicy::default()
        };
        let ic = InboundConfig {
            bind,
            policy,
            answer: answer_from_ffi(cfg.answer),
            max_calls: 20,
            ..InboundConfig::default()
        };
        result_code(station, station.inner.enable_inbound(ic))
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Stop the inbound listener started by [`iax_station_enable_inbound`] (or
/// by switching to Node mode). Idempotent — a no-op if the listener is not
/// running. The station's operating mode is **not** changed.
///
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL `st`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_disable_inbound(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.disable_inbound();
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Start outbound node registration using `cfg.registrar` / `cfg.register_user`
/// / `cfg.refresh_secs`. The registrar credential is resolved on demand via the
/// callback registered with [`iax_station_set_credential_resolver`] — no
/// credential is passed directly here.
///
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL `st`, `cfg`, or `registrar`/
/// `register_user` not set), [`IAX_ERR_RESOLVE`] (unparseable `registrar`),
/// [`IAX_ERR_UTF8`], or [`IAX_ERR_PANIC`].
///
/// NOTE: opens a UDP socket; call it off any UI thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_register(
    st: *mut IaxStation,
    cfg: *const IaxNodeConfig,
) -> c_int {
    if st.is_null() || cfg.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    let cfg = unsafe { &*cfg };
    catch_unwind(AssertUnwindSafe(|| {
        if cfg.registrar.is_null() {
            return IAX_ERR_NULL;
        }
        let peer_s = match unsafe { req_str(cfg.registrar) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let Ok(peer) = peer_s.parse() else {
            return IAX_ERR_RESOLVE;
        };
        let username = match unsafe { req_str(cfg.register_user) } {
            Ok(s) => s.to_string(),
            Err(c) => return c,
        };
        let refresh = Duration::from_secs(if cfg.refresh_secs == 0 {
            60
        } else {
            u64::from(cfg.refresh_secs)
        });
        let rc = RegisterConfig {
            fallbacks: Vec::new(),
            peer,
            username,
            refresh,
        };
        result_code(station, station.inner.register(rc))
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Stop outbound node registration. Sends REGREL to the registrar and joins the
/// registration thread. Idempotent — a no-op when not currently registered.
///
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL `st`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_deregister(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.deregister();
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Opaque C resolver + its `user_data`, wrapped so the closure stored in the
/// station is `Send + Sync`. SAFETY: the C side promises `user_data` (and the
/// function it points into) is safe to invoke from a background thread — see
/// the [`IaxCredentialResolver`] contract.
struct ResolverCtx {
    f: IaxCredentialResolver,
    data: *mut c_void,
}
// SAFETY: upheld by the IaxCredentialResolver contract (caller-thread-safe).
unsafe impl Send for ResolverCtx {}
unsafe impl Sync for ResolverCtx {}

impl ResolverCtx {
    /// Invoke the C resolver for `user` and return its secret (empty on any
    /// failure). Called on whatever thread the library resolves credentials on.
    fn resolve(&self, user: &str) -> String {
        let c_user = CString::new(user).unwrap_or_default();
        // Generous fixed buffer; node/registrar secrets are short.
        let mut buf = [0u8; 512];
        let rc = (self.f)(
            c_user.as_ptr(),
            buf.as_mut_ptr().cast::<c_char>(),
            buf.len(),
            self.data,
        );
        let secret = if rc == IAX_OK {
            CStr::from_bytes_until_nul(&buf)
                .map(|c| c.to_string_lossy().into_owned())
                .unwrap_or_default()
        } else {
            String::new()
        };
        // Scrub the transient secret bytes. `zeroize` is a volatile write the
        // optimizer may not elide, unlike `fill(0)` on a soon-dropped buffer.
        buf.zeroize();
        secret
    }
}

/// Register the credential resolver used to obtain secrets at runtime (e.g. the
/// registrar password for [`iax_station_set_node_config`]'s `registrar`). This
/// is the **only** channel for a secret across this ABI — secrets never appear
/// in any config struct, snapshot, event, or log. Returns [`IAX_OK`],
/// [`IAX_ERR_NULL`] (NULL `st`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_credential_resolver(
    st: *mut IaxStation,
    resolver: IaxCredentialResolver,
    user_data: *mut c_void,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let ctx = ResolverCtx {
            f: resolver,
            data: user_data,
        };
        // `move |user| ctx.resolve(user)` captures `ctx` as a whole (a method
        // call on it), so the Send+Sync wrapper applies — unlike disjoint
        // field capture, which would expose the bare `*mut c_void`.
        station
            .inner
            .set_secret_resolver(Box::new(move |user: &str| ctx.resolve(user)));
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Answer the pending inbound offer (Node/Manual). Returns
/// [`IAX_ERR_NOT_CONNECTED`] when not in Node mode or no offer is pending.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_answer(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        result_code(station, station.inner.answer())
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Reject the pending inbound offer (Node/Manual). Returns
/// [`IAX_ERR_NOT_CONNECTED`] when not in Node mode or no offer is pending.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_reject(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        result_code(station, station.inner.reject())
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the caller id of the most recent [`IaxEventKind::Incoming`] event into
/// the caller buffer `buf` of `len` bytes (NUL-terminated, truncate-safe).
/// Returns the byte length the full id needs (excluding the NUL) so the caller
/// can detect truncation, or a negative `IAX_ERR_*`. Pass `len == 0` to query
/// the size. The id is a node identifier — secret-free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_incoming_from(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let from = station
            .last_incoming
            .lock()
            .map(|s| s.clone())
            .unwrap_or_default();
        unsafe { fill_buf(&from, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the name of the output device whose stream stopped, as of the most
/// recent [`iax_station_snapshot`], into `buf` of `len` bytes (NUL-terminated,
/// truncate-safe). Empty (returns `0`) while `IaxState::speaker_stopped` is
/// `false`. Returns the byte length the full name needs (excluding the NUL),
/// or a negative `IAX_ERR_*`; pass `len == 0` to query the size. A device
/// name — secret-free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_speaker_stopped(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let name = station
            .speaker_stopped
            .lock()
            .map(|s| s.clone())
            .unwrap_or_default();
        unsafe { fill_buf(&name, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the name of the input device whose stream stopped, as of the most
/// recent [`iax_station_snapshot`]. Same contract as
/// [`iax_station_speaker_stopped`], for `IaxState::mic_stopped`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_mic_stopped(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let name = station
            .mic_stopped
            .lock()
            .map(|s| s.clone())
            .unwrap_or_default();
        unsafe { fill_buf(&name, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

// ---------------------------------------------------------------------------
// PTT + gains
// ---------------------------------------------------------------------------

/// Set local transmit (PTT) as the `Legacy` source ([`IAX_PTT_LEGACY`]).
///
/// `true` presses Legacy. `false` stops every source, as
/// [`iax_station_ptt_stop_all`] does, and re-arms Legacy, because `false` is
/// the only release a Legacy caller has. Returns [`IAX_ERR_NOT_CONNECTED`]
/// while idle (for `false` too: it always reaches the console), and
/// [`IAX_ERR_PTT_LATCHED`] for a `true` only after the transmit time-out
/// or an [`iax_station_ptt_stop_all`] stopped a held Legacy key, until a
/// `false` re-arms it. A `true` the console refuses latches nothing, and a
/// Legacy key still held when the call hangs up is released with no latch,
/// so the next call's `true` keys. A key held past the transmit time-out
/// (two minutes unless [`iax_station_set_tx_timeout_ms`] changed it) unkeys.
///
/// While a picture is going out ([`iax_station_picture_send`]), a `true`
/// does not key: it stops the picture, unkeys, and returns
/// [`IAX_ERR_PTT_LATCHED`]. A client should treat that as "the picture was
/// stopped", not as an error to show. The press is used up; a `false` and
/// then a `true` talks.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_ptt(st: *mut IaxStation, on: bool) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        result_code(station, station.inner.set_ptt(on))
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Decode a C source id. An id this library does not define is refused,
/// never mapped onto a default: a newer binding's id must not key as
/// `Manual`.
fn ptt_source_from_ffi(src: u32) -> Result<PttSource, StationError> {
    PttSource::from_raw(src).ok_or(StationError::InvalidArgument("unknown ptt source"))
}

/// Press (`on`) or release one PTT source (`IAX_PTT_*`). The radio is on air
/// while any unlatched source holds, so releasing one source never unkeys
/// another's over.
///
/// Release is never refused and returns [`IAX_OK`] even while idle. A press
/// returns [`IAX_ERR_PTT_LATCHED`] while the source is latched (release it
/// first), or the console's own refusal ([`IAX_ERR_NOT_CONNECTED`],
/// [`IAX_ERR_AUDIO`], [`IAX_ERR_NXDN`], [`IAX_ERR_DMR`]), after which the
/// source is latched until it releases ([`IAX_PTT_LEGACY`] excepted: a
/// refused Legacy press latches nothing). A press of [`IAX_PTT_BLUETOOTH`] is
/// [`IAX_ERR_INVALID`] and changes nothing: Bluetooth keys only through
/// [`iax_station_ptt_lease_press`], so the engine bounds every Bluetooth
/// hold. Its release is accepted. An unknown `src` is [`IAX_ERR_INVALID`];
/// NULL `st` is [`IAX_ERR_NULL`].
///
/// While a picture is going out ([`iax_station_picture_send`]), a press of
/// a hand-operated source ([`IAX_PTT_MANUAL`], [`IAX_PTT_SERIAL`],
/// [`IAX_PTT_LEGACY`], or [`IAX_PTT_BLUETOOTH`] through its lease press),
/// latched or not, does not key: it stops the picture, unkeys, and returns
/// [`IAX_ERR_PTT_LATCHED`]. A client should treat that as "the picture was
/// stopped", not as an error to show. The source keys again on a fresh
/// press after a release. A [`IAX_PTT_VOX`] press during a picture returns
/// [`IAX_OK`] and does nothing at all.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_ptt_source(st: *mut IaxStation, src: u32, on: bool) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let r = ptt_source_from_ffi(src).and_then(|s| station.inner.ptt_source(s, on));
        result_code(station, r)
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Stop transmitting, whoever holds the key: release every source and latch
/// every one that was held, [`IAX_PTT_LEGACY`] included, so nothing re-keys
/// until it is let go and pressed again. Always forwards an unkey to the
/// console. Returns
/// [`IAX_OK`] (idle included), [`IAX_ERR_NULL`] or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_ptt_stop_all(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.ptt_stop_all();
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Press [`IAX_PTT_BLUETOOTH`] with a lease of `ttl_ms` (1..=5000). The
/// engine unkeys the source by itself when the lease runs out without an
/// [`iax_station_ptt_lease_renew`], so a button whose release is lost in the
/// air still ends unkeyed. Any other `src`, `ttl_ms == 0` or `ttl_ms > 5000`
/// is [`IAX_ERR_INVALID`] and changes nothing. Otherwise the result is as
/// [`iax_station_ptt_source`]'s press, including during a picture: the
/// press stops it and returns [`IAX_ERR_PTT_LATCHED`], meaning "the
/// picture was stopped", and arms no lease.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_ptt_lease_press(
    st: *mut IaxStation,
    src: u32,
    ttl_ms: u32,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let ttl = Duration::from_millis(u64::from(ttl_ms));
        let r = ptt_source_from_ffi(src).and_then(|s| station.inner.ptt_lease_press(s, ttl));
        result_code(station, r)
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Extend the lease of a source that holds one. Returns [`IAX_OK`], or
/// [`IAX_ERR_NOT_LEASED`] when `src` holds no lease (never pressed, already
/// released, stopped or expired): renew never presses, so a renew racing a
/// forced stop cannot re-key. An unknown `src` is [`IAX_ERR_INVALID`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_ptt_lease_renew(st: *mut IaxStation, src: u32) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let r = ptt_source_from_ffi(src).and_then(|s| station.inner.ptt_lease_renew(s));
        result_code(station, r)
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Set the transmit time-out: the longest the radio may stay on air
/// continuously, whichever sources hold it. `ms` must be 60000..=600000
/// (1 to 10 minutes). Anything else, `0` included, is [`IAX_ERR_INVALID`]
/// and the value in force stays, so no binding can turn the time-out off.
/// A new station runs on 120000. Read it back from
/// [`IaxState::ptt_tx_timeout_ms`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_tx_timeout_ms(st: *mut IaxStation, ms: u32) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let timeout = Duration::from_millis(u64::from(ms));
        result_code(station, station.inner.set_tx_timeout(timeout))
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Send a single DTMF digit to the active call's peer (iax-0e9b). How the
/// digit is emitted follows the mode set via [`iax_station_set_dtmf_mode`]
/// (iax-7fff): by default one complete, fixed-duration in-band tone (~250 ms);
/// in [`IaxDtmfMode::Protocol`] one out-of-band `DTMF BEGIN`/`DTMF END` frame
/// pair. `digit` is an ASCII byte and must be one of the 16 DTMF keys
/// (`'0'..='9'`, `'*'`, `'#'`, `'A'..='D'`; iax-47ae); any other byte returns
/// [`IAX_ERR_INVALID_DIGIT`] without touching the call. Returns
/// [`IAX_ERR_NOT_CONNECTED`] while idle, [`IAX_ERR_NULL`] for a NULL handle.
///
/// Input command only: nothing is stored, returned, or logged.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_send_dtmf(st: *mut IaxStation, digit: c_char) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        // c_char may be signed; reinterpret the raw byte (no sign loss) — a
        // non-ASCII byte (high bit set) is never a dialer key.
        let byte = digit.to_ne_bytes()[0];
        if !byte.is_ascii() {
            return IAX_ERR_INVALID_DIGIT;
        }
        result_code(station, station.inner.send_dtmf(char::from(byte)))
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Send a multi-digit DTMF command to the active call as one engine-timed
/// sequence (iax-4b7a): ~250 ms tone + ~100 ms gap per digit, honoring the
/// mode set via [`iax_station_set_dtmf_mode`]. Validation is all-or-nothing:
/// `digits` must be a NUL-terminated string of the 16 DTMF keys only, or
/// [`IAX_ERR_INVALID_DIGIT`] is returned and nothing is sent (an empty string
/// is rejected the same way). The queue advances on [`iax_station_snapshot`]
/// polls; progress is [`IaxState::dtmf_played`] / [`IaxState::dtmf_total`].
/// Returns [`IAX_ERR_NOT_CONNECTED`] while idle (nothing queued),
/// [`IAX_ERR_DTMF_BUSY`] while a previous sequence is still playing,
/// [`IAX_ERR_NULL`] for a NULL handle or string.
///
/// Input command only: nothing is stored beyond the queue, returned, or logged.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_send_dtmf_string(
    st: *mut IaxStation,
    digits: *const c_char,
) -> c_int {
    if st.is_null() || digits.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        // Non-UTF-8 bytes can never be dialer keys; reject them the same way
        // the per-digit validation would.
        let Ok(s) = unsafe { std::ffi::CStr::from_ptr(digits) }.to_str() else {
            return IAX_ERR_INVALID_DIGIT;
        };
        result_code(station, station.inner.send_dtmf_string(s))
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Drop the un-played remainder of an [`iax_station_send_dtmf_string`]
/// command (iax-4b7a). The digit currently sounding finishes its tone. Safe
/// to call when nothing is playing. Returns [`IAX_OK`] or [`IAX_ERR_NULL`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_cancel_dtmf(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.cancel_dtmf();
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

fn dtmf_mode_from_ffi(m: IaxDtmfMode) -> DtmfMode {
    match m {
        IaxDtmfMode::InBand => DtmfMode::InBand,
        IaxDtmfMode::Protocol => DtmfMode::Protocol,
    }
}

/// Select how [`iax_station_send_dtmf`] emits digits (iax-7fff): an in-band
/// tone in the TX audio path ([`IaxDtmfMode::InBand`], the default) or
/// out-of-band IAX2 protocol frames ([`IaxDtmfMode::Protocol`]). The mode is
/// stored on the station and applies to the digits sent after the change;
/// setting it while idle is fine. Returns [`IAX_OK`], [`IAX_ERR_NULL`] for a
/// NULL handle, or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_dtmf_mode(
    st: *mut IaxStation,
    mode: IaxDtmfMode,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.set_dtmf_mode(dtmf_mode_from_ffi(mode));
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Change the station's `AllStarLink` sign-in method (one of the
/// `IAX_PORTAL_AUTH_*` values) for the mints that follow; a call already up is
/// untouched. Returns [`IAX_OK`], [`IAX_ERR_INVALID`] for any other value (the
/// method in force is kept), [`IAX_ERR_NULL`] for a NULL handle, or
/// [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_portal_auth(st: *mut IaxStation, mode: c_int) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| match portal_auth_from_c(mode) {
        Some(m) => {
            station.inner.set_portal_auth(m);
            IAX_OK
        }
        None => IAX_ERR_INVALID,
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Set the input (TX/mic) gain multiplier (clamped `[0.0, 4.0]`).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_input_gain(st: *mut IaxStation, gain: c_float) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.set_input_gain(gain);
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Set the output (RX/speaker) gain multiplier (clamped `[0.0, 4.0]`:
/// 100%-400% headroom for boosting a quiet station, iax-a4e7).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_output_gain(st: *mut IaxStation, gain: c_float) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.set_output_gain(gain);
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// [`iax_station_monitor_state`]: no monitor device chosen, or no call's
/// output open.
pub const IAX_MONITOR_OFF: c_int = 0;
/// [`iax_station_monitor_state`]: the monitor is playing.
pub const IAX_MONITOR_PLAYING: c_int = 1;
/// [`iax_station_monitor_state`]: a monitor device is chosen but cannot play;
/// the reason is written to the caller's buffer.
pub const IAX_MONITOR_UNAVAILABLE: c_int = 2;

/// Choose the speaker monitor's device: a listen-only copy of the output,
/// played on a second device. `device` is named as `iax_station_set_devices`
/// names the output (a device-name substring); NULL or `""` turns the monitor
/// off. The choice outlives calls. Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL
/// `st`), [`IAX_ERR_AUDIO`] when the device cannot be resolved or opened right
/// now (the choice is kept; see [`iax_station_monitor_state`] and
/// [`iax_station_last_error`]), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_monitor_device(
    st: *mut IaxStation,
    device: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let device = unsafe { opt_str(device) };
        result_code(station, station.inner.set_monitor_device(device))
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Set the speaker monitor's volume (clamped `[0.0, 4.0]`, default 1.0; NaN
/// reads as 0). Applies live. Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL
/// `st`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_monitor_gain(st: *mut IaxStation, gain: c_float) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.set_monitor_gain(gain);
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Mute or unmute the speaker monitor (default unmuted). Live only. Returns
/// [`IAX_OK`], [`IAX_ERR_NULL`] (NULL `st`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_monitor_muted(st: *mut IaxStation, muted: bool) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.set_monitor_muted(muted);
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// What the speaker monitor is doing: [`IAX_MONITOR_OFF`] (0),
/// [`IAX_MONITOR_PLAYING`] (1) or [`IAX_MONITOR_UNAVAILABLE`] (2), or a
/// negative `IAX_ERR_*`. When unavailable, the reason is written to `buf` of
/// `len` bytes (NUL-terminated, truncate-safe); otherwise `buf` gets an empty
/// string. `buf` may be NULL when `len == 0`. A device name or error text —
/// secret-free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_monitor_state(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let (code, reason) = match station.inner.monitor_state() {
            MonitorState::Off => (IAX_MONITOR_OFF, String::new()),
            MonitorState::Playing => (IAX_MONITOR_PLAYING, String::new()),
            MonitorState::Unavailable(why) => (IAX_MONITOR_UNAVAILABLE, why),
        };
        unsafe { fill_buf(&reason, buf, len) };
        code
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Toggle RX/output compression on the live/next call (iax-a4e7 PHASE 1):
/// automatic leveling of the RECEIVED audio, reusing the mic-path compressor
/// (makeup gain included) on the output bus, applied BEFORE the output gain
/// multiply so the 100%-400% output-gain range amplifies the already-leveled
/// signal. Shared across networks (output is listener-side). Takes effect
/// immediately on an active call's output bus. Returns [`IAX_OK`],
/// [`IAX_ERR_NULL`] (NULL `st`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_rx_compression(st: *mut IaxStation, on: bool) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.set_rx_compression(on);
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Set the RX/output compression strength (`level` clamped to `0.0..=1.0`):
/// `0.0` = light, `1.0` = most aggressive, default `0.90`. Takes effect
/// immediately when RX compression is enabled (iax-a4e7 PHASE 1). Returns
/// [`IAX_OK`], [`IAX_ERR_NULL`] (NULL `st`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_rx_compression_level(
    st: *mut IaxStation,
    level: c_float,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.set_rx_compression_level(level);
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Configure the RX jitter buffer (iax-rxjb): whether received audio is played
/// out of the adaptive buffer at all, and the window (`min_ms`..=`max_ms`) its
/// depth may live in.
///
/// The defaults are Asterisk `chan_iax2`'s — enabled, `min_ms` 40, `max_ms`
/// 200 — because the node at the other end of an `AllStarLink` call is Asterisk.
/// A larger `min_ms` buys fewer holes with more latency. Both bounds are
/// clamped to `0..=500` ms and a `max_ms` below `min_ms` is raised to meet it:
/// a setting is repaired, never refused. Takes effect immediately, mid-call,
/// with no reconnect; read the effective values back from `IaxState`'s
/// `rx_jb_enabled` / `rx_jb_min_ms` / `rx_jb_max_ms`. Returns [`IAX_OK`],
/// [`IAX_ERR_NULL`] (NULL `st`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_rx_jitter(
    st: *mut IaxStation,
    enabled: bool,
    min_ms: c_uint,
    max_ms: c_uint,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.set_rx_jitter(enabled, min_ms, max_ms);
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Toggle mic voice compression on the live/next call. Takes effect immediately
/// on an active call's capture lane. Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL
/// `st`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_compression(st: *mut IaxStation, on: bool) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.set_compression(on);
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Set the neural mic noise-reduction strength (`level` clamped to
/// `0.0..=1.0`): `1.0` = full denoise (default), `0.0` = bypass. Takes effect
/// immediately.
///
/// RNNoise has no strength parameter of its own, so this drives a
/// delay-compensated dry/wet mix. It has no effect while the classical
/// hum-filter-plus-gate chain is running — read `IaxState::denoise_chain` to
/// see which is live. Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL `st`), or
/// [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_denoise_strength(
    st: *mut IaxStation,
    level: c_float,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.set_denoise_strength(level);
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Set the mic voice-compression strength (`level` clamped to `0.0..=1.0`):
/// `0.0` = light, `1.0` = most aggressive, default `0.90`. Takes effect
/// immediately when compression is enabled. Returns [`IAX_OK`], [`IAX_ERR_NULL`]
/// (NULL `st`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_compression_level(
    st: *mut IaxStation,
    level: c_float,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.set_compression_level(level);
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Set the TX trim gain (0.0..=4.0 clamped, default 1.0): the final output
/// stage after compression. Attenuates a hot mic that compression makeup gain
/// would otherwise keep loud; values above 1.0 boost (clamped at full scale).
/// Takes effect immediately on the live/next call. Returns [`IAX_OK`],
/// [`IAX_ERR_NULL`] (NULL `st`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_tx_trim(st: *mut IaxStation, gain: c_float) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.set_tx_trim(gain);
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Set the live spectrum peak-hold decay in dB/SECOND (`db_per_sec` clamped to
/// `1.0..=1600.0`, default `800.0`). Drives the fall-rate of the peak-held
/// spectrum bars shared by the mic monitor, the live-call TX, and the live-call
/// RX analyzers (iax-8616) — a single call scrubs every visible spectrum at
/// once. Applies to the analyzers that are currently live (the mic monitor if
/// monitoring, the active call's TX/RX if a call is up). Returns [`IAX_OK`],
/// [`IAX_ERR_NULL`] (NULL `st`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_spectrum_decay(
    st: *mut IaxStation,
    db_per_sec: c_float,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.set_spectrum_decay(db_per_sec);
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Set the VOX pre-roll / look-back length in milliseconds (`ms` clamped to
/// `0..=250`, `0` = disabled, the default). When software VOX keys the call,
/// the engine flushes this much buffered mic audio ahead of the live stream so
/// the speech onset is not clipped. Takes effect immediately on the active
/// routed mic. Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL `st`), or
/// [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_vox_preroll_ms(st: *mut IaxStation, ms: c_uint) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.set_vox_preroll_ms(ms);
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Toggle mic noise reduction (denoise) on the live/next call. Takes effect
/// immediately on an active call's capture lane. Returns [`IAX_OK`],
/// [`IAX_ERR_NULL`] (NULL `st`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_noise_reduction(st: *mut IaxStation, on: bool) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.set_noise_reduction(on);
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

// ---------------------------------------------------------------------------
// Monitor mode (mic capture without a call)
// ---------------------------------------------------------------------------

/// Monitor THIS device (iax-2377): open the capture device and run the mic lane
/// WITHOUT a call so a front-end can preview / characterize the mic before
/// dialing. `input` is a capture-device name substring, or NULL for the system
/// default.
///
/// Call it again to change mics: asking for a DIFFERENT resolved device stops
/// the running monitor and opens the new one, so a front-end's device picker
/// moves the stream and not just its label; asking for the device already
/// monitored is a no-op. The device is resolved before the running monitor is
/// touched, so a name that resolves to nothing returns an error and leaves the
/// current monitor running. Still call-safe: while a call is active it opens
/// nothing (the device is already open on the call's mic lane) and returns
/// [`IAX_OK`]; a monitor on another device is stopped. Call it again when the
/// call has ended, whoever ended it.
///
/// Stop it with [`iax_station_monitor_stop`]. Returns [`IAX_OK`],
/// [`IAX_ERR_AUDIO`] (device resolve/open failed), [`IAX_ERR_NULL`] (NULL `st`),
/// or [`IAX_ERR_PANIC`].
///
/// NOTE: opens an audio device (blocking); call it off any UI thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_monitor_start(
    st: *mut IaxStation,
    input: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let input = unsafe { opt_str(input) };
        result_code(station, station.inner.monitor_start(input.as_deref()))
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Stop monitor mode and release the capture device. Idempotent (no-op if not
/// monitoring). Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL `st`), or
/// [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_monitor_stop(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.monitor_stop();
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Copy the live voice-band mic spectrum (iax-e73e) into the caller-allocated
/// `out` array (capacity `cap` floats) and return the number of bins written
/// (`0` while not monitoring), or a negative `IAX_ERR_*`. Each value is a
/// peak-held dBFS magnitude (`-120.0..=0.0`); the bins are log-spaced from
/// 100 Hz to [`iax_station_mic_spectrum_hi_hz`]. Poll-only (no callback); the
/// front-end polls 30 or 60 times a second. The values are plain dBFS floats
/// and carry no sensitive data. `out` may be NULL only when `cap == 0` (a no-op
/// that returns 0).
///
/// Returns [`IAX_ERR_NULL`] (NULL `st`, or NULL `out` with `cap > 0`) or
/// [`IAX_ERR_PANIC`] on the boundary panic path.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_mic_spectrum(
    st: *mut IaxStation,
    out: *mut c_float,
    cap: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    if out.is_null() && cap > 0 {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        if cap == 0 {
            return 0;
        }
        // Clamp to the most bins we could ever write so a caller that over-states
        // `cap` cannot make us materialize an out-of-bounds slice; the engine
        // never emits more than `IAX_SPECTRUM_BINS`.
        let n_slice = cap.min(IAX_SPECTRUM_BINS);
        let slice = unsafe { std::slice::from_raw_parts_mut(out, n_slice) };
        let n = station.inner.mic_spectrum(slice);
        c_int::try_from(n).unwrap_or(c_int::MAX)
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// A band edge as the C ABI returns it: whole Hz, `0` for none.
#[allow(clippy::cast_possible_truncation, reason = "an audio frequency")]
fn whole_hz(hz: Option<f32>) -> c_int {
    hz.map_or(0, |hz| hz.round() as c_int)
}

/// Upper edge, in whole Hz, of the band [`iax_station_mic_spectrum`]'s bins
/// cover (`0` while not monitoring), or a negative `IAX_ERR_*`. The bins are
/// log-spaced from 100 Hz up to it. It follows the sample rate the bins
/// come from (3900 at 8 kHz, 7900 at 16 kHz), so ask rather than assume.
///
/// Returns [`IAX_ERR_NULL`] (NULL `st`) or [`IAX_ERR_PANIC`] on the boundary
/// panic path.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_mic_spectrum_hi_hz(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        whole_hz(station.inner.mic_spectrum_hi_hz())
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// The body the three `iax_station_*_spectrum_frames` share.
unsafe fn spectrum_frames(
    st: *mut IaxStation,
    cursor: *mut u64,
    out: *mut c_float,
    max_frames: usize,
    read: impl FnOnce(&astar_station::Station, u64, &mut [f32]) -> (usize, u64),
) -> c_int {
    if st.is_null() || cursor.is_null() || (out.is_null() && max_frames > 0) {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        // Never more than the engine keeps, so a caller that over-states
        // `max_frames` cannot make us build an out-of-bounds slice.
        let frames = max_frames.min(IAX_SPECTRUM_FRAMES_KEPT);
        let out: &mut [f32] = if frames == 0 {
            &mut []
        } else {
            unsafe { std::slice::from_raw_parts_mut(out, frames * IAX_SPECTRUM_BINS) }
        };
        let (n, next) = read(&station.inner, unsafe { *cursor }, out);
        unsafe { *cursor = next };
        c_int::try_from(n).unwrap_or(c_int::MAX)
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// A frame rate as the C ABI returns it: thousandths of a hertz, `0` for none.
#[allow(clippy::cast_possible_truncation, reason = "tens of frames a second")]
fn milli_hz(hz: Option<f32>) -> c_int {
    hz.map_or(0, |hz| (hz * 1_000.0).round() as c_int)
}

/// Copy the frames of the live **microphone** spectrum that came after
/// `*cursor` into `out`, and move `*cursor` on, so that calling again gives
/// each frame once. A frame is one set of `IAX_SPECTRUM_BINS` floats, exactly
/// what [`iax_station_mic_spectrum`] gave after one FFT. `out` has room for
/// `max_frames` of them, and they are written whole and oldest first. Returns
/// how many were written (`0` while not monitoring, and then `*cursor` stays
/// as it is), or a negative `IAX_ERR_*`.
///
/// Start with `*cursor = UINT64_MAX`, which means "from now on" and writes
/// nothing. The engine keeps the last `IAX_SPECTRUM_FRAMES_KEPT` frames. When
/// more are waiting than that, or than fit, the newest are given and the
/// others skipped. A cursor larger than the engine's count belongs to an
/// analyzer that is gone, and this one is then read from its oldest frame.
/// Poll-only; carries no sensitive data. `out` may be NULL only when
/// `max_frames == 0`.
///
/// Returns [`IAX_ERR_NULL`] (NULL `st` or `cursor`, or NULL `out` with
/// `max_frames > 0`) or [`IAX_ERR_PANIC`] on the boundary panic path.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_mic_spectrum_frames(
    st: *mut IaxStation,
    cursor: *mut u64,
    out: *mut c_float,
    max_frames: usize,
) -> c_int {
    unsafe {
        spectrum_frames(st, cursor, out, max_frames, |station, after, out| {
            station.mic_spectrum_frames(after, out)
        })
    }
}

/// How many frames a second [`iax_station_mic_spectrum_frames`] gets, in
/// thousandths of a hertz (`0` while not monitoring), or a negative
/// `IAX_ERR_*`. It follows the sample rate the bins come from (31250 at 8 kHz,
/// 62500 at 16 kHz), so ask rather than assume.
///
/// Returns [`IAX_ERR_NULL`] (NULL `st`) or [`IAX_ERR_PANIC`] on the boundary
/// panic path.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_mic_spectrum_fft_rate_milli_hz(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        milli_hz(station.inner.mic_spectrum_fft_rate_hz())
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Copy the live-call **TX** spectrum (iax-2b09) — the audio you are sending on
/// the active network call — into the caller-allocated `out` array (capacity
/// `cap` floats), returning the number of bins written (`0` with no active
/// call), or a negative `IAX_ERR_*`. Same bin contract as
/// [`iax_station_mic_spectrum`] (peak-held dBFS, log-spaced voice band,
/// `IAX_SPECTRUM_BINS` max). Poll-only; carries no sensitive data. `out` may be
/// NULL only when `cap == 0`.
///
/// Returns [`IAX_ERR_NULL`] (NULL `st`, or NULL `out` with `cap > 0`) or
/// [`IAX_ERR_PANIC`] on the boundary panic path.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_tx_spectrum(
    st: *mut IaxStation,
    out: *mut c_float,
    cap: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    if out.is_null() && cap > 0 {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        if cap == 0 {
            return 0;
        }
        let n_slice = cap.min(IAX_SPECTRUM_BINS);
        let slice = unsafe { std::slice::from_raw_parts_mut(out, n_slice) };
        let n = station.inner.tx_spectrum(slice);
        c_int::try_from(n).unwrap_or(c_int::MAX)
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Copy the live-call **RX** spectrum (iax-2b09) — the audio received from the
/// far end on the active network call — into the caller-allocated `out` array
/// (capacity `cap` floats), returning the number of bins written (`0` with no
/// active call), or a negative `IAX_ERR_*`. Same bin contract as
/// [`iax_station_mic_spectrum`]. Poll-only; carries no sensitive data. `out` may
/// be NULL only when `cap == 0`.
///
/// Returns [`IAX_ERR_NULL`] (NULL `st`, or NULL `out` with `cap > 0`) or
/// [`IAX_ERR_PANIC`] on the boundary panic path.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_rx_spectrum(
    st: *mut IaxStation,
    out: *mut c_float,
    cap: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    if out.is_null() && cap > 0 {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        if cap == 0 {
            return 0;
        }
        let n_slice = cap.min(IAX_SPECTRUM_BINS);
        let slice = unsafe { std::slice::from_raw_parts_mut(out, n_slice) };
        let n = station.inner.rx_spectrum(slice);
        c_int::try_from(n).unwrap_or(c_int::MAX)
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Upper edge, in whole Hz, of the band [`iax_station_tx_spectrum`]'s and
/// [`iax_station_rx_spectrum`]'s bins cover (`0` with no active call), or a
/// negative `IAX_ERR_*`. The bins are log-spaced from 100 Hz up to it. It
/// follows the sample rate the bins come from (3900 at 8 kHz, 7900 at 16 kHz),
/// so ask rather than assume.
///
/// Returns [`IAX_ERR_NULL`] (NULL `st`) or [`IAX_ERR_PANIC`] on the boundary
/// panic path.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_call_spectrum_hi_hz(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        whole_hz(station.inner.call_spectrum_hi_hz())
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Copy the frames of the live-call **TX** spectrum that came after `*cursor`
/// into `out`, and move `*cursor` on. The same contract as
/// [`iax_station_mic_spectrum_frames`], with the frames of
/// [`iax_station_tx_spectrum`]: `0`, and `*cursor` stays as it is, with no
/// active call.
///
/// Returns [`IAX_ERR_NULL`] (NULL `st` or `cursor`, or NULL `out` with
/// `max_frames > 0`) or [`IAX_ERR_PANIC`] on the boundary panic path.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_tx_spectrum_frames(
    st: *mut IaxStation,
    cursor: *mut u64,
    out: *mut c_float,
    max_frames: usize,
) -> c_int {
    unsafe {
        spectrum_frames(st, cursor, out, max_frames, |station, after, out| {
            station.tx_spectrum_frames(after, out)
        })
    }
}

/// Copy the frames of the live-call **RX** spectrum that came after `*cursor`
/// into `out`, and move `*cursor` on. The same contract as
/// [`iax_station_mic_spectrum_frames`], with the frames of
/// [`iax_station_rx_spectrum`]: `0`, and `*cursor` stays as it is, with no
/// active call.
///
/// Returns [`IAX_ERR_NULL`] (NULL `st` or `cursor`, or NULL `out` with
/// `max_frames > 0`) or [`IAX_ERR_PANIC`] on the boundary panic path.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_rx_spectrum_frames(
    st: *mut IaxStation,
    cursor: *mut u64,
    out: *mut c_float,
    max_frames: usize,
) -> c_int {
    unsafe {
        spectrum_frames(st, cursor, out, max_frames, |station, after, out| {
            station.rx_spectrum_frames(after, out)
        })
    }
}

/// How many frames a second [`iax_station_tx_spectrum_frames`] and
/// [`iax_station_rx_spectrum_frames`] each get, in thousandths of a hertz (`0`
/// with no active call), or a negative `IAX_ERR_*`. It follows the call's
/// sample rate (31250 at 8 kHz, 62500 at 16 kHz), so ask rather than assume.
///
/// Returns [`IAX_ERR_NULL`] (NULL `st`) or [`IAX_ERR_PANIC`] on the boundary
/// panic path.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_call_spectrum_fft_rate_milli_hz(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        milli_hz(station.inner.call_spectrum_fft_rate_hz())
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

// ---------------------------------------------------------------------------
// Mic characterization + profile (iax-5fb6 / iax-2095)
// ---------------------------------------------------------------------------

/// Characterize the monitored mic (iax-5fb6) and write the resulting
/// [`crate::IaxStation`]-side `MicProfile` as JSON into the caller buffer `buf`
/// of `len` bytes (NUL-terminated, truncate-safe). Returns the byte length the
/// full JSON needs (excluding the NUL) so the caller can size/retry, or a
/// negative `IAX_ERR_*`. Pass `len == 0` to query the size.
///
/// Requires monitor mode to be running (see [`iax_station_monitor_start`]); call
/// after a few seconds of monitored silence. When not monitoring, writes an
/// empty string and returns 0. `harmonic_comb` toggles harmonic-aware notch
/// detection — **pass `false` for the default flat detector**; `true` enables a
/// learned-fundamental notch comb that catches rolled-off upper harmonics
/// (iax-5fb6; gated here so the comb stays off until validated).
///
/// The JSON carries plain DSP numbers only (high-pass, notch frequencies/Q,
/// noise floor, gate threshold) — no credential fields.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_characterize(
    st: *mut IaxStation,
    harmonic_comb: bool,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let json = match station.inner.characterize(harmonic_comb) {
            Some(profile) => serde_json::to_string(&profile).unwrap_or_default(),
            None => String::new(),
        };
        unsafe { fill_buf(&json, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Parse the `opts_json` of [`iax_station_characterize_opts`]: an empty or
/// whitespace-only string is the defaults, anything that is not a JSON object
/// of the three known keys (each of the right type) is [`IAX_ERR_IAX`]. Keys the
/// engine does not know are ignored, so a newer front-end can talk to an older
/// library.
fn parse_characterize_opts(text: &str) -> Result<astar_station::CharacterizeOpts, c_int> {
    let mut opts = astar_station::CharacterizeOpts::default();
    if text.trim().is_empty() {
        return Ok(opts);
    }
    let value: serde_json::Value = serde_json::from_str(text).map_err(|_| IAX_ERR_IAX)?;
    let obj = value.as_object().ok_or(IAX_ERR_IAX)?;
    if let Some(v) = obj.get("harmonic_comb") {
        opts.harmonic_comb = v.as_bool().ok_or(IAX_ERR_IAX)?;
    }
    if let Some(v) = obj.get("peak_margin_db") {
        // A plain f32 on the engine side, so `null` is a type error here — only
        // `threshold_dbfs` below is optional and accepts `null`.
        let margin = v.as_f64().ok_or(IAX_ERR_IAX)?;
        // A dB margin is a small number; the engine clamps it to 0..=60 anyway.
        #[allow(clippy::cast_possible_truncation)]
        let margin = margin as f32;
        opts.peak_margin_db = margin;
    }
    if let Some(v) = obj.get("threshold_dbfs") {
        // Explicit `null` is "no absolute threshold" — the same as leaving the
        // key out — so a front-end can send one shape of options either way.
        opts.threshold_dbfs = if v.is_null() {
            None
        } else {
            let threshold = v.as_f64().ok_or(IAX_ERR_IAX)?;
            // A dBFS level is a small number; the engine clamps it to
            // -140..=0 anyway.
            #[allow(clippy::cast_possible_truncation)]
            Some(threshold as f32)
        };
    }
    Ok(opts)
}

/// Characterize the monitored mic with JSON options — the same buffer contract
/// and the same output JSON as [`iax_station_characterize`], but the caller
/// chooses the peak margin as well as the harmonic comb.
///
/// `opts_json` is
/// `{"harmonic_comb":false,"peak_margin_db":12.0,"threshold_dbfs":-60.0}`. Every
/// key is optional and NULL or an empty string means "all defaults" (comb off,
/// 12 dB, no absolute threshold — exactly
/// `iax_station_characterize(st, false, …)`).
///
/// The two detection knobs are alternatives, and `threshold_dbfs` wins:
///
/// * `peak_margin_db` is RELATIVE — how far above the spectral-median noise
///   floor a tone must stand to be worth notching. Raise it to leave quiet
///   peaks alone. Clamped to 0–60 dB.
/// * `threshold_dbfs` is ABSOLUTE — a level, in the same sinusoid-normalised
///   dBFS the live spectrum ([`iax_station_mic_spectrum`]) reports, that a peak
///   must exceed. A tone drawn above that line on a spectrum display is above
///   it for the detector too. Clamped to −140–0 dBFS. `null` (or an absent key)
///   means "no absolute threshold": the relative margin decides.
///
/// Either way, a mic with nothing above the bar characterizes as a PASS-THROUGH
/// profile (an empty notch list) that changes nothing in the mic lane. The
/// engine records the clamped values it actually used in the profile it
/// returns.
///
/// Returns the byte length the full JSON needs (excluding the NUL), or a
/// negative `IAX_ERR_*`: [`IAX_ERR_NULL`] (NULL `st`), [`IAX_ERR_UTF8`]
/// (non-UTF-8 `opts_json`), [`IAX_ERR_IAX`] (unparsable options), or
/// [`IAX_ERR_PANIC`]. When not monitoring, writes an empty string and returns 0.
///
/// The JSON carries plain DSP numbers only — no credential fields.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_characterize_opts(
    st: *mut IaxStation,
    opts_json: *const c_char,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        // NULL options == all defaults.
        let text = if opts_json.is_null() {
            ""
        } else {
            match unsafe { req_str(opts_json) } {
                Ok(s) => s,
                Err(c) => return c,
            }
        };
        let opts = match parse_characterize_opts(text) {
            Ok(o) => o,
            Err(c) => return c,
        };
        let json = match station.inner.characterize_with(opts) {
            Some(profile) => serde_json::to_string(&profile).unwrap_or_default(),
            None => String::new(),
        };
        unsafe { fill_buf(&json, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Apply (or clear) a calibrated per-mic profile (iax-2095). `json` is a
/// `MicProfile` JSON string as produced by [`iax_station_characterize`] (or
/// persisted by the front-end), or NULL to CLEAR the profile back to the generic
/// noise reducer. A recalled profile rebuilds the live call's noise-reduction
/// comb (and seeds the next call). The JSON carries plain DSP numbers only
/// (high-pass, notch frequencies/Q, noise floor, gate threshold) — no credential
/// fields.
///
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL `st`), [`IAX_ERR_UTF8`] (non-UTF-8
/// `json`), [`IAX_ERR_AUDIO`] (malformed/invalid profile JSON), or
/// [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_mic_profile(
    st: *mut IaxStation,
    json: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        // NULL json clears the profile.
        if json.is_null() {
            station.inner.set_mic_profile(None);
            return IAX_OK;
        }
        let s = match unsafe { req_str(json) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        match serde_json::from_str::<astar_station::MicProfile>(s) {
            Ok(profile) => {
                station.inner.set_mic_profile(Some(profile));
                IAX_OK
            }
            Err(_) => IAX_ERR_AUDIO,
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

// ---------------------------------------------------------------------------
// Poll: snapshot + next_event
// ---------------------------------------------------------------------------

/// Fill the caller-allocated `out` with the latest call state. Cheap; poll it.
/// The `ptt_*` fields are read after the console fields, so a latch caused by
/// the call ending is already reported in the same snapshot.
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL `st`/`out`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_snapshot(st: *mut IaxStation, out: *mut IaxState) -> c_int {
    if st.is_null() || out.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let snap = station.inner.snapshot();
        station.remember_stopped(&snap);
        let ptt = station.inner.ptt_snapshot();
        unsafe {
            *out = fill_state(
                &snap,
                cfg!(feature = "echolink") && station.inner.echolink_available(),
                &ptt,
            );
        }
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Drain one queued lifecycle event into the caller-allocated `out`. When no
/// event is queued, `out.kind` is set to [`IaxEventKind::None`]. Returns
/// [`IAX_OK`], [`IAX_ERR_NULL`], or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_next_event(st: *mut IaxStation, out: *mut IaxEvent) -> c_int {
    if st.is_null() || out.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let ev = station.inner.next_event();
        // Stash the incoming caller id so a Manual-answer caller can read it
        // via `iax_station_incoming_from` after seeing the edge.
        if let Some(StationEvent::IncomingCall { from }) = &ev
            && let Ok(mut slot) = station.last_incoming.lock()
        {
            slot.clear();
            slot.push_str(from);
        }
        let filled = match ev {
            None => IaxEvent {
                kind: IaxEventKind::None,
                remote_ptt: false,
            },
            Some(StationEvent::Answered) => IaxEvent {
                kind: IaxEventKind::Answered,
                remote_ptt: false,
            },
            Some(StationEvent::RemotePtt(on)) => IaxEvent {
                kind: IaxEventKind::RemotePtt,
                remote_ptt: on,
            },
            // The reason string is intentionally not carried across the ABI
            // here; only the edge kind is exposed (it is secret-free).
            Some(StationEvent::Hangup { .. }) => IaxEvent {
                kind: IaxEventKind::Hangup,
                remote_ptt: false,
            },
            // The new mode is not carried across the ABI here; only the edge
            // kind is exposed. Callers read the live mode from a status query.
            Some(StationEvent::ModeChanged(_)) => IaxEvent {
                kind: IaxEventKind::ModeChanged,
                remote_ptt: false,
            },
            // The caller id is not carried across the ABI yet; only the edge
            // kind is exposed. Callers read it from a status query.
            Some(StationEvent::IncomingCall { .. }) => IaxEvent {
                kind: IaxEventKind::Incoming,
                remote_ptt: false,
            },
            Some(StationEvent::Registered) => IaxEvent {
                kind: IaxEventKind::Registered,
                remote_ptt: false,
            },
            // The reason string is intentionally not carried across the ABI
            // here; only the edge kind is exposed (it is secret-free).
            Some(StationEvent::RegisterFailed { .. }) => IaxEvent {
                kind: IaxEventKind::RegisterFailed,
                remote_ptt: false,
            },
        };
        unsafe {
            *out = filled;
        }
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

// ---------------------------------------------------------------------------
// Devices
// ---------------------------------------------------------------------------

/// Enumerate input device names, newline-joined, into the caller buffer `buf`
/// of `len` bytes (NUL-terminated, truncate-safe). Returns the number of bytes
/// the full list needs (excluding the NUL) so the caller can detect truncation,
/// or a negative `IAX_ERR_*` code. Pass `len == 0` to query the required size.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_list_inputs(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    unsafe { list_devices_dir(st, buf, len, true) }
}

/// Enumerate output device names, newline-joined, into the caller buffer.
/// Same contract as [`iax_station_list_inputs`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_list_outputs(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    unsafe { list_devices_dir(st, buf, len, false) }
}

unsafe fn list_devices_dir(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
    inputs: bool,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| match station.inner.list_devices() {
        Ok((ins, outs)) => {
            let list = if inputs { ins } else { outs };
            let joined = list.join("\n");
            unsafe { fill_buf(&joined, buf, len) }
        }
        Err(e) => station.fail(&e),
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Set the capture/playback devices applied to the next connect. NULL selects
/// the system default for that direction. Returns [`IAX_OK`], [`IAX_ERR_NULL`]
/// (NULL `st`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_devices(
    st: *mut IaxStation,
    input: *const c_char,
    output: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let input = unsafe { opt_str(input) };
        let output = unsafe { opt_str(output) };
        station.inner.set_devices(input, output);
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

// ---------------------------------------------------------------------------
// Push-to-talk
//
// PTT *source* is the consumer's concern (a UI button, a spacebar handler, a
// serial device, a HID footswitch, …). This C-ABI exposes only the universal
// `iax_station_set_ptt(st, on)` keying hook plus the snapshot levels; a hardware
// source such as the UCI150 serial PTT lives in a separate, optional, cross-
// platform library that drives keying by calling `iax_station_set_ptt` (iax-0c79).
// Keeping it out of the core keeps this surface portable to every platform,
// including iOS where serial PTT cannot exist.
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// ABI layout parity
// ---------------------------------------------------------------------------

/// Size in bytes of [`IaxState`] as this library lays it out.
///
/// Every foreign binding mirrors `IaxState` by hand (ctypes `Structure`, a
/// Swift `struct`, …) and `iax_station_snapshot` writes `size_of::<IaxState>()`
/// bytes into the caller's buffer. A mirror that has fallen behind is therefore
/// not a cosmetic mismatch but a **heap overflow** in the caller, plus garbage
/// reads from every field past the first divergence. Bindings should assert
/// their mirror's size against this at load time so the drift fails loudly and
/// immediately instead of corrupting memory. Carries no state and no secret.
#[unsafe(no_mangle)]
pub extern "C" fn iax_state_size() -> usize {
    core::mem::size_of::<IaxState>()
}

/// Size in bytes of [`IaxEvent`] as this library lays it out. Same contract as
/// [`iax_state_size`]: `iax_station_next_event` fills a caller-allocated
/// `IaxEvent`, so a stale mirror overflows the caller's buffer.
#[unsafe(no_mangle)]
pub extern "C" fn iax_event_size() -> usize {
    core::mem::size_of::<IaxEvent>()
}

// ---------------------------------------------------------------------------
// Error text
// ---------------------------------------------------------------------------

/// Map an `IAX_ERR_*` code (or [`IAX_OK`]) to a `'static`, NUL-terminated,
/// human-readable C string. The returned pointer is owned by the library and
/// must **never** be freed by the caller. The strings are generic and
/// secret-free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_error_text(code: c_int) -> *const c_char {
    let s: &'static [u8] = match code {
        IAX_OK => b"ok\0",
        IAX_ERR_PANIC => b"internal panic\0",
        IAX_ERR_NULL => b"null pointer argument\0",
        IAX_ERR_NOT_CONNECTED => b"no active call\0",
        IAX_ERR_ALREADY_CONNECTED => b"a call is already in progress\0",
        IAX_ERR_PORTAL => b"portal authentication error\0",
        IAX_ERR_RESOLVE => b"node resolution failed\0",
        IAX_ERR_AUDIO => b"audio error\0",
        IAX_ERR_YSF => b"ysf error\0",
        IAX_ERR_NXDN => b"nxdn error\0",
        IAX_ERR_DMR => b"dmr error\0",
        IAX_ERR_P25 => b"p25 error\0",
        IAX_ERR_RECORD => b"recording error\0",
        IAX_ERR_ECHOLINK => b"echolink error\0",
        IAX_ERR_NOT_LEASED => b"ptt source holds no lease\0",
        IAX_ERR_INVALID => b"invalid argument\0",
        IAX_ERR_PTT_LATCHED => b"ptt source is latched: release it first\0",
        IAX_ERR_PICTURE => b"picture not sent\0",
        IAX_ERR_SUPERSEDED => b"replaced by a newer request\0",
        IAX_ERR_RADIOID => b"radioid database error\0",
        IAX_ERR_IAX => b"iax error\0",
        IAX_ERR_SERIAL => b"serial error\0",
        IAX_ERR_UTF8 => b"argument was not valid utf-8\0",
        IAX_ERR_UNSUPPORTED => b"operation not supported in this mode\0",
        IAX_ERR_MODE_MISMATCH => b"operation not valid in the current mode\0",
        IAX_ERR_LISTEN => b"listener bind failed\0",
        IAX_ERR_AT_CAPACITY => b"node at capacity\0",
        IAX_ERR_INVALID_DIGIT => b"not a valid DTMF digit\0",
        IAX_ERR_LINK => b"link operation failed\0",
        IAX_ERR_M17 => b"m17 error\0",
        IAX_ERR_DSTAR => b"dstar error\0",
        _ => b"unknown error\0",
    };
    s.as_ptr().cast::<c_char>()
}

#[cfg(test)]
mod ptt_error_code_tests {
    //! The three PTT error variants cross the ABI as their own codes, with
    //! their own static text. `err_code` matches `StationError` exhaustively,
    //! so a variant without an arm does not compile; these tests pin WHICH
    //! code and WHICH words.
    use super::{
        IAX_ERR_INVALID, IAX_ERR_NOT_LEASED, IAX_ERR_PTT_LATCHED, err_code, iax_error_text,
    };
    use astar_station::StationError;
    use std::ffi::{CStr, c_int};

    fn text(code: c_int) -> &'static str {
        // SAFETY: `iax_error_text` returns a pointer to a 'static,
        // NUL-terminated byte literal for every input.
        unsafe { CStr::from_ptr(iax_error_text(code)) }
            .to_str()
            .expect("error text is ASCII")
    }

    #[test]
    fn ptt_errors_map_to_their_own_codes() {
        assert_eq!(IAX_ERR_NOT_LEASED, -25);
        assert_eq!(IAX_ERR_INVALID, -26);
        assert_eq!(IAX_ERR_PTT_LATCHED, -27);
        assert_eq!(err_code(&StationError::NotLeased), IAX_ERR_NOT_LEASED);
        assert_eq!(
            err_code(&StationError::InvalidArgument(
                "lease ttl must be 1..=5000 ms"
            )),
            IAX_ERR_INVALID
        );
        assert_eq!(err_code(&StationError::PttLatched), IAX_ERR_PTT_LATCHED);
    }

    #[test]
    fn ptt_error_codes_have_their_own_text() {
        assert_eq!(text(IAX_ERR_NOT_LEASED), "ptt source holds no lease");
        assert_eq!(text(IAX_ERR_INVALID), "invalid argument");
        assert_eq!(
            text(IAX_ERR_PTT_LATCHED),
            "ptt source is latched: release it first"
        );
    }
}

#[cfg(test)]
mod fill_state_tests {
    //! Offline coverage of the snapshot mapping (iax-3e53): the negotiated
    //! codec crosses the ABI as its IAX2 format bit, `0` = none. The PTT
    //! arbiter's snapshot crosses field for field, with distinct values in
    //! every field so a transposition fails.
    use std::time::Duration;

    use super::{
        IAX_PTT_FORCED_LEASE_EXPIRED, IAX_PTT_FORCED_NONE, IAX_PTT_FORCED_TX_TIMEOUT, fill_state,
    };
    use astar_station::{
        ConsoleState, ForcedReason, ForcedRecord, PttArbiter, PttSnapshot, VoiceFormat,
    };

    fn idle_ptt() -> PttSnapshot {
        PttArbiter::new().snapshot()
    }

    #[test]
    fn a_stopped_speaker_or_mic_raises_its_own_flag() {
        let mut s = ConsoleState::default();
        let st = fill_state(&s, false, &idle_ptt());
        assert!(!st.speaker_stopped);
        assert!(!st.mic_stopped);
        s.speaker_stopped = Some("B02PTT-6522".into());
        let st = fill_state(&s, false, &idle_ptt());
        assert!(st.speaker_stopped);
        assert!(!st.mic_stopped);
        s.speaker_stopped = None;
        s.mic_stopped = Some("B02PTT-6522".into());
        let st = fill_state(&s, false, &idle_ptt());
        assert!(!st.speaker_stopped);
        assert!(st.mic_stopped);
    }

    #[test]
    fn negotiated_format_maps_to_the_iax2_format_bit() {
        let mut s = ConsoleState::default();
        let ptt = idle_ptt();
        assert_eq!(fill_state(&s, false, &ptt).negotiated_format, 0, "idle → 0");
        s.negotiated_format = Some(VoiceFormat::G711U);
        assert_eq!(
            fill_state(&s, false, &ptt).negotiated_format,
            4,
            "µ-law → bit 2"
        );
        s.negotiated_format = Some(VoiceFormat::Slin16);
        assert_eq!(
            fill_state(&s, false, &ptt).negotiated_format,
            32768,
            "slin16 → bit 15"
        );
    }

    #[test]
    fn ptt_snapshot_maps_field_for_field() {
        let ptt = PttSnapshot {
            sources: 0b0_1010,
            latched: 0b0_0100,
            forced: ForcedRecord {
                seq: 3,
                sources: 0b0_1000,
                reason: Some(ForcedReason::LeaseExpired),
            },
            tx_timeout: Duration::from_secs(300),
            picture_allowed: false,
        };
        let st = fill_state(&ConsoleState::default(), false, &ptt);
        assert_eq!(st.ptt_sources, 0b0_1010);
        assert_eq!(st.ptt_latched, 0b0_0100);
        assert_eq!(st.ptt_forced_seq, 3);
        assert_eq!(st.ptt_forced_sources, 0b0_1000);
        assert_eq!(st.ptt_forced_reason, IAX_PTT_FORCED_LEASE_EXPIRED);
        assert_eq!(st.ptt_tx_timeout_ms, 300_000);
    }

    #[test]
    fn ptt_forced_reason_maps_every_variant() {
        let mut ptt = idle_ptt();
        let s = ConsoleState::default();
        ptt.forced.reason = None;
        assert_eq!(
            fill_state(&s, false, &ptt).ptt_forced_reason,
            IAX_PTT_FORCED_NONE
        );
        ptt.forced.reason = Some(ForcedReason::LeaseExpired);
        assert_eq!(
            fill_state(&s, false, &ptt).ptt_forced_reason,
            IAX_PTT_FORCED_LEASE_EXPIRED
        );
        ptt.forced.reason = Some(ForcedReason::TxTimeout);
        assert_eq!(
            fill_state(&s, false, &ptt).ptt_forced_reason,
            IAX_PTT_FORCED_TX_TIMEOUT
        );
    }

    #[test]
    fn idle_arbiter_maps_to_zero_masks_and_the_two_minute_default() {
        let st = fill_state(&ConsoleState::default(), false, &idle_ptt());
        assert_eq!(st.ptt_sources, 0);
        assert_eq!(st.ptt_latched, 0);
        assert_eq!(st.ptt_forced_seq, 0);
        assert_eq!(st.ptt_forced_sources, 0);
        assert_eq!(st.ptt_forced_reason, IAX_PTT_FORCED_NONE);
        assert_eq!(st.ptt_tx_timeout_ms, 120_000);
    }
}

#[cfg(all(test, feature = "m17"))]
mod ptt_ffi_loopback_tests {
    //! The accepted path through the PTT entry points, on a station linked
    //! over M17 to a fake reflector on `127.0.0.1`. The idle-station tests in
    //! `tests/ffi.rs` only ever see refusals, so this is the one place a held
    //! source, a successful renew and the universal stop are checked across
    //! the ABI. Hermetic: `NullBackend` opens no device and every datagram
    //! goes to loopback.
    use std::mem::MaybeUninit;
    use std::net::{SocketAddr, UdpSocket};
    use std::thread;
    use std::time::{Duration, Instant};

    use super::{
        IAX_ERR_NOT_CONNECTED, IAX_ERR_NOT_LEASED, IAX_ERR_PTT_LATCHED, IAX_OK, IAX_PTT_BLUETOOTH,
        IAX_PTT_LEGACY, IAX_PTT_MANUAL, IaxState, IaxStation, iax_station_free,
        iax_station_ptt_lease_press, iax_station_ptt_lease_renew, iax_station_ptt_source,
        iax_station_ptt_stop_all, iax_station_set_ptt, iax_station_snapshot,
    };
    use astar_station::{CallStatus, Station, StationConfig};

    /// CONN (11 bytes) → ACKN, then silence; lives 8 s, far longer than the
    /// test. The same fake reflector as astar-station's PTT station tests.
    fn spawn_reflector() -> SocketAddr {
        let sock = UdpSocket::bind("127.0.0.1:0").expect("bind fake reflector");
        sock.set_read_timeout(Some(Duration::from_millis(100)))
            .expect("set read timeout");
        let addr = sock.local_addr().expect("local addr");
        thread::spawn(move || {
            let mut buf = [0u8; 4_096];
            let mut acked = false;
            let deadline = Instant::now() + Duration::from_secs(8);
            while Instant::now() < deadline {
                let Ok((n, src)) = sock.recv_from(&mut buf) else {
                    continue;
                };
                if !acked && n == 11 && &buf[0..4] == b"CONN" {
                    acked = true;
                    let _ = sock.send_to(b"ACKN", src);
                }
            }
        });
        addr
    }

    /// A heap `IaxStation` around a `NullBackend` station, as
    /// `iax_station_new` would build it, so `iax_station_free` owns it.
    pub(super) fn null_backend_station() -> *mut IaxStation {
        Box::into_raw(Box::new(IaxStation::wrap(Station::with_backend_factory(
            StationConfig::default(),
            Box::new(|| Box::new(astar_audio::NullBackend::new())),
        ))))
    }

    fn state_of(st: *mut IaxStation) -> IaxState {
        let mut out = MaybeUninit::<IaxState>::uninit();
        assert_eq!(
            unsafe { iax_station_snapshot(st, out.as_mut_ptr()) },
            IAX_OK
        );
        // SAFETY: `iax_station_snapshot` returned `IAX_OK`, so it wrote a
        // whole `IaxState` through `out`.
        unsafe { out.assume_init() }
    }

    /// Link `st` over M17 to a fresh fake reflector on loopback and wait
    /// (at most 2 s) for the answer. Each call spawns its own reflector,
    /// because a reflector acknowledges only one CONN.
    pub(super) fn link(st: *mut IaxStation) {
        let station = unsafe { &*st };
        let addr = spawn_reflector();
        assert!(
            station.inner.m17_available(),
            "Codec 2 must be available for the loopback link (astar's own always is)"
        );
        station
            .inner
            .m17_connect(&addr.ip().to_string(), addr.port(), 'A', "N0CALL")
            .expect("m17 connect to the loopback reflector");
        let deadline = Instant::now() + Duration::from_secs(2);
        while station.inner.snapshot().status != CallStatus::Answered && Instant::now() < deadline {
            thread::sleep(Duration::from_millis(10));
        }
        assert_eq!(
            station.inner.snapshot().status,
            CallStatus::Answered,
            "must link before keying"
        );
    }

    #[test]
    fn stop_all_releases_and_latches_every_held_source_across_the_abi() {
        let st = null_backend_station();
        let station = unsafe { &*st };
        link(st);

        let both = (1 << IAX_PTT_MANUAL) | (1 << IAX_PTT_BLUETOOTH);
        assert_eq!(
            unsafe { iax_station_ptt_source(st, IAX_PTT_MANUAL, true) },
            IAX_OK
        );
        assert_eq!(
            unsafe { iax_station_ptt_lease_press(st, IAX_PTT_BLUETOOTH, 1500) },
            IAX_OK
        );
        assert_eq!(
            unsafe { iax_station_ptt_lease_renew(st, IAX_PTT_BLUETOOTH) },
            IAX_OK,
            "a held lease renews"
        );
        let held = state_of(st);
        assert_eq!(held.ptt_sources, both, "both accepted presses hold");
        assert_eq!(held.ptt_latched, 0);

        assert_eq!(unsafe { iax_station_ptt_stop_all(st) }, IAX_OK);
        let stopped = state_of(st);
        assert_eq!(stopped.ptt_sources, 0, "stop_all must release every source");
        assert_eq!(
            stopped.ptt_latched, both,
            "stop_all latches every source that held"
        );
        assert_eq!(stopped.ptt_forced_seq, 0, "stop_all is not a forced stop");
        assert_eq!(
            unsafe { iax_station_ptt_lease_renew(st, IAX_PTT_BLUETOOTH) },
            IAX_ERR_NOT_LEASED,
            "the stop ended the lease, so renew cannot re-key"
        );

        station.inner.m17_disconnect();
        unsafe { iax_station_free(st) };
    }

    /// Rob, 2026-10-09: Legacy (`set_ptt`, astar-server `/key`) latches only
    /// on the transmit time-out and on a stop-all. A hang-up releases a held
    /// Legacy key with no latch (Manual, held alongside it, does latch), so
    /// the next call's `set_ptt(true)` keys; a stop-all latches Legacy until
    /// `set_ptt(false)`.
    #[test]
    fn legacy_is_released_by_hang_up_but_latched_by_stop_all_across_the_abi() {
        let st = null_backend_station();
        let station = unsafe { &*st };
        let legacy = 1 << IAX_PTT_LEGACY;
        let manual = 1 << IAX_PTT_MANUAL;

        link(st);
        assert_eq!(unsafe { iax_station_set_ptt(st, true) }, IAX_OK);
        assert_eq!(
            unsafe { iax_station_ptt_source(st, IAX_PTT_MANUAL, true) },
            IAX_OK
        );
        assert_eq!(state_of(st).ptt_sources, legacy | manual);

        station.inner.m17_disconnect();
        let hung_up = state_of(st);
        assert_eq!(hung_up.ptt_sources, 0, "the hang-up releases every source");
        assert_eq!(
            hung_up.ptt_latched, manual,
            "the hang-up latches Manual but releases Legacy with no latch"
        );
        assert_eq!(
            unsafe { iax_station_set_ptt(st, true) },
            IAX_ERR_NOT_CONNECTED,
            "between calls set_ptt(true) is the console's refusal, never PTT_LATCHED"
        );
        assert_eq!(
            state_of(st).ptt_latched,
            manual,
            "and that refusal latches nothing"
        );

        link(st);
        assert_eq!(
            unsafe { iax_station_set_ptt(st, true) },
            IAX_OK,
            "the next call's set_ptt(true) keys with no set_ptt(false) in between"
        );
        assert_eq!(state_of(st).ptt_sources, legacy);

        assert_eq!(unsafe { iax_station_ptt_stop_all(st) }, IAX_OK);
        let stopped = state_of(st);
        assert_eq!(stopped.ptt_sources, 0, "stop_all must release Legacy");
        assert_eq!(
            stopped.ptt_latched,
            legacy | manual,
            "stop_all latches the held Legacy key; Manual's latch is untouched"
        );
        assert_eq!(
            unsafe { iax_station_set_ptt(st, true) },
            IAX_ERR_PTT_LATCHED,
            "after a stop-all, Legacy needs set_ptt(false) before keying again"
        );
        assert_eq!(unsafe { iax_station_set_ptt(st, false) }, IAX_OK);
        assert_eq!(
            state_of(st).ptt_latched,
            manual,
            "set_ptt(false) re-arms Legacy only"
        );
        assert_eq!(
            unsafe { iax_station_set_ptt(st, true) },
            IAX_OK,
            "re-armed Legacy keys"
        );
        assert_eq!(unsafe { iax_station_set_ptt(st, false) }, IAX_OK);
        assert_eq!(state_of(st).ptt_sources, 0);

        station.inner.m17_disconnect();
        unsafe { iax_station_free(st) };
    }
}

// ---------------------------------------------------------------------------
// Link surface (iax-1075): node-to-node links + roster + lifecycle events.
// Same conventions as the rest of the ABI: catch_unwind at the boundary,
// NULL-checked handles, negative IAX_ERR_* codes, JSON for structured reads.
// ---------------------------------------------------------------------------

/// Link mode over the C ABI. Mirrors `astar_iax::LinkMode`.
#[repr(C)]
#[derive(Clone, Copy)]
pub enum IaxLinkMode {
    /// Mic routed + RX mixed: transmit to and hear the peer.
    Transceive = 0,
    /// Hear the peer (and relay onward in conference mode); never transmit.
    Monitor = 1,
    /// Hear the peer on the local speaker only; never relayed, never sent to.
    LocalMonitor = 2,
}

fn link_mode(m: IaxLinkMode) -> LinkMode {
    match m {
        IaxLinkMode::Transceive => LinkMode::Transceive,
        IaxLinkMode::Monitor => LinkMode::Monitor,
        IaxLinkMode::LocalMonitor => LinkMode::LocalMonitor,
    }
}

/// What a drained link event was. `None` means "no event pending".
#[repr(C)]
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum IaxLinkEventKind {
    /// No event was pending.
    None = 0,
    /// The link's call reached Active.
    Connected = 1,
    /// The link's call ended / dropped.
    Disconnected = 2,
    /// The link's local PTT changed (see `keyed`).
    Keyed = 3,
}

/// One drained link lifecycle event. The node label is NOT embedded (variable
/// length): read it via [`iax_station_link_event_node`] immediately after a
/// successful drain, before the next [`iax_station_link_next_event`] call.
#[repr(C)]
pub struct IaxLinkEvent {
    /// What happened ([`IaxLinkEventKind::None`] = nothing pending).
    pub kind: IaxLinkEventKind,
    /// The link's opaque call id (matches the roster's `call`).
    pub call: u64,
    /// For [`IaxLinkEventKind::Keyed`]: the new keyed state.
    pub keyed: bool,
}

/// Connect a node link: resolve `node` via the `AllStar` registrar and dial it
/// in `mode`. `secret` is consumed at dial time and never stored. Returns
/// [`IAX_OK`] or a negative `IAX_ERR_*` ([`IAX_ERR_RESOLVE`] /
/// [`IAX_ERR_LINK`] / [`IAX_ERR_AUDIO`]).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_link_connect(
    st: *mut IaxStation,
    node: *const c_char,
    mode: IaxLinkMode,
    caller_id: *const c_char,
    secret: *const c_char,
    permanent: bool,
) -> c_int {
    unsafe {
        link_connect_impl(
            st,
            node,
            std::ptr::null(),
            mode,
            caller_id,
            secret,
            permanent,
        )
    }
}

/// [`iax_station_link_connect`] with an explicit `host:port` address instead
/// of registrar resolution (private nodes / test rigs).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_link_connect_at(
    st: *mut IaxStation,
    node: *const c_char,
    addr: *const c_char,
    mode: IaxLinkMode,
    caller_id: *const c_char,
    secret: *const c_char,
    permanent: bool,
) -> c_int {
    if addr.is_null() {
        return IAX_ERR_NULL;
    }
    unsafe { link_connect_impl(st, node, addr, mode, caller_id, secret, permanent) }
}

unsafe fn link_connect_impl(
    st: *mut IaxStation,
    node: *const c_char,
    addr: *const c_char,
    mode: IaxLinkMode,
    caller_id: *const c_char,
    secret: *const c_char,
    permanent: bool,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    let node = match unsafe { req_str(node) } {
        Ok(s) => s,
        Err(c) => return c,
    };
    let caller_id = match unsafe { req_str(caller_id) } {
        Ok(s) => s,
        Err(c) => return c,
    };
    let secret = match unsafe { req_str(secret) } {
        Ok(s) => s,
        Err(c) => return c,
    };
    let addr = if addr.is_null() {
        None
    } else {
        match unsafe { req_str(addr) } {
            Ok(s) => Some(s),
            Err(c) => return c,
        }
    };
    catch_unwind(AssertUnwindSafe(|| {
        let r = match addr {
            Some(a) => station.inner.link_connect_at(
                node,
                a,
                link_mode(mode),
                caller_id,
                secret,
                CallMode::Standard,
                permanent,
            ),
            None => station.inner.link_connect(
                node,
                link_mode(mode),
                caller_id,
                secret,
                CallMode::Standard,
                permanent,
            ),
        };
        match r {
            Ok(_) => IAX_OK,
            Err(e) => station.fail(&e),
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Tear a link down by node label. Returns [`IAX_OK`] or [`IAX_ERR_LINK`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_link_disconnect(
    st: *mut IaxStation,
    node: *const c_char,
) -> c_int {
    unsafe { link_node_op(st, node, Station::link_disconnect) }
}

/// Change a link's mode by node label (Transceive routes the default mic so
/// the link is immediately key-able). Returns [`IAX_OK`] or [`IAX_ERR_LINK`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_link_set_mode(
    st: *mut IaxStation,
    node: *const c_char,
    mode: IaxLinkMode,
) -> c_int {
    let mode = link_mode(mode);
    unsafe {
        link_node_op(st, node, move |station, node| {
            station.link_set_mode(node, mode)
        })
    }
}

/// Key / unkey a link by node label (refused for non-transmit modes).
/// Returns [`IAX_OK`] or [`IAX_ERR_LINK`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_link_key(
    st: *mut IaxStation,
    node: *const c_char,
    on: bool,
) -> c_int {
    unsafe { link_node_op(st, node, move |station, node| station.link_key(node, on)) }
}

/// Shared shape of the by-node link ops: NULL checks, UTF-8, `catch_unwind`.
unsafe fn link_node_op(
    st: *mut IaxStation,
    node: *const c_char,
    op: impl FnOnce(&Station, &str) -> Result<(), astar_station::StationError>,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    let node = match unsafe { req_str(node) } {
        Ok(s) => s,
        Err(c) => return c,
    };
    catch_unwind(AssertUnwindSafe(|| match op(&station.inner, node) {
        Ok(()) => IAX_OK,
        Err(e) => station.fail(&e),
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the live link roster as JSON (`{"links":[{"call":..,"node":"..",
/// "mode":"..","state":"..","keyed":..}]}`) into the caller buffer.
/// Same contract as [`iax_station_list_inputs`]: NUL-terminated + truncate-
/// safe; returns the byte length the full JSON needs (a `len == 0` call is a
/// sizing query), or a negative `IAX_ERR_*`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_link_roster_json(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let roster = station.inner.link_roster();
        match serde_json::to_string(&roster) {
            Ok(json) => unsafe { fill_buf(&json, buf, len) },
            Err(_) => IAX_ERR_IAX,
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Render a heard snapshot as the ABI's JSON array, newest first — the row
/// order the log already hands us, preserved.
///
/// Built through `serde_json` rather than `format!` for the same reason the
/// NXDN renderer is: a callsign is whatever the far end put on the wire, so a
/// quote or a backslash in one must not be able to break out of the string.
///
/// Split out of [`iax_station_heard_json`] so the exact JSON text — the three
/// key names and the newest-first order a Swift or Python decoder mirrors —
/// can be pinned by a unit test without a live link.
fn heard_json(rows: Vec<HeardEntry>) -> Result<String, serde_json::Error> {
    let rows: Vec<serde_json::Value> = rows
        .into_iter()
        .map(|e| {
            serde_json::json!({
                "callsign": e.callsign,
                "network": e.network,
                "age_ms": e.age_ms,
            })
        })
        .collect();
    serde_json::to_string(&rows)
}

/// Write who has keyed up on the live digital link as a JSON array, newest
/// first (`[{"callsign":"..","network":"m17","age_ms":1234}]`, `[]` when
/// nothing has been heard) into the caller buffer. Same contract as
/// [`iax_station_link_roster_json`]: NUL-terminated + truncate-safe; returns
/// the byte length the full JSON needs (a `len == 0` call is a sizing query),
/// or a negative `IAX_ERR_*`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_heard_json(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        match heard_json(station.inner.heard()) {
            Ok(json) => unsafe { fill_buf(&json, buf, len) },
            Err(_) => IAX_ERR_IAX,
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

#[cfg(test)]
mod heard_tests {
    //! The exact text `iax_station_heard_json` publishes. A Swift or Python
    //! decoder is written against these three key names and this row order,
    //! so they are pinned here in literal JSON rather than left to whatever
    //! the serializer happens to do.
    use super::*;

    #[test]
    fn heard_json_pins_the_key_names_and_keeps_the_rows_newest_first() {
        let rows = vec![
            HeardEntry {
                callsign: "W6VS".to_string(),
                network: "m17",
                age_ms: 1234,
            },
            HeardEntry {
                callsign: "KF5ILA".to_string(),
                network: "m17",
                age_ms: 9000,
            },
        ];
        assert_eq!(
            heard_json(rows).expect("a heard row always serializes"),
            r#"[{"age_ms":1234,"callsign":"W6VS","network":"m17"},{"age_ms":9000,"callsign":"KF5ILA","network":"m17"}]"#,
            "keys sort alphabetically (serde_json's default map) and the log's \
             newest-first row order survives"
        );
    }

    #[test]
    fn heard_json_of_nothing_heard_is_an_empty_array() {
        assert_eq!(heard_json(Vec::new()).expect("serializes"), "[]");
    }

    #[test]
    fn a_callsign_cannot_break_out_of_its_json_string() {
        // Whatever the far end put on the wire lands in `callsign`; the
        // serializer escapes it, `format!` would not have.
        let rows = vec![HeardEntry {
            callsign: r#"A"B\C"#.to_string(),
            network: "ysf",
            age_ms: 0,
        }];
        let json = heard_json(rows).expect("serializes");
        assert_eq!(
            json,
            r#"[{"age_ms":0,"callsign":"A\"B\\C","network":"ysf"}]"#
        );
        // And it still parses back to the callsign that went in.
        let back: serde_json::Value = serde_json::from_str(&json).expect("valid json");
        assert_eq!(back[0]["callsign"], r#"A"B\C"#);
    }
}

/// Drain the next pending link lifecycle event. Returns 1 and fills `out`
/// when an event was pending (read the node label via
/// [`iax_station_link_event_node`] before the next drain), 0 when none, or a
/// negative `IAX_ERR_*`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_link_next_event(
    st: *mut IaxStation,
    out: *mut IaxLinkEvent,
) -> c_int {
    if st.is_null() || out.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let Some(ev) = station.inner.next_link_event() else {
            unsafe {
                (*out).kind = IaxLinkEventKind::None;
                (*out).call = 0;
                (*out).keyed = false;
            }
            return 0;
        };
        let (kind, node, call, keyed) = match ev {
            astar_station::LinkEvent::Connected { node, call } => {
                (IaxLinkEventKind::Connected, node, call, false)
            }
            astar_station::LinkEvent::Disconnected { node, call, .. } => {
                (IaxLinkEventKind::Disconnected, node, call, false)
            }
            astar_station::LinkEvent::Keyed { node, call, keyed } => {
                (IaxLinkEventKind::Keyed, node, call, keyed)
            }
        };
        *station.last_link_node.lock().expect("link node mutex") = node;
        unsafe {
            (*out).kind = kind;
            (*out).call = call;
            (*out).keyed = keyed;
        }
        1
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Node label of the most recently drained link event (NUL-terminated into
/// the caller buffer; same contract as [`iax_station_incoming_from`]).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_link_event_node(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let node = station.last_link_node.lock().expect("link node mutex");
        unsafe { fill_buf(&node, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Detail text of the most recent failed call on this station (NUL-terminated
/// into the caller buffer; same query-then-fill contract as
/// [`iax_station_list_inputs`] — pass `len == 0` to learn the required size).
///
/// `IAX_ERR_*` codes are coarse on purpose: [`IAX_ERR_AUDIO`] alone covers a
/// device that vanished, a config the device will not accept, and a cpal
/// stream that failed to build. The code says which family failed; this says
/// what happened — "device not found: KT USB Audio", "stream build failed:
/// The requested device is no longer available", and so on.
///
/// Empty when no call has failed yet. It is not cleared on success, so read
/// it immediately after a negative return rather than treating it as current
/// state.
///
/// Secret-free: it is `StationError`'s own `Display`, which renders portal
/// and resolve failures as generic text with no underlying source precisely
/// so a credential embedded in one can never reach a caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_last_error(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let text = station.last_error.lock().expect("last error mutex");
        unsafe { fill_buf(&text, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

// ---------------------------------------------------------------------------
// WireGuard link transport (iax-912e)
// ---------------------------------------------------------------------------

/// The fixed private-key *reference* this ABI hands to the engine. The caller's
/// key string is wrapped Rust-side in a one-shot resolver answering only for
/// this reference (the house secret rule); engine diagnostics name the
/// reference, never the material.
const WG_FFI_KEY_REF: &str = "wireguard-private-key";

/// `WireGuard` link-transport configuration passed to
/// [`iax_station_set_wireguard`]. All fields are **borrowed** `const char*`
/// (the library copies what it needs; the caller keeps ownership and may free
/// them right after the call returns).
///
/// `endpoint`, `peer_public_key`, `tunnel_ip`, and `private_key` are required
/// (NULL → [`IAX_ERR_NULL`]). `allowed_ips` and `also_bind_udp` are optional
/// (NULL = none); `keepalive_secs` `0` selects the library default (25 s).
///
/// The `private_key` is an **in-param** consumed into the engine at tunnel
/// build time via a one-shot resolver; it is never stored in any
/// config/snapshot/event/log type, never echoed back, and never appears in an
/// error string.
#[repr(C)]
pub struct IaxWireguardConfig {
    /// Peer (`WireGuard` server) endpoint `"host:port"` — an IP literal or a
    /// DNS name. Required.
    pub endpoint: *const c_char,
    /// The peer's public key, base64 (32 bytes encoded). Required.
    pub peer_public_key: *const c_char,
    /// This station's tunnel address in IPv4 CIDR form (e.g. `"10.99.0.2/32"`).
    /// Required; the tunnel-inner network is IPv4-only.
    pub tunnel_ip: *const c_char,
    /// Comma-separated allowed-IPs CIDRs for the peer (advisory in the
    /// userspace stack), or NULL for none. Whitespace around entries is
    /// tolerated.
    pub allowed_ips: *const c_char,
    /// Persistent keepalive interval in seconds, or `0` for the default (25).
    pub keepalive_secs: u16,
    /// This station's `WireGuard` private key, base64 (32 bytes encoded).
    /// Required. Consumed; never stored, echoed, or logged.
    pub private_key: *const c_char,
    /// Optional plain (non-tunnel) OS UDP listener address `"host:port"` the
    /// engine binds ALONGSIDE the tunnel listener for direct/LAN peers, or
    /// NULL for none.
    pub also_bind_udp: *const c_char,
}

/// Map a `WireGuard` config-validation error to the established codes: an
/// unresolvable endpoint is [`IAX_ERR_RESOLVE`] (the address-resolution code
/// [`iax_station_set_node_config`] also uses); a bad key/CIDR is
/// [`IAX_ERR_LINK`] (invalid link-transport config). The messages are dropped
/// at this boundary — only the code crosses.
fn wg_err_code(e: &WgConfigError) -> c_int {
    match e {
        WgConfigError::Endpoint(_) => IAX_ERR_RESOLVE,
        WgConfigError::Key(_) | WgConfigError::Address(_) | WgConfigError::AllowedIp(_) => {
            IAX_ERR_LINK
        }
    }
}

/// Route the whole engine — outgoing dials, the inbound listener, and outbound
/// registration — through one shared userspace `WireGuard` tunnel (iax-912e).
/// Call BEFORE connect/enable-inbound: the transport is immutable while a
/// session is up (switching = disconnect/reconnect, then set again). Never
/// calling this is byte-identical to plain OS UDP.
///
/// A NULL `cfg` clears the transport back to plain OS UDP (the inverse
/// operation, same immutability rule). `cfg` and its strings are borrowed for
/// the duration of the call; the `private_key` is consumed via a one-shot
/// resolver and never stored (see [`IaxWireguardConfig`]).
///
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL `st`, or a required field NULL),
/// [`IAX_ERR_UTF8`], [`IAX_ERR_RESOLVE`] (unresolvable `endpoint` /
/// unparseable `also_bind_udp`), [`IAX_ERR_LINK`] (bad key/CIDR),
/// [`IAX_ERR_ALREADY_CONNECTED`] (a call is pooled), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_wireguard(
    st: *mut IaxStation,
    cfg: *const IaxWireguardConfig,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        if cfg.is_null() {
            return result_code(station, station.inner.clear_wireguard());
        }
        let cfg = unsafe { &*cfg };
        let endpoint = match unsafe { req_str(cfg.endpoint) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let peer_public_key = match unsafe { req_str(cfg.peer_public_key) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let tunnel_ip = match unsafe { req_str(cfg.tunnel_ip) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let private_key = match unsafe { req_str(cfg.private_key) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let allowed_ips: Vec<String> = if cfg.allowed_ips.is_null() {
            Vec::new()
        } else {
            match unsafe { req_str(cfg.allowed_ips) } {
                Ok(s) => s
                    .split(',')
                    .map(str::trim)
                    .filter(|e| !e.is_empty())
                    .map(str::to_string)
                    .collect(),
                Err(c) => return c,
            }
        };
        let also_bind_udp = if cfg.also_bind_udp.is_null() {
            None
        } else {
            match unsafe { req_str(cfg.also_bind_udp) } {
                Ok(s) => match s.parse() {
                    Ok(a) => Some(a),
                    Err(_) => return IAX_ERR_RESOLVE,
                },
                Err(c) => return c,
            }
        };
        let keepalive = if cfg.keepalive_secs == 0 {
            25
        } else {
            cfg.keepalive_secs
        };
        let wg = match WgLinkConfig::new(
            WG_FFI_KEY_REF,
            tunnel_ip,
            peer_public_key,
            endpoint,
            &allowed_ips,
            keepalive,
        ) {
            Ok(c) => c.with_also_bind_udp(also_bind_udp),
            Err(e) => return wg_err_code(&e),
        };
        result_code(station, station.inner.set_wireguard(wg, private_key))
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

// ---------------------------------------------------------------------------
// M17 (iax-f2b8 Task 5)
// ---------------------------------------------------------------------------

/// Connect to an M17 reflector (iax-f2b8 Task 4/5): resolves `host`/`port`
/// and opens a full-transceive session on `module`, mutually exclusive with
/// an active IAX2 call. See [`astar_station::Station::m17_connect`] for
/// the full contract (module case-folding, codec-dir search, exclusivity).
///
/// `host` and `callsign` are required (NULL/non-UTF-8 → [`IAX_ERR_NULL`] /
/// [`IAX_ERR_UTF8`]). `module` must be a single ASCII byte; a non-ASCII byte
/// is rejected here with [`IAX_ERR_M17`] before it ever reaches the station
/// — the remaining `A`-`Z` validation (and an empty `callsign`) is caught by
/// the station and also maps to [`IAX_ERR_M17`]. Returns [`IAX_OK`],
/// [`IAX_ERR_ALREADY_CONNECTED`] (an IAX2 call is live), [`IAX_ERR_M17`], or
/// [`IAX_ERR_PANIC`].
///
/// NOTE: this performs blocking work (device resolve, socket bind, session
/// spawn); call it off any UI thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_connect_m17(
    st: *mut IaxStation,
    host: *const c_char,
    port: u16,
    module: c_char,
    callsign: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let host = match unsafe { req_str(host) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let callsign = match unsafe { req_str(callsign) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        // c_char may be signed; reinterpret the raw byte (no sign loss) — a
        // non-ASCII byte is never a valid module letter. The remaining A-Z
        // check is the station's job (`Station::m17_connect`).
        let byte = module.to_ne_bytes()[0];
        if !byte.is_ascii() {
            return IAX_ERR_M17;
        }
        result_code(
            station,
            station
                .inner
                .m17_connect(host, port, char::from(byte), callsign),
        )
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Disconnect the live M17 session, if any (iax-f2b8 Task 4/5). Idempotent —
/// a no-op while idle. Returns [`IAX_OK`], [`IAX_ERR_NULL`], or
/// [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_m17_disconnect(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.m17_disconnect();
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the live M17 session's state as JSON into the caller buffer `buf` of
/// `len` bytes (NUL-terminated, truncate-safe; same contract as
/// [`iax_station_dstar_state`] — returns the byte length the full JSON needs,
/// excluding the NUL, so a `len == 0` call is a sizing query).
///
/// ```json
/// {"link":"linked","receiving":true,"ptt":false,"talker":"N0CALL"}
/// ```
///
/// `link` is one of `idle`/`linking`/`linked`/`failed` — the same vocabulary
/// D-Star and YSF use, minus the `unlinking` M17 has no state for.
///
/// `talker` is the source callsign from the LSF of the most recently heard
/// stream, `null` until one arrives, and it PERSISTS past end-of-stream — it
/// is "most recently heard", not "transmitting right now". `receiving` is the
/// field that says whether a transmission is in progress.
///
/// Every field is credential-free: one callsign and two flags. The
/// network-agnostic state (the level meters, the call status) is in
/// [`IaxSnapshot`] — poll that on a metering tick and call this only for the
/// talker.
///
/// Writes `{}` when no session is active or the `m17` feature isn't compiled
/// in. Returns [`IAX_ERR_NULL`] if `st` is NULL, or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_m17_state(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let json = m17_state_json(station);
        unsafe { fill_buf(&json, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Render the live M17 session's state as JSON, or `"{}"` when there is none.
/// Split out of [`iax_station_m17_state`] so it is reachable from tests
/// without an FFI buffer dance.
fn m17_state_json(station: &IaxStation) -> String {
    #[cfg(feature = "m17")]
    {
        let Some(s) = station.inner.m17_state() else {
            return "{}".to_string();
        };
        // Built through serde_json rather than `format!`: `talker` is
        // attacker-supplied — it is whatever callsign whoever keyed up put in
        // their LSF — so a quote or backslash in it must not be able to break
        // out of the string.
        serde_json::json!({
            "link": s.link.as_str(),
            "receiving": s.receiving,
            "ptt": s.ptt,
            "talker": s.talker,
        })
        .to_string()
    }
    #[cfg(not(feature = "m17"))]
    {
        let _ = station;
        "{}".to_string()
    }
}

// ---------------------------------------------------------------------------
// Recording
// ---------------------------------------------------------------------------

/// Start recording the live call or digital session to `dir` (created if
/// missing). `layout` is 0 stereo (receive left, transmit right), 1 two-mono
/// (a receive file and a transmit file), or 2 mixed (one mono file). `frames`
/// also writes codec-frame captures under `dir/captured/`. `label` is the
/// `<network> <node or reflector>` part of the file name (e.g.
/// `"AllStar 2000"`), and `utc_offset_secs` the operator's offset from UTC
/// for the date and time in it.
///
/// Returns [`IAX_OK`]; [`IAX_ERR_NULL`] (NULL `st`, `dir` or `label`);
/// [`IAX_ERR_UTF8`] (`dir` or `label` not UTF-8); [`IAX_ERR_UNSUPPORTED`]
/// (any other `layout`); [`IAX_ERR_NOT_CONNECTED`] (nothing live to record);
/// [`IAX_ERR_RECORD`] (already recording, the folder cannot be used, or the
/// disk is short of space — [`iax_station_last_error`] says which); or
/// [`IAX_ERR_PANIC`].
///
/// NOTE: this creates the folder and the first files; call it off any UI
/// thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_record_start(
    st: *mut IaxStation,
    dir: *const c_char,
    layout: c_int,
    frames: bool,
    label: *const c_char,
    utc_offset_secs: c_int,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let dir = match unsafe { req_str(dir) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let label = match unsafe { req_str(label) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let Some(layout) = Layout::from_ffi(layout) else {
            return IAX_ERR_UNSUPPORTED;
        };
        result_code(
            station,
            station.inner.record_start(RecordRequest {
                dir: std::path::PathBuf::from(dir),
                layout,
                frames,
                label: label.to_owned(),
                utc_offset_secs,
            }),
        )
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Stop the recording, if one runs, and finish its files. Idempotent — a
/// no-op while idle. The final state stays readable through
/// [`iax_station_record_state_json`]. Returns [`IAX_OK`], [`IAX_ERR_NULL`],
/// or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_record_stop(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let _ = station.inner.record_stop();
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the recording state as JSON into the caller buffer `buf` of `len`
/// bytes (NUL-terminated, truncate-safe; returns the byte length the full
/// JSON needs, excluding the NUL, so a `len == 0` call is a sizing query).
///
/// ```json
/// {"recording":true,"elapsed_ms":42000,"files":["/x/2026-10-26 19-00-04 AllStar 2000.flac"],
///  "dropped_frames":0,"error":null,"layout":"stereo"}
/// ```
///
/// `layout` is `stereo`, `two-mono` or `mixed`. `error` says why a recording
/// stopped by itself (low disk, folder gone), else `null`. After a stop the
/// last recording's final state is reported; before any recording, the idle
/// state. Always valid JSON. Returns [`IAX_ERR_NULL`] if `st` is NULL, or
/// [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_record_state_json(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let json = serde_json::to_string(&station.inner.record_state())
            .unwrap_or_else(|_| "{}".to_owned());
        unsafe { fill_buf(&json, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Turn the packet log on or off, or point it somewhere else. `enabled`
/// non-zero starts (or restarts) it in `dir` with at most `max_bytes` of logs
/// kept there; a `max_bytes` below the floor ([`MIN_PACKET_LOG_BYTES`], 100 MB)
/// is raised to it. `utc_offset_secs` is the operator's offset from UTC, for
/// the dates in file names. `enabled` zero stops it and finishes the open
/// files; `dir` may then be NULL.
///
/// Returns [`IAX_OK`]; [`IAX_ERR_NULL`] (NULL `st`, or NULL `dir` while
/// enabling); [`IAX_ERR_UTF8`] (`dir` not UTF-8); [`IAX_ERR_RECORD`] (the
/// folder cannot be used or the disk is short of space, so logging is left
/// off; [`iax_station_last_error`] says which); or [`IAX_ERR_PANIC`].
///
/// NOTE: this joins the writer thread and waits for any other change in
/// progress, so call it off any UI thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_packet_log_configure(
    st: *mut IaxStation,
    enabled: c_int,
    dir: *const c_char,
    max_bytes: u64,
    utc_offset_secs: c_int,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let cfg = if enabled == 0 {
            None
        } else {
            let dir = match unsafe { req_str(dir) } {
                Ok(s) => s,
                Err(c) => return c,
            };
            Some(PacketLogConfig {
                dir: std::path::PathBuf::from(dir),
                max_bytes: max_bytes.max(MIN_PACKET_LOG_BYTES),
                utc_offset_secs,
                version: env!("CARGO_PKG_VERSION").to_owned(),
            })
        };
        result_code(station, station.inner.packet_log_configure(cfg))
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Tell the packet log the call it was capturing has ended, so each open
/// file ends with `hangup` and the log stops. Does nothing when no log runs.
///
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL `st`), or [`IAX_ERR_PANIC`].
///
/// NOTE: this joins the writer thread and waits for any other change in
/// progress, so call it off any UI thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_packet_log_call_ended(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.packet_log_call_ended();
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the packet log's state as JSON into the caller buffer `buf` of `len`
/// bytes (NUL-terminated, truncate-safe; returns the byte length the full
/// JSON needs, excluding the NUL, so a `len == 0` call is a sizing query).
///
/// ```json
/// {"capturing":true,"open_calls":1,"used_bytes":123,"dropped":0,"error":null}
/// ```
///
/// `error` says why the log is off when it could not start or stopped by
/// itself, else `null`. It never carries a packet's contents. Never waits on
/// a change in progress. Returns [`IAX_ERR_NULL`] if `st` is NULL, or
/// [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_packet_log_state_json(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let json = serde_json::to_string(&station.inner.packet_log_state())
            .unwrap_or_else(|_| "{}".to_owned());
        unsafe { fill_buf(&json, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Turn SSTV decoding of heard audio on or off. `enabled` non-zero decodes
/// pictures into PNG files in `dir` (created if missing), each with a line
/// in `dir/pictures.jsonl`; `utc_offset_secs` is the operator's offset from
/// UTC, for the time in file names. `enabled` zero stops decoding, and `dir`
/// may then be NULL. Receive only: nothing here ever transmits.
///
/// Returns [`IAX_OK`]; [`IAX_ERR_NULL`] (NULL `st`, or NULL `dir` while
/// enabling); [`IAX_ERR_UTF8`] (`dir` not UTF-8); [`IAX_ERR_RECORD`] (the
/// folder cannot be made or the decoder cannot start, so decoding is off;
/// [`iax_station_last_error`] says which); [`IAX_ERR_UNSUPPORTED`] (enabling
/// in a build without the `sstv` feature, where turning it off is
/// [`IAX_OK`]); or [`IAX_ERR_PANIC`].
///
/// NOTE: this makes the folder and may take a lock held by another change,
/// so call it off any UI thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_sstv_configure(
    st: *mut IaxStation,
    enabled: c_int,
    dir: *const c_char,
    utc_offset_secs: i32,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        #[cfg(feature = "sstv")]
        {
            let cfg = if enabled == 0 {
                None
            } else {
                let dir = match unsafe { req_str(dir) } {
                    Ok(s) => s,
                    Err(c) => return c,
                };
                Some(astar_station::SstvConfig {
                    dir: std::path::PathBuf::from(dir),
                    utc_offset_secs,
                })
            };
            result_code(station, station.inner.sstv_configure(cfg))
        }
        #[cfg(not(feature = "sstv"))]
        {
            // Off is what a build without SSTV already is. On checks its
            // folder as a real build would before saying it can't.
            let _ = (station, utc_offset_secs);
            if enabled == 0 {
                return IAX_OK;
            }
            match unsafe { req_str(dir) } {
                Ok(_) => IAX_ERR_UNSUPPORTED,
                Err(c) => c,
            }
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Say what the station is connected to, so a picture that starts is filed
/// under it: `network` (`"AllStar"`, `"M17"`, ...), `target` (the node or
/// reflector) and `talker` (the callsign heard, or NULL when unknown).
/// Cheap; call it whenever the link or the talker changes.
///
/// Returns [`IAX_OK`]; [`IAX_ERR_NULL`] (NULL `st`, `network` or `target`);
/// [`IAX_ERR_UTF8`] (any string not UTF-8); or [`IAX_ERR_PANIC`]. Without
/// the `sstv` feature it does nothing and returns [`IAX_OK`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_sstv_set_context(
    st: *mut IaxStation,
    network: *const c_char,
    target: *const c_char,
    talker: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let network = match unsafe { req_str(network) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let target = match unsafe { req_str(target) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let talker = if talker.is_null() {
            None
        } else {
            match unsafe { req_str(talker) } {
                Ok(s) => Some(s.to_owned()),
                Err(c) => return c,
            }
        };
        #[cfg(feature = "sstv")]
        {
            station.inner.sstv_set_context(astar_station::SstvContext {
                network: network.to_owned(),
                target: target.to_owned(),
                talker,
            });
        }
        #[cfg(not(feature = "sstv"))]
        {
            let _ = (station, network, target, talker);
        }
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the SSTV decoder's state as JSON into the caller buffer `buf` of
/// `len` bytes (NUL-terminated, truncate-safe; returns the byte length the
/// full JSON needs, excluding the NUL, so a `len == 0` call is a sizing
/// query).
///
/// ```json
/// {"enabled":true,"receiving":false,"seq":1,"mode":null,"width":0,"height":0,
///  "lines":0,"expected_secs":null,"elapsed_secs":null,"started_ms":null,
///  "talker":null,"last":null,"recent":[],"dropped":0,"error":null}
/// ```
///
/// `last` and each entry of `recent` carry `seq`, `file`, `mode`, `network`,
/// `target`, `talker`, `time_ms`, `partial` and `lost`. Paths and callsigns
/// only; never a secret. Without the `sstv` feature it is the idle document
/// with `enabled` false. Never waits on a change in progress. Returns
/// [`IAX_ERR_NULL`] if `st` is NULL, or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_sstv_state_json(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let json = sstv_state_json(station);
        unsafe { fill_buf(&json, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// The SSTV state document, or the idle one without the feature.
fn sstv_state_json(station: &IaxStation) -> String {
    #[cfg(feature = "sstv")]
    {
        serde_json::to_string(&station.inner.sstv_state()).unwrap_or_else(|_| "{}".to_owned())
    }
    #[cfg(not(feature = "sstv"))]
    {
        let _ = station;
        SSTV_IDLE_JSON.to_owned()
    }
}

/// The state document of a build without SSTV: the idle state, decoding
/// off. A test holds it to the real idle state's keys and values.
#[cfg(any(test, not(feature = "sstv")))]
const SSTV_IDLE_JSON: &str = concat!(
    r#"{"enabled":false,"receiving":false,"seq":0,"mode":null,"width":0,"height":0,"#,
    r#""lines":0,"expected_secs":null,"elapsed_secs":null,"started_ms":null,"#,
    r#""talker":null,"last":null,"recent":[],"dropped":0,"error":null}"#
);

/// Describes the picture [`iax_station_sstv_frame`] returned.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct IaxSstvFrameInfo {
    /// The picture's number (`seq` in the state JSON).
    pub seq: u64,
    pub width: u32,
    pub height: u32,
    /// Rows heard: `height` for a whole picture, fewer for a partial one,
    /// whose missing rows are black.
    pub lines: u32,
}

/// Copy the pixels of the last finished SSTV picture into `buf` as RGBA
/// (`width * height * 4` bytes, alpha 255, rows top to bottom) and describe
/// it in `info` (may be NULL).
///
/// Returns the byte count the picture needs, so a `len == 0` call (with
/// `buf` NULL) is a sizing query; `buf` is written only when `len` is
/// enough. Returns `0` when there is no picture (decoding off, or none
/// finished yet), with `info` zeroed. A new picture can finish between the
/// sizing call and the fill: if the returned count exceeds `len`, size
/// again. Returns [`IAX_ERR_NULL`] if `st` is NULL, or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_sstv_frame(
    st: *mut IaxStation,
    buf: *mut u8,
    len: usize,
    info: *mut IaxSstvFrameInfo,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        #[cfg(feature = "sstv")]
        let frame = station.inner.sstv_frame();
        #[cfg(not(feature = "sstv"))]
        let frame: Option<()> = {
            let _ = station;
            None
        };
        #[cfg(feature = "sstv")]
        {
            let Some(f) = frame else {
                if !info.is_null() {
                    unsafe { *info = IaxSstvFrameInfo::default() };
                }
                return 0;
            };
            if !info.is_null() {
                unsafe {
                    *info = IaxSstvFrameInfo {
                        seq: f.seq,
                        width: f.width,
                        height: f.height,
                        lines: f.lines,
                    };
                }
            }
            if !buf.is_null() && len >= f.rgba.len() {
                unsafe { std::ptr::copy_nonoverlapping(f.rgba.as_ptr(), buf, f.rgba.len()) };
            }
            c_int::try_from(f.rgba.len()).unwrap_or(c_int::MAX)
        }
        #[cfg(not(feature = "sstv"))]
        {
            let _ = (frame, buf, len);
            if !info.is_null() {
                unsafe { *info = IaxSstvFrameInfo::default() };
            }
            0
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

// ---------------------------------------------------------------------------
// Sending a picture (SSTV transmit)
// ---------------------------------------------------------------------------
//
// Every function here exists in every build, so the header is the same with
// and without this library's `sstv-tx` feature. Without it each one returns
// [`IAX_ERR_UNSUPPORTED`] and writes nothing (a NULL `st` is still
// [`IAX_ERR_NULL`]), and `iax_station_picture_compiled` is 0. Sending is a
// transmit action, so a build without it says so rather than doing nothing.
//
// The flow: `iax_station_picture_prepare` fits an image to a mode, hands the
// caller the result to preview, and keeps it as the station's pending
// picture; `iax_station_picture_send` sends exactly that picture, through
// the engine's own checks; `iax_station_picture_discard` drops it unsent.
// Nothing here turns "allowed" on by itself, and nothing here changes the
// transmit time-out.

/// 1 when this library was built with picture sending (`sstv-tx`), 0 when
/// every other `iax_station_picture_*` function only refuses.
#[unsafe(no_mangle)]
pub extern "C" fn iax_station_picture_compiled() -> c_int {
    c_int::from(cfg!(feature = "sstv-tx"))
}

/// Allow (`true`) or stop allowing this station to send pictures. Off on
/// every new station, kept in memory only, and turned on by nothing but this
/// call. Turning it off while a picture is going out stops the picture.
///
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`], [`IAX_ERR_UNSUPPORTED`] (no
/// `sstv-tx`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_picture_set_allowed(
    st: *mut IaxStation,
    allowed: bool,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        #[cfg(feature = "sstv-tx")]
        {
            station.inner.set_picture_sending_allowed(allowed);
            IAX_OK
        }
        #[cfg(not(feature = "sstv-tx"))]
        {
            let _ = (station, allowed);
            IAX_ERR_UNSUPPORTED
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write whether this station may send pictures into `*out`.
///
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL `st` or `out`),
/// [`IAX_ERR_UNSUPPORTED`] (no `sstv-tx`; `*out` is not written), or
/// [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_picture_allowed(st: *mut IaxStation, out: *mut bool) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        #[cfg(feature = "sstv-tx")]
        {
            if out.is_null() {
                return IAX_ERR_NULL;
            }
            unsafe { *out = station.inner.picture_sending_allowed() };
            IAX_OK
        }
        #[cfg(not(feature = "sstv-tx"))]
        {
            let _ = (station, out);
            IAX_ERR_UNSUPPORTED
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the modes a picture can be sent in, as JSON, into the caller buffer
/// `buf` of `len` bytes (NUL-terminated, truncate-safe; returns the byte
/// length the full JSON needs, excluding the NUL, so a `len == 0` call is a
/// sizing query), as [`iax_station_sstv_state_json`] does:
///
/// ```json
/// {"default":2,"lead_secs":4.0,"modes":[{"height":240,"index":0,"name":"Robot 36",
///  "seconds":42.0,"width":320}, ...]}
/// ```
///
/// `modes` is in menu order; `index` is what [`iax_station_picture_prepare`]
/// takes, and `seconds` is the whole time the mode keeps the transmitter
/// keyed, the silent lead-in and the tail included. `lead_secs` is that
/// silent lead-in, which every picture starts with before its first tone,
/// so a client can show "Starting…" for that long without hard-coding it.
/// `default` is the index to preselect. Returns
/// [`IAX_ERR_NULL`], [`IAX_ERR_UNSUPPORTED`] (no `sstv-tx`; `buf` is not
/// written), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_picture_modes_json(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let _ = station;
        #[cfg(feature = "sstv-tx")]
        {
            let json = picture::modes_json();
            unsafe { fill_buf(&json, buf, len) }
        }
        #[cfg(not(feature = "sstv-tx"))]
        {
            let _ = (buf, len);
            IAX_ERR_UNSUPPORTED
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Fit an image to mode `mode_index` (from [`iax_station_picture_modes_json`])
/// and keep the result as this station's pending picture.
///
/// `rgba` is `width * height` pixels, 4 bytes each (red, green, blue, alpha;
/// rows top to bottom), and `rgba_len` must be exactly `width * height * 4`.
/// `fit` 0 fills the mode's frame, cropping what overhangs; 1 fits the whole
/// image inside it, with black bars. On success the fitted picture is written
/// to `rgb_out` as `*w * *h * 3` bytes of RGB, for the caller to preview, and
/// [`iax_station_picture_send`] will send exactly those pixels.
///
/// Every call first drops the pending picture, any refusal and an ended
/// picture's state, so a failed prepare leaves nothing pending.
///
/// Calls may overlap, from any threads. After any prepare returns, either
/// nothing is pending, or the pending picture is exactly the one whose bytes
/// the last successful caller received in `rgb_out`. A prepare that starts
/// while an earlier one is still fitting overtakes it: the earlier one
/// returns [`IAX_ERR_SUPERSEDED`], keeps nothing and writes nothing, even if
/// the newer one then fails (in which case nothing is pending). An
/// [`iax_station_picture_discard`] overtakes a prepare in the same way. So a
/// preview can never show a picture other than the one
/// [`iax_station_picture_send`] would send.
///
/// Returns [`IAX_OK`]; [`IAX_ERR_NULL`] (NULL `st`, `rgba`, `rgb_out`, `w` or
/// `h`); [`IAX_ERR_INVALID`] (an unknown `mode_index` or `fit`, `rgb_cap`
/// smaller than the mode's `width * height * 3`, `rgba_len` not `width *
/// height * 4`, an empty image, or one over 64 megapixels;
/// `iax_station_last_error` says which); [`IAX_ERR_SUPERSEDED`] (a newer
/// prepare or a discard overtook this one); [`IAX_ERR_UNSUPPORTED`] (no `sstv-tx`); or
/// [`IAX_ERR_PANIC`]. `rgb_out`, `*w` and `*h` are written only on
/// [`IAX_OK`].
///
/// NOTE: resampling a large photo takes some milliseconds; call it off any
/// UI thread.
#[allow(clippy::too_many_arguments)]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_picture_prepare(
    st: *mut IaxStation,
    rgba: *const u8,
    rgba_len: usize,
    width: u32,
    height: u32,
    mode_index: u32,
    fit: u32,
    rgb_out: *mut u8,
    rgb_cap: usize,
    w: *mut u32,
    h: *mut u32,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        #[cfg(feature = "sstv-tx")]
        {
            unsafe {
                picture::prepare(
                    station,
                    picture::PrepareArgs {
                        rgba,
                        rgba_len,
                        width,
                        height,
                        mode_index,
                        fit,
                        rgb_out,
                        rgb_cap,
                        w,
                        h,
                    },
                )
            }
        }
        #[cfg(not(feature = "sstv-tx"))]
        {
            let _ = (
                station, rgba, rgba_len, width, height, mode_index, fit, rgb_out, rgb_cap, w, h,
            );
            IAX_ERR_UNSUPPORTED
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Send the pending picture ([`iax_station_picture_prepare`]) on the current
/// call. Nothing is pending after this, whatever it returns, so a second
/// send needs a second prepare.
///
/// The engine checks, in order, that sending is allowed
/// ([`iax_station_picture_set_allowed`]), that there is a call on a network
/// that can carry a picture, that the picture fits in the transmit time-out
/// (which is never changed for it), and that nothing is already on the air.
/// A refusal keys nothing and is reported by
/// [`iax_station_picture_state_json`]'s `refused`. Once it is going out, a
/// key press, the transmit time-out, the call ending or
/// [`iax_station_picture_cancel`] stops it.
///
/// Returns [`IAX_OK`] (the picture is going out); [`IAX_ERR_INVALID`] (no
/// picture is pending); [`IAX_ERR_PICTURE`] (the engine refused it); or
/// [`IAX_ERR_NULL`], [`IAX_ERR_UNSUPPORTED`] (no `sstv-tx`),
/// [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_picture_send(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        #[cfg(feature = "sstv-tx")]
        {
            picture::send(station)
        }
        #[cfg(not(feature = "sstv-tx"))]
        {
            let _ = station;
            IAX_ERR_UNSUPPORTED
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Stop the picture going out and unkey. Does nothing (and returns
/// [`IAX_OK`]) when no picture is on the air. The state then reads `ended`,
/// `cancelled`.
///
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`], [`IAX_ERR_UNSUPPORTED`] (no
/// `sstv-tx`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_picture_cancel(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        #[cfg(feature = "sstv-tx")]
        {
            picture::cancel(station);
            IAX_OK
        }
        #[cfg(not(feature = "sstv-tx"))]
        {
            let _ = station;
            IAX_ERR_UNSUPPORTED
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Drop the pending picture ([`iax_station_picture_prepare`]) without sending
/// it, for when the person closes the sheet. A prepare still fitting when
/// this is called keeps nothing either: it returns [`IAX_ERR_SUPERSEDED`].
/// It does not touch a picture that is going out (stop that with
/// [`iax_station_picture_cancel`]), nor how the last one ended or was
/// refused. Does nothing, and returns [`IAX_OK`], when nothing is pending.
///
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`], [`IAX_ERR_UNSUPPORTED`] (no
/// `sstv-tx`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_picture_discard(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        #[cfg(feature = "sstv-tx")]
        {
            picture::discard(station);
            IAX_OK
        }
        #[cfg(not(feature = "sstv-tx"))]
        {
            let _ = station;
            IAX_ERR_UNSUPPORTED
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the picture sender's state as JSON into the caller buffer `buf` of
/// `len` bytes, with the same buffer convention as
/// [`iax_station_sstv_state_json`]. One of:
///
/// ```json
/// {"state":"idle","pending":false,"allowed":false}
/// {"state":"sending","mode":"Scottie 2","sent_secs":32.1,"total_secs":77.1,"pending":false,"allowed":true}
/// {"state":"ended","mode":"Scottie 2","end":"sent","pending":true,"allowed":true}
/// ```
///
/// `pending` is whether a prepared picture is waiting to be sent.
///
/// `end` is `"sent"`, `"cancelled"`, `"timed_out"` or `"call_ended"`.
/// `"timed_out"` covers both the station's transmit time-out and an
/// `EchoLink` link's own transmit cap. `ended` is reported only until the
/// next prepare or send, so a client that wants to keep showing how the
/// last picture ended must remember it itself.
///
/// After a refused send the document also carries `"refused"`:
/// `"not_allowed"`, `"no_call"`, `"wrong_network"` (with `"network"`, as a
/// person would name it), `"too_long"` (with `"picture_secs"` and
/// `"timeout_secs"`), `"on_air"` or `"engine"`, until the next prepare or
/// send. A refusal and a picture still going out coexist: a send refused
/// while a picture runs reads `"state":"sending"` together with
/// `"refused":"on_air"`. The text of an `"engine"` refusal is in
/// [`iax_station_last_error`]. Never waits on a picture starting. Returns [`IAX_ERR_NULL`], [`IAX_ERR_UNSUPPORTED`] (no `sstv-tx`;
/// `buf` is not written), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_picture_state_json(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        #[cfg(feature = "sstv-tx")]
        {
            let json = picture::state_json(station);
            unsafe { fill_buf(&json, buf, len) }
        }
        #[cfg(not(feature = "sstv-tx"))]
        {
            let _ = (station, buf, len);
            IAX_ERR_UNSUPPORTED
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Test-only: wrap `station` in a C handle, as [`iax_station_new`] would, so
/// a test can build a hardware-free station on a loopback call and drive it
/// through the C functions. A Rust function, not part of the C ABI; free the
/// handle with [`iax_station_free`].
#[cfg(feature = "test-hooks")]
#[doc(hidden)]
#[must_use]
pub fn iax_station_from_station_for_test(station: Station) -> *mut IaxStation {
    Box::into_raw(Box::new(IaxStation::wrap(station)))
}

/// Test-only: hold the next [`iax_station_picture_prepare`] on `st` after it
/// has taken its number and before it fits its image, until the returned
/// pause is released. A Rust function, not part of the C ABI.
///
/// # Safety
/// `st` is a live handle.
#[cfg(all(feature = "sstv-tx", feature = "test-hooks"))]
#[doc(hidden)]
#[must_use]
pub unsafe fn iax_station_pause_next_prepare_for_test(
    st: *mut IaxStation,
) -> std::sync::Arc<PreparePause> {
    let station = unsafe { &*st };
    let pause = std::sync::Arc::new(PreparePause {
        reached: std::sync::Barrier::new(2),
        release: std::sync::Barrier::new(2),
    });
    station
        .picture
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .pause_next = Some(std::sync::Arc::clone(&pause));
    pause
}

/// The bodies of the picture functions, built only with `sstv-tx`.
#[cfg(feature = "sstv-tx")]
mod picture {
    use std::ffi::c_int;
    use std::sync::{Arc, Mutex, MutexGuard};
    use std::time::Duration;

    use astar_station::{
        DEFAULT_SEND_MODE, PICTURE_LEAD, PictureFit, PreparePictureError, SendEnd,
        SendPictureError, Station, StationError, prepare_picture, send_modes,
    };
    use serde_json::{Map, Value, json};

    use super::{
        IAX_ERR_NULL, IAX_ERR_PICTURE, IAX_ERR_SUPERSEDED, IAX_OK, IaxStation, PictureCell,
    };

    fn lock(m: &Mutex<PictureCell>) -> MutexGuard<'_, PictureCell> {
        m.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// Seconds, to a tenth.
    fn secs(d: Duration) -> f64 {
        (d.as_secs_f64() * 10.0).round() / 10.0
    }

    pub(super) fn modes_json() -> String {
        let modes: Vec<Value> = send_modes()
            .iter()
            .enumerate()
            .map(|(index, m)| {
                json!({
                    "index": index,
                    "name": m.name,
                    "width": m.width,
                    "height": m.height,
                    "seconds": secs(Station::picture_duration(m.mode)),
                })
            })
            .collect();
        json!({
            "default": DEFAULT_SEND_MODE,
            "lead_secs": secs(PICTURE_LEAD),
            "modes": modes,
        })
        .to_string()
    }

    /// Forget an ended picture, keeping one still on the air (so it can be
    /// cancelled and its progress read).
    fn drop_ended(cell: &mut PictureCell) {
        if cell
            .current
            .as_ref()
            .is_some_and(|(send, _)| send.ended().is_some())
        {
            cell.current = None;
        }
    }

    /// [`super::iax_station_picture_prepare`]'s arguments.
    #[derive(Clone, Copy)]
    pub(super) struct PrepareArgs {
        pub rgba: *const u8,
        pub rgba_len: usize,
        pub width: u32,
        pub height: u32,
        pub mode_index: u32,
        pub fit: u32,
        pub rgb_out: *mut u8,
        pub rgb_cap: usize,
        pub w: *mut u32,
        pub h: *mut u32,
    }

    /// # Safety
    /// The pointers in `a` are NULL or valid for their stated lengths.
    pub(super) unsafe fn prepare(station: &IaxStation, a: PrepareArgs) -> c_int {
        // This call's number. A prepare that starts after it bumps the
        // number, and then this one keeps nothing (see below).
        let generation = {
            let mut cell = lock(&station.picture);
            cell.pending = None;
            cell.refused = None;
            drop_ended(&mut cell);
            cell.generation = cell.generation.wrapping_add(1);
            cell.discarded = false;
            cell.generation
        };
        #[cfg(feature = "test-hooks")]
        {
            let pause = lock(&station.picture).pause_next.take();
            if let Some(pause) = pause {
                pause.reached.wait();
                pause.release.wait();
            }
        }
        let invalid = |why: &'static str| station.fail(&StationError::InvalidArgument(why));
        if a.rgba.is_null() || a.rgb_out.is_null() || a.w.is_null() || a.h.is_null() {
            return IAX_ERR_NULL;
        }
        let Some((index, mode)) = usize::try_from(a.mode_index)
            .ok()
            .and_then(|i| send_modes().get(i).map(|m| (i, m)))
        else {
            return invalid("unknown picture mode");
        };
        let fit = match a.fit {
            0 => PictureFit::Fill,
            1 => PictureFit::Fit,
            _ => return invalid("fit must be 0 (fill) or 1 (fit)"),
        };
        let needed = u64::from(mode.width) * u64::from(mode.height) * 3;
        if u64::try_from(a.rgb_cap).unwrap_or(u64::MAX) < needed {
            return invalid("rgb_out is smaller than the mode's width * height * 3");
        }
        let rgba = unsafe { std::slice::from_raw_parts(a.rgba, a.rgba_len) };
        let picture = match prepare_picture(rgba, a.width, a.height, mode.mode, fit) {
            Ok(p) => p,
            Err(e) => {
                return invalid(match e {
                    PreparePictureError::Empty => "the image is empty",
                    PreparePictureError::TooLarge { .. } => "the image is over 64 megapixels",
                    PreparePictureError::WrongLength { .. } => "rgba_len is not width * height * 4",
                });
            }
        };
        // One lock section for the check, the caller's copy and the store,
        // so the preview this caller gets is exactly the pending picture.
        // A newer prepare started while this one was fitting: it owns the
        // pending slot, and this caller's preview would not be what is sent.
        let mut cell = lock(&station.picture);
        if cell.generation != generation {
            let discarded = cell.discarded;
            drop(cell);
            return station.fail_with(
                IAX_ERR_SUPERSEDED,
                if discarded {
                    "the picture was discarded before it was ready"
                } else {
                    "a newer prepare on this station replaced this picture"
                },
            );
        }
        unsafe {
            std::ptr::copy_nonoverlapping(picture.rgb.as_ptr(), a.rgb_out, picture.rgb.len());
            *a.w = picture.width;
            *a.h = picture.height;
        }
        cell.pending = Some((picture, index));
        IAX_OK
    }

    pub(super) fn send(station: &IaxStation) -> c_int {
        // Take the pending picture and let go of the lock: the engine call
        // below may take a moment, and nothing of ours is held during it.
        let Some((picture, index)) = lock(&station.picture).pending.take() else {
            return station.fail(&StationError::InvalidArgument(
                "no picture is prepared to send",
            ));
        };
        let mode = &send_modes()[index];
        let result = station.inner.send_picture(&picture, mode.mode);
        let mut cell = lock(&station.picture);
        match result {
            Ok(send) => {
                cell.current = Some((Arc::new(send), mode.name));
                cell.refused = None;
                IAX_OK
            }
            Err(e) => {
                drop_ended(&mut cell);
                let text = e.to_string();
                cell.refused = Some(e);
                drop(cell);
                station.fail_with(IAX_ERR_PICTURE, &text)
            }
        }
    }

    pub(super) fn cancel(station: &IaxStation) {
        let send = lock(&station.picture)
            .current
            .as_ref()
            .map(|(send, _)| Arc::clone(send));
        if let Some(send) = send {
            send.cancel();
        }
    }

    /// Drop the pending picture, and overtake a prepare still fitting so it
    /// keeps nothing either.
    pub(super) fn discard(station: &IaxStation) {
        let mut cell = lock(&station.picture);
        cell.pending = None;
        cell.generation = cell.generation.wrapping_add(1);
        cell.discarded = true;
    }

    fn end_word(end: SendEnd) -> &'static str {
        match end {
            SendEnd::Sent => "sent",
            SendEnd::Cancelled => "cancelled",
            SendEnd::TimedOut => "timed_out",
            SendEnd::CallEnded => "call_ended",
        }
    }

    fn add_refusal(doc: &mut Map<String, Value>, e: &SendPictureError) {
        let word = match e {
            SendPictureError::NotAllowed => "not_allowed",
            SendPictureError::NoCall => "no_call",
            SendPictureError::WrongNetwork(network) => {
                doc.insert("network".into(), json!(network));
                "wrong_network"
            }
            SendPictureError::TooLong { picture, timeout } => {
                doc.insert("picture_secs".into(), json!(secs(*picture)));
                doc.insert("timeout_secs".into(), json!(secs(*timeout)));
                "too_long"
            }
            SendPictureError::OnAir => "on_air",
            // A prepared picture is always its mode's size, so a wrong size
            // here is the engine's fault, not the caller's.
            SendPictureError::WrongSize { .. } | SendPictureError::Engine(_) => "engine",
        };
        doc.insert("refused".into(), json!(word));
    }

    pub(super) fn state_json(station: &IaxStation) -> String {
        let (current, refused, pending) = {
            let cell = lock(&station.picture);
            (
                cell.current
                    .as_ref()
                    .map(|(send, name)| (Arc::clone(send), *name)),
                cell.refused.clone(),
                cell.pending.is_some(),
            )
        };
        let mut doc = Map::new();
        match current {
            None => {
                doc.insert("state".into(), json!("idle"));
            }
            Some((handle, name)) => {
                doc.insert("mode".into(), json!(name));
                if let Some(end) = handle.ended() {
                    doc.insert("state".into(), json!("ended"));
                    doc.insert("end".into(), json!(end_word(end)));
                } else {
                    let (sent, total) = handle.progress();
                    doc.insert("state".into(), json!("sending"));
                    doc.insert("sent_secs".into(), json!(secs(sent)));
                    doc.insert("total_secs".into(), json!(secs(total)));
                }
            }
        }
        doc.insert("pending".into(), json!(pending));
        doc.insert(
            "allowed".into(),
            json!(station.inner.picture_sending_allowed()),
        );
        if let Some(e) = &refused {
            add_refusal(&mut doc, e);
        }
        Value::Object(doc).to_string()
    }
}

/// Set extra directories to search for a runtime `libcodec2`, ahead of the
/// hard-coded system paths (iax-f2b8 Task 4/5). `dirs` is a single
/// NUL-terminated string of `':'`-separated filesystem paths (e.g.
/// `"/opt/app/lib:/usr/local/lib"`); NULL or empty clears the list back to
/// the system search paths only. Call before [`iax_station_connect_m17`] —
/// it does not affect a session already in progress. Returns [`IAX_OK`],
/// [`IAX_ERR_UTF8`] (non-UTF-8 `dirs`), [`IAX_ERR_NULL`] (NULL `st`), or
/// [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_codec_dirs(
    st: *mut IaxStation,
    dirs: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        // NULL means "clear" here (unlike `req_str`'s required-argument
        // contract), so this validates UTF-8 by hand rather than delegating.
        let dirs = if dirs.is_null() {
            ""
        } else {
            match unsafe { CStr::from_ptr(dirs) }.to_str() {
                Ok(s) => s,
                Err(_) => return IAX_ERR_UTF8,
            }
        };
        let paths = dirs
            .split(':')
            .filter(|s| !s.is_empty())
            .map(std::path::PathBuf::from)
            .collect::<Vec<_>>();
        station.inner.set_codec_dirs(paths);
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

// ---------------------------------------------------------------------------
// Vocoder trust (on-air safety)
//
// FTDI's 0403:6015 covers DVsticks and CAT/PTT cables alike, and opening a
// tty raises DTR/RTS. The engine therefore opens an AMBE stick only when its
// USB serial number is on the station's trust list. These entry points set
// that list, list enrolment candidates (enumeration only), and enrol one —
// the single operation that opens a port before it is trusted.
// ---------------------------------------------------------------------------

/// The outcome of [`astar_vocoder_enrol`]. Its value is the function's
/// (non-negative) return code.
#[repr(C)]
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum IaxVocoderEnrol {
    /// An `AMBE3000*` or `AMBE3003*` chip answered: add it to the trust
    /// list — the bare serial for an AMBE-3000, `SERIAL=AMBE3003` for an
    /// AMBE-3003 (`DVstick` 33), whose PRODID the JSON detail carries.
    Trusted = 0,
    /// Another DVSI part answered (an `AMBE*` PRODID that is neither, e.g.
    /// `AMBE4020`): recognised, not one astar can drive. Do NOT add it.
    Unsupported = 1,
    /// Something answered with another PRODID. Refused.
    WrongDevice = 2,
    /// The port opened but nothing answered as a vocoder (timeout or
    /// garbage) — possibly a CAT cable. Refused.
    NoAnswer = 3,
    /// The port would not open, or its DTR/RTS could not be driven low.
    /// Refused; nothing was written.
    OpenFailed = 4,
    /// No vocoder-class USB device with that serial is attached.
    NotFound = 5,
    /// This library was built without hardware vocoder support.
    NotCompiled = 6,
}

fn enrol_code(e: &VocoderEnrolment) -> IaxVocoderEnrol {
    match e {
        VocoderEnrolment::Trusted { .. } => IaxVocoderEnrol::Trusted,
        VocoderEnrolment::Unsupported { .. } => IaxVocoderEnrol::Unsupported,
        VocoderEnrolment::WrongDevice { .. } => IaxVocoderEnrol::WrongDevice,
        VocoderEnrolment::NoAnswer { .. } => IaxVocoderEnrol::NoAnswer,
        VocoderEnrolment::OpenFailed { .. } => IaxVocoderEnrol::OpenFailed,
        VocoderEnrolment::NotFound { .. } => IaxVocoderEnrol::NotFound,
        VocoderEnrolment::NotCompiled => IaxVocoderEnrol::NotCompiled,
    }
}

/// The JSON detail [`astar_vocoder_enrol`] writes for `e`.
fn enrol_json(e: &VocoderEnrolment) -> String {
    serde_json::json!({
        "result": e.as_str(),
        "trusted": e.is_trusted(),
        "serial": e.serial(),
        "port": e.port(),
        "prodid": e.prodid(),
        "model": e.model(),
        "message": e.message(),
    })
    .to_string()
}

/// Replace the station's vocoder trust list: the USB serial numbers of the
/// AMBE sticks later D-Star/YSF/NXDN/DMR connects may open, separated by
/// commas, whitespace or newlines. A `DVstick` 33 is written
/// `SERIAL=AMBE3003`; only a serial tagged that way is ever driven as an
/// AMBE-3003 (three vocoder channels). NULL or empty trusts nothing, so every
/// such connect fails with "No trusted vocoder — add one in Settings →
/// Hardware" (read it from [`iax_station_last_error`]) and nothing is
/// opened. A live session keeps the stick it already has. Call it right
/// after [`iax_station_new`] with the persisted list, and again after a
/// successful enrol or a removal.
///
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL `st`), [`IAX_ERR_UTF8`], or
/// [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_vocoder_trust(
    st: *mut IaxStation,
    serials: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let list = if serials.is_null() {
            ""
        } else {
            match unsafe { CStr::from_ptr(serials) }.to_str() {
                Ok(s) => s,
                Err(_) => return IAX_ERR_UTF8,
            }
        };
        station
            .inner
            .set_vocoder_trust(VocoderTrust::parse_list(list));
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the station's current trust list, newline-joined, one entry per
/// stick (`SERIAL`, or `SERIAL=AMBE3003` for a `DVstick` 33), into `buf`
/// (NUL-terminated, truncate-safe). Returns the bytes the full list needs
/// (excluding the NUL), or a negative `IAX_ERR_*`. `len == 0` sizes it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_vocoder_trust(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let joined = station.inner.vocoder_trust().entries().join("\n");
        unsafe { fill_buf(&joined, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Choose which AMBE stick astar uses, and record each trusted stick's chip.
/// `json` is `{"stick":"auto"|"<serial>","chips":{"<serial>":"<prodid>"}}`:
/// `"auto"` (or an empty string, or no `stick` key) means Automatic; `chips`
/// is optional and maps a USB serial to the PRODID enrolment reported
/// (`"AMBE3000R"`). Serials that are not trusted are ignored. Call it after
/// [`iax_station_set_vocoder_trust`], and again when the user picks a stick.
/// A live session keeps the stick it already opened.
///
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL `st`), [`IAX_ERR_UTF8`],
/// [`IAX_ERR_INVALID`] (NULL or malformed `json`), or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_vocoder_choice(
    st: *mut IaxStation,
    json: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        if json.is_null() {
            return IAX_ERR_INVALID;
        }
        let Ok(text) = unsafe { CStr::from_ptr(json) }.to_str() else {
            return IAX_ERR_UTF8;
        };
        match parse_choice_json(text) {
            Some((choice, chips)) => {
                station.inner.set_vocoder_choice(choice, chips);
                IAX_OK
            }
            None => IAX_ERR_INVALID,
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Parse the JSON [`iax_station_set_vocoder_choice`] takes.
fn parse_choice_json(
    text: &str,
) -> Option<(
    astar_station::StickChoice,
    std::collections::BTreeMap<String, String>,
)> {
    let v: serde_json::Value = serde_json::from_str(text).ok()?;
    let obj = v.as_object()?;
    let choice = match obj.get("stick") {
        None | Some(serde_json::Value::Null) => astar_station::StickChoice::Automatic,
        Some(serde_json::Value::String(s)) => astar_station::StickChoice::parse(s),
        Some(_) => return None,
    };
    let mut chips = std::collections::BTreeMap::new();
    match obj.get("chips") {
        None | Some(serde_json::Value::Null) => {}
        Some(serde_json::Value::Object(m)) => {
            for (serial, prodid) in m {
                chips.insert(serial.clone(), prodid.as_str()?.to_string());
            }
        }
        Some(_) => return None,
    }
    Some((choice, chips))
}

/// Write the stick list as JSON into `buf` (NUL-terminated, truncate-safe):
/// `{"choice":"auto"|"<serial>","notice":null|"…","sticks":[{"serial":"…",
/// "port":"…"|null,"attached":true,"kind":"dvsi-3000"|"xombe-3000"|…|null,
/// "label":"…"|null,"supported":true|null,"active":false}, …]}`. One entry per
/// trusted serial, in trust order, plugged in or not; `active` marks the stick
/// astar will try first, and `notice` is a sentence to show when the saved
/// choice could not be honoured. **Enumeration only: no port is opened.**
///
/// Returns the bytes the full JSON needs (excluding the NUL), a negative
/// `IAX_ERR_*` ([`IAX_ERR_NULL`] for a NULL `st`, [`IAX_ERR_PANIC`]). Pass
/// `len == 0` to size it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_vocoder_sticks(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let json = astar_station::stick_report_json(&station.inner.vocoder_sticks());
        unsafe { fill_buf(&json, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Choose D-Star's vocoder (astar-dstar-perens): `"dongle"` (the default),
/// `"software"` or `"vocals"`, exactly. Applies to every later D-Star connect
/// and to the snapshot's `dstar_available`; a live session keeps the vocoder
/// it opened.
///
/// **D-Star only.** There is no such call for System Fusion, NXDN or DMR:
/// their AMBE+2 vocoder is hardware-only (US 8,359,197 until 2028-05-20).
///
/// `"software"` is accepted in every build; in one without the
/// `dstar-soft-ambe` feature (see [`astar_dstar_software_vocoder_compiled`])
/// the next D-Star connect fails with a sentence saying so, rather than
/// quietly using the dongle. `"vocals"` (the experimental vocals vocoder,
/// see [`astar_vocals_compiled`]) is accepted the same way.
///
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL `st` or `vocoder`),
/// [`IAX_ERR_UTF8`], [`IAX_ERR_UNSUPPORTED`] (any other string), or
/// [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_dstar_vocoder(
    st: *mut IaxStation,
    vocoder: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let name = match unsafe { req_str(vocoder) } {
            Ok(s) => s,
            Err(code) => return code,
        };
        match astar_station::DstarVocoder::parse(name) {
            Some(v) => {
                station.inner.set_dstar_vocoder(v);
                IAX_OK
            }
            None => IAX_ERR_UNSUPPORTED,
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the station's D-Star vocoder choice (`"dongle"`, `"software"` or
/// `"vocals"`) into `buf` (NUL-terminated, truncate-safe). Returns the bytes
/// the name needs (excluding the NUL), or a negative `IAX_ERR_*`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_dstar_vocoder(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let name = station.inner.dstar_vocoder().as_str();
        unsafe { fill_buf(name, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// `1` when this build contains the software D-Star vocoder (the
/// `dstar-soft-ambe` feature), `0` when it does not. A front-end greys the
/// Software choice out on `0`. Shipped builds return `1`.
#[unsafe(no_mangle)]
pub extern "C" fn astar_dstar_software_vocoder_compiled() -> c_int {
    c_int::from(astar_station::software_dstar_vocoder_compiled())
}

/// Choose M17's Codec 2: `"astar"` (astar's own pure-Rust Codec 2, the
/// default) or `"codec2"` (the LGPL Codec 2 reference), exactly. Applies to
/// every later M17 connect and M17 monitor and to the snapshot's
/// `m17_available`; a live session keeps the codec it opened.
///
/// `"codec2"` is accepted in every build; where no reference backend can be
/// opened (see [`astar_m17_reference_codec2_available`]) the next M17 connect
/// fails with a sentence saying so, rather than quietly using astar's own.
///
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL `st` or `vocoder`),
/// [`IAX_ERR_UTF8`], [`IAX_ERR_UNSUPPORTED`] (any other string), or
/// [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_m17_vocoder(
    st: *mut IaxStation,
    vocoder: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let name = match unsafe { req_str(vocoder) } {
            Ok(s) => s,
            Err(code) => return code,
        };
        match astar_station::M17Vocoder::parse(name) {
            Some(v) => {
                station.inner.set_m17_vocoder(v);
                IAX_OK
            }
            None => IAX_ERR_UNSUPPORTED,
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the station's M17 Codec 2 choice (`"astar"` or `"codec2"`) into
/// `buf` (NUL-terminated, truncate-safe). Returns the bytes the name needs
/// (excluding the NUL), or a negative `IAX_ERR_*`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_m17_vocoder(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let name = station.inner.m17_vocoder().as_str();
        unsafe { fill_buf(name, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// `1` when the Codec 2 reference (`"codec2"`) can be opened right now,
/// `0` when it cannot. A probe, not a build flag: it opens the linked
/// `codec2-static` backend if there is one, else tries to `dlopen` a system
/// `libcodec2` (the `IAX_CODEC2_PATH` override, then the system library
/// directories; not a station's [`iax_station_set_codec_dirs`]). A
/// front-end greys the reference choice out on `0`. Not for a hot path:
/// call it when a settings screen opens.
#[unsafe(no_mangle)]
pub extern "C" fn astar_m17_reference_codec2_available() -> c_int {
    catch_unwind(|| c_int::from(astar_station::reference_codec2_available(&[]))).unwrap_or(0)
}

/// Choose P25 Phase 1's vocoder for the next P25 connect: `"op25"` (the
/// default) or `"vocals"` (experimental; see [`astar_vocals_compiled`]). A
/// live link keeps the vocoder it opened. `"vocals"` is accepted in every
/// build; without it compiled in, the next link falls back to OP25 and the
/// P25 snapshot's `vocoder_notice` says so.
///
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`] (NULL `st` or `vocoder`),
/// [`IAX_ERR_UTF8`], [`IAX_ERR_UNSUPPORTED`] (any other string), or
/// [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_set_p25_vocoder(
    st: *mut IaxStation,
    vocoder: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let name = match unsafe { req_str(vocoder) } {
            Ok(s) => s,
            Err(code) => return code,
        };
        match astar_station::P25Vocoder::parse(name) {
            Some(v) => {
                station.inner.set_p25_vocoder(v);
                IAX_OK
            }
            None => IAX_ERR_UNSUPPORTED,
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the station's P25 vocoder choice (`"op25"` or `"vocals"`) into
/// `buf` (NUL-terminated, truncate-safe). Returns the bytes the name needs
/// (excluding the NUL), or a negative `IAX_ERR_*`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_p25_vocoder(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let name = station.inner.p25_vocoder().as_str();
        unsafe { fill_buf(name, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// `1` when this build contains the experimental vocals vocoder, `0` when it
/// does not (every shipped build). A front-end greys the Vocals choice out
/// on `0`.
#[unsafe(no_mangle)]
pub extern "C" fn astar_vocals_compiled() -> c_int {
    c_int::from(astar_station::vocals_compiled())
}

/// The candidate list as JSON (see [`astar_vocoder_list_candidates`]).
fn candidates_json(list: &[astar_station::VocoderCandidate]) -> String {
    let list: Vec<serde_json::Value> = list
        .iter()
        .map(|c| {
            serde_json::json!({
                "serial": c.serial,
                "port": c.port,
                "product": c.product,
                "kind": c.family.as_str(),
                "usb_id": format!("{:04x}:{:04x}", c.vid, c.pid),
            })
        })
        .collect();
    serde_json::Value::Array(list).to_string()
}

/// List the vocoder-class USB serial ports that could be enrolled, as a JSON
/// array `[{"serial":"…","port":"/dev/cu.…","product":"…"|null,
/// "kind":"dvsi"|"xombe","usb_id":"vvvv:pppp"}, …]` (`product` is the USB
/// product string, when the device reports one; `kind` says who made the
/// stick; `usb_id` is the USB vendor:product id in lower-case hex), into `buf`
/// (NUL-terminated, truncate-safe). **Enumeration only: no port is opened.**
/// Ports with no USB serial number are omitted (they can never be trusted).
/// Includes sticks already trusted; the caller marks those. Empty (`[]`)
/// without hardware vocoder support.
///
/// Returns the bytes the full JSON needs (excluding the NUL), or
/// [`IAX_ERR_PANIC`]. Pass `len == 0` to size it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn astar_vocoder_list_candidates(buf: *mut c_char, len: usize) -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        let json = candidates_json(&astar_station::list_vocoder_candidates());
        unsafe { fill_buf(&json, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Enrol the stick with USB serial `serial`: open its port, drive DTR/RTS
/// low before writing anything, and ask the chip what it is, then close it
/// and classify the reply. It asks at 921 600 baud first, with a bare PRODID
/// question and no reset, because a `DVstick` 33 reads anything sent at a
/// slower speed as a serial break and goes deaf. Only a `DVstick` 33 that
/// answered there gets the AMBE-3003 parity handshake (leaving the chip
/// reset); a xombe stick that answers as a 3003 is recognised and refused, so
/// it never gets that handshake. Only when nothing answered at 921 600 does
/// it try the AMBE-3000 rates (RESET + PRODID, bounded). A xombe stick never
/// opens at 1200 baud: that restarts it into its bootloader.
///
/// **The only call that opens a port that is not yet trusted** — make it only
/// from an explicit user action, after the user has
/// confirmed the device is not a radio's CAT/PTT cable. It does not modify
/// any trust list: on [`IaxVocoderEnrol::Trusted`] the caller persists the
/// serial (tagged `=AMBE3003` when the PRODID starts `AMBE3003`) and calls
/// [`iax_station_set_vocoder_trust`].
///
/// Returns an [`IaxVocoderEnrol`] value (`>= 0`), or [`IAX_ERR_NULL`] (NULL
/// `serial`), [`IAX_ERR_UTF8`], or [`IAX_ERR_PANIC`]. When `buf` is non-NULL
/// and `len > 0`, also writes a JSON detail object (NUL-terminated,
/// truncate-safe; 512 bytes is ample):
/// `{"result":"trusted","trusted":true,"serial":"…","port":"…",
/// "prodid":"AMBE3000R","model":"DVstick 30 / ThumbDV-class","message":"…"}`
/// — `port`/`prodid`/`model` are `null` where they do not apply.
///
/// Blocks for up to about two seconds: call it off any UI thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn astar_vocoder_enrol(
    serial: *const c_char,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    catch_unwind(AssertUnwindSafe(|| {
        let serial = match unsafe { req_str(serial) } {
            Ok(s) => s,
            Err(code) => return code,
        };
        let outcome = astar_station::enrol_vocoder(serial);
        if !buf.is_null() && len > 0 {
            unsafe { fill_buf(&enrol_json(&outcome), buf, len) };
        }
        enrol_code(&outcome) as c_int
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

#[cfg(test)]
mod m17_vocoder_tests {
    use super::*;
    use std::ffi::CString;

    fn new_station() -> *mut IaxStation {
        let cfg = IaxConfig {
            input: std::ptr::null(),
            output: std::ptr::null(),
            portal_user: std::ptr::null(),
            portal_pass: std::ptr::null(),
            portal_node: std::ptr::null(),
            secret: std::ptr::null(),
            codec_policy: std::ptr::null(),
            app_client_id: std::ptr::null(),
            portal_auth: 0,
        };
        let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
        assert!(!st.is_null());
        st
    }

    fn read(st: *mut IaxStation) -> String {
        let mut buf = [0 as c_char; 32];
        let n = unsafe { iax_station_m17_vocoder(st, buf.as_mut_ptr(), buf.len()) };
        assert!(n > 0);
        unsafe { CStr::from_ptr(buf.as_ptr()) }
            .to_str()
            .unwrap()
            .to_string()
    }

    #[test]
    fn defaults_to_astars_own_and_takes_only_the_two_names() {
        let st = new_station();
        assert_eq!(read(st), "astar");
        for (name, rc, after) in [
            ("codec2", IAX_OK, "codec2"),
            ("Codec2", IAX_ERR_UNSUPPORTED, "codec2"),
            ("native", IAX_ERR_UNSUPPORTED, "codec2"),
            ("", IAX_ERR_UNSUPPORTED, "codec2"),
            ("astar", IAX_OK, "astar"),
        ] {
            let c = CString::new(name).unwrap();
            assert_eq!(
                unsafe { iax_station_set_m17_vocoder(st, c.as_ptr()) },
                rc,
                "{name:?}"
            );
            assert_eq!(read(st), after, "{name:?}");
        }
        assert_eq!(
            unsafe { iax_station_set_m17_vocoder(st, std::ptr::null()) },
            IAX_ERR_NULL
        );
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn null_station_is_refused() {
        let c = CString::new("astar").unwrap();
        assert_eq!(
            unsafe { iax_station_set_m17_vocoder(std::ptr::null_mut(), c.as_ptr()) },
            IAX_ERR_NULL
        );
        let mut buf = [0 as c_char; 8];
        assert_eq!(
            unsafe { iax_station_m17_vocoder(std::ptr::null_mut(), buf.as_mut_ptr(), buf.len()) },
            IAX_ERR_NULL
        );
    }

    #[test]
    fn reference_available_flag_is_the_probe() {
        assert_eq!(
            astar_m17_reference_codec2_available(),
            c_int::from(astar_station::reference_codec2_available(&[]))
        );
        // Test builds link codec2-static through a dev-dependency, so the
        // reference always opens here.
        assert_eq!(astar_m17_reference_codec2_available(), 1);
    }
}

#[cfg(test)]
mod dstar_vocoder_tests {
    use super::*;
    use std::ffi::CString;

    fn read(st: *mut IaxStation) -> String {
        let mut buf = [0 as c_char; 32];
        let n = unsafe { iax_station_dstar_vocoder(st, buf.as_mut_ptr(), buf.len()) };
        assert!(n > 0);
        unsafe { CStr::from_ptr(buf.as_ptr()) }
            .to_str()
            .unwrap()
            .to_string()
    }

    #[test]
    fn defaults_to_the_dongle_and_takes_only_the_two_names() {
        let cfg = IaxConfig {
            input: std::ptr::null(),
            output: std::ptr::null(),
            portal_user: std::ptr::null(),
            portal_pass: std::ptr::null(),
            portal_node: std::ptr::null(),
            secret: std::ptr::null(),
            codec_policy: std::ptr::null(),
            app_client_id: std::ptr::null(),
            portal_auth: 0,
        };
        let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
        assert!(!st.is_null());
        assert_eq!(read(st), "dongle");
        for (name, rc, after) in [
            ("software", IAX_OK, "software"),
            ("SOFTWARE", IAX_ERR_UNSUPPORTED, "software"),
            ("hardware", IAX_ERR_UNSUPPORTED, "software"),
            ("", IAX_ERR_UNSUPPORTED, "software"),
            ("dongle", IAX_OK, "dongle"),
        ] {
            let c = CString::new(name).unwrap();
            assert_eq!(
                unsafe { iax_station_set_dstar_vocoder(st, c.as_ptr()) },
                rc,
                "{name:?}"
            );
            assert_eq!(read(st), after, "{name:?}");
        }
        assert_eq!(
            unsafe { iax_station_set_dstar_vocoder(st, std::ptr::null()) },
            IAX_ERR_NULL
        );
        unsafe { iax_station_free(st) };
    }

    fn new_station() -> *mut IaxStation {
        let cfg = IaxConfig {
            input: std::ptr::null(),
            output: std::ptr::null(),
            portal_user: std::ptr::null(),
            portal_pass: std::ptr::null(),
            portal_node: std::ptr::null(),
            secret: std::ptr::null(),
            codec_policy: std::ptr::null(),
            app_client_id: std::ptr::null(),
            portal_auth: 0,
        };
        let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
        assert!(!st.is_null());
        st
    }

    fn read_p25(st: *mut IaxStation) -> String {
        let mut buf = [0 as c_char; 32];
        let n = unsafe { iax_station_p25_vocoder(st, buf.as_mut_ptr(), buf.len()) };
        assert!(n > 0);
        unsafe { CStr::from_ptr(buf.as_ptr()) }
            .to_str()
            .unwrap()
            .to_string()
    }

    #[test]
    fn p25_vocoder_round_trips_through_the_c_abi() {
        let st = new_station();
        assert_eq!(read_p25(st), "op25");
        for (name, after) in [("vocals", "vocals"), ("op25", "op25")] {
            let c = CString::new(name).unwrap();
            assert_eq!(
                unsafe { iax_station_set_p25_vocoder(st, c.as_ptr()) },
                IAX_OK
            );
            assert_eq!(read_p25(st), after);
        }
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn unknown_p25_vocoder_name_is_unsupported() {
        let st = new_station();
        for name in ["software", "dongle", "VOCALS", ""] {
            let c = CString::new(name).unwrap();
            assert_eq!(
                unsafe { iax_station_set_p25_vocoder(st, c.as_ptr()) },
                IAX_ERR_UNSUPPORTED,
                "{name:?}"
            );
            assert_eq!(read_p25(st), "op25");
        }
        assert_eq!(
            unsafe { iax_station_set_p25_vocoder(st, std::ptr::null()) },
            IAX_ERR_NULL
        );
        let c = CString::new("op25").unwrap();
        assert_eq!(
            unsafe { iax_station_set_p25_vocoder(std::ptr::null_mut(), c.as_ptr()) },
            IAX_ERR_NULL
        );
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn dstar_vocals_name_is_accepted() {
        let st = new_station();
        let c = CString::new("vocals").unwrap();
        assert_eq!(
            unsafe { iax_station_set_dstar_vocoder(st, c.as_ptr()) },
            IAX_OK
        );
        assert_eq!(read(st), "vocals");
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn vocals_compiled_matches_the_feature() {
        assert_eq!(
            astar_vocals_compiled(),
            c_int::from(astar_station::vocals_compiled())
        );
    }

    #[test]
    fn null_station_is_refused() {
        let c = CString::new("dongle").unwrap();
        assert_eq!(
            unsafe { iax_station_set_dstar_vocoder(std::ptr::null_mut(), c.as_ptr()) },
            IAX_ERR_NULL
        );
    }

    #[test]
    fn compiled_flag_follows_the_feature() {
        assert_eq!(
            astar_dstar_software_vocoder_compiled(),
            c_int::from(cfg!(feature = "dstar-soft-ambe"))
        );
    }
}

#[cfg(test)]
mod vocoder_trust_tests {
    use super::*;
    use astar_station::{MODEL_AMBE3003, VocoderEnrolment};

    fn new_station() -> *mut IaxStation {
        let cfg = IaxConfig {
            input: std::ptr::null(),
            output: std::ptr::null(),
            portal_user: std::ptr::null(),
            portal_pass: std::ptr::null(),
            portal_node: std::ptr::null(),
            secret: std::ptr::null(),
            codec_policy: std::ptr::null(),
            app_client_id: std::ptr::null(),
            portal_auth: 0,
        };
        let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
        assert!(!st.is_null());
        st
    }

    fn set_choice(st: *mut IaxStation, json: &str) -> c_int {
        let c = std::ffi::CString::new(json).unwrap();
        unsafe { iax_station_set_vocoder_choice(st, c.as_ptr()) }
    }

    fn sticks(st: *mut IaxStation) -> serde_json::Value {
        let need = unsafe { iax_station_vocoder_sticks(st, std::ptr::null_mut(), 0) };
        assert!(need > 0);
        let mut buf = vec![0 as c_char; usize::try_from(need).unwrap() + 1];
        let n = unsafe { iax_station_vocoder_sticks(st, buf.as_mut_ptr(), buf.len()) };
        assert_eq!(n, need);
        let text = unsafe { CStr::from_ptr(buf.as_ptr()) }.to_str().unwrap();
        serde_json::from_str(text).unwrap()
    }

    fn set_trust(st: *mut IaxStation, list: &str) {
        let c = std::ffi::CString::new(list).unwrap();
        assert_eq!(
            unsafe { iax_station_set_vocoder_trust(st, c.as_ptr()) },
            IAX_OK
        );
    }

    #[test]
    fn setting_trust_keeps_the_stick_choice() {
        let st = new_station();
        set_trust(st, "XS1");
        assert_eq!(set_choice(st, r#"{"stick":"XS1"}"#), IAX_OK);
        set_trust(st, "XS1\nXS2");
        let v = sticks(st);
        assert_eq!(v["choice"], "XS1");
        assert_eq!(v["sticks"].as_array().unwrap().len(), 2);
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn the_choice_json_parses_auto_and_a_serial() {
        let st = new_station();
        set_trust(st, "XS1");
        assert_eq!(
            set_choice(st, r#"{"stick":"XS1","chips":{"XS1":"AMBE3003F"}}"#),
            IAX_OK
        );
        assert_eq!(sticks(st)["choice"], "XS1");
        assert_eq!(set_choice(st, r#"{"stick":"auto"}"#), IAX_OK);
        let v = sticks(st);
        assert_eq!(v["choice"], "auto");
        assert!(v["notice"].is_null());
        let row = &v["sticks"][0];
        assert_eq!(row["serial"], "XS1");
        assert_eq!(row["attached"], false);
        assert!(row["kind"].is_null() && row["label"].is_null() && row["supported"].is_null());
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn a_bad_choice_json_is_refused() {
        let st = new_station();
        assert_eq!(set_choice(st, "not json"), IAX_ERR_INVALID);
        assert_eq!(set_choice(st, r#"{"stick":3}"#), IAX_ERR_INVALID);
        assert_eq!(set_choice(st, r#"{"chips":{"A":1}}"#), IAX_ERR_INVALID);
        assert_eq!(
            unsafe { iax_station_set_vocoder_choice(st, std::ptr::null()) },
            IAX_ERR_INVALID
        );
        assert_eq!(
            unsafe { iax_station_set_vocoder_choice(std::ptr::null_mut(), c"{}".as_ptr()) },
            IAX_ERR_NULL
        );
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn candidates_json_carries_product_and_kind() {
        let list = vec![
            astar_station::VocoderCandidate {
                serial: "A1".into(),
                port: "/dev/x".into(),
                product: Some("xombe".into()),
                vid: 0x2E8A,
                pid: 0x0009,
                family: astar_station::StickFamily::Xombe,
            },
            astar_station::VocoderCandidate {
                serial: "B2".into(),
                port: "/dev/y".into(),
                product: None,
                vid: 0x0403,
                pid: 0x6015,
                family: astar_station::StickFamily::Dvsi,
            },
        ];
        let v: serde_json::Value = serde_json::from_str(&candidates_json(&list)).unwrap();
        assert_eq!(v[0]["product"], "xombe");
        assert_eq!(v[0]["kind"], "xombe");
        assert!(v[1]["product"].is_null());
        assert_eq!(v[1]["kind"], "dvsi");
    }

    #[test]
    fn candidates_json_carries_the_usb_id() {
        let list = vec![
            astar_station::VocoderCandidate {
                serial: "A1".into(),
                port: "/dev/x".into(),
                product: None,
                vid: 0x2E8A,
                pid: 0x0009,
                family: astar_station::StickFamily::Xombe,
            },
            astar_station::VocoderCandidate {
                serial: "B2".into(),
                port: "/dev/y".into(),
                product: None,
                vid: 0x0403,
                pid: 0x6015,
                family: astar_station::StickFamily::Dvsi,
            },
        ];
        let v: serde_json::Value = serde_json::from_str(&candidates_json(&list)).unwrap();
        assert_eq!(v[0]["usb_id"], "2e8a:0009");
        assert_eq!(v[1]["usb_id"], "0403:6015");
    }

    #[test]
    fn enrolment_outcomes_map_to_codes_and_json() {
        let t = VocoderEnrolment::Trusted {
            serial: "TESTSER1".into(),
            port: "/dev/cu.usbserial-TESTSER1".into(),
            prodid: "AMBE3000R".into(),
            model: astar_station::MODEL_AMBE3000.into(),
        };
        assert_eq!(enrol_code(&t), IaxVocoderEnrol::Trusted);
        let v: serde_json::Value = serde_json::from_str(&enrol_json(&t)).unwrap();
        assert_eq!(v["result"], "trusted");
        assert_eq!(v["trusted"], true);
        assert_eq!(v["serial"], "TESTSER1");
        assert_eq!(v["prodid"], "AMBE3000R");

        let t33 = VocoderEnrolment::Trusted {
            serial: "TESTSER3".into(),
            port: "/dev/cu.usbserial-TESTSER3".into(),
            prodid: "AMBE3003F".into(),
            model: MODEL_AMBE3003.into(),
        };
        assert_eq!(enrol_code(&t33), IaxVocoderEnrol::Trusted);
        let v: serde_json::Value = serde_json::from_str(&enrol_json(&t33)).unwrap();
        assert_eq!(v["trusted"], true);
        assert_eq!(v["model"], MODEL_AMBE3003);
        assert_eq!(v["prodid"], "AMBE3003F");

        let u = VocoderEnrolment::Unsupported {
            serial: "TESTSER4".into(),
            port: "/dev/cu.usbserial-TESTSER4".into(),
            prodid: "AMBE4020".into(),
            model: "DVSI AMBE4020".into(),
        };
        assert_eq!(enrol_code(&u), IaxVocoderEnrol::Unsupported);
        let v: serde_json::Value = serde_json::from_str(&enrol_json(&u)).unwrap();
        assert_eq!(v["trusted"], false);

        let n = VocoderEnrolment::NotFound {
            serial: "TESTSER9".into(),
        };
        assert_eq!(enrol_code(&n) as i32, 5);
        let v: serde_json::Value = serde_json::from_str(&enrol_json(&n)).unwrap();
        assert!(v["port"].is_null() && v["prodid"].is_null());
    }
}

// ---------------------------------------------------------------------------
// D-Star (iax-4c8e)
// ---------------------------------------------------------------------------

/// Connect to a D-Star `DExtra` reflector (iax-a9d4 built RX, iax-2f6b added
/// TX): resolves `host`/`port` and opens a full-transceive session on
/// `module`, mutually exclusive with both an active IAX2 call and a live M17
/// session. See [`astar_station::Station::dstar_connect`] for the full
/// contract.
///
/// D-Star is HARDWARE-ONLY: the vocoder is a DVSI `ThumbDV`, with no software
/// fallback, so this fails when no dongle is attached. Poll
/// [`IaxSnapshot::dstar_available`] and offer the affordance only when it is
/// `true`, rather than calling this speculatively.
///
/// `reflector_callsign` names the DESTINATION reflector as the directories
/// list it (`"XLX836"`, `"XRF757"`) and fills the transmitted RF header's
/// `RPT1`/`RPT2` — the fields that say where a transmission is going. Pass
/// NULL to derive it from `host`'s first DNS label (`xlx836.…` → `XLX836`,
/// which goes on the `DExtra` wire as `XRF836`), which is right for every
/// reflector reached by its published hostname. A front-end that connects by
/// bare IP address should pass it, because there is nothing to derive from
/// and the header then transmits with `RPT1`/`RPT2` blank — no destination or
/// repeater identity at all.
///
/// `host` and `callsign` are required (NULL/non-UTF-8 → [`IAX_ERR_NULL`] /
/// [`IAX_ERR_UTF8`]); `reflector_callsign` is optional, but a non-NULL,
/// non-UTF-8 one is [`IAX_ERR_UTF8`]. `module` must be a single ASCII byte; a non-ASCII byte
/// is rejected here with [`IAX_ERR_DSTAR`] before it reaches the station —
/// the remaining `A`-`Z` validation (and an empty `callsign`) is caught by
/// the station and also maps to [`IAX_ERR_DSTAR`]. Returns [`IAX_OK`],
/// [`IAX_ERR_ALREADY_CONNECTED`] (an IAX2 call or M17 session is live),
/// [`IAX_ERR_DSTAR`], or [`IAX_ERR_PANIC`].
///
/// NOTE: this performs blocking work — a serial-port scan plus, per candidate
/// port and baud rate, an open and an eight-transaction dongle init, then a
/// socket bind and session spawn. It can take on the order of a second. Call
/// it off any UI thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_connect_dstar(
    st: *mut IaxStation,
    host: *const c_char,
    port: u16,
    module: c_char,
    callsign: *const c_char,
    reflector_callsign: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let host = match unsafe { req_str(host) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let callsign = match unsafe { req_str(callsign) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        // Optional: NULL means "derive the reflector's callsign from `host`"
        // (see this function's doc). A non-NULL one is held to the same
        // strict-UTF-8 rule as the required strings — a lossy conversion
        // would silently transmit a corrupted destination callsign.
        let reflector_callsign = if reflector_callsign.is_null() {
            None
        } else {
            match unsafe { req_str(reflector_callsign) } {
                Ok(s) => Some(s),
                Err(c) => return c,
            }
        };
        // c_char may be signed; reinterpret the raw byte (no sign loss) — a
        // non-ASCII byte is never a valid module letter. The remaining A-Z
        // check is the station's job (`Station::dstar_connect`).
        let byte = module.to_ne_bytes()[0];
        if !byte.is_ascii() {
            return IAX_ERR_DSTAR;
        }
        result_code(
            station,
            station
                .inner
                .dstar_connect(host, port, char::from(byte), callsign, reflector_callsign),
        )
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Disconnect the live D-Star session, if any (iax-4c8e). Idempotent — a
/// no-op while idle. Returns [`IAX_OK`], [`IAX_ERR_NULL`], or
/// [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_dstar_disconnect(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.dstar_disconnect();
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the live D-Star session's state as JSON into the caller buffer `buf`
/// of `len` bytes (NUL-terminated, truncate-safe; same contract as
/// [`iax_station_list_inputs`] — returns the byte length the full JSON needs,
/// excluding the NUL, so a `len == 0` call is a sizing query).
///
/// Carries the D-Star-shaped state that has no equivalent in
/// [`IaxSnapshot`]'s network-agnostic fields:
///
/// ```json
/// {"link":"linked","talker":"AJ7HR","slow_text":"hi","backend":"thumbdv",
///  "tx_capable":true,"ptt":false,"tx_db":-60.0,"rx_db":-31.2,"input_db":-45.0,
///  "vox_db":-52.0}
/// ```
///
/// `link` is one of `idle`/`linking`/`linked`/`unlinking`/`failed`; `backend`
/// is `thumbdv` (or `soft`, which D-Star never uses today). `talker` and
/// `slow_text` are `null` until a header / a complete slow-data message has
/// been received, and then PERSIST past end-of-transmission — they are
/// "most recently heard", not "currently transmitting". Every field is
/// credential-free: callsigns and levels only.
///
/// Writes `{}` when no session is active or the `dstar` feature isn't
/// compiled in. Returns [`IAX_ERR_NULL`] if `st` is NULL, or
/// [`IAX_ERR_PANIC`].
///
/// The four level fields duplicate [`IaxSnapshot`]'s `tx_db`/`rx_db`/
/// `input_db`/`vox_db`, which mirror the active session whatever its network — read
/// them from the snapshot on a metering tick and call this only when the UI
/// needs the D-Star-specific fields.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_dstar_state(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let json = dstar_state_json(station);
        unsafe { fill_buf(&json, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Render the live D-Star session's state as JSON, or `"{}"` when there is no
/// session (or no `dstar` feature). Split out of
/// [`iax_station_dstar_state`] so it is reachable from tests without an FFI
/// buffer dance.
fn dstar_state_json(station: &IaxStation) -> String {
    #[cfg(feature = "dstar")]
    {
        let Some(s) = station.inner.dstar_state() else {
            return "{}".to_string();
        };
        // Built through serde_json rather than `format!` so a callsign or
        // slow-data message containing a quote or backslash cannot break out
        // of the string and corrupt the document. Slow data is attacker-
        // supplied — it arrives from whoever is transmitting on the
        // reflector.
        serde_json::json!({
            "link": s.link.as_str(),
            "talker": s.talker,
            "slow_text": s.slow_text,
            "backend": s.backend.map(astar_station::AmbeBackend::as_str),
            "tx_capable": s.tx_capable,
            "ptt": s.ptt,
            "tx_db": s.tx_dbfs,
            "rx_db": s.rx_dbfs,
            "input_db": s.input_dbfs,
            "vox_db": s.vox_dbfs,
        })
        .to_string()
    }
    #[cfg(not(feature = "dstar"))]
    {
        let _ = station;
        "{}".to_string()
    }
}

/// Link to a `YSFReflector` and decode the audio on it (astar-e7b3 §2).
///
/// `host` is `host:port` — YSF publishes a port per reflector and has no
/// conventional default, so there is nothing sensible to assume. `options`
/// is the YCS room request; pass NULL for a plain reflector.
///
/// YSF is HARDWARE-ONLY for the same reason D-Star is — the vocoder is
/// AMBE+2 on a DVSI `ThumbDV`. Poll [`IaxSnapshot::ysf_available`] and offer
/// the affordance only when it is `true`, rather than calling this
/// speculatively.
///
/// `host` and `callsign` are required (NULL/non-UTF-8 → [`IAX_ERR_NULL`] /
/// [`IAX_ERR_UTF8`]); `options` is optional, but a non-NULL, non-UTF-8 one is
/// [`IAX_ERR_UTF8`]. Returns [`IAX_OK`], [`IAX_ERR_ALREADY_CONNECTED`] (any
/// other network is live), [`IAX_ERR_YSF`], or [`IAX_ERR_PANIC`].
///
/// NOTE: this performs blocking work — a serial-port scan plus, per candidate
/// port and baud rate, an open and an eight-transaction dongle init, then a
/// socket bind and thread spawn. It can take on the order of a second. Call
/// it off any UI thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_connect_ysf(
    st: *mut IaxStation,
    host: *const c_char,
    callsign: *const c_char,
    options: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let host = match unsafe { req_str(host) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let callsign = match unsafe { req_str(callsign) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        // Optional. Held to the same strict-UTF-8 rule as the required
        // strings: a lossy conversion would silently request a different
        // YCS room than the operator asked for.
        let options = if options.is_null() {
            None
        } else {
            match unsafe { req_str(options) } {
                Ok(s) => Some(s),
                Err(c) => return c,
            }
        };
        result_code(station, station.inner.ysf_connect(host, callsign, options))
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Disconnect the live YSF link, if any. Idempotent — a no-op while idle.
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`], or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_ysf_disconnect(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.ysf_disconnect();
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the live YSF link's state as JSON into the caller buffer `buf` of
/// `len` bytes (NUL-terminated, truncate-safe; same contract as
/// [`iax_station_dstar_state`] — returns the byte length the full JSON needs,
/// excluding the NUL, so a `len == 0` call is a sizing query).
///
/// ```json
/// {"link":"linked","last_heard":"AJ7HR","frames_rx":412,"receiving":true,
///  "unsupported_mode":null,"backend":"thumbdv","ptt":false,"rx_db":-31.2}
/// ```
///
/// `link` is one of `idle`/`linking`/`linked`/`unlinking`/`failed`.
/// `last_heard` is read from the frame header in clear, needs no vocoder, and
/// PERSISTS past end-of-transmission — it is "most recently heard", not
/// "currently transmitting"; `receiving` is the one that says whether a
/// transmission is in progress. `frames_rx` is a liveness counter: a link
/// that is up and silent and one that is receiving look identical from
/// `link` alone.
///
/// `unsupported_mode` is the field worth wiring into the UI. It is `null`
/// normally, and otherwise names a mode astar could not decode — `voice-fr`
/// (VW, full-rate voice) or `data-fr`. astar decodes DN only, and a reflector
/// carrying VW would otherwise be indistinguishable from a broken one:
/// silence, with nothing saying why. Show it.
///
/// Every field is credential-free: callsigns and counters only.
///
/// Writes `{}` when no link is active or the `ysf` feature isn't compiled in.
/// Returns [`IAX_ERR_NULL`] if `st` is NULL, or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_ysf_state(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let json = ysf_state_json(station);
        unsafe { fill_buf(&json, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Render the live YSF link's state as JSON, or `"{}"` when there is none.
/// Split out of [`iax_station_ysf_state`] so it is reachable from tests
/// without an FFI buffer dance.
fn ysf_state_json(station: &IaxStation) -> String {
    #[cfg(feature = "ysf")]
    {
        let Some(s) = station.inner.ysf_state() else {
            return "{}".to_string();
        };
        // Built through serde_json rather than `format!`: `last_heard` is
        // attacker-supplied — it is whatever callsign the person
        // transmitting put in the header — so a quote or backslash in it
        // must not be able to break out of the string.
        serde_json::json!({
            "link": s.link_state,
            "last_heard": s.last_heard,
            "frames_rx": s.frames_rx,
            "receiving": s.receiving,
            "unsupported_mode": s.unsupported_mode,
            "backend": s.backend,
            "ptt": s.ptt,
            "rx_db": s.rx_dbfs,
        })
        .to_string()
    }
    #[cfg(not(feature = "ysf"))]
    {
        let _ = station;
        "{}".to_string()
    }
}

/// Link to an `NXDNReflector` and decode the audio on it (iax-b9c2).
///
/// `host` is `host:port` — NXDN reflectors publish a port per reflector, so
/// there is nothing conventional to assume. `callsign` is this station's own,
/// sent in the registration poll; `radio_id` is its registered NXDN number
/// and `talkgroup` the TG to join. Both are plain scalars here: NXDN
/// addresses stations by NUMBER, and parsing an operator's typing into one is
/// the caller's job, not the ABI's.
///
/// NXDN is HARDWARE-ONLY for the same reason D-Star and YSF are — the vocoder
/// is AMBE+2 on a DVSI `ThumbDV`. Poll [`IaxState::nxdn_available`] and offer
/// the affordance only when it is `true`, rather than calling this
/// speculatively.
///
/// **RECEIVE ONLY today.** There is no NXDN transmit path: a key-down is
/// REFUSED, not queued, so a UI must not offer PTT while this link is live.
/// See `astar_console::nxdn`'s Transmit section for why a refusal beats a key
/// that silently does nothing.
///
/// `host` and `callsign` are required (NULL/non-UTF-8 → [`IAX_ERR_NULL`] /
/// [`IAX_ERR_UTF8`]). A zero `radio_id` or `talkgroup` is [`IAX_ERR_NXDN`]:
/// zero is what an unset field looks like, not a registration. Returns
/// [`IAX_OK`], [`IAX_ERR_ALREADY_CONNECTED`] (any other network is live),
/// [`IAX_ERR_NXDN`], or [`IAX_ERR_PANIC`].
///
/// NOTE: this performs blocking work — a serial-port scan plus, per candidate
/// port and baud rate, an open and a multi-transaction dongle init, then a
/// socket bind and thread spawn. It can take on the order of a second. Call
/// it off any UI thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_connect_nxdn(
    st: *mut IaxStation,
    host: *const c_char,
    callsign: *const c_char,
    radio_id: u16,
    talkgroup: u16,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let host = match unsafe { req_str(host) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let callsign = match unsafe { req_str(callsign) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        result_code(
            station,
            station
                .inner
                .nxdn_connect(host, callsign, radio_id, talkgroup),
        )
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Disconnect the live NXDN link, if any. Idempotent — a no-op while idle.
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`], or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_nxdn_disconnect(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.nxdn_disconnect();
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the live NXDN link's state as JSON into the caller buffer `buf` of
/// `len` bytes (NUL-terminated, truncate-safe; same contract as
/// [`iax_station_dstar_state`] — returns the byte length the full JSON needs,
/// excluding the NUL, so a `len == 0` call is a sizing query).
///
/// ```json
/// {"link":"linked","last_heard":"4242","last_heard_id":4242,"frames_rx":97,
///  "receiving":true,"backend":"thumbdv","ptt":false,"rx_db":-31.2}
/// ```
///
/// `link` is one of `idle`/`linking`/`linked`/`unlinking`/`failed`.
///
/// `last_heard` is a NUMBER rendered as a string, not a callsign: an `NXDND`
/// datagram carries `srcId` and no callsign at all, so identifying the sender
/// is a directory lookup astar does not hold. `last_heard_id` is that same id
/// unformatted, for a caller that has a directory. Both are read from the
/// header in clear, need no vocoder, and PERSIST past end-of-transmission —
/// they are "most recently heard", not "currently transmitting". `receiving`
/// is the one that says whether a transmission is in progress, and
/// `frames_rx` is a liveness counter: a link that is up and silent and one
/// that is receiving look identical from `link` alone.
///
/// `ptt` is always `false`: NXDN is receive-only today and a key is refused.
///
/// Every field is credential-free: numbers, counters and a level.
///
/// Writes `{}` when no link is active or the `nxdn` feature isn't compiled
/// in. Returns [`IAX_ERR_NULL`] if `st` is NULL, or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_nxdn_state(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let json = nxdn_state_json(station);
        unsafe { fill_buf(&json, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Render the live NXDN link's state as JSON, or `"{}"` when there is none.
/// Split out of [`iax_station_nxdn_state`] so it is reachable from tests
/// without an FFI buffer dance.
fn nxdn_state_json(station: &IaxStation) -> String {
    #[cfg(feature = "nxdn")]
    {
        let Some(s) = station.inner.nxdn_state() else {
            return "{}".to_string();
        };
        // Built through serde_json rather than `format!` for the same reason
        // the YSF renderer is: `last_heard` is attacker-supplied — it is
        // derived from whatever the transmitting station put on the wire — so
        // a quote or backslash in it must not be able to break out of the
        // string.
        serde_json::json!({
            "link": s.link_state,
            "last_heard": s.last_heard,
            "last_heard_id": s.last_heard_id,
            "frames_rx": s.frames_rx,
            "receiving": s.receiving,
            "backend": s.backend,
            "ptt": s.ptt,
            "rx_db": s.rx_dbfs,
        })
        .to_string()
    }
    #[cfg(not(feature = "nxdn"))]
    {
        let _ = station;
        "{}".to_string()
    }
}

#[cfg(test)]
mod nxdn_tests {
    //! Offline coverage of the NXDN entry points (iax-b9c2): the no-link
    //! document, the error code's identity, and the NULL guards. No socket,
    //! no dongle — a fresh station has no link, which is exactly the state
    //! these pin.
    use super::*;
    use std::ptr;

    /// A station built with every config string unset — the same shape
    /// `tests/ffi.rs` uses, but reachable from inside the crate so the
    /// private `nxdn_state_json` is too.
    fn station() -> *mut IaxStation {
        let cfg = IaxConfig {
            input: ptr::null(),
            output: ptr::null(),
            portal_user: ptr::null(),
            portal_pass: ptr::null(),
            portal_node: ptr::null(),
            secret: ptr::null(),
            codec_policy: ptr::null(),
            app_client_id: ptr::null(),
            portal_auth: 0,
        };
        let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
        assert!(!st.is_null());
        st
    }

    #[test]
    fn nxdn_state_json_is_empty_without_a_link() {
        let st = station();
        assert_eq!(nxdn_state_json(unsafe { &*st }), "{}");
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn nxdn_has_its_own_error_code_and_text() {
        // iax_error_text returns a static string per code — the engine's
        // classification does not cross the ABI, so the app writes its own
        // message. See docs/design/adding-a-network.md.
        assert_eq!(IAX_ERR_NXDN, -21);
        assert_ne!(IAX_ERR_NXDN, IAX_ERR_YSF);
        let text = unsafe { std::ffi::CStr::from_ptr(iax_error_text(IAX_ERR_NXDN)) };
        assert_eq!(text.to_str().expect("utf8"), "nxdn error");
    }

    #[test]
    fn a_null_station_is_refused_by_every_nxdn_entry_point() {
        assert_eq!(
            unsafe {
                iax_station_connect_nxdn(ptr::null_mut(), c"x".as_ptr(), c"y".as_ptr(), 1, 1)
            },
            IAX_ERR_NULL
        );
        assert_eq!(
            unsafe { iax_station_nxdn_disconnect(ptr::null_mut()) },
            IAX_ERR_NULL
        );
        assert_eq!(
            unsafe { iax_station_nxdn_state(ptr::null_mut(), ptr::null_mut(), 0) },
            IAX_ERR_NULL
        );
    }

    /// A zero radio id or talkgroup is refused BEFORE any hardware is
    /// touched, so this holds with or without a dongle attached — and with
    /// or without the feature compiled in.
    #[test]
    fn a_zero_radio_id_or_talkgroup_is_refused() {
        let st = station();
        assert_eq!(
            unsafe {
                iax_station_connect_nxdn(st, c"127.0.0.1:41400".as_ptr(), c"N0CALL".as_ptr(), 0, 1)
            },
            IAX_ERR_NXDN
        );
        assert_eq!(
            unsafe {
                iax_station_connect_nxdn(st, c"127.0.0.1:41400".as_ptr(), c"N0CALL".as_ptr(), 1, 0)
            },
            IAX_ERR_NXDN
        );
        unsafe { iax_station_free(st) };
    }
}

/// Link to a DMR master's talkgroup and decode the audio on it (iax-d4f7).
///
/// `system` is a network SLUG — `tgif`, `brandmeister`, … — not a hostname:
/// each network has its own rules, and a near-miss that resolved to the wrong
/// one would put the operator on the wrong system under their own registered
/// ID, so an unknown slug is refused rather than guessed. `host`/`port` are
/// that network's master. `radio_id` is the station's radioid.net
/// registration, `talkgroup` the room and `timeslot` 1 or 2. DMR addresses
/// stations by NUMBER — a `DMRD` carries `srcId` and no callsign at all — so
/// `callsign` rides only in the login's config packet.
///
/// # The password
/// `password` is the master password. It is copied out of the caller's buffer
/// into an owned `String` at the top of this function, moved onward into the
/// link, spent on one login digest and dropped. Nothing on the station, in a
/// snapshot, in an error, in the state JSON or in a log ever holds it — see
/// [`iax_station_dmr_state`], whose document has no field it could occupy.
/// The caller's own buffer is the caller's to scrub.
///
/// DMR is HARDWARE-ONLY for the same reason D-Star, YSF and NXDN are — the
/// vocoder is AMBE+2 on a DVSI `ThumbDV`. Poll [`IaxState::dmr_available`] and
/// offer the affordance only when it is `true`, rather than calling this
/// speculatively.
///
/// **RECEIVE ONLY today.** There is no DMR transmit path: a key-down is
/// REFUSED, not queued, so a UI must not offer PTT while this link is live.
/// See `astar_console::dmr`'s Transmit section for why a refusal beats a key
/// that silently does nothing.
///
/// `system`, `host`, `callsign` and `password` are required (NULL/non-UTF-8 →
/// [`IAX_ERR_NULL`] / [`IAX_ERR_UTF8`]; a NULL password is a caller bug, not
/// an empty password). Returns [`IAX_OK`], [`IAX_ERR_ALREADY_CONNECTED`] (any
/// other network is live), [`IAX_ERR_DMR`] for an unknown or ungated network,
/// a zero/over-wide `radio_id`, an empty `callsign` or `password`, a zero
/// `talkgroup`, a `timeslot` that is not 1 or 2, or a login the master
/// refused, or [`IAX_ERR_PANIC`].
///
/// NOTE: this performs blocking work — a serial-port scan plus, per candidate
/// port and baud rate, an open and a multi-transaction dongle init, then a
/// socket bind and a multi-round-trip login to the master. It can take
/// several seconds. Call it off any UI thread.
#[allow(clippy::too_many_arguments)]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_connect_dmr(
    st: *mut IaxStation,
    system: *const c_char,
    host: *const c_char,
    port: u16,
    radio_id: u32,
    callsign: *const c_char,
    talkgroup: u32,
    timeslot: u8,
    password: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let system = match unsafe { req_str(system) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let host = match unsafe { req_str(host) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let callsign = match unsafe { req_str(callsign) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        // Copied here, once, and owned from here on: `Station::dmr_connect`
        // takes it BY VALUE precisely so there is one place its life ends —
        // its `Drop`, inside the facade. The borrow above is not held past
        // this line.
        let password = match unsafe { req_str(password) } {
            Ok(s) => s.to_string(),
            Err(c) => return c,
        };
        result_code(
            station,
            station.inner.dmr_connect(
                system, host, port, radio_id, callsign, talkgroup, timeslot, password,
            ),
        )
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// [`iax_station_test_dmr_login`]: the password is right.
pub const IAX_DMR_LOGIN_ACCEPTED: c_int = 0;
/// [`iax_station_test_dmr_login`]: the server refused the radio ID before
/// asking for a password.
pub const IAX_DMR_LOGIN_ID_REFUSED: c_int = 1;
/// [`iax_station_test_dmr_login`]: the server refused the password.
pub const IAX_DMR_LOGIN_PASSWORD_REFUSED: c_int = 2;
/// [`iax_station_test_dmr_login`]: the server never answered.
pub const IAX_DMR_LOGIN_NO_ANSWER: c_int = 3;
/// [`iax_station_test_dmr_login`]: the server said it is closing.
pub const IAX_DMR_LOGIN_CLOSED: c_int = 4;
/// [`iax_station_test_dmr_login`]: the host name did not resolve, or this
/// machine could not send to it.
pub const IAX_DMR_LOGIN_UNREACHABLE: c_int = 5;

/// The `IAX_DMR_LOGIN_*` code for `outcome`.
fn dmr_login_code(outcome: DmrLoginOutcome) -> c_int {
    match outcome {
        DmrLoginOutcome::Accepted => IAX_DMR_LOGIN_ACCEPTED,
        DmrLoginOutcome::IdRefused => IAX_DMR_LOGIN_ID_REFUSED,
        DmrLoginOutcome::PasswordRefused => IAX_DMR_LOGIN_PASSWORD_REFUSED,
        DmrLoginOutcome::NoAnswer => IAX_DMR_LOGIN_NO_ANSWER,
        DmrLoginOutcome::Closed => IAX_DMR_LOGIN_CLOSED,
        DmrLoginOutcome::Unreachable => IAX_DMR_LOGIN_UNREACHABLE,
    }
}

/// Test a DMR password WITHOUT linking: log in to the server at `host:port` as
/// `radio_id`, and leave as soon as it has accepted or refused the password.
/// The station is never linked there. Opens no audio and no vocoder, so it
/// works with no dongle attached.
///
/// `system`, `host`, `port`, `radio_id` and `password` are as in
/// [`iax_station_connect_dmr`], and refused for the same reasons, BrandMeister
/// included. `password` is copied for the length of this call and stored
/// nowhere; the caller's own buffer is the caller's to scrub.
///
/// Returns an outcome, one of the `IAX_DMR_LOGIN_*` values (all >= 0), or a
/// negative code when nothing was tested: [`IAX_ERR_DMR`] for an argument
/// refused or a library built without DMR, [`IAX_ERR_ALREADY_CONNECTED`] while
/// any call or link is live (one that has ended doesn't count, disconnected or
/// not), [`IAX_ERR_NULL`] / [`IAX_ERR_UTF8`] for a bad string, or
/// [`IAX_ERR_PANIC`].
///
/// NOTE: this blocks for a name lookup and then up to 8 seconds when the
/// server does not answer. Call it off any UI thread. A call started meanwhile
/// is not refused; the caller keeps the two apart.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_test_dmr_login(
    st: *mut IaxStation,
    system: *const c_char,
    host: *const c_char,
    port: u16,
    radio_id: u32,
    password: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let system = match unsafe { req_str(system) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let host = match unsafe { req_str(host) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        // Owned from here, and moved into the test, where its life ends.
        let password = match unsafe { req_str(password) } {
            Ok(s) => s.to_string(),
            Err(c) => return c,
        };
        match station
            .inner
            .test_dmr_login(system, host, port, radio_id, password)
        {
            Ok(outcome) => dmr_login_code(outcome),
            Err(e) => station.fail(&e),
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Disconnect the live DMR link, if any. Idempotent — a no-op while idle.
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`], or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_dmr_disconnect(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.dmr_disconnect();
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the live DMR link's state as JSON into the caller buffer `buf` of
/// `len` bytes (NUL-terminated, truncate-safe; same contract as
/// [`iax_station_nxdn_state`] — returns the byte length the full JSON needs,
/// excluding the NUL, so a `len == 0` call is a sizing query).
///
/// ```json
/// {"link":"linked","failure":null,"last_heard":"4242","last_heard_id":4242,
///  "talkgroup":31313,"timeslot":2,"frames_rx":97,"receiving":true,
///  "backend":"thumbdv","ptt":false,"rx_db":-31.2}
/// ```
///
/// `link` is one of `idle`/`logging_in`/`authenticating`/`configuring`/
/// `linked`/`closing`/`failed` — a homebrew login is a conversation, and an
/// operator watching it stall is owed which round trip stalled.
///
/// `failure` says where a failed link failed — `login`/`auth`/`config`/
/// `session`/`closed`/`timeout` — and is `null` while it has not. "Your
/// password is wrong" (`auth`) and "your ID is not allowed here" (`login`) are
/// the two an operator can act on; show it.
///
/// `last_heard` is a NUMBER rendered as a string, not a callsign: a `DMRD`
/// datagram carries `srcId` and no callsign at all, so identifying the sender
/// is a directory lookup astar does not hold. `last_heard_id` is that same id
/// unformatted, for a caller that has a directory. Both PERSIST past
/// end-of-transmission — they are "most recently heard", not "currently
/// transmitting". `receiving` is the one that says whether a transmission is
/// in progress, and `frames_rx` is a liveness counter: a link that is up and
/// silent and one that is receiving look identical from `link` alone.
///
/// `timeslot` is the slot NUMBER, 1 or 2 (the engine's own `ts1`/`ts2` label
/// is not what an operator reads).
///
/// `ptt` is always `false`: DMR is receive-only today and a key is refused.
///
/// Every field is credential-free: numbers, counters and a level. There is no
/// password field, and `iax_station_connect_dmr`'s never reaches here.
///
/// Writes `{}` when no link is active or the `dmr` feature isn't compiled in.
/// Returns [`IAX_ERR_NULL`] if `st` is NULL, or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_dmr_state(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let json = dmr_state_json(station);
        unsafe { fill_buf(&json, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Render the live DMR link's state as JSON, or `"{}"` when there is none.
/// Split out of [`iax_station_dmr_state`] so it is reachable from tests
/// without an FFI buffer dance.
fn dmr_state_json(station: &IaxStation) -> String {
    #[cfg(feature = "dmr")]
    {
        let Some(s) = station.inner.dmr_state() else {
            return "{}".to_string();
        };
        dmr_snapshot_json(&s).to_string()
    }
    #[cfg(not(feature = "dmr"))]
    {
        let _ = station;
        "{}".to_string()
    }
}

/// The document one snapshot renders as.
///
/// Split from [`dmr_state_json`] so a test can render a snapshot it built
/// itself: without a link the function above returns `{}`, and a promise about
/// the fields of a document that has none is no promise at all.
#[cfg(feature = "dmr")]
fn dmr_snapshot_json(s: &astar_station::DmrSnapshot) -> serde_json::Value {
    // The engine names the slot `ts1`/`ts2`; the number is what an operator
    // reads and what the Swift binding types. An unrecognised label would be a
    // new engine variant rather than a slot, and 0 says "not 1 or 2" instead
    // of guessing one a caller might act on.
    let timeslot: u8 = s
        .timeslot
        .strip_prefix("ts")
        .and_then(|n| n.parse().ok())
        .unwrap_or(0);
    // Built through serde_json rather than `format!` for the same reason the
    // YSF and NXDN renderers are: `last_heard` is attacker-supplied — it is
    // derived from whatever the transmitting station put on the wire — so a
    // quote or backslash in it must not be able to break out of the string.
    serde_json::json!({
        "link": s.link_state,
        "failure": s.failure,
        "last_heard": s.last_heard,
        "last_heard_id": s.last_heard_id,
        "talkgroup": s.talkgroup,
        "timeslot": timeslot,
        "frames_rx": s.frames_rx,
        "receiving": s.receiving,
        "backend": s.backend,
        "ptt": s.ptt,
        "rx_db": s.rx_dbfs,
    })
}

// ---------------------------------------------------------------------------
// P25 Phase 1 (receive only)
// ---------------------------------------------------------------------------

/// `1` when this library was built with P25 Phase 1 receive (its `p25`
/// feature, which carries the software IMBE vocoder), `0` when not. P25 needs
/// no hardware, so this is also what [`IaxState::p25_available`] reports.
#[unsafe(no_mangle)]
pub extern "C" fn astar_p25_compiled() -> c_int {
    c_int::from(astar_station::p25_compiled())
}

/// [`astar_networks_compiled`]: M17.
pub const ASTAR_NET_M17: u32 = 1 << 0;
/// [`astar_networks_compiled`]: D-Star (the network itself, not a dongle).
pub const ASTAR_NET_DSTAR: u32 = 1 << 1;
/// [`astar_networks_compiled`]: System Fusion.
pub const ASTAR_NET_YSF: u32 = 1 << 2;
/// [`astar_networks_compiled`]: NXDN.
pub const ASTAR_NET_NXDN: u32 = 1 << 3;
/// [`astar_networks_compiled`]: DMR.
pub const ASTAR_NET_DMR: u32 = 1 << 4;
/// [`astar_networks_compiled`]: P25 Phase 1.
pub const ASTAR_NET_P25: u32 = 1 << 5;
/// [`astar_networks_compiled`]: `EchoLink`.
pub const ASTAR_NET_ECHOLINK: u32 = 1 << 6;

/// The networks this library was built with, one `ASTAR_NET_*` bit each,
/// whatever hardware is attached. `AllStarLink` is always present and has no
/// bit.
#[unsafe(no_mangle)]
pub extern "C" fn astar_networks_compiled() -> u32 {
    let mut bits = 0;
    for (on, bit) in [
        (cfg!(feature = "m17"), ASTAR_NET_M17),
        (cfg!(feature = "dstar"), ASTAR_NET_DSTAR),
        (cfg!(feature = "ysf"), ASTAR_NET_YSF),
        (cfg!(feature = "nxdn"), ASTAR_NET_NXDN),
        (cfg!(feature = "dmr"), ASTAR_NET_DMR),
        (cfg!(feature = "p25"), ASTAR_NET_P25),
        (cfg!(feature = "echolink"), ASTAR_NET_ECHOLINK),
    ] {
        if on {
            bits |= bit;
        }
    }
    bits
}

/// Link to a `P25Reflector` and decode the audio on it (P25 Phase 1).
///
/// `host` is `host[:port]` (an IPv6 literal in brackets); a bare host gets
/// the `P25Reflector` default port, 41000. `callsign` is this station's own,
/// 1–10 printable ASCII characters, sent in the poll. There is no talkgroup
/// argument: a `P25Reflector` is one talkgroup and its poll carries none, so
/// there is nothing to send.
///
/// No dongle: P25's vocoder is the software IMBE decoder, so this never opens
/// a serial port or probes a `ThumbDV`. Encrypted calls are muted, never
/// decrypted.
///
/// **RECEIVE ONLY.** A key-down is REFUSED with [`IAX_ERR_P25`], not queued,
/// so a UI must not offer PTT while this link is live.
///
/// `host` and `callsign` are required (NULL/non-UTF-8 → [`IAX_ERR_NULL`] /
/// [`IAX_ERR_UTF8`]). Returns [`IAX_OK`], [`IAX_ERR_ALREADY_CONNECTED`] (any
/// other network is live), [`IAX_ERR_P25`] (read `iax_station_last_error`),
/// or [`IAX_ERR_PANIC`].
///
/// NOTE: this resolves `host` and binds a socket, so it can block on DNS.
/// Call it off any UI thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_connect_p25(
    st: *mut IaxStation,
    host: *const c_char,
    callsign: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let host = match unsafe { req_str(host) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let callsign = match unsafe { req_str(callsign) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        result_code(station, station.inner.p25_connect(host, callsign))
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Disconnect the live P25 link, if any, including one that ended `failed`.
/// Idempotent — a no-op while idle. Returns [`IAX_OK`], [`IAX_ERR_NULL`], or
/// [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_p25_disconnect(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        station.inner.p25_disconnect();
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write the live P25 link's state as JSON into the caller buffer `buf` of
/// `len` bytes (NUL-terminated, truncate-safe; same contract as
/// [`iax_station_dstar_state`] — returns the byte length the full JSON needs,
/// excluding the NUL, so a `len == 0` call is a sizing query).
///
/// ```json
/// {"link":"linked","reflector":"p25.example.net:41000","last_heard":"1234567",
///  "last_heard_id":1234567,"talkgroup":10200,"frames_rx":36,"receiving":true,
///  "encrypted":false,"backend":"software","vocoder_notice":null,
///  "ptt":false,"rx_db":-18.5}
/// ```
///
/// `vocoder_notice` is a sentence when the chosen vocoder could not be used
/// and the link fell back to OP25, otherwise `null`.
///
/// `link` is one of `idle`/`linking`/`linked`/`unlinking`/`failed`. A link
/// that heard nothing for 120 s, or hit a receive error, stays `failed` until
/// [`iax_station_p25_disconnect`], so a UI can say the link was lost.
///
/// `last_heard` is the talker's radio ID rendered as a string (P25 voice
/// carries no callsign); `last_heard_id` is the same number. `talkgroup` is
/// read from the traffic and is a label only. Both persist past the end of a
/// transmission; `receiving` says whether one is in progress. `encrypted` is
/// `true` while the call in progress is encrypted: it is muted, and astar
/// never decrypts. `ptt` is always `false`.
///
/// Writes `{}` when no link is active or the `p25` feature isn't compiled in.
/// Returns [`IAX_ERR_NULL`] if `st` is NULL, or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_p25_state(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let json = p25_state_json(station);
        unsafe { fill_buf(&json, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Render the live P25 link's state as JSON, or `"{}"` when there is none.
fn p25_state_json(station: &IaxStation) -> String {
    #[cfg(feature = "p25")]
    {
        let Some(s) = station.inner.p25_state() else {
            return "{}".to_string();
        };
        p25_snapshot_json(&s).to_string()
    }
    #[cfg(not(feature = "p25"))]
    {
        let _ = station;
        "{}".to_string()
    }
}

/// The document one snapshot renders as. Split out so a test can render a
/// snapshot it built itself. Built through `serde_json`, not `format!`: the
/// reflector string and the talker come from outside, and a quote or
/// backslash in them must not break out of a string.
#[cfg(feature = "p25")]
fn p25_snapshot_json(s: &astar_station::P25Snapshot) -> serde_json::Value {
    serde_json::json!({
        "link": s.link_state,
        "reflector": s.reflector,
        "last_heard": s.last_heard,
        "last_heard_id": s.last_heard_id,
        "talkgroup": s.talkgroup,
        "frames_rx": s.frames_rx,
        "receiving": s.receiving,
        "encrypted": s.encrypted,
        "backend": s.backend,
        "vocoder_notice": s.vocoder_notice,
        "ptt": s.ptt,
        "rx_db": s.rx_dbfs,
    })
}

#[cfg(test)]
mod p25_tests {
    //! Offline coverage of the P25 entry points: the no-link document, the
    //! error code's identity, the NULL guards and the compiled flag. No
    //! socket is opened.
    use super::*;
    use std::ptr;

    fn station() -> *mut IaxStation {
        let cfg = IaxConfig {
            input: ptr::null(),
            output: ptr::null(),
            portal_user: ptr::null(),
            portal_pass: ptr::null(),
            portal_node: ptr::null(),
            secret: ptr::null(),
            codec_policy: ptr::null(),
            app_client_id: ptr::null(),
            portal_auth: 0,
        };
        let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
        assert!(!st.is_null());
        st
    }

    #[test]
    fn p25_state_json_is_empty_without_a_link() {
        let st = station();
        assert_eq!(p25_state_json(unsafe { &*st }), "{}");
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn p25_has_its_own_error_code_and_text() {
        assert_eq!(IAX_ERR_P25, -28);
        assert_ne!(IAX_ERR_P25, IAX_ERR_PTT_LATCHED);
        assert_eq!(err_code(&StationError::P25("x".into())), IAX_ERR_P25);
        let text = unsafe { std::ffi::CStr::from_ptr(iax_error_text(IAX_ERR_P25)) };
        assert_eq!(text.to_str().expect("utf8"), "p25 error");
    }

    #[test]
    fn a_null_station_is_refused_by_every_p25_entry_point() {
        assert_eq!(
            unsafe { iax_station_connect_p25(ptr::null_mut(), c"x".as_ptr(), c"y".as_ptr()) },
            IAX_ERR_NULL
        );
        assert_eq!(
            unsafe { iax_station_p25_disconnect(ptr::null_mut()) },
            IAX_ERR_NULL
        );
        assert_eq!(
            unsafe { iax_station_p25_state(ptr::null_mut(), ptr::null_mut(), 0) },
            IAX_ERR_NULL
        );
    }

    #[test]
    fn null_arguments_and_bad_callsigns_are_refused() {
        let st = station();
        assert_eq!(
            unsafe { iax_station_connect_p25(st, ptr::null(), c"N0CALL".as_ptr()) },
            IAX_ERR_NULL
        );
        assert_eq!(
            unsafe { iax_station_connect_p25(st, c"127.0.0.1".as_ptr(), ptr::null()) },
            IAX_ERR_NULL
        );
        assert_eq!(
            unsafe { iax_station_connect_p25(st, c"127.0.0.1".as_ptr(), c"".as_ptr()) },
            IAX_ERR_P25
        );
        assert_eq!(
            unsafe { iax_station_connect_p25(st, c"".as_ptr(), c"N0CALL".as_ptr()) },
            IAX_ERR_P25
        );
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn p25_compiled_matches_the_build() {
        assert_eq!(astar_p25_compiled(), c_int::from(cfg!(feature = "p25")));
    }

    #[test]
    fn the_snapshot_carries_the_p25_flags() {
        let st = station();
        let s = unsafe { (*st).inner.snapshot() };
        assert_eq!(s.p25_available, cfg!(feature = "p25"));
        assert!(!s.p25_active);
        unsafe { iax_station_free(st) };
    }

    #[cfg(feature = "p25")]
    #[test]
    fn the_state_json_escapes_and_carries_every_key() {
        let snap = astar_station::P25Snapshot {
            link_state: "failed",
            reflector: "a\"b\\c:41000".into(),
            last_heard: Some("1234567".into()),
            last_heard_id: Some(1_234_567),
            talkgroup: Some(10_200),
            frames_rx: 36,
            receiving: true,
            encrypted: true,
            backend: Some("software"),
            vocoder_notice: None,
            ptt: false,
            tx_dbfs: -60.0,
            rx_dbfs: -18.5,
        };
        let text = p25_snapshot_json(&snap).to_string();
        let v: serde_json::Value = serde_json::from_str(&text).expect("valid JSON");
        for key in [
            "link",
            "reflector",
            "last_heard",
            "last_heard_id",
            "talkgroup",
            "frames_rx",
            "receiving",
            "encrypted",
            "backend",
            "vocoder_notice",
            "ptt",
            "rx_db",
        ] {
            assert!(v.get(key).is_some(), "missing {key} in {text}");
        }
        assert_eq!(v["link"], "failed");
        assert_eq!(v["reflector"], "a\"b\\c:41000");
        assert_eq!(v["last_heard_id"], 1_234_567);
        assert_eq!(v["talkgroup"], 10_200);
        assert_eq!(v["encrypted"], true);
        assert_eq!(v["backend"], "software");
    }
}

// ---------------------------------------------------------------------------
// EchoLink (calling out only)
// ---------------------------------------------------------------------------

/// The sentence the `EchoLink` entry points leave in
/// `iax_station_last_error` in a build without this library's `echolink`
/// feature.
const ECHOLINK_NOT_COMPILED: &str = "echolink support not compiled in";

/// `Some(IAX_ERR_ECHOLINK)`, with the last error set, when this library was
/// built without its `echolink` feature; `None` when it has it.
///
/// Every `EchoLink` action entry point asks this first, before it reads a
/// single argument. Cargo unifies features: astar-station takes `echolink`
/// from its own defaults, so a build of this library without the feature
/// would otherwise still log in and place calls through the facade while
/// [`IaxState::echolink_available`] said `false` and the state document
/// stayed `{}`. Off means off, all the way down — the password is not even
/// copied.
fn echolink_gate(station: &IaxStation) -> Option<c_int> {
    if cfg!(feature = "echolink") {
        None
    } else {
        Some(station.fail(&StationError::EchoLink(ECHOLINK_NOT_COMPILED.into())))
    }
}

/// Start logging in to the `EchoLink` directory as `callsign`.
///
/// `servers` is a newline-separated list of directory servers, tried in turn
/// (`IP`, `IP:port`, `name` or `name:port`; blank lines are skipped). This
/// library names no server of its own: the caller supplies the list.
///
/// Returns at once; the login runs on its own thread. Poll
/// [`iax_station_echolink_state`] to see it finish or fail, and
/// [`IaxState::echolink_logged_in`] for the flag alone. The location last
/// given to [`iax_station_echolink_set_location`] goes out beside the
/// callsign. A login already running is replaced.
///
/// # The password
/// `password` is copied out of the caller's buffer into an owned `String` at
/// the top of this function and moved into the engine, which zeroes it when
/// it is dropped. Nothing on the station, in a snapshot, in an error, in the
/// state JSON or in a log ever holds it. The caller's own buffer is the
/// caller's to scrub.
///
/// All three strings are required (NULL/non-UTF-8 → [`IAX_ERR_NULL`] /
/// [`IAX_ERR_UTF8`]; a NULL password is a caller bug, not an empty password).
/// Returns [`IAX_OK`], [`IAX_ERR_ECHOLINK`] for an empty callsign, an empty
/// password, no non-empty server, or the `echolink` feature not being
/// compiled in (all checked before anything starts, so a running login
/// stands), or [`IAX_ERR_PANIC`].
///
/// In a build without this library's `echolink` feature, this and every
/// other `EchoLink` action entry point returns [`IAX_ERR_ECHOLINK`] before
/// reading any argument but `st`, with "echolink support not compiled in" in
/// `iax_station_last_error` — so there a NULL string reports
/// [`IAX_ERR_ECHOLINK`], not [`IAX_ERR_NULL`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_echolink_login(
    st: *mut IaxStation,
    callsign: *const c_char,
    password: *const c_char,
    servers: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        if let Some(code) = echolink_gate(station) {
            return code;
        }
        let callsign = match unsafe { req_str(callsign) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        let servers: Vec<String> = match unsafe { req_str(servers) } {
            Ok(s) => s.lines().map(str::to_owned).collect(),
            Err(c) => return c,
        };
        // Copied here, once, and owned from here on: `echolink_login` takes
        // it BY VALUE and wraps it in `Zeroizing` before anything else. The
        // borrow is not held past this line.
        let password = match unsafe { req_str(password) } {
            Ok(s) => s.to_string(),
            Err(c) => return c,
        };
        result_code(
            station,
            station.inner.echolink_login(callsign, password, &servers),
        )
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Hang up any `EchoLink` call and every station on the node's `EchoLink`
/// leg, then log off the directory. A no-op when not logged in.
///
/// NOTE: the logoff waits on any directory exchange already in flight, so
/// this can block for over a minute at worst. Call it off any UI thread.
/// Returns [`IAX_OK`], [`IAX_ERR_NULL`], [`IAX_ERR_ECHOLINK`] when the
/// `echolink` feature isn't compiled in, or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_echolink_logout(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        if let Some(code) = echolink_gate(station) {
            return code;
        }
        station.inner.echolink_logout();
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Call an `EchoLink` station, named by node number or callsign as the
/// directory lists it, over the station's selected audio devices. Calling
/// out is always a person's action; nothing calls this on its own.
///
/// Returns as soon as the first SDES is out; the answer shows in
/// [`iax_station_echolink_state`]'s `link` and in
/// [`IaxState::echolink_active`].
///
/// `target` is required (NULL/non-UTF-8 → [`IAX_ERR_NULL`] /
/// [`IAX_ERR_UTF8`]). Returns [`IAX_OK`], [`IAX_ERR_ECHOLINK`] for an empty
/// target, when not logged in, when no listed station matches, when the UDP
/// ports cannot be opened, or when the feature isn't compiled in;
/// [`IAX_ERR_ALREADY_CONNECTED`] while any other network, another `EchoLink`
/// call or the node's `EchoLink` leg holds the station; [`IAX_ERR_AUDIO`]
/// when the output device cannot be opened; or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_echolink_connect(
    st: *mut IaxStation,
    target: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        if let Some(code) = echolink_gate(station) {
            return code;
        }
        let target = match unsafe { req_str(target) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        result_code(station, station.inner.echolink_connect(target))
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Hang up the `EchoLink` call, if any; the directory login stays up.
/// Idempotent. Returns [`IAX_OK`], [`IAX_ERR_NULL`], [`IAX_ERR_ECHOLINK`]
/// when the `echolink` feature isn't compiled in, or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_echolink_disconnect(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        if let Some(code) = echolink_gate(station) {
            return code;
        }
        station.inner.echolink_disconnect();
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Ask the `EchoLink` directory for a fresh station list now, rather than at
/// the next 600 s refresh. The new list shows in
/// [`iax_station_echolink_stations`] once it arrives.
///
/// Returns `1` when a fresh list was asked for, and `0` ([`IAX_OK`]) when
/// nothing was asked because the last list came less than 30 s ago: the
/// caller says "try again in a moment". Otherwise [`IAX_ERR_NULL`],
/// [`IAX_ERR_ECHOLINK`] when not logged in or when the `echolink` feature
/// isn't compiled in, or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_echolink_refresh_list(st: *mut IaxStation) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        if let Some(code) = echolink_gate(station) {
            return code;
        }
        match station.inner.echolink_refresh_list() {
            Ok(true) => 1,
            Ok(false) => IAX_OK,
            Err(e) => station.fail(&e),
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Send one line of text chat to the station on the `EchoLink` call.
///
/// `text` is required (NULL/non-UTF-8 → [`IAX_ERR_NULL`] / [`IAX_ERR_UTF8`]).
/// Returns [`IAX_OK`], [`IAX_ERR_NOT_CONNECTED`] with no call in hand
/// (checked first), [`IAX_ERR_ECHOLINK`] for an empty or all-blank line or
/// when the feature isn't compiled in, or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_echolink_send_chat(
    st: *mut IaxStation,
    text: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        if let Some(code) = echolink_gate(station) {
            return code;
        }
        let text = match unsafe { req_str(text) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        result_code(station, station.inner.echolink_send_chat(text))
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Set the location text other stations see beside the callsign. It may
/// come before a login, which then carries it; while logged in it goes out
/// with the next status refresh.
///
/// `text` is required (NULL/non-UTF-8 → [`IAX_ERR_NULL`] / [`IAX_ERR_UTF8`]).
/// Returns [`IAX_OK`], [`IAX_ERR_ECHOLINK`] when the `echolink` feature
/// isn't compiled in, or [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_echolink_set_location(
    st: *mut IaxStation,
    text: *const c_char,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        if let Some(code) = echolink_gate(station) {
            return code;
        }
        let text = match unsafe { req_str(text) } {
            Ok(s) => s,
            Err(c) => return c,
        };
        station.inner.echolink_set_location(text);
        IAX_OK
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Write where the `EchoLink` login and call stand, as JSON, into the caller
/// buffer `buf` of `len` bytes (NUL-terminated, truncate-safe; returns the
/// byte length the full JSON needs, excluding the NUL, so a `len == 0` call
/// is a sizing query).
///
/// Logged in, with a call in hand:
///
/// ```json
/// {"login":"logged_in","retrying":false,"callsign":"KX7ABC","error":null,
///  "link":"connected","peer":"W1AW","node":1234,"ptt":false,
///  "receiving":true,"info":"Newington",
///  "chat":[{"from":"W1AW","text":"hi","mine":false}],"notice":null}
/// ```
///
/// `login` is one of `logged_out`/`logging_in`/`logged_in`/`failed`. A
/// failed login carries its sentence in `error`, for the status line:
/// `{"login":"failed","retrying":false,"callsign":"KX7ABC","error":"EchoLink
/// said the password is wrong"}`. `error` is `null` otherwise. `retrying` is
/// `true` while the login is backing off after no server answered and will
/// try again by itself (`logging_in`, or `failed` with the "couldn't reach"
/// sentence); it is `false` for a refusal, which only a new login can get
/// past, and while logged in or out.
///
/// The call fields (`link` through `chat`) are present only while a call is
/// in hand. `link` is one of `connecting`/`connected`/`closed`. `ptt` is the
/// key as the link applied it. `receiving` is true while the far end is
/// talking. `info` is the far station's information text, `null` until it
/// sends one. `chat` is the call's text chat, oldest first; `mine` marks a
/// line this station sent. `notice` is a plain sentence saying why the link
/// stopped transmitting on its own (the 10-minute transmit cap), `null`
/// otherwise; the next over clears it.
///
/// `peer`, `info` and every chat line come from the far station, so the
/// document is built with `serde_json`: a quote or brace in them stays inside
/// its string. There is no password field, and the login's never reaches
/// here.
///
/// Writes `{}` when logged out with no error, and always without the
/// `echolink` feature. Returns [`IAX_ERR_NULL`] if `st` is NULL, or
/// [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_echolink_state(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        let json = echolink_state_json(station);
        unsafe { fill_buf(&json, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Render the `EchoLink` state as JSON, or `"{}"` when there is none. Split
/// out of [`iax_station_echolink_state`] so tests can reach it without an
/// FFI buffer.
fn echolink_state_json(station: &IaxStation) -> String {
    #[cfg(feature = "echolink")]
    {
        station
            .inner
            .echolink_state()
            .map_or_else(|| "{}".to_string(), |s| echolink_doc(&s).to_string())
    }
    #[cfg(not(feature = "echolink"))]
    {
        let _ = station;
        "{}".to_string()
    }
}

/// The document one `EchoLink` state renders as. Split from
/// [`echolink_state_json`] so a test can render a state it built itself: a
/// station that has never logged in renders `{}`.
#[cfg(feature = "echolink")]
fn echolink_doc(s: &astar_station::EchoLinkState) -> serde_json::Value {
    use astar_station::{CallLink, LoginState};
    let login = match s.login.state {
        LoginState::LoggedOut => "logged_out",
        LoginState::LoggingIn => "logging_in",
        LoginState::LoggedIn => "logged_in",
        LoginState::Failed => "failed",
    };
    let mut doc = serde_json::json!({
        "login": login,
        "retrying": s.login.retrying,
        "callsign": s.login.callsign,
        "error": s.login.error,
    });
    if let (Some(call), Some(object)) = (&s.call, doc.as_object_mut()) {
        let link = match call.link {
            CallLink::Connecting => "connecting",
            CallLink::Connected => "connected",
            CallLink::Closed => "closed",
        };
        let chat: Vec<serde_json::Value> = call
            .chat
            .iter()
            .map(|line| {
                serde_json::json!({
                    "from": line.from,
                    "text": line.text,
                    "mine": line.mine,
                })
            })
            .collect();
        object.insert("link".into(), link.into());
        object.insert("peer".into(), call.peer.clone().into());
        object.insert("node".into(), call.node.into());
        object.insert("ptt".into(), call.ptt.into());
        object.insert("receiving".into(), call.receiving.into());
        object.insert("info".into(), call.info.clone().into());
        object.insert("chat".into(), chat.into());
        object.insert("notice".into(), call.notice.clone().into());
    }
    doc
}

/// Write the `EchoLink` directory's latest station list as a JSON array into
/// the caller buffer `buf` of `len` bytes (same buffer contract as
/// [`iax_station_echolink_state`]):
///
/// ```json
/// [{"call":"W1AW","description":"Newington","node":1234,
///   "kind":"user","status":"online"}]
/// ```
///
/// `kind` is one of `user`/`link`/`repeater`/`conference`; `status` is one of
/// `online`/`busy`/`unknown`. No station's IP address is in it: the engine
/// keeps those to itself.
///
/// Writes `[]` when not logged in, before the first list arrives, and without
/// the `echolink` feature. Returns [`IAX_ERR_NULL`] if `st` is NULL, or
/// [`IAX_ERR_PANIC`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_station_echolink_stations(
    st: *mut IaxStation,
    buf: *mut c_char,
    len: usize,
) -> c_int {
    if st.is_null() {
        return IAX_ERR_NULL;
    }
    let station = unsafe { &*st };
    catch_unwind(AssertUnwindSafe(|| {
        // Off in this library means an empty list, whatever the facade
        // below was built with (see `echolink_gate`).
        let stations = if cfg!(feature = "echolink") {
            station.inner.echolink_stations()
        } else {
            Vec::new()
        };
        let json = echolink_stations_doc(&stations).to_string();
        unsafe { fill_buf(&json, buf, len) }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// The array a station list renders as. The directory's descriptions are
/// free text anyone can set, so this goes through `serde_json` too.
fn echolink_stations_doc(stations: &[astar_station::EchoLinkStationInfo]) -> serde_json::Value {
    stations
        .iter()
        .map(|e| {
            serde_json::json!({
                "call": e.call,
                "description": e.description,
                "node": e.node,
                "kind": e.kind,
                "status": e.status,
            })
        })
        .collect()
}

#[cfg(test)]
mod dmr_tests {
    //! Offline coverage of the DMR entry points (iax-d4f7): the no-link
    //! document, the error code's identity, the NULL guards — including a
    //! NULL password — and the promise that no state field could ever carry
    //! the master password. No socket, no dongle, no master.
    use super::*;
    use std::ptr;

    /// A station built with every config string unset — the same helper the
    /// NXDN tests above use, repeated rather than shared so each network's
    /// block stays readable on its own.
    fn station() -> *mut IaxStation {
        let cfg = IaxConfig {
            input: ptr::null(),
            output: ptr::null(),
            portal_user: ptr::null(),
            portal_pass: ptr::null(),
            portal_node: ptr::null(),
            secret: ptr::null(),
            codec_policy: ptr::null(),
            app_client_id: ptr::null(),
            portal_auth: 0,
        };
        let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
        assert!(!st.is_null());
        st
    }

    #[test]
    fn dmr_state_json_is_empty_without_a_link() {
        let st = station();
        assert_eq!(dmr_state_json(unsafe { &*st }), "{}");
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn dmr_has_its_own_error_code_and_text() {
        // iax_error_text returns a static string per code — the engine's
        // classification does not cross the ABI, so the app writes its own
        // message. See docs/design/adding-a-network.md.
        assert_eq!(IAX_ERR_DMR, -22);
        assert_ne!(IAX_ERR_DMR, IAX_ERR_NXDN);
        let text = unsafe { std::ffi::CStr::from_ptr(iax_error_text(IAX_ERR_DMR)) };
        assert_eq!(text.to_str().expect("utf8"), "dmr error");
    }

    #[test]
    fn record_error_code_and_text() {
        // -24 belongs to work/echolink; recording takes -23.
        assert_eq!(IAX_ERR_RECORD, -23);
        assert_ne!(IAX_ERR_RECORD, IAX_ERR_DMR);
        let text = unsafe { std::ffi::CStr::from_ptr(iax_error_text(IAX_ERR_RECORD)) };
        assert_eq!(text.to_str().expect("utf8"), "recording error");
        assert_eq!(
            err_code(&StationError::Record("already recording".into())),
            IAX_ERR_RECORD
        );
    }

    #[test]
    fn a_null_station_or_a_null_password_is_refused() {
        // A null password is not an empty password: it is a caller bug, and
        // reading it would be a segfault in somebody's menu bar.
        assert_eq!(
            unsafe {
                iax_station_connect_dmr(
                    ptr::null_mut(),
                    c"tgif".as_ptr(),
                    c"h".as_ptr(),
                    1,
                    1,
                    c"K".as_ptr(),
                    1,
                    2,
                    c"p".as_ptr(),
                )
            },
            IAX_ERR_NULL
        );
        let st = station();
        assert_eq!(
            unsafe {
                iax_station_connect_dmr(
                    st,
                    c"tgif".as_ptr(),
                    c"h".as_ptr(),
                    1,
                    1,
                    c"K".as_ptr(),
                    1,
                    2,
                    ptr::null(),
                )
            },
            IAX_ERR_NULL
        );
        assert_eq!(
            unsafe { iax_station_dmr_disconnect(ptr::null_mut()) },
            IAX_ERR_NULL
        );
        assert_eq!(
            unsafe { iax_station_dmr_state(ptr::null_mut(), ptr::null_mut(), 0) },
            IAX_ERR_NULL
        );
        unsafe { iax_station_free(st) };
    }

    /// A snapshot with every field populated, so the assertions below are
    /// about a real document rather than the `{}` an idle station renders.
    ///
    /// `last_heard` carries the quote-and-backslash payload on purpose: it is
    /// the one attacker-supplied field here — a talker's id as it came off the
    /// wire — and the renderer's whole reason for going through `serde_json`
    /// instead of `format!` is that it cannot break out of the string.
    #[cfg(feature = "dmr")]
    fn populated_snapshot() -> astar_station::DmrSnapshot {
        astar_station::DmrSnapshot {
            link_state: "linked",
            failure: None,
            last_heard: Some("4242\" , \"password\": \"hunter2".to_string()),
            last_heard_id: Some(4242),
            talkgroup: 31_313,
            timeslot: "ts2",
            frames_rx: 97,
            receiving: true,
            backend: Some("thumbdv"),
            ptt: false,
            tx_dbfs: -60.0,
            rx_dbfs: -31.2,
        }
    }

    #[test]
    fn the_state_json_has_no_field_that_could_hold_a_secret() {
        // The ABI is the widest surface a secret could escape through and the
        // hardest to audit later. There is no password field, and this test
        // is the thing that notices if one is ever added.
        //
        // Asserted against a POPULATED snapshot: the no-link document is
        // `{}`, and "`{}` contains no password" is a promise about nothing.
        // The idle case is covered separately, by
        // `dmr_state_json_is_empty_without_a_link`.
        #[cfg(feature = "dmr")]
        {
            let value = dmr_snapshot_json(&populated_snapshot());
            let object = value.as_object().expect("a JSON object");
            assert!(!object.is_empty(), "the fixture must render fields");
            for name in object.keys() {
                let lowered = name.to_ascii_lowercase();
                for forbidden in ["password", "passphrase", "secret", "pass", "salt", "digest"] {
                    assert!(
                        !lowered.contains(forbidden),
                        "the DMR state JSON has a field named {name:?}"
                    );
                }
            }
            // And the one field a talker controls cannot smuggle a key in by
            // being quoted out of: it stays one JSON string, whatever is in
            // it.
            assert_eq!(
                object.get("last_heard").and_then(serde_json::Value::as_str),
                populated_snapshot().last_heard.as_deref()
            );
        }
        // The rendered document itself, through the same path the ABI uses.
        let st = station();
        let json = dmr_state_json(unsafe { &*st });
        for forbidden in ["password", "passphrase", "secret", "pass"] {
            assert!(
                !json.contains(forbidden),
                "the DMR state JSON names {forbidden}"
            );
        }
        unsafe { iax_station_free(st) };
    }

    /// An empty system is refused before a socket or a dongle is touched, so
    /// this holds with or without hardware — and with or without the feature
    /// compiled in.
    ///
    /// Empty rather than `not-a-network`, which is what this asked before:
    /// an unrecognised system is now DIALED (a directory row's `system` names
    /// a server, and 111 of the feed's do not match any family slug), so a
    /// nonsense one here would reach the dongle probe — and on a machine with
    /// a `ThumbDV` attached, seize it.
    #[test]
    fn an_empty_system_is_refused_with_the_dmr_code() {
        let st = station();
        assert_eq!(
            unsafe {
                iax_station_connect_dmr(
                    st,
                    c"".as_ptr(),
                    c"127.0.0.1".as_ptr(),
                    62031,
                    1_234_567,
                    c"N0CALL".as_ptr(),
                    31313,
                    2,
                    c"secret".as_ptr(),
                )
            },
            IAX_ERR_DMR
        );
        unsafe { iax_station_free(st) };
    }
}

#[cfg(test)]
#[cfg(feature = "echolink")]
mod echolink_tests {
    //! The `EchoLink` state renderer, driven with states built here: a fresh
    //! station is logged out and renders `{}`, so the documents a login and
    //! a call produce can only be checked by building their states by hand.
    //! Nothing here opens a socket.
    use super::*;
    use astar_station::{CallLink, ChatLine, EchoLinkCallState, LoginState, PresenceSnapshot};

    fn logged_in_with_a_call(chat_text: &str) -> astar_station::EchoLinkState {
        astar_station::EchoLinkState {
            login: PresenceSnapshot {
                state: LoginState::LoggedIn,
                callsign: "KX7ABC".into(),
                error: None,
                retrying: false,
                stations_age: None,
            },
            call: Some(EchoLinkCallState {
                link: CallLink::Connected,
                peer: "W1AW".into(),
                node: 1234,
                ptt: false,
                receiving: true,
                info: Some("Newington".into()),
                chat: vec![ChatLine {
                    from: "W1AW".into(),
                    text: chat_text.into(),
                    mine: false,
                }],
                notice: None,
            }),
        }
    }

    #[test]
    fn echolink_state_json_carries_the_transmit_cap_notice() {
        let mut state = logged_in_with_a_call("hi");
        let doc = echolink_doc(&state);
        assert_eq!(doc["notice"], serde_json::Value::Null);
        if let Some(call) = state.call.as_mut() {
            call.notice = Some(astar_station::ECHOLINK_TX_CAP_NOTICE.into());
        }
        let doc = echolink_doc(&state);
        assert_eq!(doc["notice"], astar_station::ECHOLINK_TX_CAP_NOTICE);
    }

    #[test]
    fn echolink_state_json_escapes_attacker_text() {
        // Chat text comes from whoever is on the far end. A quote and a brace
        // in it must stay inside its string, not close it and add a key.
        let evil = "\"},{\"x\":1";
        let json = echolink_doc(&logged_in_with_a_call(evil)).to_string();
        let back: serde_json::Value = serde_json::from_str(&json).expect("valid JSON");
        assert_eq!(back["chat"][0]["text"].as_str(), Some(evil));
        assert_eq!(back["chat"].as_array().map(Vec::len), Some(1));
        assert!(back.get("x").is_none());
        assert_eq!(back["login"], "logged_in");
        assert_eq!(back["callsign"], "KX7ABC");
        assert_eq!(back["error"], serde_json::Value::Null);
        assert_eq!(back["link"], "connected");
        assert_eq!(back["peer"], "W1AW");
        assert_eq!(back["node"], 1234);
        assert_eq!(back["ptt"], false);
        assert_eq!(back["receiving"], true);
        assert_eq!(back["info"], "Newington");
        assert_eq!(back["chat"][0]["from"], "W1AW");
        assert_eq!(back["chat"][0]["mine"], false);
    }

    #[test]
    fn echolink_failed_login_renders_the_error() {
        let state = astar_station::EchoLinkState {
            login: PresenceSnapshot {
                state: LoginState::Failed,
                callsign: "KX7ABC".into(),
                error: Some("EchoLink said the password is wrong".into()),
                retrying: false,
                stations_age: None,
            },
            call: None,
        };
        let doc = echolink_doc(&state);
        assert_eq!(
            doc,
            serde_json::json!({
                "login": "failed",
                "retrying": false,
                "callsign": "KX7ABC",
                "error": "EchoLink said the password is wrong",
            })
        );
    }

    #[test]
    fn echolink_unreachable_login_renders_retrying() {
        // "No server answered" is `failed` too, but the engine keeps trying;
        // `retrying` is the field a client reads to tell the two apart.
        let state = astar_station::EchoLinkState {
            login: PresenceSnapshot {
                state: LoginState::Failed,
                callsign: "KX7ABC".into(),
                error: Some("Couldn't reach any EchoLink server".into()),
                retrying: true,
                stations_age: None,
            },
            call: None,
        };
        let doc = echolink_doc(&state);
        assert_eq!(doc["login"], "failed");
        assert_eq!(doc["retrying"], true);
    }

    #[test]
    fn every_login_and_link_state_has_its_string() {
        // These strings are what the Swift binding's raw values must equal.
        let mut state = logged_in_with_a_call("hi");
        for (login, want) in [
            (LoginState::LoggedOut, "logged_out"),
            (LoginState::LoggingIn, "logging_in"),
            (LoginState::LoggedIn, "logged_in"),
            (LoginState::Failed, "failed"),
        ] {
            state.login.state = login;
            assert_eq!(echolink_doc(&state)["login"], want);
        }
        for (link, want) in [
            (CallLink::Connecting, "connecting"),
            (CallLink::Connected, "connected"),
            (CallLink::Closed, "closed"),
        ] {
            state.call.as_mut().expect("a call").link = link;
            assert_eq!(echolink_doc(&state)["link"], want);
        }
    }

    #[test]
    fn the_state_json_has_no_field_that_could_hold_a_secret() {
        let doc = echolink_doc(&logged_in_with_a_call("hi"));
        let object = doc.as_object().expect("a JSON object");
        for name in object.keys() {
            let lowered = name.to_ascii_lowercase();
            for forbidden in ["password", "passphrase", "secret", "pass"] {
                assert!(!lowered.contains(forbidden), "field {name:?}");
            }
        }
    }

    #[test]
    fn stations_render_without_an_address() {
        let doc = echolink_stations_doc(&[astar_station::EchoLinkStationInfo {
            call: "W1AW".into(),
            description: "Newington".into(),
            node: 1234,
            kind: "user",
            status: "online",
        }]);
        assert_eq!(
            doc,
            serde_json::json!([{
                "call": "W1AW",
                "description": "Newington",
                "node": 1234,
                "kind": "user",
                "status": "online",
            }])
        );
    }
}

#[cfg(test)]
mod resolver_bridge_tests {
    //! Offline coverage of the secret bridge: a C resolver callback's output
    //! must surface as the resolved secret, and a non-zero return must yield an
    //! empty secret (never garbage from the buffer).
    use super::{IAX_OK, ResolverCtx};
    use std::ffi::{c_char, c_int, c_void};

    /// A resolver that writes a fixed secret regardless of `user`.
    extern "C" fn good(
        _user: *const c_char,
        out: *mut c_char,
        cap: usize,
        _data: *mut c_void,
    ) -> c_int {
        let secret = b"be04-node-secret";
        assert!(cap > secret.len());
        unsafe {
            std::ptr::copy_nonoverlapping(secret.as_ptr(), out.cast::<u8>(), secret.len());
            *out.add(secret.len()) = 0;
        }
        IAX_OK
    }

    /// A resolver that signals "no secret" by returning non-zero. It also dirties
    /// `out` to prove the bridge does not read it on failure.
    extern "C" fn deny(
        _user: *const c_char,
        out: *mut c_char,
        cap: usize,
        _data: *mut c_void,
    ) -> c_int {
        // Dirty `out` (non-zero, no NUL) to prove the bridge ignores it on
        // failure. `1` is representable whether c_char is i8 or u8.
        unsafe {
            for i in 0..cap {
                *out.add(i) = 1;
            }
        }
        -1
    }

    #[test]
    fn good_resolver_delivers_secret() {
        let ctx = ResolverCtx {
            f: good,
            data: std::ptr::null_mut(),
        };
        assert_eq!(ctx.resolve("77777"), "be04-node-secret");
    }

    #[test]
    fn denied_resolver_yields_empty_not_garbage() {
        let ctx = ResolverCtx {
            f: deny,
            data: std::ptr::null_mut(),
        };
        assert_eq!(ctx.resolve("77777"), "");
    }
}

#[cfg(test)]
mod characterize_opts_tests {
    use super::{IAX_ERR_IAX, parse_characterize_opts};

    #[test]
    fn an_absolute_threshold_reaches_the_engine() {
        // rc == 0 from the boundary only proves the JSON parsed; this proves
        // the number actually lands on the options the engine is handed.
        let opts = parse_characterize_opts(r#"{"threshold_dbfs":-60}"#).expect("parses");
        assert_eq!(opts.threshold_dbfs, Some(-60.0));
        let opts = parse_characterize_opts(r#"{"threshold_dbfs":-60.5}"#).expect("parses");
        assert_eq!(opts.threshold_dbfs, Some(-60.5));
    }

    #[test]
    fn null_and_absent_both_mean_no_absolute_threshold() {
        for text in [
            "{}",
            r#"{"threshold_dbfs":null}"#,
            r#"{"peak_margin_db":18}"#,
        ] {
            let opts = parse_characterize_opts(text).expect("parses");
            assert_eq!(opts.threshold_dbfs, None, "{text} must leave it unset");
        }
    }

    #[test]
    fn a_threshold_of_the_wrong_type_is_rejected() {
        for bad in [
            r#"{"threshold_dbfs":"x"}"#,
            r#"{"threshold_dbfs":true}"#,
            r#"{"threshold_dbfs":[]}"#,
        ] {
            assert_eq!(parse_characterize_opts(bad), Err(IAX_ERR_IAX), "{bad}");
        }
    }
}

#[cfg(test)]
mod packet_log_tests {
    //! The packet log's two entry points, against a real station that never
    //! connects: no network, no audio device, a scratch folder under the
    //! system temp dir.
    use super::*;
    use std::ptr;

    fn station() -> *mut IaxStation {
        let cfg = IaxConfig {
            input: ptr::null(),
            output: ptr::null(),
            portal_user: ptr::null(),
            portal_pass: ptr::null(),
            portal_node: ptr::null(),
            secret: ptr::null(),
            codec_policy: ptr::null(),
            app_client_id: ptr::null(),
            portal_auth: 0,
        };
        let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
        assert!(!st.is_null());
        st
    }

    fn scratch(name: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!("astar-sys-pl-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        dir
    }

    fn state(st: *mut IaxStation) -> serde_json::Value {
        let needed = unsafe { iax_station_packet_log_state_json(st, ptr::null_mut(), 0) };
        assert!(needed > 0);
        let mut buf = vec![0 as c_char; usize::try_from(needed).unwrap() + 1];
        let rc = unsafe { iax_station_packet_log_state_json(st, buf.as_mut_ptr(), buf.len()) };
        assert_eq!(rc, needed);
        let text = unsafe { CStr::from_ptr(buf.as_ptr()) }.to_str().unwrap();
        serde_json::from_str(text).expect("valid json")
    }

    #[test]
    fn packet_log_ffi_rejects_null() {
        let dir = c"/tmp/astar-never-made";
        assert_eq!(
            unsafe {
                iax_station_packet_log_configure(ptr::null_mut(), 1, dir.as_ptr(), 1 << 30, 0)
            },
            IAX_ERR_NULL
        );
        assert_eq!(
            unsafe { iax_station_packet_log_state_json(ptr::null_mut(), ptr::null_mut(), 0) },
            IAX_ERR_NULL
        );
        let st = station();
        // A null folder is only allowed when turning the log off.
        assert_eq!(
            unsafe { iax_station_packet_log_configure(st, 1, ptr::null(), 1 << 30, 0) },
            IAX_ERR_NULL
        );
        assert_eq!(
            unsafe { iax_station_packet_log_configure(st, 0, ptr::null(), 0, 0) },
            IAX_OK
        );
        let bad = [0xffu8, 0xfe, 0];
        assert_eq!(
            unsafe { iax_station_packet_log_configure(st, 1, bad.as_ptr().cast(), 1 << 30, 0) },
            IAX_ERR_UTF8
        );
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn packet_log_ffi_starts_and_reports_state() {
        let dir = scratch("start");
        let cdir = std::ffi::CString::new(dir.to_str().unwrap()).unwrap();
        let st = station();
        assert_eq!(state(st)["capturing"], false);
        assert_eq!(
            unsafe { iax_station_packet_log_configure(st, 1, cdir.as_ptr(), 1 << 30, 0) },
            IAX_OK
        );
        let on = state(st);
        assert_eq!(on["capturing"], true);
        assert_eq!(on["open_calls"], 0);
        assert_eq!(on["dropped"], 0);
        assert!(on["error"].is_null());
        assert_eq!(
            unsafe { iax_station_packet_log_configure(st, 0, ptr::null(), 0, 0) },
            IAX_OK
        );
        assert_eq!(state(st)["capturing"], false);
        unsafe { iax_station_free(st) };
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn packet_log_call_ended_rejects_null() {
        assert_eq!(
            unsafe { iax_station_packet_log_call_ended(ptr::null_mut()) },
            IAX_ERR_NULL
        );
    }

    #[test]
    fn packet_log_call_ended_stops_the_log() {
        let dir = scratch("ended");
        let cdir = std::ffi::CString::new(dir.to_str().unwrap()).unwrap();
        let st = station();
        assert_eq!(
            unsafe { iax_station_packet_log_configure(st, 1, cdir.as_ptr(), 1 << 30, 0) },
            IAX_OK
        );
        assert_eq!(state(st)["capturing"], true);
        assert_eq!(unsafe { iax_station_packet_log_call_ended(st) }, IAX_OK);
        assert_eq!(state(st)["capturing"], false);
        unsafe { iax_station_free(st) };
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn packet_log_ffi_clamps_a_small_limit() {
        let dir = scratch("clamp");
        let cdir = std::ffi::CString::new(dir.to_str().unwrap()).unwrap();
        let st = station();
        // One byte would leave no room for a single log; it's raised to the
        // floor instead of being refused.
        assert_eq!(
            unsafe { iax_station_packet_log_configure(st, 1, cdir.as_ptr(), 1, 0) },
            IAX_OK
        );
        assert_eq!(state(st)["capturing"], true);
        unsafe { iax_station_free(st) };
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn packet_log_state_json_is_secret_free_and_reports_needed_length() {
        let st = station();
        let json = state(st);
        let mut keys: Vec<&str> = json
            .as_object()
            .unwrap()
            .keys()
            .map(String::as_str)
            .collect();
        keys.sort_unstable();
        assert_eq!(
            keys,
            ["capturing", "dropped", "error", "open_calls", "used_bytes"]
        );
        let needed = unsafe { iax_station_packet_log_state_json(st, ptr::null_mut(), 0) };
        let mut small = [0 as c_char; 4];
        let rc = unsafe { iax_station_packet_log_state_json(st, small.as_mut_ptr(), small.len()) };
        assert_eq!(rc, needed, "a short buffer still reports the full length");
        assert_eq!(small[3], 0, "and is NUL-terminated");
        unsafe { iax_station_free(st) };
    }
}

#[cfg(test)]
mod sstv_tests {
    //! The SSTV entry points, against a real station that never connects.
    use super::*;
    use std::ptr;

    fn station() -> *mut IaxStation {
        let cfg = IaxConfig {
            input: ptr::null(),
            output: ptr::null(),
            portal_user: ptr::null(),
            portal_pass: ptr::null(),
            portal_node: ptr::null(),
            secret: ptr::null(),
            codec_policy: ptr::null(),
            app_client_id: ptr::null(),
            portal_auth: 0,
        };
        let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
        assert!(!st.is_null());
        st
    }

    #[test]
    fn sstv_state_json_is_secret_free_and_reports_needed_length() {
        let st = station();
        let needed = unsafe { iax_station_sstv_state_json(st, ptr::null_mut(), 0) };
        assert!(needed > 0);
        let mut buf = vec![0 as c_char; usize::try_from(needed).unwrap() + 1];
        let rc = unsafe { iax_station_sstv_state_json(st, buf.as_mut_ptr(), buf.len()) };
        assert_eq!(rc, needed);
        let text = unsafe { CStr::from_ptr(buf.as_ptr()) }.to_str().unwrap();
        let json: serde_json::Value = serde_json::from_str(text).expect("valid json");
        let mut keys: Vec<&str> = json
            .as_object()
            .unwrap()
            .keys()
            .map(String::as_str)
            .collect();
        keys.sort_unstable();
        assert_eq!(
            keys,
            [
                "dropped",
                "elapsed_secs",
                "enabled",
                "error",
                "expected_secs",
                "height",
                "last",
                "lines",
                "mode",
                "receiving",
                "recent",
                "seq",
                "started_ms",
                "talker",
                "width"
            ]
        );
        assert_eq!(json["enabled"], false);
        let mut small = [0 as c_char; 4];
        let rc = unsafe { iax_station_sstv_state_json(st, small.as_mut_ptr(), small.len()) };
        assert_eq!(rc, needed, "a short buffer still reports the full length");
        assert_eq!(small[3], 0, "and is NUL-terminated");
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn sstv_frame_with_nothing_live_is_zero() {
        let st = station();
        let mut info = IaxSstvFrameInfo {
            seq: 9,
            width: 9,
            height: 9,
            lines: 9,
        };
        let rc = unsafe { iax_station_sstv_frame(st, ptr::null_mut(), 0, &raw mut info) };
        assert_eq!(rc, 0);
        assert_eq!(info, IaxSstvFrameInfo::default());
        assert_eq!(
            unsafe { iax_station_sstv_frame(st, ptr::null_mut(), 0, ptr::null_mut()) },
            0
        );
        unsafe { iax_station_free(st) };
    }

    #[cfg(feature = "sstv")]
    #[test]
    fn sstv_frame_sizes_then_fills_the_last_picture() {
        let st = station();
        // Three by two pixels, every byte numbered so a copy is checkable.
        let rgba: Vec<u8> = (0..24u8).collect();
        unsafe { &*st }
            .inner
            .sstv_set_frame_for_test(astar_station::SstvFrame {
                seq: 7,
                width: 3,
                height: 2,
                lines: 1,
                rgba: rgba.clone(),
            });
        let mut info = IaxSstvFrameInfo::default();
        let needed = unsafe { iax_station_sstv_frame(st, ptr::null_mut(), 0, &raw mut info) };
        assert_eq!(needed, 24);
        assert_eq!(
            info,
            IaxSstvFrameInfo {
                seq: 7,
                width: 3,
                height: 2,
                lines: 1,
            }
        );
        // Too short: the size again, and nothing written.
        let mut short = vec![0xAAu8; 23];
        let rc =
            unsafe { iax_station_sstv_frame(st, short.as_mut_ptr(), short.len(), ptr::null_mut()) };
        assert_eq!(rc, 24);
        assert!(short.iter().all(|&b| b == 0xAA));
        let mut buf = vec![0u8; 24];
        let rc =
            unsafe { iax_station_sstv_frame(st, buf.as_mut_ptr(), buf.len(), ptr::null_mut()) };
        assert_eq!(rc, 24);
        assert_eq!(buf, rgba);
        unsafe { iax_station_free(st) };
    }

    /// The document a build without SSTV hands out has exactly the keys
    /// and idle values of the real one, so a client parses either.
    #[cfg(feature = "sstv")]
    #[test]
    fn sstv_idle_json_matches_the_real_idle_state() {
        let idle: serde_json::Value = serde_json::from_str(SSTV_IDLE_JSON).expect("valid json");
        let real = serde_json::to_value(astar_station::SstvState::default()).unwrap();
        assert_eq!(idle, real);
    }

    #[cfg(not(feature = "sstv"))]
    #[test]
    fn sstv_off_succeeds_without_the_feature_and_on_is_unsupported() {
        let st = station();
        assert_eq!(
            unsafe { iax_station_sstv_configure(st, 0, ptr::null(), 0) },
            IAX_OK
        );
        let c = c"/tmp";
        assert_eq!(
            unsafe { iax_station_sstv_configure(st, 1, c.as_ptr(), 0) },
            IAX_ERR_UNSUPPORTED
        );
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn sstv_null_station_is_err_null() {
        let c = c"x";
        unsafe {
            assert_eq!(
                iax_station_sstv_configure(ptr::null_mut(), 0, ptr::null(), 0),
                IAX_ERR_NULL
            );
            assert_eq!(
                iax_station_sstv_set_context(ptr::null_mut(), c.as_ptr(), c.as_ptr(), ptr::null()),
                IAX_ERR_NULL
            );
            assert_eq!(
                iax_station_sstv_state_json(ptr::null_mut(), ptr::null_mut(), 0),
                IAX_ERR_NULL
            );
            assert_eq!(
                iax_station_sstv_frame(ptr::null_mut(), ptr::null_mut(), 0, ptr::null_mut()),
                IAX_ERR_NULL
            );
        }
        let st = station();
        // Enabling needs a folder.
        assert_eq!(
            unsafe { iax_station_sstv_configure(st, 1, ptr::null(), 0) },
            IAX_ERR_NULL
        );
        unsafe { iax_station_free(st) };
    }
}

#[cfg(test)]
mod stopped_device_tests {
    //! The names behind `speaker_stopped` / `mic_stopped`: remembered from
    //! each snapshot, read back through the two string getters.
    use super::*;
    use std::ptr;

    fn station() -> *mut IaxStation {
        let cfg = IaxConfig {
            input: ptr::null(),
            output: ptr::null(),
            portal_user: ptr::null(),
            portal_pass: ptr::null(),
            portal_node: ptr::null(),
            secret: ptr::null(),
            codec_policy: ptr::null(),
            app_client_id: ptr::null(),
            portal_auth: 0,
        };
        let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
        assert!(!st.is_null());
        st
    }

    /// Read one getter into a `String`, sizing the buffer first.
    fn read(
        st: *mut IaxStation,
        getter: unsafe extern "C" fn(*mut IaxStation, *mut c_char, usize) -> c_int,
    ) -> String {
        let needed = unsafe { getter(st, ptr::null_mut(), 0) };
        assert!(needed >= 0, "getter failed: {needed}");
        let mut buf = vec![0 as c_char; usize::try_from(needed).expect("non-negative") + 1];
        let rc = unsafe { getter(st, buf.as_mut_ptr(), buf.len()) };
        assert_eq!(rc, needed);
        unsafe { std::ffi::CStr::from_ptr(buf.as_ptr()) }
            .to_str()
            .expect("utf-8")
            .to_string()
    }

    #[test]
    fn a_healthy_station_names_nothing() {
        let st = station();
        let mut out = std::mem::MaybeUninit::<IaxState>::uninit();
        assert_eq!(
            unsafe { iax_station_snapshot(st, out.as_mut_ptr()) },
            IAX_OK
        );
        assert_eq!(read(st, iax_station_speaker_stopped), "");
        assert_eq!(read(st, iax_station_mic_stopped), "");
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn the_getters_name_what_the_last_snapshot_saw() {
        let st = station();
        let station = unsafe { &*st };
        station.remember_stopped(&astar_station::ConsoleState {
            speaker_stopped: Some("B02PTT-6522".into()),
            mic_stopped: Some("USB Audio Device".into()),
            ..astar_station::ConsoleState::default()
        });
        assert_eq!(read(st, iax_station_speaker_stopped), "B02PTT-6522");
        assert_eq!(read(st, iax_station_mic_stopped), "USB Audio Device");
        // Recovery clears them on the next snapshot.
        station.remember_stopped(&astar_station::ConsoleState::default());
        assert_eq!(read(st, iax_station_speaker_stopped), "");
        assert_eq!(read(st, iax_station_mic_stopped), "");
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn the_getters_refuse_a_null_station() {
        let mut buf = [0 as c_char; 8];
        assert_eq!(
            unsafe { iax_station_speaker_stopped(ptr::null_mut(), buf.as_mut_ptr(), buf.len()) },
            IAX_ERR_NULL
        );
        assert_eq!(
            unsafe { iax_station_mic_stopped(ptr::null_mut(), buf.as_mut_ptr(), buf.len()) },
            IAX_ERR_NULL
        );
    }
}

#[cfg(all(test, feature = "m17"))]
mod monitor_ffi_tests {
    //! The speaker monitor across the ABI, on a `NullBackend` station linked
    //! over M17 to a fake reflector on `127.0.0.1`. Hermetic: no device is
    //! opened and every datagram stays on loopback.
    use std::ffi::{CStr, CString};

    use super::ptt_ffi_loopback_tests::{link, null_backend_station};
    use super::{
        IAX_ERR_NULL, IAX_OK, iax_station_free, iax_station_monitor_state,
        iax_station_set_monitor_device, iax_station_set_monitor_gain,
        iax_station_set_monitor_muted,
    };
    use astar_station::MONITOR_SAME_DEVICE;

    #[test]
    fn ffi_monitor_state_writes_reason() {
        let st = null_backend_station();
        let mut buf = [0 as std::ffi::c_char; 128];

        // Off by default, and an Off state writes an empty reason.
        buf[0] = b'x'.cast_signed();
        assert_eq!(
            unsafe { iax_station_monitor_state(st, buf.as_mut_ptr(), buf.len()) },
            0
        );
        assert_eq!(buf[0], 0, "no reason while off");

        // The NullBackend's only output is `out:null`, which the call's bus
        // takes: a monitor there is refused, with the reason in `buf`.
        let dev = CString::new("out:null").unwrap();
        assert_eq!(
            unsafe { iax_station_set_monitor_device(st, dev.as_ptr()) },
            IAX_OK
        );
        assert_eq!(unsafe { iax_station_set_monitor_gain(st, 0.5) }, IAX_OK);
        assert_eq!(unsafe { iax_station_set_monitor_muted(st, true) }, IAX_OK);
        link(st);
        assert_eq!(
            unsafe { iax_station_monitor_state(st, buf.as_mut_ptr(), buf.len()) },
            2,
            "unavailable"
        );
        let reason = unsafe { CStr::from_ptr(buf.as_ptr()) }.to_str().unwrap();
        assert_eq!(reason, MONITOR_SAME_DEVICE);

        // A NULL buffer with len 0 still reports the state.
        assert_eq!(
            unsafe { iax_station_monitor_state(st, std::ptr::null_mut(), 0) },
            2
        );

        // NULL device turns it off.
        assert_eq!(
            unsafe { iax_station_set_monitor_device(st, std::ptr::null()) },
            IAX_OK
        );
        assert_eq!(
            unsafe { iax_station_monitor_state(st, buf.as_mut_ptr(), buf.len()) },
            0
        );
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn monitor_entry_points_refuse_a_null_station() {
        let null = std::ptr::null_mut();
        assert_eq!(
            unsafe { iax_station_set_monitor_device(null, std::ptr::null()) },
            IAX_ERR_NULL
        );
        assert_eq!(
            unsafe { iax_station_set_monitor_gain(null, 1.0) },
            IAX_ERR_NULL
        );
        assert_eq!(
            unsafe { iax_station_set_monitor_muted(null, false) },
            IAX_ERR_NULL
        );
        assert_eq!(
            unsafe { iax_station_monitor_state(null, std::ptr::null_mut(), 0) },
            IAX_ERR_NULL
        );
    }
}

#[cfg(test)]
mod settings_test_tests {
    //! `iax_station_test_sign_in` and `iax_station_test_dmr_login`: what they
    //! refuse, and which code each outcome crosses as. The portal and the DMR
    //! master are stubs on 127.0.0.1.
    use super::*;
    use astar_http::Response;
    use astar_http::testing::serve;
    use std::ptr;

    const PASSWORD: &str = "passw0rd";

    /// A handle on a hardware-free station whose portal, when there is one, is
    /// the stub at `base`. No node is configured, as in the app.
    fn station(base: Option<String>) -> *mut IaxStation {
        station_with_node(base, "")
    }

    fn station_with_node(base: Option<String>, node: &str) -> *mut IaxStation {
        let cfg = StationConfig {
            portal: base.as_ref().map(|_| PortalCredentials {
                user: "N0CALL".into(),
                password: PASSWORD.into(),
                node: node.into(),
            }),
            portal_base: base,
            ..StationConfig::default()
        };
        let inner = Station::with_backend_factory(
            cfg,
            Box::new(|| Box::new(astar_audio::NullBackend::new())),
        );
        Box::into_raw(Box::new(IaxStation::wrap(inner)))
    }

    /// Sign in by `mode` against a portal that gives every request this answer.
    fn sign_in(mode: c_int, status: u16, body: &'static str) -> c_int {
        let stub = serve(move |_| Response::text(status, body));
        let st = station(Some(stub.url()));
        let rc = unsafe { iax_station_test_sign_in(st, mode) };
        unsafe { iax_station_free(st) };
        rc
    }

    fn dmr_login(st: *mut IaxStation, system: &CStr, port: u16, id: u32, password: &CStr) -> c_int {
        unsafe {
            iax_station_test_dmr_login(
                st,
                system.as_ptr(),
                c"127.0.0.1".as_ptr(),
                port,
                id,
                password.as_ptr(),
            )
        }
    }

    #[test]
    fn the_outcome_codes_are_the_published_ones() {
        assert_eq!(
            [
                IAX_SIGN_IN_OK,
                IAX_SIGN_IN_REFUSED,
                IAX_SIGN_IN_NO_TOKEN,
                IAX_SIGN_IN_RATE_LIMITED,
                IAX_SIGN_IN_UNREACHABLE,
            ],
            [0, 1, 2, 3, 4]
        );
        for (outcome, code) in [
            (DmrLoginOutcome::Accepted, 0),
            (DmrLoginOutcome::IdRefused, 1),
            (DmrLoginOutcome::PasswordRefused, 2),
            (DmrLoginOutcome::NoAnswer, 3),
            (DmrLoginOutcome::Closed, 4),
            (DmrLoginOutcome::Unreachable, 5),
        ] {
            assert_eq!(dmr_login_code(outcome), code, "{outcome:?}");
        }
    }

    #[test]
    fn each_sign_in_outcome_crosses_as_its_own_code() {
        let (app, wt) = (IAX_PORTAL_AUTH_APPAUTH_ONLY, IAX_PORTAL_AUTH_WT_ONLY);
        assert_eq!(
            sign_in(app, 200, r#"{"status":true,"auth-token":"tok"}"#),
            IAX_SIGN_IN_OK
        );
        assert_eq!(
            sign_in(app, 200, r#"{"status":false,"auth-token":null}"#),
            IAX_SIGN_IN_REFUSED
        );
        assert_eq!(sign_in(app, 429, "{}"), IAX_SIGN_IN_RATE_LIMITED);
        assert_eq!(sign_in(app, 503, "down"), IAX_SIGN_IN_UNREACHABLE);
        assert_eq!(
            sign_in(
                wt,
                200,
                r#"{"status":"OK","auth":1,"token":"t","msg":"ok"}"#
            ),
            IAX_SIGN_IN_OK
        );
        // Both services signing the account in and giving no token.
        assert_eq!(
            sign_in(app, 200, r#"{"status":true,"auth-token":null}"#),
            IAX_SIGN_IN_NO_TOKEN
        );
        assert_eq!(
            sign_in(wt, 200, r#"{"status":"OK","auth":1,"token":"","msg":"ok"}"#),
            IAX_SIGN_IN_NO_TOKEN
        );
        assert_eq!(sign_in(wt, 503, "down"), IAX_SIGN_IN_UNREACHABLE);
        // With a node set, the fallback page that holds no token.
        let stub = serve(|rq| {
            if rq.target.starts_with("/login.php") {
                Response::text(200, "ok")
                    .header("Set-Cookie", "PHPSESSID=stub123; path=/")
                    .header("Set-Cookie", "allstar_token=jwt-abc; path=/")
            } else if rq.target.starts_with("/api/") {
                Response::text(404, "not found")
            } else {
                Response::text(200, "Node not found")
            }
        });
        let st = station_with_node(Some(stub.url()), "1999");
        assert_eq!(
            unsafe { iax_station_test_sign_in(st, wt) },
            IAX_SIGN_IN_NO_TOKEN
        );
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn networks_compiled_matches_features() {
        let bits = astar_networks_compiled();
        for (bit, on) in [
            (ASTAR_NET_M17, cfg!(feature = "m17")),
            (ASTAR_NET_DSTAR, cfg!(feature = "dstar")),
            (ASTAR_NET_YSF, cfg!(feature = "ysf")),
            (ASTAR_NET_NXDN, cfg!(feature = "nxdn")),
            (ASTAR_NET_DMR, cfg!(feature = "dmr")),
            (ASTAR_NET_P25, cfg!(feature = "p25")),
            (ASTAR_NET_ECHOLINK, cfg!(feature = "echolink")),
        ] {
            assert_eq!(bits & bit != 0, on, "bit {bit:#x}");
        }
        assert_eq!(bits >> 7, 0, "no bit beyond EchoLink");
    }

    #[test]
    fn test_sign_in_with_does_not_store() {
        use std::sync::{Arc, Mutex};
        const TYPED: &str = "typed-secret-B";
        let seen: Arc<Mutex<Vec<String>>> = Arc::default();
        let log = Arc::clone(&seen);
        let stub = serve(move |rq| {
            let body = rq.body_str();
            log.lock().unwrap().push(body.to_string());
            Response::text(200, r#"{"status":true,"auth-token":"tok"}"#)
        });
        let st = station(Some(stub.url()));
        let mode = IAX_PORTAL_AUTH_APPAUTH_ONLY;
        let rc = unsafe {
            iax_station_test_sign_in_with(st, mode, c"W1TYPED".as_ptr(), c"typed-secret-B".as_ptr())
        };
        assert_eq!(rc, IAX_SIGN_IN_OK);
        {
            let seen = seen.lock().unwrap();
            assert_eq!(seen.len(), 1);
            assert!(seen[0].contains("W1TYPED") && seen[0].contains(TYPED));
            assert!(!seen[0].contains("N0CALL") && !seen[0].contains(PASSWORD));
        }
        // The station's own credentials are untouched.
        assert_eq!(
            unsafe { iax_station_test_sign_in(st, mode) },
            IAX_SIGN_IN_OK
        );
        {
            let seen = seen.lock().unwrap();
            assert_eq!(seen.len(), 2);
            assert!(seen[1].contains("N0CALL") && seen[1].contains(PASSWORD));
            assert!(!seen[1].contains(TYPED));
        }
        // And the typed ones are nowhere on the station.
        let debug = format!("{:?}", unsafe { &(*st).inner });
        let snap = format!("{:?}", unsafe { (*st).inner.snapshot() });
        assert!(!debug.contains(TYPED) && !debug.contains("W1TYPED"));
        assert!(!snap.contains(TYPED) && !snap.contains("W1TYPED"));
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn test_sign_in_with_refuses_null_and_a_bad_mode() {
        let st = station(None);
        let (u, p) = (c"W1TYPED".as_ptr(), c"pw".as_ptr());
        unsafe {
            assert_eq!(
                iax_station_test_sign_in_with(ptr::null_mut(), 0, u, p),
                IAX_ERR_NULL
            );
            assert_eq!(
                iax_station_test_sign_in_with(st, IAX_PORTAL_AUTH_WT_ONLY, ptr::null(), p),
                IAX_ERR_NULL
            );
            assert_eq!(
                iax_station_test_sign_in_with(st, IAX_PORTAL_AUTH_WT_ONLY, u, ptr::null()),
                IAX_ERR_NULL
            );
            assert_eq!(iax_station_test_sign_in_with(st, 99, u, p), IAX_ERR_INVALID);
            iax_station_free(st);
        }
    }

    #[test]
    fn a_sign_in_test_refuses_null_an_unknown_mode_and_missing_credentials() {
        assert_eq!(
            unsafe { iax_station_test_sign_in(ptr::null_mut(), IAX_PORTAL_AUTH_WT_ONLY) },
            IAX_ERR_NULL
        );
        let st = station(None);
        for bad in [-1, 4, 99] {
            assert_eq!(
                unsafe { iax_station_test_sign_in(st, bad) },
                IAX_ERR_INVALID
            );
        }
        for mode in 0..=3 {
            assert_eq!(
                unsafe { iax_station_test_sign_in(st, mode) },
                IAX_ERR_PORTAL,
                "no credentials is an error, never the no-token outcome"
            );
        }
        unsafe { iax_station_free(st) };
    }

    #[test]
    fn a_dmr_login_test_refuses_null_and_what_a_connect_refuses() {
        let st = station(None);
        let (tgif, host, pass) = (c"tgif".as_ptr(), c"127.0.0.1".as_ptr(), c"p".as_ptr());
        for (s, system, host, password) in [
            (ptr::null_mut(), tgif, host, pass),
            (st, ptr::null(), host, pass),
            (st, tgif, ptr::null(), pass),
            (st, tgif, host, ptr::null()),
        ] {
            assert_eq!(
                unsafe { iax_station_test_dmr_login(s, system, host, 9, 1, password) },
                IAX_ERR_NULL
            );
        }
        for (system, id, password) in [
            (c"", 3_153_591, c"passw0rd"),
            (c"brandmeister", 3_153_591, c"passw0rd"),
            (c"tgif", 0, c"passw0rd"),
            (c"tgif", 3_153_591, c""),
        ] {
            assert_eq!(dmr_login(st, system, 9, id, password), IAX_ERR_DMR);
            let detail = unsafe { &*st }.last_error.lock().expect("detail").clone();
            assert_ne!(detail, "");
            assert!(!detail.contains(PASSWORD), "{detail}");
        }
        unsafe { iax_station_free(st) };
    }

    #[cfg(feature = "dmr")]
    #[test]
    fn a_dmr_login_test_reports_what_the_master_said() {
        let master =
            astar_dmr::Master::bind("127.0.0.1:0".parse().expect("addr"), PASSWORD).expect("bind");
        let port = master.local_addr().port();
        let _running = master.run();
        let st = station(None);
        assert_eq!(
            dmr_login(st, c"tgif", port, 3_153_591, c"passw0rd"),
            IAX_DMR_LOGIN_ACCEPTED
        );
        assert_eq!(
            dmr_login(st, c"tgif", port, 3_153_591, c"wrong"),
            IAX_DMR_LOGIN_PASSWORD_REFUSED
        );
        // Nothing can be sent to port 0.
        assert_eq!(
            dmr_login(st, c"tgif", 0, 3_153_591, c"passw0rd"),
            IAX_DMR_LOGIN_UNREACHABLE
        );
        unsafe { iax_station_free(st) };
    }
}

// ---------------------------------------------------------------------------
// RadioID (Task 8): local lookups so a heard callsign/ID resolves to a person.
// A separate handle from `IaxStation` — the database is opened and shared
// independently of any station.
// ---------------------------------------------------------------------------

/// One operator, flattened for C.
///
/// Fixed-size arrays rather than pointers: there is then nothing to own and
/// nothing for a caller to free, which is the whole ownership question gone.
/// The sizes are generous against the live data — the longest country string
/// is well under 48 bytes — and any longer value is truncated at a character
/// boundary rather than overflowing.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct IaxOperator {
    /// 0 = DMR, 1 = NXDN. Matches `IdSource`.
    pub source: u32,
    /// The registered number.
    pub radio_id: u32,
    /// NUL-terminated callsign.
    pub callsign: [c_char; 16],
    /// NUL-terminated given name.
    pub first: [c_char; 40],
    /// NUL-terminated surname.
    pub last: [c_char; 40],
    /// NUL-terminated city.
    pub city: [c_char; 48],
    /// NUL-terminated state or province.
    pub state: [c_char; 40],
    /// NUL-terminated country.
    pub country: [c_char; 48],
}

impl Default for IaxOperator {
    fn default() -> Self {
        Self {
            source: 0,
            radio_id: 0,
            callsign: [0; 16],
            first: [0; 40],
            last: [0; 40],
            city: [0; 48],
            state: [0; 40],
            country: [0; 48],
        }
    }
}

fn fill(dst: &mut [c_char], src: &str) {
    dst.fill(0);
    let limit = dst.len() - 1; // always leave the NUL
    let mut end = src.len().min(limit);
    // Never split a UTF-8 sequence: a half character is not a C string anyone
    // can render.
    while end > 0 && !src.is_char_boundary(end) {
        end -= 1;
    }
    for (slot, byte) in dst.iter_mut().zip(src.as_bytes()[..end].iter()) {
        // Byte-for-byte reinterpretation into C-string storage, not a numeric
        // conversion: `c_char` is `i8` on x86-64/Apple but `u8` on
        // aarch64/arm Linux, so the cast must stay generic over both rather
        // than pinned to `i8` via `cast_signed`.
        #[allow(clippy::cast_possible_wrap)]
        let ch = *byte as c_char;
        *slot = ch;
    }
}

impl IaxOperator {
    fn from_operator(op: &astar_radioid::Operator) -> Self {
        let mut out = Self {
            source: op.source as u32,
            radio_id: op.radio_id,
            ..Self::default()
        };
        fill(&mut out.callsign, &op.callsign);
        fill(&mut out.first, &op.first);
        fill(&mut out.last, &op.last);
        fill(&mut out.city, &op.city);
        fill(&mut out.state, &op.state);
        fill(&mut out.country, &op.country);
        out
    }
}

/// How many lookups the handle remembers. A session sees perhaps a dozen
/// distinct talkers, so this will not fill; see `astar_radioid::cache`.
const RADIOID_CACHE_CAPACITY: usize = 256;

/// An open `RadioID` database. Opaque to C.
///
/// The cache lives here rather than inside `RadioIdDb` because this is where
/// the per-tick traffic arrives: a client re-renders the talker line many times
/// a second and calls straight back in.
///
/// Both fields carry their own `Mutex`, and that is load-bearing, not just the
/// cache's: this handle is shared across threads behind a bare `*mut`, and
/// `rusqlite::Connection` is `Send` but **not** `Sync` — its statement cache
/// is a `RefCell`, so two threads calling in on the same handle at once would
/// race that borrow flag, which is undefined behaviour, not merely a stale
/// read. Each lock is held only around its own field's use and the two are
/// never held at once, so there is no ordering to get wrong.
pub struct IaxRadioId {
    db: std::sync::Mutex<astar_radioid::db::RadioIdDb>,
    cache: std::sync::Mutex<astar_radioid::cache::LookupCache>,
}

/// Open the database at `path`, creating it if absent.
///
/// Returns NULL on failure. A database that has never been synced opens
/// successfully and answers every lookup with a miss.
///
/// # Safety
/// `path` must be a NUL-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_radioid_open(path: *const c_char) -> *mut IaxRadioId {
    if path.is_null() {
        return std::ptr::null_mut();
    }
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(p) = (unsafe { CStr::from_ptr(path) }).to_str() else {
            return std::ptr::null_mut();
        };
        match astar_radioid::db::RadioIdDb::open(std::path::Path::new(p)) {
            Ok(db) => Box::into_raw(Box::new(IaxRadioId {
                db: std::sync::Mutex::new(db),
                cache: std::sync::Mutex::new(astar_radioid::cache::LookupCache::new(
                    RADIOID_CACHE_CAPACITY,
                )),
            })),
            Err(_) => std::ptr::null_mut(),
        }
    }))
    .unwrap_or(std::ptr::null_mut())
}

/// Close a handle from [`iax_radioid_open`].
///
/// # Safety
/// `handle` must come from `iax_radioid_open` and must not be used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_radioid_close(handle: *mut IaxRadioId) {
    if handle.is_null() {
        return;
    }
    let _ = catch_unwind(AssertUnwindSafe(|| {
        drop(unsafe { Box::from_raw(handle) });
    }));
}

/// Look up one operator by registry and number.
///
/// Returns 0 on a hit, 1 on a miss, or a negative `IAX_ERR_*`.
///
/// # Safety
/// `handle` must be live and `out` must point to one writable `IaxOperator`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_radioid_lookup_id(
    handle: *mut IaxRadioId,
    source: u32,
    radio_id: u32,
    out: *mut IaxOperator,
) -> c_int {
    if handle.is_null() || out.is_null() {
        return IAX_ERR_NULL;
    }
    let this = unsafe { &*handle };
    catch_unwind(AssertUnwindSafe(|| {
        let Some(src) = astar_radioid::IdSource::from_i64(i64::from(source)) else {
            return IAX_ERR_RADIOID;
        };
        let now = astar_radioid::sync::now_unix();

        // Consult the cache first. A miss here must still be recorded, or an
        // unknown id is re-queried on every UI tick forever.
        if let Ok(cache) = this.cache.lock()
            && let Some(hit) = cache.get_id(src, radio_id, now)
        {
            return match hit {
                Some(op) => {
                    unsafe { std::ptr::write(out, IaxOperator::from_operator(&op)) };
                    0
                }
                None => 1,
            };
        }

        let Ok(db) = this.db.lock() else {
            return IAX_ERR_RADIOID;
        };
        match db.by_id(src, radio_id) {
            Ok(found) => {
                drop(db);
                if let Ok(mut cache) = this.cache.lock() {
                    // No TTL: a local answer cannot go stale without a sync,
                    // and a sync invalidates the whole cache.
                    cache.put_id(src, radio_id, found.clone(), None, now);
                }
                match found {
                    Some(op) => {
                        unsafe { std::ptr::write(out, IaxOperator::from_operator(&op)) };
                        0
                    }
                    None => 1,
                }
            }
            Err(_) => IAX_ERR_RADIOID,
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Look up every ID registered to `callsign`.
///
/// Writes at most `cap` entries into `out` and stores the number available in
/// `found` — which may exceed `cap`, so a caller can tell it was truncated.
/// `found` may be NULL, in which case the count is not written. Returns 0 on
/// success or a negative `IAX_ERR_*`.
///
/// # Safety
/// `handle` must be live, `callsign` NUL-terminated, and `out` must point to
/// `cap` writable `IaxOperator` values.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_radioid_lookup_callsign(
    handle: *mut IaxRadioId,
    callsign: *const c_char,
    out: *mut IaxOperator,
    cap: usize,
    found: *mut usize,
) -> c_int {
    if handle.is_null() || callsign.is_null() || out.is_null() {
        return IAX_ERR_NULL;
    }
    let this = unsafe { &*handle };
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(call) = (unsafe { CStr::from_ptr(callsign) }).to_str() else {
            return IAX_ERR_UTF8;
        };
        let now = astar_radioid::sync::now_unix();

        let cached = this
            .cache
            .lock()
            .ok()
            .and_then(|c| c.get_callsign(call, now));
        let ops = if let Some(ops) = cached {
            ops
        } else {
            let Ok(db) = this.db.lock() else {
                return IAX_ERR_RADIOID;
            };
            let looked_up = db.by_callsign(call);
            drop(db);
            match looked_up {
                Ok(ops) => {
                    if let Ok(mut c) = this.cache.lock() {
                        c.put_callsign(call, ops.clone(), None, now);
                    }
                    ops
                }
                Err(_) => return IAX_ERR_RADIOID,
            }
        };

        if !found.is_null() {
            unsafe { std::ptr::write(found, ops.len()) };
        }
        for (i, op) in ops.iter().take(cap).enumerate() {
            unsafe { std::ptr::write(out.add(i), IaxOperator::from_operator(op)) };
        }
        0
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// `IaxRadioIdSyncResult::status`: at least one registry was replaced.
pub const IAX_RADIOID_UPDATED: u32 = 0;
/// Every registry answered 304: what is held is current.
pub const IAX_RADIOID_UNCHANGED: u32 = 1;
/// The automatic cadence has not elapsed; `wait_secs` is the time left.
pub const IAX_RADIOID_NOT_DUE: u32 = 2;
/// Inside the 24-hour manual floor; `wait_secs` is the time left.
pub const IAX_RADIOID_FLOOR: u32 = 3;
/// The cadence is "never" and the trigger was automatic.
pub const IAX_RADIOID_DISABLED: u32 = 4;

/// What one [`iax_radioid_sync`] call did. Fixed-size, nothing to free.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct IaxRadioIdSyncResult {
    /// One of the `IAX_RADIOID_*` status codes.
    pub status: u32,
    /// Rows now held across both registries (on `UPDATED`).
    pub rows: u64,
    /// Rows the reader could not use (on `UPDATED`).
    pub skipped: u64,
    /// Seconds until a sync would run (on `NOT_DUE` and `FLOOR`).
    pub wait_secs: u64,
    /// NUL-terminated. On a partial `UPDATED`, `"<source>: <error>"` joined
    /// by `"; "`; on a failed sync, the error text; otherwise empty.
    pub message: [c_char; 256],
}

impl Default for IaxRadioIdSyncResult {
    fn default() -> Self {
        Self {
            status: 0,
            rows: 0,
            skipped: 0,
            wait_secs: 0,
            message: [0; 256],
        }
    }
}

/// Row counts and freshness of a database, for the Settings line.
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct IaxRadioIdStats {
    /// Rows from the DMR registry.
    pub dmr: u64,
    /// Rows from the NXDN registry.
    pub nxdn: u64,
    /// Unix seconds of the last successful sync; 0 means never.
    pub synced_at: u64,
}

/// Sync the database at `path` from `base_url` (NULL = radioid.net).
///
/// **Blocking**: it downloads two dumps, so call it off the main thread.
/// `manual` selects the manual trigger (24-hour floor) over the automatic one
/// (gated by `interval_secs`; 0 means never). Creates the parent directory.
/// Returns 0 with `out` filled, or `IAX_ERR_RADIOID` with the error text in
/// `out->message`.
///
/// # Safety
/// `path` (and `base_url`, if non-NULL) must be NUL-terminated UTF-8 strings
/// and `out` must point to one writable `IaxRadioIdSyncResult`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_radioid_sync(
    path: *const c_char,
    base_url: *const c_char,
    manual: bool,
    interval_secs: u64,
    out: *mut IaxRadioIdSyncResult,
) -> c_int {
    use astar_radioid::{Cadence, SkipReason, SyncOutcome, Syncer, Trigger, UreqFetcher};
    if path.is_null() || out.is_null() {
        return IAX_ERR_NULL;
    }
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(p) = (unsafe { CStr::from_ptr(path) }).to_str() else {
            return IAX_ERR_UTF8;
        };
        let base = if base_url.is_null() {
            None
        } else {
            match (unsafe { CStr::from_ptr(base_url) }).to_str() {
                Ok(b) => Some(b),
                Err(_) => return IAX_ERR_UTF8,
            }
        };
        let path = std::path::Path::new(p);
        let mut res = IaxRadioIdSyncResult::default();
        if let Some(dir) = path.parent().filter(|d| !d.as_os_str().is_empty())
            && let Err(e) = std::fs::create_dir_all(dir)
        {
            fill(&mut res.message, &e.to_string());
            unsafe { std::ptr::write(out, res) };
            return IAX_ERR_RADIOID;
        }
        let cadence = if interval_secs == 0 {
            Cadence::Never
        } else {
            Cadence::from_secs(interval_secs)
        };
        let mut syncer = Syncer::new(path, UreqFetcher::default()).with_cadence(cadence);
        if let Some(b) = base {
            syncer = syncer.with_base_url(b);
        }
        let trigger = if manual {
            Trigger::Manual
        } else {
            Trigger::Automatic
        };
        match syncer.sync(trigger, astar_radioid::sync::now_unix()) {
            Ok(SyncOutcome::Updated {
                rows,
                skipped,
                failed,
            }) => {
                res.status = IAX_RADIOID_UPDATED;
                res.rows = rows as u64;
                res.skipped = skipped as u64;
                let msg = failed
                    .iter()
                    .map(|(src, err)| format!("{}: {err}", src.api_segment()))
                    .collect::<Vec<_>>()
                    .join("; ");
                fill(&mut res.message, &msg);
            }
            Ok(SyncOutcome::Unchanged) => res.status = IAX_RADIOID_UNCHANGED,
            Ok(SyncOutcome::Skipped(SkipReason::NotDue { due_in })) => {
                res.status = IAX_RADIOID_NOT_DUE;
                res.wait_secs = due_in;
            }
            Ok(SyncOutcome::Skipped(SkipReason::FloorNotElapsed { retry_after })) => {
                res.status = IAX_RADIOID_FLOOR;
                res.wait_secs = retry_after;
            }
            Ok(SyncOutcome::Skipped(SkipReason::Disabled)) => res.status = IAX_RADIOID_DISABLED,
            Err(e) => {
                fill(&mut res.message, &e.to_string());
                unsafe { std::ptr::write(out, res) };
                return IAX_ERR_RADIOID;
            }
        }
        unsafe { std::ptr::write(out, res) };
        0
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Counts and last-sync time of the database at `path`, without creating it:
/// a missing file reads as all zeros.
///
/// # Safety
/// `path` must be a NUL-terminated UTF-8 string and `out` must point to one
/// writable `IaxRadioIdStats`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_radioid_stats(
    path: *const c_char,
    out: *mut IaxRadioIdStats,
) -> c_int {
    if path.is_null() || out.is_null() {
        return IAX_ERR_NULL;
    }
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(p) = (unsafe { CStr::from_ptr(path) }).to_str() else {
            return IAX_ERR_UTF8;
        };
        match astar_radioid::stats_at(std::path::Path::new(p)) {
            Ok(s) => {
                unsafe {
                    std::ptr::write(
                        out,
                        IaxRadioIdStats {
                            dmr: s.dmr as u64,
                            nxdn: s.nxdn as u64,
                            synced_at: s.synced_at.unwrap_or(0),
                        },
                    );
                }
                0
            }
            Err(_) => IAX_ERR_RADIOID,
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

/// Delete the database at `path` and its `-wal`, `-shm` and `-journal`
/// files. A database that is already gone is success.
///
/// # Safety
/// `path` must be a NUL-terminated UTF-8 string, and no handle from
/// `iax_radioid_open` may still be open on it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn iax_radioid_remove(path: *const c_char) -> c_int {
    if path.is_null() {
        return IAX_ERR_NULL;
    }
    catch_unwind(AssertUnwindSafe(|| {
        let Ok(p) = (unsafe { CStr::from_ptr(path) }).to_str() else {
            return IAX_ERR_UTF8;
        };
        match astar_radioid::remove_database(std::path::Path::new(p)) {
            Ok(()) => 0,
            Err(_) => IAX_ERR_RADIOID,
        }
    }))
    .unwrap_or(IAX_ERR_PANIC)
}

#[cfg(test)]
mod radioid_tests {
    //! Offline coverage of the `RadioID` ABI surface (Task 8): the C-facing
    //! struct stays a valid C string under truncation, a miss is cached (not
    //! re-queried on every tick), and NULL handles/out-pointers are refused
    //! rather than dereferenced.
    use super::*;

    #[test]
    fn radioid_error_code_is_unique() {
        // -21..-30 are NXDN, DMR, Record, EchoLink, the PTT lease/invalid/
        // latched codes, P25 and the two picture codes; this must not collide.
        assert_eq!(IAX_ERR_RADIOID, -31);
        for other in [
            IAX_ERR_SUPERSEDED,
            IAX_ERR_PICTURE,
            IAX_ERR_P25,
            IAX_ERR_PTT_LATCHED,
            IAX_ERR_INVALID,
            IAX_ERR_NOT_LEASED,
            IAX_ERR_ECHOLINK,
            IAX_ERR_RECORD,
            IAX_ERR_DMR,
            IAX_ERR_NXDN,
            IAX_ERR_YSF,
            IAX_ERR_DSTAR,
            IAX_ERR_M17,
            IAX_ERR_AUDIO,
        ] {
            assert_ne!(IAX_ERR_RADIOID, other);
        }
    }

    #[test]
    fn operator_struct_is_null_terminated_and_truncates_rather_than_overflowing() {
        let long = "X".repeat(500);
        let op = astar_radioid::Operator {
            source: astar_radioid::IdSource::Dmr,
            radio_id: 3_100_042,
            callsign: long.clone(),
            first: long.clone(),
            last: String::new(),
            city: long,
            state: String::new(),
            country: String::new(),
        };
        let c = IaxOperator::from_operator(&op);
        // Every field must remain a valid C string.
        assert_eq!(c.callsign[c.callsign.len() - 1], 0);
        assert_eq!(c.city[c.city.len() - 1], 0);
        assert_eq!(c.radio_id, 3_100_042);
    }

    #[test]
    fn fill_truncates_multibyte_utf8_at_a_character_boundary() {
        // U+1F600 is 4 bytes. `first` is a 40-byte field, leaving a 39-byte
        // limit — not a multiple of 4 — so a naive byte-count truncation
        // lands mid-character unless `fill`'s boundary walk-back catches it.
        let ch = '\u{1F600}';
        let src = ch.to_string().repeat(20); // 80 bytes, well past the field
        let mut dst = [0 as c_char; 40];
        fill(&mut dst, &src);

        // The NUL terminator is still present.
        assert_eq!(dst[dst.len() - 1], 0);

        // Reinterpret byte-for-byte (mirrors what a C reader does) and read
        // back only up to the first NUL.
        let raw: &[u8] =
            unsafe { std::slice::from_raw_parts(dst.as_ptr().cast::<u8>(), dst.len()) };
        let end = raw
            .iter()
            .position(|&b| b == 0)
            .expect("NUL must be present");
        let s =
            std::str::from_utf8(&raw[..end]).expect("truncation must not split a UTF-8 sequence");

        // 39 / 4 = 9 whole characters (36 bytes); the 10th would need 4 more
        // bytes but only 3 remain, so it must be dropped, not split.
        assert_eq!(
            end, 36,
            "9 whole 4-byte characters fit in the 39-byte limit"
        );
        assert_eq!(s, ch.to_string().repeat(9));
    }

    #[test]
    fn a_repeated_lookup_is_served_from_the_cache_not_the_database() {
        // The talker line re-renders on every UI tick. Without this the handle
        // reaches the disk at 10 Hz, which is the entire reason cache.rs exists.
        let dir = std::env::temp_dir().join(format!("astar-abi-cache-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("radioid.sqlite3");
        let c_path = std::ffi::CString::new(path.to_str().unwrap()).unwrap();

        let h = unsafe { iax_radioid_open(c_path.as_ptr()) };
        assert!(!h.is_null());
        let mut out = IaxOperator::default();

        // Two misses on an empty database. The second must not re-query.
        let a = unsafe { iax_radioid_lookup_id(h, 0, 3_100_042, &raw mut out) };
        let b = unsafe { iax_radioid_lookup_id(h, 0, 3_100_042, &raw mut out) };
        assert_eq!(a, 1);
        assert_eq!(b, 1, "a cached miss is still a miss");
        let cached = unsafe { &*h }.cache.lock().unwrap();
        assert!(
            cached
                .get_id(
                    astar_radioid::IdSource::Dmr,
                    3_100_042,
                    astar_radioid::sync::now_unix()
                )
                .is_some(),
            "the miss must be recorded, or an unknown id is re-queried forever"
        );
        drop(cached);
        unsafe { iax_radioid_close(h) };
    }

    #[test]
    fn a_null_handle_is_refused_rather_than_dereferenced() {
        let mut out = IaxOperator::default();
        let rc = unsafe { iax_radioid_lookup_id(std::ptr::null_mut(), 0, 1, &raw mut out) };
        assert_eq!(rc, IAX_ERR_NULL);
    }

    #[test]
    fn a_null_out_pointer_is_refused() {
        let mut out = IaxOperator::default();
        let rc = unsafe {
            iax_radioid_lookup_callsign(
                std::ptr::null_mut(),
                c"W2ZZZ".as_ptr(),
                &raw mut out,
                1,
                std::ptr::null_mut(),
            )
        };
        assert_eq!(rc, IAX_ERR_NULL);
    }

    // ---- path-based sync / stats / remove ----

    use astar_http::Response;
    use astar_http::testing::{Stub, serve};
    use std::ffi::CString;

    fn tdir(name: &str) -> std::path::PathBuf {
        let d = std::env::temp_dir().join(format!("astar-abi-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    const HEAD: &str = "RADIO_ID,CALLSIGN,FIRST_NAME,LAST_NAME,CITY,STATE,COUNTRY\n";

    fn dump_stub(nxdn_ok: bool, dmr_ok: bool) -> Stub {
        serve(move |req| {
            let path = req.path().split('?').next().unwrap_or("").to_string();
            if path == astar_radioid::IdSource::Dmr.dump_path() && dmr_ok {
                Response::text(
                    200,
                    format!(
                        "{HEAD}3100001,N0CALL,Ada,Byron,Devon,England,United Kingdom\n\
                         3100002,W2ZZZ,Grace,,Baltimore,Maryland,United States\n"
                    ),
                )
            } else if path == astar_radioid::IdSource::Nxdn.dump_path() && nxdn_ok {
                Response::text(
                    200,
                    format!("{HEAD}5,N0CALL,Ada,Byron,Devon,England,United Kingdom\n"),
                )
            } else {
                Response::text(500, "boom")
            }
        })
    }

    fn cs(s: &str) -> CString {
        CString::new(s).unwrap()
    }

    fn message(r: &IaxRadioIdSyncResult) -> String {
        unsafe { CStr::from_ptr(r.message.as_ptr()) }
            .to_str()
            .unwrap()
            .to_string()
    }

    fn sync(
        path: &CString,
        url: &CString,
        manual: bool,
        interval: u64,
    ) -> (c_int, IaxRadioIdSyncResult) {
        let mut out = IaxRadioIdSyncResult::default();
        let rc = unsafe {
            iax_radioid_sync(path.as_ptr(), url.as_ptr(), manual, interval, &raw mut out)
        };
        (rc, out)
    }

    #[test]
    fn ffi_sync_against_a_loopback_stub_updates_and_counts() {
        let stub = dump_stub(true, true);
        let path = cs(tdir("sync").join("sub/radioid.sqlite3").to_str().unwrap());
        let url = cs(&stub.url());
        let (rc, out) = sync(&path, &url, true, 604_800);
        assert_eq!(rc, 0);
        assert_eq!(out.status, IAX_RADIOID_UPDATED);
        assert_eq!(out.rows, 3);
        assert_eq!(message(&out), "");
        let mut st = IaxRadioIdStats::default();
        assert_eq!(unsafe { iax_radioid_stats(path.as_ptr(), &raw mut st) }, 0);
        assert_eq!((st.dmr, st.nxdn), (2, 1));
        assert!(st.synced_at > 0);
    }

    #[test]
    fn ffi_manual_sync_inside_the_floor_reports_wait() {
        let stub = dump_stub(true, true);
        let path = cs(tdir("floor").join("radioid.sqlite3").to_str().unwrap());
        let url = cs(&stub.url());
        assert_eq!(sync(&path, &url, true, 604_800).0, 0);
        let before = stub.requests().len();
        let (rc, out) = sync(&path, &url, true, 604_800);
        assert_eq!(rc, 0);
        assert_eq!(out.status, IAX_RADIOID_FLOOR);
        assert!(out.wait_secs > 0 && out.wait_secs <= 86_400);
        assert_eq!(stub.requests().len(), before);
    }

    #[test]
    fn ffi_automatic_sync_with_interval_zero_is_disabled() {
        let stub = dump_stub(true, true);
        let path = cs(tdir("disabled").join("radioid.sqlite3").to_str().unwrap());
        let url = cs(&stub.url());
        let (rc, out) = sync(&path, &url, false, 0);
        assert_eq!(rc, 0);
        assert_eq!(out.status, IAX_RADIOID_DISABLED);
        assert_eq!(stub.requests().len(), 0);
    }

    #[test]
    fn ffi_partial_sync_names_the_failed_registry() {
        let stub = dump_stub(false, true);
        let path = cs(tdir("partial").join("radioid.sqlite3").to_str().unwrap());
        let url = cs(&stub.url());
        let (rc, out) = sync(&path, &url, true, 604_800);
        assert_eq!(rc, 0);
        assert_eq!(out.status, IAX_RADIOID_UPDATED);
        assert!(message(&out).starts_with("nxdn: "), "{}", message(&out));
    }

    #[test]
    fn ffi_sync_failure_returns_err_with_message() {
        let stub = dump_stub(false, false);
        let path = cs(tdir("fail").join("radioid.sqlite3").to_str().unwrap());
        let url = cs(&stub.url());
        let (rc, out) = sync(&path, &url, true, 604_800);
        assert_eq!(rc, IAX_ERR_RADIOID);
        assert_ne!(message(&out), "");
    }

    #[test]
    fn ffi_remove_then_stats_reads_empty() {
        let stub = dump_stub(true, true);
        let path = cs(tdir("remove").join("radioid.sqlite3").to_str().unwrap());
        let url = cs(&stub.url());
        assert_eq!(sync(&path, &url, true, 604_800).0, 0);
        assert_eq!(unsafe { iax_radioid_remove(path.as_ptr()) }, 0);
        assert_eq!(unsafe { iax_radioid_remove(path.as_ptr()) }, 0);
        let mut st = IaxRadioIdStats {
            dmr: 9,
            nxdn: 9,
            synced_at: 9,
        };
        assert_eq!(unsafe { iax_radioid_stats(path.as_ptr(), &raw mut st) }, 0);
        assert_eq!((st.dmr, st.nxdn, st.synced_at), (0, 0, 0));
        assert!(!std::path::Path::new(path.to_str().unwrap()).exists());
    }

    #[test]
    fn ffi_null_arguments_are_refused() {
        let p = c"/tmp/x";
        let mut r = IaxRadioIdSyncResult::default();
        let mut s = IaxRadioIdStats::default();
        unsafe {
            assert_eq!(
                iax_radioid_sync(std::ptr::null(), std::ptr::null(), true, 1, &raw mut r),
                IAX_ERR_NULL
            );
            assert_eq!(
                iax_radioid_sync(p.as_ptr(), std::ptr::null(), true, 1, std::ptr::null_mut()),
                IAX_ERR_NULL
            );
            assert_eq!(
                iax_radioid_stats(std::ptr::null(), &raw mut s),
                IAX_ERR_NULL
            );
            assert_eq!(
                iax_radioid_stats(p.as_ptr(), std::ptr::null_mut()),
                IAX_ERR_NULL
            );
            assert_eq!(iax_radioid_remove(std::ptr::null()), IAX_ERR_NULL);
        }
    }
}
