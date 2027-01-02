// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import Foundation
import Observation

/// The app-global "Spectrum decay" preference (astar-68a6): a single dB/second
/// value that drives BOTH the engine peak-hold decay (via
/// `CallSession.setSpectrumDecay`) and astar's inactive-trace fade in
/// `CallSpectrum`, so the two stay in lockstep. Stored as a global UserDefaults
/// key (`@AppStorage`), NOT per-Setup / per-mic-profile. Default 800 dB/s.
public enum SpectrumDecayPref {
    /// Global UserDefaults key. The Settings slider binds this via `@AppStorage`.
    static let key = "ui.spectrumDecayDbPerSec"
    /// Default on a fresh install (matches the engine's own default,
    /// iax-fbea: 800 dB/s — full-scale to floor in ~0.15 s).
    static let defaultValue: Double = 800
    /// Slider bounds + step. (Engine clamps at 1600 dB/s.)
    static let range: ClosedRange<Double> = 50...1600
    static let step: Double = 25

    /// Read the persisted value, falling back to the default when unset (the
    /// key is absent on first launch → `double(forKey:)` returns 0).
    public static func current(_ defaults: UserDefaults = ProcessStorage.defaults) -> Double {
        defaults.object(forKey: key) == nil ? defaultValue : defaults.double(forKey: key)
    }
}

/// The app-global "3D noise floor" preference: how loud sound has to be, in
/// dBFS, before the 3D call spectrum lifts it off the ground. Stored like
/// `SpectrumDecayPref`, so it is exported with the other interface settings.
enum Spectrum3DFloorPref {
    static let key = "ui.spectrum3DFloorDb"
    static let defaultValue = Double(RidgeScale.call.floor)
    static let range: ClosedRange<Double> = -80 ... -30
    static let step: Double = 5

    /// `stored` as a floor that can be drawn. An imported file can hold any
    /// number, so it goes to the nearest of the slider's steps.
    static func valid(_ stored: Double) -> Double {
        guard !stored.isNaN else { return defaultValue }
        let stepped = (stored / step).rounded() * step
        return min(range.upperBound, max(range.lowerBound, stepped))
    }

    /// The floor as written beside the slider, with a real minus sign.
    static func shown(_ floor: Double) -> String { "\u{2212}\(Int(-floor)) dB" }

    /// The floor as VoiceOver says it.
    static func spoken(_ floor: Double) -> String { "\(Int(floor)) decibels" }
}

/// The angle the 3D spectrum was last turned to, in degrees, for both panes.
/// Stored like `Spectrum3DFloorPref`. Nothing is stored for a graph that was
/// never turned, or was reset: it is drawn at the standard angle.
enum SpectrumCameraPref {
    static let elevationKey = "ui.spectrum3DElevation"
    static let turnKey = "ui.spectrum3DTurn"

    /// What is stored as an angle that can be drawn. An imported file can hold
    /// any number.
    static func camera(elevation: Double?, turn: Double?) -> RidgeCamera {
        RidgeCamera(
            nearestElevation: elevation ?? RidgeCamera.standard.elevation,
            turn: turn ?? RidgeCamera.standard.turn)
    }

    /// `value` as the preferences read it, or nothing where the key holds
    /// `text` that is not a number: they read that as 0. Swift takes "nan" and
    /// "inf" for numbers, and they don't.
    static func number(_ value: Double?, storedAs text: String?) -> Double? {
        if let text, Double(text)?.isFinite != true { return nil }
        return value
    }
}

/// The app-global "3D colors" preference: what the colours of the 3D
/// spectrum tell you. Stored by name, like `Spectrum3DFloorPref`; a name
/// astar doesn't know reads as `signal`, the default.
enum RidgeColors: String, CaseIterable {
    /// Greens for received sound and reds for sent, each changing with
    /// loudness.
    case signal
    /// One ramp for both directions, which shows loudness only.
    case rainbow

    static let key = "ui.spectrum3DColors"

    var title: String {
        switch self {
        case .signal: return "Green / red"
        case .rainbow: return "Rainbow"
        }
    }
}

