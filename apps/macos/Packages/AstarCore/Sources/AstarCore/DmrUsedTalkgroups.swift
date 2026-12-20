// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation

/// The talkgroups the operator has dialed on each DMR network, newest first.
///
/// One `UserDefaults` dictionary, `dmr.usedTalkgroups`, from system slug to a
/// list of numbers. Reading and writing it touches nothing but defaults. A
/// stored value of the wrong shape reads as empty rather than failing.
public struct DmrUsedTalkgroups {
    public static let key = "dmr.usedTalkgroups"
    /// How many talkgroups are remembered per network.
    public static let cap = 10
    /// The largest talkgroup number DMR addresses (24 bits).
    static let maximum: UInt32 = 0xFF_FFFF

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The talkgroups last dialed on `system`, newest first.
    public func used(system: String) -> [UInt32] {
        guard let all = defaults.dictionary(forKey: Self.key),
            let list = all[system] as? [Any]
        else { return [] }
        var seen = Set<UInt32>()
        var out: [UInt32] = []
        for item in list {
            guard let num = item as? NSNumber, num.int64Value >= 1,
                num.int64Value <= Int64(Self.maximum),
                seen.insert(UInt32(num.int64Value)).inserted
            else { continue }
            out.append(UInt32(num.int64Value))
        }
        return Array(out.prefix(Self.cap))
    }

    /// Move `tg` to the front of `system`'s list, keeping at most `cap`.
    /// Zero and values wider than 24 bits are ignored.
    public func record(_ tg: UInt32, system: String) {
        guard Self.isValid(tg), !system.isEmpty else { return }
        var list = used(system: system).filter { $0 != tg }
        list.insert(tg, at: 0)
        list = Array(list.prefix(Self.cap))
        var all = defaults.dictionary(forKey: Self.key) ?? [:]
        all[system] = list.map { Int($0) }
        defaults.set(all, forKey: Self.key)
    }

    private static func isValid(_ n: UInt32) -> Bool { n >= 1 && n <= maximum }
}
