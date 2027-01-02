// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// The levels a ridge's height covers, in dBFS. Quieter sound is not drawn,
/// and louder sound is cut off at the ridge's top.
struct RidgeScale: Equatable {
    let floor: Float
    let top: Float

    /// What a call is drawn with until the "3D noise floor" setting is moved.
    static let call = RidgeScale(floor: -50, top: -20)

    /// What the mic analyzer is drawn with, always: the range of its
    /// threshold slider. A microphone's noise is much quieter than a call.
    static let microphone = RidgeScale(floor: -100, top: -20)

    /// What a call is drawn with when that setting holds `floor`.
    static func forCall(floor: Double) -> RidgeScale {
        RidgeScale(floor: Float(Spectrum3DFloorPref.valid(floor)), top: call.top)
    }

    /// How far up the ridge `db` reaches: 0 at the floor, 1 at the top.
    func fraction(_ db: Float) -> Double {
        Double(min(1, max(0, (db - floor) / (top - floor))))
    }
}

/// Where each ridge of the 3D spectrum sits, in unit space: fractions of the
/// drawing's width and height, with y counted down from the top.
///
/// The newest ridge is at the front, as wide as the drawing. Older ones are
/// narrower, lower-peaked and higher up, which is what reads as distance.
enum RidgeGeometry {
    /// How far back sound of `age` seconds ago is: 0 at the front, which is
    /// now, and 1 at the back, `seconds` ago.
    static func depth(age: Double, seconds: Double) -> Double {
        seconds > 0 ? min(1, max(0, age / seconds)) : 0
    }

    /// The box a ridge draws in. `baseline` is where the scale's floor sits,
    /// and `height` is how far above it the scale's top is.
    static func frame(depth: Double) -> (
        left: Double, width: Double, baseline: Double, height: Double
    ) {
        let width = mix(1, 0.6, depth)
        return (
            left: (1 - width) / 2, width: width, baseline: mix(0.84, 0.42, depth),
            height: mix(0.5, 0.3, depth)
        )
    }

    /// Room above the ridges' box, in points. The loudest back ridge already
    /// stops short of the box's top; this makes that enough to clear the legend
    /// and the 2D / 3D switch.
    static let topStrip: CGFloat = 8

    /// How high the drawing is in a graph `height` points high, its strip at
    /// the top included, so that the floor's lowest point is `room` points
    /// above the graph's bottom. That point is as far down the drawing at every
    /// angle, so turning the graph moves nothing up or down.
    ///
    /// The drawing is mostly higher than the graph and goes past its bottom.
    /// Below the floor there is nothing in it but the marks, which have `room`.
    static func drawingHeight(in height: CGFloat, room: CGFloat) -> CGFloat {
        topStrip + max(0, height - topStrip - room) / RidgeProjection.bottom
    }

    /// How many points a ridge is drawn with, wherever it stands. With fewer
    /// at the back, its peaks would move and change shape on the way there.
    static let points = 96

    /// `bins` in at most `points` values, each the loudest of its group, so a
    /// narrow peak keeps its height.
    static func reduced(_ bins: [Float], to points: Int) -> [Float] {
        guard points > 0, bins.count > points else { return bins }
        return (0..<points).map { i in
            let group = bins[(i * bins.count / points)..<((i + 1) * bins.count / points)]
            return group.max() ?? SpectrumHistory.floorDBFS
        }
    }

    /// The engine's own bin count, for marking frequencies while it is silent.
    static let engineBins = 256

    /// How far along a ridge bin `bin` of `count` is drawn, 0 to 1: where
    /// `reduced` puts it, which can be half a point off its own place.
    static func position(ofBin bin: Int, count: Int) -> Double {
        guard count > points else { return Double(bin) / Double(max(1, count - 1)) }
        let group = ((bin + 1) * points + count - 1) / count - 1
        return Double(group) / Double(points - 1)
    }

    /// The most finished lines to draw as shapes. Each costs the processor
    /// some work every time the graph is drawn, and the GPU next to none.
    static let mostShapes = 32

    /// Which of a history's lines the shapes draw: those whose number divides
    /// by this. Going by the number keeps a line that is drawn at the front
    /// drawn all the way to the back.
    static func shapeStride(lines: Double) -> Int {
        max(1, Int((lines / Double(mostShapes)).rounded(.up)))
    }

