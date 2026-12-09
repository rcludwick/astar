// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import XCTest

@testable import AstarCore

@MainActor
final class RepeaterCyclerTests: XCTestCase {
    private var suites: [String] = []

    override func tearDown() {
        for suite in suites { UserDefaults().removePersistentDomain(forName: suite) }
        suites = []
        super.tearDown()
    }

    private func scratchDefaults() -> UserDefaults {
        let suite = "astar.tests.cycler.\(UUID().uuidString)"
        suites.append(suite)
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func entries(_ ids: String...) -> [NodeEntry] {
        ids.map { NodeEntry(id: $0, label: "Fav \($0)", node: "node-\($0)", favorite: true) }
    }

    private func cycler(
        _ list: [NodeEntry], unavailable: Set<String> = [], defaults: UserDefaults
    ) -> RepeaterCycler {
        RepeaterCycler(
            favorites: { list }, isAvailable: { !unavailable.contains($0.id) },
            defaults: defaults)
    }

    func testNextFromNothingIsFirst() {
        let c = cycler(entries("a", "b", "c"), defaults: scratchDefaults())
        XCTAssertEqual(c.next()?.id, "a")
        XCTAssertEqual(c.selected?.id, "a")
    }

    func testPreviousFromNothingIsLast() {
        let c = cycler(entries("a", "b", "c"), defaults: scratchDefaults())
        XCTAssertEqual(c.previous()?.id, "c")
    }

    func testWrapsBothWays() {
        let c = cycler(entries("a", "b", "c"), defaults: scratchDefaults())
        XCTAssertEqual(c.next()?.id, "a")
        XCTAssertEqual(c.next()?.id, "b")
        XCTAssertEqual(c.next()?.id, "c")
        XCTAssertEqual(c.next()?.id, "a")
        XCTAssertEqual(c.previous()?.id, "c")
        XCTAssertEqual(c.previous()?.id, "b")
    }

    func testSkipsUnavailable() {
        let c = cycler(entries("a", "b", "c"), unavailable: ["b"], defaults: scratchDefaults())
        XCTAssertEqual(c.next()?.id, "a")
        XCTAssertEqual(c.next()?.id, "c")
        XCTAssertEqual(c.previous()?.id, "a")
    }

    func testNoneAvailableIsNil() {
        let d = scratchDefaults()
        let c = cycler(entries("a", "b"), unavailable: ["a", "b"], defaults: d)
        XCTAssertNil(c.next())
        XCTAssertNil(c.previous())
        XCTAssertNil(c.selected)
        XCTAssertNil(d.string(forKey: "remote.selectedFavoriteID"))
    }

    func testUnavailableCurrentSelectionStillAnchorsTheStep() {
        let d = scratchDefaults()
        d.set("b", forKey: "remote.selectedFavoriteID")
        let c = cycler(entries("a", "b", "c"), unavailable: ["b"], defaults: d)
        XCTAssertEqual(c.next()?.id, "c")
        d.set("b", forKey: "remote.selectedFavoriteID")
        let p = cycler(entries("a", "b", "c"), unavailable: ["b"], defaults: d)
        XCTAssertEqual(p.previous()?.id, "a")
    }

    func testNoneAvailableLeavesStoredSelectionUnchanged() {
        let d = scratchDefaults()
        d.set("b", forKey: "remote.selectedFavoriteID")
        let c = cycler(entries("a", "b", "c"), unavailable: ["a", "b", "c"], defaults: d)
        XCTAssertNil(c.next())
        XCTAssertEqual(d.string(forKey: "remote.selectedFavoriteID"), "b")
        XCTAssertEqual(c.selected?.id, "b")
    }

    func testSelectionPersistsAcrossInstances() {
        let d = scratchDefaults()
        let list = entries("a", "b", "c")
        XCTAssertEqual(cycler(list, defaults: d).next()?.id, "a")
        let again = cycler(list, defaults: d)
        XCTAssertEqual(again.selected?.id, "a")
        XCTAssertEqual(again.next()?.id, "b")
    }

    func testDeletedSelectionStartsFromCurrentList() {
        let d = scratchDefaults()
        d.set("gone", forKey: "remote.selectedFavoriteID")
        let c = cycler(entries("a", "b", "c"), defaults: d)
        XCTAssertNil(c.selected)
        XCTAssertEqual(c.next()?.id, "a")
        d.set("gone", forKey: "remote.selectedFavoriteID")
        let p = cycler(entries("a", "b", "c"), defaults: d)
        XCTAssertEqual(p.previous()?.id, "c")
    }

    func testTypedTargetIsReplacedBySelection() {
        let defaults = scratchDefaults()
        let session = CallSession(
            station: FakeStation(), hasCredentials: true, userDefaults: defaults)
        let dialer = Dialer(session: session, defaults: defaults)
        dialer.target = "1234"
        let list = [NodeEntry(id: "x", label: "Repeater", node: "55555", favorite: true)]
        let c = RepeaterCycler(
            favorites: { list }, isAvailable: { dialer.isAvailable($0) }, defaults: defaults)
        let picked = c.next()
        XCTAssertEqual(picked?.id, "x")
        dialer.select(picked!)
        XCTAssertEqual(dialer.target, "55555")
    }
}
