// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation

/// What a PTT button does while Settings or the setup wizard is open.
///
/// With one of those panes up, the person is changing how astar is set up, not
/// operating it, so a button press must not dial a repeater or change the
/// selected one. The press still lights the "button detected" indicator (the
/// controllers record it before they ask this rule), and the volume keys keep
/// working so the person can set the level while they test. A call that is
/// already up is left alone: a press during it still talks, and letting go
/// always stops transmit.
public enum SetupPaneButtonRule {
    /// Whether a press with no call up may start a dial.
    public static func idlePress(setupPaneOpen: Bool) -> Bool {
        !setupPaneOpen
    }

    /// Whether a remote key's action may run.
    public static func remoteKey(_ key: BLERemoteAction, setupPaneOpen: Bool) -> Bool {
        switch key {
        case .volumeUp, .volumeDown: true
        case .repeaterNext, .repeaterPrevious: !setupPaneOpen
        }
    }
}

extension SetupPaneButtonRule {
    /// Whether the PTT buttons count Settings or the wizard as open. A hidden
    /// or closed window shows nothing, so to the person Settings has closed.
    public static func setupPaneOpen(paneIsSetupPane: Bool, windowVisible: Bool) -> Bool {
        paneIsSetupPane && windowVisible
    }
}
