// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import Foundation

/// The slice of the AstarStation `Station` that `CallSession` drives. Abstracted
/// to a protocol so the session can be tested with a fake (no audio/network).
public protocol StationDriving {
    func readSnapshot() throws -> CallSnapshot
    func readEvent() throws -> Event?
    /// Authenticated AllStar WebTransceiver dial (needs portal creds in the station).
    func connectWT(destNode: String) throws
    /// WebTransceiver dial to an explicit `address` ("host:port", IP or hostname),
    /// bypassing registrar resolution. Mints the same WT token (auth unchanged) but
    /// dials `address` instead of the node's registrar-advertised IP — for reaching
    /// a node whose published address is unroutable from here (e.g. your own node on
    /// localhost / LAN, NAT-hairpin case). Pending IAX binding iax-5991.
    func connectWT(destNode: String, address: String) throws
    /// Generic IAX2 dial (the guest/unauthenticated path, e.g. the parrot).
    func connect(dest: String, calling: String, secret: String?) throws
    func setPTT(_ on: Bool) throws

    // MARK: PTT sources (the engine's arbiter)
    //
    // There are no default implementations: a conformer that forgot one would
    // otherwise key or unkey silently through a no-op. Each mirrors the
    // `Station` method of the same name 1:1.

    /// Press or release one source. The engine keys while ANY source holds, so
    /// releasing one never cuts off another. A release is never refused. A
    /// press of `.bluetooth` throws -24: Bluetooth keys only through
    /// `pttLeasePress`, so every Bluetooth hold has an engine deadline.
    func pttSource(_ source: StationPTTSource, on: Bool) throws
    /// Release every source, latch every one that was holding, and unkey. This
    /// is the universal stop.
    func pttStopAll() throws
    /// Press `.bluetooth` under a lease the engine expires by itself unless it
    /// is renewed.
    func pttLeasePress(_ source: StationPTTSource, ttl: Duration) throws
    /// Extend a held lease. It never presses, and throws when no lease is held.
    func pttLeaseRenew(_ source: StationPTTSource) throws
    /// Set the one transmit time-out (60...600 s). Anything else throws and
    /// leaves the old value in force, because the time-out can never be off.
    func setTxTimeout(_ timeout: Duration) throws
    /// Send a single DTMF digit to the active call as one fixed-duration in-band
    /// tone (the binding owns the ~250 ms duration). Throws while idle or on an
    /// invalid digit. Mirrors `Station.sendDTMF(_:)` 1:1. Kept for engine
    /// parity; the dialpad sends via `sendDTMF(sequence:)` (astar-7d21).
    func sendDTMF(_ digit: Character) throws
    /// Send a multi-digit DTMF command as one engine-timed sequence
    /// (astar-7d21 / iax-4b7a): ~250 ms tone + ~100 ms gap per digit.
    /// All-or-nothing validation (any non-DTMF character throws, nothing
    /// sent); throws while idle or while a sequence is already playing. The
    /// queue advances on snapshot polls; progress arrives via
    /// `CallSnapshot.dtmfPlayed`/`dtmfTotal`. Mirrors
    /// `Station.sendDTMF(sequence:)` 1:1.
    func sendDTMF(sequence: String) throws
    /// Drop the un-played remainder of a `sendDTMF(sequence:)` command — the
    /// Stop button. Safe when nothing is playing. Mirrors
    /// `Station.cancelDTMF()` 1:1.
    func cancelDTMF() throws
    /// Set the live spectrum peak-hold decay in dB/second (the engine clamps,
    /// default 800). Scrubs every analyzer that is currently live (mic monitor,
    /// active-call TX/RX) at once. Mirrors `Station.setSpectrumDecay(dbPerSecond:)`.
    func setSpectrumDecay(dbPerSecond: Float) throws
    func disconnect() throws
    /// Sign in to AllStarLink by `mode` without placing a call, then discard
    /// the token. The method the station's calls use is not changed. Blocks on
    /// the network. Mirrors `Station.testSignIn(_:)` 1:1.
    func testSignIn(_ mode: PortalAuth) throws -> SignInTestOutcome
    /// `testSignIn(_:)` with a callsign and password the user just typed,
    /// used for this one call and stored nowhere. Mirrors
    /// `Station.testSignIn(_:user:password:)` 1:1.
    func testSignIn(_ mode: PortalAuth, user: String, password: String) throws
        -> SignInTestOutcome
    /// The networks this engine carries (AllStarLink always, so it has no
    /// entry). Mirrors `Station.compiledNetworks`.
    var compiledNetworks: CompiledNetworks { get }
    /// Change the AllStarLink sign-in method the next mint uses. Mirrors
    /// `Station.setPortalAuth(_:)`; a no-op by default for stations without
    /// an engine and for test fakes.
    func setPortalAuth(_ mode: PortalAuth) throws

