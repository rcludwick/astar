// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

// The graphs draw with plain `Shape`s rather than a drawing context, which
// Skip lacks. Each shape below is the path arithmetic the graph used to
// stroke or fill by hand, moved line for line into `path(in:)`; the graph
// layers them in a `ZStack` in the order it used to draw them.
//
// This is Mac and iPhone drawing only. On Android the meters, the level graph
// and the spectrum are drawn natively in Compose, so nothing here has to run
// under Skip: `drawingGroup` and the label-placing `GeometryEffect` below are
// there to keep the Mac pictures pixel-identical, not for Android.

/// One dBFS series (−60…0) as a line, or as the area under that line,
/// right-aligned so the newest sample sits at the right edge and older ones
/// scroll off to the left. `capacity` is how many samples span the full
/// width.
struct LevelSeriesShape: Shape {
    let series: [Float]
    let capacity: Int
    let filled: Bool

    func path(in rect: CGRect) -> Path {
        let size = rect.size
        let count = series.count
        guard count > 1, capacity > 1 else { return Path() }

        let stepX = size.width / CGFloat(capacity - 1)
        // Right-align so newest samples sit at the right edge and scroll left.
        let xOffset = size.width - CGFloat(count - 1) * stepX

        func point(_ i: Int) -> CGPoint {
            let frac = CGFloat(max(0, min(1, (series[i] + 60) / 60)))
            let x = xOffset + CGFloat(i) * stepX
            let y = size.height - frac * size.height
            return CGPoint(x: x, y: y)
        }

        var line = Path()
        line.move(to: point(0))
        for i in 1..<count { line.addLine(to: point(i)) }
        guard filled else { return line }

        // The area under the line, closed along the floor.
        var area = line
        area.addLine(to: CGPoint(x: point(count - 1).x, y: size.height))
        area.addLine(to: CGPoint(x: point(0).x, y: size.height))
        area.closeSubpath()
        return area
    }
}

/// A full-width horizontal line at `fraction` of the height (0 is the top),
/// moved up by `inset` points.
struct HLineShape: Shape {
    let fraction: CGFloat
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let y = rect.height * fraction - inset
        var line = Path()
        line.move(to: CGPoint(x: 0, y: y))
        line.addLine(to: CGPoint(x: rect.width, y: y))
        return line
    }
}

/// A vertical line at `fraction` of the width, from `top` points down to the
/// floor.
struct VLineShape: Shape {
    let fraction: CGFloat
    var top: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let x = rect.width * fraction
        var line = Path()
        line.move(to: CGPoint(x: x, y: top))
        line.addLine(to: CGPoint(x: x, y: rect.height))
        return line
    }
}

/// Shared log-frequency / dBFS axis math for the voice-band spectrum canvases.
/// The band starts at the engine's SPECTRUM_LO_HZ. Its top depends on the
/// sample rate the bins came from, so every caller passes the one the engine
/// gave with them.
enum SpectrumAxis {
    static let fLo = 100.0

    /// The frequencies marked along the floor of a band that ends at `topHz`.
    /// The last is the real top. A round number too close to it to leave its
    /// label room is left out.
    static func ticks(topHz: Double) -> [(label: String, hz: Double)] {
        let round: [(label: String, hz: Double)] = [
            ("100", 100), ("500", 500), ("1k", 1000), ("2k", 2000), ("4k", 4000),
        ]
        let tenths = Int((topHz / 100).rounded())
        let top = tenths % 10 == 0 ? "\(tenths / 10)k" : "\(tenths / 10).\(tenths % 10)k"
        return round.filter { $0.hz <= topHz * 0.6 } + [(label: top, hz: topHz)]
    }

    /// The marks whose labels fit side by side in `width` points, `textScale`
    /// times their usual size. The top always stays; going down from it, one
    /// that would touch the last kept is left out.
    static func ticks(
        topHz: Double, width: Double, binCount: Int, textScale: Double
    ) -> [(label: String, hz: Double)] {
        let all = ticks(topHz: topHz)
        var kept: [(label: String, hz: Double)] = []
        var edge = Double.infinity
        for (i, tick) in all.enumerated().reversed() {
            guard let at = binFraction(tick.hz, binCount: binCount, topHz: topHz) else { continue }
            // Measured: 6 points a letter, and 3 for the point in "7.9k".
            let letters = tick.label.reduce(0.0) { $0 + ($1 == "." ? 3 : 6) }
            let label = letters * textScale
            // Where `SpectrumFrequencyTicks` pins it.
            let anchor = i == 0 ? 0 : (i == all.count - 1 ? 1 : 0.5)
            let start = at * width - label * anchor
            if start + label + 4 <= edge {
                kept.append(tick)
                edge = start
            }
        }
        return kept.reversed()
    }

    /// A dBFS level as the UI spells it: a typographic minus (U+2212), which
    /// aligns with digits in a monospaced-digit font where a hyphen does not.
    /// The slider's value and the canvas's line tags share it so the number
    /// under the graph and the number on the graph read identically.
    static func dbfsLabel(_ db: Double) -> String {
        let n = Int(db.rounded())
        return n < 0 ? "−\(-n) dBFS" : "\(n) dBFS"
    }

    /// y for a dBFS value over a fixed −120…0 range (0 dB at the top).
    static func y(_ db: Float, height: CGFloat) -> CGFloat {
        let clamped = min(0, max(-120, db))
        return height * CGFloat(1 - (clamped + 120) / 120)
    }

