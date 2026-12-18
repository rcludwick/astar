// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarCore

private struct FakeBuiltIn: BuiltInAudioDevices {
    var builtInInput: String? = "MacBook Pro Microphone"
    var builtInOutput: String? = "MacBook Pro Speakers"
}

final class SoundChoiceTests: XCTestCase {
    private let builtIn = FakeBuiltIn()

    private func userConfig(_ id: String = "u1", name: String = "My rig") -> Setup {
        Setup(id: id, name: name, hardwareProfileID: HardwareProfileRegistry.headsetID,
              inputDevice: "Some Mic", outputDevice: "Some Speaker", inputGain: 0.7)
    }

    func testNoBuiltInMicSelectsHeadset() {
        let mini = FakeBuiltIn(builtInInput: nil, builtInOutput: "Mac mini Speakers")
        XCTAssertFalse(SoundStep.builtInAvailable(mini))
        let choice = SoundStep.initial(
            selected: nil, setups: [], madeIDs: [], builtIn: mini, anyNetworkSetUp: false)
        guard case .headset = choice else { return XCTFail("got \(choice)") }
    }

    func testNewUserOnSystemDefaultGetsBuiltIn() {
        let choice = SoundStep.initial(
            selected: SystemDefaultSetup.setup, setups: [SystemDefaultSetup.setup],
            madeIDs: [], builtIn: builtIn, anyNetworkSetUp: false)
        XCTAssertEqual(choice, .builtIn)
        let none = SoundStep.initial(
            selected: nil, setups: [], madeIDs: [], builtIn: builtIn, anyNetworkSetUp: false)
        XCTAssertEqual(none, .builtIn)
    }

    func testKeepChoiceLeavesUserConfigUntouched() {
        let mine = userConfig()
        let choice = SoundStep.initial(
            selected: mine, setups: [mine], madeIDs: [], builtIn: builtIn, anyNetworkSetUp: true)
        XCTAssertEqual(choice, .keep(configID: "u1"))
        let plan = SoundStep.apply(choice, setups: [mine], madeIDs: [], builtIn: builtIn)
        XCTAssertNil(plan.upsert)
        XCTAssertEqual(plan.select, "u1")
        XCTAssertFalse(plan.makeLaunch)
        XCTAssertTrue(plan.madeIDs.isEmpty)
    }

    func testSystemDefaultWithANetworkIsKept() {
        let sd = SystemDefaultSetup.setup
        let choice = SoundStep.initial(
            selected: sd, setups: [sd], madeIDs: [], builtIn: builtIn, anyNetworkSetUp: true)
        XCTAssertEqual(choice, .keep(configID: SystemDefaultSetup.id))
    }

    func testWizardMadeConfigsReadBackAsTheirChoice() {
        let plan = SoundStep.apply(.uci150(input: "UCI", output: "UCI"),
                                   setups: [], madeIDs: [], builtIn: builtIn)
        let made = plan.upsert!
        let choice = SoundStep.initial(
            selected: made, setups: [made], madeIDs: plan.madeIDs, builtIn: builtIn,
            anyNetworkSetUp: true)
        XCTAssertEqual(choice, .uci150(input: "UCI", output: "UCI"))
        let b = SoundStep.apply(.builtIn, setups: [], madeIDs: [], builtIn: builtIn).upsert!
        XCTAssertEqual(
            SoundStep.initial(selected: b, setups: [b], madeIDs: [b.id], builtIn: builtIn,
                              anyNetworkSetUp: true), .builtIn)
    }

    func testWizardConfigUpdatesOnlyDevicesAndPTT() {
        var made = SoundStep.apply(.builtIn, setups: [], madeIDs: [], builtIn: builtIn).upsert!
        made.inputGain = 0.4
        made.outputGain = 0.9
        made.micProfileID = "podcast"
        made.compression = true
        let newer = FakeBuiltIn(builtInInput: "Studio Mic", builtInOutput: "Studio Speakers")
        let plan = SoundStep.apply(.builtIn, setups: [made], madeIDs: [made.id], builtIn: newer)
        let up = plan.upsert!
        XCTAssertEqual(up.id, made.id)
        XCTAssertEqual(up.inputDevice, "Studio Mic")
        XCTAssertEqual(up.outputDevice, "Studio Speakers")
        XCTAssertEqual(up.inputGain, 0.4)
        XCTAssertEqual(up.outputGain, 0.9)
        XCTAssertEqual(up.micProfileID, "podcast")
        XCTAssertEqual(up.compression, true)
        XCTAssertEqual(up.fullDuplex, false)
    }

