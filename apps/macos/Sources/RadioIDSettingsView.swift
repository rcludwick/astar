// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import SwiftUI

    /// The "RadioID database" section of Settings: one switch that downloads
    /// RadioID.net's DMR and NXDN user lists to this Mac, how often to check,
    /// what is downloaded, and a way to delete it again.
    ///
    /// The non-commercial notice sits beside the switch whether or not it is on,
    /// so it is read before the first download rather than after. A failed
    /// sync is a quiet line here, never a modal: the last good copy stays.
    struct RadioIDSettingsView: View {
        @Environment(RadioIDSync.self) private var radioID
        @State private var confirmRemove = false

        var body: some View {
            SettingsSection(.radioid) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Sync RadioID database", isOn: enabled)
                    notice
                    if radioID.settings.syncEnabled {
                        Picker("Check for updates", selection: interval) {
                            ForEach(RadioIDInterval.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.menu)
                    }
                    if radioID.settings.syncEnabled || hasData {
                        status
                    }
                    if let outcome = radioID.lastOutcome {
                        Text(outcome)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if let error = radioID.lastSyncError {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if hasData { removeButton }
                }
                .font(.callout)
                .listRowSeparator(.hidden)
            }
        }

        private var hasData: Bool { radioID.stats != .empty }

        private var enabled: Binding<Bool> {
            Binding(
                get: { radioID.settings.syncEnabled },
                set: { on in Task { await radioID.setSyncEnabled(on) } })
        }

        private var interval: Binding<RadioIDInterval> {
            Binding(get: { radioID.settings.interval }, set: { radioID.setInterval($0) })
        }

        private var notice: some View {
            Text(
                "RadioID.net's user lists are for non-commercial use only. When this is on, astar downloads them from RadioID.net straight to this Mac. It never bundles or shares them. [radioid.net](https://radioid.net)"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }

        private var status: some View {
            let now = Date()
            let wait = RadioIDStatus.waitLine(until: radioID.nextManualSync, now: now)
            return VStack(alignment: .leading, spacing: 4) {
                Text(RadioIDStatus.countsLine(radioID.stats))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(RadioIDStatus.syncedLine(radioID.stats, now: now))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let wait {
                            Text(wait)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Spacer(minLength: 8)
                    syncButton
                }
            }
        }

        private var syncButton: some View {
            Button {
                Task { await radioID.syncNow() }
            } label: {
                if radioID.isSyncing {
                    ProgressView().controlSize(.small).frame(width: 40)
                } else {
                    Text("Sync Now")
                }
            }
            .controlSize(.small)
            .disabled(
                !radioID.settings.syncEnabled || radioID.isSyncing || radioID.isRemoving
                    || radioID.nextManualSync != nil
            )
            .accessibilityLabel("Sync Now")
            .accessibilityValue(radioID.isSyncing ? "syncing" : "")
        }

        private var removeButton: some View {
            Button("Remove Downloaded Data", role: .destructive) {
                confirmRemove = true
            }
            .controlSize(.small)
            .disabled(radioID.isSyncing || radioID.isRemoving)
            .confirmationDialog(
                radioID.settings.syncEnabled
                    ? "Remove the downloaded RadioID database? This also turns sync off, so it stays removed. Turning sync back on downloads it again."
                    : "Remove the downloaded RadioID database? Turning sync back on downloads it again.",
                isPresented: $confirmRemove, titleVisibility: .visible
            ) {
                Button("Remove Downloaded Data", role: .destructive) {
                    Task { await radioID.removeDownloadedData() }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
#endif
