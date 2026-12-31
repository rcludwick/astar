// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

/// What the shared screens call the device astar runs on, and its system.
public enum DeviceWords {
    #if os(macOS)
        public static let device = "Mac"
        public static let system = "macOS"
        public static let settingsApp = "System Settings"
        public static let filesApp = "Finder"
        /// The built-in speaker: a Mac has a pair, an iPhone names one.
        public static let speaker = "speakers"
    #else
        public static let device = "iPhone"
        public static let system = "iOS"
        public static let settingsApp = "Settings"
        public static let filesApp = "Files"
        public static let speaker = "speaker"
    #endif
}
