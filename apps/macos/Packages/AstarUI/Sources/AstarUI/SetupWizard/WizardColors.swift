// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

#if os(macOS)
    import AppKit
    private typealias PlatformColor = NSColor
#else
    import UIKit
    private typealias PlatformColor = UIColor
#endif

/// Green and orange for small text in the wizard. The system colours are
/// bright enough to wash out on the light window at caption size, so light
/// mode gets darker shades (both above 4.5:1 on white) and dark mode keeps
/// the system ones.
extension ShapeStyle where Self == Color {
    static var wizardGood: Color { adaptive(light: (0.0, 0.42, 0.13), dark: .systemGreen) }
    static var wizardWarn: Color { adaptive(light: (0.70, 0.28, 0.0), dark: .systemOrange) }

    private static func adaptive(light: (CGFloat, CGFloat, CGFloat), dark: PlatformColor)
        -> Color
    {
        #if os(macOS)
            Color(
                nsColor: NSColor(name: nil) { appearance in
                    let isDark =
                        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                    return isDark
                        ? dark
                        : NSColor(srgbRed: light.0, green: light.1, blue: light.2, alpha: 1)
                })
        #else
            Color(
                uiColor: UIColor { traits in
                    traits.userInterfaceStyle == .dark
                        ? dark
                        : UIColor(red: light.0, green: light.1, blue: light.2, alpha: 1)
                })
        #endif
    }
}
