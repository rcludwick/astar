// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import XCTest

@testable import AstarCore

final class InMemoryMicProfileStore: MicProfileStore {
    private var map: [String: MicProfile] = [:]
    func all() -> [MicProfile] { Array(map.values) }
    func profile(id: String) -> MicProfile? { map[id] }
    func save(_ profile: MicProfile) { map[profile.id] = profile }
    func remove(id: String) { map.removeValue(forKey: id) }
}

final class CallSessionMicTests: XCTestCase {
    private func profile(_ id: String, json: String) -> MicProfile {
        MicProfile(id: id, name: "p", deviceName: "Jabra", characterizationJSON: json)
    }

    func testNullStationMicDefaults() throws {
        let s = NullStation()
        XCTAssertEqual(try s.micSpectrum(), [])
        XCTAssertEqual(
            try s.characterize(harmonicComb: false, peakMarginDb: nil, thresholdDbfs: nil), "")
        XCTAssertNoThrow(try s.monitorStart(input: nil))
        XCTAssertNoThrow(try s.monitorStop())
        XCTAssertNoThrow(try s.setMicProfile(nil))
    }

    /// NullStation (no engine) degrades the in-call TX/RX FFT to empty bins, so the
    /// call spectrum draws nothing rather than crashing (astar-8b5b).
    func testNullStationTxRxSpectrumDefaults() throws {
        let s = NullStation()
        XCTAssertEqual(try s.txSpectrum(), [])
        XCTAssertEqual(try s.rxSpectrum(), [])
    }

    /// `txSpectrum()` / `rxSpectrum()` forward straight through to the station —
    /// the call spectrum's poll path (astar-8b5b), mirroring `micSpectrum()`.
    func testSessionTxRxSpectrumPassThrough() throws {
        let fake = FakeStation()
        fake.txSpectrumToReturn = [-80, -60, -40]
        fake.rxSpectrumToReturn = [-95, -55, -30]
        let session = CallSession(station: fake)

        XCTAssertEqual(try session.txSpectrum(), [-80, -60, -40])
        XCTAssertEqual(try session.rxSpectrum(), [-95, -55, -30])
    }

    func testSpectrumFramesPassThrough() throws {
        for read in [
            NullStation().micSpectrumFrames, NullStation().txSpectrumFrames,
            NullStation().rxSpectrumFrames,
        ] {
            let (frames, next) = try read(7)
            XCTAssertEqual(frames, [])
            XCTAssertEqual(next, 7)
        }
        XCTAssertNil(try NullStation().micSpectrumFramesPerSecond())
        XCTAssertNil(try NullStation().callSpectrumFramesPerSecond())

        let fake = FakeStation()
        fake.spectrumToReturn = [-90]
        fake.txSpectrumToReturn = [-80]
        fake.rxSpectrumToReturn = [-95]
        let session = CallSession(station: fake)
        let mic = try session.micSpectrumFrames(after: 10)
        let tx = try session.txSpectrumFrames(after: 10)
        let rx = try session.rxSpectrumFrames(after: 10)
        XCTAssertEqual([mic.frames, tx.frames, rx.frames], [[[-90]], [[-80]], [[-95]]])
        XCTAssertEqual([mic.next, tx.next, rx.next], [11, 12, 13])
        XCTAssertEqual(try session.micSpectrumFramesPerSecond(), 31.25)
        XCTAssertEqual(try session.callSpectrumFramesPerSecond(), 62.5)
    }

    /// The two bands are separate: the mic monitor and a call can run at
    /// different sample rates.
    func testSpectrumTopPassThrough() throws {
        XCTAssertNil(try NullStation().micSpectrumTopHz())
        XCTAssertNil(try NullStation().callSpectrumTopHz())
        let fake = FakeStation()
        fake.micTopHz = 3900
        fake.callTopHz = 7900
        let session = CallSession(station: fake)
        XCTAssertEqual(try session.micSpectrumTopHz(), 3900)
        XCTAssertEqual(try session.callSpectrumTopHz(), 7900)
    }