    // MARK: M17 (iax-f2b8 Task 8)

    /// Connect to an M17 reflector: resolves `host`/`port` and opens a full-transceive
    /// session on `module`, mutually exclusive with an active IAX2 call. Mirrors
    /// `Station.connectM17(host:port:module:callsign:)` 1:1.
    func connectM17(host: String, port: UInt16, module: Character, callsign: String) throws
    /// Disconnect the live M17 session, if any. Idempotent — a no-op while idle.
    /// Mirrors `Station.m17Disconnect()` 1:1.
    func m17Disconnect() throws

    /// Set extra directories to search for a runtime `libcodec2`, ahead of the hard-coded
    /// system paths — e.g. to point at an app bundle's own copy of the library. Call before
    /// `connectM17`; it does not affect a session already in progress. Mirrors
    /// `Station.setCodecDirs(_:)` 1:1.
    func setCodecDirs(_ dirs: [String]) throws

    // MARK: Vocoder trust

    /// Replace the vocoder trust list: the USB serials of the AMBE sticks a
    /// D-Star/YSF/NXDN/DMR connect may open. Empty trusts nothing, and the
    /// engine then opens no vocoder port at all. Mirrors
    /// `Station.setVocoderTrust(_:)` 1:1.
    func setVocoderTrust(_ serials: [String]) throws

    /// Choose which trusted stick is tried first: `"auto"` or a serial, with
    /// the PRODID of each trusted stick. Mirrors
    /// `Station.setVocoderChoice(stick:chips:)` 1:1.
    func setVocoderChoice(stick: String, chips: [String: String]) throws

    /// The stick list: the saved choice and one row per trusted stick.
    /// Mirrors `Station.vocoderSticks()` 1:1.
    func vocoderSticks() throws -> VocoderStickReport

    /// Choose D-Star's vocoder: the dongle (the default) or the software
    /// vocoder. D-Star only. Mirrors `Station.setDStarVocoder(_:)` 1:1.
    func setDStarVocoder(_ vocoder: DStarVocoder) throws

    /// Choose P25 Phase 1's vocoder: OP25's IMBE (the default) or the
    /// experimental vocals vocoder. Mirrors `Station.setP25Vocoder(_:)` 1:1.
    func setP25Vocoder(_ vocoder: P25Vocoder) throws

    /// Choose M17's Codec 2: astar's own (the default) or the LGPL
    /// reference. Mirrors `Station.setM17Vocoder(_:)` 1:1.
    func setM17Vocoder(_ vocoder: M17Vocoder) throws

    // MARK: D-Star (iax-4c8e)

