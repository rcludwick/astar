// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarCore
@testable import AstarStation

/// The stick choice behind Settings → Hardware. Every station is a fake and
/// every serial is made up: nothing opens a port.
@MainActor
final class HardwareSettingsTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suite: String!
    private var store: InMemoryVocoderTrustStore!
    private var fake: FakeStation!
    private var session: CallSession!

    override func setUp() async throws {
        suite = "astar.tests.hardware.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        store = InMemoryVocoderTrustStore()
        store.stored = [
            TrustedVocoder(serial: "TEST0001", prodid: "AMBE3000R", model: nil, lastSeen: nil),
            TrustedVocoder(serial: "TEST0002", prodid: nil, model: nil, lastSeen: nil),
        ]
        fake = FakeStation()
        session = CallSession(station: fake, userDefaults: defaults)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func model() -> VocoderSettings {
        VocoderSettings(
            store: store, enroller: FakeVocoderEnroller(), dstarDefaults: defaults,
            onStickChoiceChanged: { [session] stick, chips in
                session!.applyStickChoice(stick: stick, chips: chips)
            },
            stickReporter: { [session] in session!.vocoderSticks() })
    }

    func testStickChoiceDefaultsToAutomatic() {
        let vm = model()
        XCTAssertEqual(vm.stickChoice, "auto")
        XCTAssertEqual(StickChoiceSettings.load(defaults), "auto")
        XCTAssertEqual(StickChoiceSettings.key, "vocoder.stick")
    }

    func testChoosingAStickSavesAndPushesChipsToTheEngine() {
        let vm = model()
        fake.stickReportToReturn = VocoderStickReport(
            choice: "TEST0001", notice: nil,
            sticks: [VocoderStickRow(serial: "TEST0001", attached: false, active: true)])
        vm.chooseStick("TEST0001")
        XCTAssertEqual(vm.stickChoice, "TEST0001")
        XCTAssertEqual(defaults.string(forKey: "vocoder.stick"), "TEST0001")
        // The session's launch push ("auto") comes first, then this choice.
        XCTAssertEqual(fake.vocoderChoiceCalls.count, 2)
        XCTAssertEqual(fake.vocoderChoiceCalls[1].stick, "TEST0001")
        XCTAssertEqual(fake.vocoderChoiceCalls[1].chips, ["TEST0001": "AMBE3000R"])
        XCTAssertEqual(vm.stickReport?.choice, "TEST0001")
    }

    func testChoosingAnUntrustedStickFallsBackToAutomatic() {
        let vm = model()
        vm.chooseStick("NOTTRUSTED")
        XCTAssertEqual(vm.stickChoice, "auto")
        XCTAssertEqual(fake.vocoderChoiceCalls.last?.stick, "auto")
    }

    func testRemovingTheChosenStickResetsToAutomatic() {
        let vm = model()
        vm.chooseStick("TEST0001")
        vm.remove(serial: "TEST0001")
        XCTAssertEqual(vm.stickChoice, "auto")
        XCTAssertEqual(defaults.string(forKey: "vocoder.stick"), "auto")
        XCTAssertEqual(fake.vocoderChoiceCalls.last?.stick, "auto")
    }

    func testRemovingAnotherStickKeepsTheChoice() {
        let vm = model()
        vm.chooseStick("TEST0001")
        vm.remove(serial: "TEST0002")
        XCTAssertEqual(vm.stickChoice, "TEST0001")
    }

    func testOldCandidateJsonStillDecodes() throws {
        let old = Data(#"[{"serial":"TEST0001","port":"/dev/null"}]"#.utf8)
        let list = try JSONDecoder().decode([VocoderCandidate].self, from: old)
        XCTAssertEqual(list, [VocoderCandidate(serial: "TEST0001", port: "/dev/null")])
        XCTAssertNil(list[0].product)
        XCTAssertNil(list[0].kind)
        XCTAssertNil(list[0].usbID)
        let new = Data(
            #"[{"serial":"TEST0001","port":"/dev/null","product":"AMBE3000R","kind":"dvsi-3000"}]"#.utf8)
        let decoded = try JSONDecoder().decode([VocoderCandidate].self, from: new)
        XCTAssertEqual(decoded[0].product, "AMBE3000R")
        XCTAssertEqual(decoded[0].kind, "dvsi-3000")
    }

    func testCandidateJsonCarriesTheUsbID() throws {
        let json = Data(
            #"[{"serial":"X1","port":"/dev/cu.x","product":"xombe_stick","kind":"xombe","usb_id":"2e8a:0009"}]"#
                .utf8)
        let list = try JSONDecoder().decode([VocoderCandidate].self, from: json)
        XCTAssertEqual(list[0].usbID, "2e8a:0009")
    }

    func testTheStickReportDecodesTheEnginesJson() throws {
        let json = Data(
            #"""
            {"choice":"auto","notice":null,"sticks":[
             {"serial":"TEST0001","port":"/dev/null","attached":true,"kind":"xombe-3000",
              "label":"Xombe stick","supported":true,"active":true},
             {"serial":"TEST0002","port":null,"attached":false,"kind":null,
              "label":null,"supported":null,"active":false}]}
            """#.utf8)
        let report = try JSONDecoder().decode(VocoderStickReport.self, from: json)
        XCTAssertEqual(report.choice, "auto")
        XCTAssertNil(report.notice)
        XCTAssertEqual(report.sticks.count, 2)
        XCTAssertTrue(report.sticks[0].active)
        XCTAssertNil(report.sticks[1].supported)
    }

    func testStickKindsMatchTheEnginesNamesAndSupport() {
        XCTAssertEqual(
            VocoderStickKind.allCases.map(\.engineName),
            ["dvsi-3000", "xombe-3000", "dvsi-3003", "xombe-3003"])
        for kind in VocoderStickKind.allCases {
            XCTAssertEqual(VocoderStickKind(engineName: kind.engineName), kind)
        }
        XCTAssertNil(VocoderStickKind(engineName: "dvsi-4020"))
        // A DVstick 33 is supported now; only a xombe 3003 is refused.
        XCTAssertEqual(
            VocoderStickKind.allCases.filter(\.isSupported), [.dvstick30, .xombe3000, .dvstick33])
        XCTAssertTrue(VocoderStickKind.xombe3000.isXombe)
        XCTAssertFalse(VocoderStickKind.dvstick33.isXombe)
    }
}
