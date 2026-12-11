// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import AstarStation
    import Foundation

    /// The station behind the offscreen picture check: no engine, no audio, no
    /// network. It answers every read with fixed data, and the picture states
    /// change `snapshot` to move the session from one state to the next.
    ///
    /// Everything that would reach the outside world is a no-op, as in
    /// `NullStation`, whose answers it borrows where the binding's types have
    /// no public initialiser.
    final class ShotStation: StationDriving {
        /// What the next poll reads.
        var snapshot: CallSnapshot = ShotStation.idle

        /// The peak of the fixed receive spectrum. The spectrum change check
        /// lowers it while the levels disclosure is open.
        var rxSpectrumPeak: Float = -15

        /// What `p25State()` answers: `nil` until the P25 picture sets a
        /// live link.
        var p25: P25State?

        /// The device names the pickers list.
        static let inputs = ["MacBook Pro Microphone", "USB Audio Device"]
        static let outputs = ["MacBook Pro Speakers", "USB Audio Device"]

        /// Build facts this check pretends to: M17 and EchoLink are software,
        /// so a shipped build has them; the AMBE networks need a stick on the
        /// desk, and this desk has none.
        static let idle = CallSnapshot(
            status: .idle, ptt: false, remotePTT: false, txDB: -60, rxDB: -60, inputDB: -60,
            rttMS: nil, m17Available: true, echolinkAvailable: true)

        /// A call to the fixed node, answered, quiet.
        static let answered = CallSnapshot(
            status: .answered, ptt: false, remotePTT: false, txDB: -60, rxDB: -60, inputDB: -45,
            rttMS: 42, negotiatedFormat: .slin16, m17Available: true, echolinkAvailable: true)

        /// The meter fraction is (dB + 60) / 60, so these are 86% and 60%.
        static let rxDB86: Float = -8.4
        static let txDB60: Float = -24
        /// A louder transmit level, for the meter change check.
        static let txDBLoud: Float = -9
        /// A quieter receive spectrum peak, for the spectrum change check.
        static let rxSpectrumPeakQuiet: Float = -35

        /// A fixed spectrum: a gentle slope with two humps, in the engine's
        /// −120…0 dBFS range. The same numbers every run.
        static func spectrum(bins: Int = 256, peak: Float) -> [Float] {
            (0..<bins).map { i in
                let x = Float(i) / Float(bins - 1)
                let hump1 = 30 * Float(exp(Double(-pow((x - 0.18) / 0.06, 2))))
                let hump2 = 18 * Float(exp(Double(-pow((x - 0.42) / 0.09, 2))))
                return peak - 60 * x + hump1 + hump2 - 30
            }
        }

        private let null = NullStation()

        func readSnapshot() throws -> CallSnapshot { snapshot }
        func readEvent() throws -> Event? { nil }
        func connectWT(destNode: String) throws {}
        func connectWT(destNode: String, address: String) throws {}
        func connect(dest: String, calling: String, secret: String?) throws {}
        func setPTT(_ on: Bool) throws {}
        func pttSource(_ source: StationPTTSource, on: Bool) throws {}
        func pttStopAll() throws {}
        func pttLeasePress(_ source: StationPTTSource, ttl: Duration) throws {}
        func pttLeaseRenew(_ source: StationPTTSource) throws {}
        func setTxTimeout(_ timeout: Duration) throws {}
        func sendDTMF(_ digit: Character) throws {}
        func sendDTMF(sequence: String) throws {}
        func cancelDTMF() throws {}
        func setSpectrumDecay(dbPerSecond: Float) throws {}
        func disconnect() throws {}
        func testSignIn(_ mode: PortalAuth) throws -> SignInTestOutcome {
            try null.testSignIn(mode)
        }
        func testDMRLogin(
            system: String, host: String, port: UInt16, radioID: UInt32, password: String
        ) throws -> DMRLoginOutcome {
            try null.testDMRLogin(
                system: system, host: host, port: port, radioID: radioID, password: password)
        }
        func connectM17(host: String, port: UInt16, module: Character, callsign: String) throws {}
        func m17Disconnect() throws {}
        func setCodecDirs(_ dirs: [String]) throws {}
        func setVocoderTrust(_ serials: [String]) throws {}
        func connectDStar(
            host: String, port: UInt16, module: Character, callsign: String,
            reflectorCallsign: String?
        ) throws {}
        func dstarDisconnect() throws {}
        func dstarState() throws -> DStarState? { nil }
        func m17State() throws -> M17State? { nil }
        func heard() throws -> [HeardEntry] { [] }
        func recordStart(
            directory: String, layout: RecordingLayout, frames: Bool, label: String,
            utcOffsetSeconds: Int32
        ) throws {}
        func recordStop() throws {}
        func recordState() throws -> RecordState { try null.recordState() }
        func packetLogConfigure(
            enabled: Bool, directory: URL?, maxBytes: Int64, utcOffsetSeconds: Int32
        ) throws {}
        func packetLogCallEnded() throws {}
        func packetLogState() throws -> PacketLogState { try null.packetLogState() }
        func sstvConfigure(enabled: Bool, directory: String, utcOffsetSeconds: Int32) throws {}
        func sstvSetContext(network: String, target: String, talker: String?) throws {}
        func sstvState() throws -> SstvState { try null.sstvState() }
        func sstvFrame() throws -> SstvFrame? { nil }
        func connectYSF(host: String, callsign: String, options: String?) throws {}
        func ysfDisconnect() throws {}
        func ysfState() throws -> YSFState? { nil }
        func connectNXDN(host: String, callsign: String, radioID: UInt16, talkgroup: UInt16) throws
        {}
        func nxdnDisconnect() throws {}
        func nxdnState() throws -> NXDNState? { nil }
        func connectDMR(
            system: String, host: String, port: UInt16, radioID: UInt32, callsign: String,
            talkgroup: UInt32, timeslot: UInt8, password: String
        ) throws {}
        func dmrDisconnect() throws {}
        func dmrState() throws -> DMRState? { nil }
        func connectP25(host: String, callsign: String) throws {}
        func p25Disconnect() throws {}
        func p25State() throws -> P25State? { p25 }
        func echolinkLogin(callsign: String, password: String, servers: [String]) throws {}
        func echolinkLogout() throws {}
        func echolinkConnect(_ target: String) throws {}
        func echolinkDisconnect() throws {}
        func echolinkSendChat(_ text: String) throws {}
        func echolinkSetLocation(_ text: String) throws {}
        func echolinkState() throws -> EchoLinkState? { nil }
        func echolinkStations() throws -> [EchoLinkStationEntry] { [] }
        func echolinkRefreshList() throws -> Bool { false }
        func listInputs() throws -> [String] { Self.inputs }
        func listOutputs() throws -> [String] { Self.outputs }
        func setDevices(input: String?, output: String?) throws {}
        func setInputGain(_ gain: Float) throws {}
        func setOutputGain(_ gain: Float) throws {}
        func setCompression(_ on: Bool) throws {}
        func setCompressionLevel(_ level: Float) throws {}
        func setTxTrim(_ gain: Float) throws {}
        func setNoiseReduction(_ on: Bool) throws {}
        func setDenoiseStrength(_ level: Float) throws {}
        func setRxCompression(_ on: Bool) throws {}
        func setRxCompressionLevel(_ level: Float) throws {}
        func setRxJitter(enabled: Bool, minMs: UInt32, maxMs: UInt32) throws {}
        func monitorStart(input: String?) throws {}
        func monitorStop() throws {}
        func micSpectrum() throws -> [Float] { Self.spectrum(peak: -20) }
        func txSpectrum() throws -> [Float] { Self.spectrum(peak: -25) }
        func rxSpectrum() throws -> [Float] { Self.spectrum(peak: rxSpectrumPeak) }
        func characterize(harmonicComb: Bool, peakMarginDb: Float?, thresholdDbfs: Float?)
            throws -> String
        { "" }
        func setMicProfile(_ json: String?) throws {}
    }
#endif
