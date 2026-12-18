// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import SwiftUI

    /// The last page: what is set up and what was skipped, each with a way
    /// back to its step, and a link to the guide's part on a first contact.
    /// The footer's **Start using astar** finishes.
    struct WizardReadyStep: View {
        @Bindable var model: SetupWizardModel

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                WizardStepHeader(
                    title: "You’re ready",
                    explanation:
                        "Here is what is set up. Change anything now, or later in Settings, "
                        + "where you can also run setup again.")

                VStack(spacing: 0) {
                    ForEach(Array(model.readyRows.enumerated()), id: \.element.id) { i, row in
                        if i > 0 { Divider().padding(.leading, 38) }
                        ReadyRowView(row: row) { model.go(to: row.step) }
                    }
                }
                .background(
                    Color.secondary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 6) {
                    Text(
                        "Start using astar shows the dial card. Nothing connects until you "
                            + "press Connect."
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    Link(destination: AboutLinks.firstContactGuide) {
                        Label("How to make your first contact", systemImage: "book")
                    }
                    .font(.callout)
                    .help(AboutLinks.firstContactGuide.absoluteString)
                }
            }
            // An EchoLink password is saved on the session's worker, so it can
            // land a moment after Continue moved on.
            .onChange(of: model.session.echolinkSavedCallsigns) { _ in model.refreshFacts() }
        }
    }

    /// One line of the Ready page.
    private struct ReadyRowView: View {
        let row: SetupWizardModel.ReadyRow
        let change: () -> Void

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                icon
                    .font(.body)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title).font(.body.weight(.medium))
                    Text(row.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                Button("Change", action: change)
                    .buttonStyle(.link)
                    .font(.callout)
                    .accessibilityLabel("Change \(row.title)")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }

        @ViewBuilder
        private var icon: some View {
            switch row.mark {
            case .done:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.wizardGood)
            case .attention:
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.wizardWarn)
            case .skipped:
                Image(systemName: "minus.circle").foregroundStyle(.secondary)
            }
        }
    }
#endif
