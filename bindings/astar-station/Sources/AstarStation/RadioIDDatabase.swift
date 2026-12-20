// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
// RadioIDDatabase.swift — the RadioID operator database file, as the C-ABI
// offers it (`iax_radioid_sync`, `iax_radioid_stats`, `iax_radioid_remove`).
//
// `sync` downloads, so call it off the main thread.

import CAstarStation
import Foundation

/// Row counts and freshness of a RadioID database.
public struct RadioIDStats: Equatable, Sendable {
    public var dmr: Int
    public var nxdn: Int
    /// When the last sync succeeded; nil when never.
    public var syncedAt: Date?

    public init(dmr: Int, nxdn: Int, syncedAt: Date?) {
        self.dmr = dmr
        self.nxdn = nxdn
        self.syncedAt = syncedAt
    }

    public static let empty = RadioIDStats(dmr: 0, nxdn: 0, syncedAt: nil)
}

/// What one sync call did.
public enum RadioIDSyncResult: Equatable, Sendable {
    /// At least one registry was replaced. `failures` names any that failed.
    case updated(rows: Int, skipped: Int, failures: String?)
    /// Every registry answered "not modified".
    case unchanged
    /// The automatic cadence has not elapsed.
    case notDue(in: TimeInterval)
    /// Inside the 24-hour manual floor.
    case floorNotElapsed(retryAfter: TimeInterval)
    /// The cadence is "never" and the trigger was automatic.
    case disabled
}

public enum RadioIDDatabase {
    /// Sync the database at `path`. `manual` selects the manual trigger;
    /// otherwise `intervalSeconds` gates it (0 means never). Blocking.
    public static func sync(
        path: URL, manual: Bool, intervalSeconds: UInt64, baseURL: String? = nil
    ) throws -> RadioIDSyncResult {
        var out = IaxRadioIdSyncResult()
        let rc: Int32 = path.path.withCString { cpath in
            if let baseURL {
                return baseURL.withCString { cbase in
                    iax_radioid_sync(cpath, cbase, manual, intervalSeconds, &out)
                }
            }
            return iax_radioid_sync(cpath, nil, manual, intervalSeconds, &out)
        }
        let message = withUnsafePointer(to: &out.message) {
            $0.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) }
        }
        if rc < 0 {
            throw StationError.from(rc, detail: message)
        }
        switch out.status {
        case UInt32(IAX_RADIOID_UPDATED):
            return .updated(
                rows: Int(out.rows), skipped: Int(out.skipped),
                failures: message.isEmpty ? nil : message)
        case UInt32(IAX_RADIOID_UNCHANGED):
            return .unchanged
        case UInt32(IAX_RADIOID_NOT_DUE):
            return .notDue(in: TimeInterval(out.wait_secs))
        case UInt32(IAX_RADIOID_FLOOR):
            return .floorNotElapsed(retryAfter: TimeInterval(out.wait_secs))
        case UInt32(IAX_RADIOID_DISABLED):
            return .disabled
        default:
            throw StationError.from(IAX_ERR_RADIOID, detail: "unknown sync status \(out.status)")
        }
    }

    /// Counts and last-sync time; a missing file reads as empty and is not created.
    public static func stats(path: URL) throws -> RadioIDStats {
        var out = IaxRadioIdStats()
        let rc = path.path.withCString { iax_radioid_stats($0, &out) }
        if rc < 0 { throw StationError.from(rc) }
        return RadioIDStats(
            dmr: Int(out.dmr), nxdn: Int(out.nxdn),
            syncedAt: out.synced_at == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(out.synced_at)))
    }

    /// Delete the database and its sidecar files; already gone is success.
    public static func remove(path: URL) throws {
        let rc = path.path.withCString { iax_radioid_remove($0) }
        if rc < 0 { throw StationError.from(rc) }
    }
}
