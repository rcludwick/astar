// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Observation
import XCTest

@testable import AstarCore

@Observable
private final class Probe {
    var n = 0
    var s = ""
}

private struct Pair: Equatable {
    let n: Int
    let s: String
    init(_ n: Int, _ s: String) {
        self.n = n
        self.s = s
    }
}

/// Something the `onChange` closure holds, so a test can see whether the
/// closure itself is still alive.
private final class Sentinel {}

@MainActor
final class WatchTests: XCTestCase {
    /// Lets one turn of the main actor go by. A write to a watched property
    /// schedules the watcher's re-read on the main actor at once, so a marker
    /// job scheduled after the write runs after that re-read. We yield until
    /// the marker has run, with a one-second limit.
    private func mainTurn(file: StaticString = #filePath, line: UInt = #line) async {
        let ran = expectation(description: "main turn")
        var done = false
        Task { @MainActor in
            done = true
            ran.fulfill()
        }
        let deadline = Date().addingTimeInterval(1)
        while !done && Date() < deadline {
            await Task.yield()
        }
        await fulfillment(of: [ran], timeout: 1)
        XCTAssertTrue(done, "the main actor did not take a turn within 1 s", file: file, line: line)
    }

    func testInitialValueIsDelivered() {
        let p = Probe()
        var seen: [Int] = []
        let token = watch {
            p.n
        } onChange: {
            seen.append($0)
        }
        XCTAssertEqual(seen, [0])
        withExtendedLifetime(token) {}
    }

    func testInitialFalseSkipsFirstValue() async {
        let p = Probe()
        var seen: [Int] = []
        let token = watch(initial: false) {
            p.n
        } onChange: {
            seen.append($0)
        }
        XCTAssertEqual(seen, [])
        await mainTurn()
        XCTAssertEqual(seen, [])
        p.n = 3
        await mainTurn()
        XCTAssertEqual(seen, [3])
        withExtendedLifetime(token) {}
    }

    func testChangeIsDelivered() async {
        let p = Probe()
        var seen: [Int] = []
        let token = watch {
            p.n
        } onChange: {
            seen.append($0)
        }
        p.n = 1
        await mainTurn()
        XCTAssertEqual(seen, [0, 1])
        withExtendedLifetime(token) {}
    }

    func testEqualWriteIsNotDelivered() async {
        let p = Probe()
        var seen: [Int] = []
        let token = watch {
            p.n
        } onChange: {
            seen.append($0)
        }
        p.n = 0
        await mainTurn()
        XCTAssertEqual(seen, [0])
        withExtendedLifetime(token) {}
    }

    func testTwoWritesInOneTurnDeliverLatest() async {
        let p = Probe()
        var seen: [Int] = []
        let token = watch {
            p.n
        } onChange: {
            seen.append($0)
        }
        p.n = 1
        p.n = 2
        await mainTurn()
        XCTAssertEqual(seen.last, 2)
        XCTAssertEqual(seen.filter { $0 == 2 }.count, 1)
        withExtendedLifetime(token) {}
    }

    func testThereAndBackInOneTurnDeliversNothingNew() async {
        let p = Probe()
        var seen: [Int] = []
        let token = watch {
            p.n
        } onChange: {
            seen.append($0)
        }
        p.n = 1
        p.n = 0
        await mainTurn()
        XCTAssertEqual(seen, [0])
        withExtendedLifetime(token) {}
    }

    func testKeepsWatchingAfterFirstChange() async {
        let p = Probe()
        var seen: [Int] = []
        let token = watch {
            p.n
        } onChange: {
            seen.append($0)
        }
        p.n = 1
        await mainTurn()
        p.n = 2
        await mainTurn()
        XCTAssertEqual(seen, [0, 1, 2])
        withExtendedLifetime(token) {}
    }

    func testUnreadPropertyDoesNotFire() async {
        let p = Probe()
        var seen: [Int] = []
        var reads = 0
        let token = watch {
            reads += 1
            return p.n
        } onChange: {
            seen.append($0)
        }
        XCTAssertEqual(reads, 1)
        p.s = "x"
        await mainTurn()
        // Not re-read at all: the watch tracks only what read() touched,
        // rather than re-reading and deduplicating.
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(seen, [0])
        withExtendedLifetime(token) {}
    }

    func testFeedbackWriteConverges() async {
        let p = Probe()
        var seen: [Int] = []
        let token = watch {
            p.n
        } onChange: {
            seen.append($0)
            if $0 < 3 { p.n = $0 + 1 }
        }
        for _ in 0..<3 { await mainTurn() }
        XCTAssertEqual(seen, [0, 1, 2, 3])
        await mainTurn()
        XCTAssertEqual(seen, [0, 1, 2, 3])
        withExtendedLifetime(token) {}
    }

    func testCancelInsideOnChangeStopsDelivery() async {
        let p = Probe()
        var seen: [Int] = []
        var token: WatchToken?
        token = watch {
            p.n
        } onChange: {
            seen.append($0)
            if seen.count == 2 { token?.cancel() }
        }
        p.n = 1
        await mainTurn()
        XCTAssertEqual(seen, [0, 1])
        p.n = 2
        await mainTurn()
        XCTAssertEqual(seen, [0, 1])
        withExtendedLifetime(token) {}
    }

    func testCancelStopsDelivery() async {
        let p = Probe()
        var seen: [Int] = []
        weak var weakSentinel: Sentinel?
        let token: WatchToken
        do {
            let sentinel = Sentinel()
            weakSentinel = sentinel
            token = watch {
                p.n
            } onChange: {
                withExtendedLifetime(sentinel) {}
                seen.append($0)
            }
        }
        XCTAssertNotNil(weakSentinel, "the closure lives while the watch does")
        token.cancel()
        XCTAssertNil(weakSentinel, "the closure is released on cancel")
        p.n = 5
        await mainTurn()
        XCTAssertEqual(seen, [0])
    }

    func testReleasingTokenStopsDelivery() async {
        let p = Probe()
        var seen: [Int] = []
        var token: WatchToken? = watch {
            p.n
        } onChange: {
            seen.append($0)
        }
        XCTAssertNotNil(token)
        token = nil
        p.n = 5
        await mainTurn()
        XCTAssertEqual(seen, [0])
    }

    func testTupleOfTwoProperties() async {
        let p = Probe()
        var seen: [Pair] = []
        let token = watch {
            Pair(p.n, p.s)
        } onChange: {
            seen.append($0)
        }
        p.n = 1
        await mainTurn()
        p.s = "x"
        await mainTurn()
        XCTAssertEqual(seen, [Pair(0, ""), Pair(1, ""), Pair(1, "x")])
        withExtendedLifetime(token) {}
    }
}
