// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

// On a phone the App Store handles updates, so there is nothing to set.
#if os(macOS)
    import AstarCore
    import SwiftUI

    /// Settings → Updates: whether astar asks its website for newer versions.
    /// Off means that it never asks, not that it hides the answer.
    struct UpdatesSettingsView: View {
        @Environment(UpdateChecker.self) private var updates

        var body: some View {
            @Bindable var updates = updates
            SettingsSection(.updates) {
                VStack(alignment: .leading, spacing: 2) {
                    AstarSwitch("Tell me when a new version is out", isOn: $updates.isOn)
                    Text(
                        "astar asks its website about once a day. It sends nothing about you or your station."
                    )
                    .font(.astar(.caption))
                    .foregroundStyle(AstarTone.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .font(.astar(.callout))
                .listRowSeparator(.hidden)
            }
        }
    }
#endif
