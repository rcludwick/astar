// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import Observation
import XCTest

@testable import AstarCore

/// `Dialer` holds the popover's dial field and its routing, so the same dial
/// can run with the window closed. Every dial here lands on `FakeStation`;
/// nothing opens a socket.
@MainActor
final class DialerTests: XCTestCase {
    private var suites: [String] = []

    override func tearDown() {
        for suite in suites { UserDefaults().removePersistentDomain(forName: suite) }
        suites = []
        super.tearDown()
    }

    private func scratchDefaults() -> UserDefaults {
        let suite = "astar.tests.dialer.\(UUID().uuidString)"
        suites.append(suite)
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func makeDialer(
        hasCredentials: Bool = true, defaults: UserDefaults? = nil
    ) -> (Dialer, CallSession, FakeStation) {
        let defaults = defaults ?? scratchDefaults()
        let fake = FakeStation()
        let session = CallSession(
            station: fake, hasCredentials: hasCredentials, userDefaults: defaults)
        return (Dialer(session: session, defaults: defaults), session, fake)
    }

    private func spin(_ seconds: TimeInterval = 0.1) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    func testSelectSetsNetworkThenTarget() {
        let (dialer, _, _) = makeDialer()
        var networkWhenTargetChanged: String?
        // Called as `target` is about to change, inside the write.
        withObservationTracking {
            _ = dialer.target
        } onChange: {
            MainActor.assumeIsolated { networkWhenTargetChanged = dialer.networkRaw }
        }

        dialer.select(NodeEntry(label: "Reflector", node: "M17-USA C", network: .m17))

        XCTAssertEqual(dialer.networkRaw, Network.m17.rawValue)
        XCTAssertEqual(dialer.target, "M17-USA C")
        XCTAssertEqual(
            networkWhenTargetChanged, Network.m17.rawValue,
            "the network is set before the text, so a switch never clears what select fills in")
    }

    func testConnectAllStarDigitsDialsNode() {
        let (dialer, session, fake) = makeDialer()
        var hookRan = false
        dialer.target = "77777"

        dialer.connect(beforeReflectorDial: { hookRan = true })

        waitUntil { fake.connectedNode != nil && !session.isConnecting }
        XCTAssertEqual(fake.connectedNode, "77777")
        XCTAssertNil(fake.connectedAddress, "a bare node number goes through the registrar")
        XCTAssertEqual(session.activeCallNetwork, .allstar)
        XCTAssertNil(dialer.errorText)
        XCTAssertFalse(hookRan, "the hook is for reflector dials only")
    }

    func testConnectNodeAtAddressDialsAddress() {
        let (dialer, session, fake) = makeDialer()
        dialer.target = "2000@127.0.0.1"

        dialer.connect()

        waitUntil { fake.connectedNode != nil && !session.isConnecting }
        XCTAssertEqual(fake.connectedNode, "2000")
        XCTAssertEqual(fake.connectedAddress.map { $0.hasPrefix("127.0.0.1") }, true)
    }

    func testConnectIgnoredWhileConnecting() {
        let (dialer, session, fake) = makeDialer()
        session.setConnecting(true)
        dialer.target = "77777"

        dialer.connect()
        spin()

        XCTAssertNil(fake.connectedNode)
        XCTAssertTrue(fake.callLog.isEmpty)
        XCTAssertTrue(session.isConnecting, "the dial in flight keeps its spinner")
    }

    func testUnparseableTargetDialsNothing() {
        let (dialer, session, fake) = makeDialer()
        dialer.target = "not a node!"

        dialer.connect()

        XCTAssertFalse(session.isConnecting, "nothing was dispatched")
        spin()
        XCTAssertTrue(fake.callLog.isEmpty)
        XCTAssertNil(dialer.errorText)
    }

    func testFailureSetsErrorTextAndCallsOnDialFailed() {
        let (dialer, session, fake) = makeDialer()
        let error = StationError(code: -6, text: "address resolution failed")
        fake.connectWTError = error
        var failures: [(String, String)] = []
        dialer.onDialFailed = { node, message in failures.append((node, message)) }
        dialer.target = "77777"

        dialer.connect()

        waitUntil { dialer.errorText != nil && !session.isConnecting }
        let expected = connectFailureMessage(for: error, node: "77777")
        XCTAssertEqual(dialer.errorText, expected)
        XCTAssertEqual(failures.count, 1)
        XCTAssertEqual(failures.first?.0, "77777")
        XCTAssertEqual(failures.first?.1, expected)

        dialer.clearError()
        XCTAssertNil(dialer.errorText)
    }

    func testNetworkPersistsUnderUiNetworkKey() {
        let defaults = scratchDefaults()
        let (dialer, _, _) = makeDialer(defaults: defaults)
        XCTAssertEqual(dialer.networkRaw, Network.allstar.rawValue, "absent reads as AllStar")
        XCTAssertNil(defaults.string(forKey: "ui.network"), "reading never writes the default")

        dialer.networkRaw = Network.m17.rawValue

        XCTAssertEqual(defaults.string(forKey: "ui.network"), Network.m17.rawValue)
        let (again, _, _) = makeDialer(defaults: defaults)
        XCTAssertEqual(again.networkRaw, Network.m17.rawValue, "a saved choice carries over")
    }

    func testReflectorDialRunsBeforeReflectorDialHook() {
        let (dialer, session, fake) = makeDialer()
        // M17 is offered only while the engine says it can run it.
        fake.snapshotToReturn = CallSnapshot(
            status: .idle, ptt: false, remotePTT: false, txDB: -60, rxDB: -60, rttMS: nil,
            m17Available: true)
        session.poll()
        dialer.networkRaw = Network.m17.rawValue
        XCTAssertEqual(dialer.selectedNetwork, .m17)
        dialer.target = "127.0.0.1:17000/A"
        var hookCalls = 0

        dialer.connect(beforeReflectorDial: {
            hookCalls += 1
            // What the popover's hook does: commit the typed callsign.
            session.operatorCallsign = "AJ7HR"
        })

        XCTAssertEqual(hookCalls, 1, "the hook runs synchronously, before the dial is dispatched")
        waitUntil { !fake.m17Connects.isEmpty && !session.isConnecting }
        XCTAssertEqual(fake.m17Connects.first?.host, "127.0.0.1")
        XCTAssertEqual(
            fake.m17Connects.first?.callsign, "AJ7HR", "the dial used what the hook committed")
    }

    func testDisconnectClearsErrorAndCallsSession() {
        let (dialer, session, fake) = makeDialer()
        let error = StationError(code: -6, text: "address resolution failed")
        fake.connectWTError = error
        dialer.target = "77777"
        dialer.connect()
        waitUntil { dialer.errorText != nil && !session.isConnecting }
        let before = fake.disconnectCount

        dialer.disconnect()

        XCTAssertEqual(fake.disconnectCount, before + 1, "the hang-up reaches the station")
        XCTAssertNil(dialer.errorText)
        XCTAssertNil(session.dialedNode)
    }

    func testExternalWriteToUiNetworkIsPickedUp() {
        let defaults = scratchDefaults()
        let (dialer, _, _) = makeDialer(defaults: defaults)
        XCTAssertEqual(dialer.networkRaw, Network.allstar.rawValue)

        // What a config import does: write the key straight into defaults.
        defaults.set(Network.m17.rawValue, forKey: "ui.network")

        waitUntil { dialer.networkRaw == Network.m17.rawValue }
    }
}
