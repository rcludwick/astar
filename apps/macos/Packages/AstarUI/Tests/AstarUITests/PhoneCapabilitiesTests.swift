// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(iOS)
    import AstarCore
    import XCTest

    /// The iPhone half of the capability check. AstarCore's own tests run on
    /// the Mac only, so the phone's values are pinned here, where
    /// `just app-test-ios` runs them.
    final class PhoneCapabilitiesTests: XCTestCase {
        func testPhoneHasNoSerialPTTAndNoPictureSending() {
            XCTAssertFalse(PlatformCapabilities.serialPTT)
            XCTAssertFalse(PlatformCapabilities.sendPicture)
        }

        func testPhoneEngineGateStaysShut() {
            XCTAssertFalse(PlatformCapabilities.pictureSendingCompiled)
        }

        /// A session built with no say in the matter (the default every
        /// caller gets) refuses picture sending on the phone, with the
        /// setting on or off.
        @MainActor
        func testDefaultSessionOnPhoneRefusesPictureSending() {
            let suite = "astar.phone.caps.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let session = CallSession(
                station: NullStation(), hasCredentials: false, userDefaults: defaults)
            XCTAssertFalse(session.pictureSendingCompiled)
            session.sstvSettings.sendShown = true
            XCTAssertEqual(session.sstvSendAvailability, .hidden)
        }
    }
#endif
