// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import XCTest

@testable import AstarCore

/// Whether the session lets the engine send pictures: the one switch,
/// `SstvSettings.sendShown`, and how it reaches the station.
final class CallSessionSstvSendTests: XCTestCase {
    private func scratchDefaults() -> UserDefaults {
        let suite = "astar.tests.sstvsend.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func session(
        settings: SstvSettings = SstvSettings(), compiled: Bool = true
    ) -> (CallSession, FakeStation) {
        let fake = FakeStation()
        let store = MemorySstvSettingsStore()
        store.settings = settings
        let session = CallSession(
            station: fake, hasCredentials: true, audioStore: MemoryAudioStore(),
            directoryStore: MemoryNodeDirectoryStore(), userDefaults: scratchDefaults(),
            recordingStore: MemoryRecordingSettingsStore(), sstvStore: store,
            pictureSendingCompiled: compiled)
        session.runSstvWork = { $0() }
        session.runRecordingWork = { $0() }
        // The launch configure ran on the real SSTV queue, before the inline
        // runner above existed. Let it land, so no test counts it by accident.
        let deadline = Date().addingTimeInterval(5)
        while fake.sstvConfigureCalls.isEmpty, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        return (session, fake)
    }

    func testANewSessionTellsTheStationNo() {
        let (_, fake) = session()
        XCTAssertEqual(fake.pictureAllowedCalls, [false])
    }

    func testASessionStartedWithTheSwitchOnTellsTheStationYes() {
        var settings = SstvSettings()
        settings.sendShown = true
        let (_, fake) = session(settings: settings)
        XCTAssertEqual(fake.pictureAllowedCalls, [true])
    }

    func testTurningTheSwitchOnTellsTheStationOnce() {
        let (session, fake) = session()
        session.sstvSettings.sendShown = true
        XCTAssertEqual(fake.pictureAllowedCalls, [false, true])
    }

    func testTurningTheSwitchOffReachesTheStationBeforeTheSetterReturns() {
        var settings = SstvSettings()
        settings.sendShown = true
        let (session, fake) = session(settings: settings)
        // The decoder's queue is held back: the answer must not wait for it.
        var queued: [() -> Void] = []
        session.runSstvWork = { queued.append($0) }
        session.sstvSettings.sendShown = false
        XCTAssertEqual(fake.pictureAllowedCalls, [true, false])
        XCTAssertTrue(Thread.isMainThread)
        XCTAssertTrue(queued.isEmpty, "turning sending off does not touch the decoder")
    }

    func testChangingOnlyTheFolderOrModeTellsTheStationNothing() {
        let (session, fake) = session()
        session.sstvSettings.folder = URL(fileURLWithPath: "/tmp/other", isDirectory: true)
        session.sstvSettings.sendMode = "Martin 1"
        XCTAssertEqual(fake.pictureAllowedCalls, [false])
    }

    func testChangingOnlySendSettingsDoesNotReconfigureTheDecoder() {
        let (session, fake) = session()
        let before = fake.sstvConfigureCalls.count
        session.sstvSettings.sendShown = true
        session.sstvSettings.sendMode = "Martin 1"
        session.sstvSettings.sendShown = false
        XCTAssertEqual(fake.sstvConfigureCalls.count, before)
    }

    func testChangingDecodingStillReconfiguresTheDecoder() {
        let (session, fake) = session()
        let before = fake.sstvConfigureCalls.count
        session.sstvSettings.enabled = false
        XCTAssertEqual(fake.sstvConfigureCalls.count, before + 1)
    }

    func testANewStationIsToldTheCurrentValue() {
        var settings = SstvSettings()
        settings.sendShown = true
        let (session, _) = session(settings: settings)
        let replacement = FakeStation()
        session.reconfigure(station: replacement, hasCredentials: true)
        XCTAssertEqual(replacement.pictureAllowedCalls, [true])
    }

    func testAStationBuiltWithoutTheSenderIsToldNothing() {
        var settings = SstvSettings()
        settings.sendShown = true
        let (session, fake) = session(settings: settings, compiled: false)
        session.sstvSettings.sendShown = false
        session.sstvSettings.sendShown = true
        XCTAssertEqual(fake.pictureAllowedCalls, [])
        let replacement = FakeStation()
        session.reconfigure(station: replacement, hasCredentials: true)
        XCTAssertEqual(replacement.pictureAllowedCalls, [])
    }
}

