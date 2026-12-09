// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
// BLERemoteKeysMachineTests.swift — the remote-keys machine through the Swift
// wrapper. Pure: time is passed in.

import XCTest

@testable import AstarStation

final class BLERemoteKeysMachineTests: XCTestCase {
    func testRowWithoutKeysGivesNoMachine() throws {
        let b02 = try XCTUnwrap(BLEButtonDevices.device(id: "inrico-b02ptt"))
        XCTAssertNil(BLERemoteKeysMachine(device: b02))
    }

    func testTapAndHoldThroughTheWrapper() throws {
        let m6 = try XCTUnwrap(BLEButtonDevices.device(id: "pryme-ptt-m600"))
        let m = try XCTUnwrap(BLERemoteKeysMachine(device: m6))
        // Volume up repeats while held.
        XCTAssertEqual(m.report(0x40, nowMS: 0), .volumeUp)
        XCTAssertNil(m.tick(nowMS: 399))
        XCTAssertEqual(m.tick(nowMS: 400), .volumeUp)
        XCTAssertNil(m.report(0x00, nowMS: 450))
        // Repeater: tap is next, hold is previous once.
        XCTAssertNil(m.report(0x01, nowMS: 1000))
        XCTAssertEqual(m.report(0x00, nowMS: 1200), .repeaterNext)
        XCTAssertNil(m.report(0x01, nowMS: 2000))
        XCTAssertEqual(m.tick(nowMS: 2600), .repeaterPrevious)
        XCTAssertNil(m.report(0x00, nowMS: 2700))
        m.reset()
        XCTAssertNil(m.tick(nowMS: 5000))
    }
}
