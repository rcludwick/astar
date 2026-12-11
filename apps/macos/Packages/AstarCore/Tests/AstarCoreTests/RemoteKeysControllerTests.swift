// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import XCTest

@testable import AstarCore

/// Stands in for the HID reader. No IOHIDManager exists in any test: the test
/// plays the device's reports and its coming and going by hand.
final class FakeRemoteKeysReader: RemoteKeysReader {
    var onReport: ((UInt8) -> Void)?
    var onPresence: ((Bool) -> Void)?
    private(set) var started: [String] = []
    private(set) var stopCount = 0
    /// Report the device present from inside `start`, the way the real reader
    /// does when the device is already connected and the seize succeeds.
    var presentOnStart = false

    func start(namePrefix: String) {
        started.append(namePrefix)
        if presentOnStart { onPresence?(true) }
    }
    func stop() { stopCount += 1 }

    func send(_ byte: UInt8) { onReport?(byte) }
    func present(_ present: Bool) { onPresence?(present) }
}

/// Records what would have been spoken.
final class FakeSpeaker: SpokenPrompt {
    private(set) var spoken: [String] = []
    func speak(_ text: String) { spoken.append(text) }
}

enum RemoteKeysFixtures {
    static let m600: BLEButtonDevice = BLEButtonDevices.device(id: "pryme-ptt-m600")!
    static let up: UInt8 = 0x40
    static let down: UInt8 = 0x20
    static let repeater: UInt8 = 0x01
    static let none: UInt8 = 0x00
}

/// One `RemoteKeysController` over a real `CallSession` on a `FakeStation`,
/// a real `Dialer` and `RepeaterCycler`, a fake reader, a fake speaker, a
/// hand-fired ticker and a hand-set clock.
@MainActor
final class RemoteKeysRig {
    let station: FakeStation
    let session: CallSession
    let dialer: Dialer
    let cycler: RepeaterCycler
    let speaker = FakeSpeaker()
    let reader = FakeRemoteKeysReader()
    let ticker = ManualTicker()
    let clock = TestClock()
    let defaults: UserDefaults
    let controller: RemoteKeysController
    var favorites: [NodeEntry]
    var saved: [Float] = []
    /// What the controller's Input Monitoring check answers.
    var accessAnswer: RemoteKeysAccess = .granted
    private(set) var accessRequests = 0

    init(
        _ test: XCTestCase, favorites: [NodeEntry] = [], session: CallSession? = nil,
        station: FakeStation? = nil, defaults: UserDefaults? = nil
    ) {
        let defaults = defaults ?? bluetoothScratchDefaults(cleanup: test)
        self.defaults = defaults
        let station = station ?? FakeStation()
        self.station = station
        self.favorites = favorites
        let session =
            session
            ?? CallSession(
                station: station, hasCredentials: true,
                audioStore: UserDefaultsAudioSettingsStore(defaults),
                directoryStore: UserDefaultsNodeDirectoryStore(defaults),
                micProfileStore: UserDefaultsMicProfileStore(defaults), userDefaults: defaults)
        self.session = session
        let dialer = Dialer(session: session, defaults: defaults)
        self.dialer = dialer
        // The cycler reads the list once at init to restore its selection,
        // before `self` exists to read `favorites` through.
        let initialFavorites = favorites
        var list: () -> [NodeEntry] = { initialFavorites }
        cycler = RepeaterCycler(
            favorites: { list() }, isAvailable: { dialer.isAvailable($0) }, defaults: defaults)
        let clock = self.clock
        var save: (Float) -> Void = { _ in }
        var access: () -> RemoteKeysAccess = { .granted }
        var request: () -> Void = {}
        controller = RemoteKeysController(
            session: session, dialer: dialer, cycler: cycler, speaker: speaker, reader: reader,
            ticker: ticker, clockMS: { clock.ms }, saveOutputGain: { save($0) },
            defaults: defaults, accessCheck: { access() }, requestAccess: { request() })
        list = { [unowned self] in self.favorites }
        save = { [unowned self] in self.saved.append($0) }
        access = { [unowned self] in self.accessAnswer }
        request = { [unowned self] in self.accessRequests += 1 }
    }