    func testUserConfigIsNeverRewrittenEvenWithTheSameName() {
        let mine = userConfig(name: "Built-in audio")
        let plan = SoundStep.apply(.builtIn, setups: [mine], madeIDs: [], builtIn: builtIn)
        XCTAssertNotEqual(plan.upsert?.id, "u1")
        XCTAssertEqual(plan.madeIDs.count, 1)
    }

    func testOneConfigPerChoice() {
        let b = SoundStep.apply(.builtIn, setups: [], madeIDs: [], builtIn: builtIn)
        let builtInConfig = b.upsert!
        XCTAssertEqual(builtInConfig.name, "Built-in audio")
        let u = SoundStep.apply(
            .uci150(input: "USB Audio", output: "USB Audio"),
            setups: [builtInConfig], madeIDs: b.madeIDs, builtIn: builtIn)
        let uci = u.upsert!
        XCTAssertNotEqual(uci.id, builtInConfig.id)
        XCTAssertEqual(uci.name, "AllScan UCI150")
        XCTAssertEqual(uci.hardwareProfileID, HardwareProfileRegistry.uci150ID)
        XCTAssertEqual(uci.serial, .uci150)
        XCTAssertEqual(u.select, uci.id)
        XCTAssertEqual(u.madeIDs, [builtInConfig.id, uci.id])
        // Going back to built-in updates the first one, not a third.
        let again = SoundStep.apply(
            .builtIn, setups: [builtInConfig, uci], madeIDs: u.madeIDs, builtIn: builtIn)
        XCTAssertEqual(again.upsert?.id, builtInConfig.id)
        XCTAssertEqual(again.madeIDs, u.madeIDs)
    }

    func testBuiltInTurnsFullDuplexOff() {
        let up = SoundStep.apply(.builtIn, setups: [], madeIDs: [], builtIn: builtIn).upsert!
        XCTAssertEqual(up.fullDuplex, false)
        XCTAssertEqual(up.inputDevice, "MacBook Pro Microphone")
        XCTAssertEqual(up.outputDevice, "MacBook Pro Speakers")
    }

    func testBluetoothButtonCopiesToNewConfig() {
        var old = userConfig()
        old.bluetoothPTT = BluetoothPTTSpec(deviceID: "inrico-b02ptt", preferredName: "B02PTT-1")
        let plan = SoundStep.apply(
            .builtIn, setups: [old], madeIDs: [], builtIn: builtIn, selected: old)
        XCTAssertEqual(plan.upsert?.bluetoothPTT, old.bluetoothPTT)
        // Only one config is live at a time, so the old one keeps its button.
        XCTAssertEqual(old.bluetoothPTT?.deviceID, "inrico-b02ptt")
        XCTAssertEqual(plan.upsert?.bluetoothPTT?.deviceID, "inrico-b02ptt")
        // The UCI150 keys by serial, so the button does not come along.
        let uci = SoundStep.apply(
            .uci150(input: "U", output: "U"), setups: [old], madeIDs: [],
            builtIn: builtIn, selected: old)
        XCTAssertNil(uci.upsert?.bluetoothPTT)
    }

    func testHeadsetPicksSameNamedSpeaker() {
        let out = AudioDevicePairing.matchingOutput(
            forInput: "Jabra Link 390", in: ["MacBook Pro Speakers", "Jabra Link 390"])
        XCTAssertEqual(out, "Jabra Link 390")
        let plan = SoundStep.apply(
            .headset(input: "Jabra Link 390", output: out ?? ""),
            setups: [], madeIDs: [], builtIn: builtIn)
        XCTAssertEqual(plan.upsert?.name, "Jabra Link 390")
        XCTAssertEqual(plan.upsert?.outputDevice, "Jabra Link 390")
        XCTAssertEqual(plan.upsert?.hardwareProfileID, HardwareProfileRegistry.headsetID)
    }

    func testTestToneRefusedDuringACallForEveryChoice() {
        for c in allChoices {
            XCTAssertFalse(TestToneGuard.allows(choice: c, callActive: true), "\(c)")
        }
    }