    /// Connect to a D-Star reflector over DExtra and open a full-transceive
    /// session on `module`, mutually exclusive with an IAX2 call and an M17
    /// session. Mirrors `Station.connectDStar(host:port:module:callsign:
    /// reflectorCallsign:)` 1:1.
    ///
    /// This opens the vocoder `setDStarVocoder(_:)` chose — a ThumbDV AMBE
    /// dongle by default — and fails when it is not there. Nothing falls back
    /// to the other vocoder, which is why callers gate on
    /// `CallSnapshot.dstarAvailable` rather than calling speculatively.
    ///
    /// `reflectorCallsign` names the destination the way the directories list
    /// it ("XRF836") and fills the transmitted header's RPT1/RPT2. `nil`
    /// derives it from `host`'s first DNS label, which is right for a
    /// reflector reached by its published hostname and wrong for a bare IP —
    /// so the directory path always passes it explicitly.
    ///
    /// Blocks for a serial scan plus a per-port dongle init before it touches
    /// the network. Call it off the main thread.
    func connectDStar(
        host: String, port: UInt16, module: Character, callsign: String,
        reflectorCallsign: String?
    ) throws
    /// Disconnect the live D-Star session, if any. Idempotent — a no-op while
    /// idle. Mirrors `Station.dstarDisconnect()` 1:1.
    func dstarDisconnect() throws
    /// The live D-Star session's own state — link, last-heard talker, slow-data
    /// text — or `nil` when none is active. Mirrors `Station.dstarState()` 1:1.
    ///
    /// Costlier than `readSnapshot()`: it crosses the ABI with a buffer and
    /// parses JSON. Poll the snapshot for meters; call this at UI rate.
    func dstarState() throws -> DStarState?
    /// The live M17 session's own state — link, whether a stream is arriving,
    /// PTT, and the last-heard talker — or `nil` when none is active. Mirrors
    /// `Station.m17State()` 1:1.
    ///
    /// Costlier than `readSnapshot()`: it crosses the ABI with a buffer and
    /// parses JSON. Poll the snapshot for meters; call this at UI rate.
    func m17State() throws -> M17State?
    /// Station.heard() 1:1.
    func heard() throws -> [HeardEntry]

    // MARK: Recording

    /// Start recording the live call or digital session into `directory`.
    /// `label` is the `<network> <node or reflector>` part of each file name
    /// and `utcOffsetSeconds` puts local time in it. Mirrors
    /// `Station.recordStart(directory:layout:frames:label:utcOffsetSeconds:)`
    /// 1:1. Creates files; call it off the main thread.
    func recordStart(
        directory: String, layout: RecordingLayout, frames: Bool, label: String,
        utcOffsetSeconds: Int32
    ) throws
    /// Stop the recording, if one runs, and finish its files. Idempotent.
    /// Joins the recorder; call it off the main thread.
    func recordStop() throws
    /// The recorder's state. Crosses the ABI with JSON, so the session reads
    /// it at most twice a second.
    func recordState() throws -> RecordState

    // MARK: Packet log

    /// Turn the packet log on or off, or point it at another folder. Mirrors
    /// `Station.packetLogConfigure(enabled:directory:maxBytes:utcOffsetSeconds:)`
    /// 1:1. Joins the writer thread; call it off the main thread.
    func packetLogConfigure(
        enabled: Bool, directory: URL?, maxBytes: Int64, utcOffsetSeconds: Int32
    ) throws
    /// Tell the engine the captured call ended, so the log stops. Mirrors
    /// `Station.packetLogCallEnded()`. Joins the writer thread; call it off
    /// the main thread.
    func packetLogCallEnded() throws
    /// The packet log's state. Cheap, and never waits on a change in progress.
    func packetLogState() throws -> PacketLogState

    // MARK: SSTV

    /// Turn SSTV decoding of heard audio on or off, saving pictures as PNG in
    /// `directory`. Mirrors `Station.sstvConfigure(enabled:directory:
    /// utcOffsetSeconds:)` 1:1. Starts or stops the decoder thread; call it
    /// off the main thread. Receive only: nothing here can send a picture.
    func sstvConfigure(enabled: Bool, directory: String, utcOffsetSeconds: Int32) throws
    /// Say what the station is connected to, so a picture that starts is
    /// filed under it. Cheap.
    func sstvSetContext(network: String, target: String, talker: String?) throws
    /// The decoder's state. Crosses the ABI with JSON, so the session reads
    /// it at most twice a second. Reading it also lets the engine release
    /// a jitter-buffer hold whose picture never said it ended.
    func sstvState() throws -> SstvState
    /// The last finished picture's pixels, or `nil` when none has finished.
    func sstvFrame() throws -> SstvFrame?

    // MARK: SSTV picture sending
    //
    // Mirror `Station`'s picture calls (StationPicture.swift) 1:1. Whether
    // the station may send at all is one switch, pushed by
    // `CallSession.pushPictureAllowed()`.

