// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarTestSupport
import XCTest

@testable import AstarCore

/// `ProcessStorage` is the one switch the offscreen picture check throws so
/// that drawing the app reads no real preferences and no real Keychain item.
/// These tests pin both halves: by default nothing changes, and once
/// isolated, the stores that take no explicit argument follow the switch.
final class ProcessStorageTests: XCTestCase {
    private var suiteName = ""

    override func setUp() {
        super.setUp()
        suiteName = ScratchSuite("processstorage").name
    }

    override func tearDown() {
        ProcessStorage.reset()
        super.tearDown()
    }

    func testDefaultsAreTheRealOnesUntilIsolated() {
        XCTAssertTrue(ProcessStorage.defaults === UserDefaults.standard)
        XCTAssertNil(ProcessStorage.defaultsSuiteName)
        XCTAssertFalse(ProcessStorage.keychainIsInMemory)
        XCTAssertTrue(ProcessStorage.keychainBackend is SecItemBackend)
    }

    @MainActor
    func testIsolateRedirectsDefaultStores() {
        // suite-guard-ok: suiteName is a ScratchSuite name, a temporary path
        let suite = ProcessStorage.isolate(suiteName: suiteName)
        XCTAssertEqual(ProcessStorage.defaultsSuiteName, suiteName)
        XCTAssertTrue(ProcessStorage.defaults === suite)

        // A store built with no argument writes into the suite.
        DockPreference().save(false)
        XCTAssertEqual(suite.object(forKey: DockPreference.key) as? Bool, false)
        SettingsDisclosure().setExpanded(.backup, true)
        XCTAssertEqual(suite.object(forKey: SettingsSectionID.backup.defaultsKey) as? Bool, true)
    }

    func testIsolateKeepsKeychainItemsInMemory() throws {
        // suite-guard-ok: suiteName is a ScratchSuite name, a temporary path
        ProcessStorage.isolate(suiteName: suiteName)
        XCTAssertTrue(ProcessStorage.keychainIsInMemory)

        // A Keychain store built with no argument never reaches SecItem.
        let store = KeychainCredentialStore()
        XCTAssertNil(store.load())
        try store.save(Credentials(portalUser: "N0CALL", portalPass: "not-a-secret"))
        XCTAssertEqual(store.load()?.portalUser, "N0CALL")
        // A second store sees the same in-memory item, as two real ones would.
        XCTAssertEqual(KeychainCredentialStore().load()?.portalUser, "N0CALL")
        try store.clear()
        XCTAssertNil(store.load())
    }
}
