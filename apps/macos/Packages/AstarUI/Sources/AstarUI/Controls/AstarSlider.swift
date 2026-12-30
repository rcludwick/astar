// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

/// astar's slider. It fills the width it is given. The title is not drawn: the
/// rows that hold sliders have labels of their own, and VoiceOver reads it.
///
/// However it is moved, `onEditingChanged` hears `true`, then the value is
/// written, then it hears `false` once. Screens save at that `false`.
struct AstarSlider: View {
    private let title: String
    private let tint: Color
    private let spokenValue: String
    let editor: AstarSliderEditor

    @State private var drag = AstarSliderDrag()
    @Environment(\.isEnabled) private var isEnabled

    init(
        _ title: String, value: Binding<Double>, in range: ClosedRange<Double>,
        step: Double? = nil, tint: Color = AstarColor.accent, spokenValue: String,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.title = title
        self.tint = tint
        self.spokenValue = spokenValue
        self.editor = AstarSliderEditor(
            value: value, range: range, step: step, onEditingChanged: onEditingChanged)
    }

    private static var isTouch: Bool {
        #if os(macOS)
            false
        #else
            true
        #endif
    }

    var body: some View {
        GeometryReader { space in
            AstarSliderDrawing(
                fraction: AstarSliderMath.fraction(of: editor.value.wrappedValue, in: editor.range),
                ticks: AstarSliderMath.tickFractions(range: editor.range, step: editor.step),
                tint: tint, width: space.size.width
            )
            .frame(width: space.size.width, height: space.size.height)
            .astarSliderDrag {
                editor.move(
                    &drag, from: $0, to: $1, width: space.size.width,
                    knob: AstarMetrics.sliderKnob.width, touch: Self.isTouch,
                    isEnabled: isEnabled)
            } onEnd: {
                editor.end(&drag)
            }
        }
        .frame(
            minWidth: max(AstarMetrics.touchTarget, AstarMetrics.sliderKnob.width),
            idealWidth: max(AstarMetrics.touchTarget, 30), maxWidth: .infinity
        )
        .frame(height: max(AstarMetrics.sliderKnob.height, AstarMetrics.touchTarget))
        .astarDimsWhenDisabled()
        .onChange(of: isEnabled) { _, enabled in
            if !enabled { editor.stop(&drag) }
        }
        .onDisappear { editor.end(&drag) }
        .astarArrowKeys { editor.nudge(by: $0, during: drag) }
        .astarDrawsOwnFocus()
        .astarSpeaksAsSlider(
            title, value: editor.whole(during: drag), in: editor.range, step: editor.step,
            spokenValue: spokenValue)
    }
}

// MARK: - Arithmetic

enum AstarSliderMath {
    /// How far a finger goes before it is dragging rather than resting.
    static let touchSlop: CGFloat = 10
    private static let mostTicks = 30

    /// The value with the middle of the knob at `x`. The knob stays inside the
    /// slider, so its middle goes no nearer an end than half its width.
    static func value(
        atX x: CGFloat, width: CGFloat, knob: CGFloat, range: ClosedRange<Double>, step: Double?
    ) -> Double {
        let travel = width - knob
        guard travel > 0 else { return range.lowerBound }
        let fraction = Double((x - knob / 2) / travel)
        if fraction <= 0 { return range.lowerBound }
        if fraction >= 1 { return range.upperBound }
        return snapped(
            range.lowerBound + fraction * (range.upperBound - range.lowerBound), range: range,
            step: step)
    }

    /// `value` moved by a number of steps, or of twentieths of the range when
    /// the slider has none.
    static func nudged(
        _ value: Double, by steps: Int, range: ClosedRange<Double>, step: Double?
    ) -> Double {
        let size = validStep(step) ?? (range.upperBound - range.lowerBound) * 0.05
        return snapped(value + Double(steps) * size, range: range, step: step)
    }

