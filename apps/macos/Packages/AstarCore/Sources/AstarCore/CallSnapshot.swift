// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation

/// A value snapshot of live call state, mirrored from the AstarStation binding.
///
/// Exists because `AstarStation.Snapshot` has no public initializer (the binding
/// fills it from C), so it can't be constructed in tests. `CallSnapshot` is the
/// testable, app-facing shape; the real `Station` maps into it.
public struct CallSnapshot: Equatable {
    public var status: IaxStatus
    public var ptt: Bool
    public var remotePTT: Bool
    public var txDB: Float
    public var rxDB: Float
    /// Continuous mic input level (dBFS), metered even while unkeyed — unlike
    /// `txDB`, which is post-gate (floored when not transmitting). This is the
    /// signal VOX keys from, so it can trigger from silence (iax-5c30).
    public var inputDB: Float
    public var rttMS: Int?
    /// Negotiated voice codec of the active call, or `nil` while idle or still
    /// negotiating (astar-eb6c). `.slin16` = wideband is live. Defaults `nil`
    /// so pre-existing fixtures (and `NullStation`) need no change.
    public var negotiatedFormat: VoiceFormat?
    /// Cumulative RX underruns on the active call's output bus (iax-rxjb):
    /// device callbacks that got no audio at all while somebody was still
    /// talking. The number that grows while received audio stutters.
    /// Defaults 0 so pre-existing fixtures (and `NullStation`) need no change.
    public var rxUnderruns: UInt64
    /// Estimated network jitter on the active call's receive path, ms.
    public var rxJitterMS: UInt32
    /// How much received audio the RX jitter buffer is holding back, ms.
    public var rxJitterBufferDepthMS: UInt32
    /// Frames the RX jitter buffer expected and did not play — "frames that
    /// did not reach the speaker", not a packet-loss count.
    public var rxFramesLost: UInt64
    /// Frames that arrived after their play time and were thrown away.
    public var rxFramesLate: UInt64
    /// Frames that arrived out of timestamp order (reordered in place, not
    /// lost). Carried for completeness — nothing renders it yet.
    public var rxFramesOutOfOrder: UInt64
    /// Whether the RX jitter buffer is running. The EFFECTIVE state, read
    /// back from the engine, so a client renders what is happening rather
    /// than what it last asked for. Defaults `true`, the engine's default.
    public var rxJitterBufferEnabled: Bool
    /// Floor of the RX jitter buffer's adaptive depth, ms — effective and
    /// clamped, not the requested value.
    public var rxJitterBufferMinMS: UInt32
    /// Ceiling of the RX jitter buffer's adaptive depth, ms — effective and
    /// clamped.
    public var rxJitterBufferMaxMS: UInt32
    /// Which mic noise-reduction chain is running, or would run, as a short
    /// line — `"Neural (48 kHz)"`, `"Filter + gate (device 44.1 kHz)"`,
    /// `"Off"`, suffixed "when you key" while it is a prediction. Empty when
    /// the chain cannot be determined. Defaults empty so pre-existing
    /// fixtures (and `NullStation`) need no change.
    public var denoiseSummary: String
    /// The chain itself, for code that needs to branch on it rather than
    /// read it. Gate UI on this, never on `denoiseSummary`'s wording.
    public var denoiseChain: DenoiseChain
    /// Digits already sent of the active `sendDTMF(sequence:)` command
    /// (astar-7d21); `0` when no sequence is playing. Defaults 0 so
    /// pre-existing fixtures need no change.
    public var dtmfPlayed: Int
    /// Total digits of the active `sendDTMF(sequence:)` command; `0` when no
    /// sequence is playing.
    public var dtmfTotal: Int
    /// Whether the engine can dial M17 (iax-f2b8 Task 8) — the M17 codec resolved,
    /// M17 session support compiled in. Defaults `false` so pre-existing
    /// fixtures (and `NullStation`) need no change.
    public var m17Available: Bool
    /// Whether the live call is an M17 session (as opposed to IAX2). Defaults
    /// `false`; the two networks are mutually exclusive at the engine.
    public var m17Active: Bool
    /// Whether the engine can dial D-Star: the `dstar` feature is compiled in
    /// AND a working AMBE vocoder was found. Unlike `m17Available` this is a
    /// fact about the HARDWARE on the desk when the dongle is D-Star's
    /// vocoder (the default): false whenever no ThumbDV is attached. With the
    /// software vocoder chosen it is true in a build that contains it. Defaults `false` so
    /// pre-existing fixtures (and `NullStation`) need no change.
    ///
    /// The engine's probe is memoized process-wide, so a dongle plugged in
    /// after launch is not noticed until the next launch.
    public var dstarAvailable: Bool
    /// Whether the live session is D-Star. Mutually exclusive with an IAX2
    /// call and with M17 at the engine.
    public var dstarActive: Bool
    /// Whether the engine can link System Fusion. The SAME fact as
    /// `dstarAvailable` — one ThumbDV, one probe — carried separately only so
    /// a caller never has to know that.
    public var ysfAvailable: Bool
    /// Whether the live session is a YSF link. Mutually exclusive with every
    /// other network at the engine. Receive only: no PTT while it is set.
    public var ysfActive: Bool
    /// Whether the engine can link NXDN. The SAME fact as `dstarAvailable`
    /// and `ysfAvailable` — one ThumbDV, one probe — carried separately only
    /// so a caller never has to know that.
    public var nxdnAvailable: Bool
    /// Whether the live session is an NXDN link. Mutually exclusive with
    /// every other network at the engine. Receive only: no PTT while it is
    /// set.
    public var nxdnActive: Bool
    /// Whether the engine can link DMR. The SAME fact as `dstarAvailable`,
    /// `ysfAvailable` and `nxdnAvailable` — one ThumbDV, one probe — carried
    /// separately only so a caller never has to know that.
    public var dmrAvailable: Bool
    /// Whether the live session is a DMR link. Mutually exclusive with every
    /// other network at the engine. Receive only: no PTT while it is set.
    public var dmrActive: Bool
    /// Whether the engine was built with P25. A BUILD fact, like
    /// `m17Available`: P25 Phase 1 voice is IMBE, which astar decodes in
    /// software, so no dongle goes into it.
    public var p25Available: Bool
    /// Whether the live session is a P25 link. Mutually exclusive with every
    /// other network at the engine. Receive only: no PTT while it is set. A
    /// link that ended `failed` keeps this set until it is disconnected.
    public var p25Active: Bool
    /// Whether the engine was built with EchoLink, so the `echolink…` calls
    /// do something. A BUILD fact, like `m17Available`: EchoLink voice is GSM
    /// in software and needs no hardware. Defaults `false` so pre-existing
    /// fixtures (and `NullStation`) need no change.
    public var echolinkAvailable: Bool
    /// Whether an EchoLink call is connecting or connected. Mutually
    /// exclusive with every other network at the engine.
    public var echolinkActive: Bool
    /// Whether the EchoLink directory login is up. A login still running, or
    /// one that failed, reads `false`; `StationDriving.echolinkState()` says
    /// which.
    public var echolinkLoggedIn: Bool
    /// The output device whose stream stopped and could not be rebuilt, or
    /// `nil` while the speaker plays (astar-hfpout). Defaults `nil` so
    /// pre-existing fixtures (and `NullStation`) need no change.
    public var speakerStopped: String?
    /// The input device whose stream stopped and could not be rebuilt, or
    /// `nil` while the mic captures.
    public var micStopped: String?
    /// The sources holding the key. `ptt` is their OR, so a UI that wants to
    /// know whether a press should stop instead of key reads this.
    public var pttSources: StationPTTSourceSet
    /// Sources a forced stop latched. Each re-arms only once it is released.
    public var pttLatched: StationPTTSourceSet
    /// It goes up by one on every forced stop and is 0 before the first, so
    /// each stop is announced once.
    public var pttForcedSeq: UInt32
    /// Who was holding when the latest forced stop fired.
    public var pttForcedSources: StationPTTSourceSet
    /// Why the latest forced stop fired, or `nil` if none has.
    public var pttForcedReason: StationPTTForcedReason?
    /// The transmit time-out in force, in ms (never 0).
    public var pttTxTimeoutMS: UInt32
    /// The loudness VOX judges (dBFS): the mean power of the same input as
    /// `inputDB` over the last 50 ms. `VoxGate` keys from this, never from the
    /// peak, so one click cannot key the transmitter.
    public var voxDB: Float

