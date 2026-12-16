// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import XCTest

@testable import AstarCore

/// A real `CallSession` over a `FakeStation`, followed by a real
/// `CallAnnouncementFeed`. Every announcement the feed hands on is kept, in
/// order. The talk-timer tick is fired by hand and the clock is the real one
/// plus a skew a test can advance, so the PTT bounce window and the Bluetooth
/// keyed-loss window both read sensible times. Nothing here keys a radio, opens
/// a device or uses the network.
@MainActor
private final class FeedRig {
    /// The station behind `session` when the rig built it. A rig handed a
    /// session leaves this one unused.
    let station = FakeStation()
    let session: CallSession
    var feed: CallAnnouncementFeed?
    var posted: [Announcement] = []
    /// Added to the real clock.
    var skew: TimeInterval = 0
    /// What the talk-timer tick reports.
    var phase: TalkTimer.Phase?
    /// The running talk-timer tick, or nil when none is running.
    var tick: (@MainActor () -> Void)?
    var ticksStarted = 0
    var ticksStopped = 0

    /// With `answered`, the session is already on an answered call before the
    /// feed starts following it, so the call itself is not news.
    init(
        _ test: XCTestCase, answered: Bool = false, bluetooth: BluetoothPTTController? = nil,
        session: CallSession? = nil
    ) {
        self.session =
            session ?? hermeticSession(station, defaults: bluetoothScratchDefaults(cleanup: test))
        if answered {
            station.snapshotToReturn = CallSnapshot(
                status: .answered, ptt: false, remotePTT: false, txDB: -60, rxDB: -60, rttMS: 20)
            self.session.poll()
        }
        start(bluetooth: bluetooth)
    }

    private func start(bluetooth: BluetoothPTTController?) {
        // Weak, not unowned: the feed's own deinit stops a running tick, and
        // that runs while this rig is being torn down.
        feed = CallAnnouncementFeed(
            session: session, bluetooth: bluetooth,
            now: { [weak self] in Date().addingTimeInterval(self?.skew ?? 0) },
            repeatEvery: { [weak self] interval, tick in
                XCTAssertEqual(interval, 1, "the talk timer ticks once a second")
                self?.ticksStarted += 1
                self?.tick = tick
                return { [weak self] in
                    self?.ticksStopped += 1
                    self?.tick = nil
                }
            },
            talkTimerPhase: { [weak self] _ in self?.phase },
            post: { [weak self] in self?.posted.append(contentsOf: $0) })
    }

}

/// The announcements, end to end: a model changes, the feed follows it, and
/// the exact text VoiceOver would speak comes out once. The wording is copied
/// from the planner as it stands, so a change in which value a channel follows
/// (or a channel that stops following at all) turns these red.
///
/// Each step lets the main actor take a few turns before it looks, because
/// no channel speaks in the same turn as the write that caused it. The wait
/// counts turns, not time, so a loaded machine cannot make it too short.
@MainActor
final class AnnouncementWatchTests: XCTestCase {
    /// Lets one turn of the main actor go by. A write to a watched property
    /// schedules the watcher's re-read on the main actor at once, so a marker
    /// job scheduled after the write runs after that re-read. Yields until the
    /// marker has run, a bounded number of times.
    private func mainTurn(file: StaticString = #filePath, line: UInt = #line) async {
        var done = false
        Task { @MainActor in done = true }
        var yields = 0
        while !done && yields < 100_000 {
            await Task.yield()
            yields += 1
        }
        XCTAssertTrue(done, "the main actor did not take a turn", file: file, line: line)
    }

    /// Three main-actor turns: the watcher's re-read, the feed's post, and a
    /// spare turn in which a duplicate announcement would show up.
    private func settle(file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<3 { await mainTurn(file: file, line: line) }
    }

    private func answered(ptt: Bool = false) -> CallSnapshot {
        CallSnapshot(
            status: .answered, ptt: ptt, remotePTT: false, txDB: -60, rxDB: -60, rttMS: 20)
    }

    // MARK: - Session channels

    func testNothingIsSpokenAtStart() async {
        let rig = FeedRig(self)
        rig.session.poll()
        await settle()
        XCTAssertEqual(rig.posted, [])
    }

    func testCallConnectsAndEnds() async {
        let rig = FeedRig(self)
        rig.session.poll()
        await settle()
        rig.session.setDialedNode("77777")
        rig.station.snapshotToReturn.status = .dialing
        rig.session.poll()
        await settle()
        XCTAssertEqual(rig.posted, [], "dialing says nothing")

        rig.station.snapshotToReturn.status = .answered
        rig.session.poll()
        await settle()
        XCTAssertEqual(
            rig.posted, [Announcement(text: "Connected to node 77777", priority: .medium)])

        rig.station.snapshotToReturn.status = .hangup
        rig.session.poll()
        await settle()
        rig.station.snapshotToReturn.status = .idle
        rig.session.poll()
        await settle()
        XCTAssertEqual(
            rig.posted,
            [
                Announcement(text: "Connected to node 77777", priority: .medium),
                Announcement(text: "Call ended", priority: .medium),
            ])
    }

