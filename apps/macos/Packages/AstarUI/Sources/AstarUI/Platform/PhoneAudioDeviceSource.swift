// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import Foundation

/// What a phone has instead of device pickers: no devices to list, none to
/// watch, and nothing the readiness probe could find missing. The system
/// routes a phone's audio, so the views leave the pickers out when the
/// monitor was built with this (`AudioDeviceMonitor.choosesDevices`).
struct PhoneAudioDeviceSource: AudioDeviceSource {
    func devices() -> (inputs: [String], outputs: [String]) { ([], []) }

    func watchDeviceList(on queue: DispatchQueue, _ onChange: @escaping @Sendable () -> Void)
        -> () -> Void
    { {} }

    func readiness(of want: String?, input: Bool, ourPID: pid_t) -> DeviceReadiness { .ready }
}
