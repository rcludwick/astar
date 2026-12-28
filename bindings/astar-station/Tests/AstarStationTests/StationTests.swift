// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
// StationTests.swift — offline unit tests for the AstarStation Swift wrapper.
//
// No network, no audio hardware: every test exercises only the idle surface of
// a freshly-constructed station. The secret-free invariant is asserted directly.

import CAstarStation
import XCTest

@testable import AstarStation

final class StationTests: XCTestCase {

    func testNewStationSnapshotIsIdle() throws {
        let st = try Station()
        let snap = try st.snapshot()
        XCTAssertEqual(snap.status, .idle)
        XCTAssertNil(snap.rttMS, "fresh station should report unknown rtt")
        XCTAssertFalse(snap.ptt)
        XCTAssertFalse(snap.remotePTT)
        // TX health counters start at zero on a fresh station (iax-9e55).
        XCTAssertEqual(snap.txReanchors, 0)
        XCTAssertEqual(snap.txCaptureOverruns, 0)
        // No call → no negotiated codec (iax-3e53).
        XCTAssertNil(snap.negotiatedFormat)
        // Nothing has stopped on a fresh station (astar-hfpout).
        XCTAssertNil(snap.speakerStopped)
        XCTAssertNil(snap.micStopped)
    }

    func testNoSpectrumBandWhileIdle() throws {
        let st = try Station(config: StationConfig(codecPolicy: "prefer_slin16"))
        XCTAssertNil(try st.micSpectrumTopHz(), "not monitoring")
        XCTAssertNil(try st.callSpectrumTopHz(), "no call")
        XCTAssertNil(try st.micSpectrumFramesPerSecond(), "not monitoring")
        XCTAssertNil(try st.callSpectrumFramesPerSecond(), "no call")
    }

    func testNoSpectrumFramesWhileIdleAndTheCursorIsKept() throws {
        let st = try Station(config: StationConfig(codecPolicy: "prefer_slin16"))
        for cursor in [0, 12, UInt64.max] {
            for read in [st.micSpectrumFrames, st.txSpectrumFrames, st.rxSpectrumFrames] {
                let (frames, next) = try read(cursor)
                XCTAssertEqual(frames, [])
                XCTAssertEqual(next, cursor)
            }
        }
    }

    // MARK: Codec policy (iax-3e53)

    func testCodecPolicyValidStringsConstruct() throws {
        // nil (the default), "", "default", and every documented policy string
        // all construct successfully.
        for policy: String? in
            [nil, "", "default", "ulaw_only", "allow_slin", "prefer_slin", "prefer_slin16"]
        {
            XCTAssertNoThrow(
                try Station(config: StationConfig(codecPolicy: policy)),
                "codecPolicy \(String(describing: policy)) must construct"
            )
        }
    }

    func testCodecPolicyInvalidStringThrows() throws {
        // An unknown policy string fails construction — never a silent default.
        XCTAssertThrowsError(try Station(config: StationConfig(codecPolicy: "opus"))) { error in
            XCTAssertTrue(error is StationError, "expected StationError, got \(error)")
        }
    }

    func testVoiceFormatFriendlyRepresentation() throws {
        // Raw values are the IAX2 format bits carried across the C-ABI.
        XCTAssertEqual(VoiceFormat(rawValue: 4), .g711u)
        XCTAssertEqual(VoiceFormat(rawValue: 8), .g711a)
        XCTAssertEqual(VoiceFormat(rawValue: 64), .slin)
        XCTAssertEqual(VoiceFormat(rawValue: 32768), .slin16)
        // 0 = none/unknown → no case (Snapshot surfaces it as nil).
        XCTAssertNil(VoiceFormat(rawValue: 0))
        // Friendly, display-ready descriptions; slin16 reads as wideband.
        XCTAssertTrue(VoiceFormat.slin16.description.contains("slin16"))
        XCTAssertTrue(VoiceFormat.slin16.description.contains("wideband"))
        XCTAssertTrue(VoiceFormat.g711u.description.contains("8 kHz"))
    }

    func testSetPTTWhileIdleThrowsNotConnected() throws {
        let st = try Station()
        XCTAssertThrowsError(try st.setPTT(true)) { error in
            guard let e = error as? StationError else {
                return XCTFail("expected StationError, got \(error)")
            }
            // IAX_ERR_NOT_CONNECTED == -3
            XCTAssertEqual(e.code, -3)
        }
    }

    // MARK: Recording

    func testRecordStateIsIdleOnANewStation() throws {
        let st = try Station()
        XCTAssertNoThrow(try st.recordStop(), "a stop while idle is a no-op")
        let state = try st.recordState()
        XCTAssertEqual(
            state,
            RecordState(
                recording: false, elapsedMS: 0, files: [], droppedFrames: 0, error: nil,
                layout: "stereo"))
    }

    func testRecordStartWhileIdleThrowsNotConnected() throws {
        let st = try Station()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("astar-swift-record").path
        XCTAssertThrowsError(
            try st.recordStart(
                directory: dir, layout: .stereo, frames: false, label: "AllStar 2000",
                utcOffsetSeconds: 0)
        ) { error in
            // IAX_ERR_NOT_CONNECTED == -3
            XCTAssertEqual((error as? StationError)?.code, -3)
        }
    }

    // MARK: SSTV

    func testSstvStateDecodesIdle() throws {
        let st = try Station()
        let state = try st.sstvState()
        XCTAssertFalse(state.enabled)
        XCTAssertFalse(state.receiving)
        XCTAssertNil(state.last)
        XCTAssertTrue(state.recent.isEmpty)
        let json = Data(
            #"{"enabled":true,"receiving":true,"seq":2,"mode":"PD120","width":640,"height":496,"lines":10,"expected_secs":126.5,"elapsed_secs":3.0,"started_ms":1000,"talker":"N0CALL","last":{"seq":1,"file":"/x/a.png","mode":"Robot 36","network":"AllStar","target":"2000","talker":null,"time_ms":5,"partial":false,"lost":false},"recent":[],"dropped":0,"error":null}"#
                .utf8)
        let decoded = try JSONDecoder().decode(SstvState.self, from: json)
        XCTAssertEqual(decoded.expectedSecs, 126.5)
        XCTAssertEqual(decoded.last?.timeMS, 5)
        XCTAssertEqual(decoded.width, 640)
    }

