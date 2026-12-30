// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI
import XCTest

@testable import AstarUI

#if os(macOS)

    /// Where the 3D spectrum puts each ridge, and what it draws there.
    @MainActor
    final class SpectrumRidgesTests: XCTestCase {
        private let rect = CGRect(x: 0, y: 0, width: 400, height: 200)
        private let scale = RidgeScale(floor: -50, top: -20)

        private func assertFrame(
            depth: Double, left: Double, width: Double, baseline: Double, height: Double,
            line: UInt = #line
        ) {
            let frame = RidgeGeometry.frame(depth: depth)
            XCTAssertEqual(frame.left, left, accuracy: 1e-9, line: line)
            XCTAssertEqual(frame.width, width, accuracy: 1e-9, line: line)
            XCTAssertEqual(frame.baseline, baseline, accuracy: 1e-9, line: line)
            XCTAssertEqual(frame.height, height, accuracy: 1e-9, line: line)
        }

        func testFrontAndBackFrames() {
            assertFrame(depth: 0, left: 0, width: 1, baseline: 0.84, height: 0.5)
            assertFrame(depth: 1, left: 0.2, width: 0.6, baseline: 0.42, height: 0.3)
            assertFrame(depth: 0.5, left: 0.1, width: 0.8, baseline: 0.63, height: 0.4)
        }

        func testScaleRunsFromItsFloorToItsTop() {
            XCTAssertEqual(
                [-120, -50, -35, -20, 0].map(scale.fraction), [0, 0, 0.5, 1, 1])
            XCTAssertEqual(
                [-120, -100, -60, -20, 0].map(RidgeScale(floor: -100, top: -20).fraction),
                [0, 0, 0.5, 1, 1])
        }

        func testACallIsDrawnFromMinus50ToMinus20() {
            XCTAssertEqual(RidgeScale.call, scale)
        }

        func testDepthIsAge() {
            XCTAssertEqual(
                [-0.1, 0, 1.5, 3, 3.1].map { RidgeGeometry.depth(age: $0, seconds: 3) },
                [0, 0, 0.5, 1, 1])
            XCTAssertEqual(RidgeGeometry.depth(age: 1.5, seconds: 6), 0.25)
        }

        /// The floor runs from under the front row to under the back row, so
        /// every ridge stands on it. Nothing else decides where it is.
        func testTheFloorLiesUnderEveryRidge() {
            let corners = RidgeFloorShape(projection: .standard).corners
            XCTAssertEqual(corners.count, 4)
            let (front, back) = (
                RidgeGeometry.frame(depth: 0), RidgeGeometry.frame(depth: 1)
            )
            let expected = [
                (front.left, front.baseline), (back.left, back.baseline),
                (back.left + back.width, back.baseline),
                (front.left + front.width, front.baseline),
            ]
            for (corner, (x, y)) in zip(corners, expected) {
                XCTAssertEqual(corner.x, x, accuracy: 1e-9)
                XCTAssertEqual(corner.y, y, accuracy: 1e-9)
            }

            let floor = RidgeFloorShape(projection: .standard).path(in: rect)
            for age in 0..<30 {
                let ridge = RidgeGeometry.frame(depth: Double(age) / 29)
                for (x, isOn) in [(0.01, true), (0.99, true), (-0.01, false), (1.01, false)] {
                    let point = CGPoint(
                        x: 400 * (ridge.left + ridge.width * x),
                        // Just inside the floor's front and back edges.
                        y: min(167.99, max(84.01, 200 * ridge.baseline)))
                    XCTAssertEqual(floor.contains(point), isOn, "age \(age), \(x)")
                }
            }
        }

        /// A ridge is drawn with the same levels from the front to the back.
        func testARidgesLevelsAreTheSameAtEveryAge() throws {
            let cache = RidgeBinsCache()
            let sound = (0..<256).map { -Float(($0 * 7) % 119) }
            var history = SpectrumHistory()
            history.append([sound], isTransmit: false, elapsed: 0)
            let first = cache.bins(
                of: try XCTUnwrap(
                    RidgeGeometry.lines(of: history, reduceMotion: false).first))
            XCTAssertEqual(first.count, 96)
            for age in 1..<30 {
                history.append([], isTransmit: false, elapsed: 0.1)
                let line = try XCTUnwrap(
                    RidgeGeometry.lines(of: history, reduceMotion: false).first)
                XCTAssertEqual(line.id, 0)
                XCTAssertEqual(line.depth, Double(age) / 30, accuracy: 1e-9)
                XCTAssertEqual(cache.bins(of: line), first, "age \(age)")
                XCTAssertEqual(RidgeBinsCache().bins(of: line), first, "age \(age), afresh")
            }
        }

        func testEveryRidgeIsALineAndTheLiveOneIsLast() {
            var history = soundHistory()
            history.append([[-10, -20]], isTransmit: true, elapsed: 0.1)
            let lines = RidgeGeometry.lines(of: history, reduceMotion: false)
            XCTAssertEqual(lines.count, history.ridges.count + 1)
            XCTAssertEqual(lines.dropLast().map(\.bins), history.ridges.map(\.bins))
            XCTAssertEqual(lines.last?.bins, [-10, -20])
            XCTAssertEqual(lines.last?.isTransmit, true)
            XCTAssertEqual(lines.last?.depth, 0)
            XCTAssertEqual(Set(lines.map(\.id)).count, lines.count, "no two share a number")
        }

        /// The newest finished line starts where the live line stands, with
        /// the same sound, and from then on goes back by its age.
        func testALineLeavesFromWhereTheLiveLineIs() throws {
            var history = SpectrumHistory()
            history.append([[-30, -35]], isTransmit: false, elapsed: 0)
            let front = RidgeGeometry.lines(of: history, reduceMotion: false)
            XCTAssertEqual(front.map(\.depth), [0, 0])
            XCTAssertEqual(front.first?.bins, front.last?.bins)
            history.append([[-40, -45]], isTransmit: false, elapsed: 0.03)
            let line = try XCTUnwrap(RidgeGeometry.lines(of: history, reduceMotion: false).first)
            XCTAssertEqual(line.depth, 0.01, accuracy: 1e-9)
        }

        /// Polls with none, one or several frames, keyed and not: no line ever
        /// moves toward the front.
        func testNoLineEverMovesForward() {
            var history = SpectrumHistory()
            var depths: [Int: Double] = [:]
            for poll in 0..<200 {
                let frames = [2, 0, 3, 1, 4, 0, 0, 5, 2, 2][poll % 10]
                history.append(
                    Array(repeating: [-30, -30], count: frames),
                    isTransmit: poll / 25 % 2 == 1, elapsed: poll % 7 == 0 ? 0.02 : 1.0 / 30)
                for line in RidgeGeometry.lines(of: history, reduceMotion: false)
                where line.id != RidgeLine.liveID {
                    XCTAssertGreaterThanOrEqual(line.depth, depths[line.id] ?? 0)
                    depths[line.id] = line.depth
                }
            }
        }

        // MARK: - Reduce Motion

        /// The finished lines stand still for a tenth of a second and then all
        /// step back at once, by the same amount. In between none comes or
        /// goes, at the front or at the back. The live line always has the
        /// newest sound.
        func testWithReduceMotionLinesStepAndTheLiveLineStillFollows() {
            for (seconds, step) in [(3.0, 0.1), (6.0, 0.2)] {
                var history = SpectrumHistory(seconds: seconds)
                var last: [Int: Double] = [:]
                var steps = 0
                let polls = Int(seconds * 60 + 0.5) + 60
                for poll in 1...polls {
                    let level = -30 - Float(poll % 20)
                    history.append(
                        poll % 16 == 0 ? [] : [[level, level]], isTransmit: false,
                        elapsed: 1.0 / 60)
                    let lines = RidgeGeometry.lines(of: history, reduceMotion: true)
                    XCTAssertEqual(lines.last?.bins, history.live?.bins)
                    let depths = Dictionary(
                        uniqueKeysWithValues: lines.dropLast().map { ($0.id, $0.depth) })
                    if depths != last {
                        steps += 1
                        for (id, depth) in depths {
                            guard let before = last[id] else { continue }
                            XCTAssertEqual(depth - before, step / seconds, accuracy: 1e-6)
                        }
                        last = depths
                    }
                }
                XCTAssertEqual(
                    Double(steps), Double(polls) / 60 / step, accuracy: 1, "\(seconds) s")
            }
        }

        func testWithoutReduceMotionEveryLineIsShownAsItIs() {
            let history = soundHistory()
            let moment = RidgeMoment(history, reduceMotion: false)
            XCTAssertEqual(moment.now, history.now)
            XCTAssertEqual(moment.shown, 0..<history.ridges.count)
        }

        // MARK: - As many lines as shapes can draw

        /// At every rate the engine has, and both lengths.
        func testTheShapesDrawAboutThirtyLines() {
            for (rate, seconds) in [(62.5, 3.0), (62.5, 6), (31.25, 3), (31.25, 6)] {
                let history = ShotCatalog.spectrumHistory(framesPerSecond: rate, seconds: seconds)
                XCTAssertEqual(
                    Double(history.ridges.count), rate * seconds, accuracy: 2, "all are kept")
                let lines = RidgeGeometry.lines(of: history, reduceMotion: false)
                XCTAssertTrue((29...33).contains(lines.count - 1), "\(rate), \(seconds) s")
            }
        }

        /// A line the shapes draw at the front stays drawn until it leaves at
        /// the back, and one they leave out never turns up on the way. Going
        /// by place instead would change which ones they are at every poll.
        func testAChosenLineStaysChosenUntilItLeaves() {
            var history = SpectrumHistory()
            var chosen: [Int: Bool] = [:]
            for poll in 0..<240 {
                history.append(
                    Array(repeating: [-30, -30], count: [2, 2, 3, 1][poll % 4]),
                    isTransmit: false, elapsed: 1.0 / 30)
                let drawn = Set(
                    RidgeGeometry.lines(of: history, reduceMotion: false).map(\.id))
                for ridge in history.ridges {
                    let isDrawn = drawn.contains(ridge.id)
                    XCTAssertEqual(chosen[ridge.id] ?? isDrawn, isDrawn, "line \(ridge.id)")
                    chosen[ridge.id] = isDrawn
                }
            }
            XCTAssertGreaterThan(chosen.values.filter { $0 }.count, 50)
        }

        // MARK: - The look

        /// The live line has the same look whatever stands behind it, and is
        /// never thinner or fainter than what does.
        func testTheLiveLineIsTheStrongest() {
            for count in [10.0, 30, 94, 188, 375] {
                let style = RidgeStyle(lines: count)
                for depth in [0, 0.5, 1] {
                    XCTAssertLessThanOrEqual(style.width(depth: depth), RidgeStyle.liveWidth)
                    XCTAssertLessThanOrEqual(style.strength(depth: depth), 1)
                }
                XCTAssertLessThan(style.strength(depth: 1), style.strength(depth: 0))
            }
            let live = RidgeGeometry.lines(of: soundHistory(), reduceMotion: false).last
            XCTAssertEqual(live?.width, 1.5)
            XCTAssertEqual(live?.strength, 1)
        }

        func testNothingIsDrawnBeforeTheFirstReading() {
            XCTAssertTrue(
                RidgeGeometry.lines(of: SpectrumHistory(), reduceMotion: false).isEmpty)
        }

        func testReducedKeepsThePeak() {
            for loud in [0, 100, 255] {
                var bins = [Float](repeating: -100, count: 256)
                bins[loud] = -10
                let reduced = RidgeGeometry.reduced(bins, to: 48)
                XCTAssertEqual(reduced.count, 48)
                XCTAssertEqual(reduced.max(), -10)
                XCTAssertEqual(reduced.filter { $0 == -10 }.count, 1)
                // And it stays where it was, to within a point.
                let was = Double(loud) / 255
                let now = Double(reduced.firstIndex(of: -10)!) / 47
                XCTAssertEqual(now, was, accuracy: 1.0 / 47)
            }
        }

        func testReducedLeavesShortBinsAlone() {
            XCTAssertEqual(RidgeGeometry.reduced([-1, -2, -3], to: 48), [-1, -2, -3])
            XCTAssertEqual(RidgeGeometry.reduced([], to: 48), [])
        }

        /// Thirty ridges with sound in them, no two alike.
        private func soundHistory() -> SpectrumHistory {
            ShotCatalog.history(seconds: 3, framesPerSecond: 10) { time in
                let i = Int((time * 10).rounded())
                return ((0..<256).map { -Float(($0 * 7 + i * 13) % 119) }, false)
            }
        }

        /// Kept bins answer for a ridge as long as it is drawn, and the live
        /// line's change at every reading.
        func testKeptBinsMatchFreshOnes() {
            let cache = RidgeBinsCache()
            var history = soundHistory()
            for i in 0..<40 {
                history.append(
                    [(0..<256).map { -Float(($0 * 11 + i * 17) % 119) }], isTransmit: false,
                    elapsed: 0.1)
                for line in RidgeGeometry.lines(of: history, reduceMotion: false) {
                    XCTAssertEqual(
                        cache.bins(of: line), RidgeGeometry.reduced(line.bins, to: 96))
                }
            }
        }

        /// Ridge numbers start again from 0 after a clear, so a kept ridge
        /// must not stand in for a new one with its number.
        func testANewCallDoesNotDrawTheLastOnesBins() {
            let cache = RidgeBinsCache()
            var history = SpectrumHistory()
            history.append(
                [[Float](repeating: -10, count: 256)], isTransmit: false, elapsed: 0.1)
            _ = cache.bins(of: RidgeGeometry.lines(of: history, reduceMotion: false)[0])
            history.clear()
            history.append(
                [[Float](repeating: -90, count: 256)], isTransmit: false, elapsed: 0.1)
            let line = RidgeGeometry.lines(of: history, reduceMotion: false)[0]
            XCTAssertEqual(line.id, 0)
            XCTAssertEqual(cache.bins(of: line), [Float](repeating: -90, count: 96))
        }

        func testKeptBinsLeaveWithTheirLines() {
            let cache = RidgeBinsCache()
            var history = soundHistory()
            for _ in 0..<200 {
                history.append([[-10, -20]], isTransmit: false, elapsed: 0.1)
                let lines = RidgeGeometry.lines(of: history, reduceMotion: false)
                cache.keepOnly(lines)
                for line in lines { _ = cache.bins(of: line) }
                XCTAssertLessThanOrEqual(cache.count, lines.count + 1)
            }
            cache.keepOnly([])
            XCTAssertEqual(cache.count, 0)
        }

        func testRidgeStaysInItsFrame() {
            let full = [Float](repeating: 0, count: 96)
            for depth in [0.0, 1.0] {
                for closed in [false, true] {
                    let box = SpectrumRidgeShape(
                        bins: full, depth: depth, scale: scale, closed: closed
                    )
                    .path(in: rect).boundingRect
                    XCTAssertTrue(rect.insetBy(dx: -1e-6, dy: -1e-6).contains(box))
                    let frame = RidgeGeometry.frame(depth: depth)
                    XCTAssertEqual(
                        box.minY, 200 * (frame.baseline - frame.height), accuracy: 1e-6)
                    XCTAssertEqual(box.minX, 400 * frame.left, accuracy: 1e-6)
                    XCTAssertEqual(box.width, 400 * frame.width, accuracy: 1e-6)
                }
            }
        }

        func testEmptyBinsDrawAFlatLine() {
            let box = SpectrumRidgeShape(bins: [], depth: 0, scale: scale, closed: false)
                .path(in: rect).boundingRect
            XCTAssertEqual(box.minX, 0, accuracy: 1e-6)
            XCTAssertEqual(box.width, 400, accuracy: 1e-6)
            XCTAssertEqual(box.minY, 168, accuracy: 1e-6)
            XCTAssertEqual(box.height, 0, accuracy: 1e-6)
        }

        private func box(of bins: [Float], on scale: RidgeScale) -> CGRect {
            SpectrumRidgeShape(bins: bins, depth: 0, scale: scale, closed: false)
                .path(in: rect).boundingRect
        }

        func testSoundPastTheTopIsCutOffThere() {
            let loudest = box(of: [-50, 0, -50], on: scale)
            XCTAssertEqual(loudest, box(of: [-50, -20, -50], on: scale))
            XCTAssertEqual(loudest.height, 100, accuracy: 1e-6)
        }

        func testSoundBelowTheFloorLiesFlat() {
            let quiet = box(of: [-120, -51, -90], on: scale)
            XCTAssertEqual(quiet.height, 0, accuracy: 1e-6)
            XCTAssertEqual(quiet.minY, 168, accuracy: 1e-6)
        }

        func testTheSameSoundStandsHigherOnALowerFloor() {
            let bins: [Float] = [-120, -50, -120]
            XCTAssertEqual(box(of: bins, on: scale).height, 0, accuracy: 1e-6)
            XCTAssertEqual(
                box(of: bins, on: RidgeScale(floor: -80, top: -20)).height, 50, accuracy: 1e-6)
        }

        /// Silence is no bins, or every bin at the floor, which is what a
        /// muted microphone sends while keyed. Neither leaves a line out.
        func testASilentHistoryDrawsEveryLineEvenlySpaced() {
            let floor = [Float](repeating: SpectrumHistory.floorDBFS, count: 256)
            for (bins, transmit) in [([], false), (floor, true)] {
                let history = ShotCatalog.history(seconds: 3, framesPerSecond: 10) { _ in
                    (bins, transmit)
                }
                let depths = RidgeGeometry.lines(of: history, reduceMotion: false).dropLast()
                    .map(\.depth)
                XCTAssertGreaterThanOrEqual(depths.count, 30)
                for (back, front) in zip(depths, depths.dropFirst()) {
                    XCTAssertEqual(back - front, 1.0 / 30, accuracy: 1e-3)
                }
            }
        }

        /// What the picture checks add to the fixed history. They prove
        /// nothing unless the front line moves, and `spectrum-3d-updates` has
        /// to add a line the shapes draw.
        func testTheChangeChecksReadingsMoveTheLiveLine() {
            func front(_ history: SpectrumHistory) -> CGFloat {
                box(of: history.live?.bins ?? [], on: .call).height
            }
            let fixed = ShotCatalog.spectrumHistory
            XCTAssertGreaterThan(front(fixed), 30)
            XCTAssertLessThan(front(fixed), 90)

            var reading = fixed
            ShotCatalog.appendLoudReading(to: &reading)
            XCTAssertEqual(front(reading), 100, accuracy: 1e-6)

            func newestDrawn(_ history: SpectrumHistory) -> Int? {
                RidgeGeometry.lines(of: history, reduceMotion: false).dropLast().last?.id
            }
            for fixed in [fixed, ShotCatalog.micHistory] {
                var later = fixed
                ShotCatalog.appendLoudRidges(to: &later)
                XCTAssertNotEqual(newestDrawn(later), newestDrawn(fixed))
            }
        }

        // MARK: - From another angle

        /// Without the GPU only today's angle exists, for all that is drawn.
        func testWithoutTheGPUEverythingIsAtTheStandardAngle() throws {
            func graph(_ camera: RidgeCamera?) throws -> Picture {
                try Picture(
                    of: MicSpectrumRidges(
                        history: ShotCatalog.micHistory, topHz: 3900, colors: .rainbow,
                        peaks: ShotCatalog.micTones, thresholdDbfs: -60, backgroundDbfs: -80
                    )
                    .environment(\.ridgeRenderer, .shapes)
                    .environment(\.ridgeCamera, camera), size: CGSize(width: 448, height: 228))
            }
            let turned = RidgeCamera(elevation: 60, turn: 30)
            XCTAssertEqual(try graph(turned).changes(from: graph(nil)), "")
        }

        func testTheSwitchesHintFollowsTheHistory() {
            XCTAssertEqual(
                SpectrumViewSwitch(is3D: .constant(true), seconds: 6).hint,
                "Show the sound now (2D), or the last 6 seconds (3D)")
        }

        func testTwoDIsTheDefault() {
            let env = ShotEnvironment()
            defer { env.tearDown() }
            XCTAssertNil(env.defaults.object(forKey: "ui.spectrum3D"))
            XCTAssertFalse(MainPanel().spectrum3D)
        }
    }
