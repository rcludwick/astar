// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import XCTest

@testable import AstarCore

/// What a PTT button does while Settings or the setup wizard is open.
@MainActor
final class SetupPaneButtonRuleTests: XCTestCase {
    private func idleSession() -> (CallSession, FakeStation) {
        let fake = FakeStation()
        fake.snapshotToReturn = CallSnapshot(
            status: .idle, ptt: false, remotePTT: false, txDB: -60, rxDB: -60, rttMS: nil)
        let session = hermeticSession(fake, defaults: bluetoothScratchDefaults(cleanup: self))
        session.poll()
        return (session, fake)
    }

    func testIdlePressWhileSetupPaneOpenDialsNothing() {
        let (session, fake) = idleSession()
        var dials = 0
        session.onIdlePress = {
            dials += 1
            return true
        }
        session.setupPaneOpen = true

        XCTAssertEqual(session.bluetoothPTT(.press), .refused)
        XCTAssertEqual(dials, 0)
        XCTAssertTrue(fake.callLog.isEmpty)

        session.setupPaneOpen = false
        XCTAssertEqual(session.bluetoothPTT(.press), .dialed, "the pane closed: dials again")
        XCTAssertEqual(dials, 1)
    }

    func testVolumeKeysWorkWithPaneOpen() {
        let rig = RemoteKeysRig(self)
        rig.attach()
        rig.session.setupPaneOpen = true

        rig.reader.send(RemoteKeysFixtures.up)
        rig.reader.send(RemoteKeysFixtures.none)

        XCTAssertEqual(rig.session.outputGain, 1.25)
        XCTAssertEqual(rig.saved, [1.25])
    }

    func testRepeaterKeysIgnoredWithPaneOpen() {
        let rig = RemoteKeysRig(
            self,
            favorites: [
                NodeEntry(id: "a", label: "Repeater a", node: "2001@127.0.0.1", favorite: true)
            ])
        rig.attach()
        rig.session.setupPaneOpen = true

        rig.tapRepeater()

        XCTAssertEqual(rig.dialer.target, "")
        XCTAssertTrue(rig.speaker.spoken.isEmpty)
        XCTAssertTrue(rig.station.callLog.isEmpty)
    }

    func testRulePureFunctions() {
        XCTAssertTrue(SetupPaneButtonRule.idlePress(setupPaneOpen: false))
        XCTAssertFalse(SetupPaneButtonRule.idlePress(setupPaneOpen: true))
        for key in [BLERemoteAction.volumeUp, .volumeDown] {
            XCTAssertTrue(SetupPaneButtonRule.remoteKey(key, setupPaneOpen: true))
        }
        for key in [BLERemoteAction.repeaterNext, .repeaterPrevious] {
            XCTAssertFalse(SetupPaneButtonRule.remoteKey(key, setupPaneOpen: true))
            XCTAssertTrue(SetupPaneButtonRule.remoteKey(key, setupPaneOpen: false))
        }
    }

    func testPressBegunWhilePaneOpenDoesNothingOnRelease() {
        let (session, fake) = idleSession()
        var dials = 0
        session.onIdlePress = {
            dials += 1
            return true
        }
        session.setupPaneOpen = true
        XCTAssertEqual(session.bluetoothPTT(.press), .refused)

        // The pane closes while the button is still down; letting go dials
        // nothing and keys nothing.
        session.setupPaneOpen = false
        _ = session.bluetoothPTT(.release)

        XCTAssertEqual(dials, 0)
        XCTAssertTrue(fake.callLog.isEmpty)
        XCTAssertTrue(fake.leasePressCalls.isEmpty)
    }

    func testReleaseAlwaysStopsTransmit() {
        let fake = FakeStation()
        fake.snapshotToReturn = CallSnapshot(
            status: .answered, ptt: false, remotePTT: false, txDB: -60, rxDB: -60, rttMS: 20)
        let session = hermeticSession(fake, defaults: bluetoothScratchDefaults(cleanup: self))
        session.poll()
        XCTAssertEqual(session.bluetoothPTT(.press), .accepted)

        session.setupPaneOpen = true
        XCTAssertEqual(session.bluetoothPTT(.release), .accepted)

        XCTAssertEqual(bluetoothKeyLog(fake).last, BLETestFixtures.release)
    }

    func testPressDuringCallStillTalks() {
        let fake = FakeStation()
        fake.snapshotToReturn = CallSnapshot(
            status: .answered, ptt: false, remotePTT: false, txDB: -60, rxDB: -60, rttMS: 20)
        let session = hermeticSession(fake, defaults: bluetoothScratchDefaults(cleanup: self))
        session.poll()
        session.setupPaneOpen = true

        XCTAssertEqual(session.bluetoothPTT(.press), .accepted)
        XCTAssertEqual(fake.leasePressCalls.map { $0.source }, [.bluetooth])
    }

    // MARK: - The serial gate

    private func serialSession(_ status: IaxStatus) -> (CallSession, FakeStation) {
        let fake = FakeStation()
        fake.snapshotToReturn = CallSnapshot(
            status: status, ptt: false, remotePTT: false, txDB: -60, rxDB: -60, rttMS: 20)
        let session = hermeticSession(fake, defaults: bluetoothScratchDefaults(cleanup: self))
        session.poll()
        return (session, fake)
    }

    private func serialCalls(_ fake: FakeStation) -> [String] {
        fake.pttSourceCalls.filter { $0.source == .serial }.map { "\($0.on)" }
    }

    func testSerialKeyDownIdleWithPaneOpenKeysNothing() {
        let (session, fake) = serialSession(.idle)
        session.setupPaneOpen = true
        session.pttSourceTick = { _, _ in true }

        session.poll()

        XCTAssertEqual(serialCalls(fake), [])
    }

    func testSerialKeyDownAnsweredWithPaneOpenStillKeys() {
        let (session, fake) = serialSession(.answered)
        session.setupPaneOpen = true
        session.pttSourceTick = { _, _ in true }

        session.poll()

        XCTAssertEqual(serialCalls(fake), ["true"])
    }

    func testSerialReleaseWithPaneOpenIsAlwaysForwarded() {
        let (session, fake) = serialSession(.answered)
        var edges: [Bool?] = [true, false]
        session.pttSourceTick = { _, _ in edges.isEmpty ? nil : edges.removeFirst() }
        session.poll()  // keyed, pane closed
        session.setupPaneOpen = true

        session.poll()  // the release arrives with the pane open

        XCTAssertEqual(serialCalls(fake), ["true", "false"])
    }
}