    /// The lines to draw as shapes, back to front: finished ones, oldest
    /// first, then the live line.
    ///
    /// The live line stays at the front and always has the newest sound. The
    /// others start from the same place and slide back, so they look like
    /// copies it left behind.
    static func lines(of history: SpectrumHistory, reduceMotion: Bool) -> [RidgeLine] {
        let moment = RidgeMoment(history, reduceMotion: reduceMotion)
        let every = shapeStride(lines: history.fullCount)
        let style = RidgeStyle(lines: history.fullCount / Double(every))
        var lines = history.ridges[moment.shown].filter { $0.id % every == 0 }.map { ridge in
            let depth = depth(age: moment.now - ridge.time, seconds: history.seconds)
            return RidgeLine(
                id: ridge.id, bins: ridge.bins, isTransmit: ridge.isTransmit, depth: depth,
                width: style.width(depth: depth), strength: style.strength(depth: depth))
        }
        if let live = history.live {
            lines.append(
                RidgeLine(
                    id: RidgeLine.liveID, bins: live.bins, isTransmit: live.isTransmit,
                    depth: 0, width: RidgeStyle.liveWidth, strength: 1))
        }
        return lines
    }

    /// The value `depth` of the way from `front` to `back`.
    static func mix(_ front: Double, _ back: Double, _ depth: Double) -> Double {
        front + (back - front) * depth
    }
}

extension SpectrumHistory {
    /// How many finished lines it has once it is full.
    var fullCount: Double { seconds * framesPerSecond }
}

/// The moment a picture of a history shows, and the finished lines in it.
///
/// As a rule that is the present, and every line the history holds. With
/// Reduce Motion the picture's clock moves on only 30 times in the history's
/// length, every tenth of a second in 3 seconds. The lines stand still from
/// one of those moments to the next, and then all step back together, with the
/// new ones in front. Nothing comes or goes in between. So the clock is one
/// step behind, because a line can be read a little after it was heard, and a
/// line that would pass the back before the next step is left out already. The
/// live line is not held back: it shows the newest sound either way.
struct RidgeMoment {
    /// The time it shows, on the history's own clock.
    let now: Double
    /// Which of `history.ridges` are in it.
    let shown: Range<Int>
    /// How much of the floor at the back no line ever stands on, not even when
    /// the history is full, as a part of the floor's length.
    let emptyBack: Double

    init(_ history: SpectrumHistory, reduceMotion: Bool) {
        let ridges = history.ridges
        guard reduceMotion, history.seconds > 0 else {
            now = history.now
            shown = ridges.indices
            emptyBack = 0
            return
        }
        let step = history.seconds / 30
        // A clock that is a hair short of the next step is there: the sum of
        // many short times is not exact.
        let last = (history.now / step + 1e-6).rounded(.down) * step
        let now = last - step
        self.now = now
        emptyBack = (last + step - now) / history.seconds
        let first = ridges.firstIndex { last + step - $0.time <= history.seconds + 1e-6 }
        let end = ridges.lastIndex { $0.time <= now + 1e-6 }.map { $0 + 1 } ?? 0
        shown = min(first ?? end, end)..<end
    }
}

/// How thick the finished lines are and how much of their colour they keep,
/// from front to back. The live line has a look of its own.
///
/// It depends on how many lines share the floor.
struct RidgeStyle {
    /// How thick the live line is, in points.
    static let liveWidth = 1.5

    /// How thick a line is at the front and at the back, in points.
    let widths: SIMD2<Double>
    /// How much of its own colour a line keeps at the front and at the back.
    /// The rest is the panel's.
    let strengths: SIMD2<Double>

    /// `lines` is how many stand on the floor when the history is full.
    init(lines: Double) {
        // 0 for as many as the shapes draw, or fewer, and 1 from about the 188
        // that 3 seconds of a call have. Those stand less than half a point
        // apart: any thicker they run together, and the live line is lost
        // among them.
        let few = Double(RidgeGeometry.mostShapes)
        let crowd = min(1, max(0, (lines - few) / 150))
        widths = SIMD2(1.5, 0.75) + (SIMD2(0.75, 0.5) - SIMD2(1.5, 0.75)) * crowd
        strengths = SIMD2(1, 0.7) + (SIMD2(0.9, 0.6) - SIMD2(1, 0.7)) * crowd
    }

    func width(depth: Double) -> Double { RidgeGeometry.mix(widths.x, widths.y, depth) }
    func strength(depth: Double) -> Double {
        RidgeGeometry.mix(strengths.x, strengths.y, depth)
    }
}

/// One line of the drawing, where it stands and how it looks.
struct RidgeLine: Identifiable, Equatable {
    /// The live line's number. Ridges count up from 0.
    static let liveID = -1