#endif

/// Where the floor and the frequency marks of the 3D spectrum are, from every
/// angle. On the iPhone too, where the same text is a little wider.
@MainActor
final class RidgeMarkTests: XCTestCase {
    private static let sizes = [448.0, 310].map { CGSize(width: $0, height: 228) }
    /// Low, usual and tall graphs, narrow and wide.
    private static let shapes = [278.0, 448].flatMap { width in
        [200.0, 228, 436].map { CGSize(width: width, height: $0) }
    }

    /// Every 15 degrees of both ranges.
    static let cameras: [RidgeCamera] = stride(from: 0.0, through: 90, by: 15).flatMap {
        elevation in
        stride(from: -45.0, through: 45, by: 15).map {
            RidgeCamera(elevation: elevation, turn: $0)
        }
    }

    static func check(
        _ point: CGPoint, _ x: Double, _ y: Double, _ what: String = "", line: UInt = #line
    ) {
        XCTAssertEqual(point.x, x, accuracy: 1e-6, "x \(what)", line: line)
        XCTAssertEqual(point.y, y, accuracy: 1e-6, "y \(what)", line: line)
    }

    private func marks(
        _ camera: RidgeCamera, topHz: Double = 3900, size: CGSize, letterWidth: CGFloat = 6.5
    ) -> [RidgeFrequencyMarks.Mark] {
        RidgeFrequencyMarks.marks(
            RidgeProjection(camera), topHz: topHz, size: size, letterWidth: letterWidth)
    }

