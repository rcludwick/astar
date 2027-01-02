// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// Whether the mic analyzer's graph is drawn in 3D. The call spectrum
/// remembers its own choice (`ui.spectrum3D`).
enum MicSpectrum3DPref {
    static let key = "ui.micSpectrum3D"
}

/// The mic analyzer's spectrum in 3D: the call spectrum's ridges on the
/// microphone's own scale, with the marks of the 2D graph. The threshold and
/// background levels run across the front row, and each notch is a faint red
/// plane that stands on the floor from the front to the back.
struct MicSpectrumRidges: View {
    let history: SpectrumHistory
    /// The top of the band the bins cover. Unknown, no frequency is marked.
    let topHz: Double?
    let colors: RidgeColors
    var look = RidgeLook.outlines
    var peaks: [Double] = []
    let thresholdDbfs: Double
    /// `nil` before the microphone delivers sound, and then not drawn.
    var backgroundDbfs: Float?

    var body: some View {
        SpectrumRidges(
            history: history, topHz: topHz, scale: .microphone, colors: colors, look: look,
            showsDirections: false, hasRowAbove: !peaks.isEmpty
        ) { projection in
            MicRidgeMarks(
                projection: projection, topHz: topHz, peaks: peaks,
                thresholdDbfs: thresholdDbfs, backgroundDbfs: backgroundDbfs)
        }
        .darkWhen3D(true)
    }
}

/// The marks of the microphone's 3D graph, as the camera sees them. They are
/// over the ridges, like in the 2D graph: room noise alone stands high enough
/// on this scale to hide a mark that lay behind it.
struct MicRidgeMarks: View {
    let projection: RidgeProjection
    let topHz: Double?
    let peaks: [Double]
    let thresholdDbfs: Double
    let backgroundDbfs: Float?
    @ScaledMetric(relativeTo: .caption2)
    private var letterWidth = RidgeFrequencyMarks.usualLetterWidth

    var body: some View {
        GeometryReader { geo in
            let layout = MicRidgeLayout(size: geo.size, projection: projection)
            // Under the two lines and their names, which must stay readable.
            notches(layout)
            let opacity = projection.camera.levelMarkOpacity
            if opacity > 0 {
                levels(layout).opacity(opacity)
            }
        }
        .accessibilityHidden(true)
    }

    /// The two lines, each with its name at one end. A name goes outward from
    /// there as far as the graph is wide enough, so that on a turned graph it
    /// is not over the line and the numbers in front of it.
    @ViewBuilder
    private func levels(_ layout: MicRidgeLayout) -> some View {
        let background = backgroundDbfs.map(layout.level)
        let threshold = layout.level(Float(thresholdDbfs))
        if let background {
            line(
                AstarColor.secondary, dash: [2, 3], from: background.left, to: background.right)
        }
        line(AstarColor.warn, dash: [4, 3], from: threshold.left, to: threshold.right)
        let tags = layout.levelTags(threshold: Float(thresholdDbfs), background: backgroundDbfs)
        if let place = tags.background, let db = backgroundDbfs {
            tag(
                "background \(SpectrumAxis.dbfsLabel(Double(db)))", AstarColor.secondary,
                .bottomTrailing, at: place, within: layout.size.width)
        }
        tag(
            "threshold \(SpectrumAxis.dbfsLabel(thresholdDbfs))", AstarColor.warn, .bottomLeading,
            at: tags.threshold, within: layout.size.width)
    }

    @ViewBuilder
    private func notches(_ layout: MicRidgeLayout) -> some View {
        let markers = layout.markers(peaks, topHz: topHz, letterWidth: letterWidth)
        // Tones close together can be in the same place. One plane is enough
        // there.
        let places = Set(markers.map(\.fraction)).sorted()
        let fill = Self.notchFill(count: places.count)
        let edge = Self.notchEdge(count: places.count)
        ForEach(places, id: \.self) { place in
            let plane = Path {
                $0.addLines(layout.notchPlane(at: place))
                $0.closeSubpath()
            }
            plane.fill(AstarColor.bad.opacity(fill))
            // Where a plane is seen edge on, this is all there is of it. Round
            // joins, because its corners are sharp there and pointed ones
            // would stick out.
            plane.stroke(
                AstarColor.bad.opacity(edge),
                style: StrokeStyle(lineWidth: 1, lineJoin: .round))
        }
        ForEach(markers.indices, id: \.self) { i in
            let marker = markers[i]
            if let anchor = marker.label {
                // In front of the floor, where no ridge reaches.
                Self.notchLabel(marker.hz)
                    .pinned(anchor, at: CGPoint(x: marker.x, y: layout.numberY(of: marker)))
            }
        }
    }

