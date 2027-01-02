// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// The Mic Analyzer pane's content: pick a mic, watch the live log-frequency
/// spectrum, run a stay-silent Analyze, name + Save the resulting profile (or
/// switch to the no-filter default).
///
/// A pane of the main window, so it carries no chrome of its own — the header
/// and its Back chevron belong to `MainPanel.micAnalyzerPane` — and no
/// minimum size: it has to lay out from the window's 310 pt minimum up.
struct MicAnalyzerView: View {
    /// The app's device list, already enumerated off the main thread — the
    /// pane appears on a user gesture, and CoreAudio enumeration on the main
    /// thread is a visible hitch on that path.
    @Environment(AudioDeviceMonitor.self) private var deviceMonitor
    @Bindable var vm: MicCharacterization
    /// The detection threshold persists across visits to the pane — an
    /// operator who found the right level for their shack shouldn't re-find
    /// it. The view model holds the live value; this is only its durable seed.
    /// (The earlier relative slider's key, `micAnalyzer.peakMarginDb`, is
    /// deliberately abandoned — not migrated, it meant a different thing.)
    @AppStorage("micAnalyzer.thresholdDbfs") private var storedThreshold: Double = -60
    /// The graph's view is this pane's own; its pace, 3D colours and 3D look
    /// are the call spectrum's, from Settings → Spectrum.
    @AppStorage(MicSpectrum3DPref.key) private var is3D = false
    @AppStorage(RidgeColors.key) private var colors = RidgeColors.signal
    @AppStorage(RidgeLook.key) private var look = RidgeLook.outlines
    @AppStorage(SpectrumPacePref.updatesKey)
    private var updates = SpectrumPace().updatesPerSecond
    @AppStorage(SpectrumPacePref.secondsKey) private var seconds = SpectrumPace().seconds
    private var pace: SpectrumPace { SpectrumPace(updatesPerSecond: updates, seconds: seconds) }
    /// Claimed from `vm.nameFocusPending` — every "+" entry point asks for
    /// focus here, since the field lives in the view and the model can't
    /// reach into it directly.
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                let isAmbiguous = AudioDeviceList.isAmbiguous(
                    vm.selectedInput, in: deviceMonitor.inputs)
                Text("Microphone").foregroundStyle(AstarTone.secondary)
                HStack {
                    AstarPickerRow(
                        "Microphone", selection: chosenMicrophone,
                        // A phone lists no devices at all, so there it says nothing
                        // about which are connected.
                        options: AstarOption.soundDevices(
                            deviceMonitor.inputs, saved: vm.selectedInput,
                            listed: deviceMonitor.hasListed && deviceMonitor.choosesDevices),
                        outline: isAmbiguous ? AstarColor.bad : nil
                    )
                    .onChange(of: vm.selectedInput) { _ in vm.start(input: vm.selectedInput) }
                    if isAmbiguous { AmbiguousDeviceMark() }
                }
                // Capped, not fixed: long device names get room in a wide
                // window and wrap rather than clip in a narrow one. The mark is
                // inside the cap, so it stays right beside the picker.
                .frame(maxWidth: 320, alignment: .leading)
                Spacer(minLength: 0)
            }

            nameRow

            MicAnalyzerGraph(vm: vm, is3D: is3D, colors: colors, look: look)
                .frame(minHeight: 220)
                .overlay {
                    if vm.waitsForCall { callNotice }
                }

            thresholdSlider

            controls

            // A microphone that did not open is also why Analyze failed.
            if let err = vm.openError ?? vm.lastError {
                Text(err).font(.astar(.caption)).foregroundStyle(AstarColor.warnText)
            }
            Spacer()
        }
        .padding(16)
        .onAppear {
            // Guarded: an unconditional assignment fires the slider's onChange,
            // which would discard a result the pane already held.
            if vm.thresholdDbfs != storedThreshold { vm.thresholdDbfs = storedThreshold }
            dropMissingMicrophone()
            vm.start(input: vm.selectedInput, pace: pace)
            // Catches a "+" pressed from OUTSIDE the pane: `startNew` sets
            // the flag and then shows the pane in the same call, so the view
            // is born with it already true and never sees an `onChange`.
            claimNameFocus()
        }
        .onDisappear { vm.stop() }
        // The pane can open before the first device list is here. The picker's
        // own `onChange` then moves the listening too.
        .onChange(of: deviceMonitor.hasListed) { dropMissingMicrophone() }
        .onChange(of: pace) { vm.start(input: vm.selectedInput, pace: $0) }
        // Catches a "+" pressed from INSIDE the pane (the analyzer header's
        // own "+"): the view is already alive, so this is the one that fires.
        .onChange(of: vm.nameFocusPending) { _ in claimNameFocus() }
    }

    /// A seeded device that is no longer plugged in cannot be listened to: the
    /// pane would name it over the system default's sound. Fall back to that
    /// one explicitly instead. Before the first list is here, nobody knows
    /// what is plugged in, so nothing is dropped yet.
    private func dropMissingMicrophone() {
        guard deviceMonitor.hasListed, let want = vm.selectedInput,
            !deviceMonitor.inputs.contains(want)
        else { return }
        vm.fallBackToSystemDefault()
    }

    /// The microphone as a person chooses it.
    private var chosenMicrophone: Binding<String?> {
        Binding(get: { vm.selectedInput }, set: { vm.choose($0) })
    }

    /// Move focus to the name field if a "+" asked for it. The claim itself
    /// (read-and-clear) lives on the model — this is just the one place that
    /// turns a claimed request into an actual focus change.
    private func claimNameFocus() {
        if vm.consumeNameFocus() { nameFocused = true }
    }

    /// Over the empty graph while a call has the microphone.
    private var callNotice: some View {
        Text("The microphone is in use by the call. The analyzer starts when the call ends.")
            .foregroundStyle(AstarTone.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 300)
            .padding(16)
            .darkWhen3D(is3D)
    }

    /// The profile's name, with the graph's switch at the end of the row. The
    /// switch is right above the graph's corner, not on it: that is where the
    /// 2D graph writes the frequencies of high notches. Where that would
    /// squeeze the name, on a small iPhone or with large text, the switch gets
    /// a line of its own.
    private var nameRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                nameLabel
                // The least width the switch may leave the field. The Mac
                // window at its narrowest still has this much.
                nameField.frame(minWidth: 110, idealWidth: 110, maxWidth: 220)
                Spacer(minLength: 0)
                viewSwitch.padding(.leading, 8)
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    nameLabel
                    nameField.frame(maxWidth: 220)
                    Spacer(minLength: 0)
                }
                viewSwitch.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private var nameLabel: some View {
        Text("Profile name").foregroundStyle(AstarTone.secondary)
    }

    private var nameField: some View {
        AstarTextField("e.g. fake icom", text: $vm.profileName)
            .focused($nameFocused)
    }

    private var viewSwitch: some View {
        SpectrumViewSwitch(
            is3D: $is3D, seconds: pace.seconds, backing: is3D ? RidgePalette.panel : nil
        )
        .darkWhen3D(is3D)
    }

    /// The absolute level a bin has to exceed to be notched. Sits directly
    /// under the canvas because the canvas draws it on the same axis: drag the
    /// slider, watch the orange line move, and every peak still standing above
    /// it is a peak Analyze will notch. The grey line under it is the ambient
    /// noise, there to aim by — not part of the decision.
    ///
    /// Like `controls`, it folds rather than clips at the window's 310 pt
    /// minimum: one line while the slider still has room, then label + value on
    /// one line with the slider under them.
    private var thresholdSlider: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                thresholdSliderLabel
                // The minimum is what makes the fold real: a Slider is fully
                // flexible, so ViewThatFits would measure this row's ideal width
                // with the slider at nothing and always "fit" it.
                slider.frame(minWidth: 120)
                thresholdSliderValue
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    thresholdSliderLabel
                    Spacer(minLength: 0)
                    thresholdSliderValue
                }
                slider
            }
        }
    }

    // The two Texts are the slider's visible label and value, so they are
    // hidden from VoiceOver: the Slider itself carries both, and stays the
    // adjustable element rather than being merged into a static group.
    private var thresholdSliderLabel: some View {
        Text("Threshold")
            .foregroundStyle(AstarTone.secondary)
            .accessibilityHidden(true)
    }

    private var thresholdSliderValue: some View {
        Text(SpectrumAxis.dbfsLabel(vm.thresholdDbfs))
            .font(.astar(.body, face: .digits))
            .foregroundStyle(AstarTone.secondary)
            .accessibilityHidden(true)
    }

    private var slider: some View {
        // The 3D graph's scale is this same range (`RidgeScale.microphone`).
        AstarSlider(
            "Detection threshold", value: $vm.thresholdDbfs, in: -100...(-20), step: 1,
            // A plain hyphen, not the typographic minus the visible label
            // draws: VoiceOver reads this one as "minus".
            spokenValue: "\(Int(vm.thresholdDbfs)) dBFS"
        )
        // Without this the label and value win the row's width and the
        // slider collapses to nothing before the fold ever triggers.
        .layoutPriority(1)
        .onChange(of: vm.thresholdDbfs) { newValue in
            storedThreshold = newValue
            // A result captured at the old threshold no longer matches the
            // line now drawn (or the notches Save would write), so drop
            // it rather than let the two silently disagree.
            if vm.hasResult { vm.cancel() }
        }
    }

    /// Analyze / Save / Clear and the harmonic-comb switch.
    ///
    /// The pane is as narrow as the window's 310 pt minimum, so the row folds
    /// instead of clipping: one line while it fits, then the switch drops to a
    /// second line, then the buttons shorten (the instruction moves to their
    /// tooltip). The iPhone, which has no tooltips, has a step before that last
    /// one: Analyze takes a line of its own, with Save and Clear on the next.
    /// There is no Close button — the pane header's Back chevron (⌘[) is the
    /// way out, the same as every other pane.
    ///
    /// The "Saved" confirmation sits on its own line rather than in the button
    /// row: it appears only after a save, and folding it into the row would
    /// make the row's width depend on state the fold was measured without.
    @ViewBuilder
    private var controls: some View {
        if vm.analyzing {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Analyzing… stay silent").foregroundStyle(AstarTone.secondary)
                Spacer(minLength: 0)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        actionButtons(shortTitles: false)
                        harmonicCombToggle.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) { actionButtons(shortTitles: false) }
                        harmonicCombToggle
                    }
                    #if os(iOS)
                        // A phone has no tooltip to say "stay silent", so the
                        // buttons take a second line before they lose it.
                        VStack(alignment: .leading, spacing: 4) {
                            analyzeButton(shortTitle: false)
                            HStack(spacing: 10) { resultButtons(shortTitles: false) }
                            harmonicCombToggle
                        }
                        // With large text only "Save" may have to be short.
                        VStack(alignment: .leading, spacing: 4) {
                            analyzeButton(shortTitle: false)
                            HStack(spacing: 10) { resultButtons(shortTitles: true) }
                            harmonicCombToggle
                        }
                    #endif
                    VStack(alignment: .leading, spacing: 8) {
                        // On the iPhone a button that does not fit goes on to
                        // the next line: squeezed, it would break its word.
                        AstarWrap(spacing: 8) { actionButtons(shortTitles: true) }
                        harmonicCombToggle
                    }
                }
                // What Analyze actually found, before the operator decides to
                // Save: the measured floor and either the notches or the
                // pass-through verdict.
                if vm.hasResult, let readout = vm.floorReadout {
                    Text(readout)
                        .font(.astar(.caption))
                        .foregroundStyle(AstarTone.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if vm.saved {
                    Label(
                        vm.savedPassThrough
                            ? "Saved as pass-through — no extra correction for this mic."
                            : "Saved",
                        icon: .success
                    )
                    .foregroundStyle(AstarColor.goodText)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private func actionButtons(shortTitles: Bool) -> some View {
        analyzeButton(shortTitle: shortTitles)
        resultButtons(shortTitles: shortTitles)
    }

    private func analyzeButton(shortTitle: Bool) -> some View {
        Button(shortTitle ? "Analyze" : "Analyze (stay silent)") { vm.analyze() }
            .astarButton()
            .disabled(vm.waitsForCall)
            .help("Stay silent while the analyzer measures the mic's noise")
    }

    @ViewBuilder
    private func resultButtons(shortTitles: Bool) -> some View {
        Button(shortTitles ? "Save" : "Save mic profile") { vm.save(now: Date()) }
            .astarButton()
            .disabled(!vm.canSave)
            .help("Save the detected frequencies as a named mic profile")
        Button("Clear") { vm.clear() }
            .astarButton()
            .disabled(!vm.hasResult && vm.detectedPeaks.isEmpty && vm.profileName.isEmpty)
            .help("Clear the detected frequencies to test another mic")
    }

    private var harmonicCombToggle: some View {
        AstarSwitch("Harmonic comb", isOn: $vm.harmonicComb)
            .help("Experimental harmonic-aware notch detection")
    }
}

/// The microphone's spectrum in the view the switch picked. A view of its own,
/// because it reads the sound: each reading, 30 or 60 times a second, then
/// redraws the graph and leaves the rest of the pane alone.
private struct MicAnalyzerGraph: View {
    let vm: MicCharacterization
    let is3D: Bool
    let colors: RidgeColors
    let look: RidgeLook

    var body: some View {
        if is3D {
            MicSpectrumRidges(
                history: vm.history, topHz: vm.spectrumTopHz, colors: colors, look: look,
                peaks: vm.detectedPeaks, thresholdDbfs: vm.thresholdDbfs,
                backgroundDbfs: vm.floorMedianDb)
        } else {
            SpectrumCanvas(
                bins: vm.spectrum, topHz: vm.spectrumTopHz, peaks: vm.detectedPeaks,
                thresholdDbfs: vm.thresholdDbfs, backgroundDbfs: vm.floorMedianDb
            )
            .background(AstarColor.graphShade, in: RoundedRectangle(cornerRadius: AstarRadius.card))
        }
    }
}

/// Draws peak-held dBFS bins (-120…0) as a filled area on a log frequency axis
/// (100 Hz to `topHz`), with red markers at the notch frequencies a profile would
/// filter and two horizontal reference lines: the **background** noise (grey,
/// where the mic's ambient sits) and the **detection threshold** (orange, the
/// level Analyze will notch above).
///
/// The threshold is not an estimate. It is an absolute dBFS level, and the
/// engine measures each bin in this display's own normalisation (a full-scale
/// sine reads 0 dBFS whatever the FFT length), so a peak drawn above the orange
/// line is a peak the detector counts. The grey line is informational — the
/// noise the tone has to be picked out of, not part of the decision.
private struct SpectrumCanvas: View {
    let bins: [Float]
    /// The top of the band the bins cover. Unknown, no frequency is marked.
    let topHz: Double?
    var peaks: [Double] = []
    /// The absolute level the detector will notch above — the slider's value,
    /// drawn on the canvas's own dBFS axis. `nil` draws no line.
    var thresholdDbfs: Double?
    /// The one-second average of the scan-band median, from the view model —
    /// smoothed there so the line holds still instead of jittering with the
    /// peak hold. `nil` draws no line.
    var backgroundDbfs: Float?

    var body: some View {
        GeometryReader { geo in
            if bins.count > 1 {
                let size = geo.size
                ZStack(alignment: .topLeading) {
                    SpectrumAreaShape(bins: bins)
                        .fill(
                            LinearGradient(
                                colors: [
                                    AstarColor.receive.opacity(0.7),
                                    AstarColor.receive.opacity(0.15),
                                ],
                                startPoint: .top, endPoint: .bottom))
                    SpectrumGridlines()
                    // Background then threshold, both under the notch markers
                    // so a caught peak is drawn over the line that caught it.
                    levelLines(size: size)
                    // Notch markers the profile would filter, labelled with
                    // their frequency (Hz) in red at the top.
                    let markers = NotchMarker.markers(peaks, width: size.width) { hz in
                        topHz.flatMap {
                            SpectrumAxis.binFraction(hz, binCount: bins.count, topHz: $0)
                        }
                    }
                    ForEach(markers.indices, id: \.self) { i in
                        let marker = markers[i]
                        VLineShape(fraction: marker.fraction, top: 11)  // room for the label
                            .stroke(
                                AstarColor.bad.opacity(0.7),
                                style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
                        if let anchor = marker.label {
                            Text("\(Int(marker.hz))").font(.astarFixed(9))
                                .foregroundColor(AstarColor.bad)
                                .pinned(anchor, at: CGPoint(x: marker.x, y: 0))
                                // Decorative (astar-a9c3 F5), as when
                                // it was drawn into the graph.
                                .accessibilityHidden(true)
                        }
                    }
                    if let topHz {
                        SpectrumFrequencyTicks(binCount: bins.count, topHz: topHz)
                    }
                }
                .frame(width: size.width, height: size.height)
                // The shapes do not clip on their own; a gridline on the
                // top edge shows only its lower half.
                .clipped()
                // Drawn as one flat layer, as the old drawing-context view was:
                // labels land on the same pixels and gradients within one level.
                // Mac and iPhone only; Android draws its own (see GraphShapes.swift).
                .drawingGroup()
            }
        }
    }

    /// The two reference lines and their tags. The background is drawn first
    /// (under the threshold, and quieter: grey, finely dashed, tagged at the
    /// LEFT edge) so the orange threshold stays the line the eye goes to; its
    /// tag sits at the RIGHT edge. Neither says "(est.)" any more — in this
    /// canvas's units a tone reads the same level on both sides.
    ///
    /// Nothing is drawn before the mic delivers bins.
    @ViewBuilder
    private func levelLines(size: CGSize) -> some View {
        let yBackground = backgroundDbfs.map { SpectrumAxis.y($0, height: size.height) }
        let yThreshold = thresholdDbfs.map { SpectrumAxis.y(Float($0), height: size.height) }
        // Close enough that two tags on the same side of their lines would
        // collide: push them apart — background below its line, threshold above
        // its own — so both stay readable when the noise reaches the threshold.
        let crowded: Bool = {
            guard let a = yBackground, let b = yThreshold else { return false }
            return abs(a - b) < 10
        }()

        if let y = yBackground, let db = backgroundDbfs {
            line(db, AstarColor.markLine, dash: [2, 3])
            // Above its line normally; below when crowded, or when the line
            // rides so high there is no room for a tag over it.
            tag(
                "background \(SpectrumAxis.dbfsLabel(Double(db)))",
                color: AstarColor.secondary, y: y, trailing: false, below: crowded || y <= 14,
                size: size)
        }
        if let y = yThreshold, let db = thresholdDbfs {
            line(Float(db), AstarColor.warn.opacity(0.8), dash: [4, 3])
            // Above the line unless it rides too high to fit a tag there; when
            // that happens and the two are crowded, drop further so the
            // background's own below-tag still has its row.
            let below = y <= 14
            tag(
                "threshold \(SpectrumAxis.dbfsLabel(db))",
                color: AstarColor.warn, y: y, trailing: true, below: below,
                gap: below && crowded ? 13 : 2, size: size)
        }
    }

    /// One full-width horizontal reference line at `db`.
    private func line(_ db: Float, _ color: Color, dash: [CGFloat]) -> some View {
        HLineShape(fraction: SpectrumAxis.y(db, height: 1))
            .stroke(color, style: StrokeStyle(lineWidth: 1, dash: dash))
    }

    /// A reference line's caption, hugging one edge and clearing its line.
    private func tag(
        _ text: String, color: Color, y: CGFloat, trailing: Bool, below: Bool,
        gap: CGFloat = 2, size: CGSize
    ) -> some View {
        let anchor: UnitPoint =
            below
            ? (trailing ? .topTrailing : .topLeading)
            : (trailing ? .bottomTrailing : .bottomLeading)
        // Clear of the frequency ticks along the bottom: a line down at the
        // canvas floor would otherwise print its tag straight through them.
        let baseline = min(y + (below ? gap : -gap), size.height - 12)
        return Text(text).font(.astarFixed(9)).foregroundColor(color)
            .pinned(anchor, at: CGPoint(x: trailing ? size.width - 2 : 2, y: baseline))
            // Decorative (astar-a9c3 F5), as when it was drawn into the
            // graph; the slider under the graph speaks the threshold.
            .accessibilityHidden(true)
    }
}

/// One notch marker, in either view of the mic analyzer's graph: where it
/// sits, its frequency, and how its label (if it gets one) is anchored.
struct NotchMarker {
    let fraction: CGFloat
    let x: CGFloat
    let hz: Double
    let label: UnitPoint?

    /// Every notch gets its marker line; a label only when there is room
    /// for it. Notches cluster (a hum comb puts several within a few tens
    /// of Hz), and stacked labels overprint into a smear — so labels go
    /// left to right and one is skipped when it would land within
    /// `labelGap` points of the last one drawn.
    ///
    /// `place` says how far across a frequency is, 0 to 1. One it has no
    /// answer for is left out.
    static func markers(
        _ peaks: [Double], width: CGFloat, place: (Double) -> Double?
    ) -> [NotchMarker] {
        let labelGap: CGFloat = 22
        var lastLabelX: CGFloat = -.infinity
        return placed(peaks, place).map { f, fraction in
            let x = fraction * width
            let hasRoom = x - lastLabelX >= labelGap
            if hasRoom { lastLabelX = x }
            return NotchMarker(
                fraction: fraction, x: x, hz: f,
                label: hasRoom ? UnitPoint(x: anchor(at: x, width: width), y: 0) : nil)
        }
    }

    /// The same for the 3D graph, whose front edge does not always reach from
    /// side to side: `x` turns a place along it into points.
    ///
    /// A label needs 3 points on both sides, by `labelWidth`, how wide a
    /// frequency's label is, and it must pass `isReadable`. Which of two that
    /// are too close goes is always the same one, so that labels don't come
    /// and go again and again as the graph turns. The ones the graph has when
    /// it is not turned stay longest, the first and the last of them before
    /// the others. A label that can't be read takes no room from another.
    static func markers(
        _ peaks: [Double], width: CGFloat, labelWidth: (Double) -> CGFloat,
        x: (CGFloat) -> CGFloat, isReadable: (NotchMarker) -> Bool = { _ in true },
        place: (Double) -> Double?
    ) -> [NotchMarker] {
        let placed = placed(peaks, place)
        /// Each label's marker and ends, with the line of `fraction` at `x`.
        func labelled(_ x: (CGFloat) -> CGFloat) -> [(NotchMarker, ClosedRange<CGFloat>)] {
            placed.map { f, fraction in
                let (x, room) = (x(fraction), labelWidth(f))
                let anchor = slidAnchor(
                    at: x, from: fraction * width, width: width, labelWidth: room)
                let start = x - room * anchor
                return (
                    NotchMarker(
                        fraction: fraction, x: x, hz: f, label: UnitPoint(x: anchor, y: 0)),
                    start...(start + room)
                )
            }
        }

        // As the graph is when it is not turned, from left to right.
        var first: [Int] = []
        var end = -CGFloat.infinity
        for (i, label) in labelled({ $0 * width }).enumerated()
        where label.1.lowerBound - end >= 3 {
            first.append(i)
            end = label.1.upperBound
        }
        let ends = first.count > 1 ? [first[0], first[first.count - 1]] : first
        let order =
            ends + first.dropFirst().dropLast() + placed.indices.filter { !first.contains($0) }

        let all = labelled(x)
        var before: [ClosedRange<CGFloat>] = []
        var shown: Set<Int> = []
        // A number that is hidden for lack of room still holds its place against
        // those after it. If it gave its place up, one of them would come when
        // it goes and go when it comes back, all through a turn.
        for i in order where isReadable(all[i].0) {
            let label = all[i].1
            if before.allSatisfy({
                label.lowerBound - $0.upperBound >= 3 || $0.lowerBound - label.upperBound >= 3
            }) {
                shown.insert(i)
            }
            before.append(label)
        }
        return all.indices.map { i in
            let marker = all[i].0
            return shown.contains(i)
                ? marker
                : NotchMarker(fraction: marker.fraction, x: marker.x, hz: marker.hz, label: nil)
        }
    }

    /// The notches that have a place, from left to right.
    private static func placed(
        _ peaks: [Double], _ place: (Double) -> Double?
    ) -> [(hz: Double, fraction: CGFloat)] {
        peaks.compactMap { f in place(f).map { (f, CGFloat($0)) } }.sorted { $0.1 < $1.1 }
    }

    /// The part of a label that goes on its line at `x`: its middle, or its
    /// end where the line is within 16 points of the graph's side.
    private static func anchor(at x: CGFloat, width: CGFloat) -> CGFloat {
        x < 16 ? 0 : (x > width - 16 ? 1 : 0.5)
    }

    /// The same in a graph that has turned, which took the line from `flat` to
    /// `x`. A label that had its end on the line lets the line slide to its
    /// middle before it moves along with it, so it never jumps. No label
    /// leaves the graph.
    private static func slidAnchor(
        at x: CGFloat, from flat: CGFloat, width: CGFloat, labelWidth: CGFloat
    ) -> CGFloat {
        let end = anchor(at: flat, width: width)
        let slid = min(1, abs(x - flat) / (labelWidth / 2))
        let along = end + (0.5 - end) * slid
        return max(1 - (width - x) / labelWidth, min(x / labelWidth, along))
    }
}

/// Overlays TWO peak-held dBFS spectra on one shared log-frequency / −120…0 dBFS
/// canvas for the in-call view (astar-8b5b): TX red, RX green, each a tinted line
/// over a faint fill, with a small TX/RX legend. Reuses `SpectrumAxis` so it
/// agrees exactly with the single-series mic-analyzer canvas. Empty series (e.g.
/// `NullStation`, or the engine not yet delivering) simply draw nothing.
struct OverlaidSpectrumCanvas: View {
    let tx: [Float]
    let rx: [Float]
    /// The top of the band both cover. Unknown, no frequency is marked.
    let topHz: Double?

    private let txColor = AstarColor.transmit
    private let rxColor = AstarColor.receive

    var body: some View {
        ZStack {
            ZStack {
                SpectrumGridlines()
                // RX first (underneath), then TX on top, matching the
                // LevelGraph/VU ordering so the keyed (TX) trace stays
                // visible over RX.
                series(rx, color: rxColor)
                series(tx, color: txColor)
            }
            // The shapes do not clip on their own; a gridline on the top
            // edge shows only its lower half. The labels sit inside the
            // edges already, and stay out of the clipped layer.
            .clipped()
            let binCount = max(tx.count, rx.count)
            if binCount > 1, let topHz {
                SpectrumFrequencyTicks(binCount: binCount, topHz: topHz)
            }
        }
        // Drawn as one flat layer, as the old drawing-context view was:
        // labels land on the same pixels and gradients within one level.
        // Mac and iPhone only; Android draws its own (see GraphShapes.swift).
        .drawingGroup()
        .overlay(alignment: .topLeading) { SpectrumLegend() }
    }

    @ViewBuilder
    private func series(_ bins: [Float], color: Color) -> some View {
        SpectrumSeriesShape(bins: bins, filled: true)
            .fill(
                LinearGradient(
                    colors: [color.opacity(0.28), color.opacity(0.04)],
                    startPoint: .top, endPoint: .bottom))
        SpectrumSeriesShape(bins: bins, filled: false)
            .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
    }
}

/// The TX/RX colour key both views of the call spectrum carry in their top
/// left corner.
struct SpectrumLegend: View {
    var body: some View {
        HStack(spacing: 10) {
            legendChip("TX", AstarColor.transmit)
            legendChip("RX", AstarColor.receive)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        // astar-a9c3 F5: decorative — see LevelGraphView's identical legend.
        .accessibilityHidden(true)
    }

    private func legendChip(_ label: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
                .font(.astar(.caption2, .semibold, face: .mono))
                .foregroundStyle(AstarTone.secondary)
        }
    }
}
