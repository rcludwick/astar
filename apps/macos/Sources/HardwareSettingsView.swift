// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import AstarStation
    import SwiftUI

    /// Settings → **Hardware**: the vocoder sticks this Mac trusts, which one
    /// astar tries first, and adding another.
    ///
    /// astar opens a vocoder port only when its USB serial number is listed
    /// here. A DVstick and many radio CAT/PTT cables use the same FTDI chip
    /// and look identical over USB, and opening a cable's port raises DTR/RTS
    /// — which can key the transmitter on the other end. So nothing is
    /// trusted until the operator adds it, one stick at a time, through the
    /// add sheet; the list stays on this Mac and never travels in an exported
    /// config.
    struct HardwareSettingsView: View {
        @Environment(VocoderSettings.self) private var vocoders
        @Environment(SettingsDisclosure.self) private var disclosure
        @State private var showingAdd = false

        var body: some View {
            SettingsSection(.hardware) {
                VStack(alignment: .leading, spacing: 8) {
                    if vocoders.trusted.isEmpty {
                        emptyState
                    } else {
                        stickPicker
                        ForEach(vocoders.trusted) { stick in
                            TrustedVocoderRow(
                                stick: stick,
                                connected: vocoders.isConnected(serial: stick.serial),
                                port: vocoders.port(serial: stick.serial),
                                remove: { vocoders.remove(serial: stick.serial) },
                                report: vocoders.stickReport?.sticks.first {
                                    $0.serial == stick.serial
                                })
                        }
                    }
                    Label(
                        "astar opens only the sticks listed here. They stay on this Mac "
                            + "and are never included in an exported config.",
                        systemImage: "lock.shield"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                // The scroll target for "Open Hardware Settings…". On the row,
                // not the Section: a List scrolls to rows.
                .id(SettingsAnchor.hardware)
                // Off this view rather than the Section, for the reason
                // `ConfigTransferView` documents: a sheet on a Section is
                // presented once per row.
                .sheet(isPresented: $showingAdd) {
                    AddVocoderSheet(isPresented: $showingAdd)
                        .environment(vocoders)
                }
                .listRowSeparator(.hidden)
                // Listing is enumeration only — no port is opened — so it is
                // safe to keep the connected dots and the stick list live
                // while Settings is up.
                .task {
                    while !Task.isCancelled {
                        vocoders.refresh()
                        vocoders.refreshStickReport()
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                    }
                }
            } accessory: {
                AddButton(help: "Add a vocoder…") {
                    // The sheet hangs off the section's row, which a folded
                    // section has not mounted: open it, then present on the
                    // next turn once the row is there to present from.
                    if disclosure.isExpanded(.hardware) {
                        showingAdd = true
                    } else {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            disclosure.setExpanded(.hardware, true)
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            showingAdd = true
                        }
                    }
                }
            }
        }

        // MARK: Stick choice

        /// "Automatic" first, then each trusted stick by label and serial.
        private var stickPicker: some View {
            let selection = Binding<String>(
                // A choice naming a stick no longer on the list has no tag
                // to match: show Automatic rather than a blank picker.
                get: {
                    vocoders.serials.contains(vocoders.stickChoice)
                        ? vocoders.stickChoice : StickChoiceSettings.automatic
                },
                set: { vocoders.chooseStick($0 == StickChoiceSettings.automatic ? nil : $0) })
            return VStack(alignment: .leading, spacing: 4) {
                Picker("Stick", selection: selection) {
                    Text("Automatic").tag(StickChoiceSettings.automatic)
                    Divider()
                    ForEach(vocoders.trusted) { stick in
                        Text("\(label(for: stick)) · \(stick.serial)").tag(stick.serial)
                    }
                }
                .accessibilityHint("Which vocoder stick astar tries first")
                if selection.wrappedValue == StickChoiceSettings.automatic {
                    Text(
                        "Automatic uses a DVstick 30 or ThumbDV first, then a xombe stick, "
                            + "then a DVstick 33."
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                if let notice = vocoders.stickReport?.notice {
                    Label(notice, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Notice: \(notice)")
                }
            }
        }

        private func label(for stick: TrustedVocoder) -> String {
            vocoders.stickReport?.sticks.first { $0.serial == stick.serial }?.label
                ?? stick.displayName
        }

        private var emptyState: some View {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "memorychip")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("No vocoders added")
                            .font(.callout.weight(.medium))
                        Text(
                            "System Fusion, NXDN and DMR need an AMBE vocoder stick "
                                + "(DVstick 30, DVstick 33 or ThumbDV), and so does D-Star unless "
                                + "it uses the software vocoder. Add yours to use them."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 8) {
                    Button("Add Vocoder…") { showingAdd = true }
                        .controlSize(.small)
                    // No stick yet: D-Star has another way in, one click away.
                    if vocoders.softwareVocoderCompiled, vocoders.dstarVocoder == .dongle {
                        Button("Use Software for D-Star") {
                            vocoders.setDStarVocoder(.software)
                        }
                        .controlSize(.small)
                        .help("D-Star runs its voice on this Mac; no stick needed for it")
                    }
                    if vocoders.suggestsAdding {
                        Label("A possible vocoder is plugged in", systemImage: "cable.connector")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.secondary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
#endif
