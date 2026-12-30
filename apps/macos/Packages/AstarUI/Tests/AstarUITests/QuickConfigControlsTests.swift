// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AppKit
    import AstarCore
    import SwiftUI
    import XCTest

    @testable import AstarUI

    /// Quick settings, a config's card and the PTT picker, worked and read as
    /// VoiceOver does, on a station that does nothing.
    @MainActor
    final class QuickConfigControlsTests: XCTestCase {
        private var env: ShotEnvironment!

        override func setUp() async throws { env = ShotEnvironment() }
        override func tearDown() async throws {
            env.tearDown()
            env = nil
        }

        private func host(width: CGFloat = 420, _ view: some View) -> OffscreenHost {
            OffscreenHost {
                view.appObjects(self.env.objects).defaultAppStorage(self.env.defaults)
                    .frame(width: width).fixedSize(horizontal: false, vertical: true)
            }
        }

        private var quickSettings: OffscreenHost { host(QuickConfigView(networkContext: .allstar)) }

        /// The headset config's card, open.
        private func card(_ change: (inout Setup) -> Void = { _ in }) -> OffscreenHost {
            var setup = ShotCatalog.headsetSetup
            change(&setup)
            env.setups.update(setup)
            env.setups.apply(id: setup.id)
            env.setups.focusNewID = setup.id
            env.station.inputGains = []
            env.station.outputGains = []
            return host(
                ConfigCard(
                    setup: setup, inputs: env.deviceMonitor.inputs,
                    outputs: env.deviceMonitor.outputs, devicesListed: true))
        }

        private var saved: AudioSettings { UserDefaultsAudioSettingsStore(env.defaults).load() }

        // MARK: - Sliders that save when a move ends

        /// A step by VoiceOver is a whole move: the level is saved, and the
        /// station hears of it once. `AstarSliderTests` does the same with keys.
        func testMicLevelSavesOnVoiceOverStep() throws {
            let host = quickSettings
            XCTAssertEqual(env.station.inputGains, [], "looking changes nothing")
            try host.adjust("Mic Level", up: true)
            let raised = saved.inputGain
            XCTAssertGreaterThan(raised, 0.9)
            XCTAssertEqual(env.station.inputGains, [raised])
            try host.adjust("Mic Level", up: false)
            XCTAssertLessThan(saved.inputGain, raised)
            XCTAssertEqual(env.station.inputGains, [raised, saved.inputGain])
        }

        func testVolSavesOnVoiceOverStep() throws {
            let host = quickSettings
            try host.adjust("Vol", up: true)
            XCTAssertGreaterThan(saved.outputGain, 1)
            XCTAssertEqual(env.station.outputGains, [saved.outputGain])
        }

        func testACardsSlidersSaveOnVoiceOverStep() throws {
            let host = card { $0.voxEnabled = true }
            func stored() throws -> Setup {
                try XCTUnwrap(env.setups.setups.first { $0.id == ShotCatalog.headsetSetup.id })
            }
            try host.adjust("Mic", up: true)
            let mic = try XCTUnwrap(stored().inputGain)
            XCTAssertGreaterThan(mic, 0.9)
            XCTAssertEqual(env.station.inputGains, [mic])
            try host.adjust("Vol", up: true)
            let volume = try XCTUnwrap(stored().outputGain)
            XCTAssertGreaterThan(volume, 1)
            XCTAssertEqual(env.station.outputGains, [volume])
            XCTAssertNil(try stored().voxThreshold)
            try host.adjust("VOX dB", up: true)
            XCTAssertGreaterThan(
                try XCTUnwrap(stored().voxThreshold), VoxThreshold.defaultDBFS)
        }

        // MARK: - Names

        /// "Volume" alone would not say whose, so VoiceOver hears more.
        func testMonitorVolumeKeepsItsSpokenName() throws {
            env.defaults.set("USB Audio Device", forKey: "audio.monitor")
            let volume = try quickSettings.element("Monitor volume")
            XCTAssertEqual(volume.spoken.role, NSAccessibility.Role.slider.rawValue)
            XCTAssertEqual(volume.valueDescription, "100 percent")
            let onCard = try card { $0.monitorDevice = "USB Audio Device" }
                .element("Monitor volume")
            XCTAssertEqual(onCard.spoken.role, NSAccessibility.Role.slider.rawValue)
        }

        /// A saved device that is not plugged in is still named, and stays the
        /// saved one.
        func testUnpluggedInputStaysNamed() throws {
            env.defaults.set("Old Headset", forKey: "audio.input")
            env.defaults.set("Old Speaker", forKey: "audio.output")
            let host = quickSettings
            XCTAssertEqual(try host.element("In").value, "Old Headset (not connected)")
            XCTAssertEqual(try host.element("Out").value, "Old Speaker (not connected)")
            XCTAssertEqual(saved.input, "Old Headset")
            XCTAssertEqual(saved.output, "Old Speaker")

            let card = card {
                $0.inputDevice = "Old Headset"
                $0.outputDevice = "Old Speaker"
            }
            XCTAssertEqual(try card.element("Input").value, "Old Headset (not connected)")
            XCTAssertEqual(try card.element("Output").value, "Old Speaker (not connected)")

            env.defaults.set("USB Audio Device", forKey: "audio.input")
            XCTAssertEqual(try quickSettings.element("In").value, "USB Audio Device")
        }

        /// Until the first list of devices arrives nobody knows what is plugged
        /// in, so a saved device is named and no more is said of it.
        func testASavedDeviceIsOnlyNamedBeforeTheListArrives() throws {
            var setup = ShotCatalog.headsetSetup
            setup.inputDevice = "USB Audio Device"
            setup.monitorDevice = "USB Audio Device"
            env.setups.update(setup)
            env.setups.focusNewID = setup.id
            let early = host(
                ConfigCard(setup: setup, inputs: [], outputs: [], devicesListed: false))
            XCTAssertEqual(try early.element("Input").value, "USB Audio Device")
            XCTAssertEqual(try early.element("Monitor").value, "USB Audio Device")

            // The list is here, and there is nothing in it.
            env.setups.focusNewID = setup.id
            let empty = host(
                ConfigCard(setup: setup, inputs: [], outputs: [], devicesListed: true))
            XCTAssertEqual(try empty.element("Input").value, "USB Audio Device (not connected)")
            XCTAssertEqual(try empty.element("Monitor").value, "USB Audio Device (not connected)")

            // The list is here, and the only output in it is the config's own,
            // which leaves the monitor none to offer.
            setup.outputDevice = "MacBook Pro Speakers"
            env.setups.update(setup)
            env.setups.focusNewID = setup.id
            let listed = host(
                ConfigCard(
                    setup: setup, inputs: ["MacBook Pro Microphone"],
                    outputs: ["MacBook Pro Speakers"], devicesListed: true))
            XCTAssertEqual(try listed.element("Input").value, "USB Audio Device (not connected)")
            XCTAssertEqual(try listed.element("Monitor").value, "USB Audio Device (not connected)")
        }

        /// A Mac mini with no microphone has an empty list for good, and a
        /// headset unplugged from it is as unplugged as anywhere.
        func testAMacWithNoDevicesSaysTheSavedOneIsNotConnected() throws {
            env.defaults.set("Old Headset", forKey: "audio.input")
            env.defaults.set("Old Headset", forKey: "audio.monitor")
            unplugEverything()
            let host = quickSettings
            XCTAssertEqual(try host.element("In").value, "Old Headset (not connected)")
            XCTAssertEqual(try host.element("Monitor").value, "Old Headset (not connected)")
        }

        /// The analyzer follows the list while it is open.
        func testTheAnalyzerSaysWhenItsMicrophoneIsUnplugged() throws {
            wait { self.env.deviceMonitor.hasListed }
            let vm = env.micAnalyzer.vm
            vm.selectedInput = "USB Audio Device"
            let host = host(MicAnalyzerView(vm: vm))
            XCTAssertEqual(try host.element("Microphone").value, "USB Audio Device")
            unplugEverything()
            host.settle()
            XCTAssertEqual(
                try host.element("Microphone").value, "USB Audio Device (not connected)")
        }

        /// In words too, and not by the colour of the name alone.
        func testTheAnalyzerMarksAMicrophoneWithASharedName() throws {
            env.deviceSource.plugIn(input: "USB Audio Device")
            wait { self.env.deviceMonitor.inputs.count == 3 }
            let vm = env.micAnalyzer.vm
            vm.selectedInput = "MacBook Pro Microphone"
            let host = host(MicAnalyzerView(vm: vm))
            XCTAssertNil(try? host.element("Ambiguous device"), "another one's name is shared")
            try host.press("Microphone")
            try host.press("USB Audio Device")
            XCTAssertNotNil(try? host.element("Ambiguous device"))
        }

        /// Until the first list is here, nobody knows which microphones are
        /// plugged in.
        func testTheAnalyzerKeepsItsMicrophoneUntilTheListArrives() throws {
            let vm = env.micAnalyzer.vm
            let source = LateDevices(inputs: ["USB Audio Device"])
            let monitor = AudioDeviceMonitor(session: env.session, source: source)
            vm.selectedInput = "USB Audio Device"
            let host = host(MicAnalyzerView(vm: vm).environment(monitor))
            XCTAssertFalse(monitor.hasListed)
            XCTAssertEqual(vm.selectedInput, "USB Audio Device")
            source.arrive()
            wait { monitor.hasListed }
            host.settle()
            XCTAssertEqual(vm.selectedInput, "USB Audio Device")
            XCTAssertEqual(env.station.monitorInputs, ["USB Audio Device"], "opened once")
        }

        /// One the list turns out not to have cannot be listened to.
        func testTheAnalyzerDropsAMissingMicrophoneWhenTheListArrives() throws {
            let vm = env.micAnalyzer.vm
            let source = LateDevices(inputs: ["MacBook Pro Microphone"])
            let monitor = AudioDeviceMonitor(session: env.session, source: source)
            vm.selectedInput = "Old Headset"
            let host = host(MicAnalyzerView(vm: vm).environment(monitor))
            XCTAssertEqual(vm.selectedInput, "Old Headset")
            source.arrive()
            wait { monitor.hasListed }
            host.settle()
            XCTAssertNil(vm.selectedInput)
            XCTAssertEqual(try host.element("Microphone").value, "System Default")
            XCTAssertEqual(env.station.monitorInputs, ["Old Headset", nil])
        }

        /// Nobody chose the change to System Default, so what was typed stays.
        func testTheAnalyzerKeepsATypedNameWhenItDropsAMissingMicrophone() throws {
            let vm = env.micAnalyzer.vm
            let source = LateDevices(inputs: ["MacBook Pro Microphone"])
            let monitor = AudioDeviceMonitor(session: env.session, source: source)
            vm.selectedInput = "Old Headset"
            let host = host(MicAnalyzerView(vm: vm).environment(monitor))
            vm.profileName = "Desk microphone"
            host.settle()
            source.arrive()
            wait { monitor.hasListed }
            host.settle()
            XCTAssertNil(vm.selectedInput)
            XCTAssertEqual(vm.profileName, "Desk microphone")
            XCTAssertEqual(env.station.monitorInputs, ["Old Headset", nil])
        }

        /// The name was typed for a microphone that turned out to be missing, and
        /// saving needs one, so the next choice keeps the name. What was measured
        /// on System Default goes. The choice after that is an ordinary one.
        func testTheChoiceAfterAFallbackKeepsTheTypedName() throws {
            let (vm, host) = try analyzerThatFellBack()
            vm.profileName = "Desk microphone"
            env.station.micBins = [Float](repeating: -80, count: 256)
            env.station.characterization = ShotCatalog.micCharacterization
            vm.analyze()
            for _ in 0..<500 where vm.analyzing {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            XCTAssertTrue(vm.hasResult)

            try host.press("Microphone")
            try host.press("MacBook Pro Microphone")
            XCTAssertEqual(vm.selectedInput, "MacBook Pro Microphone")
            XCTAssertEqual(vm.profileName, "Desk microphone")
            XCTAssertFalse(vm.hasResult)

            try host.press("Microphone")
            try host.press("USB Audio Device")
            XCTAssertEqual(vm.profileName, "")
        }

        /// Only the fallback's own System Default keeps the name, not one a
        /// person chose later.
        func testAChoiceAfterAChosenSystemDefaultClearsTheTypedName() throws {
            let (vm, host) = try analyzerThatFellBack()
            for choice in ["MacBook Pro Microphone", "System Default"] {
                try host.press("Microphone")
                try host.press(choice)
            }
            XCTAssertNil(vm.selectedInput)
            vm.profileName = "Desk microphone"
            try host.press("Microphone")
            try host.press("MacBook Pro Microphone")
            XCTAssertEqual(vm.profileName, "")
        }

        /// "+" is a blank sheet, whatever happened before it.
        func testPlusForgetsTheFallback() throws {
            let (vm, host) = try analyzerThatFellBack()
            vm.profileName = "Desk microphone"
            env.micAnalyzer.startNew(input: nil, seedsFromProfile: false)
            XCTAssertEqual(vm.profileName, "")
            vm.profileName = "Another"
            host.settle()
            try host.press("Microphone")
            try host.press("MacBook Pro Microphone")
            XCTAssertEqual(vm.profileName, "")
        }

        /// The analyzer opened on a microphone that is not plugged in.
        private func analyzerThatFellBack() throws -> (MicCharacterization, OffscreenHost) {
            wait { self.env.deviceMonitor.hasListed }
            let vm = env.micAnalyzer.vm
            vm.selectedInput = "Old Headset"
            let host = host(MicAnalyzerView(vm: vm))
            host.settle()
            XCTAssertNil(vm.selectedInput)
            return (vm, host)
        }

        /// A name belongs to one microphone, so choosing another clears it.
        /// Choosing the same one again does not.
        func testChoosingAnotherMicrophoneClearsTheTypedName() throws {
            wait { self.env.deviceMonitor.hasListed }
            let vm = env.micAnalyzer.vm
            vm.selectedInput = "USB Audio Device"
            vm.profileName = "Desk microphone"
            let host = host(MicAnalyzerView(vm: vm))
            try host.press("Microphone")
            try host.press("USB Audio Device")
            XCTAssertEqual(vm.profileName, "Desk microphone")
            try host.press("Microphone")
            try host.press("MacBook Pro Microphone")
            XCTAssertEqual(vm.selectedInput, "MacBook Pro Microphone")
            XCTAssertEqual(vm.profileName, "")
            XCTAssertEqual(
                env.station.monitorInputs, ["USB Audio Device", "MacBook Pro Microphone"])
        }

        /// Lists its microphones once told to, as a busy Mac does.
        private final class LateDevices: AudioDeviceSource, @unchecked Sendable {
            private let inputs: [String]
            private let gate = DispatchSemaphore(value: 0)

            init(inputs: [String]) { self.inputs = inputs }

            func arrive() { gate.signal() }

            func devices() -> (inputs: [String], outputs: [String]) {
                gate.wait()
                gate.signal()
                return (inputs, [])
            }

            func watchDeviceList(
                on queue: DispatchQueue, _ onChange: @escaping @Sendable () -> Void
            ) -> () -> Void { {} }

            func readiness(of want: String?, input: Bool, ourPID: pid_t) -> DeviceReadiness {
                .ready
            }
        }

        private func unplugEverything() {
            let monitor = env.deviceMonitor
            // The list of what was there, so that the next one is the empty one.
            wait { !monitor.inputs.isEmpty }
            env.deviceSource.replace(inputs: [], outputs: [])
            wait { monitor.inputs.isEmpty && monitor.outputs.isEmpty }
            XCTAssertEqual(monitor.inputs + monitor.outputs, [])
        }

        /// Until it is so, or two seconds have gone.
        private func wait(until isSo: () -> Bool) {
            for _ in 0..<100 where !isSo() {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }

        // MARK: - Devices

        func testPickingADeviceSavesIt() throws {
            let host = quickSettings
            XCTAssertNil(saved.input)
            XCTAssertNil(saved.output)
            try host.press("In")
            XCTAssertNil(saved.input, "opening the list chooses nothing")
            try host.press("MacBook Pro Microphone")
            XCTAssertEqual(saved.input, "MacBook Pro Microphone")
            XCTAssertNil(saved.output)
            try host.press("Out")
            try host.press("MacBook Pro Speakers")
            XCTAssertEqual(saved.output, "MacBook Pro Speakers")
            XCTAssertEqual(saved.input, "MacBook Pro Microphone")
        }

        /// The engine holds In and Out for the whole call, so they are locked.
        /// Monitor has a stream of its own and is not.
        func testDevicesAreLockedDuringACall() throws {
            XCTAssertTrue(try quickSettings.element("In").isEnabled)
            ShotCatalog.call(env)
            let host = quickSettings
            for (name, choice) in [
                ("In", "MacBook Pro Microphone"), ("Out", "MacBook Pro Speakers"),
            ] {
                XCTAssertFalse(try host.element(name).isEnabled, name)
                try host.press(name)
                XCTAssertFalse(host.elements.contains { $0.label == choice }, name)
            }
            XCTAssertTrue(try host.element("Monitor").isEnabled)
        }

        // MARK: - The PTT picker

        /// A phone has no serial devices, so its list leaves them out, and a
        /// config that names one reads None.
        func testPhonePTTPickerHasNoSerialRow() throws {
            var chosen: [PTTHardwareChoice] = []
            let host = OffscreenHost {
                PTTHardwarePicker(selection: .uci150, isEditable: true, includeSerial: false) {
                    chosen.append($0)
                }.frame(width: 300)
            }
            XCTAssertEqual(try host.element("PTT").value, "None")
            try host.press("PTT")
            let labels = host.elements.compactMap(\.label)
            XCTAssertFalse(labels.contains("AllScan UCI150"))
            XCTAssertFalse(labels.contains("Custom serial"))
            XCTAssertEqual(chosen, [], "opening it chooses nothing")
            let button = try XCTUnwrap(
                PTTHardwarePickerModel.options(selection: .none, includeSerial: false).last)
            try host.press(button.title)
            XCTAssertEqual(chosen, [button])
        }

        // MARK: - Typing

        /// A new config opens with the keyboard in its name.
        func testANewConfigsNameTakesTheKeyboard() throws {
            let host = card()
            host.settle()
            let editor = try XCTUnwrap(host.window.firstResponder as? NSTextView)
            XCTAssertEqual(editor.string, ShotCatalog.headsetSetup.name)
        }
    }
#endif