    func attach() {
        controller.attach(device: RemoteKeysFixtures.m600)
        reader.present(true)
    }

    func snapshot(_ status: IaxStatus, ptt: Bool = false) {
        station.snapshotToReturn = CallSnapshot(
            status: status, ptt: ptt, remotePTT: false, txDB: -60, rxDB: -60, rttMS: nil)
        session.poll()
        // The controller follows the session with `watch`, which reports on
        // the next main-actor turn, as it does between two real polls.
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }

    /// Tap: press and release well inside the 600 ms hold.
    func tapRepeater() {
        reader.send(RemoteKeysFixtures.repeater)
        clock.ms += 100
        reader.send(RemoteKeysFixtures.none)
        clock.ms += 100
    }

    func tick(_ count: Int = 1, everyMS: UInt64 = 50) {
        for _ in 0..<count {
            clock.ms += everyMS
            ticker.fire()
        }
    }
}

@MainActor
final class RemoteKeysControllerTests: XCTestCase {
    private static let number = ["a": "2001", "b": "2002", "c": "2003"]

    private func entries(_ ids: String...) -> [NodeEntry] {
        ids.map {
            NodeEntry(
                id: $0, label: "Repeater \($0)", node: "\(Self.number[$0]!)@127.0.0.1",
                favorite: true)
        }
    }

    // MARK: - Nothing without the extra keys

    func testAttachWithoutRemoteKeysStartsNothing() {
        let rig = RemoteKeysRig(self)
        rig.controller.attach(device: BLETestFixtures.device)
        XCTAssertEqual(rig.reader.started, [], "a button without extra keys opens no HID reader")
        XCTAssertNil(rig.session.onIdlePress, "and changes nothing about its PTT")
    }

    func testAttachStartsTheReaderAndPresenceRunsTheTicker() {
        let rig = RemoteKeysRig(self)
        rig.controller.attach(device: RemoteKeysFixtures.m600)
        XCTAssertEqual(rig.reader.started, ["PTT-M600"])
        XCTAssertFalse(rig.ticker.isRunning, "no ticks until the HID device is there")
        XCTAssertFalse(rig.controller.devicePresent)
        XCTAssertEqual(rig.controller.access, .granted)

        rig.reader.present(true)
        XCTAssertTrue(rig.controller.devicePresent)
        XCTAssertFalse(rig.ticker.isRunning, "no ticks until a key is held")

        rig.reader.send(RemoteKeysFixtures.up)
        XCTAssertTrue(rig.ticker.isRunning)
        XCTAssertEqual(rig.ticker.periodMS, 50)

        rig.controller.detach()
        XCTAssertEqual(rig.reader.stopCount, 1)
        XCTAssertFalse(rig.ticker.isRunning)
        XCTAssertFalse(rig.controller.devicePresent)
        XCTAssertNil(rig.session.onIdlePress)
    }

    // MARK: - Input Monitoring

    func testAccessGrantedLaterRestartsTheReaderWithoutARelaunch() {
        let rig = RemoteKeysRig(self)
        rig.accessAnswer = .unknown
        rig.controller.attach(device: RemoteKeysFixtures.m600)
        XCTAssertEqual(rig.accessRequests, 1, "asked once, at attach")
        XCTAssertEqual(rig.controller.access, .unknown)
        XCTAssertEqual(rig.reader.started.count, 1)
        XCTAssertEqual(rig.ticker.periodMS, 2_000, "checks again every 2 s")

        rig.ticker.fire()
        XCTAssertEqual(rig.reader.started.count, 1, "still not granted: nothing restarts")

        rig.accessAnswer = .granted
        rig.ticker.fire()
        XCTAssertEqual(rig.controller.access, .granted)
        XCTAssertEqual(rig.reader.stopCount, 1)
        XCTAssertEqual(rig.reader.started, ["PTT-M600", "PTT-M600"], "started over to seize")
        XCTAssertFalse(rig.ticker.isRunning, "polling stops once granted")

        rig.controller.refreshAccess()
        XCTAssertEqual(rig.reader.started.count, 2, "only on the change to granted")

        rig.reader.present(true)
        XCTAssertFalse(rig.ticker.isRunning, "present, nothing held: no ticks")
        rig.reader.send(RemoteKeysFixtures.up)
        XCTAssertEqual(rig.ticker.periodMS, 50)
        XCTAssertTrue(rig.ticker.isRunning)
    }

