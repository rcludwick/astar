// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import XCTest

@testable import AstarCore

/// The Test buttons in Settings: what each outcome says, which server a DMR
/// test logs in to, and how `CallSession` keeps a test and a call apart.
///
/// Every test here lands on `FakeStation`. Nothing resolves a host and nothing
/// leaves the process. The radio ID, callsign and passwords are made up.
final class SettingsTestsTests: XCTestCase {

    private let secret = "not-a-real-password"

    private func scratchDefaults() -> UserDefaults {
        let suite = "astar.tests.settingstests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func snapshot(_ status: IaxStatus) -> CallSnapshot {
        CallSnapshot(
            status: status, ptt: false, remotePTT: false, txDB: -60, rxDB: -60, rttMS: nil,
            m17Available: true)
    }

    private func session(
        radioID: String = "1234567", passwords: [String: String]? = nil
    ) -> (CallSession, FakeStation) {
        let fake = FakeStation()
        fake.snapshotToReturn = snapshot(.idle)
        let session = CallSession(
            station: fake, hasCredentials: true,
            dmrPasswords: InMemoryDmrPasswordStore(passwords ?? ["tgif": secret]),
            userDefaults: scratchDefaults())
        session.operatorCallsign = "N0CALL"
        session.dmrRadioID = radioID
        session.poll()
        return (session, fake)
    }

    @discardableResult
    private func runTest(_ session: CallSession, system: String = "tgif") throws
        -> DMRLoginOutcome
    {
        try session.testDMRLogin(system: system, host: "dmr.invalid", port: 62031)
    }

    private func row(
        _ id: String, _ name: String, system: String, host: String, port: UInt16 = 62031
    ) -> DirectoryEntry {
        DirectoryEntry(
            network: .dmr, id: id, name: name,
            dial: .mmdvm(system: system, host: host, port: port))
    }

    // MARK: - What each outcome says

    func testEverySignInOutcomeHasItsText() {
        let expected: [SignInTestOutcome: String] = [
            .ok: "Signed in",
            .refused: "Wrong callsign or password",
            .noToken: "Signed in, but AllStarLink gave no token",
            .rateLimited: "Too many tries. Wait a moment, then test again.",
            .unreachable: "Couldn’t reach AllStarLink",
        ]
        for outcome in SignInTestOutcome.allCases {
            let result = SettingsTestResult.signIn(.success(outcome))
            XCTAssertEqual(result.text, expected[outcome], "\(outcome)")
            XCTAssertEqual(result.passed, outcome == .ok, "\(outcome)")
            XCTAssertEqual(
                result.credentialsRefused, outcome == .refused,
                "only a refusal turns the password field red: \(outcome)")
        }
        XCTAssertEqual(
            SettingsTestResult.signIn(.failure(NullStationError.noEngine)),
            SettingsTestResult.signIn(.success(.unreachable)))
    }

    func testEveryDMRLoginOutcomeHasItsText() {
        let expected: [DMRLoginOutcome: String] = [
            .accepted: "Login accepted",
            .passwordRefused: "Wrong password for this network",
            .idRefused: "This network refused your radio ID",
            .noAnswer: "No answer from the server",
            .closed: "The server closed the login",
            .unreachable: "Couldn’t reach the server",
        ]
        for outcome in DMRLoginOutcome.allCases {
            let result = SettingsTestResult.dmrLogin(.success(outcome))
            XCTAssertEqual(result.text, expected[outcome], "\(outcome)")
            XCTAssertEqual(result.passed, outcome == .accepted, "\(outcome)")
        }
        XCTAssertEqual(
            SettingsTestResult.dmrLogin(.failure(NullStationError.noEngine)),
            SettingsTestResult.dmrLogin(.success(.unreachable)))
    }

    /// A call is what stopped these, so the text must not blame the server.
    func testADMRTestStoppedByACallSaysSo() {
        let stoppers: [Error] = [
            CallSession.ConnectError.callInProgress,
            CallSession.ConnectError.dialInProgress,
            StationError(code: -4, text: "already connected"),
        ]
        for error in stoppers {
            let result = SettingsTestResult.dmrLogin(.failure(error))
            XCTAssertEqual(result.text, "Finish the call first, then test.", "\(error)")
            XCTAssertFalse(result.passed)
        }
    }

