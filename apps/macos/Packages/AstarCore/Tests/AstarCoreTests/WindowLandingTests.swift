// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarCore

final class WindowLandingTests: XCTestCase {
    private func finished(_ ticked: Set<Network>) -> WizardState {
        var s = WizardState()
        s.finished = true
        s.ticked = ticked
        return s
    }

    func testLandingUnfinishedKeepsTodaysRule() {
        let s = WizardState()
        XCTAssertEqual(
            WindowLanding.decide(state: s, facts: wizardFacts(), hasCredentials: false), .settings)
        XCTAssertEqual(
            WindowLanding.decide(
                state: s, facts: wizardFacts(selectedNetwork: .m17), hasCredentials: true),
            .dial(.m17))
        XCTAssertEqual(
            WindowLanding.decide(state: s, facts: wizardFacts(), hasCredentials: true),
            .dial(.allstar))
    }

    func testLandingFinishedOpensOnSelectedWhenReady() {
        let f = wizardFacts(selectedNetwork: .m17)
        XCTAssertEqual(
            WindowLanding.decide(state: finished([.m17]), facts: f, hasCredentials: false),
            .dial(.m17))
    }

    func testLandingSkipsNetworkWhoseDongleIsUnplugged() {
        let f = wizardFacts(
            hasPortalPassword: true, nxdnID: "1", trustedDongles: [wizardDongle],
            connectedDongleSerials: [], selectedNetwork: .nxdn)
        XCTAssertEqual(
            WindowLanding.decide(state: finished([.nxdn, .allstar]), facts: f, hasCredentials: true),
            .dial(.allstar))
    }

    func testLandingFirstReadyFollowsOfferedOrder() {
        let f = wizardFacts(selectedNetwork: .p25)
        XCTAssertEqual(
            WindowLanding.decide(state: finished([.m17]), facts: f, hasCredentials: true),
            .dial(.m17))
    }

    func testLandingFallsBackToSettings() {
        let f = wizardFacts(nxdnID: "1", selectedNetwork: .nxdn)
        XCTAssertEqual(
            WindowLanding.decide(state: finished([.nxdn]), facts: f, hasCredentials: true),
            .settings)
    }
}
