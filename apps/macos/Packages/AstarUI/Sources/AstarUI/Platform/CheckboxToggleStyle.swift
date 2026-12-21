// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

extension View {
    /// A toggle drawn as a checkbox on the Mac, where that is the convention,
    /// and as a switch on a phone, which has no checkbox.
    func checkboxToggleStyle() -> some View {
        #if os(macOS)
            toggleStyle(.checkbox)
        #else
            toggleStyle(.switch)
        #endif
    }
}