    /// The ridge's number, or `liveID`.
    let id: Int
    /// The sound as the history holds it. It is drawn in at most
    /// `RidgeGeometry.points` values.
    let bins: [Float]
    let isTransmit: Bool
    /// 0 at the front, 1 at the back.
    let depth: Double
    /// In points.
    let width: Double
    /// How much of its own colour it keeps. The rest is the panel's.
    let strength: Double
}

/// The bins each line is drawn with, kept from one drawing to the next.
///
/// The lines are redrawn at every reading, but a finished one never changes:
/// it only moves. Handing SwiftUI the same array each time also lets it see
/// at once that the bins are the same, without comparing them.
final class RidgeBinsCache {
    private struct Entry {
        let source: [Float]
        let bins: [Float]
    }
    private var entries: [Int: Entry] = [:]

    var count: Int { entries.count }

    /// `line`'s bins in at most `RidgeGeometry.points` values. What they were
    /// made from is checked as well as the line's number: the live line keeps
    /// its number as it changes, and the others start again from 0 when the
    /// history is cleared.
    func bins(of line: RidgeLine) -> [Float] {
        if let entry = entries[line.id], entry.source == line.bins { return entry.bins }
        let bins = RidgeGeometry.reduced(line.bins, to: RidgeGeometry.points)
        entries[line.id] = Entry(source: line.bins, bins: bins)
        return bins
    }

    /// Forget lines that are not in `lines`, once there are more than are
    /// drawn. A few old ones may stay until then, which is harmless: `bins`
    /// checks what an entry was made from before using it.
    func keepOnly(_ lines: [RidgeLine]) {
        guard entries.count > lines.count else { return }
        let ids = Set(lines.map(\.id))
        entries = entries.filter { ids.contains($0.key) }
    }
}

/// One ridge as a line, or as the closed area under it down to its own floor.
/// Fewer than two bins, which is what silence sends, draw a flat line.
struct SpectrumRidgeShape: Shape {
    let bins: [Float]
    let depth: Double
    let scale: RidgeScale
    let closed: Bool

    func path(in rect: CGRect) -> Path {
        let frame = RidgeGeometry.frame(depth: depth)
        let left = rect.minX + rect.width * frame.left
        let width = rect.width * frame.width
        let floor = rect.minY + rect.height * frame.baseline
        let height = rect.height * frame.height
        let levels = bins.count > 1 ? bins : [scale.floor, scale.floor]
        let step = width / CGFloat(levels.count - 1)

        func point(_ i: Int) -> CGPoint {
            CGPoint(
                x: left + CGFloat(i) * step,
                y: floor - height * scale.fraction(levels[i]))
        }

        var path = Path()
        path.addLines(levels.indices.map(point))
        guard closed else { return path }
        path.addLine(to: CGPoint(x: left + width, y: floor))
        path.addLine(to: CGPoint(x: left, y: floor))
        path.closeSubpath()
        return path
    }
}

/// The colours of the 3D spectrum. It is dark in light mode too, so there is
/// one set of them.
///
/// The panel and the floor are opaque. The floor's colour has to be, because
/// every ridge is filled with it to hide what is behind. A line gets fainter
/// with distance by being mixed with the panel's colour rather than drawn
/// see-through, so that it keeps its own colour where it crosses another.
/// Only where it comes down to the floor does it fade to nothing.
struct RidgePalette {
    /// One colour of a gradient, and how far up a ridge's box it sits: 0 at
    /// the floor, 1 at the top.
    typealias Stop = (at: Double, rgb: SIMD3<Float>)

    static let panelRGB = SIMD3<Float>(30, 31, 34) / 255
    /// The floor the ridges stand on.
    static let planeRGB = SIMD3<Float>(14, 15, 18) / 255
    static let panel = color(panelRGB)
    static let plane = color(planeRGB)

    let receive: [Stop]
    let transmit: [Stop]

    init(_ colors: RidgeColors) {
        switch colors {
        case .signal:
            receive = Self.evenly([
                (0, 95, 85), (0, 200, 120), (90, 255, 70), (225, 255, 40), (255, 255, 215),
            ])
            transmit = Self.evenly([
                (110, 20, 95), (230, 25, 95), (255, 70, 40), (255, 165, 20), (255, 245, 170),
            ])
        case .rainbow:
            receive = Self.placed([
                (0, (45, 50, 170)), (0.2, (0, 130, 255)), (0.4, (0, 225, 200)),
                (0.58, (80, 240, 60)), (0.76, (255, 220, 30)), (0.9, (255, 100, 20)),
                (1, (255, 40, 60)),
            ])
            transmit = receive
        }
    }