    func testTransmitStartAndStop() async {
        let rig = FeedRig(self, answered: true)
        await settle()

        // The planner counts its first, priming value as an edge, so a key
        // inside the 0.3 s bounce window after the feed starts is swallowed.
        rig.skew += 1
        rig.station.snapshotToReturn.ptt = true
        rig.session.poll()
        await settle()
        XCTAssertEqual(rig.posted, [Announcement(text: "Transmitting", priority: .high)])

        rig.skew += 1  // past the 0.3 s bounce window
        rig.station.snapshotToReturn.ptt = false
        rig.session.poll()
        await settle()
        XCTAssertEqual(
            rig.posted,
            [
                Announcement(text: "Transmitting", priority: .high),
                Announcement(text: "Transmission ended", priority: .high),
            ])
    }

    func testForcedStopSpeaksOncePerStop() async {
        let rig = FeedRig(self, answered: true)
        await settle()

        rig.station.snapshotToReturn.pttForcedSeq = 1
        rig.station.snapshotToReturn.pttForcedSources = .manual
        rig.station.snapshotToReturn.pttForcedReason = .txTimeout
        rig.station.snapshotToReturn.pttTxTimeoutMS = 120_000
        rig.session.poll()
        await settle()
        rig.session.poll()  // the same stop again: silent
        await settle()
        XCTAssertEqual(
            rig.posted,
            [
                Announcement(
                    text: "Transmit stopped after 2 minutes. Release to talk again.",
                    priority: .high)
            ])
    }

    func testAPictureSpeaksItsStartAndItsEndThroughTheFeed() async {
        let rig = FeedRig(self, answered: true)
        await settle()
        var outgoing = SstvOutgoing(mode: "Scottie 2", totalSecs: 77.1, phase: .starting)
        rig.session.sstvOutgoing = outgoing
        await settle()
        outgoing.phase = .sending(sentSecs: 10, totalSecs: 77.1)
        rig.session.sstvOutgoing = outgoing
        await settle()
        // The time-out cuts it: the engine reports a forced stop of the
        // picture's own source, and the picture's end. One event, one sentence.
        rig.station.snapshotToReturn.pttForcedSeq = 1
        rig.station.snapshotToReturn.pttForcedSources = .picture
        rig.station.snapshotToReturn.pttForcedReason = .txTimeout
        rig.station.snapshotToReturn.pttTxTimeoutMS = 120_000
        rig.session.poll()
        outgoing.phase = .ended(.timedOut, at: Date())
        rig.session.sstvOutgoing = outgoing
        await settle()
        XCTAssertEqual(
            rig.posted,
            [
                Announcement(text: "Sending picture, Scottie 2, 1 min 18 s", priority: .medium),
                Announcement(text: "Cut off by the transmit time limit", priority: .high),
            ])
    }

    /// "Sending picture" is spoken as Send is pressed, so a refusal that
    /// follows must be spoken too. The same refusal twice is two presses.
    func testARefusedPictureIsSpokenEachTime() async {
        let rig = FeedRig(self, answered: true)
        await settle()
        rig.session.pictureSendingCompiled = true
        rig.session.sstvSettings.sendShown = true
        rig.station.sendPictureError = StationError(
            code: StationError.pictureRefusedCode, text: "picture not sent")
        rig.station.pictureStateValue = PictureSendState(
            phase: .idle, pending: false, allowed: true, refused: .onAir)
        var work: [() -> Void] = []
        rig.session.runPictureWork = { work.append($0) }
        let mode = PictureMode(index: 2, name: "Scottie 2", width: 320, height: 256, seconds: 77.1)

        for _ in 0..<2 {
            rig.session.sendPreparedPicture(mode: mode) { _ in }
            await settle()
            work.removeFirst()()
            await settle()
        }
        let one = [
            Announcement(text: "Sending picture, Scottie 2, 1 min 18 s", priority: .medium),
            Announcement(text: "Not while transmitting", priority: .high),
        ]
        XCTAssertEqual(rig.posted, one + one)
    }

