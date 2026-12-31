// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarUI

/// Where the spectrum marks its frequencies, for calls at 8 and 16 kHz.
final class SpectrumAxisTests: XCTestCase {
    private func labels(_ topHz: Double) -> [String] {
        SpectrumAxis.ticks(topHz: topHz).map(\.label)
    }

    private func bin(_ hz: Double, _ topHz: Double) -> Double? {
        SpectrumAxis.binFraction(hz, binCount: 256, topHz: topHz).map { ($0 * 255).rounded() }
    }

    func testTheLastMarkIsTheRealTop() {
        XCTAssertEqual(labels(3900), ["100", "500", "1k", "2k", "3.9k"])
        XCTAssertEqual(labels(7900), ["100", "500", "1k", "2k", "4k", "7.9k"])
        XCTAssertEqual(labels(8000).last, "8k")
    }

    /// The bins the engine's analyzer peaks in for a tone at each frequency:
    /// `known_tones_peak_where_the_band_puts_them` in spectrum.rs holds the
    /// same numbers. Change both.
    func testMarksSitWhereTheEnginePutsTheTone() {
        XCTAssertEqual([500, 1000, 2000].map { bin($0, 3900) }, [112, 160, 209])
        XCTAssertEqual([500, 1000, 2000, 5000].map { bin($0, 7900) }, [94, 134, 175, 229])
    }

    func testMarksSpanTheWidthWithRoomBetween() {
        for top in [3900.0, 7900] {
            let at = SpectrumAxis.ticks(topHz: top).compactMap {
                SpectrumAxis.binFraction($0.hz, binCount: 256, topHz: top)
            }
            XCTAssertEqual(at.first, 0)
            XCTAssertEqual(at.last, 1)
            for (left, right) in zip(at, at.dropFirst()) {
                XCTAssertGreaterThan(right - left, 0.14, "crowded at \(top) Hz")
            }
        }
    }

    /// On the iPhone the marks grow with the text. The top always stays, and a
    /// mark that would touch the one after it goes.
    func testLargeMarksThatWouldTouchAreLeftOut() {
        func labels(_ topHz: Double, width: Double, scale: Double) -> [String] {
            SpectrumAxis.ticks(topHz: topHz, width: width, binCount: 256, textScale: scale)
                .map(\.label)
        }
        // The usual size, on a small and on an ordinary iPhone: all of them.
        XCTAssertEqual(labels(7900, width: 288, scale: 1), self.labels(7900))
        XCTAssertEqual(labels(3900, width: 288, scale: 1), self.labels(3900))
        XCTAssertEqual(labels(7900, width: 345, scale: 1), self.labels(7900))
        // The mic analyzer at the largest ordinary size: 2k still fits.
        XCTAssertEqual(labels(3900, width: 278, scale: 17.0 / 11), self.labels(3900))
        // AX3, whose smallest text is some 2.6 times the usual.
        XCTAssertEqual(labels(7900, width: 345, scale: 2.6), ["100", "500", "1k", "2k", "7.9k"])
        // AX5 on a small iPhone.
        XCTAssertEqual(labels(7900, width: 288, scale: 3.6), ["100", "1k", "7.9k"])
    }

    func testNoBandNoPosition() {
        XCTAssertNil(SpectrumAxis.binFraction(1000, binCount: 256, topHz: 0))
    }
}
