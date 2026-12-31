// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import AstarStation
import SwiftUI

/// Step 3: how you will transmit, following the Sound step.
///
/// - The UCI150 keys from its own microphone button, so there is nothing
///   to choose: an indicator lights when astar sees the press.
/// - A config with its own serial line is named and left alone.
/// - Otherwise the on-screen button and Space always work, and one of the
///   Bluetooth buttons astar supports can be added. **Set up** saves it in
///   the config and starts the confirmation Settings uses; that is the
///   first moment astar asks macOS for Bluetooth.
///
/// No call is up while the wizard is open, so no press here can transmit,
/// and a button's PTT press dials nothing (`SetupPaneButtonRule`).
struct WizardPushToTalkStep: View {
    @Bindable var model: SetupWizardModel
    #if os(macOS)
        @Environment(SerialController.self) private var serial
    #endif
    @Environment(BluetoothPTTController.self) private var bluetooth
    @Environment(RemoteKeysController.self) private var remoteKeys
    @Environment(AudioDeviceMonitor.self) private var deviceMonitor
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            WizardStepHeader(
                title: "How will you transmit?",
                explanation:
                    "astar’s Talk button and the Space bar always work. You can add a "
                    + "button you hold to talk.")

            switch model.pttMode {
            case .uci150Indicator:
                uci150Indicator
            case .ownSerialLine(let title):
                ownSerialLine(title)
            case .choose(let bluetoothAllowed):
                if bluetoothAllowed { chooser } else { systemDefaultNote }
            }