    func testDevicePresentAtStartKeepsTheKeyTickerWhileAccessIsUnsettled() {
        let rig = RemoteKeysRig(self)
        rig.accessAnswer = .unknown
        rig.reader.presentOnStart = true
        rig.controller.attach(device: RemoteKeysFixtures.m600)
        XCTAssertTrue(rig.controller.devicePresent)
        XCTAssertFalse(rig.ticker.isRunning, "a held device needs no access poll")

        rig.reader.send(RemoteKeysFixtures.up)
        XCTAssertEqual(rig.ticker.periodMS, 50, "the access poll never displaces key ticks")
        rig.tick(8)  // 400 ms: the first repeat
        XCTAssertEqual(rig.saved, [1.25, 1.5])

        rig.accessAnswer = .granted
        rig.controller.refreshAccess()
        XCTAssertEqual(rig.reader.started.count, 1, "a held device is not restarted")
        XCTAssertEqual(rig.ticker.periodMS, 50)
        rig.tick(2)  // 100 ms later: the next repeat
        XCTAssertEqual(rig.saved, [1.25, 1.5, 1.75], "still repeating")
        rig.reader.send(RemoteKeysFixtures.none)
        XCTAssertFalse(rig.ticker.isRunning, "released: the ticker stops")
    }

    func testNoTickerRunsWhileTheDeviceIsPresentAndNoKeyIsHeld() {
        let rig = RemoteKeysRig(self, favorites: entries("a", "b"))
        rig.attach()
        XCTAssertFalse(rig.ticker.isRunning, "present, nothing held")

        rig.reader.send(RemoteKeysFixtures.repeater)
        XCTAssertTrue(rig.ticker.isRunning, "a press starts the ticker")
        rig.reader.send(RemoteKeysFixtures.none)
        XCTAssertFalse(rig.ticker.isRunning, "the release stops it")
        XCTAssertEqual(rig.speaker.spoken, ["Repeater a"], "the tap still acted")

        rig.reader.send(RemoteKeysFixtures.down)
        XCTAssertTrue(rig.ticker.isRunning)
        rig.reader.present(false)
        XCTAssertFalse(rig.ticker.isRunning, "a vanished device holds nothing")
    }

    func testAppBecomingActiveRefreshesAccess() {
        let rig = RemoteKeysRig(self)
        rig.accessAnswer = .denied
        rig.controller.attach(device: RemoteKeysFixtures.m600)
        rig.accessAnswer = .granted

        rig.controller.refreshAccess()

        XCTAssertEqual(rig.controller.access, .granted)
        XCTAssertEqual(rig.reader.started.count, 2)
    }

    func testGrantedAtAttachAsksNothingAndDoesNotPoll() {
        let rig = RemoteKeysRig(self)
        rig.controller.attach(device: RemoteKeysFixtures.m600)
        XCTAssertEqual(rig.accessRequests, 0)
        XCTAssertFalse(rig.ticker.isRunning)
    }

    // MARK: - Volume

    func testVolumeUpStepsAndSaves() {
        let rig = RemoteKeysRig(self)
        rig.attach()
        XCTAssertEqual(rig.session.outputGain, 1.0)

        rig.reader.send(RemoteKeysFixtures.up)
        rig.reader.send(RemoteKeysFixtures.none)

        XCTAssertEqual(rig.session.outputGain, 1.25)
        XCTAssertEqual(rig.station.outputGainCalls, [1.25])
        XCTAssertEqual(rig.saved, [1.25], "one save")
    }

