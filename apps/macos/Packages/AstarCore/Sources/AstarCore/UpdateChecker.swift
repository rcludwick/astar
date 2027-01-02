// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation
import Observation

/// Whether a newer astar has been published: the switch, when to ask, and the
/// stored answer.
///
/// Nothing runs on a timer. The app calls `checkIfDue()` at launch and when
/// its window appears, and this decides whether that moment asks the website:
/// a day after a check that worked, an hour after one that failed. A failure
/// says nothing to anybody and leaves the last good list in place.
@MainActor @Observable
public final class UpdateChecker {
    public static let enabledKey = "updates.checkForNewVersions"
    /// The list as the bytes received, so a later build can read fields this
    /// one ignores.
    static let listKey = "updates.releaseList"
    static let etagKey = "updates.etag"
    static let successKey = "updates.lastSuccess"
    static let attemptKey = "updates.lastAttempt"

    private static let successWait: TimeInterval = 24 * 3600
    private static let failureWait: TimeInterval = 3600
    /// A real list is a few hundred bytes a release. Anything this large is
    /// something else, and not worth keeping in the preferences.
    private static let largestList = 1_048_576

    public var isOn: Bool {
        didSet {
            defaults.set(isOn, forKey: Self.enabledKey)
            available = answer()
        }
    }

    /// The newer release, or `nil` when there is none to tell of. Always `nil`
    /// while the switch is off.
    public private(set) var available: AvailableUpdate?

    @ObservationIgnored private let runningVersion: String
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fetcher: ReflectorFeedFetching
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var isChecking = false

    public init(
        runningVersion: String,
        defaults: UserDefaults = ProcessStorage.defaults,
        fetcher: ReflectorFeedFetching = UpdateChecker.liveFetcher(),
        now: @escaping () -> Date = Date.init
    ) {
        self.runningVersion = runningVersion
        self.defaults = defaults
        self.fetcher = fetcher
        self.now = now
        // Not a cast: `defaults write` without `-bool` stores the text "NO".
        isOn =
            defaults.object(forKey: Self.enabledKey) == nil
            || defaults.bool(forKey: Self.enabledKey)
        available = answer()
    }

    public nonisolated static func liveFetcher() -> URLSessionReflectorFeedFetcher {
        URLSessionReflectorFeedFetcher(session: URLSession(configuration: liveConfiguration()))
    }

    /// A session that keeps nothing: no cookies, no cache, nothing on disk.
    nonisolated static func liveConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        // Left alone, macOS sends the user's own languages. Everybody sends
        // the same one instead.
        configuration.httpAdditionalHeaders = ["Accept-Language": "en"]
        configuration.timeoutIntervalForRequest = 15
        // The 15 seconds above only count silence; this limits the whole
        // download.
        configuration.timeoutIntervalForResource = 60
        return configuration
    }

    public func checkIfDue() async {
        guard isOn, !isChecking else { return }
        let stored = storedList()
        guard isDue(haveList: stored != nil) else { return }
        isChecking = true
        defer { isChecking = false }

        let request = ReflectorFeedRequest(
            url: ReleaseList.url,
            // Without a usable list, "not modified" would leave nothing to
            // show for as long as the file stayed the same.
            etag: stored == nil ? nil : defaults.string(forKey: Self.etagKey),
            // Set by hand because macOS would otherwise send the app's and the
            // system's versions.
            userAgent: "astar")
        let response = try? await fetcher.fetch(request)
        // Turned off while we waited: keep nothing.
        guard isOn else { return }

        switch response {
        case .notModified where stored != nil:
            succeeded()
        case .payload(let data, let etag, _)
        where data.count <= Self.largestList && (try? ReleaseList(data: data)) != nil:
            defaults.set(data, forKey: Self.listKey)
            defaults.set(etag, forKey: Self.etagKey)
            succeeded()
        default:
            failed()
        }
        available = answer()
    }

    private func storedList() -> ReleaseList? {
        defaults.data(forKey: Self.listKey).flatMap { try? ReleaseList(data: $0) }
    }

    private func answer() -> AvailableUpdate? {
        isOn ? storedList()?.update(for: runningVersion) : nil
    }

    /// The last attempt failed when no success is as recent as it.
    private func isDue(haveList: Bool) -> Bool {
        let success = defaults.object(forKey: Self.successKey) as? Date
        if let attempt = defaults.object(forKey: Self.attemptKey) as? Date,
            success.map({ $0 < attempt }) ?? true,
            isWithin(Self.failureWait, of: attempt)
        {
            return false
        }
        guard haveList, let success else { return true }
        return !isWithin(Self.successWait, of: success)
    }

    /// A date in the future means the clock has been set back since it was
    /// stored, so it holds nothing up.
    private func isWithin(_ wait: TimeInterval, of date: Date) -> Bool {
        (0..<wait).contains(now().timeIntervalSince(date))
    }

    private func succeeded() {
        let time = now()
        defaults.set(time, forKey: Self.successKey)
        defaults.set(time, forKey: Self.attemptKey)
    }

    private func failed() {
        let time = now()
        // A success dated at or after this failure comes from a clock that was
        // ahead, or has not moved. Left there, it would hide the failure and
        // the hour's wait with it.
        if let success = defaults.object(forKey: Self.successKey) as? Date, success >= time {
            defaults.removeObject(forKey: Self.successKey)
        }
        defaults.set(time, forKey: Self.attemptKey)
    }
}
