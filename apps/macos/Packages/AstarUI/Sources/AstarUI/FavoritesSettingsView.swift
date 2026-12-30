// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// `@AppStorage` keys + default values for the global talk-timer default
/// (astar-fda3): the repeater-courtesy limit (minutes) and on/off applied to
/// nodes without a per-node override. Shared between the call-screen dot
/// (MainPanel) and the Settings → Favorites editor so they read/write the
/// same preference.
enum TalkTimerDefaults {
    static let enabledKey = "talkTimer.defaultEnabled"
    static let minutesKey = "talkTimer.defaultMinutes"
}

/// Settings section: the **Favorites address book**. Lists saved favorites
/// from every network (network + name + target), each renameable (edit the
/// name in place), repointable and deletable (trash button + swipe), with
/// an Add row for AllStar nodes at the bottom — other networks' favorites
/// are starred from the call screen, where their targets are built.
/// Mutations go through `CallSession`'s directory helpers and bump the
/// shared `directoryRevision` so the call-screen dial menu / star re-read
/// the (unobserved) store.
struct FavoritesSettingsView: View {
    @Environment(CallSession.self) private var session
    /// Shared with the call screen so its directory menu / star re-render after
    /// an add/delete/rename here. Also our own re-read trigger.
    @Binding var directoryRevision: Int

    @State private var newName = ""
    @State private var newNode = ""

    @Environment(\.dynamicTypeSize) private var textSize
    private var largeText: Bool { textSize.isAccessibilitySize }

    /// Global talk-timer default applied to nodes without a per-node override.
    @AppStorage(TalkTimerDefaults.enabledKey) private var defaultEnabled =
        TalkTimer.defaultEnabled
    @AppStorage(TalkTimerDefaults.minutesKey) private var defaultMinutes = TalkTimer
        .defaultLimitMinutes

    private var favorites: [NodeEntry] {
        _ = directoryRevision  // re-read the (unobserved) store on edits
        _ = session.directoryChangeCount  // and on stars toggled elsewhere
        return session.directoryFavorites()
    }

    private var canAdd: Bool {
        CallSession.isAddableFavoriteNode(newNode)
    }

    var body: some View {
        SettingsSection(.favorites) {
            talkTimerDefaultRow
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 6, bottom: 8, trailing: 6))

            if favorites.isEmpty {
                Text(
                    "No favorites yet. Add an AllStar node below, or tap the ☆ next to the dial field on the call screen — on any network."
                )
                .font(.astar(.caption))
                .foregroundStyle(AstarTone.secondary)
                .listRowSeparator(.hidden)
            } else {
                ForEach(favorites) { entry in
                    FavoriteRow(entry: entry, directoryRevision: $directoryRevision)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6))
                }
                .onDelete(perform: delete)
            }

            addRow
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6))
        }
    }

    /// The repeater-courtesy talk-timer global default: enable/disable + a
    /// duration (minutes) stepper. Applies to nodes that don't set their own
    /// override below. The on-air dot uses this when a node is unconfigured.
    private var talkTimerDefaultRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            AstarSwitch("Talk timer (default)", isOn: $defaultEnabled)
                .font(.astar(.callout))
            if defaultEnabled {
                AstarStepper(
                    "\(defaultMinutes) min limit", value: $defaultMinutes, in: 1...30,
                    spokenValue: "\(defaultMinutes)"
                )
                .font(.astar(.caption))
                .foregroundStyle(AstarTone.secondary)
            }
            Text(
                "Warns you to un-key before a repeater times out. Per-node settings below override this default."
            )
            .font(.astar(.caption2))
            .foregroundStyle(AstarTone.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Name + node + Add. Validates the node with
    /// `CallSession.isAddableFavoriteNode` (a number, or node@address);
    /// upsert dedupes by node, so re-adding an existing one just
    /// (re)labels/favorites it.
    private var addRow: some View {
        FavoriteFields {
            AstarTextField("Name (callsign)", text: $newName)
            AstarTextField("AllStar node", text: $newNode)
                .frame(maxWidth: largeText ? nil : Self.newNodeWidth)
                .onSubmit(add)
                .help("A node number, or node@address to always dial it at that address")
                .accessibilityLabel("AllStar node number, or node at address")
            Button(action: add) {
                HStack(spacing: 4) {
                    AstarIconView(.plus).accessibilityHidden(true)
                    Text("Add")
                }
                .fixedSize()
            }
            .astarButton(.prominent, size: .besideField)
            .disabled(!canAdd)
            .help(
                "Add this AllStar node to favorites. To save a favorite on another "
                    + "network, star it beside the dial field on the call screen.")
        }
        .font(.astar(.callout))
    }

    /// Room for "AllStar node", and on the Mac for a node@address too. The
    /// iPhone needs the rest for "Name (callsign)".
    private static let newNodeWidth: CGFloat = AstarMetrics.touchTarget > 0 ? 112 : 150

    private func add() {
        guard canAdd else { return }
        // Default the name to the node number when left blank.
        let label = newName.trimmingCharacters(in: .whitespaces)
        let node = newNode.trimmingCharacters(in: .whitespaces)
        if session.directoryAddFavorite(node: node, label: label.isEmpty ? node : label) {
            newName = ""
            newNode = ""
            directoryRevision += 1
        }
    }

    private func delete(at offsets: IndexSet) {
        let entries = favorites
        for index in offsets {
            session.directoryRemove(id: entries[index].id)
        }
        directoryRevision += 1
    }
}