    func testVolumeHeldRepeatsThroughTheTicker() {
        let rig = RemoteKeysRig(self)
        rig.attach()
        rig.reader.send(RemoteKeysFixtures.up)
        rig.tick(8)  // 400 ms: the first repeat is due
        rig.tick(2)  // 100 ms later: the second
        rig.reader.send(RemoteKeysFixtures.none)
        XCTAssertEqual(rig.saved, [1.25, 1.5, 1.75])
    }

    func testVolumeClampedAtBoundsSavesNothing() throws {
        let rig = RemoteKeysRig(self)
        rig.attach()
        // At the bottom: − changes nothing.
        rig.reader.send(RemoteKeysFixtures.down)
        rig.reader.send(RemoteKeysFixtures.none)
        XCTAssertEqual(rig.station.outputGainCalls, [])
        XCTAssertEqual(rig.saved, [])

        // At the top: + changes nothing.
        try rig.session.setOutputGain(4.0)
        rig.reader.send(RemoteKeysFixtures.up)
        rig.reader.send(RemoteKeysFixtures.none)
        XCTAssertEqual(rig.station.outputGainCalls, [4.0], "only the test's own set")
        XCTAssertEqual(rig.saved, [])

        // One step below the top moves, and stops at the top.
        try rig.session.setOutputGain(3.9)
        rig.reader.send(RemoteKeysFixtures.up)
        rig.reader.send(RemoteKeysFixtures.none)
        XCTAssertEqual(rig.session.outputGain, 4.0)
        XCTAssertEqual(rig.saved, [4.0])
    }

    // MARK: - Repeater

    func testRepeaterTapSelectsNextAndSpeaksLabel() {
        let rig = RemoteKeysRig(self, favorites: entries("a", "b"))
        rig.attach()

        rig.tapRepeater()
        XCTAssertEqual(rig.dialer.target, "2001@127.0.0.1")
        XCTAssertEqual(rig.speaker.spoken, ["Repeater a"])

        rig.tapRepeater()
        XCTAssertEqual(rig.dialer.target, "2002@127.0.0.1")
        XCTAssertEqual(rig.speaker.spoken, ["Repeater a", "Repeater b"])
        XCTAssertTrue(rig.station.callLog.isEmpty, "selecting never dials")
    }

    func testRepeaterHoldSelectsPrevious() {
        let rig = RemoteKeysRig(self, favorites: entries("a", "b", "c"))
        rig.attach()
        rig.reader.send(RemoteKeysFixtures.repeater)
        rig.tick(12)  // 600 ms
        XCTAssertEqual(rig.dialer.target, "2003@127.0.0.1", "acts at the hold mark")
        rig.reader.send(RemoteKeysFixtures.none)
        XCTAssertEqual(rig.speaker.spoken, ["Repeater c"], "the release does nothing more")
    }

    func testRepeaterIgnoredWhileTransmitting() {
        let rig = RemoteKeysRig(self, favorites: entries("a", "b"))
        rig.attach()
        rig.snapshot(.answered, ptt: true)

        rig.tapRepeater()

        XCTAssertEqual(rig.dialer.target, "")
        XCTAssertEqual(rig.speaker.spoken, [])
        XCTAssertEqual(rig.station.disconnectCount, 0, "a transmission is never cut")
    }

    func testRepeaterOnAnsweredCallDisconnectsThenSelects() {
        let rig = RemoteKeysRig(self, favorites: entries("a", "b"))
        rig.attach()
        rig.snapshot(.answered)
        rig.dialer.target = "typed"

        rig.tapRepeater()

        XCTAssertEqual(rig.station.callLog, ["disconnect"], "one hang-up, no dial")
        XCTAssertEqual(rig.dialer.target, "2001@127.0.0.1", "then the selection replaces it")
        XCTAssertEqual(rig.speaker.spoken, ["Repeater a"])
    }