/// Sending a picture, stopping it and following it to its end. Everything
/// lands on `FakeStation`: no engine, no call and no radio. The picture queue
/// and the SSTV clock are both stepped by hand, so each test decides exactly
/// what has happened when somebody presses something.
final class CallSessionSstvOutgoingTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    /// Picture work the session has queued and the test has not run yet.
    private var queued: [() -> Void] = []
    private var sstvClocks: [UUID: () -> Void] = [:]
    private var results: [SstvSendResult] = []

    private let scottie2 = PictureMode(
        index: 2, name: "Scottie 2", width: 320, height: 256, seconds: 77.1)

    private func snap(
        _ status: IaxStatus = .answered, sources: StationPTTSourceSet = [], voxDB: Float = -60
    ) -> CallSnapshot {
        var snapshot = CallSnapshot(
            status: status, ptt: !sources.isEmpty, remotePTT: false, txDB: -60, rxDB: -60,
            rttMS: nil, voxDB: voxDB)
        snapshot.pttSources = sources
        return snapshot
    }

    private func sending(_ sent: Double) -> PictureSendState {
        PictureSendState(
            phase: .sending(mode: "Scottie 2", sentSecs: sent, totalSecs: 77.1), pending: false,
            allowed: true)
    }

    private func ended(_ end: PictureEnd) -> PictureSendState {
        PictureSendState(
            phase: .ended(mode: "Scottie 2", end: end), pending: false, allowed: true)
    }

    private func idle(refused: PictureRefusal? = nil) -> PictureSendState {
        PictureSendState(phase: .idle, pending: false, allowed: true, refused: refused)
    }

    /// A session with Send Picture shown, on an answered AllStar call.
    private func onCall(
        decoding: Bool = true, shown: Bool = true, compiled: Bool = true,
        status: IaxStatus = .answered
    ) -> (CallSession, FakeStation) {
        let suite = "astar.tests.sstvoutgoing.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let fake = FakeStation()
        fake.pictureModesValue = PictureModes(defaultIndex: 0, leadSecs: 4, modes: [scottie2])
        fake.pictureStateAfterCancel = ended(.cancelled)
        let store = MemorySstvSettingsStore()
        store.settings.enabled = decoding
        store.settings.sendShown = shown
        let session = CallSession(
            station: fake, hasCredentials: true, audioStore: MemoryAudioStore(),
            directoryStore: MemoryNodeDirectoryStore(), userDefaults: defaults,
            recordingStore: MemoryRecordingSettingsStore(), sstvStore: store,
            pictureSendingCompiled: compiled, now: { [unowned self] in self.clock })
        session.runSstvWork = { $0() }
        session.runRecordingWork = { $0() }
        session.runPictureWork = { [unowned self] in self.queued.append($0) }
        session.scheduleSstvClock = { [unowned self] _, body in
            let id = UUID()
            self.sstvClocks[id] = body
            return { [unowned self] in self.sstvClocks[id] = nil }
        }
        fake.snapshotToReturn = snap(status)
        session.poll()
        return (session, fake)
    }

    private func send(_ session: CallSession) {
        session.sendPreparedPicture(mode: scottie2) { [unowned self] in self.results.append($0) }
    }

    private func runQueued() {
        let work = queued
        queued = []
        for body in work { body() }
    }

    /// A picture the engine has taken and is `sent` seconds into.
    private func onAir(
        sent: Double = 10, decoding: Bool = true
    ) -> (CallSession, FakeStation) {
        let (session, fake) = onCall(decoding: decoding)
        send(session)
        fake.pictureStateValue = sending(sent)
        runQueued()
        XCTAssertEqual(results, [.started])
        return (session, fake)
    }

    private func fireClock() {
        clock = clock.addingTimeInterval(0.5)
        for body in Array(sstvClocks.values) { body() }
    }

    private func end(_ session: CallSession) -> PictureEnd? {
        guard case .ended(let end, _)? = session.sstvOutgoing?.phase else { return nil }
        return end
    }

    private func manualKeyed(_ fake: FakeStation) -> Bool {
        fake.pttSourceCalls.contains { $0.source == .manual && $0.on }
    }

    // MARK: - Availability

    func testHiddenWithoutTheSenderTheSwitchOrACall() {
        XCTAssertEqual(onCall(compiled: false).0.sstvSendAvailability, .hidden)
        XCTAssertEqual(onCall(shown: false).0.sstvSendAvailability, .hidden)
        XCTAssertEqual(onCall(status: .idle).0.sstvSendAvailability, .hidden)
        XCTAssertEqual(onCall(status: .dialing).0.sstvSendAvailability, .hidden)
    }

    func testAvailableOnAllStarAndEchoLinkOnly() {
        let (session, _) = onCall()
        XCTAssertEqual(session.sstvSendAvailability, .available)
        for network in Network.allCases {
            session.setActiveCallNetwork(network)
            let expected: SstvSendAvailability =
                network == .allstar || network == .echolink
                ? .available : .blocked("\(network.displayName) can’t carry a picture")
            XCTAssertEqual(session.sstvSendAvailability, expected)
        }
    }

    func testBlockedReasonsComeInOrder() throws {
        let (session, fake) = onCall()
        fake.sstvStateValue = try SstvState.make(
            receiving: true, seq: 1, mode: "PD120", width: 640, height: 496, lines: 1,
            expectedSecs: 126, elapsedSecs: 1, startedMS: 1_800_000_000_000)
        clock = clock.addingTimeInterval(1)
        fake.snapshotToReturn = snap(sources: .manual)
        session.poll()
        session.setTxDisabled(true)
        session.setActiveCallNetwork(.m17)

        XCTAssertEqual(session.sstvSendAvailability, .blocked("M17 can’t carry a picture"))
        session.setActiveCallNetwork(.allstar)
        XCTAssertEqual(
            session.sstvSendAvailability, .blocked("Not while transmitting is disabled"))
        session.setTxDisabled(false)
        XCTAssertEqual(session.sstvSendAvailability, .blocked("Not while transmitting"))
        fake.snapshotToReturn = snap()
        session.poll()
        XCTAssertEqual(
            session.sstvSendAvailability, .blocked("Not while a picture is being received"))
    }

    func testAFinishedReceivedPictureDoesNotBlock() {
        let (session, _) = onCall()
        session.sstvLive = SstvLive(
            seq: 1, mode: "PD120", talker: nil, startedAt: clock, lines: 496, height: 496,
            width: 640, finished: true)
        XCTAssertEqual(session.sstvSendAvailability, .available)
    }

    func testDecodingSwitchedOffDoesNotBlock() {
        XCTAssertEqual(onCall(decoding: false).0.sstvSendAvailability, .available)
    }

    func testAPictureGoingOutBlocksAndAnEndedOneDoesNot() {
        let (session, _) = onAir()
        XCTAssertEqual(session.sstvSendAvailability, .blocked("Not while transmitting"))
        session.stopPicture()
        XCTAssertEqual(end(session), .cancelled)
        XCTAssertEqual(session.sstvSendAvailability, .available)
    }

    // MARK: - Sending

    func testSendShowsStartingAtOnceAndSendsOnThePictureQueue() {
        let (session, fake) = onCall()
        send(session)
        XCTAssertEqual(
            session.sstvOutgoing,
            SstvOutgoing(mode: "Scottie 2", totalSecs: 77.1, phase: .starting))
        XCTAssertEqual(fake.pictureLog, [], "nothing reaches the station before the queue runs")
        XCTAssertEqual(results, [])

        fake.pictureStateValue = sending(0)
        runQueued()
        XCTAssertEqual(fake.pictureLog, ["send"])
        XCTAssertEqual(results, [.started])
        XCTAssertEqual(session.sstvOutgoing?.phase, .starting)
    }

    func testTheRealPictureQueueSendsOffTheMainThread() {
        let (session, fake) = onCall()
        session.runPictureWork = CallSession.backgroundPictureWork()
        var onMain: Bool?
        fake.duringSendPicture = { onMain = Thread.isMainThread }
        let done = expectation(description: "completed")
        session.sendPreparedPicture(mode: scottie2) { result in
            XCTAssertEqual(result, .started)
            XCTAssertTrue(Thread.isMainThread)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(onMain, false)
    }

    func testAnEngineRefusalGivesItsSentenceAndClears() {
        let (session, fake) = onCall()
        send(session)
        fake.sendPictureError = StationError(
            code: StationError.pictureRefusedCode, text: "picture refused")
        fake.pictureStateValue = idle(refused: .tooLong(pictureSecs: 193, timeoutSecs: 120))
        runQueued()
        XCTAssertEqual(results, [.refused(SstvSendText.tooLong(timeoutSeconds: 120))])
        XCTAssertNil(session.sstvOutgoing)
    }

    func testAnEngineFaultCarriesTheStationsOwnText() {
        let (session, fake) = onCall()
        send(session)
        fake.sendPictureError = StationError(
            code: StationError.pictureRefusedCode, text: "picture refused",
            detail: "the picture's pacer would not start")
        fake.pictureStateValue = idle(refused: .engine)
        runQueued()
        XCTAssertEqual(
            results,
            [.refused("The picture could not be sent. the picture's pacer would not start")])
        XCTAssertNil(session.sstvOutgoing)
    }

    func testNothingPendingIsRefusedPlainly() {
        let (session, fake) = onCall()
        send(session)
        fake.sendPictureError = StationError(
            code: StationError.invalidArgumentCode, text: "invalid argument",
            detail: "no picture is prepared to send")
        runQueued()
        XCTAssertEqual(results, [.refused(SstvSendText.refusal(nil))])
        XCTAssertNil(session.sstvOutgoing)
    }

    func testARefusedSendLeavesNoClockRunningWithDecodingOff() {
        let (session, fake) = onCall(decoding: false)
        send(session)
        XCTAssertEqual(sstvClocks.count, 1)
        fake.sendPictureError = NullStationError.noEngine
        runQueued()
        XCTAssertNil(session.sstvOutgoing)
        XCTAssertEqual(sstvClocks.count, 0)
    }

    func testSendIsRefusedWithoutTouchingTheStationWhenNotAvailable() {
        let (blocked, blockedFake) = onCall()
        blocked.setActiveCallNetwork(.m17)
        send(blocked)
        let (hidden, hiddenFake) = onCall(shown: false)
        send(hidden)
        XCTAssertEqual(
            results,
            [
                .refused("M17 can’t carry a picture"),
                .refused(SstvSendText.refusal(.notAllowed)),
            ])
        XCTAssertTrue(queued.isEmpty)
        XCTAssertEqual(blockedFake.pictureLog + hiddenFake.pictureLog, [])
        XCTAssertNil(blocked.sstvOutgoing)
        XCTAssertNil(hidden.sstvOutgoing)
    }

    // MARK: - Stopping before the engine has the picture

    /// Every way a person can stop a picture that is still starting.
    private func stops() -> [(name: String, stop: (CallSession) -> Void, end: PictureEnd)] {
        [
            ("Stop", { $0.stopPicture() }, .cancelled),
            ("listen-only", { $0.setTxDisabled(true) }, .cancelled),
            ("the PTT button", { try? $0.setPTT(true) }, .cancelled),
            ("the universal stop", { $0.stopAllTransmit() }, .cancelled),
            ("the switch", { $0.sstvSettings.sendShown = false }, .cancelled),
            (
                "the serial button",
                { session in
                    session.pttSourceTick = { _, _ in true }
                    session.poll()
                    session.pttSourceTick = nil
                }, .cancelled
            ),
            ("the Bluetooth button", { _ = $0.bluetoothPTT(.press) }, .cancelled),
            ("hanging up", { try? $0.disconnect() }, .callEnded),
        ]
    }

    private func checkStopBeforeTheSendRuns(
        _ name: String, _ stop: (CallSession) -> Void, _ expected: PictureEnd
    ) {
        let (session, fake) = onCall()
        results = []
        send(session)
        stop(session)
        XCTAssertEqual(end(session), expected, name)
        runQueued()
        XCTAssertFalse(fake.pictureLog.contains("send"), "\(name): must never be sent")
        XCTAssertEqual(end(session), expected, name)
        XCTAssertFalse(fake.pttSourceCalls.contains { $0.on }, "\(name): the mic stays unkeyed")
        XCTAssertEqual(fake.leasePressCalls.count, 0, name)
        XCTAssertEqual(results.count, 1, "\(name): the caller is always answered")
    }

    private func checkStopWhileTheSendIsRunning(
        _ name: String, _ stop: @escaping (CallSession) -> Void, _ expected: PictureEnd
    ) {
        let (session, fake) = onCall()
        results = []
        var duringLog: [String] = []
        // The engine has not filed the picture yet, so a cancel now finds
        // nothing to stop.
        fake.pictureStateAfterCancel = nil
        fake.duringSendPicture = { [unowned session, unowned fake] in
            stop(session)
            duringLog = fake.pictureLog
        }
        send(session)
        runQueued()
        XCTAssertEqual(
            fake.pictureLog, duringLog + ["cancel"], "\(name): cancelled once more afterwards")
        XCTAssertEqual(end(session), expected, name)
        XCTAssertFalse(fake.pictureOnAir, name)
        XCTAssertFalse(fake.pttSourceCalls.contains { $0.on }, "\(name): the mic stays unkeyed")
        XCTAssertEqual(fake.leasePressCalls.count, 0, name)
        XCTAssertEqual(results.count, 1, "\(name): the caller is always answered")
    }

    func testStopBeforeTheSendRunsMeansItNeverRuns() {
        checkStopBeforeTheSendRuns("Stop", { $0.stopPicture() }, .cancelled)
    }

    func testStopWhileTheSendIsRunningCancelsItAfterwards() {
        checkStopWhileTheSendIsRunning("Stop", { $0.stopPicture() }, .cancelled)
    }

    func testEveryOtherStopBeforeTheSendRunsMeansItNeverRuns() {
        for (name, stop, end) in stops().dropFirst() {
            checkStopBeforeTheSendRuns(name, stop, end)
        }
    }

    func testEveryOtherStopWhileTheSendIsRunningCancelsItAfterwards() {
        for (name, stop, end) in stops().dropFirst() {
            checkStopWhileTheSendIsRunning(name, stop, end)
        }
    }

    func testTheSwitchOffAndOnAgainDoesNotReviveAQueuedSend() {
        let (session, fake) = onCall()
        send(session)
        session.sstvSettings.sendShown = false
        session.sstvSettings.sendShown = true
        runQueued()
        XCTAssertFalse(fake.pictureLog.contains("send"))
    }

    func testAQueuedSendNeverGoesOutOnTheNextCall() throws {
        let (session, fake) = onCall()
        send(session)
        // A new dial replaces the call without `disconnect()` ever running.
        try session.connect(node: "2001", network: .allstar)
        runQueued()
        XCTAssertFalse(fake.pictureLog.contains("send"))
        XCTAssertEqual(end(session), .callEnded)
    }

    func testTheCallEndingBeforeTheSendRunsMeansItNeverRuns() {
        let (session, fake) = onCall()
        send(session)
        fake.snapshotToReturn = snap(.hangup)
        session.poll()
        XCTAssertEqual(end(session), .callEnded)
        runQueued()
        XCTAssertFalse(fake.pictureLog.contains("send"))
    }

    func testACancelTheEngineRefusesFallsBackToTheUniversalStop() {
        let (session, fake) = onCall()
        fake.cancelPictureError = NullStationError.noEngine
        fake.duringSendPicture = { [unowned session] in session.stopPicture() }
        send(session)
        let before = fake.stopAllCount
        runQueued()
        XCTAssertEqual(fake.stopAllCount, before + 2, "during the send, and again after it")
    }

    func testASecondSendIsNotTouchedByTheStoppedFirst() {
        let (session, fake) = onCall()
        send(session)
        session.stopPicture()
        send(session)
        XCTAssertEqual(session.sstvOutgoing?.phase, .starting)
        fake.pictureStateValue = sending(10)
        runQueued()
        XCTAssertEqual(fake.pictureLog.filter { $0 == "send" }.count, 1)
        XCTAssertEqual(fake.pictureLog.last, "send", "no late cancel lands on the second one")
        fireClock()
        XCTAssertEqual(
            session.sstvOutgoing?.phase, .sending(sentSecs: 10, totalSecs: 77.1))
    }

    /// Stop from the main thread at every moment of a send running on the
    /// real queue. Whatever the interleaving, a picture the station was told
    /// to send is cancelled after it was told.
    func testStopRacingTheRealQueueAlwaysWins() {
        let (session, fake) = onCall()
        fake.pictureStateAfterCancel = nil
        fake.duringSendPicture = { usleep(UInt32.random(in: 0...100)) }
        session.runPictureWork = CallSession.backgroundPictureWork()
        for round in 0..<300 {
            let done = expectation(description: "round \(round)")
            session.sendPreparedPicture(mode: scottie2) { _ in done.fulfill() }
            usleep(UInt32.random(in: 0...200))
            session.stopPicture()
            wait(for: [done], timeout: 5)
            XCTAssertFalse(fake.pictureOnAir, "round \(round)")
            XCTAssertEqual(end(session), .cancelled, "round \(round)")
        }
    }

    // MARK: - Stopping a picture on the air

    func testAPressWhileThePictureHoldsTheKeyStopsAndNeverKeys() throws {
        let (session, fake) = onAir()
        fake.snapshotToReturn = snap(sources: .picture)
        try session.setPTT(true)
        XCTAssertEqual(fake.keyingLog, ["pttStopAll"])
        XCTAssertFalse(manualKeyed(fake))
        XCTAssertEqual(end(session), .cancelled)
        try session.setPTT(false)
        XCTAssertEqual(fake.keyingLog, ["pttStopAll", "pttSource(manual,false)"])
    }

    func testAPressWithOnlyTheSnapshotSayingPictureStopsToo() throws {
        let (session, fake) = onCall()
        fake.snapshotToReturn = snap(sources: .picture)
        try session.setPTT(true)
        XCTAssertEqual(fake.keyingLog, ["pttStopAll"])
    }

    func testAPressBeforeTheSnapshotShowsThePictureIsAStop() throws {
        let (session, fake) = onAir(sent: 0)
        XCTAssertEqual(fake.snapshotToReturn.pttSources, [])
        try session.setPTT(true)
        XCTAssertEqual(fake.keyingLog, ["pttStopAll"])
        XCTAssertTrue(fake.pictureLog.contains("cancel"))
        XCTAssertEqual(end(session), .cancelled)
    }

    func testAFreshPressAfterTheStopKeysAgain() throws {
        let (session, fake) = onAir()
        try session.setPTT(true)
        try session.setPTT(false)
        try session.setPTT(true)
        XCTAssertEqual(
            fake.keyingLog, ["pttStopAll", "pttSource(manual,false)", "pttSource(manual,true)"])
    }

    func testAPressJustAfterThePictureFinishedTalks() throws {
        // The panel can be half a second behind; the press asks the engine.
        let (session, fake) = onAir()
        fake.pictureStateValue = ended(.sent)
        try session.setPTT(true)
        XCTAssertEqual(fake.keyingLog, ["pttSource(manual,true)"])
        XCTAssertEqual(end(session), .sent)
    }

    func testManualPressStopsWhileAPictureIsStartingOrGoing() {
        let (session, _) = onCall()
        XCTAssertFalse(session.manualPressStops)
        send(session)
        XCTAssertTrue(session.manualPressStops)
        session.stopPicture()
        XCTAssertFalse(session.manualPressStops)
    }

    func testVoxDuringTheStartNeitherKeysNorStops() {
        let (session, fake) = onCall()
        session.setVoxHangtime(0)
        session.voxGate.config.attackMS = 0
        session.setVoxEnabled(true)
        send(session)
        fake.snapshotToReturn = snap(voxDB: -5)
        session.poll()
        XCTAssertEqual(fake.keyingLog, [])
        XCTAssertEqual(session.sstvOutgoing?.phase, .starting)
        runQueued()
        XCTAssertEqual(fake.pictureLog, ["send"])
    }

    func testASerialPressOnceTheEngineHasThePictureIsTheEnginesToUseUp() {
        // The engine stops the picture and latches the source in one step, so
        // the press goes to it and the panel reads the result at once.
        let (session, fake) = onAir()
        fake.pttSourceError = StationError(code: StationError.pttLatchedCode, text: "latched")
        fake.pictureStateValue = ended(.cancelled)
        session.pttSourceTick = { _, _ in true }
        session.poll()
        XCTAssertEqual(fake.keyingLog, ["pttSource(serial,true)"])
        XCTAssertEqual(end(session), .cancelled)
    }

    func testAStopTheEngineHasNotCarriedOutStaysOnTheCard() {
        // Never say "Stopped" over a transmitter that is still keyed.
        let (session, fake) = onAir()
        fake.pictureStateAfterCancel = nil
        session.stopPicture()
        XCTAssertNil(end(session))
        fake.pictureStateValue = ended(.cancelled)
        fireClock()
        XCTAssertEqual(end(session), .cancelled)
    }

    func testHangingUpMidPictureEndsItAsTheCallEnding() throws {
        let (session, fake) = onAir()
        try session.disconnect()
        XCTAssertEqual(end(session), .callEnded)
        XCTAssertTrue(fake.pictureLog.contains("cancel"))
    }

    // MARK: - Following

    func testStateIsReadAtMostTwiceASecondAndOnlyWhileAPictureGoesOut() {
        let (session, fake) = onCall()
        for _ in 0..<20 {
            clock = clock.addingTimeInterval(0.5)
            session.poll()
        }
        XCTAssertEqual(fake.pictureStateReads, 0, "nothing going out, nothing to read")

        send(session)
        fake.pictureStateValue = sending(10)
        runQueued()
        let before = fake.pictureStateReads
        session.poll()
        for _ in 0..<9 {
            clock = clock.addingTimeInterval(0.05)
            session.poll()
        }
        XCTAssertEqual(fake.pictureStateReads, before + 1)
        clock = clock.addingTimeInterval(0.06)
        session.poll()
        XCTAssertEqual(fake.pictureStateReads, before + 2)
    }

    func testTheLeadInReadsAsStarting() {
        let (session, fake) = onAir(sent: 3.98)
        fireClock()
        XCTAssertEqual(session.sstvOutgoing?.phase, .starting)
        fake.pictureStateValue = sending(4)
        fireClock()
        XCTAssertEqual(session.sstvOutgoing?.phase, .sending(sentSecs: 4, totalSecs: 77.1))
    }

    func testAPictureIsFollowedWithDecodingOffAndThePollStopped() {
        let (session, fake) = onAir(sent: 10, decoding: false)
        XCTAssertFalse(session.pollRunning)
        XCTAssertFalse(session.sstvSettings.enabled)
        fireClock()
        XCTAssertEqual(session.sstvOutgoing?.phase, .sending(sentSecs: 10, totalSecs: 77.1))
        fake.pictureStateValue = sending(32.4)
        fireClock()
        XCTAssertEqual(session.sstvOutgoing?.phase, .sending(sentSecs: 32.4, totalSecs: 77.1))
        fake.pictureStateValue = ended(.sent)
        fireClock()
        XCTAssertEqual(end(session), .sent)
        XCTAssertEqual(fake.sstvStateReads, 0, "the decoder is not read while it is off")
    }

    func testTheEndStaysFiveSecondsAndThenTheClockStops() {
        let (session, fake) = onAir(decoding: false)
        fake.pictureStateValue = ended(.timedOut)
        fireClock()
        XCTAssertEqual(end(session), .timedOut)
        // The sheet opened again and prepared a picture, which makes the
        // engine forget how the last one ended.
        fake.pictureStateValue = idle()
        for _ in 0..<9 { fireClock() }
        XCTAssertEqual(end(session), .timedOut, "4.5 s on, still showing")
        fireClock()
        XCTAssertNil(session.sstvOutgoing)
        XCTAssertEqual(sstvClocks.count, 0)
    }

    func testAnEndTheEngineForgotIsReadFromTheCall() {
        let (up, upFake) = onAir()
        fireClock()
        upFake.pictureStateValue = idle()
        fireClock()
        XCTAssertEqual(end(up), .cancelled)

        results = []
        sstvClocks = [:]
        let (down, downFake) = onAir()
        fireClock()
        downFake.pictureStateValue = idle()
        downFake.snapshotToReturn = snap(.idle)
        fireClock()
        XCTAssertEqual(end(down), .callEnded)
    }

    func testANewEngineClearsThePictureAndStopsTheOldOne() {
        let (session, fake) = onAir()
        let replacement = FakeStation()
        session.reconfigure(station: replacement, hasCredentials: true)
        XCTAssertNil(session.sstvOutgoing)
        XCTAssertEqual(fake.pictureLog.last, "cancel")
        XCTAssertEqual(replacement.pictureLog, [])
    }

    func testAQueuedSendDoesNotOutliveItsEngine() {
        let (session, fake) = onCall()
        send(session)
        let replacement = FakeStation()
        session.reconfigure(station: replacement, hasCredentials: true)
        runQueued()
        XCTAssertFalse(fake.pictureLog.contains("send"))
        XCTAssertFalse(replacement.pictureLog.contains("send"))
        XCTAssertNil(session.sstvOutgoing)
    }

    // MARK: - When the engine's state cannot be read

    /// A picture the engine has, with every state read failing from the start.
    private func unreadable(
        sources: StationPTTSourceSet
    ) -> (CallSession, FakeStation) {
        let (session, fake) = onCall()
        fake.pictureStateError = NullStationError.noEngine
        send(session)
        runQueued()
        fake.snapshotToReturn = snap(sources: sources)
        return (session, fake)
    }

    /// On a fresh call Send is offered and a press talks.
    private func checkNextCallIsNormal(
        _ session: CallSession, _ fake: FakeStation, line: UInt = #line
    ) throws {
        fake.snapshotToReturn = snap()
        session.poll()
        XCTAssertEqual(session.sstvSendAvailability, .available, line: line)
        XCTAssertFalse(session.manualPressStops, line: line)
        try session.setPTT(true)
        XCTAssertEqual(fake.keyingLog.last, "pttSource(manual,true)", line: line)
    }

    func testHangingUpClearsAnUnreadablePicture() throws {
        let (session, fake) = unreadable(sources: .picture)
        session.poll()
        XCTAssertTrue(session.pictureInProgress)
        try session.disconnect()
        XCTAssertEqual(end(session), .callEnded)
        try checkNextCallIsNormal(session, fake)
    }

    func testTheFarEndHangingUpClearsAnUnreadablePicture() throws {
        let (session, fake) = unreadable(sources: .picture)
        fireClock()
        XCTAssertTrue(session.pictureInProgress)
        fake.snapshotToReturn = snap(.hangup)
        fireClock()
        XCTAssertEqual(end(session), .callEnded)
        try checkNextCallIsNormal(session, fake)
    }

    func testANewDialClearsAnUnreadablePictureWhoseHangupNobodySaw() throws {
        let (session, fake) = unreadable(sources: .picture)
        session.poll()
        try session.connect(node: "2001", network: .allstar)
        fake.snapshotToReturn = snap()
        try session.setPTT(true)
        XCTAssertEqual(end(session), .callEnded)
        XCTAssertEqual(fake.keyingLog, ["pttSource(manual,true)"])
    }

    func testAnUnreadablePictureEndsWhenItLetsGoOfTheKey() throws {
        let (session, fake) = unreadable(sources: .picture)
        session.poll()
        for _ in 0..<10 { fireClock() }
        XCTAssertTrue(session.pictureInProgress, "still holding the key, still going")
        fake.snapshotToReturn = snap()
        fireClock()
        XCTAssertEqual(end(session), .cancelled, "never claimed as sent")
        try checkNextCallIsNormal(session, fake)
    }

    func testAnUnreadablePictureNeverSeenHoldingTheKeyEndsAfterAMoment() {
        // It was over before any snapshot could show it.
        let (session, _) = unreadable(sources: [])
        fireClock()
        fireClock()
        XCTAssertTrue(session.pictureInProgress, "half a second of failed reads proves nothing")
        fireClock()
        XCTAssertEqual(end(session), .cancelled)
    }

    func testAFailedReadBeforeTheSnapshotShowsThePictureDoesNotEndIt() throws {
        let (session, fake) = unreadable(sources: [])
        session.poll()
        XCTAssertEqual(session.sstvOutgoing?.phase, .starting)
        // The press is a stop; the next one talks.
        try session.setPTT(true)
        XCTAssertEqual(fake.keyingLog, ["pttStopAll"])
        XCTAssertTrue(fake.pictureLog.contains("cancel"))
        XCTAssertEqual(end(session), .cancelled)
        try session.setPTT(false)
        try session.setPTT(true)
        XCTAssertEqual(fake.keyingLog.last, "pttSource(manual,true)")
    }

    func testAnUnreadableStopStaysOnTheCardWhileTheKeyIsDown() {
        let (session, fake) = unreadable(sources: .picture)
        session.stopPicture()
        XCTAssertTrue(session.pictureInProgress, "never Stopped over a keyed transmitter")
        fake.snapshotToReturn = snap()
        fireClock()
        XCTAssertEqual(end(session), .cancelled)
    }

    func testOneFailedReadMidPictureChangesNothing() {
        let (session, fake) = onAir()
        fake.snapshotToReturn = snap(sources: .picture)
        fireClock()
        let before = session.sstvOutgoing
        XCTAssertEqual(before?.phase, .sending(sentSecs: 10, totalSecs: 77.1))
        fake.pictureStateError = NullStationError.noEngine
        fireClock()
        XCTAssertEqual(session.sstvOutgoing, before)
        fake.pictureStateError = nil
        fake.pictureStateValue = sending(11)
        fireClock()
        XCTAssertEqual(session.sstvOutgoing?.phase, .sending(sentSecs: 11, totalSecs: 77.1))
        fake.pictureStateValue = ended(.sent)
        fireClock()
        XCTAssertEqual(end(session), .sent)
    }
}
