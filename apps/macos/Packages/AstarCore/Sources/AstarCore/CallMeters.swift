// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation
import Observation

/// High-churn live telemetry — the VU levels and round-trip time — split off
/// `CallSession` so their ~20 Hz poll updates re-render only the small views
/// that display them (astar-3e04). When these lived as published fields on
/// the session, every tick invalidated every view observing it: the whole
/// popover re-laid-out 20×/s for hours, saturating the main thread and
/// eventually beach-balling.
///
/// Levels are quantized to 0.5 dB before they are stored, so mic/rx noise-floor
/// jitter below a visible step publishes nothing at all. Consumers that need
/// the raw level (the VOX gate, the rx-activity gate) read the snapshot
/// directly inside `poll()` and never see the quantization.
@Observable
public final class CallMeters {
    /// Instantaneous TX level (dBFS), post-gate: floored while unkeyed.
    public private(set) var txDB: Float = -60
    /// Instantaneous RX level (dBFS).
    public private(set) var rxDB: Float = -60
    /// ~250 ms peak-held TX/RX levels for the VU meters (astar-f78a).
    public private(set) var txDBHeld: Float = -60
    public private(set) var rxDBHeld: Float = -60
    /// Continuous mic input PEAK (dBFS), metered even while unkeyed.
    public private(set) var inputDB: Float = -60
    /// The loudness VOX judges (dBFS, mean power over 50 ms) — drives the VOX
    /// calibration meter, so the bar crosses the threshold mark exactly when
    /// VOX would. The gate itself reads the raw snapshot.
    public private(set) var voxDB: Float = -60
    /// Round-trip time to the peer, when the call has measured one.
    public private(set) var rttMS: Int?
    /// The receive path's health, behind the call-quality line (iax-rxjb).
    /// One `Equatable` value rather than six fields so the line re-renders on
    /// a real change and not once per poll — the same publish-on-change rule
    /// the levels above follow.
    public private(set) var rxQuality: RxQuality = .idle

    /// Raw, unquantized instantaneous levels, the ones `levels` samples
    /// (astar-3458: the 0.5 dB grid turned the graph's trace into
    /// staircases). Deliberately NOT observed: they change on every poll and
    /// would reintroduce exactly the churn this class exists to stop.
    @ObservationIgnored public private(set) var rawTxDB: Float = -60
    @ObservationIgnored public private(set) var rawRxDB: Float = -60

    /// How many samples the level graph shows: one per poll at 20 Hz, so 40
    /// is the 2 s window Rob settled on (astar-5879).
    public static let levelHistoryCapacity = 40

    /// The level graph's scrolling history, one sample per poll tick. Only
    /// the graph reads it, so the 20 Hz writes redraw the graph and nothing
    /// else. Kept here rather than sampled by the view on a clock of its own,
    /// so the graph needs no `TimelineView`.
    public private(set) var levels = LevelHistory(capacity: CallMeters.levelHistoryCapacity)

    /// Snap a dB level to the 0.5 dB display grid. Anything finer is invisible
    /// on a meter but would churn SwiftUI on every poll tick.
    static func quantize(_ db: Float) -> Float { (db * 2).rounded() / 2 }

    /// Advance from one poll tick, publishing only fields that visibly moved.
    func update(
        txDB: Float, rxDB: Float, inputDB: Float, voxDB: Float = -60,
        txDBHeld: Float, rxDBHeld: Float, rttMS: Int?
    ) {
        rawTxDB = txDB
        rawRxDB = rxDB
        let tx = Self.quantize(txDB)
        let rx = Self.quantize(rxDB)
        let input = Self.quantize(inputDB)
        let vox = Self.quantize(voxDB)
        let txHeld = Self.quantize(txDBHeld)
        let rxHeld = Self.quantize(rxDBHeld)
        if self.txDB != tx { self.txDB = tx }
        if self.rxDB != rx { self.rxDB = rx }
        if self.inputDB != input { self.inputDB = input }
        if self.voxDB != vox { self.voxDB = vox }
        if self.txDBHeld != txHeld { self.txDBHeld = txHeld }
        if self.rxDBHeld != rxHeld { self.rxDBHeld = rxHeld }
        if self.rttMS != rttMS { self.rttMS = rttMS }
    }

    /// Add one poll tick's raw levels to `levels`. Transmit is the mic only
    /// while `keyed`, else the floor: the mic stays open for metering and
    /// never reads silence. Written only when the history really moves, so a
    /// quiet floor that is already full of −60 writes nothing.
    func sampleLevels(keyed: Bool) {
        var next = levels
        next.append(tx: keyed ? rawTxDB : -60, rx: rawRxDB)
        if next != levels { levels = next }
    }

    /// Empty `levels`, for a poll loop that is starting again: the time
    /// since it stopped is not in the samples, so the old ones go.
    func resetLevels() {
        if levels.count > 0 { levels = LevelHistory(capacity: levels.capacity) }
    }

    /// Advance the receive-path health from one poll tick.
    func update(quality: RxQuality) {
        if rxQuality != quality { rxQuality = quality }
    }
}
