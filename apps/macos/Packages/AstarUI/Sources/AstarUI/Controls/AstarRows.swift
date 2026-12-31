// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

extension DynamicTypeSize {
    /// Whether the text is larger than an iPhone starts out with. Always false
    /// on the Mac, which has no such setting.
    var isAboveUsual: Bool { self > .large }

    /// Whether a row of several things has to be more than one row on a phone.
    /// The two largest of the usual sizes need that too, not only the
    /// accessibility ones.
    var stacksRows: Bool { self >= .xxLarge }
}

/// Things side by side, or at the iPhone's accessibility text sizes one under
/// the other.
struct AstarRowOrColumn<Content: View>: View {
    var alignment: VerticalAlignment = .center
    var spacing: CGFloat = AstarSpace.gutter
    @ViewBuilder let content: () -> Content

    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout =
            textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: alignment, spacing: spacing))
        layout { content() }
    }
}

/// Things side by side. On the iPhone those that do not fit go on to the next
/// row.
struct AstarWrap<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(macOS)
            HStack(spacing: spacing, content: content)
        #else
            AstarRowsLayout(spacing: spacing, rowGap: 4) { content() }
        #endif
    }
}

/// A first part that takes what the others leave, such as a field or Hold to
/// Talk, and buttons after it. On the iPhone, where they would leave it less
/// than `leastLead`, it gets the whole width and they go underneath.
///
/// It is one layout and not two to choose between, so that no part is made
/// anew when the buttons move: a field would lose the keyboard, and Hold to
/// Talk the finger that is on it.
struct AstarLeadRow<Content: View>: View {
    private let spacing: CGFloat
    private let content: () -> Content
    @ScaledMetric private var leastLead: CGFloat

    /// `leastLead` is at the usual text size and grows with `style`.
    init(
        spacing: CGFloat, leastLead: CGFloat, relativeTo style: Font.TextStyle,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.spacing = spacing
        self.content = content
        self._leastLead = ScaledMetric(wrappedValue: leastLead, relativeTo: style)
    }

    var body: some View {
        #if os(macOS)
            HStack(spacing: spacing, content: content)
        #else
            AstarRowsLayout(
                spacing: spacing, rowGap: spacing, leastRowHeight: AstarMetrics.touchTarget,
                leastLead: leastLead
            ) { content() }
        #endif
    }
}

/// Rows filled from the leading edge, each as tall as its tallest part.
struct AstarRowsLayout: Layout {
    let spacing: CGFloat
    let rowGap: CGFloat
    /// Of each row where there are several.
    var leastRowHeight: CGFloat = 0
    /// Set where the first part takes the room that is left; it is the least
    /// it can do with. The last part is then at the trailing edge.
    var leastLead: CGFloat?

    private struct Part {
        let index: Int
        var x: CGFloat
        /// The width it is offered, and what it takes: more than that when it
        /// will not get any narrower. The row then says it is too wide, so
        /// that nothing runs off the screen unnoticed.
        let offered: CGFloat
        let width: CGFloat
        let height: CGFloat
    }

    private struct Row {
        var parts: [Part] = []
        var height: CGFloat = 0
        var end: CGFloat { parts.last.map { $0.x + $0.width } ?? 0 }
    }

    func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGSize {
        let rows = rows(in: room(proposal, subviews), subviews)
        let width = rows.map(\.end).max() ?? 0
        let height =
            rows.map(\.height).reduce(0, +) + rowGap * CGFloat(max(0, rows.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        var y = bounds.minY
        for row in rows(in: bounds.width, subviews) {
            for part in row.parts {
                subviews[part.index].place(
                    at: CGPoint(x: bounds.minX + part.x, y: y + row.height / 2), anchor: .leading,
                    proposal: ProposedViewSize(width: part.offered, height: nil))
            }
            y += row.height + rowGap
        }
    }

    /// The width to fill: what is offered, or with no limit what one row needs.
    private func room(_ proposal: ProposedViewSize, _ subviews: Subviews) -> CGFloat {
        if let width = proposal.width, width.isFinite { return width }
        let widths = subviews.map { $0.sizeThatFits(.unspecified).width }
        return widths.reduce(0, +) + spacing * CGFloat(max(0, widths.count - 1))
    }

    private func rows(in width: CGFloat, _ subviews: Subviews) -> [Row] {
        // A hair more than there is, for sums that do not come out even.
        let limit = width + 0.01
        let wanted = subviews.map { $0.sizeThatFits(.unspecified).width }
        var rows: [Row] = []
        var row = Row()

        func add(_ index: Int, width: CGFloat) {
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            let x = row.parts.isEmpty ? 0 : row.end + spacing
            row.parts.append(
                Part(
                    index: index, x: x, offered: width,
                    // Half a point is rounding, not a part that is too wide.
                    width: size.width > width + 0.5 ? size.width : width, height: size.height))
            row.height = max(row.height, size.height)
        }
        func finishRow() {
            if !row.parts.isEmpty { rows.append(row) }
            row = Row()
        }

        var rest = subviews.indices
        if let leastLead, let lead = rest.popFirst() {
            let others = wanted.dropFirst().reduce(0) { $0 + spacing + $1 }
            if rest.isEmpty || width - others >= leastLead {
                add(lead, width: width - others)
                for index in rest { add(index, width: wanted[index]) }
                finishRow()
                return rows
            }
            add(lead, width: width)
            finishRow()
        }
        for index in rest {
            let partWidth = min(wanted[index], width)
            if !row.parts.isEmpty, row.end + spacing + partWidth > limit { finishRow() }
            add(index, width: partWidth)
        }
        if leastLead != nil, let last = row.parts.indices.last {
            row.parts[last].x = max(row.parts[last].x, width - row.parts[last].width)
        }
        finishRow()
        if rows.count > 1 {
            for index in rows.indices {
                rows[index].height = max(rows[index].height, leastRowHeight)
            }
        }
        return rows
    }
}