    /// Louder is higher, and the colour changes with height: one gradient
    /// runs up the ridge's own box, from its floor to its top. `height` is
    /// the drawing's, in points.
    ///
    /// `strength` and `brightness` are as in `stops`.
    func gradient(
        for line: RidgeLine, height: Double, strength: Double, brightness: Float = 1
    ) -> LinearGradient {
        let frame = RidgeGeometry.frame(depth: line.depth)
        var stops = stops(
            isTransmit: line.isTransmit, strength: strength, brightness: brightness)
        stops[0].location = Self.fullStrengthAt
        stops.insert(
            Gradient.Stop(
                color: stops[0].color.opacity(0),
                location: Self.visibleFrom(depth: line.depth, width: line.width, height: height)),
            at: 0)
        return LinearGradient(
            stops: stops, startPoint: UnitPoint(x: 0.5, y: frame.baseline),
            endPoint: UnitPoint(x: 0.5, y: frame.baseline - frame.height))
    }

    /// How far up a ridge's box its line has its full strength. Below that it
    /// fades, so that sound hovering at the floor comes and goes softly. The
    /// fading part has the gradient's first colour.
    static let fullStrengthAt = 0.06

    /// How far up the box the line begins to show: just clear of a line lying
    /// on the floor, which reaches half its thickness above it, and half a
    /// point more with its smoothed edge. Any lower and silence would draw
    /// faint lines moving back.
    /// `width` is the line's and `height` the drawing's, in points.
    static func visibleFrom(depth: Double, width: Double, height: Double) -> Double {
        let thick = width / 2 + 0.5
        let box = RidgeGeometry.frame(depth: depth).height * height
        return box > 0 ? min(fullStrengthAt, thick / box) : fullStrengthAt
    }

    /// The colours of a line that keeps `strength` of them, quietest first.
    /// Older ridges fade toward the panel. `brightness` is what the result is
    /// multiplied by.
    func stops(
        isTransmit: Bool, strength: Double, brightness: Float = 1
    ) -> [Gradient.Stop] {
        let strength = Float(strength)
        return (isTransmit ? transmit : receive).map { stop in
            let faded = Self.panelRGB + (stop.rgb - Self.panelRGB) * strength
            return Gradient.Stop(
                color: Self.color(faded * brightness), location: CGFloat(stop.at))
        }
    }

    /// sRGB colours written 0 to 255, evenly spaced from floor to top.
    private static func evenly(_ colors: [(Float, Float, Float)]) -> [Stop] {
        placed(colors.enumerated().map { (Double($0) / Double(colors.count - 1), $1) })
    }

    /// The same, each with its own place.
    private static func placed(_ colors: [(Double, (Float, Float, Float))]) -> [Stop] {
        colors.map { at, rgb in (at: at, rgb: SIMD3(rgb.0, rgb.1, rgb.2) / 255) }
    }

    private static func color(_ rgb: SIMD3<Float>) -> Color {
        Color(red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z))
    }
}

/// The last few seconds of the call spectrum as a row of ridges, with the
/// sound right now as a live line at the front. They rise from a dark floor
/// that never moves. Each ridge is filled with the floor's colour before its
/// line is drawn, so it hides whatever it stands in front of. A `RidgeLook`
/// may paint the sound's own colour over that.
///
/// The graph is dark in light mode too, with everything drawn on it.
///
/// Where it is looked at from is decided here and nowhere else, and handed to
/// everything that is drawn. So when a GPU error leaves only the standard
/// angle, all of it goes back there together.
struct SpectrumRidges<Marks: View>: View {
    private let liveHistory: SpectrumHistory
    /// The top of the band the bins cover. Unknown, no frequency is marked.
    private let topHz: Double?
    private let scale: RidgeScale
    private let colors: RidgeColors
    private let look: RidgeLook
    /// Whether the sound is sent and received, so that a TX / RX legend means
    /// something.
    private let showsDirections: Bool
    /// Whether `marks` has a row between the floor and the frequencies.
    private let hasRowAbove: Bool
    /// What else is drawn over the ridges, as the camera sees it.
    private let marks: (RidgeProjection) -> Marks

    /// A history to draw instead of the live one. `nil` in the app. The
    /// offscreen picture check sets it, because the live one never holds
    /// still.
    @Environment(\.spectrumFixedHistory) private var fixedHistory
    /// Set by the picture checks and tests only.
    @Environment(\.ridgeRenderer) private var forcedRenderer
    /// Set by the tests only.
    @Environment(\.ridgeCamera) private var forcedCamera
    #if canImport(Metal)
        /// Set by the tests only.
        @Environment(\.ridgeGPU) private var ownGPU
        private var gpu: RidgeGPU { ownGPU ?? .shared }

