// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import XCTest

/// The shared screens name the device they are on.
final class DeviceWordsTests: XCTestCase {
    func testTheWizardsSummaryNamesTheDevice() {
        let summary = SoundStep.savedSummary(.builtIn, keptName: nil)
        #if os(macOS)
            XCTAssertEqual(summary, "This Mac’s microphone and speakers.")
        #else
            XCTAssertEqual(summary, "This iPhone’s microphone and speaker.")
        #endif
    }

    func testBluetoothSetUpNamesTheDevice() {
        let title = BluetoothPTTSettingsText.setUpButton(shortName: "B02PTT")
        #if os(macOS)
            XCTAssertEqual(title, "Set up the B02PTT on this Mac")
        #else
            XCTAssertEqual(title, "Set up the B02PTT on this iPhone")
        #endif
    }

    func testTheSystemsOwnApps() {
        #if os(macOS)
            XCTAssertEqual(DeviceWords.system, "macOS")
            XCTAssertEqual(DeviceWords.settingsApp, "System Settings")
            XCTAssertEqual(DeviceWords.filesApp, "Finder")
        #else
            XCTAssertEqual(DeviceWords.system, "iOS")
            XCTAssertEqual(DeviceWords.settingsApp, "Settings")
            XCTAssertEqual(DeviceWords.filesApp, "Files")
        #endif
    }
}