    public init(
        status: IaxStatus, ptt: Bool, remotePTT: Bool,
        txDB: Float, rxDB: Float, inputDB: Float = -60, rttMS: Int?,
        negotiatedFormat: VoiceFormat? = nil,
        denoiseSummary: String = "",
        denoiseChain: DenoiseChain = .notCapturing,
        rxUnderruns: UInt64 = 0, rxJitterMS: UInt32 = 0,
        rxJitterBufferDepthMS: UInt32 = 0,
        rxFramesLost: UInt64 = 0, rxFramesLate: UInt64 = 0,
        rxFramesOutOfOrder: UInt64 = 0,
        rxJitterBufferEnabled: Bool = true,
        rxJitterBufferMinMS: UInt32 = 40, rxJitterBufferMaxMS: UInt32 = 200,
        dtmfPlayed: Int = 0, dtmfTotal: Int = 0,
        m17Available: Bool = false, m17Active: Bool = false,
        dstarAvailable: Bool = false, dstarActive: Bool = false,
        ysfAvailable: Bool = false, ysfActive: Bool = false,
        nxdnAvailable: Bool = false, nxdnActive: Bool = false,
        dmrAvailable: Bool = false, dmrActive: Bool = false,
        p25Available: Bool = false, p25Active: Bool = false,
        echolinkAvailable: Bool = false, echolinkActive: Bool = false,
        echolinkLoggedIn: Bool = false,
        speakerStopped: String? = nil, micStopped: String? = nil,
        pttSources: StationPTTSourceSet = [], pttLatched: StationPTTSourceSet = [],
        pttForcedSeq: UInt32 = 0, pttForcedSources: StationPTTSourceSet = [],
        pttForcedReason: StationPTTForcedReason? = nil, pttTxTimeoutMS: UInt32 = 120_000,
        voxDB: Float = -60
    ) {
        self.status = status
        self.ptt = ptt
        self.remotePTT = remotePTT
        self.txDB = txDB
        self.rxDB = rxDB
        self.inputDB = inputDB
        self.rttMS = rttMS
        self.negotiatedFormat = negotiatedFormat
        self.denoiseSummary = denoiseSummary
        self.denoiseChain = denoiseChain
        self.rxUnderruns = rxUnderruns
        self.rxJitterMS = rxJitterMS
        self.rxJitterBufferDepthMS = rxJitterBufferDepthMS
        self.rxFramesLost = rxFramesLost
        self.rxFramesLate = rxFramesLate
        self.rxFramesOutOfOrder = rxFramesOutOfOrder
        self.rxJitterBufferEnabled = rxJitterBufferEnabled
        self.rxJitterBufferMinMS = rxJitterBufferMinMS
        self.rxJitterBufferMaxMS = rxJitterBufferMaxMS
        self.dtmfPlayed = dtmfPlayed
        self.dtmfTotal = dtmfTotal
        self.m17Available = m17Available
        self.m17Active = m17Active
        self.dstarAvailable = dstarAvailable
        self.dstarActive = dstarActive
        self.ysfAvailable = ysfAvailable
        self.ysfActive = ysfActive
        self.nxdnAvailable = nxdnAvailable
        self.nxdnActive = nxdnActive
        self.dmrAvailable = dmrAvailable
        self.dmrActive = dmrActive
        self.p25Available = p25Available
        self.p25Active = p25Active
        self.echolinkAvailable = echolinkAvailable
        self.echolinkActive = echolinkActive
        self.echolinkLoggedIn = echolinkLoggedIn
        self.speakerStopped = speakerStopped
        self.micStopped = micStopped
        self.pttSources = pttSources
        self.pttLatched = pttLatched
        self.pttForcedSeq = pttForcedSeq
        self.pttForcedSources = pttForcedSources
        self.pttForcedReason = pttForcedReason
        self.pttTxTimeoutMS = pttTxTimeoutMS
        self.voxDB = voxDB
    }

