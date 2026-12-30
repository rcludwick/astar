// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import SwiftUI
    import XCTest

    @testable import AstarUI

    /// The mic analyzer's 3D graph: where its marks stand against the ridges,
    /// and that they and the microphone's sound reach the picture.
    @MainActor
    final class MicSpectrumRidgesTests: XCTestCase {
        private let layout = MicRidgeLayout(
            size: CGSize(width: 448, height: 228), projection: .standard)
        private let above = RidgeProjection(RidgeCamera(elevation: 90))
        /// The part of the graph the ridges are drawn in.
        private let ridges = CGRect(x: 0, y: 8, width: 448, height: 220)

        // MARK: - Where the marks are

        func testTheScaleIsTheThresholdSlidersOwnRange() {
            XCTAssertEqual(RidgeScale.microphone, RidgeScale(floor: -100, top: -20))
        }

        /// A level's line runs along the top of sound at that level.
        func testALevelStandsAsHighAsItsSoundInTheFrontRow() {
            for db: Float in [-100, -99, -60, -35.5, -20] {
                let sound = SpectrumRidgeShape(
                    bins: [db, db], depth: 0, scale: .microphone, closed: false
                ).path(in: ridges).boundingRect
                XCTAssertEqual(layout.level(db).left.y, sound.minY, accuracy: 1e-4, "\(db)")
            }
            XCTAssertEqual(layout.level(-120).left, layout.frontFloor(at: 0))
            XCTAssertEqual(layout.level(0).left, layout.level(-20).left)
        }

        /// A tone's plane stands on the floor under its peak, at the front and
        /// at the back.
        func testANotchRunsUnderItsTonesPeak() throws {
            for hz in [100.0, 110, 128, 610, 1950, 3100, 3900] {
                let bin = Int(
                    (try XCTUnwrap(SpectrumAxis.binFraction(hz, binCount: 256, topHz: 3900)) * 255)
                        .rounded())
                var bins = [Float](repeating: -120, count: 256)
                bins[bin] = -30
                let drawn = RidgeGeometry.reduced(bins, to: RidgeGeometry.points)
                let peak = Double(try XCTUnwrap(drawn.firstIndex(of: -30))) / 95
                let fraction = try XCTUnwrap(layout.fraction(hz: hz, topHz: 3900))
                XCTAssertEqual(fraction, peak, accuracy: 1e-9, "\(hz) Hz")
                let plane = layout.notchPlane(at: fraction)
                XCTAssertEqual(plane.count, 4)
                XCTAssertEqual(plane[0].x, 448 * peak, accuracy: 1e-6)
                XCTAssertEqual(plane[0].y, 8 + 220 * 0.84, accuracy: 1e-6)
                XCTAssertEqual(plane[3].x, 448 * (0.2 + 0.6 * peak), accuracy: 1e-6)
                XCTAssertEqual(plane[3].y, 8 + 220 * 0.42, accuracy: 1e-6)
            }
            XCTAssertNil(layout.fraction(hz: 610, topHz: nil))
        }

        /// It reaches straight up, as high as the loudest sound at each end.
        func testANotchIsAsHighAsTheScale() {
            for fraction in [0, 0.05, 0.5, 0.83, 1] {
                let plane = layout.notchPlane(at: fraction)
                for (floor, top, depth) in [(plane[0], plane[1], 0.0), (plane[3], plane[2], 1)] {
                    XCTAssertEqual(top.x, floor.x, accuracy: 1e-6)
                    XCTAssertEqual(
                        floor.y - top.y, 220 * RidgeGeometry.frame(depth: depth).height,
                        accuracy: 1e-6)
                }
                XCTAssertEqual(plane[1].y, layout.level(-20).left.y, accuracy: 1e-6)
            }
            for corner in layout.notchPlane(at: 0.5) {
                XCTAssertEqual(corner.x, 224, accuracy: 1e-6)
            }
        }

        /// Analyze finds up to six tones. However close together, their planes
        /// are never stronger than three, neither their faces nor their edges.
        func testManyNotchesDoNotAddUpToASolidBlock() {
            for (strength, one) in [
                (MicRidgeMarks.notchFill, 0.22), (MicRidgeMarks.notchEdge, 0.6),
            ] {
                for count in 1...3 {
                    XCTAssertEqual(strength(count), one, accuracy: 1e-9)
                }
                for count in 4...6 {
                    XCTAssertLessThan(strength(count), strength(count - 1))
                    XCTAssertEqual(
                        pow(1 - strength(count), Double(count)), pow(1 - one, 3), accuracy: 1e-9)
                }
            }
        }

        func testEveryBinIsWhereTheRidgePutsIt() {
            for count in [96, 97, 200, 256, 1000] {
                for bin in 0..<count {
                    var bins = [Float](repeating: -120, count: count)
                    bins[bin] = 0
                    let drawn = RidgeGeometry.reduced(bins, to: 96).firstIndex(of: 0) ?? -1
                    XCTAssertEqual(
                        RidgeGeometry.position(ofBin: bin, count: count) * 95, Double(drawn),
                        accuracy: 1e-9, "bin \(bin) of \(count)")
                }
            }
        }

        /// Hum puts notches close together. Each is marked, and one that is
        /// too near the last label goes without its own.
        func testCrowdedNotchesShareTheRoomForLabels() {
            let markers = NotchMarker.markers([220, 120, 180, 3900], width: 278) {
                self.layout.fraction(hz: $0, topHz: 3900)
            }
            XCTAssertEqual(markers.map(\.hz), [120, 180, 220, 3900])
            XCTAssertEqual(markers.map { $0.label != nil }, [true, true, false, true])
            XCTAssertEqual(markers.first?.label, .topLeading)
            XCTAssertEqual(markers.last?.label, .topTrailing)
        }

        /// A name stands on its own line, or on the other one where that would
        /// cross it out.
        func testNoLineRunsThroughATag() {
            for (line, other, bottom) in [
                (150.0, 100.0, 148.0), (150, 140, 138), (140, 150, 138), (150, 150, 148),
            ] {
                XCTAssertEqual(layout.tagY(above: line...line, clearOf: other...other), bottom)
            }
            XCTAssertEqual(layout.tagY(above: 150...150, clearOf: nil), 148)
        }

        // MARK: - From another angle

        func testAtTheStandardAngleTheMarksAreWhereTheyWere() throws {
            for width in [448.0, 310] {
                let layout = MicRidgeLayout(
                    size: CGSize(width: width, height: 228), projection: .standard)
                func check(_ point: CGPoint, _ x: Double, _ y: Double, line: UInt = #line) {
                    RidgeMarkTests.check(point, x, y, "\(width)", line: line)
                }
                for (db, level) in [(Float(-120), 0.0), (-100, 0), (-60, 0.5), (-20, 1)] {
                    let line = layout.level(db)
                    check(line.left, 0, 8 + 220 * (0.84 - 0.5 * level))
                    check(line.right, width, 8 + 220 * (0.84 - 0.5 * level))
                }
                for fraction in [0, 0.3, 0.5, 1] {
                    let plane = layout.notchPlane(at: fraction)
                    let back = width * (0.2 + 0.6 * fraction)
                    check(plane[0], width * fraction, 8 + 220 * 0.84)
                    check(plane[1], width * fraction, 8 + 220 * 0.34)
                    check(plane[2], back, 8 + 220 * 0.12)
                    check(plane[3], back, 8 + 220 * 0.42)
                }
                let markers = layout.markers(
                    ShotCatalog.combTones, topHz: 3900, letterWidth: 6.5)
                XCTAssertEqual(markers.count, 6)
                for marker in markers {
                    check(
                        CGPoint(x: marker.x, y: layout.numberY(of: marker)),
                        width * marker.fraction, 8 + 220 * 0.84 + 2)
                }
            }
        }

        func testANotchPlaneIsALineFromAbove() throws {
            let layout = MicRidgeLayout(size: layout.size, projection: above)
            for fraction in [0.0, 0.3, 1] {
                let plane = layout.notchPlane(at: fraction)
                for (floor, top, y) in [(plane[0], plane[1], 0.84), (plane[3], plane[2], 0.12)] {
                    RidgeMarkTests.check(floor, 448 * fraction, 8 + 220 * y)
                    RidgeMarkTests.check(top, 448 * fraction, 8 + 220 * y)
                }
            }
        }

        func testLevelLinesRunAlongTheFrontRow() {
            for camera in RidgeMarkTests.cameras {
                let projection = RidgeProjection(camera)
                let layout = MicRidgeLayout(size: layout.size, projection: projection)
                for (db, level) in [(Float(-100), 0.0), (-60, 0.5), (-20, 1)] {
                    let line = layout.level(db)
                    for (end, along) in [(line.left, 0.0), (line.right, 1)] {
                        let place = projection.point(along: along, age: 0, level: level)
                        RidgeMarkTests.check(
                            end, 448 * place.x, 8 + 220 * place.y, "\(camera) \(db)")
                    }
                }
            }
        }

        /// Neither line runs through a name, at any place along it. On a
        /// turned graph the lines are at a slant, and a name that the graph's
        /// side pushes in lies over them.
        func testNoLineRunsThroughANameFromAnyAngle() throws {
            /// The height of the words' own letters, from their bottom up.
            let letters: ClosedRange<CGFloat> = 2...10
            for width in [278.0, 310, 448] {
                for camera in RidgeMarkTests.cameras where camera.levelMarkOpacity > 0 {
                    let layout = MicRidgeLayout(
                        size: CGSize(width: width, height: 228),
                        projection: RidgeProjection(camera))
                    for (threshold, background) in [
                        (-60, -84), (-60, -64), (-64, -60), (-40, -80), (-90, -70), (-60, -60),
                    ] as [(Float, Float)] {
                        let tags = layout.levelTags(threshold: threshold, background: background)
                        let place = try XCTUnwrap(tags.background)
                        let room = MicRidgeMarks.levelTagWidth
                        for (name, start, bottom) in [
                            ("background", max(0, place.x - room), place.y),
                            ("threshold", min(width - room, tags.threshold.x), tags.threshold.y),
                        ] {
                            for line in [layout.level(threshold), layout.level(background)] {
                                for x in stride(from: start, through: start + room, by: 1)
                                where (line.left.x...line.right.x).contains(x) {
                                    let part = (x - line.left.x) / (line.right.x - line.left.x)
                                    let y = line.left.y + (line.right.y - line.left.y) * part
                                    XCTAssertFalse(
                                        letters.contains(bottom - y),
                                        "\(name), \(threshold)/\(background), \(width), \(camera)")
                                }
                            }
                        }
                    }
                }
            }
        }

        func testTheRoomForANameFitsTheName() throws {
            for text in ["background −100 dBFS", "background −84 dBFS", "threshold −100 dBFS"] {
                let renderer = ImageRenderer(
                    content: Text(text).font(.system(size: 9)).padding(.horizontal, 2))
                renderer.scale = 8
                let drawn = CGFloat(try XCTUnwrap(renderer.cgImage).width) / 8
                XCTAssertLessThanOrEqual(drawn, MicRidgeMarks.levelTagWidth, text)
                XCTAssertGreaterThan(drawn, MicRidgeMarks.levelTagWidth - 20, text)
            }
        }

        /// A name is kept clear of the other line as that is at the name's own
        /// end. On a turned graph the lines are elsewhere at the other end.
        func testANameIsKeptClearOfTheOtherLineAtItsOwnEnd() throws {
            for turn in [-45.0, 45] {
                let projection = RidgeProjection(RidgeCamera(elevation: 20, turn: turn))
                let layout = MicRidgeLayout(size: layout.size, projection: projection)
                /// Where a level of `db` is at the left end (0) or the right (1).
                func end(_ db: Double, _ along: Double) -> CGPoint {
                    let place = projection.point(along: along, age: 0, level: (db + 100) / 80)
                    return CGPoint(x: 448 * place.x, y: 8 + 220 * place.y)
                }
                // Two levels so close that the lower one's name has to stand on
                // the higher one, first the threshold's line and then the
                // background's.
                for (threshold, background) in [(-60.0, -64.0), (-64, -60)] {
                    let higher = max(threshold, background)
                    for along in [0.0, 1] {
                        let gap = end(-64, along).y - end(-60, along).y
                        XCTAssertTrue((1..<14).contains(gap), "\(gap)")
                    }
                    XCTAssertGreaterThan(abs(end(-60, 0).y - end(-60, 1).y), 20)
                    let tags = layout.levelTags(
                        threshold: Float(threshold), background: Float(background))
                    let what = "\(threshold), \(background), \(turn)"
                    RidgeMarkTests.check(
                        try XCTUnwrap(tags.background), end(background, 0).x,
                        end(higher, 0).y - 2, "background, \(what)")
                    RidgeMarkTests.check(
                        tags.threshold, end(threshold, 1).x, end(higher, 1).y - 2,
                        "threshold, \(what)")
                }
                let alone = layout.levelTags(threshold: -60, background: nil)
                XCTAssertNil(alone.background)
                RidgeMarkTests.check(alone.threshold, end(-60, 1).x, end(-60, 1).y - 2)
            }
        }

        // MARK: - What is drawn

        func testTwoDIsTheDefaultAndTheChoiceIsExported() {
            XCTAssertEqual(MicSpectrum3DPref.key, "ui.micSpectrum3D")
            XCTAssertTrue(ConfigArchive.isImportable(key: MicSpectrum3DPref.key))
            let exported = ConfigArchive.interfaceSlice(from: [MicSpectrum3DPref.key: true])
            XCTAssertEqual(exported["ui.micSpectrum3D"], .bool(true))
        }

        #if canImport(Metal)
            private func graph(
                colors: RidgeColors = .signal, peaks: [Double] = [], threshold: Double = -60,
                background: Float? = nil, scheme: ColorScheme = .light
            ) throws -> Picture {
                try Picture(
                    of: MicSpectrumRidges(
                        history: SpectrumHistory(), topHz: 3900, colors: colors, peaks: peaks,
                        thresholdDbfs: threshold, backgroundDbfs: background
                    )
                    .environment(\.ridgeRenderer, .shapes)
                    .environment(\.colorScheme, scheme), size: layout.size)
            }

            /// Where the marks of a graph with notches are in its picture. The
            /// notches' numbers have a row, so the floor is a little higher
            /// than without any: compare it only with one that has some too.
            private var drawn: MicRidgeLayout {
                let room = RidgeFrequencyMarks.room(
                    letterWidth: RidgeFrequencyMarks.usualLetterWidth, hasRowAbove: true)
                return MicRidgeLayout(
                    size: CGSize(
                        width: layout.size.width,
                        height: RidgeGeometry.drawingHeight(in: layout.size.height, room: room)),
                    projection: .standard)
            }

            /// Whether anything but the panel is drawn at the top left, where
            /// a legend goes.
            private func hasLegend(_ picture: Picture) -> Bool {
                (0..<120).contains { x in
                    picture.color(x: x + 12, y: 20) != picture.color(x: 200, y: 20)
                }
            }

            /// There is one signal, so nothing to tell apart. The rainbow's
            /// strip still says what its colours mean.
            func testOnlyTheRainbowHasALegend() throws {
                XCTAssertFalse(hasLegend(try graph()))
                XCTAssertTrue(hasLegend(try graph(colors: .rainbow)))
            }

            func testEachMarkIsDrawn() throws {
                let plain = try graph()
                XCTAssertNotEqual(try graph(threshold: -40).changes(from: plain), "")
                XCTAssertNotEqual(try graph(background: -80).changes(from: plain), "")
                XCTAssertNotEqual(try graph(peaks: [610]).changes(from: plain), "")
            }

            /// How much redder than the empty graph the picture is at a point.
            private func red(_ marked: Picture, _ plain: Picture, x: Int, y: Int) -> Int {
                // Two pixels to a point.
                Int(marked.color(x: 2 * x, y: 2 * y)[0]) - Int(plain.color(x: 2 * x, y: 2 * y)[0])
            }

            /// A plane in the middle shows only its edge. That is a whole line
            /// from its top to the floor.
            func testAPlaneSeenEdgeOnIsStillALine() throws {
                let plain = try graph(peaks: [3900])
                let marked = try graph(peaks: [625])
                let fraction = try XCTUnwrap(drawn.fraction(hz: 625, topHz: 3900))
                let x = Int(drawn.size.width * fraction)
                XCTAssertEqual(Double(x), 224, accuracy: 4)
                // The threshold's line crosses it at one place.
                let threshold = Int(drawn.level(-60).left.y)
                for y in Int(drawn.level(-20).left.y) + 2..<Int(drawn.frontFloor(at: 0).y) - 1
                where abs(y - threshold) > 1 {
                    let reddest = (x - 3...x + 3).map { red(marked, plain, x: $0, y: y) }.max()
                    XCTAssertGreaterThan(reddest ?? 0, 50, "row \(y)")
                }
            }

            /// A plane at the side has a faint face inside a stronger edge.
            func testAPlaneIsFaintInsideItsEdge() throws {
                let plain = try graph(peaks: [100])
                let marked = try graph(peaks: [3100])
                let plane = drawn.notchPlane(
                    at: try XCTUnwrap(drawn.fraction(hz: 3100, topHz: 3900)))
                let x = Int((plane[0].x + plane[3].x) / 2)
                let y = Int(plane.map(\.y).reduce(0, +) / 4)
                let face = red(marked, plain, x: x, y: y)
                XCTAssertGreaterThan(face, 20)
                let front = Int(plane[0].x)
                let edge = (front - 2...front + 2).map { red(marked, plain, x: $0, y: y) }.max()
                XCTAssertGreaterThan(edge ?? 0, 2 * face)
            }

            /// High tones a few hertz apart are in the same place on the
            /// graph. They get one plane, not a stack of them.
            func testTonesInOnePlaceShareAPlane() throws {
                XCTAssertEqual(
                    layout.fraction(hz: 3400, topHz: 3900), layout.fraction(hz: 3415, topHz: 3900))
                let one = try graph(peaks: [3400])
                XCTAssertEqual(try graph(peaks: [3400, 3415]).changes(from: one), "")
            }

            /// The marks alone, over the panel, as a camera sees them.
            private func marks(
                _ camera: RidgeCamera, peaks: [Double] = [], threshold: Double = -60,
                background: Float? = nil
            ) throws -> Picture {
                try Picture(
                    of: ZStack {
                        RidgePanel()
                        MicRidgeMarks(
                            projection: RidgeProjection(camera), topHz: 3900, peaks: peaks,
                            thresholdDbfs: threshold, backgroundDbfs: background)
                    }, size: layout.size)
            }

            /// A plane seen from above has no width. Its edge is a line along
            /// the floor, from the front to the back.
            func testAPlaneSeenFromAboveIsStillALine() throws {
                let camera = RidgeCamera(elevation: 90)
                let plain = try marks(camera)
                let marked = try marks(camera, peaks: [1950])
                let fraction = try XCTUnwrap(layout.fraction(hz: 1950, topHz: 3900))
                let x = Int(layout.size.width * fraction)
                for y in Int(8 + 220 * 0.12) + 2..<Int(8 + 220 * 0.84) - 1 {
                    let reddest = (x - 3...x + 3).map { red(marked, plain, x: $0, y: y) }.max()
                    XCTAssertGreaterThan(reddest ?? 0, 50, "row \(y)")
                }
            }

            /// Half as strong at 65 degrees, and not there at all from 75.
            func testLevelLinesAndTheirNamesFadeOut() throws {
                let bare = try Picture(of: RidgePanel(), size: layout.size)
                func strength(_ elevation: Double) throws -> Double {
                    try marks(RidgeCamera(elevation: elevation), background: -80)
                        .meanDifference(from: bare).max()
                }
                let (full, half) = (try strength(55), try strength(65))
                XCTAssertEqual(half / full, 0.5, accuracy: 0.1)
                for elevation in [75.0, 90] {
                    let picture = try marks(RidgeCamera(elevation: elevation), background: -80)
                    XCTAssertEqual(picture.changes(from: bare), "", "\(elevation)")
                }
            }

            /// The numbers and frequencies of a turned graph are in front of
            /// its front edge. The names of the levels keep out of there.
            func testNoNameIsInFrontOfTheFrontEdge() throws {
                let bare = try Picture(of: RidgePanel(), size: layout.size)
                for turn in [-45.0, 45] {
                    let camera = RidgeCamera(elevation: 40, turn: turn)
                    let seen = MicRidgeLayout(
                        size: layout.size, projection: RidgeProjection(camera))
                    let (left, right) = (seen.frontFloor(at: 0), seen.frontFloor(at: 1))
                    let picture = try marks(camera, background: -84)
                    XCTAssertNotEqual(picture.changes(from: bare), "")
                    for x in Int(left.x) + 2..<Int(right.x) - 2 {
                        let part = (Double(x) - left.x) / (right.x - left.x)
                        let edge = Int(left.y + (right.y - left.y) * part)
                        for y in edge + 2..<228 {
                            XCTAssertEqual(
                                red(picture, bare, x: x, y: y), 0, "\(x), \(y), \(turn)")
                        }
                    }
                }
            }

            func testTheMarksAreTheSameOnALightAndADarkPage() throws {
                func marked(_ scheme: ColorScheme) throws -> Picture {
                    try graph(peaks: [610, 1950], background: -80, scheme: scheme)
                }
                XCTAssertEqual(try marked(.light).changes(from: marked(.dark)), "")
            }

            /// From the fake station through the model to the pane's graph.
            /// The picture checks draw a fixed history instead.
            func testTheMicrophonesSoundReachesThePane() throws {
                let env = ShotEnvironment()
                defer { env.tearDown() }
                env.defaults.set(true, forKey: MicSpectrum3DPref.key)
                let mic = env.micCharacterization
                func pane() throws -> Picture {
                    let view = MicAnalyzerView(vm: mic).environment(\.spectrumFixedHistory, nil)
                    return try Picture(
                        of: env.wrap(view, scheme: .light), size: CGSize(width: 480, height: 600))
                }
                env.station.micBins = [Float](repeating: -120, count: 256)
                mic.poll()
                let silent = try pane().colorfulPixels
                env.station.micFrames.all.append(ShotStation.spectrum(peak: -20))
                mic.poll()
                XCTAssertGreaterThan(try pane().colorfulPixels, silent + 500)
                mic.stop()
            }
        #endif
    }
#endif