    /// Another test is not a call, and there is nothing to hang up.
    func testADMRTestStoppedByAnotherTestSaysSo() {
        let result = SettingsTestResult.dmrLogin(
            .failure(CallSession.ConnectError.testInProgress))
        XCTAssertEqual(result.text, "A test is still running. Try again in a moment.")
        XCTAssertFalse(result.passed)
    }

    /// A refusal astar made itself never reached a server, so it says what is
    /// missing instead.
    func testADMRTestRefusedHereSaysWhy() {
        let error = CallSession.ConnectError.missingDMRPassword
        XCTAssertEqual(
            SettingsTestResult.dmrLogin(.failure(error)).text, error.errorDescription)
    }

    // MARK: - Why the DMR button is off

    func testWhatStopsADMRTest() {
        func problem(_ id: String, address: Bool = true) -> String? {
            DmrTestButton.problem(radioID: id, hasAddress: address)
        }
        XCTAssertNil(problem("1234567"))
        XCTAssertNil(problem("16777215"), "the widest ID the wire carries")
        XCTAssertEqual(problem(""), "Enter your DMR radio ID first.")
        XCTAssertEqual(
            problem("16777216"), CallSession.ConnectError.dmrRadioIDOutOfRange.errorDescription)
        XCTAssertEqual(
            problem("0"), CallSession.ConnectError.dmrRadioIDOutOfRange.errorDescription)
        XCTAssertEqual(
            problem("1234567", address: false), "This network has no known server address.")
        XCTAssertEqual(
            DmrTestButton.help,
            "Logs in with your radio ID and password, then logs out. "
                + "A hotspot using the same ID may be disconnected.")
    }

    // MARK: - Which server a DMR test logs in to

    func testTGIFHasAnAddressWithNoDirectoryRow() throws {
        let address = try XCTUnwrap(DmrTestAddress.resolve(system: "tgif", entries: []))
        XCTAssertEqual(address.host, "tgif.network")
        XCTAssertEqual(address.port, 62031)
    }

    func testADirectoryRowGivesTheAddress() throws {
        let entries = [
            row(
                "ipsc2-poland-server-a", "IPSC2 Poland", system: "ipsc2-poland", host: "pl.invalid",
                port: 55555),
            row("tgif-server-a", "TGIF", system: "tgif", host: "tgif.invalid", port: 62032),
        ]
        let poland = try XCTUnwrap(DmrTestAddress.resolve(system: "ipsc2-poland", entries: entries))
        XCTAssertEqual(poland.host, "pl.invalid")
        XCTAssertEqual(poland.port, 55555)
        let tgif = try XCTUnwrap(DmrTestAddress.resolve(system: "tgif", entries: entries))
        XCTAssertEqual(tgif.host, "tgif.invalid", "a directory row beats the built-in address")
        XCTAssertEqual(tgif.port, 62032)
    }

    func testAnUnknownSystemHasNoAddress() {
        let undialable = DirectoryEntry(
            network: .dmr, id: "adn-systems-chile-server-adn", name: "ADN Chile", dial: nil)
        XCTAssertNil(DmrTestAddress.resolve(system: "adn-systems-chile", entries: [undialable]))
        XCTAssertNil(DmrTestAddress.resolve(system: "", entries: []))
    }

    /// The picker sorts a network's servers by name, so the first one listed
    /// is not the first one in the feed.
    func testSeveralServersGiveTheFirstThePickerLists() throws {
        let entries = [
            row(
                "freedmr-network-server-uk", "FreeDMR UK", system: "freedmr-network",
                host: "uk.invalid"),
            row(
                "freedmr-network-server-au", "freedmr AU", system: "freedmr-network",
                host: "au.invalid"),
        ]
        let picked = try XCTUnwrap(
            DmrTestAddress.resolve(system: "freedmr-network", entries: entries))
        XCTAssertEqual(picked.host, "au.invalid")
        XCTAssertEqual(
            DmrSystemCatalog.grouped(entries, consented: false).first?.systems.first?.entryID,
            "freedmr-network-server-au", "the picker's own order")
    }

