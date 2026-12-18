// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AppKit
    import AstarCore
    import SwiftUI

    /// Step 2: how you will listen and talk. This Mac's own microphone and
    /// speakers, a headset, or the AllScan UCI150, and the config already in
    /// use when there is one to keep. A level bar and **Play a sound** check
    /// the pick without a call. Continue saves it as an audio config through
    /// `SetupController`.
    ///
    /// Nothing here opens the UCI150's serial line: the "Plugged in" check is
    /// a USB listing, and the line opens only when Continue saves a UCI150
    /// choice confirmed with **This is my UCI150**.
    struct WizardSoundStep: View {
        @Bindable var model: SetupWizardModel
        @Environment(AudioDeviceMonitor.self) private var deviceMonitor

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                WizardStepHeader(
                    title: "How will you listen and talk?",
                    explanation:
                        "astar saves your choice as an audio setup. You can change it later "
                        + "in Settings.")

                if model.micAccess != .granted {
                    WizardMicrophoneAccessNote(model: model)
                }

                VStack(spacing: 0) {
                    builtInRow
                    Divider().padding(.leading, 34)
                    headsetRow
                    Divider().padding(.leading, 34)
                    uci150Row
                    if model.keepID != nil {
                        Divider().padding(.leading, 34)
                        keepRow
                    }
                }
                .background(
                    Color.secondary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                if model.micAccess == .granted {
                    // A new microphone starts with "works" unproven again.
                    WizardLevelBar(meters: model.session.meters)
                        .id(model.levelInputName)
                }
                toneControls
            }
            .onAppear {
                model.refreshSoundChecks()
                model.fillDeviceGuesses(inputs: inputs, outputs: outputs)
                model.holdLevel()
            }
            .onDisappear {
                model.releaseLevel()
                model.stopTestTone()
            }
            .onChange(of: model.levelKey) { _ in model.holdLevel() }
            .onChange(of: deviceMonitor.inputs) { _ in
                model.fillDeviceGuesses(inputs: inputs, outputs: outputs)
            }
            // Coming back from System Settings: microphone access may have
            // changed, and a UCI150 may have been plugged in.
            .onReceive(
                NotificationCenter.default.publisher(
                    for: NSApplication.didBecomeActiveNotification)
            ) { _ in model.refreshSoundChecks() }
        }

        private var inputs: [String] { AudioDeviceList.selectable(from: deviceMonitor.inputs) }
        private var outputs: [String] { AudioDeviceList.selectable(from: deviceMonitor.outputs) }

        // MARK: - The choices

        private var builtInRow: some View {
            WizardChoiceRow(
                title: "This Mac’s microphone and speakers",
                detail: model.builtInAvailable
                    ? "astar won’t listen while it plays, so the speakers can’t feed back "
                        + "into the microphone."
                    : "This Mac has no microphone of its own.",
                isSelected: model.soundKind == .builtIn,
                isEnabled: model.builtInAvailable
            ) { model.soundKind = .builtIn }
        }

        private var headsetRow: some View {
            WizardChoiceRow(
                title: "A headset",
                detail: "A USB or Bluetooth headset, or other microphone and speakers.",
                isSelected: model.soundKind == .headset, isEnabled: true
            ) {
                model.soundKind = .headset
            } extra: {
                if model.soundKind == .headset {
                    WizardDevicePickers(
                        input: Binding(
                            get: { model.headsetInput },
                            set: { model.setHeadsetInput($0, outputs: outputs) }),
                        output: $model.headsetOutput, inputs: inputs, outputs: outputs)
                }
            }
        }

        private var uci150Row: some View {
            WizardChoiceRow(
                title: SoundStep.uci150Name,
                detail: "A radio interface that connects astar to your own radio.",
                isSelected: model.soundKind == .uci150,
                isEnabled: model.uci150Detected,
                badge: model.uci150Detected ? .pluggedIn : .notFound
            ) {
                model.soundKind = .uci150
            } extra: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 14) {
                        Link("What it looks like", destination: AboutLinks.uci150ProductURL)
                        if !model.uci150Detected {
                            Link("Where to get one", destination: AboutLinks.uci150ProductURL)
                        }
                    }
                    .font(.callout)
                    .help(AboutLinks.uci150ProductURL.absoluteString)
                    if model.soundKind == .uci150 && model.uci150Detected {
                        uci150Details
                    }
                }
            }
        }

        @ViewBuilder
        private var uci150Details: some View {
            Text(
                "macOS calls its sound card “\(SoundStep.uci150AudioName)”, and so do some "
                    + "radios. Talk into the radio’s microphone and check the level bar moves."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            WizardDevicePickers(
                input: Binding(
                    get: { model.uciInput },
                    set: { model.setUCIInput($0, outputs: outputs) }),
                output: $model.uciOutput, inputs: inputs, outputs: outputs)
            if model.uci150Confirmed {
                Label(
                    "Confirmed. Continue saves it and turns on its push-to-talk.",
                    systemImage: "checkmark.circle.fill"
                )
                .font(.caption)
                .foregroundStyle(.wizardGood)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                Button("This is my UCI150") { model.confirmUCI150() }
                    .controlSize(.small)
                    .help(
                        "The USB check can’t tell a UCI150 from a radio programming cable. "
                            + "astar uses it only once you confirm.")
            }
        }

        private var keepRow: some View {
            WizardChoiceRow(
                title: "Keep “\(model.keptSetup?.name ?? SystemDefaultSetup.name)”",
                detail: "The audio setup you use now stays exactly as it is.",
                isSelected: model.soundKind == .keep, isEnabled: true
            ) { model.soundKind = .keep }
        }

        // MARK: - Play a sound

        @ViewBuilder
        private var toneControls: some View {
            if model.soundDraft.offersTestTone {
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        model.playTestTone()
                    } label: {
                        Label("Play a sound", systemImage: "speaker.wave.2")
                    }
                    .controlSize(.small)
                    .help("A short, quiet tone on the speakers you chose")
                    if model.toneFailed {
                        Text("Couldn’t play on those speakers. Check they are plugged in.")
                            .font(.caption)
                            .foregroundStyle(.wizardWarn)
                    }
                }
            } else if model.soundDraft.headsetOutputLooksLikeRadio {
                Text(
                    "No test sound for this speaker: it looks like a radio interface, "
                        + "so its output goes to your radio, which could send it on the air."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            } else if model.soundKind == .uci150 {
                Text(
                    "No test sound for the UCI150: its speaker output goes to your radio, "
                        + "which could send it on the air."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Pieces

    /// Why astar needs the microphone, before macOS asks; or, once refused,
    /// the way to System Settings.
    private struct WizardMicrophoneAccessNote: View {
        let model: SetupWizardModel

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(text)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: model.micAccess == .refused ? "mic.slash" : "mic")
                        .foregroundStyle(model.micAccess == .refused ? .orange : .accentColor)
                }
                .font(.callout)
                if model.micAccess == .refused {
                    Button("Open System Settings") {
                        NSWorkspace.shared.open(MicrophoneAccess.privacyURL)
                    }
                    .controlSize(.small)
                } else {
                    Button("Allow the Microphone") { model.askForMicrophone() }
                        .controlSize(.small)
                        .help("macOS asks you once")
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                (model.micAccess == .refused ? Color.orange : Color.accentColor).opacity(0.08),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }

        private var text: String {
            model.micAccess == .refused
                ? "macOS isn’t letting astar use the microphone, so you can listen but not "
                    + "talk. Turn on astar under Privacy & Security, Microphone."
                : "astar needs the microphone to send your voice. It listens only while you "
                    + "talk or test. macOS will ask you once."
        }
    }

    /// What a choice row shows at its trailing edge.
    enum WizardChoiceBadge {
        case pluggedIn, notFound
    }

    /// One radio-button row: a title, one line under it, and room for the
    /// pickers or links that belong to it.
    struct WizardChoiceRow<Extra: View>: View {
        let title: String
        let detail: String
        let isSelected: Bool
        let isEnabled: Bool
        var badge: WizardChoiceBadge?
        let select: () -> Void
        @ViewBuilder var extra: () -> Extra

        init(
            title: String, detail: String, isSelected: Bool, isEnabled: Bool,
            badge: WizardChoiceBadge? = nil, select: @escaping () -> Void,
            @ViewBuilder extra: @escaping () -> Extra = { EmptyView() }
        ) {
            self.title = title
            self.detail = detail
            self.isSelected = isSelected
            self.isEnabled = isEnabled
            self.badge = badge
            self.select = select
            self.extra = extra
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                Button(action: select) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                            .font(.body)
                            .frame(width: 16)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(title).font(.body.weight(.medium))
                                Spacer(minLength: 4)
                                if let badge { badgeView(badge) }
                            }
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled)
                .opacity(isEnabled ? 1 : 0.55)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                extra()
                    .padding(.leading, 26)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
        }

        @ViewBuilder
        private func badgeView(_ badge: WizardChoiceBadge) -> some View {
            switch badge {
            case .pluggedIn:
                Label("Plugged in", systemImage: "checkmark.circle.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.caption)
                    .foregroundStyle(.wizardGood)
            case .notFound:
                Text("Not found")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// A microphone and a speaker picker, one under the other so they fit
    /// at 310 points.
    private struct WizardDevicePickers: View {
        @Binding var input: String
        @Binding var output: String
        let inputs: [String]
        let outputs: [String]

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                row("Microphone", selection: $input, names: inputs)
                row("Speaker", selection: $output, names: outputs)
            }
            .controlSize(.small)
        }

        private func row(_ label: String, selection: Binding<String>, names: [String])
            -> some View
        {
            HStack(spacing: 8) {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .leading)
                Picker(label, selection: selection) {
                    if selection.wrappedValue.isEmpty { Text("Choose…").tag("") }
                    ForEach(names, id: \.self) { Text($0).tag($0) }
                    // A saved name that is not plugged in still shows.
                    if !selection.wrappedValue.isEmpty && !names.contains(selection.wrappedValue) {
                        Text("\(selection.wrappedValue) (not connected)")
                            .tag(selection.wrappedValue)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// "Say something": the microphone's live level, with a line that says
    /// the microphone works once it has heard something.
    private struct WizardLevelBar: View {
        let meters: CallMeters
        @State private var heard = false

        /// A peak above this is a voice, not the room.
        private static let heardDB: Float = -40
        private static let floorDB: Float = -60

        var body: some View {
            let level = meters.inputDB
            let works = heard || level > Self.heardDB
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Say something")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.quaternary)
                            Capsule()
                                .fill(Color.green.opacity(0.85))
                                .frame(width: fraction(level) * geo.size.width)
                        }
                    }
                    .frame(height: 7)
                }
                Text(works ? "Microphone works" : "The bar moves when you speak.")
                    .font(.caption)
                    .foregroundStyle(works ? Color.wizardGood : Color.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Microphone level")
            .accessibilityValue(works ? "Microphone works" : "No sound yet")
            .onChange(of: meters.inputDB) { db in
                if db > Self.heardDB { heard = true }
            }
        }

        private func fraction(_ db: Float) -> CGFloat {
            CGFloat(max(0, min(1, (db - Self.floorDB) / -Self.floorDB)))
        }
    }
#endif
