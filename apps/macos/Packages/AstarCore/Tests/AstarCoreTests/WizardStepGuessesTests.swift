// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarCore

private struct Devices: BuiltInAudioDevices {
    var builtInInput: String?
    var builtInOutput: String?
}

final class WizardStepGuessesTests: XCTestCase {
    private let mac = Devices(
        builtInInput: "MacBook Pro Microphone", builtInOutput: "MacBook Pro Speakers")

    func testUCI150WithAnEmptyNameIsIncomplete() {
        XCTAssertFalse(SoundChoice.uci150(input: "", output: "U").isComplete)
        XCTAssertFalse(SoundChoice.uci150(input: "U", output: "").isComplete)
        XCTAssertTrue(SoundChoice.uci150(input: "U", output: "U").isComplete)
        XCTAssertTrue(SoundChoice.builtIn.isComplete)
        XCTAssertTrue(SoundChoice.keep(configID: "x").isComplete)
    }

    func testUCI150GuessPrefersUSBAudioDeviceAndPairsTheSpeaker() {
        let guess = SoundStep.uci150Guess(
            inputs: ["MacBook Pro Microphone", "USB Audio Device"],
            outputs: ["MacBook Pro Speakers", "USB Audio Device"])
        XCTAssertEqual(guess, .uci150(input: "USB Audio Device", output: "USB Audio Device"))
    }

    func testUCI150GuessFallsBackToARadioLookingName() {
        let guess = SoundStep.uci150Guess(
            inputs: ["Jabra", "USB PnP Sound Device"], outputs: ["Jabra", "USB PnP Sound Device"])
        XCTAssertEqual(
            guess, .uci150(input: "USB PnP Sound Device", output: "USB PnP Sound Device"))
    }

    func testUCI150GuessLeavesUnknownNamesEmpty() {
        let guess = SoundStep.uci150Guess(inputs: ["Jabra"], outputs: ["Jabra"])
        XCTAssertEqual(guess, .uci150(input: "", output: ""))
        XCTAssertFalse(guess.isComplete)
    }

    func testHeadsetGuessSkipsTheMacAndRadioInterfaces() {
        let guess = SoundStep.headsetGuess(
            inputs: ["MacBook Pro Microphone", "USB Audio Device", "Jabra Evolve2 65"],
            outputs: ["MacBook Pro Speakers", "USB Audio Device", "Jabra Evolve2 65"],
            builtIn: mac)
        XCTAssertEqual(guess, .headset(input: "Jabra Evolve2 65", output: "Jabra Evolve2 65"))
    }

    func testHeadsetGuessIsEmptyWithNothingSuitable() {
        let guess = SoundStep.headsetGuess(
            inputs: ["MacBook Pro Microphone", "USB Audio Device"],
            outputs: ["MacBook Pro Speakers"], builtIn: mac)
        XCTAssertEqual(guess, .headset(input: "", output: ""))
    }

    func testHeadsetGuessWithoutAMatchingSpeakerLeavesItForThePerson() {
        let guess = SoundStep.headsetGuess(
            inputs: ["Yeti"], outputs: ["Mac mini Speakers"],
            builtIn: Devices(builtInInput: nil, builtInOutput: "Mac mini Speakers"))
        XCTAssertEqual(guess, .headset(input: "Yeti", output: ""))
        XCTAssertFalse(guess.isComplete)
    }

    func testSoundSummaries() {
        XCTAssertEqual(
            SoundStep.savedSummary(.builtIn, keptName: nil), "This Mac’s microphone and speakers.")
        XCTAssertEqual(
            SoundStep.savedSummary(.headset(input: "Jabra", output: "Jabra"), keptName: nil),
            "Headset: Jabra.")
        XCTAssertEqual(
            SoundStep.savedSummary(.uci150(input: "U", output: "U"), keptName: nil),
            "AllScan UCI150.")
        XCTAssertEqual(
            SoundStep.savedSummary(.keep(configID: "x"), keptName: "Desk"),
            "Kept “Desk” as it was.")
    }

    func testPushToTalkSummaries() {
        XCTAssertEqual(
            PushToTalkStep.savedSummary(mode: .uci150Indicator, buttonName: nil),
            "The button on the UCI150’s microphone.")
        XCTAssertEqual(
            PushToTalkStep.savedSummary(mode: .ownSerialLine("Custom serial"), buttonName: nil),
            "Custom serial, as it was.")
        XCTAssertEqual(
            PushToTalkStep.savedSummary(
                mode: .choose(bluetoothAllowed: true), buttonName: "B02PTT"),
            "B02PTT, and the on-screen button and Space.")
        XCTAssertEqual(
            PushToTalkStep.savedSummary(mode: .choose(bluetoothAllowed: true), buttonName: nil),
            "The on-screen button and Space.")
        // System Default can hold no button, whatever was picked.
        XCTAssertEqual(
            PushToTalkStep.savedSummary(
                mode: .choose(bluetoothAllowed: false), buttonName: "B02PTT"),
            "The on-screen button and Space.")
    }
}
