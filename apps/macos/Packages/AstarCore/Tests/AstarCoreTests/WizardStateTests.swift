// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarCore

final class WizardStateTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let name = "WizardStateTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testDefaultsAreUnfinishedAndEmpty() {
        let s = WizardState.load(freshDefaults())
        XCTAssertFalse(s.finished)
        XCTAssertTrue(s.ticked.isEmpty)
        XCTAssertTrue(s.madeConfigIDs.isEmpty)
    }

    func testRoundTrip() {
        let d = freshDefaults()
        var s = WizardState()
        s.finished = true
        s.ticked = [.allstar, .m17]
        s.madeConfigIDs = ["a", "b"]
        s.save(d)
        XCTAssertEqual(WizardState.load(d), s)
    }

    func testOnlyWizardKeysAreWritten() {
        let name = "WizardStateTests-keys-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        var s = WizardState()
        s.finished = true
        s.ticked = [.m17]
        s.save(d)
        let keys = Array(d.persistentDomain(forName: name)?.keys ?? [:].keys)
        XCTAssertEqual(keys.count, 3)
        XCTAssertTrue(keys.allSatisfy { $0.hasPrefix("wizard.") }, "\(keys)")
    }

    func testUnknownTickedValuesAreDropped() {
        let d = freshDefaults()
        d.set(["m17", "bogus"], forKey: "wizard.ticked")
        XCTAssertEqual(WizardState.load(d).ticked, [.m17])
    }

    func testWizardKeysAreMachineLocal() {
        XCTAssertFalse(ConfigArchive.isImportable(key: "wizard.finished"))
    }

    // MARK: - Initial ticks

    func testInitialTicksAllStarOnlyWhenNothingSetUp() {
        XCTAssertEqual(
            WizardPlan.initialTicks(facts: wizardFacts(), state: WizardState()), [.allstar])
    }

    func testInitialTicksFollowWhatIsSetUp() {
        let f = wizardFacts(nxdnID: "1")
        XCTAssertEqual(WizardPlan.initialTicks(facts: f, state: WizardState()), [.nxdn])
    }

    func testInitialTicksKeepEarlierTicksForCallsignOnlyNetworks() {
        var s = WizardState()
        s.ticked = [.m17]
        XCTAssertEqual(WizardPlan.initialTicks(facts: wizardFacts(), state: s), [.m17])
    }

    func testInitialTicksSkipUncompiled() {
        let f = wizardFacts(compiled: [], nxdnID: "1")
        XCTAssertEqual(WizardPlan.initialTicks(facts: f, state: WizardState()), [.allstar])
    }
}
