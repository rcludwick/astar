// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import CoreGraphics
import CoreText
import Foundation

/// A test card drawn at exactly a mode's size: colour bars, a grey ramp, the
/// callsign and mode name in big type, and fine detail to judge sharpness by.
/// Top to bottom: 30% bars, 12% ramp, 38% text, 20% detail.
public enum SstvTestCard {
    public static let name = "Test card"

    private static let bars: [(UInt8, UInt8, UInt8)] = [
        (255, 255, 255), (255, 255, 0), (0, 255, 255), (0, 255, 0),
        (255, 0, 255), (255, 0, 0), (0, 0, 255), (0, 0, 0),
    ]

    public static func draw(
        width: Int, height: Int, modeName: String, callsign: String
    ) -> SstvSourceImage {
        let width = max(width, 1)
        let height = max(height, 1)
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { raw in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                let ctx = CGContext(
                    data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            ctx.setShouldAntialias(false)
            ctx.setAllowsAntialiasing(false)
            // Rows are measured from the top; CoreGraphics counts from the bottom.
            func fill(_ x: Int, _ top: Int, _ w: Int, _ h: Int, _ r: Int, _ g: Int, _ b: Int) {
                ctx.setFillColor(
                    red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255,
                    alpha: 1)
                ctx.fill(CGRect(x: x, y: height - top - h, width: w, height: h))
            }
            fill(0, 0, width, height, 0, 0, 0)
            let barsEnd = height * 30 / 100
            let rampEnd = height * 42 / 100
            let textEnd = height * 80 / 100
            for (i, c) in bars.enumerated() {
                let x0 = width * i / 8
                let x1 = width * (i + 1) / 8
                fill(x0, 0, x1 - x0, barsEnd, Int(c.0), Int(c.1), Int(c.2))
            }
            for i in 0..<8 {
                let x0 = width * i / 8
                let x1 = width * (i + 1) / 8
                let v = i * 255 / 7
                fill(x0, barsEnd, x1 - x0, rampEnd - barsEnd, v, v, v)
            }
            // Detail: 1-, 2- and 4-pixel line groups, then an 8-pixel checkerboard.
            let stripH = height - textEnd
            let groupW = width / 5
            for (g, pitch) in [1, 2, 4].enumerated() {
                let x0 = g * groupW
                var x = 0
                while x < groupW {
                    if (x / pitch) % 2 == 0 {
                        fill(x0 + x, textEnd, min(pitch, groupW - x), stripH, 255, 255, 255)
                    }
                    x += pitch
                }
            }
            let cx0 = 3 * groupW
            var row = 0
            while row * 8 < stripH {
                var col = 0
                while cx0 + col * 8 < width {
                    if (row + col) % 2 == 0 {
                        let w = min(8, width - cx0 - col * 8)
                        let h = min(8, stripH - row * 8)
                        fill(cx0 + col * 8, textEnd + row * 8, w, h, 255, 255, 255)
                    }
                    col += 1
                }
                row += 1
            }
            // Text band.
            ctx.setShouldAntialias(true)
            ctx.setAllowsAntialiasing(true)
            let lines = [callsign.trimmingCharacters(in: .whitespacesAndNewlines), modeName].filter {
                !$0.isEmpty
            }
            let bandTop = rampEnd
            let bandH = textEnd - rampEnd
            let slot = bandH / max(lines.count, 1)
            for (i, text) in lines.enumerated() {
                let line = fitted(
                    text, maxWidth: CGFloat(width) * 0.9, maxHeight: CGFloat(slot) * 0.8)
                let bounds = CTLineGetBoundsWithOptions(line, [])
                let centreY = CGFloat(height) - CGFloat(bandTop + slot * i) - CGFloat(slot) / 2
                ctx.textPosition = CGPoint(
                    x: (CGFloat(width) - bounds.width) / 2 - bounds.minX,
                    y: centreY - bounds.midY)
                ctx.setTextDrawingMode(.fill)
                ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                CTLineDraw(line, ctx)
            }
        }
        return SstvSourceImage(name: name, width: width, height: height, rgba: data)
    }

    /// The text as a line sized to fit, scaled down until it is within the
    /// width and height. Heavy system font.
    private static func fitted(_ text: String, maxWidth: CGFloat, maxHeight: CGFloat) -> CTLine {
        var size = max(maxHeight, 6)
        while true {
            let font = CTFontCreateWithName(".AppleSystemUIFontHeavy" as CFString, size, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                // Without this CoreText paints black, whatever the fill is.
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ]
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(string: text, attributes: attrs))
            let bounds = CTLineGetBoundsWithOptions(line, [])
            if (bounds.width <= maxWidth && bounds.height <= maxHeight) || size <= 6 {
                return line
            }
            size = max(6, size * 0.92)
        }
    }
}