    func testAtTheStandardAngleTheMarksAreJustUnderTheFloor() throws {
        let floor = RidgeFloorShape(projection: .standard).corners
        for (corner, (x, y)) in zip(floor, [(0, 0.84), (0.2, 0.42), (0.8, 0.42), (1, 0.84)]) {
            Self.check(corner, x, y)
        }
        for size in Self.sizes {
            for topHz in [3900.0, 7900] {
                let ticks = SpectrumAxis.ticks(topHz: topHz)
                // No text size leaves out a mark that is there today.
                for letterWidth: CGFloat in [6.5, 20] {
                    let marks = marks(
                        .standard, topHz: topHz, size: size, letterWidth: letterWidth)
                    XCTAssertEqual(marks.map(\.label), ticks.map(\.label))
                    for (mark, tick) in zip(marks, ticks) {
                        let place = try XCTUnwrap(
                            SpectrumAxis.binFraction(tick.hz, binCount: 256, topHz: topHz))
                        // The floor's edge is at 0.84 of the box, which is the
                        // drawing less 8 points. A label is two letter widths
                        // high and a point below it.
                        let y = 8 + 220 * 0.84 + 1 + 2 * letterWidth
                        Self.check(mark.point, size.width * place, y, mark.label)
                    }
                }
            }
        }
    }

