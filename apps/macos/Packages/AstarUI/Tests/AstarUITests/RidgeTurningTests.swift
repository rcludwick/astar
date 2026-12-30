// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import CoreGraphics
import XCTest

@testable import AstarUI

/// How far a drag turns the 3D spectrum.
final class RidgeDragRuleTests: XCTestCase {
    private func check(
        _ camera: RidgeCamera, _ elevation: Double, _ turn: Double, line: UInt = #line
    ) {
        XCTAssertEqual(camera.elevation, elevation, accuracy: 1e-9, line: line)
        XCTAssertEqual(camera.turn, turn, accuracy: 1e-9, line: line)
    }

    func testTheFrontEdgeFollowsThePointer() {
        let standard = RidgeCamera.standard
        check(standard.dragged(by: CGSize(width: 0, height: 100)), 60, 0)
        check(standard.dragged(by: CGSize(width: 100, height: 0)), 20, 30)
        check(standard.dragged(by: CGSize(width: -100, height: 0)), 20, -30)
        check(standard.dragged(by: CGSize(width: 0, height: -100)), 0, 0)
        check(standard.dragged(by: .zero), 20, 0)
    }

    /// What was dragged past a limit does not have to be dragged back.
    func testComingBackFromALimitRespondsAtOnce() {
        let up = RidgeCamera.standard.dragged(by: CGSize(width: 500, height: 500))
        check(up, 90, 45)
        check(up.dragged(by: CGSize(width: 0, height: -10)), 86, 45)
        check(up.dragged(by: CGSize(width: -10, height: 0)), 90, 42)
    }
}

