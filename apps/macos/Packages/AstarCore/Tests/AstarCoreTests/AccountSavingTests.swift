import AstarStation
// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarCore

/// Stores that count their writes, so "saved nothing" is a number.
private final class CountingCredentialStore: CredentialStore {
    private let inner: InMemoryCredentialStore
    private(set) var writes = 0
    init(_ initial: Credentials? = nil) { inner = InMemoryCredentialStore(initial) }
    func load() -> Credentials? { inner.load() }
    func save(_ credentials: Credentials) throws {
        writes += 1
        try inner.save(credentials)
    }
    func clear() throws { try inner.clear() }
}

private final class CountingEchoLinkStore: EchoLinkCredentialStore {
    private let inner: InMemoryEchoLinkCredentialStore
    private(set) var writes = 0
    init(_ initial: [String: String] = [:]) { inner = InMemoryEchoLinkCredentialStore(initial) }
    func password(callsign: String) throws -> String? { try inner.password(callsign: callsign) }
    func savedCallsigns() throws -> Set<String> { try inner.savedCallsigns() }
    func save(_ password: String, callsign: String) throws {
        writes += 1
        try inner.save(password, callsign: callsign)
    }
    func remove(callsign: String) throws { try inner.remove(callsign: callsign) }
}

private final class CountingDmrStore: DmrPasswordStore {
    private let inner: InMemoryDmrPasswordStore
    private(set) var writes = 0
    init(_ initial: [String: String] = [:]) { inner = InMemoryDmrPasswordStore(initial) }
    func password(system: String) -> String? { inner.password(system: system) }
    func systems() -> Set<String> { inner.systems() }
    func save(_ password: String, system: String) throws {
        writes += 1
        try inner.save(password, system: system)
    }
    func remove(system: String) throws { try inner.remove(system: system) }
}

