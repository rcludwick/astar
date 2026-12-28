// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

/// How often a spectrum's graph is redrawn, and how much of the past its 3D
/// view keeps. Neither changes how many lines the 3D view has: the engine's
/// own frames decide that.
public struct SpectrumPace: Equatable, Sendable {
    /// The paces Settings → Spectrum offers.
    public static let updateChoices = [30, 60]
    public static let secondsChoices = [3, 6]

    public let updatesPerSecond: Int
    /// How long ago the back line was heard.
    public let seconds: Int

    /// A number that isn't one of the choices, which an imported file may
    /// hold, reads as the default: the first of them.
    public init(
        updatesPerSecond: Int = Self.updateChoices[0], seconds: Int = Self.secondsChoices[0]
    ) {
        self.updatesPerSecond =
            Self.updateChoices.contains(updatesPerSecond)
            ? updatesPerSecond : Self.updateChoices[0]
        self.seconds = Self.secondsChoices.contains(seconds) ? seconds : Self.secondsChoices[0]
    }

    /// Seconds from one update to the next.
    public var interval: Double { 1 / Double(updatesPerSecond) }
}

/// One line of the 3D spectrum: one of the engine's frames, which is what one
/// FFT of one signal came to.
public struct SpectrumRidge: Equatable, Sendable, Identifiable {
    /// Counts up from 0, never reused until the history is cleared.
    public let id: Int
    /// Spectrum bins in dBFS (−120…0); `[]` means silent.
    public let bins: [Float]
    /// Whether this is sent sound (otherwise received).
    public let isTransmit: Bool
    /// When it was heard, in seconds on the history's own clock
    /// (`SpectrumHistory.now`).
    public let time: Double
}

/// The recent past of a spectrum: what the 3D view draws.
///
/// The engine makes 31 or 62 frames a second, and each one becomes a line
/// with a time of its own. The app reads them 30 or 60 times a second, and
/// finds none, one or several each time, depending on how the audio device
/// hands over its sound. The lines are spaced as the frames were, not as they
/// were found.
public struct SpectrumHistory: Equatable, Sendable {
    /// The quietest value a bin can hold.
    public static let floorDBFS: Float = -120

    /// The frames a second of sound at 16 kHz, what calls run at. For as long
    /// as the engine has not said.
    public static let usualFramesPerSecond = 62.5

    /// The clock: the sum of the `elapsed` times. It starts at 0.
    public private(set) var now: Double = 0
    /// How far back it goes.
    public let seconds: Double
    /// How many frames the engine makes in a second.
    public let framesPerSecond: Double
    /// Every frame of the last `seconds`, oldest first.
    public private(set) var ridges: [SpectrumRidge] = []
    /// The newest frame, for the line at the front. It fades when no more
    /// come. `nil` before the first.
    public private(set) var live: SpectrumRidge?

    private var nextID = 0
    /// How long nothing has come.
    private var quiet: Double = 0

    /// How long nothing may come before the front line fades. An audio device
    /// can take almost as long from one piece of sound to the next.
    private static let patience = 0.1

    public init(
        seconds: Double = Double(SpectrumPace().seconds),
        framesPerSecond: Double = Self.usualFramesPerSecond
    ) {
        self.seconds = seconds
        self.framesPerSecond =
            framesPerSecond.isFinite && framesPerSecond > 0
            ? framesPerSecond : Self.usualFramesPerSecond
    }

    /// A history that holds `pace.seconds` of a signal the engine makes
    /// `framesPerSecond` of. `nil` if it has not said.
    public init(pace: SpectrumPace, framesPerSecond: Double? = nil) {
        self.init(
            seconds: Double(pace.seconds),
            framesPerSecond: framesPerSecond ?? Self.usualFramesPerSecond)
    }

    /// How long ago `ridge` was heard.
    public func age(of ridge: SpectrumRidge) -> Double { max(0, now - ridge.time) }

    /// Add what one poll found: the frames since the last one, oldest first,
    /// or none. `elapsed` is how long ago that was, in seconds.
    ///
    /// Without frames the lines still move back, and after a tenth of a second
    /// the front line falls at `decay` dB a second.
    public mutating func append(
        _ frames: [[Float]], isTransmit: Bool, elapsed: Double, decay: Double = 800
    ) {
        guard !frames.isEmpty || live != nil else { return }
        now += max(0, elapsed)
        if frames.isEmpty {
            quiet += max(0, elapsed)
            fadeLive(by: Float(decay * min(elapsed, quiet - Self.patience)))
        } else {
            quiet = 0
            add(frames, isTransmit: isTransmit, elapsed: max(0, elapsed))
        }
        let old = ridges.prefix { now - $0.time > seconds }.count
        ridges.removeFirst(old)
    }

    private mutating func add(_ frames: [[Float]], isTransmit: Bool, elapsed: Double) {
        var (time, step) = place(frames.count, elapsed: elapsed)
        for bins in frames {
            // Not even by a rounding error later than now.
            time = min(time + step, now)
            let clamped = bins.map { $0.isNaN ? Self.floorDBFS : min(0, max(Self.floorDBFS, $0)) }
            ridges.append(
                SpectrumRidge(id: nextID, bins: clamped, isTransmit: isTransmit, time: time))
            nextID += 1
        }
        live = ridges.last
    }

    /// The time before the first of `count` new lines, and the time from each
    /// line to the next.
    ///
    /// They follow the last line at the engine's own spacing. Where that comes
    /// out later than now, because the poll was early, they stand closer, as
    /// close as it takes: a line from the future would wait at the front, and
    /// more behind it, for as long as frames came too fast. Where it falls
    /// behind, they catch up so slowly that nobody sees it, or at once after a
    /// real pause in the sound.
    ///
    /// The very first may have come at any moment of the last `elapsed` seconds
    /// that their own sound does not fill. They stand in the middle of what is
    /// left, up to half a spacing back, which leaves the next ones room.
    private func place(_ count: Int, elapsed: Double) -> (start: Double, step: Double) {
        let spacing = 1 / framesPerSecond
        let length = Double(count) * spacing
        guard let last = ridges.last?.time else {
            return (now - length - min(max(0, elapsed - length), spacing) / 2, spacing)
        }
        guard now - last - length < Self.patience else {
            return (now - length, spacing)
        }
        let behind = now - last - length
        if behind < 0 { return (last, (now - last) / Double(count)) }
        return (last, spacing + 0.02 * behind / Double(count))
    }

    private mutating func fadeLive(by fall: Float) {
        guard fall > 0, let live, !live.bins.isEmpty else { return }
        let bins = live.bins.map { max(Self.floorDBFS, $0 - fall) }
        self.live = SpectrumRidge(
            id: live.id, bins: bins.allSatisfy { $0 <= Self.floorDBFS } ? [] : bins,
            isTransmit: live.isTransmit, time: live.time)
    }

    /// Forget every line and the clock, and count from 0 again.
    public mutating func clear() {
        self = SpectrumHistory(seconds: seconds, framesPerSecond: framesPerSecond)
    }
}