        /// What the GPU draws with, or `nil` when the shapes draw.
        private var program: RidgeProgram? {
            guard let program = gpu.program,
                RidgeRenderer.choose(gpuReady: true, forced: forcedRenderer) == .gpu
            else { return nil }
            return program
        }
        /// Whether the graph can be drawn at another angle than the standard
        /// one, and so be dragged.
        private var turns: Bool { program != nil && gpu.canTurn }

        /// Whether it is still being found out if the GPU works, and the answer
        /// decides which angle the graph is seen from.
        private var isWaiting: Bool {
            forcedRenderer != .shapes && !gpu.isDecided && !chosenCamera.isStandard
        }
    #else
        private var turns: Bool { false }
        private var isWaiting: Bool { false }
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Where a person turned the graph to.
    private var angle = RidgeAngle()

    /// The angle to draw at if the graph turns.
    private var chosenCamera: RidgeCamera { forcedCamera ?? angle.camera }

    /// The angle everything is drawn at.
    private var camera: RidgeCamera { turns ? chosenCamera : .standard }

    /// The drag is over, or its graph is gone. If turning was given up during
    /// it, its angle was not chosen, and the one from before is kept for the
    /// next run of the app.
    private func endDrag() {
        if turns { angle.endDrag() } else { angle.dropDrag() }
    }

    init(
        history: SpectrumHistory, topHz: Double?, scale: RidgeScale, colors: RidgeColors,
        look: RidgeLook = .outlines, showsDirections: Bool = true, hasRowAbove: Bool = false,
        @ViewBuilder marks: @escaping (RidgeProjection) -> Marks
    ) {
        liveHistory = history
        self.topHz = topHz
        self.scale = scale
        self.colors = colors
        self.look = look
        self.showsDirections = showsDirections
        self.hasRowAbove = hasRowAbove
        self.marks = marks
    }

    var body: some View {
        let camera = camera
        ZStack {
            if isWaiting {
                // For a moment. The usual angle now and another one right after
                // would be a jump.
                RidgePanel().accessibilityHidden(true)
            } else {
                RidgeGraph(
                    projection: RidgeProjection(camera), topHz: topHz, colors: colors,
                    showsDirections: showsDirections, hasRowAbove: hasRowAbove,
                    ridges: ridges(fixedHistory?.history ?? liveHistory, camera), marks: marks)
            }
        }
        .overlay {
            if turns {
                RidgeTurningArea(dragged: angle.drag, ended: endDrag, reset: angle.reset)
                    .equatable()
            }
        }
        .overlay(alignment: .topLeading) {
            if !camera.isStandard {
                RidgeResetCorner(
                    colors: colors, showsDirections: showsDirections, reset: angle.reset
                )
                .equatable()
            }
        }
        // The graph can go in the middle of a drag, when the call ends.
        .onDisappear(perform: endDrag)
        // The GPU can fail in the middle of one.
        .onChange(of: turns) { _, turns in if !turns { angle.dropDrag() } }
        #if canImport(Metal)
            .task {
                if forcedRenderer != .shapes { await gpu.prepare() }
            }
        #endif
    }

    #if canImport(Metal)
        @ViewBuilder
        private func ridges(_ history: SpectrumHistory, _ camera: RidgeCamera) -> some View {
            let gpu = gpu
            if let program {
                RidgeSurface(
                    program: program,
                    drawing: RidgeDrawing(
                        history: history, reduceMotion: reduceMotion, scale: scale,
                        colors: colors, look: look, camera: camera),
                    hooks: gpu.hooks,
                    failed: { gpu.fail($0, cost: $1) }
                )
                .allowsHitTesting(false)
            } else {
                shapes(history)
            }
        }
    #else
        private func ridges(_ history: SpectrumHistory, _ camera: RidgeCamera) -> some View {
            shapes(history)
        }
    #endif

    /// The ridges as SwiftUI shapes.
    private func shapes(_ history: SpectrumHistory) -> some View {
        RidgeShapes(
            history: history, reduceMotion: reduceMotion, scale: scale, colors: colors, look: look
        )
        .drawingGroup()
    }
}

