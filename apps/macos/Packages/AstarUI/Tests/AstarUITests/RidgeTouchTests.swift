// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(iOS) && canImport(Metal)
    import AstarCore
    import AstarTestSupport
    import Metal
    import SwiftUI
    import UIKit
    import XCTest

    @testable import AstarUI

    /// What a touch on the 3D spectrum is for.
    final class RidgeTouchRuleTests: XCTestCase {
        private func check(
            _ touches: Int, _ width: Double, _ height: Double, _ expected: RidgeTouch,
            line: UInt = #line
        ) {
            for (x, y) in [(1.0, 1.0), (-1, 1), (1, -1), (-1, -1)] {
                XCTAssertEqual(
                    RidgeTouch.decide(
                        touches: touches, moved: CGSize(width: x * width, height: y * height)),
                    expected, line: line)
            }
        }

        func testLessThanTenPointsDecideNothing() {
            check(1, 9, 0, .undecided)
            check(1, 0, 9, .undecided)
            check(1, 7, 7, .undecided)
            check(2, 0, 9, .undecided)
            check(1, 10, 0, .turn)
        }

        func testOneFingerTurnsSidewaysAndScrollsOtherwise() {
            check(1, 12, 5, .turn)
            check(1, 5, 12, .notOurs)
            check(1, 12, 12, .notOurs)
        }

        func testTwoFingersChangeTheHeightWhicheverWayTheyGo() {
            check(2, 3, 12, .height)
            check(2, 12, 3, .height)
        }
    }

    /// Turning the 3D spectrum with fingers.
    ///
    /// These tests run without an app, and only an app hands touches on to
    /// recognizers and tells what comes of it. So they do both by hand, with a
    /// recognizer like the graph's own on the graph's own view.
    ///
    /// So nothing here covers the link between the graph's own recognizers and
    /// what they call, their target and action. If it were gone, these tests
    /// would still pass and fingers would do nothing.
    @MainActor
    final class RidgeTouchTests: XCTestCase {
        override func setUp() async throws {
            guard MTLCreateSystemDefaultDevice() != nil else {
                throw XCTSkip("no Metal device in this simulator")
            }
        }

        // MARK: - A graph to touch

        private final class Finger: UITouch {
            var place: CGPoint
            var now = UITouch.Phase.began
            private let on: UIView?

            init(on view: UIView?, _ x: Double, _ y: Double) {
                on = view
                place = CGPoint(x: x, y: y)
                super.init()
            }

            override var phase: UITouch.Phase { now }
            override var view: UIView? { on }
            override func location(in view: UIView?) -> CGPoint { place }
        }

        /// Without an app, UIKit's own `state` stays as it is, whatever it is
        /// set to.
        private final class ByHand: RidgeTouchRecognizer {
            private var now = UIGestureRecognizer.State.possible
            override var state: UIGestureRecognizer.State {
                get { now }
                set { now = newValue }
            }
        }

        /// Whether the page has the graph on it, and whether it can be used.
        @Observable
        final class Stage {
            var hasGraph = true
            var isDisabled = false
        }

        /// The microphone's graph on a page that scrolls, on preferences of
        /// its own.
        @MainActor
        private final class Graph {
            let defaults = ScratchSuite("touch").defaults
            let screen = Screen()
            let fixed = SpectrumFixedHistory(ShotCatalog.micHistory)
            let stage = Stage()
            private(set) var cameras: [RidgeCamera] = []
            private(set) var window: UIWindow!
            private(set) var recognizer: RidgeTouchRecognizer!
            private(set) var coordinator: RidgeTurningArea.Coordinator!

            var camera: RidgeCamera? { cameras.last }
            var view: UIView { recognizer.view! }
            /// The page the graph is on.
            var page: UIScrollView? {
                sequence(first: view, next: \.superview).lazy.compactMap { $0 as? UIScrollView }
                    .first
            }

            init(_ camera: RidgeCamera = .standard) async throws {
                if !camera.isStandard {
                    defaults.set(camera.elevation, forKey: SpectrumCameraPref.elevationKey)
                    defaults.set(camera.turn, forKey: SpectrumCameraPref.turnKey)
                }
                screen.showsAnyWindow = true
                let graph = SpectrumRidges(
                    history: SpectrumHistory(), topHz: 3900, scale: .microphone, colors: .signal,
                    showsDirections: false
                ) { projection in
                    let _ = self.cameras.append(projection.camera)
                    EmptyView()
                }
                window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
                window.rootViewController = UIHostingController(
                    rootView: Page(stage: stage, graph: graph)
                        .environment(\.spectrumFixedHistory, fixed)
                        .environment(\.ridgeGPU, RidgeGPU(hooks: screen.hooks))
                        .environment(\.ridgeRenderer, nil)
                        .defaultAppStorage(defaults))
                window.isHidden = false
                var real: RidgeTouchRecognizer?
                let end = Date().addingTimeInterval(10)
                while real == nil, Date() < end {
                    await settle()
                    real = window.recognizers.compactMap { $0 as? RidgeTouchRecognizer }.first
                }
                coordinator = try XCTUnwrap(
                    real?.delegate as? RidgeTurningArea.Coordinator,
                    "nothing on the graph takes touches")
                recognizer = ByHand()
                recognizer.delegate = coordinator
                real?.view?.addGestureRecognizer(recognizer)
            }

            func settle() async {
                for _ in 0..<10 {
                    window.layoutIfNeeded()
                    try? await Task.sleep(nanoseconds: 5_000_000)
                }
            }

            func finger(_ x: Double = 200, _ y: Double = 100) -> Finger {
                Finger(on: view, x, y)
            }

            func down(_ fingers: Finger...) {
                recognizer.touchesBegan(Set(fingers), with: UIEvent())
            }

            func move(_ finger: Finger, _ x: Double, _ y: Double) {
                move([finger], x, y)
            }

            func move(_ fingers: [Finger], _ x: Double, _ y: Double) {
                for finger in fingers {
                    finger.place.x += x
                    finger.place.y += y
                }
                recognizer.touchesMoved(Set(fingers), with: UIEvent())
                tell()
            }

            func up(_ fingers: Finger...) {
                recognizer.touchesEnded(Set(fingers), with: UIEvent())
                tell()
            }

            func cancel(_ fingers: Finger...) {
                recognizer.touchesCancelled(Set(fingers), with: UIEvent())
                tell()
            }

            /// Tell the graph what came of the touches, as an app would.
            private func tell() {
                switch recognizer.state {
                case .began, .changed, .ended, .cancelled: coordinator.turned(recognizer)
                default: break
                }
            }

            var stored: [Double?] {
                [SpectrumCameraPref.elevationKey, SpectrumCameraPref.turnKey].map {
                    defaults.object(forKey: $0) as? Double
                }
            }
        }

        private struct Page<Content: View>: View {
            let stage: Stage
            let graph: Content

            var body: some View {
                ScrollView {
                    VStack(spacing: 0) {
                        if stage.hasGraph { graph.frame(height: 200) }
                        Color.clear.frame(height: 2000)
                    }
                }
                .disabled(stage.isDisabled)
            }
        }

        private func check(
            _ camera: RidgeCamera?, _ elevation: Double, _ turn: Double, line: UInt = #line
        ) {
            XCTAssertEqual(camera?.elevation ?? .nan, elevation, accuracy: 1e-6, line: line)
            XCTAssertEqual(camera?.turn ?? .nan, turn, accuracy: 1e-6, line: line)
        }

        private func check(
            _ stored: [Double?], _ elevation: Double, _ turn: Double, line: UInt = #line
        ) {
            check(
                RidgeCamera(elevation: stored[0] ?? .nan, turn: stored[1] ?? .nan), elevation,
                turn, line: line)
        }

        // MARK: - Fingers on the graph

        /// The front edge goes with the finger, and what the finger does up or
        /// down meanwhile doesn't count. The angle is stored at the end.
        func testOneFingerTurnsTheGraph() async throws {
            let graph = try await Graph()
            let finger = graph.finger()
            graph.down(finger)
            graph.move(finger, 9, 0)
            XCTAssertEqual(graph.recognizer.state, .possible)
            graph.move(finger, 11, 5)
            await graph.settle()
            check(graph.camera, 20, 6)
            graph.move(finger, 30, 60)
            await graph.settle()
            check(graph.camera, 20, 15)
            XCTAssertEqual(graph.stored, [nil, nil])
            graph.move(finger, -100, 0)
            await graph.settle()
            check(graph.camera, 20, -15)
            graph.up(finger)
            await graph.settle()
            check(graph.camera, 20, -15)
            check(graph.stored, 20, -15)
        }

        /// By the middle of the two, wherever each of them goes.
        func testTwoFingersChangeTheHeight() async throws {
            let graph = try await Graph()
            let (one, two) = (graph.finger(150), graph.finger(250))
            graph.down(one, two)
            // Apart, so the middle stays where it is.
            for _ in 0..<4 {
                graph.move(one, -8, 0)
                graph.move(two, 8, 0)
            }
            XCTAssertEqual(graph.recognizer.state, .possible)
            graph.move([one, two], 20, 50)
            await graph.settle()
            check(graph.camera, 40, 0)
            graph.move(one, 0, 50)
            await graph.settle()
            check(graph.camera, 50, 0)
            graph.up(two)
            await graph.settle()
            check(graph.camera, 50, 0)
            check(graph.stored, 50, 0)
        }

        /// It may come a moment after the first, as long as nothing is
        /// decided. The middle counts from where it is then.
        func testTheSecondFingerMayComeLater() async throws {
            let graph = try await Graph()
            let (one, two) = (graph.finger(150), graph.finger(250))
            graph.down(one)
            graph.move(one, 0, 8)
            graph.down(two)
            graph.move([one, two], 0, 9)
            XCTAssertEqual(graph.recognizer.state, .possible)
            graph.move([one, two], 0, 11)
            await graph.settle()
            check(graph.camera, 28, 0)
        }

        func testASecondFingerAfterATurnBeganChangesNothing() async throws {
            let graph = try await Graph()
            let (one, two) = (graph.finger(150), graph.finger(250))
            graph.down(one)
            graph.move(one, 20, 0)
            graph.down(two)
            graph.move(two, 50, 50)
            await graph.settle()
            check(graph.camera, 20, 6)
            graph.up(two)
            await graph.settle()
            XCTAssertEqual(graph.stored, [nil, nil])
            graph.move(one, 20, 0)
            await graph.settle()
            check(graph.camera, 20, 12)
            graph.up(one)
            await graph.settle()
            check(graph.stored, 20, 12)
        }

        /// UIKit has always said when a finger is gone. If it ever didn't, the
        /// next one would be taken for a second finger, and change the height.
        func testAFingerThatIsGoneIsNotCounted() async throws {
            for phase in [UITouch.Phase.ended, .cancelled] {
                let graph = try await Graph()
                let (gone, finger) = (graph.finger(150), graph.finger(250))
                graph.down(gone)
                gone.now = phase
                graph.down(finger)
                graph.move(finger, 20, 0)
                await graph.settle()
                check(graph.camera, 20, 6)
            }
        }

        /// The page can have the finger as soon as it is known to be its own.
        func testAFingerThatIsNotForTheGraphIsLetGoAtOnce() async throws {
            for (x, y) in [(5.0, 12.0), (12, 12), (0, -10)] {
                let graph = try await Graph()
                let finger = graph.finger()
                graph.down(finger)
                finger.place.x += x
                finger.place.y += y
                graph.recognizer.touchesMoved([finger], with: UIEvent())
                XCTAssertEqual(graph.recognizer.state, .failed)
                graph.move(finger, 100, 0)
                graph.up(finger)
                XCTAssertEqual(graph.recognizer.state, .failed)
                await graph.settle()
                XCTAssertEqual(graph.camera, .standard)
                XCTAssertEqual(graph.stored, [nil, nil])
            }
        }

        /// A tap is over without having been anything.
        func testATapLeavesNothingWaiting() async throws {
            for isCancelled in [false, true] {
                let graph = try await Graph()
                let finger = graph.finger()
                graph.down(finger)
                graph.move(finger, 3, 0)
                if isCancelled { graph.cancel(finger) } else { graph.up(finger) }
                XCTAssertEqual(graph.recognizer.state, .failed)
                await graph.settle()
                XCTAssertEqual(graph.camera, .standard)
                XCTAssertEqual(graph.stored, [nil, nil])
            }
        }

        /// A call from a friend, or the control center: the angle that was
        /// shown is kept. Where the finger was by then doesn't count.
        func testACancelledTouchKeepsItsAngle() async throws {
            let graph = try await Graph()
            let finger = graph.finger()
            graph.down(finger)
            graph.move(finger, 50, 0)
            finger.place.x += 50
            graph.cancel(finger)
            await graph.settle()
            check(graph.camera, 20, 15)
            check(graph.stored, 20, 15)
        }

        func testAGraphThatGoesInMidTouchKeepsItsAngle() async throws {
            let graph = try await Graph()
            let finger = graph.finger()
            graph.down(finger)
            graph.move(finger, 50, 0)
            await graph.settle()
            graph.stage.hasGraph = false
            await graph.settle()
            check(graph.stored, 20, 15)
        }

        /// A page that can't be used takes no touches, and one that can again
        /// does.
        func testADisabledPageTakesNoTouches() async throws {
            let graph = try await Graph()
            let own = (graph.view.gestureRecognizers ?? []).filter { !($0 is ByHand) }
            XCTAssertEqual(own.count, 2)
            XCTAssertEqual(own.map(\.isEnabled), [true, true])
            for isDisabled in [true, false] {
                graph.stage.isDisabled = isDisabled
                await graph.settle()
                XCTAssertEqual(own.map(\.isEnabled), [!isDisabled, !isDisabled])
            }
        }

        // MARK: - The way back

        func testADoubleTapGoesBack() async throws {
            let graph = try await Graph(RidgeCamera(elevation: 60, turn: 30))
            check(graph.camera, 60, 30)
            let taps = try XCTUnwrap(
                graph.view.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer })
            XCTAssertEqual(taps.map(\.numberOfTapsRequired), [2])
            XCTAssertEqual(taps.map(\.numberOfTouchesRequired), [1])
            XCTAssertTrue(taps[0].delegate === graph.coordinator)
            graph.coordinator.doubleTapped()
            await graph.settle()
            XCTAssertEqual(graph.camera, .standard)
            XCTAssertEqual(graph.stored, [nil, nil])
        }

        /// The button works while a finger turns the graph, and the turning
        /// goes on from the standard angle. It doesn't jump back.
        func testAResetInMidTouchDoesNotJump() async throws {
            for more in [0.0, 10] {
                let graph = try await Graph(RidgeCamera(elevation: 60, turn: 0))
                let finger = graph.finger()
                graph.down(finger)
                graph.move(finger, 50, 0)
                await graph.settle()
                check(graph.camera, 60, 15)
                // As the button does, which has the same `reset`.
                graph.coordinator.area.reset()
                await graph.settle()
                XCTAssertEqual(graph.camera, .standard)

                graph.move(finger, more, 0)
                await graph.settle()
                check(graph.camera, 20, 0.3 * more)
                graph.up(finger)
                await graph.settle()
                check(graph.camera, 20, 0.3 * more)
                if more == 0 {
                    XCTAssertEqual(graph.stored, [nil, nil])
                } else {
                    check(graph.stored, 20, 3)
                }
            }
        }

        // MARK: - Other recognizers

        /// A finger on push-to-talk is on another view. It is never the
        /// graph's second finger, or its first.
        func testAFingerSomewhereElseDoesNotCount() async throws {
            let graph = try await Graph()
            let (thumb, finger) = (
                Finger(on: graph.window, 100, 500), graph.finger()
            )
            graph.down(thumb)
            graph.move(thumb, 50, 0)
            XCTAssertEqual(graph.recognizer.state, .possible)
            graph.down(finger, thumb)
            graph.move(thumb, 50, 0)
            graph.move(finger, 20, 0)
            await graph.settle()
            check(graph.camera, 20, 6)
            graph.up(thumb)
            XCTAssertNotEqual(graph.recognizer.state, .ended)
            graph.up(finger)
            await graph.settle()
            check(graph.stored, 20, 6)
        }

        /// The page's scrolling waits until it is known what a finger on the
        /// graph is for.
        func testThePageWaitsForTheGraph() async throws {
            let graph = try await Graph()
            let page = try XCTUnwrap(graph.page)
            XCTAssertTrue(waits(page.panGestureRecognizer, for: graph.recognizer))
            XCTAssertFalse(together(page.panGestureRecognizer, graph.recognizer))
            // A tap that became a turn is no tap.
            for one in graph.view.gestureRecognizers ?? [] {
                if one is UITapGestureRecognizer {
                    XCTAssertFalse(waits(page.panGestureRecognizer, for: one))
                }
                for other in graph.view.gestureRecognizers ?? [] {
                    XCTAssertFalse(together(one, other))
                }
            }
        }

        /// Nothing in the main window's call waits for a finger on the graph,
        /// is stopped by it or stops it, except the page's scrolling. That
        /// goes for push-to-talk, whatever SwiftUI makes it of.
        func testPushToTalkHasNothingToDoWithTheGraph() async throws {
            let env = ShotEnvironment()
            defer { env.tearDown() }
            env.defaults.set(true, forKey: "ui.spectrumExpanded")
            env.defaults.set(true, forKey: "ui.spectrum3D")
            ShotCatalog.receiving(env)
            let screen = Screen()
            screen.showsAnyWindow = true
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
            window.rootViewController = UIHostingController(
                rootView: env.wrap(
                    MainPanel().environment(\.ridgeRenderer, nil)
                        .environment(\.ridgeGPU, RidgeGPU(hooks: screen.hooks)), scheme: .light))
            window.isHidden = false
            var ours: [UIGestureRecognizer] = []
            let end = Date().addingTimeInterval(10)
            while ours.isEmpty, Date() < end {
                window.layoutIfNeeded()
                try? await Task.sleep(nanoseconds: 20_000_000)
                ours =
                    window.recognizers.first { $0 is RidgeTouchRecognizer }?.view?
                    .gestureRecognizers ?? []
            }
            XCTAssertEqual(ours.count, 2)

            // One of each kind a button can be made of, beside those that are
            // there now.
            let made = [
                UIGestureRecognizer(), UILongPressGestureRecognizer(), UIPanGestureRecognizer(),
                UITapGestureRecognizer(),
            ]
            made.forEach(window.addGestureRecognizer)
            let others = window.recognizers.filter { !ours.contains($0) }
            XCTAssertGreaterThan(others.count, made.count)
            for one in ours {
                XCTAssertFalse(one.cancelsTouchesInView)
                XCTAssertFalse(one.delaysTouchesBegan)
                XCTAssertFalse(one.delaysTouchesEnded)
                for other in others {
                    let scrolls = (other.view as? UIScrollView)?.panGestureRecognizer === other
                    XCTAssertEqual(together(one, other), !scrolls, "\(one), \(other)")
                    XCTAssertEqual(
                        waits(other, for: one), scrolls && one is RidgeTouchRecognizer,
                        "\(one), \(other)")
                    XCTAssertFalse(waits(one, for: other), "\(one), \(other)")
                }
            }
            XCTAssertEqual(env.station.keyed, [])
        }

        /// What `other` says about it is not asked. SwiftUI's own say nothing.
        private func waits(_ other: UIGestureRecognizer, for one: UIGestureRecognizer) -> Bool {
            one.shouldBeRequiredToFail(by: other)
                || one.delegate?.gestureRecognizer?(one, shouldBeRequiredToFailBy: other) == true
                || other.delegate?.gestureRecognizer?(other, shouldRequireFailureOf: one) == true
        }

        private func together(_ one: UIGestureRecognizer, _ other: UIGestureRecognizer) -> Bool {
            one.delegate?.gestureRecognizer?(one, shouldRecognizeSimultaneouslyWith: other) == true
        }
    }

    extension UIView {
        /// All that are in the view and what is in it.
        fileprivate var recognizers: [UIGestureRecognizer] {
            (gestureRecognizers ?? []) + subviews.flatMap(\.recognizers)
        }
    }
#endif
