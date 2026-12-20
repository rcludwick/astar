// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import Foundation
import XCTest

@testable import AstarCore

/// A store that records its calls and never touches the network or disk.
final class FakeRadioIDStore: RadioIDStoring, @unchecked Sendable {
    struct SyncCall: Equatable {
        var manual: Bool
        var interval: UInt64
    }

    private let lock = NSLock()
    private var _syncCalls: [SyncCall] = []
    private var _removeCalls = 0
    private var _onMainThread: [Bool] = []
    private var _stats: RadioIDStats = .empty
    private var _result: Result<RadioIDSyncResult, Error> = .success(.unchanged)
    private var _statsAfterSync: RadioIDStats?
    /// When set, `sync` waits on it before answering.
    let gate = DispatchSemaphore(value: 0)
    var blocks = false
    let entered = DispatchSemaphore(value: 0)
    /// When set, `stats` waits on `statsGate` after signalling `statsEntered`.
    let statsGate = DispatchSemaphore(value: 0)
    private var _statsEntered = 0
    var statsEnteredCount: Int { lock.withLock { _statsEntered } }
    var blocksStats = false

    struct Boom: Error, CustomStringConvertible { var description = "boom" }

    var syncCalls: [SyncCall] { lock.withLock { _syncCalls } }
    var removeCalls: Int { lock.withLock { _removeCalls } }
    var callsOnMainThread: [Bool] { lock.withLock { _onMainThread } }

    func setStats(_ s: RadioIDStats) { lock.withLock { _stats = s } }
    func setResult(_ r: Result<RadioIDSyncResult, Error>, statsAfter: RadioIDStats? = nil) {
        lock.withLock {
            _result = r
            _statsAfterSync = statsAfter
        }
    }

    func stats() throws -> RadioIDStats {
        let held = lock.withLock {
            _onMainThread.append(Thread.isMainThread)
            return _stats
        }
        if blocksStats {
            lock.withLock { _statsEntered += 1 }
            statsGate.wait()
        }
        return held
    }

    func sync(manual: Bool, intervalSeconds: UInt64) throws -> RadioIDSyncResult {
        lock.withLock {
            _onMainThread.append(Thread.isMainThread)
            _syncCalls.append(SyncCall(manual: manual, interval: intervalSeconds))
        }
        if blocks {
            entered.signal()
            gate.wait()
        }
        return try lock.withLock {
            if let s = _statsAfterSync { _stats = s }
            return try _result.get()
        }
    }

    func remove() throws {
        lock.withLock {
            _onMainThread.append(Thread.isMainThread)
            _removeCalls += 1
            _stats = .empty
        }
    }
}

