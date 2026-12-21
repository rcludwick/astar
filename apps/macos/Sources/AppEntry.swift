// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

#if os(macOS)
    import AppKit
#endif
#if os(iOS)
    import UIKit
#endif

/// Where astar starts. Normally that is straight into `AstarApp`.
///
/// On macOS two arguments start something else instead, and exit before
/// `AstarApp` (and so `AppDelegate`, the status item, the window, the session
/// and every device it opens) ever exists:
///
/// - `--render-shots <dir>` draws every picture in `ShotCatalog` offscreen
///   into `<dir>`, runs the change checks, and exits 0, or 1 on any failure.
/// - `--render-shots-selftest` builds the picture check's environment and
///   exits 1 unless every object in it is the inert kind.
///
/// Both set the activation policy to `.prohibited` first: no Dock icon, no
/// menu bar. The pictures are drawn in windows that are never ordered in, so
/// nothing appears on screen (see `ShotRenderer`). `Tools/shots.sh` is what
/// runs them.
///
/// On the iPhone, `--render-shots <dir>` draws every phone picture in the
/// simulator and exits the same way (see `PhoneShotRenderer`).
/// `Tools/phone-shots.sh` is what runs it.
@main
enum AppEntry {
    static func main() {
        #if os(macOS)
            let arguments = CommandLine.arguments
            if arguments.contains("--render-shots-selftest") {
                NSApplication.shared.setActivationPolicy(.prohibited)
                let ok = MainActor.assumeIsolated { ShotRenderer.selfTest() }
                exit(ok ? 0 : 1)
            }
            if let flag = arguments.firstIndex(of: "--render-shots") {
                NSApplication.shared.setActivationPolicy(.prohibited)
                guard flag + 1 < arguments.count else {
                    print("usage: astar --render-shots <directory>")
                    exit(1)
                }
                let directory = URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
                let ok = MainActor.assumeIsolated { ShotRenderer.renderAll(to: directory) }
                exit(ok ? 0 : 1)
            }
        #endif
        #if os(iOS)
            let arguments = CommandLine.arguments
            if let flag = arguments.firstIndex(of: "--render-shots") {
                guard flag + 1 < arguments.count else {
                    print("usage: astar --render-shots <directory>")
                    exit(1)
                }
                PhoneShotAppDelegate.directory = URL(
                    fileURLWithPath: arguments[flag + 1], isDirectory: true)
                _ = UIApplicationMain(
                    CommandLine.argc, CommandLine.unsafeArgv, nil,
                    NSStringFromClass(PhoneShotAppDelegate.self))
            }
        #endif
        AstarApp.main()
    }
}
