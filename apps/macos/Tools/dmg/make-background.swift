// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

// Draws the picture behind the icons in the installer window: a nearly white
// surface with a soft arrow from astar (left) to Applications (right).
//
//   swift Tools/dmg/make-background.swift
//
// writes background.png and background@2x.png (the same picture at twice the
// pixels, for Retina screens) beside this file. Commit both.
//
// It stays light on purpose. Once a window has a background picture, Finder
// draws the icon names in black, in dark mode too, so a dark picture would
// hide them.
//
// The size and the icon centres are dmg-settings.py's; change them together.
import AppKit

let width = 660, height = 400
let iconCentreY: CGFloat = 170  // from the top, as in dmg-settings.py
let arrowFrom: CGFloat = 295, arrowTo: CGFloat = 365  // centred between the icons

func gray(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> NSColor {
    NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
}

func draw() {
    NSGradient(starting: gray(1, 1, 1), ending: gray(0.945, 0.95, 0.96))!
        .draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: -90)

    let y = CGFloat(height) - iconCentreY  // AppKit counts up from the bottom
    let head: CGFloat = 15
    let arrow = NSBezierPath()
    arrow.lineWidth = 6
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.move(to: NSPoint(x: arrowFrom, y: y))
    arrow.line(to: NSPoint(x: arrowTo, y: y))
    arrow.move(to: NSPoint(x: arrowTo - head, y: y + head))
    arrow.line(to: NSPoint(x: arrowTo, y: y))
    arrow.line(to: NSPoint(x: arrowTo - head, y: y - head))
    gray(0.66, 0.69, 0.74).setStroke()
    arrow.stroke()
}

let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
for (scale, name) in [(1, "background.png"), (2, "background@2x.png")] {
    let plain = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width * scale, pixelsHigh: height * scale,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let rep = plain.retagging(with: .sRGB)!
    // The size in points is the same for both, which is what makes the larger
    // one a Retina picture and scales the drawing to fit it.
    rep.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    let file = folder.appendingPathComponent(name)
    try rep.representation(using: .png, properties: [:])!.write(to: file)
    print("wrote \(file.path) (\(width * scale)x\(height * scale))")
}
