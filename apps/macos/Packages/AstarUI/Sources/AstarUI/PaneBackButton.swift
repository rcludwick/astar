// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// The Back chevron a pane's header starts with. The pane adds its key.
struct PaneBackButton: View {
    /// What VoiceOver calls it.
    let label: String
    let action: () -> Void

    /// Above and below a pane's header, whose chevron is as tall as a finger
    /// needs on the iPhone.
    static let headerEdge: CGFloat = AstarMetrics.touchTarget > 0 ? 4 : 10

    var body: some View {
        Button(action: action) {
            AstarIconView(.chevronLeft)
                .frame(minWidth: 22, minHeight: 22)
        }
        .astarIconButton()
        .frame(minHeight: AstarMetrics.touchTarget)
        .accessibilityLabel(label)
    }
}
