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

    /// The corners of the floor the ridges stand on: the front row's left end,
    /// the back row's left and right ends, and the front row's right end.
    static let floor: [CGPoint] = {
        let (front, back) = (frame(depth: 0), frame(depth: 1))
        return [
            CGPoint(x: front.left, y: front.baseline),
            CGPoint(x: back.left, y: back.baseline),
            CGPoint(x: back.left + back.width, y: back.baseline),
            CGPoint(x: front.left + front.width, y: front.baseline),
        ]
    }()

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

    init(_ history: SpectrumHistory, reduceMotion: Bool) {
        let ridges = history.ridges
        guard reduceMotion, history.seconds > 0 else {
            now = history.now
            shown = ridges.indices
            return
        }
        let step = history.seconds / 30
        // A clock that is a hair short of the next step is there: the sum of
        // many short times is not exact.
        let last = (history.now / step + 1e-6).rounded(.down) * step
        let now = last - step
        self.now = now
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
    func gradient(for line: RidgeLine, height: Double) -> LinearGradient {
        let frame = RidgeGeometry.frame(depth: line.depth)
        var stops = stops(isTransmit: line.isTransmit, strength: line.strength)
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
    /// Older ridges fade toward the panel.
    func stops(isTransmit: Bool, strength: Double) -> [Gradient.Stop] {
        let strength = Float(strength)
        return (isTransmit ? transmit : receive).map { stop in
            Gradient.Stop(
                color: Self.color(Self.panelRGB + (stop.rgb - Self.panelRGB) * strength),
                location: CGFloat(stop.at))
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
/// line is drawn, so it hides whatever it stands in front of.
///
/// The graph is dark in light mode too, with everything drawn on it.
struct SpectrumRidges: View {
    private let liveHistory: SpectrumHistory
    /// The top of the band the bins cover. Unknown, no frequency is marked.
    private let topHz: Double?
    private let scale: RidgeScale
    private let colors: RidgeColors
    /// Whether the sound is sent and received, so that a TX / RX legend means
    /// something.
    private let showsDirections: Bool

    /// A history to draw instead of the live one. `nil` in the app. The
    /// offscreen picture check sets it, because the live one never holds
    /// still.
    @Environment(\.spectrumFixedHistory) private var fixedHistory
    /// Set by the picture checks and tests only.
    @Environment(\.ridgeRenderer) private var forcedRenderer
    #if canImport(Metal)
        /// Set by the tests only.
        @Environment(\.ridgeGPU) private var ownGPU
        private var gpu: RidgeGPU { ownGPU ?? .shared }
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Room above the ridges' box. The loudest back ridge already stops
    /// short of the box's top; this makes that enough to clear the legend and
    /// the 2D / 3D switch.
    static let topStrip: CGFloat = 8

    init(
        history: SpectrumHistory, topHz: Double?, scale: RidgeScale, colors: RidgeColors,
        showsDirections: Bool = true
    ) {
        liveHistory = history
        self.topHz = topHz
        self.scale = scale
        self.colors = colors
        self.showsDirections = showsDirections
    }

    var body: some View {
        graph(fixedHistory?.history ?? liveHistory)
            .overlay(alignment: .topLeading) {
                RidgeLegend(colors: colors, showsDirections: showsDirections)
            }
            .environment(\.colorScheme, .dark)
            // A picture of sound; the meters above carry the levels.
            .accessibilityHidden(true)
            #if canImport(Metal)
                .task {
                    if forcedRenderer != .shapes { await gpu.prepare() }
                }
            #endif
    }

    /// The panel, the floor, the ridges and the frequencies, in that order. The
    /// ridges are the only part that changes from one reading to the next, so
    /// they get a layer to themselves and the rest stays as it was drawn.
    private func graph(_ history: SpectrumHistory) -> some View {
        ZStack {
            RidgePanel()
            Group {
                RidgeFloor()
                ridges(history)
            }
            .padding(.top, Self.topStrip)
            if let topHz {
                SpectrumFrequencyTicks(binCount: RidgeGeometry.engineBins, topHz: topHz)
                    .drawingGroup()
            }
        }
    }

    #if canImport(Metal)
        @ViewBuilder
        private func ridges(_ history: SpectrumHistory) -> some View {
            let gpu = gpu
            if let program = gpu.program,
                RidgeRenderer.choose(gpuReady: true, forced: forcedRenderer) == .gpu
            {
                RidgeSurface(
                    program: program,
                    drawing: RidgeDrawing(
                        history: history, reduceMotion: reduceMotion, scale: scale,
                        colors: colors),
                    hooks: gpu.hooks,
                    failed: { gpu.fail($0) }
                )
                .allowsHitTesting(false)
            } else {
                shapes(history)
            }
        }
    #else
        private func ridges(_ history: SpectrumHistory) -> some View { shapes(history) }
    #endif

    /// The ridges as SwiftUI shapes.
    private func shapes(_ history: SpectrumHistory) -> some View {
        RidgeShapes(history: history, reduceMotion: reduceMotion, scale: scale, colors: colors)
            .drawingGroup()
    }
}

/// What everything else is drawn on.
struct RidgePanel: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(RidgePalette.panel)
    }
}

/// The floor the ridges rise from. In silence it is all there is to see.
struct RidgeFloor: View {
    var body: some View { RidgeFloorShape().fill(RidgePalette.plane) }
}

struct RidgeFloorShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addLines(
            RidgeGeometry.floor.map {
                CGPoint(x: rect.minX + rect.width * $0.x, y: rect.minY + rect.height * $0.y)
            })
        path.closeSubpath()
        return path
    }
}

