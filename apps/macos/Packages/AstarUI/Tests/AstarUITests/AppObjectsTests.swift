// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import SwiftUI
    import XCTest

    @testable import AstarUI

    /// Reads every object the views read. A view that asks for an object
    /// nobody injected traps, so reaching the end of `body` is the check.
    private struct Probe: View {
        let didRead: @MainActor () -> Void
        @Environment(CallSession.self) var session
        @Environment(ReflectorDirectory.self) var reflectors
        @Environment(DmrTalkgroupDirectory.self) var dmrTalkgroups
        @Environment(AllStarDirectory.self) var allstar
        @Environment(SerialController.self) var serial
        @Environment(BluetoothPTTController.self) var bluetooth
        @Environment(RemoteKeysController.self) var remoteKeys
        @Environment(SetupController.self) var setups
        @Environment(MicAnalyzerController.self) var micAnalyzer
        @Environment(AudioDeviceMonitor.self) var deviceMonitor
        @Environment(AppNavigation.self) var navigation
        @Environment(VocoderSettings.self) var vocoders
        @Environment(RadioIDSync.self) var radioID
        @Environment(Dialer.self) var dialer
        @Environment(SetupWizardModel.self) var wizard
        @Environment(UpdateChecker.self) var updates

        var body: some View {
            // Reading each property is what looks the object up, and what
            // traps when nobody injected it.
            let objects: [AnyObject] = [
                session, reflectors, dmrTalkgroups, allstar, serial, bluetooth, remoteKeys,
                setups, micAnalyzer, deviceMonitor, navigation, vocoders, radioID, dialer, wizard,
                updates,
            ]
            didRead()
            return Text("\(objects.count)")
        }
    }

    @MainActor
    final class AppObjectsTests: XCTestCase {
        func testAppObjectsInjectsEveryObject() {
            let env = ShotEnvironment()
            defer { env.tearDown() }
            var ran = false
            let renderer = ImageRenderer(
                content: Probe(didRead: { ran = true }).appObjects(env.objects))
            _ = renderer.cgImage
            XCTAssertTrue(ran, "the probe's body never ran: an object was not injected")
        }
    }
#endif

#if os(iOS)
    import AstarCore
    import XCTest

    @testable import AstarUI

    @MainActor
    final class PhoneObjectsTests: XCTestCase {
        func testPhoneObjectsHaveNoDeviceChoice() {
            XCTAssertFalse(AppObjects.phone().deviceMonitor.choosesDevices)
        }
    }
#endif
