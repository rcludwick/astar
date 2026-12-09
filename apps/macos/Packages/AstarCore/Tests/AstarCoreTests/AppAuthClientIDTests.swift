// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import XCTest

@testable import AstarCore

final class AppAuthClientIDTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suite = "AppAuthClientIDTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    /// Generated on first ask, a UUID, stored, and the same ever after.
    func testGeneratedOnceAndStable() throws {
        XCTAssertNil(defaults.string(forKey: AppAuthClientID.defaultsKey))
        let first = AppAuthClientID.load(defaults)
        XCTAssertNotNil(UUID(uuidString: first), "a UUID: \(first)")
        XCTAssertEqual(defaults.string(forKey: AppAuthClientID.defaultsKey), first)
        XCTAssertEqual(AppAuthClientID.load(defaults), first)
        XCTAssertEqual(AppAuthClientID.load(defaults), first)
    }

    /// A stored value that is not a UUID is replaced, once.
    func testGarbageIsReplacedOnce() {
        defaults.set("not-a-uuid", forKey: AppAuthClientID.defaultsKey)
        let fresh = AppAuthClientID.load(defaults)
        XCTAssertNotEqual(fresh, "not-a-uuid")
        XCTAssertNotNil(UUID(uuidString: fresh))
        XCTAssertEqual(AppAuthClientID.load(defaults), fresh)
    }

    /// The id never travels in an exported config file.
    func testNeverExported() {
        let domain: [String: Any] = [AppAuthClientID.defaultsKey: AppAuthClientID.load(defaults)]
        XCTAssertTrue(ConfigArchive.settingsSlice(from: domain).isEmpty)
        XCTAssertTrue(ConfigArchive.interfaceSlice(from: domain).isEmpty)
    }

    /// The station config carries whatever id it is handed.
    func testStationConfigCarriesTheClientId() {
        let id = AppAuthClientID.load(defaults)
        let config = CallSession.stationConfig(
            credentials: nil, audio: AudioSettings(), appClientId: id)
        XCTAssertEqual(config.appClientId, id)
    }
}
