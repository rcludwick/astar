// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Observation
import XCTest

@testable import AstarCore

/// astar-3e04: the popover re-rendered ~20×/s forever because `poll()`
/// reassigned every observed property each tick — the old Combine
/// `objectWillChange` fired on every write, changed or not — saturating the
/// main thread until the app beach-balled after hours. These tests pin the
/// fix: an unchanged snapshot notifies no observer of the session,
/// high-churn meter fields live on the separate `CallMeters` object so their
/// ticks never invalidate the whole popover, and level jitter below the
/// display quantum is silent entirely.
///
/// Notifications are counted with `withObservationTracking` over every
/// observed property (`sessionReports`), or over the one property a test is
/// about. Observation also wakes only the readers of what changed, which
/// `testMeterChangeDoesNotNotifyStatusObserver` pins.
final class CallSessionPublishTests: XCTestCase {
    private var fake: FakeStation!
    private var session: CallSession!

    override func setUp() {
        super.setUp()
        fake = FakeStation()
        session = CallSession(station: fake)
    }

    /// How many times anything on `CallMeters` was about to change during
    /// `body()`. `CallMeters` is `@Observable`, so this tracks every field a
    /// view can read (and the raw ones, which must never notify) and counts
    /// the change report. One report re-arms nothing, so the count is 0 or 1:
    /// what the tests below assert is silence versus a change.
    private func meterNotifications(during body: () -> Void) -> Int {
        let meters = session.meters
        return observationReports(
            of: {
                _ = (
                    meters.txDB, meters.rxDB, meters.txDBHeld, meters.rxDBHeld, meters.inputDB,
                    meters.voxDB, meters.rttMS, meters.rxQuality, meters.rawTxDB, meters.rawRxDB
                )
            }, during: body)
    }

    /// Every observed property is in `callSessionObservedProperties`, so
    /// `sessionReports` really watches the whole session. The `@Observable`
    /// macro stores each observed property as `_name`; the four names below
    /// are `@ObservationIgnored` properties that start with `_` themselves.
    func testEveryObservedPropertyIsListed() {
        let ignoredUnderscored: Set<String> = [
            "_recordingNetwork", "_recordingEpoch", "_dialGeneration", "_dialNetworkInFlight",
            "_$observationRegistrar",
        ]
        let observed = Set(
            Mirror(reflecting: session!).children.compactMap { $0.label }
                .filter { $0.hasPrefix("_") && !ignoredUnderscored.contains($0) }
                .map { String($0.dropFirst()) })
        XCTAssertEqual(observed, Set(callSessionObservedProperties.keys))
        XCTAssertEqual(
            observed.count, 118,
            "the 111 that were @Published, sstvOutgoing, lastPictureRefusal stickChoice, the DMR credits, m17Vocoder and the mic monitor's two")
    }

    /// Pins notifications: what a view would redraw for. Observation drops
    /// a write of an equal value by itself, so this alone cannot see the
    /// poll's write-on-change guard; `testUnchangedSnapshotWritesNothing`
    /// pins the guard.
    func testUnchangedSnapshotPublishesNothing() {
        fake.snapshotToReturn = CallSnapshot(
            status: .answered, ptt: false, remotePTT: false,
            txDB: -18, rxDB: -25, inputDB: -33, rttMS: 42, negotiatedFormat: .slin16
        )
        session.poll()  // settle the published state onto the snapshot

        let sessionFired = sessionReports(session) { session.poll() }
        let metersFired = meterNotifications { session.poll() }

        XCTAssertEqual(sessionFired, 0, "an identical snapshot must not invalidate the session")
        XCTAssertEqual(metersFired, 0, "an identical snapshot must not invalidate the meters")
    }

    /// The poll's write-on-change guard (astar-3e04), seen through the
    /// session's write counter on `status`: an identical snapshot writes
    /// nothing, and a real edge writes once.
    func testUnchangedSnapshotWritesNothing() {
        fake.snapshotToReturn = CallSnapshot(
            status: .answered, ptt: false, remotePTT: false,
            txDB: -18, rxDB: -25, inputDB: -33, rttMS: 42, negotiatedFormat: .slin16
        )
        session.poll()  // settle
        let settled = session.statusWrites

        session.poll()
        session.poll()
        XCTAssertEqual(session.statusWrites, settled, "an unchanged status is never written")

        fake.snapshotToReturn.status = .hangup
        session.poll()
        XCTAssertEqual(session.statusWrites, settled + 1, "a real edge is written once")
    }

