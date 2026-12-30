// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI
import XCTest

@testable import AstarUI

/// astar's slider and stepper. What a finger, a mouse or a key sets off is
/// called directly, because a window never shown receives none of them. On the
/// Mac, VoiceOver's part goes through the real accessibility tree.
@MainActor
final class AstarSliderTests: XCTestCase {
    /// What a slider did, in order.
    @MainActor @Observable
    final class Recorder {
        enum Event: Equatable {
            case editing(Bool)
            case wrote(Double)
        }

        var value: Double
        @ObservationIgnored var events: [Event] = []

        init(_ value: Double) { self.value = value }

        var binding: Binding<Double> {
            Binding(
                get: { self.value },
                set: {
                    self.value = $0
                    self.events.append(.wrote($0))
                })
        }

        func slider(
            in range: ClosedRange<Double> = 0...1, step: Double? = nil
        ) -> AstarSlider {
            AstarSlider(
                "Mic Level", value: binding, in: range, step: step, spokenValue: "\(value)"
            ) { self.events.append(.editing($0)) }
        }

        var edits: [Bool] {
            events.compactMap { if case .editing(let on) = $0 { on } else { nil } }
        }
    }

    // MARK: - Arithmetic

    func testValueAtTheEnds() {
        func at(_ x: CGFloat, width: CGFloat = 200) -> Double {
            AstarSliderMath.value(atX: x, width: width, knob: 10, range: -20...40, step: nil)
        }
        XCTAssertEqual(at(0), -20)
        XCTAssertEqual(at(200), 40)
        XCTAssertEqual(at(-50), -20)
        XCTAssertEqual(at(900), 40)
        XCTAssertEqual(at(100), 10, accuracy: 1e-9)
        for x: CGFloat in [-5, 0, 5] {
            XCTAssertEqual(at(x, width: 0), -20)
            // As wide as the knob: there is nowhere to go.
            XCTAssertEqual(at(x, width: 10), -20)
        }
        XCTAssertEqual(
            AstarSliderMath.value(atX: 50, width: 100, knob: 10, range: 3...3, step: 1), 3)
    }

    func testSnapsToStep() {
        XCTAssertEqual(
            AstarSliderMath.value(atX: 100, width: 190, knob: 10, range: 1...10, step: 1), 6)
        // Steps count from the lower bound.
        XCTAssertEqual(
            AstarSliderMath.value(atX: 100, width: 200, knob: 10, range: 100...1500, step: 50), 800)
    }

    func testNudge() {
        func nudged(
            _ value: Double, _ steps: Int, _ range: ClosedRange<Double>, _ step: Double? = nil
        ) -> Double {
            AstarSliderMath.nudged(value, by: steps, range: range, step: step)
        }
        XCTAssertEqual(nudged(1, 1, 0...4), 1.2, accuracy: 1e-9)
        XCTAssertEqual(nudged(1, -1, 0...4), 0.8, accuracy: 1e-9)
        XCTAssertEqual(nudged(5, 1, 1...10, 1), 6)
        XCTAssertEqual(nudged(10, 1, 1...10, 1), 10)
        XCTAssertEqual(nudged(0.01, -1, 0...1), 0)
        // From between two steps it lands on one, and always moves.
        XCTAssertEqual(nudged(130, 1, 100...1500, 50), 200)
        XCTAssertEqual(nudged(130, -1, 100...1500, 50), 100)
    }

    func testTickLimit() {
        XCTAssertEqual(AstarSliderMath.tickCount(range: 1...10, step: 1), 10)
        XCTAssertEqual(AstarSliderMath.tickCount(range: -100...(-20), step: 1), 0)
        XCTAssertEqual(AstarSliderMath.tickCount(range: 0...29, step: 1), 30)
        XCTAssertEqual(AstarSliderMath.tickCount(range: 0...30, step: 1), 0)
        // Hang Timeout keeps its dots; the spectrum's decay is past them.
        XCTAssertEqual(AstarSliderMath.tickCount(range: 100...1500, step: 50), 29)
        XCTAssertEqual(AstarSliderMath.tickCount(range: 50...1600, step: 25), 0)
        XCTAssertEqual(AstarSliderMath.tickCount(range: 0...1, step: 0.1), 11)
        XCTAssertEqual(AstarSliderMath.tickCount(range: 0...1, step: nil), 0)
        XCTAssertEqual(AstarSliderMath.tickCount(range: 0...1, step: 0), 0)
        XCTAssertEqual(AstarSliderMath.tickCount(range: 3...3, step: 1), 0)
    }

