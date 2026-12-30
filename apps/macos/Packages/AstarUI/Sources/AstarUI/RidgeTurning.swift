// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

#if os(iOS)
    import UIKit
#endif

extension RidgeCamera {
    /// The angle after the pointer has moved by `step` points: the front edge
    /// goes along with it. To the right turns it to the right, and down raises
    /// the camera. At a limit it stops, and a step back responds at once.
    func dragged(by step: CGSize) -> RidgeCamera {
        RidgeCamera(
            nearestElevation: elevation + 0.4 * step.height, turn: turn + 0.3 * step.width)
    }
}

/// The angle a person has turned the 3D spectrum to. Both panes' graphs share
/// it.
///
/// During a drag it is kept here, and only its end is written to the
/// preferences, which would otherwise be written at every movement.
struct RidgeAngle: DynamicProperty {
    @AppStorage(SpectrumCameraPref.elevationKey) private var elevation: Double?
    @AppStorage(SpectrumCameraPref.turnKey) private var turn: Double?
    /// The same two as text. A key that holds a word instead of a number, as
    /// in a broken import, reads as 0 above.
    @AppStorage(SpectrumCameraPref.elevationKey) private var elevationText: String?
    @AppStorage(SpectrumCameraPref.turnKey) private var turnText: String?
    @State private var drag: Drag?

    private struct Drag {
        var camera: RidgeCamera
        /// How far the pointer had moved in all when `camera` was worked out.
        var moved = CGSize.zero
    }

    var camera: RidgeCamera {
        drag?.camera
            ?? SpectrumCameraPref.camera(
                elevation: SpectrumCameraPref.number(elevation, storedAs: elevationText),
                turn: SpectrumCameraPref.number(turn, storedAs: turnText))
    }

    /// The pointer is now `moved` from where the drag began.
    func drag(to moved: CGSize) {
        var next = drag ?? Drag(camera: camera)
        next.camera = next.camera.dragged(
            by: CGSize(
                width: moved.width - next.moved.width, height: moved.height - next.moved.height))
        next.moved = moved
        drag = next
    }

    /// The drag is over: remember where it got to. Does nothing without one.
    func endDrag() {
        guard let camera = drag?.camera else { return }
        drag = nil
        guard !camera.isStandard else { return forget() }
        elevation = camera.elevation
        turn = camera.turn
    }

    /// Give up the drag. The remembered angle stays as it was before it.
    func dropDrag() {
        if drag != nil { drag = nil }
    }

    /// Back to the standard angle. A drag that is still going on goes on from
    /// there: how far the pointer has moved so far stays counted.
    func reset() {
        drag?.camera = .standard
        forget()
    }

    /// Remember nothing, so that a later astar with another standard angle
    /// shows that one.
    private func forget() {
        elevation = nil
        turn = nil
    }
}

#if os(macOS)
    /// Lies over the graph and turns it with the mouse. On an iPhone this would
    /// keep the page from scrolling. The iPhone has its own version below.
    ///
    /// These are SwiftUI's own gestures, which return after each event. A loop
    /// that waits for the mouse button would keep Space, push-to-talk, waiting
    /// as well.
    ///
    /// Used with `.equatable()`, for the same reason as `RidgeResetCorner`.
    struct RidgeTurningArea: View, Equatable {
        let dragged: (CGSize) -> Void
        let ended: () -> Void
        let reset: () -> Void
        /// Falls back to `false` when a drag is cancelled too, which `onEnded`
        /// says nothing about.
        @GestureState private var isDragging = false

        nonisolated static func == (a: RidgeTurningArea, b: RidgeTurningArea) -> Bool { true }

        var body: some View {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2, perform: reset)
                // The graph itself may move during a drag, when something
                // above it comes or goes. The window does not.
                .gesture(
                    DragGesture(minimumDistance: 3, coordinateSpace: .global)
                        .updating($isDragging) { _, isDragging, _ in isDragging = true }
                        .onChanged { dragged($0.translation) }
                        .onEnded {
                            dragged($0.translation)
                            ended()
                        }
                )
                .onChange(of: isDragging) { _, isDragging in if !isDragging { ended() } }
                .help("Drag to look from another angle")
                .accessibilityHidden(true)
        }
    }
#endif

