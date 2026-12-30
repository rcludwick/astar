// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import XCTest

    @testable import AstarUI

    @MainActor
    final class PlatformSeamTests: XCTestCase {
        func testPhoneAudioSourceListsNothing() async throws {
            let source = PhoneAudioDeviceSource()
            XCTAssertTrue(source.devices().inputs.isEmpty)
            XCTAssertTrue(source.devices().outputs.isEmpty)
            XCTAssertEqual(source.readiness(of: nil, input: true, ourPID: 1), .ready)

            let env = ShotEnvironment()
            defer { env.tearDown() }
            let monitor = AudioDeviceMonitor(session: env.session, source: source)
            XCTAssertFalse(monitor.choosesDevices)
            try await Task.sleep(nanoseconds: 200_000_000)
            XCTAssertTrue(monitor.inputs.isEmpty)
            XCTAssertTrue(monitor.outputs.isEmpty)
        }

        /// A list that arrives empty has arrived, though neither list changed.
        func testTheMonitorKnowsAnEmptyListFromNoneYet() async throws {
            let env = ShotEnvironment()
            defer { env.tearDown() }
            let source = ShotAudioDeviceSource()
            source.replace(inputs: [], outputs: [])
            let monitor = AudioDeviceMonitor(session: env.session, source: source)
            XCTAssertFalse(monitor.hasListed, "nothing has been asked yet")
            for _ in 0..<100 where !monitor.hasListed {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTAssertTrue(monitor.hasListed)
            XCTAssertEqual(monitor.inputs, [])
            XCTAssertEqual(monitor.outputs, [])
        }

        func testMonitorWithCoreAudioChoosesDevices() {
            let env = ShotEnvironment()
            defer { env.tearDown() }
            XCTAssertTrue(AudioDeviceMonitor(session: env.session).choosesDevices)
        }

        func testNoRemoteKeysReaderOpensNothing() {
            let reader = NoRemoteKeysReader()
            var calls = 0
            reader.onReport = { _ in calls += 1 }
            reader.onPresence = { _ in calls += 1 }
            reader.start(namePrefix: "M600")
            reader.stop()
            XCTAssertEqual(calls, 0)
        }
    }
#endif