/// The app-global "3D style" preference: how the ridges of the 3D spectrum
/// are drawn, in a call and in the mic analyzer. Stored by name, like
/// `RidgeColors`; a name astar doesn't know reads as `outlines`, the default.
///
/// From straight above the graph is a colored map, and all of them look the
/// same.
enum RidgeLook: String, CaseIterable {
    /// Colored lines over the floor's dark color.
    case outlines
    /// Filled with the sound's own color.
    case solid
    /// Filled with less of it, so that the lines stand out.
    case tinted
    /// Filled with the sound's own color, under lines much darker than it.
    case darkLines

    static let key = "ui.spectrum3DStyle"

    var title: String {
        switch self {
        case .outlines: return "Outlines"
        case .solid: return "Solid"
        case .tinted: return "Tinted"
        case .darkLines: return "Dark lines"
        }
    }

    /// How much of the sound's own color is inside a ridge, 0 to 1. The rest
    /// is the floor's.
    var fill: Float {
        switch self {
        case .outlines: return 0
        case .solid, .darkLines: return 1
        case .tinted: return 0.45
        }
    }

    /// What a line's red, green and blue are multiplied by.
    var lineBrightness: Float { self == .darkLines ? 0.25 : 1 }
}

/// The app-global "Updates" and "3D history" preferences: how often the
/// graph is redrawn, and how much of the past the 3D view shows. Stored like
/// `SpectrumDecayPref`. `SpectrumPace` turns the two into a pace, and reads a
/// number it doesn't offer as the default.
enum SpectrumPacePref {
    static let updatesKey = "ui.spectrumUpdatesPerSec"
    static let secondsKey = "ui.spectrum3DSeconds"
}

/// Drives the in-call "Levels & Spectrum" graph, 2D and 3D (astar-8b5b): polls the
/// live TX/RX voice-band spectra 30 or 60 times a second (`SpectrumPacePref`), but
/// ONLY while the disclosure is open AND a call is connected. Mirrors
/// `MicCharacterization`'s poll loop. The 2D traces show the newest reading; the 3D
/// view's history gets every frame the engine made since the last poll, on the clock
/// rather than by counting polls. Zero cost when idle: `stop()` invalidates the
/// timer and clears the published bins and the 3D view's history, so nothing is
/// drawn on collapse / disconnect / disappear.
@MainActor
@Observable
final class CallSpectrum {
    private(set) var tx: [Float] = []
    private(set) var rx: [Float] = []
    /// The last few seconds of whichever direction was current, for the 3D
    /// view. Kept only between `start()` and `stop()`.
    private(set) var history = SpectrumHistory()

    /// The top of the band the bins cover, in Hz, as the engine gives it.
    private(set) var topHz: Double?

    @ObservationIgnored private weak var session: CallSession?
    /// Readable so tests can check that only one is ever running.
    @ObservationIgnored private(set) var timer: Timer?
    @ObservationIgnored private var pace = SpectrumPace()
    /// Counts the starts and stops, so a tick knows whether its own timer is
    /// still the running one.
    @ObservationIgnored private var run = 0

    /// The time in seconds, on a clock that only runs forward. Tests set
    /// their own.
    @ObservationIgnored var clock: () -> Double = { ProcessInfo.processInfo.systemUptime }
    @ObservationIgnored private var lastPoll = 0.0
    /// Which signal's frames the history gets, and how far they are read:
    /// `.max` until the first poll, which starts from then.
    @ObservationIgnored private var readsSent = false
    @ObservationIgnored private var cursor = UInt64.max
    /// How many frames the engine makes in a second, as it gives it.
    @ObservationIgnored private var framesPerSecond: Double?

    func attach(session: CallSession) { self.session = session }

