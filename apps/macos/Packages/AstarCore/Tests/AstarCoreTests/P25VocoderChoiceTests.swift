// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import XCTest

@testable import AstarCore

/// The vocals choice in Settings → Vocoders: D-Star's picker gains a third
/// option and P25's fixed row becomes a picker, both only in a build that has
/// vocals. Pure: nothing here opens a port or touches the network.
@MainActor
final class P25VocoderChoiceTests: XCTestCase {

    private func scratchDefaults() -> UserDefaults {
        let suite = "astar.tests.p25vocoder.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func model(
        _ defaults: UserDefaults, vocals: Bool,
        pushed: @escaping (P25Vocoder) -> Void = { _ in }
    ) -> VocoderSettings {
        VocoderSettings(
            store: InMemoryVocoderTrustStore(), enroller: FakeVocoderEnroller(),
            dstarDefaults: defaults, softwareVocoderCompiled: true, p25Compiled: true,
            vocalsCompiled: vocals, onP25VocoderChanged: pushed)
    }

    func testDstarOptionsWithoutVocals() {
        let vm = model(scratchDefaults(), vocals: false)
        XCTAssertEqual(vm.dstarOptions, [.dongle, .software])
    }

    func testDstarOptionsWithVocals() {
        let vm = model(scratchDefaults(), vocals: true)
        XCTAssertEqual(vm.dstarOptions, [.dongle, .software, .vocals])
    }

    func testP25ShowsPickerOnlyWithVocals() {
        XCTAssertFalse(model(scratchDefaults(), vocals: false).p25ShowsPicker)
        let vm = model(scratchDefaults(), vocals: true)
        XCTAssertTrue(vm.p25ShowsPicker)
        XCTAssertEqual(vm.p25Options, [.op25, .vocals])
    }

    func testPickerLabels() {
        XCTAssertEqual(VocoderModeRow.vocalsLabel, "vocals (Gregg Wonderly, experimental)")
        XCTAssertEqual(VocoderModeRow.p25Op25Label, "OP25 IMBE (default)")
    }

    func testP25PreferenceRoundTrips() {
        let d = scratchDefaults()
        P25VocoderPreference.save(.vocals, d)
        XCTAssertEqual(d.string(forKey: "vocoder.p25"), "vocals")
        XCTAssertEqual(P25VocoderPreference.load(d), .vocals)
    }

    func testMissingP25PreferenceIsOp25() {
        XCTAssertEqual(P25VocoderPreference.load(scratchDefaults()), .op25)
    }

    func testUnknownP25PreferenceIsOp25() {
        let d = scratchDefaults()
        d.set("Vocals", forKey: "vocoder.p25")
        XCTAssertEqual(P25VocoderPreference.load(d), .op25)
        d.set(3, forKey: "vocoder.p25")
        XCTAssertEqual(P25VocoderPreference.load(d), .op25)
    }

    func testChoosingP25VocalsStoresAndPushesIt() {
        let d = scratchDefaults()
        var pushed: [P25Vocoder] = []
        let vm = model(d, vocals: true) { pushed.append($0) }
        vm.setP25Vocoder(.vocals)
        XCTAssertEqual(vm.p25Vocoder, .vocals)
        XCTAssertEqual(P25VocoderPreference.load(d), .vocals)
        XCTAssertEqual(pushed, [.vocals])
        vm.setP25Vocoder(.vocals)
        XCTAssertEqual(pushed, [.vocals], "no push for an unchanged choice")
    }

    func testVocalsCannotBeChosenWithoutIt() {
        let d = scratchDefaults()
        var pushed: [P25Vocoder] = []
        let vm = model(d, vocals: false) { pushed.append($0) }
        vm.setP25Vocoder(.vocals)
        vm.setDStarVocoder(.vocals)
        XCTAssertEqual(vm.p25Vocoder, .op25)
        XCTAssertEqual(vm.dstarVocoder, .dongle)
        XCTAssertEqual(pushed, [])
    }

    func testVocalsDstarChosenButMissingIsFlagged() {
        let d = scratchDefaults()
        DStarVocoderPreference.save(.vocals, d)
        let vm = model(d, vocals: false)
        XCTAssertEqual(vm.dstarVocoder, .vocals, "kept, never quietly rewritten")
        XCTAssertTrue(vm.vocalsChosenButMissing)
        vm.setDStarVocoder(.dongle)
        XCTAssertFalse(vm.vocalsChosenButMissing)
    }

    func testVocalsP25ChosenButMissingCanBeCleared() {
        let d = scratchDefaults()
        P25VocoderPreference.save(.vocals, d)
        var pushed: [P25Vocoder] = []
        let vm = model(d, vocals: false) { pushed.append($0) }
        XCTAssertEqual(vm.p25Vocoder, .vocals, "kept, never quietly rewritten")
        XCTAssertTrue(vm.p25ChosenButMissing)
        vm.setP25Vocoder(.op25)
        XCTAssertFalse(vm.p25ChosenButMissing)
        XCTAssertEqual(P25VocoderPreference.load(d), .op25)
        XCTAssertEqual(pushed, [.op25])
    }

    func testVocalsP25ChosenAndCompiledIsNotFlagged() {
        let d = scratchDefaults()
        P25VocoderPreference.save(.vocals, d)
        XCTAssertFalse(model(d, vocals: true).p25ChosenButMissing)
    }

    func testVocalsDstarChosenAndCompiledIsNotFlagged() {
        let d = scratchDefaults()
        DStarVocoderPreference.save(.vocals, d)
        XCTAssertFalse(model(d, vocals: true).vocalsChosenButMissing)
    }

    /// vocoder.* is machine-local, so `.astarconfig` never carries it, p25 included
    /// (it depends on the build, like vocoder.dstar).
    func testConfigArchiveNeverCarriesTheP25Vocoder() {
        XCTAssertFalse(ConfigArchive.isImportable(key: "vocoder.p25"))
        XCTAssertTrue(ConfigArchive.machineLocalPrefixes.contains { "vocoder.p25".hasPrefix($0) })
    }

    func testTheSessionHandsTheStoredChoiceToTheStation() {
        let d = scratchDefaults()
        P25VocoderPreference.save(.vocals, d)
        let fake = FakeStation()
        let session = CallSession(station: fake, userDefaults: d)
        XCTAssertEqual(session.p25Vocoder, .vocals)
        XCTAssertEqual(fake.p25VocoderCalls.last, .vocals)
        session.applyP25Vocoder(.op25)
        XCTAssertEqual(fake.p25VocoderCalls.last, .op25)
        let rebuilt = FakeStation()
        session.reconfigure(station: rebuilt, hasCredentials: false)
        XCTAssertEqual(rebuilt.p25VocoderCalls, [.op25])
    }
}
