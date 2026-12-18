// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation

/// The Mac's own microphone and speakers, by name. `nil` means this Mac has
/// none in that direction (a Mac mini has speakers but no microphone). The app
/// answers from CoreAudio; tests answer from a fake.
public protocol BuiltInAudioDevices {
    var builtInInput: String? { get }
    var builtInOutput: String? { get }
}

/// What the wizard's Sound step can set up.
public enum SoundChoice: Equatable {
    /// The Mac's own microphone and speakers.
    case builtIn
    /// A USB or Bluetooth headset, by its input and output names.
    case headset(input: String, output: String)
    /// The AllScan UCI150 radio interface, by its audio device names.
    case uci150(input: String, output: String)
    /// Leave the config the person already uses exactly as it is.
    case keep(configID: String)
}

extension SoundChoice {
    /// False for a headset or a UCI150 whose input or output name is empty,
    /// which can happen on a Mac with no microphone of its own, or when the
    /// UCI150's sound card has not been picked. Saving a headset like that
    /// would make a config named "", and a UCI150 one would name no device.
    public var isComplete: Bool {
        switch self {
        case .headset(let i, let o), .uci150(let i, let o): return !i.isEmpty && !o.isEmpty
        case .builtIn, .keep: return true
        }
    }

    /// Whether the step may offer a Test button. The tone goes only to the
    /// Mac's own speakers or a headset. A radio interface's output is the
    /// radio's transmit audio, and a kept config may be one, so neither gets a
    /// tone. A headset whose speaker is named like a radio interface is
    /// refused too: the device stays pickable, only the tone is withheld.
    public var offersTestTone: Bool {
        switch self {
        case .builtIn: return true
        case .headset(_, let output): return !SoundStep.looksLikeRadioInterface(output)
        case .uci150, .keep: return false
        }
    }

    /// True for a headset whose chosen speaker looks like a radio interface,
    /// where the view says why there is no tone.
    public var headsetOutputLooksLikeRadio: Bool {
        if case .headset(_, let output) = self { return SoundStep.looksLikeRadioInterface(output) }
        return false
    }
}

/// The rule for whether the test tone may play right now.
public enum TestToneGuard {
    public static func allows(choice: SoundChoice, callActive: Bool) -> Bool {
        !callActive && choice.offersTestTone
    }
}

/// What saving a `SoundChoice` does. The app applies it: save `upsert` if
/// there is one, select `select`, make it the launch config when `makeLaunch`,
/// and remember `madeIDs` as the wizard's own configs.
public struct SoundApplyPlan: Equatable {
    public var upsert: Setup?
    public var select: String
    public var makeLaunch: Bool
    public var madeIDs: Set<String>

    /// Whether applying this plan would write what is already saved: the
    /// config it would save is stored as it is, and it is the selected one.
    /// Continue then has nothing to do, so nothing is rewritten or re-applied.
    public func changesNothing(stored: [Setup], selectedID: String?) -> Bool {
        guard let upsert else { return false }
        return select == selectedID && stored.contains(upsert)
    }
}

public enum SoundStep {
    public static let builtInName = "Built-in audio"
    public static let uci150Name = "AllScan UCI150"

    /// Whether this Mac has a microphone of its own to offer.
    public static func builtInAvailable(_ devices: BuiltInAudioDevices) -> Bool {
        devices.builtInInput != nil
    }

