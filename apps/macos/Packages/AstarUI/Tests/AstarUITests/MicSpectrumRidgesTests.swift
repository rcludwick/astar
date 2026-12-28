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
        private let layout = MicRidgeLayout(size: CGSize(width: 448, height: 228))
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
                XCTAssertEqual(layout.y(db), sound.minY, accuracy: 1e-4, "\(db)")
            }
            XCTAssertEqual(layout.y(-120), layout.floorY, accuracy: 1e-6)
            XCTAssertEqual(layout.y(0), layout.y(-20), accuracy: 1e-6)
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
                XCTAssertEqual(plane[0].y, layout.floorY, accuracy: 1e-6)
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
                XCTAssertEqual(plane[1].y, layout.y(-20), accuracy: 1e-6)
            }
            for corner in layout.notchPlane(at: 0.5) {
                XCTAssertEqual(corner.x, 224, accuracy: 1e-6)
            }
        }

        /// Analyze finds up to six tones. However close together, their planes
        /// are never stronger than three, neither their faces nor their edges.
        func testManyNotchesDoNotAddUpToASolidBlock() {
            for (strength, one) in [
                (MicSpectrumRidges.notchFill, 0.22), (MicSpectrumRidges.notchEdge, 0.6),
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
            XCTAssertEqual(layout.tagY(above: 150, clearOf: nil), 148)
            XCTAssertEqual(layout.tagY(above: 150, clearOf: 100), 148)
            XCTAssertEqual(layout.tagY(above: 150, clearOf: 140), 138)
            XCTAssertEqual(layout.tagY(above: 140, clearOf: 150), 138)
            XCTAssertEqual(layout.tagY(above: 150, clearOf: 150), 148)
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
                let plain = try graph()
                let marked = try graph(peaks: [625])
                let fraction = try XCTUnwrap(layout.fraction(hz: 625, topHz: 3900))
                let x = Int(layout.size.width * fraction)
                XCTAssertEqual(Double(x), 224, accuracy: 4)
                // The threshold's line crosses it at one place.
                let threshold = Int(layout.y(-60))
                for y in Int(layout.y(-20)) + 2..<Int(layout.floorY) - 1
                where abs(y - threshold) > 1 {
                    let reddest = (x - 3...x + 3).map { red(marked, plain, x: $0, y: y) }.max()
                    XCTAssertGreaterThan(reddest ?? 0, 50, "row \(y)")
                }
            }

            /// A plane at the side has a faint face inside a stronger edge.
            func testAPlaneIsFaintInsideItsEdge() throws {
                let plain = try graph()
                let marked = try graph(peaks: [3100])
                let plane = layout.notchPlane(
                    at: try XCTUnwrap(layout.fraction(hz: 3100, topHz: 3900)))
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
