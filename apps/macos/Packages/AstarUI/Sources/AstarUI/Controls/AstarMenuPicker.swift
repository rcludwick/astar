// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

/// A picker for a list too long to open in the page, such as every DMR network
/// under its family's heading. It has the face of an `AstarPickerRow`, and the
/// system's own menu opens from it, with its headings, ticks and scrolling.
///
/// The choices are tagged as in a `Picker`. It fills the width it is given.
struct AstarMenuPicker<Value: Hashable, Choices: View>: View {
    private let title: String
    @Binding private var selection: Value
    private let chosen: String
    private let spokenValue: String
    private let choices: () -> Choices

    /// `chosen` is what the face says for the selection.
    init(
        _ title: String, selection: Binding<Value>, chosen: String, spokenValue: String? = nil,
        @ViewBuilder choices: @escaping () -> Choices
    ) {
        self.title = title
        self._selection = selection
        self.chosen = chosen
        self.spokenValue = spokenValue ?? chosen
        self.choices = choices
    }

    var body: some View {
        Menu {
            Picker(title, selection: $selection, content: choices)
                .pickerStyle(.inline)
                .labelsHidden()
        } label: {
            AstarOptionLabel(title: chosen, icon: nil, icons: [])
        }
        .astarPickerMenu(AstarPickerFaceStyle<Value>(widths: [], outline: nil))
        .accessibilityLabel(title)
        .accessibilityValue(spokenValue)
    }
}
