// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import Foundation

/// The words Settings shows about the RadioID download.
public enum RadioIDStatus {
    private static let manualFloor: TimeInterval = 86_400

    public static func countsLine(_ s: RadioIDStats) -> String {
        if s.dmr == 0 && s.nxdn == 0 { return "Nothing downloaded" }
        return "\(s.dmr.formatted()) DMR and \(s.nxdn.formatted()) NXDN operators"
    }

    public static func syncedLine(_ s: RadioIDStats, now: Date) -> String {
        guard let at = s.syncedAt else { return "Never synced" }
        return "Last synced \(ReflectorDirectoryStatus.elapsed(since: at, now: now))"
    }

    /// When Sync Now opens up again: a day after the last sync, never more
    /// than a day from now (a clock set backwards must not lock it for good).
    /// nil when never synced or the day has already passed.
    public static func nextManualSync(_ s: RadioIDStats, now: Date) -> Date? {
        guard let at = s.syncedAt else { return nil }
        let next = min(at.addingTimeInterval(manualFloor), now.addingTimeInterval(manualFloor))
        return next > now ? next : nil
    }

    public static func waitLine(until: Date?, now: Date) -> String? {
        guard let until, until > now else { return nil }
        return "Sync Now available \(ReflectorDirectoryStatus.remaining(until: until, now: now))"
    }

    public static func outcomeLine(_ r: RadioIDSyncResult) -> String {
        switch r {
        case .updated(let rows, _, _): "Updated: \(rows.formatted()) operators"
        case .unchanged: "Already up to date"
        case .floorNotElapsed: "Synced less than a day ago"
        case .notDue: "Not due yet"
        case .disabled: "Sync is off"
        }
    }
}
