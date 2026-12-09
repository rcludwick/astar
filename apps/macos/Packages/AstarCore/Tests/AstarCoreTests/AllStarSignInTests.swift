// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import XCTest

@testable import AstarCore

final class AllStarSignInTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suite = "astar.tests.signin.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testDefaultIsWebTransceiverThenAppAuth() {
        XCTAssertEqual(AllStarSignIn.load(defaults), .wtFirst)
        let session = hermeticSession(FakeStation(), defaults: defaults)
        XCTAssertEqual(session.signInMethod, .wtFirst)
        XCTAssertEqual(
            CallSession.stationConfig(credentials: nil, audio: AudioSettings()).portalAuth,
            .wtFirst)
    }

    func testUnknownStoredValueReadsAsTheDefault() {
        defaults.set("carrier-pigeon", forKey: AllStarSignIn.defaultsKey)
        XCTAssertEqual(AllStarSignIn.load(defaults), .wtFirst)
    }

    func testEachMethodPersistsAndReachesTheStation() {
        let fake = FakeStation()
        let session = hermeticSession(fake, defaults: defaults)
        for method in PortalAuth.allCases {
            session.setSignInMethod(method)
            XCTAssertEqual(session.signInMethod, method)
            XCTAssertEqual(defaults.string(forKey: AllStarSignIn.defaultsKey), method.configValue)
            XCTAssertEqual(AllStarSignIn.load(defaults), method)
            // A fresh session (the next launch) reads it back.
            XCTAssertEqual(hermeticSession(FakeStation(), defaults: defaults).signInMethod, method)
        }
        XCTAssertEqual(fake.portalAuthCalls, PortalAuth.allCases)
    }

    func testARebuiltStationGetsTheChosenMethod() {
        let session = hermeticSession(FakeStation(), defaults: defaults)
        session.setSignInMethod(.appAuthOnly)
        let rebuilt = FakeStation()
        session.reconfigure(station: rebuilt, hasCredentials: true)
        XCTAssertEqual(rebuilt.portalAuthCalls.last, .appAuthOnly)
    }

    func testStationConfigCarriesTheMethod() {
        let config = CallSession.stationConfig(
            credentials: nil, audio: AudioSettings(), portalAuth: .appAuthFirst)
        XCTAssertEqual(config.portalAuth, .appAuthFirst)
    }

    func testLabelsAndConfigSpellings() {
        XCTAssertEqual(
            PortalAuth.allCases.map(AllStarSignIn.label),
            [
                "WebTransceiver, then AppAuth (default)", "AppAuth, then WebTransceiver",
                "AppAuth only", "WebTransceiver only",
            ])
        XCTAssertEqual(
            PortalAuth.allCases.map(\.configValue),
            ["wt-first", "appauth-first", "appauth-only", "wt-only"])
        for m in PortalAuth.allCases {
            XCTAssertEqual(PortalAuth(configValue: m.configValue), m)
        }
        XCTAssertEqual(
            AllStarSignIn.retirementNote,
            "AllStarLink retires WebTransceiver sign-in on June 3, 2027.")
    }

    /// Export from one Mac, import on another: the method travels in the
    /// settings section and reaches the importing station at once.
    func testExportImportRoundTrip() {
        AllStarSignIn.save(.appAuthOnly, defaults)
        let sources = ConfigArchive.Sources(
            defaults: defaults.dictionaryRepresentation(), setups: [], micProfiles: [],
            selectedSetupID: nil, defaultSetupID: nil, directory: [], callsign: nil)
        let archive = ConfigArchive.make(sections: [.settings], from: sources)
        XCTAssertEqual(archive.settings?[AllStarSignIn.defaultsKey], .string("appauth-only"))
        // Not in the other sections.
        XCTAssertNil(
            ConfigArchive.make(sections: [.interface], from: sources)
                .interface?[AllStarSignIn.defaultsKey])

        let otherSuite = "astar.tests.signin.import.\(UUID().uuidString)"
        let other = UserDefaults(suiteName: otherSuite)!
        defer { other.removePersistentDomain(forName: otherSuite) }
        let fake = FakeStation()
        let session = hermeticSession(fake, defaults: other)
        XCTAssertEqual(session.signInMethod, .wtFirst)
        ConfigTransfer.apply(
            archive, session: session,
            setupStore: UserDefaultsSetupStore(other),
            profileStore: UserDefaultsMicProfileStore(other), defaults: other)
        XCTAssertEqual(AllStarSignIn.load(other), .appAuthOnly)
        XCTAssertEqual(session.signInMethod, .appAuthOnly)
        XCTAssertEqual(fake.portalAuthCalls.last, .appAuthOnly)
    }
}
