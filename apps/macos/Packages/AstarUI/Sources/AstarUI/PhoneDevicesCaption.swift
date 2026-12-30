// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

/// Stands where the microphone and speaker pickers would be on a phone, which
/// has no list of devices to choose from: the system routes its audio.
struct PhoneDevicesCaption: View {
    var body: some View {
        Text("Uses this iPhone's microphone and speaker.")
            .font(.astar(.caption))
            .foregroundStyle(AstarTone.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
