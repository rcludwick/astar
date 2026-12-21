// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

extension View {
    /// The panel's backdrop: the Mac's frosted window material, or the
    /// system background on a phone.
    func panelBackground() -> some View {
        #if os(macOS)
            background(VisualEffectView().ignoresSafeArea())
        #else
            background(Color(uiColor: .systemBackground).ignoresSafeArea())
        #endif
    }
}
