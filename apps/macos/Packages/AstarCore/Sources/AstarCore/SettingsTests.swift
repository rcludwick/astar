// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import Foundation

/// What a Test button in Settings shows when its test ends: a sentence, and
/// whether it is good news. Never carries a password.
public struct SettingsTestResult: Equatable, Sendable {
    public let text: String
    public let passed: Bool
    /// The service said the callsign or password is wrong. Nothing else turns
    /// the password field red: a server that could not be reached says nothing
    /// about the password.
    public let credentialsRefused: Bool

    private init(_ text: String, passed: Bool = false, credentialsRefused: Bool = false) {
        self.text = text
        self.passed = passed
        self.credentialsRefused = credentialsRefused
    }

    /// A call is in the way of the test.
    public static let finishCallFirst = Self(DmrTestButton.finishCallFirst)

    /// What `CallSession.testSignIn(_:)` returned or threw.
    public static func signIn(_ result: Result<SignInTestOutcome, Error>) -> Self {
        switch result {
        case .success(.ok): return Self("Signed in", passed: true)
        case .success(.refused):
            return Self("Wrong callsign or password", credentialsRefused: true)
        case .success(.noToken): return Self("Signed in, but AllStarLink gave no token")
        case .success(.rateLimited):
            return Self("Too many tries. Wait a moment, then test again.")
        case .success(.unreachable), .failure: return Self("Couldn’t reach AllStarLink")
        }
    }

    /// What `CallSession.testDMRLogin(system:host:port:)` returned or threw.
    public static func dmrLogin(_ result: Result<DMRLoginOutcome, Error>) -> Self {
        switch result {
        case .success(.accepted): return Self("Login accepted", passed: true)
        case .success(.passwordRefused):
            return Self("Wrong password for this network", credentialsRefused: true)
        case .success(.idRefused): return Self("This network refused your radio ID")
        case .success(.noAnswer): return Self("No answer from the server")
        case .success(.closed): return Self("The server closed the login")
        case .success(.unreachable): return Self("Couldn’t reach the server")
        case .failure(let error): return Self(dmrRefusal(error))
        }
    }

    /// Why a DMR test never ran. A call or another test in the way, or
    /// something missing in Settings, is not the server's fault, so each says
    /// what it is.
    private static func dmrRefusal(_ error: Error) -> String {
        switch error {
        case CallSession.ConnectError.callInProgress, CallSession.ConnectError.dialInProgress:
            return DmrTestButton.finishCallFirst
        case let refusal as CallSession.ConnectError:
            return refusal.errorDescription ?? "Couldn’t reach the server"
        // IAX_ERR_ALREADY_CONNECTED: a call the session had not seen yet.
        // The constant lives in the C module, which the binding does not
        // re-export (see `connectFailureMessage`).
        case let station as StationError where station.code == -4:
            return DmrTestButton.finishCallFirst
        default:
            return "Couldn’t reach the server"
        }
    }
}

/// The tests behind a group of Test buttons, one per `Test` value, of which
/// one runs at a time.
///
/// A test takes seconds, and the callsign, password, radio ID or network can
/// change while it runs. Its answer is then about the old values, so
/// `inputsChanged()` gives up on it: the row goes back to untested and the
/// late answer is dropped. The old test still has to end before another can
/// start, which `isBusy` says.
public struct SettingsTestRuns<Test: Hashable> {
    /// Names one started test, so its answer can be matched to it.
    public struct Ticket {
        let test: Test
        let inputs: Int
    }

    private var results: [Test: SettingsTestResult] = [:]
    private var running: Ticket?
    /// Counts changes of the inputs.
    private var inputs = 0

    public init() {}

    /// A picture's starting point: these results, nothing running.
    public init(results: [Test: SettingsTestResult]) {
        self.results = results
    }

    /// Whether any test is still under way, given up on or not.
    public var isBusy: Bool { running != nil }

    /// Whether `test` is under way with the inputs as they are now.
    public func isRunning(_ test: Test) -> Bool {
        running.map { $0.test == test && $0.inputs == inputs } ?? false
    }

    public func result(_ test: Test) -> SettingsTestResult? { results[test] }

    /// Whether the results say the callsign or password is wrong: a test was
    /// refused, and none passed. They all use the same ones, so a test that
    /// passed shows they are right and the refusal is about something else.
    public var credentialsRefused: Bool {
        results.values.contains(where: \.credentialsRefused)
            && !results.values.contains(where: \.passed)
    }