    func testVerticalSwipeDoesNotMoveAPhoneSlider() {
        func starts(_ width: CGFloat, _ height: CGFloat, touch: Bool = true) -> Bool {
            AstarSliderMath.startsDrag(CGSize(width: width, height: height), touch: touch)
        }
        XCTAssertFalse(starts(6, 30))
        XCTAssertTrue(starts(30, 6))
        XCTAssertTrue(starts(-30, 6))
        XCTAssertFalse(starts(0, 0))
        XCTAssertFalse(starts(9, 0))
        XCTAssertFalse(starts(20, 20))
        XCTAssertTrue(starts(0, 0, touch: false))

        // One that sets off downwards stays the page's, wherever it goes next.
        let recorder = Recorder(0.5)
        let editor = recorder.slider().editor
        var drag = AstarSliderDrag()
        let start = CGPoint(x: 100, y: 20)
        for (x, y) in [(102.0, 32.0), (150, 40), (190, 40)] {
            editor.move(
                &drag, from: start, to: CGPoint(x: x, y: y), width: 200, knob: 10, touch: true)
        }
        editor.end(&drag)
        XCTAssertEqual(recorder.events, [])
        // And the next one is judged afresh.
        editor.move(
            &drag, from: start, to: CGPoint(x: 110, y: 20), width: 200, knob: 10, touch: true)
        XCTAssertEqual(recorder.events, [.editing(true)])
    }

    // MARK: - Dragging

    func testDragCommitsOnceAtTheEnd() {
        for touch in [true, false] {
            let recorder = Recorder(0)
            let editor = recorder.slider().editor
            var drag = AstarSliderDrag()
            for x: CGFloat in [40, 80, 120] {
                editor.move(
                    &drag, from: CGPoint(x: 5, y: 9), to: CGPoint(x: x, y: 9), width: 200,
                    knob: 10, touch: touch)
                XCTAssertEqual(recorder.edits, [true])
            }
            editor.end(&drag)
            XCTAssertEqual(recorder.edits, [true, false])
            XCTAssertEqual(recorder.events.first, .editing(true))
            XCTAssertEqual(recorder.events.last, .editing(false))
            // A cancelled drag is ended by the lost touch; one that ended by
            // itself must not be ended again.
            editor.end(&drag)
            XCTAssertEqual(recorder.edits, [true, false])
        }
    }

    func testAClickOnTheTrackJumpsThere() {
        let recorder = Recorder(0)
        let editor = recorder.slider().editor
        var drag = AstarSliderDrag()
        let click = CGPoint(x: 100, y: 9)
        editor.move(&drag, from: click, to: click, width: 200, knob: 10, touch: false)
        editor.end(&drag)
        XCTAssertEqual(recorder.events, [.editing(true), .wrote(0.5), .editing(false)])
    }

    /// Taking hold of the knob off its middle, or without going anywhere,
    /// changes nothing by itself.
    func testTakingHoldOfTheKnobDoesNotMoveIt() {
        let recorder = Recorder(0.5)
        let editor = recorder.slider().editor
        var drag = AstarSliderDrag()
        let press = CGPoint(x: 104, y: 9)
        editor.move(&drag, from: press, to: press, width: 200, knob: 10, touch: false)
        XCTAssertEqual(recorder.events, [.editing(true)])
        editor.move(
            &drag, from: press, to: CGPoint(x: 123, y: 9), width: 200, knob: 10, touch: false)
        XCTAssertEqual(recorder.value, 0.6, accuracy: 1e-9)
    }

