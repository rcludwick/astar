// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

enum AstarMotion {
    /// Whether anything may move on its own, such as a spinner.
    static func isAllowed(reduceMotion: Bool) -> Bool { !reduceMotion }

    /// `base`, or no animation at all for someone who has asked the system to
    /// reduce motion.
    static func animation(_ base: Animation, reduceMotion: Bool) -> Animation? {
        isAllowed(reduceMotion: reduceMotion) ? base : nil
    }
}

extension View {
    /// `animation(_:value:)`, or no animation for someone who has asked the
    /// system to reduce motion.
    func astarAnimation(_ base: Animation, value: some Equatable) -> some View {
        modifier(AstarAnimation(base: base, value: value))
    }
}

private struct AstarAnimation<Value: Equatable>: ViewModifier {
    let base: Animation
    let value: Value

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(
            AstarMotion.animation(base, reduceMotion: reduceMotion), value: value)
    }
}
