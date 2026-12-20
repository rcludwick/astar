// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation

/// The rules behind the DMR talkgroup picker, free of any view: which rows
/// show, when a search box appears, what a query matches, and when picking a
/// network fills in the talkgroup field.
public enum DmrTalkgroupPicker {
    public struct Row: Equatable, Identifiable {
        public let tg: UInt32
        public let name: String?
        public var id: UInt32 { tg }

        public init(tg: UInt32, name: String?) {
            self.tg = tg
            self.name = name
        }
    }

    public struct Sections: Equatable {
        public let recent: [Row]
        public let published: [Row]
        public var isEmpty: Bool { recent.isEmpty && published.isEmpty }

        public init(recent: [Row], published: [Row]) {
            self.recent = recent
            self.published = published
        }
    }

    /// A list longer than this gets a search field.
    public static let searchThreshold = 30

    /// Recent rows (named from the published list when it knows them), then
    /// the published rows that are not already shown as recent.
    public static func sections(published: [DmrTalkgroup], used: [UInt32]) -> Sections {
        let names = Dictionary(published.map { ($0.tg, $0.name) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<UInt32>()
        let recent = used.compactMap { tg -> Row? in
            guard seen.insert(tg).inserted else { return nil }
            return Row(tg: tg, name: names[tg])
        }
        let rest = published.filter { seen.insert($0.tg).inserted }
            .map { Row(tg: $0.tg, name: $0.name) }
        return Sections(recent: recent, published: rest)
    }

    public static func usesSearch(_ published: [DmrTalkgroup]) -> Bool {
        published.count > searchThreshold
    }

    /// Rows whose number starts with the query, or whose name contains it
    /// (case-insensitive). An empty query keeps everything.
    public static func filter(_ s: Sections, query: String) -> Sections {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return s }
        func keep(_ r: Row) -> Bool {
            String(r.tg).hasPrefix(q) || (r.name?.localizedCaseInsensitiveContains(q) ?? false)
        }
        return Sections(recent: s.recent.filter(keep), published: s.published.filter(keep))
    }

    /// What the talkgroup field becomes after a server pick, or nil to leave
    /// it. Staying on the same network never changes it; a different network
    /// with exactly one published talkgroup takes that one; otherwise an
    /// empty field takes the newest remembered one.
    public static func autofill(
        previousSystem: String?, newSystem: String, field: String,
        published: [DmrTalkgroup], used: [UInt32]
    ) -> String? {
        guard previousSystem != newSystem else { return nil }
        if published.count == 1, let only = published.first { return String(only.tg) }
        if isEmpty(field), let newest = used.first { return String(newest) }
        return nil
    }

    /// What the operator did when they picked a network: the network, the
    /// one they came from, and what the field said at that moment.
    public struct Pick: Equatable, Sendable {
        public let system: String
        public let previousSystem: String?
        public let fieldAtPick: String

        public init(system: String, previousSystem: String?, fieldAtPick: String) {
            self.system = system
            self.previousSystem = previousSystem
            self.fieldAtPick = fieldAtPick
        }
    }

    /// A list that arrives after the pick runs the full `autofill` rule, but
    /// only while `pick.system` is still selected and the field still reads
    /// what it read at the pick: typing since then means the number is the
    /// operator's own, and it is never overwritten.
    public static func autofillOnArrival(
        pick: Pick, field: String, selectedSystem: String?,
        published: [DmrTalkgroup], used: [UInt32]
    ) -> String? {
        guard selectedSystem == pick.system, field == pick.fieldAtPick else { return nil }
        return autofill(
            previousSystem: pick.previousSystem, newSystem: pick.system, field: field,
            published: published, used: used)
    }

    private static func isEmpty(_ field: String) -> Bool {
        field.trimmingCharacters(in: .whitespaces).isEmpty
    }
}
