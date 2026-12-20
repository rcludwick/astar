// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import Foundation
import Observation

/// The RadioID database as the model sees it. Every call blocks (a sync
/// downloads), so the model calls these off the main thread.
public protocol RadioIDStoring: Sendable {
    func stats() throws -> RadioIDStats
    func sync(manual: Bool, intervalSeconds: UInt64) throws -> RadioIDSyncResult
    func remove() throws
}

/// The real store: the engine's database file under Application Support.
public struct LiveRadioIDStore: RadioIDStoring {
    private let path: URL

    public init(path: URL = LiveRadioIDStore.defaultURL) {
        self.path = path
    }

    /// `Application Support/astar/radioid.sqlite3`.
    public static var defaultURL: URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("astar", isDirectory: true)
            .appendingPathComponent("radioid.sqlite3")
    }

    public func stats() throws -> RadioIDStats {
        try RadioIDDatabase.stats(path: path)
    }

    public func sync(manual: Bool, intervalSeconds: UInt64) throws -> RadioIDSyncResult {
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        return try RadioIDDatabase.sync(
            path: path, manual: manual, intervalSeconds: intervalSeconds)
    }

    public func remove() throws {
        try RadioIDDatabase.remove(path: path)
    }
}

/// What Settings shows and drives for the RadioID download.
///
/// Off until a person turns it on. Turning it on starts the first download at
/// once; turning it off keeps what was downloaded. Checks run at launch and
/// then hourly, and the engine decides whether one is actually due.
@MainActor @Observable
public final class RadioIDSync {
    public private(set) var settings: RadioIDSettings
    public private(set) var stats: RadioIDStats = .empty
    public private(set) var isSyncing = false
    public private(set) var isRemoving = false
    public private(set) var lastSyncError: String?
    public private(set) var lastOutcome: String?

    @ObservationIgnored private let store: RadioIDStoring
    @ObservationIgnored private let settingsStore: RadioIDSettingsStore
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// Bumped whenever a removal starts or ends, so a stats read that began
    /// before it can tell its answer is stale.
    @ObservationIgnored private var removals = 0

    public init(store: RadioIDStoring, settings: RadioIDSettingsStore) {
        self.store = store
        self.settingsStore = settings
        self.settings = settings.load()
    }

    /// When Sync Now opens up again, or nil when it is open now.
    public var nextManualSync: Date? {
        RadioIDStatus.nextManualSync(stats, now: Date())
    }

    public func setSyncEnabled(_ on: Bool) async {
        settings.syncEnabled = on
        settingsStore.save(settings)
        // Enabling while a removal runs skips this first check (automaticCheck
        // refuses); the next hourly check downloads instead.
        if on { await automaticCheck() }
    }

    public func setInterval(_ i: RadioIDInterval) {
        settings.interval = i
        settingsStore.save(settings)
    }

    public func syncNow() async {
        guard settings.syncEnabled, !isSyncing, !isRemoving else { return }
        await run(manual: true)
    }

    public func automaticCheck() async {
        guard settings.syncEnabled, !isSyncing, !isRemoving else { return }
        await run(manual: false)
    }

    public func removeDownloadedData() async {
        guard !isSyncing, !isRemoving else { return }
        isRemoving = true
        removals += 1
        defer {
            isRemoving = false
            removals += 1
        }
        let store = store
        let result = await Task.detached(priority: .utility) {
            Result { try store.remove() }
        }.value
        switch result {
        case .success:
            // Removing also turns sync off. Otherwise the next hourly check
            // sees no copy, counts the check as due and downloads it all
            // again. A failed removal leaves sync as it was, since the file
            // is still there.
            if settings.syncEnabled {
                settings.syncEnabled = false
                settingsStore.save(settings)
            }
            stats = .empty
            lastSyncError = nil
            lastOutcome = nil
        case .failure(let e):
            lastSyncError = Self.message(e)
        }
    }

    public func refreshStats() async {
        guard !isRemoving else { return }
        let started = removals
        let store = store
        let result = await Task.detached(priority: .utility) {
            Result { try store.stats() }
        }.value
        // A removal began or ended during the read: its answer may be old.
        guard started == removals, !isRemoving else { return }
        if case .success(let s) = result { stats = s }
    }

    /// Operator-facing text for an error: the engine's message, not the
    /// "astarstation error -NN:" developer form.
    private static func message(_ e: Error) -> String {
        if let s = e as? StationError { return s.message }
        if e is LocalizedError { return e.localizedDescription }
        return String(describing: e)
    }

    /// Check now, then every `every`. Calling it again keeps the one loop.
    public func startAutomaticChecks(every: Duration = .seconds(3600)) {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.automaticCheck()
                try? await Task.sleep(for: every)
            }
        }
    }

    public func stopAutomaticChecks() {
        loop?.cancel()
        loop = nil
    }

    private func run(manual: Bool) async {
        isSyncing = true
        defer { isSyncing = false }
        let store = store
        let interval = settings.interval.seconds
        let result = await Task.detached(priority: .utility) {
            Result { try store.sync(manual: manual, intervalSeconds: interval) }
        }.value
        switch result {
        case .failure(let e):
            lastSyncError = Self.message(e)
        case .success(let r):
            switch r {
            case .updated(_, _, let failures):
                lastSyncError = failures
            case .unchanged:
                lastSyncError = nil
            default:
                // Not due, floor not elapsed, disabled: nothing was checked,
                // so a warning from an earlier partial sync still stands.
                break
            }
            if manual { lastOutcome = RadioIDStatus.outcomeLine(r) }
        }
        // Even a 304 moves the sync clock, so re-read after every call.
        await refreshStats()
    }
}