    func testAFrequencyMarkFollowsTheFrontEdge() throws {
        let size = CGSize(width: 448, height: 228)
        for camera in [RidgeCamera(elevation: 20, turn: 45), RidgeCamera(elevation: 70, turn: -20)]
        {
            let projection = RidgeProjection(camera)
            let marks = marks(camera, size: size)
            XCTAssertGreaterThan(marks.count, 2)
            for mark in marks {
                let hz = try XCTUnwrap(
                    SpectrumAxis.ticks(topHz: 3900).first { $0.label == mark.label }
                ).hz
                let place = try XCTUnwrap(
                    SpectrumAxis.binFraction(hz, binCount: 256, topHz: 3900))
                let edge = projection.point(along: place, age: 0, level: 0)
                XCTAssertEqual(mark.point.x, 448 * edge.x, accuracy: 1e-6, mark.label)
                // The foot of the label's place is never under its top.
                XCTAssertGreaterThanOrEqual(mark.frame.minY, 8 + 220 * edge.y + 1 - 1e-6)
            }
        }
    }

    /// The scale is right under the floor and never on it, at every angle and
    /// in graphs of every shape: the top of a label is a point under the lowest
    /// part of the edge above it, all along the label.
    func testTheMarksStayCloseToTheFloor() {
        for size in Self.shapes {
            for (camera, letterWidth) in ([.standard] + Self.cameras).flatMap({
                [($0, 6.5), ($0, 13)]
            }) {
                let projection = RidgeProjection(camera)
                let left = projection.point(along: 0, age: 0, level: 0, in: size)
                let right = projection.point(along: 1, age: 0, level: 0, in: size)
                for mark in marks(camera, size: size, letterWidth: letterWidth) {
                    let under = stride(from: mark.frame.minX, through: mark.frame.maxX, by: 0.5)
                        .filter { (left.x...right.x).contains($0) }
                        .map {
                            left.y + (right.y - left.y) * ($0 - left.x) / (right.x - left.x)
                        }
                    let what = "\(mark.label) \(size) \(camera) \(letterWidth)"
                    let lowest = under.max() ?? 0
                    XCTAssertGreaterThanOrEqual(mark.frame.minY, lowest + 1 - 1e-6, what)
                    // The edge is looked at every half a point, so it may be
                    // that much of its slope lower.
                    let slope = abs((right.y - left.y) / (right.x - left.x))
                    XCTAssertLessThanOrEqual(mark.frame.minY, lowest + 1 + slope / 2 + 1e-6, what)
                }
            }
        }
    }