    /// A finger can land anywhere on the row, so the knob goes as far as the
    /// finger does rather than leaping to it. Only the distance that told a
    /// drag from a resting finger is left out.
    func testAFingerMovesTheKnobWithoutAJump() {
        for direction: CGFloat in [1, -1] {
            let recorder = Recorder(0.5)
            let editor = recorder.slider().editor
            var drag = AstarSliderDrag()
            func move(_ travel: CGFloat) {
                editor.move(
                    &drag, from: CGPoint(x: 100, y: 9),
                    to: CGPoint(x: 100 + direction * travel, y: 9), width: 200, knob: 10,
                    touch: true)
            }
            move(10)
            XCTAssertEqual(recorder.events, [.editing(true)])
            move(29)
            XCTAssertEqual(recorder.value, 0.5 + direction * 0.1, accuracy: 1e-9)
        }
    }

    /// A quick flick may be well under way when the system first tells of it.
    func testAFlickKeepsTheDistanceItWent() {
        let recorder = Recorder(0.5)
        let editor = recorder.slider().editor
        var drag = AstarSliderDrag()
        editor.move(
            &drag, from: CGPoint(x: 20, y: 9), to: CGPoint(x: 68, y: 12), width: 200, knob: 10,
            touch: true)
        editor.end(&drag)
        XCTAssertEqual(recorder.value, 0.7, accuracy: 1e-9)
        XCTAssertEqual(recorder.events.count, 3)
        XCTAssertEqual(recorder.edits, [true, false])
    }

    /// The mouse can still be down, and moving, when the slider is turned off.
    func testADisabledSliderIgnoresTheMouse() {
        let recorder = Recorder(0)
        let editor = recorder.slider().editor
        var drag = AstarSliderDrag()
        func move(_ x: CGFloat, isEnabled: Bool = true) {
            editor.move(
                &drag, from: CGPoint(x: 5, y: 9), to: CGPoint(x: x, y: 9), width: 200, knob: 10,
                touch: false, isEnabled: isEnabled)
        }
        move(100)
        XCTAssertEqual(recorder.events, [.editing(true), .wrote(0.5)])
        move(150, isEnabled: false)
        XCTAssertEqual(recorder.events, [.editing(true), .wrote(0.5), .editing(false)])
        // Turned back on, it waits for a new press.
        move(160, isEnabled: false)
        move(170)
        editor.end(&drag)
        XCTAssertEqual(recorder.events, [.editing(true), .wrote(0.5), .editing(false)])
        move(100)
        XCTAssertEqual(recorder.edits, [true, false, true])

        // Turned off between two moves, and on again before the next.
        editor.stop(&drag)
        move(120)
        XCTAssertEqual(recorder.edits, [true, false, true, false])
        // With nobody holding it, nothing is refused afterwards.
        editor.end(&drag)
        editor.stop(&drag)
        move(100)
        XCTAssertEqual(recorder.edits, [true, false, true, false, true])
    }

    // MARK: - Keys

    func testKeyboardNudgeCommits() {
        let recorder = Recorder(5)
        let slider = recorder.slider(in: 1...10, step: 1)
        slider.editor.nudge(by: AstarArrow.steps(for: .rightArrow))
        XCTAssertEqual(recorder.events, [.editing(true), .wrote(6), .editing(false)])
        recorder.events = []
        slider.editor.nudge(by: AstarArrow.steps(for: .downArrow))
        XCTAssertEqual(recorder.events, [.editing(true), .wrote(5), .editing(false)])
        // At the end there is nothing to save.
        recorder.value = 10
        recorder.events = []
        slider.editor.nudge(by: 1)
        XCTAssertEqual(recorder.events, [])
    }

    func testArrowsStepTheWayTheyPoint() {
        XCTAssertEqual(AstarArrow.steps(for: .leftArrow), -1)
        XCTAssertEqual(AstarArrow.steps(for: .downArrow), -1)
        XCTAssertEqual(AstarArrow.steps(for: .rightArrow), 1)
        XCTAssertEqual(AstarArrow.steps(for: .upArrow), 1)
    }

    /// A key pressed while the mouse holds the knob joins that edit.
    func testAKeyDuringADragDoesNotEndIt() {
        let recorder = Recorder(5)
        let editor = recorder.slider(in: 1...10, step: 1).editor
        var drag = AstarSliderDrag()
        let click = CGPoint(x: 5, y: 9)
        editor.move(&drag, from: click, to: click, width: 190, knob: 10, touch: false)
        editor.nudge(by: 1, during: drag)
        XCTAssertEqual(recorder.edits, [true])
        editor.end(&drag)
        XCTAssertEqual(recorder.edits, [true, false])
        XCTAssertEqual(recorder.value, 2)
    }

