// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// Speaks a one-off announcement to VoiceOver, the same words on both
/// platforms.
enum Announcer {
    /// VoiceOver ignores this when it is off, so it is safe to call
    /// unconditionally. `.high` interrupts; `.medium` queues behind whatever
    /// is already speaking, on a phone as on the Mac.
    @MainActor
    static func post(_ text: String, priority: Announcement.Priority) {
        #if os(macOS)
            // Posts on the key window's content view when one exists, else
            // `NSApp` itself.
            let element: Any = NSApp.keyWindow?.contentView ?? NSApp as Any
            let level: NSAccessibilityPriorityLevel = priority == .high ? .high : .medium
            NSAccessibility.post(
                element: element,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: text,
                    .priority: level.rawValue,
                ])
        #else
            let spoken = NSMutableAttributedString(string: text)
            if priority == .medium {
                spoken.addAttribute(
                    .accessibilitySpeechQueueAnnouncement, value: true,
                    range: NSRange(location: 0, length: spoken.length))
            }
            UIAccessibility.post(notification: .announcement, argument: spoken)
        #endif
    }
}
