// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AppKit
    import AstarCore
    import AstarStation

    /// Posts VoiceOver announcements for astar's async call-session events
    /// (astar-b167, accessibility-audit finding F6). Owned for the app's full
    /// lifetime — a sibling of `StatusItemController` in `AppDelegate` — so
    /// announcements fire whether or not the popover window is open, the same
    /// reasoning `session.start()`'s baseline poll already uses.
    ///
    /// Thin by design: the wording and edge rules live in
    /// `AccessibilityAnnouncementPlanner`, and which value each channel
    /// follows lives in `CallAnnouncementFeed` (both AstarCore, both
    /// unit-tested). This class only (1) supplies the talk-timer phase from
    /// the stored default, and (2) posts the resulting `Announcement`s via
    /// `NSAccessibility`.
    @MainActor
    final class AccessibilityAnnouncer {
        /// Follows the session and the Bluetooth controller for the
        /// announcer's lifetime.
        private var feed: CallAnnouncementFeed?

        init(session: CallSession, bluetooth: BluetoothPTTController) {
            feed = CallAnnouncementFeed(
                session: session, bluetooth: bluetooth,
                talkTimerPhase: { Self.talkTimerPhase(session: $0) },
                post: { Self.post($0) })
        }

        /// Reads the same app-global talk-timer default (`@AppStorage`-backed,
        /// `Sources/FavoritesSettingsView.swift`) MenuPopover's dot uses, so the
        /// announcer and the visible dot can never disagree about the phase.
        private static func talkTimerPhase(session: CallSession) -> TalkTimer.Phase? {
            let defaults = ProcessStorage.defaults
            let enabled =
                defaults.object(forKey: TalkTimerDefaults.enabledKey) != nil
                ? defaults.bool(forKey: TalkTimerDefaults.enabledKey) : TalkTimer.defaultEnabled
            let minutes =
                defaults.object(forKey: TalkTimerDefaults.minutesKey) != nil
                ? defaults.integer(forKey: TalkTimerDefaults.minutesKey)
                : TalkTimer.defaultLimitMinutes
            return session.talkTimerPhase(
                defaultEnabled: enabled, defaultLimitSeconds: minutes * 60)
        }

        private static func post(_ announcements: [Announcement]) {
            for announcement in announcements {
                post(announcement.text, priority: announcement.priority)
            }
        }

        /// One-off announcement helper (astar-b167, audit F21/F22): for
        /// view-local state that never reaches `CallSession` — credential
        /// save/test outcomes (`CredentialsView`), the serial PTT self-test
        /// detection (`SetupsView`) — so those views don't need their own
        /// planner instance. Posts on the key window's content view when one
        /// exists, else `NSApp` itself (VoiceOver ignores this when off, so
        /// this is safe to call unconditionally).
        static func post(_ text: String, priority: Announcement.Priority) {
            let element: Any = NSApp.keyWindow?.contentView ?? NSApp as Any
            let level: NSAccessibilityPriorityLevel = priority == .high ? .high : .medium
            NSAccessibility.post(
                element: element,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: text,
                    .priority: level.rawValue,
                ])
        }
    }
#endif
