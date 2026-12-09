// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarCore

final class LevelHistoryTests: XCTestCase {
    func testStartsEmpty() {
        let history = LevelHistory(capacity: 8)
        XCTAssertEqual(history.tx, [])
        XCTAssertEqual(history.rx, [])
    }

    func testAppendKeepsOrderOldestFirst() {
        var history = LevelHistory(capacity: 4)
        history.append(tx: 1, rx: -1)
        history.append(tx: 2, rx: -2)
        history.append(tx: 3, rx: -3)
        XCTAssertEqual(history.tx, [1, 2, 3])
        XCTAssertEqual(history.rx, [-1, -2, -3])
    }

    func testDropsOldestAtCapacity() {
        var history = LevelHistory(capacity: 3)
        for value: Float in [1, 2, 3, 4] {
            history.append(tx: value, rx: -value)
        }
        XCTAssertEqual(history.tx, [2, 3, 4])
        XCTAssertEqual(history.rx, [-2, -3, -4])
    }

    func testTxAndRxStayTheSameLength() {
        var history = LevelHistory(capacity: 5)
        for i in 0..<12 {
            history.append(tx: Float(i), rx: Float(-i))
            XCTAssertEqual(history.tx.count, history.rx.count)
            XCTAssertEqual(history.tx.count, min(i + 1, 5))
        }
    }

    func testCapacityOneKeepsOnlyNewest() {
        var history = LevelHistory(capacity: 1)
        history.append(tx: -10, rx: -20)
        history.append(tx: -11, rx: -21)
        XCTAssertEqual(history.tx, [-11])
        XCTAssertEqual(history.rx, [-21])
    }

    /// A capacity below one still keeps the newest sample.
    func testCapacityIsAtLeastOne() {
        var history = LevelHistory(capacity: 0)
        history.append(tx: -1, rx: -2)
        XCTAssertEqual(history.capacity, 1)
        XCTAssertEqual(history.tx, [-1])
        XCTAssertEqual(history.rx, [-2])
    }
}