/// The ridges drawn with SwiftUI shapes, back to front, the live line last.
/// Where there is no GPU to draw all of them, some 30 stand for the rest.
struct RidgeShapes: View {
    let history: SpectrumHistory
    let reduceMotion: Bool
    let scale: RidgeScale
    let colors: RidgeColors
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
            SpectrumRidgeShape(bins: bins, depth: line.depth, scale: scale, closed: false)
                .stroke(
                    palette.gradient(for: line, height: height),
                    style: StrokeStyle(lineWidth: line.width, lineJoin: .round))
        }
    }
}

/// What the colours mean, in the top left corner.
private struct RidgeLegend: View {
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
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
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
    /// Filled in behind the switch. One that stands beside its dark graph,
    /// not on it, needs that where the page is light.
    var backing: Color?
    #if os(iOS)
        @Environment(\.colorScheme) private var colorScheme
    #endif

    var hint: String { "Show the sound now (2D), or the last \(seconds) seconds (3D)" }

    var body: some View {
        #if os(iOS)
            phoneSwitch
        #else
            Picker("Spectrum view", selection: $is3D) {
                Text("2D").tag(false)
                Text("3D").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.mini)
            .fixedSize()
            .padding(3)
            .background {
                if let backing {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(backing)
                }
            }
            .help(hint)
        #endif
    }

    #if os(iOS)
        /// A phone's own segmented control is 32 points tall, which would
        /// cover the top quarter of the 2D trace, and scaling it down shrinks
        /// what a finger can hit too. So this one is drawn 24 points tall
        /// inside a larger area that responds to touch. All of that area is
        /// one button that changes the view: with two choices, a tap anywhere
        /// on the switch can only mean the other one. The area stays inside
        /// the graph, which responds to nothing else.
        private var phoneSwitch: some View {
            Button {
                is3D.toggle()
            } label: {
                HStack(spacing: 0) {
                    segment("2D", isOn: !is3D)
                    segment("3D", isOn: is3D)
                }
                .padding(1.5)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                .background {
                    if let backing { Capsule().fill(backing) }
                }
                .padding(3)
                .frame(width: 88, height: 44, alignment: .topTrailing)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // To VoiceOver it is the two choices, not one button. They meet
            // where the drawn ones do, 30 points from the right edge: the
            // padding of 3 and 1.5, then the 25.5 of "3D".
            .accessibilityRepresentation {
                HStack(spacing: 0) {
                    choice("2D", is3D: false, width: 58)
                    choice("3D", is3D: true, width: 30)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Spectrum view")
            }
            // The drawn letters stay small at every text size. At the largest
            // ones, holding a finger here shows in big letters what a tap does.
            .accessibilityShowsLargeContentViewer {
                Text(is3D ? "Show 2D" : "Show 3D")
            }
        }

        private func segment(_ title: String, isOn: Bool) -> some View {
            Text(title)
                .font(.system(size: 10, weight: isOn ? .semibold : .medium))
                .frame(width: 25.5, height: 21)
                .background {
                    if isOn {
                        Capsule().fill(
                            colorScheme == .dark ? Color(uiColor: .systemGray2) : .white)
                    }
                }
        }

        private func choice(_ title: String, is3D value: Bool, width: CGFloat) -> some View {
            Button(title) { is3D = value }
                .font(.system(size: 10))  // As drawn, so it fits at any text size.
                .frame(width: width, height: 44)
                .accessibilityAddTraits(is3D == value ? .isSelected : [])
                .accessibilityHint(hint)
        }
    #endif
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
