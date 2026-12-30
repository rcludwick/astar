// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import Foundation
import Observation

/// Drives the Mic Analyzer pane: opens the monitor mic lane, polls the live
/// spectrum 30 or 60 times a second (`SpectrumPacePref`), runs `characterize()`
/// (with a short stay-silent capture), and saves/recalls named per-device
/// profiles. Holds a weak `CallSession` (the single station owner).
///
/// The engine has a new frame of the microphone about 31 times a second (one
/// every 256 samples at 8 kHz), whatever the pace. The 3D view's history gets
/// every one of them, on the clock. The background line counts polls, which
/// come at a steady pace, so a reading seen twice, or missed, changes no
/// timing there.
@MainActor
@Observable
final class MicCharacterization {
    private(set) var spectrum: [Float] = []
    /// The last few seconds of the microphone, for the 3D view. Empty until
    /// the microphone delivers sound.
    private(set) var history = SpectrumHistory(framesPerSecond: usualFramesPerSecond)
    /// The top of the band `spectrum` covers, in Hz, as the engine gives it.
    private(set) var spectrumTopHz: Double?
    var selectedInput: String?
    /// Whether System Default is chosen only because the microphone before it
    /// was missing. Means nothing while a microphone is chosen.
    @ObservationIgnored private var fellBack = false
    var harmonicComb = false
    /// The ABSOLUTE level (dBFS) a bin must exceed to be notched. Analyze
    /// passes it to the characterizer, and the canvas draws it as a flat line
    /// on the same axis the spectrum is drawn on — the engine measures a bin
    /// in the display's own sinusoid normalisation, so a tone that shows above
    /// the line is above it for the detector too. Nothing to estimate: the two
    /// sides read one scale.
    var thresholdDbfs: Double = -60
    /// The scan-band median of the live spectrum, averaged over the last
    /// second of polls, so the background line the canvas draws
    /// from it holds still instead of jittering with the peak hold. This is
    /// the ambient noise the mic is sitting in — informational, and no longer
    /// part of the threshold, which is now absolute. `nil` until the mic
    /// delivers bins; reset when the device changes.
    private(set) var floorMedianDb: Float?
    @ObservationIgnored private var floorMean = RollingMean(
        window: SpectrumPace().updatesPerSecond)
    /// The characterizer scans 100–3800 Hz; the background line reads the same
    /// band of the DISPLAY spectrum. It is a display-side reading: the live
    /// analyzer's bins are coarser (2048-point FFT, max-folded into log bins,
    /// peak-held) than the detector's own FFT, so for broadband noise this
    /// line reads several dB above the detector's floor. The threshold line
    /// is exact for tones; this one is a guide.
    private static let scanLoHz = 100.0, scanHiHz = 3800.0
    /// User-entered label for the profile being saved, e.g. "fake icom".
    var profileName = ""
    /// Set to ask the view to move keyboard focus to the name field. Claimed
    /// (read and cleared) only through `consumeNameFocus()` — the view never
    /// writes this directly, so the claim logic lives in one place instead of
    /// being reimplemented at every call site (the iOS port included). A
    /// consumed flag rather than a `.onChange`-only signal: `startNew` sets
    /// this and then shows the pane, which can mount the view synchronously
    /// in the same call — the view is BORN with the flag already true, so
    /// `.onChange` alone would never see it change. Claiming from `.onAppear`
    /// too is what catches that case; mirrors `SetupController.focusNewID`.
    private(set) var nameFocusPending = false
    /// True while a stay-silent capture is in progress (drives the spinner).
    private(set) var analyzing = false
    private(set) var lastError: String?
    private(set) var lastJSON: String?
    private(set) var floorReadout: String?
    /// Notch frequencies (Hz) the saved profile would filter — shown as markers.
    private(set) var detectedPeaks: [Double] = []
    private(set) var saved = false
    /// Whether the profile the last `save` wrote filters nothing — a clean mic
    /// at this threshold. Drives the confirmation copy; a legitimate result,
    /// not a failure.
    private(set) var savedPassThrough = false

    /// Seconds of silence to buffer before characterizing.
    static let captureSeconds: TimeInterval = 1.5
    /// Max ~0.7 s retries while the monitor warms up on a cold first open.
    private static let maxAnalyzeAttempts = 8

    /// Set by the controller; leaves the analyzer pane (`AppNavigation.goBack`).
    /// Leaving tears down the monitor via the view's `onDisappear`.
    @ObservationIgnored var onClose: (() -> Void)?