    /// The receive-path health the call-quality line reads, lifted out of the
    /// snapshot so the formatter never sees the rest of it.
    public var rxQuality: RxQuality {
        RxQuality(
            jitterBufferEnabled: rxJitterBufferEnabled,
            jitterMS: rxJitterMS,
            bufferDepthMS: rxJitterBufferDepthMS,
            framesLost: rxFramesLost,
            framesLate: rxFramesLate,
            underruns: rxUnderruns)
    }

    /// The idle resting state: no call, meters at the floor.
    public static let idle = CallSnapshot(
        status: .idle, ptt: false, remotePTT: false, txDB: -60, rxDB: -60, inputDB: -60, rttMS: nil
    )
}

extension VoiceFormat {
    /// The status-card tag naming this codec (astar-ef35: every call shows its
    /// negotiated codec, not just wideband ones).
    public var badge: String {
        switch self {
        case .g711u: return "G.711 µ"
        case .g711a: return "G.711 A"
        case .slin: return "slin8"
        case .slin16: return "slin16"
        }
    }

    /// Whether this is the 16 kHz wideband codec — the tag's green tint
    /// (narrowband tags stay muted; wideband is worth celebrating).
    public var isWideband: Bool {
        self == .slin16
    }

    /// Nominal bitrate of this codec's audio, for the codec badge's tooltip
    /// (astar-bitrate: expose the bit rate alongside the negotiated codec).
    public var bitrateLabel: String {
        switch self {
        case .g711u, .g711a: return "64 kbit/s"
        case .slin: return "128 kbit/s"
        case .slin16: return "256 kbit/s"
        }
    }
}