    func testStatusEdgeStillPublishes() {
        session.poll()  // settle on idle
        fake.snapshotToReturn.status = .answered

        let fired = sessionReports(session) { session.poll() }
        let statusFired = observationReports(
            of: { _ = session.status }, during: { session.poll() })

        XCTAssertGreaterThan(fired, 0, "a real state edge must still publish")
        XCTAssertEqual(statusFired, 0, "the edge landed on the first poll; the second is quiet")
        XCTAssertEqual(session.status, .answered)
    }

    func testMeterChurnStaysOffTheSession() {
        fake.snapshotToReturn.inputDB = -50
        fake.snapshotToReturn.rxDB = -40
        session.poll()  // settle
        // Big level swings on every meter, no lifecycle change.
        fake.snapshotToReturn.inputDB = -20
        fake.snapshotToReturn.rxDB = -12
        fake.snapshotToReturn.txDB = -15
        fake.snapshotToReturn.rttMS = 55

        let sessionFired = sessionReports(session) { session.poll() }

        XCTAssertEqual(
            sessionFired, 0,
            "meter/RTT churn must invalidate only CallMeters, never the whole session")
        XCTAssertEqual(session.meters.inputDB, -20)
        XCTAssertEqual(session.meters.rxDB, -12)
        XCTAssertEqual(session.meters.rttMS, 55)
    }

    /// Observation wakes only the readers of what changed: a view that reads
    /// the call status is not redrawn for a meter move. The Android build
    /// leans on this; the old `objectWillChange` woke every reader.
    func testMeterChangeDoesNotNotifyStatusObserver() {
        fake.snapshotToReturn = CallSnapshot(
            status: .answered, ptt: false, remotePTT: false,
            txDB: -40, rxDB: -40, inputDB: -40, rttMS: 20, negotiatedFormat: .slin16)
        session.poll()  // settle

        fake.snapshotToReturn = CallSnapshot(
            status: .answered, ptt: false, remotePTT: false,
            txDB: -10, rxDB: -12, inputDB: -15, rttMS: 20, negotiatedFormat: .slin16)
        var metersFired = 0
        let statusFired = observationReports(
            of: { _ = session.status },
            during: { metersFired = meterNotifications { session.poll() } })

        XCTAssertGreaterThan(metersFired, 0, "the meters really moved")
        XCTAssertEqual(statusFired, 0, "a status reader must not be woken by a meter move")
    }

    func testMeterJitterBelowQuantumIsSilent() {
        fake.snapshotToReturn.inputDB = -55.1
        fake.snapshotToReturn.rxDB = -47.6
        session.poll()  // settle

        // Same 0.5 dB bucket: -55.2 quantizes with -55.1, -47.7 with -47.6.
        fake.snapshotToReturn.inputDB = -55.2
        fake.snapshotToReturn.rxDB = -47.7
        let jitterFired = meterNotifications { session.poll() }
        XCTAssertEqual(jitterFired, 0, "noise-floor jitter below 0.5 dB must not publish")

        // A visible move must publish.
        fake.snapshotToReturn.inputDB = -30
        let realFired = meterNotifications { session.poll() }
        XCTAssertGreaterThan(realFired, 0)
    }

    func testRawLevelsKeepFullPrecisionWithoutPublishing() {
        // astar-3458: the level graph reads raw levels on its own timeline, so
        // CallMeters must retain the exact snapshot values in non-published
        // fields — full float precision, zero change reports — while the
        // published fields stay quantized for the VU bars.
        fake.snapshotToReturn.txDB = -23.4
        fake.snapshotToReturn.rxDB = -31.8
        session.poll()  // settle

        // Drift within one 0.5 dB bucket: published fields stay silent, but the
        // raw fields must track the exact new values.
        fake.snapshotToReturn.txDB = -23.6
        fake.snapshotToReturn.rxDB = -31.9
        let fired = meterNotifications { session.poll() }

        XCTAssertEqual(fired, 0, "sub-quantum drift must not publish")
        XCTAssertEqual(session.meters.rawTxDB, -23.6)
        XCTAssertEqual(session.meters.rawRxDB, -31.9)
        XCTAssertEqual(session.meters.txDB, -23.5, "published field stays on the 0.5 dB grid")
    }

