// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import Foundation

extension CallSnapshot {
    /// The binding's `Snapshot` as the testable `CallSnapshot`. It is pulled
    /// out of `readSnapshot()` so a test can hand it PTT masks, a forced stop
    /// and a time-out that a fresh, idle station never reports, and so pin
    /// that every field is copied from its own source.
    init(_ s: Snapshot) {
        self.init(
            status: s.status, ptt: s.ptt, remotePTT: s.remotePTT,
            txDB: s.txDB, rxDB: s.rxDB, inputDB: s.inputDB, rttMS: s.rttMS,
            negotiatedFormat: s.negotiatedFormat,
            denoiseSummary: s.denoiseSummary,
            denoiseChain: s.denoiseChain,
            rxUnderruns: s.rxUnderruns, rxJitterMS: s.rxJitterMS,
            rxJitterBufferDepthMS: s.rxJitterBufferDepthMS,
            rxFramesLost: s.rxFramesLost, rxFramesLate: s.rxFramesLate,
            rxFramesOutOfOrder: s.rxFramesOutOfOrder,
            rxJitterBufferEnabled: s.rxJitterBufferEnabled,
            rxJitterBufferMinMS: s.rxJitterBufferMinMS,
            rxJitterBufferMaxMS: s.rxJitterBufferMaxMS,
            dtmfPlayed: s.dtmfPlayed, dtmfTotal: s.dtmfTotal,
            m17Available: s.m17Available, m17Active: s.m17Active,
            dstarAvailable: s.dstarAvailable, dstarActive: s.dstarActive,
            ysfAvailable: s.ysfAvailable, ysfActive: s.ysfActive,
            nxdnAvailable: s.nxdnAvailable, nxdnActive: s.nxdnActive,
            dmrAvailable: s.dmrAvailable, dmrActive: s.dmrActive,
            p25Available: s.p25Available, p25Active: s.p25Active,
            echolinkAvailable: s.echolinkAvailable, echolinkActive: s.echolinkActive,
            echolinkLoggedIn: s.echolinkLoggedIn,
            speakerStopped: s.speakerStopped, micStopped: s.micStopped,
            pttSources: s.pttSources, pttLatched: s.pttLatched,
            pttForcedSeq: s.pttForcedSeq, pttForcedSources: s.pttForcedSources,
            pttForcedReason: s.pttForcedReason, pttTxTimeoutMS: s.pttTxTimeoutMS,
            voxDB: s.voxDB
        )
    }
}

/// Make the real `Station` satisfy `StationDriving` by mapping its `Snapshot`
/// into the testable `CallSnapshot`. (connectWT/setPTT/disconnect and the five
/// PTT source calls already match the protocol, so they need no adapter.)
/// This is the seam to the binding —
/// the testable logic lives in `CallSession`.
extension Station: StationDriving {
    public func readSnapshot() throws -> CallSnapshot {
        CallSnapshot(try snapshot())
    }

    public func readEvent() throws -> Event? {
        try nextEvent()
    }

    public func connect(dest: String, calling: String, secret: String?) throws {
        try connect(dest: dest, calling: calling, secret: secret, name: "astar")
    }
    // connectWT(destNode:address:) — the Advanced-options manual-address WT dial —
    // is now provided natively by the vendored Station (iax_station_connect_wt_addr,
    // iax-5991), so it satisfies StationDriving directly with no adapter here.
    // connectM17/m17Disconnect/setCodecDirs (iax-f2b8 Task 8) also match the
    // protocol verbatim (defaulted `port` on the vendored method is call-site
    // sugar only — it doesn't affect conformance), so they need no adapter either.
    // connectDStar/dstarDisconnect/dstarState (iax-4c8e) likewise: the vendored
    // signatures are already the protocol's, defaulted arguments included.
    // connectYSF/ysfDisconnect/ysfState the same, for the same reason, and
    // m17State alongside them. connectNXDN/nxdnDisconnect/nxdnState (iax-b9c2)
    // likewise, and connectDMR/dmrDisconnect/dmrState the same again, and
    // connectP25/p25Disconnect/p25State once more. The nine echolink… calls
    // match verbatim too.
}

