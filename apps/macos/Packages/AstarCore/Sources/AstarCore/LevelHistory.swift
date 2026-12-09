// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

/// The last `capacity` transmit and receive levels (dBFS, −60…0), oldest
/// first: what the level graph draws.
///
/// A plain value, so it is easy to test and to hand a view. Appending to a
/// full history drops the oldest sample, which is what makes the graph
/// scroll. `tx` and `rx` always hold the same number of samples.
public struct LevelHistory: Equatable, Sendable {
    /// How many samples the history keeps (at least 1).
    public let capacity: Int
    /// Transmit levels, oldest first.
    public private(set) var tx: [Float] = []
    /// Receive levels, oldest first.
    public private(set) var rx: [Float] = []

    /// A history holding at most `capacity` samples (clamped to at least 1).
    public init(capacity: Int) {
        self.capacity = max(1, capacity)
        tx.reserveCapacity(self.capacity)
        rx.reserveCapacity(self.capacity)
    }

    /// Add one sample of each, dropping the oldest when full.
    public mutating func append(tx txDB: Float, rx rxDB: Float) {
        tx.append(txDB)
        rx.append(rxDB)
        let excess = tx.count - capacity
        if excess > 0 {
            tx.removeFirst(excess)
            rx.removeFirst(excess)
        }
    }

    /// Number of samples currently held.
    public var count: Int { tx.count }
}
