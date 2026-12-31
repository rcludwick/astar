// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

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

    /// What the microphone sounds like, the band its bins cover, and what
    /// analyzing it finds: nothing, until a state says otherwise.
    var micBins = ShotStation.spectrum(peak: -20)
    var micTopHz: Double? = 3900
    var characterization = ""
    /// A call has the microphone: as in the engine, the monitor is asked for
    /// without an error but opens nothing, so there is nothing to read.
    var callHasMicrophone = false
    /// What opening the microphone fails with, and every one asked for.
    var monitorError: Error?
    var monitorInputs: [String?] = []

    /// The frames each spectrum has made, for the 3D views' own readings: none
    /// until a test adds some. The pictures draw a fixed history instead.
    var micFrames = Frames()
    var txFrames = Frames()
    var rxFrames = Frames()
    var micFramesPerSecond: Double? = 31.25
    var callFramesPerSecond: Double? = 62.5

    struct Frames {
        var all: [[Float]] = []

        /// What the engine answers for a cursor (`StationDriving`).
        func since(_ after: UInt64) -> (frames: [[Float]], next: UInt64) {
            let count = UInt64(all.count)
            if after == .max { return ([], count) }
            return (Array(all[Int(after > count ? 0 : after)...]), count)
        }
    }

    /// What `p25State()` answers: `nil` until the P25 picture sets a
    /// live link.
    var p25: P25State?

    /// What `m17State()` and `dstarState()` answer, and the stations
    /// `heard()` lists, newest first.
    var m17: M17State?
    var dstar: DStarState?
    var heardList: [HeardEntry] = []

    /// What `echolinkState()` answers: `nil` until a state logs in.
    var echolink: EchoLinkState?

    /// What `echolinkStations()` answers: nobody, until a state lists some.
    var echolinkList: [EchoLinkStationEntry] = []

    /// How far the picture being "sent" has got.
    var picture: PictureSendState.Phase = .idle

    /// Every microphone and speaker level, transmit time-out and spectrum
    /// decay it was given, for the tests that count them.
    var inputGains: [Float] = []
    var outputGains: [Float] = []
    var txTimeouts: [Duration] = []
    var spectrumDecays: [Float] = []
    /// How many pictures it was told to send, for the tests too.
    var picturesSent = 0

    /// The engine's modes, with lengths close to the real ones.
    static let pictureModes = PictureModes(
        defaultIndex: 2, leadSecs: 4,
        modes: [
            PictureMode(index: 0, name: "Robot 36", width: 320, height: 240, seconds: 41.4),
            PictureMode(index: 1, name: "Scottie 1", width: 320, height: 256, seconds: 115.1),
            PictureMode(index: 2, name: "Scottie 2", width: 320, height: 256, seconds: 76.5),
            PictureMode(index: 3, name: "Scottie DX", width: 320, height: 256, seconds: 274.4),
            PictureMode(index: 4, name: "Martin 1", width: 320, height: 256, seconds: 119.7),
            PictureMode(index: 5, name: "Martin 2", width: 320, height: 256, seconds: 63.5),
            PictureMode(index: 6, name: "PD120", width: 640, height: 496, seconds: 131.5),
            PictureMode(index: 7, name: "PD180", width: 640, height: 496, seconds: 192.5),
        ])

    /// A sunset over two hills, as RGB rows. Drawn from the size alone,
    /// so it is the same every run and looks right in every mode.
    static func testImage(width: Int, height: Int) -> Data {
        var rgb = Data(capacity: width * height * 3)
        for row in 0..<height {
            let y = Double(row) / Double(height)
            for column in 0..<width {
                let x = Double(column) / Double(width)
                let across = (x - 0.68) * Double(width) / Double(height)
                let color: (Double, Double, Double)
                if y > 0.78 + 0.07 * sin(x * 7 + 2) {
                    color = (32, 58, 52)
                } else if y > 0.66 + 0.08 * sin(x * 5) {
                    color = (64, 92, 84)
                } else if across * across + (y - 0.42) * (y - 0.42) < 0.012 {
                    color = (255, 236, 170)
                } else {
                    color = (70 + 230 * y, 96 + 100 * y, 170 - 50 * y)
                }
                for part in [color.0, color.1, color.2] {
                    rgb.append(UInt8(min(max(part, 0), 255)))
                }
            }
        }
        return rgb
    }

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
    /// Every key and unkey asked for, and every stop of all. None does
    /// anything.
    private(set) var keyed: [Bool] = []
    private(set) var stops = 0
    func setPTT(_ on: Bool) throws { keyed.append(on) }
    func pttSource(_ source: StationPTTSource, on: Bool) throws { keyed.append(on) }
    func pttStopAll() throws { stops += 1 }
    func pttLeasePress(_ source: StationPTTSource, ttl: Duration) throws {}
    func pttLeaseRenew(_ source: StationPTTSource) throws {}
    func setTxTimeout(_ timeout: Duration) throws { txTimeouts.append(timeout) }
    func sendDTMF(_ digit: Character) throws {}
    func sendDTMF(sequence: String) throws {}
    func cancelDTMF() throws {}
    func setSpectrumDecay(dbPerSecond: Float) throws { spectrumDecays.append(dbPerSecond) }
    func disconnect() throws {}
    func testSignIn(_ mode: PortalAuth) throws -> SignInTestOutcome {
        try null.testSignIn(mode)
    }
    func testSignIn(_ mode: PortalAuth, user: String, password: String) throws
        -> SignInTestOutcome
    { .ok }
    var compiledNetworks: CompiledNetworks { .all }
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
    func setVocoderChoice(stick: String, chips: [String: String]) throws {}
    func vocoderSticks() throws -> VocoderStickReport {
        VocoderStickReport(choice: "auto", notice: nil, sticks: [])
    }
    func connectDStar(
        host: String, port: UInt16, module: Character, callsign: String,
        reflectorCallsign: String?
    ) throws {}
    func dstarDisconnect() throws {}
    func dstarState() throws -> DStarState? { dstar }
    func m17State() throws -> M17State? { m17 }
    func heard() throws -> [HeardEntry] { heardList }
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
    func setPictureSendingAllowed(_ allowed: Bool) throws {}
    func pictureSendingAllowed() throws -> Bool { try null.pictureSendingAllowed() }
    func pictureModes() throws -> PictureModes { Self.pictureModes }
    func preparePicture(
        rgba: Data, width: Int, height: Int, mode: PictureMode, framing: PictureFraming
    ) throws -> PreparedPicture {
        // An image already at the mode's size goes through as it is, which
        // is how the test card shows. Any other is stood in for by the sunset.
        if width == mode.width, height == mode.height, rgba.count == width * height * 4 {
            var rgb = Data(capacity: width * height * 3)
            for pixel in stride(from: 0, to: rgba.count, by: 4) {
                rgb.append(contentsOf: rgba[pixel..<pixel + 3])
            }
            return PreparedPicture(width: width, height: height, rgb: rgb)
        }
        return PreparedPicture(
            width: mode.width, height: mode.height,
            rgb: Self.testImage(width: mode.width, height: mode.height))
    }
    /// Counts the picture and does nothing with it; `picture` says what
    /// the states pretend became of it.
    func sendPicture() throws { picturesSent += 1 }
    func cancelPicture() throws {}
    func discardPicture() throws {}
    func pictureState() throws -> PictureSendState {
        PictureSendState(phase: picture, pending: false, allowed: true)
    }
    func connectYSF(host: String, callsign: String, options: String?) throws {}
    func ysfDisconnect() throws {}
    func ysfState() throws -> YSFState? { nil }
    func connectNXDN(host: String, callsign: String, radioID: UInt16, talkgroup: UInt16) throws {}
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
    func echolinkState() throws -> EchoLinkState? { echolink }
    func echolinkStations() throws -> [EchoLinkStationEntry] { echolinkList }
    func echolinkRefreshList() throws -> Bool { false }
    func listInputs() throws -> [String] { Self.inputs }
    func listOutputs() throws -> [String] { Self.outputs }
    func setDevices(input: String?, output: String?) throws {}
    func setInputGain(_ gain: Float) throws { inputGains.append(gain) }
    func setOutputGain(_ gain: Float) throws { outputGains.append(gain) }
    func setCompression(_ on: Bool) throws {}
    func setCompressionLevel(_ level: Float) throws {}
    func setTxTrim(_ gain: Float) throws {}
    func setNoiseReduction(_ on: Bool) throws {}
    func setDenoiseStrength(_ level: Float) throws {}
    func setRxCompression(_ on: Bool) throws {}
    func setRxCompressionLevel(_ level: Float) throws {}
    func setRxJitter(enabled: Bool, minMs: UInt32, maxMs: UInt32) throws {}
    func monitorStart(input: String?) throws {
        monitorInputs.append(input)
        if let monitorError { throw monitorError }
    }
    private(set) var monitorStops = 0
    func monitorStop() throws { monitorStops += 1 }
    func micSpectrumFrames(after: UInt64) throws -> (frames: [[Float]], next: UInt64) {
        micFrames.since(after)
    }
    func txSpectrumFrames(after: UInt64) throws -> (frames: [[Float]], next: UInt64) {
        txFrames.since(after)
    }
    func rxSpectrumFrames(after: UInt64) throws -> (frames: [[Float]], next: UInt64) {
        rxFrames.since(after)
    }
    func micSpectrumFramesPerSecond() throws -> Double? {
        callHasMicrophone ? nil : micFramesPerSecond
    }
    func callSpectrumFramesPerSecond() throws -> Double? { callFramesPerSecond }
    func micSpectrum() throws -> [Float] { callHasMicrophone ? [] : micBins }
    func txSpectrum() throws -> [Float] { Self.spectrum(peak: -25) }
    func rxSpectrum() throws -> [Float] { Self.spectrum(peak: rxSpectrumPeak) }
    /// As in the app: calls run at 16 kHz, the mic monitor at 8 kHz. So the
    /// pictures show both bands.
    var callTopHz: Double? = 7900
    func callSpectrumTopHz() throws -> Double? { callTopHz }
    func micSpectrumTopHz() throws -> Double? { callHasMicrophone ? nil : micTopHz }
    func characterize(harmonicComb: Bool, peakMarginDb: Float?, thresholdDbfs: Float?)
        throws -> String
    { characterization }
    func setMicProfile(_ json: String?) throws {}
}