    func testTestToneOnlyForBuiltInAndHeadset() {
        XCTAssertTrue(TestToneGuard.allows(choice: .builtIn, callActive: false))
        XCTAssertTrue(TestToneGuard.allows(choice: .headset(input: "H", output: "H"), callActive: false))
        XCTAssertFalse(TestToneGuard.allows(choice: .uci150(input: "U", output: "U"), callActive: false))
        XCTAssertFalse(TestToneGuard.allows(choice: .keep(configID: "x"), callActive: false))
        for c in allChoices {
            XCTAssertEqual(c.offersTestTone, TestToneGuard.allows(choice: c, callActive: false))
        }
    }

    private var allChoices: [SoundChoice] {
        [.builtIn, .headset(input: "H", output: "H"), .uci150(input: "U", output: "U"),
         .keep(configID: "x")]
    }

    func testIncompleteHeadsetIsNeverSaved() {
        XCTAssertFalse(SoundChoice.headset(input: "", output: "").isComplete)
        XCTAssertFalse(SoundChoice.headset(input: "M", output: "").isComplete)
        XCTAssertFalse(SoundChoice.headset(input: "", output: "S").isComplete)
        XCTAssertTrue(SoundChoice.headset(input: "M", output: "S").isComplete)
        let plan = SoundStep.apply(
            .headset(input: "", output: ""), setups: [], madeIDs: [], builtIn: builtIn)
        XCTAssertNil(plan.upsert)
        XCTAssertFalse(plan.makeLaunch)
        XCTAssertEqual(plan.select, SystemDefaultSetup.id)
        let u = userConfig()
        let kept = SoundStep.apply(
            .headset(input: "", output: ""), setups: [u], madeIDs: [], builtIn: builtIn, selected: u)
        XCTAssertEqual(kept.select, u.id)
    }

    func testUCI150ProductURL() {
        XCTAssertEqual(AboutLinks.uci150ProductURL.host, "allscan.info")
    }

    func testNoTestToneForAHeadsetSpeakerThatLooksLikeARadioInterface() {
        let radio = SoundChoice.headset(input: "USB Audio Device", output: "USB Audio Device")
        XCTAssertFalse(radio.offersTestTone)
        XCTAssertTrue(radio.headsetOutputLooksLikeRadio)
        XCTAssertFalse(TestToneGuard.allows(choice: radio, callActive: false))
        XCTAssertTrue(radio.isComplete, "the device stays pickable and savable")
        let plain = SoundChoice.headset(input: "Jabra", output: "Jabra")
        XCTAssertTrue(TestToneGuard.allows(choice: plain, callActive: false))
        XCTAssertFalse(plain.headsetOutputLooksLikeRadio)
    }

    func testUnchangedChoiceReadBackFromAMadeConfigNeedsNoSave() {
        let made = Setup(
            id: "m", name: SoundStep.uci150Name, hardwareProfileID: HardwareProfileRegistry.uci150ID,
            inputDevice: "USB Audio Device", outputDevice: "USB Audio Device", serial: .uci150)
        let choice = SoundChoice.uci150(input: "USB Audio Device", output: "USB Audio Device")
        XCTAssertTrue(
            SoundStep.isUnchanged(choice: choice, opened: choice, selected: made, madeIDs: ["m"]))
        XCTAssertFalse(
            SoundStep.isUnchanged(
                choice: choice, opened: .builtIn, selected: made, madeIDs: ["m"]))
        XCTAssertFalse(
            SoundStep.isUnchanged(choice: choice, opened: choice, selected: made, madeIDs: []),
            "a config the person made is not the wizard's to skip")
        XCTAssertFalse(
            SoundStep.isUnchanged(choice: .builtIn, opened: .builtIn, selected: nil, madeIDs: []),
            "a new user's default still saves")
    }

    func testPlanThatWritesWhatIsStoredChangesNothing() {
        let config = Setup(
            id: "m", name: "Jabra", hardwareProfileID: HardwareProfileRegistry.headsetID,
            inputDevice: "Jabra", outputDevice: "Jabra")
        let plan = SoundStep.apply(
            .headset(input: "Jabra", output: "Jabra"), setups: [config], madeIDs: ["m"],
            builtIn: FakeBuiltIn(), selected: config)
        XCTAssertTrue(plan.changesNothing(stored: [config], selectedID: "m"))
        XCTAssertFalse(plan.changesNothing(stored: [config], selectedID: "other"))
        XCTAssertFalse(plan.changesNothing(stored: [], selectedID: "m"))
    }
}