    // MARK: - Late results

    func testOnlyOneTestRunsAtATime() {
        var runs = SettingsTestRuns<PortalAuth>()
        let first = runs.begin(.wtOnly)
        XCTAssertNotNil(first)
        XCTAssertNil(runs.begin(.appAuthOnly))
        XCTAssertTrue(runs.isRunning(.wtOnly))
        XCTAssertFalse(runs.isRunning(.appAuthOnly))
        XCTAssertTrue(runs.finish(first!, .signIn(.success(.ok))))
        XCTAssertFalse(runs.isBusy)
        XCTAssertNotNil(runs.begin(.appAuthOnly))
        XCTAssertEqual(runs.result(.wtOnly)?.passed, true, "the other row keeps its result")
    }

    /// The callsign, password, radio ID or network changed while a test ran:
    /// its answer is about the old values and must never be shown.
    func testAResultForChangedInputsIsDropped() throws {
        var runs = SettingsTestRuns<String>()
        let old = try XCTUnwrap(runs.begin("tgif"))
        runs.inputsChanged()
        XCTAssertFalse(runs.isRunning("tgif"), "no spinner beside the new value")
        XCTAssertTrue(runs.isBusy, "the old test still has to end")
        XCTAssertNil(runs.begin("tgif"))

        XCTAssertFalse(runs.finish(old, .dmrLogin(.success(.accepted))))
        XCTAssertNil(runs.result("tgif"))
        XCTAssertFalse(runs.isBusy)
        XCTAssertNotNil(runs.begin("tgif"))
    }

    func testChangedInputsForgetEarlierResults() throws {
        var runs = SettingsTestRuns<PortalAuth>()
        let ticket = try XCTUnwrap(runs.begin(.wtOnly))
        XCTAssertTrue(runs.finish(ticket, .signIn(.success(.refused))))
        XCTAssertTrue(runs.credentialsRefused)
        runs.inputsChanged()
        XCTAssertNil(runs.result(.wtOnly))
        XCTAssertFalse(runs.credentialsRefused)
    }

    /// Both AllStarLink sign-ins take the same callsign and password, so one
    /// that worked shows they are right, whatever the other said.
    func testCredentialsAreRefusedOnlyWhenNoTestPassed() {
        func refused(_ webTransceiver: SignInTestOutcome?, _ appAuth: SignInTestOutcome?) -> Bool {
            var results: [PortalAuth: SettingsTestResult] = [:]
            results[.wtOnly] = webTransceiver.map { .signIn(.success($0)) }
            results[.appAuthOnly] = appAuth.map { .signIn(.success($0)) }
            return SettingsTestRuns(results: results).credentialsRefused
        }
        XCTAssertFalse(refused(nil, nil))
        XCTAssertTrue(refused(.refused, nil))
        XCTAssertTrue(refused(.refused, .refused))
        XCTAssertFalse(refused(.ok, .refused))
        XCTAssertFalse(refused(.refused, .ok))
        for other in [SignInTestOutcome.noToken, .rateLimited, .unreachable] {
            XCTAssertTrue(refused(.refused, other), "\(other) says nothing about the password")
            XCTAssertFalse(refused(nil, other), "\(other)")
        }
    }

    func testStartingATestAgainForgetsItsLastResult() throws {
        var runs = SettingsTestRuns<PortalAuth>()
        let ticket = try XCTUnwrap(runs.begin(.wtOnly))
        runs.finish(ticket, .signIn(.success(.refused)))
        _ = runs.begin(.wtOnly)
        XCTAssertNil(runs.result(.wtOnly))
    }

    // MARK: - Saving before a test