    #if os(macOS)
        // MARK: - VoiceOver

        func testVoiceOverAdjustCommits() throws {
            for step: Double? in [1, nil] {
                let recorder = Recorder(5)
                let host = OffscreenHost { recorder.slider(in: 1...10, step: step) }
                XCTAssertEqual(recorder.events, [], "looking changes nothing")
                try host.adjust("Mic Level", up: true)
                let raised = recorder.value
                XCTAssertGreaterThan(raised, 5)
                XCTAssertEqual(recorder.events, [.editing(true), .wrote(raised), .editing(false)])
                recorder.events = []
                try host.adjust("Mic Level", up: false)
                XCTAssertEqual(
                    recorder.events, [.editing(true), .wrote(recorder.value), .editing(false)])
                XCTAssertLessThan(recorder.value, raised)
            }
        }

        func testDisabledSliderDoesNotMove() throws {
            let recorder = Recorder(5)
            let host = OffscreenHost { recorder.slider(in: 1...10, step: 1).disabled(true) }
            XCTAssertFalse(try host.element("Mic Level").isEnabled)
            try host.adjust("Mic Level", up: true)
            XCTAssertEqual(recorder.events, [])
        }

        func testSliderSpeaksAsASlider() throws {
            let ours = OffscreenHost {
                AstarSlider("VOX", value: .constant(0.4), in: 0...1, spokenValue: "40 percent")
            }
            let stock = OffscreenHost {
                Slider(value: .constant(0.4), in: 0...1)
                    .accessibilityLabel("VOX").accessibilityValue("40 percent")
            }
            // The stock one has a nameless knob inside it as well.
            XCTAssertEqual(ours.elements.count, 1)
            let (spoken, expected) = (try ours.element("VOX"), try stock.element("VOX"))
            XCTAssertEqual(spoken.spoken, expected.spoken)
            XCTAssertEqual(spoken.spoken.role, "AXSlider")
            XCTAssertEqual(spoken.valueDescription, "40 percent")
            XCTAssertEqual(expected.valueDescription, "40 percent")
            // VoiceOver's outline goes around the whole slider.
            XCTAssertEqual(spoken.frame?.height, AstarMetrics.sliderKnob.height)
        }

        // MARK: - Stepper

        /// What a click works, drawn again when the value changes.
        private struct StepperButtons: View {
            @Binding var value: Int

            var body: some View {
                AstarStepper("Limit", value: $value, in: 1...30, spokenValue: "x").buttons
            }
        }

        func testStepperStopsAtItsLimits() throws {
            for (limit, stuck, free, next) in [
                (30, "Increase", "Decrease", 29), (1, "Decrease", "Increase", 2),
            ] {
                let recorder = Recorder(Double(limit))
                let value = Binding(
                    get: { Int(recorder.value) },
                    set: { recorder.binding.wrappedValue = Double($0) }
                )
                let host = OffscreenHost {
                    StepperButtons(value: value)
                }
                XCTAssertFalse(try host.element(stuck).isEnabled)
                try host.press(stuck)
                XCTAssertEqual(recorder.events, [])
                XCTAssertTrue(try host.element(free).isEnabled)
                try host.press(free)
                XCTAssertEqual(recorder.events, [.wrote(Double(next))])
                XCTAssertTrue(try host.element(stuck).isEnabled)
            }
        }

        func testVoiceOverWorksTheStepper() throws {
            let recorder = Recorder(29)
            let value = Binding(
                get: { Int(recorder.value) }, set: { recorder.binding.wrappedValue = Double($0) })
            let host = OffscreenHost {
                AstarStepper(
                    "Limit", value: value, in: 1...30, spokenValue: "\(value.wrappedValue)")
            }
            try host.adjust("Limit", up: true)
            XCTAssertEqual(recorder.events, [.wrote(30)])
            try host.adjust("Limit", up: true)
            XCTAssertEqual(recorder.value, 30)
            try host.adjust("Limit", up: false)
            XCTAssertEqual(recorder.value, 29)
        }

