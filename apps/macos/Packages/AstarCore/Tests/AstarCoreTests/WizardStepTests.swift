// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarCore

final class WizardStepTests: XCTestCase {
    func testStepOrderForAllStarOnly() {
        XCTAssertEqual(
            WizardPlan.steps(ticked: [.allstar], facts: wizardFacts()),
            [.callsign, .sound, .pushToTalk, .networks, .network(.allstar), .ready])
    }

    func testPagesFollowNetworkOrderAndM17NeedsNone() {
        let steps = WizardPlan.steps(ticked: [.nxdn, .m17, .echolink, .allstar], facts: wizardFacts())
        XCTAssertEqual(
            steps,
            [.callsign, .sound, .pushToTalk, .networks, .network(.allstar), .network(.nxdn),
             .network(.echolink), .dongles, .ready])
    }

    func testDongleStepOnceForDMRAndNXDN() {
        let steps = WizardPlan.steps(ticked: [.dmr, .nxdn, .ysf], facts: wizardFacts())
        XCTAssertEqual(steps.filter { $0 == .dongles }.count, 1)
        XCTAssertEqual(steps.suffix(2), [.dongles, .ready])
    }

    func testDStarSoftwareNeedsNoDongle() {
        let steps = WizardPlan.steps(
            ticked: [.dstar], facts: wizardFacts(dstarChoiceSaved: .software))
        XCTAssertFalse(steps.contains(.dongles))
        XCTAssertTrue(steps.contains(.network(.dstar)))
    }

    func testDStarDongleChoiceNeedsDongleStep() {
        let steps = WizardPlan.steps(
            ticked: [.dstar], facts: wizardFacts(dstarChoiceSaved: .dongle))
        XCTAssertTrue(steps.contains(.dongles))
    }

    func testStepCountExcludesReady() {
        let steps = WizardPlan.steps(ticked: [.allstar], facts: wizardFacts())
        XCTAssertEqual(WizardPlan.stepCount(steps), 5)
    }
}
