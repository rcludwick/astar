// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// Which PTT device a config uses: None, the AllScan UCI150, Custom
/// serial, or a Bluetooth button. One PTT device per config, so serial
/// and the B02PTT never hold the key together.
///
/// Shared by Quick settings (the active config, saved immediately) and
/// each Settings config card. The caller supplies the "PTT" label so the
/// row lines up with its neighbours, and decides what a choice does
/// through `onChoose`. Picks on a non-editable row (System Default, or no
/// config at all) never reach `onChoose`. The System Default caption is
/// the caller's: each call site renders
/// `PTTHardwarePickerModel.caption(for:)` under the row and passes it as
/// this picker's `hint`.
struct PTTHardwarePicker: View {
    let selection: PTTHardwareChoice
    let isEditable: Bool
    /// Whether the USB radio interfaces are offered. A phone has none, so
    /// there the picker lists None and the Bluetooth buttons, and a config
    /// that names a UCI150 reads None. The config itself is not changed.
    var includeSerial: Bool = PlatformCapabilities.serialPTT
    /// What VoiceOver says after its name, in place of the picker's own hint.
    var hint: String? = nil
    let onChoose: (PTTHardwareChoice) -> Void

    /// What the row shows as chosen: the selection, or None when it is a
    /// serial choice this platform leaves out.
    var shownSelection: PTTHardwareChoice {
        PTTHardwarePickerModel.shownSelection(selection, includeSerial: includeSerial)
    }

    var body: some View {
        if let hint {
            picker.accessibilityHint(hint)
        } else {
            picker
        }
    }

    private var picker: some View {
        AstarPickerRow(
            PTTHardwarePickerModel.rowLabel, selection: binding,
            options: PTTHardwarePickerModel.options(
                selection: selection, includeSerial: includeSerial
            ).map { AstarOption(value: $0, title: $0.title) }
        )
        .disabled(!isEditable)
        .help(shownSelection == PTTHardwareChoice.none ? PTTHardwarePickerModel.noneHelp : "")
    }

    private var binding: Binding<PTTHardwareChoice> {
        Binding(
            get: { shownSelection },
            set: { picked in
                if let choice = PTTHardwarePickerModel.choiceToApply(
                    picked, current: selection, isEditable: isEditable)
                {
                    onChoose(choice)
                }
            })
    }
}
