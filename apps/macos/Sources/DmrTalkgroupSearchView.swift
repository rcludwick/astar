// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// The talkgroup picker for a network that publishes a long list: a search
/// field, the talkgroups the operator used last on this network pinned at the
/// top, then every published row that matches. Return picks the first row
/// shown; Escape closes the popover (SwiftUI's popover does that itself).
struct DmrTalkgroupSearchView: View {
    let sections: DmrTalkgroupPicker.Sections
    /// How many talkgroups the network publishes, for the count line.
    let total: Int
    let credit: String?
    let onPick: (UInt32) -> Void

    @State private var query: String
    @FocusState private var searchFocused: Bool

    init(
        sections: DmrTalkgroupPicker.Sections, total: Int, credit: String?,
        initialQuery: String = "",
        onPick: @escaping (UInt32) -> Void
    ) {
        self.sections = sections
        self.total = total
        self.credit = credit
        self.onPick = onPick
        _query = State(initialValue: initialQuery)
    }

    private var shown: DmrTalkgroupPicker.Sections {
        DmrTalkgroupPicker.filter(sections, query: query)
    }

    var body: some View {
        let shown = shown
        VStack(alignment: .leading, spacing: 0) {
            TextField("Search talkgroups", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .onSubmit {
                    if let first = shown.recent.first ?? shown.published.first {
                        onPick(first.tg)
                    }
                }
                .padding(10)
                .accessibilityLabel("Search talkgroups")
            Divider()
            if shown.isEmpty {
                Text("No talkgroup matches “\(query)”")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if !shown.recent.isEmpty {
                        Section("Recently used") {
                            ForEach(shown.recent) { row in rowButton(row) }
                        }
                    }
                    if !shown.published.isEmpty {
                        Section("Talkgroups") {
                            ForEach(shown.published) { row in rowButton(row) }
                        }
                    }
                }
                .listStyle(.plain)
            }
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                Text("\(total.formatted()) talkgroups")
                if let credit, !credit.isEmpty {
                    Text(verbatim: credit)
                        .lineLimit(2)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 300, height: 360)
        .onAppear { searchFocused = true }
    }

    private func rowButton(_ row: DmrTalkgroupPicker.Row) -> some View {
        Button {
            onPick(row.tg)
        } label: {
            HStack(spacing: 6) {
                Text(String(row.tg)).monospacedDigit()
                if let name = row.name {
                    Text("·").foregroundStyle(.secondary)
                    Text(verbatim: name).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            row.name.map { "Talkgroup \(row.tg), \($0)" } ?? "Talkgroup \(row.tg)")
    }
}
