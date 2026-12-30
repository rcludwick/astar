// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

/// The text styles astar uses. Each follows Dynamic Type.
enum AstarTextStyle {
    case title2, title3, headline, subheadline, body, callout, footnote, caption, caption2

    fileprivate var font: Font {
        switch self {
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .body: .body
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption
        case .caption2: .caption2
        }
    }
}

/// Which letterforms a piece of text takes.
enum AstarFace {
    case standard
    /// Figures of one width, for numbers that change in place.
    case digits
    /// Every character one width, for codes and callsigns.
    case mono
}

extension Font {
    /// A text style in a weight and a face. No weight, the default, leaves
    /// the style's own alone, so a headline stays semibold.
    static func astar(
        _ style: AstarTextStyle, _ weight: Font.Weight? = nil, face: AstarFace = .standard
    ) -> Font {
        (weight.map { style.font.weight($0) } ?? style.font).face(face)
    }

    /// This font with a face's letterforms.
    func face(_ face: AstarFace) -> Font {
        switch face {
        case .standard: self
        case .digits: monospacedDigit()
        case .mono: monospaced()
        }
    }

    /// A symbol at a size in points, for icons that do not follow a text style.
    static func astarSymbol(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    /// Words at a size in points, for the few inside graphs and drawn controls
    /// that must fit whatever the text size.
    static func astarFixed(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }
}
