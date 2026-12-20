// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import AstarStation
    import SwiftUI

    /// Settings → **Vocoders**: which vocoder each mode uses.
    ///
    /// D-Star may use the software vocoder instead of a stick; System Fusion,
    /// NXDN and DMR are dongle-only, and P25 is software-only; the pane says
    /// why for each. The sticks themselves, and adding one, live in Settings →
    /// Hardware (`HardwareSettingsView`).
    struct VocoderSettingsView: View {
        @Environment(VocoderSettings.self) private var vocoders

        var body: some View {
            SettingsSection(.vocoders) {
                VStack(alignment: .leading, spacing: 8) {
                    VocoderModesView()
                    Label(
                        "Sticks are listed, added and chosen in Settings → Hardware.",
                        systemImage: "cpu"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                // The scroll target for links about the software choice.
                // On the row, not the Section: a List scrolls to rows.
                .id(SettingsAnchor.vocoders)
                .listRowSeparator(.hidden)
                // Listing is enumeration only — no port is opened — so it is
                // safe to keep the "Dongle found" lines live.
                .task {
                    while !Task.isCancelled {
                        vocoders.refresh()
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                    }
                }
            }
        }
    }

    /// Which vocoder each mode uses. D-Star: a picker, Dongle (the default) or
    /// Software. The others: "Dongle only", with the patent that keeps them so.
    private struct VocoderModesView: View {
        @Environment(VocoderSettings.self) private var vocoders
        @Environment(CallSession.self) private var session

        private var p25Choice: Binding<P25Vocoder> {
            Binding(
                get: { vocoders.p25Vocoder },
                set: { vocoders.setP25Vocoder($0) })
        }

        private var dstarChoice: Binding<DStarVocoder> {
            Binding(
                get: { vocoders.dstarVocoder },
                set: { vocoders.setDStarVocoder($0) })
        }

        private var m17Choice: Binding<M17Vocoder> {
            Binding(
                get: { vocoders.m17Vocoder },
                set: { vocoders.setM17Vocoder($0) })
        }

        private var dstarPickerOptions: [DStarVocoder] {
            vocoders.vocalsChosenButMissing
                ? vocoders.dstarOptions + [.vocals] : vocoders.dstarOptions
        }

        @ViewBuilder
        private func dstarLabel(_ option: DStarVocoder) -> some View {
            switch option {
            case .dongle:
                Text("Dongle (default)").tag(option)
            case .software:
                Text("Software (Bruce Perens’ implementation)")
                    .tag(option)
                    .disabled(!vocoders.softwareVocoderCompiled)
            case .vocals:
                Text(VocoderModeRow.vocalsLabel)
                    .tag(option)
                    .disabled(!vocoders.vocalsCompiled)
            }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(VocoderModeRow.dstar.title)
                        .font(.callout)
                        .lineLimit(1)
                        .fixedSize()
                    Spacer(minLength: 8)
                    Picker("D-Star vocoder", selection: dstarChoice) {
                        // A stored vocals in a build without it stays listed,
                        // disabled, so the picker shows what is stored.
                        ForEach(dstarPickerOptions, id: \.self) { option in
                            dstarLabel(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .help("Which vocoder D-Star uses")
                }
                dstarCaption

                let dongleFound = vocoders.trustedStickConnected
                ForEach([VocoderModeRow.ysf, .nxdn, .dmr]) { row in
                    HStack(spacing: 10) {
                        Text(row.title)
                            .font(.callout)
                        Spacer(minLength: 8)
                        if dongleFound {
                            Label {
                                Text("Dongle found")
                            } icon: {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            }
                            .labelStyle(.titleAndIcon)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        } else {
                            Label("Dongle only", systemImage: "lock")
                                .labelStyle(.titleAndIcon)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(
                        row.title + ": " + (dongleFound ? "dongle found" : "dongle only"))
                }
                Text(VocoderModeRow.ambePlus2Reason)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                p25Row

                m17Row
            }
        }

        /// M17: astar's own Codec 2 (the default) or the LGPL reference. The
        /// reference is greyed out where it cannot be opened; a saved choice of
        /// it stays listed, with the reason, so nothing switches silently.
        @ViewBuilder
        private var m17Row: some View {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(VocoderModeRow.m17Title)
                    .font(.callout)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 8)
                Picker("M17 vocoder", selection: m17Choice) {
                    Text(VocoderModeRow.m17AstarLabel).tag(M17Vocoder.astar)
                    Text(VocoderModeRow.m17ReferenceLabel)
                        .tag(M17Vocoder.codec2)
                        .disabled(!vocoders.m17ReferenceAvailable)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .help("Which Codec 2 M17 uses")
            }
            .padding(.top, 4)
            if vocoders.m17ChosenButMissing {
                Label(
                    "The Codec 2 reference is chosen, but \(VocoderModeRow.m17ReferenceMissing) "
                        + "M17 is hidden from the network list until you choose astar Codec 2.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            } else if !vocoders.m17ReferenceAvailable {
                Text(VocoderModeRow.m17ReferenceMissing.capitalizedFirst)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(VocoderModeRow.m17Caption)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        /// P25: no picker, because there is nothing to choose — IMBE runs on
        /// this Mac and no supported stick can do it. Same row shape as the
        /// dongle-only modes above, with `cpu` where they show a lock.
        @ViewBuilder
        private var p25Row: some View {
            if vocoders.p25ShowsPicker { p25PickerRow } else { p25FixedRow }
        }

        /// A vocals build: OP25 or vocals, with the engine's fallback notice
        /// under it when the chosen vocoder could not be used.
        @ViewBuilder
        private var p25PickerRow: some View {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(VocoderModeRow.p25Title)
                    .font(.callout)
                Spacer(minLength: 8)
                Picker("P25 vocoder", selection: p25Choice) {
                    ForEach(vocoders.p25Options, id: \.self) { option in
                        Text(
                            option == .op25
                                ? VocoderModeRow.p25Op25Label : VocoderModeRow.vocalsLabel
                        )
                        .tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .help("Which vocoder P25 uses")
            }
            .padding(.top, 4)
            if vocoders.p25Vocoder == .vocals {
                Text(VocoderModeRow.vocalsCaption)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            p25NoticeLabel
        }

        @ViewBuilder
        private var p25FixedRow: some View {
            let label =
                vocoders.p25Compiled
                ? VocoderModeRow.p25Software : VocoderModeRow.p25NotInBuildLabel
            HStack(spacing: 10) {
                Text(VocoderModeRow.p25Title)
                    .font(.callout)
                Spacer(minLength: 8)
                Label(label, systemImage: vocoders.p25Compiled ? "cpu" : "slash.circle")
                    .labelStyle(.titleAndIcon)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 4)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(VocoderModeRow.p25Title): \(label)")
            if !vocoders.p25Compiled {
                Text(VocoderModeRow.p25NotInBuild)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if vocoders.p25ChosenButMissing {
                // A vocals choice saved by a build that had it: this build
                // cannot honour it, and the fixed row has no picker to clear it.
                Button("Use OP25 IMBE") { vocoders.setP25Vocoder(.op25) }
                    .controlSize(.small)
                    .help("P25 uses OP25's IMBE again; the vocals choice is cleared")
            }
            p25NoticeLabel
        }

        @ViewBuilder
        private var p25NoticeLabel: some View {
            if let notice = session.p25VocoderNotice {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        @ViewBuilder
        private var dstarCaption: some View {
            if vocoders.vocalsChosenButMissing {
                Label(
                    "vocals is chosen, but this build of astar doesn’t include it. "
                        + "D-Star won’t use it until you choose another vocoder.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            } else if vocoders.dstarVocoder == .vocals {
                Text(VocoderModeRow.vocalsCaption + " It runs on this Mac; no stick is needed.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if vocoders.softwareChosenButMissing {
                Label(
                    "Software is chosen, but \(VocoderModeRow.softwareNotInBuild.lowercasedFirst) "
                        + "D-Star won’t connect until you choose the dongle.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            } else if !vocoders.softwareVocoderCompiled {
                Text(VocoderModeRow.softwareNotInBuild + " D-Star uses a vocoder stick.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if vocoders.dstarVocoder == .software {
                Text("D-Star runs its voice on this Mac. No vocoder stick is needed for it.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    extension String {
        /// "This build…" → "this build…", for a sentence spliced mid-line.
        fileprivate var capitalizedFirst: String {
            prefix(1).uppercased() + dropFirst()
        }
        fileprivate var lowercasedFirst: String {
            prefix(1).lowercased() + dropFirst()
        }
    }

    /// One trusted stick: connected dot, model, serial, where it is or when it
    /// was last seen, and Remove.
    struct TrustedVocoderRow: View {
        let stick: TrustedVocoder
        let connected: Bool
        let port: String?
        /// Remove, or `nil` where removing is not offered (the setup
        /// wizard, which removes nothing).
        let remove: (() -> Void)?
        /// The engine's line for this stick, where the screen has one: its
        /// kind label, and whether it is the stick tried first.
        var report: VocoderStickRow?

        private var title: String { report?.label ?? stick.displayName }
        private var isXombe: Bool {
            report?.kind.flatMap(VocoderStickKind.init(engineName:))?.isXombe
                ?? (stick.model ?? "").lowercased().contains("xombe")
        }

        var body: some View {
            HStack(alignment: .center, spacing: 10) {
                Circle()
                    .fill(connected ? Color.green : Color.secondary.opacity(0.35))
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.callout)
                            .lineLimit(1)
                        if let channels = stick.channelSummary {
                            Text(channels)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.12), in: Capsule())
                                .help("A DVstick 33 has three vocoder channels. A call uses one of them.")
                        }
                        if report?.active == true {
                            Text("In use")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(
                                    Color.accentColor.opacity(0.14), in: Capsule())
                        }
                    }
                    HStack(spacing: 6) {
                        Text(stick.serial)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        if let prodid = stick.prodid {
                            Text(prodid)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Text(whereabouts)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if isXombe {
                        Text(
                            "Runs AMBE and AMBE+2 in its own firmware. Check the patent "
                                + "note on the Vocoders page."
                        )
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if let remove {
                    Button(role: .destructive, action: remove) {
                        Image(systemName: "trash").foregroundStyle(.red)
                    }
                    .buttonStyle(.borderless)
                    .help("Remove this vocoder. astar will no longer open it.")
                    .accessibilityLabel("Remove \(stick.displayName) \(stick.serial)")
                }
            }
            .padding(8)
            .background(
                Color.secondary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contextMenu {
                if let remove { Button("Remove", role: .destructive, action: remove) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(
                "\(title), "
                    + (stick.channelSummary.map { "\($0), " } ?? "")
                    + "serial \(stick.serial), "
                    + (connected ? "connected" : "not connected")
                    + (report?.active == true ? ", in use" : ""))
        }

        private var whereabouts: String {
            if connected {
                return port.map { "Connected · \($0)" } ?? "Connected"
            }
            guard let seen = stick.lastSeen else { return "Not plugged in" }
            let f = RelativeDateTimeFormatter()
            f.unitsStyle = .full
            return "Not plugged in · last seen \(f.localizedString(for: seen, relativeTo: Date()))"
        }
    }

    /// A listing that finds nothing and an enroller that never opens anything
    /// — for previews, which must not touch hardware.
    struct NoVocoderEnroller: VocoderEnrolling {
        func candidates() -> [VocoderCandidate] { [] }
        func enrol(serial: String) throws -> VocoderEnrolment {
            VocoderEnrolment(
                result: .notCompiled, serial: serial, port: nil, prodid: nil, model: nil,
                message: "Previews never open a device.")
        }
    }
#endif
