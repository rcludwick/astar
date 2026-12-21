// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AppKit
    import SwiftUI
    import XCTest

    @testable import AstarUI

    @MainActor
    final class MainPanelKeysTests: XCTestCase {
        /// The panel starts its spacebar hold-to-talk monitor when it appears.
        /// Losing that call would leave the Mac without hold-to-talk and
        /// nothing else would notice, so this draws the panel in an offscreen
        /// window and counts the install.
        func testMainPanelInstallsKeyMonitorOnMac() throws {
            let env = ShotEnvironment()
            defer { env.tearDown() }

            let before = MainPanel.keyMonitorInstallCount
            let host = NSHostingView(
                rootView: MainPanel().appObjects(env.objects))
            host.frame = NSRect(x: 0, y: 0, width: 420, height: 640)
            let window = NSWindow(
                contentRect: host.frame, styleMask: [.borderless],
                backing: .buffered, defer: true)
            window.contentView = host
            host.layoutSubtreeIfNeeded()

            let deadline = Date().addingTimeInterval(5)
            while MainPanel.keyMonitorInstallCount == before, Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            }
            XCTAssertEqual(MainPanel.keyMonitorInstallCount, before + 1)
            window.contentView = nil
        }
    }
#endif
