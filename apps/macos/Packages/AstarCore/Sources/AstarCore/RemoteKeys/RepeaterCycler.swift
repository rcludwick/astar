// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation

/// Steps through the starred favorites for a remote's repeater key.
///
/// It only chooses an entry; dialing is the `Dialer`'s job. Entries are
/// matched by `NodeEntry.id`. A stored selection that is no longer in the
/// favorites list counts as nothing selected; one that is listed but not
/// available right now still anchors the step, and the step skips past
/// unavailable entries from there.
@MainActor
public final class RepeaterCycler {
    static let selectedKey = "remote.selectedFavoriteID"

    private let favorites: () -> [NodeEntry]
    private let isAvailable: (NodeEntry) -> Bool
    private let defaults: UserDefaults

    public private(set) var selected: NodeEntry?

    public init(
        favorites: @escaping () -> [NodeEntry],
        isAvailable: @escaping (NodeEntry) -> Bool,
        defaults: UserDefaults = .standard
    ) {
        self.favorites = favorites
        self.isAvailable = isAvailable
        self.defaults = defaults
        if let id = defaults.string(forKey: Self.selectedKey) {
            selected = favorites().first { $0.id == id }
        }
    }

    public func next() -> NodeEntry? { step(by: 1) }

    public func previous() -> NodeEntry? { step(by: -1) }

    private func step(by direction: Int) -> NodeEntry? {
        let list = favorites()
        guard !list.isEmpty else { return nil }
        let count = list.count
        let anchor = defaults.string(forKey: Self.selectedKey)
            .flatMap { id in list.firstIndex { $0.id == id } }
        // From nothing, "next" starts just before the first entry and
        // "previous" just after the last, so one step lands on each end.
        let start = anchor ?? (direction > 0 ? -1 : count)
        for offset in 1...count {
            let index = (((start + direction * offset) % count) + count) % count
            let entry = list[index]
            if isAvailable(entry) {
                selected = entry
                defaults.set(entry.id, forKey: Self.selectedKey)
                return entry
            }
        }
        return nil
    }
}
