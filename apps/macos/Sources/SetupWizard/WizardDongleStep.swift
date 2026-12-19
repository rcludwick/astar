// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import SwiftUI

    /// The one dongle page, shared by every ticked network that needs an AMBE
    /// vocoder stick. It lists the sticks already added, by model and USB
    /// serial number, and opens Settings' own Add a vocoder sheet, where the
    /// user picks the stick and confirms it is not a radio cable.
    ///
    /// astar never adds or opens a stick by itself: a radio cable can look the
    /// same over USB, and opening it can key a transmitter. The list refreshes
    /// every 2 seconds while the page is up, as Settings does, from the USB
    /// listing alone (`VocoderSettings.refresh`), which opens nothing. A stick
    /// the sheet adds is saved at once, so Skip never undoes it.
    struct WizardDongleStep: View {
        @Bindable var model: SetupWizardModel
        @State private var showingAdd = false

        private var vocoders: VocoderSettings { model.vocoders }

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                WizardStepHeader(
                    title: "Add your dongle",
                    explanation:
                        "To use \(needingNames), you need an AMBE vocoder stick, such as a "
                        + "DVstick 30, DVstick 33 or ThumbDV. Plug it in, then add it here.")

                if vocoders.trusted.isEmpty {
                    emptyState
                } else {
                    VStack(spacing: 6) {
                        ForEach(vocoders.trusted) { stick in
                            TrustedVocoderRow(
                                stick: stick,
                                connected: vocoders.isConnected(serial: stick.serial),
                                port: vocoders.port(serial: stick.serial),
                                remove: nil)
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        showingAdd = true
                    } label: {
                        Label(
                            vocoders.trusted.isEmpty ? "Add a Dongle…" : "Add Another…",
                            systemImage: "plus")
                    }
                    .help("Choose the stick and confirm it isn’t a radio cable")
                    if vocoders.suggestsAdding {
                        Label("A possible dongle is plugged in", systemImage: "cable.connector")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Label {
                    Text(
                        "astar opens only the sticks you add. Remove one in Settings, under "
                            + "Hardware."
                    )
                    .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "lock.shield")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .sheet(
                isPresented: $showingAdd,
                onDismiss: { model.refreshFacts() }
            ) {
                AddVocoderSheet(isPresented: $showingAdd)
                    .environment(vocoders)
            }
            // A USB listing only: no port is opened.
            .task {
                while !Task.isCancelled {
                    vocoders.refresh()
                    model.refreshFacts()
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
        }

        /// The ticked networks this page is for, by name.
        private var needingNames: String {
            let names = NetworkReadiness.offered(facts: model.facts)
                .filter { model.ticked.contains($0) && NetworkReadiness.needsDongle($0, facts: model.facts) }
                .map(\.wizardName)
            switch names.count {
            case 0: return "DMR, NXDN or System Fusion"
            case 1: return names[0]
            default: return names.dropLast().joined(separator: ", ") + " or " + names.last!
            }
        }

        private var emptyState: some View {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "memorychip")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("No dongle added yet")
                        .font(.callout.weight(.medium))
                    Text("You can skip this and add one later in Settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.secondary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityElement(children: .combine)
        }
    }
#endif
