// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

/// A header that folds what is under it away, drawn like the Mac's on every
/// platform: the triangle first, then the label in the text colour. The whole
/// header is one button.
struct AstarDisclosure<Label: View, Content: View>: View {
    @Binding private var isExpanded: Bool
    private let content: () -> Content
    private let label: () -> Label

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        isExpanded: Binding<Bool>, @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self._isExpanded = isExpanded
        self.content = content
        self.label = label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(
                    AstarMotion.animation(.easeInOut(duration: 0.18), reduceMotion: reduceMotion)
                ) {
                    isExpanded.toggle()
                }
            } label: {
                label()
            }
            .buttonStyle(AstarDisclosureHeaderStyle(isExpanded: isExpanded))
            .astarDrawsOwnFocus()
            .accessibilityValue(isExpanded ? "expanded" : "collapsed")
            if isExpanded {
                content()
            }
        }
    }
}

private struct AstarDisclosureHeaderStyle: ButtonStyle {
    let isExpanded: Bool

    func makeBody(configuration: Configuration) -> some View {
        AstarDisclosureHeader(
            isExpanded: isExpanded, label: configuration.label, isPressed: configuration.isPressed)
    }
}

private struct AstarDisclosureHeader<Label: View>: View {
    let isExpanded: Bool
    let label: Label
    let isPressed: Bool

    @Environment(\.astarShownState) private var shown

    #if os(macOS)
        @ScaledMetric(relativeTo: .callout) private var chevronSize: CGFloat = 9
    #else
        @ScaledMetric(relativeTo: .callout) private var chevronSize: CGFloat = 12
    #endif
    @ScaledMetric(relativeTo: .callout) private var chevronColumn = AstarMetrics.disclosureColumn

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            AstarIconView(.chevronRight)
                .font(.astarSymbol(chevronSize, .bold))
                .foregroundStyle(AstarColor.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: chevronColumn, alignment: .leading)
                // On the label's baseline it sits a point below its middle.
                .offset(y: -1)
                .accessibilityHidden(true)
            label
                .foregroundStyle(AstarColor.primary)
                .multilineTextAlignment(.leading)
                // The ring goes around the label alone. The triangle starts at
                // the header's very edge, and a ring outside that would run
                // into what is below and be clipped by a scroll view.
                .astarOutlines(radius: AstarRadius.field, hasFace: false)
        }
        .opacity(shown?.isPressed ?? isPressed ? 0.5 : 1)
        // Room for the label's focus ring, which is as wide as this.
        .padding(.vertical, 4)
        .padding(.trailing, 4)
        .frame(maxWidth: .infinity, minHeight: AstarMetrics.touchTarget, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .astarDimsWhenDisabled()
    }
}