    func testRepeaterWhileDialingCancelsThenSelects() {
        let rig = RemoteKeysRig(self, favorites: entries("a", "b"))
        rig.attach()
        rig.snapshot(.dialing)

        rig.tapRepeater()

        XCTAssertEqual(rig.station.callLog, ["disconnect"])
        XCTAssertEqual(rig.dialer.target, "2001@127.0.0.1")
    }

    func testRepeaterWithNoCallDoesNotDisconnect() {
        let rig = RemoteKeysRig(self, favorites: entries("a"))
        rig.attach()
        rig.tapRepeater()
        XCTAssertEqual(rig.station.disconnectCount, 0)
    }

    func testSpeakNamesOffSpeaksNothing() {
        let rig = RemoteKeysRig(self, favorites: entries("a", "b"))
        rig.defaults.set(false, forKey: RemoteKeysController.speakNamesKey)
        rig.attach()

        rig.tapRepeater()

        XCTAssertEqual(rig.dialer.target, "2001@127.0.0.1", "it still selects")
        XCTAssertEqual(rig.speaker.spoken, [])
    }

    func testNoFavoritesSpeaksNoStarredRepeaters() {
        let rig = RemoteKeysRig(self)
        rig.defaults.set(false, forKey: RemoteKeysController.speakNamesKey)
        rig.attach()

        rig.tapRepeater()

        XCTAssertEqual(rig.speaker.spoken, ["No starred repeaters"], "feedback, not a name")
        XCTAssertEqual(rig.dialer.target, "")
    }

    // MARK: - The HID device going away

    func testPresenceLostMidHoldStopsRepeats() {
        let rig = RemoteKeysRig(self)
        rig.attach()
        rig.reader.send(RemoteKeysFixtures.up)
        XCTAssertEqual(rig.saved, [1.25])

        rig.reader.present(false)
        XCTAssertFalse(rig.controller.devicePresent)
        XCTAssertFalse(rig.ticker.isRunning)
        rig.tick(20)
        XCTAssertEqual(rig.saved, [1.25], "a stopped ticker fires nothing")

        rig.reader.present(true)
        rig.tick(20)
        XCTAssertEqual(rig.saved, [1.25], "the held key was forgotten: no repeats")

        rig.reader.send(RemoteKeysFixtures.up)
        XCTAssertEqual(rig.saved, [1.25, 1.5], "the next press starts clean")
    }

    // MARK: - Spoken dial failures

    func testFailedButtonDialSpeaksTheFavoriteLabel() {
        let rig = RemoteKeysRig(self, favorites: entries("a"))
        rig.attach()
        rig.station.connectWTError = StationError(code: -6, text: "address resolution failed")
        rig.tapRepeater()
        XCTAssertTrue(rig.session.onIdlePress?() == true)

        waitUntil { rig.dialer.errorText != nil && !rig.session.isConnecting }
        XCTAssertEqual(rig.speaker.spoken, ["Repeater a", "Couldn't connect to Repeater a"])
    }

    func testFailedButtonDialOfTypedTextSpeaksTheNode() {
        let rig = RemoteKeysRig(self)
        rig.attach()
        rig.station.connectWTError = StationError(code: -6, text: "address resolution failed")
        rig.dialer.target = "77777@127.0.0.1"
        XCTAssertTrue(rig.session.onIdlePress?() == true)

        waitUntil { rig.dialer.errorText != nil && !rig.session.isConnecting }
        XCTAssertEqual(rig.speaker.spoken, ["Couldn't connect to 77777@127.0.0.1"])
    }