    func testASignInTestSavesFirstWhenTheScreenAndTheAccountDiffer() {
        let stored = Credentials(portalUser: "N0CALL", portalPass: secret)
        func needed(_ typed: String, _ callsign: String, _ stored: Credentials?) -> Bool {
            SaveBeforeTest.signIn(
                typedPassword: typed, callsign: callsign, stored: stored, inCall: false)
                == .saveThenTest
        }
        XCTAssertFalse(needed("", "N0CALL", stored), "an empty box means unchanged")
        XCTAssertFalse(needed(secret, "N0CALL", stored), "the typed password is already saved")
        XCTAssertTrue(needed("another-made-up-one", "N0CALL", stored))
        XCTAssertTrue(needed("", "N0NE", stored), "the callsign changed elsewhere")
        XCTAssertTrue(needed(secret, "N0NE", stored))
        XCTAssertTrue(needed(secret, "N0CALL", nil))
        XCTAssertTrue(needed("", "N0CALL", nil), "the saved account is gone")
    }

    /// Saving an account replaces the station, which hangs up whatever it has
    /// up. Testing the account already stored replaces nothing.
    func testASignInTestNeverSavesDuringACall() {
        let stored = Credentials(portalUser: "N0CALL", portalPass: secret)
        func step(_ typed: String, _ callsign: String, inCall: Bool) -> SaveBeforeTest.SignInStep {
            SaveBeforeTest.signIn(
                typedPassword: typed, callsign: callsign, stored: stored, inCall: inCall)
        }
        XCTAssertEqual(step("", "N0NE", inCall: true), .finishCallFirst)
        XCTAssertEqual(step("another-made-up-one", "N0CALL", inCall: true), .finishCallFirst)
        XCTAssertEqual(step("", "N0NE", inCall: false), .saveThenTest)
        XCTAssertEqual(step("", "N0CALL", inCall: true), .test)
        XCTAssertEqual(step("", "N0CALL", inCall: false), .test)
        XCTAssertEqual(
            SettingsTestResult.finishCallFirst.text, "Finish the call first, then test.")
        XCTAssertFalse(SettingsTestResult.finishCallFirst.passed)
        XCTAssertFalse(SettingsTestResult.finishCallFirst.credentialsRefused)
    }

    /// The poll loop stops while Settings is open, so `status` can be out of
    /// date there. The engine is asked instead.
    func testACallThePollHasNotSeenCounts() {
        let (session, fake) = session()
        XCTAssertFalse(session.hasCallOrDial())
        for status in [IaxStatus.dialing, .answered] {
            fake.snapshotToReturn = snapshot(status)
            XCTAssertEqual(session.status, .idle, "no poll has run")
            XCTAssertTrue(session.hasCallOrDial(), "\(status)")
        }
        session.poll()
        fake.snapshotToReturn = snapshot(.hangup)
        XCTAssertFalse(session.hasCallOrDial(), "the far end hung up since the last poll")
        fake.snapshotError = NullStationError.noEngine
        XCTAssertTrue(session.hasCallOrDial(), "no answer: go by the last poll")
    }

    func testADialUnderWayCounts() {
        let (session, fake) = session()
        session.setConnecting(true)
        XCTAssertTrue(session.hasCallOrDial())
        session.setConnecting(false)
        XCTAssertFalse(session.hasCallOrDial())

        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        fake.connectEntered = entered
        fake.connectGate = gate
        let done = expectation(description: "the dial returned")
        DispatchQueue.global(qos: .userInitiated).async {
            try? session.connect(node: "m17.invalid/A", network: .m17)
            done.fulfill()
        }
        entered.wait()
        XCTAssertTrue(session.hasCallOrDial(), "a dial holds the slot")
        gate.signal()
        wait(for: [done], timeout: 2)
    }

    /// A DMR password test is no call, and nothing it does is lost.
    func testADMRTestIsNoCall() {
        let (session, fake) = session()
        let (gate, done) = parkedTest(session, fake)
        XCTAssertFalse(session.hasCallOrDial())
        gate.signal()
        wait(for: [done], timeout: 2)
    }