    @ObservationIgnored private weak var session: CallSession?
    /// Readable so tests can check that only one is ever running.
    @ObservationIgnored private(set) var timer: Timer?
    @ObservationIgnored private var pace = SpectrumPace()
    /// The microphone `start` was last called for. The picker has already
    /// changed `selectedInput` by the time it calls `start`.
    @ObservationIgnored private var startedInput: String?
    /// Counts the starts and stops, so a tick knows whether its own timer is
    /// still the running one.
    @ObservationIgnored private var run = 0
    /// The time in seconds, on a clock that only runs forward. Tests set
    /// their own.
    @ObservationIgnored var clock: () -> Double = { ProcessInfo.processInfo.systemUptime }
    @ObservationIgnored private var lastPoll: Double?
    /// How far the microphone's frames are read: `.max` until the first poll,
    /// which starts from then.
    @ObservationIgnored private var cursor = UInt64.max
    /// How many of them the engine makes in a second, until it says: the
    /// monitor runs at 8 kHz.
    @ObservationIgnored private var framesPerSecond = usualFramesPerSecond
    private static let usualFramesPerSecond = 31.25
    @ObservationIgnored private var captureWork: DispatchWorkItem?
    @ObservationIgnored private var analyzeAttempt = 0
    /// True while we hold a monitor retain, so `stop()` releases exactly once
    /// (and never under-releases if `start` failed before retaining).
    @ObservationIgnored private var holdsMonitor = false

    func attach(session: CallSession) { self.session = session }

    /// Leave the analyzer pane. Teardown happens in `stop()` via the view's
    /// `onDisappear`. The pane's own way out is the header's Back chevron; this
    /// is the model-level equivalent for anything that has only the model.
    func requestClose() { onClose?() }

    /// A call has the microphone, so there is nothing to show or analyze until
    /// it ends. Then the microphone opens by itself (`CallSession.poll()`).
    var waitsForCall: Bool { session?.micMonitorWaitsForCall ?? false }

    /// Why the microphone did not open, or `nil`.
    var openError: String? { session?.micMonitorError }

    /// Whether there's a fresh characterization ready to save.
    var hasResult: Bool { lastJSON != nil }

