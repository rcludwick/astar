// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import XCTest

@testable import AstarCore

/// A phone leaves USB radio interfaces out: the picker offers None and the
/// Bluetooth buttons, a config naming a serial device reads as None and opens
/// nothing, and the config itself is not rewritten.
final class PTTHardwarePhoneTests: XCTestCase {

    private func fixture() throws -> Data {
        let url = try XCTUnwrap(
            Bundle.module.url(
                forResource: "astar-config-v1", withExtension: "astarconfig",
                subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    private func uciSetup() -> Setup {
        var setup = Setup(
            id: "phone-test", name: "UCI150", hardwareProfileID: HardwareProfileRegistry.uci150ID)
        setup.serial = .uci150
        return setup
    }

    func testPhoneOptionsHaveNoSerial() {
        let opts = PTTHardwareChoice.all(includeSerial: false)
        XCTAssertEqual(opts.first, PTTHardwareChoice.none)
        XCTAssertFalse(opts.contains(.uci150))
        XCTAssertFalse(opts.contains(.customSerial))
        XCTAssertEqual(opts.count, 1 + BLEButtonDevices.all.count)
    }

    func testMacOptionsKeepSerial() {
        let opts = PTTHardwareChoice.all()
        XCTAssertTrue(opts.contains(.uci150))
        XCTAssertTrue(opts.contains(.customSerial))
    }

    func testPhoneShowsSerialSelectionAsNone() {
        XCTAssertEqual(PTTHardwarePickerModel.shownSelection(.uci150, includeSerial: false), .none)
        XCTAssertEqual(
            PTTHardwarePickerModel.shownSelection(.customSerial, includeSerial: false), .none)
        XCTAssertFalse(
            PTTHardwarePickerModel.options(selection: .uci150, includeSerial: false).contains(
                .uci150))
        XCTAssertEqual(PTTHardwarePickerModel.shownSelection(.uci150, includeSerial: true), .uci150)
        let ble = PTTHardwareChoice.bluetooth(deviceID: "inrico-b02ptt")
        XCTAssertEqual(PTTHardwarePickerModel.shownSelection(ble, includeSerial: false), ble)
    }

    func testPhonePlanForUCI150ConfigOpensNothing() {
        let setup = uciSetup()
        XCTAssertEqual(PTTHardwarePlan.plan(for: setup, includeSerial: false), .noHardware)
        XCTAssertEqual(PTTHardwarePlan.plan(for: setup), .serial(.uci150))
    }

    func testPhonePlanKeepsBluetooth() {
        var setup = uciSetup()
        let spec = BluetoothPTTSpec(deviceID: "inrico-b02ptt")
        setup.bluetoothPTT = spec
        XCTAssertEqual(PTTHardwarePlan.plan(for: setup, includeSerial: false), .bluetooth(spec))
    }

    func testPhoneLeavesTheConfigsSerialFieldsAlone() throws {
        let archive = try ConfigArchive.decode(try fixture())
        let setups = try XCTUnwrap(archive.rigs?.setups)
        let uci = try XCTUnwrap(setups.first { $0.name == "UCI150" })
        XCTAssertNotNil(uci.serial, "the v1 fixture's UCI150 rig carries serial fields")
        for original in [uci, uciSetup()] {
            XCTAssertEqual(PTTHardwarePlan.plan(for: original, includeSerial: false), .noHardware)
            let again = try JSONDecoder().decode(
                Setup.self, from: try JSONEncoder().encode(original))
            XCTAssertEqual(again.hardwareProfileID, original.hardwareProfileID)
            XCTAssertEqual(again.serial, original.serial)
            XCTAssertEqual(again, original)
        }
    }

    func testCapabilitiesAreTrueOnTheMac() {
        #if os(macOS)
            XCTAssertTrue(PlatformCapabilities.serialPTT)
            XCTAssertTrue(PlatformCapabilities.sendPicture)
            XCTAssertTrue(PlatformCapabilities.remoteKeys)
        #else
            XCTAssertFalse(PlatformCapabilities.serialPTT)
            XCTAssertFalse(PlatformCapabilities.sendPicture)
            XCTAssertFalse(PlatformCapabilities.remoteKeys)
        #endif
    }
}
