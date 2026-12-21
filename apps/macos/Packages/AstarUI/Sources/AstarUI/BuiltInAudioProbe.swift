// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore

    /// The wizard's view of this Mac's own audio devices, read from CoreAudio.
    struct LiveBuiltInAudioDevices: BuiltInAudioDevices {
        var builtInInput: String? { CoreAudioProbe.builtInDeviceName(input: true) }
        var builtInOutput: String? { CoreAudioProbe.builtInDeviceName(input: false) }
    }
#else
    import AstarCore

    /// A phone always has its own microphone and speaker, and the system
    /// routes to them, so there is nothing to read from the hardware.
    struct LiveBuiltInAudioDevices: BuiltInAudioDevices {
        var builtInInput: String? { "iPhone Microphone" }
        var builtInOutput: String? { "iPhone Speaker" }
    }
#endif