    /// Save is allowed once a capture has produced a result, a device is chosen,
    /// and the profile has a name.
    var canSave: Bool {
        !analyzing && hasResult && selectedInput != nil
            && !profileName.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: - Monitor lifecycle

    /// Start monitoring `input` and polling the spectrum. Safe to call repeatedly;
    /// calling it with a different device switches the mic being monitored.
    /// Without a `pace` it keeps the one it has.
    func start(input: String?, pace: SpectrumPace? = nil) {
        // A different microphone has a different floor: start its average fresh
        // rather than dragging the previous device's second along. Its sound
        // must not join the last one's in the 3D view either. A new pace
        // changes how many readings make up a second.
        let pace = pace ?? self.pace
        if input != startedInput || pace != self.pace {
            self.pace = pace
            forgetSound()
        }
        startedInput = input
        selectedInput = input
        // Best-effort: a cold first open can fail/race the capture device here
        // (the pane shows why, from `openError`), and during a call it waits.
        // The poll timer runs regardless — so the spectrum reflects the mic the
        // instant it starts delivering — and `analyze()` re-asserts the monitor on
        // each retry until it's live. (Don't early-return on failure; that left
        // the timer uninstalled, so the first analyze could never recover.)
        //
        // Retain (not raw start) on the FIRST start so the lane is shared with the
        // VOX calibration meter: whichever opens it first owns the open, and
        // neither closing pulls the mic from the other. One retain per start()
        // would leak holds, so once we hold one, a later start() asks the engine
        // to move the lane to `input` instead — that is what makes the device
        // picker change the stream and not just the label. Naming the same device
        // is a no-op down in the station.
        if !holdsMonitor {
            try? session?.monitorRetain(input: input)
            holdsMonitor = true
        } else {
            try? session?.monitorStart(input: input)
        }
        timer?.invalidate()
        run += 1
        timer = Timer.scheduledTimer(withTimeInterval: pace.interval, repeats: true) {
            [weak self, run] _ in
            Task { @MainActor in
                // A tick already queued when `stop()` or another `start()`
                // ran must not poll: it would put back what they cleared.
                guard let self, self.run == run else { return }
                self.poll()
            }
        }
    }

    /// Forget what was heard so far: the 3D view's history and the background
    /// line's average, both sized for the present pace.
    private func forgetSound() {
        history = SpectrumHistory(pace: pace, framesPerSecond: framesPerSecond)
        cursor = .max
        lastPoll = nil
        floorMean = RollingMean(window: pace.updatesPerSecond)
        floorMedianDb = nil
    }

    /// Stop polling, cancel any capture, and release the monitor mic lane.
    func stop() {
        cancel()
        timer?.invalidate()
        timer = nil
        run += 1
        if holdsMonitor {
            try? session?.monitorRelease()
            holdsMonitor = false
        }
        spectrum = []
        spectrumTopHz = nil
        forgetSound()
    }

    /// Take one reading. Internal so tests can call it without the timer.
    func poll() {
        guard let s = try? session?.micSpectrum() else { return }
        // At 60 a second every other reading is one it has already seen, and
        // the 2D graph need not be drawn again for it.
        if s != spectrum { spectrum = s }
        readBand()
        readFrames()
        let delivering = Self.isDelivering(s)
        // Only average bins the mic is actually delivering. Before the
        // capture device starts (or on a cold open) every bin reads the
        // display's -120 dBFS empty value; folding those into the mean would
        // drag the background line down to the floor for a second after the
        // audio arrives, and park it on the frequency ticks until then. The
        // same test `finishAnalyze` uses to decide the mic is live.
        guard delivering else { return }
        if let top = spectrumTopHz,
            let lo = SpectrumAxis.binFraction(Self.scanLoHz, binCount: s.count, topHz: top),
            let hi = SpectrumAxis.binFraction(Self.scanHiHz, binCount: s.count, topHz: top),
            let median = SpectrumFloor.scanBandMedian(s, lowFraction: lo, highFraction: hi)
        {
            floorMean.push(median)
            if floorMedianDb != floorMean.value { floorMedianDb = floorMean.value }
        }
    }

    /// Ridges from another band would sit over the wrong marks, so a change
    /// forgets them.
    private func readBand() {
        let top = (try? session?.micSpectrumTopHz()) ?? spectrumTopHz
        let rate = (try? session?.micSpectrumFramesPerSecond()) ?? framesPerSecond
        guard top != spectrumTopHz || rate != framesPerSecond else { return }
        if top != spectrumTopHz { spectrumTopHz = top }
        framesPerSecond = rate
        history = SpectrumHistory(pace: pace, framesPerSecond: rate)
    }

    /// Give the history every frame since the last poll. In 2D too, so that
    /// switching to 3D shows the past at once.
    private func readFrames() {
        guard let found = try? session?.micSpectrumFrames(after: cursor) else { return }
        cursor = found.next
        // Once the mic has started, silence is kept too: a mute switch may
        // send exactly that, and the graph must not stand still for it.
        let frames =
            history.live == nil
            ? Array(found.frames.drop { !Self.isDelivering($0) }) : found.frames
        let time = clock()
        history.append(
            frames, isTransmit: false, elapsed: time - (lastPoll ?? time),
            decay: SpectrumDecayPref.current())
        lastPoll = time
    }

    /// Whether a microphone made `bins`. Before one starts, all are at the
    /// very bottom.
    private static func isDelivering(_ bins: [Float]) -> Bool { bins.contains { $0 > -119 } }

    // MARK: - Analyze / cancel

    /// Begin a stay-silent capture: spin for `captureSeconds`, then characterize.
    func analyze() {
        guard !waitsForCall else { return }
        // Re-assert the monitor lane before capturing. The very first open can
        // race the capture device / mic-permission warmup, leaving no monitor —
        // so the first characterize returned nothing. This is idempotent (the
        // engine guards double-open) and recovers a failed/late initial start.
        start(input: selectedInput)
        captureWork?.cancel()
        saved = false
        savedPassThrough = false
        lastError = nil
        lastJSON = nil
        floorReadout = nil
        detectedPeaks = []
        analyzeAttempt = 0
        analyzing = true
        let work = DispatchWorkItem { [weak self] in self?.finishAnalyze() }
        captureWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.captureSeconds, execute: work)
    }

