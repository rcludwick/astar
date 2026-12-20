// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation

/// How often the automatic RadioID download runs.
public enum RadioIDInterval: String, CaseIterable, Sendable {
    case daily, weekly, monthly

    public var seconds: UInt64 {
        switch self {
        case .daily: 86_400
        case .weekly: 604_800
        case .monthly: 2_592_000  // 30 days: a cadence, not a calendar month.
        }
    }

    public var title: String {
        switch self {
        case .daily: "Daily"
        case .weekly: "Weekly"
        case .monthly: "Monthly"
        }
    }
}

/// The RadioID operator-list download: off until a person turns it on, and
/// kept on this Mac (`radioid.` is in `ConfigArchive.machineLocalPrefixes`).
public struct RadioIDSettings: Equatable, Sendable {
    public var syncEnabled = false
    public var interval: RadioIDInterval = .weekly

    public init(syncEnabled: Bool = false, interval: RadioIDInterval = .weekly) {
        self.syncEnabled = syncEnabled
        self.interval = interval
    }
}

public protocol RadioIDSettingsStore {
    func load() -> RadioIDSettings
    func save(_ settings: RadioIDSettings)
}

/// `UserDefaults`-backed store. Anything absent or unrecognised reads as the default.
public final class UserDefaultsRadioIDSettingsStore: RadioIDSettingsStore {
    private enum Key {
        static let syncEnabled = "radioid.syncEnabled"
        static let interval = "radioid.interval"
    }

    private let defaults: UserDefaults

    public init(_ defaults: UserDefaults = ProcessStorage.defaults) {
        self.defaults = defaults
    }

    public func load() -> RadioIDSettings {
        var s = RadioIDSettings()
        s.syncEnabled = defaults.bool(forKey: Key.syncEnabled)
        if let raw = defaults.string(forKey: Key.interval), let i = RadioIDInterval(rawValue: raw) {
            s.interval = i
        }
        return s
    }

    public func save(_ settings: RadioIDSettings) {
        defaults.set(settings.syncEnabled, forKey: Key.syncEnabled)
        defaults.set(settings.interval.rawValue, forKey: Key.interval)
    }
}
