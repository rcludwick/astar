// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// One icon from the table. On Apple it is the SF Symbol and nothing else, so
/// font, scale and rendering modifiers work on it as on any symbol.
struct AstarIconView: View {
    let icon: AstarIcon

    init(_ icon: AstarIcon) {
        self.icon = icon
    }

    var body: some View {
        Image(systemName: icon.sfSymbol)
    }
}

extension Label where Title == Text, Icon == Image {
    // The system's own symbol labels, which menus and pickers know how to draw,
    // with the icon from the table. Two, as the system has: words written in
    // place are looked up for translation, and a string is shown as it is.

    init(_ title: LocalizedStringKey, icon: AstarIcon) {
        self.init(title, systemImage: icon.sfSymbol)
    }

    @_disfavoredOverload
    init(_ title: String, icon: AstarIcon) {
        self.init(title, systemImage: icon.sfSymbol)
    }
}
