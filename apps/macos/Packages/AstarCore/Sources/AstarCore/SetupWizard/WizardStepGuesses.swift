// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

/// The Sound step's first guesses at devices, and the lines the Ready page
/// shows for the Sound and Push-to-talk steps. Pure: the caller passes in the
/// device names it has, and nothing here opens or lists a device.
extension SoundStep {
    /// The name macOS gives the UCI150's sound card. An ICOM IC-7300 has the
    /// same name, so a match is only a guess the person confirms with the
    /// level bar.
    public static let uci150AudioName = "USB Audio Device"

    /// Whether `name` looks like a USB radio interface's sound card rather
    /// than a headset. Used only to keep such a card out of the headset guess
    /// and to find the UCI150's likely card.
    public static func looksLikeRadioInterface(_ name: String) -> Bool {
        let n = name.lowercased()
        return n.contains("usb audio") || n.contains("uci1") || n.contains("usb pnp sound")
    }

    /// The UCI150 choice with its likely microphone and speaker: "USB Audio
    /// Device" when there is one, else the first name that looks like a radio
    /// interface, and the speaker with the same name as the microphone. A name
    /// nothing matches is left empty, for the person to pick.
    public static func uci150Guess(inputs: [String], outputs: [String]) -> SoundChoice {
        let input =
            inputs.first { $0 == uci150AudioName }
            ?? inputs.first(where: looksLikeRadioInterface) ?? ""
        let output =
            AudioDevicePairing.matchingOutput(forInput: input.isEmpty ? nil : input, in: outputs)
            ?? outputs.first { $0 == uci150AudioName }
            ?? outputs.first(where: looksLikeRadioInterface) ?? ""
        return .uci150(input: input, output: output)
    }

    /// The headset choice with a first guess filled in: the first microphone
    /// that is neither the Mac's own nor a likely radio interface, and the
    /// speaker with the same name. A radio interface is never guessed, since
    /// its output is a transmitter's audio. With no such microphone both
    /// names stay empty, and the step asks the person to pick.
    public static func headsetGuess(
        inputs: [String], outputs: [String], builtIn: BuiltInAudioDevices
    ) -> SoundChoice {
        guard
            let input = inputs.first(where: {
                $0 != builtIn.builtInInput && !looksLikeRadioInterface($0)
            })
        else { return .headset(input: "", output: "") }
        let output = AudioDevicePairing.matchingOutput(forInput: input, in: outputs) ?? ""
        return .headset(input: input, output: output)
    }

    /// What the Ready page says Continue saved on the Sound step.
    /// `keptName` is the name of the config `.keep` names.
    public static func savedSummary(_ choice: SoundChoice, keptName: String?) -> String {
        switch choice {
        case .builtIn:
            return "This \(DeviceWords.device)’s microphone and \(DeviceWords.speaker)."
        case .headset(let input, _): return "Headset: \(input)."
        case .uci150: return "AllScan UCI150."
        case .keep: return "Kept “\(keptName ?? "your setup")” as it was."
        }
    }
}

extension PushToTalkStep {
    /// What the Ready page says Continue saved on the Push-to-talk step.
    /// `buttonName` is the display name of the Bluetooth button saved, or nil
    /// for none.
    public static func savedSummary(mode: Mode, buttonName: String?) -> String {
        switch mode {
        case .uci150Indicator:
            return "The button on the UCI150’s microphone."
        case .ownSerialLine(let title):
            return "\(title), as it was."
        case .choose(let bluetoothAllowed):
            if bluetoothAllowed, let buttonName {
                return "\(buttonName), and the on-screen button and Space."
            }
            return "The on-screen button and Space."
        }
    }
}
