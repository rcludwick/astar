// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

#if os(macOS)
    import AppKit
#endif

/// One collapsible section of the Settings `List`: a header row with a
/// disclosure triangle, an `AstarIcon` and the title, and the section's rows
/// beneath it while it is open.
///
/// A `Section` with a custom header rather than `Section(isExpanded:)`, so
/// that there is one header on every OS and one look to keep right. Staying a real
/// `Section` matters: Audio configs' `.onMove` drag-to-reorder and the
/// anchors' `ScrollViewProxy.scrollTo` both need the rows to be rows of
/// the one `List`, which a `DisclosureGroup` wrapping them would not give.
///
/// Open/closed state lives in `SettingsDisclosure` (environment object),
/// remembered per section under `ui.settings.<id>.expanded`.
struct SettingsSection<Content: View, Accessory: View>: View {
    let id: SettingsSectionID
    @ViewBuilder let content: () -> Content
    /// Header controls that must stay reachable while the section is
    /// folded — the "+" on Vocoders, Audio configs and Mic Profiles.
    @ViewBuilder let accessory: () -> Accessory

    @Environment(SettingsDisclosure.self) private var disclosure
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        _ id: SettingsSectionID,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder accessory: @escaping () -> Accessory
    ) {
        self.id = id
        self.content = content
        self.accessory = accessory
    }

    private var expanded: Bool { disclosure.isExpanded(id) }

    var body: some View {
        Section {
            if expanded {
                content()
            }
        } header: {
            HStack(spacing: AstarSpace.gutter) {
                Button {
                    // ⌥-click toggles every section, as in Finder's list
                    // view. Read at click time: a button's action has no
                    // event of its own to ask.
                    #if os(macOS)
                        let all = NSEvent.modifierFlags.contains(.option)
                    #else
                        let all = false
                    #endif
                    withAnimation(
                        AstarMotion.animation(
                            .easeInOut(duration: 0.18), reduceMotion: reduceMotion)
                    ) {
                        disclosure.toggle(id, all: all)
                    }
                } label: {
                    SettingsSectionHeaderLabel(id: id, expanded: expanded)
                }
                .buttonStyle(SettingsSectionHeaderStyle())
                .astarDrawsOwnFocus()
                .help(
                    expanded
                        ? "Collapse \(id.title) (Option-click to collapse all)"
                        : "Expand \(id.title) (Option-click to expand all)"
                )
                // VoiceOver: "Vocoders, collapsed, button". The symbol and
                // the triangle say nothing a listener needs twice.
                .accessibilityLabel(id.title)
                .accessibilityValue(expanded ? "expanded" : "collapsed")
                .accessibilityHint(expanded ? "Collapses this section" : "Expands this section")
                accessory()
            }
        }
    }
}

extension SettingsSection where Accessory == EmptyView {
    init(_ id: SettingsSectionID, @ViewBuilder content: @escaping () -> Content) {
        self.init(id, content: content, accessory: { EmptyView() })
    }
}

/// The triangle, symbol and title. The whole width up to any accessory is
/// the hit target, so clicking the title works as well as the triangle.
private struct SettingsSectionHeaderLabel: View {
    let id: SettingsSectionID
    let expanded: Bool

    // They grow with the text, or the icon would run into the title.
    @ScaledMetric(relativeTo: .body) private var chevronSize: CGFloat = 10
    @ScaledMetric(relativeTo: .body) private var chevronColumn: CGFloat = 12
    /// As wide as the widest icon, so that the titles line up.
    @ScaledMetric(relativeTo: .body) private var iconColumn: CGFloat =
        AstarMetrics.touchTarget > 0 ? 26 : 18

    var body: some View {
        HStack(spacing: 6) {
            AstarIconView(.chevronRight)
                .font(.astarSymbol(chevronSize, .semibold))
                .foregroundStyle(AstarTone.secondary)
                .rotationEffect(.degrees(expanded ? 90 : 0))
                .frame(width: chevronColumn)
            AstarIconView(id.icon)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(AstarTone.secondary)
                .frame(width: iconColumn)
            Text(id.title)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
        }
        .frame(minHeight: max(22, AstarMetrics.touchTarget))
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
    }
}

/// The header as it is drawn, with astar's focus ring.
private struct SettingsSectionHeaderStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.5 : 1)
            .astarOutlines(radius: AstarRadius.field, hasFace: false)
    }
}

/// The Settings title bar's "Expand All" / "Collapse All". Offers Expand
/// All while anything is still folded, as Finder's View menu does.
struct SettingsExpandAllButton: View {
    @Environment(SettingsDisclosure.self) private var disclosure
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let open = !disclosure.allExpanded
        Button(open ? "Expand All" : "Collapse All") {
            withAnimation(
                AstarMotion.animation(.easeInOut(duration: 0.18), reduceMotion: reduceMotion)
            ) { disclosure.setAll(open) }
        }
        .astarButton(.quiet, size: .small)
        .help(open ? "Open every Settings section" : "Fold every Settings section")
    }
}