    /// The scale ends at the graph's bottom: at every angle the floor comes
    /// down until its lowest point leaves the scale just the room it needs.
    func testTheScaleIsAtTheGraphsBottom() {
        for size in Self.shapes {
            for (letterWidth, hasRowAbove) in [(6.5, false), (6.5, true), (13, false), (13, true)]
                as [(CGFloat, Bool)]
            {
                let room = RidgeFrequencyMarks.room(
                    letterWidth: letterWidth, hasRowAbove: hasRowAbove)
                let drawing = CGSize(
                    width: size.width,
                    height: RidgeGeometry.drawingHeight(in: size.height, room: room))
                for camera in [.standard] + Self.cameras {
                    let what = "\(size) \(camera) \(letterWidth) \(hasRowAbove)"
                    let floor = [0.0, 1].map {
                        RidgeProjection(camera).point(along: $0, age: 0, level: 0, in: drawing).y
                    }
                    XCTAssertEqual(floor.max() ?? 0, size.height - room, accuracy: 1e-6, what)
                    let marks = RidgeFrequencyMarks.marks(
                        RidgeProjection(camera), topHz: 7900, size: drawing,
                        letterWidth: letterWidth, hasRowAbove: hasRowAbove)
                    let bottom = marks.map(\.frame.maxY).max() ?? 0
                    XCTAssertLessThanOrEqual(bottom, size.height - 1 + 1e-6, what)
                    if camera.turn == 0 {
                        XCTAssertEqual(bottom, size.height - 1, accuracy: 1e-6, what)
                    }
                }
            }
        }
    }