    func testADMRTestSavesFirstWhenTheBoxHoldsAnUnsavedPassword() {
        func needed(_ typed: String, _ stored: String?) -> Bool {
            SaveBeforeTest.dmr(typedPassword: typed, stored: stored)
        }
        XCTAssertFalse(needed("", secret), "an empty box means unchanged")
        XCTAssertFalse(needed(secret, secret))
        XCTAssertFalse(needed(" \(secret) ", secret), "the store drops spaces at the ends")
        XCTAssertFalse(needed("  ", secret), "spaces are no password")
        XCTAssertTrue(needed("another-made-up-one", secret))
        XCTAssertTrue(needed(secret, nil))
    }

    /// A refused save leaves the old password in the store, so the next press
    /// of Test must try to save again and not test the old one.
    func testAFailedSaveIsStillOwedAtTheNextTest() throws {
        final class RefusingStore: DmrPasswordStore {
            struct Refused: Error {}
            let held: String
            init(_ held: String) { self.held = held }
            func password(system: String) -> String? { held }
            func systems() -> Set<String> { ["tgif"] }
            func save(_ password: String, system: String) throws { throw Refused() }
            func remove(system: String) throws { throw Refused() }
        }
        let typed = "another-made-up-one"
        let refusing = RefusingStore(secret)
        XCTAssertThrowsError(try refusing.save(typed, system: "tgif"))
        XCTAssertTrue(
            SaveBeforeTest.dmr(typedPassword: typed, stored: refusing.password(system: "tgif")))

        let working = InMemoryDmrPasswordStore(["tgif": secret])
        try working.save(typed, system: "tgif")
        XCTAssertFalse(
            SaveBeforeTest.dmr(typedPassword: typed, stored: working.password(system: "tgif")))
    }

    // MARK: - Signing in

    func testTheTwoSignInRows() {
        XCTAssertEqual(AllStarSignIn.tests.map(\.mode), [.wtOnly, .appAuthOnly])
        XCTAssertEqual(AllStarSignIn.tests.map(\.name), ["WebTransceiver", "AppAuth"])
        XCTAssertEqual(
            AllStarSignIn.tests.first?.help, "Signs in with WebTransceiver, without placing a call."
        )
    }

    func testSignInPassesItsModeAndLeavesTheMethodAlone() throws {
        let (session, fake) = session()
        session.setSignInMethod(.appAuthFirst)
        let applied = fake.portalAuthCalls
        fake.signInOutcome = .noToken

        XCTAssertEqual(try session.testSignIn(.wtOnly), .noToken)
        XCTAssertEqual(try session.testSignIn(.appAuthOnly), .noToken)

        XCTAssertEqual(fake.signInTests, [.wtOnly, .appAuthOnly])
        XCTAssertEqual(session.signInMethod, .appAuthFirst)
        XCTAssertEqual(fake.portalAuthCalls, applied, "the station's own method is untouched")
    }

    func testAThrownSignInReachesTheCaller() {
        let (session, fake) = session()
        fake.signInTestError = NullStationError.noEngine
        XCTAssertThrowsError(try session.testSignIn(.wtOnly))
    }

    // MARK: - Logging in to a DMR network

    func testADMRTestPassesTheSavedPasswordAndRadioID() throws {
        let (session, fake) = session()
        XCTAssertEqual(try runTest(session), .accepted)
        let call = try XCTUnwrap(fake.dmrLoginTests.first)
        XCTAssertEqual(fake.dmrLoginTests.count, 1)
        XCTAssertEqual(call.system, "tgif")
        XCTAssertEqual(call.host, "dmr.invalid")
        XCTAssertEqual(call.port, 62031)
        XCTAssertEqual(call.radioID, 1_234_567)
        XCTAssertEqual(call.password, secret)
    }

    /// The wizard's Test: the ID in its field and the typed password, and
    /// nothing saved by it.
    func testTheWizardsDMRTestUsesTheFieldsIDAndTypedPassword() throws {
        let (wizard, fake) = session(radioID: "1234567")
        let typed = "typed-\(UUID().uuidString)"
        XCTAssertEqual(
            try wizard.testDMRLogin(
                system: "tgif", host: "dmr.invalid", port: 62031, typedPassword: typed,
                radioID: "7654321"),
            .accepted)
        let call = try XCTUnwrap(fake.dmrLoginTests.last)
        XCTAssertEqual(call.radioID, 7_654_321)
        XCTAssertEqual(call.password, typed)
        XCTAssertEqual(wizard.dmrRadioID, "1234567", "the saved ID is unchanged")
    }

