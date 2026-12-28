// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! `astar-station` — one-dependency facade bundling the IAX2 station
//! machinery (console session, audio, the ASL3 WT-connect recipe) behind a
//! thread-safe [`Station`]. The consumer writes only its own event loop and UI.
//! Vendor-neutral: a generic IAX2 station that also offers `AllStar`
//! WT-connect as one convenience method.
//!
//! PTT-source-agnostic: consumers call [`Station::set_ptt`]`(bool)` to key the
//! mic; the PTT hardware driver lives in `astar-ptt` / `astar-serial-sys`
//! and is wired up by the application layer, not this crate.
//!
//! # Poll + snapshot, no callbacks
//!
//! The whole surface is poll-based: a consumer calls [`Station::snapshot`] for
//! live meters/status and [`Station::next_event`] for discrete lifecycle
//! edges. There are no callbacks into a managed runtime, which keeps the later
//! C/Python/Swift bindings simple and sound.
//!
//! # Operating mode: a derived label
//!
//! [`OperatingMode`] (`Wt` / `Node`) is a **derived compatibility label**,
//! not a first-class engine selector. The station always runs a single
//! [`ConsoleSession`] / `Manager` engine. `Node` is reported while an inbound
//! listener is running (via [`Station::enable_inbound`] or the back-compat
//! [`Station::set_mode`] shim); `Wt` otherwise. There is no separate
//! `NodeEngine`. Inbound listening and outbound registration are independent
//! opt-in capabilities (see [`Station::enable_inbound`] / [`Station::register`])
//! that can coexist with an active outbound dial.
//!
//! # Secret-free
//!
//! Call secrets (the guest secret and, on the WT path, a minted token) are
//! call-time arguments consumed into the session. They never appear in a
//! snapshot, an event, a device list, `Debug`, or any tracing line.

mod config;
mod error;
mod event;
mod ptt_arbiter;
#[cfg(feature = "sstv")]
mod sstv;
#[cfg(feature = "sstv-tx")]
mod sstv_fit;
#[cfg(feature = "sstv")]
mod sstv_packets;
#[cfg(feature = "sstv-tx")]
mod sstv_tx;
mod station;

pub use astar_asl3::{PortalAuth, is_client_id, new_client_id};
/// Whether M17's optional LGPL Codec 2 reference can be opened right now
/// (a probe: the linked backend, or a system libcodec2 that loads).
pub use astar_codec::codec2::reference_codec2_available;
/// Which stick astar uses: the kinds, the Automatic order, the saved choice
/// and the stick list for the settings page.
pub use astar_codec::stick::{
    AttachedStick, StickChip, StickChoice, StickFamily, StickKind, StickPlan, StickReport,
    StickRow, plan_sticks, stick_report, vocoder_sticks,
};
/// The D-Star vocoder choice (astar-dstar-perens): the dongle by default, or
/// the software vocoder in a `dstar-soft-ambe` build. D-Star only.
pub use astar_codec::vocoder_choice::{
    DstarVocoder, M17Vocoder, P25Vocoder, REFERENCE_CODEC2_UNAVAILABLE,
    SOFTWARE_DSTAR_VOCODER_NOT_COMPILED, VOCALS_NOT_COMPILED_DSTAR, VOCALS_NOT_COMPILED_P25,
    software_dstar_vocoder_compiled, vocals_compiled,
};
/// Vocoder trust and enrolment (on-air safety): which AMBE sticks may be
/// opened, and the one user action that adds one.
pub use astar_codec::vocoder_trust::{
    AMBE3003_TAG, MODEL_AMBE3000, MODEL_AMBE3003, MODEL_XOMBE_3000, MODEL_XOMBE_3003,
    NO_TRUSTED_VOCODER, VOCODER_SERIALS_ENV, VocoderCandidate, VocoderEnrolment, VocoderTrust,
    enrol_vocoder, list_vocoder_candidates, trust_entry,
};
pub use config::{AnswerPolicy, InboundConfig, NodeConfig, RegisterConfig, StationConfig};
pub use error::StationError;
pub use event::StationEvent;
pub use ptt_arbiter::{
    DEFAULT_TX_TIMEOUT, ForcedReason, ForcedRecord, MAX_TX_TIMEOUT, MIN_TX_TIMEOUT, NotLeased,
    PressOutcome, PttArbiter, PttEdge, PttSnapshot, PttSource, TxTimeoutOutOfRange,
};
pub use station::{
    DEFAULT_DTMF_GAP_MS, DEFAULT_DTMF_MS, DmrLoginOutcome, DtmfMode, ECHOLINK_PASSWORD_UNSENDABLE,
    EchoLinkNodeEdge, EchoLinkPeerStatus, EchoLinkState, EchoLinkStationInfo, M17MonitorRequest,
    RecordRequest, SecretResolver, Station, echolink_password_is_sendable,
};
// The recording surface: what `Station::record_start` takes and
// `record_state` returns, so a consumer needs no direct `astar-record` dep.
pub use astar_record::{Layout, RecordState};
// SSTV pictures: what `Station::sstv_*` take and return.
#[cfg(feature = "sstv")]
pub use sstv::{
    SSTV_INDEX_FILE, SSTV_RECENT_MAX, SstvConfig, SstvContext, SstvFrame, SstvPictureRow, SstvState,
};
// Sending SSTV pictures: what `Station::send_picture` takes and returns.
#[cfg(feature = "sstv-tx")]
pub use sstv_fit::{
    DEFAULT_SEND_MODE, MAX_SOURCE_PIXELS, PictureFit, PreparePictureError, SendMode,
    prepare_picture, send_modes,
};
#[cfg(feature = "sstv-tx")]
pub use sstv_tx::{
    PICTURE_LEAD, PICTURE_PEAK_DBFS, PICTURE_TAIL, PictureSend, SendEnd, SendPictureError,
    SstvPicture, SstvTxMode, encode_picture, sstv_tx_modes,
};
// The packet log's surface, for the same reason.
pub use astar_record::packet_log::{
    DEFAULT_PACKET_LOG_BYTES, DeleteRefused, MIN_PACKET_LOG_BYTES, PacketLogConfig, PacketLogEnd,
    PacketLogRow, PacketLogState,
};