#if os(macOS) && canImport(Metal)
    import AppKit
    import AstarCore
    import AstarTestSupport
    import Metal
    import SwiftUI

    /// Turning the 3D spectrum with the mouse, with real mouse events sent to
    /// a window that is never put on screen.
    @MainActor
    final class RidgeTurningTests: XCTestCase {
        override func setUp() async throws {
            guard MTLCreateSystemDefaultDevice() != nil else {
                throw XCTSkip("no Metal device on this machine")
            }
            try Host.checkItTakesTheMouse()
            // As VoiceOver does. SwiftUI says what is in a window only then.
            Self.tellAccessibility(true)
        }

        override func tearDown() async throws { Self.tellAccessibility(false) }

        private static func tellAccessibility(_ on: Bool) {
            NSApplication.shared.accessibilitySetValue(
                on, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        }

        // MARK: - A graph to turn

        /// Whether the page has the graph on it.
        @Observable
        final class Stage {
            var hasGraph = true
            /// SwiftUI cancels the gestures of what is disabled.
            var isEnabled = true
        }

        /// The microphone's graph in a hidden window, on preferences of its
        /// own.
        @MainActor
        private final class Graph {
            static let size = CGSize(width: 440, height: 200)
            let store: Store
            let screen = Screen()
            let gpu: RidgeGPU
            let fixed = SpectrumFixedHistory(ShotCatalog.micHistory)
            let stage = Stage()
            private(set) var host: Host!
            /// What the marks were drawn at each time, and whether the GPU
            /// drew then.
            private(set) var seen: [(camera: RidgeCamera, onGPU: Bool)] = []

            var camera: RidgeCamera? { seen.last?.camera }

            /// The newest frame given to the GPU.
            @MainActor
            private final class Last {
                var frame: (commands: MTLCommandBuffer, texture: MTLTexture)?
            }
            private let last = Last()

            /// `gpu` is another graph's, to share. Then that one's `screen`
            /// counts the frames of both.
            init(
                _ store: Store = Store(), renderer: RidgeRenderer? = nil,
                reduceMotion: Bool = false, gpu shared: RidgeGPU? = nil,
                load: @escaping @Sendable () throws -> RidgeProgram = { try RidgeProgram() }
            ) {
                self.store = store
                screen.showsAnyWindow = true
                var hooks = screen.hooks
                let count = hooks.willCommit
                hooks.willCommit = { [last] in
                    count($0, $1)
                    last.frame = ($0, $1)
                }
                gpu = shared ?? RidgeGPU(hooks: hooks, load: load)
                host = Host(
                    Page(stage: stage, graph: graph(renderer))
                        .environment(\._accessibilityReduceMotion, reduceMotion)
                        .defaultAppStorage(store),
                    size: Self.size, takesMouse: true)
            }

            /// The newest frame, without the marks and labels.
            func frame() throws -> Picture {
                let frame = try XCTUnwrap(last.frame)
                frame.commands.waitUntilCompleted()
                return try Picture(of: frame.texture, over: RidgePalette.panelRGB)
            }

            /// What a frame of the graph's size shows of `history`.
            func frame(
                of history: SpectrumHistory, _ camera: RidgeCamera, reduceMotion: Bool
            ) throws -> Picture {
                let surface = try XCTUnwrap(host.surface)
                let texture = try XCTUnwrap(last.frame).texture
                return try Picture(
                    gpu: RidgeDrawing(
                        history: history, reduceMotion: reduceMotion, scale: .microphone,
                        colors: .signal, camera: camera),
                    size: surface.bounds.size,
                    scale: texture.width / Int(surface.bounds.width),
                    program: XCTUnwrap(gpu.program))
            }

            private func graph(_ renderer: RidgeRenderer?) -> some View {
                SpectrumRidges(
                    history: SpectrumHistory(), topHz: 3900, scale: .microphone, colors: .signal,
                    showsDirections: false
                ) { projection in
                    let _ = self.seen.append((projection.camera, self.gpu.program != nil))
                    MicRidgeMarks(
                        projection: projection, topHz: 3900, peaks: ShotCatalog.micTones,
                        thresholdDbfs: -60, backgroundDbfs: -80)
                }
                .environment(\.spectrumFixedHistory, fixed)
                .environment(\.ridgeGPU, gpu)
                .environment(\.ridgeRenderer, renderer)
            }

            /// Lay out until `done`, for at most 5 seconds.
            func wait(until done: @escaping @MainActor () -> Bool) async {
                let end = Date().addingTimeInterval(5)
                repeat {
                    host.layOut()
                    try? await Task.sleep(nanoseconds: 5_000_000)
                } while !done() && Date() < end
            }

            /// Give what may follow time to happen.
            func settle() async {
                for _ in 0..<10 {
                    host.layOut()
                    try? await Task.sleep(nanoseconds: 5_000_000)
                }
            }

            func open() async {
                await wait { self.screen.frames > 0 }
                XCTAssertGreaterThan(screen.frames, 0)
                await settle()
            }

            func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double) {
                Mouse.send(type, x, y, to: host.window)
            }

            /// Press at (220, 60) and move in steps of 10 points or less.
            func press(andMove moved: CGSize) async {
                mouse(.leftMouseDown, 220, 60)
                let steps = Int((max(abs(moved.width), abs(moved.height)) / 10).rounded(.up))
                for step in 1...max(1, steps) {
                    let part = Double(step) / Double(max(1, steps))
                    mouse(.leftMouseDragged, 220 + moved.width * part, 60 + moved.height * part)
                    host.layOut()
                    await Task.yield()
                }
                await settle()
            }

            func release(_ moved: CGSize) async {
                mouse(.leftMouseUp, 220 + moved.width, 60 + moved.height)
                await settle()
            }

            func click(_ x: Double, _ y: Double, times: Int = 1) async {
                Mouse.click(x, y, times: times, in: host.window)
                await settle()
            }

            /// The labels VoiceOver finds in the graph.
            var labels: [String] { Self.labelled(in: host.view).map(\.label) }

            private static func labelled(in element: Any) -> [(label: String, element: NSObject)] {
                // SwiftUI's own elements have the methods and not the protocol.
                guard let element = element as? NSObject else { return [] }
                // Asked by name, and asking for one that is not there would
                // stop the whole run. If macOS drops them, nothing is found, and
                // the tests that look for the button fail.
                func value(_ name: String) -> Any? {
                    element.responds(to: NSSelectorFromString(name))
                        ? element.value(forKey: name) : nil
                }
                let label = value("accessibilityLabel") as? String ?? ""
                let children = value("accessibilityChildren") as? [Any] ?? []
                return (label.isEmpty ? [] : [(label, element)]) + children.flatMap(labelled)
            }

            private static let button = "Reset the 3D angle"
            var hasButton: Bool { labels.contains(Self.button) }

            /// Press the button as VoiceOver does, which leaves the mouse free.
            func pressButton() async throws {
                let button = try XCTUnwrap(
                    Self.labelled(in: host.view).first { $0.label == Self.button })
                let press = NSSelectorFromString("accessibilityPerformPress")
                struct NoWayToPress: Error {}
                guard button.element.responds(to: press) else { throw NoWayToPress() }
                _ = button.element.perform(press)
                await settle()
            }

            /// Everything but the Metal layer, which such pictures leave out.
            func picture() throws -> Picture { try host.picture() }
        }

        private struct Page<Content: View>: View {
            let stage: Stage
            let graph: Content

            var body: some View {
                if stage.hasGraph { graph.disabled(!stage.isEnabled) } else { Color.clear }
            }
        }

        /// Preferences that count what is written to them.
        private final class Store: UserDefaults, @unchecked Sendable {
            private(set) var writes: [String] = []

            convenience init() {
                // suite-guard-ok: a ScratchSuite's name
                self.init(suiteName: ScratchSuite("turning").name)!
            }

            override func set(_ value: Any?, forKey key: String) {
                writes.append(key)
                super.set(value, forKey: key)
            }

            override func set(_ value: Double, forKey key: String) {
                writes.append(key)
                super.set(value as NSNumber, forKey: key)
            }

            func remember(_ camera: RidgeCamera) {
                set(camera.elevation, forKey: SpectrumCameraPref.elevationKey)
                set(camera.turn, forKey: SpectrumCameraPref.turnKey)
                writes = []
            }

            var angle: [Double?] {
                [SpectrumCameraPref.elevationKey, SpectrumCameraPref.turnKey].map {
                    object(forKey: $0) as? Double
                }
            }
        }

        private func check(
            _ camera: RidgeCamera?, _ elevation: Double, _ turn: Double, line: UInt = #line
        ) {
            XCTAssertEqual(camera?.elevation ?? .nan, elevation, accuracy: 1e-6, line: line)
            XCTAssertEqual(camera?.turn ?? .nan, turn, accuracy: 1e-6, line: line)
        }

        private func check(
            _ store: Store, _ elevation: Double, _ turn: Double, line: UInt = #line
        ) {
            check(
                RidgeCamera(elevation: store.angle[0] ?? .nan, turn: store.angle[1] ?? .nan),
                elevation, turn, line: line)
        }

        // MARK: - Dragging

        func testADragTurnsTheGraphAndIsRememberedAtItsEnd() async throws {
            let graph = Graph()
            await graph.open()
            check(graph.camera, 20, 0)

            let moved = CGSize(width: 50, height: 100)
            let frames = graph.screen.frames
            await graph.press(andMove: moved)
            check(graph.camera, 60, 15)
            XCTAssertGreaterThan(graph.screen.frames, frames, "drawn on the way")
            XCTAssertGreaterThan(
                Set(graph.seen.map(\.camera.elevation)).count, 4, "drawn at angles between")
            XCTAssertEqual(graph.store.angle, [nil, nil])
            XCTAssertEqual(graph.store.writes, [])

            let before = graph.seen.count
            await graph.release(moved)
            check(graph.camera, 60, 15)
            // Not even for a moment is it anywhere else.
            for seen in graph.seen[before...] { check(seen.camera, 60, 15) }
            check(graph.store, 60, 15)
            XCTAssertEqual(
                graph.store.writes.sorted(), ["ui.spectrum3DElevation", "ui.spectrum3DTurn"])

            // The other pane's graph.
            let other = Graph(graph.store)
            await other.open()
            check(other.camera, 60, 15)
            XCTAssertTrue(other.hasButton)
        }

        /// A second drag goes on from where the first one ended.
        func testASecondDragGoesOnFromTheFirst() async {
            let graph = Graph()
            await graph.open()
            for _ in 0..<2 {
                let moved = CGSize(width: 50, height: 25)
                await graph.press(andMove: moved)
                await graph.release(moved)
            }
            check(graph.store, 40, 30)
            check(graph.camera, 40, 30)
        }

        func testAClickWithoutMovementChangesNothing() async {
            for start in [RidgeCamera.standard, RidgeCamera(elevation: 60, turn: 30)] {
                // The hand may slip a little.
                for slip in [0.0, 2] {
                    let graph = Graph()
                    if !start.isStandard { graph.store.remember(start) }
                    await graph.open()
                    await graph.press(andMove: CGSize(width: slip, height: 0))
                    await graph.release(CGSize(width: slip, height: 0))
                    XCTAssertEqual(graph.camera, start)
                    XCTAssertEqual(graph.store.writes, [])
                }
            }
        }

        /// The call ends during a drag: the angle that was shown is kept.
        func testAGraphThatGoesInMidDragKeepsItsAngle() async {
            let graph = Graph()
            await graph.open()
            await graph.press(andMove: CGSize(width: 50, height: 100))
            XCTAssertEqual(graph.store.angle, [nil, nil])
            graph.stage.hasGraph = false
            await graph.settle()
            check(graph.store, 60, 15)
        }

        /// SwiftUI takes the drag away, with the graph still there: the angle
        /// that was shown is kept, and what is left of the drag does nothing.
        func testACancelledDragKeepsItsAngle() async {
            let graph = Graph()
            await graph.open()
            await graph.press(andMove: CGSize(width: 50, height: 100))
            XCTAssertEqual(graph.store.angle, [nil, nil])
            graph.stage.isEnabled = false
            await graph.settle()
            check(graph.store, 60, 15)
            graph.mouse(.leftMouseDragged, 320, 60)
            await graph.release(CGSize(width: 100, height: 0))
            check(graph.store, 60, 15)
            check(graph.camera, 60, 15)
        }

        /// A broken import reads as an angle that can be drawn.
        func testABrokenStoredAngleIsStillDrawn() async {
            for (stored, elevation) in [("steep", 20.0), (500.0, 90), (Double.nan, 20)]
                as [(Any, Double)]
            {
                let graph = Graph()
                graph.store.set(stored, forKey: SpectrumCameraPref.elevationKey)
                await graph.open()
                check(graph.camera, elevation, 0)
            }
        }

        // MARK: - The way back

        func testADoubleClickGoesBack() async {
            let graph = Graph()
            graph.store.remember(RidgeCamera(elevation: 60, turn: 30))
            await graph.open()
            check(graph.camera, 60, 30)
            await graph.click(220, 60, times: 2)
            XCTAssertEqual(graph.camera, .standard)
            XCTAssertEqual(graph.store.angle, [nil, nil])
        }

        func testTheButtonGoesBack() async {
            let graph = Graph()
            graph.store.remember(RidgeCamera(elevation: 60, turn: 30))
            await graph.open()
            // It is the first thing in the corner here, 24 points across.
            await graph.click(4, 20)
            XCTAssertEqual(graph.camera, .standard)
            XCTAssertEqual(graph.store.angle, [nil, nil])
            XCTAssertFalse(graph.hasButton)
        }

        /// The button works in the middle of a drag too, and the drag goes on
        /// from the standard angle.
        func testAResetInMidDragDoesNotJump() async throws {
            for more in [0.0, 10] {
                let graph = Graph()
                await graph.open()
                await graph.press(andMove: CGSize(width: 50, height: 100))
                check(graph.camera, 60, 15)
                try await graph.pressButton()
                XCTAssertEqual(graph.camera, .standard)

                graph.mouse(.leftMouseDragged, 270, 160 + more)
                await graph.settle()
                check(graph.camera, 20 + 0.4 * more, 0)
                await graph.release(CGSize(width: 50, height: 100 + more))
                check(graph.camera, 20 + 0.4 * more, 0)
                if more == 0 {
                    XCTAssertEqual(graph.store.angle, [nil, nil])
                } else {
                    check(graph.store, 24, 0)
                }
            }
        }

        func testTheButtonIsThereOnlyForATurnedGraphOnTheGPU() async {
            let turned = Graph()
            turned.store.remember(RidgeCamera(elevation: 60, turn: 30))
            await turned.open()
            // The rest of the graph is a picture, and says nothing.
            XCTAssertEqual(turned.labels, ["Reset the 3D angle"])

            let standard = Graph()
            await standard.open()
            XCTAssertEqual(standard.labels, [])

            let shapes = Graph(turned.store, renderer: .shapes)
            await shapes.settle()
            XCTAssertEqual(shapes.camera, .standard)
            XCTAssertEqual(shapes.labels, [])
        }

        /// It comes during the drag, as soon as there is a way to go back.
        func testTheButtonComesWithTheDrag() async {
            let graph = Graph()
            await graph.open()
            XCTAssertFalse(graph.hasButton)
            await graph.press(andMove: CGSize(width: 0, height: 40))
            XCTAssertTrue(graph.hasButton)
            await graph.release(CGSize(width: 0, height: 40))
            XCTAssertTrue(graph.hasButton)
        }

        // MARK: - No GPU

        /// The shapes know one angle only, so there is nothing to drag.
        func testTheShapesDoNotTurn() async {
            let graph = Graph(renderer: .shapes)
            await graph.settle()
            await graph.press(andMove: CGSize(width: 50, height: 50))
            await graph.release(CGSize(width: 50, height: 50))
            XCTAssertEqual(graph.camera, .standard)
            XCTAssertEqual(graph.store.writes, [])
        }

        /// A frame fails while the graph is turned, and again in the middle of
        /// a drag. That costs the turning and nothing else: the GPU goes on
        /// drawing, at the standard angle, and the remembered angle stays.
        func testAFailedTurnedFrameCostsOnlyTheTurning() async throws {
            for isDragging in [false, true] {
                let graph = Graph()
                graph.store.remember(RidgeCamera(elevation: 60, turn: 30))
                await graph.open()
                check(graph.camera, 60, 30)
                let moved = CGSize(width: 20, height: 25)
                if isDragging {
                    await graph.press(andMove: moved)
                    check(graph.camera, 70, 36)
                }
                XCTAssertTrue(graph.hasButton)

                graph.screen.fault.fail(1, with: MTLCommandBufferError(.timeout))
                ShotCatalog.appendLoudReading(to: &graph.fixed.history)
                await graph.wait { graph.camera == .standard }
                await graph.settle()
                XCTAssertEqual(graph.camera, .standard)
                XCTAssertNotNil(graph.gpu.program, "\(isDragging)")
                XCTAssertNotNil(graph.host.surface)
                XCTAssertFalse(graph.hasButton)
                XCTAssertEqual(
                    try graph.frame().changes(
                        from: graph.frame(
                            of: graph.fixed.history, .standard, reduceMotion: false)), "")

                // Around the ridges, the same as a graph that was never turned.
                let usual = Graph()
                usual.fixed.history = graph.fixed.history
                await usual.open()
                XCTAssertEqual(
                    try graph.picture().changes(from: usual.picture()), "", "\(isDragging)")

                // The rest of the drag, one more and a double-click go nowhere.
                if isDragging { await graph.release(moved) }
                await graph.press(andMove: moved)
                await graph.release(moved)
                await graph.click(220, 60, times: 2)
                XCTAssertEqual(graph.camera, .standard)

                // It goes on drawing what comes.
                let frames = graph.screen.frames
                ShotCatalog.appendLoudReading(to: &graph.fixed.history)
                await graph.wait { graph.screen.frames > frames }
                XCTAssertGreaterThan(graph.screen.frames, frames)

                graph.stage.hasGraph = false
                await graph.settle()
                XCTAssertEqual(graph.store.angle, [60, 30])
                XCTAssertEqual(graph.store.writes, [])
            }
        }

        /// The mouse button goes up after the failure and before the graph has
        /// been drawn again.
        func testADragThatEndsRightAfterAFailureStoresNothing() async throws {
            let graph = Graph()
            await graph.open()
            let moved = CGSize(width: 50, height: 100)
            await graph.press(andMove: moved)
            check(graph.camera, 60, 15)
            graph.gpu.fail(MTLCommandBufferError(.timeout), cost: .turning)
            await graph.release(moved)
            XCTAssertEqual(graph.camera, .standard)
            XCTAssertEqual(graph.store.writes, [])
        }

        /// The other pane's graph draws with the same GPU. It stops turning too.
        func testAFailedTurnedFrameStopsTheOtherGraphToo() async throws {
            let graph = Graph()
            graph.store.remember(RidgeCamera(elevation: 60, turn: 30))
            await graph.open()
            let other = Graph(graph.store, gpu: graph.gpu)
            await other.wait { other.host.surface != nil }
            await other.settle()
            check(other.camera, 60, 30)
            XCTAssertTrue(other.hasButton)

            graph.screen.fault.fail(1, with: MTLCommandBufferError(.timeout))
            ShotCatalog.appendLoudReading(to: &graph.fixed.history)
            await graph.wait { graph.camera == .standard }
            await other.settle()
            XCTAssertEqual(other.camera, .standard)
            XCTAssertFalse(other.hasButton)
            XCTAssertNotNil(graph.gpu.program)
            XCTAssertNotNil(other.host.surface)
        }

        /// A GPU that can't do the usual angle either: then the shapes come,
        /// and nothing is ever drawn turned without the GPU.
        func testAGPUThatKeepsFailingIsGivenUp() async throws {
            let graph = Graph()
            graph.store.remember(RidgeCamera(elevation: 60, turn: 30))
            await graph.open()
            graph.screen.fault.error = MTLCommandBufferError(.timeout)
            ShotCatalog.appendLoudReading(to: &graph.fixed.history)
            await graph.wait { graph.gpu.program == nil && graph.host.surface == nil }
            XCTAssertNil(graph.gpu.program)
            XCTAssertNil(graph.host.surface)
            XCTAssertEqual(graph.seen.filter { !$0.onGPU && $0.camera != .standard }.count, 0)
            XCTAssertEqual(graph.camera, .standard)
            XCTAssertFalse(graph.hasButton)

            // The same picture as a graph that never had a GPU.
            let shapes = Graph(renderer: .shapes)
            shapes.fixed.history = graph.fixed.history
            await shapes.settle()
            XCTAssertEqual(try graph.picture().changes(from: shapes.picture()), "")
            XCTAssertEqual(graph.store.angle, [60, 30])
            XCTAssertEqual(graph.store.writes, [])
        }

        /// The GPU keeps the main thread waiting for a turned frame. The shapes
        /// come after that one wait, and the angle is kept for the next start.
        func testASlowTurnedFrameGivesUpTheGPUAndKeepsTheAngle() async throws {
            let store = Store()
            store.remember(RidgeCamera(elevation: 60, turn: 30))
            let graph = Graph(store)
            graph.screen.time = 100
            graph.screen.schedulingTakes = 0.5
            await graph.wait { graph.screen.waits > 0 && graph.host.surface == nil }
            await graph.settle()
            XCTAssertNil(graph.gpu.program)
            XCTAssertNil(graph.host.surface)
            XCTAssertEqual(graph.screen.waits, 1)
            XCTAssertEqual(graph.camera, .standard)
            XCTAssertFalse(graph.hasButton)
            XCTAssertEqual(store.angle, [60, 30])
            XCTAssertEqual(store.writes, [])
        }

        /// Without its shader there is no turning, and the rest is as always.
        func testABrokenTurnedShaderCostsOnlyTheTurning() async throws {
            let graph = Graph(load: { try RidgeProgram(turnedSource: "this is not a shader") })
            graph.store.remember(RidgeCamera(elevation: 60, turn: 30))
            await graph.open()
            XCTAssertNotNil(graph.host.surface)
            XCTAssertEqual(graph.camera, .standard)
            XCTAssertFalse(graph.hasButton)
            await graph.press(andMove: CGSize(width: 50, height: 50))
            await graph.release(CGSize(width: 50, height: 50))
            XCTAssertEqual(graph.camera, .standard)
            XCTAssertEqual(graph.store.angle, [60, 30])
            XCTAssertEqual(graph.store.writes, [])
        }

        // MARK: - Before the GPU is known to work

        /// Holds up the first try until it is opened.
        private final class Gate: @unchecked Sendable {
            private let semaphore = DispatchSemaphore(value: 0)
            func open() { semaphore.signal() }
            func wait() { semaphore.wait() }
        }

        /// A graph that was left turned shows its empty panel while the GPU is
        /// tried, and never the usual angle first. If the try fails, the shapes
        /// come.
        func testATurnedGraphDoesNotJumpWhenItOpens() async throws {
            for works in [true, false] {
                let gate = Gate()
                defer { gate.open() }
                // Remembered before the graph is there, as at a start.
                let store = Store()
                store.remember(RidgeCamera(elevation: 60, turn: 30))
                let graph = Graph(
                    store,
                    load: {
                        gate.wait()
                        guard works else { throw RidgeProgram.Failure.noDevice }
                        return try RidgeProgram()
                    })
                await graph.settle()
                XCTAssertEqual(graph.seen.count, 0, "nothing at any angle yet")
                XCTAssertEqual(graph.labels, [])
                let panel = Host(RidgePanel(), size: Graph.size)
                XCTAssertEqual(try graph.picture().changes(from: panel.picture()), "")

                gate.open()
                await graph.wait { !graph.seen.isEmpty }
                await graph.settle()
                let expected = works ? RidgeCamera(elevation: 60, turn: 30) : .standard
                XCTAssertGreaterThan(graph.seen.count, 0)
                XCTAssertEqual(graph.seen.filter { $0.camera != expected }.count, 0, "\(works)")
                XCTAssertEqual(graph.hasButton, works)
                XCTAssertEqual(graph.host.surface != nil, works)
                XCTAssertNotEqual(try graph.picture().changes(from: panel.picture()), "")
            }
        }

        /// At the usual angle the shapes stand in from the start, as ever.
        func testAGraphAtTheUsualAngleIsThereAtOnce() async throws {
            let gate = Gate()
            defer { gate.open() }
            let graph = Graph(load: {
                gate.wait()
                return try RidgeProgram()
            })
            await graph.settle()
            XCTAssertEqual(graph.camera, .standard)
            XCTAssertNil(graph.host.surface)
            let shapes = Graph(renderer: .shapes)
            await shapes.settle()
            XCTAssertEqual(try graph.picture().changes(from: shapes.picture()), "")
        }

        // MARK: - Reduce Motion

        /// A drag changes the picture at once. The lines, which move in steps
        /// then, are where they were, though a little time has passed.
        func testWithReduceMotionADragTurnsAndTheLinesStandStill() async throws {
            let graph = Graph(reduceMotion: true)
            await graph.open()
            let before = graph.fixed.history
            let first = try graph.frame()
            XCTAssertEqual(
                first.changes(from: try graph.frame(of: before, .standard, reduceMotion: true)),
                "")

            graph.fixed.history.append([], isTransmit: false, elapsed: 0.01)
            let after = graph.fixed.history
            await graph.press(andMove: CGSize(width: 60, height: 60))
            check(graph.camera, 44, 18)
            let camera = try XCTUnwrap(graph.camera)
            let turned = try graph.frame()
            XCTAssertGreaterThan(turned.meanDifference(from: first).max(), 1)
            XCTAssertEqual(
                turned.changes(from: try graph.frame(of: before, camera, reduceMotion: true)), "")
            // Without Reduce Motion they would have moved on.
            XCTAssertNotEqual(
                turned.changes(from: try graph.frame(of: after, camera, reduceMotion: false)), "")

            await graph.release(CGSize(width: 60, height: 60))
            check(graph.store, 44, 18)
            XCTAssertEqual(try graph.frame().changes(from: turned), "", "no after-glide")
        }

        // MARK: - The page

        /// Takes the place of the page's scroll view, which does not scroll in
        /// a window that isn't on screen.
        private final class ScrollCounter: NSView {
            private(set) var turns = 0
            override func scrollWheel(with event: NSEvent) { turns += 1 }
        }

        /// Turning the wheel over the graph is left to the page it is on.
        func testTheWheelStillScrollsThePage() async throws {
            let graph = Graph()
            await graph.open()
            let page = ScrollCounter(frame: graph.host.view.frame)
            graph.host.window.contentView = page
            page.addSubview(graph.host.view)
            await graph.settle()
            let wheel = try XCTUnwrap(
                CGEvent(
                    scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -40,
                    wheel2: 0, wheel3: 0))
            let event = try XCTUnwrap(NSEvent(cgEvent: wheel))
            let over = try XCTUnwrap(page.hitTest(CGPoint(x: 220, y: 100)))
            XCTAssertFalse(over === page)
            over.scrollWheel(with: event)
            await graph.settle()
            XCTAssertEqual(page.turns, 1)
            XCTAssertEqual(graph.camera, .standard)
            XCTAssertEqual(graph.store.writes, [])
        }
    }

    /// Dragging the graph in the main window during a call: it has nothing to
    /// do with push-to-talk, and push-to-talk goes on working.
    @MainActor
    final class RidgeTurningKeysTests: XCTestCase {
        private var env: ShotEnvironment!
        private var host: Host!
        private var graph = CGRect.zero

        override func setUp() async throws {
            guard MTLCreateSystemDefaultDevice() != nil else {
                throw XCTSkip("no Metal device on this machine")
            }
            try Host.checkItTakesTheMouse()
            _ = NSApplication.shared
            let env = ShotEnvironment()
            self.env = env
            env.defaults.set(true, forKey: "ui.spectrumExpanded")
            env.defaults.set(true, forKey: "ui.spectrum3D")
            ShotCatalog.receiving(env)
            let screen = Screen()
            screen.showsAnyWindow = true
            let gpu = RidgeGPU(hooks: screen.hooks)
            let host = Host(
                env.wrap(
                    MainPanel().environment(\.ridgeRenderer, nil).environment(\.ridgeGPU, gpu),
                    scheme: .light), size: CGSize(width: 420, height: 900), takesMouse: true)
            self.host = host
            let end = Date().addingTimeInterval(5)
            while screen.frames == 0, Date() < end { await settle() }
            let surface = try XCTUnwrap(host.surface)
            let place = surface.convert(surface.bounds, to: nil)
            graph = CGRect(
                x: place.minX, y: 900 - place.maxY, width: place.width, height: place.height)
            XCTAssertGreaterThan(graph.height, 150)
        }

        override func tearDown() async throws {
            host?.window.contentView = nil
            host = nil
            env?.tearDown()
            env = nil
        }

        private func settle() async {
            for _ in 0..<10 {
                host.layOut()
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }

        private func mouse(_ type: NSEvent.EventType, _ at: CGPoint) {
            Mouse.send(type, at.x, at.y, to: host.window)
        }

        private func space(_ type: NSEvent.EventType) throws {
            NSApp.sendEvent(
                try XCTUnwrap(
                    NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: host.window.windowNumber, context: nil, characters: " ",
                        charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)))
        }

        private var turned: Double? {
            env.defaults.object(forKey: SpectrumCameraPref.elevationKey) as? Double
        }

        /// A place on the push-to-talk button, found by pressing down the
        /// window until the station is keyed. That it is found shows that a
        /// press would be noticed.
        private func pushToTalk() async throws -> CGPoint {
            for y in stride(from: graph.maxY + 10, to: 890, by: 8) {
                let place = CGPoint(x: 80, y: y)
                let before = env.station.keyed.count
                mouse(.leftMouseDown, place)
                mouse(.leftMouseUp, place)
                await settle()
                if env.station.keyed.count > before {
                    XCTAssertEqual(Array(env.station.keyed.dropFirst(before)), [true, false])
                    return place
                }
            }
            struct NotFound: Error {}
            throw NotFound()
        }

        func testDraggingNeverKeys() async throws {
            let button = try await pushToTalk()
            let (keyed, stops) = (env.station.keyed.count, env.station.stops)
            let start = CGPoint(x: graph.midX, y: graph.midY)

            // A whole drag.
            mouse(.leftMouseDown, start)
            for step in 1...10 {
                mouse(.leftMouseDragged, CGPoint(x: start.x, y: start.y + Double(step) * 4))
            }
            await settle()
            mouse(.leftMouseUp, CGPoint(x: start.x, y: start.y + 40))
            await settle()
            XCTAssertEqual(try XCTUnwrap(turned), 36, accuracy: 1e-6)

            // A double-click.
            Mouse.click(start.x, start.y, times: 2, in: host.window)
            await settle()
            XCTAssertNil(turned)

            // A drag that ends over the button.
            mouse(.leftMouseDown, start)
            for step in 1...10 {
                let part = Double(step) / 10
                mouse(
                    .leftMouseDragged,
                    CGPoint(
                        x: start.x + (button.x - start.x) * part,
                        y: start.y + (button.y - start.y) * part))
            }
            await settle()
            mouse(.leftMouseUp, button)
            await settle()
            XCTAssertNotNil(turned)

            XCTAssertEqual(env.station.keyed.count, keyed)
            XCTAssertEqual(env.station.stops, stops)
        }

        /// Every event of the drag comes back before the next is sent. A loop
        /// that waited for the release would never return from the press.
        func testSpaceKeysDuringADrag() async throws {
            let start = CGPoint(x: graph.midX, y: graph.midY)
            let before = env.station.keyed.count
            mouse(.leftMouseDown, start)
            mouse(.leftMouseDragged, CGPoint(x: start.x + 20, y: start.y))
            await settle()
            XCTAssertEqual(env.station.keyed.count, before)
            try space(.keyDown)
            await settle()
            XCTAssertEqual(Array(env.station.keyed.dropFirst(before)), [true])
            mouse(.leftMouseDragged, CGPoint(x: start.x + 40, y: start.y))
            await settle()
            XCTAssertEqual(Array(env.station.keyed.dropFirst(before)), [true])
            try space(.keyUp)
            await settle()
            XCTAssertEqual(Array(env.station.keyed.dropFirst(before)), [true, false])
            mouse(.leftMouseUp, CGPoint(x: start.x + 40, y: start.y))
            await settle()
            XCTAssertEqual(Array(env.station.keyed.dropFirst(before)), [true, false])
            XCTAssertEqual(
                env.defaults.double(forKey: SpectrumCameraPref.turnKey), 12, accuracy: 1e-6)
        }
    }

    /// Mouse events for a window that is never put on screen.
    @MainActor
    enum Mouse {
        /// `x` and `y` are counted from the top left corner of the window.
        static func send(
            _ type: NSEvent.EventType, _ x: Double, _ y: Double, to window: NSWindow,
            clicks: Int = 1, at time: TimeInterval = ProcessInfo.processInfo.systemUptime
        ) {
            let height = window.contentView?.bounds.height ?? 0
            guard
                let event = NSEvent.mouseEvent(
                    with: type, location: CGPoint(x: x, y: height - y), modifierFlags: [],
                    timestamp: time,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1)
            else { return XCTFail("no event") }
            window.sendEvent(event)
        }

        /// Clicks 0.1 seconds apart by their own times, so that a slow Mac
        /// does not make single clicks of a double-click.
        static func click(_ x: Double, _ y: Double, times: Int, in window: NSWindow) {
            let start = ProcessInfo.processInfo.systemUptime
            for click in 1...times {
                let down = start + 0.1 * Double(click - 1)
                send(.leftMouseDown, x, y, to: window, clicks: click, at: down)
                send(.leftMouseUp, x, y, to: window, clicks: click, at: down + 0.05)
            }
        }
    }
#endif
