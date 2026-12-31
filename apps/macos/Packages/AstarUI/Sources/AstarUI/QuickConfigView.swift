// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// The "simple config" shared by the main call window and the top of Settings:
/// choose a Setup, pick input/output devices, and set output volume + mic gain.
///
/// Rendered in a *fixed* position on the main page (under the status row, above
/// the dial/PTT region), so it never shifts when a call connects. The same view
/// sits at the top of Settings; the complex config (create/edit Setups, full
/// duplex, credentials, serial) lives below it there. Callers supply padding.
struct QuickConfigView: View {
    @Environment(CallSession.self) private var session
    @Environment(SetupController.self) private var setups
    @Environment(MicAnalyzerController.self) private var micAnalyzer
    // Reactive device list (CoreAudio hotplug-backed). Reading it is instant —
    // no enumeration on appear — which is what keeps the reveal smooth, and the
    // pickers update live when hardware changes.
    @Environment(AudioDeviceMonitor.self) private var deviceMonitor

    /// The network selected in the dial picker (astar-5d8e) — passed in by
    /// the caller rather than read from `@AppStorage` here, since the
    /// picker's persisted key is `MainPanel`'s concern, not this view's.
    /// Combined with `session.activeCallNetwork` in `m17Context` so the
    /// M17 override stays bound while a call is live even if the picker
    /// itself later moves (defensive; the two are expected to track).
    let networkContext: Network

    /// Whether the five TX-processing controls below (noise reduction,
    /// voice compression, its strength, and TX trim) bind to the M17
    /// override set instead of the shared `AudioSettings` — whenever M17
    /// is the network in play, selected or actively connected (astar-5d8e:
    /// Rob's AllStar-tuned chain fed Codec 2 a quiet, pre-processed signal
    /// and produced a "transmitting from inside a box" echo — M17 gets its
    /// own field-tuned defaults, edited here without disturbing AllStar's).
    private var m17Context: Bool {
        networkContext == .m17 || session.activeCallNetwork == .m17
    }

    @State private var selectedInput: String?
    @State private var selectedOutput: String?
    @State private var inputGain: Double = 0.90
    @State private var outputGain: Double = 1.0
    /// The speaker monitor's device (`nil` = Off) and volume.
    @State private var selectedMonitor: String?
    @State private var monitorGain: Double = 1.0
    /// Set when a change of Out cleared the monitor, because Out became
    /// the monitor's own device; cleared when a monitor is chosen again.
    @State private var monitorTurnedOff = false
    @State private var deviceError: String?
    /// True while a VOX "Test" is running: the mic monitor is held open and the
    /// Audio Level bar streams the live mic magnitude. Toggled by the Test button;
    /// also released on disappear so the mic is never left open.
    @State private var testing = false

    private let store = UserDefaultsAudioSettingsStore()
    // Wide enough for the longest label ("Hang Timeout" / "Audio Level") so the
    // VOX / Audio Level / Hang Timeout rows stay aligned with the other quick
    // settings without truncating.
    #if os(macOS)
        @ScaledMetric(relativeTo: .callout) private var labelWidth = AstarSpace.labelWidth
        /// Between the rows of a card, and what sets a group of them apart.
        private static let rowGap = AstarSpace.rowGap
        private static let extraGap: CGFloat = 8
    #else
        // "Hang Timeout" is wider here. The controls are as tall as a finger
        // needs, which is space enough between them.
        @ScaledMetric(relativeTo: .callout) private var labelWidth: CGFloat = 104
        private static let rowGap: CGFloat = 0
        private static let extraGap: CGFloat = 0
    #endif
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            setupRow

            // Duplex is a station behavior, not part of either audio
            // chain — it sits above both so the Mic → Speaker cards
            // read as one continuous input → output audio path.
            groupCard("Station") {
                switchRow(
                    "Full duplex",
                    isOn: Binding(
                        get: { session.fullDuplex }, set: { session.setFullDuplex($0) })
                )
                pttRow
            }

