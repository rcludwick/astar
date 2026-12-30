// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if canImport(AppKit)
    import AppKit

    /// astar-e814: guards the spacebar hold-to-talk monitor in `MainPanel`
    /// against keying the transmitter while the user is typing into a text
    /// field (DTMF compose, M17 callsign prompt, favorite-label editor,
    /// credentials form, ...). SwiftUI `TextField`s edit through the window's
    /// field editor, which AppKit represents as an `NSTextView` — so treat
    /// any `NSTextView`-based first responder as "the user is typing."
    public enum SpaceKeyGuard {
        /// True when Space should pass through untouched — not key PTT, not
        /// be consumed — because a text view has keyboard focus.
        public static func spaceIsTyping(firstResponder: NSResponder?) -> Bool {
            firstResponder is NSTextView
        }

        /// True when Space belongs to something other than push-to-talk: a
        /// text field being typed in, an option of an open list, which it
        /// picks, or a sheet, where it presses the focused button. `window` is
        /// the one the key came from. `windows` is every window of the app: the
        /// key monitor sees the keys of all of them, and a sheet open on one
        /// means the person is busy with it, so it counts whichever window the
        /// key came from.
        @MainActor
        public static func spaceIsTaken(
            firstResponder: NSResponder?, window: NSWindow?, windows: [NSWindow]
        ) -> Bool {
            spaceIsTyping(firstResponder: firstResponder)
                || spaceIsPicking(in: window)
                || windows.contains { $0.attachedSheet != nil }
        }

        /// True while an option of an open list in `window` has the keyboard.
        @MainActor
        public static func spaceIsPicking(in window: NSWindow?) -> Bool {
            guard let window else { return false }
            return SpaceClaim.held.contains { $0.claim?.window === window }
        }
    }

    /// One control's claim on Space, held while pressing Space would work the
    /// control and not push-to-talk.
    ///
    /// A claim that outlived its reason would leave the operator with a dead
    /// Space bar, so it counts only in the window its control is in, for keys
    /// that come from that window, and it ends with the control: each control
    /// owns its own, and nothing else keeps it.
    @MainActor
    public final class SpaceClaim {
        fileprivate struct Held {
            weak var claim: SpaceClaim?
        }

        fileprivate static var held: [Held] = []

        /// The window the control is in now.
        public weak var window: NSWindow?

        public var isHeld = false {
            didSet {
                Self.held.removeAll { $0.claim == nil || $0.claim === self }
                if isHeld { Self.held.append(Held(claim: self)) }
            }
        }

        public init() {}
    }
#endif