/// A favorite's fields and button on one line, or one under the other at the
/// iPhone's accessibility text sizes.
private struct FavoriteFields<Content: View>: View {
    @ViewBuilder let content: () -> Content

    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout =
            textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: AstarSpace.gutter))
            : AnyLayout(HStackLayout(spacing: AstarSpace.gutter))
        layout { content() }
    }
}

/// One favorite: an editable name field (rename in place), the node number, a
/// trash button, and a per-node **talk-timer override** (Default / custom
/// duration / Off). Mirrors the mic-profile / saved-config row styling.
private struct FavoriteRow: View {
    let entry: NodeEntry
    @Binding var directoryRevision: Int
    @Environment(CallSession.self) private var session
    @Environment(\.dynamicTypeSize) private var textSize
    private var largeText: Bool { textSize.isAccessibilitySize }
    @State private var name: String
    /// The editable dial target (astar-6b83). Held in @State like `name` so
    /// the field is live while typing and only written through on commit.
    @State private var node: String
    /// Set when a commit was refused, cleared on the next edit — drives the
    /// red ring and the reason line, matching the credentials form's idiom.
    @State private var nodeRejected = false
    /// The override mode for the talk timer on this node.
    @State private var timerMode: TimerMode
    /// Custom duration (minutes) when `timerMode == .custom`.
    @State private var timerMinutes: Int

    /// How a favorite resolves its talk timer.
    private enum TimerMode: Hashable {
        /// Inherit the global default (`talkTimerEnabled`/`Seconds` both nil).
        case useDefault
        /// A node-specific limit, enabled (`talkTimerEnabled == true`).
        case custom
        /// Disabled for this node — no dot at all (`talkTimerEnabled == false`).
        case off
    }

