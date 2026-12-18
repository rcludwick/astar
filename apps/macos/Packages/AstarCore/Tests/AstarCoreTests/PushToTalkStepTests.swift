// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import XCTest

@testable import AstarCore

@MainActor
final class PushToTalkStepTests: XCTestCase {
    private func setup(
        id: String = "u1", profile: String = HardwareProfileRegistry.headsetID,
        button: String? = nil
    ) -> Setup {
        Setup(
            id: id, name: "Mine", hardwareProfileID: profile,
            bluetoothPTT: button.map { BluetoothPTTSpec(deviceID: $0) })
    }

    func testUCI150NeedsNoChoice() {
        XCTAssertEqual(
            PushToTalkStep.mode(sound: .uci150(input: "i", output: "o"), target: nil),
            .uci150Indicator)
    }

    func testOwnSerialLineShownNotChanged() {
        let t = setup(profile: HardwareProfileRegistry.customID)
        XCTAssertEqual(
            PushToTalkStep.mode(sound: .keep(configID: t.id), target: t),
            .ownSerialLine("Custom serial"))
    }

    func testSystemDefaultDisablesBluetoothChoice() {
        XCTAssertEqual(
            PushToTalkStep.mode(sound: .builtIn, target: nil), .choose(bluetoothAllowed: false))
        XCTAssertEqual(
            PushToTalkStep.mode(sound: .builtIn, target: SystemDefaultSetup.setup),
            .choose(bluetoothAllowed: false))
        XCTAssertEqual(
            PushToTalkStep.mode(sound: .builtIn, target: setup()), .choose(bluetoothAllowed: true))
    }

    func testWarnsBeforeChangingUserConfig() {
        let t = setup(button: "pryme-ptt-m600")
        XCTAssertEqual(PushToTalkStep.initialButton(target: t), "pryme-ptt-m600")
        XCTAssertTrue(PushToTalkStep.changesUserConfig(target: t, madeIDs: [], newButton: nil))
        XCTAssertFalse(
            PushToTalkStep.changesUserConfig(
                target: t, madeIDs: [], newButton: "pryme-ptt-m600"))
    }

    func testNoWarningForWizardConfig() {
        let t = setup(id: "w1")
        XCTAssertFalse(
            PushToTalkStep.changesUserConfig(target: t, madeIDs: ["w1"], newButton: "x"))
        XCTAssertFalse(PushToTalkStep.changesUserConfig(target: nil, madeIDs: [], newButton: "x"))
        XCTAssertFalse(
            PushToTalkStep.changesUserConfig(
                target: SystemDefaultSetup.setup, madeIDs: [], newButton: "x"))
    }

    func testOnlyM600NeedsInputMonitoring() {
        for d in BLEButtonDevices.all {
            XCTAssertEqual(
                PushToTalkStep.needsInputMonitoringExplanation(deviceID: d.id),
                d.id == "pryme-ptt-m600", d.id)
        }
        XCTAssertFalse(PushToTalkStep.needsInputMonitoringExplanation(deviceID: "unknown"))
    }

    func testAttachWithoutRequestDoesNotAsk() {
        let rig = RemoteKeysRig(self)
        rig.accessAnswer = .unknown
        rig.controller.attach(device: RemoteKeysFixtures.m600, requestAccessNow: false)
        XCTAssertEqual(rig.accessRequests, 0)
        XCTAssertEqual(rig.reader.started.count, 1)
        rig.controller.askForAccess()
        XCTAssertEqual(rig.accessRequests, 1)
    }
}