    static func notchLabel(_ hz: Double) -> some View {
        Text("\(Int(hz))").font(.astarFixed(9)).foregroundColor(AstarColor.bad)
    }

    /// The most room `notchLabel` takes. The size of its letters is fixed, so
    /// larger text does not change it.
    static func notchLabelWidth(_ hz: Double) -> CGFloat { hz < 1000 ? 18 : 26 }

    /// The most room the name of a level takes.
    static let levelTagWidth: CGFloat = 108

    /// How far below the top of a `notchLabel` its digits end.
    static let notchDigitsBottom: CGFloat = 10

    /// How far a `notchLabel` may reach up over the slanted edge of the floor
    /// and still be read: a corner of it, no more.
    static let notchFloorOverlap: CGFloat = 6

    /// The part of a frequency label's height that is empty above its letters.
    static let frequencyLabelHeadroom: CGFloat = 0.2

    /// How strong the face of each of `count` planes is.
    static func notchFill(count: Int) -> Double { shared(0.22, by: count) }

    /// How strong the edge of each is.
    static func notchEdge(count: Int) -> Double { shared(0.6, by: count) }

    /// Beyond three, planes are fainter, so that all of them one over the
    /// other are no stronger than three.
    private static func shared(_ strength: Double, by count: Int) -> Double {
        count <= 3 ? strength : 1 - pow(1 - strength, 3 / Double(count))
    }

    private func line(
        _ color: Color, dash: [CGFloat], from start: CGPoint, to end: CGPoint
    ) -> some View {
        Path {
            $0.move(to: start)
            $0.addLine(to: end)
        }
        .stroke(color, style: StrokeStyle(lineWidth: 1, dash: dash))
    }

    /// A line's name. The ridges behind it are bright and close together, so
    /// it has some of the floor's colour under it.
    private func tag(
        _ text: String, _ color: Color, _ anchor: UnitPoint, at point: CGPoint,
        within width: CGFloat
    ) -> some View {
        Text(text).font(.astarFixed(9)).foregroundColor(color)
            .padding(.horizontal, 2)
            .background(
                RidgePalette.plane.opacity(0.8),
                in: RoundedRectangle(cornerRadius: 2, style: .continuous)
            )
            .pinned(anchor, at: point, within: width)
    }
}

/// Where the microphone's marks go in a 3D drawing of `size`.
struct MicRidgeLayout {
    let size: CGSize
    let projection: RidgeProjection

    private func point(along: Double, age: Double, level: Double) -> CGPoint {
        projection.point(along: along, age: age, level: level, in: size)
    }

    /// The front edge of the floor, `fraction` of the way along it.
    func frontFloor(at fraction: Double) -> CGPoint { point(along: fraction, age: 0, level: 0) }

    /// The ends of the line along the front row where a sound of `db` stands.
    /// Below the scale that is the floor, and above it the ridges' top.
    func level(_ db: Float) -> (left: CGPoint, right: CGPoint) {
        let level = RidgeScale.microphone.fraction(db)
        return (point(along: 0, age: 0, level: level), point(along: 1, age: 0, level: level))
    }

    /// Where the names of the two levels stand: the background's bottom right
    /// corner at the left end of its line, and the threshold's bottom left
    /// corner at the right end of its own. Where the graph's side leaves no
    /// room for a name there, it is moved in over the lines, which may be at a
    /// slant, so it is kept clear of both all along itself.
    func levelTags(
        threshold: Float, background: Float?
    ) -> (background: CGPoint?, threshold: CGPoint) {
        let threshold = level(threshold)
        let background = background.map(level)
        let width = MicRidgeMarks.levelTagWidth
        return (
            background.map { line in
                let under = 0...max(width, line.left.x)
                return CGPoint(
                    x: line.left.x,
                    y: tagY(
                        above: heights(of: line, over: under),
                        clearOf: heights(of: threshold, over: under)))
            },
            {
                let under = min(size.width - width, threshold.right.x)...size.width
                return CGPoint(
                    x: threshold.right.x,
                    y: tagY(
                        above: heights(of: threshold, over: under),
                        clearOf: background.map { heights(of: $0, over: under) }))
            }()
        )
    }