    /// A graph too low for the scale has a floor and no height, not less.
    func testAGraphWithoutRoomHasNoNegativeHeight() {
        for height in [0.0, 5, 20] {
            XCTAssertEqual(RidgeGeometry.drawingHeight(in: height, room: 28), 8)
        }
    }

    /// Notch numbers get a row between the floor and the scale.
    func testTheMarksMakeRoomForARowAboveThem() {
        let size = CGSize(width: 448, height: 436)
        func y(_ hasRowAbove: Bool) -> CGFloat? {
            RidgeFrequencyMarks.marks(
                .standard, topHz: 3900, size: size, letterWidth: 6.5, hasRowAbove: hasRowAbove
            ).first?.point.y
        }
        XCTAssertEqual(try XCTUnwrap(y(true)) - XCTUnwrap(y(false)), 14, accuracy: 1e-6)
    }

    /// How wide a label is as it is drawn.
    private func drawnWidth(_ label: String, _ textSize: DynamicTypeSize) throws -> CGFloat {
        let renderer = ImageRenderer(
            content: Text(label).font(.caption2).environment(\.dynamicTypeSize, textSize))
        renderer.scale = 8
        return CGFloat(try XCTUnwrap(renderer.cgImage).width) / 8
    }

    func testMarksNeverOverlapOrLeaveTheFrame() throws {
        for textSize in [DynamicTypeSize.large, .xxxLarge] {
            let letterWidth = try letterWidth(at: textSize)
            var widths: [String: CGFloat] = [:]
            for label in ["100", "500", "1k", "2k", "4k", "3.9k", "7.9k"] {
                widths[label] = try drawnWidth(label, textSize)
            }
            for (width, topHz) in [278.0, 310, 448].flatMap({ [($0, 3900.0), ($0, 7900)] }) {
                let all = SpectrumAxis.ticks(topHz: topHz).map(\.label)
                for camera in Self.cameras {
                    let what = "\(textSize) \(width) \(topHz) \(camera)"
                    let marks = marks(
                        camera, topHz: topHz, size: CGSize(width: width, height: 228),
                        letterWidth: letterWidth)
                    XCTAssertEqual(marks.last?.label, all.last, what)
                    XCTAssertEqual(marks.first?.label, all.first, what)
                    var end = -CGFloat.infinity
                    for mark in marks {
                        let drawn = try XCTUnwrap(widths[mark.label])
                        let start = max(0, min(mark.point.x - drawn / 2, width - drawn))
                        XCTAssertGreaterThanOrEqual(start - end, 3, "\(mark.label) \(what)")
                        end = start + drawn
                    }
                    XCTAssertLessThanOrEqual(end, width, what)
                }
            }
        }
    }

