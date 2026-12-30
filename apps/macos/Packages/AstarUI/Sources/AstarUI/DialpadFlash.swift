// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation

/// Which dialpad key is lit after a press.
struct DialpadFlash {
    private(set) var key: String?
    private var presses = 0

    /// How long to hold a key lit before clearing it with no fade, or nil to
    /// clear it at once and let the fade show it.
    static func hold(reduceMotion: Bool) -> TimeInterval? {
        AstarMotion.isAllowed(reduceMotion: reduceMotion) ? nil : 0.25
    }

    /// Lights a key. Returns the press, to clear it with.
    mutating func light(_ key: String) -> Int {
        self.key = key
        presses += 1
        return presses
    }

    /// Clears a press's key, unless there has been another press since, of
    /// this key or any other.
    mutating func clear(_ press: Int) {
        if press == presses { key = nil }
    }
}
