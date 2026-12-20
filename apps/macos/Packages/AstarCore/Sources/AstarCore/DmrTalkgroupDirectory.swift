// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation
import Observation
import os

/// Fetches and caches one DMR talkgroup list per network.
///
/// A list is only fetched when the operator picks a server of that network,
/// so a user who never touches DMR never contacts the feed. Each network has
/// its own cache file and sync metadata (`<slug>.json`, `<slug>-sync.json`)
/// and its own `FeedSync`, so the publisher's `client_refresh_days` and the
/// one-hour retry floor apply per network. Every failure is logged and
/// swallowed: the talkgroup number field works with no list at all.
@MainActor
@Observable
public final class DmrTalkgroupDirectory {
    private static let logger = Logger(subsystem: "com.aj7hr.astar", category: "dmr-talkgroups")

    /// The lists loaded so far, keyed by system slug.
    public private(set) var lists: [String: DmrTalkgroupList] = [:]

    /// Called with each list as it is published, for the session to hold.
    @ObservationIgnored public var onChange: ((String, DmrTalkgroupList) -> Void)?

    @ObservationIgnored private let cacheDirectory: URL
    @ObservationIgnored private let fetcher: ReflectorFeedFetching
    @ObservationIgnored private let configuration: ReflectorDirectory.Configuration
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var syncs: [String: (url: URL, sync: FeedSync)] = [:]
    @ObservationIgnored private var storages: [String: FileReflectorDirectoryStorage] = [:]

    public init(
        cacheDirectory: URL? = nil,
        fetcher: ReflectorFeedFetching = URLSessionReflectorFeedFetcher(),
        configuration: ReflectorDirectory.Configuration = .init(),
        now: @escaping () -> Date = Date.init
    ) {
        self.cacheDirectory =
            cacheDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("astar", isDirectory: true)
            .appendingPathComponent("dmr-talkgroups", isDirectory: true)
        self.fetcher = fetcher
        self.configuration = configuration
        self.now = now
    }

    /// Called when the operator picks a server. Loads the cache for `system`
    /// (if not already in memory), publishes it, then runs an automatic sync.
    /// Ignores a `system` that is not `[a-z0-9_-]+` or a path that
    /// `DmrTalkgroups.listURL` refuses.
    public func select(system: String, path: String?) async {
        guard Self.isValidSlug(system), let path,
            let url = DmrTalkgroups.listURL(path: path, feedURL: configuration.feedURL)
        else { return }

        let storage = storages[system] ?? makeStorage(system)
        storages[system] = storage

        let sync: FeedSync
        if let existing = syncs[system], existing.url == url {
            sync = existing.sync
        } else {
            sync = FeedSync(
                storage: storage, fetcher: fetcher, feedURL: url,
                userAgent: configuration.userAgent,
                manualSyncInterval: configuration.manualSyncInterval, now: now)
            syncs[system] = (url, sync)
        }

        if lists[system] == nil {
            let cached = await Task.detached { storage.cachedFeed() }.value
            // Another select may have published while the disk read ran.
            if lists[system] == nil {
                if let cached, Self.isValid(cached) {
                    publish(system, DmrTalkgroups.decodeList(cached))
                } else {
                    if cached != nil {
                        Self.logger.notice(
                            "ignoring unreadable cached list for \(system, privacy: .public)")
                    }
                    // No copy to validate against: a "not modified" answer
                    // would leave this network empty for good.
                    sync.forgetValidators()
                }
            }
        }

        do {
            _ = try await sync.run(
                trigger: .automatic,
                refreshDays: lists[system]?.refreshDays ?? DmrTalkgroupList.empty.refreshDays,
                decode: { data -> DmrTalkgroupList in
                    guard Self.isValid(data) else { throw DmrTalkgroupFeedError.notATalkgroupList }
                    return DmrTalkgroups.decodeList(data)
                },
                adopt: { list in
                    self.publish(system, list)
                    return .updated(count: list.talkgroups.count, generated: nil)
                })
        } catch {
            Self.logger.error(
                "talkgroup sync for \(system, privacy: .public) failed: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    private func publish(_ system: String, _ list: DmrTalkgroupList) {
        lists[system] = list
        onChange?(system, list)
    }

    private func makeStorage(_ slug: String) -> FileReflectorDirectoryStorage {
        FileReflectorDirectoryStorage(
            directory: cacheDirectory, bundledSnapshotURL: nil,
            feedFileName: "\(slug).json", metadataFileName: "\(slug)-sync.json")
    }

    nonisolated static func isValidSlug(_ s: String) -> Bool {
        !s.isEmpty
            && s.unicodeScalars.allSatisfy {
                ($0.value >= 97 && $0.value <= 122) || ($0.value >= 48 && $0.value <= 57)
                    || $0 == "-" || $0 == "_"
            }
    }

    /// `decodeList` never throws, so a 200 carrying an error page would look
    /// like an empty list. Only a bare array or a `{"talkgroups": [...]}`
    /// envelope counts as a talkgroup file.
    nonisolated static func isValid(_ data: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return false }
        if json is [Any] { return true }
        if let object = json as? [String: Any] { return object["talkgroups"] is [Any] }
        return false
    }
}

enum DmrTalkgroupFeedError: Error {
    case notATalkgroupList
}
