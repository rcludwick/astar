// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import SwiftUI
    import XCTest

    @testable import AstarUI

    /// The rules the shared views follow on a phone, run on the Mac against
    /// the phone's values passed in.
    @MainActor
    final class PhoneViewRulesTests: XCTestCase {
        func testPickerHidesSerialWhenNotCapable() {
            let picker = PTTHardwarePicker(
                selection: .uci150, isEditable: true, includeSerial: false, onChoose: { _ in })
            // The picker reads its options through this model call.
            let titles = PTTHardwarePickerModel.options(
                selection: picker.shownSelection, includeSerial: picker.includeSerial
            ).map(\.title)
            XCTAssertFalse(titles.contains("AllScan UCI150"))
            XCTAssertFalse(titles.contains("Custom serial"))
            XCTAssertEqual(picker.shownSelection.title, "None")
        }

        func testPickerOffersSerialOnTheMac() {
            let picker = PTTHardwarePicker(
                selection: .uci150, isEditable: true, includeSerial: true, onChoose: { _ in })
            let titles = PTTHardwarePickerModel.options(
                selection: picker.shownSelection, includeSerial: picker.includeSerial
            ).map(\.title)
            XCTAssertTrue(titles.contains("AllScan UCI150"))
            XCTAssertTrue(titles.contains("Custom serial"))
        }

        func testSendPictureHiddenWhenNotCapable() {
            XCTAssertFalse(SstvSendCard.isShown(sendPictureCapable: false, sendShown: true))
            XCTAssertTrue(SstvSendCard.isShown(sendPictureCapable: true, sendShown: true))
            XCTAssertFalse(SstvSendCard.isShown(sendPictureCapable: true, sendShown: false))
            XCTAssertFalse(SstvSettingsView.showsSendPictureRow(sendPictureCapable: false))
            XCTAssertTrue(SstvSettingsView.showsSendPictureRow(sendPictureCapable: true))
        }
    }
#endif