    func testTheWizardsDMRTestFallsBackToTheSavedPassword() throws {
        let (saved, fake) = session()
        _ = try saved.testDMRLogin(
            system: "tgif", host: "dmr.invalid", port: 62031, typedPassword: "",
            radioID: "1234567")
        XCTAssertEqual(fake.dmrLoginTests.last?.password, secret)
        let (bare, bareFake) = session(passwords: [:])
        XCTAssertThrowsError(
            try bare.testDMRLogin(
                system: "tgif", host: "dmr.invalid", port: 62031, typedPassword: nil,
                radioID: "1234567"))
        XCTAssertTrue(bareFake.dmrLoginTests.isEmpty)
    }

    func testADMRTestNeedsAPasswordAndARadioID() {
        func refusal(_ session: CallSession, system: String = "tgif") -> CallSession.ConnectError? {
            do {
                try runTest(session, system: system)
                return nil
            } catch { return error as? CallSession.ConnectError }
        }
        let (bare, bareFake) = session(passwords: [:])
        XCTAssertEqual(refusal(bare), .missingDMRPassword)
        let (noID, noIDFake) = session(radioID: "")
        XCTAssertEqual(refusal(noID), .missingDMRRadioID)
        let (wide, wideFake) = session(radioID: "16777216")
        XCTAssertEqual(refusal(wide), .dmrRadioIDOutOfRange)
        let (brandmeister, bmFake) = session(passwords: ["brandmeister": secret])
        XCTAssertEqual(refusal(brandmeister, system: "brandmeister"), .brandmeisterNotConsented)
        for fake in [bareFake, noIDFake, wideFake, bmFake] {
            XCTAssertTrue(fake.dmrLoginTests.isEmpty, "nothing reached the engine")
        }
    }

    func testADMRTestDuringACallIsRefusedAndLeavesTheCallUp() throws {
        for status in [IaxStatus.dialing, .answered] {
            let (session, fake) = session()
            try session.connect(node: "m17.invalid/A", network: .m17)
            fake.snapshotToReturn = snapshot(status)
            session.poll()
            let log = fake.callLog

            XCTAssertThrowsError(try runTest(session)) {
                XCTAssertEqual($0 as? CallSession.ConnectError, .callInProgress)
            }
            XCTAssertTrue(fake.dmrLoginTests.isEmpty)
            XCTAssertEqual(fake.callLog, log, "nothing was disconnected")
            XCTAssertEqual(session.dialedNode, "m17.invalid/A")
            XCTAssertEqual(session.activeCallNetwork, .m17)
        }
    }

    /// Polling stops while Settings is open, so `status` can be as old as the
    /// moment the window opened. The engine is asked instead.
    func testADMRTestGoesByTheCallAsItIsNow() throws {
        let (session, fake) = session()
        try session.connect(node: "m17.invalid/A", network: .m17)
        fake.snapshotToReturn = snapshot(.answered)
        session.poll()
        let log = fake.callLog

        fake.snapshotToReturn = snapshot(.hangup)
        XCTAssertEqual(session.status, .answered, "the call ended and nothing has polled since")
        XCTAssertEqual(try runTest(session), .accepted)
        XCTAssertEqual(fake.callLog, log, "the engine needs nothing disconnected first")
    }

    func testADMRTestSeesACallThePollHasNot() {
        for status in [IaxStatus.dialing, .answered] {
            let (session, fake) = session()
            fake.snapshotToReturn = snapshot(status)
            XCTAssertEqual(session.status, .idle)
            XCTAssertThrowsError(try runTest(session)) {
                XCTAssertEqual($0 as? CallSession.ConnectError, .callInProgress)
            }
            XCTAssertTrue(fake.dmrLoginTests.isEmpty)
            XCTAssertEqual(fake.disconnectCount, 0)
        }
    }

