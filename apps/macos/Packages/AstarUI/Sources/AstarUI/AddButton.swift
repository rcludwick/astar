// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

/// The "+" that starts something new — a Section header (Audio configs, Mic
/// Profiles), a config's own mic-profile row, Quick settings' mic-profile
/// row, and the analyzer pane's own header. It is one affordance living in
/// four different contexts, and pinning its look here keeps every one of
/// them the same button wearing a different label.
///
/// On the iPhone it answers a finger in a larger area than it takes up:
/// sideways that is half the gap to what is beside it, so the row it is in
/// leaves `AstarSpace.gutter` there.
struct AddButton: View {
    /// Doubles as the tooltip and the VoiceOver label; callers word it for
    /// what pressing it actually does in their context (the two mic "+"
    /// buttons in Settings are not equivalent, so they say different things).
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            AstarIconView(.plus)
                .font(.astar(.body))
                .imageScale(.medium)
                .frame(minWidth: 22, minHeight: 22)
        }
        .astarIconButton(gap: AstarSpace.gutter)
        .help(help)
        .accessibilityLabel(help)
    }
}
