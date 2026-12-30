// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI
import XCTest

@testable import AstarUI

#if os(macOS)
    import AppKit
#endif

/// The tokens in `Design/`: what they are today, and that the new colours for
/// words can be read.
final class DesignTokenTests: XCTestCase {
    func testTokensAreTodaysValues() {
        XCTAssertEqual(AstarColor.card, Color.secondary.opacity(0.06))
        XCTAssertEqual(AstarColor.badge, Color.secondary.opacity(0.15))
        XCTAssertEqual(AstarColor.key, Color.secondary.opacity(0.12))
        XCTAssertEqual(AstarColor.control, Color.secondary.opacity(0.18))
        XCTAssertEqual(AstarColor.controlPressed, Color.secondary.opacity(0.3))
        XCTAssertEqual(AstarColor.well, Color.secondary.opacity(0.12))
        XCTAssertEqual(AstarColor.hairline, Color.primary.opacity(0.08))
        XCTAssertEqual(AstarColor.cardActive, Color.secondary.opacity(0.12))
        XCTAssertEqual(AstarColor.badgeFaint, Color.secondary.opacity(0.12))
        XCTAssertEqual(AstarColor.readout, Color.secondary.opacity(0.1))
        XCTAssertEqual(AstarColor.dropWell, Color.secondary.opacity(0.08))
        XCTAssertEqual(AstarColor.dropEdge, Color.secondary.opacity(0.4))
        XCTAssertEqual(AstarColor.idle, Color.secondary.opacity(0.5))
        XCTAssertEqual(AstarColor.off, Color.secondary.opacity(0.35))
        XCTAssertEqual(AstarColor.gridline, Color.secondary.opacity(0.25))
        XCTAssertEqual(AstarColor.baseline, Color.secondary.opacity(0.35))
        XCTAssertEqual(AstarColor.markLine, Color.secondary.opacity(0.7))
        XCTAssertEqual(AstarColor.graphShade, Color.black.opacity(0.04))
    }

    func testFontsAreTodaysFonts() {
        XCTAssertEqual(Font.astar(.caption, face: .digits), Font.caption.monospacedDigit())
        XCTAssertEqual(Font.astar(.callout, .medium), Font.callout.weight(.medium))
        XCTAssertEqual(Font.astar(.body, face: .mono), Font.body.monospaced())
        XCTAssertEqual(Font.astar(.body), Font.body)
    }

    /// No weight leaves the style's own alone, so a headline stays semibold;
    /// `.regular` really is regular.
    func testRegularIsAWeightOfItsOwn() {
        XCTAssertEqual(Font.astar(.headline), Font.headline)
        XCTAssertEqual(Font.astar(.headline, .regular), Font.headline.weight(.regular))
        XCTAssertNotEqual(Font.astar(.headline, .regular), Font.headline)
    }

    func testReduceMotionDropsAnimation() {
        XCTAssertNil(AstarMotion.animation(.easeOut, reduceMotion: true))
        XCTAssertNotNil(AstarMotion.animation(.easeOut, reduceMotion: false))
        XCTAssertFalse(AstarMotion.isAllowed(reduceMotion: true))
        XCTAssertTrue(AstarMotion.isAllowed(reduceMotion: false))
    }

    #if os(iOS)
        func testPhoneTouchTargets() {
            XCTAssertEqual(AstarMetrics.touchTarget, 44)
        }
    #endif