    func testSessionMonitorAndSpectrumPassThrough() throws {
        let fake = FakeStation()
        fake.spectrumToReturn = [-90, -70, -50]
        fake.characterizeJSON = "{\"floorDb\":-52}"
        let session = CallSession(station: fake)

        try session.monitorStart(input: "Jabra Link 390")
        XCTAssertEqual(fake.monitorStartCount, 1)
        XCTAssertEqual(try session.micSpectrum(), [-90, -70, -50])
        XCTAssertEqual(
            try session.characterize(harmonicComb: false, peakMarginDb: 20, thresholdDbfs: nil),
            "{\"floorDb\":-52}")
        XCTAssertEqual(fake.characterizeCalls.last?.harmonicComb, false)
        XCTAssertEqual(
            fake.characterizeCalls.last?.peakMarginDb, 20,
            "the session hands the engine the margin it was given, not a default")
        // The absolute threshold rides the same path, and the session passes it
        // through untouched rather than substituting a default of its own.
        XCTAssertEqual(
            try session.characterize(harmonicComb: true, peakMarginDb: nil, thresholdDbfs: -72),
            "{\"floorDb\":-52}")
        XCTAssertEqual(fake.characterizeCalls.last?.thresholdDbfs, -72)
        XCTAssertNil(fake.characterizeCalls.last?.peakMarginDb)
        try session.monitorStop()
        XCTAssertEqual(fake.monitorStopCount, 1)
    }

    func testMonitorRetainOpensOnceAndReleasesOnLastHolder() throws {
        // Two front-ends (Mic Analyzer + VOX calibration) can both want the mic
        // lane open; it opens on the first retain and closes only on the last
        // release, so one closing doesn't pull the mic from the other.
        let fake = FakeStation()
        let session = CallSession(station: fake)

        try session.monitorRetain(input: "Jabra")  // 0 → 1: open
        XCTAssertEqual(fake.monitorStartCount, 1)
        try session.monitorRetain(input: "Jabra")  // 1 → 2: already open
        XCTAssertEqual(fake.monitorStartCount, 1)

        try session.monitorRelease()  // 2 → 1: still held
        XCTAssertEqual(fake.monitorStopCount, 0)
        try session.monitorRelease()  // 1 → 0: close
        XCTAssertEqual(fake.monitorStopCount, 1)
    }

    func testRetainingADifferentInputSwitchesTheMonitor() throws {
        // The mic analyzer's picker changes device while the lane is already held;
        // a retain on another device has to re-assert it, or the label moves and
        // the stream doesn't.
        let fake = FakeStation()
        let session = CallSession(station: fake)

        try session.monitorRetain(input: "in:a")
        try session.monitorRetain(input: "in:b")
        XCTAssertEqual(
            fake.monitorStartInputs, ["in:a", "in:b"],
            "a second retain on another device re-asserts it")
        try session.monitorRetain(input: "in:b")
        XCTAssertEqual(
            fake.monitorStartInputs, ["in:a", "in:b"],
            "the same device is not re-asserted")
    }

    func testMonitorInputIsForgottenOnLastRelease() throws {
        // The remembered device is per-open: after the last holder releases, the
        // next retain on the same device must really open it again.
        let fake = FakeStation()
        let session = CallSession(station: fake)

        try session.monitorRetain(input: "in:a")
        try session.monitorRelease()
        try session.monitorRetain(input: "in:a")

        XCTAssertEqual(fake.monitorStartInputs, ["in:a", "in:a"])
    }

    func testAFailedSwitchStillCountsTheHold() throws {
        // The analyzer marks itself as holding the lane whether or not the switch
        // succeeded (`try?` + `holdsMonitor`), so a failed switch that didn't count
        // would have its later release close the lane under the VOX meter.
        let fake = FakeStation()
        fake.monitorStartFailsFor = "in:b"
        let session = CallSession(station: fake)

        try session.monitorRetain(input: "in:a")
        XCTAssertThrowsError(try session.monitorRetain(input: "in:b"))

        try session.monitorRelease()  // 2 → 1: the other holder still has it
        XCTAssertEqual(fake.monitorStopCount, 0, "a failed switch still counted its hold")
        try session.monitorRelease()  // 1 → 0: now it closes
        XCTAssertEqual(fake.monitorStopCount, 1)
    }

