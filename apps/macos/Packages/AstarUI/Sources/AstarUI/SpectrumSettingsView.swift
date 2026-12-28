// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// Settings → Spectrum, shown in the full Settings pane (a section of
/// `MainPanel.devicesPane`): how fast peaks fall, how often the spectrum
/// moves, and the history, noise floor and colours of the 3D call spectrum.
/// The mic analyzer's graph follows all but the noise floor. All are global,
/// not per-Setup or per-mic-profile, and all are remembered.
///
/// Decay (astar-68a6) is a single dB/second value (default 800, range
/// 50…1600). It drives BOTH the engine peak-hold decay (the live mic / TX / RX
/// analyzers, via `session.setSpectrumDecay`) AND astar's inactive-trace fade
/// in `CallSpectrum`, which reads the same `@AppStorage` key, so active decay
/// and inactive fade stay in lockstep. Applying it live on every change
/// re-asserts the value onto whatever analyzers are currently up; it is
/// re-applied at launch (see `AppDelegate`).
///
/// The others change only how the app reads and draws the spectrum, so nothing
/// is pushed to the engine: `MainPanel` and `MicAnalyzerView` read the same
/// keys.
struct SpectrumSettingsView: View {
    @Environment(CallSession.self) private var session

    @AppStorage(SpectrumDecayPref.key) private var decay = SpectrumDecayPref.defaultValue
    @AppStorage(Spectrum3DFloorPref.key) private var storedFloor = Spectrum3DFloorPref.defaultValue
    @AppStorage(RidgeColors.key) private var colors = RidgeColors.signal
    @AppStorage(SpectrumPacePref.updatesKey)
    private var storedUpdates = SpectrumPace().updatesPerSecond
    @AppStorage(SpectrumPacePref.secondsKey) private var storedSeconds = SpectrumPace().seconds

    /// What the stored numbers come to. An imported file may hold others than
    /// the choices offered here.
    private var pace: SpectrumPace {
        SpectrumPace(updatesPerSecond: storedUpdates, seconds: storedSeconds)
    }

    /// Wide enough for "3D noise floor" on one line, so the controls line up.
    /// A phone's text is larger. Both columns of text grow with its size.
    #if os(iOS)
        @ScaledMetric(relativeTo: .callout) private var labelWidth: CGFloat = 116
        private static let trackInset: CGFloat = 0
    #else
        @ScaledMetric(relativeTo: .callout) private var labelWidth: CGFloat = 96
        /// How far inside its own frame a Mac slider draws its track.
        private static let trackInset: CGFloat = 8
    #endif
    @ScaledMetric(relativeTo: .caption) private var valueWidth: CGFloat = 56
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        SettingsSection(.spectrum) {
            Group {
                decayRow
                updatesRow
                secondsRow
                floorRow
                colorsRow
            }
            .font(.callout)
            .listRowSeparator(.hidden)
        }
    }

    private var decayRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            sliderRow("Decay", value: "\(Int(decay)) dB/s") {
                Slider(
                    value: $decay,
                    in: SpectrumDecayPref.range,
                    step: SpectrumDecayPref.step
                ) { editing in
                    // Push to the engine on every move (cheap + idempotent) so
                    // the live spectra update without a rebuild; CallSpectrum's
                    // fade reads the same @AppStorage value on its next tick.
                    _ = editing
                    session.setSpectrumDecay(Float(decay))
                }
                .controlSize(.small)
                // astar-a9c3 F3.
                .accessibilityLabel("Decay")
                .accessibilityValue("\(Int(decay)) decibels per second")
            }
            help("How fast the live spectrum peaks fall. Higher = snappier.")
        }
    }

    private var floorRow: some View {
        // An imported file may have stored one outside the slider's range.
        let floor = Binding(
            get: { Spectrum3DFloorPref.valid(storedFloor) }, set: { storedFloor = $0 })
        return VStack(alignment: .leading, spacing: 4) {
            sliderRow("3D noise floor", value: Spectrum3DFloorPref.shown(floor.wrappedValue)) {
                Slider(
                    value: floor,
                    in: Spectrum3DFloorPref.range,
                    step: Spectrum3DFloorPref.step
                )
                .controlSize(.small)
                .accessibilityLabel("3D noise floor")
                .accessibilityValue(Spectrum3DFloorPref.spoken(floor.wrappedValue))
            }
            help("The 3D call spectrum leaves out sound quieter than this.")
        }
    }

    private var updatesRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            pickerRow(
                "Updates",
                selection: Binding(get: { pace.updatesPerSecond }, set: { storedUpdates = $0 })
            ) {
                ForEach(SpectrumPace.updateChoices, id: \.self) { Text("\($0) a second").tag($0) }
            }
            help("How often the live spectrum is redrawn. 60 is smoother and uses more power.")
        }
    }

    private var secondsRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            pickerRow(
                "3D history",
                selection: Binding(get: { pace.seconds }, set: { storedSeconds = $0 })
            ) {
                ForEach(SpectrumPace.secondsChoices, id: \.self) { Text("\($0) seconds").tag($0) }
            }
            help("How far back the 3D spectrum goes. With 6 seconds it moves half as fast.")
        }
    }

    private var colorsRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            pickerRow("3D colors", selection: $colors) {
                ForEach(RidgeColors.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            help("Green / red shows who is talking. Rainbow shows loudness only.")
        }
    }

    /// A segmented picker beside its label where there is room, or else under
    /// it. The Mac window at its narrowest has none, nor does a phone with
    /// large text.
    private func pickerRow<Value: Hashable, Choices: View>(
        _ title: String, selection: Binding<Value>, @ViewBuilder choices: () -> Choices
    ) -> some View {
        let label = Text(title).accessibilityHidden(true)
        let picker = Picker(title, selection: selection, content: choices)
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                label.frame(width: labelWidth, alignment: .leading)
                picker.padding(.leading, Self.trackInset)
            }
            VStack(alignment: .leading, spacing: 4) {
                label
                picker
            }
        }
    }

    /// A label, a slider and its value on one line. At the accessibility text
    /// sizes the slider gets a line of its own, under the other two.
    @ViewBuilder
    private func sliderRow<Control: View>(
        _ title: String, value: String, @ViewBuilder slider: () -> Control
    ) -> some View {
        let value = Text(value).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        if typeSize.isAccessibilitySize {
            HStack {
                Text(title)
                Spacer()
                value
            }
            slider()
        } else {
            HStack(spacing: 8) {
                Text(title).frame(width: labelWidth, alignment: .leading)
                slider()
                value.frame(width: valueWidth, alignment: .trailing)
            }
        }
    }

    private func help(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}
