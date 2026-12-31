// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// Shared geometry for the labelled rows in Settings (astar-f4a2).
///
/// The sections sit directly on top of each other, so their label columns have
/// to be the same width or the pane reads as unrelated forms stacked by
/// accident. One constant for all of them.
enum SettingsMetrics {
    #if os(macOS)
        /// The same column as Quick settings and the configs.
        static let labelWidth = AstarSpace.labelWidth
        /// Between the rows of a section.
        static let rowGap: CGFloat = 8
        /// Between a field and the caption that explains it.
        static let captionGap: CGFloat = 4
    #else
        /// Wide enough for "WebTransceiver", the longest label.
        static let labelWidth: CGFloat = 120
        // The controls carry room for a finger above and below them already.
        static let rowGap: CGFloat = 4
        static let captionGap: CGFloat = 0
    #endif
}

/// One labelled row: a fixed-width leading label, then the control. At the
/// iPhone's accessibility text sizes the control goes under its label.
///
/// A placeholder is not a label — it vanishes exactly when the field has
/// content, which is the moment you most want to know what you are looking
/// at. The fields on this pane hold values a person types once and then
/// re-reads months later trying to work out which is which, so they get
/// standing labels and the placeholders go away.
struct SettingsField<Content: View>: View {
    private let label: String
    private let content: Content

    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .callout) private var labelWidth = SettingsMetrics.labelWidth

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        LabelledRow(alignment: .firstTextBaseline) {
            Text(label)
                .font(.astar(.callout))
                .frame(
                    width: textSize.isAccessibilitySize ? nil : labelWidth, alignment: .leading)
        } control: {
            content
        }
    }
}

/// A line of small print with an icon before it. A `Label` would do, but an
/// iPhone's `List` gives one its own icon column, as wide as a menu's.
struct SettingsNote: View {
    private let text: String
    private let icon: AstarIcon

    init(_ text: String, icon: AstarIcon) {
        self.text = text
        self.icon = icon
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            AstarIconView(icon).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The "Advanced" row of Recording and SSTV. What it opens are rows of their
/// own in the Settings `List` and not part of this one: a row that had already
/// been laid out used to keep its folded height.
struct SettingsAdvancedRow: View {
    @Binding var isExpanded: Bool
    /// The tooltip while it is folded.
    let help: String

    var body: some View {
        AstarDisclosure(isExpanded: $isExpanded) {
        } label: {
            Text("Advanced")
        }
        .font(.astar(.callout))
        .help(isExpanded ? "Hide the advanced settings" : help)
        .accessibilityHint(
            isExpanded ? "Hides the advanced settings" : "Shows the advanced settings"
        )
        .listRowSeparator(.hidden)
    }
}

/// Starts a row under the word "Advanced" above it.
private struct SettingsAdvancedIndent: ViewModifier {
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .callout) private var column = AstarMetrics.disclosureColumn

    func body(content: Content) -> some View {
        content.padding(.leading, textSize.isAccessibilitySize ? 0 : column)
    }
}

extension View {
    func settingsAdvancedIndent() -> some View { modifier(SettingsAdvancedIndent()) }
}

/// The folder something is saved in, by its Finder name, with Choose… and Show
/// in Finder beside it, or under it where there is no room. The full path is
/// the tooltip and the VoiceOver value, since the name alone does not say where
/// the folder lives.
struct SettingsFolderRow: View {
    /// What VoiceOver calls the folder.
    let label: String
    let folder: URL
    let choose: () -> Void
    let show: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AstarSpace.gutter) {
                name
                Spacer(minLength: AstarSpace.gutter)
                buttons.fixedSize()
            }
            VStack(alignment: .leading, spacing: SettingsMetrics.captionGap) {
                name
                buttons
            }
        }
    }

    private var name: some View {
        HStack(spacing: AstarSpace.gutter) {
            AstarIconView(.folder)
                .foregroundStyle(AstarTone.secondary)
                .accessibilityHidden(true)
            Text(FileManager.default.displayName(atPath: folder.path))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(folder.path)
                .accessibilityLabel(label)
                .accessibilityValue(folder.path)
        }
    }

    private var buttons: some View {
        HStack(spacing: AstarSpace.gutter) {
            Button("Choose…", action: choose)
            Button("Show in \(DeviceWords.filesApp)", action: show)
        }
        .astarButton(size: .small)
        .disabled(!FilePanels.canPick)
    }
}

/// Starts a view under the field above it, not under that field's label.
private struct SettingsCaptionIndent: ViewModifier {
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .callout) private var labelWidth = SettingsMetrics.labelWidth

    func body(content: Content) -> some View {
        content.padding(
            .leading, textSize.isAccessibilitySize ? 0 : labelWidth + AstarSpace.gutter)
    }
}

extension View {
    /// Indent a caption so it starts under the field it explains, not under
    /// the label column. Where a field is under its label, so is the caption.
    func settingsCaptionIndent() -> some View {
        modifier(SettingsCaptionIndent())
    }
}
