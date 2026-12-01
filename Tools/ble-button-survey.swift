// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//
// ble-button-survey.swift — a listen-only survey of an unknown Bluetooth LE
// PTT button, to learn how it reports a press before astar gets a table row
// for it (crates/astar-ble-ptt/src/devices.rs).
//
// It links nothing from astar and never constructs a Station, so it cannot
// key anything. It scans, lists every named advertiser, connects to the first
// whose name matches the filter, discovers every service and characteristic,
// reads the readable ones once, and subscribes to every notify or indicate
// characteristic (the CCCD enables are the only writes it causes). Then it
// prints every value that arrives, timestamped, so pressing and releasing the
// button shows which characteristic carries it and what the bytes are.
//
// Run it by hand only, from a terminal, never from CI or an agent:
//   IAX_BLE_TESTS=1 swift Tools/ble-button-survey.swift [name-filter]
// The filter is a case-insensitive substring of the advertised name
// (default "pryme"). With "-" it only lists advertisers and connects to none.
// Stop it with Ctrl-C.

import CoreBluetooth
import Foundation

guard ProcessInfo.processInfo.environment["IAX_BLE_TESTS"] == "1" else {
    FileHandle.standardError.write(
        Data("ble-button-survey: hardware check; set IAX_BLE_TESTS=1 to run it.\n".utf8))
    exit(2)
}

let filter = (CommandLine.arguments.dropFirst().first ?? "pryme").lowercased()
let listOnly = filter == "-"
let started = Date()

func log(_ line: String) {
    print(String(format: "%9.3f  ", Date().timeIntervalSince(started)) + line)
    fflush(stdout)
}

func hex(_ data: Data?) -> String {
    guard let data, !data.isEmpty else { return "(empty)" }
    return data.map { String(format: "%02X", $0) }.joined(separator: " ")
}

func props(_ p: CBCharacteristicProperties) -> String {
    var out: [String] = []
    if p.contains(.read) { out.append("read") }
    if p.contains(.write) { out.append("write") }
    if p.contains(.writeWithoutResponse) { out.append("writeNoResp") }
    if p.contains(.notify) { out.append("notify") }
    if p.contains(.indicate) { out.append("indicate") }
    return "0x" + String(p.rawValue, radix: 16) + " [" + out.joined(separator: ",") + "]"
}

/// Services CoreBluetooth hides from apps, worth naming when advertised.
let hidService = CBUUID(string: "1812")

final class Survey: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var seen = Set<UUID>()
    private var subscribedAt: Date?

    func begin() {
        central = CBCentralManager(
            delegate: self, queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        log("adapter state \(central.state.rawValue) (5 is poweredOn)")
        if central.state == .unauthorized {
            log("Bluetooth permission refused for the app running this terminal."
                + " Run it from Terminal.app instead, or allow that app in System Settings"
                + " > Privacy & Security > Bluetooth.")
            exit(3)
        }
        guard central.state == .poweredOn else { return }
        // A button macOS already holds as a keyboard or headset may not
        // advertise; list what the system has connected for the usual services.
        let common = ["1812", "180F", "180A", "1800"].map { CBUUID(string: $0) }
        for p in central.retrieveConnectedPeripherals(withServices: common) {
            log("already connected to the system: \(p.name ?? "?") \(p.identifier)")
            if !listOnly, peripheral == nil, (p.name ?? "").lowercased().contains(filter) {
                connect(p)
            }
        }
        central.scanForPeripherals(
            withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        log("scanning; press the button once or power it on so it advertises")
    }

    func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi RSSI: NSNumber
    ) {
        let advertised = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        guard let name = peripheral.name ?? advertised else { return }
        if seen.insert(peripheral.identifier).inserted {
            let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?
                .map(\.uuidString) ?? []
            let maker = hex(advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data)
            log("advertiser \"\(name)\" RSSI \(RSSI) services \(services) maker data \(maker)")
            if services.contains(hidService.uuidString) {
                log("  note: advertises HID (1812); macOS keeps HID to itself, so a"
                    + " keyboard-style button shows up as key presses, not GATT")
            }
        }
        guard !listOnly, self.peripheral == nil, name.lowercased().contains(filter) else { return }
        log("matched \"\(name)\"; connecting")
        central.stopScan()
        connect(peripheral)
    }

    private func connect(_ target: CBPeripheral) {
        peripheral = target
        target.delegate = self
        central?.connect(target, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        log("connected; discovering every service")
        peripheral.discoverServices(nil)
    }

    func centralManager(
        _ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?
    ) {
        log("connect failed: \(error?.localizedDescription ?? "no error"); scanning again")
        self.peripheral = nil
        central.scanForPeripherals(withServices: nil, options: nil)
    }

    func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        log("disconnected: \(error?.localizedDescription ?? "no error"); reconnecting")
        subscribedAt = nil
        central.connect(peripheral, options: nil)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error { log("service discovery error: \(error.localizedDescription)") }
        for service in peripheral.services ?? [] {
            log("service \(service.uuid.uuidString)")
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        if let error { log("  characteristic discovery error: \(error.localizedDescription)") }
        for c in service.characteristics ?? [] {
            log("  \(service.uuid.uuidString) / \(c.uuid.uuidString) \(props(c.properties))")
            if c.properties.contains(.read) { peripheral.readValue(for: c) }
            if c.properties.contains(.notify) || c.properties.contains(.indicate) {
                peripheral.setNotifyValue(true, for: c)
            }
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?
    ) {
        let why = error.map { ", error \($0.localizedDescription)" } ?? ""
        log("subscribe \(characteristic.uuid.uuidString): \(characteristic.isNotifying)\(why)")
        if characteristic.isNotifying, subscribedAt == nil {
            subscribedAt = Date()
            log("ready: hold each button about 2 s and release, three times per button, one button at a time")
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error {
            log("value \(characteristic.uuid.uuidString) error: \(error.localizedDescription)")
            return
        }
        let text = characteristic.value.flatMap { String(data: $0, encoding: .utf8) }
            .map { " \"\($0.filter { $0.isASCII && !$0.isNewline })\"" } ?? ""
        let kind = characteristic.isNotifying ? "notify" : "read"
        log("\(kind) \(characteristic.uuid.uuidString) [\(hex(characteristic.value))]\(text)")
    }
}

let survey = Survey()
survey.begin()
signal(SIGINT) { _ in
    print("\nstopped")
    exit(0)
}
RunLoop.main.run()