    /// The front edge has room for one label only: the last stays.
    func testWithRoomForOneMarkItIsTheLast() {
        let marks = marks(
            RidgeCamera(elevation: 60, turn: 45), size: CGSize(width: 60, height: 228))
        XCTAssertEqual(marks.map(\.label), ["3.9k"])
    }

    /// What `RidgeFrequencyMarks` takes a letter for at a text size.
    private func letterWidth(at textSize: DynamicTypeSize) throws -> CGFloat {
        var seen: CGFloat?
        _ =
            ImageRenderer(
                content: LetterWidthReader { seen = $0 }.environment(\.dynamicTypeSize, textSize)
            ).cgImage
        return try XCTUnwrap(seen)
    }

    private struct LetterWidthReader: View {
        let read: (CGFloat) -> Void
        @ScaledMetric(relativeTo: .caption2) private var letterWidth = 6.5

        var body: some View {
            read(letterWidth)
            return Color.clear.frame(width: 4, height: 4)
        }
    }

    func testLevelLinesFadeNearTheTop() {
        let seen = [0.0, 20, 55, 60, 65, 75, 90].map {
            RidgeCamera(elevation: $0).levelMarkOpacity
        }
        for (seen, expected) in zip(seen, [1, 1, 1, 0.75, 0.5, 0, 0]) {
            XCTAssertEqual(seen, expected, accuracy: 1e-12)
        }
    }
}