            // Input side: device on top, then rows following the TX
            // processing chain top-to-bottom: mic gain → mic profile
            // (feeds the noise reducer) → noise reduction → compression
            // → TX gain (final stage).
            // The "not recommended for M17" caption and "M17" badge
            // (astar-5d8e) were retired here (astar-unwarn): Rob's A/B
            // testing on the air found his AllStar-tuned compression
            // chain actually improved his M17 audio over the raw mic —
            // the per-network override mechanism below stays as-is.
            groupCard("Mic") {
                if deviceMonitor.choosesDevices {
                    devicePicker(
                        "In", devices: deviceMonitor.inputs, selection: $selectedInput,
                        readiness: deviceMonitor.inputReadiness
                    ) {
                        pairOutputToInput()
                        applyDevices()
                    }
                    // The input source caps wideband quality regardless of the
                    // negotiated codec (astar-17b8).
                    .help(
                        "Wideband (slin16) is only as wide as this source: radio and USB-CODEC "
                            + "interfaces such as the UCI150 pass about 300–3400 Hz no matter the "
                            + "codec. Use a direct microphone to send true wideband audio."
                    )
                    .padding(.bottom, Self.extraGap)
                } else {
                    PhoneDevicesCaption()
                        .padding(.bottom, Self.extraGap)
                }
                gainSlider(
                    "Mic Level", tint: AstarColor.transmit, range: 0...4, value: inputGainBinding
                ) {
                    gain in
                    if !m17Context {
                        try? session.setInputGain(Float(gain))
                        persistGains()
                    }
                }
                .padding(.bottom, Self.extraGap)
                micProfileRow
                    .padding(.bottom, Self.extraGap)
                switchRow("Noise reduction", isOn: noiseReductionBinding)
                    .padding(.bottom, denoiseSummary.isEmpty ? Self.extraGap / 2 : 0)
                // Strength, only where it does something. RNNoise has no
                // strength parameter of its own, so this is a
                // delay-compensated dry/wet mix — and there is no wet
                // path to mix against on the classical chain, so the
                // slider would be inert there. Showing an inert control
                // is worse than showing none.
                if noiseReductionOn && neuralIsLive {
                    SliderRow(
                        AstarSlider(
                            "Noise reduction strength", value: denoiseStrengthBinding, in: 0...1,
                            tint: AstarColor.processing,
                            spokenValue: AccessibilityValueFormatter.percent(
                                Double(session.denoiseStrength))),
                        readout: Text("\(Int((session.denoiseStrength * 100).rounded()))%"),
                        label: sublabel("Strength")
                    )
                    .padding(.bottom, Self.extraGap / 2)
                }
                // Which chain is actually running. Shown only while a mic
                // lane is open, because until then there is nothing to
                // report and a permanent "not capturing" would be noise.
                //
                // It earns its place: the neural stage needs a 48 kHz
                // capture device, and one that cannot offer 48 kHz falls
                // back to the classical chain silently. Without this, a
                // mic that sounds unlike everyone else's is
                // indistinguishable from a bug — and astar installs no
                // log subscriber, so there is nowhere else to look.
                if !denoiseSummary.isEmpty {
                    HStack(spacing: 4) {
                        Text(denoiseSummary)
                            .font(.astar(.caption))
                            .foregroundStyle(AstarTone.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.bottom, 4)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Noise reduction in use")
                    .accessibilityValue(denoiseSummary)
                }
                switchRow("Voice compression", isOn: compressionBinding)
                if compressionOn {
                    SliderRow(
                        AstarSlider(
                            "Strength", value: compressionLevelBinding, in: 0...1,
                            tint: AstarColor.processing,
                            spokenValue: AccessibilityValueFormatter.percent(
                                Double(compressionLevel))),
                        readout: Text("\(Int((compressionLevel * 100).rounded()))%"),
                        label: sublabel("Strength"))
                }
                // TX Gain (internally txTrim): the always-on final TX
                // gain stage, applied after compression (100% = unity).
                SliderRow(
                    AstarSlider(
                        "TX Gain", value: txTrimBinding, in: 0...4, tint: AstarColor.transmit,
                        spokenValue: AccessibilityValueFormatter.percent(Double(txTrim))),
                    readout: Text("\(Int((txTrim * 100).rounded()))%"), label: label("TX Gain")
                )
                .help(
                    "How loud you sound on the air — applied after compression. 100% = no change."
                )
                .padding(.top, Self.extraGap * 1.5)
            }

            // Output side: device on top, then volume, then RX
            // compression (automatic leveling of the received audio,
            // iax-a4e7) — mirroring how the mic chain's compression row
            // sits under its gain slider. Volume is 100%-400% (floored at
            // unity — no UI attenuation); the internal half-duplex mute
            // still writes 0 straight through the API, unaffected by this
            // floor.
            groupCard("Speaker") {
                if deviceMonitor.choosesDevices {
                    devicePicker(
                        "Out", devices: deviceMonitor.outputs, selection: $selectedOutput,
                        readiness: deviceMonitor.outputReadiness
                    ) {
                        applyDevices()
                    }
                }
                gainSlider("Vol", tint: AstarColor.receive, range: 1...4, value: $outputGain) {
                    try? session.setOutputGain(Float($0))
                    persistGains()
                }
                .padding(.bottom, Self.extraGap)
                // The speaker monitor: a listen-only copy of what goes to
                // Out, on a second device. Under Out and its volume, so
                // the two outputs read as a pair.
                monitorRow
                    .padding(.bottom, Self.extraGap)
                switchRow("RX compression", isOn: rxCompressionBinding)
                if session.rxCompression {
                    SliderRow(
                        AstarSlider(
                            "Strength", value: rxCompressionLevelBinding, in: 0...1,
                            tint: AstarColor.processing,
                            spokenValue: AccessibilityValueFormatter.percent(
                                Double(session.rxCompressionLevel))),
                        readout: Text("\(Int((session.rxCompressionLevel * 100).rounded()))%"),
                        label: sublabel("Strength"))
                }
                // The RX jitter buffer (iax-rxjb). It belongs on the
                // Speaker card because it is the last thing that happens
                // to received audio before it is played, and it is the
                // control you reach for when the channel sounds choppy —
                // the same complaint that sends people to Vol and RX
                // compression.
                switchRow("Jitter buffer", isOn: rxJitterBufferBinding)
                    .padding(.top, Self.extraGap)
                Text("Smooths out network timing. Deeper is steadier; shallower is quicker.")
                    .font(.astar(.caption))
                    .foregroundStyle(AstarTone.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                // The depth window, only where it does something. Green
                // like Vol — this is the speaker path — and rounded to
                // 10 ms in the bindings because the buffer schedules 20 ms
                // frames, so anything finer is below its own resolution.
                // Rounded there rather than stepped here: a stepped slider
                // draws a tick per step, and seventeen ticks in a narrow
                // window collapse into a dotted smear. Crossing
                // the two carries the other bound along (CallSession
                // repairs the window, mirroring the engine), so the
                // sliders can never show a range the engine refuses.
                if session.rxJitterBuffer {
                    SliderRow(
                        AstarSlider(
                            "Jitter buffer minimum depth", value: rxJitterMinBinding,
                            in: jitterRange, tint: AstarColor.receive,
                            spokenValue: AccessibilityValueFormatter.milliseconds(
                                Double(session.rxJitterMinMS))),
                        readout: Text("\(session.rxJitterMinMS) ms"), readoutWidth: 48,
                        label: sublabel("Min"))
                    SliderRow(
                        AstarSlider(
                            "Jitter buffer maximum depth", value: rxJitterMaxBinding,
                            in: jitterRange, tint: AstarColor.receive,
                            spokenValue: AccessibilityValueFormatter.milliseconds(
                                Double(session.rxJitterMaxMS))),
                        readout: Text("\(session.rxJitterMaxMS) ms"), readoutWidth: 48,
                        label: sublabel("Max"))
                }
            }

            groupCard("VOX") {
                switchRow(
                    "VOX (voice-activated)",
                    isOn: Binding(
                        get: { session.voxEnabled }, set: { session.setVoxEnabled($0) }))
                if session.voxEnabled {
                    voxCalibration
                }
            }

            if let s = selectedEditableSetup {
                Button {
                    setups.saveCurrentToSelected()
                } label: {
                    Text("Save changes to \(s.name)")
                        .frame(maxWidth: .infinity)
                }
                .astarButton(size: .small)
                .help(
                    "Store the current devices, volume, TX volume, mic gain, compression, noise reduction, and VOX in this config"
                )
            }
            if let err = deviceError ?? setups.lastError {
                Label(err, icon: .warningFill)
                    .font(.astar(.caption2))
                    .foregroundStyle(AstarColor.warnText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear {
            load()
            trackDeviceReadiness()
            session.refreshMonitorState()
        }
        .onDisappear { deviceMonitor.stopTrackingReadiness() }
        // Probing during a call would be waste: the engine holds the
        // devices, so the answer is both known and unchanging.
        .onChange(of: isInCall) { _ in trackDeviceReadiness() }
        .onChange(of: selectedInput) { _ in trackDeviceReadiness() }
        .onChange(of: selectedOutput) { _ in trackDeviceReadiness() }
        // A Setup applied elsewhere (right-click menu) swaps the devices — keep the
        // pickers in sync while this view is on screen. Every apply counts,
        // a re-apply of the selected config included; `onAppear` covers the
        // first read.
        .onChange(of: setups.selectionWrites) { _ in syncFromStore() }
    }

    /// A labeled rounded sub-card matching the saved-config cards, used to group
    /// the quick settings into Duplex / Mic / Speaker / VOX. An optional `tag`
    /// renders as a small accent capsule next to the title — for making it
    /// obvious which profile a card's controls are editing when it isn't the
    /// standing shared one. Unused for now (astar-5d8e's "M17" badge was
    /// retired here — astar-unwarn — but the capsule stays available for a
    /// future card that needs it).
    @ViewBuilder
    private func groupCard<C: View>(
        _ title: String, tag: String? = nil, @ViewBuilder _ content: () -> C
    )
        -> some View
    {
        VStack(alignment: .leading, spacing: Self.rowGap) {
            HStack(spacing: 6) {
                Text(title.uppercased())
                    .font(.astar(.caption2, .semibold))
                    .foregroundStyle(AstarTone.secondary)
                if let tag {
                    Text(tag)
                        .font(.astar(.caption2, .bold))
                        .foregroundStyle(AstarColor.onFill)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(AstarColor.accent, in: Capsule())
                }
            }
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            AstarColor.card,
            in: RoundedRectangle(cornerRadius: AstarRadius.card, style: .continuous))
    }

    /// A label + trailing switch, so every toggle aligns at the card's right edge
    /// (matching the sliders' value column) instead of floating after the label.
    private func switchRow(_ title: String, isOn: Binding<Bool>) -> some View {
        AstarSwitch(title, isOn: isOn).font(.astar(.callout))
    }

    // MARK: - Rows

    /// Mic profile picker: the built-in Default (no filter) plus every saved
    /// profile. Selecting applies live; "+" starts a new profile; trash
    /// deletes the selected profile.
    private var micProfileRow: some View {
        PickerButtonsRow(
            "Mic Profile",
            selection: Binding(
                get: { session.micProfileID },
                set: { session.setMicProfileSelection(id: $0) }),
            options: AstarOption.micProfiles(session.micProfiles)
        ) {
            label("Mic Profile")
        } buttons: {
            // It only ever created a new profile — Save never overwrites — so
            // "+" is the honest label for what this button already did.
            AddButton(help: "Add a mic profile") {
                micAnalyzer.startNew(input: selectedInput)
            }
            if let id = session.micProfileID {
                Button(role: .destructive) {
                    session.deleteMicProfile(id: id)
                } label: {
                    AstarIconView(.trash)
                }
                .astarIconButton(gap: AstarSpace.gutter)
                .help("Delete this mic profile")
                // astar-a9c3 F4: icon-only.
                .accessibilityLabel("Delete this mic profile")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.astar(.callout))
    }

    private var setupRow: some View {
        LabelledRow {
            label("Config")
        } control: {
            AstarPickerRow(
                "Config", selection: setupBinding,
                options: (setups.setups.isEmpty
                    ? [AstarOption(value: String?.none, title: "None")] : [])
                    + setups.setups.map { AstarOption(value: $0.id, title: $0.name) })
        }
    }

    /// The active config's PTT hardware: one PTT device per config, so
    /// serial and the button never key together. A choice saves straight
    /// to the config and applies live through `setActivePTTHardware`,
    /// like a device change — never through the "Save changes to …"
    /// button, which is for the tuning controls.
    @ViewBuilder
    private var pttRow: some View {
        let current = setups.selectedSetup
        let editable = PTTHardwarePickerModel.isEditable(current)
        let selection = PTTHardwarePickerModel.selection(for: current)
        let caption = PTTHardwarePickerModel.caption(for: current)
        LabelledRow(alignment: .firstTextBaseline) {
            label(PTTHardwarePickerModel.rowLabel)
        } control: {
            VStack(alignment: .leading, spacing: 3) {
                PTTHardwarePicker(
                    selection: selection, isEditable: editable, hint: caption
                ) { choice in
                    // Deferred until the list has closed for the same
                    // reason as `setupBinding`: opening serial for the
                    // UCI150 or Custom serial blocks the main thread and
                    // would freeze the closing mid-way.
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.applyDelay) {
                        setups.setActivePTTHardware(choice)
                    }
                }
                if let caption {
                    Text(caption)
                        .font(.astar(.caption2))
                        .foregroundStyle(AstarTone.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        // The picker's hint already says it to VoiceOver.
                        .accessibilityHidden(true)
                }
            }
        }
        if case .bluetooth = selection, editable {
            BluetoothPTTQuickStatus(
                inputs: deviceMonitor.inputs, outputs: deviceMonitor.outputs,
                audioLocked: isInCall
            ) { input, output in
                // Setting both pickers runs their own onChange, which is
                // the same path a hand pick takes: applyDevices selects
                // the devices, persists them and saves them to the config
                // through setActiveDevices.
                selectedOutput = output
                selectedInput = input
            }
            // Under the control, wherever `LabelledRow` puts that.
            .padding(
                .leading, textSize.isAccessibilitySize ? 0 : labelWidth + AstarSpace.gutter)
        }
    }

    /// Choosing a Setup applies it (serial + devices). Creating/editing Setups is
    /// in the Settings pane — this control only *picks* an existing one.
    ///
    /// Apply is deferred until the list has closed: serial open + engine
    /// `setDevices` briefly block the main thread (single-threaded by contract, so
    /// they can't move off it), and running them while the list is still closing
    /// would freeze it mid-way. Waiting that out keeps it smooth at the cost of a
    /// small delay before the rig actually switches.
    private static let applyDelay: TimeInterval = 0.3

    private var setupBinding: Binding<String?> {
        Binding(
            get: { setups.selectedID },
            set: { newID in
                guard let id = newID else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.applyDelay) {
                    setups.apply(id: id)
                }
            })
    }

    @ViewBuilder
    private func devicePicker(
        _ title: String, devices: [String],
        selection: Binding<String?>,
        readiness: DeviceReadiness?,
        onChange: @escaping () -> Void
    ) -> some View {
        let flagged = AudioDeviceList.isAmbiguous(selection.wrappedValue, in: devices)
        return VStack(alignment: .leading, spacing: 3) {
            LabelledRow {
                label(title)
            } control: {
                HStack(spacing: AstarSpace.gutter) {
                    AstarPickerRow(
                        title, selection: selection,
                        options: AstarOption.soundDevices(
                            devices, saved: selection.wrappedValue,
                            listed: deviceMonitor.hasListed),
                        // Red outline + triangle when the CHOSEN device is one of
                        // the ambiguous ones — the state that actually affects this
                        // rig, as opposed to a clash sitting unselected in the list.
                        outline: flagged ? AstarColor.bad : nil
                    )
                    // Locked during a call. The engine opened these devices at
                    // connect and holds them for its duration, so a change here
                    // would not take effect until the next call — a control
                    // that silently does nothing is worse than one that is
                    // visibly unavailable.
                    .disabled(isInCall)
                    .help(isInCall ? "Devices can't be changed during a call." : "")
                    .onChange(of: selection.wrappedValue) { _ in onChange() }
                    // One glyph, in this order. A device that cannot be opened
                    // is the more urgent problem than an ambiguous name — and
                    // both at once would be two triangles saying different
                    // things in the same six points of space.
                    if let readiness, readiness != .ready {
                        AstarIconView(.warningFill)
                            .foregroundStyle(AstarColor.bad)
                            .font(.astar(.caption))
                            .help(readiness.note(for: selection.wrappedValue) ?? "")
                            .accessibilityLabel(
                                readiness == .notFound ? "Device not connected" : "Device in use")
                    } else if flagged {
                        AmbiguousDeviceMark()
                    } else if readiness == .ready {
                        // The quiet half of the same signal: confirmation that
                        // the thing you are about to dial with is actually
                        // there. Only shown once a probe has answered, so it
                        // never claims readiness it has not checked.
                        AstarIconView(.success)
                            .foregroundStyle(AstarColor.good)
                            .font(.astar(.caption))
                            .help("Connected and available")
                            .accessibilityLabel("Device ready")
                    }
                }
            }
            // The fact, under the control it applies to. The how-to-fix
            // lives in the banner under the dial card, which has room.
            // Same precedence as the glyph above, and the same slot, so at
            // most one line ever appears here.
            if let note = readiness?.note(for: selection.wrappedValue) {
                Text(note)
                    .font(.astar(.caption2))
                    .foregroundStyle(AstarColor.warnText)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let note = AudioDeviceList.ambiguityNote(
                for: selection.wrappedValue, in: devices)
            {
                Text(note)
                    .font(.astar(.caption2))
                    .foregroundStyle(AstarColor.warnText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The Monitor row: "Off" first, then every output except Out's
    /// device, and a volume slider while a device is chosen. Unlike In
    /// and Out it stays live during a call: the engine opens and closes
    /// the monitor's stream on its own, without touching the call's.
    @ViewBuilder
    private var monitorRow: some View {
        let choices = AudioDeviceList.selectable(
            from: MonitorPickerModel.choices(
                outputs: deviceMonitor.outputs, currentOutput: selectedOutput))
        let unavailable = monitorUnavailableReason
        VStack(alignment: .leading, spacing: 3) {
            LabelledRow {
                label("Monitor")
            } control: {
                HStack(spacing: AstarSpace.gutter) {
                    AstarPickerRow(
                        "Monitor", selection: $selectedMonitor,
                        options: AstarOption.monitors(
                            choices, saved: selectedMonitor, listed: deviceMonitor.hasListed)
                    )
                    .onChange(of: selectedMonitor) { _ in applyMonitor() }
                    .help(Self.monitorHelp)
                    .accessibilityHint(Self.monitorHelp)
                    if selectedMonitor != nil && session.monitorMuted {
                        MonitorMutedTag()
                    }
                    if unavailable != nil {
                        AstarIconView(.warningFill)
                            .foregroundStyle(AstarColor.bad)
                            .font(.astar(.caption))
                            .help(unavailable ?? "")
                            .accessibilityLabel("Monitor unavailable")
                    }
                }
            }
            // One caption at most, in the same slot as Out's notes.
            if monitorTurnedOff {
                Text("Monitor turned off: it was the same device as the output.")
                    .font(.astar(.caption2))
                    .foregroundStyle(AstarTone.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let unavailable {
                Text("Monitor unavailable: \(unavailable)")
                    .font(.astar(.caption2))
                    .foregroundStyle(AstarColor.warnText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if selectedMonitor != nil {
            gainSlider(
                "Volume", tint: AstarColor.receive, range: 0...4, value: $monitorGain,
                subordinate: true, accessibilityLabel: "Monitor volume"
            ) {
                try? session.setMonitorGain(Float($0))
                persistGains()
            }
            .padding(.top, Self.extraGap / 2)
        }
    }

    private static let monitorHelp =
        "Plays a copy of what goes to Out on a second device, such as this \(DeviceWords.device)'s "
        + "speaker. Your own microphone is never in it."

    /// The reason the chosen monitor cannot play, or `nil`. Read from the
    /// state the meters' poll tick refreshes.
    private var monitorUnavailableReason: String? {
        guard selectedMonitor != nil, case .unavailable(let reason) = session.monitorState
        else { return nil }
        return reason
    }

    /// A gain slider with its percent readout. `subordinate` gives it the
    /// grey sub-row label (the Monitor's Volume under its picker), and
    /// `accessibilityLabel` names it when the visible title alone is
    /// ambiguous.
    private func gainSlider(
        _ title: String, tint: Color, range: ClosedRange<Double> = 0...2,
        value: Binding<Double>, subordinate: Bool = false,
        accessibilityLabel: String? = nil,
        apply: @escaping (Double) -> Void
    ) -> some View {
        SliderRow(
            AstarSlider(
                accessibilityLabel ?? title, value: value, in: range, tint: tint,
                spokenValue: AccessibilityValueFormatter.percent(value.wrappedValue)
            ) { editing in
                if !editing { apply(value.wrappedValue) }
            },
            readout: Text(value.wrappedValue, format: .percent.precision(.fractionLength(0))),
            label: subordinate ? sublabel(title) : label(title))
    }

    /// VOX trigger-level slider + a live "where's my voice vs. the threshold"
    /// meter. Tap **Test** to open the mic and watch the Audio Level bar cross the
    /// threshold mark as you talk; tap again to stop. The mic is held open only
    /// while a test is running (see `startTest`/`stopTest`), never otherwise.
    private var voxCalibration: some View {
        VStack(alignment: .leading, spacing: Self.rowGap / 2) {
            SliderRow(
                AstarSlider(
                    "VOX", value: voxThresholdBinding,
                    in: Double(
                        VoxThreshold.range.lowerBound)...Double(VoxThreshold.range.upperBound),
                    tint: AstarColor.warn,
                    spokenValue: AccessibilityValueFormatter.decibels(
                        Double(session.voxThresholdDBFS))),
                readout: Text("\(Int(session.voxThresholdDBFS)) dB"), readoutWidth: 48,
                label: sublabel("VOX"))
            // Live mic level row: "Audio Level" label + meter (aligned under the
            // slider track) + the current dBFS readout, matching the VOX/Hang rows.
            VoxLiveLevelRow(
                meters: session.meters, testing: testing,
                threshold: session.voxThresholdDBFS, label: sublabel("Audio Level"))
            // VOX hang time: how long PTT holds after the voice drops below the
            // threshold, so brief pauses don't drop the transmit.
            SliderRow(
                AstarSlider(
                    "Hang Timeout", value: voxHangtimeBinding, in: 100...1500, step: 50,
                    tint: AstarColor.warn,
                    spokenValue: AccessibilityValueFormatter.milliseconds(
                        Double(session.voxHangtimeMS))),
                readout: Text("\(session.voxHangtimeMS) ms"), readoutWidth: 48,
                label: sublabel("Hang Timeout"))
            testControl
        }
        // Safety: if the panel/Settings closes mid-test, release the mic so a
        // running test never leaves it held open.
        .onDisappear(perform: stopTest)
    }

    /// Start a VOX test: open the mic monitor so the Audio Level bar streams the
    /// live mic magnitude. Idempotent. Shares the lane with the Mic Analyzer via
    /// `CallSession`'s reference-counted monitor, so neither closing pulls the mic
    /// from the other.
    private func startTest() {
        guard !testing else { return }
        try? session.monitorRetain(input: selectedInput)
        testing = true
    }

    /// Stop the VOX test: release this view's hold on the mic monitor (balances
    /// `startTest`). The lane only actually closes once the Mic Analyzer has released
    /// too. Idempotent — safe to call on disappear even when not testing.
    private func stopTest() {
        guard testing else { return }
        try? session.monitorRelease()
        testing = false
    }

    /// Live VOX test: a toggle that opens the mic and streams the live level to the
    /// Audio Level bar (Test → Stop), then closes it. Watch the bar against the
    /// orange threshold marker to pick a level your voice clears but room noise
    /// doesn't.
    private var testControl: some View {
        AstarRowOrColumn(spacing: 8) {
            Button(testing ? "Stop" : "Test") {
                if testing { stopTest() } else { startTest() }
            }
            .astarButton(size: .small)
            if testing {
                Text("listening — watch the Audio Level bar")
                    .font(.astar(.caption)).foregroundStyle(AstarTone.secondary)
            }
            if !textSize.isAccessibilitySize { Spacer() }
        }
    }

    // MARK: - M17 override bindings (astar-5d8e)
    //
    // The four TX-processing controls (noise reduction, voice compression,
    // its strength, and TX trim) bind to `session.m17Overrides`/`setM17*`
    // instead of the shared `session.*`/`set*` whenever `m17Context` is
    // true — M17 gets its own field-tuned profile, edited here without
    // touching what AllStar is tuned to.

    /// The mic-level slider's bound value (astar-m17defaults): the M17
    /// override's `inputGain` while `m17Context`, mirroring the four
    /// TX-processing controls below — pushed live on every drag tick via
    /// `setM17InputGain` (matching how `txTrimBinding` et al. bind
    /// directly rather than deferring to `gainSlider`'s release-only
    /// `apply`). Otherwise the local `inputGain` state, unchanged from
    /// before: the release-only path (`persistGains`) still owns the
    /// shared `AudioSettings` value.
    private var inputGainBinding: Binding<Double> {
        Binding(
            get: { m17Context ? Double(session.m17Overrides.inputGain) : inputGain },
            set: { newValue in
                if m17Context {
                    session.setM17InputGain(Float(newValue))
                } else {
                    inputGain = newValue
                }
            })
    }

    /// The live chain, or empty while nothing is capturing. The M17
    /// pane shows the same engine-wide fact: there is one mic lane, and
    /// the per-network override chooses whether it denoises, not how.
    private var denoiseSummary: String { session.denoiseSummary }

    /// Whether noise reduction is switched on for whichever profile is
    /// bound.
    private var noiseReductionOn: Bool {
        m17Context ? session.m17Overrides.noiseReduction : session.noiseReduction
    }

    /// Whether the NEURAL chain is the one running, or the one that will
    /// run on the next key. The strength mix exists only there.
    ///
    /// Branches on the enum that crosses the ABI, not on the summary's
    /// wording — the wording is display text and changes (it gained a
    /// "when you key" suffix for predictions), and a UI gate that breaks
    /// when a caption is reworded is a trap.
    private var neuralIsLive: Bool { session.denoiseChain == .neural }

    /// Strength is engine-wide rather than per-network: there is one mic
    /// lane, and the M17 override chooses whether it denoises, not how
    /// hard.
    private var denoiseStrengthBinding: Binding<Double> {
        Binding(
            get: { Double(session.denoiseStrength) },
            set: { session.setDenoiseStrength(Float($0)) })
    }

    private var noiseReductionBinding: Binding<Bool> {
        Binding(
            get: { m17Context ? session.m17Overrides.noiseReduction : session.noiseReduction },
            set: { on in
                if m17Context {
                    session.setM17NoiseReduction(on)
                } else {
                    session.setNoiseReduction(on)
                }
            })
    }

    private var compressionBinding: Binding<Bool> {
        Binding(
            get: { m17Context ? session.m17Overrides.compression : session.compression },
            set: { on in
                if m17Context {
                    session.setM17Compression(on)
                } else {
                    session.setCompression(on)
                }
            })
    }

    /// Whether the compressor is on right now, for whichever profile is
    /// bound — gates the "Strength" sub-row.
    private var compressionOn: Bool {
        m17Context ? session.m17Overrides.compression : session.compression
    }

    /// The live compression strength for whichever profile is bound — the
    /// percent readout next to the slider.
    private var compressionLevel: Float {
        m17Context ? session.m17Overrides.compressionLevel : session.compressionLevel
    }

    /// The live TX trim for whichever profile is bound — the percent
    /// readout next to the slider.
    private var txTrim: Float {
        m17Context ? session.m17Overrides.txTrim : session.txTrim
    }

    private var compressionLevelBinding: Binding<Double> {
        Binding(
            get: { Double(compressionLevel) },
            set: { level in
                if m17Context {
                    session.setM17CompressionLevel(Float(level))
                } else {
                    session.setCompressionLevel(Float(level))
                }
            })
    }

    private var txTrimBinding: Binding<Double> {
        Binding(
            get: { Double(txTrim) },
            set: { gain in
                if m17Context {
                    session.setM17TxTrim(Float(gain))
                } else {
                    session.setTxTrim(Float(gain))
                }
            })
    }

    // RX/output compression (iax-a4e7): shared across networks (output is
    // listener-side), so — unlike the four TX-processing controls above —
    // these bind straight to `session`, never the M17 override.
    private var rxCompressionBinding: Binding<Bool> {
        Binding(
            get: { session.rxCompression },
            set: { session.setRxCompression($0) })
    }

    private var rxCompressionLevelBinding: Binding<Double> {
        Binding(
            get: { Double(session.rxCompressionLevel) },
            set: { session.setRxCompressionLevel(Float($0)) })
    }

    /// The jitter window's slider bounds and step, straight from the
    /// engine's own clamp — one source, so the control and the engine
    /// cannot disagree about what is settable.
    private var jitterRange: ClosedRange<Double> {
        Double(RxJitterBounds.range.lowerBound)...Double(RxJitterBounds.range.upperBound)
    }
    private var jitterStep: Double { Double(RxJitterBounds.step) }

    private var rxJitterBufferBinding: Binding<Bool> {
        Binding(
            get: { session.rxJitterBuffer },
            set: { session.setRxJitterBuffer($0) })
    }

    private var rxJitterMinBinding: Binding<Double> {
        Binding(
            get: { Double(session.rxJitterMinMS) },
            set: { session.setRxJitterMinMS(Int(($0 / jitterStep).rounded() * jitterStep)) })
    }

    private var rxJitterMaxBinding: Binding<Double> {
        Binding(
            get: { Double(session.rxJitterMaxMS) },
            set: { session.setRxJitterMaxMS(Int(($0 / jitterStep).rounded() * jitterStep)) })
    }

    private var voxThresholdBinding: Binding<Double> {
        Binding(
            get: { Double(session.voxThresholdDBFS) },
            set: { session.setVoxThreshold(Float($0)) })
    }

    private var voxHangtimeBinding: Binding<Double> {
        Binding(
            get: { Double(session.voxHangtimeMS) },
            set: { session.setVoxHangtime(Int($0)) })
    }

    /// A top-level row label — primary (white), matching the toggle rows
    /// so every control in a card carries the same visual weight.
    private func label(_ text: String) -> QuickLabel {
        QuickLabel(text: text, isSubordinate: false, width: labelWidth)
    }

    /// A conditional sub-control label (Strength, the VOX calibration
    /// rows) — secondary (grey) to read subordinate to its parent row.
    private func sublabel(_ text: String) -> QuickLabel {
        QuickLabel(text: text, isSubordinate: true, width: labelWidth)
    }

    // MARK: - Actions

    /// Whether a call is up — the probe stops for its duration.
    private var isInCall: Bool {
        session.status == .dialing || session.status == .answered
    }

    /// Point the readiness probe at whatever the pickers currently hold.
    private func trackDeviceReadiness() {
        deviceMonitor.trackReadiness(
            input: selectedInput, output: selectedOutput, inCall: isInCall)
    }

    private func load() {
        // Devices come from `deviceMonitor` (already populated, off-main) — no
        // enumeration here, so the Quick-settings reveal animates immediately.
        let s = store.load()
        selectedInput = s.input
        selectedOutput = s.output
        inputGain = Double(s.inputGain)
        outputGain = Double(s.outputGain)
        selectedMonitor = s.monitor
        monitorGain = Double(s.monitorGain)
    }

    /// Re-read the persisted devices + gains after a Setup applied them.
    private func syncFromStore() {
        let s = store.load()
        selectedInput = s.input
        selectedOutput = s.output
        inputGain = Double(s.inputGain)
        outputGain = Double(s.outputGain)
        selectedMonitor = s.monitor
        monitorGain = Double(s.monitorGain)
        deviceError = nil
    }

    /// The applied setup, if it's a real (editable) one — None can't hold state.
    private var selectedEditableSetup: Setup? {
        guard let s = setups.selectedSetup, s.id != SetupController.systemDefaultID else {
            return nil
        }
        return s
    }

    /// Combined USB gadget (Jabra, UCI150): when the chosen input has a same-named
    /// output, auto-select it so the speaker follows the mic.
    private func pairOutputToInput() {
        // Auto-pair the speaker to a combined USB gadget's mic — but NEVER clobber
        // an output the user has explicitly set to a valid device. Otherwise a
        // programmatic input re-sync (config apply / relaunch) re-fires this and
        // reverts the choice (e.g. UCI150 mic in, separate speakers out).
        if let out = selectedOutput, deviceMonitor.outputs.contains(out) { return }
        if let paired = AudioDevicePairing.matchingOutput(
            forInput: selectedInput, in: deviceMonitor.outputs)
        {
            selectedOutput = paired
        }
    }

    private func applyDevices() {
        do {
            // `true` means Out is now the monitor's own device, so the
            // session turned the monitor off (saved and live). Say why.
            if try session.selectDevices(input: selectedInput, output: selectedOutput) {
                selectedMonitor = nil
                monitorTurnedOff = true
                AccessibilityAnnouncer.post(
                    "Monitor turned off: it was the same device as the output.",
                    priority: .medium)
            }
            // re-assert filter on the new lane
            session.applyMicProfile(id: session.micProfileID)
            deviceError = nil
        } catch {
            deviceError = error.localizedDescription
        }
        var s = store.load()
        s.input = selectedInput
        s.output = selectedOutput
        store.save(s)
        // Also write the change into the active config, else the config re-applies
        // its old device at relaunch and the change appears not to persist.
        setups.setActiveDevices(input: selectedInput, output: selectedOutput)
    }

    private func persistGains() {
        var s = store.load()
        s.inputGain = Float(inputGain)
        s.outputGain = Float(outputGain)
        s.monitorGain = Float(monitorGain)
        store.save(s)
    }

    /// Apply the Monitor picker live, save it, and write it into the
    /// active config, the way `applyDevices` does for In and Out.
    ///
    /// A selection that already matches the saved one is a re-sync
    /// (load, a config applied elsewhere, or the session clearing the
    /// monitor itself), not a pick, so it only refreshes the state.
    private func applyMonitor() {
        if selectedMonitor != nil { monitorTurnedOff = false }
        var s = store.load()
        if s.monitor != selectedMonitor {
            // A device that cannot open right now still counts as chosen;
            // the engine keeps it and `monitorState` says why it is silent.
            try? session.selectMonitor(selectedMonitor)
            s.monitor = selectedMonitor
            store.save(s)
            setups.setActiveMonitor(selectedMonitor)
        }
        session.refreshMonitorState()
    }
}

/// What a row of Quick settings is called, in a column of its own.
private struct QuickLabel: View {
    let text: String
    let isSubordinate: Bool
    let width: CGFloat

    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        // Above its control rather than beside it, it is in no column, and at
        // the largest sizes that column is wider than a phone.
        let hasColumn = !textSize.isAccessibilitySize
        Text(text)
            .font(.astar(.callout))
            .foregroundStyle(isSubordinate ? AstarTone.secondary : AstarTone.primary)
            .lineLimit(hasColumn ? 1 : nil)
            .fixedSize(horizontal: hasColumn, vertical: !hasColumn)
            .frame(width: hasColumn ? width : nil, alignment: .leading)
    }
}

/// The live "Audio Level" row of the VOX calibration block. A leaf that
/// observes `CallMeters` directly so mic-level ticks during a test re-render
/// only this row, not the whole settings pane (astar-3e04).
private struct VoxLiveLevelRow: View {
    let meters: CallMeters
    let testing: Bool
    let threshold: Float
    let label: QuickLabel
    /// As in the slider rows above and below it.
    @ScaledMetric(relativeTo: .caption) private var readoutWidth: CGFloat = 48

    var body: some View {
        LabelledRow {
            label
        } control: {
            HStack(spacing: AstarSpace.gutter) {
                // The VOX loudness, not the peak: the bar crosses the orange
                // mark exactly when VOX would key.
                VoxLevelMeter(level: testing ? meters.voxDB : -60, threshold: threshold)
                    .frame(height: 7)
                Text(testing ? "\(Int(meters.voxDB.rounded())) dB" : "—")
                    .font(.astar(.caption, face: .digits))
                    .foregroundStyle(AstarTone.secondary)
                    .frame(width: readoutWidth, alignment: .trailing)
            }
        }
    }
}

/// A live mic-level bar (−60…0 dBFS) with a threshold marker. The fill turns
/// green once the level reaches the threshold — i.e. when VOX would key — so the
/// user can set the slider just under their normal speaking level.
private struct VoxLevelMeter: View {
    let level: Float  // dBFS
    let threshold: Float  // dBFS

    private func fraction(_ db: Float) -> CGFloat {
        let floor = VoxGate.meterFloorDBFS
        return CGFloat(max(0, min(1, (db - floor) / -floor)))
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            // The gate's own rule: a floor reading never counts as loud.
            let keyed = level > VoxGate.meterFloorDBFS && level >= threshold
            ZStack(alignment: .leading) {
                Capsule().fill(AstarColor.track)
                Capsule()
                    .fill((keyed ? AstarColor.good : AstarColor.secondary).opacity(0.85))
                    .frame(width: fraction(level) * w)
                Rectangle()
                    .fill(AstarColor.warn)
                    .frame(width: 2)
                    .offset(x: fraction(threshold) * w - 1)
            }
        }
    }
}