    func testAFailedSwitchForgetsTheDeviceSoTheNextRetainReopens() throws {
        // The engine drops the old monitor before opening the new one, so after a
        // failed switch nothing is open — retaining the ORIGINAL device again has
        // to really reopen it, not compare equal and skip.
        let fake = FakeStation()
        fake.monitorStartFailsFor = "in:b"
        let session = CallSession(station: fake)

        try session.monitorRetain(input: "in:a")
        XCTAssertThrowsError(try session.monitorRetain(input: "in:b"))
        try session.monitorRetain(input: "in:a")

        XCTAssertEqual(
            fake.monitorStartInputs, ["in:a", "in:b", "in:a"],
            "the lane is reopened after a failed switch")
    }

    // MARK: - A call has the microphone

    private func snapshot(_ status: IaxStatus) -> CallSnapshot {
        CallSnapshot(
            status: status, ptt: false, remotePTT: false, txDB: -60, rxDB: -60, inputDB: -60,
            rttMS: nil)
    }

    /// A session with a live call that has the microphone.
    private func sessionInACall() -> (FakeStation, CallSession) {
        let fake = FakeStation()
        let session = CallSession(station: fake)
        fake.snapshotToReturn = snapshot(.answered)
        fake.callHasMicrophone = true
        session.poll()
        return (fake, session)
    }

    private func endTheCall(_ fake: FakeStation, _ session: CallSession) {
        fake.snapshotToReturn = snapshot(.hangup)
        fake.callHasMicrophone = false
        session.poll()
    }

    func testAMonitorAskedForDuringACallOpensOnceWhenTheCallEnds() throws {
        let (fake, session) = sessionInACall()
        try session.monitorRetain(input: "in:a")
        XCTAssertTrue(session.micMonitorWaitsForCall)
        for _ in 0..<3 { session.poll() }
        XCTAssertEqual(fake.monitorStartInputs, ["in:a"], "not asked again during the call")

        endTheCall(fake, session)
        XCTAssertFalse(session.micMonitorWaitsForCall)
        for _ in 0..<3 { session.poll() }
        XCTAssertEqual(fake.monitorStartInputs, ["in:a", "in:a"])
        try session.monitorRelease()
        XCTAssertEqual(fake.monitorStopCount, 1)
    }

    func testTheLastMicrophoneAskedForDuringACallIsTheOneThatOpens() throws {
        let (fake, session) = sessionInACall()
        try session.monitorRetain(input: "in:a")
        try session.monitorStart(input: "in:b")
        endTheCall(fake, session)
        XCTAssertEqual(fake.monitorStartInputs, ["in:a", "in:b", "in:b"])
    }

    func testAMonitorReleasedDuringTheCallDoesNotOpenAfterIt() throws {
        let (fake, session) = sessionInACall()
        try session.monitorRetain(input: "in:a")
        try session.monitorRelease()
        XCTAssertFalse(session.micMonitorWaitsForCall)
        endTheCall(fake, session)
        XCTAssertEqual(fake.monitorStartInputs, ["in:a"])
    }

    /// The engine may be dialing before a poll has said so.
    func testAMonitorAskedForJustBeforeTheDialIsSeenWaitsToo() throws {
        let fake = FakeStation()
        let session = CallSession(station: fake)
        fake.callHasMicrophone = true
        try session.monitorRetain(input: nil)
        fake.snapshotToReturn = snapshot(.dialing)
        session.poll()
        XCTAssertTrue(session.micMonitorWaitsForCall)
        endTheCall(fake, session)
        XCTAssertEqual(fake.monitorStartCount, 2)
    }

    func testAMicrophoneThatDoesNotOpenSaysWhyOnceAndUntilOneDoes() throws {
        let (fake, session) = sessionInACall()
        try session.monitorRetain(input: "in:a")
        XCTAssertNil(session.micMonitorError)
        fake.monitorStartFailsFor = "in:a"
        endTheCall(fake, session)
        XCTAssertNotNil(session.micMonitorError)
        XCTAssertFalse(session.micMonitorWaitsForCall)
        for _ in 0..<3 { session.poll() }
        XCTAssertEqual(fake.monitorStartCount, 2, "not tried again on every poll")

        try session.monitorStart(input: "in:b")
        XCTAssertNil(session.micMonitorError)
        XCTAssertThrowsError(try session.monitorStart(input: "in:a"))
        XCTAssertNotNil(session.micMonitorError)
        try session.monitorRelease()
        XCTAssertNil(session.micMonitorError, "nobody is listening any more")
    }

