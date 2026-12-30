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

/// Greys that follow what is around them: in a pane they are the system's own,
/// and inside a heading or a button that is already grey or coloured they are a
/// step fainter than it. Words, icons and faces take these. Where a `Color` is
/// needed, as in a choice between a grey and a signal, use `AstarColor`.
enum AstarTone {
    static let primary = HierarchicalShapeStyle.primary
    static let secondary = HierarchicalShapeStyle.secondary
    static let tertiary = HierarchicalShapeStyle.tertiary
    /// The face of a tag in a list row.
    static let tag = HierarchicalShapeStyle.quaternary
}

/// astar's colours, by what they are for. On Apple platforms a token is the
/// system's own colour wherever one does the job, so it follows light, dark and
/// Increase Contrast by itself.
enum AstarColor {
    // MARK: Text

    static let primary = Color.primary
    static let secondary = Color.secondary

    static var tertiary: Color {
        #if os(macOS)
            Color(nsColor: .tertiaryLabelColor)
        #else
            Color(uiColor: .tertiaryLabel)
        #endif
    }

    /// Text and icons on a signal fill.
    static let onFill = Color.white

    /// Text on an orange fill, where white is too faint.
    static let onWarn = Color.black

    /// Words that work as a link. The Mac's own are not the accent colour,
    /// which is harder to read as words.
    static var link: Color {
        #if os(macOS)
            Color(nsColor: .linkColor)
        #else
            accent
        #endif
    }

    // Words in a signal colour. The system colours are too pale to read as
    // small text on a light window, so these three have shades of their own.
    // Dots, meters and fills keep the system colours below.

    static let goodText = adaptive(light: (0.0, 0.42, 0.13), dark: .systemGreen)
    static let warnText = adaptive(light: (0.66, 0.26, 0.0), dark: .systemOrange)
    static let badText = adaptive(
        light: (0.75, 0.07, 0.07),
        dark: PlatformColor(red: 1, green: 0.45, blue: 0.42, alpha: 1))

    // MARK: Signal fills

    static let good = Color.green
    static let warn = Color.orange
    static let bad = Color.red
    static let transmit = Color.red
    static let receive = Color.green
    static let accent = Color.accentColor
    static let favorite = Color.yellow
    /// A slider that sets how strongly the sound is worked on.
    static let processing = Color.blue
    /// The dot of a connection that is not up.
    static let idle = Color.secondary.opacity(0.5)
    /// The dot of a station or device that is not there.
    static let off = Color.secondary.opacity(0.35)
    /// The ring of a station whose state nobody knows.
    static let unknown = Color.gray

    // MARK: Surfaces

    static let card = Color.secondary.opacity(0.06)
    /// The card of the config in use.
    static let cardActive = Color.secondary.opacity(0.12)
    static let badge = Color.secondary.opacity(0.15)
    /// A badge beside one that matters more.
    static let badgeFaint = Color.secondary.opacity(0.12)
    /// Behind a touch-tone command while it is sent.
    static let readout = Color.secondary.opacity(0.1)
    /// A dialpad key.
    static let key = Color.secondary.opacity(0.12)
    /// The face of a button or other control.
    static let control = Color.secondary.opacity(0.18)
    static let controlPressed = Color.secondary.opacity(0.3)

    /// The track of a switch that is off. The iPhone's own is stronger than its
    /// button faces, and a fainter one is lost on a white screen.
    static var switchOff: Color {
        #if os(macOS)
            control
        #else
            Color(uiColor: .tertiaryLabel)
        #endif
    }

    /// The unfilled part of a meter or slider.
    static var track: Color {
        #if os(macOS)
            Color(nsColor: .quaternaryLabelColor)
        #else
            Color(uiColor: .quaternaryLabel)
        #endif
    }

    /// The hollow a picture sits in.
    static let well = Color.secondary.opacity(0.12)
    /// Behind the call's graphs and a search field.
    static var wellFaint: Color { track.opacity(0.5) }
    /// Where a picture can be dropped, and the dashes around it.
    static let dropWell = Color.secondary.opacity(0.08)
    static let dropEdge = Color.secondary.opacity(0.4)

    /// The inside of a text field.
    static var field: Color {
        #if os(macOS)
            Color(nsColor: .textBackgroundColor)
        #else
            Color(uiColor: .systemBackground)
        #endif
    }

    #if os(macOS)
        /// The words in an empty text field: the Mac's own grey as it looks on
        /// a field, but opaque.
        static let prompt = adaptive(
            light: (0.5, 0.5, 0.5), dark: PlatformColor(white: 0.6, alpha: 1))
    #endif

    /// The border of a text field nobody is typing in.
    static let fieldEdge = Color.primary.opacity(0.2)

    /// The arrows on a picker's face. The Mac's own are as dark as its words.
    static var pickerArrow: Color {
        #if os(macOS)
            primary
        #else
            secondary
        #endif
    }

    /// A thin edge around a picture.
    static let hairline = Color.primary.opacity(0.08)

    // MARK: Graphs

    /// Behind the microphone analyzer's graph.
    static let graphShade = Color.black.opacity(0.04)
    static let gridline = Color.secondary.opacity(0.25)
    /// The floor of the level graph.
    static let baseline = Color.secondary.opacity(0.35)
    /// The analyzer's line at the background noise.
    static let markLine = Color.secondary.opacity(0.7)

    // The 3D spectrum looks the same in light and dark mode, and the GPU needs
    // its colours as numbers, so they are in `RidgePalette`.

    private static func adaptive(light: (CGFloat, CGFloat, CGFloat), dark: PlatformColor)
        -> Color
    {
        #if os(macOS)
            Color(
                nsColor: NSColor(name: nil) { appearance in
                    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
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