    /// The choice to show selected when the step opens (spec, "Running it
    /// again", Sound row).
    ///
    /// A config the wizard made reads back as the choice that made it. Any
    /// other selected config is kept as a fourth choice, since it matches none
    /// of the three. System Default, or no selection, stands for a new user:
    /// until a network is set up the built-in choice is selected (or the
    /// headset, on a Mac with no microphone of its own).
    public static func initial(
        selected: Setup?, setups: [Setup], madeIDs: Set<String>,
        builtIn: BuiltInAudioDevices, anyNetworkSetUp: Bool
    ) -> SoundChoice {
        if let selected, selected.id != SystemDefaultSetup.id {
            guard madeIDs.contains(selected.id) else { return .keep(configID: selected.id) }
            let input = selected.inputDevice ?? ""
            let output = selected.outputDevice ?? ""
            if selected.hardwareProfileID == HardwareProfileRegistry.uci150ID {
                return .uci150(input: input, output: output)
            }
            if selected.name == builtInName { return .builtIn }
            return .headset(input: input, output: output)
        }
        if let selected, anyNetworkSetUp { return .keep(configID: selected.id) }
        return builtInAvailable(builtIn) ? .builtIn : .headset(input: "", output: "")
    }

    /// Whether Continue has nothing to save: the answer is the one the step
    /// opened with, and that answer was read back from the selected config the
    /// wizard itself made. (A new user's default answer is not read back from
    /// a config, so it still saves.)
    public static func isUnchanged(
        choice: SoundChoice, opened: SoundChoice, selected: Setup?, madeIDs: Set<String>
    ) -> Bool {
        guard choice == opened, let selected, selected.id != SystemDefaultSetup.id else {
            return false
        }
        if case .keep = choice { return false }
        return madeIDs.contains(selected.id)
    }

    /// The config changes for `choice`.
    ///
    /// There is one wizard config per choice, found by name among the configs
    /// whose id is in `madeIDs`. Running again updates it in place: only its
    /// devices, `serial` and `bluetoothPTT` change, so gains and a mic profile
    /// set later survive. A config the person made is never rewritten, even if
    /// it shares a name; a new one is added beside it. A Bluetooth button on
    /// the `selected` config comes along to the new one, except for the UCI150,
    /// which keys by serial.
    public static func apply(
        _ choice: SoundChoice, setups: [Setup], madeIDs: Set<String>,
        builtIn: BuiltInAudioDevices, selected: Setup? = nil,
        makeID: () -> String = { UUID().uuidString }
    ) -> SoundApplyPlan {
        let name: String
        let profile: String
        let input: String?
        let output: String?
        var serial: SerialLineSpec?
        // An incomplete choice changes nothing: no config is saved, and the
        // current selection stays as it is.
        guard choice.isComplete else {
            return SoundApplyPlan(
                upsert: nil, select: selected?.id ?? SystemDefaultSetup.id,
                makeLaunch: false, madeIDs: madeIDs)
        }
        switch choice {
        case .keep(let id):
            return SoundApplyPlan(upsert: nil, select: id, makeLaunch: false, madeIDs: madeIDs)
        case .builtIn:
            name = builtInName
            profile = HardwareProfileRegistry.headsetID
            input = builtIn.builtInInput
            output = builtIn.builtInOutput
        case .headset(let i, let o):
            name = i
            profile = HardwareProfileRegistry.headsetID
            input = i
            output = o
        case .uci150(let i, let o):
            name = uci150Name
            profile = HardwareProfileRegistry.uci150ID
            input = i
            output = o
            serial = .uci150
        }
        let button: BluetoothPTTSpec? =
            profile == HardwareProfileRegistry.uci150ID ? nil : selected?.bluetoothPTT

        var config: Setup
        if let existing = setups.first(where: { madeIDs.contains($0.id) && $0.name == name }) {
            config = existing
            config.inputDevice = input
            config.outputDevice = output
            config.serial = serial
            config.bluetoothPTT = button ?? (serial == nil ? existing.bluetoothPTT : nil)
        } else {
            config = Setup(
                id: makeID(), name: name, hardwareProfileID: profile,
                inputDevice: input, outputDevice: output,
                serial: serial, bluetoothPTT: button)
        }
        if case .builtIn = choice { config.fullDuplex = false }
        return SoundApplyPlan(
            upsert: config, select: config.id, makeLaunch: true,
            madeIDs: madeIDs.union([config.id]))
    }
}
