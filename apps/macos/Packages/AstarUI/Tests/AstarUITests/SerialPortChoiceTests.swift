// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AppKit
    import AstarCore
    import AstarSerial
    import SwiftUI
    import XCTest

    @testable import AstarUI

    /// Ends the test run when the main thread has not come back in time. A
    /// hang inside one layout pass never returns to XCTest, so only another
    /// thread can say so.
    private final class HangLimit: @unchecked Sendable {
        private let done = DispatchSemaphore(value: 0)

        init(_ seconds: Double, _ what: String) {
            let done = self.done
            Thread.detachNewThread {
                if done.wait(timeout: .now() + seconds) == .timedOut {
                    fatalError("the main thread hung for \(Int(seconds)) s: \(what)")
                }
            }
        }

        func finished() { done.signal() }
    }

    /// Settings → Audio configs → a UCI150's Serial port row, in the real
    /// settings list. The controller has no opener and the ports are made up,
    /// so no device is listed, opened or keyed.
    @MainActor
    final class SerialPortChoiceTests: XCTestCase {
        private static let radio = "/dev/cu.wchusbserialSHOTS1"
        private static let cable = "/dev/cu.wchusbserial3120"

        private var env: ShotEnvironment!

        override func setUp() async throws { env = ShotEnvironment() }
        override func tearDown() async throws {
            env.tearDown()
            env = nil
        }

        /// A saved UCI150 config, in use, with its card open.
        private func settings(pluggedIn: Bool = true) -> (host: OffscreenHost, id: String) {
            env.serialPorts.detected = pluggedIn ? Self.radio : nil
            env.serialPorts.others = pluggedIn ? [Self.cable] : []
            var setup = ShotCatalog.headsetSetup
            setup.hardwareProfileID = HardwareProfileRegistry.uci150ID
            setup.bluetoothPTT = nil
            setup.serial = .uci150
            env.setups.update(setup)
            env.setups.apply(id: setup.id)
            env.setups.focusNewID = setup.id
            for id in SettingsSectionID.allCases {
                env.settingsDisclosure.setExpanded(id, id == .savedConfigs)
            }
            env.navigation.pane = .settings
            let host = OffscreenHost {
                ShotCatalog.popover(self.env).appObjects(self.env.objects)
                    .defaultAppStorage(self.env.defaults)
                    .frame(width: 420, height: 1400)
            }
            return (host, setup.id)
        }

        private func serial(_ id: String) throws -> SerialLineSpec {
            try XCTUnwrap(env.setups.setups.first { $0.id == id }?.serial)
        }

        /// Choosing Manual once left the main thread in a loop for ever.
        func testChoosingManualDoesNotHangTheSettingsList() throws {
            let limit = HangLimit(60, "choosing Manual for the serial port")
            defer { limit.finished() }
            let (host, id) = settings()
            XCTAssertTrue(env.serial.settings.enabled, "the config in use drives the serial port")

            try host.press("Manual")
            XCTAssertFalse(try serial(id).isAutodetect, "the choice is kept")
            XCTAssertEqual(try serial(id).portPath, Self.radio, "starts at the one found")
            XCTAssertEqual(env.serial.settings.config.portPath, Self.radio)
            XCTAssertTrue(try host.element("Manual").isSelected)

            try host.press("Auto-detect")
            XCTAssertTrue(try serial(id).isAutodetect)
            XCTAssertNil(env.serial.settings.config.portPath)
        }

        /// It was not only Manual: any change to the row did the same.
        func testChangingAnyOfTheSerialLinesDoesNotHangTheSettingsList() throws {
            let limit = HangLimit(60, "changing a serial line setting")
            defer { limit.finished() }
            let (host, id) = settings()
            let changes: [(inout SerialLineSpec) -> Void] = [
                { $0.debounceMs = 100 },
                { $0.keyLineRaw = 1 },
                { $0.keyActiveHigh.toggle() },
                { $0.radioLineRaw = 1 },
                { $0.radioActiveHigh.toggle() },
                { $0.rxFloorDb = -30 },
                { $0.rxHangMs = 500 },
                {
                    $0.autodetect = false
                    $0.portPath = Self.cable
                },
                { $0.portPath = Self.radio },
                { $0.portPath = "/dev/cu.gone" },
            ]
            for change in changes {
                var setup = try XCTUnwrap(env.setups.setups.first { $0.id == id })
                change(&setup.serial!)
                env.setups.update(setup)
                host.settle()
                XCTAssertEqual(try serial(id), setup.serial)
            }
        }

        // MARK: - When the port does not open

        private struct Refused: Error, CustomStringConvertible {
            var description: String { "the chosen serial port is not connected" }
        }

        /// A chosen port that is gone is asked for again, over USB, until it
        /// is back. Nothing else is opened in its place meanwhile.
        func testAChosenPortThatIsGoneIsAskedForAgain() throws {
            var asked: [SerialConfig] = []
            let serial = SerialController(
                store: UserDefaultsSerialSettingsStore(env.defaults),
                profileStore: UserDefaultsHardwareProfileStore(env.defaults),
                opener: {
                    asked.append($0)
                    throw Refused()
                }, ports: env.serialPorts)
            serial.attach(to: env.session)
            XCTAssertNil(serial.problem)
            var spec = SerialLineSpec.uci150
            spec.autodetect = false
            spec.portPath = Self.radio
            serial.applySerial(spec, enabled: true)
            XCTAssertEqual(
                serial.problem,
                "Couldn’t open serial device: the chosen serial port is not connected")

            let limit = Date().addingTimeInterval(20)
            while asked.count < 2, Date() < limit {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            XCTAssertGreaterThanOrEqual(asked.count, 2)
            XCTAssertTrue(asked.allSatisfy { $0.portPath == Self.radio && $0.transport == .usb })

            serial.applySerial(nil, enabled: false)
            XCTAssertNil(serial.problem, "an unused port has no problem to show")
        }

        // MARK: - Manual with no port chosen yet

        /// What a controller asked its opener for. The opener always refuses.
        private final class Asked {
            var configs: [SerialConfig] = []
        }

        /// A controller over the test's own settings, as at each launch.
        private func launch(_ asked: Asked) -> SerialController {
            let serial = SerialController(
                store: UserDefaultsSerialSettingsStore(env.defaults),
                profileStore: UserDefaultsHardwareProfileStore(env.defaults),
                opener: {
                    asked.configs.append($0)
                    throw Refused()
                }, ports: env.serialPorts)
            serial.attach(to: env.session)
            return serial
        }

        private func manual(_ port: String?, over transport: Transport = .usb) -> SerialLineSpec {
            var spec = SerialLineSpec.uci150
            spec.autodetect = false
            spec.portPath = port
            spec.transportRaw = transport.rawValue
            return spec
        }

        private func assertAsksForADevice(
            _ serial: SerialController, _ asked: Asked, _ what: String, line: UInt = #line
        ) {
            XCTAssertEqual(asked.configs.count, 0, "\(what): opened something", line: line)
            XCTAssertFalse(serial.isRetrying, "\(what): will open something later", line: line)
            XCTAssertEqual(
                serial.problem?.hasPrefix("Choose a device"), true,
                "\(what): says \(serial.problem ?? "nothing")", line: line)
        }

        /// The engine takes no port to mean "find one", which would open
        /// whatever radio interface is plugged in next.
        func testManualWithNoPortOpensNothingAndAsksForOne() {
            for transport in [Transport.usb, .tty] {
                for port in [nil, ""] {
                    let what = "\(transport), \(port ?? "nil")"
                    let asked = Asked()
                    let serial = launch(asked)
                    serial.applySerial(manual(port, over: transport), enabled: true)
                    assertAsksForADevice(serial, asked, what)

                    let relaunched = launch(asked)
                    assertAsksForADevice(relaunched, asked, "\(what), relaunched")
                    relaunched.setEnabled(false)
                    relaunched.setEnabled(true)
                    assertAsksForADevice(relaunched, asked, "\(what), off and on")

                    relaunched.applySerial(manual(Self.radio, over: transport), enabled: true)
                    XCTAssertEqual(asked.configs.map(\.portPath), [Self.radio], what)
                    relaunched.applySerial(nil, enabled: false)
                }
            }
        }

        func testAutoDetectAfterManualWithNoPortOpensAgain() {
            let asked = Asked()
            let serial = launch(asked)
            serial.applySerial(manual(nil), enabled: true)
            serial.applySerial(.uci150, enabled: true)
            XCTAssertEqual(asked.configs.map(\.portPath), [nil])
            serial.applySerial(nil, enabled: false)
        }

        /// Settings saved before this was remembered: an empty port was, and
        /// stays, Auto-detect.
        func testOlderSettingsWithNoPortStillAutoDetect() {
            env.defaults.set(true, forKey: "serial.enabled")
            env.defaults.set("", forKey: "serial.portPath")
            let asked = Asked()
            let serial = launch(asked)
            XCTAssertEqual(asked.configs.map(\.portPath), [nil])
            serial.applySerial(nil, enabled: false)
        }

        /// The same by way of the card, with nothing plugged in.
        func testChoosingManualWithNothingPluggedInKeepsNoPort() throws {
            let limit = HangLimit(60, "choosing Manual with nothing plugged in")
            defer { limit.finished() }
            let (host, id) = settings(pluggedIn: false)
            try host.press("Manual")
            XCTAssertFalse(try serial(id).isAutodetect)
            XCTAssertNil(try serial(id).portPath)

            let asked = Asked()
            assertAsksForADevice(launch(asked), asked, "the next launch")
        }

        // MARK: - Listing the ports

        /// Listing asks the whole USB bus, so a slider must not do it at each
        /// step of a drag.
        func testMovingASliderDoesNotListThePortsAgain() throws {
            let limit = HangLimit(60, "moving the debounce slider")
            defer { limit.finished() }
            let (host, id) = settings()
            host.settle()
            let before = env.serialPorts.autodetectCalls
            XCTAssertGreaterThan(before, 0)
            for step in 1...10 {
                var setup = try XCTUnwrap(env.setups.setups.first { $0.id == id })
                setup.serial?.debounceMs = UInt32(step * 10)
                env.setups.update(setup)
                host.settle()
            }
            XCTAssertEqual(env.serialPorts.autodetectCalls, before)
        }

        /// Nothing but the list of ports changes when a device is plugged in
        /// beside a card that waits for one.
        func testADevicePluggedInLaterShowsUp() throws {
            let limit = HangLimit(60, "plugging a device in")
            defer { limit.finished() }
            let (host, _) = settings(pluggedIn: false)
            XCTAssertFalse(host.shows("cu.wchusbserialSHOTS1"))
            env.serialPorts.detected = Self.radio
            let limitDate = Date().addingTimeInterval(15)
            while !host.shows("cu.wchusbserialSHOTS1"), Date() < limitDate {
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                host.settle()
            }
            XCTAssertTrue(host.shows("cu.wchusbserialSHOTS1"))
        }
    }

    extension OffscreenHost {
        /// Whether some element reads as `text`.
        fileprivate func shows(_ text: String) -> Bool {
            elements.contains { $0.label == text || $0.value == text }
        }
    }
#endif
