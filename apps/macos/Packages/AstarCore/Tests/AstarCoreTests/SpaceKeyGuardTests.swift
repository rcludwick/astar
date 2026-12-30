// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if canImport(AppKit)
    import AppKit
    import XCTest

    @testable import AstarCore

    // astar-e814: regression coverage for the spacebar PTT monitor's
    // typing-guard. A focused NSTextView (the field editor behind any
    // SwiftUI TextField — DTMF compose, M17 callsign, favorite-label editor,
    // credentials form) must suppress PTT-keying so Space types a literal
    // space instead of transmitting.
    final class SpaceKeyGuardTests: XCTestCase {
        func testTypingIntoATextViewSuppressesPTT() {
            XCTAssertTrue(SpaceKeyGuard.spaceIsTyping(firstResponder: NSTextView()))
        }

        func testNoFirstResponderDoesNotSuppressPTT() {
            XCTAssertFalse(SpaceKeyGuard.spaceIsTyping(firstResponder: nil))
        }

        func testNonTextResponderDoesNotSuppressPTT() {
            XCTAssertFalse(SpaceKeyGuard.spaceIsTyping(firstResponder: NSView()))
        }

        /// A window that says it has a sheet up, so no test has to show one.
        private final class Window: NSWindow {
            var pretendSheet: NSWindow?
            override var attachedSheet: NSWindow? { pretendSheet }
        }

        @MainActor
        private func window(sheet: NSWindow? = nil) -> Window {
            let window = Window(
                contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.pretendSheet = sheet
            return window
        }

        /// The key monitor sees the keys of every window. With a sheet up,
        /// Space presses the sheet's focused button and must not key.
        @MainActor
        func testASheetOnAnyWindowTakesSpace() {
            let plain = window()
            let withSheet = window(sheet: window())
            func taken(_ windows: [NSWindow], _ responder: NSResponder? = nil) -> Bool {
                SpaceKeyGuard.spaceIsTaken(
                    firstResponder: responder, window: windows.first, windows: windows)
            }
            XCTAssertFalse(taken([]))
            XCTAssertFalse(taken([plain]))
            XCTAssertTrue(taken([withSheet]))
            XCTAssertTrue(taken([plain, withSheet]))
            XCTAssertTrue(taken([plain], NSTextView()), "typing still counts")
        }

        /// A claim ends when it is let go, when its control is in no window,
        /// and when the control is gone without having said so.
        @MainActor
        func testASpaceClaimCannotOutliveItsControl() {
            let (here, elsewhere) = (window(), window())
            func picking() -> Bool { SpaceKeyGuard.spaceIsPicking(in: here) }
            var claim: SpaceClaim? = SpaceClaim()
            claim?.window = here
            XCTAssertFalse(picking())
            claim?.isHeld = true
            XCTAssertTrue(picking())
            XCTAssertFalse(SpaceKeyGuard.spaceIsPicking(in: elsewhere))
            XCTAssertFalse(SpaceKeyGuard.spaceIsPicking(in: nil))
            claim?.window = nil
            XCTAssertFalse(picking())
            claim?.window = here
            claim?.isHeld = false
            XCTAssertFalse(picking())

            let other = SpaceClaim()
            other.window = here
            other.isHeld = true
            claim?.isHeld = true
            other.isHeld = false
            XCTAssertTrue(picking(), "another's end is not this one's")
            autoreleasepool { claim = nil }
            XCTAssertFalse(picking())
        }

        /// The whole route, on a call where Space would otherwise key, or
        /// stop what holds the key with VOX on. Letting go of a hold that
        /// began before the sheet still unkeys.
        @MainActor
        func testWithASheetUpSpaceNeitherKeysNorStopsButStillReleases() {
            func action(
                sheet: Bool, keyUp: Bool = false, isRepeat: Bool = false, keyed: Bool = false,
                vox: Bool = false
            ) -> PTTButtonPresentation.SpaceAction {
                PTTButtonPresentation.spaceAction(
                    isKeyUp: keyUp, isRepeat: isRepeat, keyed: keyed,
                    typing: SpaceKeyGuard.spaceIsTaken(
                        firstResponder: NSView(), window: nil,
                        windows: [window(sheet: sheet ? window() : nil)]),
                    answered: true, voxEnabled: vox, canTransmit: true, manualPressStops: vox)
            }
            XCTAssertEqual(action(sheet: false), .press)
            XCTAssertEqual(action(sheet: true), .passThrough)
            XCTAssertEqual(action(sheet: true, keyUp: true), .passThrough)
            XCTAssertEqual(action(sheet: false, vox: true), .stopAll)
            XCTAssertEqual(action(sheet: true, vox: true), .passThrough)
            XCTAssertEqual(action(sheet: true, keyUp: true, keyed: true), .release)
            // Space pressed the sheet's Send and is still down when the sheet
            // has gone: the repeats must not key, or stop the picture.
            XCTAssertEqual(action(sheet: false, isRepeat: true), .consume)
            XCTAssertEqual(action(sheet: false, isRepeat: true, vox: true), .consume)
        }
    }
#endif
