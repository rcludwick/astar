// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI
import XCTest

@testable import AstarUI

/// Which renderer draws the 3D spectrum's ridges.
final class RidgeRendererTests: XCTestCase {
    func testTheGPUIsUsedOnlyWhenItIsReady() {
        XCTAssertEqual(RidgeRenderer.choose(gpuReady: true, forced: nil), .gpu)
        XCTAssertEqual(RidgeRenderer.choose(gpuReady: false, forced: nil), .shapes)
        XCTAssertEqual(RidgeRenderer.choose(gpuReady: true, forced: .gpu), .gpu)
        XCTAssertEqual(RidgeRenderer.choose(gpuReady: false, forced: .gpu), .shapes)
    }

    func testForcedShapesAlwaysWin() {
        for ready in [true, false] {
            XCTAssertEqual(RidgeRenderer.choose(gpuReady: ready, forced: .shapes), .shapes)
        }
    }

    @MainActor
    func testThePictureChecksForceTheShapes() {
        XCTAssertNil(EnvironmentValues().ridgeRenderer)
        let env = ShotEnvironment()
        defer { env.tearDown() }
        var seen: RidgeRenderer?
        let view = env.wrap(RendererReader { seen = $0 }, scheme: .light)
        _ = ImageRenderer(content: view).cgImage
        XCTAssertEqual(seen, .shapes)
    }

    private struct RendererReader: View {
        let read: (RidgeRenderer?) -> Void
        @Environment(\.ridgeRenderer) private var renderer

        var body: some View {
            read(renderer)
            return Color.clear.frame(width: 4, height: 4)
        }
    }
}

