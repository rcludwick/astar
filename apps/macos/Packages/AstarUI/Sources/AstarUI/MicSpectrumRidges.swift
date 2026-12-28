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
    var peaks: [Double] = []
    let thresholdDbfs: Double
    /// `nil` before the microphone delivers sound, and then not drawn.
    var backgroundDbfs: Float?

    var body: some View {
        SpectrumRidges(
            history: history, topHz: topHz, scale: .microphone, colors: colors,
            showsDirections: false
        )
        .overlay { marks }
        .darkWhen3D(true)
    }

    /// Over the ridges, like in the 2D graph. Room noise alone stands high
    /// enough on this scale to hide a mark that lay behind it.
    private var marks: some View {
        GeometryReader { geo in
            let layout = MicRidgeLayout(size: geo.size)
            let background = backgroundDbfs.map(layout.y)
            let threshold = layout.y(Float(thresholdDbfs))
            let right = geo.size.width
            // Under the two lines and their names, which must stay readable.
            notches(layout)
            if let background {
                line(
                    .secondary, dash: [2, 3], from: CGPoint(x: 0, y: background),
                    to: CGPoint(x: right, y: background))
            }
            line(
                .orange, dash: [4, 3], from: CGPoint(x: 0, y: threshold),
                to: CGPoint(x: right, y: threshold))
            if let background, let db = backgroundDbfs {
                tag(
                    "background \(SpectrumAxis.dbfsLabel(Double(db)))", .secondary,
                    .bottomLeading,
                    at: CGPoint(x: 0, y: layout.tagY(above: background, clearOf: threshold)))
            }
            tag(
                "threshold \(SpectrumAxis.dbfsLabel(thresholdDbfs))", .orange, .bottomTrailing,
                at: CGPoint(
                    x: right, y: layout.tagY(above: threshold, clearOf: background)))
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func notches(_ layout: MicRidgeLayout) -> some View {
        let markers = NotchMarker.markers(
            peaks, width: layout.size.width, labelWidth: Self.notchLabelWidth
        ) {
            layout.fraction(hz: $0, topHz: topHz)
        }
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
            plane.fill(.red.opacity(fill))
            // Near the middle a plane is seen edge on, and this is all there
            // is of it. Round joins, because its corners are sharp there and
            // pointed ones would stick out.
            plane.stroke(
                .red.opacity(edge), style: StrokeStyle(lineWidth: 1, lineJoin: .round))
        }
        ForEach(markers.indices, id: \.self) { i in
            let marker = markers[i]
            if let anchor = marker.label {
                // In front of the floor, where no ridge reaches.
                Self.notchLabel(marker.hz)
                    .pinned(anchor, at: CGPoint(x: marker.x, y: layout.floorY + 2))
            }
        }
    }

    static func notchLabel(_ hz: Double) -> some View {
        Text("\(Int(hz))").font(.system(size: 9)).foregroundColor(.red)
    }

    /// The most room `notchLabel` takes. The size of its letters is fixed, so
    /// larger text does not change it.
    static func notchLabelWidth(_ hz: Double) -> CGFloat { hz < 1000 ? 18 : 26 }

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
        _ text: String, _ color: Color, _ anchor: UnitPoint, at point: CGPoint
    ) -> some View {
        Text(text).font(.system(size: 9)).foregroundColor(color)
            .padding(.horizontal, 2)
            .background(
                RidgePalette.plane.opacity(0.8),
                in: RoundedRectangle(cornerRadius: 2, style: .continuous)
            )
            .pinned(anchor, at: point)
    }
}

/// Where the microphone's marks go in a 3D graph of `size`.
struct MicRidgeLayout {
    let size: CGSize

    private var front: CGFloat { height * RidgeGeometry.frame(depth: 0).baseline }
    /// The height of the box the ridges stand in, under the strip above them.
    private var height: CGFloat { size.height - SpectrumRidges.topStrip }

    /// The front edge of the floor.
    var floorY: CGFloat { SpectrumRidges.topStrip + front }

    /// Where a sound of `db` stands in the front row. Below the scale that is
    /// the floor, and above it the ridges' top.
    func y(_ db: Float) -> CGFloat {
        floorY - height * RidgeGeometry.frame(depth: 0).height * RidgeScale.microphone.fraction(db)
    }

    /// The bottom of the words that name the line at `line`. They stand on
    /// it, unless the other line would run through them: then on that one.
    func tagY(above line: CGFloat, clearOf other: CGFloat?) -> CGFloat {
        guard let other, other < line, line - other < 14 else { return line - 2 }
        return other - 2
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
        func corner(depth: Double, isTop: Bool) -> CGPoint {
            let frame = RidgeGeometry.frame(depth: depth)
            return CGPoint(
                x: size.width * (frame.left + frame.width * fraction),
                y: SpectrumRidges.topStrip
                    + height * (frame.baseline - (isTop ? frame.height : 0)))
        }
        return [
            corner(depth: 0, isTop: false), corner(depth: 0, isTop: true),
            corner(depth: 1, isTop: true), corner(depth: 1, isTop: false),
        ]
    }
}