    /// A DMR password test in Settings holds off every dial for a few seconds.
    /// Nothing is wrong with the repeater, so its name isn't in the reason.
    func testAButtonDialDuringADMRTestSaysATestIsRunning() {
        let defaults = bluetoothScratchDefaults(cleanup: self)
        let station = FakeStation()
        let session = CallSession(
            station: station, hasCredentials: true,
            dmrPasswords: InMemoryDmrPasswordStore(["tgif": "not-a-real-password"]),
            userDefaults: defaults)
        session.dmrRadioID = "1234567"
        let rig = RemoteKeysRig(
            self, favorites: entries("a"), session: session, station: station, defaults: defaults)
        rig.attach()
        rig.tapRepeater()

        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        station.connectEntered = entered
        station.connectGate = gate
        let done = expectation(description: "the test returned")
        DispatchQueue.global(qos: .userInitiated).async {
            _ = try? session.testDMRLogin(system: "tgif", host: "dmr.invalid", port: 62031)
            done.fulfill()
        }
        entered.wait()

        XCTAssertEqual(session.bluetoothPTT(.press), .dialed)
        waitUntil { rig.dialer.errorText != nil && !session.isConnecting }
        XCTAssertEqual(
            rig.speaker.spoken,
            ["Repeater a", "A test is still running. Try again in a moment."])
        XCTAssertNil(station.connectedNode, "nothing was dialed")
        XCTAssertEqual(station.pttLog, [], "and nothing was keyed")

        gate.signal()
        wait(for: [done], timeout: 2)
    }

    func testIdlePressOnTextThatNamesNothingSaysSoAndDoesNotDial() {
        let rig = RemoteKeysRig(self)
        rig.attach()
        rig.dialer.target = "not a node!"
        XCTAssertFalse(rig.session.onIdlePress?() ?? true)
        XCTAssertEqual(rig.speaker.spoken, ["Couldn't connect to not a node!"])
        XCTAssertFalse(rig.session.isConnecting)
    }

    func testRepeaterCancellingAButtonDialSilencesItsFailure() {
        let rig = RemoteKeysRig(self, favorites: entries("a"))
        rig.attach()
        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        rig.station.connectEntered = entered
        rig.station.connectGate = gate
        rig.station.connectWTError = StationError(code: -6, text: "address resolution failed")
        rig.dialer.target = "77777@127.0.0.1"
        XCTAssertTrue(rig.session.onIdlePress?() == true)
        XCTAssertEqual(entered.wait(timeout: .now() + 2), .success, "the dial is in flight")

        // The dial's own stale-call teardown may already have counted one.
        let before = rig.station.disconnectCount
        rig.tapRepeater()
        XCTAssertEqual(rig.station.disconnectCount, before + 1, "the key cancelled the dial")
        gate.signal()

        waitUntil { rig.dialer.errorText != nil && !rig.session.isConnecting }
        XCTAssertEqual(rig.speaker.spoken, ["Repeater a"], "the abandoned dial is not spoken")
    }

    func testFailedPopoverDialIsNotSpoken() {
        let rig = RemoteKeysRig(self)
        rig.attach()
        rig.station.connectWTError = StationError(code: -6, text: "address resolution failed")
        rig.dialer.target = "77777@127.0.0.1"
        rig.dialer.connect()

        waitUntil { rig.dialer.errorText != nil && !rig.session.isConnecting }
        XCTAssertEqual(rig.speaker.spoken, [])
    }

    func testUnansweredButtonDialIsSpokenOnce() {
        let rig = RemoteKeysRig(self)
        rig.attach()
        rig.dialer.target = "77777@127.0.0.1"
        XCTAssertTrue(rig.session.onIdlePress?() == true)
        waitUntil { rig.station.connectedNode != nil && !rig.session.isConnecting }
        XCTAssertEqual(rig.speaker.spoken, [], "connect returned: still waiting for an answer")

        rig.snapshot(.dialing)
        XCTAssertEqual(rig.speaker.spoken, [])
        rig.snapshot(.hangup)
        XCTAssertNotNil(rig.session.lastDialFailure, "precondition: the session saw no answer")
        XCTAssertEqual(rig.speaker.spoken, ["Couldn't connect to 77777@127.0.0.1"])

        rig.snapshot(.idle)
        XCTAssertEqual(rig.speaker.spoken.count, 1, "spoken once")
    }

