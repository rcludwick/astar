// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarCore

final class DmrTalkgroupPickerTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let suite = "astar.tests.dmrused.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        return d
    }

    private func tgs(_ pairs: (UInt32, String)...) -> [DmrTalkgroup] {
        pairs.map { DmrTalkgroup(tg: $0.0, name: $0.1) }
    }

    // MARK: remembered

    func testRecordMovesToFrontAndCaps() {
        let u = DmrUsedTalkgroups(defaults: defaults())
        for n in 1...12 { u.record(UInt32(n), system: "a") }
        XCTAssertEqual(u.used(system: "a"), Array((3...12).reversed().map { UInt32($0) }))
        u.record(5, system: "a")
        XCTAssertEqual(u.used(system: "a").first, 5)
        XCTAssertEqual(u.used(system: "a").count, 10)
        XCTAssertEqual(u.used(system: "a").filter { $0 == 5 }.count, 1)
    }

    func testNetworksAreIsolated() {
        let u = DmrUsedTalkgroups(defaults: defaults())
        u.record(91, system: "a")
        u.record(9990, system: "b")
        XCTAssertEqual(u.used(system: "a"), [91])
        XCTAssertEqual(u.used(system: "b"), [9990])
        XCTAssertEqual(u.used(system: "c"), [])
    }

    func testWrongTypeReadsEmptyAndInvalidValuesAreDropped() {
        let d = defaults()
        d.set("junk", forKey: DmrUsedTalkgroups.key)
        let u = DmrUsedTalkgroups(defaults: d)
        XCTAssertEqual(u.used(system: "a"), [])
        d.set(["a": "nope"], forKey: DmrUsedTalkgroups.key)
        XCTAssertEqual(u.used(system: "a"), [])
        u.record(0, system: "a")
        u.record(0x100_0000, system: "a")
        XCTAssertEqual(u.used(system: "a"), [])
        u.record(7, system: "a")
        XCTAssertEqual(u.used(system: "a"), [7])
    }

    // MARK: sections / filter / search

    func testSectionsDedupeAndNameRecentRows() {
        let pub = tgs((91, "World"), (93, "North America"), (9, "Local"))
        let s = DmrTalkgroupPicker.sections(published: pub, used: [93, 9990])
        XCTAssertEqual(
            s.recent,
            [
                DmrTalkgroupPicker.Row(tg: 93, name: "North America"),
                DmrTalkgroupPicker.Row(tg: 9990, name: nil),
            ])
        XCTAssertEqual(s.published.map(\.tg), [91, 9])
        XCTAssertFalse(s.isEmpty)
        XCTAssertTrue(DmrTalkgroupPicker.sections(published: [], used: []).isEmpty)
    }

    func testFilterByNumberPrefixAndNameSubstring() {
        let pub = tgs((91, "World"), (910, "Other"), (93, "Worldwide Nets"), (310, "Texas"))
        let s = DmrTalkgroupPicker.sections(published: pub, used: [])
        XCTAssertEqual(DmrTalkgroupPicker.filter(s, query: "91").published.map(\.tg), [91, 910])
        XCTAssertEqual(DmrTalkgroupPicker.filter(s, query: "world").published.map(\.tg), [91, 93])
        XCTAssertEqual(DmrTalkgroupPicker.filter(s, query: "").published.count, 4)
    }

    func testSearchThreshold() {
        func list(_ n: Int) -> [DmrTalkgroup] {
            (1...n).map { DmrTalkgroup(tg: UInt32($0), name: "n\($0)") }
        }
        XCTAssertFalse(DmrTalkgroupPicker.usesSearch(list(30)))
        XCTAssertTrue(DmrTalkgroupPicker.usesSearch(list(31)))
    }

    // MARK: autofill

    func testAutofillBranches() {
        let one = tgs((91, "World"))
        let two = tgs((91, "World"), (93, "NA"))
        // different network, exactly one published
        XCTAssertEqual(
            DmrTalkgroupPicker.autofill(
                previousSystem: "a", newSystem: "b", field: "123", published: one, used: [5]),
            "91")
        // different network, empty field, history
        XCTAssertEqual(
            DmrTalkgroupPicker.autofill(
                previousSystem: "a", newSystem: "b", field: "", published: two, used: [5, 6]),
            "5")
        // different network, typed value, several published: leave
        XCTAssertNil(
            DmrTalkgroupPicker.autofill(
                previousSystem: "a", newSystem: "b", field: "9990", published: two, used: [5]))
        // empty field, no history, no single list
        XCTAssertNil(
            DmrTalkgroupPicker.autofill(
                previousSystem: nil, newSystem: "b", field: "", published: two, used: []))
        // same network: typed 9990 stays, even with one published
        XCTAssertNil(
            DmrTalkgroupPicker.autofill(
                previousSystem: "b", newSystem: "b", field: "9990", published: one, used: [5]))
        XCTAssertNil(
            DmrTalkgroupPicker.autofill(
                previousSystem: "b", newSystem: "b", field: "", published: one, used: [5]))
    }

    func testAutofillOnArrivalFromNoPreviousNetwork() {
        let one = tgs((91, "World"))
        let pick = DmrTalkgroupPicker.Pick(system: "b", previousSystem: nil, fieldAtPick: "")
        XCTAssertEqual(
            DmrTalkgroupPicker.autofillOnArrival(
                pick: pick, field: "", selectedSystem: "b", published: one, used: []),
            "91")
        XCTAssertNil(
            DmrTalkgroupPicker.autofillOnArrival(
                pick: pick, field: "9990", selectedSystem: "b", published: one, used: []))
        XCTAssertNil(
            DmrTalkgroupPicker.autofillOnArrival(
                pick: pick, field: "", selectedSystem: nil, published: one, used: []))
    }

    // MARK: CallSession records

    func testSuccessfulDmrConnectRecordsAndFailureDoesNot() throws {
        let d = defaults()
        let index = ReflectorIndex(entries: [
            DirectoryEntry(
                network: .dmr, id: "freedmr-network-server-freedmr-eu", name: "FreeDMR EU",
                dial: .mmdvm(system: "freedmr-network", host: "eu.example", port: 62031))
        ])
        func make(_ fake: FakeStation) -> CallSession {
            fake.snapshotToReturn = CallSnapshot(
                status: .idle, ptt: false, remotePTT: false, txDB: -60, rxDB: -60, rttMS: nil,
                dmrAvailable: true)
            let s = CallSession(
                station: fake,
                dmrPasswords: InMemoryDmrPasswordStore(["freedmr-network": "pw"]),
                userDefaults: d)
            s.operatorCallsign = "AJ7HR"
            s.dmrRadioID = "3153591"
            s.reflectorIndex = index
            s.poll()
            return s
        }
        let bad = FakeStation()
        bad.dmrConnectError = NSError(domain: "t", code: 1)
        XCTAssertThrowsError(
            try make(bad).connect(node: "freedmr-network-server-freedmr-eu/91/2", network: .dmr))
        XCTAssertEqual(DmrUsedTalkgroups(defaults: d).used(system: "freedmr-network"), [])

        try make(FakeStation()).connect(node: "freedmr-network-server-freedmr-eu/91/2", network: .dmr)
        XCTAssertEqual(DmrUsedTalkgroups(defaults: d).used(system: "freedmr-network"), [91])
    }

    func testUsedReaderKeepsOnlyGoodNumbersFromMixedJunk() {
        let d = defaults()
        d.set(
            ["a": [91, "x", 0, 16_777_216, 91, 3100.0] as [Any]], forKey: DmrUsedTalkgroups.key)
        XCTAssertEqual(DmrUsedTalkgroups(defaults: d).used(system: "a"), [91, 3100])
    }

    func testADialSupersededByDisconnectRecordsNothing() throws {
        let d = defaults()
        let index = ReflectorIndex(entries: [
            DirectoryEntry(
                network: .dmr, id: "freedmr-network-server-freedmr-eu", name: "FreeDMR EU",
                dial: .mmdvm(system: "freedmr-network", host: "eu.example", port: 62031))
        ])
        let fake = FakeStation()
        fake.snapshotToReturn = CallSnapshot(
            status: .idle, ptt: false, remotePTT: false, txDB: -60, rxDB: -60, rttMS: nil,
            dmrAvailable: true)
        let s = CallSession(
            station: fake, dmrPasswords: InMemoryDmrPasswordStore(["freedmr-network": "pw"]),
            userDefaults: d)
        s.operatorCallsign = "AJ7HR"
        s.dmrRadioID = "3153591"
        s.reflectorIndex = index
        s.poll()
        s.testPostEngineCallHook = { [weak s] in try? s?.disconnect() }
        try s.connect(node: "freedmr-network-server-freedmr-eu/91/2", network: .dmr)
        XCTAssertEqual(DmrUsedTalkgroups(defaults: d).used(system: "freedmr-network"), [])
    }

    // MARK: arrival decision

    func testArrivalRunsFullRuleWhenFieldUnchangedSincePick() {
        let one = tgs((9, "Local"))
        XCTAssertEqual(
            DmrTalkgroupPicker.autofillOnArrival(
                pick: .init(system: "b", previousSystem: "a", fieldAtPick: "91"),
                field: "91", selectedSystem: "b", published: one, used: []),
            "9")
    }

    func testArrivalDoesNothingWhenFieldChangedSincePick() {
        let one = tgs((9, "Local"))
        XCTAssertNil(
            DmrTalkgroupPicker.autofillOnArrival(
                pick: .init(system: "b", previousSystem: "a", fieldAtPick: "91"),
                field: "912", selectedSystem: "b", published: one, used: []))
    }

    func testArrivalDoesNothingWhenSelectionMovedOn() {
        let one = tgs((9, "Local"))
        XCTAssertNil(
            DmrTalkgroupPicker.autofillOnArrival(
                pick: .init(system: "b", previousSystem: "a", fieldAtPick: ""),
                field: "", selectedSystem: "c", published: one, used: []))
    }

    func testArrivalSameNetworkNeverChangesField() {
        let one = tgs((9, "Local"))
        XCTAssertNil(
            DmrTalkgroupPicker.autofillOnArrival(
                pick: .init(system: "b", previousSystem: "b", fieldAtPick: ""),
                field: "", selectedSystem: "b", published: one, used: [5]))
    }

    func testArrivalEmptyFieldTakesNewestUsedWhenManyPublished() {
        XCTAssertEqual(
            DmrTalkgroupPicker.autofillOnArrival(
                pick: .init(system: "b", previousSystem: "a", fieldAtPick: " "),
                field: " ", selectedSystem: "b", published: tgs((1, "x"), (2, "y")), used: [7]),
            "7")
    }
}