extension RecordState {
    /// Build a state from its fields. The binding decodes `RecordState` from
    /// the engine's JSON and gives it no public memberwise init, so this goes
    /// through the same JSON, keys and all.
    static func make(
        recording: Bool = false, elapsedMS: UInt64 = 0, files: [String] = [],
        droppedFrames: UInt64 = 0, error: String? = nil, layout: String = "stereo"
    ) throws -> RecordState {
        var object: [String: Any] = [
            "recording": recording, "elapsed_ms": elapsedMS, "files": files,
            "dropped_frames": droppedFrames, "layout": layout,
        ]
        if let error { object["error"] = error }
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(RecordState.self, from: data)
    }
}

extension SstvState {
    /// Build a state from its fields, through the engine's JSON as
    /// `RecordState.make` does: the binding gives it no public memberwise
    /// init. `last` is one picture row in the engine's own keys.
    static func make(
        enabled: Bool = true, receiving: Bool = false, seq: UInt64 = 0, mode: String? = nil,
        width: Int = 0, height: Int = 0, lines: Int = 0, expectedSecs: Double? = nil,
        elapsedSecs: Double? = nil, startedMS: UInt64? = nil, talker: String? = nil,
        last: [String: Any]? = nil, error: String? = nil
    ) throws -> SstvState {
        var object: [String: Any] = [
            "enabled": enabled, "receiving": receiving, "seq": seq, "width": width,
            "height": height, "lines": lines, "recent": last.map { [$0] } ?? [], "dropped": 0,
        ]
        if let mode { object["mode"] = mode }
        if let expectedSecs { object["expected_secs"] = expectedSecs }
        if let elapsedSecs { object["elapsed_secs"] = elapsedSecs }
        if let startedMS { object["started_ms"] = startedMS }
        if let talker { object["talker"] = talker }
        if let last { object["last"] = last }
        if let error { object["error"] = error }
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(SstvState.self, from: data)
    }
}

/// Errors from the fallback `NullStation` (no real engine available).
public enum NullStationError: Error { case noEngine }