    func testSstvFrameIsNilWhenIdle() throws {
        let st = try Station()
        XCTAssertNil(try st.sstvFrame())
        try st.sstvSetContext(network: "AllStar", target: "2000", talker: nil)
        try st.sstvSetContext(network: "AllStar", target: "2000", talker: "N0CALL")
    }

    // MARK: Packet log

    func testPacketLogStateDecodes() throws {
        let st = try Station()
        XCTAssertEqual(
            try st.packetLogState(),
            PacketLogState(capturing: false, openCalls: 0, usedBytes: 0, dropped: 0, error: nil))
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("astar-swift-packet-log-\(ProcessInfo.processInfo.processIdentifier)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try st.packetLogConfigure(
            enabled: true, directory: dir, maxBytes: 1 << 30, utcOffsetSeconds: 0)
        XCTAssertTrue(try st.packetLogState().capturing)
        try st.packetLogConfigure(enabled: false, directory: nil, maxBytes: 0, utcOffsetSeconds: 0)
        XCTAssertFalse(try st.packetLogState().capturing)
        let json = Data(
            #"{"capturing":true,"open_calls":1,"used_bytes":123,"dropped":2,"error":"disk full"}"#.utf8)
        XCTAssertEqual(
            try JSONDecoder().decode(PacketLogState.self, from: json),
            PacketLogState(
                capturing: true, openCalls: 1, usedBytes: 123, dropped: 2, error: "disk full"))
    }

    func testPacketLogCallEndedStopsCapture() throws {
        let st = try Station()
        // Nothing running: a no-op.
        try st.packetLogCallEnded()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("astar-swift-packet-log-ended-\(ProcessInfo.processInfo.processIdentifier)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try st.packetLogConfigure(
            enabled: true, directory: dir, maxBytes: 1 << 30, utcOffsetSeconds: 0)
        XCTAssertTrue(try st.packetLogState().capturing)
        try st.packetLogCallEnded()
        XCTAssertFalse(try st.packetLogState().capturing)
    }

    func testRecordErrorCodeHasItsOwnText() {
        // IAX_ERR_RECORD == -23
        XCTAssertEqual(StationError.from(-23).text, "recording error")
        XCTAssertEqual(RecordingLayout.twoMono.rawValue, 1)
        XCTAssertEqual(RecordingLayout.mixed.rawValue, 2)
    }

    func testSendDTMFWhileIdleThrowsNotConnected() throws {
        let st = try Station()
        // Valid DTMF keys — the full 16-key set, A-D included (iax-47ae) — with
        // no active call → not connected (-3).
        for key: Character in ["5", "*", "#", "A", "D"] {
            XCTAssertThrowsError(try st.sendDTMF(key)) { error in
                guard let e = error as? StationError else {
                    return XCTFail("expected StationError, got \(error)")
                }
                XCTAssertEqual(e.code, -3, "\(key) is a valid DTMF key → not-connected")
            }
        }
    }

    func testSendDTMFRejectsNonDialerCharacter() throws {
        let st = try Station()
        // Not one of the 16 DTMF keys (0-9, *, #, A-D) → invalid digit (-15),
        // checked before the not-connected guard.
        for bad: Character in ["E", "x", " ", "+", "é"] {
            XCTAssertThrowsError(try st.sendDTMF(bad)) { error in
                guard let e = error as? StationError else {
                    return XCTFail("expected StationError, got \(error)")
                }
                // IAX_ERR_INVALID_DIGIT == -15
                XCTAssertEqual(e.code, -15, "\(bad) should be rejected as an invalid digit")
            }
        }
    }

    func testSetDTMFModeDoesNotThrow() throws {
        // iax-7fff: the emission-mode setter stores the mode on the station
        // (applies to future digits), so setting it while idle never throws.
        let st = try Station()
        XCTAssertNoThrow(try st.setDTMFMode(.protocolFrames))
        XCTAssertNoThrow(try st.setDTMFMode(.inBand))
    }

    func testSendDTMFSequenceWhileIdleThrowsNotConnected() throws {
        // iax-4b7a: a valid command with no active call → not connected (-3),
        // and nothing is queued.
        let st = try Station()
        XCTAssertThrowsError(try st.sendDTMF(sequence: "*3AD")) { error in
            guard let e = error as? StationError else {
                return XCTFail("expected StationError, got \(error)")
            }
            XCTAssertEqual(e.code, -3)
        }
    }

    func testSendDTMFSequenceRejectsInvalidCharacterWithoutSending() throws {
        // Validation is all-or-nothing and happens before the not-connected
        // check: one bad character (or an empty command) → invalid digit (-15).
        let st = try Station()
        for bad in ["*3x", "", "*3 5", "é5"] {
            XCTAssertThrowsError(try st.sendDTMF(sequence: bad)) { error in
                guard let e = error as? StationError else {
                    return XCTFail("expected StationError, got \(error)")
                }
                XCTAssertEqual(e.code, -15, "\(bad) must reject as invalid digit")
            }
        }
    }

    func testCancelDTMFIsIdleSafe() throws {
        // iax-4b7a: cancel with nothing playing is a no-op, never an error.
        let st = try Station()
        XCTAssertNoThrow(try st.cancelDTMF())
    }

    func testSnapshotReportsIdleDTMFProgress() throws {
        // No sequence on a fresh station: progress is 0/0.
        let st = try Station()
        let snap = try st.snapshot()
        XCTAssertEqual(snap.dtmfPlayed, 0)
        XCTAssertEqual(snap.dtmfTotal, 0)
    }

    func testNextEventWhileIdleIsNil() throws {
        let st = try Station()
        XCTAssertNil(try st.nextEvent())
    }

    func testGainsDoNotThrow() throws {
        let st = try Station()
        XCTAssertNoThrow(try st.setInputGain(0.5))
        XCTAssertNoThrow(try st.setOutputGain(1.5))
    }

    func testMicDspTogglesDoNotThrow() throws {
        let st = try Station()
        XCTAssertNoThrow(try st.setCompression(true))
        XCTAssertNoThrow(try st.setCompression(false))
        XCTAssertNoThrow(try st.setNoiseReduction(true))
        XCTAssertNoThrow(try st.setNoiseReduction(false))
        // Compression level: in-range and out-of-range (clamped) never throw.
        XCTAssertNoThrow(try st.setCompressionLevel(0.5))
        XCTAssertNoThrow(try st.setCompressionLevel(2.0))
        XCTAssertNoThrow(try st.setCompressionLevel(-1.0))
    }

    func testRxCompressionTogglesDoNotThrow() throws {
        // iax-a4e7 PHASE 1: RX/output compression, mirroring the mic-side
        // compression toggle test.
        let st = try Station()
        XCTAssertNoThrow(try st.setRxCompression(true))
        XCTAssertNoThrow(try st.setRxCompression(false))
        // Strength: in-range and out-of-range (clamped) never throw.
        XCTAssertNoThrow(try st.setRxCompressionLevel(0.5))
        XCTAssertNoThrow(try st.setRxCompressionLevel(2.0))
        XCTAssertNoThrow(try st.setRxCompressionLevel(-1.0))
    }

    func testTxTrimDoesNotThrow() throws {
        let st = try Station()
        // TX trim: in-range and out-of-range (clamped) never throw.
        XCTAssertNoThrow(try st.setTxTrim(0.5))
        XCTAssertNoThrow(try st.setTxTrim(2.5))
        XCTAssertNoThrow(try st.setTxTrim(-1.0))
    }

    func testDisconnectWhileIdleIsOK() throws {
        let st = try Station()
        XCTAssertNoThrow(try st.disconnect())  // idempotent no-op
    }

    func testConnectWTWithoutPortalThrowsPortal() throws {
        let st = try Station()  // no portal config
        XCTAssertThrowsError(try st.connectWT(destNode: "55553")) { error in
            guard let e = error as? StationError else {
                return XCTFail("expected StationError, got \(error)")
            }
            // IAX_ERR_PORTAL == -5
            XCTAssertEqual(e.code, -5)
        }
    }

    // MARK: Mode + Node (offline)

    func testNewStationModeIsWT() throws {
        let st = try Station()
        XCTAssertEqual(try st.mode(), .wt)
        XCTAssertEqual(try st.snapshot().mode, .wt)
    }

    func testListenOnlyNodeConfigDoesNotThrowOrSwitchMode() throws {
        let st = try Station()
        XCTAssertNoThrow(
            try st.setNodeConfig(NodeConfig(bind: "127.0.0.1:0", answer: .manual, auth: .off))
        )
        // Listen-only config does not switch the operating mode.
        XCTAssertEqual(try st.mode(), .wt)
    }

    func testNodeConfigBadBindThrowsResolve() throws {
        let st = try Station()
        XCTAssertThrowsError(try st.setNodeConfig(NodeConfig(bind: "not-an-address"))) { error in
            guard let e = error as? StationError else {
                return XCTFail("expected StationError, got \(error)")
            }
            // IAX_ERR_RESOLVE == -6
            XCTAssertEqual(e.code, -6)
        }
    }

    func testNodeConfigRegistrarWithoutUserThrowsNull() throws {
        let st = try Station()
        let cfg = NodeConfig(bind: "0.0.0.0:4569", registrar: "127.0.0.1:4569", registerUser: nil)
        XCTAssertThrowsError(try st.setNodeConfig(cfg)) { error in
            guard let e = error as? StationError else {
                return XCTFail("expected StationError, got \(error)")
            }
            // IAX_ERR_NULL == -2
            XCTAssertEqual(e.code, -2)
        }
    }

    func testAnswerAndRejectInWTModeThrowNotConnected() throws {
        let st = try Station()
        for op in [st.answer, st.reject] {
            XCTAssertThrowsError(try op()) { error in
                guard let e = error as? StationError else {
                    return XCTFail("expected StationError, got \(error)")
                }
                // IAX_ERR_NOT_CONNECTED == -3
                XCTAssertEqual(e.code, -3)
            }
        }
    }

    func testIncomingFromIsEmptyInitially() throws {
        let st = try Station()
        XCTAssertEqual(try st.incomingFrom(), "")
    }

    func testSetCredentialResolverDoesNotThrowAndStillSnapshots() throws {
        let st = try Station()
        XCTAssertNoThrow(try st.setCredentialResolver { _ in "be04-secret" })
        // Station still works after installing the resolver.
        XCTAssertEqual(try st.snapshot().status, .idle)
        XCTAssertEqual(try st.mode(), .wt)
        // Replacing the resolver releases the prior box and does not crash/leak.
        XCTAssertNoThrow(try st.setCredentialResolver { _ in "replacement" })
        XCTAssertEqual(try st.snapshot().status, .idle)
    }

    /// Secret-free guard: nothing the app can read back mentions a secret. The
    /// secret is only ever a connect/init in-arg.
    func testSecretFreeSurface() throws {
        let secret = "topsecret-please-do-not-leak"
        let cfg = StationConfig(portalPass: secret, secret: secret)
        let st = try Station(config: cfg)
        // Install a resolver that yields a secret: it must never surface in any
        // readable representation either (the closure is the only secret holder).
        try st.setCredentialResolver { _ in secret }
        // Set a node config (secret-free by construction) to exercise that path.
        try st.setNodeConfig(NodeConfig(bind: "127.0.0.1:0"))
        let snap = try st.snapshot()

        var haystacks: [String] = [st.description, "\(snap)", "\(try st.mode())"]
        haystacks.append(try st.incomingFrom())
        if let ev = try st.nextEvent() { haystacks.append("\(ev)") }

        for h in haystacks {
            XCTAssertFalse(h.contains(secret), "secret leaked in: \(h)")
            XCTAssertFalse(h.lowercased().contains("secret"), "'secret' leaked in: \(h)")
            XCTAssertFalse(h.lowercased().contains("password"), "'password' leaked in: \(h)")
        }

        // The StationError text is also secret-free (generic 'static C strings).
        do {
            try st.setPTT(true)
        } catch let e as StationError {
            XCTAssertFalse(e.description.lowercased().contains("secret"))
            XCTAssertFalse(e.description.lowercased().contains("password"))
            XCTAssertFalse(e.description.contains(secret))
        }
    }

    // MARK: M17 (iax-f2b8 Task 5)

    func testFreshStationSnapshotReportsNoM17Session() throws {
        let st = try Station()
        let snap = try st.snapshot()
        XCTAssertFalse(snap.m17Active, "a never-connected station must report no M17 session")
        // `m17Available` depends on this machine's codec2 install; only its
        // type is meaningful here (it is a plain `Bool`, never optional).
        _ = snap.m17Available
    }

    func testConnectM17NonAsciiModuleThrowsM17Error() throws {
        let st = try Station()
        XCTAssertThrowsError(
            try st.connectM17(host: "127.0.0.1", module: "é", callsign: "N0CALL")
        ) { error in
            guard let e = error as? StationError else {
                return XCTFail("expected StationError, got \(error)")
            }
            // IAX_ERR_M17 == -18. Rejected binding-side before crossing the
            // C-ABI (mirrors sendDTMF's non-ASCII guard).
            XCTAssertEqual(e.code, -18)
        }
    }

    func testConnectM17HermeticBranchOnAvailability() throws {
        // `m17Available` is a codec2-only probe; a real `Station` resolves its
        // configured mic/speaker BEFORE the engine ever checks for codec2 (see
        // `M17Session::connect`), so a headless/sandboxed test runner with no
        // accessible audio device can throw IAX_ERR_AUDIO (-7) regardless of
        // codec2 availability. Assert only what `m17Available` actually
        // guarantees: when true, codec2 was found, so the call must never
        // fail as an M17 error; when false, it may fail as either an M17 or
        // an Audio error (whichever the engine reaches first), but never
        // succeed.
        let st = try Station()
        let available = try st.snapshot().m17Available
        do {
            try st.connectM17(host: "127.0.0.1", port: 17_000, module: "A", callsign: "N0CALL")
            XCTAssertNoThrow(try st.m17Disconnect(), "clean up an accepted session")
        } catch let e as StationError {
            if available {
                XCTAssertNotEqual(
                    e.code, -18, "codec2 is available; must not fail as an M17 error"
                )
            } else {
                XCTAssertTrue(
                    e.code == -18 || e.code == -7,
                    "expected M17 (-18) or Audio (-7) when unavailable, got \(e.code)"
                )
            }
        }
    }

    func testM17DisconnectIdleNeverThrows() throws {
        let st = try Station()
        XCTAssertNoThrow(try st.m17Disconnect())
    }

    func testSetCodecDirsNeverThrows() throws {
        let st = try Station()
        XCTAssertNoThrow(try st.setCodecDirs([]))
        XCTAssertNoThrow(try st.setCodecDirs(["/opt/app/lib", "/usr/local/lib"]))
        XCTAssertNoThrow(try st.setCodecDirs([]))
    }
    // MARK: D-Star (iax-4c8e)

    func testFreshStationHasNoDStarSession() throws {
        let st = try Station()
        XCTAssertFalse(try st.snapshot().dstarActive)
        // dstarAvailable is deliberately not asserted: it reports whether a
        // ThumbDV is plugged into the machine running the test.
        XCTAssertNil(try st.dstarState(), "no session → no state")
    }

    func testDStarDisconnectIsIdempotentWhileIdle() throws {
        let st = try Station()
        XCTAssertNoThrow(try st.dstarDisconnect())
        XCTAssertNoThrow(try st.dstarDisconnect())
    }

    func testConnectDStarRejectsANonASCIIModule() throws {
        let st = try Station()
        // Rejected in Swift, before the call ever crosses the C-ABI — and so
        // before the engine would scan serial ports looking for a dongle.
        XCTAssertThrowsError(
            try st.connectDStar(host: "127.0.0.1", module: "\u{00e9}", callsign: "N0CALL")
        )
    }

    // MARK: Vocoder trust
    //
    // Nothing here opens, or even enumerates, a serial port: an empty trust
    // list refuses before the engine looks at the USB bus, and enrolment is
    // exercised only through its decoder.

    func testANewStationTrustsNoVocoder() throws {
        let st = try Station()
        XCTAssertEqual(try st.vocoderTrust(), [])
    }

    func testVocoderTrustComesFromConfigAndTheSetter() throws {
        let st = try Station(config: StationConfig(vocoderSerials: ["TESTSER1", "TESTSER2"]))
        XCTAssertEqual(try st.vocoderTrust(), ["TESTSER1", "TESTSER2"])
        try st.setVocoderTrust(["TESTSER3"])
        XCTAssertEqual(try st.vocoderTrust(), ["TESTSER3"])
        try st.setVocoderTrust([])
        XCTAssertEqual(try st.vocoderTrust(), [])
    }

    func testDStarVocoderDefaultsToTheDongleAndRoundTrips() throws {
        let st = try Station()
        XCTAssertEqual(try st.dstarVocoder(), .dongle)
        try st.setDStarVocoder(.software)
        XCTAssertEqual(try st.dstarVocoder(), .software)
        try st.setDStarVocoder(.dongle)
        XCTAssertEqual(try st.dstarVocoder(), .dongle)
    }

    func testM17VocoderDefaultsToAstarsOwnAndRoundTrips() throws {
        let st = try Station()
        XCTAssertEqual(try st.m17Vocoder(), .astar)
        try st.setM17Vocoder(.codec2)
        XCTAssertEqual(try st.m17Vocoder(), .codec2)
        try st.setM17Vocoder(.astar)
        XCTAssertEqual(try st.m17Vocoder(), .astar)
    }

    func testDStarSoftwareVocoderIsBuiltInByDefault() {
        // `just xcframework` builds `dstar-soft-ambe` in (Rob, 2026-11-01);
        // only ASTAR_DSTAR_SOFT_AMBE=0 leaves it out.
        if ProcessInfo.processInfo.environment["ASTAR_DSTAR_SOFT_AMBE"] != "0" {
            XCTAssertTrue(Station.dstarSoftwareVocoderCompiled)
        }
    }

    func testDStarConnectWithNoTrustedVocoderIsRefusedByName() throws {
        let st = try Station()
        XCTAssertThrowsError(
            try st.connectDStar(host: "127.0.0.1", module: "A", callsign: "N0CALL")
        ) { error in
            let e = error as? StationError
            XCTAssertEqual(e?.code, -19, "IAX_ERR_DSTAR")
            XCTAssertTrue(
                // With the software vocoder built in, D-Star's refusal goes on
                // to name it, so the shared sentence is a prefix, not a suffix.
                e?.detail.contains(Station.noTrustedVocoderMessage) ?? false,
                "got \(String(describing: e?.detail))"
            )
        }
    }

    func testVocoderEnrolmentDecodesTheEngineJSON() throws {
        let trusted = VocoderEnrolment.decode(
            code: 0,
            json: """
                {"result":"trusted","trusted":true,"serial":"TESTSER1",\
                "port":"/dev/cu.usbserial-TESTSER1","prodid":"AMBE3000R",\
                "model":"DVstick 30 / ThumbDV-class","message":"Added."}
                """)
        XCTAssertTrue(trusted.isTrusted)
        XCTAssertEqual(trusted.serial, "TESTSER1")
        XCTAssertEqual(trusted.prodid, "AMBE3000R")
        XCTAssertEqual(trusted.model, "DVstick 30 / ThumbDV-class")

        let unsupported = VocoderEnrolment.decode(
            code: 1,
            json: """
                {"result":"unsupported","trusted":false,"serial":"TESTSER4","port":"p",\
                "prodid":"AMBE4020","model":"DVSI AMBE4020","message":"cannot drive"}
                """)
        XCTAssertEqual(unsupported.result, .unsupported)
        XCTAssertFalse(unsupported.isTrusted)

        let notFound = VocoderEnrolment.decode(
            code: 5,
            json: #"{"result":"not_found","trusted":false,"serial":"X","port":null,"prodid":null,"model":null,"message":"m"}"#
        )
        XCTAssertEqual(notFound.result, .notFound)
        XCTAssertNil(notFound.port)
    }

    func testVocoderEnrolResultRawValuesMatchTheCABI() {
        // IaxVocoderEnrol in astar.h: Trusted = 0 … NotCompiled = 6.
        XCTAssertEqual(VocoderEnrolResult.trusted.rawValue, 0)
        XCTAssertEqual(VocoderEnrolResult.unsupported.rawValue, 1)
        XCTAssertEqual(VocoderEnrolResult.noAnswer.rawValue, 3)
        XCTAssertEqual(VocoderEnrolResult.notFound.rawValue, 5)
        XCTAssertEqual(VocoderEnrolResult.notCompiled.rawValue, 6)
    }

    func testM17StateDecodesTheEngineJSON() throws {
        let json = """
            {"link":"linked","receiving":true,"ptt":false,"talker":"N0CALL"}
            """
        let state = try XCTUnwrap(M17State(json: json))
        XCTAssertEqual(state.link, .linked)
        XCTAssertTrue(state.receiving)
        XCTAssertFalse(state.ptt)
        XCTAssertEqual(state.talker, "N0CALL")
    }

    func testM17StateTreatsAMissingTalkerAsNilAndDegradesOnAnUnknownLink() throws {
        let quiet = """
            {"link":"linking","receiving":false,"ptt":false,"talker":null}
            """
        let state = try XCTUnwrap(M17State(json: quiet))
        XCTAssertEqual(state.link, .linking)
        XCTAssertNil(state.talker, "JSON null must decode as nil, not the string \"null\"")

        XCTAssertNil(M17State(json: "{}"), "the no-session document decodes as nil")
        // A newer engine naming a link state this binding does not know must
        // degrade to .failed — the direction that will not offer PTT.
        let odd = """
            {"link":"reticulating","receiving":false,"ptt":false,"talker":null}
            """
        XCTAssertEqual(try XCTUnwrap(M17State(json: odd)).link, .failed)
    }

    func testM17StateIsNilOnAFreshStation() throws {
        let st = try Station()
        XCTAssertNil(try st.m17State(), "a never-connected station has no M17 state")
    }

    func testDStarStateDecodesTheEngineJSON() throws {
        let json = """
            {"link":"linked","talker":"AJ7HR","slow_text":"hi there",\
            "backend":"thumbdv","tx_capable":true,"ptt":false,\
            "tx_db":-60.0,"rx_db":-31.25,"input_db":-45.5,"vox_db":-52.25}
            """
        let state = try XCTUnwrap(DStarState(json: json))
        XCTAssertEqual(state.link, .linked)
        XCTAssertEqual(state.talker, "AJ7HR")
        XCTAssertEqual(state.slowText, "hi there")
        XCTAssertEqual(state.backend, .thumbdv)
        XCTAssertTrue(state.txCapable)
        XCTAssertFalse(state.ptt)
        XCTAssertEqual(state.rxDB, -31.25)
        XCTAssertEqual(state.inputDB, -45.5)
        XCTAssertEqual(state.voxDB, -52.25)
    }

    func testDStarStateTreatsAMissingTalkerAsNil() throws {
        let json = """
            {"link":"linking","talker":null,"slow_text":null,"backend":"thumbdv",\
            "tx_capable":true,"ptt":false,"tx_db":-60.0,"rx_db":-60.0,"input_db":-60.0}
            """
        let state = try XCTUnwrap(DStarState(json: json))
        XCTAssertEqual(state.link, .linking)
        XCTAssertNil(state.talker, "JSON null must decode as nil, not the string \"null\"")
        XCTAssertNil(state.slowText)
        XCTAssertEqual(state.voxDB, -60, "an engine without vox_db reads the floor")
    }

    func testDStarStateRejectsTheEmptyDocumentAndDegradesOnAnUnknownLink() throws {
        XCTAssertNil(DStarState(json: "{}"), "the no-session document decodes as nil")
        // A newer engine naming a link state this binding does not know must
        // degrade to .failed — the direction that will not offer PTT.
        let odd = """
            {"link":"reticulating","talker":null,"slow_text":null,"backend":"thumbdv",\
            "tx_capable":true,"ptt":false,"tx_db":-60.0,"rx_db":-60.0,"input_db":-60.0}
            """
        XCTAssertEqual(try XCTUnwrap(DStarState(json: odd)).link, .failed)
    }

    // MARK: - P25 (receive only)

    func testP25StateDecodesTheEngineJSON() throws {
        let json = #"{"link":"linked","reflector":"127.0.0.1:41000","last_heard":"1234567","last_heard_id":1234567,"talkgroup":10200,"frames_rx":36,"receiving":true,"encrypted":false,"backend":"software","ptt":false,"rx_db":-18.5}"#
        let s = try XCTUnwrap(P25State(json: json))
        XCTAssertEqual(s.link, .linked)
        XCTAssertEqual(s.reflector, "127.0.0.1:41000")
        XCTAssertEqual(s.lastHeard, "1234567")
        XCTAssertEqual(s.lastHeardID, 1_234_567)
        XCTAssertEqual(s.talkgroup, 10_200)
        XCTAssertEqual(s.framesRx, 36)
        XCTAssertTrue(s.receiving)
        XCTAssertFalse(s.encrypted)
        XCTAssertEqual(s.backend, .software)
        XCTAssertFalse(s.ptt, "P25 is receive-only: ptt is always false")
        XCTAssertEqual(s.rxDb, -18.5, accuracy: 0.001)
    }

    func testP25StateDecodesTheVocoderNotice() throws {
        let json = #"{"link":"linked","reflector":"x:41000","frames_rx":0,"receiving":false,"encrypted":false,"backend":"software","vocoder_notice":"vocals is not in this build","ptt":false,"rx_db":-60.0}"#
        let s = try XCTUnwrap(P25State(json: json))
        XCTAssertEqual(s.vocoderNotice, "vocals is not in this build")
        let none = #"{"link":"linked","reflector":"x:41000","frames_rx":0,"receiving":false,"encrypted":false,"backend":"vocals","vocoder_notice":null,"ptt":false,"rx_db":-60.0}"#
        let n = try XCTUnwrap(P25State(json: none))
        XCTAssertNil(n.vocoderNotice)
        XCTAssertEqual(n.backend, .vocals)
    }

    func testP25VocoderDefaultsToOP25AndRoundTrips() throws {
        let st = try Station()
        XCTAssertEqual(try st.p25VocoderChoice(), .op25)
        try st.setP25Vocoder(.vocals)
        XCTAssertEqual(st.p25Vocoder, .vocals)
        st.p25Vocoder = .op25
        XCTAssertEqual(try st.p25VocoderChoice(), .op25)
    }

    func testDStarVocoderAcceptsVocals() throws {
        let st = try Station()
        try st.setDStarVocoder(.vocals)
        XCTAssertEqual(try st.dstarVocoder(), .vocals)
    }

    func testVocalsCompiledMatchesHowTheFrameworkWasBuilt() throws {
        // bindings/astar-station/VOCALS_BUILD is written by build-xcframework.sh:
        // 1 for an ASTAR_VOCALS=1 build, 0 for the plain one that ships.
        let stamp = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("VOCALS_BUILD")
        guard let text = try? String(contentsOf: stamp, encoding: .utf8) else {
            throw XCTSkip("no VOCALS_BUILD stamp: the library was not built by build-xcframework.sh")
        }
        XCTAssertEqual(Station.vocalsCompiled,
                       text.trimmingCharacters(in: .whitespacesAndNewlines) == "1")
    }

    func testP25StateTreatsMissingOptionalsAsNil() throws {
        let json = #"{"link":"linking","reflector":"127.0.0.1:41000","last_heard":null,"last_heard_id":null,"talkgroup":null,"frames_rx":0,"receiving":false,"encrypted":false,"backend":null,"ptt":false,"rx_db":-60.0}"#
        let s = try XCTUnwrap(P25State(json: json))
        XCTAssertEqual(s.link, .linking)
        XCTAssertNil(s.lastHeard, "JSON null must decode as nil, not the string \"null\"")
        XCTAssertNil(s.lastHeardID)
        XCTAssertNil(s.talkgroup)
        XCTAssertNil(s.backend)
    }

    func testP25StateDecodesAnUnknownLinkToTheSafeCase() throws {
        let json = #"{"link":"quantum","reflector":"x:41000","frames_rx":0,"receiving":false,"ptt":false}"#
        XCTAssertEqual(try XCTUnwrap(P25State(json: json)).link, .failed)
    }

    func testP25StateKeepsAFailedLink() throws {
        // A link lost after 120 s stays `failed` so the app can say so.
        let json = #"{"link":"failed","reflector":"x:41000","frames_rx":12,"receiving":false,"encrypted":false,"ptt":false,"rx_db":-60.0}"#
        let s = try XCTUnwrap(P25State(json: json))
        XCTAssertEqual(s.link, .failed)
        XCTAssertEqual(s.framesRx, 12)
    }

    func testP25StateCarriesTheEncryptedFlag() throws {
        let json = #"{"link":"linked","reflector":"x:41000","frames_rx":3,"receiving":true,"encrypted":true,"ptt":false,"rx_db":-60.0}"#
        XCTAssertTrue(try XCTUnwrap(P25State(json: json)).encrypted)
    }

    func testEmptyP25StateJSONIsNil() {
        XCTAssertNil(P25State(json: "{}"), "the no-link document decodes as nil")
    }

    func testFreshStationHasNoP25Link() throws {
        let station = try Station()
        XCTAssertNil(try station.p25State())
        let snap = try station.snapshot()
        XCTAssertFalse(snap.p25Active)
        XCTAssertEqual(snap.p25Available, Station.p25Compiled)
    }

    func testP25DisconnectIsIdempotentWhileIdle() throws {
        let station = try Station()
        XCTAssertNoThrow(try station.p25Disconnect())
        XCTAssertNoThrow(try station.p25Disconnect())
    }

    func testConnectP25RefusesAnEmptyCallsign() throws {
        let station = try Station()
        XCTAssertThrowsError(try station.connectP25(host: "127.0.0.1", callsign: "")) { error in
            XCTAssertEqual((error as? StationError)?.code, -28)
            XCTAssertEqual((error as? StationError)?.text, "p25 error")
        }
    }

    // MARK: - NXDN (iax-b9c2)

    func testNXDNStateDecodesTheEngineJSON() throws {
        let json = """
            {"link":"linked","last_heard":"4242","last_heard_id":4242,"frames_rx":97,\
            "receiving":true,"backend":"thumbdv","ptt":false,"rx_db":-31.2}
            """
        let state = try XCTUnwrap(NXDNState(json: json))
        XCTAssertEqual(state.link, .linked)
        XCTAssertEqual(state.lastHeard, "4242")
        XCTAssertEqual(state.lastHeardID, 4242)
        XCTAssertEqual(state.framesRX, 97)
        XCTAssertTrue(state.receiving)
        XCTAssertEqual(state.backend, .thumbdv)
        XCTAssertFalse(state.ptt, "NXDN is receive-only: ptt is always false")
    }

    func testNXDNStateTreatsAMissingLastHeardAsNil() throws {
        let json = """
            {"link":"linking","last_heard":null,"last_heard_id":null,"frames_rx":0,\
            "receiving":false,"backend":null,"ptt":false,"rx_db":-60.0}
            """
        let state = try XCTUnwrap(NXDNState(json: json))
        XCTAssertEqual(state.link, .linking)
        XCTAssertNil(state.lastHeard, "JSON null must decode as nil, not the string \"null\"")
        XCTAssertNil(state.lastHeardID)
        XCTAssertNil(state.backend, "a link opened without audio names no backend")
    }

    func testAnUnrecognisedNXDNLinkDecodesToTheSafeCase() throws {
        // A UI that believes the link is down will not offer anything on it.
        // An unknown string must never be read as `linked`. `failed` is what
        // D-Star, YSF and M17 answer, so one decoder shape covers them all.
        let json = #"{"link":"quantum","frames_rx":0,"receiving":false,"ptt":false}"#
        let state = try XCTUnwrap(NXDNState(json: json))
        XCTAssertEqual(state.link, .failed)
    }

    func testEmptyNXDNStateJSONIsNil() {
        XCTAssertNil(NXDNState(json: "{}"), "the no-link document decodes as nil")
    }

    func testFreshStationHasNoNXDNLink() throws {
        let station = try Station()
        XCTAssertNil(try station.nxdnState())
        XCTAssertFalse(try station.snapshot().nxdnActive)
    }

    func testNXDNDisconnectIsIdempotentWhileIdle() throws {
        let station = try Station()
        XCTAssertNoThrow(try station.nxdnDisconnect())
        XCTAssertNoThrow(try station.nxdnDisconnect())
    }

    /// A zero radio id or talkgroup is refused before any hardware is touched,
    /// so this holds with or without a dongle attached.
    func testConnectNXDNRejectsAZeroRadioIDOrTalkgroup() throws {
        let station = try Station()
        for (radioID, talkgroup) in [(UInt16(0), UInt16(1)), (UInt16(1), UInt16(0))] {
            XCTAssertThrowsError(
                try station.connectNXDN(
                    host: "127.0.0.1:41400", callsign: "N0CALL", radioID: radioID,
                    talkgroup: talkgroup)
            ) { error in
                // IAX_ERR_NXDN == -21
                XCTAssertEqual((error as? StationError)?.code, -21)
            }
        }
    }

    // MARK: - DMR (iax-d4f7)

    func testDMRStateDecodesTheEngineJSON() throws {
        let json = """
            {"link":"linked","failure":null,"last_heard":"4242","last_heard_id":4242,\
            "talkgroup":31313,"timeslot":2,"frames_rx":97,"receiving":true,\
            "backend":"thumbdv","ptt":false,"rx_db":-31.2}
            """
        let state = try XCTUnwrap(DMRState(json: json))
        XCTAssertEqual(state.link, .linked)
        XCTAssertNil(state.failure, "a linked link has not failed")
        XCTAssertEqual(state.lastHeard, "4242")
        XCTAssertEqual(state.lastHeardID, 4242)
        XCTAssertEqual(state.talkgroup, 31313)
        XCTAssertEqual(state.timeslot, 2)
        XCTAssertEqual(state.framesRX, 97)
        XCTAssertTrue(state.receiving)
        XCTAssertEqual(state.backend, .thumbdv)
        XCTAssertFalse(state.ptt, "DMR is receive-only: ptt is always false")
    }

    func testDMRAuthFailureSurvivesTheCrossing() throws {
        // The one failure an operator can actually fix themselves, and the
        // only reason the engine reports a stage at all.
        let json = """
            {"link":"failed","failure":"auth","talkgroup":31313,"timeslot":2,\
            "frames_rx":0,"receiving":false,"ptt":false}
            """
        let state = try XCTUnwrap(DMRState(json: json))
        XCTAssertEqual(state.link, .failed)
        XCTAssertEqual(state.failure, .auth)
    }

    func testAnUnrecognisedDMRLinkDecodesToTheSafeCase() throws {
        // A UI that believes the link is down will not offer PTT. An unknown
        // string must never be read as `linked`. `failed` is what D-Star,
        // YSF, NXDN and M17 answer, so one decoder shape covers them all.
        let json = """
            {"link":"quantum","talkgroup":1,"timeslot":2,"frames_rx":0,\
            "receiving":false,"ptt":false}
            """
        let state = try XCTUnwrap(DMRState(json: json))
        XCTAssertEqual(state.link, .failed)
    }

    func testAnUnrecognisedDMRFailureDecodesToNil() throws {
        let json = """
            {"link":"failed","failure":"quantum","talkgroup":1,"timeslot":1,\
            "frames_rx":0,"receiving":false,"ptt":false}
            """
        let state = try XCTUnwrap(DMRState(json: json))
        XCTAssertNil(state.failure, "an unknown stage names nothing an operator could act on")
    }

    func testEmptyDMRStateJSONIsNil() {
        XCTAssertNil(DMRState(json: "{}"), "the no-link document decodes as nil")
    }

    func testFreshStationHasNoDMRLink() throws {
        let station = try Station()
        XCTAssertNil(try station.dmrState())
        XCTAssertFalse(try station.snapshot().dmrActive)
    }

    func testDMRDisconnectIsIdempotentWhileIdle() throws {
        let station = try Station()
        XCTAssertNoThrow(try station.dmrDisconnect())
        XCTAssertNoThrow(try station.dmrDisconnect())
    }

    /// An empty system is refused before a socket or a dongle is touched, so
    /// this holds with or without a dongle attached.
    ///
    /// Empty, not `not-a-network`: an unrecognised system is DIALED now — a
    /// directory row's `system` names a server, and none of the feed's 111
    /// values equals an engine family slug — so a nonsense one here would
    /// reach the dongle probe and, with a ThumbDV attached, seize it.
    func testConnectDMRRejectsAnEmptySystem() throws {
        let station = try Station()
        XCTAssertThrowsError(
            try station.connectDMR(
                system: "", host: "127.0.0.1", port: 62031, radioID: 1_234_567,
                callsign: "N0CALL", talkgroup: 31313, timeslot: 2, password: "passw0rd")
        ) { error in
            // IAX_ERR_DMR == -22
            XCTAssertEqual((error as? StationError)?.code, -22)
            XCTAssertFalse(
                (error as? StationError)?.detail.contains("passw0rd") ?? false,
                "no refusal may echo the master password")
        }
    }

    // MARK: - Settings tests (one sign-in, one DMR password)

    /// The raw values are the C constants, in order.
    func testSettingsTestOutcomesMatchTheABI() {
        XCTAssertEqual(
            SignInTestOutcome.allCases, [.ok, .refused, .noToken, .rateLimited, .unreachable])
        XCTAssertEqual(
            SignInTestOutcome.allCases.map(\.rawValue),
            [
                IAX_SIGN_IN_OK, IAX_SIGN_IN_REFUSED, IAX_SIGN_IN_NO_TOKEN,
                IAX_SIGN_IN_RATE_LIMITED, IAX_SIGN_IN_UNREACHABLE,
            ])
        XCTAssertEqual(
            DMRLoginOutcome.allCases,
            [.accepted, .idRefused, .passwordRefused, .noAnswer, .closed, .unreachable])
        XCTAssertEqual(
            DMRLoginOutcome.allCases.map(\.rawValue),
            [
                IAX_DMR_LOGIN_ACCEPTED, IAX_DMR_LOGIN_ID_REFUSED,
                IAX_DMR_LOGIN_PASSWORD_REFUSED, IAX_DMR_LOGIN_NO_ANSWER,
                IAX_DMR_LOGIN_CLOSED, IAX_DMR_LOGIN_UNREACHABLE,
            ])
    }

    /// No credentials: an error for every method, and nothing is contacted.
    func testSignInTestWithoutCredentialsThrows() throws {
        let station = try Station()
        for mode in PortalAuth.allCases {
            XCTAssertThrowsError(try station.testSignIn(mode)) { error in
                // IAX_ERR_PORTAL == -5
                XCTAssertEqual((error as? StationError)?.code, -5)
            }
        }
    }

    func testCompiledNetworksAgreesWithTheSnapshotFlags() throws {
        let nets = Station.compiledNetworks
        let snap = try Station().snapshot()
        XCTAssertEqual(nets.contains(.p25), Station.p25Compiled)
        XCTAssertEqual(nets.contains(.p25), snap.p25Available)
        XCTAssertEqual(nets.contains(.echolink), snap.echolinkAvailable)
        XCTAssertEqual(CompiledNetworks.m17.rawValue, 1 << 0)
        XCTAssertEqual(CompiledNetworks.echolink.rawValue, 1 << 6)
    }

    /// Refused before a socket is opened.
    func testDMRLoginTestRefusesBrandMeister() throws {
        let station = try Station()
        XCTAssertThrowsError(
            try station.testDMRLogin(
                system: "brandmeister", host: "127.0.0.1", port: 62031, radioID: 1_234_567,
                password: "passw0rd")
        ) { error in
            // IAX_ERR_DMR == -22
            XCTAssertEqual((error as? StationError)?.code, -22)
            XCTAssertFalse(
                (error as? StationError)?.detail.contains("passw0rd") ?? false,
                "no refusal may echo the master password")
        }
    }

    /// Nothing can be sent to port 0, so this outcome comes from this machine.
    func testDMRLoginTestReturnsAnOutcome() throws {
        let station = try Station()
        XCTAssertEqual(
            try station.testDMRLogin(
                system: "tgif", host: "127.0.0.1", port: 0, radioID: 1_234_567,
                password: "passw0rd"),
            .unreachable)
    }

    /// The heard history's ABI shape: a top-level array, newest first, with
    /// `age_ms` snake-cased on the wire. Callsigns are far-end text, stored
    /// verbatim.
    func testHeardEntryDecodesTheABIShape() throws {
        let json = #"[{"age_ms":1234,"callsign":"W6VS","network":"m17"}]"#
        let rows = try JSONDecoder().decode([HeardEntry].self, from: Data(json.utf8))
        XCTAssertEqual(rows, [HeardEntry(callsign: "W6VS", network: "m17", ageMs: 1234)])
    }

    func testHeardIsEmptyOnAFreshStation() throws {
        let station = try Station()
        XCTAssertEqual(try station.heard(), [], "a never-connected station has heard nobody")
    }

    /// `characterize` routes through the options ABI whether or not a peak margin
    /// is supplied, and both spellings honour the empty-string contract: a station
    /// that was never put into monitor mode has no silence to characterize, so it
    /// returns "" rather than throwing or inventing a profile.
    func testCharacterizeWithAPeakMarginIsEmptyWhileNotMonitoring() throws {
        let station = try Station()
        XCTAssertEqual(try station.characterize(harmonicComb: false, peakMarginDb: nil), "")
        XCTAssertEqual(try station.characterize(harmonicComb: false, peakMarginDb: 18), "")
        XCTAssertEqual(try station.characterize(harmonicComb: true, peakMarginDb: 18), "")
        // The one-argument spelling still compiles and still means "engine default".
        XCTAssertEqual(try station.characterize(harmonicComb: false), "")
    }

    /// The absolute detection threshold takes the same route and honours the same
    /// empty-string contract. A level is encoded as `threshold_dbfs`; a `nil` is
    /// omitted from the options entirely, so the engine's own default decides.
    func testCharacterizeWithAnAbsoluteThresholdIsEmptyWhileNotMonitoring() throws {
        let station = try Station()
        XCTAssertEqual(try station.characterize(thresholdDbfs: -60), "")
        XCTAssertEqual(try station.characterize(harmonicComb: true, thresholdDbfs: -100), "")
        XCTAssertEqual(
            try station.characterize(harmonicComb: false, peakMarginDb: nil, thresholdDbfs: nil),
            "")
        // Out of range is the engine's business to clamp, not the binding's to
        // reject: it must still round-trip rather than throw.
        XCTAssertEqual(try station.characterize(thresholdDbfs: -400), "")
    }
}