            Label {
                Text(
                    "To talk hands-free, turn on VOX later in Quick settings on the "
                        + "dial card."
                )
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                AstarIconView(.waveform)
            }
            .font(.astar(.callout))
            .foregroundStyle(AstarTone.secondary)
        }
    }

    // MARK: - The UCI150

    #if os(macOS)
        private var uci150Indicator: some View {
            VStack(alignment: .leading, spacing: 8) {
                Text("The UCI150 transmits when you press the button on your microphone.")
                    .font(.astar(.callout))
                    .fixedSize(horizontal: false, vertical: true)
                WizardPressIndicator(
                    pressed: serial.keyDetected,
                    idle: "Press the button on your microphone",
                    detected: "astar sees the press")
                // A controller that can never open is the offscreen picture
                // environment; anywhere else an open that failed says why.
                if serial.canOpen, !serial.isActive, let error = serial.lastError {
                    Label(error, icon: .warningFill)
                        .font(.astar(.caption))
                        .foregroundStyle(AstarColor.warnText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    #else
        /// A phone has no UCI150, so the sound step never reaches this mode.
        private var uci150Indicator: some View { EmptyView() }
    #endif

    private func ownSerialLine(_ title: String) -> some View {
        WizardNoteBox(
            icon: .cable,
            text:
                "Your setup “\(model.pttTarget?.name ?? "")” keys through \(title). "
                + "It stays as it is. Settings can change it.")
    }

    // MARK: - System Default

    private var systemDefaultNote: some View {
        VStack(alignment: .leading, spacing: 8) {
            WizardNoteBox(
                icon: .info,
                text:
                    "A Bluetooth button is saved in an audio setup, and System Default "
                    + "can’t hold one. Choose how you listen on the Sound step to add one.")
            Button("Back to Sound") { model.back() }
                .astarButton(size: .small)
        }
    }

    // MARK: - Choosing a button

    private var chooser: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                WizardChoiceRow(
                    title: "No extra button",
                    detail: "Use the Talk button or hold Space.",
                    isSelected: model.pttButtonDraft == nil, isEnabled: true
                ) { model.pttButtonDraft = nil }
                ForEach(model.bluetoothButtons, id: \.id) { device in
                    Divider().padding(.leading, 34)
                    WizardChoiceRow(
                        title: device.displayName,
                        detail: "A Bluetooth button you hold to talk.",
                        isSelected: model.pttButtonDraft == device.id, isEnabled: true
                    ) { model.pttButtonDraft = device.id }
                }
            }
            .background(
                AstarColor.card,
                in: RoundedRectangle(cornerRadius: AstarRadius.card, style: .continuous))

            if model.pttChangesUserConfig {
                Label(
                    "This changes your setup “\(model.pttTarget?.name ?? "")”.",
                    icon: .noticeCircle
                )
                .font(.astar(.callout))
                .foregroundStyle(AstarColor.warnText)
                .fixedSize(horizontal: false, vertical: true)
            }

            if let id = model.pttButtonDraft, let device = BLEButtonDevices.device(id: id) {
                if PlatformCapabilities.remoteKeys,
                    PushToTalkStep.needsInputMonitoringExplanation(deviceID: id)
                {
                    inputMonitoringNote(device)
                }
                if model.pttDraftIsSaved, let target = model.pttTarget {
                    BluetoothPTTConfigSection(
                        setup: target, isActive: true,
                        inputs: deviceMonitor.inputs, outputs: deviceMonitor.outputs,
                        setUpRefusal: nil,
                        onUseAudio: { input, output in
                            model.setups.setActiveDevices(input: input, output: output)
                            _ = try? model.session.selectDevices(input: input, output: output)
                        },
                        onSetUp: { bluetooth.beginSetup() })
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Button("Set up the \(device.namePrefix)") {
                            model.setUpPickedButton()
                        }
                        .astarButton(size: .small)
                        Text(
                            "astar asks \(DeviceWords.system) for Bluetooth when you press Set up, then "
                                + "asks you to press the button once."
                        )
                        .font(.astar(.caption))
                        .foregroundStyle(AstarTone.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    /// The M600's extra keys need Input Monitoring. This says why before
    /// macOS asks, and the ask comes only from its button.
    @ViewBuilder
    private func inputMonitoringNote(_ device: BLEButtonDevice) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            WizardNoteBox(
                icon: .keyboard,
                text:
                    "The \(device.namePrefix)’s + and − keys change astar’s volume. To read "
                    + "them, macOS needs to allow astar Input Monitoring. astar reads only "
                    + "this button’s keys. While setup is open, only + and − work.")
            if model.pttDraftIsSaved {
                switch remoteKeys.access {
                case .granted:
                    Label("Input Monitoring is allowed.", icon: .success)
                        .font(.astar(.caption))
                        .foregroundStyle(AstarColor.goodText)
                case .denied:
                    Button("Open System Settings") {
                        if let url = URL(string: BluetoothPTTSettingsText.remoteKeysLink.url) {
                            openURL(url)
                        }
                    }
                    .astarButton(size: .small)
                case .unknown:
                    Button("Allow Input Monitoring") { remoteKeys.askForAccess() }
                        .astarButton(size: .small)
                        .help("macOS asks you once")
                }
            }
        }
    }
}

// MARK: - Pieces

/// A light that comes on while a push-to-talk press is seen.
private struct WizardPressIndicator: View {
    let pressed: Bool
    let idle: String
    let detected: String

    var body: some View {
        HStack(spacing: 10) {
            AstarIconView(pressed ? .radioWaves : .circleDashed)
                .font(.astar(.title2))
                .foregroundStyle(pressed ? AstarColor.goodText : AstarColor.secondary)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(pressed ? detected : idle)
                    .font(.astar(.body, .medium))
                    .foregroundStyle(pressed ? AstarColor.goodText : AstarColor.primary)
                Text("No call is up, so nothing goes on the air.")
                    .font(.astar(.caption))
                    .foregroundStyle(AstarTone.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (pressed ? AstarColor.good : AstarColor.secondary).opacity(0.08),
            in: RoundedRectangle(cornerRadius: AstarRadius.card, style: .continuous)
        )
        .accessibilityElement(children: .combine)
        .onChange(of: pressed) { now in
            if now { AccessibilityAnnouncer.post(detected, priority: .medium) }
        }
    }
}

/// A short note in a tinted box.
private struct WizardNoteBox: View {
    let icon: AstarIcon
    let text: String

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            AstarIconView(icon).foregroundStyle(AstarTone.secondary)
        }
        .font(.astar(.callout))
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            AstarColor.card,
            in: RoundedRectangle(cornerRadius: AstarRadius.card, style: .continuous))
    }
}