/// A do-nothing station: always idle, commands are no-ops. Used as the app's
/// fallback when a real `Station` can't be constructed, and for SwiftUI previews.
public struct NullStation: StationDriving {
    public init() {}
    public func readSnapshot() throws -> CallSnapshot { .idle }
    public func readEvent() throws -> Event? { nil }
    public func connectWT(destNode: String) throws {}
    public func connectWT(destNode: String, address: String) throws {}
    public func connect(dest: String, calling: String, secret: String?) throws {}
    public func setPTT(_ on: Bool) throws {}
    /// No engine, so nothing can key. Every PTT call is a no-op, as `setPTT` is.
    public func pttSource(_ source: StationPTTSource, on: Bool) throws {}
    public func pttStopAll() throws {}
    public func pttLeasePress(_ source: StationPTTSource, ttl: Duration) throws {}
    public func pttLeaseRenew(_ source: StationPTTSource) throws {}
    public func setTxTimeout(_ timeout: Duration) throws {}
    public func sendDTMF(_ digit: Character) throws {}
    public func sendDTMF(sequence: String) throws {}
    public func cancelDTMF() throws {}
    public func disconnect() throws {}
    public func testSignIn(_ mode: PortalAuth) throws -> SignInTestOutcome {
        throw NullStationError.noEngine
    }
    public func testSignIn(_ mode: PortalAuth, user: String, password: String) throws
        -> SignInTestOutcome
    { .unreachable }
    public var compiledNetworks: CompiledNetworks { .all }
    public func testDMRLogin(
        system: String, host: String, port: UInt16, radioID: UInt32, password: String
    ) throws -> DMRLoginOutcome { throw NullStationError.noEngine }
    public func connectM17(host: String, port: UInt16, module: Character, callsign: String) throws {
    }
    public func m17Disconnect() throws {}
    public func connectDStar(
        host: String, port: UInt16, module: Character, callsign: String,
        reflectorCallsign: String?
    ) throws {
        throw NullStationError.noEngine
    }
    public func dstarDisconnect() throws {}
    /// No engine, so no session — the same answer the real station gives while
    /// idle, which keeps the talker line absent rather than wrong.
    public func dstarState() throws -> DStarState? { nil }
    /// No engine, so no session — the same answer the real station gives
    /// while idle, which keeps the last-heard line absent rather than wrong.
    public func m17State() throws -> M17State? { nil }
    /// No engine, so nobody has been heard.
    public func heard() throws -> [HeardEntry] { [] }
    /// No engine, so nothing to record.
    public func recordStart(
        directory: String, layout: RecordingLayout, frames: Bool, label: String,
        utcOffsetSeconds: Int32
    ) throws {
        throw NullStationError.noEngine
    }
    public func recordStop() throws {}
    /// Idle, as a real station is before anything has recorded.
    public func recordState() throws -> RecordState { try RecordState.make() }
    /// No engine, so nothing to log.
    public func packetLogConfigure(
        enabled: Bool, directory: URL?, maxBytes: Int64, utcOffsetSeconds: Int32
    ) throws {
        if enabled { throw NullStationError.noEngine }
    }
    public func packetLogCallEnded() throws {}
    /// Off, as a real station is before anything has logged.
    public func packetLogState() throws -> PacketLogState {
        PacketLogState(capturing: false, openCalls: 0, usedBytes: 0, dropped: 0, error: nil)
    }
    /// No engine, so nothing to decode. Quiet rather than an error: SSTV
    /// is configured by itself at launch, not by a press.
    public func sstvConfigure(enabled: Bool, directory: String, utcOffsetSeconds: Int32) throws {}
    public func sstvSetContext(network: String, target: String, talker: String?) throws {}
    /// Off, as a real station is before decoding starts.
    public func sstvState() throws -> SstvState { try SstvState.make(enabled: false) }
    public func sstvFrame() throws -> SstvFrame? { nil }
    /// No engine: sending is not allowed, there are no modes, and nothing is
    /// going out.
    public func setPictureSendingAllowed(_ allowed: Bool) throws {}
    public func pictureSendingAllowed() throws -> Bool { false }
    public func pictureModes() throws -> PictureModes {
        PictureModes(defaultIndex: 0, leadSecs: 0, modes: [])
    }
    public func preparePicture(
        rgba: Data, width: Int, height: Int, mode: PictureMode, framing: PictureFraming
    ) throws -> PreparedPicture {
        throw NullStationError.noEngine
    }
    public func sendPicture() throws { throw NullStationError.noEngine }
    public func cancelPicture() throws {}
    public func discardPicture() throws {}
    public func pictureState() throws -> PictureSendState {
        PictureSendState(phase: .idle, pending: false, allowed: false)
    }
    public func connectYSF(host: String, callsign: String, options: String?) throws {
        throw NullStationError.noEngine
    }
    public func ysfDisconnect() throws {}
    /// No engine, so no link — the same answer the real station gives while
    /// idle, which keeps the last-heard line absent rather than wrong.
    public func ysfState() throws -> YSFState? { nil }
    public func connectNXDN(
        host: String, callsign: String, radioID: UInt16, talkgroup: UInt16
    ) throws {
        throw NullStationError.noEngine
    }
    public func nxdnDisconnect() throws {}
    /// No engine, so no link — the same answer the real station gives while
    /// idle, which keeps the last-heard line absent rather than wrong.
    public func nxdnState() throws -> NXDNState? { nil }
    public func connectDMR(
        system: String, host: String, port: UInt16, radioID: UInt32, callsign: String,
        talkgroup: UInt32, timeslot: UInt8, password: String
    ) throws {
        throw NullStationError.noEngine
    }
    public func dmrDisconnect() throws {}
    /// No engine, so no link — the same answer the real station gives while
    /// idle, which keeps the last-heard line absent rather than wrong.
    public func dmrState() throws -> DMRState? { nil }
    public func connectP25(host: String, callsign: String) throws {
        throw NullStationError.noEngine
    }
    public func p25Disconnect() throws {}
    /// No engine, so no link — the same answer the real station gives while
    /// idle, which keeps the last-heard line absent rather than wrong.
    public func p25State() throws -> P25State? { nil }
    public func echolinkLogin(callsign: String, password: String, servers: [String]) throws {
        throw NullStationError.noEngine
    }
    public func echolinkLogout() throws {}
    public func echolinkConnect(_ target: String) throws {
        throw NullStationError.noEngine
    }
    public func echolinkDisconnect() throws {}
    public func echolinkSendChat(_ text: String) throws {}
    public func echolinkSetLocation(_ text: String) throws {}
    /// No engine, so no login — the same answer the real station gives while
    /// logged out.
    public func echolinkState() throws -> EchoLinkState? { nil }
    /// No engine, so no directory list.
    public func echolinkStations() throws -> [EchoLinkStationEntry] { [] }
    /// No engine, so no directory to ask.
    public func echolinkRefreshList() throws -> Bool { throw NullStationError.noEngine }
    public func setCodecDirs(_ dirs: [String]) throws {}
    public func setVocoderTrust(_ serials: [String]) throws {}
    public func setVocoderChoice(stick: String, chips: [String: String]) throws {}
    /// No engine, so no sticks: Automatic and an empty list.
    public func vocoderSticks() throws -> VocoderStickReport {
        VocoderStickReport(choice: "auto", notice: nil, sticks: [])
    }
    public func listInputs() throws -> [String] { [] }
    public func listOutputs() throws -> [String] { [] }
    public func setDevices(input: String?, output: String?) throws {}
    public func setInputGain(_ gain: Float) throws {}
    public func setOutputGain(_ gain: Float) throws {}
    public func setCompression(_ on: Bool) throws {}
    public func setCompressionLevel(_ level: Float) throws {}
    public func setTxTrim(_ gain: Float) throws {}
    public func setNoiseReduction(_ on: Bool) throws {}
    public func setDenoiseStrength(_ level: Float) throws {}
    public func setRxCompression(_ on: Bool) throws {}
    public func setRxCompressionLevel(_ level: Float) throws {}
    public func setRxJitter(enabled: Bool, minMs: UInt32, maxMs: UInt32) throws {}
    public func setSpectrumDecay(dbPerSecond: Float) throws {}
    public func monitorStart(input: String?) throws {}
    public func monitorStop() throws {}
    public func micSpectrum() throws -> [Float] { [] }
    public func micSpectrumTopHz() throws -> Double? { nil }
    public func txSpectrum() throws -> [Float] { [] }
    public func rxSpectrum() throws -> [Float] { [] }
    public func callSpectrumTopHz() throws -> Double? { nil }
    public func micSpectrumFrames(after: UInt64) throws -> (frames: [[Float]], next: UInt64) {
        ([], after)
    }
    public func txSpectrumFrames(after: UInt64) throws -> (frames: [[Float]], next: UInt64) {
        ([], after)
    }
    public func rxSpectrumFrames(after: UInt64) throws -> (frames: [[Float]], next: UInt64) {
        ([], after)
    }
    public func micSpectrumFramesPerSecond() throws -> Double? { nil }
    public func callSpectrumFramesPerSecond() throws -> Double? { nil }
    public func characterize(harmonicComb: Bool, peakMarginDb: Float?, thresholdDbfs: Float?)
        throws -> String
    { "" }
    public func setMicProfile(_ json: String?) throws {}
}

