// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import XCTest

@testable import AstarCore

/// M17's Codec 2 choice: astar's own by default, the LGPL reference only
/// where it can be opened. Nothing here opens a port or the network.
@MainActor
final class M17VocoderChoiceTests: XCTestCase {

    private func scratchDefaults() -> UserDefaults {
        let suite = "astar.tests.m17vocoder.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func model(
        _ defaults: UserDefaults, referenceAvailable: Bool,
        pushed: @escaping (M17Vocoder) -> Void = { _ in }
    ) -> VocoderSettings {
        VocoderSettings(
            store: InMemoryVocoderTrustStore(), enroller: FakeVocoderEnroller(),
            dstarDefaults: defaults, m17ReferenceAvailable: referenceAvailable,
            onM17VocoderChanged: pushed)
    }

    func testAbsentReadsAsAstar() {
        XCTAssertEqual(M17VocoderPreference.load(scratchDefaults()), .astar)
    }

    func testUnreadableReadsAsAstar() {
        let d = scratchDefaults()
        d.set("Codec2", forKey: M17VocoderPreference.key)
        XCTAssertEqual(M17VocoderPreference.load(d), .astar)
        d.set(1, forKey: M17VocoderPreference.key)
        XCTAssertEqual(M17VocoderPreference.load(d), .astar)
    }

    func testTheKeyAndRawValuesAreTheEnginesSpelling() {
        XCTAssertEqual(M17VocoderPreference.key, "vocoder.m17")
        XCTAssertEqual(M17Vocoder.astar.rawValue, "astar")
        XCTAssertEqual(M17Vocoder.codec2.rawValue, "codec2")
    }

    func testRoundTrip() {
        let d = scratchDefaults()
        M17VocoderPreference.save(.codec2, d)
        XCTAssertEqual(M17VocoderPreference.load(d), .codec2)
        M17VocoderPreference.save(.astar, d)
        XCTAssertEqual(M17VocoderPreference.load(d), .astar)
    }

    /// Like the D-Star choice, the key sits under the machine-local
    /// `vocoder.` prefix: whether the reference exists depends on this Mac, so
    /// an exported config never carries it.
    func testTheChoiceIsMachineLocalLikeDStars() {
        XCTAssertTrue(
            ConfigArchive.machineLocalPrefixes.contains {
                M17VocoderPreference.key.hasPrefix($0)
            })
    }

    func testChoosingTheReferenceSavesAndPushes() {
        let d = scratchDefaults()
        var pushed: [M17Vocoder] = []
        let m = model(d, referenceAvailable: true) { pushed.append($0) }
        m.setM17Vocoder(.codec2)
        XCTAssertEqual(m.m17Vocoder, .codec2)
        XCTAssertEqual(M17VocoderPreference.load(d), .codec2)
        XCTAssertEqual(pushed, [.codec2])
        m.setM17Vocoder(.codec2)
        XCTAssertEqual(pushed, [.codec2], "no change, no push")
    }

    func testTheReferenceIsRefusedWhereItCannotOpen() {
        let d = scratchDefaults()
        let m = model(d, referenceAvailable: false)
        m.setM17Vocoder(.codec2)
        XCTAssertEqual(m.m17Vocoder, .astar)
        XCTAssertNil(d.string(forKey: M17VocoderPreference.key))
    }

    func testASavedReferenceWithoutALibraryIsKeptAndFlagged() {
        let d = scratchDefaults()
        M17VocoderPreference.save(.codec2, d)
        let m = model(d, referenceAvailable: false)
        XCTAssertEqual(m.m17Vocoder, .codec2, "never silently switched")
        XCTAssertTrue(m.m17ChosenButMissing)
        m.setM17Vocoder(.astar)
        XCTAssertFalse(m.m17ChosenButMissing)
    }

    func testTheSessionHandsTheSavedChoiceToTheStationAtInit() {
        let d = scratchDefaults()
        M17VocoderPreference.save(.codec2, d)
        let fake = FakeStation()
        let session = CallSession(station: fake, userDefaults: d)
        XCTAssertEqual(session.m17Vocoder, .codec2)
        XCTAssertEqual(fake.m17VocoderCalls, [.codec2])
    }

    func testApplyingAChoiceReachesTheStation() {
        let fake = FakeStation()
        let session = CallSession(station: fake, userDefaults: scratchDefaults())
        XCTAssertEqual(fake.m17VocoderCalls, [.astar])
        session.applyM17Vocoder(.codec2)
        XCTAssertEqual(session.m17Vocoder, .codec2)
        XCTAssertEqual(fake.m17VocoderCalls, [.astar, .codec2])
    }

    func testARebuiltStationKeepsTheChoice() {
        let session = CallSession(station: FakeStation(), userDefaults: scratchDefaults())
        session.applyM17Vocoder(.codec2)
        let rebuilt = FakeStation()
        session.reconfigure(station: rebuilt, hasCredentials: false)
        XCTAssertEqual(rebuilt.m17VocoderCalls, [.codec2])
    }
}