@MainActor
final class RadioIDSyncTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "radioid-sync-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    private func make(_ store: FakeRadioIDStore, enabled: Bool = false) -> RadioIDSync {
        if enabled {
            UserDefaultsRadioIDSettingsStore(defaults).save(RadioIDSettings(syncEnabled: true))
        }
        return RadioIDSync(store: store, settings: UserDefaultsRadioIDSettingsStore(defaults))
    }

    private func at(_ t: TimeInterval) -> Date { Date(timeIntervalSince1970: t) }

    private lazy var sample = RadioIDStats(dmr: 10, nxdn: 5, syncedAt: at(1_700_000_000))

    func testOffByDefaultAndAutomaticCheckDoesNothing() async {
        let store = FakeRadioIDStore()
        let m = make(store)
        XCTAssertFalse(m.settings.syncEnabled)
        await m.automaticCheck()
        XCTAssertTrue(store.syncCalls.isEmpty)
    }

    func testTurningOnRunsAnAutomaticSync() async {
        let store = FakeRadioIDStore()
        let m = make(store)
        await m.setSyncEnabled(true)
        XCTAssertEqual(store.syncCalls, [.init(manual: false, interval: 604_800)])
        XCTAssertTrue(UserDefaultsRadioIDSettingsStore(defaults).load().syncEnabled)
    }

    func testSetIntervalSavesAndDoesNotFetch() async {
        let store = FakeRadioIDStore()
        let m = make(store)
        m.setInterval(.daily)
        XCTAssertEqual(m.settings.interval, .daily)
        XCTAssertEqual(UserDefaultsRadioIDSettingsStore(defaults).load().interval, .daily)
        XCTAssertTrue(store.syncCalls.isEmpty)
    }

    func testSyncNowIsManualAndSetsOutcome() async {
        let store = FakeRadioIDStore()
        store.setResult(.success(.unchanged))
        let m = make(store, enabled: true)
        m.setInterval(.monthly)
        await m.syncNow()
        XCTAssertEqual(store.syncCalls, [.init(manual: true, interval: 2_592_000)])
        XCTAssertEqual(m.lastOutcome, "Already up to date")
        XCTAssertNil(m.lastSyncError)
        XCTAssertFalse(m.isSyncing)
    }

    func testFailureIsRecordedQuietlyAndStatsKept() async {
        let store = FakeRadioIDStore()
        store.setStats(sample)
        let m = make(store, enabled: true)
        await m.refreshStats()
        store.setResult(.failure(FakeRadioIDStore.Boom()))
        await m.syncNow()
        XCTAssertEqual(m.lastSyncError, "boom")
        XCTAssertEqual(m.stats, sample)
        XCTAssertFalse(m.isSyncing)
    }

    func testPartialSyncUpdatesCountsAndShowsTheFailure() async {
        let store = FakeRadioIDStore()
        let after = RadioIDStats(dmr: 99, nxdn: 0, syncedAt: at(1_700_100_000))
        let partial = RadioIDSyncResult.updated(rows: 99, skipped: 0, failures: "nxdn: timed out")
        store.setResult(.success(partial), statsAfter: after)
        let m = make(store, enabled: true)
        await m.syncNow()
        XCTAssertEqual(m.stats, after)
        XCTAssertEqual(m.lastSyncError, "nxdn: timed out")
    }

    func testSuccessClearsEarlierError() async {
        let store = FakeRadioIDStore()
        let m = make(store, enabled: true)
        store.setResult(.failure(FakeRadioIDStore.Boom()))
        await m.syncNow()
        XCTAssertNotNil(m.lastSyncError)
        store.setResult(.success(.unchanged))
        await m.syncNow()
        XCTAssertNil(m.lastSyncError)
    }

    func testRemoveIsRefusedWhileSyncing() async {
        let store = FakeRadioIDStore()
        store.blocks = true
        let m = make(store, enabled: true)
        let running = Task { await m.syncNow() }
        while !m.isSyncing { await Task.yield() }
        await m.removeDownloadedData()
        XCTAssertEqual(store.removeCalls, 0)
        store.gate.signal()
        await running.value
        await m.removeDownloadedData()
        XCTAssertEqual(store.removeCalls, 1)
    }

    func testSecondSyncIsIgnoredWhileOneRuns() async {
        let store = FakeRadioIDStore()
        store.blocks = true
        let m = make(store, enabled: true)
        let running = Task { await m.syncNow() }
        while !m.isSyncing { await Task.yield() }
        await m.syncNow()
        await m.automaticCheck()
        store.gate.signal()
        await running.value
        XCTAssertEqual(store.syncCalls.count, 1)
    }

    func testRemoveResetsStatsAndError() async {
        let store = FakeRadioIDStore()
        store.setStats(sample)
        let m = make(store, enabled: true)
        await m.refreshStats()
        store.setResult(.failure(FakeRadioIDStore.Boom()))
        await m.syncNow()
        XCTAssertNotNil(m.lastSyncError)
        await m.removeDownloadedData()
        XCTAssertEqual(m.stats, .empty)
        XCTAssertNil(m.lastSyncError)
        XCTAssertNil(m.lastOutcome)
        XCTAssertFalse(m.isRemoving)
    }

    func testTurningOffMidSyncKeepsResultAndStopsAutomaticChecks() async {
        let store = FakeRadioIDStore()
        let after = RadioIDStats(dmr: 7, nxdn: 7, syncedAt: at(1_700_200_000))
        store.setResult(.success(.updated(rows: 14, skipped: 0, failures: nil)), statsAfter: after)
        store.blocks = true
        let m = make(store)
        let on = Task { await m.setSyncEnabled(true) }
        while !m.isSyncing { await Task.yield() }
        await m.setSyncEnabled(false)
        store.gate.signal()
        await on.value
        XCTAssertEqual(m.stats, after)
        XCTAssertFalse(m.settings.syncEnabled)
        XCTAssertEqual(store.removeCalls, 0)
        await m.automaticCheck()
        XCTAssertEqual(store.syncCalls.count, 1)
    }

    func testStoreCallsRunOffTheMainThread() async {
        let store = FakeRadioIDStore()
        let m = make(store, enabled: true)
        await m.refreshStats()
        await m.syncNow()
        await m.removeDownloadedData()
        XCTAssertFalse(store.callsOnMainThread.isEmpty)
        XCTAssertFalse(store.callsOnMainThread.contains(true))
    }

    func testSyncNowDoesNothingWhileOff() async {
        let store = FakeRadioIDStore()
        let m = make(store)
        await m.syncNow()
        XCTAssertTrue(store.syncCalls.isEmpty)
        XCTAssertNil(m.lastOutcome)
    }

    func testUnchangedSyncRefreshesStats() async {
        let store = FakeRadioIDStore()
        let after = RadioIDStats(dmr: 10, nxdn: 5, syncedAt: at(1_700_300_000))
        store.setResult(.success(.unchanged), statsAfter: after)
        let m = make(store, enabled: true)
        await m.syncNow()
        XCTAssertEqual(m.stats, after)
    }

    func testPartialFailureWarningSurvivesALaterNotDueCheck() async {
        let store = FakeRadioIDStore()
        let partial = RadioIDSyncResult.updated(rows: 9, skipped: 0, failures: "nxdn: 503")
        store.setResult(.success(partial))
        let m = make(store, enabled: true)
        await m.automaticCheck()
        XCTAssertEqual(m.lastSyncError, "nxdn: 503")
        store.setResult(.success(.notDue(in: 3_000)))
        await m.automaticCheck()
        XCTAssertEqual(m.lastSyncError, "nxdn: 503")
        store.setResult(.success(.unchanged))
        await m.automaticCheck()
        XCTAssertNil(m.lastSyncError)
    }

    func testRemoveTurnsSyncOffSoNothingDownloadsAgain() async {
        let store = FakeRadioIDStore()
        store.setStats(sample)
        let m = make(store, enabled: true)
        await m.refreshStats()
        await m.removeDownloadedData()
        XCTAssertFalse(m.settings.syncEnabled)
        XCTAssertFalse(UserDefaultsRadioIDSettingsStore(defaults).load().syncEnabled)
        await m.automaticCheck()
        XCTAssertTrue(store.syncCalls.isEmpty)
        XCTAssertEqual(m.stats, .empty)
    }

    func testStatsReadInFlightDuringRemoveIsDropped() async {
        let store = FakeRadioIDStore()
        store.setStats(sample)
        store.blocksStats = true
        let m = make(store)
        let reading = Task { await m.refreshStats() }
        await waitUntil { store.statsEnteredCount > 0 }
        await m.removeDownloadedData()
        store.statsGate.signal()
        await reading.value
        XCTAssertEqual(m.stats, .empty)
    }

    private func waitUntil(_ cond: () -> Bool) async {
        for _ in 0..<500 where !cond() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func testTwoStartsKeepOneLoopWithOneImmediateCheck() async {
        let store = FakeRadioIDStore()
        let m = make(store, enabled: true)
        m.startAutomaticChecks(every: .seconds(3600))
        m.startAutomaticChecks(every: .seconds(3600))
        await waitUntil { store.syncCalls.count == 1 }
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(store.syncCalls.count, 1)
        m.stopAutomaticChecks()
    }

    func testStopAutomaticChecksEndsTheLoop() async {
        let store = FakeRadioIDStore()
        let m = make(store, enabled: true)
        m.startAutomaticChecks(every: .milliseconds(20))
        await waitUntil { store.syncCalls.count >= 2 }
        XCTAssertGreaterThanOrEqual(store.syncCalls.count, 2)
        m.stopAutomaticChecks()
        try? await Task.sleep(for: .milliseconds(60))
        let settled = store.syncCalls.count
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(store.syncCalls.count, settled)
    }
}