    /// How many dots to draw: one a stop, or none when more than 30 would run
    /// together.
    static func tickCount(range: ClosedRange<Double>, step: Double?) -> Int {
        guard let step = validStep(step) else { return 0 }
        // The little extra is for steps such as 0.1 that do not divide evenly.
        let gaps = ((range.upperBound - range.lowerBound) / step + 1e-9).rounded(.down)
        return gaps >= 1 && gaps < Double(mostTicks) ? Int(gaps) + 1 : 0
    }

    /// Whether a movement is meant for the slider. A click always is. A finger
    /// may be scrolling the page, so it has to go sideways first.
    static func startsDrag(_ translation: CGSize, touch: Bool) -> Bool {
        guard touch else { return true }
        return hasLeftRest(translation) && abs(translation.width) > abs(translation.height)
    }

    static func hasLeftRest(_ translation: CGSize) -> Bool {
        // The system measures the same distance; a rounding error must not
        // turn its yes into a no.
        hypot(translation.width, translation.height) > touchSlop - 0.5
    }

    /// How far along the range a value is, 0 to 1.
    static func fraction(of value: Double, in range: ClosedRange<Double>) -> CGFloat {
        let span = range.upperBound - range.lowerBound
        guard span > 0, value.isFinite else { return 0 }
        return CGFloat(min(max((value - range.lowerBound) / span, 0), 1))
    }

    static func tickFractions(range: ClosedRange<Double>, step: Double?) -> [CGFloat] {
        guard let step else { return [] }
        return (0..<tickCount(range: range, step: step)).map {
            fraction(of: range.lowerBound + Double($0) * step, in: range)
        }
    }

    private static func snapped(_ value: Double, range: ClosedRange<Double>, step: Double?)
        -> Double
    {
        var value = value
        if let step = validStep(step) {
            value = range.lowerBound + ((value - range.lowerBound) / step).rounded() * step
        }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    private static func validStep(_ step: Double?) -> Double? {
        step.flatMap { $0 > 0 ? $0 : nil }
    }
}

// MARK: - Editing

/// One press of the mouse or a finger, from down to up.
struct AstarSliderDrag {
    fileprivate enum Phase {
        /// Down, and not yet known to be meant for the slider.
        case undecided
        /// Not for the slider: the page is scrolling, or the slider was turned
        /// off. It stays that way until the finger or the mouse lifts.
        case refused
        /// Moving the knob, held this far from its middle.
        case moving(grip: CGFloat)
    }

    fileprivate var phase = Phase.undecided

    fileprivate var isMoving: Bool {
        if case .moving = phase { true } else { false }
    }
}

/// Every way a slider is moved comes through here, so that each begins, writes
/// and ends alike.
@MainActor
struct AstarSliderEditor {
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let step: Double?
    let onEditingChanged: (Bool) -> Void

    // MARK: Drags

    func move(
        _ drag: inout AstarSliderDrag, from start: CGPoint, to location: CGPoint, width: CGFloat,
        knob: CGFloat, touch: Bool, isEnabled: Bool = true
    ) {
        guard isEnabled else {
            stop(&drag)
            drag.phase = .refused
            return
        }
        switch drag.phase {
        case .refused:
            return
        case .moving(let grip):
            follow(location.x - grip, width: width, knob: knob)
        case .undecided:
            let travel = CGSize(width: location.x - start.x, height: location.y - start.y)
            guard AstarSliderMath.startsDrag(travel, touch: touch) else {
                if AstarSliderMath.hasLeftRest(travel) { drag.phase = .refused }
                return
            }
            let middle =
                knob / 2 + AstarSliderMath.fraction(of: value.wrappedValue, in: range)
                * max(width - knob, 0)
            if touch {
                // The knob goes as far as the finger does, wherever on the row
                // it landed, less the distance that made it a drag. A flick may
                // have gone much further than that by now.
                let slop = min(abs(travel.width), AstarSliderMath.touchSlop)
                let grip = start.x + (travel.width < 0 ? -slop : slop) - middle
                drag.phase = .moving(grip: grip)
                onEditingChanged(true)
                if abs(travel.width) > slop {
                    follow(location.x - grip, width: width, knob: knob)
                }
            } else {
                let isOnKnob = abs(start.x - middle) <= knob / 2
                let grip = isOnKnob ? start.x - middle : 0
                drag.phase = .moving(grip: grip)
                onEditingChanged(true)
                if !isOnKnob || location.x != start.x {
                    follow(location.x - grip, width: width, knob: knob)
                }
            }
        }
    }

