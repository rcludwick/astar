// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import XCTest

@testable import AstarCore

final class RadioIDStatusTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testCountsLine() {
        XCTAssertEqual(RadioIDStatus.countsLine(.empty), "Nothing downloaded")
        XCTAssertEqual(
            RadioIDStatus.countsLine(RadioIDStats(dmr: 312_456, nxdn: 7_890, syncedAt: nil)),
            "\(312_456.formatted()) DMR and \(7_890.formatted()) NXDN operators")
    }

    func testSyncedLine() {
        XCTAssertEqual(RadioIDStatus.syncedLine(.empty, now: now), "Never synced")
        let s = RadioIDStats(dmr: 1, nxdn: 1, syncedAt: now.addingTimeInterval(-3 * 86_400))
        let line = RadioIDStatus.syncedLine(s, now: now)
        XCTAssertTrue(line.hasPrefix("Last synced "), line)
    }

    func testNextManualSync() {
        XCTAssertNil(RadioIDStatus.nextManualSync(.empty, now: now))
        let recent = RadioIDStats(dmr: 1, nxdn: 1, syncedAt: now.addingTimeInterval(-3_600))
        XCTAssertEqual(
            RadioIDStatus.nextManualSync(recent, now: now), now.addingTimeInterval(-3_600 + 86_400))
    }

    func testNextManualSyncCapsAtOneDayWhenClockWentBackwards() {
        let s = RadioIDStats(dmr: 1, nxdn: 1, syncedAt: now.addingTimeInterval(10 * 86_400))
        XCTAssertEqual(RadioIDStatus.nextManualSync(s, now: now), now.addingTimeInterval(86_400))
    }

    func testNextManualSyncIsNilOnceFloorPassed() {
        let s = RadioIDStats(dmr: 1, nxdn: 1, syncedAt: now.addingTimeInterval(-2 * 86_400))
        XCTAssertNil(RadioIDStatus.nextManualSync(s, now: now))
    }

    func testWaitLine() {
        XCTAssertNil(RadioIDStatus.waitLine(until: nil, now: now))
        XCTAssertNil(RadioIDStatus.waitLine(until: now, now: now))
        XCTAssertEqual(
            RadioIDStatus.waitLine(until: now.addingTimeInterval(5 * 3_600 + 10), now: now),
            "Sync Now available in 5 hours")
    }

    func testOutcomeLines() {
        XCTAssertEqual(
            RadioIDStatus.outcomeLine(.updated(rows: 320_346, skipped: 0, failures: nil)),
            "Updated: \(320_346.formatted()) operators")
        XCTAssertEqual(RadioIDStatus.outcomeLine(.unchanged), "Already up to date")
        XCTAssertEqual(
            RadioIDStatus.outcomeLine(.floorNotElapsed(retryAfter: 10)), "Synced less than a day ago")
        XCTAssertEqual(RadioIDStatus.outcomeLine(.notDue(in: 10)), "Not due yet")
        XCTAssertEqual(RadioIDStatus.outcomeLine(.disabled), "Sync is off")
    }
}
