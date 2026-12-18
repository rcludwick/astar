// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarCore

final class NetworkReadinessTests: XCTestCase {
    private func setUp(_ n: Network, _ f: NetworkFacts, ticked: Set<Network> = []) -> Bool {
        NetworkReadiness.isSetUp(n, facts: f, ticked: ticked)
    }

    func testSetUpAllStar() {
        XCTAssertFalse(setUp(.allstar, wizardFacts()))
        XCTAssertTrue(setUp(.allstar, wizardFacts(hasPortalPassword: true)))
    }

    func testSetUpEchoLink() {
        XCTAssertFalse(setUp(.echolink, wizardFacts(echolinkCallsign: "N0CALL")))
        XCTAssertFalse(
            setUp(.echolink, wizardFacts(echolinkCallsign: "N0CALL", echolinkSavedCallsigns: ["W1AW"])))
        XCTAssertTrue(
            setUp(.echolink, wizardFacts(echolinkCallsign: "N0CALL", echolinkSavedCallsigns: ["N0CALL"])))
        XCTAssertFalse(setUp(.echolink, wizardFacts(echolinkCallsign: "", echolinkSavedCallsigns: [""])))
    }

    func testSetUpDMR() {
        XCTAssertFalse(setUp(.dmr, wizardFacts(dmrRadioID: "1234567")))
        XCTAssertFalse(setUp(.dmr, wizardFacts(dmrSystemsWithPassword: ["BM"])))
        XCTAssertTrue(setUp(.dmr, wizardFacts(dmrRadioID: "1234567", dmrSystemsWithPassword: ["BM"])))
    }

    func testSetUpNXDN() {
        XCTAssertFalse(setUp(.nxdn, wizardFacts()))
        XCTAssertTrue(setUp(.nxdn, wizardFacts(nxdnID: "12345")))
    }

    func testSetUpDStarNeedsAChoiceNotTheDefault() {
        XCTAssertFalse(setUp(.dstar, wizardFacts()))
        XCTAssertTrue(setUp(.dstar, wizardFacts(dstarChoiceSaved: .dongle)))
        XCTAssertTrue(setUp(.dstar, wizardFacts(dstarChoiceSaved: .software)))
    }

    func testSetUpM17FusionP25AreTickedOrSelected() {
        for n in [Network.m17, .ysf, .p25] {
            XCTAssertFalse(setUp(n, wizardFacts()), "\(n)")
            XCTAssertTrue(setUp(n, wizardFacts(), ticked: [n]), "\(n)")
            XCTAssertTrue(setUp(n, wizardFacts(selectedNetwork: n)), "\(n)")
            XCTAssertFalse(setUp(n, wizardFacts(selectedNetwork: .allstar)), "\(n)")
        }
    }

    func testReadyNeedsTick() {
        let f = wizardFacts(hasPortalPassword: true)
        XCTAssertFalse(NetworkReadiness.isReady(.allstar, facts: f, ticked: []))
        XCTAssertTrue(NetworkReadiness.isReady(.allstar, facts: f, ticked: [.allstar]))
    }

    func testReadyNeedsCallsign() {
        let f = wizardFacts(hasPortalPassword: true, callsign: "")
        XCTAssertFalse(NetworkReadiness.isReady(.allstar, facts: f, ticked: [.allstar]))
    }

    func testReadyIgnoresFailedTest() {
        // Readiness takes no test result at all: a server down for an evening
        // changes nothing here.
        let f = wizardFacts(hasPortalPassword: true)
        XCTAssertTrue(NetworkReadiness.isReady(.allstar, facts: f, ticked: [.allstar]))
    }

    func testReadyNeedsDongleTrustedAndConnected() {
        let ticked: Set<Network> = [.nxdn]
        let base = { (trusted: [TrustedVocoder], connected: Set<String>) in
            wizardFacts(
                nxdnID: "12345", trustedDongles: trusted, connectedDongleSerials: connected)
        }
        XCTAssertFalse(NetworkReadiness.isReady(.nxdn, facts: base([], ["T1"]), ticked: ticked))
        XCTAssertFalse(NetworkReadiness.isReady(.nxdn, facts: base([wizardDongle], []), ticked: ticked))
        XCTAssertTrue(NetworkReadiness.isReady(.nxdn, facts: base([wizardDongle], ["T1"]), ticked: ticked))
    }

    func testReadyM17NeedsOnlyTickAndCallsign() {
        XCTAssertTrue(NetworkReadiness.isReady(.m17, facts: wizardFacts(), ticked: [.m17]))
    }

    func testReadyFusionNeedsDongle() {
        XCTAssertFalse(NetworkReadiness.isReady(.ysf, facts: wizardFacts(), ticked: [.ysf]))
        XCTAssertTrue(
            NetworkReadiness.isReady(
                .ysf, facts: wizardFacts(trustedDongles: [wizardDongle], connectedDongleSerials: ["T1"]),
                ticked: [.ysf]))
    }

    func testReadyDStarSoftwareNeedsNoDongle() {
        XCTAssertTrue(
            NetworkReadiness.isReady(
                .dstar, facts: wizardFacts(dstarChoiceSaved: .software), ticked: [.dstar]))
        XCTAssertFalse(
            NetworkReadiness.isReady(
                .dstar, facts: wizardFacts(dstarChoiceSaved: .dongle), ticked: [.dstar]))
    }

    func testOfferedHidesUncompiled() {
        XCTAssertEqual(NetworkReadiness.offered(facts: wizardFacts(compiled: [])), [.allstar])
        XCTAssertEqual(
            NetworkReadiness.offered(facts: wizardFacts(compiled: [.m17, .dmr])), [.allstar, .m17, .dmr])
    }

    func testOfferedOrderAndNoHamlink() {
        XCTAssertEqual(
            NetworkReadiness.offered(facts: wizardFacts()),
            [.allstar, .echolink, .m17, .dstar, .dmr, .ysf, .nxdn, .p25])
    }
}