extension SpectrumRidges where Marks == EmptyView {
    /// With nothing over the ridges.
    init(
        history: SpectrumHistory, topHz: Double?, scale: RidgeScale, colors: RidgeColors,
        look: RidgeLook = .outlines, showsDirections: Bool = true
    ) {
        self.init(
            history: history, topHz: topHz, scale: scale, colors: colors, look: look,
            showsDirections: showsDirections
        ) { _ in EmptyView() }
    }
}

/// The panel, then the drawing (the floor, the ridges, the frequencies and
/// the marks), then the legend on top. The ridges are the only part that changes from one
/// reading to the next, so they get a layer to themselves and the rest stays
/// as it was drawn.
struct RidgeGraph<Ridges: View, Marks: View>: View {
    let projection: RidgeProjection
    /// The top of the band. Unknown, no frequency is marked.
    let topHz: Double?
    let colors: RidgeColors
    let showsDirections: Bool
    /// Whether `marks` has a row between the floor and the frequencies.
    var hasRowAbove = false
    let ridges: Ridges
    @ViewBuilder let marks: (RidgeProjection) -> Marks
    @ScaledMetric(relativeTo: .caption2)
    private var letterWidth = RidgeFrequencyMarks.usualLetterWidth

    var body: some View {
        let room = RidgeFrequencyMarks.room(letterWidth: letterWidth, hasRowAbove: hasRowAbove)
        ZStack {
            RidgePanel()
            GeometryReader { geo in
                drawing.frame(
                    width: geo.size.width,
                    height: RidgeGeometry.drawingHeight(in: geo.size.height, room: room))
            }
            // It goes past the graph's bottom, over what is there.
            .allowsHitTesting(false)
        }
        .overlay(alignment: .topLeading) {
            RidgeLegend(colors: colors, showsDirections: showsDirections)
        }
        .environment(\.colorScheme, .dark)
        // A picture of sound; the meters above carry the levels.
        .accessibilityHidden(true)
    }

    private var drawing: some View {
        ZStack {
            Group {
                RidgeFloor(projection: projection)
                ridges
            }
            .padding(.top, RidgeGeometry.topStrip)
            if let topHz {
                RidgeFrequencyMarks(
                    projection: projection, topHz: topHz, hasRowAbove: hasRowAbove
                )
                .drawingGroup()
            }
            marks(projection)
        }
    }
}

extension RidgeProjection {
    /// Where a place in the box is in a drawing of `size`, in points. The box
    /// is drawn under the strip at the drawing's top.
    func point(along: Double, age: Double, level: Double, in size: CGSize) -> CGPoint {
        let place = point(along: along, age: age, level: level)
        let strip = RidgeGeometry.topStrip
        return CGPoint(x: size.width * place.x, y: strip + (size.height - strip) * place.y)
    }

    /// How far down the floor's front edge gets between `start` and `end`, in
    /// points across a drawing of `size`. Past an end of the edge, it is as far
    /// down as that end.
    func lowestFront(from start: CGFloat, to end: CGFloat, in size: CGSize) -> CGFloat {
        let left = point(along: 0, age: 0, level: 0, in: size)
        let right = point(along: 1, age: 0, level: 0, in: size)
        guard right.x > left.x else { return max(left.y, right.y) }
        func height(at x: CGFloat) -> CGFloat {
            let part = min(1, max(0, (x - left.x) / (right.x - left.x)))
            return left.y + (right.y - left.y) * part
        }
        return max(height(at: start), height(at: end))
    }
}

/// What everything else is drawn on.
struct RidgePanel: View {
    var body: some View {
        RoundedRectangle(cornerRadius: AstarRadius.well, style: .continuous)
            .fill(RidgePalette.panel)
    }
}

/// The floor the ridges rise from. In silence it is all there is to see.
struct RidgeFloor: View {
    let projection: RidgeProjection

    var body: some View { RidgeFloorShape(projection: projection).fill(RidgePalette.plane) }
}

struct RidgeFloorShape: Shape {
    let projection: RidgeProjection

    /// The front row's left end, the back row's left and right ends, and the
    /// front row's right end, in fractions of the box.
    var corners: [CGPoint] {
        [(0.0, 0.0), (0, 1), (1, 1), (1, 0)].map {
            projection.point(along: $0.0, age: $0.1, level: 0)
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addLines(
            corners.map {
                CGPoint(x: rect.minX + rect.width * $0.x, y: rect.minY + rect.height * $0.y)
            })
        path.closeSubpath()
        return path
    }
}

/// The frequencies, each below its place on the floor's front edge.
struct RidgeFrequencyMarks: View {
    let projection: RidgeProjection
    /// The top of the band the bins cover.
    let topHz: Double
    /// About as wide as a letter of a label, at the text size in use.
    @ScaledMetric(relativeTo: .caption2) private var letterWidth = Self.usualLetterWidth
    /// The same at the usual text size.
    static let usualLetterWidth: CGFloat = 6.5
    /// Whether other marks have a row between the floor and the labels.
    var hasRowAbove = false

