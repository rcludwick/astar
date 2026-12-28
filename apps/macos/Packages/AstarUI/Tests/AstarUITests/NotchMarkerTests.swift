// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI
import XCTest

@testable import AstarUI

/// Which notches get a number in the mic analyzer's graph. On the iPhone too,
/// where the same text is a little wider.
@MainActor
final class NotchMarkerTests: XCTestCase {
    /// The graph's width in the narrowest Mac window, on an iPhone and in the
    /// Mac's usual window.
    private let widths: [CGFloat] = [278, 361, 448]

    private func markers(
        _ peaks: [Double], width: CGFloat, labelWidth: ((Double) -> CGFloat)? = nil
    ) -> [NotchMarker] {
        let layout = MicRidgeLayout(size: CGSize(width: width, height: 400))
        return NotchMarker.markers(peaks, width: width, labelWidth: labelWidth) {
            layout.fraction(hz: $0, topHz: 3900)
        }
    }

    private func labelled(_ markers: [NotchMarker]) -> [Double] {
        markers.filter { $0.label != nil }.map(\.hz)
    }

    /// How wide a number is as it is drawn.
    private func drawnWidth(_ hz: Double) throws -> CGFloat {
        let renderer = ImageRenderer(content: MicSpectrumRidges.notchLabel(hz))
        renderer.scale = 8
        return CGFloat(try XCTUnwrap(renderer.cgImage).width) / 8
    }

    func testTheRoomForANumberFitsTheNumber() throws {
        for hz in [100.0, 610, 888, 999, 1000, 2400, 3000, 3888] {
            let drawn = try drawnWidth(hz)
            let room = MicSpectrumRidges.notchLabelWidth(hz)
            XCTAssertLessThanOrEqual(drawn, room, "\(hz)")
            XCTAssertGreaterThan(drawn, room - 6, "\(hz)")
        }
    }

    func testNoTwoNumbersOverlapIn3D() throws {
        let sets = [
            ShotCatalog.combTones, ShotCatalog.micTones, [120, 180, 240, 300, 360, 420],
            [100, 105, 900, 1000, 3700, 3800], [3300, 3400, 3500, 3600, 3700, 3800],
        ]
        for width in widths {
            for peaks in sets {
                let markers = markers(
                    peaks, width: width, labelWidth: MicSpectrumRidges.notchLabelWidth)
                XCTAssertEqual(markers.count, peaks.count, "each has its plane")
                var end = -CGFloat.infinity
                for marker in markers {
                    guard let anchor = marker.label else { continue }
                    let drawn = try drawnWidth(marker.hz)
                    let start = marker.x - drawn * anchor.x
                    XCTAssertGreaterThan(start, end + 1, "\(marker.hz) of \(peaks) at \(width)")
                    end = start + drawn
                }
                XCTAssertGreaterThan(end, 0, "some number is drawn")
            }
        }
    }

    /// The 2D graph passes no width, and keeps the rule it has always had.
    func testThe2DGraphKeepsItsRule() {
        XCTAssertEqual(
            widths.map { labelled(markers(ShotCatalog.combTones, width: $0)) },
            [
                [600, 1200, 1800, 2400, 3600], [600, 1200, 1800, 2400, 3000],
                [600, 1200, 1800, 2400, 3000, 3600],
            ])
        XCTAssertEqual(
            widths.map { labelled(markers([120, 180, 240, 300, 360, 420], width: $0)) },
            [[120, 180, 240, 360], [120, 180, 240, 360], [120, 180, 240, 300, 360]])
    }
}
