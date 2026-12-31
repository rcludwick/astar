// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

/// A label, a picker of names people type themselves, and small buttons after
/// it. On the iPhone, where one of the names would break inside a word, the
/// label goes above the picker, and then the buttons under it.
struct PickerButtonsRow<Value: Hashable, Label: View, Buttons: View>: View {
    private let title: String
    @Binding private var selection: Value
    private let options: [AstarOption<Value>]
    private let label: () -> Label
    private let buttons: () -> Buttons

    @Environment(\.dynamicTypeSize) private var textSize

    /// The options are without icons.
    init(
        _ title: String, selection: Binding<Value>, options: [AstarOption<Value>],
        @ViewBuilder label: @escaping () -> Label,
        @ViewBuilder buttons: @escaping () -> Buttons
    ) {
        self.title = title
        self._selection = selection
        self.options = options
        self.label = label
        self.buttons = buttons
    }

    var body: some View {
        #if os(macOS)
            // The Mac's text does not grow, and its window can be made wider.
            LabelledRow {
                label()
            } control: {
                HStack(spacing: AstarSpace.gutter) {
                    picker
                    buttons()
                }
            }
        #else
            PickerButtonsLayout(labelIsAbove: textSize.isAccessibilitySize) {
                label()
                picker
                HStack(spacing: AstarSpace.gutter) { buttons() }
                PickerWords(titles: options.map(\.title))
            }
        #endif
    }

    private var picker: some View {
        AstarPickerRow(title, selection: $selection, options: options)
    }
}

#if !os(macOS)
    /// As wide as a picker's face has to be for the longest single word in its
    /// options. Nothing of it is seen. All the options count and not only the
    /// chosen one, so that the row stays as it is when another is picked.
    private struct PickerWords: View {
        let titles: [String]

        @Environment(\.font) private var font
        @ScaledMetric(relativeTo: .body) private var arrowColumn = AstarMetrics.pickerArrowColumn

        var body: some View {
            let words = titles.flatMap { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(words.indices, id: \.self) { Text(verbatim: words[$0]).lineLimit(1) }
            }
            .font(font ?? .astar(.body))
            .fixedSize()
            .padding(.horizontal, AstarMetrics.pickerPadding)
            .padding(.trailing, AstarSpace.gutter + arrowColumn)
            .frame(height: 0)
            .hidden()
            .accessibilityHidden(true)
        }
    }

    /// Four parts: the label, the picker, its buttons, and a `PickerWords`,
    /// which is only measured.
    ///
    /// It is one layout and not several to choose between, so that the picker is
    /// not made anew, and VoiceOver sent elsewhere, when the row changes.
    private struct PickerButtonsLayout: Layout {
        let labelIsAbove: Bool

        private struct Row {
            var parts: [(index: Int, x: CGFloat, offered: CGFloat?)] = []
            /// Of the line its parts are centred on. An open picker is centred on
            /// its face, not on the face and list together.
            var above: CGFloat = 0
            var below: CGFloat = 0
            var end: CGFloat = 0
        }

        func sizeThatFits(
            proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
        ) -> CGSize {
            let rows = rows(in: proposal.width, subviews)
            return CGSize(
                width: rows.map(\.end).max() ?? 0,
                height: rows.reduce(0) { $0 + $1.above + $1.below })
        }

        func placeSubviews(
            in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
        ) {
            var y = bounds.minY
            for row in rows(in: proposal.width == nil ? nil : bounds.width, subviews) {
                for part in row.parts {
                    let offered = ProposedViewSize(width: part.offered, height: nil)
                    let middle = subviews[part.index].dimensions(in: offered)[
                        VerticalAlignment.center]
                    subviews[part.index].place(
                        at: CGPoint(x: bounds.minX + part.x, y: y + row.above - middle),
                        anchor: .topLeading, proposal: offered)
                }
                y += row.above + row.below
            }
            subviews[3].place(at: bounds.origin, anchor: .topLeading, proposal: .unspecified)
        }

        private func rows(in width: CGFloat?, _ subviews: Subviews) -> [Row] {
            let gap = AstarSpace.gutter
            // With no limit everything has the width it wants.
            let limit = width.flatMap { $0.isFinite ? $0 : nil }
            let buttons = subviews[2].sizeThatFits(.unspecified).width
            let label = subviews[0].sizeThatFits(.unspecified).width
            let leastPicker = subviews[3].sizeThatFits(.unspecified).width

            func row(_ indices: [Int], offered: (Int) -> CGFloat?, trailing: Bool = false) -> Row {
                var row = Row()
                for index in indices {
                    let size = subviews[index].dimensions(
                        in: ProposedViewSize(width: offered(index), height: nil))
                    var x = row.parts.isEmpty ? 0 : row.end + gap
                    if trailing, let limit { x = max(x, limit - size.width) }
                    row.parts.append((index, x, offered(index)))
                    row.above = max(row.above, size[VerticalAlignment.center])
                    row.below = max(row.below, size.height - size[VerticalAlignment.center])
                    row.end = x + size.width
                }
                return row
            }
            func room(after others: CGFloat) -> CGFloat? { limit.map { max(0, $0 - others) } }
            /// Whether no word of the picker breaks with `others` beside it.
            func fits(beside others: CGFloat) -> Bool {
                limit.map { $0 - others + 0.01 >= leastPicker } ?? true
            }

            let besideAll = label + gap + gap + buttons
            if !labelIsAbove, fits(beside: besideAll) {
                return [row([0, 1, 2]) { $0 == 1 ? room(after: besideAll) : nil }]
            }
            let labelRow = row([0]) { _ in limit }
            if fits(beside: gap + buttons) {
                return [labelRow, row([1, 2]) { $0 == 1 ? room(after: gap + buttons) : nil }]
            }
            // Even here a name can be one word too long for the screen. It then
            // breaks where the picker is widest, and the face grows.
            var buttonRow = row([2], offered: { _ in nil }, trailing: true)
            let short = max(0, AstarMetrics.touchTarget - buttonRow.above - buttonRow.below)
            buttonRow.above += short / 2
            buttonRow.below += short / 2
            return [labelRow, row([1]) { _ in limit }, buttonRow]
        }
    }
#endif