        func testStepperSpeaksAsAStepper() throws {
            let ours = OffscreenHost {
                AstarStepper("5 min limit", value: .constant(5), in: 1...30, spokenValue: "5")
            }
            let stock = OffscreenHost {
                Stepper(value: .constant(5), in: 1...30) { Text("5 min limit") }
                    .accessibilityValue("5")
            }
            // The stock one has its title and two nameless arrows as well.
            XCTAssertEqual(ours.elements.count, 1)
            XCTAssertEqual(
                try ours.element("5 min limit").spoken, try stock.element("5 min limit").spoken)
            XCTAssertEqual(try ours.element("5 min limit").spoken.role, "AXIncrementor")
        }

        // MARK: - Size

        func testSliderAndStepperTakeTheStockRoom() {
            func size(_ view: some View, width: CGFloat) -> CGSize {
                NSHostingController(rootView: view)
                    .sizeThatFits(in: CGSize(width: width, height: 100))
            }
            for width: CGFloat in [0, 300] {
                for step in [1.0, nil] {
                    let ours = size(
                        AstarSlider(
                            "A", value: .constant(5), in: 1...10, step: step, spokenValue: "5"),
                        width: width)
                    let stock =
                        step.map {
                            size(Slider(value: .constant(5), in: 1...10, step: $0), width: width)
                        } ?? size(Slider(value: .constant(5), in: 1...10), width: width)
                    XCTAssertEqual(ours.width, stock.width, accuracy: 1)
                    // The stock regular size, whether it has stops or not.
                    XCTAssertEqual(ours.height, stock.height)
                }
            }
            // The steppers astar replaces are all small ones.
            let ours = size(
                AstarStepper("5 min limit", value: .constant(5), in: 1...30, spokenValue: "5"),
                width: 300)
            let stock = size(
                Stepper("5 min limit", value: .constant(5), in: 1...30).controlSize(.small),
                width: 300)
            XCTAssertEqual(ours.width, stock.width, accuracy: 1)
            XCTAssertEqual(ours.height, stock.height, accuracy: 1)
        }

        /// VoiceOver's outline goes around the title and the buttons.
        func testStepperElementCoversWhatIsDrawn() throws {
            let stepper = AstarStepper("5 min", value: .constant(5), in: 1...30, spokenValue: "5")
            let drawn = NSHostingView(rootView: stepper).fittingSize
            let frame = try XCTUnwrap(OffscreenHost { stepper }.element("5 min").frame)
            XCTAssertEqual(frame.minX, 0, accuracy: 1)
            XCTAssertEqual(frame.width, drawn.width, accuracy: 1)
            XCTAssertEqual(frame.height, drawn.height, accuracy: 1)
        }

        // MARK: - Drawing

        /// The slider is drawn in its tint, up to the knob and no further.
        func testTheTintFillsUpToTheKnob() throws {
            func image(_ value: Double, _ tint: Color?) throws -> Pixels {
                let slider =
                    tint.map {
                        AstarSlider(
                            "A", value: .constant(value), in: 0...1, tint: $0, spokenValue: "")
                    } ?? AstarSlider("A", value: .constant(value), in: 0...1, spokenValue: "")
                let renderer = ImageRenderer(
                    content: slider.frame(width: 200).background(.white)
                        .environment(\.colorScheme, .light))
                return Pixels(try XCTUnwrap(renderer.cgImage))
            }
            for tint in [Color.red, .green, .blue, .orange, nil] {
                let half = try image(0.5, tint)
                let y = half.height / 2
                func isColoured(_ image: Pixels, _ x: Int) -> Bool {
                    let pixel = image[x, y].map(Int.init)
                    return pixel.max()! - pixel.min()! > 60
                }
                XCTAssertTrue(isColoured(half, 50), "\(String(describing: tint))")
                XCTAssertFalse(isColoured(half, 100), "the knob is white")
                XCTAssertFalse(isColoured(half, 150))
                XCTAssertFalse(isColoured(try image(0, tint), 20))
                let knob = Int(AstarMetrics.sliderKnob.width)
                XCTAssertTrue(isColoured(try image(1, tint), 200 - knob - 5))
                XCTAssertFalse(isColoured(try image(1, tint), 200 - knob / 2))
            }
            XCTAssertNotEqual(try image(0.5, .red)[50, 9], try image(0.5, .blue)[50, 9])
        }
    #endif
}