    /// Fractional x position (0…1) of frequency `f`, **snapped to the engine's log
    /// bin** so a marker/label sits exactly on the equal-width bar for that bin.
    /// Mirrors the engine's `idx = floor(pos · binCount)` mapping; otherwise a
    /// tone drawn in bin `idx` (at `idx/(binCount-1)`) and a marker at the
    /// continuous `pos` disagree by up to a bin width.
    static func binFraction(_ f: Double, binCount: Int, topHz: Double) -> Double? {
        guard f > 0, binCount > 1, topHz > fLo else { return nil }
        let pos = (log(f) - log(fLo)) / (log(topHz) - log(fLo))
        let clamped = min(1, max(0, pos))
        let idx = min(Int(clamped * Double(binCount)), binCount - 1)
        return Double(idx) / Double(binCount - 1)
    }
}

/// One spectrum trace of dBFS bins (−120…0) across the full width, as a line
/// or as the area under it. The bins are equal-width steps on the log
/// frequency axis, so bin `i` sits at `i / (count − 1)` of the width.
struct SpectrumSeriesShape: Shape {
    let bins: [Float]
    let filled: Bool

    func path(in rect: CGRect) -> Path {
        let size = rect.size
        guard bins.count > 1 else { return Path() }
        func y(_ db: Float) -> CGFloat { SpectrumAxis.y(db, height: size.height) }
        let dx = size.width / CGFloat(bins.count - 1)

        var line = Path()
        line.move(to: CGPoint(x: 0, y: y(bins[0])))
        for (i, db) in bins.enumerated() where i > 0 {
            line.addLine(to: CGPoint(x: CGFloat(i) * dx, y: y(db)))
        }
        guard filled else { return line }
        // Faint fill under the trace so two overlaid series stay readable.
        var area = line
        area.addLine(to: CGPoint(x: size.width, y: size.height))
        area.addLine(to: CGPoint(x: 0, y: size.height))
        area.closeSubpath()
        return area
    }
}

/// The mic analyser's spectrum as one closed area: up from the bottom-left
/// corner, through every bin, and down to the bottom-right corner.
struct SpectrumAreaShape: Shape {
    let bins: [Float]

    func path(in rect: CGRect) -> Path {
        let size = rect.size
        guard bins.count > 1 else { return Path() }
        func y(_ db: Float) -> CGFloat { SpectrumAxis.y(db, height: size.height) }
        let dx = size.width / CGFloat(bins.count - 1)
        var path = Path()
        path.move(to: CGPoint(x: 0, y: size.height))
        for (i, db) in bins.enumerated() {
            path.addLine(to: CGPoint(x: CGFloat(i) * dx, y: y(db)))
        }
        path.addLine(to: CGPoint(x: size.width, y: size.height))
        path.closeSubpath()
        return path
    }
}

/// The 0, −60 and −120 dBFS gridlines every spectrum carries, drawn faint.
struct SpectrumGridlines: View {
    var body: some View {
        ZStack {
            ForEach([Float(0), -60, -120], id: \.self) { db in
                HLineShape(fraction: SpectrumAxis.y(db, height: 1))
                    .stroke(AstarColor.gridline, lineWidth: 0.5)
            }
        }
    }
}

/// The frequency-axis labels along a spectrum's floor, at their log
/// positions: the first hugs the left edge, the last the right edge, and the
/// rest are centred on their frequency.
struct SpectrumFrequencyTicks: View {
    let binCount: Int
    /// The top of the band the bins cover.
    let topHz: Double

    @Environment(\.dynamicTypeSize) private var textSize
    /// How much larger than usual the labels are.
    @ScaledMetric(relativeTo: .caption2) private var textScale = 1.0

    var body: some View {
        GeometryReader { geo in
            let ticks =
                textSize.isAboveUsual
                ? SpectrumAxis.ticks(
                    topHz: topHz, width: geo.size.width, binCount: binCount, textScale: textScale)
                : SpectrumAxis.ticks(topHz: topHz)
            ForEach(ticks.indices, id: \.self) { i in
                let tick = ticks[i]
                if let frac = SpectrumAxis.binFraction(
                    tick.hz, binCount: binCount, topHz: topHz)
                {
                    let anchor: UnitPoint =
                        tick.hz <= SpectrumAxis.fLo
                        ? .bottomLeading
                        : (i == ticks.count - 1 ? .bottomTrailing : .bottom)
                    Text(tick.label).font(.astar(.caption2)).foregroundColor(AstarColor.secondary)
                        .pinned(
                            anchor,
                            at: CGPoint(x: CGFloat(frac) * geo.size.width, y: geo.size.height))
                }
            }
        }
        // Decorative, like the graph legends (astar-a9c3 F5): the old
        // drawing-context view drew these as pixels VoiceOver never saw.
        .accessibilityHidden(true)
    }
}

extension View {
    /// Fills the space it is offered and draws this view at its natural size
    /// so that its `anchor` point lands exactly on `point`: a label anchored
    /// by its bottom-leading corner, its top centre, and so on. This is what
    /// drawing text at a point with an anchor does, down to the fraction of a
    /// pixel: the shift is a geometry effect, which layout does not round.
    ///
    /// With `width`, a view that would reach past 0 or `width` there is moved
    /// in until it touches that edge.
    func pinned(
        _ anchor: UnitPoint, at point: CGPoint, within width: CGFloat? = nil
    ) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            fixedSize().modifier(PinnedEffect(anchor: anchor, point: point, width: width))
        }
    }
}

/// Moves a view so its `anchor` point sits on `point`. See `pinned`.
private struct PinnedEffect: GeometryEffect {
    let anchor: UnitPoint
    let point: CGPoint
    let width: CGFloat?

    var animatableData: EmptyAnimatableData {
        get { EmptyAnimatableData() }
        set {}
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        var x = point.x - size.width * anchor.x
        if let width { x = max(0, min(x, width - size.width)) }
        return ProjectionTransform(
            CGAffineTransform(
                translationX: x,
                y: point.y - size.height * anchor.y))
    }
}
