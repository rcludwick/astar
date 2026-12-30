// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

/// astar's segmented picker: every option in view, side by side in parts of
/// one width, with the chosen one on a darker face.
///
/// On the Mac it is as wide as its words need and on the iPhone it fills its
/// row, as the stock ones do. Where the parts do not fit on one row they go on
/// two, then three and so on, rather than being cut short.
///
/// Only picking a different part writes the selection.
struct AstarSegmented<Value: Hashable>: View {
    private let title: String
    @Binding private var selection: Value
    private let options: [AstarOption<Value>]
    private let size: AstarButtonStyle.Size
    private let help: String

    /// The title is not drawn; it names the group for VoiceOver. `help` is
    /// what the choice is about. VoiceOver reads it on each part: on the group,
    /// where a `help` set around the picker ends up, it does not reach it.
    init(
        _ title: String, selection: Binding<Value>, options: [AstarOption<Value>],
        size: AstarButtonStyle.Size = .regular, help: String = ""
    ) {
        self.title = title
        self._selection = selection
        self.options = options
        self.size = size
        self.help = help
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(columnChoices, id: \.self) { columns in
                parts(columns: columns)
            }
        }
        .astarDimsWhenDisabled()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    /// How many parts a row may have, the most first.
    private var columnChoices: [Int] {
        let count = options.count
        guard count > 1 else { return [1] }
        return Set((1...count).map { rows in (count + rows - 1) / rows }).sorted(by: >)
    }

    private func parts(columns: Int) -> some View {
        VStack(alignment: .leading, spacing: AstarMetrics.segmentRowGap) {
            ForEach(Array(stride(from: 0, to: options.count, by: max(columns, 1))), id: \.self) {
                start in
                let inRow = options[start..<min(start + columns, options.count)]
                HStack(spacing: 0) {
                    ForEach(inRow) { part($0) }
                    // Keeps a short last row in the columns above it.
                    ForEach(inRow.count..<columns, id: \.self) { _ in
                        AstarSegmentWords(titles: titles, size: size) { EmptyView() }.hidden()
                    }
                }
                .background {
                    AstarSegmentTrack(
                        chosen: inRow.firstIndex { $0.value == selection }.map { $0 - start },
                        count: inRow.count, columns: columns
                    )
                    .padding(.vertical, AstarMetrics.pickerTouchInset)
                }
            }
        }
    }

    private var titles: [String] { options.map(\.title) }

    private func part(_ option: AstarOption<Value>) -> some View {
        Button(option.title) { pick(option.value) }
            .buttonStyle(AstarSegmentStyle(titles: titles, size: size))
            .astarDrawsOwnFocus()
            .astarReturnKey { pick(option.value) }
            .astarShowsLargeWhenHeld(option.title)
            .help(help)
            .accessibilityLabel(option.spokenTitle)
            .accessibilityAddTraits(option.value == selection ? .isSelected : [])
    }

    private func pick(_ value: Value) {
        if value != selection { selection = value }
    }
}

private struct AstarSegmentStyle: ButtonStyle {
    let titles: [String]
    let size: AstarButtonStyle.Size

    func makeBody(configuration: Configuration) -> some View {
        AstarSegment(
            titles: titles, size: size, label: configuration.label,
            isPressed: configuration.isPressed)
    }
}

private struct AstarSegment<Label: View>: View {
    let titles: [String]
    let size: AstarButtonStyle.Size
    let label: Label
    let isPressed: Bool

    @Environment(\.astarShownState) private var shown

    var body: some View {
        AstarSegmentWords(titles: titles, size: size) { label }
            .foregroundStyle(AstarColor.primary)
            .background {
                if shown?.isPressed ?? isPressed {
                    RoundedRectangle(cornerRadius: AstarMetrics.controlRadius, style: .continuous)
                        .fill(AstarColor.control)
                }
            }
            .astarOutlines(radius: AstarMetrics.controlRadius, hasFace: false)
            .padding(.vertical, AstarMetrics.pickerTouchInset)
            .contentShape(Rectangle())
    }
}

/// One part's words, in the room the longest of all the parts needs. That is
/// what makes them all one size.
private struct AstarSegmentWords<Label: View>: View {
    let titles: [String]
    let size: AstarButtonStyle.Size
    @ViewBuilder let label: () -> Label

    @Environment(\.font) private var font

    var body: some View {
        ZStack {
            ForEach(titles.indices, id: \.self) { Text(titles[$0]).hidden() }
            label()
        }
        .font(font ?? .astar(textStyle))
        .multilineTextAlignment(.center)
        .padding(.horizontal, sidePadding)
        .padding(.vertical, 2)
        .frame(minWidth: AstarMetrics.touchTarget, maxWidth: widest, minHeight: height)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var textStyle: AstarTextStyle {
        #if os(macOS)
            size == .small ? .subheadline : .body
        #else
            // The stock one's words are smaller than a button's here too.
            size == .small ? .footnote : .subheadline
        #endif
    }

    private var height: CGFloat {
        size == .small ? AstarMetrics.smallControlHeight : AstarMetrics.pickerHeight
    }

    private var sidePadding: CGFloat {
        #if os(macOS)
            size == .small ? 10 : 12
        #else
            size == .small ? 8 : 10
        #endif
    }

    private var widest: CGFloat? {
        #if os(macOS)
            nil
        #else
            .infinity
        #endif
    }
}

/// What a row of parts stands on: one face, a darker one under the chosen
/// part, and a line between two neighbours when neither is chosen. It is
/// behind all of the parts, so that no part covers another's focus ring.
private struct AstarSegmentTrack: View {
    let chosen: Int?
    let count: Int
    let columns: Int

    var body: some View {
        let radius = AstarMetrics.controlRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        HStack(spacing: 0) {
            ForEach(0..<columns, id: \.self) { column in
                ZStack(alignment: .leading) {
                    Color.clear
                    if column == chosen {
                        shape.fill(AstarColor.controlPressed)
                            .astarOutlines(radius: radius, hasRing: false)
                    } else if column > 0, column < count, column - 1 != chosen {
                        Rectangle().fill(AstarColor.tertiary)
                            .frame(width: 1)
                            .padding(.vertical, 5)
                    }
                }
            }
        }
        .background { shape.fill(AstarColor.control) }
        .astarOutlines(radius: radius, hasRing: false)
    }
}