    /// Allow or stop allowing the station to send pictures. Turning it off
    /// stops a picture going out. Cheap.
    func setPictureSendingAllowed(_ allowed: Bool) throws
    func pictureSendingAllowed() throws -> Bool
    /// The modes a picture can be sent in.
    func pictureModes() throws -> PictureModes
    /// Fit an image to `mode` and keep it as the pending picture. Slow for a
    /// big photo: call off the main thread.
    func preparePicture(
        rgba: Data, width: Int, height: Int, mode: PictureMode, framing: PictureFraming
    ) throws -> PreparedPicture
    /// Send the pending picture on the current call.
    func sendPicture() throws
    /// Stop the picture going out and unkey.
    func cancelPicture() throws
    /// Drop the pending picture without sending it.
    func discardPicture() throws
    func pictureState() throws -> PictureSendState

    // MARK: System Fusion

    /// Link to a YSFReflector and decode the audio on it, mutually exclusive
    /// with every other network. Mirrors `Station.connectYSF(host:callsign:
    /// options:)` 1:1 — `host` is `host:port`, because YSF standardises no
    /// port and every directory row carries its own.
    ///
    /// RECEIVE ONLY: there is no YSF transmit path, so nothing should offer
    /// PTT while a link is live.
    ///
    /// HARDWARE-ONLY, from the same ThumbDV D-Star needs, so callers gate on
    /// `CallSnapshot.ysfAvailable` rather than calling speculatively. Blocks
    /// for a serial scan plus a per-port dongle init; call it off the main
    /// thread.
    func connectYSF(host: String, callsign: String, options: String?) throws
    /// Disconnect the live YSF link, if any. Idempotent — a no-op while idle.
    func ysfDisconnect() throws
    /// The live YSF link's own state — link, last heard, whether a
    /// transmission is in progress, and any mode astar could not decode — or
    /// `nil` when none is active.
    ///
    /// Costlier than `readSnapshot()`: it crosses the ABI with a buffer and
    /// parses JSON. Poll the snapshot for meters; call this at UI rate.
    func ysfState() throws -> YSFState?

    // MARK: NXDN

    /// Link to an NXDNReflector and decode the audio on it, mutually
    /// exclusive with every other network. Mirrors
    /// `Station.connectNXDN(host:callsign:radioID:talkgroup:)` 1:1 — `host`
    /// is `host:port`, because NXDN publishes a port per reflector.
    ///
    /// `radioID` is the operator's own NXDN number and `talkgroup` the TG to
    /// join; both are 16-bit because NXDN addresses stations by number, not
    /// by callsign, and a reflector relays exactly one talkgroup.
    ///
    /// RECEIVE ONLY: there is no NXDN transmit path, so nothing should offer
    /// PTT while a link is live.
    ///
    /// HARDWARE-ONLY, from the same ThumbDV D-Star and YSF need, so callers
    /// gate on `CallSnapshot.nxdnAvailable` rather than calling
    /// speculatively. Blocks for a serial scan plus a per-port dongle init;
    /// call it off the main thread.
    func connectNXDN(host: String, callsign: String, radioID: UInt16, talkgroup: UInt16) throws
    /// Disconnect the live NXDN link, if any. Idempotent — a no-op while idle.
    func nxdnDisconnect() throws
    /// The live NXDN link's own state — link, the last id heard, and whether
    /// a transmission is in progress — or `nil` when none is active.
    ///
    /// Costlier than `readSnapshot()`: it crosses the ABI with a buffer and
    /// parses JSON. Poll the snapshot for meters; call this at UI rate.
    func nxdnState() throws -> NXDNState?

    // MARK: DMR

