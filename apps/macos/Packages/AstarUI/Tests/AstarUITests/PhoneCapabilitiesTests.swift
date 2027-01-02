// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(iOS)
    import AstarCore
    import AstarTestSupport
    import XCTest

    /// The iPhone half of the capability check. AstarCore's own tests run on
    /// the Mac only, so the phone's values are pinned here, where
    /// `just app-test-ios` runs them.
    final class PhoneCapabilitiesTests: XCTestCase {
        func testPhoneHasNoSerialPTTNoExtraKeysAndNoPictureSending() {
            XCTAssertFalse(PlatformCapabilities.serialPTT)
            XCTAssertFalse(PlatformCapabilities.remoteKeys)
            XCTAssertFalse(PlatformCapabilities.sendPicture)
        }

        /// The App Store handles updates there. Expand All must still turn
        /// into Collapse All once every section there is stands open.
        @MainActor
        func testAPhoneHasNoUpdatesSection() {
            XCTAssertFalse(PlatformCapabilities.updateNotice)
            XCTAssertFalse(SettingsSectionID.shown.contains(.updates))
            let disclosure = SettingsDisclosure(defaults: ScratchSuite("phone.sections").defaults)
            disclosure.setAll(false)
            for id in SettingsSectionID.shown {
                XCTAssertFalse(disclosure.allExpanded, "\(id) is still folded")
                disclosure.setExpanded(id, true)
            }
            XCTAssertTrue(disclosure.allExpanded)
        }

        func testPhoneEngineGateStaysShut() {
            XCTAssertFalse(PlatformCapabilities.pictureSendingCompiled)
        }

        /// A session built with no say in the matter (the default every
        /// caller gets) refuses picture sending on the phone, with the
        /// setting on or off.
        @MainActor
        func testDefaultSessionOnPhoneRefusesPictureSending() {
            let defaults = ScratchSuite("phone.caps").defaults
            let session = CallSession(
                station: NullStation(), hasCredentials: false, userDefaults: defaults)
            XCTAssertFalse(session.pictureSendingCompiled)
            session.sstvSettings.sendShown = true
            XCTAssertEqual(session.sstvSendAvailability, .hidden)
        }
    }
#endif
