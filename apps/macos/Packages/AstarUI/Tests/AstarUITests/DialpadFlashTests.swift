// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarUI

final class DialpadFlashTests: XCTestCase {
    /// The fade is what keeps a key visible. Without one it has to be held.
    func testReduceMotionHoldsTheKeyInPlaceOfTheFade() {
        XCTAssertNil(DialpadFlash.hold(reduceMotion: false))
        XCTAssertEqual(DialpadFlash.hold(reduceMotion: true), 0.25)
    }

    func testAPressLightsItsKeyUntilItIsCleared() {
        var flash = DialpadFlash()
        XCTAssertNil(flash.key)
        let press = flash.light("5")
        XCTAssertEqual(flash.key, "5")
        flash.clear(press)
        XCTAssertNil(flash.key)
    }

    func testAnEarlierPressDoesNotClearAnotherKey() {
        var flash = DialpadFlash()
        let first = flash.light("5")
        let second = flash.light("6")
        flash.clear(first)
        XCTAssertEqual(flash.key, "6")
        flash.clear(second)
        XCTAssertNil(flash.key)
    }

    func testTheSameKeyAgainStartsItsHoldAgain() {
        var flash = DialpadFlash()
        let first = flash.light("5")
        let second = flash.light("5")
        flash.clear(first)
        XCTAssertEqual(flash.key, "5", "the first press's clear must not cut the second short")
        flash.clear(second)
        XCTAssertNil(flash.key)
    }
}