    /// Link to a DMR master's talkgroup and decode the audio on it, mutually
    /// exclusive with every other network. Mirrors
    /// `Station.connectDMR(system:host:port:radioID:callsign:talkgroup:timeslot:password:)`
    /// 1:1.
    ///
    /// A DMR target is FOUR things — `system` (which network's login),
    /// `host`/`port` (which master), `talkgroup` (which room) and `timeslot`
    /// (which slot) — because a talkgroup number names nothing on its own:
    /// TG 91 exists on several of these networks and is a different room on
    /// each. `radioID` is the operator's 24-bit radioid.net registration, and
    /// `callsign` rides only in the login, since a `DMRD` frame carries a
    /// number and no callsign at all.
    ///
    /// `password` is the master password — a per-network SECRET. It is an
    /// in-arg and nothing else: it is not stored on the session, never
    /// published, never logged, and there is no field on a snapshot, an event
    /// or an error it could occupy.
    ///
    /// RECEIVE ONLY: there is no DMR transmit path, so nothing should offer
    /// PTT while a link is live.
    ///
    /// HARDWARE-ONLY, from the same ThumbDV D-Star, YSF and NXDN need, so
    /// callers gate on `CallSnapshot.dmrAvailable` rather than calling
    /// speculatively. Blocks for a serial scan, a per-port dongle init and
    /// then a multi-round-trip login; call it off the main thread.
    func connectDMR(
        system: String, host: String, port: UInt16, radioID: UInt32, callsign: String,
        talkgroup: UInt32, timeslot: UInt8, password: String
    ) throws
    /// Disconnect the live DMR link, if any. Idempotent — a no-op while idle.
    func dmrDisconnect() throws
    /// Log in to a DMR server and leave again, to test a password without
    /// linking. Blocks for up to 8 seconds, and throws while a call is live.
    /// Mirrors `Station.testDMRLogin(system:host:port:radioID:password:)` 1:1.
    func testDMRLogin(
        system: String, host: String, port: UInt16, radioID: UInt32, password: String
    ) throws -> DMRLoginOutcome
    /// The live DMR link's own state — link stage, why a failed login failed,
    /// the last id heard, and whether a transmission is in progress — or `nil`
    /// when none is active. Credential-free: the master password is nowhere in
    /// it.
    ///
    /// Costlier than `readSnapshot()`: it crosses the ABI with a buffer and
    /// parses JSON. Poll the snapshot for meters; call this at UI rate.
    func dmrState() throws -> DMRState?

    // MARK: P25

    /// Link to a P25Reflector and decode the audio on it, mutually exclusive
    /// with every other network. Mirrors `Station.connectP25(host:callsign:)`
    /// 1:1 — `host` is `host:port` (a bare host gets 41000).
    ///
    /// No talkgroup and no radio ID: a P25Reflector relays one talkgroup and
    /// identifies a client by callsign, so the talkgroup a directory row
    /// names is a label for the operator, never something sent.
    ///
    /// RECEIVE ONLY: there is no P25 transmit path, so nothing should offer
    /// PTT while a link is live.
    ///
    /// SOFTWARE, so a BUILD fact rather than a hardware one: callers gate on
    /// `CallSnapshot.p25Available`. No dongle is opened. Blocks for a name
    /// lookup and the link handshake; call it off the main thread.
    func connectP25(host: String, callsign: String) throws
    /// Disconnect the live P25 link, if any. Idempotent — a no-op while idle.
    func p25Disconnect() throws
    /// The live P25 link's own state — link stage, the last talker heard,
    /// whether a transmission is in progress and whether it is encrypted — or
    /// `nil` when none is active. A link that ended `failed` stays here until
    /// it is disconnected.
    ///
    /// Costlier than `readSnapshot()`: it crosses the ABI with a buffer and
    /// parses JSON. Poll the snapshot for meters; call this at UI rate.
    func p25State() throws -> P25State?

    // MARK: EchoLink

