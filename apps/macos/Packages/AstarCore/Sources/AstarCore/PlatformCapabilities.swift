// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation

/// What this platform's build can offer, so shared screens ask one place
/// instead of repeating `#if os(macOS)`.
public enum PlatformCapabilities {
    /// USB radio interfaces with serial push-to-talk (the UCI150 and custom
    /// serial). Phones leave them out; Bluetooth PTT buttons stay.
    public static let serialPTT: Bool = {
        #if os(macOS)
            return true
        #else
            return false
        #endif
    }()

    /// SSTV Send Picture. A phone has no control that reaches it.
    public static let sendPicture: Bool = {
        #if os(macOS)
            return true
        #else
            return false
        #endif
    }()

    /// The keys a Bluetooth button has besides push-to-talk, such as the
    /// M600's volume and channel keys. astar reads them through the Mac's
    /// Input Monitoring; a phone has no such thing, so nothing there may
    /// offer them.
    public static let remoteKeys: Bool = {
        #if os(macOS)
            return true
        #else
            return false
        #endif
    }()

    /// The Update button beside the version, and Settings → Updates. On a
    /// phone the App Store handles updates.
    public static let updateNotice: Bool = {
        #if os(macOS)
            return true
        #else
            return false
        #endif
    }()

    /// Whether a session may offer picture sending at all: the engine build
    /// carries the sender (`Station.pictureSendingCompiled`, true in every
    /// xcframework slice) AND this platform has a control that reaches it.
    /// A phone's engine has the sender with nothing to reach it, so this
    /// keeps the engine's own gate shut there whatever the setting says.
    public static var pictureSendingCompiled: Bool {
        Station.pictureSendingCompiled && sendPicture
    }
}