final class AccountSavingTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let name = "AccountSavingTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    private func session(
        defaults: UserDefaults, store: CredentialStore? = nil,
        echolink: EchoLinkCredentialStore? = nil, dmr: DmrPasswordStore? = nil,
        fake: FakeStation = FakeStation(),
        rebuilt: @escaping (Credentials?) -> Void = { _ in }
    ) -> CallSession {
        CallSession(
            station: fake, hasCredentials: store?.load() != nil,
            audioStore: MemoryAudioStore(),
            credentials: store?.load(), dmrPasswords: dmr, echolinkPasswords: echolink,
            userDefaults: defaults, credentialStore: store,
            stationBuilder: { creds, _ in
                rebuilt(creds)
                return (FakeStation(), creds != nil)
            })
    }

    // MARK: continuing without a change

    func testContinueWithoutChangesWritesNothing() throws {
        let allstar = CountingCredentialStore(Credentials(portalUser: "N0CALL", portalPass: "pw"))
        XCTAssertFalse(
            try AccountSaving.saveAllStar(password: "pw", callsign: "N0CALL", store: allstar))
        XCTAssertFalse(
            try AccountSaving.saveAllStar(password: nil, callsign: "N0CALL", store: allstar))
        XCTAssertFalse(
            try AccountSaving.saveAllStar(password: "", callsign: "N0CALL", store: allstar))
        XCTAssertEqual(allstar.writes, 0)

        let echo = CountingEchoLinkStore(["N0CALL": "pw"])
        XCTAssertFalse(
            try AccountSaving.saveEchoLink(password: "pw", callsign: "N0CALL", store: echo))
        XCTAssertEqual(echo.writes, 0)

        let dmrStore = CountingDmrStore(["tgif": "pw"])
        let d = freshDefaults()
        let s = session(defaults: d, dmr: dmrStore)
        s.dmrRadioID = "3123456"
        XCTAssertFalse(
            try AccountSaving.saveDMR(
                radioID: "3123456", system: "tgif", password: "pw", session: s, store: dmrStore))
        XCTAssertFalse(
            try AccountSaving.saveDMR(
                radioID: "3123456", system: "tgif", password: nil, session: s, store: dmrStore))
        XCTAssertEqual(dmrStore.writes, 0)

        s.nxdnRadioID = "1234"
        XCTAssertFalse(AccountSaving.saveNXDN(id: "1234", session: s))

        DStarVocoderPreference.save(.software, d)
        XCTAssertFalse(AccountSaving.saveDStar(.software, defaults: d))
    }

    func testUnsavedAnswerIsSavedAsShown() throws {
        let allstar = CountingCredentialStore()
        XCTAssertTrue(
            try AccountSaving.saveAllStar(password: "pw", callsign: "N0CALL", store: allstar))
        XCTAssertEqual(allstar.load(), Credentials(portalUser: "N0CALL", portalPass: "pw"))
        // A callsign change keeps the saved password when none is typed.
        XCTAssertTrue(
            try AccountSaving.saveAllStar(password: nil, callsign: "N1CALL", store: allstar))
        XCTAssertEqual(allstar.load(), Credentials(portalUser: "N1CALL", portalPass: "pw"))
        // No saved account and no password is an error, not a silent skip.
        XCTAssertThrowsError(
            try AccountSaving.saveAllStar(
                password: nil, callsign: "N0CALL", store: CountingCredentialStore()))

        let echo = CountingEchoLinkStore()
        XCTAssertTrue(
            try AccountSaving.saveEchoLink(password: "ep", callsign: "N0CALL", store: echo))
        XCTAssertEqual(try echo.password(callsign: "N0CALL"), "ep")

        let dmrStore = CountingDmrStore()
        let s = session(defaults: freshDefaults(), dmr: dmrStore)
        XCTAssertTrue(
            try AccountSaving.saveDMR(
                radioID: "3123456", system: "tgif", password: "dp", session: s, store: dmrStore))
        XCTAssertEqual(s.dmrRadioID, "3123456")
        XCTAssertEqual(dmrStore.password(system: "tgif"), "dp")

        XCTAssertTrue(AccountSaving.saveNXDN(id: "1234", session: s))
        XCTAssertEqual(s.nxdnRadioID, "1234")
    }

    func testDStarDefaultSavedWhenNeverSaved() {
        let d = freshDefaults()
        XCTAssertNil(d.string(forKey: DStarVocoderPreference.key))
        XCTAssertTrue(AccountSaving.saveDStar(.dongle, defaults: d))
        XCTAssertEqual(d.string(forKey: DStarVocoderPreference.key), "dongle")
        XCTAssertFalse(AccountSaving.saveDStar(.dongle, defaults: d))
        XCTAssertTrue(AccountSaving.saveDStar(.software, defaults: d))
        XCTAssertEqual(DStarVocoderPreference.load(d), .software)
    }

    // MARK: the callsign rule

    func testEchoLinkFollowsOnlyWhenEmptyOrSame() {
        let f = AccountSaving.echolinkCallsignAfterRename
        XCTAssertEqual(f("N0CALL", "N1CALL", ""), "N1CALL")
        XCTAssertEqual(f("N0CALL", "N1CALL", "N0CALL"), "N1CALL")
        XCTAssertEqual(f("N0CALL", "N1CALL", " n0call "), "N1CALL")
        XCTAssertEqual(f("N0CALL", "N1CALL", "W9XYZ-L"), "W9XYZ-L")
    }

    func testCallsignChangeUpdatesPortalUserWithoutSettingsOpen() {
        let store = CountingCredentialStore(Credentials(portalUser: "N0CALL", portalPass: "pw"))
        var rebuilt: [Credentials?] = []
        let s = session(defaults: freshDefaults(), store: store) { rebuilt.append($0) }
        s.operatorCallsign = "N1CALL"
        s.flushCallsignFollow()
        XCTAssertEqual(store.load(), Credentials(portalUser: "N1CALL", portalPass: "pw"))
        XCTAssertEqual(rebuilt, [Credentials(portalUser: "N1CALL", portalPass: "pw")])
        // No second write for the same callsign.
        s.flushCallsignFollow()
        XCTAssertEqual(store.writes, 1)
    }

    func testCallsignChangeWithNoAccountSavesNothing() {
        let store = CountingCredentialStore()
        var rebuilt = 0
        let s = session(defaults: freshDefaults(), store: store) { _ in rebuilt += 1 }
        s.operatorCallsign = "N1CALL"
        s.flushCallsignFollow()
        XCTAssertEqual(store.writes, 0)
        XCTAssertEqual(rebuilt, 0)
    }

    func testCallsignChangeMovesEchoLinkOnlyWhenItFollowed() {
        let d = freshDefaults()
        d.set("N0CALL", forKey: "m17.callsign")
        d.set("W9XYZ", forKey: "echolink.callsign")
        let separate = session(defaults: d)
        separate.operatorCallsign = "N1CALL"
        XCTAssertEqual(separate.echolinkCallsign, "W9XYZ")

        let d2 = freshDefaults()
        d2.set("N0CALL", forKey: "m17.callsign")
        d2.set("N0CALL", forKey: "echolink.callsign")
        let same = session(defaults: d2)
        same.operatorCallsign = "N1CALL"
        XCTAssertEqual(same.echolinkCallsign, "N1CALL")
    }

    // MARK: the typed-password tests save nothing

    func testWizardTestDoesNotSave() throws {
        let secret = "typed-B-\(UUID().uuidString)"
        let store = CountingCredentialStore(Credentials(portalUser: "N0CALL", portalPass: "A"))
        let d = freshDefaults()
        let fake = FakeStation()
        let s = session(defaults: d, store: store, fake: fake)
        _ = try s.testSignIn(.wtOnly, user: "N0CALL", password: secret)
        XCTAssertEqual(fake.typedSignInTests.map(\.user), ["N0CALL"])
        XCTAssertEqual(store.load()?.portalPass, "A")
        XCTAssertEqual(store.writes, 0)
        for (key, value) in d.dictionaryRepresentation() {
            XCTAssertFalse("\(key)=\(value)".contains(secret), "\(key) holds the password")
        }
    }

    // MARK: fix round 1

    func testSavingADmrPasswordLeavesTheRadioIDAlone() throws {
        let d = freshDefaults()
        d.set("3123456", forKey: "dmr.radioId")
        let dmrStore = CountingDmrStore()
        let s = session(defaults: d, dmr: dmrStore)
        let before = s.dmrRadioID
        XCTAssertTrue(
            try AccountSaving.saveDMR(
                radioID: nil, system: "tgif", password: "dp", session: s, store: dmrStore))
        XCTAssertEqual(s.dmrRadioID, before)
        XCTAssertEqual(d.string(forKey: "dmr.radioId"), "3123456")
    }

    private func callSnapshot(_ status: IaxStatus) -> CallSnapshot {
        CallSnapshot(
            status: status, ptt: false, remotePTT: false, txDB: -60, rxDB: -60, rttMS: nil,
            echolinkAvailable: false, echolinkActive: false, echolinkLoggedIn: false)
    }

    private func followSession(
        fake: FakeStation, rebuilt: @escaping () -> Void
    ) -> (CallSession, CountingCredentialStore) {
        let store = CountingCredentialStore(Credentials(portalUser: "N0CALL", portalPass: "pw"))
        let s = session(defaults: freshDefaults(), store: store, fake: fake) { _ in rebuilt() }
        return (s, store)
    }

    func testCallsignFollowWaitsForACallToEnd() {
        let fake = FakeStation()
        fake.snapshotToReturn = callSnapshot(.answered)
        var builds = 0
        let (s, store) = followSession(fake: fake) { builds += 1 }
        s.operatorCallsign = "N1CALL"
        s.flushCallsignFollow()
        XCTAssertEqual(store.load()?.portalUser, "N1CALL", "the user is saved at once")
        XCTAssertEqual(builds, 0, "the station is not swapped under a call")
        fake.snapshotToReturn = callSnapshot(.idle)
        s.poll()
        XCTAssertEqual(builds, 1)
        s.poll()
        s.flushCallsignFollow()
        XCTAssertEqual(builds, 1, "rebuilt once")
    }

    func testCallsignFollowWaitsForADialToFinish() {
        let fake = FakeStation()
        fake.snapshotToReturn = callSnapshot(.dialing)
        var builds = 0
        let (s, store) = followSession(fake: fake) { builds += 1 }
        s.operatorCallsign = "N1CALL"
        s.flushCallsignFollow()
        XCTAssertEqual(store.load()?.portalUser, "N1CALL")
        XCTAssertEqual(builds, 0)
        fake.snapshotToReturn = callSnapshot(.idle)
        s.poll()
        XCTAssertEqual(builds, 1)
    }

    func testTwoCallsignChangesDuringACallRebuildOnceWithTheLatest() {
        let fake = FakeStation()
        fake.snapshotToReturn = callSnapshot(.answered)
        var builds = 0
        let (s, store) = followSession(fake: fake) { builds += 1 }
        s.operatorCallsign = "N1CALL"
        s.flushCallsignFollow()
        s.operatorCallsign = "N2CALL"
        s.flushCallsignFollow()
        XCTAssertEqual(builds, 0)
        XCTAssertEqual(store.load()?.portalUser, "N2CALL")
        fake.snapshotToReturn = callSnapshot(.idle)
        s.poll()
        s.poll()
        XCTAssertEqual(builds, 1)
        XCTAssertEqual(store.load()?.portalUser, "N2CALL")
    }
}
