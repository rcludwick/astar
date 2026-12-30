// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// Advanced audio options in Settings — the bits beyond the simple QuickConfig
/// (devices + volume + mic processing). Today that's the full-duplex switch,
/// which stays out of the simple config (half-duplex is the safe default for
/// speakers; full duplex is a deliberate headphones choice).
struct AudioOptionsView: View {
    @Environment(CallSession.self) private var session

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Audio options", icon: .sliders)
                .font(.astar(.headline))
                .labelStyle(.titleAndIcon)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: AstarSpace.gutter) {
                    AstarIconView(.headphones).accessibilityHidden(true)
                    AstarSwitch(
                        "Full duplex",
                        isOn: Binding(
                            get: { session.fullDuplex },
                            set: { session.setFullDuplex($0) }
                        ))
                }
                .fixedSize()
                Text(
                    session.fullDuplex
                        ? "Headphones: transmit and receive at the same time."
                        : "Speaker (half-duplex): VOX won't key while receiving, so the far end can't feed back."
                )
                .font(.astar(.caption2))
                .foregroundStyle(AstarTone.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

#Preview {
    AudioOptionsView()
        .environment(CallSession(station: NullStation()))
        .padding()
}
