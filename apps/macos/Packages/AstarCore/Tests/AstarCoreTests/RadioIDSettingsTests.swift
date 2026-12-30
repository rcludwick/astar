// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarTestSupport
import XCTest

@testable import AstarCore

final class RadioIDSettingsTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        ScratchSuite("radioid-settings").defaults
    }

    func testAbsentKeysLoadOffAndWeekly() {
        let s = UserDefaultsRadioIDSettingsStore(freshDefaults()).load()
        XCTAssertFalse(s.syncEnabled)
        XCTAssertEqual(s.interval, .weekly)
    }

    func testRoundTrip() {
        let store = UserDefaultsRadioIDSettingsStore(freshDefaults())
        store.save(RadioIDSettings(syncEnabled: true, interval: .monthly))
        XCTAssertEqual(store.load(), RadioIDSettings(syncEnabled: true, interval: .monthly))
    }

    func testUnknownIntervalLoadsWeekly() {
        let d = freshDefaults()
        d.set("fortnightly", forKey: "radioid.interval")
        d.set(true, forKey: "radioid.syncEnabled")
        let s = UserDefaultsRadioIDSettingsStore(d).load()
        XCTAssertEqual(s.interval, .weekly)
        XCTAssertTrue(s.syncEnabled)
    }

    func testIntervalSecondsAndTitles() {
        XCTAssertEqual(RadioIDInterval.daily.seconds, 86_400)
        XCTAssertEqual(RadioIDInterval.weekly.seconds, 604_800)
        XCTAssertEqual(RadioIDInterval.monthly.seconds, 2_592_000)
        XCTAssertEqual(RadioIDInterval.allCases.map(\.title), ["Daily", "Weekly", "Monthly"])
    }
}