extension CallSession {
    /// The `StationConfig` a real station is built from: portal credentials plus
    /// the codec policy, which is always `prefer_slin16` — wideband is always on
    /// (astar-e542) and the node decides the narrowband fallback in IAX2
    /// negotiation. Pure, so tests can prove the wiring without constructing an
    /// engine (astar-eb6c).
    public static func stationConfig(
        credentials: Credentials?, audio: AudioSettings, vocoderSerials: [String] = [],
        appClientId: String? = nil, portalAuth: PortalAuth = AllStarSignIn.defaultMethod
    ) -> StationConfig {
        var config = StationConfig()
        // AllStarLink AppAuth's per-install id. Not a credential: it only
        // rate-limits.
        config.appClientId = appClientId
        // How it signs in: Settings → AllStarLink account → Advanced.
        config.portalAuth = portalAuth
        // The only sticks the engine may open (vocoder trust). Empty — a Mac
        // nobody has added a stick on — opens no vocoder port at all.
        config.vocoderSerials = vocoderSerials
        if let c = credentials {
            config.portalUser = c.portalUser
            config.portalPass = c.portalPass
            // No node: the API mint needs none, and the engine's legacy scrape
            // (which does) is therefore unreachable from the app.
        }
        config.codecPolicy = audio.codecPolicyString
        return config
    }

