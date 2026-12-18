// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import AstarStation
    import Foundation
    import Observation

    /// The setup wizard's state while its pane is open: which step is up, what
    /// the user has answered so far, and what is already saved.
    ///
    /// The rules live in AstarCore (`WizardFlow`, `WizardPlan`,
    /// `NetworkReadiness`, `AccountSaving`); this class holds the values those
    /// rules work on and runs each step's save when Continue is pressed. Step
    /// views take it as `@Bindable var model: SetupWizardModel` and bind their
    /// controls to its drafts.
    ///
    /// Nothing here connects, dials or keys. `finish()` selects a network and
    /// shows the dial card; it never puts anything in the dial field.
    @MainActor
    @Observable
    final class SetupWizardModel {
        let session: CallSession
        let setups: SetupController
        let vocoders: VocoderSettings
        let bluetooth: BluetoothPTTController
        let defaults: UserDefaults
        private let navigation: AppNavigation
        private let dialer: Dialer

        /// Where the user is. Its step list follows `ticked` and `facts`.
        private(set) var flow = WizardFlow(steps: [.ready])
        /// What the wizard remembers between runs (finished, the ticks, the
        /// configs it made). Saved only by the steps that change it.
        private(set) var state = WizardState()
        /// What is saved now, re-read after every save, so a choice that adds
        /// a page (D-Star on the dongle adds the dongle page) shows at once.
        private(set) var facts: NetworkFacts

        /// The Networks step's ticks as they stand on screen. They shape the
        /// step list straight away, and are saved by Continue on that step.
        var ticked: Set<Network> = [] {
            didSet { if ticked != oldValue { updateSteps() } }
        }
        /// The ticks the Networks step opened with, which Skip goes back to.
        private var ticksBeforeNetworks: Set<Network> = []

        /// The callsign field's text. Saved by Continue on the callsign step.
        var callsignDraft = ""

        /// Why the last Continue could not save, shown above the buttons.
        /// Cleared by any move. Never holds a password or other secret.
        var saveError: String?

        // MARK: Sound and push-to-talk (SetupWizardModel+SoundPTT.swift)

        /// The serial PTT controller. The Sound step asks it only whether a
        /// UCI150 is in the USB list, which opens nothing; the Push-to-talk
        /// step reads its key state for the indicator.
        let serial: SerialController
        @ObservationIgnored let builtInSource: BuiltInAudioDevices
        @ObservationIgnored let microphone: MicrophoneAuthorizing
        /// This Mac's own devices, read once when the wizard opens.
        var builtIn = BuiltInAudioSnapshot()
        /// Which of the Sound step's choices is selected, and the devices each
        /// one holds, so moving between them keeps what was picked.
        var soundKind: SoundKind = .builtIn
        var headsetInput = ""
        var headsetOutput = ""
        var uciInput = ""
        var uciOutput = ""
        /// The config a `.keep` choice names, when the step offers one.
        var keepID: String?
        /// Whether the USB list showed a UCI150 when the Sound step last
        /// looked. A listing only: nothing is opened.
        var uci150Detected = false
        /// **This is my UCI150** was pressed this run. Its serial line opens
        /// only after that, when Continue saves the choice.
        var uci150Confirmed = false
        var micAccess: MicrophoneAccess = .notAsked
        /// Set when **Play a sound** could not play, for the line under it.
        var toneFailed = false
        @ObservationIgnored var levelHeld = false
        /// The Sound answer the step opened with, so Continue can tell it was not changed.
        @ObservationIgnored var soundOpened: SoundChoice = .builtIn
        @ObservationIgnored var levelInput: String??
        /// Made on the first **Play a sound**. Refuses whenever a call is up.
        @ObservationIgnored var tonePlayer: TestTonePlayer?
        /// The sound the Push-to-talk step works from, read from what is saved
        /// when that step opens.
        var pttSound: SoundChoice = .builtIn
        /// The Bluetooth button picked on the Push-to-talk step (a device id),
        /// or nil for none.
        var pttButtonDraft: String?
        /// What Continue saved on a step, for the Ready page.
        var savedDetails: [WizardStep: String] = [:]

        // MARK: Network pages (SetupWizardModel+Networks.swift)

        /// Where the AllStarLink account and the DMR passwords are saved: the
        /// Keychain in the app, the same stores Settings writes.
        @ObservationIgnored let credentialStore: CredentialStore
        @ObservationIgnored let dmrStore: DmrPasswordStore
        /// A password typed on a page and not saved yet. Each is cleared when
        /// Continue saves it and whenever the user leaves its page, and none
        /// is ever written anywhere but the Keychain.
        var allstarPassword = "" {
            didSet { if allstarPassword != oldValue { allstarTests.inputsChanged() } }
        }
        /// **Change** was pressed beside a saved password.
        var allstarChanging = false
        /// Whether the Keychain holds an AllStarLink account.
        var allstarSaved = false
        var allstarTests = SettingsTestRuns<PortalAuth>()
        var echolinkCallsignDraft = ""
        var echolinkPassword = ""
        var echolinkChanging = false
        var dstarDraft: DStarVocoder = .software
        var dmrRadioIDDraft = "" {
            didSet { if dmrRadioIDDraft != oldValue { dmrTests.inputsChanged() } }
        }
        var dmrSystem = DmrPage.tgifSlug {
            didSet {
                guard dmrSystem != oldValue else { return }
                // A password typed for one network never follows the picker
                // to the next.
                dmrPassword = ""
                dmrChanging = false
                dmrTests.inputsChanged()
            }
        }
        /// Whether the DMR page has picked its starting network this run.
        var dmrSystemChosen = false
        var dmrPassword = "" {
            didSet { if dmrPassword != oldValue { dmrTests.inputsChanged() } }
        }
        var dmrChanging = false
        var dmrTests = SettingsTestRuns<String>()
        var nxdnIDDraft = ""

        init(
            session: CallSession, setups: SetupController, vocoders: VocoderSettings,
            bluetooth: BluetoothPTTController, serial: SerialController,
            builtInAudio: BuiltInAudioDevices = LiveBuiltInAudioDevices(),
            microphone: MicrophoneAuthorizing = SystemMicrophoneAuthorizing(),
            credentials: CredentialStore = KeychainCredentialStore(),
            dmrPasswords: DmrPasswordStore = KeychainDmrPasswordStore(),
            defaults: UserDefaults = ProcessStorage.defaults,
            navigation: AppNavigation, dialer: Dialer
        ) {
            self.session = session
            self.setups = setups
            self.vocoders = vocoders
            self.bluetooth = bluetooth
            self.serial = serial
            self.builtInSource = builtInAudio
            self.microphone = microphone
            self.credentialStore = credentials
            self.dmrStore = dmrPasswords
            self.defaults = defaults
            self.navigation = navigation
            self.dialer = dialer
            self.facts = NetworkFacts.current(
                session: session, vocoders: vocoders,
                selectedNetwork: Network(rawValue: dialer.networkRaw), defaults: defaults)
        }

        // MARK: - What the views read

        var steps: [WizardStep] { flow.steps }
        var current: WizardStep { flow.current }
        /// "Step 2 of 5", or nil on Ready.
        var progressText: String? {
            flow.stepNumber.map { "Step \($0) of \(flow.stepCount)" }
        }
        var canGoBack: Bool { flow.canGoBack }

        // MARK: - Opening

        /// Start a run from the first step, with every answer filled in from
        /// what is saved. Called by everything that opens the wizard pane.
        func open() {
            vocoders.refresh()  // USB listing only; opens nothing
            state = WizardState.load(defaults)
            refreshFacts()
            callsignDraft = session.operatorCallsign
            saveError = nil
            savedDetails = [:]
            openSound()
            openNetworkPages()
            let ticks = WizardPlan.initialTicks(facts: facts, state: state)
            ticksBeforeNetworks = ticks
            ticked = ticks
            flow = WizardFlow(steps: WizardPlan.steps(ticked: ticked, facts: facts))
        }

        // MARK: - Moving

        /// Save the current step, then move on. A save that fails leaves the
        /// user on the step with `saveError` set.
        func continueStep() {
            saveError = nil
            if flow.current == .ready {
                finish()
                return
            }
            // On a copy, so the save may touch the model without overlapping
            // the write to `flow`.
            var moved = flow
            do {
                try moved.continueStep { step in try save(step) }
                flow = moved
            } catch {
                saveError = Self.describe(error)
            }
            refreshFacts()
            enteredStep()
        }

        /// Move on, saving nothing.
        func skipStep() {
            saveError = nil
            if flow.current == .networks { ticked = ticksBeforeNetworks }
            flow.skip()
            enteredStep()
        }

        func back() {
            saveError = nil
            flow.back()
            enteredStep()
        }

        /// Jump to `step`, from the Ready page.
        func go(to step: WizardStep) {
            saveError = nil
            flow.goTo(step)
            enteredStep()
        }

        /// Leave without finishing: back to Settings, or to the dial card when
        /// the wizard opened at the first launch. What was saved stays saved.
        func leave() {
            forgetTypedPasswords(except: nil)
            navigation.goBack()
        }

        /// The window was hidden or closed: let go of everything the wizard
        /// holds open for a pane nobody can see. The microphone, the test tone
        /// and any typed password go; what was saved stays.
        func windowWentAway() {
            releaseLevel()
            stopTestTone()
            forgetTypedPasswords(except: nil)
        }

        /// **Start using astar**: remember the wizard was finished, select the
        /// selected network if it is ready or else the first ready one, and
        /// show the dial card. It never touches the dial field and never
        /// connects.
        func finish() {
            forgetTypedPasswords(except: nil)
            state.finished = true
            // Networks skipped: the networks already set up stand as the ticks.
            state.ticked = WizardFlow.ticksToKeep(saved: state.ticked, facts: facts)
            state.save(defaults)
            refreshFacts()
            if let network = WizardFlow.networkAfterFinish(facts: facts, ticked: state.ticked) {
                select(network)
            }
            navigation.pane = .call
        }

        /// Make `network` the dial card's network. Only the picker's value
        /// changes: the dial field keeps whatever it holds.
        func select(_ network: Network) {
            if dialer.networkRaw != network.rawValue { dialer.networkRaw = network.rawValue }
        }

        // MARK: - Saving

        /// Run the save for `step`. Each save writes only what differs from
        /// what is already saved, through the same code Settings uses.
        private func save(_ step: WizardStep) throws {
            switch step {
            case .callsign: saveCallsign()
            case .sound: try saveSound()
            case .pushToTalk: savePushToTalk()
            case .networks:
                state.ticked = ticked
                state.save(defaults)
                ticksBeforeNetworks = ticked
            case .network(let n): try saveNetworkPage(n)
            case .dongles, .ready:
                // A dongle is saved the moment the add sheet trusts it, so
                // the dongle page has nothing left to save.
                break
            }
        }

        /// The callsign is the operator callsign Settings → Operator edits.
        /// Setting it moves EchoLink's callsign with it (when that followed
        /// it), and the flush moves the AllStarLink login now rather than
        /// after the typing pause.
        private func saveCallsign() {
            let clean = callsignDraft.trimmingCharacters(in: .whitespaces).uppercased()
            callsignDraft = clean
            guard clean != session.operatorCallsign else { return }
            session.operatorCallsign = clean
            session.flushCallsignFollow()
        }

        /// Re-read what is saved. Called after every save, so the step list
        /// and the Ready page follow it.
        func refreshFacts() {
            let next = NetworkFacts.current(
                session: session, vocoders: vocoders,
                selectedNetwork: Network(rawValue: dialer.networkRaw), defaults: defaults)
            if next != facts { facts = next }
            updateSteps()
        }

        private func updateSteps() {
            flow.updateSteps(WizardPlan.steps(ticked: ticked, facts: facts))
        }

        /// The Networks step opens with the ticks on screen now, which Skip
        /// returns to.
        private func enteredStep() {
            if flow.current == .networks { ticksBeforeNetworks = ticked }
            if flow.current == .pushToTalk { openPushToTalk() }
            forgetTypedPasswords(except: flow.current)
        }

        /// Record the configs the Sound step made, under `wizard.madeConfigs`,
        /// so a later run updates them rather than adding more.
        func rememberMadeConfigs(_ ids: Set<String>) {
            guard ids != state.madeConfigIDs else { return }
            state.madeConfigIDs = ids
            state.save(defaults)
        }

        /// The configs earlier runs made.
        var madeConfigIDs: Set<String> { state.madeConfigIDs }

        /// Whether any network the wizard offers is set up, which decides what
        /// the Sound step starts on for System Default.
        var anyNetworkSetUp: Bool {
            NetworkReadiness.offered(facts: facts).contains {
                NetworkReadiness.isSetUp($0, facts: facts, ticked: state.ticked)
            }
        }

        private static func describe(_ error: Error) -> String {
            if case AccountSaving.SaveError.noPassword = error {
                return "Type a password to save."
            }
            if let error = error as? WizardStepError { return error.message }
            if let error = error as? WizardNetworkError { return error.message }
            return "Couldn’t save this step. Check it and try again, or skip it."
        }

        // MARK: - The Ready page

        /// How a line on the Ready page reads.
        enum ReadyMark: Equatable {
            /// Saved, or already set up.
            case done
            /// Skipped, or not set up yet.
            case skipped
            /// Set up, but something is missing right now (a dongle that is
            /// not plugged in).
            case attention
        }

        struct ReadyRow: Identifiable, Equatable {
            let id: String
            let title: String
            let detail: String
            let mark: ReadyMark
            /// The step its button goes back to.
            let step: WizardStep
        }

        /// One line per step, and one per ticked network, saying what is set
        /// up and what was skipped.
        var readyRows: [ReadyRow] {
            var rows: [ReadyRow] = []
            let call = facts.callsign
            rows.append(
                ReadyRow(
                    id: "callsign", title: "Callsign",
                    detail: call.isEmpty ? "Not set. You need one to transmit." : call,
                    mark: call.isEmpty ? .skipped : .done, step: .callsign))
            for step in [WizardStep.sound, .pushToTalk] {
                rows.append(outcomeRow(step))
            }
            let ticks = state.ticked
            let offered = NetworkReadiness.offered(facts: facts).filter { ticks.contains($0) }
            if offered.isEmpty {
                rows.append(
                    ReadyRow(
                        id: "networks", title: "Networks", detail: "None chosen yet.",
                        mark: .skipped, step: .networks))
            }
            for n in offered {
                rows.append(networkRow(n))
            }
            if steps.contains(.dongles) { rows.append(donglesRow) }
            return rows
        }

        private func outcomeRow(_ step: WizardStep) -> ReadyRow {
            let outcome = flow.outcomes[step]
            let detail: String
            switch outcome {
            case .saved: detail = savedDetails[step] ?? "Saved."
            case .skipped: detail = "Skipped. Settings has it too."
            case nil: detail = "Left as it was."
            }
            return ReadyRow(
                id: "\(step)", title: step.title, detail: detail,
                mark: outcome == .saved ? .done : .skipped, step: step)
        }

        /// The dongles say what is added and plugged in, whatever happened on
        /// their page: adding one saves at once, so Skip never undoes it.
        private var donglesRow: ReadyRow {
            let added = facts.trustedDongles.count
            let plugged = facts.connectedDongleSerials.count
            let (detail, mark): (String, ReadyMark)
            if added == 0 {
                (detail, mark) = ("None added yet.", .skipped)
            } else if plugged == 0 {
                (detail, mark) = ("\(added) added, none plugged in.", .attention)
            } else {
                (detail, mark) = ("\(added) added, \(plugged) plugged in.", .done)
            }
            return ReadyRow(
                id: "dongles", title: WizardStep.dongles.title, detail: detail, mark: mark,
                step: .dongles)
        }

        private func networkRow(_ n: Network) -> ReadyRow {
            let pageStep = WizardStep.network(n)
            let step = steps.contains(pageStep) ? pageStep : .networks
            let ready = NetworkReadiness.isReady(n, facts: facts, ticked: state.ticked)
            let setUp = NetworkReadiness.isSetUp(n, facts: facts, ticked: state.ticked)
            let (detail, mark): (String, ReadyMark)
            if ready {
                (detail, mark) = (NetworkReadiness.savedSummary(n, facts: facts), .done)
            } else if !setUp {
                (detail, mark) = ("Not set up yet.", .skipped)
            } else if facts.callsign.isEmpty {
                (detail, mark) = ("Needs your callsign.", .attention)
            } else {
                (detail, mark) = ("Plug in a dongle to use it.", .attention)
            }
            return ReadyRow(
                id: "network-\(n.rawValue)", title: n.wizardName, detail: detail, mark: mark,
                step: step)
        }
    }
#endif