    private func finishAnalyze() {
        // On a cold first open the capture device hasn't started delivering yet —
        // the ring is empty and characterize returns nothing. The live spectrum
        // is the proof the mic is actually flowing (a real mic always has a noise
        // floor above the -120 dBFS empty value); retry until it's delivering or
        // we hit the attempt cap.
        let delivering = Self.isDelivering(spectrum)
        // The operator's slider level — the same number the canvas draws its
        // threshold line at, on the same scale, so the detected notches are
        // exactly the peaks standing above the line they can see. The relative
        // margin is left unset: the absolute threshold is the one that decides.
        let json =
            (try? session?.characterize(
                harmonicComb: harmonicComb, peakMarginDb: nil,
                thresholdDbfs: Float(thresholdDbfs)) ?? "")
            ?? ""
        if !delivering || json.isEmpty, analyzeAttempt < Self.maxAnalyzeAttempts {
            analyzeAttempt += 1
            // Re-attempt the monitor each retry — recovers a cold/failed initial
            // open (device warmup or the first-access mic-permission prompt).
            try? session?.monitorStart(input: selectedInput)
            let work = DispatchWorkItem { [weak self] in self?.finishAnalyze() }
            captureWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
            return
        }
        analyzing = false
        captureWork = nil
        analyzeAttempt = 0
        if json.isEmpty {
            lastError = "Couldn't analyze — try again in a quiet moment."
            return
        }
        lastJSON = json
        floorReadout = Self.readout(from: json)
        detectedPeaks = Self.peaks(from: json)
    }

    /// A person chose a microphone. A result and a name belong to one
    /// microphone, so both go. After a fallback only the result does: the name
    /// was typed for the microphone they are choosing now.
    func choose(_ input: String?) {
        guard input != selectedInput else { return }
        if selectedInput == nil && fellBack { cancel() } else { clear() }
        fellBack = false
        selectedInput = input
    }

    /// The chosen microphone is not there. A typed name stays, since nobody
    /// chose this change.
    func fallBackToSystemDefault() {
        cancel()
        fellBack = true
        selectedInput = nil
    }

    /// A blank sheet for a new profile, on `input`.
    func startAfresh(on input: String?) {
        fellBack = false
        selectedInput = input
        clear()
    }

    /// Clear the current analysis (detected notches, readout, name) so a
    /// different mic can be plugged in and tested. Leaves the monitor running.
    func clear() {
        cancel()
        profileName = ""
    }

    /// Ask the view to move keyboard focus to the name field — used by every
    /// "+" entry point, since the field itself lives in `MicAnalyzerView`.
    func requestNameFocus() { nameFocusPending = true }

    /// Claim a pending focus request: returns whether one was outstanding,
    /// and clears it either way. The view calls this from both `.onAppear`
    /// and `.onChange(of: nameFocusPending)` — the guard-and-clear lives
    /// here so there is exactly one place that can get it wrong.
    func consumeNameFocus() -> Bool {
        defer { nameFocusPending = false }
        return nameFocusPending
    }

    /// Abort an in-progress capture and discard any unsaved result.
    func cancel() {
        captureWork?.cancel()
        captureWork = nil
        analyzeAttempt = 0
        analyzing = false
        lastJSON = nil
        floorReadout = nil
        detectedPeaks = []
        saved = false
        savedPassThrough = false
        lastError = nil
    }

    // MARK: - Save / default

    /// Save the captured characterization as a new named profile in the library
    /// and select it (applies it live). The new profile's id is returned via the
    /// live selection.
    func save(now: Date) {
        guard let json = lastJSON else { return }
        let trimmed = profileName.trimmingCharacters(in: .whitespaces)
        let p = MicProfile(
            name: trimmed.isEmpty ? "Untitled" : trimmed,
            deviceName: selectedInput ?? "",
            characterizationJSON: json,
            characterizedAt: now)
        session?.saveMicProfile(p)
        session?.setMicProfileSelection(id: p.id)
        saved = true
        savedPassThrough = p.isPassThrough
    }

    // MARK: - JSON readouts (display only — application stays opaque)

    /// Notch frequencies (Hz) from the opaque engine JSON, for the spectrum
    /// markers. The engine shape is `{ "notches": [{ "freq_hz", "q" }, …] }`.
    private static func peaks(from json: String) -> [Double] {
        guard let data = json.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let notches = obj["notches"] as? [[String: Any]]
        else { return [] }
        return notches.compactMap { ($0["freq_hz"] as? NSNumber)?.doubleValue }
    }

    /// Best-effort human readout of the opaque JSON (noise floor + notches), purely
    /// for display. Tolerates unknown shapes.
    private static func readout(from json: String) -> String? {
        guard let data = json.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        var parts: [String] = []
        // "broadband" distinguishes this from the canvas's per-bin lines: this
        // is one wideband RMS number over the whole capture.
        if let floor = (obj["noise_floor_dbfs"] as? NSNumber)?.doubleValue {
            parts.append("broadband floor \(Int(floor)) dBFS")
        }
        let notches = peaks(from: json)
        parts.append(
            notches.isEmpty
                ? "nothing clears the threshold — pass-through"
                : "notch " + notches.map { String(Int($0)) }.joined(separator: ", ") + " Hz")
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
