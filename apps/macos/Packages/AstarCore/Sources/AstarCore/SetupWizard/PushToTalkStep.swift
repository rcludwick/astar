// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation

/// The rules for the wizard's push-to-talk step. Pure: the caller passes in
/// what it knows (the target config, the IDs of configs the wizard made), and
/// nothing here reads defaults or touches hardware.
public enum PushToTalkStep {
    /// What the step shows.
    public enum Mode: Equatable {
        /// The UCI150 keys by its own serial line, so there is nothing to
        /// choose. The step shows a plain "keyed by the radio interface" note.
        case uci150Indicator
        /// The kept config has its own serial PTT line. It is named and left
        /// alone; the step offers no change.
        case ownSerialLine(String)
        /// Pick a button, or none. A Bluetooth button needs a config of its
        /// own to live on, so with no target (or System Default) it is not
        /// offered.
        case choose(bluetoothAllowed: Bool)
    }

    /// The device id of the Pryme PTT-M600, the only button whose extra keys
    /// need Input Monitoring.
    public static let m600ID = "pryme-ptt-m600"

    public static func mode(sound: SoundChoice, target: Setup?) -> Mode {
        if case .uci150 = sound { return .uci150Indicator }
        if case .keep = sound, let target, target.bluetoothPTT == nil {
            switch target.pttHardware {
            case .uci150, .customSerial:
                return .ownSerialLine(target.pttHardware.title)
            case .none, .bluetooth:
                break
            }
        }
        return .choose(bluetoothAllowed: isRealConfig(target))
    }

    /// The button the step opens with: the target's Bluetooth device id, or
    /// nil for none.
    public static func initialButton(target: Setup?) -> String? {
        target?.bluetoothPTT?.deviceID
    }

    /// Whether saving `newButton` would change a config the person made (one
    /// the wizard did not), which is when the step shows its warning line.
    public static func changesUserConfig(
        target: Setup?, madeIDs: Set<String>, newButton: String?
    ) -> Bool {
        guard let target, isRealConfig(target), !madeIDs.contains(target.id) else { return false }
        return newButton != initialButton(target: target)
    }

    /// True only for the M600, whose + / - and repeater keys are read through
    /// Input Monitoring. Other buttons need only Bluetooth.
    public static func needsInputMonitoringExplanation(deviceID: String) -> Bool {
        deviceID == m600ID
    }

    private static func isRealConfig(_ target: Setup?) -> Bool {
        guard let target else { return false }
        return target.id != SystemDefaultSetup.id
    }
}