// Re-export the consumer surface behind one dependency.
pub use astar_asl3::{Asl3Error, PortalCredentials};
// Policy types referenced by `NodeConfig::policy`, so a consumer can tune
// inbound auth without depending on `astar-iax` directly.
#[cfg(feature = "device-audio")]
pub use astar_audio::CpalBackend;
pub use astar_audio::{
    CharacterizeOpts, DenoiseChain, DenoiseStatus, DeviceInfo, MONITOR_SAME_DEVICE, MicProfile,
    MonitorState, NotchSpec, SPECTRUM_BINS, SPECTRUM_FRAMES_KEPT,
};
// The monitor's status and edge types are feature-independent in
// astar-console, so a consumer (astar-server) names them in every build.
pub use astar_console::{
    CallStatus, ConsoleConfig, ConsoleSession, ConsoleState, HeardEntry, M17MonitorEdge,
    M17MonitorStatus, OperatingMode, VoiceFormat,
};
pub use astar_iax::{
    CallMode, CodecPolicy, IncomingAuthPolicy, IncomingCallPolicy, IncomingCallTokenPolicy,
    KnownNodes, LinkEvent, LinkMode, LinkRoster, LinkSnapshot, LinkState, WgConfigError,
    WgLinkConfig,
};
// The D-Star state surface returned by [`Station::dstar_state`], re-exported
// so a consumer (the C-ABI in `astar-sys`, a GUI) can name and
// destructure it without taking `astar-console`, `astar-dstar` or
// `astar-codec` as direct dependencies (iax-4c8e).
#[cfg(feature = "dstar")]
pub use astar_console::{AmbeBackend, DstarLinkState, DstarSnapshotState};
// The DMR state surface returned by [`Station::dmr_state`], re-exported for
// the same reason as the D-Star one above: `astar-sys` renders it into the C
// ABI's JSON and must be able to NAME the type to build one in a test, without
// taking `astar-console` as a direct dependency.
#[cfg(feature = "dmr")]
pub use astar_console::DmrSnapshot;
// The P25 state surface returned by [`Station::p25_state`], re-exported for
// the same reason: `astar-sys` renders it and builds one in a test.
#[cfg(feature = "p25")]
pub use astar_console::P25Snapshot;

/// `true` when this build carries P25 Phase 1 receive (the `p25` feature,
/// which brings the software IMBE vocoder with it). P25 needs no hardware,
/// so this is also exactly what [`Station::p25_available`] answers.
#[must_use]
pub fn p25_compiled() -> bool {
    astar_console::p25_available()
}
// The parts of [`EchoLinkState`], re-exported for the same reason: the C
// ABI renders them and builds them in its tests.
/// The sentence an `EchoLink` call carries in its `notice` once the 10-minute
/// transmit cap has stopped an over.
#[cfg(feature = "echolink")]
pub use astar_console::echolink::TX_CAP_NOTICE as ECHOLINK_TX_CAP_NOTICE;
#[cfg(feature = "echolink")]
pub use astar_console::echolink::{
    CallLink, ChatLine, EchoLinkCallState, LoginState, PresenceSnapshot,
};

/// Common imports for a station consumer.
pub mod prelude {
    pub use crate::{
        AnswerPolicy, NodeConfig, RegisterConfig, Station, StationConfig, StationError,
        StationEvent,
    };
    pub use astar_console::{CallStatus, ConsoleState, OperatingMode};
}

/// The stick list as JSON, for the C ABI and the node's settings page:
/// `{"choice":"auto"|"<serial>","notice":null|"…","sticks":[{"serial","port",
/// "attached","kind","label","supported","active"}]}`. `port`, `kind`, `label`
/// and `supported` are `null` when the stick is not plugged in.
#[must_use]
pub fn stick_report_json(report: &StickReport) -> String {
    let sticks: Vec<serde_json::Value> = report
        .rows
        .iter()
        .map(|r| {
            serde_json::json!({
                "serial": r.serial,
                "port": r.port,
                "attached": r.attached,
                "kind": r.kind.map(StickKind::as_str),
                "label": r.kind.map(StickKind::label),
                "supported": r.kind.map(StickKind::supported),
                "active": r.active,
            })
        })
        .collect();
    serde_json::json!({
        "choice": report.choice.as_config_str(),
        "notice": report.notice,
        "sticks": sticks,
    })
    .to_string()
}
