// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(iOS)
    import SwiftUI
    import UIKit
    import XCTest

    @testable import AstarUI

    extension XCTestCase {
        /// SwiftUI builds its accessibility tree only for someone who uses it.
        /// This is the simulator's switch for test tools; it has no public name.
        @MainActor
        func withAccessibility(_ body: () throws -> Void) throws {
            typealias Get = @convention(c) () -> Int32
            typealias Set = @convention(c) (Int32) -> Void
            let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
            let library = dlopen(root + "/usr/lib/libAccessibility.dylib", RTLD_NOW)
            guard let library, let get = dlsym(library, "_AXSAutomationEnabled"),
                let set = dlsym(library, "_AXSSetAutomationEnabled")
            else { throw XCTSkip("no way to turn accessibility on here") }
            let before = unsafeBitCast(get, to: Get.self)()
            unsafeBitCast(set, to: Set.self)(1)
            defer { unsafeBitCast(set, to: Set.self)(before) }
            try body()
        }
    }

    /// A finger needs 44 points each way, however small a control is drawn.
    /// Each control answers touches in the whole of its frame, so its size is
    /// what is measured.
    @MainActor
    final class AstarTouchTests: XCTestCase {
        func testEveryControlIsBigEnoughToTouch() {
            var controls: [(String, AnyView)] = [
                ("switch", AnyView(AstarSwitch("A", isOn: .constant(true)).button.fixedSize())),
                (
                    "switch without its title",
                    AnyView(AstarSwitch("A", isOn: .constant(true), showsTitle: false).button)
                ),
                (
                    "disclosure",
                    AnyView(
                        AstarDisclosure(isExpanded: .constant(false)) {
                            Text("B")
                        } label: {
                            Text("A")
                        }.frame(width: 200))
                ),
                (
                    "slider",
                    AnyView(
                        AstarSlider("A", value: .constant(0), in: 0...1, spokenValue: "0")
                            .fixedSize())
                ),
                (
                    // Two halves, each as wide as a finger needs.
                    "stepper",
                    AnyView(
                        AstarStepper("", value: .constant(1), in: 1...9, spokenValue: "1")
                            .fixedSize())
                ),
            ]
            let two = ["A", "B"].map { AstarOption(value: $0, title: $0) }
            controls += [
                ("field", AnyView(AstarTextField("", text: .constant("")).frame(width: 100))),
                (
                    "picker",
                    AnyView(AstarPickerRow("", selection: .constant("A"), options: two))
                ),
            ]
            for size in [AstarButtonStyle.Size.small, .regular] {
                controls.append(
                    (
                        // Two parts, each as wide as a finger needs.
                        "segmented",
                        AnyView(
                            AstarSegmented(
                                "", selection: .constant("A"), options: two, size: size
                            ).fixedSize())
                    ))
            }
            for kind in AstarButtonStyle.Kind.allCases {
                for size in [AstarButtonStyle.Size.small, .regular] {
                    controls.append(
                        (
                            "\(kind) \(size) button",
                            AnyView(Button("A") {}.astarButton(kind, size: size))
                        )
                    )
                }
            }
            for (name, view) in controls {
                let host = UIHostingController(rootView: view)
                let size = host.sizeThatFits(in: CGSize(width: 1000, height: 1000))
                XCTAssertGreaterThanOrEqual(
                    size.width, ["stepper", "segmented"].contains(name) ? 88 : 44, name)
                XCTAssertGreaterThanOrEqual(size.height, 44, name)
            }
        }

        /// The face of a stepper ends where the column does, like the switch
        /// above it, though each half answers a finger's 44 points.
        func testTheStepperEndsAtTheEdge() throws {
            try withAccessibility(checkTheStepperEndsAtTheEdge)
        }

        private func checkTheStepperEndsAtTheEdge() throws {
            let stepper = AstarStepper(
                "", value: .constant(5), in: 1...30, spokenValue: "5")
            let (margin, column) = (CGFloat(20), CGFloat(200))
            let renderer = ImageRenderer(
                content: stepper.buttons.frame(width: column).padding(margin)
                    .background(.white).environment(\.colorScheme, .light))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage)
            var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let context = CGContext(
                data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(
                image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let middle = image.height / 2 * image.width
            let drawn = (0..<image.width).filter { bytes[(middle + $0) * 4] < 250 }
            let last = CGFloat(try XCTUnwrap(drawn.last) + 1) / 2
            XCTAssertEqual(last, margin + column, accuracy: 0.5)

            // The buttons under VoiceOver's stand-in, in a page 370 wide.
            let halves = try elements(
                in: stepper.buttons.frame(width: column).padding(margin), count: 2
            ) { $0.accessibilityFrame }
            XCTAssertEqual(halves.map(\.width), [44, 44])
            let edge = (370 + column) / 2
            XCTAssertEqual(
                try XCTUnwrap(halves.map(\.maxX).max()),
                edge + AstarMetrics.touchTarget - AstarMetrics.stepperHalf.width, accuracy: 0.5)
        }

        // MARK: - Sliding

        /// A finger that is where the test says it is.
        private final class FakeTouch: UITouch {
            var place = CGPoint.zero
            override func location(in view: UIView?) -> CGPoint { place }
        }

        private final class FakePan: UIPanGestureRecognizer {
            var place = CGPoint.zero
            var now = UIGestureRecognizer.State.possible
            override func location(in view: UIView?) -> CGPoint { place }
            override var numberOfTouches: Int { 0 }
            override var state: UIGestureRecognizer.State {
                get { now }
                set { now = newValue }
            }
        }

        private final class Moves {
            var starts: [CGPoint] = []
            var locations: [CGPoint] = []
            var ends = 0
        }

        /// The page scrolls when a finger sets off up or down on a slider: its
        /// recognizer steps aside. A sideways one is the slider's, and is over
        /// once, whether the finger lifts or something takes the touch away.
        func testOnlyASidewaysFingerIsTheSliders() {
            for ending in [UIGestureRecognizer.State.ended, .cancelled] {
                let moves = Moves()
                let slider = AstarSidewaysPan.Coordinator(
                    AstarSidewaysPan(
                        onMove: {
                            moves.starts.append($0)
                            moves.locations.append($1)
                        },
                        onEnd: { moves.ends += 1 }))
                let (touch, pan) = (FakeTouch(), FakePan())
                touch.place = CGPoint(x: 100, y: 20)
                func begins(at x: CGFloat, _ y: CGFloat) -> Bool {
                    XCTAssertTrue(slider.gestureRecognizer(pan, shouldReceive: touch))
                    pan.place = CGPoint(x: x, y: y)
                    return slider.gestureRecognizerShouldBegin(pan)
                }
                XCTAssertFalse(begins(at: 104, 32))
                XCTAssertFalse(begins(at: 96, 8))
                XCTAssertTrue(begins(at: 88, 22))
                XCTAssertTrue(begins(at: 110, 20), "the least the system calls a drag")

                pan.now = .began
                slider.moved(pan)
                pan.now = .changed
                pan.place.x = 150
                slider.moved(pan)
                pan.place.x = 170
                pan.now = ending
                slider.moved(pan)
                let settled = expectation(description: "over")
                DispatchQueue.main.async { settled.fulfill() }
                wait(for: [settled], timeout: 5)
                // Where the finger lifted counts; where it was when something
                // took it away does not.
                XCTAssertEqual(
                    moves.locations.map(\.x), ending == .ended ? [110, 150, 170] : [110, 150])
                XCTAssertTrue(moves.starts.allSatisfy { $0 == touch.place })
                XCTAssertEqual(moves.ends, 1)
            }
        }

        /// A SwiftUI drag anywhere in the slider would hold the page still, so
        /// the recognizer above has to be the one in use, and off when the
        /// slider is.
        func testTheSliderUsesTheSidewaysPan() {
            for disabled in [true, false] {
                let host = UIHostingController(
                    rootView: AstarSlider("A", value: .constant(0), in: 0...1, spokenValue: "0")
                        .disabled(disabled))
                host.view.frame = CGRect(x: 0, y: 0, width: 300, height: 100)
                let window = UIWindow(frame: host.view.frame)
                window.rootViewController = host
                window.isHidden = false
                host.view.layoutIfNeeded()
                func pans(_ view: UIView) -> [UIGestureRecognizer] {
                    (view.gestureRecognizers ?? []).filter {
                        $0.delegate is AstarSidewaysPan.Coordinator
                    } + view.subviews.flatMap(pans)
                }
                XCTAssertEqual(pans(host.view).map(\.isEnabled), [!disabled])
            }
        }

        // MARK: - VoiceOver

        /// What `read` finds in the one accessibility element in `view`, on a
        /// page 370 points wide.
        private func element<Found>(
            in view: some View, scrolls: Bool = false, _ read: (NSObject) -> Found
        ) throws -> Found {
            try XCTUnwrap(elements(in: view, scrolls: scrolls, count: 1, read).first)
        }

        private func elements<Found>(
            in view: some View, scrolls: Bool = false, count: Int, _ read: (NSObject) -> Found
        ) throws -> [Found] {
            let host = UIHostingController(
                rootView: VStack(spacing: 0) {
                    // A scroll view lets its content be as tall as it likes. A
                    // real one hides what is in it from this test.
                    view.fixedSize(horizontal: false, vertical: scrolls)
                })
            host.safeAreaRegions = []
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 370, height: 300))
            window.rootViewController = host
            window.isHidden = false
            func inside(_ object: NSObject) -> [NSObject] {
                if object.isAccessibilityElement { return [object] }
                return (object.accessibilityElements as? [NSObject] ?? []).flatMap(inside)
            }
            return try withExtendedLifetime(window) {
                var found: [NSObject] = []
                // Nothing comes the first times it is asked.
                for _ in 0..<50 where found.isEmpty {
                    window.layoutIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                    found = inside(host.view)
                }
                XCTAssertEqual(found.count, count)
                return found.map(read)
            }
        }

        /// VoiceOver's outline goes around the whole control: its title and,
        /// at the far end of the row, what is drawn there. A text field cannot
        /// be asked here: UIKit's answers only in a running app.
        func testElementsCoverWhatIsDrawn() throws {
            try withAccessibility(checkElementsCoverWhatIsDrawn)
        }

        private func checkElementsCoverWhatIsDrawn() throws {
            let long = "Smooth out the timing of calls over slow links, whichever they are"
            var controls: [(String, AnyView)] = [
                (
                    "slider",
                    AnyView(
                        AstarSlider("A", value: .constant(5), in: 1...30, spokenValue: "5"))
                )
            ]
            for title in ["Limit", long] {
                controls += [
                    ("switch \(title)", AnyView(AstarSwitch(title, isOn: .constant(true)))),
                    (
                        "switch without \(title)",
                        AnyView(AstarSwitch(title, isOn: .constant(true), showsTitle: false))
                    ),
                    (
                        "stepper \(title)",
                        AnyView(
                            AstarStepper(title, value: .constant(5), in: 1...30, spokenValue: "5"))
                    ),
                ]
            }
            let options = [long, "Limit"].map { AstarOption(value: $0, title: $0) }
            for title in ["Limit", long] {
                for fills in [true, false] {
                    controls.append(
                        (
                            "picker \(title), fills \(fills)",
                            AnyView(
                                AstarPickerRow(
                                    "Input", selection: .constant(title), options: options,
                                    fillsWidth: fills))
                        ))
                }
            }
            controls += [
                (
                    "one segment",
                    AnyView(
                        AstarSegmented(
                            "Show", selection: .constant("Limit"), options: [options[1]]))
                ),
                ("switch, fixed", AnyView(AstarSwitch("A", isOn: .constant(true)).fixedSize())),
                (
                    "stepper, fixed",
                    AnyView(
                        AstarStepper("A", value: .constant(5), in: 1...30, spokenValue: "5")
                            .fixedSize())
                ),
            ]
            for (name, control) in controls {
                for scrolls in [false, true] {
                    var drawn = CGRect.null
                    let view = control.onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .global)
                    } action: {
                        drawn = $0
                    }
                    let frame = try element(in: view, scrolls: scrolls) { $0.accessibilityFrame }
                    XCTAssertGreaterThanOrEqual(drawn.height, 44, name)
                    let message = "\(name), scrolls \(scrolls): \(frame) for \(drawn)"
                    XCTAssertTrue(frame.insetBy(dx: -1, dy: -1).contains(drawn), message)
                    // The system's switch is 4 points wider than astar's.
                    XCTAssertTrue(drawn.insetBy(dx: -3, dy: -1).contains(frame), message)
                }
            }
        }

        /// The words beside a switch are its name, though the system switch
        /// VoiceOver works in its place has its own hidden.
        func testATitledSwitchSpeaksItsTitleAndState() throws {
            try withAccessibility(checkATitledSwitchSpeaksItsTitleAndState)
        }

        private func checkATitledSwitchSpeaksItsTitleAndState() throws {
            func spoken(_ view: some View) throws -> [String?] {
                try element(in: view) { [$0.accessibilityLabel, $0.accessibilityValue] }
            }
            for isOn in [true, false] {
                let ours = try spoken(AstarSwitch("Jitter buffer", isOn: .constant(isOn)))
                XCTAssertEqual(ours, ["Jitter buffer", isOn ? "1" : "0"])
                let stock = Toggle("Jitter buffer", isOn: .constant(isOn)).toggleStyle(.switch)
                XCTAssertEqual(ours, try spoken(stock))
            }
        }

        /// An off switch, usable or not, can be told from the screen behind it.
        func testOffSwitchCanBeSeen() {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let traits = UITraitCollection(userInterfaceStyle: style)
                func parts(_ color: UIColor) -> (grey: CGFloat, alpha: CGFloat) {
                    var (red, green, blue, alpha) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
                    color.resolvedColor(with: traits)
                        .getRed(&red, green: &green, blue: &blue, alpha: &alpha)
                    return ((red + green + blue) / 3, alpha)
                }
                let screen = parts(.systemBackground).grey
                let track = parts(UIColor(AstarColor.switchOff))
                let step = abs(track.grey - screen) * track.alpha
                // The stock one is 0.22 to 0.28 away; disabled is 40% of that.
                XCTAssertGreaterThan(step, 0.2, "\(style.rawValue)")
                XCTAssertGreaterThan(step * 0.4, 0.08, "\(style.rawValue), disabled")
            }
        }

        /// A page taller than its picture is cut off at the bottom.
        func testGalleryPagesFitTheirPictures() {
            // What an iPhone 17's status bar and home indicator take.
            let bars: CGFloat = 62 + 34
            let states = ControlGallery.states.filter { $0.platforms.contains(.phone) }
            XCTAssertEqual(states.count, 33)
            for state in states {
                let env = ShotEnvironment()
                defer { env.tearDown() }
                let page = UIHostingController(rootView: state.view(env))
                let height = page.sizeThatFits(
                    in: CGSize(width: state.phoneSize.width, height: 0)
                ).height
                XCTAssertGreaterThan(height, 300, state.name)
                XCTAssertLessThanOrEqual(height + bars, state.phoneSize.height, state.name)
            }
        }
    }
#endif
