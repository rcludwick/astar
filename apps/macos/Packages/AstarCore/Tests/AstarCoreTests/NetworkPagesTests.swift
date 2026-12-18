// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarCore

/// The wizard's Networks step lines, each network page's starting point, and
/// what the Ready page says a network saved.
final class NetworkPagesTests: XCTestCase {
    func testEveryOfferedNetworkSaysWhatItNeeds() {
        for n in NetworkReadiness.offered(facts: wizardFacts()) {
            XCTAssertFalse(n.wizardNeeds.isEmpty, "\(n)")
        }
        XCTAssertTrue(Network.dmr.wizardNeeds.hasPrefix("Listen only"))
        XCTAssertTrue(Network.nxdn.wizardNeeds.hasPrefix("Listen only"))
        XCTAssertTrue(Network.ysf.wizardNeeds.hasPrefix("Listen only"))
        XCTAssertTrue(Network.p25.wizardNeeds.contains("testing"))
    }

    func testDStarStartsOnSoftwareWithoutADongle() {
        let none = wizardFacts()
        XCTAssertEqual(DStarPage.initialChoice(facts: none), .software)
        XCTAssertTrue(DStarPage.startedOnSoftwareForNoDongle(facts: none))
        let withStick = wizardFacts(trustedDongles: [wizardDongle])
        XCTAssertEqual(DStarPage.initialChoice(facts: withStick), .dongle)
        XCTAssertFalse(DStarPage.startedOnSoftwareForNoDongle(facts: withStick))
    }

    func testDStarShowsTheSavedChoice() {
        let saved = wizardFacts(dstarChoiceSaved: .dongle)
        XCTAssertEqual(DStarPage.initialChoice(facts: saved), .dongle)
        XCTAssertFalse(DStarPage.startedOnSoftwareForNoDongle(facts: saved))
        XCTAssertEqual(
            DStarPage.initialChoice(
                facts: wizardFacts(dstarChoiceSaved: .software, trustedDongles: [wizardDongle])),
            .software)
    }

    private func dmrRow(_ id: String, system: String) -> DirectoryEntry {
        DirectoryEntry(
            network: .dmr, id: id, name: id,
            dial: .mmdvm(system: system, host: "\(id).invalid", port: 62031))
    }

    func testDMRChoicesAlwaysOfferTGIFAndKeepSavedOnes() {
        let none = DmrPage.choices(entries: [], consented: false)
        XCTAssertEqual(none.map(\.slug), ["tgif"])
        let listed = DmrPage.choices(
            entries: [dmrRow("FDMR1", system: "freedmr")], consented: false,
            saved: ["systemx", "freedmr"])
        XCTAssertEqual(listed.map(\.slug), ["freedmr", "tgif", "systemx"])
    }

    func testDMRChoicesHideBrandMeisterWithoutConsent() {
        let choices = DmrPage.choices(entries: [], consented: false, saved: ["brandmeister"])
        XCTAssertFalse(choices.contains { $0.slug == "brandmeister" })
    }

    func testDMROpensOnTheFirstNetworkWithASavedPassword() {
        let choices = DmrPage.choices(
            entries: [dmrRow("FDMR1", system: "freedmr")], consented: false)
        XCTAssertEqual(DmrPage.initialSystem(choices: choices, saved: []), "tgif")
        XCTAssertEqual(DmrPage.initialSystem(choices: choices, saved: ["tgif"]), "tgif")
        XCTAssertEqual(
            DmrPage.initialSystem(choices: choices, saved: ["tgif", "freedmr"]), "freedmr")
    }

    func testSavedSummariesNameWhatWasSavedAndNoSecret() {
        let f = wizardFacts(
            hasPortalPassword: true, echolinkCallsign: "N0CALL-L", dmrRadioID: "1234567",
            dmrSystemsWithPassword: ["tgif"], nxdnID: "12345", dstarChoiceSaved: .software)
        XCTAssertEqual(NetworkReadiness.savedSummary(.allstar, facts: f), "Signs in as N0CALL.")
        XCTAssertEqual(NetworkReadiness.savedSummary(.echolink, facts: f), "Logs in as N0CALL-L.")
        XCTAssertEqual(
            NetworkReadiness.savedSummary(.dstar, facts: f), "Software vocoder, on this Mac.")
        XCTAssertEqual(
            NetworkReadiness.savedSummary(.dmr, facts: f), "Radio ID 1234567. Password for TGIF.")
        XCTAssertEqual(NetworkReadiness.savedSummary(.nxdn, facts: f), "NXDN ID 12345.")
    }
}