    func testADMRTestWithNoSnapshotGoesByTheLastPoll() throws {
        for (polled, runs) in [(IaxStatus.answered, false), (.hangup, true), (.idle, true)] {
            let (session, fake) = session()
            fake.snapshotToReturn = snapshot(polled)
            session.poll()
            fake.snapshotError = NullStationError.noEngine
            if runs {
                XCTAssertEqual(try runTest(session), .accepted)
            } else {
                XCTAssertThrowsError(try runTest(session)) {
                    XCTAssertEqual($0 as? CallSession.ConnectError, .callInProgress)
                }
            }
            XCTAssertEqual(fake.disconnectCount, 0)
        }
    }

    /// The last call ended, but the engine knows of something still up that
    /// `status` can't show, such as a node link. Its refusal stands, and
    /// nothing is hung up to get past it.
    func testADMRTestTheEngineRefusesHangsNothingUp() {
        let (session, fake) = session()
        fake.snapshotToReturn = snapshot(.hangup)
        fake.dmrLoginTestError = StationError(code: -4, text: "already connected")
        XCTAssertEqual(
            SettingsTestResult.dmrLogin(Result { try runTest(session) }).text,
            "Finish the call first, then test.")
        XCTAssertEqual(fake.disconnectCount, 0)
    }

    /// Start a DMR test that stays inside the station until `gate` is
    /// signalled. Returns once it is there.
    private func parkedTest(_ session: CallSession, _ fake: FakeStation)
        -> (gate: DispatchSemaphore, done: XCTestExpectation)
    {
        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        fake.connectEntered = entered
        fake.connectGate = gate
        let done = expectation(description: "the test returned")
        DispatchQueue.global(qos: .userInitiated).async {
            _ = try? self.runTest(session)
            done.fulfill()
        }
        entered.wait()
        return (gate, done)
    }

    func testADialDuringADMRTestIsRefused() throws {
        let (session, fake) = session()
        let (gate, done) = parkedTest(session, fake)

        XCTAssertThrowsError(try session.connect(node: "m17.invalid/A", network: .m17)) {
            XCTAssertEqual($0 as? CallSession.ConnectError, .testInProgress)
            XCTAssertEqual(
                connectFailureMessage(for: $0, node: "m17.invalid/A"),
                "A test is still running. Try again in a moment.")
        }
        XCTAssertTrue(fake.m17Connects.isEmpty)
        XCTAssertThrowsError(try runTest(session), "and so is a second test") {
            XCTAssertEqual($0 as? CallSession.ConnectError, .testInProgress)
            XCTAssertEqual(
                SettingsTestResult.dmrLogin(.failure($0)).text,
                "A test is still running. Try again in a moment.")
        }

        gate.signal()
        wait(for: [done], timeout: 2)
        try session.connect(node: "m17.invalid/A", network: .m17)
        XCTAssertEqual(fake.m17Connects.count, 1)
    }

    func testADMRTestDuringADialIsRefused() {
        let (session, fake) = session()
        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        fake.connectEntered = entered
        fake.connectGate = gate
        let done = expectation(description: "the dial returned")
        DispatchQueue.global(qos: .userInitiated).async {
            try? session.connect(node: "m17.invalid/A", network: .m17)
            done.fulfill()
        }
        entered.wait()
        XCTAssertThrowsError(try runTest(session)) {
            XCTAssertEqual($0 as? CallSession.ConnectError, .dialInProgress)
            XCTAssertEqual(
                SettingsTestResult.dmrLogin(.failure($0)).text,
                "Finish the call first, then test.")
        }
        XCTAssertTrue(fake.dmrLoginTests.isEmpty)
        gate.signal()
        wait(for: [done], timeout: 2)
        XCTAssertEqual(session.activeCallNetwork, .m17, "the dial finished as if alone")
    }