    /// The height of that row.
    static let rowHeight: CGFloat = 14
    /// The widest a mark in it is.
    static let rowMarkWidth: CGFloat = 26

    /// The room the marks need under the floor's lowest point, with a point
    /// above them and one below. A label is two letters high.
    static func room(letterWidth: CGFloat, hasRowAbove: Bool) -> CGFloat {
        (hasRowAbove ? rowHeight : 0) + 1 + letterWidth * 2 + 1
    }

    struct Mark: Equatable {
        let label: String
        /// The middle of the label's bottom edge. A label that would cross the
        /// graph's side there is moved in until it touches it.
        let point: CGPoint
        /// About where the label is.
        let frame: CGRect

        /// `top` says how high up a label may start that goes from one place
        /// across the graph to another.
        init(
            label: String, x: CGFloat, letterWidth: CGFloat, within width: CGFloat,
            top: (CGFloat, CGFloat) -> CGFloat
        ) {
            self.label = label
            let size = CGSize(width: letterWidth * CGFloat(label.count), height: letterWidth * 2)
            let start = max(0, min(x - size.width / 2, width - size.width))
            frame = CGRect(
                origin: CGPoint(x: start, y: top(start, start + size.width)), size: size)
            point = CGPoint(x: x, y: frame.maxY)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let marks = Self.marks(
                projection, topHz: topHz, size: geo.size, letterWidth: letterWidth,
                hasRowAbove: hasRowAbove)
            ForEach(marks, id: \.label) { mark in
                Text(mark.label).font(.astar(.caption2)).foregroundColor(AstarColor.secondary)
                    .pinned(.bottom, at: mark.point, within: geo.size.width)
            }
        }
    }

    /// The marks there is room for in a drawing of `size`, right under the
    /// floor's front edge, or a row lower with `hasRowAbove`. Where the edge is
    /// at a slant, each is under the lowest part of the edge above it, so none
    /// is on the floor. With a row, that takes in what the edge falls along a
    /// mark there that is partly above the label.
    ///
    /// The last is always there, and the first unless it would touch the last.
    /// Another is left out if it would come within 3 points of the one before
    /// it or of the last. At the standard angle all of them are there.
    static func marks(
        _ projection: RidgeProjection, topHz: Double, size: CGSize, letterWidth: CGFloat,
        hasRowAbove: Bool = false
    ) -> [Mark] {
        let (row, reach) = hasRowAbove ? (rowHeight, rowMarkWidth) : (0, 0)
        let all: [Mark] = SpectrumAxis.ticks(topHz: topHz).compactMap { tick in
            SpectrumAxis.binFraction(
                tick.hz, binCount: RidgeGeometry.engineBins, topHz: topHz
            ).map {
                let place = projection.point(along: $0, age: 0, level: 0, in: size)
                return Mark(
                    label: tick.label, x: place.x, letterWidth: letterWidth, within: size.width
                ) { start, end in
                    projection.lowestFront(from: start - reach, to: end + reach, in: size)
                        + row + 1
                }
            }
        }
        guard !projection.camera.isStandard, let last = all.last else { return all }

        var free = -CGFloat.infinity
        let others = all.dropLast().filter { mark in
            guard mark.frame.minX >= free, mark.frame.maxX + 3 <= last.frame.minX else {
                return false
            }
            free = mark.frame.maxX + 3
            return true
        }
        return others + [last]
    }
}

/// The ridges drawn with SwiftUI shapes, back to front, the live line last.
/// Where there is no GPU to draw all of them, some 30 stand for the rest.
struct RidgeShapes: View {
    let history: SpectrumHistory
    let reduceMotion: Bool
    let scale: RidgeScale
    let colors: RidgeColors
    var look = RidgeLook.outlines
    @State private var cache = RidgeBinsCache()

    var body: some View {
        let palette = RidgePalette(colors)
        let lines = RidgeGeometry.lines(of: history, reduceMotion: reduceMotion)
        let _ = cache.keepOnly(lines)
        GeometryReader { geo in
            ZStack { ridges(lines, palette, height: geo.size.height) }
        }
    }

