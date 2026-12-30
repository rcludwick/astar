// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import AstarStation
import SwiftUI

#if os(macOS)
    import AppKit
#endif

extension MainPanel {
    func setKeyed(_ on: Bool) {
        guard keyed != on else { return }  // gesture onChanged fires repeatedly
        guard on == false || session.status == .answered else { return }
        keyed = on
        try? session.setPTT(on)
    }

    /// The universal stop while VOX is on (Space; design S6).
    /// It goes straight to `stopAllTransmit()`, which only ever unkeys:
    /// with VOX on there is no Manual press to pair, so `setKeyed` is not
    /// involved.
    private func stopAllFromVoxControl() {
        session.stopAllTransmit()
    }

    /// Spacebar hold-to-talk while the popover is focused (local monitor; a
    /// global hotkey would need Accessibility permission — a later option).
    ///
    /// astar-e814: while NOT currently keyed, Space must pass through
    /// untouched (not consumed, not keying the transmitter) whenever a
    /// text field has focus — SwiftUI `TextField`s edit through the
    /// window's field editor, an `NSTextView` — so typing a space into
    /// the DTMF/M17-callsign/favorite-label/credentials fields mid-call
    /// never keys the radio. The check is skipped once `keyed` is
    /// already true: if the operator is holding Space and focus then
    /// moves to a field, the eventual keyUp must still reach us and
    /// unkey, rather than being swallowed by the field — leaving the
    /// transmitter stuck on.
    func installKeyMonitor() {
        #if os(macOS)
            guard keyMonitor == nil else { return }
            #if DEBUG
                Self.keyMonitorInstallCount += 1
            #endif
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
                guard event.keyCode == 49 else { return event }  // 49 = Space
                // Every rule and its order live in the tested
                // PTTButtonPresentation.spaceAction: a keyUp while keyed always
                // releases (even after VOX was turned on mid-hold, or a field
                // took focus, or transmit was disabled), a space typed into a
                // field passes through (astar-e814), with VOX on Space is the
                // universal stop while something holds, else hold-to-talk.
                let window = event.window ?? NSApp.keyWindow
                let action = PTTButtonPresentation.spaceAction(
                    isKeyUp: event.type == .keyUp,
                    isRepeat: event.type == .keyDown && event.isARepeat,
                    keyed: keyed,
                    // This monitor sees every window's keys. With a sheet up,
                    // Space is for the sheet's focused button, not PTT.
                    typing: SpaceKeyGuard.spaceIsTaken(
                        firstResponder: window?.firstResponder, window: window,
                        windows: NSApp.windows),
                    answered: session.status == .answered,
                    voxEnabled: session.voxEnabled,
                    canTransmit: session.canTransmit,
                    manualPressStops: session.manualPressStops,
                    picking: SpaceKeyGuard.spaceIsPicking(in: window))
                switch action {
                case .passThrough: return event
                case .consume: break
                case .press: setKeyed(true)
                case .release: setKeyed(false)
                case .stopAll: stopAllFromVoxControl()
                }
                return nil  // consume Space (no beep / scroll)
            }
        #endif
    }

    func removeKeyMonitor() {
        #if os(macOS)
            if let m = keyMonitor {
                NSEvent.removeMonitor(m)
                keyMonitor = nil
            }
        #endif
        if keyed { setKeyed(false) }  // fail-safe: never leave it keyed
    }
}
