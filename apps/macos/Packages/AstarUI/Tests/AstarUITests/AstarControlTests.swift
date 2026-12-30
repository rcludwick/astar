// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AppKit
    import SwiftUI
    import XCTest

    @testable import AstarUI

    /// astar's switch, buttons and disclosure, pressed and read the way
    /// VoiceOver and the mouse do it, in a window that is never shown.
    @MainActor
    final class AstarControlTests: XCTestCase {
        /// A value the controls under test write to, and how often they did.
        @MainActor @Observable
        final class Model {
            var value: Bool
            @ObservationIgnored private(set) var writes = 0

            init(_ value: Bool) { self.value = value }

            var binding: Binding<Bool> {
                Binding(
                    get: { self.value },
                    set: {
                        self.value = $0
                        self.writes += 1
                    })
            }
        }

        // MARK: - Switch

        func testSwitchFlipsItsBinding() throws {
            let model = Model(false)
            let host = OffscreenHost { AstarSwitch("Noise reduction", isOn: model.binding) }
            try host.press("Noise reduction")
            XCTAssertTrue(model.value)
            XCTAssertEqual(model.writes, 1)
            try host.press("Noise reduction")
            XCTAssertFalse(model.value)
            XCTAssertEqual(model.writes, 2)
        }

        /// The TX switch is on while `txDisabled` is false.
        func testInvertedBindingKeepsItsDirection() throws {
            let txDisabled = Model(false)
            let host = OffscreenHost {
                AstarSwitch(
                    "TX enabled",
                    isOn: Binding(
                        get: { !txDisabled.value }, set: { txDisabled.binding.wrappedValue = !$0 }))
            }
            try host.press("TX enabled")
            XCTAssertTrue(txDisabled.value)
            try host.press("TX enabled")
            XCTAssertFalse(txDisabled.value)
            XCTAssertEqual(txDisabled.writes, 2)
        }

        func testSwitchSpeaksAsASwitch() throws {
            for isOn in [true, false] {
                for showsTitle in [true, false] {
                    let ours = OffscreenHost {
                        AstarSwitch(
                            "Voice compression", isOn: .constant(isOn), showsTitle: showsTitle)
                    }
                    let stock = OffscreenHost {
                        if showsTitle {
                            Toggle("Voice compression", isOn: .constant(isOn)).toggleStyle(.switch)
                        } else {
                            Toggle("Voice compression", isOn: .constant(isOn)).toggleStyle(.switch)
                                .labelsHidden()
                        }
                    }
                    XCTAssertEqual(
                        try ours.element("Voice compression").spoken,
                        try stock.element("Voice compression").spoken,
                        "on \(isOn), title shown \(showsTitle)")
                    // Nothing more to step through than the stock one has.
                    XCTAssertEqual(ours.elements.map(\.spoken), stock.elements.map(\.spoken))
                }
            }
        }

        /// VoiceOver's outline is on the switch, at the far end of its row,
        /// and on nothing else.
        func testSwitchElementCoversTheDrawnSwitch() throws {
            for showsTitle in [true, false] {
                for title in ["Noise", "Smooth out the timing of calls over slow links, always"] {
                    let host = OffscreenHost {
                        AstarSwitch(title, isOn: .constant(true), showsTitle: showsTitle)
                            .frame(width: 200, alignment: .leading)
                    }
                    let track = AstarMetrics.switchTrack
                    let drawn = CGRect(
                        x: showsTitle ? 200 - track.width : 0,
                        y: (host.size.height - track.height) / 2, width: track.width,
                        height: track.height)
                    let frame = try XCTUnwrap(host.element(title).frame)
                    XCTAssertTrue(
                        frame.insetBy(dx: -1, dy: -1).contains(drawn), "\(frame) \(drawn)")
                    // And not on the whole row, or the window. The system's
                    // own switch says it is up to 12 points wider than drawn.
                    XCTAssertTrue(
                        drawn.insetBy(dx: -12, dy: -4).contains(frame), "\(frame) \(drawn)")
                }
            }
        }

        /// A label, a hint or a tooltip a screen puts on the switch reaches
        /// VoiceOver as it does on the stock one.
        func testWordsFromOutsideReadAsOnAStockSwitch() throws {
            func heard(_ view: some View) -> [OffscreenHost.Spoken] {
                OffscreenHost { view }.elements.map(\.spoken)
            }
            let ours = AstarSwitch("Jitter buffer", isOn: .constant(true))
            let stock = Toggle("Jitter buffer", isOn: .constant(true)).toggleStyle(.switch)

            let label = heard(ours.accessibilityLabel("Smoothing"))
            XCTAssertEqual(label, heard(stock.accessibilityLabel("Smoothing")))
            XCTAssertTrue(label.contains { $0.label == "Smoothing" }, "\(label)")

            let hint = heard(ours.accessibilityHint("Adds a short delay"))
            XCTAssertEqual(hint, heard(stock.accessibilityHint("Adds a short delay")))
            XCTAssertTrue(hint.contains { $0.help == "Adds a short delay" }, "\(hint)")

            let tooltip = heard(ours.help("For slow links"))
            XCTAssertEqual(tooltip, heard(stock.help("For slow links")))
            XCTAssertTrue(tooltip.contains { $0.help == "For slow links" }, "\(tooltip)")
        }

        func testDisabledSwitchDoesNotFlip() throws {
            let model = Model(false)
            let host = OffscreenHost {
                VStack {
                    AstarSwitch("Full duplex", isOn: model.binding)
                    AstarSwitch("Full duplex", isOn: model.binding).button
                }
                .disabled(true)
            }
            let elements = host.elements.filter { $0.label == "Full duplex" }
            XCTAssertEqual(elements.count, 2)
            for element in elements {
                XCTAssertFalse(element.isEnabled)
                element.press()
                host.settle()
            }
            XCTAssertFalse(model.value)
            XCTAssertEqual(model.writes, 0)
        }

        /// The button under the switch, which a click or a tap works, flips it
        /// once a press, like the switch VoiceOver works. A real click cannot
        /// be sent here: AppKit delivers none to a window never shown.
        func testTheButtonUnderTheSwitchFlipsItOnce() throws {
            let model = Model(false)
            let host = OffscreenHost { AstarSwitch("Jitter buffer", isOn: model.binding).button }
            try host.press("Jitter buffer")
            XCTAssertTrue(model.value)
            XCTAssertEqual(model.writes, 1)
        }

        // MARK: - Buttons

        func testEveryKindOfButtonActsOnceAndKeepsItsName() throws {
            for kind in AstarButtonStyle.Kind.allCases {
                let model = Model(false)
                let host = OffscreenHost {
                    VStack {
                        Button("Save") { model.binding.wrappedValue = true }.astarButton(kind)
                        Button("Send") { model.binding.wrappedValue = true }.astarButton(kind)
                            .disabled(true)
                    }
                }
                XCTAssertEqual(try host.element("Save").spoken.role, "AXButton")
                try host.press("Save")
                XCTAssertEqual(model.writes, 1, "\(kind)")
                try host.press("Send")
                XCTAssertEqual(model.writes, 1, "\(kind), disabled")
            }
        }

        // MARK: - Disclosure

        func testDisclosureSpeaksItsState() throws {
            let model = Model(false)
            let host = OffscreenHost {
                AstarDisclosure(isExpanded: model.binding) {
                    Text("Keys")
                } label: {
                    Label("Dialpad", systemImage: "circle.grid.3x3.fill")
                }
            }
            let closed = try host.element("Dialpad").spoken
            XCTAssertEqual(closed.value, "collapsed")
            XCTAssertEqual(closed.role, NSAccessibility.Role.button.rawValue)
            XCTAssertThrowsError(try host.element("Keys"))

            try host.press("Dialpad")
            XCTAssertTrue(model.value)
            XCTAssertEqual(model.writes, 1)
            XCTAssertEqual(try host.element("Dialpad").spoken.value, "expanded")
            XCTAssertNoThrow(try host.element("Keys"))
        }

        /// The focus ring stays inside the header, where a scroll view cannot
        /// clip it, and is drawn over neither the triangle nor any words.
        func testDisclosureRingTouchesNothing() throws {
            let margin: CGFloat = 10
            func draw(focused: Bool, open: Bool) throws -> (Pixels, CGFloat) {
                func disclosure(_ open: Bool) -> some View {
                    AstarDisclosure(isExpanded: .constant(open)) {
                        Text("What is inside")
                    } label: {
                        Text("Quick settings")
                    }
                    .environment(\.astarShownState, AstarShownState(isFocused: focused))
                    .frame(width: 200)
                }
                let header = NSHostingView(rootView: disclosure(false)).fittingSize.height
                let renderer = ImageRenderer(
                    content: disclosure(open).padding(margin).background(.white)
                        .environment(\.colorScheme, .light))
                renderer.scale = 2
                return (Pixels(try XCTUnwrap(renderer.cgImage)), header)
            }
            for open in [true, false] {
                let (plain, header) = try draw(focused: false, open: open)
                let (ringed, _) = try draw(focused: true, open: open)
                XCTAssertEqual(plain.width, ringed.width)
                XCTAssertEqual(plain.height, ringed.height)
                var ring = 0
                var overdrawn = 0
                var outside = 0
                let inside = CGRect(
                    x: margin * 2, y: margin * 2, width: 200 * 2, height: header * 2)
                for y in 0..<plain.height {
                    for x in 0..<plain.width
                    where Pixels.differ(plain[x, y], ringed[x, y]) {
                        ring += 1
                        if plain[x, y] != [255, 255, 255] { overdrawn += 1 }
                        if !inside.contains(CGPoint(x: x, y: y)) { outside += 1 }
                    }
                }
                XCTAssertGreaterThan(ring, 500, "open \(open)")
                XCTAssertEqual(overdrawn, 0, "open \(open)")
                XCTAssertEqual(outside, 0, "open \(open)")
            }
        }

        // MARK: - Size

        /// On the Mac the new controls take the room the stock ones do.
        func testControlsAreTheStockSizes() {
            func size(_ view: some View) -> CGSize { NSHostingView(rootView: view).fittingSize }
            func assertClose(
                _ ours: CGSize, _ stock: CGSize, _ what: String, line: UInt = #line
            ) {
                XCTAssertEqual(ours.width, stock.width, accuracy: 1, what, line: line)
                XCTAssertEqual(ours.height, stock.height, accuracy: 1, what, line: line)
            }
            // The app's switches are all the small ones.
            XCTAssertEqual(
                size(AstarSwitch("A", isOn: .constant(true), showsTitle: false)),
                AstarMetrics.switchTrack)
            for (ours, stock) in [
                (AstarButtonStyle.Size.small, ControlSize.small), (.regular, .regular),
            ] {
                assertClose(
                    size(Button("Connect") {}.astarButton(size: ours)),
                    size(Button("Connect") {}.buttonStyle(.bordered).controlSize(stock)),
                    "button \(ours)")
                assertClose(
                    size(Button("Connect") {}.astarButton(.quiet, size: ours)),
                    size(Button("Connect") {}.buttonStyle(.borderless).controlSize(stock)),
                    "quiet \(ours)")
                assertClose(
                    size(Button("Connect") {}.astarButton(.link, size: ours)),
                    size(Button("Connect") {}.buttonStyle(.link).controlSize(stock)),
                    "link \(ours)")
            }
            for open in [true, false] {
                assertClose(
                    size(
                        AstarDisclosure(isExpanded: .constant(open)) {
                            Text("x")
                        } label: {
                            Text("Dialpad")
                        }),
                    size(
                        DisclosureGroup(isExpanded: .constant(open)) {
                            Text("x")
                        } label: {
                            Text("Dialpad")
                        }),
                    "disclosure, open \(open)")
            }
        }

        /// Given too little height, a control with long words keeps the room
        /// they need rather than drawing them over its neighbour.
        func testLongWordsAreNeverSqueezed() {
            let words = "Remove the downloaded data from this device"
            var controls: [(String, AnyView)] = [
                ("switch", AnyView(AstarSwitch(words, isOn: .constant(true)))),
                ("button", AnyView(Button(words) {}.astarButton())),
                (
                    "disclosure",
                    AnyView(
                        AstarDisclosure(isExpanded: .constant(false)) {
                        } label: {
                            Text(words)
                        })
                ),
                (
                    "stepper",
                    AnyView(
                        AstarStepper(words, value: .constant(5), in: 1...30, spokenValue: "5"))
                ),
            ]
            let options = [words, "Off"].map { AstarOption(value: $0, title: $0) }
            for open in [true, false] {
                controls.append(
                    (
                        "picker, open \(open)",
                        AnyView(
                            AstarPickerRow(
                                "", selection: .constant(words), options: options,
                                startsOpen: open))
                    ))
            }
            controls.append(
                (
                    "segmented",
                    AnyView(AstarSegmented("", selection: .constant(words), options: options))
                ))
            let width: CGFloat = 160
            for (name, control) in controls {
                func height(in room: CGFloat) -> CGFloat {
                    NSHostingController(rootView: control)
                        .sizeThatFits(in: CGSize(width: width, height: room)).height
                }
                let needed = height(in: 1000)
                XCTAssertGreaterThan(needed, 30, name)
                XCTAssertEqual(height(in: 20), needed, name)
            }
        }

        /// The Mac's off switch is the colour of its other control faces.
        func testOffSwitchIsTheControlColour() {
            XCTAssertEqual(AstarColor.switchOff, AstarColor.control)
        }

        // MARK: - Gallery

        /// A picture taller than the simulator can draw comes out black, and a
        /// page taller than its picture makes the Mac's window grow.
        func testGalleryPagesFitTheirPictures() {
            XCTAssertFalse(ControlGallery.states.isEmpty)
            for state in ControlGallery.states {
                XCTAssertTrue(state.isGallery, state.name)
                XCTAssertLessThanOrEqual(state.phoneSize.height * 3, 8192, state.name)
                guard state.platforms.contains(.mac) else { continue }
                let env = ShotEnvironment()
                defer { env.tearDown() }
                let page = NSHostingController(rootView: state.view(env))
                XCTAssertLessThanOrEqual(
                    page.sizeThatFits(in: .zero).height, state.size.height, state.name)
            }
        }
    }

    /// A picture's pixels as 8-bit red, green and blue.
    struct Pixels {
        let width: Int
        let height: Int
        private var bytes: [UInt8]

        init(_ image: CGImage) {
            width = image.width
            height = image.height
            bytes = [UInt8](repeating: 0, count: width * height * 4)
            let context = CGContext(
                data: &bytes, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }

        /// Words drawn twice can come out a shade or two apart.
        static func differ(_ one: [UInt8], _ other: [UInt8]) -> Bool {
            zip(one, other).contains { abs(Int($0) - Int($1)) > 3 }
        }

        subscript(x: Int, y: Int) -> [UInt8] {
            let at = (y * width + x) * 4
            return Array(bytes[at..<at + 3])
        }
    }

    /// A view in a window that is never ordered in, with the means to find and
    /// press what is in it.
    @MainActor
    final class OffscreenHost {
        struct Spoken: Equatable {
            var label: String?
            var value: String?
            var role: String?
            var subrole: String?
            /// The hint or the tooltip.
            var help: String?
        }

        /// One accessibility element. SwiftUI's own answer the accessibility
        /// messages without declaring the protocol, so they are sent by name.
        @MainActor
        struct Element {
            let object: NSObject

            fileprivate func ask(_ name: String) -> Any? {
                let selector = NSSelectorFromString(name)
                guard object.responds(to: selector) else { return nil }
                return object.perform(selector)?.takeUnretainedValue()
            }

            /// What it is called. A stock control is named by the text beside
            /// it, and a menu has its name with attributes.
            var label: String? {
                let title = ask("accessibilityTitle")
                return ask("accessibilityLabel") as? String ?? title as? String
                    ?? (title as? NSAttributedString)?.string
                    ?? (ask("accessibilityTitleUIElement") as? NSObject).flatMap {
                        Element(object: $0).value
                    }
            }

            var value: String? { ask("accessibilityValue").map { "\($0)" } }

            var spoken: Spoken {
                Spoken(
                    label: label, value: value, role: ask("accessibilityRole") as? String,
                    subrole: ask("accessibilitySubrole") as? String,
                    help: ask("accessibilityHelp") as? String)
            }

            /// Whether it is announced as the selected one of its group.
            var isSelected: Bool { object.value(forKey: "accessibilitySelected") as? Bool ?? false }

            var isEnabled: Bool {
                // A list's rows do not answer this one.
                guard object.responds(to: NSSelectorFromString("isAccessibilityEnabled")) else {
                    return true
                }
                return object.value(forKey: "accessibilityEnabled") as? Bool ?? true
            }

            /// The words a slider or stepper is read as having for its value.
            var valueDescription: String? { ask("accessibilityValueDescription") as? String }

            /// Where VoiceOver puts its outline.
            var frame: CGRect? {
                (object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue
            }

            /// What VoiceOver does to a slider or a stepper.
            func adjust(up: Bool) {
                _ = object.perform(
                    NSSelectorFromString(
                        up ? "accessibilityPerformIncrement" : "accessibilityPerformDecrement"))
            }

            func press() { _ = object.perform(NSSelectorFromString("accessibilityPerformPress")) }
        }

        struct NotFound: Error { let label: String }

        /// Never ordered in. Tests put the keyboard in it.
        let window: NSWindow
        private let view: NSView

        init(@ViewBuilder _ content: () -> some View) {
            // SwiftUI builds its accessibility tree only once something asks
            // for it, as VoiceOver does with this attribute.
            NSApplication.shared.accessibilitySetValue(
                true as NSNumber,
                forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
            let host = NSHostingView(rootView: content())
            host.frame = CGRect(origin: .zero, size: host.fittingSize)
            window = NSWindow(
                contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            view = host
            settle()
        }

        var size: CGSize { view.frame.size }

        func settle() {
            for _ in 0..<5 {
                view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }

        /// Every accessibility element, in VoiceOver's order.
        var elements: [Element] {
            func inside(_ object: NSObject) -> [Element] {
                // A list hands over stand-ins for its rows, which hold nothing
                // until the window is on screen. The rows themselves do.
                if let table = object as? NSTableView {
                    return (0..<table.numberOfRows).flatMap { row in
                        table.rowView(atRow: row, makeIfNecessary: true).map(rowContents) ?? []
                    }
                }
                return (Element(object: object).ask("accessibilityChildren") as? [NSObject] ?? [])
                    .flatMap { [Element(object: $0)] + inside($0) }
            }
            func rowContents(_ view: NSView) -> [Element] {
                view.subviews.flatMap { subview in
                    let found = inside(subview)
                    return found.isEmpty ? rowContents(subview) : found
                }
            }
            return inside(view)
        }

        /// The control called `label`, or failing that the text that says it.
        func element(_ label: String) throws -> Element {
            let all = elements
            guard
                let found = all.first(where: { $0.label == label })
                    ?? all.first(where: { $0.value == label })
            else { throw NotFound(label: label) }
            return found
        }

        func press(_ label: String) throws {
            try element(label).press()
            settle()
        }

        func adjust(_ label: String, up: Bool) throws {
            try element(label).adjust(up: up)
            settle()
        }
    }
#endif