    /// Start logging in to the EchoLink directory as `callsign`, trying
    /// `servers` in turn. Returns at once; `echolinkState()` shows the login
    /// finish or fail. Mirrors `Station.echolinkLogin(callsign:password:
    /// servers:)` 1:1.
    ///
    /// `password` is a SECRET and an in-arg only: read from the Keychain at
    /// the moment of the login and handed straight here, never stored on the
    /// session, published, exported or logged.
    func echolinkLogin(callsign: String, password: String, servers: [String]) throws
    /// Hang up any EchoLink call and log off the directory.
    ///
    /// BLOCKS: the logoff waits on any directory exchange already in flight,
    /// which can take over a minute. Never call it on the main thread.
    func echolinkLogout() throws
    /// Call an EchoLink station by node number or listed callsign. Calling is
    /// always a person's action. Opens sockets and the output audio device
    /// before it returns, so call it off the main thread.
    func echolinkConnect(_ target: String) throws
    /// Hang up the EchoLink call, if any; the login stays up. Idempotent.
    func echolinkDisconnect() throws
    /// Send one line of text chat to the station on the call.
    func echolinkSendChat(_ text: String) throws
    /// Set the location text other stations see beside the callsign.
    func echolinkSetLocation(_ text: String) throws
    /// Where the login and the call stand, or `nil` when logged out with
    /// nothing to say. Has no password field. Crosses the ABI with a buffer
    /// and parses JSON: call it at UI rate.
    func echolinkState() throws -> EchoLinkState?
    /// The directory's latest station list; empty when not logged in.
    func echolinkStations() throws -> [EchoLinkStationEntry]
    /// Ask the directory for a fresh station list now. `true` when it was
    /// asked; `false` when the last list came less than 30 s ago and nothing
    /// was asked. Throws when not logged in. Sends a request to the
    /// directory, so call it off the main thread.
    @discardableResult
    func echolinkRefreshList() throws -> Bool

    // Audio device selection + gain. Mirrors `Station`'s methods 1:1; a `nil`
    // device selects the system default for that direction.
    func listInputs() throws -> [String]
    func listOutputs() throws -> [String]
    func setDevices(input: String?, output: String?) throws
    func setInputGain(_ gain: Float) throws
    /// Set the output (RX/speaker) gain multiplier. Engine range `0.0...4.0`
    /// (iax-a4e7); the Quick-settings UI only offers `1.0...4.0` — the
    /// internal half-duplex mute still uses this API directly with `0`.
    func setOutputGain(_ gain: Float) throws

    // Speaker monitor: a listen-only copy of the output on a second device.
    // Mirror `Station`'s methods 1:1. `nil` device turns the monitor off.
    func setMonitorDevice(_ device: String?) throws
    func setMonitorGain(_ gain: Float) throws
    func setMonitorMuted(_ muted: Bool) throws
    func monitorState() -> MonitorStatus

    // Mic processing toggles. Mirror `Station`'s methods 1:1; take effect on the
    // live (and next) call's capture lane.
    func setCompression(_ on: Bool) throws
    /// Set the compression strength (0…1). Takes effect on the live capture lane.
    func setCompressionLevel(_ level: Float) throws
    /// Set the TX trim gain (0…4, engine clamps; 1.0 = unity): the always-on
    /// final TX gain stage after compression. Takes effect on the live capture lane.
    func setTxTrim(_ gain: Float) throws
    func setNoiseReduction(_ on: Bool) throws
    /// Set the neural noise-reduction strength (0…1; 1.0 = full, 0.0 =
    /// bypass). No effect while the classical filter+gate chain is running.
    func setDenoiseStrength(_ level: Float) throws

    // Output (RX/speaker) processing toggle. Mirrors `Station`'s methods 1:1
    // (iax-a4e7): automatic leveling of the RECEIVED audio, reusing the
    // mic-path compressor on the output bus. Shared across networks —
    // listener-side, not part of the per-network M17 TX override. Takes
    // effect immediately on the live (and next) call's output bus.
    func setRxCompression(_ on: Bool) throws
    /// Set the RX/output compression strength (0…1). Takes effect immediately
    /// on the live output bus.
    func setRxCompressionLevel(_ level: Float) throws

    /// Configure the RX jitter buffer (iax-rxjb): whether received audio is
    /// played out of the adaptive buffer at all, and the window
    /// (`minMs`...`maxMs`, ms) its depth may live in. Mirrors `Station`'s
    /// method 1:1 — both bounds clamped to `0...500` and a `maxMs` below
    /// `minMs` raised to meet it, so a setting is repaired, never refused.
    /// Takes effect immediately, mid-call. Read the effective values back
    /// from `CallSnapshot`'s `rxJitterBuffer*` fields.
    func setRxJitter(enabled: Bool, minMs: UInt32, maxMs: UInt32) throws