    func testTxDisabledAndEnabled() async {
        let rig = FeedRig(self)
        rig.session.poll()
        await settle()

        rig.session.setTxDisabled(true)
        await settle()
        rig.session.setTxDisabled(false)
        await settle()
        XCTAssertEqual(
            rig.posted,
            [
                Announcement(text: "TX disabled, listening only", priority: .high),
                Announcement(text: "TX enabled", priority: .high),
            ])
    }

    func testDialFailureIsSpoken() async {
        let rig = FeedRig(self)
        rig.session.poll()
        await settle()
        rig.session.setDialedNode("2001")
        rig.station.snapshotToReturn.status = .dialing
        rig.session.poll()
        await settle()

        rig.station.snapshotToReturn.status = .hangup
        rig.session.poll()
        await settle()
        XCTAssertEqual(
            rig.posted, [Announcement(text: "Node 2001 didn’t answer.", priority: .medium)])
    }

    func testCommandSentWhenTheSequenceFinishes() async {
        let rig = FeedRig(self, answered: true)
        await settle()

        rig.station.snapshotToReturn.dtmfTotal = 4
        rig.station.snapshotToReturn.dtmfPlayed = 1
        rig.session.poll()
        await settle()
        XCTAssertEqual(rig.posted, [], "a sequence starting says nothing")

        rig.station.snapshotToReturn.dtmfTotal = 0
        rig.station.snapshotToReturn.dtmfPlayed = 0
        rig.session.poll()
        await settle()
        XCTAssertEqual(rig.posted, [Announcement(text: "Command sent", priority: .medium)])
    }

    /// The talk timer ticks only while keyed: keying starts the tick,
    /// unkeying stops it, and a phase crossing during the hold is spoken.
    func testTalkTimerTicksOnlyWhileKeyed() async {
        let rig = FeedRig(self, answered: true)
        await settle()
        XCTAssertEqual(rig.ticksStarted, 0, "nothing ticks at rest")

        rig.phase = .green
        rig.skew += 1  // past the bounce window the priming value opened
        rig.station.snapshotToReturn.ptt = true
        rig.session.poll()
        await settle()
        XCTAssertEqual(rig.ticksStarted, 1)
        XCTAssertNotNil(rig.tick)

        rig.phase = .amber
        rig.tick?()
        rig.phase = .red
        rig.tick?()
        rig.tick?()  // still red: silent

        rig.skew += 1
        rig.station.snapshotToReturn.ptt = false
        rig.session.poll()
        await settle()
        XCTAssertEqual(rig.ticksStopped, 1, "unkeying stops the tick")
        XCTAssertNil(rig.tick)
        XCTAssertEqual(
            rig.posted,
            [
                Announcement(text: "Transmitting", priority: .high),
                Announcement(text: "Talk timer — wrap up soon", priority: .high),
                Announcement(text: "Talk timer — un-key to reset the repeater", priority: .high),
                Announcement(text: "Transmission ended", priority: .high),
            ])
    }

    // MARK: - The menu-bar icon

    func testStatusIconFollowsTheCall() throws {
        let defaults = bluetoothScratchDefaults(cleanup: self)
        let fake = FakeStation()
        let session = CallSession(
            station: fake, hasCredentials: true, audioStore: MemoryAudioStore(),
            directoryStore: MemoryNodeDirectoryStore(), userDefaults: defaults,
            recordingStore: MemoryRecordingSettingsStore())
        session.runRecordingWork = { $0() }
        session.poll()
        XCTAssertEqual(StatusIcon(session: session), StatusIcon(state: .idle, recording: false))

        try session.connect(node: "2000", network: .allstar)
        fake.snapshotToReturn = CallSnapshot(
            status: .dialing, ptt: false, remotePTT: false, txDB: -60, rxDB: -60, rttMS: nil)
        session.poll()
        fake.snapshotToReturn = answered()
        session.poll()
        XCTAssertEqual(
            StatusIcon(session: session), StatusIcon(state: .connected, recording: false))

        fake.recordStateValue = try RecordState.make(recording: true)
        session.toggleRecording()
        XCTAssertEqual(StatusIcon(session: session), StatusIcon(state: .connected, recording: true))

        fake.snapshotToReturn.remotePTT = true
        session.poll()
        XCTAssertEqual(StatusIcon(session: session), StatusIcon(state: .receiving, recording: true))

        fake.snapshotToReturn.ptt = true
        session.poll()
        XCTAssertEqual(
            StatusIcon(session: session), StatusIcon(state: .transmitting, recording: true),
            "transmit wins over receive")
    }

