// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// Settings → Spectrum, shown in the full Settings pane (a section of
/// `MainPanel.devicesPane`): how fast peaks fall, how often the spectrum
/// moves, and the history, noise floor, colours and style of the 3D call spectrum.
/// The mic analyzer's graph follows all but the noise floor. All are global,
/// not per-Setup or per-mic-profile, and all are remembered.
///
/// Decay (astar-68a6) is a single dB/second value (default 800, range
/// 50…1600). It drives BOTH the engine peak-hold decay (the live mic / TX / RX
/// analyzers, via `session.setSpectrumDecay`) AND astar's inactive-trace fade
/// in `CallSpectrum`, which reads the same `@AppStorage` key, so active decay
/// and inactive fade stay in lockstep. The engine is told when a move of the
/// slider ends, which re-asserts the value onto whatever analyzers are
/// currently up; it is re-applied at launch (see `AppDelegate`).
///
/// The others change only how the app reads and draws the spectrum, so nothing
/// is pushed to the engine: `MainPanel` and `MicAnalyzerView` read the same
/// keys.
struct SpectrumSettingsView: View {
    @Environment(CallSession.self) private var session

    @AppStorage(SpectrumDecayPref.key) private var decay = SpectrumDecayPref.defaultValue
    @AppStorage(Spectrum3DFloorPref.key) private var storedFloor = Spectrum3DFloorPref.defaultValue
    @AppStorage(RidgeColors.key) private var colors = RidgeColors.signal
    @AppStorage(RidgeLook.key) private var look = RidgeLook.outlines
    @AppStorage(SpectrumPacePref.updatesKey)
    private var storedUpdates = SpectrumPace().updatesPerSecond
    @AppStorage(SpectrumPacePref.secondsKey) private var storedSeconds = SpectrumPace().seconds

    /// What the stored numbers come to. An imported file may hold others than
    /// the choices offered here.
    private var pace: SpectrumPace {
        SpectrumPace(updatesPerSecond: storedUpdates, seconds: storedSeconds)
    }

    /// Wide enough for "3D noise floor" on one line, so the controls line up.
    /// A phone's text is larger, and the column grows with its size.
    #if os(iOS)
        @ScaledMetric(relativeTo: .callout) private var labelWidth: CGFloat = 116
    #else
        @ScaledMetric(relativeTo: .callout) private var labelWidth: CGFloat = 96
    #endif
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        SettingsSection(.spectrum) {
            Group {
                decayRow
                updatesRow
                secondsRow
                floorRow
                colorsRow
                lookRow
            }
            .font(.astar(.callout))
            .listRowSeparator(.hidden)
        }
    }

    private var decayRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            sliderRow(
                AstarSlider(
                    "Decay", value: $decay, in: SpectrumDecayPref.range,
                    step: SpectrumDecayPref.step,
                    spokenValue: "\(Int(decay)) decibels per second"
                ) { editing in
                    if !editing { session.setSpectrumDecay(Float(decay)) }
                },
                "Decay", value: "\(Int(decay)) dB/s")
            help("How fast the live spectrum peaks fall. Higher = snappier.")
        }
    }

    private var floorRow: some View {
        // An imported file may have stored one outside the slider's range.
        let floor = Binding(
            get: { Spectrum3DFloorPref.valid(storedFloor) }, set: { storedFloor = $0 })
        return VStack(alignment: .leading, spacing: 4) {
            sliderRow(
                AstarSlider(
                    "3D noise floor", value: floor, in: Spectrum3DFloorPref.range,
                    step: Spectrum3DFloorPref.step,
                    spokenValue: Spectrum3DFloorPref.spoken(floor.wrappedValue)),
                "3D noise floor", value: Spectrum3DFloorPref.shown(floor.wrappedValue))
            help("The 3D call spectrum leaves out sound quieter than this.")
        }
    }

    private var updatesRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            pickerRow(
                "Updates",
                selection: Binding(get: { pace.updatesPerSecond }, set: { storedUpdates = $0 }),
                options: SpectrumPace.updateChoices.map {
                    AstarOption(value: $0, title: "\($0) a second")
                })
            help("How often the live spectrum is redrawn. 60 is smoother and uses more power.")
        }
    }

    private var secondsRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            pickerRow(
                "3D history",
                selection: Binding(get: { pace.seconds }, set: { storedSeconds = $0 }),
                options: SpectrumPace.secondsChoices.map {
                    AstarOption(value: $0, title: "\($0) seconds")
                })
            help("How far back the 3D spectrum goes. With 6 seconds it moves half as fast.")
        }
    }

    private var colorsRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            pickerRow(
                "3D colors", selection: $colors,
                options: RidgeColors.allCases.map { AstarOption(value: $0, title: $0.title) })
            help("Green / red shows who is talking. Rainbow shows loudness only.")
        }
    }

    /// The samples go two by two rather than leave the label's column, and
    /// under the label only where that is too wide as well.
    private var lookRow: some View {
        let label = Text(RidgeLookPicker.title).accessibilityHidden(true)
        func samples(columns: Int? = nil) -> some View {
            RidgeLookPicker(selection: $look, colors: colors, columns: columns)
                // The first picture starts where the controls above it do, or
                // where the label over it does, at every text size.
                .padding(.horizontal, -RidgeLookPicker.inset)
        }
        func beside(columns: Int) -> some View {
            HStack(alignment: .top, spacing: AstarSpace.gutter) {
                label.frame(width: labelWidth, alignment: .leading)
                    .padding(.top, RidgeLookPicker.inset)
                samples(columns: columns)
            }
        }
        return VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                beside(columns: 4)
                beside(columns: 2)
                VStack(alignment: .leading, spacing: 0) {
                    label
                    samples()
                }
            }
            help("How the ridges are drawn. The mic analyzer follows this too.")
        }
    }

    /// A segmented picker beside its label where there is room, or else under
    /// it. The Mac window at its narrowest has none, nor does a phone with
    /// large text.
    private func pickerRow<Value: Hashable>(
        _ title: String, selection: Binding<Value>, options: [AstarOption<Value>]
    ) -> some View {
        let label = Text(title).accessibilityHidden(true)
        let picker = AstarSegmented(title, selection: selection, options: options)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: AstarSpace.gutter) {
                label.frame(width: labelWidth, alignment: .leading)
                picker.fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                label
                picker
            }
        }
    }

    private func sliderRow(_ slider: AstarSlider, _ title: String, value: String) -> some View {
        SliderRow(
            slider, readout: Text(value), readoutWidth: 56,
            label: Text(title)
                .frame(width: textSize.isAccessibilitySize ? nil : labelWidth, alignment: .leading))
    }

    private func help(_ text: String) -> some View {
        Text(text)
            .font(.astar(.caption))
            .foregroundStyle(AstarTone.secondary)
    }
}