#if os(iOS)
    /// What the fingers on the graph are doing. It is decided once for each
    /// touch, and stays so until the fingers are gone.
    enum RidgeTouch {
        /// They have not gone far enough to tell.
        case undecided
        case turn
        case height
        /// The page's, to scroll.
        case notOurs

        /// `moved` is how far the finger is from where it landed, or the
        /// middle between two from where that was.
        static func decide(touches: Int, moved: CGSize) -> RidgeTouch {
            guard hypot(moved.width, moved.height) >= 10 else { return .undecided }
            guard touches == 1 else { return .height }
            return abs(moved.width) > abs(moved.height) ? .turn : .notOurs
        }

        /// The part of `moved` that turns the graph. One finger's movement up
        /// or down doesn't count, and neither does two fingers' sideways.
        func counted(_ moved: CGSize) -> CGSize {
            switch self {
            case .turn: CGSize(width: moved.width, height: 0)
            case .height: CGSize(width: 0, height: moved.height)
            case .undecided, .notOurs: .zero
            }
        }
    }

    /// Finds out what a touch on the graph is for, and follows it if it turns
    /// the graph. A finger that goes up or down is let go at once, so that the
    /// page scrolls as it does from anywhere else.
    ///
    /// SwiftUI's `DragGesture` can't do that. It takes the touch before it is
    /// known which way the finger goes, and the page stands still.
    ///
    /// Not final, because the tests stand in for UIKit's `state` in a subclass.
    class RidgeTouchRecognizer: UIGestureRecognizer {
        private(set) var touch = RidgeTouch.undecided
        /// How far the graph is dragged in all.
        private(set) var dragged = CGSize.zero
        private var fingers: [UITouch] = []
        private var start = CGPoint.zero

        /// The finger, or the middle between two. In the window, because the
        /// graph itself may move when something above it comes or goes.
        private var place: CGPoint {
            let places = fingers.map { $0.location(in: nil) }
            let count = CGFloat(max(1, places.count))
            return CGPoint(
                x: places.map(\.x).reduce(0, +) / count, y: places.map(\.y).reduce(0, +) / count)
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            // A finger that comes later changes nothing, and neither does one
            // that is somewhere else, such as on push-to-talk.
            guard touch == .undecided, state == .possible else { return }
            // UIKit calls `reset` when a touch is over. This doesn't rely on it:
            // a finger that is gone must not count as one of two.
            let here = fingers.filter { $0.phase != .ended && $0.phase != .cancelled }
            let new = touches.filter { $0.view === view }.prefix(2 - here.count)
            guard !new.isEmpty else { return }
            fingers = here + new
            start = place
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard isOurs(touches), touch != .notOurs else { return }
            if touch == .undecided {
                touch = .decide(touches: fingers.count, moved: moved)
                switch touch {
                case .undecided: return
                case .notOurs: state = .failed
                case .turn, .height:
                    dragged = touch.counted(moved)
                    state = .began
                }
            } else {
                dragged = touch.counted(moved)
                state = .changed
            }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            guard isOurs(touches) else { return }
            switch touch {
            case .undecided, .notOurs: state = .failed
            case .turn, .height:
                // The first of two fingers that goes ends it. The middle would
                // jump to the other one.
                dragged = touch.counted(moved)
                state = .ended
            }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            guard isOurs(touches) else { return }
            switch touch {
            case .undecided, .notOurs: state = .failed
            case .turn, .height: state = .cancelled
            }
        }

        override func reset() {
            touch = .undecided
            dragged = .zero
            fingers = []
        }

        private var moved: CGSize {
            let place = place
            return CGSize(width: place.x - start.x, height: place.y - start.y)
        }

        private func isOurs(_ touches: Set<UITouch>) -> Bool {
            fingers.contains(where: touches.contains)
        }
    }

    /// Lies over the graph and turns it with the fingers: one turns it, two
    /// change the height, and a double tap goes back.
    ///
    /// Push-to-talk can be held at any time. Nothing here waits for it, makes
    /// it wait or takes its touch away.
    ///
    /// Used with `.equatable()`, for the same reason as `RidgeResetCorner`.
    struct RidgeTurningArea: UIViewRepresentable, Equatable {
        let dragged: (CGSize) -> Void
        let ended: () -> Void
        let reset: () -> Void

        nonisolated static func == (a: RidgeTurningArea, b: RidgeTurningArea) -> Bool { true }

        func makeCoordinator() -> Coordinator { Coordinator(self) }

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.isMultipleTouchEnabled = true
            view.isAccessibilityElement = false
            let turning = RidgeTouchRecognizer(
                target: context.coordinator, action: #selector(Coordinator.turned))
            let doubleTap = UITapGestureRecognizer(
                target: context.coordinator, action: #selector(Coordinator.doubleTapped))
            doubleTap.numberOfTapsRequired = 2
            for recognizer in [turning, doubleTap] {
                recognizer.delegate = context.coordinator
                // Without these, touches in the view would be held back or
                // cancelled while it is found out what they are for.
                recognizer.cancelsTouchesInView = false
                recognizer.delaysTouchesEnded = false
                view.addGestureRecognizer(recognizer)
            }
            return view
        }

        func updateUIView(_ view: UIView, context: Context) {
            context.coordinator.area = self
            // Turning it off also ends a drag under way.
            for recognizer in view.gestureRecognizers ?? [] {
                recognizer.isEnabled = context.environment.isEnabled
            }
        }

        @MainActor
        final class Coordinator: NSObject, UIGestureRecognizerDelegate {
            var area: RidgeTurningArea

            init(_ area: RidgeTurningArea) { self.area = area }

            /// The page waits until it is known that a finger on the graph
            /// doesn't turn it. Nothing else does.
            func gestureRecognizer(
                _ recognizer: UIGestureRecognizer,
                shouldBeRequiredToFailBy other: UIGestureRecognizer
            ) -> Bool {
                recognizer is RidgeTouchRecognizer && Self.scrollsAPage(other)
            }

            /// Two recognizers that don't go together stop each other. That
            /// must not happen between these and push-to-talk, so they go
            /// together with everything but the page's scrolling and one
            /// another: a tap that became a drag is no tap.
            func gestureRecognizer(
                _ recognizer: UIGestureRecognizer,
                shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
            ) -> Bool {
                !Self.scrollsAPage(other) && other.view !== recognizer.view
            }

            private static func scrollsAPage(_ recognizer: UIGestureRecognizer) -> Bool {
                (recognizer.view as? UIScrollView)?.panGestureRecognizer === recognizer
            }

            @objc func turned(_ recognizer: RidgeTouchRecognizer) {
                switch recognizer.state {
                case .began, .changed:
                    area.dragged(recognizer.dragged)
                case .ended:
                    area.dragged(recognizer.dragged)
                    area.ended()
                case .cancelled:
                    // This can come while SwiftUI is updating the graph, as
                    // when it is disabled, and state must not change then.
                    DispatchQueue.main.async { self.area.ended() }
                default:
                    break
                }
            }

            @objc func doubleTapped() { area.reset() }
        }
    }
#endif

/// Takes a turned graph back to the standard angle. It stands right after the
/// legend, or alone in the corner where there is none.
///
/// Used with `.equatable()`: the graph changes with every reading and this
/// does not, but `reset` can't be compared, so SwiftUI would build it again
/// each time. An earlier `reset` does the same as a new one.
struct RidgeResetCorner: View, Equatable {
    let colors: RidgeColors
    let showsDirections: Bool
    let reset: () -> Void

    nonisolated static func == (a: RidgeResetCorner, b: RidgeResetCorner) -> Bool {
        a.colors == b.colors && a.showsDirections == b.showsDirections
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            // The graph has drawn it. This only takes up its room.
            RidgeLegend(colors: colors, showsDirections: showsDirections).hidden()
            Button(action: reset) { label }
                .astarButton(.quiet)
                .help("Reset the 3D angle")
                .accessibilityLabel("Reset the 3D angle")
        }
        .environment(\.colorScheme, .dark)
    }

    /// Text, so that the symbol is on one line with the legend's words.
    private var label: some View {
        Text(Image(systemName: AstarIcon.reset.sfSymbol))
            .font(.astar(.caption2, .semibold))
            // As the loudness legend, to stay clear of the 2D / 3D switch.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            #if os(iOS)
                // Room for a finger. The symbol stays beside the legend.
                .frame(minWidth: 44, minHeight: 44, alignment: .topLeading)
            #else
                .frame(minWidth: 24, minHeight: 24, alignment: .top)
            #endif
            .contentShape(Rectangle())
    }
}