    /// The slider was turned off. A press under way is over, and what is left
    /// of it does nothing, even if the slider is turned on again.
    func stop(_ drag: inout AstarSliderDrag) {
        guard drag.isMoving else { return }
        end(&drag)
        drag.phase = .refused
    }

    /// The end of a press, however it came about. Ending one twice is harmless.
    func end(_ drag: inout AstarSliderDrag) {
        let wasMoving = drag.isMoving
        drag.phase = .undecided
        if wasMoving { onEditingChanged(false) }
    }

    private func follow(_ x: CGFloat, width: CGFloat, knob: CGFloat) {
        write(AstarSliderMath.value(atX: x, width: width, knob: knob, range: range, step: step))
    }

    // MARK: Whole edits

    /// An arrow key.
    func nudge(by steps: Int, during drag: AstarSliderDrag = AstarSliderDrag()) {
        whole(during: drag).wrappedValue = AstarSliderMath.nudged(
            value.wrappedValue, by: steps, range: range, step: step)
    }

    /// The value for VoiceOver to set: each write is an edit of its own, unless
    /// the mouse is in the middle of one.
    func whole(during drag: AstarSliderDrag) -> Binding<Double> {
        Binding(
            get: { value.wrappedValue },
            set: { new in
                guard new != value.wrappedValue else { return }
                if drag.isMoving {
                    write(new)
                } else {
                    onEditingChanged(true)
                    write(new)
                    onEditingChanged(false)
                }
            })
    }

    private func write(_ new: Double) {
        if new != value.wrappedValue { value.wrappedValue = new }
    }
}

// MARK: - Drawing

private struct AstarSliderDrawing: View {
    let fraction: CGFloat
    let ticks: [CGFloat]
    let tint: Color
    let width: CGFloat

    private var knob: CGSize { AstarMetrics.sliderKnob }
    private var trackHeight: CGFloat { AstarMetrics.sliderTrackHeight }

    /// Where the middle of the knob is at a fraction of the way.
    private func middle(_ fraction: CGFloat) -> CGFloat {
        knob.width / 2 + fraction * max(width - knob.width, 0)
    }

    var body: some View {
        let dot = AstarMetrics.sliderTickDot
        ZStack(alignment: .leading) {
            Capsule(style: .circular)
                .fill(AstarColor.track)
                .overlay(alignment: .leading) {
                    Rectangle().fill(tint).frame(width: middle(fraction))
                }
                .clipShape(Capsule(style: .circular))
                .astarOutlines(radius: trackHeight / 2, style: .circular, hasRing: false)
                .frame(height: trackHeight)
            // Under the track, and level with the knob's lower edge so that it
            // hides the one it stands on.
            ForEach(Array(ticks.enumerated()), id: \.offset) { _, tick in
                Circle()
                    .fill(AstarColor.tertiary)
                    .frame(width: dot, height: dot)
                    .offset(x: middle(tick) - dot / 2, y: (knob.height - dot) / 2)
            }
            // White in light and dark, like the system's.
            Capsule(style: .circular)
                .fill(AstarColor.onFill)
                .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
                .frame(width: knob.width, height: knob.height)
                .astarOutlines(radius: min(knob.width, knob.height) / 2, style: .circular)
                .offset(x: middle(fraction) - knob.width / 2)
        }
    }
}