    init(entry: NodeEntry, directoryRevision: Binding<Int>) {
        self.entry = entry
        _directoryRevision = directoryRevision
        _name = State(initialValue: entry.label)
        _node = State(initialValue: entry.node)
        // Derive the initial mode from the stored override.
        let mode: TimerMode
        if entry.talkTimerEnabled == false {
            mode = .off
        } else if entry.talkTimerEnabled == true || entry.talkTimerSeconds != nil {
            mode = .custom
        } else {
            mode = .useDefault
        }
        _timerMode = State(initialValue: mode)
        _timerMinutes = State(
            initialValue: (entry.talkTimerSeconds ?? TalkTimer.defaultLimitSeconds) / 60)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AstarMetrics.touchTarget > 0 ? 0 : 6) {
            FavoriteFields {
                networkTag
                AstarTextField("Name", text: $name)
                    .onSubmit(commitRename)
                AstarTextField(
                    "Node", text: $node, face: .digits,
                    outline: nodeRejected ? AstarColor.bad : nil
                )
                .font(.astar(.callout))
                .multilineTextAlignment(largeText ? .leading : .trailing)
                .frame(maxWidth: largeText ? nil : 120)
                .onSubmit(commitNode)
                .onChange(of: node) { _ in nodeRejected = false }
                .help(
                    "\(entry.network.displayName) target — edit to repoint this favorite"
                )
                .accessibilityLabel("\(entry.network.displayName) target")
                Button(role: .destructive) {
                    session.directoryRemove(id: entry.id)
                    directoryRevision += 1
                } label: {
                    AstarIconView(.trash).foregroundStyle(AstarColor.bad)
                }
                .astarIconButton(gap: AstarSpace.gutter)
                .frame(minHeight: AstarMetrics.touchTarget)
                .help("Delete this favorite")
                // astar-a9c3 F4: icon-only.
                .accessibilityLabel("Delete this favorite")
            }
            if nodeRejected, let reason = nodeRejectionReason {
                Text(reason)
                    .font(.astar(.caption2))
                    .foregroundStyle(AstarColor.badText)
            }
            talkTimerRow
        }
        .padding(8)
        .background(
            AstarColor.card,
            in: RoundedRectangle(cornerRadius: AstarRadius.card, style: .continuous))
    }

    /// Which network the favorite dials on: the same capsule and symbol
    /// the call card's network badge uses, so a mixed list reads at a
    /// glance.
    private var networkTag: some View {
        HStack(spacing: 4) {
            AstarIconView(entry.network.icon)
            Text(entry.network.badge)
        }
        .font(.astar(.caption2, .semibold))
        .foregroundStyle(AstarTone.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(AstarColor.badge, in: Capsule())
        .fixedSize()
        .help(entry.network.displayName)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Network")
        .accessibilityValue(entry.network.displayName)
    }

    /// Per-node talk-timer override: a mode picker (Default / Custom / Off)
    /// and, when Custom, a minutes stepper. Writes through to the node entry.
    private var talkTimerRow: some View {
        LabelledRow {
            HStack(spacing: AstarSpace.gutter) {
                AstarIconView(.timer)
                    .font(.astar(.caption))
                    .foregroundStyle(AstarTone.secondary)
                AstarPickerRow(
                    "Talk timer", selection: $timerMode,
                    options: [
                        AstarOption(value: .useDefault, title: "Default"),
                        AstarOption(value: .custom, title: "Custom"),
                        AstarOption(value: .off, title: "Off"),
                    ]
                )
                .fixedSize()
                .onChange(of: timerMode) { _ in commitTimer() }
            }
        } control: {
            if timerMode == .custom {
                AstarStepper(
                    "\(timerMinutes) min", value: $timerMinutes, in: 1...30,
                    spokenValue: "\(timerMinutes)"
                )
                .font(.astar(.caption))
                .foregroundStyle(AstarTone.secondary)
                .fixedSize()
                .onChange(of: timerMinutes) { _ in commitTimer() }
            }
        }
        .font(.astar(.callout))
    }

    /// Persist the current talk-timer mode/minutes onto the node entry.
    private func commitTimer() {
        switch timerMode {
        case .useDefault:
            session.directorySetTalkTimer(id: entry.id, enabled: nil, seconds: nil)
        case .custom:
            session.directorySetTalkTimer(
                id: entry.id, enabled: true, seconds: timerMinutes * 60)
        case .off:
            session.directorySetTalkTimer(id: entry.id, enabled: false, seconds: nil)
        }
        directoryRevision += 1
    }

    /// Why the current text can't be saved, or nil when it can. Reuses the
    /// core's own checks so the message always matches the actual refusal.
    private var nodeRejectionReason: String? {
        let trimmed = node.trimmingCharacters(in: .whitespaces)
        let network = entry.network
        if trimmed.isEmpty {
            return network == .allstar
                ? "Enter a node number or address." : "Enter a \(network.displayName) target."
        }
        if !CallSession.isSavableTarget(trimmed, network: network) {
            return network == .allstar
                ? "Not a valid node number or address."
                : "Not a valid \(network.displayName) target."
        }
        if let other = session.directoryEntry(forNode: trimmed, network: network),
            other.id != entry.id
        {
            return "Already saved as \u{201C}\(other.label)\u{201D}."
        }
        return nil
    }

    /// Write the edited dial target through. On refusal the typed text is
    /// KEPT, not reverted — the red ring plus the reason says what is wrong
    /// so it can be corrected, rather than silently discarding the edit.
    private func commitNode() {
        let trimmed = node.trimmingCharacters(in: .whitespaces)
        guard trimmed != entry.node else {
            node = entry.node
            nodeRejected = false
            return
        }
        if session.directorySetNode(id: entry.id, to: trimmed) {
            node = trimmed
            nodeRejected = false
            directoryRevision += 1
        } else {
            nodeRejected = true
        }
    }

    private func commitRename() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            name = entry.label  // empty rename reverts
            return
        }
        guard trimmed != entry.label else { return }
        session.directoryRename(id: entry.id, to: trimmed)
        directoryRevision += 1
    }
}
