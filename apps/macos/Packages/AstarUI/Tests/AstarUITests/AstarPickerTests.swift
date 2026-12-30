// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AppKit
    import AstarCore
    import SwiftUI
    import XCTest

    @testable import AstarUI

    /// astar's picker row and segmented picker. They change a choice only when
    /// someone picks a different one.
    @MainActor
    final class AstarPickerTests: XCTestCase {
        @MainActor @Observable
        final class Model {
            var value: String
            var isDisabled = false
            @ObservationIgnored private(set) var writes = 0

            init(_ value: String) { self.value = value }

            var binding: Binding<String> {
                Binding(
                    get: { self.value },
                    set: {
                        self.value = $0
                        self.writes += 1
                    })
            }
        }

        private let inputs = [
            AstarOption(value: "a", title: "Built-in Microphone"),
            AstarOption(value: "b", title: "USB Audio", spoken: "USB Audio, in testing"),
            AstarOption(value: "c", title: "Headset"),
        ]

        private func many(_ count: Int) -> [AstarOption<Int>] {
            (0..<count).map { AstarOption(value: $0, title: "Device \($0)") }
        }

        private func labels(_ host: OffscreenHost) -> [String] {
            host.elements.compactMap(\.label)
        }

        // MARK: - Picker row

        func testPickingWritesOnceAndCloses() throws {
            let model = Model("a")
            let host = OffscreenHost {
                AstarPickerRow("Input", selection: model.binding, options: self.inputs)
            }
            XCTAssertFalse(labels(host).contains("Headset"))
            try host.press("Input")
            XCTAssertTrue(labels(host).contains("Headset"))
            XCTAssertEqual(model.writes, 0, "opening")

            try host.press("Headset")
            XCTAssertEqual(model.value, "c")
            XCTAssertEqual(model.writes, 1)
            XCTAssertFalse(labels(host).contains("Headset"))
            XCTAssertEqual(try host.element("Input").value, "Headset")
        }

        func testOpeningAndClosingWritesNothing() throws {
            for start in ["a", "gone"] {
                let model = Model(start)
                let host = OffscreenHost {
                    AstarPickerRow("Input", selection: model.binding, options: self.inputs)
                }
                try host.press("Input")
                XCTAssertTrue(labels(host).contains("Headset"))
                try host.press("Input")
                XCTAssertFalse(labels(host).contains("Headset"))
                XCTAssertEqual(model.writes, 0)
                XCTAssertEqual(model.value, start)
            }
        }

        func testRepickingTheSameValueDoesNotWrite() throws {
            let model = Model("c")
            let host = OffscreenHost {
                AstarPickerRow(
                    "Input", selection: model.binding, options: self.inputs, startsOpen: true)
            }
            try host.press("Headset")
            XCTAssertEqual(model.writes, 0)
            XCTAssertFalse(labels(host).contains("Headset"), "it still closes")
        }

        /// Clicking an option while typing leaves the keyboard in the field, or
        /// the next Space typed would be push-to-talk.
        func testPickingLeavesTheKeyboardInAField() throws {
            let model = Model("a")
            let host = OffscreenHost {
                VStack {
                    AstarTextField("", text: .constant("")).frame(width: 300)
                    AstarPickerRow("Input", selection: model.binding, options: self.inputs)
                }
            }
            func field(_ view: NSView) -> NSTextField? {
                (view as? NSTextField) ?? view.subviews.lazy.compactMap(field).first
            }
            let words = try XCTUnwrap(field(try XCTUnwrap(host.window.contentView)))
            XCTAssertTrue(host.window.makeFirstResponder(words))
            host.settle()
            for name in ["Input", "Headset"] {
                try host.press(name)
                XCTAssertTrue(
                    SpaceKeyGuard.spaceIsTyping(firstResponder: host.window.firstResponder), name)
            }
            XCTAssertEqual(model.value, "c")
        }

        /// The rule behind the test above, which a hidden window cannot put to
        /// the proof by itself: its buttons never take the keyboard.
        func testOnlyAnOptionHandsTheKeyboardOn() {
            typealias Row = AstarPickerRow<String>
            XCTAssertNil(Row.focusAfterClosing(nil), "it is in a field, or nowhere")
            XCTAssertEqual(Row.focusAfterClosing(.face), .face)
            XCTAssertEqual(Row.focusAfterClosing(.option("a")), .face)
        }

        // MARK: - Space during a call

        /// What the app's key monitor does with a Space from `window` on an
        /// answered call. With nothing in the way, it keys.
        private func space(
            in window: NSWindow, up: Bool = false, isRepeat: Bool = false, keyed: Bool = false,
            vox: Bool = false
        ) -> PTTButtonPresentation.SpaceAction {
            PTTButtonPresentation.spaceAction(
                isKeyUp: up, isRepeat: isRepeat, keyed: keyed,
                typing: SpaceKeyGuard.spaceIsTaken(
                    firstResponder: window.firstResponder, window: window, windows: [window]),
                answered: true, voxEnabled: vox, canTransmit: true, manualPressStops: vox,
                picking: SpaceKeyGuard.spaceIsPicking(in: window))
        }

        @MainActor @Observable
        final class Pickers {
            var focused = [true, true]
            var disabled = [false, false]
            var shown = [true, true]
        }

        /// Two open pickers, each told whether an option of its has the
        /// keyboard, since no window here can give it one.
        private struct TwoPickers: View {
            let state: Pickers
            var picks: Binding<String> = .constant("b")

            var body: some View {
                VStack {
                    ForEach(0..<2, id: \.self) { index in
                        if state.shown[index] {
                            AstarPickerRow(
                                "Picker \(index)", selection: picks,
                                options: ["a", "b"].map {
                                    AstarOption(value: $0, title: "\($0)\(index)")
                                }, startsOpen: true
                            )
                            .disabled(state.disabled[index])
                            .environment(
                                \.astarShownState,
                                AstarShownState(hasOptionFocus: state.focused[index]))
                        }
                    }
                }.frame(width: 200)
            }
        }

        func testSpacePicksOnlyWhileAnOptionHasTheKeyboard() {
            typealias Row = AstarPickerRow<String>
            XCTAssertTrue(Row.spacePicks(.option("a"), isOpen: true, options: inputs))
            XCTAssertFalse(Row.spacePicks(nil, isOpen: true, options: inputs))
            XCTAssertFalse(Row.spacePicks(.face, isOpen: true, options: inputs))
            XCTAssertFalse(Row.spacePicks(.option("a"), isOpen: false, options: inputs))
            XCTAssertFalse(
                Row.spacePicks(.option("gone"), isOpen: true, options: inputs), "unplugged")
        }

        func testAnOpenListAloneLeavesSpaceToPushToTalk() throws {
            let host = OffscreenHost {
                AstarPickerRow("Input", selection: .constant("a"), options: self.inputs)
            }
            XCTAssertEqual(space(in: host.window), .press)
            try host.press("Input")
            XCTAssertTrue(labels(host).contains("Headset"))
            XCTAssertEqual(space(in: host.window), .press)
        }

        /// Space goes to the option, down and up, and is push-to-talk again as
        /// soon as the option loses the keyboard, whichever way that happens.
        func testSpacePicksAFocusedOptionAndIsThenPushToTalkAgain() throws {
            let endings: [(String, (Pickers, OffscreenHost) throws -> Void)] = [
                ("focus leaves", { state, _ in state.focused[0] = false }),
                ("disabled", { state, _ in state.disabled[0] = true }),
                ("removed", { state, _ in state.shown[0] = false }),
                ("closed", { _, host in try host.press("Picker 0") }),
                ("picked", { _, host in try host.press("a0") }),
                ("window gone", { _, host in host.window.contentView = nil }),
            ]
            for (name, end) in endings {
                let state = Pickers()
                state.focused[1] = false
                let host = OffscreenHost { TwoPickers(state: state) }
                XCTAssertEqual(space(in: host.window), .passThrough, name)
                XCTAssertEqual(space(in: host.window, up: true), .passThrough, name)
                XCTAssertEqual(space(in: host.window, vox: true), .passThrough, name)
                try end(state, host)
                host.settle()
                XCTAssertEqual(space(in: host.window), .press, name)
                XCTAssertEqual(space(in: host.window, vox: true), .stopAll, name)
            }
        }

        /// One picker going away does not end another's claim.
        func testEachPickerHasItsOwnClaim() {
            let state = Pickers()
            let host = OffscreenHost { TwoPickers(state: state) }
            state.shown[0] = false
            host.settle()
            XCTAssertEqual(space(in: host.window), .passThrough)
            state.focused[1] = false
            host.settle()
            XCTAssertEqual(space(in: host.window), .press)
        }

        /// An option left focused in one window, as in Settings, takes nothing
        /// from the call's.
        func testAClaimCountsOnlyInItsOwnWindow() {
            let settings = OffscreenHost { TwoPickers(state: Pickers()) }
            let call = OffscreenHost { Text("On a call") }
            XCTAssertEqual(space(in: settings.window), .passThrough)
            XCTAssertEqual(space(in: call.window), .press)
        }

        /// Space went down as push-to-talk, and then an option got the
        /// keyboard. Holding on does not pick it, and letting go still unkeys.
        func testSpaceHeldAsPushToTalkNeitherPicksNorSticks() {
            let host = OffscreenHost { TwoPickers(state: Pickers()) }
            XCTAssertTrue(SpaceKeyGuard.spaceIsPicking(in: host.window))
            XCTAssertEqual(space(in: host.window, isRepeat: true, keyed: true), .consume)
            XCTAssertEqual(space(in: host.window, up: true, keyed: true), .release)
            // Unkeyed by something else, such as the time-out, while still down.
            XCTAssertEqual(space(in: host.window, isRepeat: true), .consume)
        }

        /// Space picked an option and is still down when the list has gone.
        func testSpaceStillDownAfterAPickDoesNotKey() throws {
            let state = Pickers()
            state.focused[1] = false
            let host = OffscreenHost { TwoPickers(state: state) }
            try host.press("a0")
            XCTAssertEqual(space(in: host.window, isRepeat: true), .consume)
            XCTAssertEqual(space(in: host.window, up: true), .release, "of nothing: not keyed")
        }

        // MARK: - Beside a label

        /// Opening the list leaves the label beside the picker where it is.
        func testALabelBesideItStaysPut() throws {
            for fills in [true, false] {
                for count in [5, 40] {
                    var fromTop: [CGFloat] = []
                    for open in [false, true] {
                        let host = OffscreenHost {
                            HStack {
                                Text("Beside")
                                AstarPickerRow(
                                    "Input", selection: .constant(0), options: self.many(count),
                                    fillsWidth: fills, startsOpen: open)
                            }.frame(width: 300).fixedSize()
                        }
                        let label = try XCTUnwrap(host.element("Beside").frame)
                        let face = try XCTUnwrap(host.element("Input").frame)
                        XCTAssertEqual(label.midY, face.midY, accuracy: 1, "open \(open)")
                        fromTop.append(host.size.height - label.midY)
                    }
                    XCTAssertEqual(fromTop[0], fromTop[1], accuracy: 0.5, "\(fills) \(count)")
                }
            }
        }

        /// A wrapped title keeps clear of the top and bottom of its face, and a
        /// one-line one leaves the face its height.
        func testWrappedTitleHasRoomInItsFace() {
            let words = "Smooth out the timing of calls over slow links"
            func height(_ view: some View) -> CGFloat {
                NSHostingController(rootView: view)
                    .sizeThatFits(in: CGSize(width: 200, height: 1000)).height
            }
            let wrapped = height(
                AstarPickerRow(
                    "", selection: .constant(0), options: [AstarOption(value: 0, title: words)],
                    fillsWidth: true))
            // The face's sides, its arrows and the gap before them.
            let text = height(
                Text(words).frame(
                    width: 200 - AstarMetrics.pickerPadding * 2 - AstarMetrics.pickerArrowColumn
                        - AstarSpace.gutter
                ).fixedSize(horizontal: false, vertical: true))
            XCTAssertGreaterThan(text, 30)
            XCTAssertEqual(wrapped, text + AstarMetrics.pickerEdgePadding * 2, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(AstarMetrics.pickerEdgePadding, 4)
            XCTAssertEqual(
                height(AstarPickerRow("", selection: .constant("a"), options: inputs)),
                AstarMetrics.pickerHeight)
        }

        /// The value stays the choice; the hint says what pressing does.
        func testHintSaysWhetherTheListIsOpen() throws {
            let host = OffscreenHost {
                AstarPickerRow("Input", selection: .constant("a"), options: self.inputs)
            }
            XCTAssertEqual(try host.element("Input").spoken.help, "Shows the choices")
            try host.press("Input")
            XCTAssertEqual(try host.element("Input").spoken.help, "Hides the choices")
            XCTAssertEqual(try host.element("Input").value, "Built-in Microphone")
        }

        func testMissingSelectionSaysChoose() throws {
            let model = Model("gone")
            let host = OffscreenHost {
                AstarPickerRow(
                    "Input", selection: model.binding, options: self.inputs, startsOpen: true)
            }
            XCTAssertEqual(try host.element("Input").value, "Choose…")
            for option in ["Built-in Microphone", "USB Audio, in testing", "Headset"] {
                XCTAssertFalse(try host.element(option).isSelected, option)
            }
            XCTAssertEqual(model.writes, 0)
            XCTAssertEqual(model.value, "gone")
            try host.press("Headset")
            XCTAssertEqual(model.value, "c")
            XCTAssertEqual(model.writes, 1)
        }

        func testAbsentDeviceStaysNamed() throws {
            let model = Model("USB Audio")
            let options = [
                AstarOption(value: "Built-in", title: "Built-in"),
                AstarOption(value: "USB Audio", title: "USB Audio (not connected)"),
            ]
            let host = OffscreenHost {
                AstarPickerRow("Input", selection: model.binding, options: options)
            }
            XCTAssertEqual(try host.element("Input").value, "USB Audio (not connected)")
            XCTAssertEqual(model.writes, 0)
        }

        func testPickerSpeaksTitleAndChoice() throws {
            for (value, spoken) in [("a", "Built-in Microphone"), ("b", "USB Audio, in testing")] {
                let host = OffscreenHost {
                    AstarPickerRow("Input", selection: .constant(value), options: self.inputs)
                }
                let row = try host.element("Input").spoken
                XCTAssertEqual(row.label, "Input")
                XCTAssertEqual(row.value, spoken)
                XCTAssertEqual(row.role, NSAccessibility.Role.button.rawValue)
                XCTAssertEqual(host.elements.count, 1)
            }
        }

        func testTheChosenOptionIsAnnounced() throws {
            let host = OffscreenHost {
                AstarPickerRow(
                    "Input", selection: .constant("b"), options: self.inputs, startsOpen: true)
            }
            XCTAssertTrue(try host.element("USB Audio, in testing").isSelected)
            XCTAssertFalse(try host.element("Headset").isSelected)
        }

        /// A screen's own label, hint and tooltip are the row's, and do not
        /// take the place of the names of the options.
        func testWordsFromOutsideAreTheRows() throws {
            let host = OffscreenHost {
                AstarPickerRow(
                    "Input", selection: .constant("a"), options: self.inputs, startsOpen: true
                )
                .accessibilityLabel("Microphone").accessibilityHint("Set at connect")
            }
            let row = try host.element("Microphone").spoken
            XCTAssertEqual(row.value, "Built-in Microphone")
            XCTAssertEqual(row.help, "Set at connect")
            for option in ["Built-in Microphone", "USB Audio, in testing", "Headset"] {
                XCTAssertEqual(
                    try host.element(option).spoken.role, NSAccessibility.Role.button.rawValue)
            }
        }

        /// Devices cannot be changed during a call, so the list closes when
        /// one starts, and does not come back by itself.
        func testDisablingClosesTheList() throws {
            struct Row: View {
                let model: Model
                let options: [AstarOption<String>]
                var body: some View {
                    AstarPickerRow(
                        "Input", selection: model.binding, options: options, startsOpen: true
                    )
                    .disabled(model.isDisabled)
                }
            }
            let model = Model("a")
            let host = OffscreenHost { Row(model: model, options: self.inputs) }
            XCTAssertTrue(labels(host).contains("Headset"))
            model.isDisabled = true
            host.settle()
            XCTAssertFalse(labels(host).contains("Headset"))
            try host.press("Input")
            XCTAssertFalse(labels(host).contains("Headset"))
            model.isDisabled = false
            host.settle()
            XCTAssertFalse(labels(host).contains("Headset"))
            XCTAssertEqual(model.writes, 0)
        }

        func testLongListsScroll() throws {
            func height(_ count: Int, open: Bool = true) -> CGFloat {
                NSHostingController(
                    rootView: AstarPickerRow(
                        "Input", selection: .constant(0), options: many(count), startsOpen: open)
                ).sizeThatFits(in: CGSize(width: 300, height: 1000)).height
            }
            XCTAssertEqual(height(40, open: false), height(3, open: false))
            let row = height(8) - height(7)
            XCTAssertGreaterThanOrEqual(row, 20)
            XCTAssertEqual(height(8) - height(2), row * 6, accuracy: 0.01)
            XCTAssertEqual(height(9), height(8))
            XCTAssertEqual(height(40), height(8))

            // It opens where the chosen one can be seen.
            let host = OffscreenHost {
                AstarPickerRow(
                    "Input", selection: .constant(30), options: self.many(40), startsOpen: true
                ).fixedSize()
            }
            let chosen = try XCTUnwrap(host.element("Device 30").frame)
            XCTAssertEqual(host.size.height, height(40))
            // The window's y runs up, so the list is below the row's face.
            let list = CGRect(
                x: 0, y: 0, width: host.size.width,
                height: host.size.height - AstarMetrics.pickerHeight)
            XCTAssertTrue(list.contains(chosen), "\(chosen) in \(list)")
        }

        // MARK: - Colour, divider and outline

        private func picture(_ view: some View) throws -> Pixels {
            let renderer = ImageRenderer(
                content: view.padding(5).background(.white).environment(\.colorScheme, .light))
            renderer.scale = 2
            return Pixels(try XCTUnwrap(renderer.cgImage))
        }

        /// How many pixels are strongly green in the rows `y`. Nothing in a
        /// picker is, until something asks for it.
        private func green(_ picture: Pixels, _ y: Range<Int>? = nil) -> Int {
            var count = 0
            for y in y ?? 0..<picture.height {
                for x in 0..<picture.width {
                    let p = picture[x, y].map(Int.init)
                    if p[1] - max(p[0], p[2]) > 80 { count += 1 }
                }
            }
            return count
        }

        private static let ink = Color(red: 0, green: 0.6, blue: 0)
        /// Where the face ends in a picture: its margin and height, doubled.
        private static let faceEnd = Int(5 + AstarMetrics.pickerHeight) * 2

        /// An option's colour is on its words and icon, in the list and, once
        /// chosen, on the face. The other options stay as they are.
        func testAnOptionsColour() throws {
            func counts(chosen: String, icon: AstarIcon? = nil) throws -> (face: Int, list: Int) {
                let options = [
                    AstarOption(value: "a", title: "First"),
                    AstarOption(value: "b", title: "", icon: icon, color: Self.ink),
                    AstarOption(value: "c", title: "Second", color: Self.ink),
                ]
                let drawn = try picture(
                    AstarPickerRow(
                        "", selection: .constant(chosen), options: options, startsOpen: true))
                return (
                    green(drawn, 0..<Self.faceEnd), green(drawn, Self.faceEnd..<drawn.height)
                )
            }
            let plain = try counts(chosen: "a")
            XCTAssertEqual(plain.face, 0)
            XCTAssertGreaterThan(plain.list, 50)
            let chosen = try counts(chosen: "c")
            XCTAssertGreaterThan(chosen.face, 50)
            XCTAssertEqual(chosen.list, plain.list, "the tick keeps its own colour")
            let icon = try counts(chosen: "b", icon: .starFill)
            XCTAssertGreaterThan(icon.face, 50)
            XCTAssertGreaterThan(icon.list, plain.list + 50)
        }

        /// The outline goes round the face, whose place the list never shares.
        func testTheOutlineIsOnTheFaceOnly() throws {
            for fills in [true, false] {
                var ring: [Int] = []
                for open in [false, true] {
                    func draw(_ outline: Color?) throws -> Pixels {
                        try picture(
                            AstarPickerRow(
                                "", selection: .constant("a"), options: inputs, fillsWidth: fills,
                                outline: outline, startsOpen: open
                            ).frame(width: fills ? 200 : nil))
                    }
                    XCTAssertEqual(green(try draw(nil)), 0)
                    let drawn = try draw(Self.ink)
                    ring.append(green(drawn, 0..<Self.faceEnd))
                    XCTAssertEqual(green(drawn, Self.faceEnd..<drawn.height), 0, "in the list")
                    // Along the top and the bottom of the face.
                    let across = drawn.width / 2
                    for y in [5 * 2 + 1, Self.faceEnd - 2] {
                        let p = drawn[across, y].map(Int.init)
                        XCTAssertGreaterThan(p[1] - p[0], 80, "row \(y), open \(open)")
                    }
                }
                XCTAssertGreaterThan(ring[0], 500)
                XCTAssertEqual(ring[0], ring[1], "the same open as closed")
            }
        }

        /// A divider takes a little room after its option, which a long list
        /// has too, and is nothing to VoiceOver.
        func testADividerTakesRoomAndSaysNothing() throws {
            func divided(_ count: Int, after index: Int?) -> [AstarOption<Int>] {
                many(count).map {
                    var option = $0
                    option.hasDivider = option.value == index
                    return option
                }
            }
            func height(_ options: [AstarOption<Int>], open: Bool = true) -> CGFloat {
                NSHostingController(
                    rootView: AstarPickerRow(
                        "Input", selection: .constant(0), options: options, startsOpen: open)
                ).sizeThatFits(in: CGSize(width: 300, height: 1000)).height
            }
            let line = height(divided(3, after: 0)) - height(many(3))
            XCTAssertGreaterThan(line, 0)
            XCTAssertLessThan(line, 12)
            XCTAssertEqual(height(divided(8, after: 0)) - height(many(8)), line)
            XCTAssertEqual(height(divided(40, after: 0)) - height(many(40)), line, "scrolls")
            XCTAssertEqual(height(divided(40, after: 20)), height(many(40)), "out of sight")
            XCTAssertEqual(height(divided(3, after: 2)), height(many(3)), "nothing follows it")
            XCTAssertEqual(
                height(divided(3, after: 0), open: false), height(many(3), open: false))

            for count in [3, 40] {
                func spoken(_ options: [AstarOption<Int>]) -> [OffscreenHost.Spoken] {
                    OffscreenHost {
                        AstarPickerRow(
                            "Input", selection: .constant(0), options: options, startsOpen: true
                        ).fixedSize()
                    }.elements.map(\.spoken)
                }
                XCTAssertEqual(spoken(divided(count, after: 0)), spoken(many(count)))
            }
        }

        /// The row is as wide open as closed, so nothing beside it moves.
        func testOpeningDoesNotChangeTheWidth() {
            func width(_ value: String, open: Bool, fills: Bool = false, in room: CGFloat? = nil)
                -> CGFloat
            {
                let row = AstarPickerRow(
                    "Input", selection: .constant(value), options: inputs, fillsWidth: fills,
                    startsOpen: open)
                return NSHostingController(rootView: row)
                    .sizeThatFits(in: CGSize(width: room ?? 1000, height: 1000)).width
            }
            let closed = width("a", open: false)
            XCTAssertLessThan(closed, 300)
            XCTAssertEqual(width("a", open: true), closed)
            // Nor does picking a shorter one.
            XCTAssertEqual(width("c", open: false), closed)
            XCTAssertEqual(width("a", open: false, in: 100), 100)
            XCTAssertEqual(width("a", open: true, in: 100), 100)
            XCTAssertEqual(width("a", open: false, fills: true, in: 400), 400)
            XCTAssertEqual(width("a", open: true, fills: true, in: 400), 400)
        }

        /// VoiceOver's outlines go around the row's face and each option.
        func testPickerElementsCoverWhatIsDrawn() throws {
            let host = OffscreenHost {
                AstarPickerRow(
                    "Input", selection: .constant("a"), options: self.inputs, startsOpen: true
                ).fixedSize()
            }
            let face = CGRect(
                x: 0, y: 0, width: host.size.width, height: AstarMetrics.pickerHeight)
            let row = try XCTUnwrap(host.element("Input").frame)
            // The window's y runs up.
            XCTAssertEqual(row.size, face.size)
            XCTAssertEqual(row.minX, 0)
            XCTAssertEqual(row.maxY, host.size.height)
            var last = row.minY
            for name in ["Built-in Microphone", "USB Audio, in testing", "Headset"] {
                let option = try XCTUnwrap(host.element(name).frame)
                XCTAssertGreaterThan(option.width, host.size.width - 20)
                XCTAssertLessThanOrEqual(option.width, host.size.width)
                XCTAssertEqual(option.height, AstarMetrics.optionHeight)
                XCTAssertLessThanOrEqual(option.maxY, last)
                last = option.minY
            }
        }

        // MARK: - Segmented

        /// Words about the choice are read on each part of it.
        func testHelpIsReadOnEveryPart() throws {
            let host = OffscreenHost {
                AstarSegmented(
                    "Input", selection: .constant("a"), options: self.inputs, help: "In a call")
            }
            XCTAssertEqual(try host.element("Built-in Microphone").spoken.help, "In a call")
            XCTAssertEqual(try host.element("Headset").spoken.help, "In a call")
        }

        func testSegmentsWriteOnlyAChange() throws {
            let model = Model("a")
            let host = OffscreenHost {
                AstarSegmented("Show", selection: model.binding, options: self.inputs)
            }
            try host.press("Built-in Microphone")
            XCTAssertEqual(model.writes, 0)
            try host.press("Headset")
            XCTAssertEqual(model.value, "c")
            XCTAssertEqual(model.writes, 1)
        }

        func testSegmentsAreOneGroupAndSayWhichIsSelected() throws {
            for chosen in ["a", "b", "c", "gone"] {
                let model = Model(chosen)
                let host = OffscreenHost {
                    AstarSegmented("Show", selection: model.binding, options: self.inputs)
                }
                XCTAssertEqual(
                    labels(host),
                    ["Show", "Built-in Microphone", "USB Audio, in testing", "Headset"])
                XCTAssertEqual(
                    try host.element("Show").spoken.role, NSAccessibility.Role.group.rawValue)
                for option in inputs {
                    XCTAssertEqual(
                        try host.element(option.spoken ?? option.title).isSelected,
                        option.value == chosen)
                }
                XCTAssertEqual(model.writes, 0)
            }
        }

        func testDisabledPickersDoNothing() throws {
            let model = Model("a")
            let host = OffscreenHost {
                VStack {
                    AstarPickerRow("Input", selection: model.binding, options: self.inputs)
                    AstarSegmented("Show", selection: model.binding, options: self.inputs)
                }.disabled(true)
            }
            try host.press("Headset")
            try host.press("Input")
            XCTAssertEqual(labels(host).filter { $0 == "Headset" }.count, 1)
            XCTAssertEqual(model.writes, 0)
        }

        /// Too many parts for the width go on more rows of the same columns,
        /// all of them inside and none cut short.
        func testSegmentsFoldRatherThanOverflow() throws {
            let options = many(9)
            for width: CGFloat in [800, 400, 220, 60] {
                let host = OffscreenHost {
                    AstarSegmented("Show", selection: .constant(0), options: options)
                        .frame(width: width, alignment: .leading)
                }
                let frames = try options.map { try XCTUnwrap(host.element($0.title).frame) }
                for (index, frame) in frames.enumerated() {
                    XCTAssertGreaterThanOrEqual(frame.minX, 0)
                    XCTAssertLessThanOrEqual(frame.maxX, width)
                    XCTAssertEqual(frame.size, frames[0].size)
                    for other in frames[..<index] {
                        XCTAssertTrue(frame.insetBy(dx: 0.1, dy: 0.1).intersection(other).isEmpty)
                    }
                }
                let rows = Set(frames.map(\.minY)).count
                XCTAssertEqual(rows == 1, width == 800, "\(rows) rows at \(width)")
            }
        }

        // MARK: - Size

        func testPickersAreTheStockSizes() {
            func size(_ view: some View) -> CGSize {
                NSHostingController(rootView: view)
                    .sizeThatFits(in: CGSize(width: 1000, height: 1000))
            }
            func assertClose(_ ours: CGSize, _ stock: CGSize, _ what: String, line: UInt = #line) {
                XCTAssertEqual(ours.width, stock.width, accuracy: 1, what, line: line)
                XCTAssertEqual(ours.height, stock.height, accuracy: 0.5, what, line: line)
            }
            for value in ["a", "c"] {
                assertClose(
                    size(AstarPickerRow("", selection: .constant(value), options: inputs)),
                    size(
                        Picker("", selection: .constant(value)) {
                            ForEach(self.inputs) { Text($0.title) }
                        }.labelsHidden().fixedSize()),
                    "row \(value)")
            }
            for (ours, stock) in [
                (AstarButtonStyle.Size.small, ControlSize.small), (.regular, .regular),
            ] {
                assertClose(
                    size(
                        AstarSegmented(
                            "", selection: .constant("a"), options: inputs, size: ours)),
                    size(
                        Picker("", selection: .constant("a")) {
                            ForEach(self.inputs) { Text($0.title) }
                        }.labelsHidden().pickerStyle(.segmented).controlSize(stock).fixedSize()),
                    "segmented \(ours)")
            }
        }
    }
#endif
