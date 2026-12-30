// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

extension View {
    /// A whole row that is pressed to choose it: a station, a talkgroup, a
    /// network. It keeps its own colours and has no face, and answers a press
    /// anywhere along its width.
    func astarRowButton() -> some View {
        buttonStyle(AstarRowButtonStyle()).astarDrawsOwnFocus()
    }

    /// A row button that is a row of a `List`, whose own room around a row
    /// would come on top of what a finger needs.
    func astarListRowButton() -> some View {
        astarRowButton().listRowInsets(AstarRowEdge.list)
    }
}

/// Around a row button. Less above and below on the iPhone, where the button
/// alone is as tall as a finger needs.
enum AstarRowEdge {
    /// Above and below it in a card.
    static let card: CGFloat = AstarMetrics.touchTarget > 0 ? 5 : 9
    /// nil is the list's own.
    static let list: EdgeInsets? =
        AstarMetrics.touchTarget > 0
        ? EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16) : nil
}

private struct AstarRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        AstarRowButton(label: configuration.label, isPressed: configuration.isPressed)
    }
}

private struct AstarRowButton<Label: View>: View {
    let label: Label
    let isPressed: Bool

    @Environment(\.astarShownState) private var shown

    var body: some View {
        label
            .multilineTextAlignment(.leading)
            .opacity(shown?.isPressed ?? isPressed ? 0.5 : 1)
            .frame(maxWidth: .infinity, minHeight: AstarMetrics.touchTarget, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
            .astarOutlines(radius: AstarRadius.field, hasFace: false)
            .astarDimsWhenDisabled()
    }
}