    // Mic characterization (engine FFI, vendored in AstarStation). Monitor opens the
    // mic with no call; spectrum is poll-only (at a `SpectrumPace`); characterize
    // returns opaque JSON; setMicProfile applies it (or clears with nil).
    func monitorStart(input: String?) throws
    func monitorStop() throws
    func micSpectrum() throws -> [Float]
    /// The top of the band `micSpectrum()`'s bins cover, in Hz; `nil` while
    /// not monitoring. The engine decides it from its sample rate.
    func micSpectrumTopHz() throws -> Double?
    /// Live TX/RX voice-band spectra (dBFS bins) for the in-call spectrum;
    /// poll-only (at a `SpectrumPace`). Vendored Station exposes these; NullStation returns [].
    func txSpectrum() throws -> [Float]
    func rxSpectrum() throws -> [Float]
    /// The same for `txSpectrum()` and `rxSpectrum()`, which share one band;
    /// `nil` with no call.
    func callSpectrumTopHz() throws -> Double?
    /// The frames each of the three spectra has made since the cursor `after`,
    /// oldest first, and the cursor for the next call. A frame is what one FFT
    /// came to. `UInt64.max` starts from now and gives none. With nothing
    /// running there are none, and the cursor stays as it is.
    func micSpectrumFrames(after: UInt64) throws -> (frames: [[Float]], next: UInt64)
    func txSpectrumFrames(after: UInt64) throws -> (frames: [[Float]], next: UInt64)
    func rxSpectrumFrames(after: UInt64) throws -> (frames: [[Float]], next: UInt64)
    /// How many frames a second the microphone's spectrum gets, and each of
    /// the call's two; `nil` with nothing running.
    func micSpectrumFramesPerSecond() throws -> Double?
    func callSpectrumFramesPerSecond() throws -> Double?
    /// Two ways to say what counts as a tone, and `thresholdDbfs` wins:
    /// `peakMarginDb` is RELATIVE (how far above the measured noise floor a bin
    /// must stand), `thresholdDbfs` ABSOLUTE (a level in the same dBFS
    /// `micSpectrum()` reports, so what is drawn above the line is what the
    /// detector catches). `nil` for either leaves the engine's own default in
    /// charge.
    func characterize(harmonicComb: Bool, peakMarginDb: Float?, thresholdDbfs: Float?) throws
        -> String
    func setMicProfile(_ json: String?) throws
    /// VOX pre-roll / look-back (ms, the engine clamps to 0...250): audio
    /// captured just before a key-up is sent ahead of the live stream, so
    /// the VOX attack time does not clip the first syllable. 0 = off.
    func setVoxPrerollMs(_ ms: UInt32) throws
}

extension StationDriving {
    public func setPortalAuth(_ mode: PortalAuth) throws {}

    /// Stations with no engine (and test fakes that do not care) have no
    /// monitor: the setters do nothing and the state reads off. The real
    /// `Station` implements all four.
    public func setMonitorDevice(_ device: String?) throws {}
    public func setMonitorGain(_ gain: Float) throws {}
    public func setMonitorMuted(_ muted: Bool) throws {}
    public func monitorState() -> MonitorStatus { .off }

    /// Fakes that do not care accept the length and do nothing with it. The
    /// real `Station` implements it.
    public func setVoxPrerollMs(_ ms: UInt32) throws {}

    /// Stations that have no engine (and test fakes that do not care) accept
    /// the choice and do nothing with it. The real `Station` implements it.
    public func setDStarVocoder(_ vocoder: DStarVocoder) throws {}

    /// Same arrangement as `setDStarVocoder(_:)`.
    public func setP25Vocoder(_ vocoder: P25Vocoder) throws {}

    /// Same arrangement as `setDStarVocoder(_:)`.
    public func setM17Vocoder(_ vocoder: M17Vocoder) throws {}
}
