// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import Foundation
    import Observation

    /// Owns the user's named **Setups** and applies one in a single action.
    ///
    /// A Setup bundles a hardware profile (serial preset / none) with the input +
    /// output devices, so the user can flip their whole rig — "UCI150 desk" ↔ "Jabra
    /// mobile" — at once. Applying one coordinates `SerialController` (macOS-only
    /// IOKit) and `CallSession` (device selection), which is why this lives in the
    /// app layer rather than `AstarCore`. The data model + persistence + validation
    /// (`Setup`/`SetupStore`/`missingDevices`) are platform-neutral and tested in
    /// `AstarCore`.
    @MainActor
    @Observable
    final class SetupController {
        /// All setups, in user order.
        private(set) var setups: [Setup]
        /// The applied setup's id (✓ in the switchers), or nil if none applied.
        private(set) var selectedID: String? {
            didSet { selectionWrites &+= 1 }
        }
        /// Counts every write to `selectedID`, including re-applying the config
        /// that is already selected, which leaves the id itself unchanged.
        /// Quick settings re-reads the stored devices on each one: under Combine
        /// it heard every write to the published id, and an equal value is no
        /// change to Observation.
        private(set) var selectionWrites = 0
        /// Set when an apply was refused because the Setup's USB device(s) aren't
        /// present, or a selection failed. Cleared on the next successful apply.
        private(set) var lastError: String?
        /// The config applied automatically at launch (★ in the cards); nil = none.
        private(set) var defaultID: String?
        /// The config just created by +, which its card claims once to open itself
        /// and take the keyboard.
        var focusNewID: String?

        let registry = HardwareProfileRegistry()

        /// The built-in **System Default** config (astar-1f7d): system input/output,
        /// no serial. Always present and first in the list; can't be deleted. Its
        /// identity and the launch-default rule live in `AstarCore` where they are
        /// unit-testable — see `SystemDefaultSetup`.
        static let systemDefaultID = SystemDefaultSetup.id

        @ObservationIgnored private weak var session: CallSession?
        @ObservationIgnored private weak var serial: SerialController?
        /// The Bluetooth PTT button. The AppDelegate owns it; a config whose PTT
        /// hardware is the button attaches it, any other config detaches it.
        @ObservationIgnored private weak var bluetooth: BluetoothPTTController?
        /// What is live on the PTT hardware, as a plan. Nil until `applyHardware`
        /// first runs. `reconcilePTTHardware` compares against it, so a config
        /// change behind `apply` touches live hardware only on a real change.
        @ObservationIgnored private var appliedPlan: PTTHardwarePlan?
        private let store: SetupStore
        private let audioStore: AudioSettingsStore = UserDefaultsAudioSettingsStore()

        /// User setups the management UI may edit/delete/reorder — everything except
        /// the built-in System Default, which has its own fixed row.
        var managedSetups: [Setup] { setups.filter { $0.id != Self.systemDefaultID } }

        /// The currently-applied setup, if any.
        var selectedSetup: Setup? { setups.first { $0.id == selectedID } }

        init(store: SetupStore = UserDefaultsSetupStore()) {
            self.store = store
            self.setups = [SystemDefaultSetup.setup] + store.all()
            self.selectedID = store.loadSelectedID()
            self.defaultID = store.loadDefaultID()
        }

        /// Wire to the live session + serial controller, then apply the launch
        /// config. Call once at launch.
        ///
        /// astar-1f7d: this used to seed a config seeded from `serial
        /// .selectedProfileID ?? uci150ID` — so a fresh install on a machine that
        /// had never seen a UCI150 got a config named after that hardware, on a
        /// serial profile. Now a fresh install lands on System Default, and an
        /// existing user who never set a ★ is left alone (see
        /// `SystemDefaultSetup.launchApplyID` for why that `nil` matters).
        ///
        /// The Bluetooth controller is wired before the launch config applies,
        /// so a launch onto a Bluetooth config attaches it. That creates a
        /// Bluetooth central only if a unit is confirmed on this Mac.
        func attach(
            session: CallSession, serial: SerialController, bluetooth: BluetoothPTTController
        ) {
            self.session = session
            self.serial = serial
            self.bluetooth = bluetooth
            guard
                let applyID = SystemDefaultSetup.launchApplyID(
                    storedDefault: defaultID, savedConfigIDs: store.all().map(\.id))
            else {
                // No ★: the selection is left alone and SerialController
                // reopens serial from its own saved flag. The button has no
                // such path, so a selected config that names it attaches it
                // here (`launchActions` only ever closes serial).
                let selected = selectedSetup.map {
                    PTTHardwarePlan.plan(for: $0, registry: registry)
                }
                let actions = PTTHardwareTransition.launchActions(selected: selected)
                if !actions.isEmpty { appliedPlan = selected }
                for action in actions { perform(action) }
                return
            }
            // A fresh install has no ★ yet — record where the launch config came
            // from so the star shows against System Default rather than nothing.
            if defaultID == nil { setDefault(applyID) }
            apply(id: applyID)
        }

        // MARK: - Apply

        /// Switch to `setup`: validate its devices are present, apply the hardware
        /// profile (serial) + select the devices, and record the selection. Refuses
        /// (sets `lastError`, changes nothing) when a named USB device is unplugged.
        func apply(_ setup: Setup) {
            guard let session else { return }

            let missing = setup.missingDevices(inputs: session.inputs(), outputs: session.outputs())
            guard missing.isEmpty else {
                lastError =
                    "“\(setup.name)” needs \(missing.joined(separator: ", ")), which isn’t connected."
                return
            }

            applyHardware(setup)
            do {
                try session.selectDevices(input: setup.inputDevice, output: setup.outputDevice)
                session.setMicProfileSelection(id: setup.micProfileID)
                // Persist the applied devices so the rest of the app (quick config,
                // relaunch) reflects this Setup's selection.
                var a = audioStore.load()
                a.input = setup.inputDevice
                a.output = setup.outputDevice
                // Restore this rig's tuned gains, if it has any saved.
                if let g = setup.inputGain {
                    try? session.setInputGain(g)
                    a.inputGain = g
                }
                if let g = setup.outputGain {
                    try? session.setOutputGain(g)
                    a.outputGain = g
                }
                // The speaker monitor: a setup with none turns it off, and one
                // naming the output device itself would play twice, so it is off too.
                let monitor = MonitorPickerModel.reconcile(
                    monitor: setup.monitorDevice, newOutput: setup.outputDevice)
                try? session.selectMonitor(monitor)
                a.monitor = monitor
                a.monitorGain = setup.monitorGain ?? 1.0
                try? session.setMonitorGain(a.monitorGain)
                audioStore.save(a)
                // Restore mic processing + VOX + full duplex (the session setters
                // persist these themselves, preserving the devices/gains saved above).
                if let c = setup.compression { session.setCompression(c) }
                if let cl = setup.compressionLevel { session.setCompressionLevel(cl) }
                if let t = setup.txTrim { session.setTxTrim(t) }
                if let n = setup.noiseReduction { session.setNoiseReduction(n) }
                if let t = setup.voxThreshold { session.setVoxThreshold(t) }
                if let v = setup.voxEnabled { session.setVoxEnabled(v) }
                if let fd = setup.fullDuplex { session.setFullDuplex(fd) }
                lastError = nil
            } catch {
                lastError = "Couldn’t select “\(setup.name)” devices: \(error.localizedDescription)"
            }

            selectedID = setup.id
            store.saveSelectedID(setup.id)
        }

        /// Drive the live PTT hardware from a config. Each config has one PTT
        /// device: the USB radio interface (serial), the Bluetooth PTT button,
        /// or neither, never both. `PTTHardwarePlan.plan(for:)` decides, and it
        /// looks at the Bluetooth spec first, so a config that names the button
        /// never opens serial even if its stored profile is a serial one.
        ///
        /// `PTTHardwareTransition.actions(for:)` gives the order, which is
        /// unit-tested: the device being switched away from shuts before the
        /// other opens, so there is no instant with both live. Detaching the
        /// button feeds Disable, which releases it if it was keyed. This is
        /// also called live when the active config's hardware or serial line
        /// is edited in its card.
        func applyHardware(_ setup: Setup) {
            let plan = PTTHardwarePlan.plan(for: setup, registry: registry)
            appliedPlan = plan
            for action in PTTHardwareTransition.actions(for: plan) { perform(action) }
        }

        /// Run one step of a PTT hardware switch on the live controllers. The
        /// order of the steps is `PTTHardwareTransition`'s; this only maps each
        /// step onto the controller it names.
        private func perform(_ action: PTTHardwareAction) {
            switch action {
            case .closeSerial:
                serial?.applySerial(nil, enabled: false)
            case .openSerial(let spec):
                serial?.applySerial(spec, enabled: true)
            case .attachBluetooth(let spec):
                guard let session else { return }
                bluetooth?.attach(session: session, spec: spec)
            case .detachBluetooth:
                bluetooth?.detach()
            }
        }

        /// Apply by id (the menu/popover switchers pass an id). No-op for unknown ids.
        func apply(id: String) {
            guard let setup = setups.first(where: { $0.id == id }) else { return }
            apply(setup)
        }

        // MARK: - CRUD

        /// Create a fresh, blank config (no serial, system-default devices, no audio
        /// overrides) for the user to expand and fill in. Returns it so the UI can
        /// focus its name field.
        @discardableResult
        func addNew(name: String = "New config") -> Setup {
            let setup = Setup(
                id: UUID().uuidString,
                name: name,
                hardwareProfileID: HardwareProfileRegistry.headsetID
            )
            store.save(setup)
            refresh()
            focusNewID = setup.id
            return setup
        }

        /// Carry out a Sound step plan: save the config it makes or updates,
        /// make it the launch config when the plan says so, and apply it.
        /// Nothing is saved for a plan that keeps the person's own config.
        func apply(plan: SoundApplyPlan) {
            if let config = plan.upsert {
                store.save(config)
                refresh()
            }
            if plan.makeLaunch { setDefault(plan.select) }
            apply(id: plan.select)
        }

        /// Set (or clear, passing nil) the launch-default config. Persisted.
        func setDefault(_ id: String?) {
            defaultID = id
            store.saveDefaultID(id)
        }

        /// Upsert an edited Setup (rename, change hardware/devices).
        func update(_ setup: Setup) {
            store.save(setup)
            refresh()
        }

        /// Delete a Setup. Clears the selection if it was the selected one. The
        /// built-in None can't be deleted.
        func delete(id: String) {
            guard id != Self.systemDefaultID else { return }
            store.remove(id: id)
            if selectedID == id {
                selectedID = nil
                store.saveSelectedID(nil)
                // Nothing is selected now. A button attached for this config
                // must not stay attached; serial is left as it was.
                reconcilePTTHardware(cause: .selectedConfigDeleted)
            }
            if defaultID == id { setDefault(nil) }
            refresh()
        }

        /// Snapshot the current audio state — mic + volume gains, compression, noise
        /// reduction, VOX — into the selected setup, so switching to it later restores
        /// the whole rig. Reads the live persisted `AudioSettings`. No-op for None /
        /// no selection.
        func saveCurrentToSelected() {
            guard let id = selectedID, id != Self.systemDefaultID,
                var s = store.all().first(where: { $0.id == id })
            else { return }
            let a = audioStore.load()
            s.inputDevice = a.input
            s.outputDevice = a.output
            s.inputGain = a.inputGain
            s.outputGain = a.outputGain
            s.monitorDevice = a.monitor
            s.monitorGain = a.monitorGain
            s.compression = a.compression
            s.compressionLevel = a.compressionLevel
            s.txTrim = a.txTrim
            s.noiseReduction = a.noiseReduction
            s.voxEnabled = a.voxEnabled
            s.voxThreshold = a.voxThresholdDBFS
            s.fullDuplex = a.fullDuplex
            s.micProfileID = a.micProfileID
            store.save(s)
            refresh()
        }

        /// Persist a live device change (from Quick settings) into the active setup
        /// so it survives relaunch. The setup re-applies its own devices at launch
        /// (after the audio store is restored), which would otherwise clobber a
        /// device change that was only written to the audio store. No-op for None.
        func setActiveDevices(input: String?, output: String?) {
            guard let id = selectedID, id != Self.systemDefaultID,
                var s = store.all().first(where: { $0.id == id })
            else { return }
            s.inputDevice = input
            s.outputDevice = output
            // A monitor on the new output's device would play it twice.
            s.monitorDevice = MonitorPickerModel.reconcile(
                monitor: s.monitorDevice, newOutput: output)
            store.save(s)
            refresh()
        }

        /// The Quick settings Monitor row. A monitor device is a device, so it
        /// saves into the active config at once, like `setActiveDevices`;
        /// its volume waits for "Save changes", like the other gains.
        func setActiveMonitor(_ device: String?) {
            guard let id = selectedID, id != Self.systemDefaultID,
                var s = store.all().first(where: { $0.id == id })
            else { return }
            s.monitorDevice = device
            store.save(s)
            refresh()
        }

        /// The Quick settings PTT row. Saves the choice into the active config
        /// at once, like a device change. It does not wait for "Save changes",
        /// which is for the tuning controls. Then it applies the choice live.
        ///
        /// Choosing the Bluetooth button on a Mac where no unit is confirmed
        /// yet starts its setup. That user action is what first lets astar
        /// create a Bluetooth central, and so ask macOS for permission. This is
        /// a no-op for System Default, which has no editable PTT hardware.
        func setActivePTTHardware(_ choice: PTTHardwareChoice) {
            guard
                let saved = PTTHardwareEditor.setActive(
                    choice, selectedID: selectedID, store: store)
            else { return }
            refresh()
            applyHardware(saved)
            if case .bluetooth = choice, bluetooth?.needsSetup == true {
                bluetooth?.beginSetup()
            }
        }

        /// Bring the live PTT hardware back in line after the configs changed
        /// without going through `apply`: a rigs import (`reloadFromStore`), or
        /// deleting the selected config, which leaves nothing selected.
        ///
        /// It only moves toward quiet. It detaches the button or shuts serial
        /// when the selected config no longer names that device, and it may
        /// attach a button the config names (the controller connects only to
        /// a unit confirmed on this Mac, and never keys on connect). It NEVER
        /// opens serial: opening a USB radio interface's tty asserts RTS, the
        /// key line, so serial opens only on an explicit `apply` or
        /// `setActivePTTHardware`. Deleting the selected config leaves serial
        /// as it was, as before. `PTTHardwareTransition.reconcile` holds all of
        /// this and is unit-tested; it also does nothing before the first
        /// apply, or when the plan is unchanged.
        private func reconcilePTTHardware(cause: PTTHardwareReconcileCause) {
            guard session != nil else { return }
            let target = PTTHardwarePlan.plan(
                for: selectedSetup ?? SystemDefaultSetup.setup, registry: registry)
            let step = PTTHardwareTransition.reconcile(
                applied: appliedPlan, target: target, cause: cause)
            appliedPlan = step.live
            for action in step.actions { perform(action) }
        }

        /// Reorder (drag in the Audio tab list).
        func move(from: Int, to: Int) {
            store.move(from: from, to: to)
            refresh()
        }

        /// Reorder from a SwiftUI `List` `.onMove` (IndexSet + insert offset). Maps the
        /// move-before-offset semantics onto the store's remove-then-insert.
        func move(fromOffsets source: IndexSet, toOffset destination: Int) {
            guard let from = source.first else { return }
            let to = destination > from ? destination - 1 : destination
            store.move(from: from, to: to)
            refresh()
        }

        /// The hardware profile name for a Setup's id (for switcher labels/subtitles).
        func hardwareName(for setup: Setup) -> String {
            registry.resolve(id: setup.hardwareProfileID).name
        }

        // MARK: - Internals

        private func refresh() { setups = [SystemDefaultSetup.setup] + store.all() }

        /// Re-read EVERYTHING this controller caches from the store.
        ///
        /// `refresh()` deliberately reloads only the list, because every caller
        /// above it is the one that just changed `selectedID`/`defaultID` and
        /// already holds the truth. A config **import** is the case that breaks
        /// that assumption: it writes all three behind this controller's back,
        /// leaving `defaultID` stale — which is why an imported ★ rendered on
        /// System Default (the star reads `setups.defaultID == setup.id`) and
        /// why the next write here would persist the stale value over the
        /// imported one.
        func reloadFromStore() {
            setups = [SystemDefaultSetup.setup] + store.all()
            selectedID = store.loadSelectedID()
            defaultID = store.loadDefaultID()
            // An import can change which config is selected, or the selected
            // config's PTT hardware, behind `apply`'s back.
            reconcilePTTHardware(cause: .configsImported)
        }
    }
#endif