    #if os(macOS)
        /// WCAG contrast of each text colour on the window and on a card laid
        /// over the window, in light and in dark. 4.5 to 1 is the minimum for
        /// small text; `secondary` is Apple's own colour and is held to 3.
        func testStatusTextIsReadable() throws {
            let texts: [(name: String, color: Color, floor: Double)] = [
                ("goodText", AstarColor.goodText, 4.5),
                ("warnText", AstarColor.warnText, 4.5),
                ("badText", AstarColor.badText, 4.5),
                ("primary", AstarColor.primary, 4.5),
                ("secondary", AstarColor.secondary, 3),
            ]
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                let appearance = try XCTUnwrap(NSAppearance(named: name))
                let scheme = name == .aqua ? "light" : "dark"
                let window = try resolve(Color(nsColor: .windowBackgroundColor), appearance)
                let card = try resolve(AstarColor.card, appearance).over(window)
                for text in texts {
                    for (place, surface) in [("window", window), ("card", card)] {
                        let ink = try resolve(text.color, appearance).over(surface)
                        let ratio = ink.contrast(with: surface)
                        print(
                            String(
                                format: "contrast %@ %@ on %@: %.2f", scheme, text.name, place,
                                ratio))
                        XCTAssertGreaterThanOrEqual(
                            ratio, text.floor, "\(scheme) \(text.name) on \(place)")
                    }
                }
            }
        }

        /// astar's link reads as well as the stock one, on the window and on a
        /// card: the colour each is drawn in, taken from a picture of it.
        @MainActor
        func testLinkIsAsReadableAsTheStockOne() throws {
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                let appearance = try XCTUnwrap(NSAppearance(named: name))
                let window = try resolve(Color(nsColor: .windowBackgroundColor), appearance)
                for (place, onCard) in [("window", false), ("card", true)] {
                    let surface =
                        onCard ? try resolve(AstarColor.card, appearance).over(window) : window
                    func ink(_ button: some View) throws -> RGBA {
                        // Solid at this size, not all edges.
                        let host = NSHostingView(
                            rootView: button.font(.system(size: 60, weight: .black)).padding(10)
                                .background(Color(nsColor: .windowBackgroundColor)))
                        host.appearance = appearance
                        host.frame.size = host.fittingSize
                        let picture = try XCTUnwrap(
                            host.bitmapImageRepForCachingDisplay(in: host.bounds))
                        host.cacheDisplay(in: host.bounds, to: picture)
                        let pixels = Pixels(try XCTUnwrap(picture.cgImage))
                        var seen: [[UInt8]: Int] = [:]
                        for y in 0..<pixels.height {
                            for x in 0..<pixels.width { seen[pixels[x, y], default: 0] += 1 }
                        }
                        // The most of it is the window, and the next the words.
                        let byCount = seen.sorted { $0.value > $1.value }
                        let p = try XCTUnwrap(byCount.dropFirst().first).key.map {
                            Double($0) / 255
                        }
                        return RGBA(r: p[0], g: p[1], b: p[2], a: 1)
                    }
                    let ours = try ink(Button("M") {}.astarButton(.link)).contrast(with: surface)
                    let stock = try ink(Button("M") {}.buttonStyle(.link)).contrast(with: surface)
                    let old = try resolve(AstarColor.accent, appearance).contrast(with: surface)
                    let scheme = name == .aqua ? "light" : "dark"
                    print(
                        String(
                            format: "link %@ on %@: astar %.2f, stock %.2f, accent %.2f", scheme,
                            place, ours, stock, old))
                    XCTAssertGreaterThanOrEqual(ours, stock - 0.05, "\(scheme) on \(place)")
                }
            }
        }

        /// `color` as it is drawn under `appearance`.
        private func resolve(_ color: Color, _ appearance: NSAppearance) throws -> RGBA {
            var drawn: NSColor?
            appearance.performAsCurrentDrawingAppearance {
                drawn = NSColor(color).usingColorSpace(.sRGB)
            }
            let c = try XCTUnwrap(drawn)
            return RGBA(
                r: c.redComponent, g: c.greenComponent, b: c.blueComponent, a: c.alphaComponent)
        }
    #endif
}

#if os(macOS)
    private struct RGBA {
        var r, g, b, a: Double

        /// This colour composited over an opaque one.
        func over(_ under: RGBA) -> RGBA {
            RGBA(
                r: r * a + under.r * (1 - a), g: g * a + under.g * (1 - a),
                b: b * a + under.b * (1 - a), a: 1)
        }

        /// WCAG relative luminance.
        private var luminance: Double {
            func linear(_ v: Double) -> Double {
                v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }

        func contrast(with other: RGBA) -> Double {
            let (x, y) = (luminance, other.luminance)
            return (max(x, y) + 0.05) / (min(x, y) + 0.05)
        }
    }
#endif