    /// Build a real `Station` from optional portal credentials + the persisted
    /// audio settings (for construction-time knobs like the codec policy),
    /// returning it plus whether the WT path is available. Falls back to
    /// `NullStation` if the engine can't be constructed (so the UI always has a
    /// session). The password is consumed into the config here and never retained.
    public static func makeStation(
        credentials: Credentials?, audio: AudioSettings,
        vocoderTrust: VocoderTrustStore = UserDefaultsVocoderTrustStore()
    ) -> (
        station: StationDriving, hasCredentials: Bool
    ) {
        let config = stationConfig(
            credentials: credentials, audio: audio,
            vocoderSerials: vocoderTrust.load().map(\.trustEntry),
            appClientId: AppAuthClientID.load(), portalAuth: AllStarSignIn.load())
        if let station = try? Station(config: config) {
            return (station, credentials != nil)
        }
        NSLog("[astar] makeStation: real Station construction FAILED — using NullStation")
        return (NullStation(), false)
    }

    /// Build the app's live session, loading any saved AllStar credentials from
    /// the store. Credentials are required to dial: without them `connect`
    /// refuses with `ConnectError.needsAccount` (see `CallSession.connect`).
    ///
    /// The audio settings are read BEFORE the station is built — the codec
    /// policy (always prefer_slin16, astar-e542) only applies at engine
    /// construction (astar-eb6c).
    public static func live(
        store: CredentialStore = KeychainCredentialStore(),
        dmrPasswords: DmrPasswordStore = KeychainDmrPasswordStore(),
        echolinkPasswords: EchoLinkCredentialStore = KeychainEchoLinkCredentialStore(),
        audioStore: AudioSettingsStore = UserDefaultsAudioSettingsStore(),
        audioSession: CallAudioSession = NoCallAudioSession(),
        pictureSendingCompiled: Bool = PlatformCapabilities.pictureSendingCompiled
    ) -> CallSession {
        let audio = audioStore.load()
        let credentials = store.load()
        let (station, hasCredentials) = makeStation(credentials: credentials, audio: audio)
        // m17: whether a Codec 2 backend resolved (astar-8c4d). Worth a launch
        // line — "M17 doesn't work" is otherwise indistinguishable from "M17 is
        // there but the codec never loaded", and that was the whole failure mode
        // before Codec 2 was linked in.
        NSLog(
            "[astar] live: station=%@ hasCredentials=%@ codecPolicy=%@ m17=%@",
            station is NullStation ? "NULL" : "real", hasCredentials ? "yes" : "no",
            audio.codecPolicyString,
            (try? station.readSnapshot().m17Available) == true ? "available" : "unavailable")
        // `credentials` is also passed through for the M17 callsign prefill
        // (astar-c2e5/iax-f2b8 Task 8) — many hams reuse their portal login as
        // their callsign; see `CallSession.callsignPrefill(from:)`.
        // The DMR password store goes in beside the account: those passwords
        // are read at the moment of a dial and handed straight to the engine,
        // so the session holds the STORE and never a password. A separate
        // Keychain item from `store`'s, and a separate lifetime — see
        // `DmrPasswordStore`. The EchoLink password store goes in the same
        // way, in an item of its own.
        let session = CallSession(
            station: station, hasCredentials: hasCredentials, credentials: credentials,
            dmrPasswords: dmrPasswords, echolinkPasswords: echolinkPasswords,
            credentialStore: store,
            pictureSendingCompiled: pictureSendingCompiled, audioSession: audioSession)
        session.applyAudioSettings(audio)  // restore saved devices + gains
        return session
    }
}
