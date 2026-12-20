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
    /// trusted until a xombe stick is plugged in or the operator clicks Use
    /// this stick on another; the list stays on this Mac and never travels in
    /// an exported config.
    struct HardwareSettingsView: View {
        @Environment(VocoderSettings.self) private var vocoders

        var body: some View {
            SettingsSection(.hardware) {
                VStack(alignment: .leading, spacing: 8) {
                    if !vocoders.trusted.isEmpty {
                        stickPicker
                    }
                    if vocoders.trusted.isEmpty && vocoders.addableCandidates.isEmpty {
                        emptyState
                    }
                    // Owns the 2-second USB listing loop. Listing opens no
                    // port, so the connected dots stay live while Settings is up.
                    VocoderStickList()
                    Label(
                        "astar opens only trusted sticks. A xombe stick is trusted when you "
                            + "plug it in; any other stick waits for Use This Stick. They stay "
                            + "on this Mac and are never included in an exported config.",
                        systemImage: "lock.shield"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                // The scroll target for "Open Hardware Settings…". On the row,
                // not the Section: a List scrolls to rows.
                .id(SettingsAnchor.hardware)
                .listRowSeparator(.hidden)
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
                        Text("No vocoder sticks found")
                            .font(.callout.weight(.medium))
                        Text(
                            "Plug in a vocoder stick; astar finds it here. System Fusion, NXDN and DMR need one "
                                + "(DVstick 30, DVstick 33, ThumbDV or a xombe stick), and so does D-Star "
                                + "unless it uses the software vocoder."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 8) {
                    // No stick yet: D-Star has another way in, one click away.
                    if vocoders.softwareVocoderCompiled, vocoders.dstarVocoder == .dongle {
                        Button("Use Software for D-Star") {
                            vocoders.setDStarVocoder(.software)
                        }
                        .controlSize(.small)
                        .help("D-Star runs its voice on this Mac; no stick needed for it")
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