    func testUnansweredButtonDialOfAFavoriteSpeaksItsLabel() {
        let rig = RemoteKeysRig(self, favorites: entries("a"))
        rig.attach()
        rig.tapRepeater()
        XCTAssertTrue(rig.session.onIdlePress?() == true)
        waitUntil { rig.station.connectedNode != nil && !rig.session.isConnecting }

        rig.snapshot(.dialing)
        rig.snapshot(.hangup)
        XCTAssertEqual(rig.speaker.spoken, ["Repeater a", "Couldn't connect to Repeater a"])
    }

    func testAnsweredButtonDialSpeaksNothingLater() {
        let rig = RemoteKeysRig(self)
        rig.attach()
        rig.dialer.target = "77777@127.0.0.1"
        XCTAssertTrue(rig.session.onIdlePress?() == true)
        waitUntil { rig.station.connectedNode != nil && !rig.session.isConnecting }

        rig.snapshot(.dialing)
        rig.snapshot(.answered)
        // A later no-answer edge on the same session is no longer this
        // button's dial.
        rig.snapshot(.dialing)
        rig.snapshot(.hangup)
        XCTAssertNotNil(rig.session.lastDialFailure, "precondition: a failure was published")
        XCTAssertEqual(rig.speaker.spoken, [])
    }

    func testRepeaterKeyAfterAButtonDialSilencesTheNoAnswer() {
        let rig = RemoteKeysRig(self, favorites: entries("a"))
        rig.attach()
        rig.dialer.target = "77777@127.0.0.1"
        XCTAssertTrue(rig.session.onIdlePress?() == true)
        waitUntil { rig.station.connectedNode != nil && !rig.session.isConnecting }
        rig.snapshot(.dialing)

        rig.tapRepeater()  // hangs up the dial, then selects
        rig.snapshot(.hangup)
        XCTAssertEqual(rig.speaker.spoken, ["Repeater a"])
    }

    // MARK: - The selection after a relaunch

    func testIdlePressAfterRelaunchDialsTheRestoredSelection() {
        let defaults = bluetoothScratchDefaults(cleanup: self)
        defaults.set("b", forKey: RepeaterCycler.selectedKey)
        let rig = RemoteKeysRig(self, favorites: entries("a", "b"), defaults: defaults)
        rig.attach()
        XCTAssertEqual(rig.dialer.target, "", "the popover's field starts empty")

        XCTAssertTrue(rig.session.onIdlePress?() == true)
        XCTAssertEqual(rig.dialer.target, "2002@127.0.0.1")
        waitUntil { rig.station.connectedNode != nil && !rig.session.isConnecting }
        XCTAssertEqual(rig.speaker.spoken, [], "it dials rather than saying nothing to dial")
    }

    func testIdlePressWithEmptyFieldAndNoSelectionSaysNothingToDial() {
        let rig = RemoteKeysRig(self, favorites: entries("a"))
        rig.attach()
        XCTAssertFalse(rig.session.onIdlePress?() ?? true)
        XCTAssertEqual(rig.speaker.spoken, ["Nothing to dial"])
        XCTAssertFalse(rig.session.isConnecting)
    }

    func testSucceededButtonDialThenFailedPopoverDialIsNotSpoken() {
        let rig = RemoteKeysRig(self)
        rig.attach()
        rig.dialer.target = "77777@127.0.0.1"
        XCTAssertTrue(rig.session.onIdlePress?() == true)
        waitUntil { rig.station.connectedNode != nil && !rig.session.isConnecting }

        rig.station.connectWTError = StationError(code: -6, text: "address resolution failed")
        rig.dialer.connect()
        waitUntil { rig.dialer.errorText != nil && !rig.session.isConnecting }
        XCTAssertEqual(rig.speaker.spoken, [])
    }

}
