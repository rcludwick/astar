// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AppKit
    import AstarCore
    import SwiftUI
    import XCTest

    @testable import AstarUI

    /// astar's text field. It has to stay a real text field underneath: that
    /// is how the app knows a Space is being typed and is not push-to-talk.
    @MainActor
    final class AstarFieldTests: XCTestCase {
        @MainActor @Observable
        final class Model {
            var text = ""
            var wantsFocus = false
            @ObservationIgnored var hadFocus = false
            @ObservationIgnored var submits = 0
        }

        private struct Form: View {
            @Bindable var model: Model
            let isSecure: Bool
            @FocusState private var isFocused: Bool

            var body: some View {
                AstarTextField("Callsign", text: $model.text, isSecure: isSecure)
                    .frame(width: 200)
                    .focused($isFocused)
                    .onSubmit { model.submits += 1 }
                    .onChange(of: model.wantsFocus) { isFocused = model.wantsFocus }
                    .onChange(of: isFocused) { if isFocused { model.hadFocus = true } }
            }
        }

        private func textField(in host: OffscreenHost) throws -> NSTextField {
            func all(_ view: NSView) -> [NSTextField] {
                ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(all)
            }
            let fields = all(try XCTUnwrap(host.window.contentView)).filter(\.isEditable)
            XCTAssertEqual(fields.count, 1)
            return try XCTUnwrap(fields.first)
        }

        /// What the app's key monitor would do with a Space on an answered
        /// call, where nothing but a text field keeps it from keying.
        private func spaceOnACall(in window: NSWindow) -> PTTButtonPresentation.SpaceAction {
            PTTButtonPresentation.spaceAction(
                isKeyUp: false, isRepeat: false, keyed: false,
                typing: SpaceKeyGuard.spaceIsTaken(
                    firstResponder: window.firstResponder, window: window, windows: [window]),
                answered: true, voxEnabled: false, canTransmit: true, manualPressStops: false)
        }

        func testTypingNeverKeys() throws {
            for isSecure in [false, true] {
                for bordered in [true, false] {
                    let model = Model()
                    let host = OffscreenHost {
                        AstarTextField(
                            "Message", text: Bindable(model).text, isSecure: isSecure,
                            bordered: bordered
                        ).frame(width: 200)
                    }
                    let field = try textField(in: host)
                    XCTAssertEqual(field is NSSecureTextField, isSecure)
                    host.window.makeFirstResponder(nil)
                    XCTAssertFalse(
                        SpaceKeyGuard.spaceIsTyping(firstResponder: host.window.firstResponder))
                    XCTAssertEqual(spaceOnACall(in: host.window), .press)

                    XCTAssertTrue(host.window.makeFirstResponder(field))
                    host.settle()
                    XCTAssertTrue(
                        SpaceKeyGuard.spaceIsTyping(firstResponder: host.window.firstResponder),
                        "secure \(isSecure), bordered \(bordered)")
                    XCTAssertEqual(spaceOnACall(in: host.window), .passThrough)

                    // And the Space is a character of the text.
                    let editor = try XCTUnwrap(host.window.firstResponder as? NSTextView)
                    for letters in ["a", " ", "b"] {
                        editor.insertText(letters, replacementRange: editor.selectedRange())
                    }
                    host.settle()
                    XCTAssertEqual(model.text, "a b")
                    XCTAssertTrue(
                        SpaceKeyGuard.spaceIsTyping(firstResponder: host.window.firstResponder))
                }
            }
        }

        func testSubmitAndFocusReachTheCaller() throws {
            for isSecure in [false, true] {
                let model = Model()
                let host = OffscreenHost { Form(model: model, isSecure: isSecure) }
                host.window.makeFirstResponder(nil)
                XCTAssertFalse(
                    SpaceKeyGuard.spaceIsTyping(firstResponder: host.window.firstResponder))

                // The caller can put the keyboard in the field, and hears of it.
                model.wantsFocus = true
                host.settle()
                XCTAssertTrue(
                    SpaceKeyGuard.spaceIsTyping(firstResponder: host.window.firstResponder))
                XCTAssertTrue(model.hadFocus)

                let editor = try XCTUnwrap(host.window.firstResponder as? NSTextView)
                editor.insertText("N0CALL", replacementRange: editor.selectedRange())
                editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                host.settle()
                XCTAssertEqual(model.text, "N0CALL")
                XCTAssertEqual(model.submits, 1)
            }
        }

        /// Grey with the keyboard and without it, so that it never looks like
        /// something typed.
        func testPromptIsGrey() throws {
            for scheme in [ColorScheme.light, .dark] {
                for isSecure in [false, true] {
                    for hasKeyboard in [false, true] {
                        let host = OffscreenHost {
                            AstarTextField(
                                "Callsign", text: .constant(""), isSecure: isSecure,
                                bordered: false
                            )
                            .frame(width: 100).padding(6).background(AstarColor.field)
                            .environment(\.colorScheme, scheme)
                        }
                        host.window.appearance = NSAppearance(
                            named: scheme == .dark ? .darkAqua : .aqua)
                        let field = try textField(in: host)
                        host.window.makeFirstResponder(hasKeyboard ? field : nil)
                        host.settle()
                        let ink = try strongestInk(of: host, isDark: scheme == .dark)
                        let what = "\(scheme), secure \(isSecure), keyboard \(hasKeyboard): \(ink)"
                        // The stock field with a border measures 0.54 and 0.68.
                        if scheme == .dark {
                            XCTAssertTrue((0.5...0.72).contains(ink), what)
                        } else {
                            XCTAssertTrue((0.48...0.7).contains(ink), what)
                        }
                    }
                }
            }
        }

        /// The brightness of the darkest grey, or the lightest on a dark field.
        private func strongestInk(of host: OffscreenHost, isDark: Bool) throws -> CGFloat {
            let view = try XCTUnwrap(host.window.contentView)
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            var greys: [CGFloat] = []
            for x in 0..<bitmap.pixelsWide {
                for y in 0..<bitmap.pixelsHigh {
                    // Not the blue insertion point.
                    if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                        color.saturationComponent < 0.2
                    {
                        greys.append(color.brightnessComponent)
                    }
                }
            }
            return try XCTUnwrap(isDark ? greys.max() : greys.min())
        }

        /// The prompt is what an empty field is known by.
        func testPromptIsSpokenAsOnAStockField() throws {
            func prompts(_ view: some View) -> [String?] {
                OffscreenHost { view.frame(width: 200) }.elements.map {
                    $0.object.value(forKey: "accessibilityPlaceholderValue") as? String
                }
            }
            for isSecure in [false, true] {
                let ours = prompts(
                    AstarTextField("Callsign", text: .constant(""), isSecure: isSecure))
                XCTAssertEqual(ours, ["Callsign"], "secure \(isSecure)")
                XCTAssertEqual(
                    ours,
                    isSecure
                        ? prompts(SecureField("Callsign", text: .constant("")))
                        : prompts(TextField("Callsign", text: .constant(""))))
            }
        }

        /// What a password manager reads to know which field is which.
        func testAutofillKindReachesTheField() throws {
            let host = OffscreenHost {
                AstarTextField("", text: .constant("")).textContentType(.username)
                    .frame(width: 200)
            }
            XCTAssertEqual(try textField(in: host).contentType, .username)
        }

        func testDisabledFieldTakesNoKeyboard() throws {
            let host = OffscreenHost {
                AstarTextField("", text: .constant("x")).frame(width: 200).disabled(true)
            }
            func all(_ view: NSView) -> [NSTextField] {
                ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(all)
            }
            let field = try XCTUnwrap(all(try XCTUnwrap(host.window.contentView)).first)
            XCTAssertFalse(field.acceptsFirstResponder && field.isEditable)
        }

        /// Read as the stock one is, with and without a label from the screen,
        /// and one thing to step to.
        func testFieldSpeaksAsAField() throws {
            for (isSecure, text) in [(false, "1999"), (true, "1999"), (false, ""), (true, "")] {
                for label in [nil, "Node number or address"] {
                    func named(_ view: some View) -> AnyView {
                        label.map { AnyView(view.accessibilityLabel($0)) } ?? AnyView(view)
                    }
                    let ours = OffscreenHost {
                        named(
                            AstarTextField("Node", text: .constant(text), isSecure: isSecure)
                                .frame(width: 200))
                    }
                    let stock = OffscreenHost {
                        if isSecure {
                            named(SecureField("Node", text: .constant(text)).frame(width: 200))
                        } else {
                            named(TextField("Node", text: .constant(text)).frame(width: 200))
                        }
                    }
                    XCTAssertEqual(ours.elements.map(\.spoken), stock.elements.map(\.spoken))
                    XCTAssertEqual(ours.elements.count, 1)
                }
            }
        }

        /// VoiceOver's outline goes around the border, not only the words.
        func testFieldElementCoversTheBorder() throws {
            let host = OffscreenHost {
                AstarTextField("", text: .constant("1999")).frame(width: 200)
                    .accessibilityLabel("Node").padding(20)
            }
            let drawn = CGRect(x: 20, y: 20, width: 200, height: AstarMetrics.fieldHeight)
            let frame = try XCTUnwrap(host.element("Node").frame)
            XCTAssertTrue(frame.insetBy(dx: -1, dy: -1).contains(drawn), "\(frame) \(drawn)")
            XCTAssertTrue(drawn.insetBy(dx: -3, dy: -3).contains(frame), "\(frame) \(drawn)")
        }

        /// The iPhone's one-line field, and one with large text, which is as
        /// tall as its words and the padding around them.
        func testBorderShapeFollowsThePadding() {
            let shape = AstarBorderShape(padding: CGSize(width: 9, height: 3), minHeight: 36)
            XCTAssertEqual(
                shape.path(in: CGRect(x: 0, y: 0, width: 352, height: 22)).boundingRect,
                CGRect(x: -9, y: -7, width: 370, height: 36))
            XCTAssertEqual(
                shape.path(in: CGRect(x: 0, y: 0, width: 352, height: 50)).boundingRect,
                CGRect(x: -9, y: -3, width: 370, height: 56))
        }

        func testFieldIsTheStockSize() {
            func height(_ view: some View) -> CGFloat {
                NSHostingView(rootView: view.frame(width: 150)).fittingSize.height
            }
            XCTAssertEqual(
                height(AstarTextField("Name", text: .constant("a"))),
                height(TextField("Name", text: .constant("a")).textFieldStyle(.roundedBorder)))
            XCTAssertEqual(
                height(AstarTextField("Name", text: .constant("a"), bordered: false)),
                height(TextField("Name", text: .constant("a")).textFieldStyle(.plain)))
            // Swapping in a password's dots moves nothing.
            XCTAssertEqual(
                height(AstarTextField("Name", text: .constant("a"), isSecure: true)),
                AstarMetrics.fieldHeight)
        }

        /// A row whose other parts are lower offers the field their height. The
        /// border is drawn at its own all the same, so the row must be told.
        func testALowRowDoesNotSquashTheField() {
            let host = NSHostingController(
                rootView: AstarTextField("", text: .constant("")).frame(width: 150))
            XCTAssertEqual(
                host.sizeThatFits(in: CGSize(width: 150, height: 16)).height,
                AstarMetrics.fieldHeight)
        }
    }
#endif