    /// Begin polling the TX/RX spectra at `pace`, with an empty history. Safe
    /// to call repeatedly: the last timer goes before a new one is made, which
    /// is also how a changed pace takes effect. Callers gate this on "expanded
    /// AND connected".
    func start(pace: SpectrumPace) {
        timer?.invalidate()
        run += 1
        self.pace = pace
        readsSent = session?.ptt ?? false
        cursor = .max
        lastPoll = clock()
        history = SpectrumHistory(pace: pace, framesPerSecond: framesPerSecond)
        readBand()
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

    /// Stop polling and clear the bins and the history, so the graph goes blank.
    func stop() {
        timer?.invalidate()
        timer = nil
        run += 1
        tx = []
        rx = []
        topHz = nil
        framesPerSecond = nil
        history.clear()
    }

    /// Ask the engine what band its bins cover, and how many frames it makes.
    /// The answers stand while it has none, so the marks stay put as a call
    /// ends. Ridges from another band would sit over the wrong marks, so a
    /// change forgets them.
    private func readBand() {
        let top = (try? session?.callSpectrumTopHz()) ?? topHz
        let rate = (try? session?.callSpectrumFramesPerSecond()) ?? framesPerSecond
        guard top != topHz || rate != framesPerSecond else { return }
        if top != topHz { topHz = top }
        framesPerSecond = rate
        history = SpectrumHistory(pace: pace, framesPerSecond: rate)
    }

    /// Take one reading of each direction. Internal so tests can call it
    /// without the timer.
    func poll() {
        guard let session else {
            tx = []
            rx = []
            return
        }
        readBand()
        // TX: the engine HOLDS the tx spectrum when unkeyed (the tap is only fed
        // while transmitting), so gate on the clean `ptt` boolean and fade it out
        // here when unkeyed — at the app-global "Spectrum decay" rate (astar-68a6)
        // so the fade matches the engine's active decay.
        let fadePerTick = Float(SpectrumDecayPref.current() * pace.interval)
        let keyed = session.ptt
        tx = keyed ? ((try? session.txSpectrum()) ?? []) : Self.decayed(tx, fadePerTick)
        // RX: the engine feeds the rx analyzer the silence of underruns too
        // (iax-f53f), so the live spectrum decays to the floor on its own when
        // the far end stops. Just show it live and hide it once it's all at the
        // floor — no gating or fade hacks, so no stutter / freeze / abrupt stop.
        rx = Self.hideIfFloor((try? session.rxSpectrum()) ?? [])
        readFrames(keyed: keyed)
    }

    /// Give the history every frame of the current signal since the last poll.
    /// It follows `ptt`, not the fading transmit trace. In 2D too, so that
    /// switching to 3D shows the past at once.
    ///
    /// At the first poll after a switch the signal that was current still has
    /// its last frames to give. What the other one did until then is skipped.
    private func readFrames(keyed: Bool) {
        guard let session else { return }
        let read = readsSent ? session.txSpectrumFrames : session.rxSpectrumFrames
        let found = (try? read(cursor)) ?? (frames: [], next: cursor)
        cursor = found.next
        let time = clock()
        history.append(
            found.frames, isTransmit: readsSent, elapsed: time - lastPoll,
            decay: SpectrumDecayPref.current())
        lastPoll = time
        if keyed != readsSent {
            readsSent = keyed
            let other = keyed ? session.txSpectrumFrames : session.rxSpectrumFrames
            cursor = (try? other(.max))?.next ?? .max
        }
    }

    /// `bins`, or `[]` once they've all reached the floor so the canvas hides the
    /// trace. Empty in → empty out.
    static func hideIfFloor(_ bins: [Float]) -> [Float] {
        bins.allSatisfy { $0 <= floorDBFS } ? [] : bins
    }

    /// Floor (dBFS) a faded bin clamps to — matches the engine's
    /// `SPECTRUM_FLOOR_DBFS`. A trace of all-floor bins reads as silent.
    private static let floorDBFS: Float = -120

    /// Fade `bins` one tick toward the floor at `fadePerTick` dB/tick (the
    /// configured dB/s × the poll interval, so it tracks the engine's active
    /// decay); returns `[]` once every bin has reached the floor so the canvas
    /// stops drawing the trace.
    static func decayed(_ bins: [Float], _ fadePerTick: Float) -> [Float] {
        guard !bins.isEmpty else { return [] }
        let next = bins.map { max(floorDBFS, $0 - fadePerTick) }
        return next.allSatisfy { $0 <= floorDBFS } ? [] : next
    }
}