    private func ridges(
        _ lines: [RidgeLine], _ palette: RidgePalette, height: Double
    ) -> some View {
        ForEach(lines) { line in
            let bins = cache.bins(of: line)
            SpectrumRidgeShape(bins: bins, depth: line.depth, scale: scale, closed: true)
                .fill(RidgePalette.plane)
            if look.fill > 0 {
                // It does not fade with age, unlike the line.
                SpectrumRidgeShape(bins: bins, depth: line.depth, scale: scale, closed: true)
                    .fill(
                        palette.gradient(for: line, height: height, strength: 1)
                            .opacity(Double(look.fill)))
            }
            SpectrumRidgeShape(bins: bins, depth: line.depth, scale: scale, closed: false)
                .stroke(
                    palette.gradient(
                        for: line, height: height, strength: line.strength,
                        brightness: look.lineBrightness),
                    style: StrokeStyle(lineWidth: line.width, lineJoin: .round))
        }
    }
}

/// What the colours mean, in the top left corner.
struct RidgeLegend: View {
    let colors: RidgeColors
    let showsDirections: Bool

    var body: some View {
        switch colors {
        case .signal: if showsDirections { SpectrumLegend() }
        case .rainbow:
            RidgeLoudnessLegend(
                stops: RidgePalette(colors).stops(isTransmit: false, strength: 1))
        }
    }
}

/// What the rainbow colours mean: the front ridge's own gradient on its side,
/// from quiet to loud. It stands where the TX / RX legend does otherwise.
private struct RidgeLoudnessLegend: View {
    let stops: [Gradient.Stop]

    var body: some View {
        HStack(spacing: 5) {
            Text("quiet")
            Capsule()
                .fill(LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing))
                .frame(width: 48, height: 6)
            Text("loud")
        }
        .font(.astar(.caption2, .semibold))
        .foregroundStyle(AstarTone.secondary)
        .lineLimit(1)
        .fixedSize()
        // Longer than "TX" and "RX", so at the largest text sizes it would
        // run under the 2D / 3D switch.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .accessibilityHidden(true)
    }
}

extension View {
    /// The dark look for what belongs to a spectrum that is drawn in 3D: that
    /// graph is dark in light mode too. In 2D it follows the page.
    func darkWhen3D(_ is3D: Bool) -> some View {
        transformEnvironment(\.colorScheme) { if is3D { $0 = .dark } }
    }
}

/// The 2D / 3D switch, at the graph's top right corner. Its title is not
/// drawn, but VoiceOver reads it as the name of the group: "Spectrum view",
/// then the choice that is on.
struct SpectrumViewSwitch: View {
    @Binding var is3D: Bool
    /// How much of the past 3D shows.
    let seconds: Int
    /// Filled in behind the switch's face. One that stands beside its dark
    /// graph, not on it, needs that where the page is light.
    var backing: Color?

    var hint: String { "Show the sound now (2D), or the last \(seconds) seconds (3D)" }

    var body: some View {
        AstarSegmented(
            "Spectrum view", selection: $is3D,
            options: [
                AstarOption(value: false, title: "2D"), AstarOption(value: true, title: "3D"),
            ], size: .small, help: hint
        )
        .fixedSize()
        // At the accessibility sizes it would cover too much of the trace.
        // Holding a part shows its words large there.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .background {
            if let backing {
                RoundedRectangle(cornerRadius: AstarMetrics.controlRadius, style: .continuous)
                    .fill(backing)
                    .padding(.vertical, AstarMetrics.pickerTouchInset)
            }
        }
    }

    /// Puts a switch that lies on its graph three points inside the graph's
    /// corner. On the iPhone a finger's reach is five of them above the face
    /// already.
    static let cornerInsets = EdgeInsets(
        top: 3 - AstarMetrics.pickerTouchInset, leading: 0, bottom: 0, trailing: 3)
}

/// A fixed history for the 3D spectrum to draw, for the offscreen picture
/// check. Observable, so a change check can add readings and watch the
/// drawing follow.
@Observable
final class SpectrumFixedHistory {
    var history: SpectrumHistory

    init(_ history: SpectrumHistory) {
        self.history = history
    }
}

private struct SpectrumFixedHistoryKey: EnvironmentKey {
    static let defaultValue: SpectrumFixedHistory? = nil
}

extension EnvironmentValues {
    /// See `SpectrumRidges.fixedHistory`.
    var spectrumFixedHistory: SpectrumFixedHistory? {
        get { self[SpectrumFixedHistoryKey.self] }
        set { self[SpectrumFixedHistoryKey.self] = newValue }
    }
}
