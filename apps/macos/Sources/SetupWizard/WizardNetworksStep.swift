// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import SwiftUI

    /// Step 4: which networks to use. One tick per network this build has,
    /// with a line saying what it needs. Each ticked network that needs more
    /// than a callsign gets its own page next, and the dongle page follows
    /// when any of them needs a dongle.
    ///
    /// Unticking a network only skips its page. Accounts, IDs and dongles
    /// stay saved; Settings is where they are removed.
    struct WizardNetworksStep: View {
        @Bindable var model: SetupWizardModel

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                WizardStepHeader(
                    title: "Which networks will you use?",
                    explanation:
                        "Tick the ones you want. Each one that needs more than your callsign "
                        + "gets a page next. You can add others later in Settings.")

                VStack(spacing: 0) {
                    ForEach(Array(offered.enumerated()), id: \.element) { i, network in
                        if i > 0 { Divider().padding(.leading, 34) }
                        WizardNetworkTickRow(
                            network: network,
                            isTicked: Binding(
                                get: { model.ticked.contains(network) },
                                set: { on in
                                    if on {
                                        model.ticked.insert(network)
                                    } else {
                                        model.ticked.remove(network)
                                    }
                                }),
                            isSetUp: NetworkReadiness.hasSavedSetup(network, facts: model.facts))
                    }
                }
                .background(
                    Color.secondary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                if keepsSomethingUnticked {
                    Label {
                        Text(
                            "Unticking a network keeps what is saved for it. Remove accounts "
                                + "and IDs in Settings."
                        )
                        .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "info.circle")
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
            }
        }

        private var offered: [Network] { NetworkReadiness.offered(facts: model.facts) }

        /// A network with something saved is unticked.
        private var keepsSomethingUnticked: Bool {
            offered.contains {
                !model.ticked.contains($0)
                    && NetworkReadiness.hasSavedSetup($0, facts: model.facts)
            }
        }
    }

    /// One network: a checkbox with its name, the line about what it needs,
    /// and "Set up" when something is already saved for it.
    private struct WizardNetworkTickRow: View {
        let network: Network
        @Binding var isTicked: Bool
        let isSetUp: Bool

        var body: some View {
            Button {
                isTicked.toggle()
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: isTicked ? "checkmark.square.fill" : "square")
                        .foregroundStyle(isTicked ? Color.accentColor : .secondary)
                        .font(.body)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(network.wizardName).font(.body.weight(.medium))
                            Spacer(minLength: 4)
                            if isSetUp {
                                Label("Set up", systemImage: "checkmark.circle.fill")
                                    .labelStyle(.titleAndIcon)
                                    .font(.caption)
                                    .foregroundStyle(.wizardGood)
                            }
                        }
                        Text(network.wizardNeeds)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(network.wizardName)
            .accessibilityValue(
                (isTicked ? "ticked" : "not ticked") + (isSetUp ? ", set up" : ""))
            .accessibilityHint(network.wizardNeeds)
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(isTicked ? [.isSelected] : [])
        }
    }
#endif
