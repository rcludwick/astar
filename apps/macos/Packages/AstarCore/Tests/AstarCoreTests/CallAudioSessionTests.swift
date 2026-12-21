// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarCore

/// Records every call, in order, into a log the fake station shares, so a test
/// can say what came before what.
private final class RecordingAudioSession: CallAudioSession {
    var hasMicPermission: Bool
    var beginResult = true
    var grantsWhenAsked = true
    /// Runs inside `begin()`, so a test can look at what had happened by then.
    var onBegin: (() -> Void)?
    private(set) var log: [String] = []
    var beginCount: Int { log.filter { $0 == "begin" }.count }
    var endCount: Int { log.filter { $0 == "end" }.count }
    var askCount: Int { log.filter { $0 == "ask" }.count }

    init(hasMicPermission: Bool = true) { self.hasMicPermission = hasMicPermission }

    func requestMicPermission(_ done: @escaping @MainActor (Bool) -> Void) {
        log.append("ask")
        let granted = grantsWhenAsked
        hasMicPermission = granted
        MainActor.assumeIsolated { done(granted) }
    }
    func begin() -> Bool {
        log.append("begin")
        onBegin?()
        return beginResult
    }
    func end() { log.append("end") }
}

final class CallAudioSessionTests: XCTestCase {
    private func make(_ audio: RecordingAudioSession, fake: FakeStation = FakeStation())
        -> (CallSession, FakeStation)
    {
        (CallSession(station: fake, hasCredentials: true, audioSession: audio), fake)
    }

    func testConnectBeginsAudioBeforeStation() throws {
        let audio = RecordingAudioSession()
        let fake = FakeStation()
        var stationUntouchedAtBegin = false
        audio.onBegin = { stationUntouchedAtBegin = fake.callLog.isEmpty }
        let (session, _) = make(audio, fake: fake)
        try session.connect(node: "55553", network: .allstar)
        XCTAssertEqual(audio.beginCount, 1)
        XCTAssertTrue(stationUntouchedAtBegin, "the station had not been asked anything yet")
        XCTAssertEqual(fake.connectedNode, "55553")
    }

    func testBeginFailureStopsConnect() {
        let audio = RecordingAudioSession()
        audio.beginResult = false
        let (session, fake) = make(audio)
        XCTAssertThrowsError(try session.connect(node: "55553", network: .allstar)) { error in
            XCTAssertEqual(error.localizedDescription, "Couldn't start the iPhone's audio.")
        }
        XCTAssertNil(fake.connectedNode)
        XCTAssertTrue(fake.callLog.isEmpty, "the station was not touched")
    }

    func testEndOnceOnHangUp() throws {
        let audio = RecordingAudioSession()
        let (session, _) = make(audio)
        try session.connect(node: "55553", network: .allstar)
        try session.disconnect()
        try session.disconnect()
        XCTAssertEqual(audio.endCount, 1)
    }

    func testEndOnceOnFailedDial() {
        let audio = RecordingAudioSession()
        let fake = FakeStation()
        fake.connectWTError = NSError(domain: "t", code: 1)
        let (session, _) = make(audio, fake: fake)
        XCTAssertThrowsError(try session.connect(node: "55553", network: .allstar))
        XCTAssertEqual(audio.endCount, 1)
    }

    func testEndOnceOnDroppedCall() throws {
        let audio = RecordingAudioSession()
        let (session, fake) = make(audio)
        try session.connect(node: "55553", network: .allstar)
        fake.snapshotToReturn.status = .answered
        session.poll()
        XCTAssertEqual(audio.endCount, 0, "an answered call keeps its audio")
        fake.snapshotToReturn.status = .hangup
        session.poll()
        session.poll()
        XCTAssertEqual(audio.endCount, 1)
        try session.disconnect()
        XCTAssertEqual(audio.endCount, 1, "the hang-up after a drop does not end it twice")
    }

    func testEndOnHangUpAfterIdleDial() throws {
        let audio = RecordingAudioSession()
        let (session, fake) = make(audio)
        try session.connect(node: "55553", network: .allstar)
        fake.snapshotToReturn.status = .idle
        session.poll()
        XCTAssertEqual(audio.endCount, 0, "an idle poll before the dial shows keeps the audio")
        fake.snapshotToReturn.status = .hangup
        session.poll()
        XCTAssertEqual(audio.endCount, 1, "a dial that never answered still gives the audio back")
        session.poll()
        XCTAssertEqual(audio.endCount, 1)
    }

    func testPermissionAskedOnlyWhenMissing() throws {
        let granted = RecordingAudioSession(hasMicPermission: true)
        try make(granted).0.connect(node: "55553", network: .allstar)
        XCTAssertEqual(granted.askCount, 0)

        let missing = RecordingAudioSession(hasMicPermission: false)
        try make(missing).0.connect(node: "55553", network: .allstar)
        XCTAssertEqual(missing.askCount, 1)
        XCTAssertEqual(missing.log, ["ask", "begin"], "asked first, then begun")
    }

    func testMacDefaultIsNoCallAudioSession() {
        let session = CallSession(station: FakeStation(), hasCredentials: true)
        XCTAssertTrue(session.audioSession is NoCallAudioSession)
        XCTAssertTrue(NoCallAudioSession().hasMicPermission)
        XCTAssertTrue(NoCallAudioSession().begin())
    }
}