    /// Start `test`, forgetting its last result. `nil`, changing nothing,
    /// while another runs.
    public mutating func begin(_ test: Test) -> Ticket? {
        guard running == nil else { return nil }
        results[test] = nil
        let ticket = Ticket(test: test, inputs: inputs)
        running = ticket
        return ticket
    }

    /// The test `ticket` names ended with `result`. `false` when the inputs
    /// changed since it began, and the result was dropped.
    @discardableResult
    public mutating func finish(_ ticket: Ticket, _ result: SettingsTestResult) -> Bool {
        running = nil
        guard ticket.inputs == inputs else { return false }
        results[ticket.test] = result
        return true
    }

    /// Something a test depends on changed: every result is out of date.
    public mutating func inputsChanged() {
        inputs += 1
        results = [:]
    }
}

/// Whether a Test button has to save what is on screen before it tests.
///
/// A test signs in with what is stored. The answer comes from comparing the
/// screen with the store, so a save that failed, or a callsign that changed
/// while the panel was closed, is noticed as surely as an edit made a moment
/// ago. If that save then fails, there is nothing right to test.
public enum SaveBeforeTest {
    /// What pressing a sign-in Test does.
    public enum SignInStep: Equatable, Sendable {
        case test, saveThenTest
        /// Neither save nor test. Saving an account replaces the station,
        /// which would hang up the call.
        case finishCallFirst
    }

    /// `callsign` is the one shown, trimmed. An empty password box means
    /// "unchanged". `inCall` is `CallSession.hasCallOrDial()`, asked only when
    /// there is something to save.
    public static func signIn(
        typedPassword: String, callsign: String, stored: Credentials?,
        inCall: @autoclosure () -> Bool
    ) -> SignInStep {
        if let stored, stored.portalUser == callsign,
            typedPassword.isEmpty || typedPassword == stored.portalPass
        {
            return .test
        }
        return inCall() ? .finishCallFirst : .saveThenTest
    }

    /// Saving a DMR password writes the Keychain and leaves the station alone,
    /// so a call is no reason to hold it back.
    ///
    /// `stored` is what `DmrPasswordStore.password(system:)` returns for the
    /// network shown, which has the spaces at its ends removed.
    public static func dmr(typedPassword: String, stored: String?) -> Bool {
        let typed = typedPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        return !typed.isEmpty && typed != stored
    }
}

/// The server a DMR password is tested against. Settings picks a network, not
/// a server, and a login needs one.
public enum DmrTestAddress {
    /// TGIF's server. TGIF publishes none to the directory.
    static let tgif = (host: "tgif.network", port: UInt16(62031))

    /// The first server the DMR picker lists for `system`, or TGIF's own
    /// address, or `nil` when astar knows none. BrandMeister never has one:
    /// the picker does not offer it, and the engine refuses it.
    public static func resolve(
        system: String, entries: [DirectoryEntry]
    ) -> (host: String, port: UInt16)? {
        let servers = entries.filter {
            guard case .mmdvm(let slug, _, _) = $0.dial else { return false }
            return slug == system
        }
        if let first = DmrSystemCatalog.grouped(servers, consented: false).first?.systems.first,
            let entry = servers.first(where: { $0.id == first.entryID }),
            case .mmdvm(_, let host, let port) = entry.dial
        {
            return (host, port)
        }
        return system == "tgif" ? tgif : nil
    }
}

/// What the DMR password's Test button says when hovered, and when it is off.
public enum DmrTestButton {
    public static let help =
        "Logs in with your radio ID and password, then logs out. "
        + "A hotspot using the same ID may be disconnected."

    static let finishCallFirst = "Finish the call first, then test."

    /// Why the button is off, or `nil` when it can be pressed. A call is not a
    /// reason: polling stops while Settings is open, so the view can't tell
    /// whether one is still up. The press asks the engine, and shows
    /// `finishCallFirst` if it is.
    public static func problem(radioID: String, hasAddress: Bool) -> String? {
        do {
            _ = try CallSession.dmrRadioIDValue(radioID)
        } catch CallSession.ConnectError.missingDMRRadioID {
            return "Enter your DMR radio ID first."
        } catch {
            return error.localizedDescription
        }
        if !hasAddress { return "This network has no known server address." }
        return nil
    }
}
