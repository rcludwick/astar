// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Front-end-agnostic operator-console core over `astar-iax` (drives a single
//! IAX2 call in WT or Node mode) (iax-dd42). Taps live audio levels and
//! exposes a pollable [`ConsoleState`]. Sync, no async runtime — consumed by
//! the web harness, a later TUI, and the astar Tauri app.

#[cfg(feature = "dmr")]
pub mod dmr;
#[cfg(feature = "dstar")]
pub mod dstar;
pub mod dtmf;
#[cfg(feature = "echolink")]
pub mod echolink;
pub mod heard;
#[cfg(feature = "m17")]
pub mod m17;
/// Status and edges of the receive-only M17 monitor, present in every build.
mod m17_monitor_status;
pub mod metering;
#[cfg(feature = "nxdn")]
pub mod nxdn;
#[cfg(any(feature = "ysf", feature = "nxdn", feature = "dmr", feature = "p25"))]
mod over_tap;
#[cfg(feature = "p25")]
pub mod p25;
pub mod parrot;
pub mod session;
pub mod state;
pub mod tracer;
/// The one audio lane every digital-voice session runs on.
mod voice_route;

#[cfg(feature = "ysf")]
pub mod ysf;

pub use astar_audio::{MicProfile, NotchSpec};
#[cfg(feature = "dmr")]
pub use astar_dmr::{DmrNetwork, Timeslot};
pub use astar_iax::{Direction, TracedFrame};
pub use astar_record::packet_tap::{JitterSample, PacketCallId, PacketEvent};
#[cfg(feature = "dmr")]
pub use dmr::{DmrConfig, DmrLink, DmrSnapshot};
#[cfg(feature = "dstar")]
pub use dstar::{DstarConfig, DstarSession, DstarSnapshotState};
pub use dtmf::{DetectedDigit, DtmfShared, DtmfSource, DtmfTester};
pub use heard::{HEARD_CAPACITY, HeardEntry, HeardLog};
// `AmbeBackend` and `DstarLinkState` are the two enums reachable through
// `DstarSnapshotState`'s own fields, re-exported so a consumer can match on
// them without depending on `astar-dstar` or `astar-codec` directly
// (iax-4c8e). `LinkState` is RENAMED on the way out: this crate already
// re-exports M17's identically-named enum, and an unqualified `LinkState` in
// a consumer that uses both would be ambiguous.
#[cfg(feature = "dstar")]
pub use astar_codec::ambe::AmbeBackend;
/// The vocoder trust list every AMBE connect takes (see
/// [`astar_codec::vocoder_trust::VocoderTrust`]).
pub use astar_codec::vocoder_trust::VocoderTrust;
#[cfg(feature = "dstar")]
pub use astar_dstar::LinkState as DstarLinkState;
#[cfg(feature = "m17")]
pub use m17::{M17Config, M17Monitor, M17MonitorConfig, M17Session, M17SnapshotState, SourceSink};
pub use m17_monitor_status::{M17MonitorEdge, M17MonitorStatus};
pub use metering::{Gain, Level, MeteringBackend, peak_to_dbfs};
#[cfg(feature = "nxdn")]
pub use nxdn::{NxdnConfig, NxdnLink, NxdnSnapshot};
#[cfg(feature = "p25")]
pub use p25::{P25Config, P25Link, P25Snapshot};
pub use parrot::{LocalParrot, ParrotPhase, ParrotShared, calibrate_mic};
#[cfg(feature = "dmr")]
pub use session::dmr_available;
#[cfg(feature = "nxdn")]
pub use session::nxdn_available;
#[cfg(feature = "ysf")]
pub use session::ysf_available;
pub use session::{
    AnswerPolicy, ConsoleConfig, ConsoleError, ConsoleSession, EndedCall, LinkConnectSpec,
    LinkKeyResolver, PictureTarget, RecordTaps, RegisterOutcome, list_devices, m17_available,
    p25_available, resolve_device,
};
#[cfg(feature = "dstar")]
pub use session::{dstar_available, dstar_available_with};
pub use state::{CallSnapshot, CallStatus, ConsoleState, OperatingMode, VoiceFormat};
pub use tracer::{TimelineEvent, Tracer};
#[cfg(feature = "ysf")]
pub use ysf::{YsfConfig, YsfLink, YsfSnapshot};

/// Whether this build carries `EchoLink` (the `echolink` feature).
#[must_use]
pub fn echolink_available() -> bool {
    cfg!(feature = "echolink")
}
