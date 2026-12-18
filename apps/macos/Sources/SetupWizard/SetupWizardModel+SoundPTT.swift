// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import AstarStation
    import Foundation

    /// The four ways the Sound step can be answered. The fourth, keeping the
    /// config already in use, is offered only when there is one to keep.
    enum SoundKind: Hashable {
        case builtIn, headset, uci150, keep
    }

    /// This Mac's own microphone and speakers, as read when the wizard opened.
    struct BuiltInAudioSnapshot: BuiltInAudioDevices, Equatable {
        var builtInInput: String?
        var builtInOutput: String?
    }

    /// Why Continue could not save the Sound step.
    enum WizardStepError: Error {
        case headsetIncomplete
        case uci150NotPluggedIn
        case uci150Incomplete
        case uci150NotConfirmed

        var message: String {
            switch self {
            case .headsetIncomplete:
                return "Choose a microphone and a speaker for the headset, or skip this step."
            case .uci150NotPluggedIn:
                return "The UCI150 isn’t plugged in. Plug it in, choose another way, or skip."
            case .uci150Incomplete:
                return "Choose the UCI150’s microphone and speaker, or skip this step."
            case .uci150NotConfirmed:
                return "Press This is my UCI150 first, or choose another way to listen."
            }
        }
    }

    // MARK: - Sound

    extension SetupWizardModel {
        /// The Sound step's answer as it stands on screen.
        var soundDraft: SoundChoice {
            switch soundKind {
            case .builtIn: return .builtIn
            case .headset: return .headset(input: headsetInput, output: headsetOutput)
            case .uci150: return .uci150(input: uciInput, output: uciOutput)
            case .keep: return .keep(configID: keepID ?? SystemDefaultSetup.id)
            }
        }

        var builtInAvailable: Bool { SoundStep.builtInAvailable(builtIn) }

        /// The config a `.keep` choice would keep.
        var keptSetup: Setup? {
            keepID.flatMap { id in setups.setups.first { $0.id == id } }
        }

        /// Fill the Sound step's answer in from what is saved. Called when the
        /// wizard opens.
        func openSound() {
            builtIn = BuiltInAudioSnapshot(
                builtInInput: builtInSource.builtInInput,
                builtInOutput: builtInSource.builtInOutput)
            uci150Confirmed = false
            toneFailed = false
            keepID = nil
            headsetInput = ""
            headsetOutput = ""
            uciInput = ""
            uciOutput = ""
            let initial = SoundStep.initial(
                selected: setups.selectedSetup, setups: setups.setups, madeIDs: madeConfigIDs,
                builtIn: builtIn, anyNetworkSetUp: anyNetworkSetUp)
            switch initial {
            case .builtIn: soundKind = .builtIn
            case .headset(let i, let o):
                soundKind = .headset
                headsetInput = i
                headsetOutput = o
            case .uci150(let i, let o):
                soundKind = .uci150
                uciInput = i
                uciOutput = o
            case .keep(let id):
                soundKind = .keep
                keepID = id
            }
            soundOpened = initial
            refreshSoundChecks()
        }

        /// Look again at the USB list and at microphone permission. Neither
        /// opens anything or shows a prompt.
        func refreshSoundChecks() {
            uci150Detected = serial.autodetectedPort() != nil
            micAccess = microphone.status
        }

        /// Fill in first guesses for the headset and the UCI150 once the device
        /// lists are known. A name already there is never replaced.
        func fillDeviceGuesses(inputs: [String], outputs: [String]) {
            if headsetInput.isEmpty,
                case .headset(let i, let o) = SoundStep.headsetGuess(
                    inputs: inputs, outputs: outputs, builtIn: builtIn)
            {
                headsetInput = i
                if headsetOutput.isEmpty { headsetOutput = o }
            }
            if uciInput.isEmpty || uciOutput.isEmpty,
                case .uci150(let i, let o) = SoundStep.uci150Guess(
                    inputs: inputs, outputs: outputs)
            {
                if uciInput.isEmpty { uciInput = i }
                if uciOutput.isEmpty { uciOutput = o }
            }
        }

        /// Picking a headset microphone picks the speaker with the same name,
        /// as Quick settings does.
        func setHeadsetInput(_ input: String, outputs: [String]) {
            headsetInput = input
            if let paired = AudioDevicePairing.matchingOutput(forInput: input, in: outputs) {
                headsetOutput = paired
            }
        }

        func setUCIInput(_ input: String, outputs: [String]) {
            uciInput = input
            if let paired = AudioDevicePairing.matchingOutput(forInput: input, in: outputs) {
                uciOutput = paired
            }
        }

        /// The microphone the level bar listens to for the current answer.
        /// nil is the system default.
        var levelInputName: String? {
            switch soundKind {
            case .builtIn: return builtIn.builtInInput
            case .headset: return headsetInput.isEmpty ? nil : headsetInput
            case .uci150: return uciInput.isEmpty ? nil : uciInput
            case .keep: return keptSetup?.inputDevice
            }
        }

        /// The speakers **Play a sound** plays on.
        var toneOutputName: String? {
            switch soundKind {
            case .builtIn: return builtIn.builtInOutput
            case .headset: return headsetOutput.isEmpty ? nil : headsetOutput
            case .uci150, .keep: return nil
            }
        }

        /// What the level bar's hold depends on, so the view can follow it.
        var levelKey: String {
            "\(micAccess == .granted)|\(levelInputName ?? "")"
        }

        /// Hold the microphone monitor open on the current answer's
        /// microphone, for the level bar. Only once macOS has allowed the
        /// microphone: opening it before that would show the macOS prompt
        /// ahead of the step's own explanation.
        func holdLevel() {
            guard micAccess == .granted else {
                releaseLevel()
                return
            }
            let input = levelInputName
            if levelHeld, levelInput == .some(input) { return }
            // Retain the new device first, then drop the old hold, so the
            // lane moves rather than closing and opening again.
            try? session.monitorRetain(input: input)
            if levelHeld { try? session.monitorRelease() }
            levelHeld = true
            levelInput = .some(input)
        }

        /// Drop the level bar's hold. The lane closes when no one else holds it.
        func releaseLevel() {
            guard levelHeld else { return }
            try? session.monitorRelease()
            levelHeld = false
            levelInput = nil
        }

        /// Ask macOS for the microphone. Only from the step's button, after
        /// the step has said why astar needs it.
        func askForMicrophone() {
            Task { @MainActor in
                _ = await microphone.request()
                micAccess = microphone.status
                holdLevel()
            }
        }

        /// **Play a sound** on the chosen speakers. The player refuses during
        /// a call and for any choice that is not the Mac's own speakers or a
        /// headset (`TestToneGuard`).
        func playTestTone() {
            let player =
                tonePlayer
                ?? TestTonePlayer(isCallActive: { [weak session] in
                    (session?.status ?? .idle) != .idle
                })
            tonePlayer = player
            toneFailed = !player.play(choice: soundDraft, outputName: toneOutputName)
        }

        func stopTestTone() { tonePlayer?.stop() }

        /// **This is my UCI150**. It opens nothing itself: the serial line
        /// opens when Continue saves the choice, and only after this.
        func confirmUCI150() {
            uci150Confirmed = true
        }

        /// Continue on the Sound step: save the choice through
        /// `SetupController`, the same path Settings uses.
        func saveSound() throws {
            let choice = soundDraft
            // Nothing changed from a config an earlier run made: nothing to
            // confirm, check or write.
            if SoundStep.isUnchanged(
                choice: choice, opened: soundOpened, selected: setups.selectedSetup,
                madeIDs: madeConfigIDs)
            {
                stopTestTone()
                savedDetails[.sound] = SoundStep.savedSummary(choice, keptName: keptSetup?.name)
                return
            }
            switch choice {
            case .headset:
                guard choice.isComplete else { throw WizardStepError.headsetIncomplete }
            case .uci150:
                guard uci150Detected else { throw WizardStepError.uci150NotPluggedIn }
                guard choice.isComplete else { throw WizardStepError.uci150Incomplete }
                guard uci150Confirmed else { throw WizardStepError.uci150NotConfirmed }
            case .builtIn, .keep:
                break
            }
            stopTestTone()
            let plan = SoundStep.apply(
                choice, setups: setups.managedSetups, madeIDs: madeConfigIDs, builtIn: builtIn,
                selected: setups.selectedSetup)
            if case .keep = choice {
                // Kept as it is. Applied again only when it is not the live
                // one already, and never during a call.
                if plan.select != setups.selectedSetup?.id, session.status == .idle {
                    setups.apply(plan: plan)
                }
            } else if !plan.changesNothing(
                stored: setups.setups, selectedID: setups.selectedSetup?.id)
            {
                setups.apply(plan: plan)
            }
            rememberMadeConfigs(plan.madeIDs)
            var detail = SoundStep.savedSummary(choice, keptName: keptSetup?.name)
            if let problem = setups.lastError { detail += " " + problem }
            savedDetails[.sound] = detail
        }
    }

    // MARK: - Push-to-talk

    extension SetupWizardModel {
        /// The config a button would be saved in: the selected one.
        var pttTarget: Setup? { setups.selectedSetup }

        var pttMode: PushToTalkStep.Mode {
            PushToTalkStep.mode(sound: pttSound, target: pttTarget)
        }

        /// The buttons the step offers.
        var bluetoothButtons: [BLEButtonDevice] { BLEButtonDevices.all }

        /// Whether the picked button differs from the one saved in a config
        /// the person made, which the step says before Continue.
        var pttChangesUserConfig: Bool {
            PushToTalkStep.changesUserConfig(
                target: pttTarget, madeIDs: madeConfigIDs, newButton: pttButtonDraft)
        }

        /// Whether the picked button is already saved in the target config.
        var pttDraftIsSaved: Bool {
            pttTarget?.bluetoothPTT?.deviceID == pttButtonDraft
        }

        /// Read the step's starting point from what is saved. Called each time
        /// the step opens, since the Sound step may have changed it.
        func openPushToTalk() {
            pttSound = SoundStep.initial(
                selected: setups.selectedSetup, setups: setups.setups, madeIDs: madeConfigIDs,
                builtIn: builtIn, anyNetworkSetUp: anyNetworkSetUp)
            pttButtonDraft = PushToTalkStep.initialButton(target: pttTarget)
        }

        /// **Set up** for the picked button: save it in the config and start
        /// the confirmation astar already has. This is the moment astar first
        /// asks macOS for Bluetooth. Like Settings, it saves at once.
        func setUpPickedButton() {
            guard case .choose(true) = pttMode, let id = pttButtonDraft else { return }
            // Saves the button in the config, applies it, and starts setup when
            // no unit of this model is confirmed on this Mac yet.
            setups.setActivePTTHardware(.bluetooth(deviceID: id))
        }

        /// Continue on the Push-to-talk step. Only the choose mode changes
        /// anything; the UCI150 and a config's own serial line stay as they are.
        func savePushToTalk() {
            var buttonName: String?
            if case .choose(true) = pttMode {
                let want: PTTHardwareChoice =
                    pttButtonDraft.map { .bluetooth(deviceID: $0) } ?? .none
                if pttTarget?.pttHardware != want { setups.setActivePTTHardware(want) }
                buttonName = pttButtonDraft.flatMap { BLEButtonDevices.device(id: $0)?.displayName }
            }
            savedDetails[.pushToTalk] = PushToTalkStep.savedSummary(
                mode: pttMode, buttonName: buttonName)
        }
    }
#endif