#if canImport(Metal)
    import Metal

    /// The ridges drawn by the GPU: when it counts as ready, that its picture
    /// is the shapes' picture, and that it draws when it should.
    ///
    /// Tests that need a GPU skip on a machine without one.
    @MainActor
    final class RidgeMetalTests: XCTestCase {
        private func program() throws -> RidgeProgram {
            guard MTLCreateSystemDefaultDevice() != nil else {
                throw XCTSkip("no Metal device on this machine")
            }
            return try RidgeProgram()
        }

        // MARK: Ready or not

        private func gpu(_ load: @escaping @Sendable () throws -> RidgeProgram) async -> RidgeGPU {
            let gpu = RidgeGPU(load: load)
            XCTAssertNil(gpu.program, "not ready before it is tried")
            await gpu.prepare()
            return gpu
        }

        func testAWorkingGPUIsReady() async throws {
            _ = try program()
            let gpu = await gpu { try RidgeProgram() }
            XCTAssertNotNil(gpu.program)
        }

        func testNoDeviceIsNotReady() async {
            let gpu = await gpu { try RidgeProgram(device: nil) }
            XCTAssertNil(gpu.program)
        }

        func testABrokenShaderIsNotReady() async throws {
            _ = try program()
            let gpu = await gpu { try RidgeProgram(source: "this is not a shader") }
            XCTAssertNil(gpu.program)
        }

        func testAShaderWithoutItsFunctionsIsNotReady() async throws {
            _ = try program()
            let gpu = await gpu { try RidgeProgram(source: "#include <metal_stdlib>") }
            XCTAssertNil(gpu.program)
        }

        /// The two functions are there but do not fit together, so only the
        /// pipeline can fail.
        func testAPipelineThatFailsIsNotReady() async throws {
            _ = try program()
            let source = """
                #include <metal_stdlib>
                using namespace metal;
                struct Out { float4 position [[position]]; };
                struct In { float missing [[user(missing)]]; };
                vertex Out ridgeVertex() { return { float4(0) }; }
                fragment float4 ridgeFragment(In in [[stage_in]]) { return in.missing; }
                """
            let gpu = await gpu { try RidgeProgram(source: source) }
            XCTAssertNil(gpu.program)
        }

        func testItIsTriedOnceAndAwayFromTheMainThread() async {
            let tries = Tries()
            let gpu = RidgeGPU {
                tries.add(isMain: Thread.isMainThread)
                throw RidgeProgram.Failure.noDevice
            }
            async let first: Void = gpu.prepare()
            async let second: Void = gpu.prepare()
            _ = await (first, second)
            await gpu.prepare()
            XCTAssertEqual(tries.all, [false])
        }

        func testAnErrorEndsItForTheRestOfTheRun() async throws {
            _ = try program()
            let gpu = await gpu { try RidgeProgram() }
            gpu.fail(MTLCommandBufferError(.timeout), cost: .gpu)
            XCTAssertNil(gpu.program)
            XCTAssertFalse(gpu.canTurn)
            await gpu.prepare()
            XCTAssertNil(gpu.program, "never tried again")
        }

        /// However often a turned frame fails, the usual angle keeps its GPU.
        func testAnErrorOfATurnedFrameEndsTheTurningOnly() async throws {
            _ = try program()
            let gpu = await gpu { try RidgeProgram() }
            XCTAssertTrue(gpu.canTurn)
            for _ in 1...2 {
                gpu.fail(MTLCommandBufferError(.timeout), cost: .turning)
                XCTAssertFalse(gpu.canTurn)
                XCTAssertNotNil(gpu.program)
            }
            await gpu.prepare()
            XCTAssertFalse(gpu.canTurn, "never tried again")
            gpu.fail(MTLCommandBufferError(.timeout), cost: .gpu)
            XCTAssertNil(gpu.program)
        }

        func testWithoutItsTurnedShaderAGPUCannotTurn() async throws {
            _ = try program()
            let gpu = await gpu { try RidgeProgram(turnedSource: "this is not a shader") }
            XCTAssertNotNil(gpu.program)
            XCTAssertFalse(gpu.canTurn)
        }

        private final class Tries: @unchecked Sendable {
            private let lock = NSLock()
            private var list: [Bool] = []
            var all: [Bool] { lock.withLock { list } }
            func add(isMain: Bool) { lock.withLock { list.append(isMain) } }
        }

        // MARK: The same picture

        private static let size = CGSize(width: 440, height: 192)

        /// The sounds to compare: speech received, sent and received again;
        /// sound hovering at the lowest noise floor the settings offer, at the
        /// highest and at the usual one, where the lines fade; and sound far
        /// above the top of the scale. Silence has a test of its own.
        ///
        /// All have thirty lines, which the shapes can draw in full.
        private static let sounds: [(name: String, history: SpectrumHistory)] = [
            ("speech", ShotCatalog.spectrumHistory(framesPerSecond: 10)),
            (
                "hovering",
                history { reading, _ in
                    let floors: [Float] = [-80, -50, -30]
                    return (0..<256).map {
                        floors[$0 * 3 / 256] + 3 * sin(Float($0 + reading) / 9)
                    }
                }
            ),
            (
                "loud",
                history { reading, _ in
                    (0..<256).map { ($0 + reading) % 64 < 24 ? 0 : -45 }
                }
            ),
            (
                "sent-beside-received",
                history { reading, _ in
                    (0..<256).map { -50 + 28 * abs(sin(Float($0 + reading) / 17)) }
                }
            ),
        ]

        /// `bins` gets the time in thirtieths of a second.
        private static func history(
            framesPerSecond: Double = 10, seconds: Double = 3, _ bins: (Int, Bool) -> [Float]
        ) -> SpectrumHistory {
            ShotCatalog.history(seconds: seconds, framesPerSecond: framesPerSecond) { time in
                let reading = Int((time * 30).rounded())
                let isTransmit = reading / 12 % 2 == 1
                return (bins(reading, isTransmit), isTransmit)
            }
        }

        /// Every colour choice and look, at the scales `scales(_:)` names. Set
        /// `ASTAR_RIDGE_PAIRS` to a folder to keep each pair and its
        /// difference, four times as strong.
        func testTheGPUDrawsWhatTheShapesDraw() throws {
            for look in RidgeLook.allCases { try compare(Self.sounds, look: look) }
        }

        // The same in other places than the ones the shader's edges were
        // fitted to.

        func testItIsTheSamePictureInANarrowGraph() throws {
            try compare(Self.sounds, size: CGSize(width: 310, height: 192), suffix: "-narrow")
        }

        func testItIsTheSamePictureInAWideGraph() throws {
            try compare(Self.sounds, size: CGSize(width: 900, height: 192), suffix: "-wide")
        }

        func testItIsTheSamePictureWithAnotherNoiseFloor() throws {
            for floor in [-80.0, -30] {
                try compare(
                    Self.sounds, scale: .forCall(floor: floor), suffix: "-floor\(Int(-floor))")
            }
        }

        /// The mic analyzer's graph: another scale, and much taller.
        func testItIsTheSamePictureOfAMicrophone() throws {
            for look in RidgeLook.allCases {
                try compare(
                    [("microphone", ShotCatalog.micHistory(framesPerSecond: 10))],
                    size: CGSize(width: 448, height: 436),
                    scale: .microphone, look: look)
            }
        }

        /// The ridges in another place on their way back. At this one the
        /// strokes of two neighbours just touch, and where both have a corner
        /// the renderers disagree about one pixel of the seam. That one is let
        /// through up to `seamLimit`.
        func testItIsTheSamePictureInMidSlide() throws {
            let sliding = Self.sounds.map { name, history in
                var next = history
                next.append([], isTransmit: false, elapsed: 1.0 / 30)
                return (name: name, history: next)
            }
            try compare(sliding, suffix: "-slide", ignoring: 1)
        }

        /// The lines in the places they step to.
        func testItIsTheSamePictureWithReduceMotion() throws {
            try compare(Self.sounds, reduceMotion: true, suffix: "-steps")
        }

        private func compare(
            _ sounds: [(name: String, history: SpectrumHistory)], size: CGSize? = nil,
            scale ridgeScale: RidgeScale = .call, look: RidgeLook = .outlines,
            reduceMotion: Bool = false, suffix: String = "", ignoring: Int = 0
        ) throws {
            let suffix = suffix + (look == .outlines ? "" : "-\(look.rawValue)")
            let program = try program()
            let size = size ?? Self.size
            var pairs: [(id: String, shapes: Picture, gpu: Picture)] = []
            for (name, history) in sounds {
                for colors in RidgeColors.allCases {
                    for scale in Self.scales(look) {
                        let drawing = RidgeDrawing(
                            history: history, reduceMotion: reduceMotion, scale: ridgeScale,
                            colors: colors, look: look)
                        pairs.append(
                            (
                                "\(name)-\(colors.rawValue)\(suffix)-\(scale)x",
                                try Picture(shapes: drawing, size: size, scale: scale),
                                try Picture(
                                    gpu: drawing, size: size, scale: scale, program: program)
                            ))
                    }
                }
            }

            // Looking at every pixel is the slow part, so on all processors.
            var results = [(mean: SIMD3<Double>, moved: Int, worst: Int, colors: Int)](
                repeating: (.init(repeating: 255), 255, 255, 0), count: pairs.count)
            results.withUnsafeMutableBufferPointer { results in
                nonisolated(unsafe) let results = results
                let pairs = pairs
                DispatchQueue.concurrentPerform(iterations: pairs.count) { i in
                    let (_, shapes, gpu) = pairs[i]
                    func strayed(ignoring: Int) -> Int {
                        max(
                            shapes.strayed(from: gpu, ignoring: ignoring),
                            gpu.strayed(from: shapes, ignoring: ignoring))
                    }
                    let moved = strayed(ignoring: ignoring)
                    results[i] = (
                        shapes.meanDifference(from: gpu), moved,
                        ignoring > 0 ? strayed(ignoring: 0) : moved, gpu.distinctColors
                    )
                }
            }
            let folder = ProcessInfo.processInfo.environment["ASTAR_RIDGE_PAIRS"]
            for ((id, shapes, gpu), (mean, moved, worst, colors)) in zip(pairs, results) {
                let means = (0..<3).map { String(format: "%.2f", mean[$0]) }
                print("ridge pair \(id): mean \(means), strayed \(moved), worst \(worst)")
                XCTAssertLessThanOrEqual(mean.max(), Self.meanLimit, id)
                let limit = Self.strayLimit(look)
                XCTAssertLessThanOrEqual(moved, limit, id)
                XCTAssertLessThanOrEqual(worst, max(limit, Self.seamLimit), id)
                XCTAssertGreaterThan(colors, 5, "\(id): there is a picture at all")
                if let folder {
                    let to = URL(fileURLWithPath: folder)
                    try shapes.write(to: to.appendingPathComponent("\(id)-shapes.png"))
                    try gpu.write(to: to.appendingPathComponent("\(id)-gpu.png"))
                    try shapes.difference(from: gpu, times: 4)
                        .write(to: to.appendingPathComponent("\(id)-difference.png"))
                }
            }
        }

        /// How many pixels to a point the looks are compared at.
        ///
        /// On the iPhone simulator SwiftUI smooths about twenty pixels of a
        /// filled ridge differently at 1x than it does on the Mac, by up to 90
        /// of 255, while the GPU draws the very same picture on both. No iPhone
        /// has a 1x screen, so the filled looks are compared at 2x and 3x there.
        private static func scales(_ look: RidgeLook) -> [Int] {
            #if os(iOS)
                return look == .outlines ? [1, 2] : [2, 3]
            #else
                return [1, 2]
            #endif
        }

        /// How far the two may be apart on average, out of 255. Most of a
        /// picture is empty, so even the wrong colours come to little more
        /// (the next test).
        private static let meanLimit = 1.2

        /// How far outside the colours within one pixel of it a pixel may be.
        /// The two smooth an edge a little differently, which this allows for;
        /// a line moved by two pixels is well over it (the next test).
        ///
        /// The worst pixels are where loud sound falls steeply. With Solid and
        /// Dark lines they differ more, because there is a bright fill on both
        /// sides of a line: 49 and 65 when measured (an M4 Pro).
        private static func strayLimit(_ look: RidgeLook) -> Int {
            switch look {
            case .outlines, .tinted: return 48
            case .solid: return 54
            case .darkLines: return 72
            }
        }

        /// The same for a pixel that a test lets through. The worst one in the
        /// mid-slide test's seams is 59 out, as "worst" in that test's own
        /// output says (an M4 Pro).
        private static let seamLimit = 70

        /// The comparison above can fail: a graph drawn two pixels lower, or
        /// one with the wrong colours, does not pass.
        func testTheComparisonNoticesAMovedLine() throws {
            let program = try program()
            for look in RidgeLook.allCases {
                let limit = Self.strayLimit(look)
                let drawing = RidgeDrawing(
                    history: ShotCatalog.spectrumHistory, reduceMotion: false, scale: .call,
                    colors: .signal, look: look)
                let picture = try Picture(gpu: drawing, size: Self.size, scale: 2, program: program)
                XCTAssertLessThanOrEqual(picture.lowered(by: 1).strayed(from: picture), 0)
                XCTAssertGreaterThan(
                    picture.lowered(by: 2).strayed(from: picture), limit, "\(look)")
                var other = drawing
                other.colors = .rainbow
                let rainbow = try Picture(gpu: other, size: Self.size, scale: 2, program: program)
                XCTAssertGreaterThan(
                    rainbow.meanDifference(from: picture).max(), Self.meanLimit, "\(look)")
                XCTAssertGreaterThan(rainbow.strayed(from: picture), limit, "\(look)")
            }
        }

        /// Under its line a ridge has exactly the floor's colour. The
        /// comparison would let a small mistake in it through.
        func testARidgeIsFilledWithTheFloorsColour() throws {
            var history = SpectrumHistory()
            history.append(
                [[Float](repeating: -20, count: 256)], isTransmit: false, elapsed: 0)
            let front = RidgeGeometry.frame(depth: 0)
            for (name, picture) in try drawn(history) {
                let middle = Int((front.baseline - front.height / 2) * Double(picture.height))
                XCTAssertEqual(
                    picture.color(x: picture.width / 2, y: middle), [14, 15, 18], name)
            }
            XCTAssertEqual(RidgePalette.planeRGB * 255, [14, 15, 18])
        }

        /// Well below its line, a ridge has the color of the ramp at that
        /// height, as strong as the look fills it, at the front and further back
        /// alike. All three ways of drawing are held against the gradient SwiftUI
        /// makes of the ramp.
        func testAFilledRidgeHasTheSoundsColor() throws {
            let program = try program()
            let loud = [[Float](repeating: -20, count: 256)]
            var live = SpectrumHistory()
            live.append(loud, isTransmit: false, elapsed: 0)
            // The same sound halfway back. Its line has faded a little there. The
            // live line is silent, so nothing stands in front of it.
            var old = SpectrumHistory()
            old.append(loud, isTransmit: false, elapsed: 0)
            old.append([[]], isTransmit: false, elapsed: 0)
            old.append([], isTransmit: false, elapsed: old.seconds / 2)
            let places = [
                ("front", live, RidgeGeometry.frame(depth: 0)),
                ("halfway", old, RidgeGeometry.frame(depth: 0.5)),
            ]
            let plane = RidgePalette.planeRGB * 255
            let shares: [RidgeLook: Float] = [
                .outlines: 0, .solid: 1, .tinted: 0.45, .darkLines: 1,
            ]
            for colors in RidgeColors.allCases {
                var stops = RidgePalette(colors).stops(isTransmit: false, strength: 1)
                // The lowest color reaches up to where a line has its full
                // strength.
                stops[0].location = 0.06
                let ramp = try Picture(
                    of: LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing),
                    size: CGSize(width: 500, height: 4))
                for (place, history, frame) in places {
                    for look in RidgeLook.allCases {
                        let share = try XCTUnwrap(shares[look])
                        let drawing = RidgeDrawing(
                            history: history, reduceMotion: false, scale: .call, colors: colors,
                            look: look)
                        let pictures = [
                            ("shapes", try Picture(shapes: drawing, size: Self.size, scale: 2)),
                            (
                                "gpu",
                                try Picture(
                                    gpu: drawing, size: Self.size, scale: 2, program: program)
                            ),
                            (
                                "turned",
                                try Picture(
                                    gpu: drawing, size: Self.size, scale: 2, program: program,
                                    turned: true)
                            ),
                        ]
                        for (name, picture) in pictures {
                            for height in [0.15, 0.3, 0.5, 0.7, 0.9] {
                                let rows = Double(picture.height)
                                let y = Int((frame.baseline - frame.height * height) * rows)
                                let up = (frame.baseline - (Double(y) + 0.5) / rows) / frame.height
                                let sound = ramp.color(x: Int(up * 1000), y: 4)
                                let seen = picture.color(x: picture.width / 2, y: y)
                                // Between the rainbow's blue and its cyan, SwiftUI's
                                // gradient has less than no red. Laid over the floor
                                // in part, it takes away the 7.7 of 255 of red that
                                // should be left of it.
                                let isShort =
                                    name == "shapes" && look == .tinted && colors == .rainbow
                                for i in 0..<3 {
                                    XCTAssertEqual(
                                        Float(seen[i]),
                                        plane[i] + (Float(sound[i]) - plane[i]) * share,
                                        accuracy: isShort && i == 0 ? 8 : 3,
                                        "\(name), \(place), \(look), \(colors), channel \(i), \(height) up"
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }

        // MARK: What moves and what stays

        /// `history` as each renderer draws it, over the panel's colour.
        private func drawn(
            _ history: SpectrumHistory, look: RidgeLook = .outlines, scale: Int = 2
        ) throws -> [(name: String, picture: Picture)] {
            let drawing = RidgeDrawing(
                history: history, reduceMotion: false, scale: .call, colors: .signal, look: look)
            return [
                ("shapes", try Picture(shapes: drawing, size: Self.size, scale: scale)),
                (
                    "gpu",
                    try Picture(
                        gpu: drawing, size: Self.size, scale: scale, program: program())
                ),
            ]
        }

        /// `level` in the bins `loud`, and `quiet` in the others.
        private func bins(_ loud: ClosedRange<Int>, at level: Float, over quiet: Float) -> [Float] {
            (0..<256).map { loud.contains($0) ? level : quiet }
        }

        /// Two narrow tones, followed from the front to the back. Halfway up,
        /// their outer sides stay at the same part of the ridge's width.
        func testARidgeKeepsItsShapeAllTheWayBack() throws {
            let tones = (0..<256).map { [100, 160].contains($0) ? Float(-20) : -120 }
            var atTheFront: [String: SIMD2<Double>] = [:]
            for age in 0..<30 {
                var history = SpectrumHistory(framesPerSecond: 10)
                history.append([tones], isTransmit: false, elapsed: 0)
                // Then silence, so that the live line is out of the way.
                history.append([[]], isTransmit: false, elapsed: 0)
                history.append([], isTransmit: false, elapsed: Double(age) / 10)
                let depth = Double(age) / 30
                let frame = RidgeGeometry.frame(depth: depth)
                for (name, picture) in try drawn(history) {
                    let row = Int(
                        (frame.baseline - frame.height / 2) * Double(picture.height))
                    let lit = picture.colorfulColumns(inRow: row)
                    let left = Double(try XCTUnwrap(lit.first, "\(name), age \(age)"))
                    let right = Double(try XCTUnwrap(lit.last))
                    let width = Double(picture.width) * frame.width
                    let start = Double(picture.width) * frame.left
                    let sides = SIMD2(left - start, right + 1 - start) / width
                    let front = atTheFront[name] ?? sides
                    atTheFront[name] = front
                    for i in 0..<2 {
                        XCTAssertEqual(
                            sides[i], front[i], accuracy: 2 / width, "\(name), age \(age)")
                    }
                }
            }
        }

        /// Nothing at all, not even a faint line: many of them would be seen
        /// moving back.
        func testSoundUnderTheFloorDrawsNoPixel() throws {
            for (what, level) in [("none", nil), ("floor", -50), ("under", Float(-90))] {
                let bins = level.map { [Float](repeating: $0, count: 256) } ?? []
                for rate in [10, 62.5] {
                    let history = Self.history(framesPerSecond: rate) { _, _ in bins }
                    for (scale, look) in [(1, RidgeLook.outlines), (2, .outlines)]
                        + RidgeLook.allCases.dropFirst().map({ (2, $0) })
                    {
                        for (name, picture) in try drawn(history, look: look, scale: scale) {
                            XCTAssertEqual(
                                picture.distinctColors, 1,
                                "\(what), \(name), \(look), \(scale)x, \(rate)")
                        }
                    }
                }
            }
        }

        func testOneLoudBinDrawsALineOnlyAroundItself() throws {
            var history = SpectrumHistory()
            history.append(
                [bins(100...100, at: -35, over: -50)], isTransmit: false, elapsed: 0)
            // Bin 100 is in the 38th of the 96 groups.
            for (name, picture) in try drawn(history) {
                let step = Double(picture.width) / 95
                let columns = picture.changedColumns
                XCTAssertFalse(columns.isEmpty, name)
                XCTAssertGreaterThan(Double(try XCTUnwrap(columns.first)), 36 * step - 3, name)
                XCTAssertLessThan(Double(try XCTUnwrap(columns.last)), 38 * step + 3, name)
            }
        }

        /// Sound hovering at the floor fades in and out: a line gets stronger
        /// with its height, up to 6 % of the scale's, and no stronger after.
        func testALineFadesInOverTheLowestPartOfTheScale() throws {
            var strengths: [String: [Int]] = [:]
            for percent: Float in [0.5, 2.5, 4, 8, 12] {
                var history = SpectrumHistory()
                history.append(
                    [[Float](repeating: -50 + 30 * percent / 100, count: 256)],
                    isTransmit: false, elapsed: 0)
                for (name, picture) in try drawn(history) {
                    strengths[name, default: []].append(picture.brightestGreen)
                }
            }
            let panel = Int((RidgePalette.panelRGB.y * 255).rounded())
            for (name, seen) in strengths {
                XCTAssertEqual(seen, seen.sorted(), name)
                XCTAssertLessThan(seen[0] - panel, 8, "\(name) \(seen)")
                XCTAssertGreaterThan(seen[1] - panel, 5, "\(name) \(seen)")
                XCTAssertGreaterThan(seen[2] - seen[1], 5, "\(name) \(seen)")
                XCTAssertGreaterThan(seen[3] - seen[2], 10, "\(name) \(seen)")
                XCTAssertGreaterThan(seen[3], 95, "\(name) \(seen)")
            }
        }

        /// The whole graph with the shapes: panel, floor, ridges and labels.
        private func page(
            _ history: SpectrumHistory, _ scheme: ColorScheme, _ colors: RidgeColors = .signal
        ) throws -> Picture {
            try Picture(
                of: SpectrumRidges(
                    history: history, topHz: 7900, scale: .call, colors: colors
                )
                .environment(\.ridgeRenderer, .shapes)
                .environment(\.colorScheme, scheme), size: Self.size)
        }

        /// In silence nothing moves, whoever is silent and however far the
        /// lines have got.
        func testAReadingAtSilenceChangesNoPixel() throws {
            var history = Self.history { _, _ in [] }
            let before = try page(history, .dark)
            XCTAssertGreaterThan(before.distinctColors, 20, "the labels are there")
            for (bins, isTransmit) in [([], false), ([Float](repeating: -50, count: 256), true)] {
                for _ in 0..<2 {
                    history.append([bins], isTransmit: isTransmit, elapsed: 0.034)
                    XCTAssertEqual(try page(history, .dark).changes(from: before), "")
                }
            }
        }

        /// Nothing is written among the ridges, where loud sound would cover
        /// it: in silence, all beside the back row is bare panel.
        func testNothingIsWrittenBesideTheBackRow() throws {
            let picture = try page(SpectrumHistory(), .dark)
            let back = RidgeGeometry.frame(depth: 1)
            let right = Int((back.left + back.width) * Double(picture.width)) + 4
            var colors: Set<[UInt8]> = []
            for y in (picture.height / 6)..<Int(back.baseline * Double(picture.height)) {
                for x in right..<picture.width { colors.insert(picture.color(x: x, y: y)) }
            }
            XCTAssertEqual(colors, [[30, 31, 34]])
        }

        /// The graph is dark on every page, its legend and labels included.
        func testTheGraphIsTheSameOnALightAndADarkPage() throws {
            for colors in RidgeColors.allCases {
                let light = try page(ShotCatalog.spectrumHistory, .light, colors)
                let dark = try page(ShotCatalog.spectrumHistory, .dark, colors)
                XCTAssertEqual(light.changes(from: dark), "", colors.rawValue)
            }
        }

        // MARK: What goes to the GPU

        private func texture(_ program: RidgeProgram) throws -> MTLTexture {
            try Picture.target(on: program.device, width: 200, height: 100)
        }

        /// A ridge is sent once, however often it is drawn on its way back.
        func testEachRidgeIsSentOnce() throws {
            let program = try program()
            let painter = RidgePainter(program: program)
            let target = try texture(program)
            var history = SpectrumHistory()
            var made = 0
            for poll in 0..<300 {
                let frames = (0..<(poll % 3 + 1)).map { n in
                    (0..<256).map { -Float(($0 * 7 + (made + n) * 13) % 119) }
                }
                made += frames.count
                history.append(frames, isTransmit: false, elapsed: 1.0 / 30)
                let commands = try painter.encode(
                    RidgeDrawing(
                        history: history, reduceMotion: false, scale: .call, colors: .signal),
                    into: target, scale: 1)
                commands.commit()
                commands.waitUntilCompleted()
                XCTAssertNil(commands.error)
            }
            XCTAssertEqual(made, 600)
            XCTAssertEqual(painter.uploads, made)
        }

        /// A painter that has drawn a call for more than two minutes, going
        /// round its slots several times and past the turn of its clock, still
        /// draws what a new one draws.
        func testALongCallIsDrawnLikeANewOne() throws {
            let program = try program()
            let painter = RidgePainter(program: program)
            let target = try texture(program)
            var history = SpectrumHistory()
            for poll in 0..<4200 {
                let frames = (0..<2).map { n in
                    (0..<256).map { -Float(($0 / 8 * 31 + (poll * 2 + n) * 5) % 80) }
                }
                history.append(
                    frames, isTransmit: poll / 40 % 2 == 1, elapsed: 2 / 62.5)
                // Drawn now and then. Around the turns at 64 and 128 seconds,
                // which the last second and a half before them take in, and at
                // the end, it is compared as well.
                let near = [64.0, 128].contains { abs(history.now - $0 - 1) < 0.02 }
                guard poll % 40 == 0 || near || poll == 4199 else { continue }
                let drawing = RidgeDrawing(
                    history: history, reduceMotion: false, scale: .call, colors: .signal)
                let commands = try painter.encode(drawing, into: target, scale: 1)
                commands.commit()
                commands.waitUntilCompleted()
                guard near || poll == 4199 else { continue }
                // The same sound on a clock that has just started.
                var short = SpectrumHistory()
                for ridge in history.ridges {
                    short.append([ridge.bins], isTransmit: ridge.isTransmit, elapsed: 1 / 62.5)
                }
                var fresh = drawing
                fresh.history = short
                let shown = try Picture(of: target, over: RidgePalette.panelRGB)
                let alone = try Picture(
                    gpu: fresh, size: CGSize(width: 200, height: 100), scale: 1, program: program)
                XCTAssertGreaterThan(shown.distinctColors, 20)
                XCTAssertLessThan(
                    shown.meanDifference(from: alone).max(), 0.2, "\(history.now) s")
            }
        }

        /// More frames than the time since the last poll has room for all stand
        /// at the front, just before the turn of the clock and just after it.
        func testLinesThatComeEarlyAtTheTurnOfTheClockStandAtTheFront() throws {
            let program = try program()
            func picture(at time: Double) throws -> Picture {
                var history = SpectrumHistory()
                history.append([[]], isTransmit: false, elapsed: time)
                let loud = [Float](repeating: -35, count: 256)
                history.append(
                    Array(repeating: loud, count: 8), isTransmit: false, elapsed: 0)
                XCTAssertEqual(
                    try XCTUnwrap(history.ridges.last).time, history.now, accuracy: 1e-9)
                return try Picture(
                    gpu: RidgeDrawing(
                        history: history, reduceMotion: false, scale: .call, colors: .signal),
                    size: Self.size, scale: 1, program: program)
            }
            for time in [63.99, 64.01] {
                XCTAssertEqual(try picture(at: time).changes(from: picture(at: 10)), "")
            }
        }

        /// With Reduce Motion the clock goes in steps, and a line up to a
        /// rounding error later than the step counts as there. So the line can
        /// be past the turn of the clock while the step is a hair before it.
        ///
        /// A 4-second history has such a step at 64 seconds. The 3 and 6 the
        /// settings offer land on the turn or just after it.
        func testALineJustPastTheTurnStandsAtTheFrontOfAStepJustBeforeIt() throws {
            let program = try program()
            func picture(at time: Double) throws -> Picture {
                var history = SpectrumHistory(seconds: 4)
                history.append([[]], isTransmit: false, elapsed: time - 4)
                history.append(
                    [[Float](repeating: -35, count: 256)], isTransmit: false,
                    elapsed: 4 + 2e-7)
                history.append([], isTransmit: false, elapsed: 4.0 / 30)
                let moment = RidgeMoment(history, reduceMotion: true)
                let line = try XCTUnwrap(history.ridges[moment.shown].last)
                XCTAssertGreaterThan(line.time, time)
                if time > 63 { XCTAssertLessThan(moment.now, 64) }
                return try Picture(
                    gpu: RidgeDrawing(
                        history: history, reduceMotion: true, scale: .call, colors: .signal),
                    size: Self.size, scale: 1, program: program)
            }
            XCTAssertEqual(try picture(at: 64).changes(from: picture(at: 14)), "")
        }

        // MARK: All the lines

        /// The GPU draws every line of a full history, each in the place its
        /// age gives it: one loud line at a time among silent ones.
        func testEveryLineOfAFullHistoryIsDrawnInItsPlace() throws {
            let program = try program()
            for (seconds, rate) in [(3.0, 62.5), (6, 62.5), (3, 31.25), (6, 31.25)] {
                let count = Int(seconds * rate)
                for loud in stride(from: 2, to: count - 1, by: count / 9) {
                    var history = SpectrumHistory(seconds: seconds, framesPerSecond: rate)
                    for line in 0..<count {
                        history.append(
                            [line == loud ? [Float](repeating: -35, count: 256) : []],
                            isTransmit: false, elapsed: 1 / rate)
                    }
                    let picture = try Picture(
                        gpu: RidgeDrawing(
                            history: history, reduceMotion: false, scale: .call, colors: .signal),
                        size: Self.size, scale: 2, program: program)
                    let age = Double(count - 1 - loud) / rate
                    let frame = RidgeGeometry.frame(depth: age / seconds)
                    let rows = (0..<picture.height).filter {
                        !picture.colorfulColumns(inRow: $0).isEmpty
                    }
                    let middle = Double(rows.reduce(0, +)) / Double(max(1, rows.count)) + 0.5
                    XCTAssertEqual(
                        middle, (frame.baseline - frame.height / 2) * Double(picture.height),
                        accuracy: 0.75, "\(seconds) s at \(rate), line \(loud) of \(count)")
                }
            }
        }

        /// The lines stand less than half a point apart and never stop moving.
        /// Their pattern must not flicker: a sound that never changes makes a
        /// landscape that stands still, over ten frames in a row.
        func testASteadySoundsLandscapeDoesNotShimmer() throws {
            let bins = (0..<256).map { -48 + 26 * abs(sin(Float($0) / 21)) }
            // The limits are about twice the most measured here, at either
            // length and scale: 0.32 of 255 with 62.5 lines a second, and 0.45
            // with 31.25. Lines farther apart show their steps a little more.
            for (rate, seconds, limit) in [
                (62.5, 3.0, 0.6), (62.5, 6, 0.6), (31.25, 3, 0.9), (31.25, 6, 0.9),
            ] {
                try checkShimmer(
                    of: bins, rate: rate, seconds: seconds, size: Self.size, on: .call,
                    limit: limit)
            }
        }

        /// The same for the mic analyzer's graph, which is taller and has its
        /// own scale. It changes more, at most 2.80 when measured: there are
        /// gaps between its lines, and they are seen to move where the tones'
        /// steep sides are.
        func testASteadyMicrophonesLandscapeDoesNotShimmer() throws {
            let bins = try XCTUnwrap(ShotCatalog.micHistory.live).bins
            try checkShimmer(
                of: bins, rate: 31.25, seconds: 3, size: CGSize(width: 448, height: 436),
                on: .microphone, limit: 4)
        }

        /// How much the picture of a sound that stays `bins` changes from one
        /// frame to the next, on average over all its pixels.
        private func checkShimmer(
            of bins: [Float], rate: Double, seconds: Double, size: CGSize,
            on ridgeScale: RidgeScale, limit: Double
        ) throws {
            let program = try program()
            for scale in [1, 2] {
                XCTAssertLessThan(
                    try RidgeShimmer.most(
                        of: bins, rate: rate, seconds: seconds, size: size, on: ridgeScale,
                        camera: .standard, scale: scale, program: program),
                    limit, "\(rate)/s, \(seconds) s, \(scale)x")
            }
        }

        /// What the lines take of the GPU's memory, at the most.
        func testTheLinesTakeLittleMemory() throws {
            let program = try program()
            for (seconds, most) in [(3.0, 130_000), (6, 200_000)] {
                let painter = RidgePainter(program: program)
                let history = ShotCatalog.spectrumHistory(framesPerSecond: 62.5, seconds: seconds)
                let commands = try painter.encode(
                    RidgeDrawing(
                        history: history, reduceMotion: false, scale: .call, colors: .signal),
                    into: texture(program), scale: 1)
                commands.commit()
                commands.waitUntilCompleted()
                print("ridge store, \(seconds) s: \(painter.storeBytes) bytes")
                XCTAssertGreaterThan(painter.storeBytes, 100_000 / 2)
                XCTAssertLessThan(painter.storeBytes, most)
            }
        }

        /// Ridge numbers start from 0 again after a clear, and frames that
        /// read the old ridges may still be waiting. Neither may mix up the
        /// two: every frame shows the history it was made from.
        func testClearingWhileFramesWaitMixesNothingUp() throws {
            let program = try program()
            let painter = RidgePainter(program: program)
            func drawing(_ level: Float) -> RidgeDrawing {
                var history = SpectrumHistory()
                for _ in 0..<200 {
                    history.append(
                        [[Float](repeating: level, count: 256)], isTransmit: false,
                        elapsed: 0.016)
                }
                return RidgeDrawing(
                    history: history, reduceMotion: false, scale: .call, colors: .signal)
            }
            // More at once than the surface allows, so slots run out too.
            var frames: [(level: Float, target: MTLTexture, commands: MTLCommandBuffer)] = []
            for level: Float in [-45, -40, -35, -30, -25, -21] {
                let target = try texture(program)
                let commands = try painter.encode(drawing(level), into: target, scale: 1)
                frames.append((level, target, commands))
            }
            for frame in frames { frame.commands.commit() }
            for (level, target, commands) in frames {
                commands.waitUntilCompleted()
                let alone = try Picture(
                    gpu: drawing(level), size: CGSize(width: 200, height: 100), scale: 1,
                    program: program)
                let shown = try Picture(of: target, over: RidgePalette.panelRGB)
                XCTAssertEqual(shown.pixels, alone.pixels, "\(level) dB")
            }
        }

        func testAnEmptyHistoryLeavesTheLayerClear() throws {
            let program = try program()
            let empty = RidgeDrawing(
                history: SpectrumHistory(), reduceMotion: false, scale: .call, colors: .signal)
            let picture = try Picture(
                gpu: empty, size: CGSize(width: 200, height: 100), scale: 1, program: program)
            XCTAssertEqual(picture.distinctColors, 1)
        }

        // MARK: When it draws

        /// A driver for a graph that can be seen, and draws when it wants to.
        private func driver(
            _ screen: Screen? = nil, _ failed: @escaping @MainActor (Error) -> Void = { _ in }
        ) throws -> RidgeSurfaceDriver {
            try self.driver(screen, lost: { error, _ in failed(error) })
        }

        private func driver(
            _ screen: Screen?, lost: @escaping @MainActor (Error, RidgeLoss) -> Void
        ) throws -> RidgeSurfaceDriver {
            let driver = try RidgeSurfaceDriver(
                layer: CAMetalLayer(), program: program(),
                hooks: (screen ?? Screen()).hooks, failed: lost)
            driver.redraw = { [weak driver] in driver?.drawIfDue(isVisible: true) }
            return driver
        }

        private static let small = CGSize(width: 200, height: 100)

        /// Wait for `done`, for at most `seconds`.
        private func wait(
            _ seconds: Double = 2, until done: @escaping @MainActor () -> Bool
        ) async {
            let end = Date().addingTimeInterval(seconds)
            while !done(), Date() < end { try? await Task.sleep(nanoseconds: 5_000_000) }
        }

        /// Give something that should not happen time to happen.
        private func pause(_ milliseconds: Double) async {
            await wait(milliseconds / 1000) { false }
        }

        private func speech(_ readings: Int = 0) -> RidgeDrawing {
            var history = ShotCatalog.spectrumHistory
            for _ in 0..<readings { ShotCatalog.appendLoudReading(to: &history) }
            return RidgeDrawing(
                history: history, reduceMotion: false, scale: .call, colors: .signal)
        }

        private func waitForGPU(_ driver: RidgeSurfaceDriver) {
            let end = Date().addingTimeInterval(10)
            while driver.painter.framesInFlight > 0, Date() < end { usleep(500) }
            XCTAssertEqual(driver.painter.framesInFlight, 0)
        }

        func testItDrawsOnceForEachChange() throws {
            let screen = Screen()
            let driver = try driver(screen)
            let size = Self.small
            driver.show(speech(), isVisible: true)
            XCTAssertEqual(screen.frames, 0, "no size yet")
            driver.fit(.zero, scale: 2, isVisible: true)
            XCTAssertEqual(screen.frames, 0, "nothing to draw into")

            var expected = 0
            func check(_ what: String, line: UInt = #line, _ change: () -> Void) {
                change()
                expected += 1
                XCTAssertEqual(screen.frames, expected, what, line: line)
                waitForGPU(driver)
                change()
                XCTAssertEqual(screen.frames, expected, "\(what), again", line: line)
            }
            check("size") { driver.fit(size, scale: 2, isVisible: true) }
            check("scale factor") { driver.fit(size, scale: 1, isVisible: true) }
            XCTAssertEqual(driver.layer.drawableSize, size)
            check("reading") { driver.show(speech(1), isVisible: true) }
            var new = speech(1)
            new.colors = .rainbow
            check("colours") { driver.show(new, isVisible: true) }
            new.scale = RidgeScale(floor: -80, top: -20)
            check("floor") { driver.show(new, isVisible: true) }
            new.history = SpectrumHistory()
            check("cleared") { driver.show(new, isVisible: true) }
            XCTAssertFalse(driver.layer.isOpaque)
        }

        /// The look can be changed while a graph is open and nothing is heard.
        /// The new one is drawn at once, together with the rest of the window,
        /// at the usual angle and at another.
        func testChangingTheLookRedrawsAnOpenGraph() throws {
            for camera in [RidgeCamera.standard, RidgeCamera(elevation: 50, turn: 10)] {
                let screen = Screen()
                let driver = try driver(screen)
                var drawing = speech()
                drawing.camera = camera
                driver.fit(Self.small, scale: 1, isVisible: true)
                driver.show(drawing, isVisible: true)
                waitForGPU(driver)
                XCTAssertEqual(screen.frames, 1)
                for look in RidgeLook.allCases.dropFirst() {
                    let before = drawing
                    drawing.look = look
                    XCTAssertNotEqual(drawing, before)
                    XCTAssertTrue(drawing.looksDifferent(from: before))
                    let (frames, waits) = (screen.frames, screen.waits)
                    driver.show(drawing, isVisible: true)
                    XCTAssertEqual(screen.frames, frames + 1, "\(look)")
                    XCTAssertEqual(screen.waits, waits + 1, "\(look), with the window")
                    waitForGPU(driver)
                    driver.show(drawing, isVisible: true)
                    XCTAssertEqual(screen.frames, frames + 1, "\(look), again")
                }
            }
        }

        /// Nothing while nobody can see it, and the newest change once they
        /// can.
        func testItDrawsNothingUnseen() throws {
            let driver = try driver()
            driver.fit(Self.small, scale: 1, isVisible: false)
            driver.show(speech(1), isVisible: false)
            driver.show(speech(2), isVisible: false)
            XCTAssertEqual(driver.painter.uploads, 0)
            driver.drawIfDue(isVisible: true)
            XCTAssertEqual(driver.painter.uploads, speech(2).history.ridges.count)
        }

        /// The GPU may catch up between the driver finding it behind and the
        /// driver asking to be told. It is told at once then, not never.
        func testAskingAfterTheGPUCaughtUpAnswersAtOnce() throws {
            let program = try program()
            let painter = RidgePainter(program: program)
            for _ in 0..<2 {
                let commands = try painter.encode(speech(), into: texture(program), scale: 1)
                commands.commit()
                commands.waitUntilCompleted()
            }
            let end = Date().addingTimeInterval(10)
            while painter.framesInFlight > 0, Date() < end { usleep(500) }
            let answered = Tries()
            painter.whenCaughtUp { answered.add(isMain: true) }
            XCTAssertEqual(answered.all, [true])
        }

        /// A change that comes while the GPU is behind is drawn when it has
        /// caught up, even if no other change follows.
        func testAChangeHeldBackIsDrawnLater() async throws {
            let screen = Screen()
            let driver = try driver(screen)
            driver.show(speech(), isVisible: true)
            driver.fit(Self.small, scale: 1, isVisible: true)
            waitForGPU(driver)
            XCTAssertEqual(screen.frames, 1)

            // From here on no frame finishes until `gate` opens.
            let gate = try XCTUnwrap(driver.painter.program.device.makeSharedEvent())
            defer { gate.signaledValue = 1 }
            screen.gate = gate
            for readings in 1...4 { driver.show(speech(readings), isVisible: true) }
            XCTAssertEqual(screen.frames, 3, "the other two are held back")
            XCTAssertEqual(driver.painter.framesInFlight, 2)
            gate.signaledValue = 1
            await wait { screen.frames > 3 }
            waitForGPU(driver)
            await pause(20)
            XCTAssertEqual(screen.frames, 4, "and drawn as one")
        }

        // MARK: When the screen has no room for a frame

        /// A frame can be finished and still wait for the screen to show it.
        /// A third would find no drawable free, and asking for one would hold
        /// up the main thread.
        func testItWaitsForFramesToBeShown() async throws {
            let screen = Screen()
            screen.shows = false
            let driver = try driver(screen)
            driver.fit(Self.small, scale: 1, isVisible: true)
            for readings in 0...3 {
                driver.show(speech(readings), isVisible: true)
                waitForGPU(driver)
            }
            XCTAssertEqual(screen.asked, 2)

            let uploads = driver.painter.uploads
            screen.showOldest()
            await wait { screen.asked > 2 }
            await pause(20)
            XCTAssertEqual(screen.asked, 3, "the two that were held back are drawn as one")
            XCTAssertEqual(
                driver.painter.uploads - uploads, 2, "and it is the newest: it has both new lines")
        }

        /// A window that is closed or covered may never show its frames, and
        /// then nothing says so.
        func testFramesThatAreNeverShownDoNotStopIt() async throws {
            let screen = Screen()
            screen.shows = false
            let driver = try driver(screen)
            driver.fit(Self.small, scale: 1, isVisible: true)
            for readings in 0...2 { driver.show(speech(readings), isVisible: true) }
            XCTAssertEqual(screen.asked, 2)
            await wait { screen.asked > 2 }
            XCTAssertEqual(screen.asked, 3)
        }

        func testNoDrawableIsTriedAgain() async throws {
            let screen = Screen()
            var errors = 0
            let driver = try driver(screen) { _ in errors += 1 }
            driver.fit(Self.small, scale: 1, isVisible: true)
            // Twice in a row is no reason to give up, however often it comes.
            for round in 1...3 {
                screen.refusals = 2
                driver.show(speech(round), isVisible: true)
                XCTAssertEqual(screen.frames, round - 1)
                await wait { screen.frames == round }
                XCTAssertEqual(screen.frames, round)
                waitForGPU(driver)
            }
            XCTAssertEqual(errors, 0)
        }

        func testGivingNoDrawableForGoodIsAnError() async throws {
            let screen = Screen()
            screen.refusals = .max
            var errors: [Error] = []
            let driver = try driver(screen) { errors.append($0) }
            driver.fit(Self.small, scale: 1, isVisible: true)
            driver.show(speech(), isVisible: true)
            await wait { !errors.isEmpty }
            guard case RidgeProgram.Failure.noDrawable? = errors.first else {
                return XCTFail("\(errors)")
            }
            driver.show(speech(1), isVisible: true)
            await pause(100)
            XCTAssertEqual(errors.count, 1)
            XCTAssertEqual(screen.asked, 3)
        }

        /// A view that is put in its window, sized and laid out asks three
        /// times in one go. That is one moment without a drawable, not three.
        func testAskingAgainAtOnceIsNotAnotherMiss() async throws {
            let screen = Screen()
            screen.refusals = 1
            var errors = 0
            let driver = try driver(screen) { _ in errors += 1 }
            driver.show(speech(), isVisible: true)
            driver.fit(Self.small, scale: 1, isVisible: true)
            driver.fit(Self.small, scale: 2, isVisible: true)
            driver.drawIfDue(isVisible: true)
            driver.show(speech(1), isVisible: true)
            XCTAssertEqual(screen.asked, 1, "the others wait for the retry")
            await wait { screen.frames > 0 }
            XCTAssertEqual(screen.asked, 2, "and it draws them all as one")
            XCTAssertEqual(screen.frames, 1)
            XCTAssertEqual(errors, 0)
        }

        /// Misses from before the graph was hidden say nothing about now.
        func testHidingTheGraphForgetsItsMisses() async throws {
            let screen = Screen()
            screen.refusals = 3
            var errors = 0
            var retries = 0
            let driver = try driver(screen) { _ in errors += 1 }
            driver.redraw = { [weak driver] in
                retries += 1
                // The second one is due once the graph is hidden.
                if retries != 2 { driver?.drawIfDue(isVisible: true) }
            }
            driver.fit(Self.small, scale: 1, isVisible: true)
            driver.show(speech(), isVisible: true)
            await wait { screen.asked == 2 }
            driver.drawIfDue(isVisible: false)
            driver.drawIfDue(isVisible: true)
            XCTAssertEqual(screen.asked, 3, "a graph that is back asks at once")
            retries = 2
            await wait { screen.frames > 0 || errors > 0 }
            XCTAssertEqual(errors, 0)
            XCTAssertEqual(screen.frames, 1)
        }

        /// Waiting for a drawable holds up the main thread, push-to-talk
        /// included, so one long wait for nothing is enough.
        func testOneLongWaitForNoDrawableIsAnError() async throws {
            let screen = Screen()
            screen.time = 100
            screen.refusals = 1
            screen.refusalTakes = 0.5
            var errors: [Error] = []
            let driver = try driver(screen) { errors.append($0) }
            driver.fit(Self.small, scale: 1, isVisible: true)
            driver.show(speech(), isVisible: true)
            await wait { !errors.isEmpty || screen.asked > 1 }
            driver.show(speech(1), isVisible: true)
            await pause(100)
            XCTAssertEqual(screen.asked, 1, "never asked again")
            XCTAssertEqual(errors.count, 1)
            guard case RidgeProgram.Failure.noDrawable? = errors.first else {
                return XCTFail("\(errors)")
            }
        }

        /// Shorter waits count like misses that take no time.
        func testShorterWaitsForNoDrawableAreTriedAgain() async throws {
            let screen = Screen()
            screen.time = 100
            screen.refusals = 2
            screen.refusalTakes = 0.4
            var errors = 0
            let driver = try driver(screen) { _ in errors += 1 }
            driver.fit(Self.small, scale: 1, isVisible: true)
            driver.show(speech(), isVisible: true)
            await wait { screen.frames > 0 }
            XCTAssertEqual(screen.frames, 1)
            XCTAssertEqual(errors, 0)
        }

        /// A frame that must appear together with the window waits for the
        /// GPU on the main thread too.
        func testOneLongWaitForTheGPUIsAnError() async throws {
            let screen = Screen()
            screen.time = 100
            screen.schedulingTakes = 0.5
            var errors: [Error] = []
            let driver = try driver(screen) { errors.append($0) }
            driver.fit(Self.small, scale: 1, isVisible: true)
            driver.show(speech(), isVisible: true)
            await wait(0.5) { !errors.isEmpty }
            driver.show(speech(1), isVisible: true)
            await pause(100)
            XCTAssertEqual(screen.frames, 1, "nothing is drawn after it")
            XCTAssertEqual(errors.count, 1)
            guard case RidgeProgram.Failure.slowToSchedule? = errors.first else {
                return XCTFail("\(errors)")
            }
        }

        func testShorterWaitsForTheGPUAreNoError() async throws {
            let screen = Screen()
            screen.time = 100
            screen.schedulingTakes = 0.4
            var errors = 0
            let driver = try driver(screen) { _ in errors += 1 }
            for (round, width) in [200.0, 210, 220, 230].enumerated() {
                // Each new size is another such frame.
                driver.fit(CGSize(width: width, height: 100), scale: 1, isVisible: true)
                driver.show(speech(round), isVisible: true)
                waitForGPU(driver)
            }
            await pause(50)
            XCTAssertGreaterThanOrEqual(screen.waits, 4)
            XCTAssertEqual(errors, 0)
        }

        /// Larger than a texture can be, so the GPU will never draw it.
        func testAGraphTooLargeForTheGPUIsAnError() async throws {
            let screen = Screen()
            var errors: [Error] = []
            let driver = try driver(screen) { errors.append($0) }
            driver.show(speech(), isVisible: true)
            driver.fit(CGSize(width: 16385, height: 10), scale: 1, isVisible: true)
            await wait { !errors.isEmpty }
            guard case RidgeProgram.Failure.tooLarge? = errors.first else {
                return XCTFail("\(errors)")
            }
            XCTAssertEqual(screen.asked, 0)
        }

        // MARK: When the GPU fails

        /// The error of a real, finished frame, so this covers the way from
        /// Metal to the driver too.
        func testAFailedFrameIsReportedOnceAndStopsTheDrawing() async throws {
            let screen = Screen()
            screen.fault.error = MTLCommandBufferError(.timeout)
            var errors = 0
            let driver = try driver(screen) { _ in errors += 1 }
            driver.fit(Self.small, scale: 1, isVisible: true)
            driver.show(speech(), isVisible: true)
            driver.show(speech(1), isVisible: true)
            await wait { errors > 0 }
            await pause(20)
            XCTAssertEqual(errors, 1)
            let frames = screen.frames
            driver.show(speech(2), isVisible: true)
            XCTAssertEqual(screen.frames, frames)
        }

        private func turned(_ readings: Int = 0) -> RidgeDrawing {
            var drawing = speech(readings)
            drawing.camera = RidgeCamera(elevation: 50, turn: 10)
            return drawing
        }

        /// Two turned frames are on their way together, and both fail. The graph
        /// is at the usual angle again when that is heard. A frame counts by how
        /// it was drawn, so this is one loss, and it is not the GPU.
        func testATurnedFrameThatFailsLateDoesNotCostTheGPU() async throws {
            let screen = Screen()
            var losses: [RidgeLoss] = []
            let driver = try driver(screen, lost: { losses.append($1) })
            driver.fit(Self.small, scale: 1, isVisible: true)
            driver.show(turned(0), isVisible: true)
            waitForGPU(driver)
            await pause(20)

            let gate = try XCTUnwrap(driver.painter.program.device.makeSharedEvent())
            defer { gate.signaledValue = 1 }
            screen.gate = gate
            screen.fault.fail(2, with: MTLCommandBufferError(.timeout))
            driver.show(turned(1), isVisible: true)
            driver.show(turned(2), isVisible: true)
            XCTAssertEqual(driver.painter.framesInFlight, 2)
            screen.gate = nil
            gate.signaledValue = 1
            // This holds the main thread, so the driver hears of neither yet.
            waitForGPU(driver)
            driver.show(speech(2), isVisible: true)
            XCTAssertEqual(screen.frames, 4)
            XCTAssertEqual(losses, [])

            await wait { !losses.isEmpty }
            await pause(50)
            XCTAssertEqual(losses, [.turning])
            driver.show(turned(2), isVisible: true)
            XCTAssertEqual(screen.frames, 4, "nothing turned is drawn any more")
            driver.show(speech(3), isVisible: true)
            waitForGPU(driver)
            XCTAssertEqual(screen.frames, 5, "the usual angle is")

            // And a failure there is still the end of it.
            screen.fault.fail(1, with: MTLCommandBufferError(.timeout))
            driver.show(speech(4), isVisible: true)
            await wait { losses.count > 1 }
            XCTAssertEqual(losses, [.turning, .gpu])
            driver.show(speech(5), isVisible: true)
            driver.show(turned(5), isVisible: true)
            XCTAssertEqual(screen.frames, 6)
        }

        /// The other way round: a frame at the usual angle fails when the graph
        /// has been turned since. That is the GPU's failure.
        func testAUsualFrameThatFailsLateCostsTheGPU() async throws {
            let screen = Screen()
            var losses: [RidgeLoss] = []
            let driver = try driver(screen, lost: { losses.append($1) })
            driver.fit(Self.small, scale: 1, isVisible: true)
            screen.fault.fail(1, with: MTLCommandBufferError(.timeout))
            driver.show(speech(), isVisible: true)
            waitForGPU(driver)
            driver.show(turned(), isVisible: true)
            XCTAssertEqual(screen.frames, 2)
            XCTAssertEqual(losses, [])
            await wait { !losses.isEmpty }
            XCTAssertEqual(losses, [.gpu])
        }

        /// A long wait holds up push-to-talk. The usual angle's next frame would
        /// be waited for too, so it is not tried: one long wait is all there is.
        func testASlowTurnedFrameIsTheOnlyLongWait() async throws {
            let screen = Screen()
            screen.time = 100
            screen.schedulingTakes = 0.5
            var losses: [RidgeLoss] = []
            let driver = try driver(screen, lost: { losses.append($1) })
            driver.fit(Self.small, scale: 1, isVisible: true)
            driver.show(turned(), isVisible: true)
            XCTAssertEqual(screen.waits, 1)
            // The usual angle, both before and after the loss is heard of.
            driver.show(speech(1), isVisible: true)
            await wait { !losses.isEmpty }
            driver.show(speech(2), isVisible: true)
            await pause(50)
            XCTAssertEqual(screen.waits, 1)
            XCTAssertEqual(screen.frames, 1)
            XCTAssertEqual(losses, [.gpu])
        }

        /// What a failure costs when no finished frame reports it. None of these
        /// is about the angle, so each costs the GPU.
        func testWhatEachFailureCosts() async throws {
            func loss(
                _ drawing: RidgeDrawing, width: Double = 200, _ prepare: (Screen) -> Void
            ) async throws -> [RidgeLoss] {
                let screen = Screen()
                screen.time = 100
                prepare(screen)
                var losses: [RidgeLoss] = []
                let driver = try driver(screen, lost: { losses.append($1) })
                driver.show(drawing, isVisible: true)
                driver.fit(CGSize(width: width, height: 100), scale: 1, isVisible: true)
                await wait { !losses.isEmpty }
                return losses
            }
            func noDrawable(_ screen: Screen) {
                screen.refusals = 1
                screen.refusalTakes = 0.5
            }
            let tooLarge = try await loss(turned(), width: 16385) { _ in }
            XCTAssertEqual(tooLarge, [.gpu], "too large at every angle")
            let refused = try await loss(turned(), noDrawable)
            XCTAssertEqual(refused, [.gpu], "no frame yet to be turned")
            let slow = try await loss(speech()) { $0.schedulingTakes = 0.5 }
            XCTAssertEqual(slow, [.gpu])
            let slowTurned = try await loss(turned()) { $0.schedulingTakes = 0.5 }
            XCTAssertEqual(slowTurned, [.gpu], "the usual angle may be as slow")
        }

        /// Asked to turn without the shader for it, the painter says so.
        func testTurningWithoutItsShaderIsAnError() throws {
            _ = try program()
            let program = try RidgeProgram(turnedSource: "this is not a shader")
            let target = try Picture.target(on: program.device, width: 200, height: 100)
            let painter = RidgePainter(program: program)
            XCTAssertThrowsError(try painter.encode(turned(), into: target, scale: 1))
            XCTAssertNoThrow(try painter.encode(speech(), into: target, scale: 1).commit())
        }

        /// The GPU may have no room for a turned view's triangles as long as its
        /// textures have no memory. Then they get some, and the frame is drawn
        /// again, even if no other change comes.
        func testRunningOutOfRoomInTheTilesIsTriedAgain() async throws {
            let program = try program()
            guard
                try RidgeTurnedTextures(device: program.device, width: 8, height: 8).isInTiles
            else { throw XCTSkip("this GPU's textures have memory anyway") }
            let screen = Screen()
            screen.fault.error = MTLCommandBufferError(.memoryless)
            var errors = 0
            let driver = try driver(screen) { _ in errors += 1 }
            driver.redraw = { [weak driver] in
                // Only the first try fails.
                screen.fault.error = nil
                driver?.drawIfDue(isVisible: true)
            }
            driver.fit(Self.small, scale: 1, isVisible: true)
            var turned = speech()
            turned.camera = RidgeCamera(elevation: 50, turn: 10)
            driver.show(turned, isVisible: true)
            XCTAssertTrue(driver.painter.drawsInTiles)
            await wait { screen.frames == 2 }
            waitForGPU(driver)
            await pause(20)
            XCTAssertEqual(screen.frames, 2, "drawn again by itself")
            XCTAssertEqual(errors, 0)
            XCTAssertNotNil(driver.painter.turnedTextures)
            XCTAssertFalse(driver.painter.drawsInTiles)

            // It stays that way when the view was back in between.
            driver.show(speech(1), isVisible: true)
            turned = speech(2)
            turned.camera = RidgeCamera(elevation: 50, turn: 10)
            driver.show(turned, isVisible: true)
            waitForGPU(driver)
            await wait { driver.painter.turnedTextures != nil }
            XCTAssertNotNil(driver.painter.turnedTextures)
            XCTAssertFalse(driver.painter.drawsInTiles)
        }

        /// Two frames may be on their way when the first one fails, and the
        /// second one, drawn before anyone knew, fails in the same way. That
        /// is not a second, worse failure: what they showed is drawn again, and
        /// then it is over.
        func testTwoFramesThatRunOutOfRoomAreBothDrawnAgain() async throws {
            let screen = Screen()
            var errors = 0
            let driver = try driver(screen) { _ in errors += 1 }
            driver.fit(Self.small, scale: 1, isVisible: true)
            driver.show(turned(0), isVisible: true)
            guard driver.painter.drawsInTiles else {
                throw XCTSkip("this GPU's textures have memory anyway")
            }
            waitForGPU(driver)
            await pause(20)

            // Neither of the next two ends before both are on their way.
            let gate = try XCTUnwrap(driver.painter.program.device.makeSharedEvent())
            defer { gate.signaledValue = 1 }
            screen.gate = gate
            screen.fault.fail(2, with: MTLCommandBufferError(.memoryless))
            driver.show(turned(1), isVisible: true)
            driver.show(turned(2), isVisible: true)
            XCTAssertEqual(driver.painter.framesInFlight, 2)
            XCTAssertEqual(screen.frames, 3)
            XCTAssertTrue(driver.painter.drawsInTiles)
            screen.gate = nil
            gate.signaledValue = 1

            await wait { screen.frames > 3 }
            await pause(200)
            waitForGPU(driver)
            // Once for both, or once for each if the first was drawn again
            // before the second one's error came.
            XCTAssertTrue((4...5).contains(screen.frames), "\(screen.frames) frames")
            XCTAssertEqual(errors, 0)
            XCTAssertNotNil(driver.painter.turnedTextures)
            XCTAssertFalse(driver.painter.drawsInTiles)
            // And it goes on drawing.
            let frames = screen.frames
            driver.show(turned(3), isVisible: true)
            await wait { screen.frames > frames }
            XCTAssertEqual(screen.frames, frames + 1)
            XCTAssertEqual(errors, 0)
        }

        /// With memory, or at the standard angle, which needs no textures, that
        /// error is one like any other.
        func testRunningOutOfRoomWithMemoryIsAnError() async throws {
            for elevation in [20.0, 50] {
                let screen = Screen()
                screen.fault.error = MTLCommandBufferError(.memoryless)
                var errors = 0
                let driver = try driver(screen) { _ in errors += 1 }
                driver.redraw = { [weak driver] in driver?.drawIfDue(isVisible: true) }
                driver.fit(Self.small, scale: 1, isVisible: true)
                var drawing = speech()
                drawing.camera = RidgeCamera(elevation: elevation)
                driver.show(drawing, isVisible: true)
                await wait { errors > 0 }
                await pause(20)
                XCTAssertEqual(errors, 1)
                XCTAssertLessThanOrEqual(screen.frames, 2)
            }
        }

        #if os(macOS)
            /// Only the iPhone refuses an app in the background. A Mac that
            /// says this has something wrong with it.
            func testBeingRefusedTheGPUIsAnErrorOnTheMac() async throws {
                let screen = Screen()
                screen.fault.error = MTLCommandBufferError(.notPermitted)
                var errors = 0
                let driver = try driver(screen) { _ in errors += 1 }
                driver.fit(Self.small, scale: 1, isVisible: true)
                driver.show(speech(), isVisible: true)
                await wait { errors > 0 }
                XCTAssertEqual(errors, 1)
            }
        #else
            /// An iPhone app that has just gone to the background is refused
            /// the GPU. That is no fault of the GPU's. The app may be back by
            /// the time the error arrives, with no other change to come.
            func testBeingRefusedInTheBackgroundIsNotAnError() async throws {
                let screen = Screen()
                screen.shows = false
                screen.fault.error = MTLCommandBufferError(.notPermitted)
                var errors = 0
                let driver = try driver(screen) { _ in errors += 1 }
                var isVisible = true
                driver.redraw = { [weak driver] in driver?.drawIfDue(isVisible: isVisible) }
                driver.fit(Self.small, scale: 1, isVisible: true)
                driver.show(speech(), isVisible: true)
                await wait { screen.frames == 2 }
                XCTAssertGreaterThanOrEqual(screen.frames, 2, "drawn again by itself")

                isVisible = false
                await pause(200)
                let frames = screen.frames
                await pause(200)
                XCTAssertEqual(screen.frames, frames, "not while it is in the background")
                screen.fault.error = nil
                driver.drawIfDue(isVisible: true)
                XCTAssertEqual(screen.frames, frames + 1, "but once it is back")
                XCTAssertEqual(errors, 0)
            }

            /// A refused frame is never shown, so it must not count as on its
            /// way to the screen. The clock stands still here, so nothing
            /// else can make room for the third. (On a Mac, any failed frame
            /// ends the drawing.)
            func testARefusedFrameMakesRoomAtOnce() async throws {
                let screen = Screen()
                screen.time = 100
                screen.shows = false
                screen.fault.error = MTLCommandBufferError(.notPermitted)
                let driver = try driver(screen)
                driver.fit(Self.small, scale: 1, isVisible: true)
                driver.show(speech(), isVisible: true)
                await wait { screen.frames > 2 }
                XCTAssertGreaterThan(screen.frames, 2)
            }
        #endif

        // MARK: The whole view

        /// The change check for the GPU version. The picture checks cannot do
        /// it, because they draw with the shapes: a new reading in the
        /// history has to come out of the GPU as a different picture.
        func testANewReadingReachesTheGPU() async throws {
            _ = try program()
            var last: (commands: MTLCommandBuffer, texture: MTLTexture)?
            var hooks = RidgeHooks(drawsUnseen: true)
            hooks.willCommit = { last = ($0, $1) }
            let fixed = SpectrumFixedHistory(ShotCatalog.spectrumHistory)
            let host = Host(graph(of: fixed, on: RidgeGPU(hooks: hooks)))

            func next() async throws -> Picture {
                for _ in 0..<400 where last == nil {
                    host.layOut()
                    await pause(5)
                }
                let frame = try XCTUnwrap(last, "no frame was drawn")
                last = nil
                await frame.commands.completed()
                XCTAssertNil(frame.commands.error)
                return try Picture(of: frame.texture, over: SIMD3(0, 0, 0))
            }
            let before = try await next()
            XCTAssertGreaterThan(before.distinctColors, 20)
            ShotCatalog.appendLoudReading(to: &fixed.history)
            let after = try await next()
            XCTAssertGreaterThan(after.meanDifference(from: before).max(), 0.5)
        }

        /// The whole way back: a frame fails, the GPU is given up, its layer
        /// goes, and the shapes draw the ridges.
        func testAFailedFrameBringsTheShapesBack() async throws {
            _ = try program()
            let screen = Screen()
            screen.showsAnyWindow = true
            let gpu = RidgeGPU(hooks: screen.hooks)
            let fixed = SpectrumFixedHistory(ShotCatalog.spectrumHistory)
            let host = Host(graph(of: fixed, on: gpu))
            func layOut(until done: @escaping @MainActor () -> Bool) async throws {
                await wait {
                    host.layOut()
                    return done()
                }
            }
            try await layOut { screen.frames > 0 && host.surface != nil }
            XCTAssertGreaterThan(screen.frames, 0)
            XCTAssertNotNil(gpu.program)
            XCTAssertNotNil(host.surface)
            // A picture of the window has no Metal layer in it.
            let without = try host.picture().colorfulPixels

            screen.fault.error = MTLCommandBufferError(.timeout)
            ShotCatalog.appendLoudReading(to: &fixed.history)
            try await layOut { gpu.program == nil && host.surface == nil }
            XCTAssertNil(gpu.program)
            XCTAssertNil(host.surface)
            XCTAssertGreaterThan(try host.picture().colorfulPixels, without + 1000)
        }

        /// The GPU is given up in the middle of a call. The shapes then draw the
        /// look that was chosen, for both kinds of graph.
        func testTheShapesKeepTheLookWhenTheGPUFails() async throws {
            _ = try program()
            for look in RidgeLook.allCases {
                for isMicrophone in [false, true] {
                    let screen = Screen()
                    screen.showsAnyWindow = true
                    screen.fault.error = MTLCommandBufferError(.timeout)
                    let gpu = RidgeGPU(hooks: screen.hooks)
                    let fixed = SpectrumFixedHistory(
                        isMicrophone ? ShotCatalog.micHistory : ShotCatalog.spectrumHistory)
                    @ViewBuilder
                    func graph(_ look: RidgeLook) -> some View {
                        if isMicrophone {
                            MicSpectrumRidges(
                                history: SpectrumHistory(), topHz: 3900, colors: .signal,
                                look: look, thresholdDbfs: -60)
                        } else {
                            SpectrumRidges(
                                history: SpectrumHistory(), topHz: 7900, scale: .call,
                                colors: .signal, look: look)
                        }
                    }
                    let host = Host(
                        graph(look).environment(\.spectrumFixedHistory, fixed)
                            .environment(\.ridgeGPU, gpu))
                    await wait {
                        host.layOut()
                        return screen.frames > 0 && gpu.program == nil && host.surface == nil
                    }
                    XCTAssertGreaterThan(screen.frames, 0)
                    XCTAssertNil(host.surface)
                    let after = try host.picture()
                    for other in RidgeLook.allCases {
                        let drawn = try Host(
                            graph(other).environment(\.spectrumFixedHistory, fixed)
                                .environment(\.ridgeRenderer, .shapes)
                        ).picture()
                        XCTAssertEqual(
                            after.changes(from: drawn) == "", other == look,
                            "\(look) beside \(other), microphone \(isMicrophone)")
                    }
                }
            }
        }

        /// The surface, the floor, the labels and the marks are all drawn at
        /// the one angle, and go back to the standard one together when the
        /// GPU fails, first the turned frame and then the usual one.
        func testEverythingFollowsTheCameraAndComesBackTogether() async throws {
            _ = try program()
            let turned = RidgeCamera(elevation: 40, turn: 30)
            let screen = Screen()
            screen.showsAnyWindow = true
            let gpu = RidgeGPU(hooks: screen.hooks)
            let fixed = SpectrumFixedHistory(ShotCatalog.micHistory)
            var seen: [RidgeCamera] = []
            func graph(_ gpu: RidgeGPU?, _ camera: RidgeCamera?) -> some View {
                SpectrumRidges(
                    history: SpectrumHistory(), topHz: 3900, scale: .microphone, colors: .signal
                ) { projection in
                    let _ = seen.append(projection.camera)
                    MicRidgeMarks(
                        projection: projection, topHz: 3900, peaks: ShotCatalog.micTones,
                        thresholdDbfs: -60, backgroundDbfs: -80)
                }
                .environment(\.spectrumFixedHistory, fixed)
                .environment(\.ridgeCamera, camera)
                .environment(\.ridgeGPU, gpu)
                .environment(\.ridgeRenderer, gpu == nil ? .shapes : nil)
            }
            let host = Host(graph(gpu, turned))
            await wait {
                host.layOut()
                return screen.frames > 0
            }
            XCTAssertNotNil(host.surface?.driver.painter.turnedTextures, "drawn as a solid body")
            XCTAssertEqual(seen.last, turned)
            // The pictures have no Metal layer in them, only the rest.
            let onGPU = try host.picture()
            XCTAssertNotEqual(onGPU.changes(from: try Host(graph(gpu, nil)).picture()), "")

            screen.fault.error = MTLCommandBufferError(.timeout)
            ShotCatalog.appendLoudReading(to: &fixed.history)
            await wait {
                host.layOut()
                return gpu.program == nil && host.surface == nil
            }
            XCTAssertEqual(seen.last, .standard)
            let after = try host.picture()
            XCTAssertEqual(after.changes(from: try Host(graph(nil, nil)).picture()), "")
        }

        /// Going from light to dark mode during a call leaves an open graph as
        /// it is, with both renderers.
        func testChangingTheAppearanceRedrawsNothing() async throws {
            _ = try program()
            let fixed = SpectrumFixedHistory(ShotCatalog.spectrumHistory)
            for renderer in [RidgeRenderer.shapes, .gpu] {
                let screen = Screen()
                screen.showsAnyWindow = true
                let look = PageLook()
                let host = Host(
                    Page(
                        look: look,
                        content: graph(of: fixed, on: RidgeGPU(hooks: screen.hooks))
                            .environment(\.ridgeRenderer, renderer)))
                func settle() async {
                    for _ in 0..<20 {
                        host.layOut()
                        await pause(5)
                    }
                }
                if renderer == .gpu {
                    await wait {
                        host.layOut()
                        return screen.frames > 0
                    }
                }
                await settle()
                let frames = screen.frames
                XCTAssertEqual(frames > 0, renderer == .gpu)
                let before = try host.picture()
                XCTAssertGreaterThan(before.distinctColors, 20)
                for scheme in [ColorScheme.light, .dark] {
                    look.scheme = scheme
                    await settle()
                    XCTAssertEqual(look.seen, scheme, "the page did change")
                    XCTAssertEqual(
                        try host.picture().changes(from: before), "", "\(renderer), \(scheme)")
                    XCTAssertEqual(screen.frames, frames, "\(renderer), \(scheme)")
                }
            }
        }

        /// A page that can go from dark to light under the graph.
        @Observable
        final class PageLook {
            var scheme = ColorScheme.dark
            /// What the page was last drawn with.
            @ObservationIgnored private(set) var seen: ColorScheme?

            func draw() -> ColorScheme {
                seen = scheme
                return scheme
            }
        }

        private struct Page<Content: View>: View {
            let look: PageLook
            let content: Content

            var body: some View { content.environment(\.colorScheme, look.draw()) }
        }

        private func graph(of history: SpectrumFixedHistory, on gpu: RidgeGPU) -> some View {
            SpectrumRidges(
                history: SpectrumHistory(), topHz: 7900, scale: .call, colors: .signal
            )
            .environment(\.spectrumFixedHistory, history)
            .environment(\.ridgeGPU, gpu)
        }
    }

    /// Whether a sound that never changes makes a picture that stands still.
    enum RidgeShimmer {
        /// The most that the picture of a sound that stays `bins` changes from
        /// one frame to the next, on average over all its pixels, in ten
        /// frames in a row.
        @MainActor
        static func most(
            of bins: [Float], rate: Double, seconds: Double, size: CGSize,
            on ridgeScale: RidgeScale, camera: RidgeCamera, scale: Int, program: RidgeProgram
        ) throws -> Double {
            var history = ShotCatalog.history(seconds: seconds, framesPerSecond: rate) {
                _ in (bins, false)
            }
            var made = Int(history.now * rate)
            var last: Picture?
            var most = 0.0
            for poll in 1...10 {
                let due = Int((seconds + Double(poll) / 30) * rate) + 5
                history.append(
                    Array(repeating: bins, count: max(0, due - made)), isTransmit: false,
                    elapsed: 1.0 / 30)
                made = max(made, due)
                let picture = try Picture(
                    gpu: RidgeDrawing(
                        history: history, reduceMotion: false, scale: ridgeScale,
                        colors: .signal, camera: camera),
                    size: size, scale: scale, program: program)
                if let last { most = max(most, picture.meanDifference(from: last).max()) }
                last = picture
            }
            return most
        }
    }

    /// Stands in for the screen: hands a driver its drawables, and says when
    /// they are shown.
    @MainActor
    final class Screen {
        /// Frames given to the GPU, and drawables asked for.
        private(set) var frames = 0
        private(set) var asked = 0
        /// How many times to have no drawable.
        var refusals = 0
        /// How long each of those times takes, on `time`.
        var refusalTakes: CFTimeInterval = 0
        /// How long the GPU takes, on `time`, to have a frame's commands, and
        /// how often it was waited for.
        var schedulingTakes: CFTimeInterval = 0
        private(set) var waits = 0
        /// What the driver's clock says. `nil` for the real time.
        var time: CFTimeInterval?
        /// Whether a frame is shown as soon as it is presented.
        var shows = true
        /// Whether a window that was never put on screen counts as seen.
        var showsAnyWindow = false
        /// Every frame waits for this.
        var gate: MTLSharedEvent?
        /// What finished frames report.
        let fault = Fault()
        private var hidden: [Drawable] = []

        var hooks: RidgeHooks {
            RidgeHooks(
                drawsUnseen: showsAnyWindow,
                willCommit: { commands, _ in
                    self.frames += 1
                    if let gate = self.gate { commands.encodeWaitForEvent(gate, value: 1) }
                },
                nextDrawable: { self.next($0) },
                now: { self.time ?? CACurrentMediaTime() },
                present: { drawable, commands in
                    nonisolated(unsafe) let drawable = drawable
                    commands.addScheduledHandler { _ in drawable.present() }
                },
                waitUntilScheduled: { commands in
                    commands.waitUntilScheduled()
                    self.waits += 1
                    if let time = self.time { self.time = time + self.schedulingTakes }
                },
                whenShown: { drawable, done in
                    (drawable as? Drawable)?.whenShown(done)
                    return true
                },
                errorOf: { [fault] in $0.error ?? fault.next() })
        }

        private func next(_ layer: CAMetalLayer) -> CAMetalDrawable? {
            asked += 1
            guard refusals == 0 else {
                refusals -= 1
                if let time { self.time = time + refusalTakes }
                return nil
            }
            guard let device = layer.device,
                let texture = try? Picture.target(
                    on: device, width: Int(layer.drawableSize.width),
                    height: Int(layer.drawableSize.height))
            else { return nil }
            let drawable = Drawable(texture, layer, isShown: shows)
            if !shows { hidden.append(drawable) }
            return drawable
        }

        func showOldest() { hidden.removeFirst().show() }

        final class Fault: @unchecked Sendable {
            private let lock = NSLock()
            private var current: Error?
            private var left = Int.max
            var error: Error? {
                get { lock.withLock { current } }
                set { lock.withLock { (current, left) = (newValue, Int.max) } }
            }

            /// Only the next `count` finished frames report `error`.
            func fail(_ count: Int, with error: Error) {
                lock.withLock { (current, left) = (error, count) }
            }

            func next() -> Error? {
                lock.withLock {
                    guard left > 0 else { return nil }
                    left -= 1
                    return current
                }
            }
        }

        private final class Drawable: NSObject, CAMetalDrawable, @unchecked Sendable {
            let texture: MTLTexture
            let layer: CAMetalLayer
            let presentedTime: CFTimeInterval = 0
            let drawableID = 0
            private let isShown: Bool
            private let lock = NSLock()
            private var handlers: [@Sendable () -> Void] = []

            init(_ texture: MTLTexture, _ layer: CAMetalLayer, isShown: Bool) {
                self.texture = texture
                self.layer = layer
                self.isShown = isShown
            }

            func present() { if isShown { show() } }
            func present(at presentationTime: CFTimeInterval) { present() }
            func present(afterMinimumDuration duration: CFTimeInterval) { present() }
            func addPresentedHandler(_ block: @escaping (any MTLDrawable) -> Void) {}
            func whenShown(_ done: @escaping @Sendable () -> Void) {
                lock.withLock { handlers.append(done) }
            }

            func show() {
                let calls = lock.withLock {
                    defer { handlers = [] }
                    return handlers
                }
                for call in calls { call() }
            }
        }
    }

    /// A view hosted in a window that is never put on screen.
    @MainActor
    final class Host {
        nonisolated private static let frame = CGRect(x: 0, y: 0, width: 440, height: 200)
        #if os(macOS)
            let view: NSView
            let window: NSWindow

            /// AppKit drops the mouse events of a window that was never shown.
            /// With `takesMouse` this one is marked as shown, which is all
            /// that `_setVisible:` does: it is still nowhere on the screen
            /// (`isOnScreen`).
            init(_ content: some View, size: CGSize = Host.frame.size, takesMouse: Bool = false) {
                let frame = CGRect(origin: .zero, size: size)
                view = NSHostingView(rootView: content)
                view.frame = frame
                window = NSWindow(
                    contentRect: frame, styleMask: [.borderless], backing: .buffered,
                    defer: !takesMouse)
                window.isReleasedWhenClosed = false
                window.contentView = view
                if takesMouse {
                    let mark = Self.markAsShown
                    guard window.responds(to: mark) else {
                        XCTFail("call checkItTakesTheMouse() in setUp")
                        return
                    }
                    typealias Mark = @convention(c) (NSWindow, Selector, Bool) -> Void
                    unsafeBitCast(window.method(for: mark), to: Mark.self)(window, mark, true)
                    XCTAssertTrue(window.isVisible)
                    XCTAssertFalse(isOnScreen)
                }
            }

            private static let markAsShown = NSSelectorFromString("_setVisible:")

            /// `_setVisible:` is AppKit's own, and may go. Thrown from `setUp`,
            /// this fails a test before it starts.
            static func checkItTakesTheMouse() throws {
                struct NoWayToMarkAWindowAsShown: Error {}
                guard NSWindow.instancesRespond(to: markAsShown) else {
                    throw NoWayToMarkAWindowAsShown()
                }
            }

            /// Whether the window server shows the window.
            var isOnScreen: Bool {
                let shown =
                    CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
                    as? [[String: Any]] ?? []
                return shown.contains {
                    $0[kCGWindowNumber as String] as? Int == window.windowNumber
                }
            }

            func layOut() { view.layoutSubtreeIfNeeded() }

            func picture() throws -> Picture {
                layOut()
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                return try Picture(of: XCTUnwrap(bitmap.cgImage), over: SIMD3(0, 0, 0))
            }
        #else
            private let controller: UIViewController
            private let window = UIWindow(frame: Host.frame)
            private var view: UIView { window }

            init(_ content: some View) {
                controller = UIHostingController(rootView: content)
                window.rootViewController = controller
                window.isHidden = false
            }

            func layOut() { window.layoutIfNeeded() }

            func picture() throws -> Picture {
                layOut()
                // A window with no scene is not on a screen, so
                // `drawHierarchy` gives an empty picture of it.
                CATransaction.flush()
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image {
                    window.layer.render(in: $0.cgContext)
                }
                return try Picture(of: XCTUnwrap(image.cgImage), over: SIMD3(0, 0, 0))
            }
        #endif

        /// The Metal view, if there is one.
        var surface: RidgeSurfaceView? {
            var views = [view]
            while let next = views.popLast() {
                if let surface = next as? RidgeSurfaceView { return surface }
                views += next.subviews
            }
            return nil
        }
    }

    /// A picture as 8-bit sRGB numbers, for comparing two of them.
    struct Picture: Sendable {
        let width: Int
        let height: Int
        /// Red, green, blue and an unused 255 for each pixel, row by row from
        /// the top.
        let pixels: [UInt8]

        /// Drawn with SwiftUI's shapes over the panel's colour.
        @MainActor
        init(shapes drawing: RidgeDrawing, size: CGSize, scale: Int) throws {
            let renderer = ImageRenderer(
                content: ZStack {
                    Rectangle().fill(RidgePalette.panel)
                    RidgeShapes(
                        history: drawing.history, reduceMotion: drawing.reduceMotion,
                        scale: drawing.scale, colors: drawing.colors, look: drawing.look)
                }
                .drawingGroup()
                .frame(width: size.width, height: size.height))
            renderer.scale = CGFloat(scale)
            try self.init(of: XCTUnwrap(renderer.cgImage), over: RidgePalette.panelRGB)
        }

        /// A SwiftUI view at two pixels to a point.
        @MainActor
        init(of view: some View, size: CGSize) throws {
            let renderer = ImageRenderer(
                content: view.frame(width: size.width, height: size.height))
            renderer.scale = 2
            try self.init(of: XCTUnwrap(renderer.cgImage), over: SIMD3(0, 0, 0))
        }

        /// Drawn by the GPU over the panel's colour. `turned` is as in
        /// `RidgePainter.encode`.
        @MainActor
        init(
            gpu drawing: RidgeDrawing, size: CGSize, scale: Int, program: RidgeProgram,
            turned: Bool? = nil
        ) throws {
            let target = try Self.target(
                on: program.device, width: Int(size.width) * scale,
                height: Int(size.height) * scale)
            let commands = try RidgePainter(program: program).encode(
                drawing, into: target, scale: CGFloat(scale), turned: turned)
            commands.commit()
            commands.waitUntilCompleted()
            XCTAssertNil(commands.error)
            try self.init(of: target, over: RidgePalette.panelRGB)
        }

        init(of texture: MTLTexture, over panel: SIMD3<Float>) throws {
            try self.init(of: Self.image(of: texture), over: panel)
        }

        /// What was drawn into `texture`, still see-through where nothing was.
        static func image(of texture: MTLTexture) throws -> CGImage {
            let (width, height) = (texture.width, texture.height)
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            texture.getBytes(
                &bytes, bytesPerRow: width * 4,
                from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            // Blue, green, red, alpha.
            let layout =
                CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
            return try image(bytes, width: width, height: height, layout: layout)
        }

        init(of image: CGImage, over panel: SIMD3<Float>) throws {
            let (width, height) = (image.width, image.height)
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            try bytes.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(
                    CGContext(
                        data: buffer.baseAddress, width: width, height: height,
                        bitsPerComponent: 8, bytesPerRow: width * 4, space: Self.sRGB(),
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                let all = CGRect(x: 0, y: 0, width: width, height: height)
                context.setFillColor(
                    try XCTUnwrap(
                        CGColor(
                            colorSpace: Self.sRGB(),
                            components: [CGFloat(panel.x), CGFloat(panel.y), CGFloat(panel.z), 1])))
                context.fill(all)
                context.draw(image, in: all)
            }
            self.init(width: width, height: height, pixels: bytes)
        }

        private static func sRGB() throws -> CGColorSpace {
            try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        }

        private static func image(
            _ bytes: [UInt8], width: Int, height: Int, layout: UInt32
        ) throws -> CGImage {
            let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
            return try XCTUnwrap(
                CGImage(
                    width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: width * 4, space: sRGB(),
                    bitmapInfo: CGBitmapInfo(rawValue: layout),
                    provider: provider, decode: nil, shouldInterpolate: false,
                    intent: .defaultIntent))
        }

        private init(width: Int, height: Int, pixels: [UInt8]) {
            self.width = width
            self.height = height
            self.pixels = pixels
        }

        static func target(on device: MTLDevice, width: Int, height: Int) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: RidgeProgram.pixelFormat, width: width, height: height,
                mipmapped: false)
            descriptor.usage = .renderTarget
            descriptor.storageMode = .shared
            return try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        }

        var distinctColors: Int {
            pixels.withUnsafeBytes { Set($0.bindMemory(to: UInt32.self)).count }
        }

        func color(x: Int, y: Int) -> [UInt8] {
            let i = (y * width + x) * 4
            return Array(pixels[i..<(i + 3)])
        }

        /// Pixels that are clearly not a grey.
        var colorfulPixels: Int { (0..<(width * height)).count(where: isColorful) }

        private func isColorful(_ pixel: Int) -> Bool {
            let rgb = pixels[(pixel * 4)..<(pixel * 4 + 3)]
            return Int(rgb.max() ?? 0) - Int(rgb.min() ?? 0) > 40
        }

        /// Where those are in one row, from left to right.
        func colorfulColumns(inRow row: Int) -> [Int] {
            (0..<width).filter { isColorful(row * width + $0) }
        }

        /// The columns with a pixel that is not the top left one's colour,
        /// from left to right.
        var changedColumns: [Int] {
            let background = Array(pixels[0..<4])
            return (0..<width).filter { x in
                (0..<height).contains { y in
                    let i = (y * width + x) * 4
                    return !pixels[i..<(i + 4)].elementsEqual(background)
                }
            }
        }

        var brightestGreen: Int {
            stride(from: 1, to: pixels.count, by: 4).map { Int(pixels[$0]) }.max() ?? 0
        }

        /// Where a pixel is not as it is in `other`, and by how much: empty if
        /// the two are the same picture. One step in 255 is let through:
        /// SwiftUI draws the legend's letters that much differently from one
        /// time to the next.
        func changes(from other: Picture) -> String {
            guard width == other.width, height == other.height else { return "another size" }
            func change(_ i: Int) -> Int { abs(Int(pixels[i]) - Int(other.pixels[i])) }
            let changed = pixels.indices.filter { change($0) > 1 }
            guard let first = changed.first else { return "" }
            let most = changed.map(change).max() ?? 0
            return "\(changed.count) values, by up to \(most), the first at"
                + " (\(first / 4 % width), \(first / 4 / width))"
        }

        /// The mean difference in each channel, 0 to 255.
        func meanDifference(from other: Picture) -> SIMD3<Double> {
            guard width == other.width, height == other.height else { return .init(repeating: 255) }
            var sum = [0, 0, 0, 0]
            for i in pixels.indices where pixels[i] != other.pixels[i] {
                sum[i % 4] += abs(Int(pixels[i]) - Int(other.pixels[i]))
            }
            return SIMD3(Double(sum[0]), Double(sum[1]), Double(sum[2])) / Double(width * height)
        }

        /// How far the worst pixel is outside the range of `other`'s pixels
        /// within one pixel of it. A line that sits within a pixel of where
        /// `other` has it gives a small number. The `ignoring` worst ones are
        /// left out.
        func strayed(from other: Picture, ignoring: Int = 0) -> Int {
            guard width == other.width, height == other.height else { return 255 }
            // Of the pixels up to here, the worst ones, worst first.
            var worst = [(pixel: Int, by: Int)](repeating: (-1, 0), count: ignoring + 1)
            // Most pixels are the same in both, and need no closer look.
            for i in pixels.indices
            where abs(Int(pixels[i]) - Int(other.pixels[i])) > worst[ignoring].by {
                let by = outside(i, of: other)
                if let same = worst.firstIndex(where: { $0.pixel == i / 4 }) {
                    worst[same].by = max(worst[same].by, by)
                } else if by > worst[ignoring].by {
                    worst[ignoring] = (i / 4, by)
                }
                worst.sort { $0.by > $1.by }
            }
            return worst[ignoring].by
        }

        /// How many pixels are more than `limit` outside that range.
        func strays(beyond limit: Int, from other: Picture) -> Int {
            guard width == other.width, height == other.height else { return width * height }
            return (0..<(width * height)).count { pixel in
                (pixel * 4..<pixel * 4 + 3).contains { i in
                    abs(Int(pixels[i]) - Int(other.pixels[i])) > limit
                        && outside(i, of: other) > limit
                }
            }
        }

        /// How far the value at `i` is outside the range of `other`'s pixels
        /// within one pixel of it, in the same channel.
        private func outside(_ i: Int, of other: Picture) -> Int {
            let value = Int(pixels[i])
            let (x, y, channel) = (i / 4 % width, i / 4 / width, i % 4)
            var low = 255
            var high = 0
            for ny in max(0, y - 1)...min(height - 1, y + 1) {
                for nx in max(0, x - 1)...min(width - 1, x + 1) {
                    let near = Int(other.pixels[(ny * width + nx) * 4 + channel])
                    low = min(low, near)
                    high = max(high, near)
                }
            }
            return max(low - value, value - high)
        }

        /// The same picture moved down, its top row repeated.
        func lowered(by rows: Int) -> Picture {
            let row = Array(pixels[0..<(width * 4)])
            let top = Array(repeating: row, count: rows).flatMap { $0 }
            return Picture(
                width: width, height: height, pixels: top + pixels.dropLast(rows * width * 4))
        }

        func difference(from other: Picture, times factor: Int) -> Picture {
            Picture(
                width: width, height: height,
                pixels: zip(pixels, other.pixels).map {
                    UInt8(min(255, abs(Int($0) - Int($1)) * factor))
                })
        }

        func write(to url: URL) throws {
            let image = try Self.image(
                pixels, width: width, height: height, layout: CGImageAlphaInfo.noneSkipLast.rawValue
            )
            let to = try XCTUnwrap(
                CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(to, image, nil)
            XCTAssertTrue(CGImageDestinationFinalize(to))
        }
    }
#endif
