// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Observation
import XCTest

@testable import AstarCore

/// The level graph's history lives on `CallMeters` and grows one sample per
/// poll tick, so the graph needs no clock of its own.
final class CallMetersLevelHistoryTests: XCTestCase {
    private var fake: FakeStation!
    private var session: CallSession!

    override func setUp() {
        super.setUp()
        fake = FakeStation()
        session = CallSession(station: fake)
    }

    func testEachPollAddsOneSample() {
        fake.snapshotToReturn = CallSnapshot(
            status: .answered, ptt: false, remotePTT: false,
            txDB: -30, rxDB: -25.3, inputDB: -30, rttMS: nil, negotiatedFormat: .slin16)
        session.poll()
        fake.snapshotToReturn.rxDB = -20.1
        session.poll()

        // Raw levels, not the 0.5 dB-quantized meter values.
        XCTAssertEqual(session.meters.levels.rx, [-25.3, -20.1])
        XCTAssertEqual(session.meters.levels.capacity, CallMeters.levelHistoryCapacity)
    }

    func testTransmitIsTheFloorUnlessKeyed() {
        fake.snapshotToReturn = CallSnapshot(
            status: .answered, ptt: false, remotePTT: false,
            txDB: -18, rxDB: -40, inputDB: -18, rttMS: nil, negotiatedFormat: .slin16)
        session.poll()
        fake.snapshotToReturn.ptt = true
        session.poll()

        XCTAssertEqual(session.meters.levels.tx, [-60, -18])
    }

    func testHistoryKeepsTheGraphWindow() {
        for _ in 0..<(CallMeters.levelHistoryCapacity + 5) { session.poll() }
        XCTAssertEqual(session.meters.levels.count, CallMeters.levelHistoryCapacity)
    }

    /// A restarted poll loop starts a fresh history: samples from before the
    /// stop never sit next to new ones as if the trace were continuous.
    func testStartClearsTheHistory() {
        fake.snapshotToReturn.rxDB = -30
        for _ in 0..<5 { session.poll() }
        XCTAssertEqual(session.meters.levels.count, 5)

        fake.snapshotToReturn.rxDB = -10
        session.start()
        session.stop()

        // Only the one poll `start()` makes at once.
        XCTAssertEqual(session.meters.levels.rx, [-10])
    }

    /// A graph reading the history is redrawn when a tick moves it, and a
    /// quiet floor that already fills the window writes nothing.
    func testObserverWokenOnlyWhenHistoryMoves() {
        fake.snapshotToReturn = CallSnapshot(
            status: .answered, ptt: false, remotePTT: false,
            txDB: -60, rxDB: -60, inputDB: -60, rttMS: nil, negotiatedFormat: .slin16)
        for _ in 0..<CallMeters.levelHistoryCapacity { session.poll() }
        let meters = session.meters

        let quiet = observationReports(of: { _ = meters.levels }, during: { session.poll() })
        XCTAssertEqual(quiet, 0, "a full floor-level window does not move")

        fake.snapshotToReturn.rxDB = -20
        let moved = observationReports(of: { _ = meters.levels }, during: { session.poll() })
        XCTAssertEqual(moved, 1)
    }
}