    /// From where to where a level's line goes up and down in the part of the
    /// graph that is `span` across.
    private func heights(
        of line: (left: CGPoint, right: CGPoint), over span: ClosedRange<CGFloat>
    ) -> ClosedRange<CGFloat> {
        // A graph that has no size yet has a line without a length.
        let length = max(1, line.right.x - line.left.x)
        let ends = [span.lowerBound, span.upperBound].map { x in
            line.left.y
                + (line.right.y - line.left.y) * min(1, max(0, (x - line.left.x) / length))
        }
        return min(ends[0], ends[1])...max(ends[0], ends[1])
    }

    /// The bottom of the words that name the line at `line`. They stand on
    /// it, unless the other line would run through them: then on that one.
    /// Both are the heights the lines have along the words, the higher first.
    func tagY(
        above line: ClosedRange<CGFloat>, clearOf other: ClosedRange<CGFloat>?
    ) -> CGFloat {
        let top = line.lowerBound
        guard let other, other.lowerBound < top, top - other.upperBound < 14 else {
            return top - 2
        }
        return other.lowerBound - 2
    }

    /// The notches of a graph up to `topHz`, from left to right. The ones with
    /// a `label` get their number drawn: it can be read where it would be, and
    /// it is clear of the numbers that come before it in the order
    /// `NotchMarker.markers` gives them.
    ///
    /// `letterWidth` is that of the frequencies' labels.
    func markers(_ peaks: [Double], topHz: Double?, letterWidth: CGFloat) -> [NotchMarker] {
        guard let topHz else { return [] }
        let labels = RidgeFrequencyMarks.marks(
            projection, topHz: topHz, size: size, letterWidth: letterWidth, hasRowAbove: true
        ).map(\.frame)
        return NotchMarker.markers(
            peaks, width: size.width, labelWidth: MicRidgeMarks.notchLabelWidth,
            x: { frontFloor(at: $0).x },
            isReadable: { isReadable($0, beside: labels) },
            place: { fraction(hz: $0, topHz: topHz) })
    }

    /// The top of a notch's number: just below its place on the front edge.
    /// Where the edge is at a slant the number goes lower, clear of the edge
    /// all along it. The frequencies' row is lower by as much.
    func numberY(of marker: NotchMarker) -> CGFloat {
        frontFloor(at: marker.fraction).y + 2 + slant(under: marker)
    }

    /// How much lower the front edge gets along a notch's number than it is at
    /// the notch.
    private func slant(under marker: NotchMarker) -> CGFloat {
        let ends = numberEnds(of: marker)
        let lowest = projection.lowestFront(from: ends.lowerBound, to: ends.upperBound, in: size)
        return max(0, lowest - frontFloor(at: marker.fraction).y)
    }

    private func numberEnds(of marker: NotchMarker) -> ClosedRange<CGFloat> {
        let width = MicRidgeMarks.notchLabelWidth(marker.hz)
        let start = marker.x - width * (marker.label ?? .top).x
        return start...(start + width)
    }

    /// Whether a notch's number can be read: it is clear of the frequencies'
    /// labels, which are at `labels`, and no more than a corner of it is over
    /// the floor. At the standard angle it always can: they are in rows.
    private func isReadable(_ marker: NotchMarker, beside labels: [CGRect]) -> Bool {
        guard !projection.camera.isStandard else { return true }
        let (ends, top) = (numberEnds(of: marker), numberY(of: marker))
        let edge = frontFloor(at: marker.fraction).y + slant(under: marker)
        guard edge - top <= MicRidgeMarks.notchFloorOverlap else { return false }
        return !labels.contains {
            $0.minX < ends.upperBound && $0.maxX > ends.lowerBound
                && $0.minY + $0.height * MicRidgeMarks.frequencyLabelHeadroom
                    < top + MicRidgeMarks.notchDigitsBottom
                && $0.maxY > top
        }
    }

    /// How far along a ridge a tone of `hz` stands, 0 to 1. `nil` without a
    /// band.
    func fraction(hz: Double, topHz: Double?) -> Double? {
        let count = RidgeGeometry.engineBins
        guard let topHz,
            let place = SpectrumAxis.binFraction(hz, binCount: count, topHz: topHz)
        else { return nil }
        let bin = Int((place * Double(count - 1)).rounded())
        return RidgeGeometry.position(ofBin: bin, count: count)
    }

    /// The corners of an upright plane through the same place of every ridge,
    /// as high as the scale: front floor, front top, back top, back floor.
    func notchPlane(at fraction: Double) -> [CGPoint] {
        [(0.0, 0.0), (0, 1), (1, 1), (1, 0)].map { age, level in
            point(along: fraction, age: age, level: level)
        }
    }
}
