// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if canImport(Metal)
    import AstarCore
    import Metal
    import SwiftUI
    import XCTest

    @testable import AstarUI

    /// The 3D spectrum drawn by the GPU as a turned camera sees it. All of
    /// these skip on a machine without a GPU.
    @MainActor
    final class RidgeTurnedTests: XCTestCase {
        private static let size = CGSize(width: 440, height: 192)

        private func program() throws -> RidgeProgram {
            guard MTLCreateSystemDefaultDevice() != nil else {
                throw XCTSkip("no Metal device on this machine")
            }
            return try RidgeProgram()
        }

        private func drawing(
            _ history: SpectrumHistory, _ camera: RidgeCamera, scale: RidgeScale = .call,
            colors: RidgeColors = .signal, look: RidgeLook = .outlines, reduceMotion: Bool = false
        ) -> RidgeDrawing {
            RidgeDrawing(
                history: history, reduceMotion: reduceMotion, scale: scale, colors: colors,
                look: look, camera: camera)
        }

        /// 3 seconds of a call. `bins` gets the time in seconds.
        private func history(_ bins: (Double) -> [Float]) -> SpectrumHistory {
            ShotCatalog.history(seconds: 3, framesPerSecond: 62.5) { (bins($0), false) }
        }

        private static func flat(_ level: Float) -> [Float] { Array(repeating: level, count: 256) }

        /// Sound that is sent and received by turns, at once in many bins.
        private static let sentBesideReceived = ShotCatalog.history(
            seconds: 3, framesPerSecond: 62.5
        ) { time in
            let reading = Int((time * 30).rounded())
            return (
                (0..<256).map { -50 + 28 * abs(sin(Float($0 + reading) / 17)) },
                reading / 12 % 2 == 1
            )
        }

        // MARK: Ready or not

        /// A turned shader that doesn't compile costs the turning only: the GPU
        /// still draws the usual angle, and the same picture as ever.
        func testABrokenTurnedShaderCostsOnlyTheTurning() async throws {
            let whole = try program()
            let usual = drawing(ShotCatalog.spectrumHistory, .standard)
            for source in ["this is not a shader", "#include <metal_stdlib>"] {
                let gpu = RidgeGPU(load: { try RidgeProgram(turnedSource: source) })
                await gpu.prepare()
                let program = try XCTUnwrap(gpu.program, source)
                XCTAssertEqual(
                    try Picture(gpu: usual, size: Self.size, scale: 1, program: program).pixels,
                    try Picture(gpu: usual, size: Self.size, scale: 1, program: whole).pixels)
            }
        }

        // MARK: Which drawing

        func testTodaysAngleUsesTodaysDrawing() throws {
            let program = try program()
            let painter = RidgePainter(program: program)
            let target = try Picture.target(on: program.device, width: 880, height: 384)
            func draw(_ camera: RidgeCamera, turned: Bool? = nil) throws -> Picture {
                let commands = try painter.encode(
                    drawing(ShotCatalog.spectrumHistory, camera), into: target, scale: 2,
                    turned: turned)
                commands.commit()
                commands.waitUntilCompleted()
                XCTAssertNil(commands.error)
                return try Picture(of: target, over: RidgePalette.panelRGB)
            }
            let today = try draw(.standard, turned: false)
            XCTAssertGreaterThan(today.distinctColors, 100)
            XCTAssertEqual(try draw(.standard).pixels, today.pixels)
            XCTAssertNil(painter.turnedTextures)

            let turned = try draw(RidgeCamera(elevation: 40, turn: 20))
            XCTAssertGreaterThan(turned.meanDifference(from: today).max(), 2)
            XCTAssertNotNil(painter.turnedTextures)

            // Back again, and the textures are let go.
            XCTAssertEqual(try draw(.standard).pixels, today.pixels)
            XCTAssertNil(painter.turnedTextures)
        }

        func testAnotherAngleLooksDifferent() {
            let one = drawing(SpectrumHistory(), .standard)
            var other = one
            XCTAssertFalse(one.looksDifferent(from: other))
            other.camera.turn = 1
            XCTAssertTrue(one.looksDifferent(from: other))
            XCTAssertNotEqual(one, other)
        }

        /// One painter draws into pictures of several sizes in turn.
        func testTheTexturesFollowTheSize() throws {
            let program = try program()
            let painter = RidgePainter(program: program)
            let drawing = drawing(ShotCatalog.spectrumHistory, RidgeCamera(elevation: 50))
            for size in [CGSize(width: 200, height: 100), CGSize(width: 310, height: 192)] {
                let target = try Picture.target(
                    on: program.device, width: Int(size.width), height: Int(size.height))
                let commands = try painter.encode(drawing, into: target, scale: 1)
                commands.commit()
                commands.waitUntilCompleted()
                XCTAssertNil(commands.error)
                XCTAssertEqual(
                    try Picture(of: target, over: RidgePalette.panelRGB).pixels,
                    try Picture(gpu: drawing, size: size, scale: 1, program: program).pixels)
            }
        }

        /// They are there while the view is turned, as large as the picture,
        /// and no longer.
        func testTheTexturesGoWhenTheViewIsBack() throws {
            let program = try program()
            let painter = RidgePainter(program: program)
            func draw(_ camera: RidgeCamera, width: Int) throws -> RidgeTurnedTextures? {
                let target = try Picture.target(on: program.device, width: width, height: 96)
                let commands = try painter.encode(
                    drawing(ShotCatalog.spectrumHistory, camera), into: target, scale: 1)
                commands.commit()
                commands.waitUntilCompleted()
                XCTAssertNil(commands.error)
                return painter.turnedTextures
            }
            XCTAssertNil(try draw(.standard, width: 220))
            let first = try XCTUnwrap(draw(RidgeCamera(elevation: 40), width: 220))
            let same = try XCTUnwrap(draw(RidgeCamera(elevation: 70, turn: 9), width: 220))
            XCTAssertTrue(first.color === same.color && first.depth === same.depth)
            let wider = try XCTUnwrap(draw(RidgeCamera(elevation: 70, turn: 9), width: 300))
            XCTAssertEqual([wider.color.width, wider.depth.width], [300, 300])
            XCTAssertNil(try draw(.standard, width: 300))
        }

        /// The same picture comes out of textures with memory of their own.
        func testTheTexturesMayHaveMemory() throws {
            let program = try program()
            let painter = RidgePainter(program: program)
            let drawing = drawing(ShotCatalog.spectrumHistory, RidgeCamera(elevation: 50, turn: 20))
            let target = try Picture.target(on: program.device, width: 440, height: 192)
            func draw() throws -> Picture {
                let commands = try painter.encode(drawing, into: target, scale: 1)
                commands.commit()
                commands.waitUntilCompleted()
                XCTAssertNil(commands.error)
                return try Picture(of: target, over: RidgePalette.panelRGB)
            }
            let before = try draw()
            painter.stopDrawingInTiles()
            let after = try draw()
            XCTAssertEqual(painter.turnedTextures?.color.storageMode, .private)
            XCTAssertEqual(painter.turnedTextures?.depth.storageMode, .private)
            XCTAssertEqual(after.pixels, before.pixels)
        }

        // MARK: What hides what

        /// The pixels more than `margin` pixels inside the shape with these
        /// corners, given in unit space and in order round it. It must have no
        /// dents.
        private func inside(
            _ corners: [CGPoint], of picture: Picture, margin: Double = 3
        ) -> [Int] {
            let points = corners.map {
                SIMD2(Double($0.x) * Double(picture.width), Double($0.y) * Double(picture.height))
            }
            let middle = points.reduce(SIMD2(0, 0), +) / Double(points.count)
            // Each side as the direction that points inward, and its place.
            let sides = points.indices.map { i -> (SIMD2<Double>, Double) in
                let (a, b) = (points[i], points[(i + 1) % points.count])
                let along = b - a
                var inward = SIMD2(-along.y, along.x) / (along * along).sum().squareRoot()
                if (inward * (middle - a)).sum() < 0 { inward = -inward }
                return (inward, (inward * a).sum())
            }
            return (0..<(picture.width * picture.height)).filter { i in
                let at = SIMD2(
                    Double(i % picture.width) + 0.5, Double(i / picture.width) + 0.5)
                return sides.allSatisfy { ($0.0 * at).sum() - $0.1 > margin }
            }
        }

        /// `one` and `other` look the same inside the wall with these corners.
        /// Outside it they are not, unless the wall hides everything.
        private func checkWall(
            _ corners: [(along: Double, age: Double, level: Double)], _ camera: RidgeCamera,
            _ one: SpectrumHistory, _ other: SpectrumHistory, hidesAll: Bool = false
        ) throws {
            let program = try program()
            let projection = RidgeProjection(camera)
            for scale in [1, 2] {
                let pictures = try [one, other].map {
                    try Picture(
                        gpu: drawing($0, camera), size: Self.size, scale: scale, program: program)
                }
                let wall = inside(
                    corners.map {
                        projection.point(along: $0.along, age: $0.age, level: $0.level)
                    }, of: pictures[0])
                XCTAssertGreaterThan(wall.count, 200, "\(camera)")
                let changed = wall.count { i in
                    (0..<3).contains {
                        pictures[0].pixels[i * 4 + $0] != pictures[1].pixels[i * 4 + $0]
                    }
                }
                XCTAssertEqual(changed, 0, "\(camera), \(scale)x, of \(wall.count)")
                if !hidesAll {
                    XCTAssertNotEqual(
                        pictures[0].changes(from: pictures[1]), "", "\(camera)")
                }
            }
        }

        func testAFrontWallHidesWhatIsBehind() throws {
            // Speech as loud as the scale goes, and silence, before the wall.
            let start = 3.0 + 1 / 15 - 10.5 / 62.5
            func wall(behind: (Double) -> [Float]) -> SpectrumHistory {
                history { $0 > start ? Self.flat(-20) : behind($0) }
            }
            let loud = wall { time in
                (0..<256).map { -50 + 30 * abs(sin(Float($0) / 21 + Float(time) * 3)) }
            }
            let silent = wall { _ in Self.flat(-120) }
            for elevation in [0.0, 30, 60, 80] {
                for turn in [-45.0, 0, 45] {
                    try checkWall(
                        [(0, 0, 0), (0, 0, 1), (1, 0, 1), (1, 0, 0)],
                        RidgeCamera(elevation: elevation, turn: turn), loud, silent,
                        hidesAll: elevation == 0)
                }
            }
        }

        /// A line can stand in the very place of the front wall: as many as
        /// come with one reading may.
        func testTheFrontWallHidesALineInItsOwnPlace() throws {
            func wall(over level: Float) -> SpectrumHistory {
                var history = history { _ in Self.flat(-120) }
                history.append(
                    [Self.flat(level), Self.flat(-20)], isTransmit: false, elapsed: 0)
                return history
            }
            for elevation in [10.0, 21, 50, 80] {
                try checkWall(
                    [(0, 0, 0), (0, 0, 1), (1, 0, 1), (1, 0, 0)],
                    RidgeCamera(elevation: elevation, turn: 15), wall(over: -35),
                    wall(over: -120), hidesAll: true)
            }
        }

        func testASideWallHidesWhatIsBesideIt() throws {
            for (turn, side) in [(45.0, 0.0), (-45, 1)] {
                func bins(tone: Bool) -> [Float] {
                    let bins = (0..<256).map { bin -> Float in
                        bin < 24 || (tone && (140...150).contains(bin)) ? -20 : -120
                    }
                    return side == 0 ? bins : bins.reversed()
                }
                let with = history { _ in bins(tone: true) }
                let without = history { _ in bins(tone: false) }
                for elevation in [0.0, 30, 60, 80] {
                    try checkWall(
                        [(side, 0, 0), (side, 0, 1), (side, 1, 1), (side, 1, 0)],
                        RidgeCamera(elevation: elevation, turn: turn), with, without)
                }
            }
        }

        /// The same with a wall that isn't the front one: loud lines, silence
        /// before them, and other sound right behind them. Seen from low down,
        /// the lines stand so close together that being hidden is a matter of
        /// very little depth. Seen from high up, the wall gets a lot deeper from
        /// one pixel to the next.
        func testAWallInsideHidesWhatIsBehind() throws {
            func wall(behind: Float) -> SpectrumHistory {
                history { time in
                    let line = Int((time * 62.5).rounded())
                    if line > 130 { return Self.flat(-120) }
                    return Self.flat(line > 128 ? -26 : behind)
                }
            }
            let (other, silent) = (wall(behind: -29), wall(behind: -120))
            let age = try XCTUnwrap(
                silent.ridges.last { ($0.bins.first ?? -120) > -100 }.map {
                    silent.age(of: $0) / silent.seconds
                })
            for elevation in [0.0, 10, 20, 30, 45, 52, 60, 70, 80] {
                for turn in [-45.0, 0.5, 45] {
                    // The wall ends below the highest place the other sound
                    // could have on the picture.
                    try checkWall(
                        [(0, age, 0), (0, age, 0.75), (1, age, 0.75), (1, age, 0)],
                        RidgeCamera(elevation: elevation, turn: turn), other, silent,
                        hidesAll: elevation <= 10 && turn == 0.5)
                }
            }
        }

        /// The side wall seen almost along itself. Its depth changes so much
        /// from one pixel to the next that it would be pushed far back, and the
        /// lines behind it would show through. The limit in
        /// `RidgeTurnedProgram.draw` is what prevents that.
        ///
        /// Only the outermost point of each line is loud, so the lines fall
        /// steeply right behind the wall. The limit lets a line show within
        /// about its own distance to the next: that was 1 pixel in 90 at the
        /// most when measured. With four times the limit it was 1 in 6.
        ///
        /// From higher up the lines stand less than a pixel apart along the
        /// wall, and more of their steep ends shows: 1 in 12 from 80 degrees.
        /// Those are the wall's own lines, right at its edge, so more is
        /// allowed there.
        func testASideWallSeenAlongItselfHidesWhatIsBehind() throws {
            let program = try program()
            func wall(_ inside: Float) -> SpectrumHistory {
                history { _ in (0..<256).map { $0 < 2 ? -20 : inside } }
            }
            let (loud, silent) = (wall(-34), wall(-120))
            for (elevation, oneIn) in [(0.0, 35), (10, 35), (20, 35), (45, 8), (60, 8), (80, 8)] {
                for (turn, side) in [(30.0, 0.0), (-30, 1)] {
                    let camera = RidgeCamera(elevation: elevation, turn: turn)
                    let projection = RidgeProjection(camera)
                    // The other end of the lines is loud for the other side.
                    let pictures = try [loud, silent].map { history in
                        try Picture(
                            gpu: drawing(
                                side == 0 ? history : self.mirrored(history), camera),
                            size: Self.size, scale: 2, program: program)
                    }
                    let place = inside(
                        [(0.0, 0.0), (0, 1), (1, 1), (1, 0)].map {
                            projection.point(along: side, age: $0.0, level: $0.1)
                        }, of: pictures[0], margin: 1.5)
                    let changed = place.count { i in
                        (0..<3).contains {
                            abs(
                                Int(pictures[0].pixels[i * 4 + $0])
                                    - Int(pictures[1].pixels[i * 4 + $0])) > 1
                        }
                    }
                    XCTAssertGreaterThan(place.count, 20_000)
                    print("ridge side wall \(camera): \(changed) of \(place.count)")
                    XCTAssertLessThan(changed, place.count / oneIn, "\(camera)")
                }
            }
        }

        private func mirrored(_ history: SpectrumHistory) -> SpectrumHistory {
            let bins = Array(history.ridges[0].bins.reversed())
            return self.history { _ in bins }
        }

        /// The body is closed: as loud as the scale goes everywhere, there is
        /// nothing in it to see the panel through, nor the floor, wherever it
        /// has the sound's colour. With Reduce Motion the oldest lines are left
        /// out, and it is closed all the same.
        func testASurfaceHasNoCracks() throws {
            let cameras = [
                RidgeCamera(elevation: 90), RidgeCamera(elevation: 88, turn: 45),
                RidgeCamera(elevation: 84, turn: 45), RidgeCamera(elevation: 80, turn: 45),
                RidgeCamera(elevation: 60, turn: 45), RidgeCamera(elevation: 45, turn: 45),
            ]
            for reduceMotion in [false, true] {
                for camera in cameras {
                    try checkNoCracks(camera, reduceMotion: reduceMotion)
                }
            }
        }

        private func checkNoCracks(_ camera: RidgeCamera, reduceMotion: Bool) throws {
            let program = try program()
            let plane = RidgePalette.planeRGB * 255
            let projection = RidgeProjection(camera)
            func corner(_ along: Double, _ age: Double, _ level: Double) -> CGPoint {
                projection.point(along: along, age: age, level: level)
            }
            // Without the sound's colour the body ends at the oldest line, and
            // leaves a strip of floor free behind it, which is not drawn here.
            // It grows across that strip as it gets the colour.
            let back = 0.9 + 0.1 * camera.surfaceColor
            // The top, and all of the body: turned to the right, the left
            // side is the near one.
            let top = [
                corner(0, 0, 1), corner(0, back, 1), corner(1, back, 1), corner(1, 0, 1),
            ]
            let body =
                camera.turn == 0
                ? top
                : [
                    corner(0, 0, 0), corner(0, back, 0), corner(0, back, 1), corner(1, back, 1),
                    corner(1, 0, 1), corner(1, 0, 0),
                ]
            for scale in [1, 2] {
                let id = "\(camera) \(scale)x, Reduce Motion \(reduceMotion)"
                let target = try Picture.target(
                    on: program.device, width: 440 * scale, height: 192 * scale)
                let commands = try RidgePainter(program: program).encode(
                    drawing(
                        history { _ in Self.flat(-20) }, camera, reduceMotion: reduceMotion),
                    into: target,
                    scale: CGFloat(scale))
                commands.commit()
                commands.waitUntilCompleted()
                // A see-through pixel lets white in over one picture and
                // black over the other.
                let onBlack = try Picture(of: target, over: SIMD3(0, 0, 0))
                let onWhite = try Picture(of: target, over: SIMD3(1, 1, 1))
                let all = inside(body, of: onBlack, margin: 2)
                XCTAssertGreaterThan(all.count, 20_000 * scale)
                let open = all.filter { onBlack.pixels[$0 * 4] != onWhite.pixels[$0 * 4] }
                XCTAssertEqual(open.count, 0, id)
                // Lower down the surface is as dark as the floor.
                guard camera.surfaceColor == 1 else { continue }
                // Low on the walls, quiet sound has the floor's colour.
                let dark = inside(top, of: onBlack, margin: 2).filter { i in
                    (0..<3).allSatisfy {
                        abs(Float(onBlack.pixels[i * 4 + $0]) - plane[$0]) < 24
                    }
                }
                XCTAssertEqual(dark.count, 0, id)
            }
        }

        /// Only a full history reaches the back edge. One that is still filling
        /// ends where its first line is, even just before it is full.
        func testAHistoryStillFillingEndsAtItsFirstLine() throws {
            let program = try program()
            var history = SpectrumHistory(seconds: 3, framesPerSecond: 62.5)
            var made = 0
            for reading in 1...85 {
                let due = Int(Double(reading) / 30 * 62.5)
                history.append(
                    Array(repeating: Self.flat(-20), count: due - made), isTransmit: false,
                    elapsed: 1.0 / 30)
                made = due
            }
            let camera = RidgeCamera(elevation: 90)
            for reduceMotion in [false, true] {
                let picture = try Picture(
                    gpu: drawing(history, camera, reduceMotion: reduceMotion), size: Self.size,
                    scale: 2, program: program)
                func color(age: Double) -> [UInt8] {
                    let place = RidgeProjection(camera).point(along: 0.5, age: age, level: 0)
                    return picture.color(
                        x: picture.width / 2, y: Int(place.y * Double(picture.height)))
                }
                let panel = picture.color(x: 0, y: 0)
                XCTAssertEqual(color(age: 0.97), panel, "Reduce Motion \(reduceMotion)")
                XCTAssertNotEqual(color(age: 0.8), panel, "Reduce Motion \(reduceMotion)")
            }
        }

        // MARK: Motion

        /// How much a steady sound's picture may change from one frame to the
        /// next, of 255. Where the picture hardly changes, the limits are about
        /// twice what an M4 Pro measured, but at least 0.1. The microphone from
        /// 30 degrees comes close to its own, with 3.6: there are gaps between
        /// its lines, and they are seen to move, as at the standard angle (2.8).
        ///
        /// Turned, there are lines on black from 45 to 80 degrees too, and they
        /// slide sideways. That is most from 45: 5.4 for a call, which has 3.3
        /// turned as much at the standard height. The limits from 60 on are
        /// about 1.4 times what was measured. At 84 degrees the surface has half
        /// its colour, which hides more than half of it, and at 88 all of it.
        func testASteadySoundDoesNotShimmerWhenTurned() throws {
            let program = try program()
            let bins = (0..<256).map { -48 + 26 * abs(sin(Float($0) / 21)) }
            let mic = try XCTUnwrap(ShotCatalog.micHistory.live).bins
            let sounds: [(String, [Float], Double, RidgeScale, CGSize, [Double])] = [
                ("call", bins, 62.5, .call, Self.size, [1.7, 6, 7, 5, 4, 2.2, 0.3, 0.35]),
                (
                    "microphone", mic, 31.25, .microphone, CGSize(width: 448, height: 436),
                    [4, 6, 6, 6, 6, 3.2, 0.1, 0.1]
                ),
            ]
            let cameras = [
                (30.0, 0.0), (45, 30), (60, 30), (70, 30), (80, 30), (84, 30), (88, 30), (90, 0),
            ]
            for (name, bins, rate, ridgeScale, size, limits) in sounds {
                for ((elevation, turn), limit) in zip(cameras, limits) {
                    for scale in [1, 2] {
                        let most = try RidgeShimmer.most(
                            of: bins, rate: rate, seconds: 3, size: size, on: ridgeScale,
                            camera: RidgeCamera(elevation: elevation, turn: turn), scale: scale,
                            program: program)
                        let id = "\(name) \(Int(elevation)) \(Int(turn)) \(scale)x"
                        print("ridge shimmer \(id): \(most)")
                        XCTAssertLessThan(most, limit, id)
                    }
                }
            }
        }

        // MARK: Colours

        /// Received lines are green and sent ones red. Where one follows the
        /// other the two do not mix into a colour that is neither. The lines
        /// here are 9 or 18 pixels apart, so a blend from one to the next would
        /// be seen. One pixel may have some of both: the line's smoothed edge.
        func testASendersRowKeepsItsColor() throws {
            let history = ShotCatalog.history(seconds: 3, framesPerSecond: 10) {
                (Self.flat(-40), $0 > 1.5)
            }
            for scale in [1, 2] {
                let picture = try Picture(
                    gpu: drawing(history, RidgeCamera(elevation: 90)),
                    size: CGSize(width: 100, height: 384), scale: scale, program: program())
                let x = picture.width / 2
                func color(_ y: Int) -> SIMD3<Double> {
                    let color = picture.color(x: x, y: y)
                    return SIMD3(Double(color[0]), Double(color[1]), Double(color[2]))
                }
                func distance(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
                    ((a - b) * (a - b)).sum().squareRoot()
                }
                let received = color(picture.height / 4)
                let sent = color(picture.height * 3 / 4)
                XCTAssertGreaterThan(received.y, received.x + 40)
                XCTAssertGreaterThan(sent.x, sent.y + 40)
                let mixed = (picture.height / 4...picture.height * 3 / 4).count {
                    min(distance(color($0), received), distance(color($0), sent)) > 12
                }
                XCTAssertLessThanOrEqual(mixed, 1, "\(scale)x")
            }
        }

        /// The same in a filled look, seen from the side. The lines stand over
        /// the fill here, and the older ones are fainter, so what counts is that
        /// each pixel is clearly green or clearly red: halfway between the two is
        /// neither. A blend across the 9 or 18 pixels from one line to the next
        /// would leave several such pixels.
        func testASendersFillKeepsItsColor() throws {
            let history = ShotCatalog.history(seconds: 3, framesPerSecond: 10) {
                (Self.flat(-40), $0 > 1.5)
            }
            let camera = RidgeCamera(elevation: 45)
            let level = Double(RidgeScale.call.fraction(-40))
            func row(age: Double, in picture: Picture) -> Int {
                let place = RidgeProjection(camera).point(along: 0.5, age: age, level: level)
                return Int(place.y * Double(picture.height))
            }
            for scale in [1, 2] {
                let picture = try Picture(
                    gpu: drawing(history, camera, look: .solid),
                    size: CGSize(width: 100, height: 384), scale: scale, program: program())
                let kinds = (row(age: 0.9, in: picture)...row(age: 0.1, in: picture)).map { y in
                    let color = picture.color(x: picture.width / 2, y: y).map(Int.init)
                    return color[1] > color[0] + 40 ? "r" : color[0] > color[1] + 40 ? "s" : "-"
                }
                XCTAssertGreaterThan(kinds.count, 80 * scale)
                XCTAssertGreaterThan(kinds.count { $0 == "r" }, kinds.count / 4)
                XCTAssertGreaterThan(kinds.count { $0 == "s" }, kinds.count / 4)
                XCTAssertLessThanOrEqual(kinds.count { $0 == "-" }, 1, "\(scale)x \(kinds)")
                // All of the received sound, then all of the sent.
                let clear = kinds.filter { $0 != "-" }
                XCTAssertEqual(clear, clear.sorted(), "\(scale)x")
            }
        }

        /// Between 80 and 88 degrees a filled graph becomes the map. Seen from
        /// the side, the strip between the last received line and the first sent
        /// one has the received color, and on the map it has the sent one. The
        /// border slides across, so a small turn moves it by a few pixels, and
        /// the two colors never mix.
        func testTheBorderBetweenSendersSlidesAcross() throws {
            let program = try program()
            let history = ShotCatalog.history(seconds: 3, framesPerSecond: 3) {
                (Self.flat(-40), $0 > 1.5)
            }
            for look in RidgeLook.allCases.dropFirst() {
                // How many pixels of the middle column are sent sound.
                let sent = try stride(from: 79.0, through: 89, by: 0.125).map { elevation in
                    let picture = try Picture(
                        gpu: drawing(history, RidgeCamera(elevation: elevation), look: look),
                        size: CGSize(width: 100, height: 384), scale: 2, program: program)
                    let kinds = (0..<picture.height).map { y in
                        let color = picture.color(x: picture.width / 2, y: y).map(Int.init)
                        let red = color[0] - color[1]
                        return red > 10 ? "s" : red < -10 ? "r" : "-"
                    }
                    let first = try XCTUnwrap(kinds.firstIndex(of: "r"))
                    let last = try XCTUnwrap(kinds.lastIndex(of: "s"))
                    let clear = kinds[first...last].filter { $0 != "-" }
                    XCTAssertEqual(clear, clear.sorted(), "\(look) at \(elevation)")
                    XCTAssertLessThanOrEqual(
                        last - first + 1 - clear.count, 1, "\(look) at \(elevation)")
                    return clear.count { $0 == "s" }
                }
                let steps = zip(sent, sent.dropFirst()).map { $1 - $0 }
                print("ridge border \(look): \(steps)")
                XCTAssertLessThanOrEqual(steps.map(abs).max() ?? 99, 4, "\(look)")
                XCTAssertGreaterThan(
                    (sent.last ?? 0) - (sent.first ?? 0), 10, "\(look): it does get across")
            }
        }

        /// On the way to the map, Tinted's fill gets stronger and the dark
        /// lines get their color back, both by how far the map has come.
        func testALookTurnsIntoTheMapLittleByLittle() throws {
            let program = try program()
            let history = ShotCatalog.history(seconds: 3, framesPerSecond: 10) { _ in
                (Self.flat(-35), false)
            }
            let size = CGSize(width: 100, height: 384)
            let level = Double(RidgeScale.call.fraction(-35))
            let ages = history.ridges.map { history.age(of: $0) / 3 }.sorted()
            // Halfway between two lines near the middle.
            let between = (ages[14] + ages[15]) / 2
            let plane = RidgePalette.planeRGB * 255
            // The map's share at each angle: smoothstep from 80 to 88 degrees.
            let shares: [(Double, Float)] = [
                (80, 0), (82, 0.15625), (84, 0.5), (86, 0.84375), (88, 1),
            ]
            for colors in RidgeColors.allCases {
                let ramp = try Picture(
                    of: LinearGradient(
                        stops: RidgePalette(colors).stops(isTransmit: false, strength: 1),
                        startPoint: .leading, endPoint: .trailing),
                    size: CGSize(width: 500, height: 4))
                let sound = ramp.color(x: Int(level * 1000), y: 4)
                for (elevation, share) in shares {
                    let camera = RidgeCamera(elevation: elevation)
                    func color(age: Double, in picture: Picture) -> [UInt8] {
                        let place = RidgeProjection(camera).point(
                            along: 0.5, age: age, level: level)
                        return picture.color(
                            x: picture.width / 2, y: Int(place.y * Double(picture.height)))
                    }
                    let looks: [(RidgeLook, fill: Float, line: Float)] = [
                        (.outlines, share, 1), (.solid, 1, 1), (.tinted, max(0.45, share), 1),
                        (.darkLines, 1, 0.25 + 0.75 * share),
                    ]
                    for (look, fill, line) in looks {
                        let picture = try Picture(
                            gpu: drawing(history, camera, colors: colors, look: look),
                            size: size, scale: 2, program: program)
                        let (body, front) = (
                            color(age: between, in: picture), color(age: 0, in: picture)
                        )
                        let id = "\(look), \(colors), \(elevation)"
                        for i in 0..<3 {
                            XCTAssertEqual(
                                Float(body[i]), plane[i] + (Float(sound[i]) - plane[i]) * fill,
                                accuracy: 3, "the fill of \(id), channel \(i)")
                            XCTAssertEqual(
                                Float(front[i]), Float(sound[i]) * line,
                                accuracy: 3, "the live line of \(id), channel \(i)")
                        }
                    }
                }
            }
        }

        /// From straight above the graph is a colored map, and the looks have
        /// nothing left to differ in.
        func testEveryLookIsTheSameMapFromAbove() throws {
            let program = try program()
            for (name, history, ridgeScale) in [
                ("call", ShotCatalog.spectrumHistory, RidgeScale.call),
                ("microphone", ShotCatalog.micHistory, .microphone),
            ] {
                func picture(_ look: RidgeLook, _ elevation: Double) throws -> Picture {
                    try Picture(
                        gpu: drawing(
                            history, RidgeCamera(elevation: elevation), scale: ridgeScale,
                            look: look),
                        size: Self.size, scale: 2, program: program)
                }
                for look in RidgeLook.allCases.dropFirst() {
                    XCTAssertEqual(
                        try picture(look, 90).pixels, try picture(.outlines, 90).pixels,
                        "\(name), \(look)")
                    XCTAssertNotEqual(
                        try picture(look, 80).pixels, try picture(.outlines, 80).pixels,
                        "\(name), \(look): below that they do differ")
                }
            }
        }

        /// A steady sound seen from straight above has its own colour all
        /// over: the same as in the gradient SwiftUI makes of the ramp.
        func testColorFollowsLevelFromAbove() throws {
            let stops = RidgePalette(.rainbow).stops(isTransmit: false, strength: 1)
            let ramp = try Picture(
                of: LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing),
                size: CGSize(width: 500, height: 4))
            let expected = ramp.color(x: 500, y: 4)
            let picture = try Picture(
                gpu: drawing(
                    history { _ in Self.flat(-35) }, RidgeCamera(elevation: 90), colors: .rainbow),
                size: Self.size, scale: 2, program: program())
            for y in [0.8, 0.48, 0.16] {
                for x in [0.1, 0.5, 0.9] {
                    let seen = picture.color(
                        x: Int(x * Double(picture.width)), y: Int(y * Double(picture.height)))
                    for (seen, expected) in zip(seen, expected) {
                        XCTAssertEqual(Int(seen), Int(expected), accuracy: 3, "\(x) \(y)")
                    }
                }
            }
        }

        func testSilenceDrawsNothingAtAnyAngle() throws {
            let program = try program()
            let painter = RidgePainter(program: program)
            let (width, height) = (440, 192)
            let target = try Picture.target(on: program.device, width: width, height: height)
            for bins in [[], Self.flat(-50), Self.flat(-120)] {
                let silence = history { _ in bins }
                for look in RidgeLook.allCases {
                    for elevation in [0.0, 20, 45, 90] {
                        for turn in [-45.0, 0, 30] {
                            let camera = RidgeCamera(elevation: elevation, turn: turn)
                            let commands = try painter.encode(
                                drawing(silence, camera, look: look),
                                into: target, scale: 1, turned: true)
                            commands.commit()
                            commands.waitUntilCompleted()
                            XCTAssertNil(commands.error)
                            var bytes = [UInt8](repeating: 1, count: width * height * 4)
                            target.getBytes(
                                &bytes, bytesPerRow: width * 4,
                                from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
                            XCTAssertTrue(
                                bytes.allSatisfy { $0 == 0 }, "\(look) \(elevation) \(turn)")
                        }
                    }
                }
            }
        }

        // MARK: From one drawing to the other

        /// A drag starts at the standard angle, where the picture changes from
        /// one way of drawing to the other. That must not be seen.
        ///
        /// The limits for the mean are a little over twice the most measured on
        /// an M4 Pro: 0.07 of 255 for speech, 0.23 for the microphone and 0.83
        /// for the sound that is loud everywhere. The worst pixel measured is
        /// 67 out.
        ///
        /// Solid and Dark lines are bright right up to the graph's two sides.
        /// The usual drawing ends there in small steps, one for each line, and
        /// the solid body has a smooth edge, up to two pixels away with the
        /// microphone's lines. In the other looks both are dark there. So in
        /// these two a few pixels may be more than 96 out, as many as the table
        /// below says. At 2x the means were up to 0.44 for the microphone, 0.07
        /// for speech and 0.25 for the sound that is loud everywhere.
        ///
        /// Outlines is held to this at both scales and in both colors. The
        /// filled looks are drawn at 2x, and in rainbow only for the
        /// microphone, which is where the most pixels stray.
        func testLeavingTodaysAngleDoesNotJump() throws {
            struct Sound {
                let name: String
                let history: SpectrumHistory
                let scale: RidgeScale
                let size: CGSize
                /// For the mean: Outlines and Tinted, then the two bright looks.
                let limits: (Double, Double)
                /// How many pixels of a bright look may stray at 2x.
                let strays: Int
            }
            let sounds = [
                // No pixel strayed when measured.
                Sound(
                    name: "speech", history: ShotCatalog.spectrumHistory, scale: .call,
                    size: Self.size, limits: (0.2, 0.2), strays: 0),
                // 1 of 337,920, for Dark lines.
                Sound(
                    name: "sent-beside-received", history: Self.sentBesideReceived, scale: .call,
                    size: Self.size, limits: (1.7, 1.7), strays: 2),
                // 36 of 781,312, for Dark lines in rainbow.
                Sound(
                    name: "microphone", history: ShotCatalog.micHistory, scale: .microphone,
                    size: CGSize(width: 448, height: 436), limits: (0.5, 1), strays: 72),
            ]
            let program = try program()
            typealias Pair = (
                id: String, sound: Sound, isBright: Bool, today: Picture, turned: Picture
            )
            var pairs: [Pair] = []
            for look in RidgeLook.allCases {
                let isOutlines = look == .outlines
                for sound in sounds {
                    let isColorful = isOutlines || sound.name == "microphone"
                    for colors in isColorful ? RidgeColors.allCases : [.signal] {
                        for scale in isOutlines ? [1, 2] : [2] {
                            let drawing = drawing(
                                sound.history, .standard, scale: sound.scale, colors: colors,
                                look: look)
                            func picture(turned: Bool?) throws -> Picture {
                                try Picture(
                                    gpu: drawing, size: sound.size, scale: scale,
                                    program: program, turned: turned)
                            }
                            pairs.append(
                                (
                                    "\(sound.name)-\(colors.rawValue)"
                                        + (isOutlines ? "" : "-\(look.rawValue)") + "-\(scale)x",
                                    sound, [.solid, .darkLines].contains(look),
                                    try picture(turned: nil), try picture(turned: true)
                                ))
                        }
                    }
                }
            }
            XCTAssertEqual(pairs.count, 24)

            // Comparing takes longer than drawing, so all cores do it.
            var results = [(mean: Double, worst: Int, strays: Int)](
                repeating: (255, 255, .max), count: pairs.count)
            results.withUnsafeMutableBufferPointer { results in
                nonisolated(unsafe) let results = results
                let pictures = pairs.map { ($0.today, $0.turned) }
                DispatchQueue.concurrentPerform(iterations: pictures.count) { i in
                    let (today, turned) = pictures[i]
                    results[i] = (
                        turned.meanDifference(from: today).max(),
                        max(turned.strayed(from: today), today.strayed(from: turned)),
                        max(
                            turned.strays(beyond: 96, from: today),
                            today.strays(beyond: 96, from: turned))
                    )
                }
            }
            let folder = ProcessInfo.processInfo.environment["ASTAR_RIDGE_PAIRS"]
            for ((id, sound, isBright, today, turned), (mean, worst, strays)) in zip(pairs, results)
            {
                print("ridge step \(id): mean \(mean), worst \(worst), \(strays) pixels strayed")
                XCTAssertLessThanOrEqual(mean, isBright ? sound.limits.1 : sound.limits.0, id)
                XCTAssertLessThanOrEqual(strays, isBright ? sound.strays : 0, id)
                if let folder {
                    let to = URL(fileURLWithPath: folder)
                    try today.write(to: to.appendingPathComponent("\(id)-today.png"))
                    try turned.write(to: to.appendingPathComponent("\(id)-turned.png"))
                    try turned.difference(from: today, times: 4)
                        .write(to: to.appendingPathComponent("\(id)-step.png"))
                }
            }
        }

        // MARK: How long the GPU takes

        /// Prints the GPU time of a frame for each look at the standard angle,
        /// where every line's fill covers the ones behind it and nothing is
        /// skipped. It checks no limit, because the times depend on what else
        /// the machine is doing. Runs only when `ASTAR_RIDGE_GPU_TIMES` is set.
        func testGPUTimes() throws {
            guard ProcessInfo.processInfo.environment["ASTAR_RIDGE_GPU_TIMES"] != nil else {
                throw XCTSkip("ASTAR_RIDGE_GPU_TIMES is not set")
            }
            let program = try program()
            let word = ShotCatalog.micHistory.ridges
            for seconds in [3.0, 6] {
                let sounds: [(String, SpectrumHistory, RidgeScale, CGSize)] = [
                    (
                        "call",
                        ShotCatalog.spectrumHistory(framesPerSecond: 62.5, seconds: seconds),
                        .call, Self.size
                    ),
                    (
                        "call, loud everywhere",
                        ShotCatalog.history(seconds: seconds, framesPerSecond: 62.5) { _ in
                            (Self.flat(0), false)
                        }, .call, Self.size
                    ),
                    (
                        "microphone",
                        ShotCatalog.history(seconds: seconds, framesPerSecond: 31.25) {
                            (word[Int(($0 * 31.25).rounded()) % word.count].bins, false)
                        }, .microphone, CGSize(width: 448, height: 436)
                    ),
                    (
                        "microphone, loud everywhere",
                        ShotCatalog.history(seconds: seconds, framesPerSecond: 31.25) { _ in
                            (Self.flat(0), false)
                        }, .microphone, CGSize(width: 448, height: 436)
                    ),
                ]
                for (name, history, scale, size) in sounds {
                    let painter = RidgePainter(program: program)
                    let target = try Picture.target(
                        on: program.device, width: Int(size.width) * 2,
                        height: Int(size.height) * 2)
                    var times: [RidgeLook: [Double]] = [:]
                    // The looks take turns, so that other work on the GPU slows
                    // them all alike. The first frames are for warming up.
                    for frame in 0..<330 {
                        for look in RidgeLook.allCases {
                            let commands = try painter.encode(
                                drawing(history, .standard, scale: scale, look: look),
                                into: target, scale: 2)
                            commands.commit()
                            commands.waitUntilCompleted()
                            XCTAssertNil(commands.error)
                            guard frame >= 30 else { continue }
                            times[look, default: []].append(
                                (commands.gpuEndTime - commands.gpuStartTime) * 1000)
                        }
                    }
                    for look in RidgeLook.allCases {
                        let sorted = (times[look] ?? []).sorted()
                        let (median, high) = (
                            sorted[sorted.count / 2], sorted[sorted.count * 95 / 100]
                        )
                        print(
                            "ridge time \(name), \(Int(seconds)) s, \(look):",
                            String(format: "median %.2f ms, 95%% %.2f ms", median, high))
                    }
                }
            }
        }

        // MARK: Pictures to look at

        /// The whole graph from every side, for a person to judge: both panes'
        /// graphs, with their labels and marks. Draws only when
        /// `ASTAR_RIDGE_CAMERA_PICTURES` names a folder.
        func testCameraPictures() throws {
            guard
                let folder = ProcessInfo.processInfo.environment["ASTAR_RIDGE_CAMERA_PICTURES"]
            else { throw XCTSkip("ASTAR_RIDGE_CAMERA_PICTURES names no folder") }
            let program = try program()
            let calls = [448.0, 310, 278].map { CGSize(width: $0, height: 200) }
            let mics = [448.0, 310, 278].map { CGSize(width: $0, height: 228) }
            let sheets: [(String, SheetSound, [CGSize])] = [
                ("call", SheetSound(history: ShotCatalog.spectrumHistory), calls),
                (
                    "mic-three-tones",
                    SheetSound(history: ShotCatalog.micHistory, tones: ShotCatalog.micTones), mics
                ),
                (
                    "mic-comb",
                    SheetSound(history: ShotCatalog.combHistory, tones: ShotCatalog.combTones),
                    mics + [CGSize(width: 448, height: 436)]
                ),
            ]
            let level = [0.0, 20, 45, 60, 80, 84, 88, 90].map { RidgeCamera(elevation: $0) }
            let sides = [20.0, 60, 80, 90].flatMap { elevation in
                [-45.0, 45].map { RidgeCamera(elevation: elevation, turn: $0) }
            }
            for (name, sound, sizes) in sheets {
                for size in sizes {
                    for colors in RidgeColors.allCases {
                        let cells = try (level + sides).map {
                            try cell(sound, $0, colors, size, program)
                        }
                        try write(
                            Sheet(
                                title: "camera-final-\(name)-\(colors.rawValue)-"
                                    + "\(Int(size.width))x\(Int(size.height))", cells: cells),
                            to: folder)
                    }
                }
            }

            // The four looks, one to a row, from three angles.
            let threeAngles = [
                RidgeCamera.standard, RidgeCamera(elevation: 45),
                RidgeCamera(elevation: 40, turn: 25),
            ]
            for (name, sound, sizes) in sheets.prefix(2) {
                for colors in RidgeColors.allCases {
                    let cells = try RidgeLook.allCases.flatMap { look in
                        try threeAngles.map {
                            try cell(sound, $0, colors, look: look, sizes[0], program)
                        }
                    }
                    try write(
                        Sheet(
                            title: "looks-\(name)-\(colors.rawValue)", cells: cells,
                            namesLooks: true), to: folder)
                }
            }

            // The mouse going down and to the right, and then to the left.
            let pointer = [(0, 0), (15, 15), (35, 35), (60, 60), (100, 90), (150, 130)]
            let drag = (pointer + pointer.map { (-$0.0, $0.1) }.dropFirst()).map {
                RidgeCamera.standard.dragged(by: CGSize(width: $0.0, height: $0.1))
            }
            for (name, sound, sizes) in [sheets[0], sheets[2]] {
                let cells = try drag.map { try cell(sound, $0, .signal, sizes[0], program) }
                try write(Sheet(title: "camera-final-drag-\(name)", cells: cells), to: folder)
            }

            // The button after every legend there is.
            let turned = RidgeCamera(elevation: 50, turn: 25)
            for textSize in [DynamicTypeSize.large, .xxxLarge] {
                for width in [448.0, 278] {
                    let cells = try [sheets[0], sheets[2]].flatMap { sheet in
                        try RidgeColors.allCases.map {
                            try cell(
                                sheet.1, turned, $0,
                                CGSize(width: width, height: sheet.2[0].height), program)
                        }
                    }
                    #if os(iOS)
                        let device = "iphone"
                    #else
                        let device = "mac"
                    #endif
                    try write(
                        Sheet(
                            title: "camera-final-button-\(device)-\(Int(width))-"
                                + (textSize == .large ? "usual-text" : "xxxLarge-text"),
                            cells: cells, textSize: textSize), to: folder)
                }
            }

            // The guide's two, docs/site/images/.
            for (name, camera) in [
                ("turned", RidgeCamera(elevation: 60, turn: 25)),
                ("above", RidgeCamera(elevation: 90)),
            ] {
                let graph = SheetGraph(
                    cell: try cell(
                        sheets[0].1, camera, .signal, CGSize(width: 422, height: 200), program))
                try write(graph, named: "macos-spectrum-3d-\(name)", to: folder)
            }
        }

        private func write(_ sheet: Sheet, to folder: String) throws {
            try write(sheet, named: sheet.title, to: folder)
        }

        private func write(_ view: some View, named name: String, to folder: String) throws {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name).png")
            let file = try XCTUnwrap(
                CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(file, try XCTUnwrap(renderer.cgImage), nil)
            XCTAssertTrue(CGImageDestinationFinalize(file))
        }

        private struct SheetSound {
            let history: SpectrumHistory
            /// The microphone's notches. `nil` for a call.
            var tones: [Double]?
        }

        private struct SheetCell {
            let sound: SheetSound
            let camera: RidgeCamera
            let colors: RidgeColors
            let look: RidgeLook
            let size: CGSize
            /// An offscreen picture of SwiftUI's has no Metal layer in it, so
            /// the ridges come as a picture of their own.
            let ridges: CGImage
        }

        private func cell(
            _ sound: SheetSound, _ camera: RidgeCamera, _ colors: RidgeColors,
            look: RidgeLook = .outlines, _ size: CGSize, _ program: RidgeProgram
        ) throws -> SheetCell {
            let height = RidgeGeometry.drawingHeight(
                in: size.height,
                room: RidgeFrequencyMarks.room(
                    letterWidth: RidgeFrequencyMarks.usualLetterWidth,
                    hasRowAbove: sound.tones?.isEmpty == false))
            let target = try Picture.target(
                on: program.device, width: Int(size.width) * 2,
                height: Int((height - RidgeGeometry.topStrip) * 2))
            let commands = try RidgePainter(program: program).encode(
                drawing(
                    sound.history, camera, scale: sound.tones == nil ? .call : .microphone,
                    colors: colors, look: look),
                into: target, scale: 2)
            commands.commit()
            commands.waitUntilCompleted()
            XCTAssertNil(commands.error)
            return SheetCell(
                sound: sound, camera: camera, colors: colors, look: look, size: size,
                ridges: try Picture.image(of: target))
        }

        /// Three pictures to a row.
        private struct Sheet: View {
            let title: String
            let cells: [SheetCell]
            /// Of the graphs.
            var textSize = DynamicTypeSize.large
            var namesLooks = false

            var body: some View {
                VStack(alignment: .leading, spacing: 10) {
                    Text(title).font(.title3.bold())
                    ForEach(Array(stride(from: 0, to: cells.count, by: 3)), id: \.self) { first in
                        HStack(spacing: 10) {
                            ForEach(first..<min(first + 3, cells.count), id: \.self) { i in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(
                                        (namesLooks ? "\(cells[i].look.title), " : "")
                                            + name(cells[i].camera))
                                    SheetGraph(cell: cells[i], textSize: textSize)
                                }
                            }
                        }
                    }
                }
                .foregroundStyle(.white)
                .padding(12)
                .background(.black)
            }

            private func name(_ camera: RidgeCamera) -> String {
                "\(Int(camera.elevation))° up, \(Int(camera.turn))° round"
                    + (camera.isStandard ? " (today)" : "")
            }
        }

        /// One graph with everything the app puts on it.
        private struct SheetGraph: View {
            let cell: SheetCell
            var textSize = DynamicTypeSize.large

            var body: some View {
                let tones = cell.sound.tones
                RidgeGraph(
                    projection: RidgeProjection(cell.camera), topHz: tones == nil ? 7900 : 3900,
                    colors: cell.colors, showsDirections: tones == nil,
                    hasRowAbove: tones?.isEmpty == false,
                    // With large text the drawing is a little lower.
                    ridges: Image(decorative: cell.ridges, scale: 2).resizable()
                ) { projection in
                    if let tones {
                        MicRidgeMarks(
                            projection: projection, topHz: 3900, peaks: tones,
                            thresholdDbfs: -60, backgroundDbfs: -84)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if !cell.camera.isStandard {
                        RidgeResetCorner(
                            colors: cell.colors, showsDirections: tones == nil, reset: {})
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if tones == nil {
                        SpectrumViewSwitch(is3D: .constant(true), seconds: 3)
                            .padding(SpectrumViewSwitch.cornerInsets)
                            .darkWhen3D(true)
                    }
                }
                .frame(width: cell.size.width, height: cell.size.height)
                .dynamicTypeSize(textSize)
            }
        }
    }
#endif