    func testMonitorReleaseIsClampedAtZero() throws {
        // Over-releasing must not throw the count negative (which would let the
        // next retain skip the real open).
        let fake = FakeStation()
        let session = CallSession(station: fake)

        try session.monitorRelease()  // nothing held → no-op
        XCTAssertEqual(fake.monitorStopCount, 0)

        try session.monitorRetain(input: nil)
        XCTAssertEqual(fake.monitorStartCount, 1)
        try session.monitorRelease()
        XCTAssertEqual(fake.monitorStopCount, 1)
    }

    func testApplyMicProfileAppliesSelectedJSON() throws {
        let fake = FakeStation()
        let store = InMemoryMicProfileStore()
        store.save(profile("p1", json: "{\"f\":-52}"))
        let session = CallSession(station: fake, micProfileStore: store)

        session.applyMicProfile(id: "p1")

        XCTAssertEqual(fake.setMicProfileCalls, ["{\"f\":-52}"])
    }

    func testApplyMicProfileClearsForDefaultOrUnknown() throws {
        let fake = FakeStation()
        let session = CallSession(station: fake, micProfileStore: InMemoryMicProfileStore())

        session.applyMicProfile(id: nil)  // Default → unfiltered
        session.applyMicProfile(id: "missing")  // unknown id → unfiltered

        XCTAssertEqual(fake.setMicProfileCalls, [nil, nil])
    }

    func testSetSelectionPublishesPersistsAndApplies() throws {
        let fake = FakeStation()
        let store = InMemoryMicProfileStore()
        store.save(profile("p1", json: "{\"f\":-52}"))
        let audio = MemoryAudioStore()
        let session = CallSession(station: fake, audioStore: audio, micProfileStore: store)

        session.setMicProfileSelection(id: "p1")

        XCTAssertEqual(session.micProfileID, "p1", "publishes the selection")
        XCTAssertEqual(audio.settings.micProfileID, "p1", "persists it")
        XCTAssertEqual(fake.setMicProfileCalls, ["{\"f\":-52}"], "applies it")
    }

    func testDeleteSelectedProfileFallsBackToDefault() throws {
        let fake = FakeStation()
        let store = InMemoryMicProfileStore()
        store.save(profile("p1", json: "{\"f\":-52}"))
        let session = CallSession(
            station: fake, audioStore: MemoryAudioStore(), micProfileStore: store)
        session.setMicProfileSelection(id: "p1")

        session.deleteMicProfile(id: "p1")

        XCTAssertNil(store.profile(id: "p1"), "removed from the library")
        XCTAssertNil(session.micProfileID, "selection falls back to Default")
        XCTAssertEqual(fake.setMicProfileCalls.last, .some(nil), "and the engine is cleared")
    }

    func testPublishedLibraryReflectsSaveDeleteRename() throws {
        let store = InMemoryMicProfileStore()
        let session = CallSession(
            station: FakeStation(), audioStore: MemoryAudioStore(), micProfileStore: store)
        XCTAssertTrue(session.micProfiles.isEmpty)

        session.saveMicProfile(profile("p1", json: "{\"notches\":[]}"))
        XCTAssertEqual(session.micProfiles.map(\.id), ["p1"])

        session.renameMicProfile(id: "p1", to: "fake icom")
        XCTAssertEqual(session.micProfiles.first?.name, "fake icom")

        session.deleteMicProfile(id: "p1")
        XCTAssertTrue(session.micProfiles.isEmpty)
    }

    func testInitLoadsPublishedLibraryFromStore() throws {
        let store = InMemoryMicProfileStore()
        store.save(profile("p1", json: "{}"))
        let session = CallSession(station: FakeStation(), micProfileStore: store)
        XCTAssertEqual(session.micProfiles.map(\.id), ["p1"])
    }

    func testConnectAppliesSelectedProfile() throws {
        let fake = FakeStation()
        let store = InMemoryMicProfileStore()
        store.save(profile("p1", json: "{\"f\":-52}"))
        let audio = MemoryAudioStore()
        audio.settings = AudioSettings(micProfileID: "p1")
        let session = CallSession(
            station: fake, hasCredentials: true,
            audioStore: audio, micProfileStore: store)

        try session.connect(node: "55553")

        XCTAssertTrue(
            fake.setMicProfileCalls.contains("{\"f\":-52}"),
            "connect recalls the selected profile")
    }
}
