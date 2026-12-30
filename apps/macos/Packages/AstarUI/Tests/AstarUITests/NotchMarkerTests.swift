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

    /// The 2D graph's.
    private func markers(_ peaks: [Double], width: CGFloat) -> [NotchMarker] {
        let layout = layout(CGSize(width: width, height: 228), .standard)
        return NotchMarker.markers(peaks, width: width) { layout.fraction(hz: $0, topHz: 3900) }
    }

    private func layout(_ size: CGSize, _ camera: RidgeCamera) -> MicRidgeLayout {
        MicRidgeLayout(size: size, projection: RidgeProjection(camera))
    }

    /// The 3D graph's, as the view draws them.
    private func markers(_ peaks: [Double], in layout: MicRidgeLayout) -> [NotchMarker] {
        layout.markers(peaks, topHz: 3900, letterWidth: 6.5)
    }

    private func labelled(_ markers: [NotchMarker]) -> [Double] {
        markers.filter { $0.label != nil }.map(\.hz)
    }

    /// How wide a number is as it is drawn.
    private func drawnWidth(_ hz: Double) throws -> CGFloat {
        let renderer = ImageRenderer(content: MicRidgeMarks.notchLabel(hz))
        renderer.scale = 8
        return CGFloat(try XCTUnwrap(renderer.cgImage).width) / 8
    }

    func testTheRoomForANumberFitsTheNumber() throws {
        for hz in [100.0, 610, 888, 999, 1000, 2400, 3000, 3888] {
            let drawn = try drawnWidth(hz)
            let room = MicRidgeMarks.notchLabelWidth(hz)
            XCTAssertLessThanOrEqual(drawn, room, "\(hz)")
            XCTAssertGreaterThan(drawn, room - 6, "\(hz)")
        }
    }

    func testNoTwoNumbersOverlapOrLeaveTheFrameIn3D() throws {
        let sets = [
            ShotCatalog.combTones, ShotCatalog.micTones, [120, 180, 240, 300, 360, 420],
            [100, 105, 900, 1000, 3700, 3800], [3300, 3400, 3500, 3600, 3700, 3800],
        ]
        var drawnWidths: [Double: CGFloat] = [:]
        for hz in Set(sets.flatMap { $0 }) { drawnWidths[hz] = try drawnWidth(hz) }
        for camera in [.standard] + RidgeMarkTests.cameras {
            for width in widths {
                for peaks in sets {
                    let what = "\(peaks) at \(width), \(camera)"
                    let markers = markers(
                        peaks, in: layout(CGSize(width: width, height: 228), camera))
                    XCTAssertEqual(markers.count, peaks.count, "each has its plane")
                    var end = -CGFloat.infinity
                    for marker in markers {
                        guard let anchor = marker.label else { continue }
                        let drawn = try XCTUnwrap(drawnWidths[marker.hz])
                        let start = marker.x - drawn * anchor.x
                        XCTAssertGreaterThan(start, end + 1, "\(marker.hz) of \(what)")
                        XCTAssertGreaterThanOrEqual(start, 0, "\(marker.hz) of \(what)")
                        end = start + drawn
                    }
                    if camera.turn == 0
                        || [ShotCatalog.combTones, ShotCatalog.micTones].contains(peaks)
                    {
                        XCTAssertGreaterThan(end, 0, "no number in \(what)")
                    }
                    XCTAssertLessThanOrEqual(end, width, what)
                }
            }
        }
    }

    /// A number is below its tone's place on the front edge. In a tall graph,
    /// like the pane's own, it is clear of the edge from one end of the number
    /// to the other.
    func testANumberFollowsTheFrontEdge() throws {
        let size = CGSize(width: 361, height: 436)
        for camera in [.standard] + RidgeMarkTests.cameras {
            let projection = RidgeProjection(camera)
            let layout = layout(size, camera)
            let (left, right) = (layout.frontFloor(at: 0), layout.frontFloor(at: 1))
            for marker in markers(ShotCatalog.combTones, in: layout) {
                let foot = projection.point(along: marker.fraction, age: 0, level: 0)
                XCTAssertEqual(marker.x, 361 * foot.x, accuracy: 1e-6, "\(camera)")
                guard let anchor = marker.label else { continue }
                let top = layout.numberY(of: marker)
                XCTAssertGreaterThanOrEqual(top, 8 + 428 * foot.y + 2 - 1e-6, "\(camera)")
                let start = marker.x - (try drawnWidth(marker.hz)) * anchor.x
                for x in [start, start + (try drawnWidth(marker.hz))]
                where (left.x...right.x).contains(x) {
                    let edge = left.y + (right.y - left.y) * (x - left.x) / (right.x - left.x)
                    XCTAssertGreaterThanOrEqual(top, edge + 2 - 1e-6, "\(marker.hz), \(camera)")
                }
            }
        }
    }

    /// A number is left out where a frequency's label is in its place, or where
    /// more than a corner of it would be over the floor.
    func testNoNumberTouchesAFrequencyMarkOrLiesOnTheFloor() throws {
        for camera in [.standard] + RidgeMarkTests.cameras {
            for size in [(278.0, 228.0), (310, 228), (310, 300), (448, 228), (448, 436)].map({
                CGSize(width: $0.0, height: $0.1)
            }) {
                let layout = layout(size, camera)
                let labels = RidgeFrequencyMarks.marks(
                    layout.projection, topHz: 3900, size: size, letterWidth: 6.5,
                    hasRowAbove: true
                ).map(\.frame)
                for peaks in [ShotCatalog.combTones, ShotCatalog.micTones] {
                    for marker in markers(peaks, in: layout) {
                        guard let anchor = marker.label else { continue }
                        // The digits, without the empty room around them.
                        let width = MicRidgeMarks.notchLabelWidth(marker.hz)
                        let digits = CGRect(
                            x: marker.x - width * anchor.x, y: layout.numberY(of: marker) + 2.5,
                            width: width, height: 6.5)
                        let (left, right) = (layout.frontFloor(at: 0), layout.frontFloor(at: 1))
                        for x in [digits.minX, digits.maxX]
                        where (left.x...right.x).contains(x) {
                            let edge =
                                left.y + (right.y - left.y) * (x - left.x) / (right.x - left.x)
                            XCTAssertLessThan(
                                edge, digits.midY + 1, "\(marker.hz), \(size), \(camera)")
                        }
                        for label in labels {
                            XCTAssertFalse(
                                digits.intersects(label.insetBy(dx: 0, dy: 3)),
                                "\(marker.hz), \(size), \(camera)")
                        }
                    }
                }
            }
        }
    }

    /// The numbers a graph shows, each list as seen in a picture of it. One
    /// that can't be read is left out and takes no room from the next.
    func testWhichNumbersATurnedGraphShows() {
        let (comb, three) = (ShotCatalog.combTones, ShotCatalog.micTones)
        let cases: [([Double], CGFloat, Double, Double, [Double])] = [
            (comb, 448, 20, -45, [600, 1200, 3600]),
            (comb, 448, 20, 45, [600, 1200, 3600]),
            (comb, 448, 60, -45, [600, 1200, 3600]),
            (comb, 448, 60, 45, [600, 1200, 3600]),
            (comb, 310, 20, -45, [600, 1200, 3000]),
            (comb, 310, 20, 45, [600, 3000]),
            (comb, 278, 20, -45, [600, 1200, 3000]),
            (comb, 278, 20, 45, [600, 3000]),
            (comb, 278, 90, -45, [600, 1200, 3000]),
            (comb, 278, 90, 45, [600, 1200, 3000]),
            (three, 448, 20, 45, [610, 3100]),
            (three, 278, 20, -45, [610, 3100]),
            (three, 278, 20, 45, [610, 3100]),
        ]
        for (peaks, width, elevation, turn, numbers) in cases {
            let camera = RidgeCamera(elevation: elevation, turn: turn)
            let markers = markers(peaks, in: layout(CGSize(width: width, height: 228), camera))
            XCTAssertEqual(markers.map(\.hz), peaks, "each has its plane")
            XCTAssertEqual(
                labelled(markers), numbers,
                "\(peaks.count) tones, \(Int(width)) wide, \(elevation)/\(turn)")
        }
    }

    /// Not turned, the numbers are in a row of their own at every height, so
    /// the graph shows those it shows at the standard angle.
    func testAGraphThatIsNotTurnedShowsTheNumbersItAlwaysDid() {
        let numbers: [CGFloat: [Double]] = [
            278: [600, 1200, 1800, 3000], 310: [600, 1200, 1800, 3000],
            448: [600, 1200, 1800, 2400, 3600],
        ]
        for (width, numbers) in numbers {
            for elevation in stride(from: 0.0, through: 90, by: 10) {
                let layout = layout(
                    CGSize(width: width, height: 228), RidgeCamera(elevation: elevation))
                XCTAssertEqual(
                    labelled(markers(ShotCatalog.combTones, in: layout)), numbers,
                    "\(width) wide, \(elevation)")
            }
        }
    }

    // MARK: - In motion

    /// The angles a drag goes through, a point at a time: from one side to the
    /// other at several heights, and from the bottom to the top at several
    /// turns.
    static let sweeps: [(name: String, cameras: [RidgeCamera])] =
        [0.0, 20, 45, 60, 90].map { up in
            (
                "turning, \(Int(up)) up",
                (-150...150).map { RidgeCamera(elevation: up, turn: 0.3 * Double($0)) }
            )
        }
        + [-45.0, -20, 0, 20, 45].map { round in
            (
                "raising, \(Int(round)) round",
                (0...225).map { RidgeCamera(elevation: 0.4 * Double($0), turn: round) }
            )
        }

    /// How often each label comes or goes along `cameras`.
    static func changes<Label: Hashable>(
        along cameras: [RidgeCamera], _ labels: (RidgeCamera) -> [Label]
    ) -> [Label: Int] {
        var changes: [Label: Int] = [:]
        var last: Set<Label>?
        for camera in cameras {
            let now = Set(labels(camera))
            for label in now.symmetricDifference(last ?? now) { changes[label, default: 0] += 1 }
            last = now
        }
        return changes
    }

    /// Numbers and frequencies do not come and go again and again during a
    /// drag. Going out from the middle, a number may leave, and come back once
    /// where another one that was in its way can no longer be read.
    func testLabelsDoNotFlicker() {
        for width in [448.0, 310] {
            for (name, cameras) in Self.sweeps {
                let size = CGSize(width: width, height: 228)
                for tones in [ShotCatalog.combTones, ShotCatalog.micTones] {
                    let numbers = Self.changes(along: cameras) {
                        labelled(markers(tones, in: layout(size, $0)))
                    }
                    for (hz, times) in numbers {
                        XCTAssertLessThanOrEqual(times, 3, "\(hz), \(width) wide, \(name)")
                    }
                }
                for topHz in [3900.0, 7900] {
                    let marks = Self.changes(along: cameras) {
                        RidgeFrequencyMarks.marks(
                            RidgeProjection($0), topHz: topHz, size: size, letterWidth: 6.5
                        ).map(\.label)
                    }
                    for (label, times) in marks {
                        XCTAssertLessThanOrEqual(times, 1, "\(label), \(width) wide, \(name)")
                    }
                }
            }
        }
    }

    /// As the graph turns, a number goes along with its line and never jumps.
    /// While the line slides to its middle it may go twice as far as the line.
    func testANumberNeverJumps() {
        for width in widths {
            let size = CGSize(width: width, height: 228)
            for (name, cameras) in Self.sweeps {
                var last: [Double: (start: CGFloat, x: CGFloat)] = [:]
                for camera in cameras {
                    // Alone, each always has room, so none is missed.
                    for hz in [100.0, 105, 112, 600, 3000, 3600, 3700, 3900] {
                        let marker = NotchMarker.markers(
                            [hz], width: width, labelWidth: MicRidgeMarks.notchLabelWidth,
                            x: { self.layout(size, camera).frontFloor(at: $0).x },
                            place: { self.layout(.zero, camera).fraction(hz: $0, topHz: 3900) }
                        )[0]
                        let room = MicRidgeMarks.notchLabelWidth(hz)
                        let start = marker.x - room * (marker.label?.x ?? .nan)
                        XCTAssertGreaterThanOrEqual(start, -1e-9)
                        XCTAssertLessThanOrEqual(start + room, width + 1e-9)
                        if let last = last[hz] {
                            XCTAssertLessThanOrEqual(
                                abs(start - last.start), 2 * abs(marker.x - last.x) + 1e-6,
                                "\(hz), \(width) wide, \(name), \(camera)")
                        }
                        last[hz] = (start, marker.x)
                    }
                }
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
