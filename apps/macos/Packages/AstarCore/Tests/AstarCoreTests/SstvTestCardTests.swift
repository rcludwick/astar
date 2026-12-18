// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarCore

final class SstvTestCardTests: XCTestCase {
    private func px(_ c: SstvSourceImage, _ x: Int, _ y: Int) -> [Int] {
        let i = (y * c.width + x) * 4
        return (0..<3).map { Int(c.rgba[c.rgba.startIndex + i + $0]) }
    }

    func testCardIsModeSizedAndOpaque() {
        let c = SstvTestCard.draw(width: 320, height: 240, modeName: "Robot 36", callsign: "AJ7XX")
        XCTAssertEqual(c.width, 320)
        XCTAssertEqual(c.height, 240)
        XCTAssertEqual(c.rgba.count, 320 * 240 * 4)
        XCTAssertTrue(stride(from: 3, to: c.rgba.count, by: 4).allSatisfy { c.rgba[$0] == 255 })
        XCTAssertEqual(c.name, "Test card")
    }

    func testColourBarsInOrder() {
        let c = SstvTestCard.draw(width: 320, height: 240, modeName: "Robot 36", callsign: "AJ7XX")
        let want = [
            [255, 255, 255], [255, 255, 0], [0, 255, 255], [0, 255, 0],
            [255, 0, 255], [255, 0, 0], [0, 0, 255], [0, 0, 0],
        ]
        for (i, w) in want.enumerated() {
            let got = px(c, 320 * (2 * i + 1) / 16, 24)
            for k in 0..<3 { XCTAssertEqual(Double(got[k]), Double(w[k]), accuracy: 2, "bar \(i)") }
        }
    }

    func testFinestLinesAreOnePixel() {
        let c = SstvTestCard.draw(width: 320, height: 240, modeName: "Robot 36", callsign: "AJ7XX")
        let y = 240 * 80 / 100 + 10
        for x in 0..<16 { XCTAssertEqual(px(c, x, y)[0], x % 2 == 0 ? 255 : 0, "x \(x)") }
    }

    func testLongCallsignFitsSmallestMode() {
        let c = SstvTestCard.draw(
            width: 320, height: 240, modeName: "Robot 36", callsign: "VE3ABC/MM")
        let edge = 320 * 5 / 100
        for y in (240 * 42 / 100)..<(240 * 80 / 100) {
            for x in Array(0..<edge) + Array((320 - edge)..<320) {
                XCTAssertEqual(px(c, x, y), [0, 0, 0], "\(x),\(y)")
            }
        }
    }

    func testNoCallsignStillDraws() {
        let c = SstvTestCard.draw(width: 320, height: 240, modeName: "Robot 36", callsign: "")
        var white = 0
        for y in (240 * 42 / 100)..<(240 * 80 / 100) {
            for x in 0..<320 where px(c, x, y)[0] > 200 { white += 1 }
        }
        XCTAssertGreaterThan(white, 50)
    }

    func testBlankCallsignDrawsLikeNoCallsign() {
        let empty = SstvTestCard.draw(width: 320, height: 240, modeName: "Robot 36", callsign: "")
        let blank = SstvTestCard.draw(
            width: 320, height: 240, modeName: "Robot 36", callsign: "  \t ")
        XCTAssertEqual(empty.rgba, blank.rgba)
    }

    func testLargestModeSize() {
        let c = SstvTestCard.draw(width: 640, height: 496, modeName: "PD180", callsign: "AJ7XX")
        XCTAssertEqual(c.rgba.count, 640 * 496 * 4)
    }
}
