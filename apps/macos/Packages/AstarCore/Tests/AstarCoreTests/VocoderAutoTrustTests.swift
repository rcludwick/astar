// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import XCTest

@testable import AstarCore

/// Auto-trust of a plugged-in xombe stick. Fakes only: nothing here opens a
/// serial port.
@MainActor
final class VocoderAutoTrustTests: XCTestCase {

    private let xombeCDC = VocoderCandidate(
        serial: "XOMBE1", port: "/dev/cu.usbmodemXOMBE1", product: "xombe_stick",
        kind: "xombe", usbID: "2e8a:0009")
    private let xombeFTDI = VocoderCandidate(
        serial: "XOMBEF", port: "/dev/cu.usbserial-XOMBEF", product: "USB-3000",
        kind: "xombe", usbID: "0403:6001")
    private let dvsi = VocoderCandidate(
        serial: "DVSI1", port: "/dev/cu.usbserial-DVSI1", product: "DVstick",
        kind: "dvsi", usbID: "0403:6015")

    private var store: InMemoryVocoderTrustStore!
    private var enroller: FakeVocoderEnroller!
    private var defaults: UserDefaults!
    private var suite = ""
    private var pushed: [[String]] = []

    override func setUp() {
        super.setUp()
        store = InMemoryVocoderTrustStore()
        enroller = FakeVocoderEnroller()
        suite = "VocoderAutoTrustTests-\(UUID())"
        defaults = UserDefaults(suiteName: suite)
        pushed = []
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func model() -> VocoderSettings {
        VocoderSettings(
            store: store, enroller: enroller,
            onTrustChanged: { [unowned self] in self.pushed.append($0) },
            dstarDefaults: defaults)
    }

    private func xombeTrusted(_ c: VocoderCandidate) -> VocoderEnrolment {
        VocoderEnrolment(
            result: .trusted, serial: c.serial, port: c.port, prodid: "AMBE3000R",
            model: "xombe stick (AMBE-3000R emulation)", message: "Added.")
    }

    private func xombeUnsupported(_ c: VocoderCandidate) -> VocoderEnrolment {
        VocoderEnrolment(
            result: .unsupported, serial: c.serial, port: c.port, prodid: "AMBE3003",
            model: nil, message: "Unsupported.")
    }

    func testOnlyTheXombeCDCIdentityQualifies() {
        XCTAssertTrue(VocoderAutoTrust.qualifies(xombeCDC))
        XCTAssertFalse(VocoderAutoTrust.qualifies(xombeFTDI))
        XCTAssertFalse(VocoderAutoTrust.qualifies(dvsi))
        let noID = VocoderCandidate(
            serial: "X", port: "/dev/cu.x", product: "xombe_stick", kind: "xombe", usbID: nil)
        XCTAssertFalse(VocoderAutoTrust.qualifies(noID))
    }

    func testRefreshAloneNeverEnrolsAXombe() {
        enroller.candidatesToReturn = [xombeCDC]
        let vm = model()
        vm.refresh()
        vm.refresh()
        XCTAssertEqual(enroller.enrolCalls, [])
    }

    func testAdoptEnrolsAPluggedInXombeAndTrustsIt() async {
        enroller.candidatesToReturn = [xombeCDC]
        enroller.script("XOMBE1", xombeTrusted(xombeCDC))
        let vm = model()
        vm.refresh()
        await vm.adoptAutoTrustableSticks()
        XCTAssertEqual(enroller.enrolCalls, ["XOMBE1"])
        XCTAssertEqual(vm.serials, ["XOMBE1"])
        XCTAssertEqual(pushed.last, ["XOMBE1"])
        XCTAssertEqual(vm.outcomes["XOMBE1"]?.result, .trusted)
    }

    func testAdoptNeverOpensAnFTDIStick() async {
        enroller.candidatesToReturn = [dvsi, xombeFTDI]
        let vm = model()
        vm.refresh()
        await vm.adoptAutoTrustableSticks()
        XCTAssertEqual(enroller.enrolCalls, [])
        XCTAssertTrue(vm.trusted.isEmpty)
    }

    func testAdoptDoesNotRetryAFailedXombeUntilReplugged() async {
        enroller.candidatesToReturn = [xombeCDC]
        enroller.script("XOMBE1", xombeUnsupported(xombeCDC))
        let vm = model()
        vm.refresh()
        await vm.adoptAutoTrustableSticks()
        await vm.adoptAutoTrustableSticks()
        XCTAssertEqual(enroller.enrolCalls.count, 1)
        XCTAssertEqual(vm.outcomes["XOMBE1"]?.result, .unsupported)
        enroller.candidatesToReturn = []
        vm.refresh()
        enroller.candidatesToReturn = [xombeCDC]
        vm.refresh()
        await vm.adoptAutoTrustableSticks()
        XCTAssertEqual(enroller.enrolCalls.count, 2)
    }

    func testRemovingAnAdoptedXombeKeepsItRemoved() async {
        enroller.candidatesToReturn = [xombeCDC]
        enroller.script("XOMBE1", xombeTrusted(xombeCDC))
        let vm = model()
        vm.refresh()
        await vm.adoptAutoTrustableSticks()
        vm.remove(serial: "XOMBE1")
        vm.refresh()
        await vm.adoptAutoTrustableSticks()
        XCTAssertEqual(enroller.enrolCalls.count, 1)
        XCTAssertTrue(vm.trusted.isEmpty)
        XCTAssertEqual(vm.dismissed, ["XOMBE1"])

        let again = model()
        XCTAssertEqual(again.dismissed, ["XOMBE1"])
        again.refresh()
        await again.adoptAutoTrustableSticks()
        XCTAssertEqual(enroller.enrolCalls.count, 1)
    }

    func testUseThisStickOnADismissedXombeTrustsItAgain() async {
        enroller.candidatesToReturn = [xombeCDC]
        enroller.script("XOMBE1", xombeTrusted(xombeCDC))
        let vm = model()
        vm.refresh()
        await vm.adoptAutoTrustableSticks()
        vm.remove(serial: "XOMBE1")
        XCTAssertTrue(vm.needsConfirmation(xombeCDC))
        await vm.enrol(xombeCDC)
        XCTAssertEqual(vm.serials, ["XOMBE1"])
        XCTAssertTrue(vm.dismissed.isEmpty)
        XCTAssertTrue(DismissedSticks.load(defaults).isEmpty)
    }

    func testFTDISticksAlwaysNeedConfirmation() {
        let vm = model()
        XCTAssertTrue(vm.needsConfirmation(dvsi))
        XCTAssertTrue(vm.needsConfirmation(xombeFTDI))
        XCTAssertFalse(vm.needsConfirmation(xombeCDC))
    }

    func testEnrolRecordsTheOutcomeForTheRow() async {
        enroller.script("CATCABLE", VocoderFixtures.noAnswer(VocoderFixtures.catCable))
        let vm = model()
        await vm.enrol(VocoderFixtures.catCable)
        XCTAssertEqual(vm.outcomes["CATCABLE"]?.result, .noAnswer)
        XCTAssertTrue(vm.trusted.isEmpty)
    }

    func testAdoptSkipsWhileAnotherEnrolmentRuns() async {
        enroller.candidatesToReturn = [dvsi, xombeCDC]
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        enroller.gate = gate
        let vm = model()
        vm.refresh()
        let manual = Task { await vm.enrol(dvsi) }
        let deadline = Date().addingTimeInterval(5)
        while vm.enrollingSerial != "DVSI1" {
            guard Date() < deadline else {
                XCTFail("enrolment never started")
                return
            }
            await Task.yield()
        }
        let adopted = await vm.adoptAutoTrustableSticks()
        XCTAssertEqual(adopted, [])
        gate.signal()
        await manual.value
        XCTAssertEqual(enroller.enrolCalls, ["DVSI1"])
    }

    func testAdoptSkipsAXombeWhoseSerialIsShared() async {
        let cable = VocoderCandidate(
            serial: "XOMBE1", port: "/dev/cu.usbserial-XOMBE1", product: "FT230X",
            kind: "dvsi", usbID: "0403:6015")
        enroller.candidatesToReturn = [xombeCDC, cable]
        let vm = model()
        vm.refresh()
        let adopted = await vm.adoptAutoTrustableSticks()
        XCTAssertEqual(adopted, [])
        XCTAssertEqual(enroller.enrolCalls, [])
    }

    func testTheDismissedListStaysOnThisMac() {
        XCTAssertTrue(
            ConfigArchive.machineLocalPrefixes.contains { DismissedSticks.key.hasPrefix($0) })
    }
}