    func testVoxStillKeysFromRawInputLevel() {
        // Quantization is display-only: the VOX gate must keep seeing the raw
        // snapshot level, keying exactly at threshold as before.
        session.voxGate.config.attackMS = 0  // the attack has its own tests
        session.setVoxEnabled(true)
        session.setVoxThreshold(-40)
        fake.snapshotToReturn.voxDB = -39.9
        session.poll()
        XCTAssertEqual(fake.keyingLog, ["pttSource(vox,true)"], "VOX keys from the raw VOX level")
    }
}

// MARK: - Observation helpers shared by the CallSession tests

/// Every property of `CallSession` a view can observe, by name. Reading them
/// all inside `withObservationTracking` stands in for the old
/// `objectWillChange`: a change to any of them is a change some view would
/// redraw for. `testEveryObservedPropertyIsListed` keeps this list complete.
let callSessionObservedProperties: [String: PartialKeyPath<CallSession>] = [
    "status": \CallSession.status,
    "ptt": \CallSession.ptt,
    "pttSources": \CallSession.pttSources,
    "lastForcedStop": \CallSession.lastForcedStop,
    "txTimeoutSeconds": \CallSession.txTimeoutSeconds,
    "signInMethod": \CallSession.signInMethod,
    "remotePTT": \CallSession.remotePTT,
    "receiving": \CallSession.receiving,
    "negotiatedFormat": \CallSession.negotiatedFormat,
    "denoiseSummary": \CallSession.denoiseSummary,
    "denoiseChain": \CallSession.denoiseChain,
    "dtmfPlayed": \CallSession.dtmfPlayed,
    "dtmfTotal": \CallSession.dtmfTotal,
    "m17Available": \CallSession.m17Available,
    "dstarAvailable": \CallSession.dstarAvailable,
    "ysfAvailable": \CallSession.ysfAvailable,
    "ysfLastHeard": \CallSession.ysfLastHeard,
    "ysfReceiving": \CallSession.ysfReceiving,
    "ysfLink": \CallSession.ysfLink,
    "ysfUnsupportedMode": \CallSession.ysfUnsupportedMode,
    "nxdnAvailable": \CallSession.nxdnAvailable,
    "nxdnLastHeard": \CallSession.nxdnLastHeard,
    "nxdnReceiving": \CallSession.nxdnReceiving,
    "nxdnLink": \CallSession.nxdnLink,
    "dmrAvailable": \CallSession.dmrAvailable,
    "dmrLastHeard": \CallSession.dmrLastHeard,
    "dmrReceiving": \CallSession.dmrReceiving,
    "dmrLink": \CallSession.dmrLink,
    "echolinkAvailable": \CallSession.echolinkAvailable,
    "echolinkLogin": \CallSession.echolinkLogin,
    "echolinkLoginError": \CallSession.echolinkLoginError,
    "echolinkLoginRetrying": \CallSession.echolinkLoginRetrying,
    "echolinkStatusLine": \CallSession.echolinkStatusLine,
    "echolinkStations": \CallSession.echolinkStations,
    "echolinkLink": \CallSession.echolinkLink,
    "echolinkPeer": \CallSession.echolinkPeer,
    "echolinkInfo": \CallSession.echolinkInfo,
    "echolinkChat": \CallSession.echolinkChat,
    "echolinkNotice": \CallSession.echolinkNotice,
    "echolinkRefresh": \CallSession.echolinkRefresh,
    "echolinkTalker": \CallSession.echolinkTalker,
    "echolinkCallsign": \CallSession.echolinkCallsign,
    "echolinkLocation": \CallSession.echolinkLocation,
    "echolinkAutoLogin": \CallSession.echolinkAutoLogin,
    "echolinkKeychainMessage": \CallSession.echolinkKeychainMessage,
    "echolinkSavedCallsigns": \CallSession.echolinkSavedCallsigns,
    "directoryChangeCount": \CallSession.directoryChangeCount,
    "brandmeisterConsent": \CallSession.brandmeisterConsent,
    "dstarTalker": \CallSession.dstarTalker,
    "dstarSlowText": \CallSession.dstarSlowText,
    "dstarLink": \CallSession.dstarLink,
    "m17Talker": \CallSession.m17Talker,
    "m17Link": \CallSession.m17Link,
    "lastHeard": \CallSession.lastHeard,
    "lastHeardNote": \CallSession.lastHeardNote,
    "p25Available": \CallSession.p25Available,
    "p25LastHeard": \CallSession.p25LastHeard,
    "p25Receiving": \CallSession.p25Receiving,
    "p25Encrypted": \CallSession.p25Encrypted,
    "p25Talkgroup": \CallSession.p25Talkgroup,
    "p25Link": \CallSession.p25Link,
    "p25LostTarget": \CallSession.p25LostTarget,
    "heardHistory": \CallSession.heardHistory,
    "dialedNode": \CallSession.dialedNode,
    "activeCallNetwork": \CallSession.activeCallNetwork,
    "lastDialFailure": \CallSession.lastDialFailure,
    "audioDeviceWarning": \CallSession.audioDeviceWarning,
    "micMonitorPending": \CallSession.micMonitorPending,
    "micMonitorError": \CallSession.micMonitorError,
    "monitorState": \CallSession.monitorState,
    "monitorMuted": \CallSession.monitorMuted,
    "vocoderSerials": \CallSession.vocoderSerials,
    "stickChoice": \CallSession.stickChoice,
    "dstarVocoder": \CallSession.dstarVocoder,
    "p25Vocoder": \CallSession.p25Vocoder,
    "m17Vocoder": \CallSession.m17Vocoder,
    "p25VocoderNotice": \CallSession.p25VocoderNotice,
    "compression": \CallSession.compression,
    "compressionLevel": \CallSession.compressionLevel,
    "denoiseStrength": \CallSession.denoiseStrength,
    "txTrim": \CallSession.txTrim,
    "noiseReduction": \CallSession.noiseReduction,
    "rxCompression": \CallSession.rxCompression,
    "rxCompressionLevel": \CallSession.rxCompressionLevel,
    "rxJitterBuffer": \CallSession.rxJitterBuffer,
    "rxJitterMinMS": \CallSession.rxJitterMinMS,
    "rxJitterMaxMS": \CallSession.rxJitterMaxMS,
    "voxEnabled": \CallSession.voxEnabled,
    "voxThresholdDBFS": \CallSession.voxThresholdDBFS,
    "voxHangtimeMS": \CallSession.voxHangtimeMS,
    "txDisabled": \CallSession.txDisabled,
    "fullDuplex": \CallSession.fullDuplex,
    "micProfileID": \CallSession.micProfileID,
    "micProfiles": \CallSession.micProfiles,
    "keyedSince": \CallSession.keyedSince,
    "isConnecting": \CallSession.isConnecting,
    "recording": \CallSession.recording,
    "recordingElapsedSeconds": \CallSession.recordingElapsedSeconds,
    "recordingError": \CallSession.recordingError,
    "recordingSettings": \CallSession.recordingSettings,
    "packetCapturing": \CallSession.packetCapturing,
    "packetLogError": \CallSession.packetLogError,
    "packetLogUsedBytes": \CallSession.packetLogUsedBytes,
    "sstvSettings": \CallSession.sstvSettings,
    "sstvLive": \CallSession.sstvLive,
    "sstvOutgoing": \CallSession.sstvOutgoing,
    "lastPictureRefusal": \CallSession.lastPictureRefusal,
    "sstvError": \CallSession.sstvError,
    "sstvDismissedSeq": \CallSession.sstvDismissedSeq,
    "hasCredentials": \CallSession.hasCredentials,
    "m17Callsign": \CallSession.m17Callsign,
    "dmrRadioID": \CallSession.dmrRadioID,
    "nxdnRadioID": \CallSession.nxdnRadioID,
    "m17Overrides": \CallSession.m17Overrides,
    "reflectorIndex": \CallSession.reflectorIndex,
    "allstarIndex": \CallSession.allstarIndex,
    "dmrTalkgroups": \CallSession.dmrTalkgroups,
    "dmrTalkgroupCredits": \CallSession.dmrTalkgroupCredits,
]

/// How many change reports observers of `read()` received during `body()`.
/// One registration reports once and is then spent, so the answer is 0 or 1:
/// silence versus a change. The report runs synchronously inside the write.
func observationReports(of read: () -> Void, during body: () -> Void) -> Int {
    let fired = FireCount()
    withObservationTracking {
        read()
    } onChange: {
        fired.value += 1
    }
    body()
    return fired.value
}

/// Change reports to an observer of every observed property of `session`
/// during `body()`: what `objectWillChange` used to count, as 0 or 1.
func sessionReports(_ session: CallSession, during body: () -> Void) -> Int {
    observationReports(
        of: {
            for keyPath in callSessionObservedProperties.values { _ = session[keyPath: keyPath] }
        }, during: body)
}

/// A counter the observation callback can bump. The callback runs
/// synchronously inside the write, on the test's own thread.
final class FireCount: @unchecked Sendable {
    var value = 0
}
