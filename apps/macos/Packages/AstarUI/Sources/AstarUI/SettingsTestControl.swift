// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// A Test button in Settings with what it found beside it: a spinner while
/// the test runs, then a green tick or a red cross and a sentence.
struct SettingsTestControl: View {
    /// What VoiceOver calls the button; on screen the row says it.
    let accessibilityLabel: String
    let isRunning: Bool
    let result: SettingsTestResult?
    let isEnabled: Bool
    let help: String
    let action: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button("Test", action: action)
                .astarButton()
                .disabled(!isEnabled)
                .help(help)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityHint(help)
            if isRunning {
                ProgressView()
                    .controlSize(.small)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                    .accessibilityLabel("Testing")
            }
            if let result {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    AstarIconView(result.passed ? .success : .cancelFill)
                        .foregroundStyle(result.passed ? AstarColor.good : AstarColor.bad)
                        .accessibilityHidden(true)
                    Text(result.text)
                        .foregroundStyle(AstarTone.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.astar(.caption))
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
        }
    }
}
