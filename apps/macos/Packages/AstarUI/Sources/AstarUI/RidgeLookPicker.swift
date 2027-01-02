// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// The choice of a `RidgeLook`, each shown as a small picture of the 3D graph
/// with its name under it.
///
/// It works as `AstarSegmented` does: every option is in view, one press picks
/// it, and only picking a different one writes the selection. The options are
/// side by side, or two by two, or one below the other, whatever there is room
/// for.
struct RidgeLookPicker: View {
    static let title = "3D style"
    /// From the picker's edges to the pictures in it. A pressed option's face
    /// and the focus ring go around both picture and name.
    static let inset: CGFloat = 4

    @Binding private var selection: RidgeLook
    private let colors: RidgeColors
    private let columns: Int?
    @Environment(\.dynamicTypeSize) private var textSize

    /// `colors` is what the pictures are drawn in. `columns` fixes how many
    /// options are side by side, for a page that has to know how wide the
    /// picker is; without it the picker finds out what fits.
    init(selection: Binding<RidgeLook>, colors: RidgeColors, columns: Int? = nil) {
        self._selection = selection
        self.colors = colors
        self.columns = columns
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(columns.map { [$0] } ?? [4, 2, 1], id: \.self) { options(columns: $0) }
        }
        .astarDimsWhenDisabled()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.title)
    }

    private func options(columns: Int) -> some View {
        let looks = RidgeLook.allCases
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(stride(from: 0, to: looks.count, by: columns)), id: \.self) { start in
                HStack(alignment: .top, spacing: 0) {
                    ForEach(looks[start..<min(start + columns, looks.count)], id: \.self) {
                        option($0)
                    }
                }
            }
        }
    }

    private func option(_ look: RidgeLook) -> some View {
        // The largest names are wider than the pictures. Centered over them, a
        // picture would not start at the picker's edge.
        let isLarge = textSize.isAccessibilitySize
        return Button {
            pick(look)
        } label: {
            VStack(alignment: isLarge ? .leading : .center, spacing: 4) {
                RidgeLookSample(look: look, colors: colors)
                    .modifier(RidgeLookFrame(isChosen: look == selection))
                    .accessibilityHidden(true)
                // In the room the longest name needs, so that all the options
                // are one width.
                ZStack(alignment: isLarge ? .leading : .center) {
                    ForEach(RidgeLook.allCases, id: \.self) { Text($0.title).hidden() }
                    Text(look.title)
                }
                .multilineTextAlignment(isLarge ? .leading : .center)
            }
        }
        .buttonStyle(RidgeLookStyle())
        .astarDrawsOwnFocus()
        .astarReturnKey { pick(look) }
        .astarShowsLargeWhenHeld(look.title)
        .accessibilityLabel(look.title)
        .accessibilityAddTraits(look == selection ? .isSelected : [])
    }

    private func pick(_ look: RidgeLook) {
        if look != selection { selection = look }
    }
}

/// The edge of a picture: a ring around the chosen one, a hairline around the
/// others.
private struct RidgeLookFrame: ViewModifier {
    let isChosen: Bool

    func body(content: Content) -> some View {
        content
            .astarOutlines(radius: AstarRadius.well, hasRing: false)
            .overlay {
                RoundedRectangle(cornerRadius: AstarRadius.well, style: .continuous)
                    .strokeBorder(
                        isChosen ? AstarColor.accent : AstarColor.tertiary,
                        lineWidth: isChosen ? 2 : 0.5)
            }
    }
}

private struct RidgeLookStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        RidgeLookFace(label: configuration.label, isPressed: configuration.isPressed)
    }
}

/// An option with the marks of a part of `AstarSegmented`: a grey face while it
/// is pressed, and the ring of the keyboard's focus.
private struct RidgeLookFace<Label: View>: View {
    let label: Label
    let isPressed: Bool

    @Environment(\.astarShownState) private var shown

    var body: some View {
        label
            .foregroundStyle(AstarColor.primary)
            .padding(RidgeLookPicker.inset)
            .background {
                if shown?.isPressed ?? isPressed {
                    RoundedRectangle(cornerRadius: AstarMetrics.controlRadius, style: .continuous)
                        .fill(AstarColor.control)
                }
            }
            .astarOutlines(radius: AstarMetrics.controlRadius, hasFace: false)
            .contentShape(Rectangle())
    }
}

/// The 3D graph in small, from the usual angle, without its labels. It is the
/// app's own drawing of a sound that never changes, so it can't differ from
/// the real one and is drawn once.
struct RidgeLookSample: View {
    let look: RidgeLook
    let colors: RidgeColors
    @ScaledMetric(relativeTo: .callout) private var textScale: CGFloat = 1

    /// How much larger than usual it is drawn beside text that is `textScale`
    /// times as large as usual. Two at the limit still fit side by side on an
    /// iPhone.
    static func scale(_ textScale: CGFloat) -> CGFloat { min(max(textScale, 1), 1.75) }

    private var size: CGSize {
        let scale = Self.scale(textScale)
        return CGSize(width: 88 * scale, height: 56 * scale)
    }
    /// Under the floor, which has nothing below it here.
    private static let room: CGFloat = 4

    var body: some View {
        ZStack(alignment: .top) {
            RidgePanel()
            ZStack {
                RidgeFloor(projection: RidgeProjection(.standard))
                RidgeShapes(
                    history: Self.sound, reduceMotion: false, scale: .call, colors: colors,
                    look: look)
            }
            // The floor is not at the bottom of its drawing, which goes past
            // the panel's.
            .frame(height: (size.height - Self.room) / RidgeProjection.bottom)
            .drawingGroup()
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: AstarRadius.well, style: .continuous))
    }

    /// Three seconds of hills, made up, and made once. The sound is received,
    /// then sent, then received again, so that both kinds are in the picture
    /// where they have different colors. There are far fewer lines than a call
    /// has: this small, those would run together, and every look would seem to
    /// be filled.
    private static let sound: SpectrumHistory = {
        let count = 15
        var history = SpectrumHistory(seconds: 3, framesPerSecond: 5)
        for line in 0..<count {
            let time = Double(line) / Double(count - 1)
            history.append([hills(at: time)], isTransmit: (5..<10).contains(line), elapsed: 0.2)
        }
        return history
    }()

    /// The levels at a `time` from 0, the oldest, to 1, the newest.
    private static func hills(at time: Double) -> [Float] {
        let hills: [(along: Double, width: Double, time: Double, height: Double)] = [
            (0.30, 0.09, 0.08, 34), (0.68, 0.11, 0.14, 30),
            (0.46, 0.10, 0.50, 33), (0.82, 0.07, 0.46, 28),
            (0.22, 0.08, 0.90, 27), (0.62, 0.09, 1.00, 24),
        ]
        return (0..<RidgeGeometry.points).map { point in
            let along = Double(point) / Double(RidgeGeometry.points - 1)
            let heights: [Double] = hills.map { hill in
                let across = (along - hill.along) / hill.width
                let back = (time - hill.time) / 0.17
                return hill.height * exp(-across * across - back * back)
            }
            return Float(-54 + (heights.max() ?? 0))
        }
    }
}