    /// The menu-bar icon follows the call through `watch`, as the status
    /// item does: one report per change, none for a poll that changes
    /// nothing the icon shows.
    func testStatusIconWatchFollowsTheCall() async {
        let rig = FeedRig(self)
        rig.session.setDialedNode("2000")
        var icons: [StatusIcon] = []
        let session = rig.session
        let token = watch {
            StatusIcon(session: session)
        } onChange: {
            icons.append($0)
        }
        XCTAssertEqual(icons, [StatusIcon(state: .idle, recording: false)])

        rig.station.snapshotToReturn = answered()
        rig.session.poll()
        await settle()
        rig.session.poll()  // nothing new
        await settle()
        rig.station.snapshotToReturn = answered(ptt: true)
        rig.session.poll()
        await settle()

        XCTAssertEqual(
            icons,
            [
                StatusIcon(state: .idle, recording: false),
                StatusIcon(state: .connected, recording: false),
                StatusIcon(state: .transmitting, recording: false),
            ])
        withExtendedLifetime((token, rig)) {}
    }

    // MARK: - Bluetooth channels

    /// A Bluetooth controller wired to the rig's session, with unit A
    /// confirmed, the adapter on and the link up on epoch 1.
    private func linkedBluetooth() -> (FeedRig, BluetoothPTTController, FakeBLECentral, TestClock) {
        let defaults = bluetoothScratchDefaults(cleanup: self)
        let station = FakeStation()
        station.snapshotToReturn = answeredSnapshot()
        let session = hermeticSession(station, defaults: defaults)
        session.poll()
        let store = UserDefaultsBluetoothPTTLocalStore(defaults)
        store.confirm(
            BLEConfirmation(
                platformID: BLETestFixtures.unitA,
                advertisedName: BLETestFixtures.advertisedName,
                confirmedAt: Date(timeIntervalSince1970: 1_790_000_000)),
            deviceID: BLETestFixtures.deviceID)
        let factory = CountingCentralFactory()
        let clock = TestClock()
        let controller = BluetoothPTTController(
            centralFactory: { factory.make() }, store: store, ticker: ManualTicker(),
            clockMS: { clock.ms })
        controller.attach(session: session, spec: BLETestFixtures.spec)
        let central = factory.made[factory.made.count - 1]
        central.known = [
            BLEPeripheralRef(
                identifier: BLETestFixtures.unitA, name: BLETestFixtures.advertisedName)
        ]
        central.setAdapter(.on)
        central.linkUp(BLETestFixtures.unitA, epoch: 1)
        let rig = FeedRig(self, bluetooth: controller, session: session)
        return (rig, controller, central, clock)
    }

    func testIdleLinkDropIsSpokenOnce() async {
        let (rig, controller, central, _) = linkedBluetooth()
        await settle()
        XCTAssertEqual(controller.status, .ready)

        central.drop(BLETestFixtures.unitA, epoch: 1)
        await settle()
        XCTAssertEqual(
            rig.posted, [Announcement(text: "Bluetooth PTT button disconnected", priority: .medium)]
        )
    }

    func testKeyedLinkDropIsSpokenOnceAsAForcedRelease() async {
        let (rig, controller, central, clock) = linkedBluetooth()
        clock.ms += 1_000
        central.notify(BLETestFixtures.unitA, epoch: 1, [0x01])  // press
        await settle()
        rig.posted.removeAll()  // whatever keying said is not this test's concern

        central.drop(BLETestFixtures.unitA, epoch: 1)
        await settle()
        XCTAssertEqual(controller.lastForcedStop?.reason, .linkLost)
        XCTAssertEqual(
            rig.posted.filter { $0.text.contains("B02PTT") || $0.text.contains("Bluetooth") },
            [
                Announcement(
                    text:
                        "Transmit stopped: B02PTT disconnected. Release the button, then press again.",
                    priority: .high)
            ])
    }

    /// Turning Bluetooth off while the link is up and idle has never been
    /// spoken: nothing was on air, and the Bluetooth chip says so.
    func testIdleAdapterOffAloneSaysNothing() async {
        let (rig, controller, central, _) = linkedBluetooth()
        await settle()

        central.setAdapter(.off)
        await settle()
        XCTAssertEqual(controller.status, .bluetoothOff)
        XCTAssertEqual(rig.posted, [])
    }

    /// The link drops, and Bluetooth goes off, before the main run loop
    /// turns. The drop was real and must still be spoken, once, even though
    /// the status the feed reads has already moved past `.reconnecting`.
    func testDropThenAdapterOffInOneTurnIsSpokenOnce() async {
        let (rig, controller, central, _) = linkedBluetooth()
        await settle()

        central.drop(BLETestFixtures.unitA, epoch: 1)
        central.setAdapter(.off)
        await settle()
        XCTAssertEqual(controller.status, .bluetoothOff)
        XCTAssertEqual(
            rig.posted, [Announcement(text: "Bluetooth PTT button disconnected", priority: .medium)]
        )
    }
}