    func testTheDialSlotIsFreeAfterEveryEnding() throws {
        let (session, fake) = session()
        fake.dmrLoginOutcome = .accepted
        try runTest(session)
        fake.dmrLoginOutcome = .passwordRefused
        try runTest(session)
        fake.dmrLoginTestError = StationError(code: -4, text: "already connected")
        XCTAssertThrowsError(try runTest(session))
        XCTAssertNoThrow(try session.connect(node: "m17.invalid/A", network: .m17))
    }

    /// Hanging up is always possible, and it does not end the test early or
    /// leave the slot taken.
    func testADisconnectDuringADMRTestIsHarmless() throws {
        let (session, fake) = session()
        let (gate, done) = parkedTest(session, fake)
        XCTAssertNoThrow(try session.disconnect())
        XCTAssertThrowsError(
            try session.connect(node: "m17.invalid/A", network: .m17),
            "the test still holds the slot")
        gate.signal()
        wait(for: [done], timeout: 2)
        XCTAssertEqual(fake.dmrLoginTests.count, 1)
        XCTAssertNoThrow(try session.connect(node: "m17.invalid/A", network: .m17))
    }

    /// A test is not a call: the session publishes nothing for it.
    func testADMRTestPublishesNothing() throws {
        let (session, fake) = session()
        let log = fake.callLog
        for outcome in DMRLoginOutcome.allCases {
            fake.dmrLoginOutcome = outcome
            XCTAssertEqual(sessionReports(session) { _ = try? runTest(session) }, 0, "\(outcome)")
        }
        fake.dmrLoginTestError = NullStationError.noEngine
        XCTAssertEqual(sessionReports(session) { _ = try? runTest(session) }, 0)
        XCTAssertEqual(fake.callLog, log)
        XCTAssertNil(session.dialedNode)
        XCTAssertNil(session.activeCallNetwork)
        XCTAssertNil(session.lastDialFailure)
    }

    /// A recording carried from one network to the next waits for the new
    /// call to answer. A test that slips in before the poll has seen that
    /// call is refused by the engine, and must not cancel the recording.
    func testADMRTestLeavesAWaitingRecordingAlone() throws {
        let (session, fake) = session()
        session.runRecordingWork = { $0() }
        fake.recordStateValue = try RecordState.make(recording: true)
        try session.connect(node: "m17.invalid/A", network: .m17)
        fake.snapshotToReturn = snapshot(.answered)
        session.poll()
        session.toggleRecording()
        XCTAssertTrue(session.recording)

        fake.snapshotToReturn = snapshot(.idle)
        try session.connect(node: "2000", network: .allstar)
        session.poll()
        XCTAssertFalse(session.recording)
        fake.dmrLoginTestError = StationError(code: -4, text: "already connected")
        XCTAssertThrowsError(try runTest(session))

        fake.snapshotToReturn = snapshot(.answered)
        session.poll()
        XCTAssertTrue(session.recording, "the recording resumed on the new call")
    }

    func testThePasswordIsInNoErrorOrSessionProperty() throws {
        let (session, fake) = session()
        fake.dmrLoginTestError = StationError(code: -22, text: "dmr error")
        XCTAssertThrowsError(try runTest(session)) {
            XCTAssertFalse(String(reflecting: $0).contains(secret))
        }
        for child in Mirror(reflecting: session).children {
            XCTAssertFalse(String(describing: child.value).contains(secret), child.label ?? "")
        }
    }

    /// Even an engine error that quoted the password must not put it on screen.
    func testThePasswordIsInNoDisplayedResult() {
        let errors: [Error] = [
            StationError(code: -22, text: "login \(secret) failed"),
            StationError(code: -4, text: "already connected with \(secret)"),
            NSError(
                domain: "engine", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "refused \(secret)"]),
        ]
        for (index, error) in errors.enumerated() {
            let (session, fake) = session()
            fake.dmrLoginTestError = error
            fake.signInTestError = error
            let dmr = SettingsTestResult.dmrLogin(Result { try runTest(session) })
            let signIn = SettingsTestResult.signIn(Result { try session.testSignIn(.wtOnly) })
            for result in [dmr, signIn] {
                XCTAssertFalse(result.text.isEmpty)
                XCTAssertFalse(result.text.contains(secret), "error \(index)")
            }
        }
    }
}
