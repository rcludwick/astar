// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//
// hid-button-probe.swift — a listen-only probe of what a Bluetooth PTT
// button sends over its classic (HID) link, when macOS holds that link
// instead of Bluetooth LE. It answers: do the extra keys (and the PTT key)
// arrive as HID input, as media remote commands, or as volume changes?
//
// It links nothing from astar, never constructs a Station and never opens
// Bluetooth LE, so it cannot key anything and cannot take the button's LE
// link. It watches three places and timestamps everything:
//
//   1. HID: every HID device macOS lists (name, IDs, transport, usage), and
//      every input value from devices whose name contains the filter. The
//      devices are opened without seizing them, so macOS still gets every
//      event. macOS asks for Input Monitoring permission for the terminal.
//   2. Now Playing: remote commands routed to the "now playing" app. The
//      probe plays silence and publishes a title to become that app.
//   3. Volume: the default output device's volume and mute.
//
// Run it by hand only, from Terminal.app, with the button Connected in System
// Settings > Bluetooth and nothing else holding its LE link (quit astar):
//   IAX_BLE_TESTS=1 swift Tools/hid-button-probe.swift [name-filter]
// The filter is a case-insensitive substring of the HID product name
// (default "ptt"). Stop it with Ctrl-C.
//
// IAX_HID_SEIZE=<exact product name> (e.g. PTT-M600) opens only that device,
// seized: macOS gets none of its keys while the probe runs, so the volume and
// Now Playing lines should stay silent while the HID lines still log. Quitting
// the probe hands the device back.

import AVFoundation
import AppKit
import CoreAudio
import Foundation
import IOKit.hid
import MediaPlayer

guard ProcessInfo.processInfo.environment["IAX_BLE_TESTS"] == "1" else {
    FileHandle.standardError.write(
        Data("hid-button-probe: hardware check; set IAX_BLE_TESTS=1 to run it.\n".utf8))
    exit(2)
}

let filter = (CommandLine.arguments.dropFirst().first ?? "ptt").lowercased()
let seizeName = ProcessInfo.processInfo.environment["IAX_HID_SEIZE"].flatMap { $0.isEmpty ? nil : $0 }
let started = Date()

func log(_ line: String) {
    print(String(format: "%9.3f  ", Date().timeIntervalSince(started)) + line)
    fflush(stdout)
}

// MARK: 1. HID

func prop(_ device: IOHIDDevice, _ key: String) -> Any? {
    IOHIDDeviceGetProperty(device, key as CFString)
}

func describe(_ device: IOHIDDevice) -> String {
    let name = prop(device, kIOHIDProductKey) as? String ?? "?"
    let vendor = prop(device, kIOHIDVendorIDKey) as? Int ?? -1
    let product = prop(device, kIOHIDProductIDKey) as? Int ?? -1
    let transport = prop(device, kIOHIDTransportKey) as? String ?? "?"
    let page = prop(device, kIOHIDPrimaryUsagePageKey) as? Int ?? -1
    let usage = prop(device, kIOHIDPrimaryUsageKey) as? Int ?? -1
    return String(
        format: "\"%@\" vendor 0x%04X product 0x%04X transport %@ usage %d/%d",
        name, vendor, product, transport, page, usage)
}

/// Names for the usages a button like this is likely to send.
func usageName(page: UInt32, usage: UInt32) -> String {
    switch (page, usage) {
    case (0x0C, 0xB5): return "consumer: next track"
    case (0x0C, 0xB6): return "consumer: previous track"
    case (0x0C, 0xB7): return "consumer: stop"
    case (0x0C, 0xCD): return "consumer: play/pause"
    case (0x0C, 0xB0): return "consumer: play"
    case (0x0C, 0xB1): return "consumer: pause"
    case (0x0C, 0xE2): return "consumer: mute"
    case (0x0C, 0xE9): return "consumer: volume up"
    case (0x0C, 0xEA): return "consumer: volume down"
    case (0x0C, 0x30): return "consumer: power"
    case (0x07, _): return String(format: "keyboard: key 0x%02X", usage)
    case (0x09, _): return "button \(usage)"
    default: return String(format: "page 0x%02X usage 0x%02X", page, usage)
    }
}

let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
var watched = Set<String>()

func watchHID() {
    // Consumer-control devices only (usage page 0x0C, usage 1): media
    // remotes like the M600. Matching keyboards too would need Input
    // Monitoring for every keyboard, and fails the open without it.
    var matching: [String: Any] = [
        kIOHIDDeviceUsagePageKey as String: 0x0C, kIOHIDDeviceUsageKey as String: 0x01,
    ]
    // Seizing: only the one named device, never a keyboard or a headset.
    if let seizeName { matching[kIOHIDProductKey as String] = seizeName }
    IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
    IOHIDManagerRegisterDeviceMatchingCallback(
        manager,
        { _, _, _, device in
            let text = describe(device)
            let name = (prop(device, kIOHIDProductKey) as? String ?? "").lowercased()
            let mark = name.contains(filter) ? "  <- matches \"\(filter)\"" : ""
            log("HID: device \(text)\(mark)")
        }, nil)
    IOHIDManagerRegisterDeviceRemovalCallback(
        manager, { _, _, _, device in log("HID: removed \(describe(device))") }, nil)
    IOHIDManagerRegisterInputValueCallback(
        manager,
        { _, _, _, value in
            let element = IOHIDValueGetElement(value)
            let device = IOHIDElementGetDevice(element)
            let name = (prop(device, kIOHIDProductKey) as? String ?? "")
            guard name.lowercased().contains(filter) else { return }
            let page = IOHIDElementGetUsagePage(element)
            let usage = IOHIDElementGetUsage(element)
            // Skip the keyboard page's rollover/reserved noise.
            if page == 0x07 && (usage < 0x04 || usage > 0xE7) { return }
            let int = IOHIDValueGetIntegerValue(value)
            log("HID: \"\(name)\" \(usageName(page: page, usage: usage)) = \(int)")
        }, nil)
    // Raw input reports, before macOS decodes them into usages: two keys
    // that decode alike (or not at all) may still send different bytes.
    IOHIDManagerRegisterInputReportCallback(
        manager,
        { _, _, sender, _, reportID, report, length in
            guard let sender else { return }
            let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
            let name = prop(device, kIOHIDProductKey) as? String ?? ""
            guard name.lowercased().contains(filter) else { return }
            let bytes = (0..<length).map { String(format: "%02X", report[$0]) }.joined(separator: " ")
            log("HID raw: \"\(name)\" report \(reportID): [\(bytes)]")
        }, nil)
    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    let options = seizeName == nil ? kIOHIDOptionsTypeNone : kIOHIDOptionsTypeSeizeDevice
    let result = IOHIDManagerOpen(manager, IOOptionBits(options))
    if result == kIOReturnNotPermitted {
        log("HID: Input Monitoring permission refused for this terminal. Allow it in"
            + " System Settings > Privacy & Security > Input Monitoring, then run again.")
    } else if result != kIOReturnSuccess {
        log(String(format: "HID: IOHIDManagerOpen returned 0x%08X", result))
    } else {
        log("HID: listening (devices named like \"\(filter)\" are logged in full)"
            + (seizeName.map { "; SEIZING \"\($0)\"" } ?? ""))
    }
}

// MARK: 2. Now Playing

let engine = AVAudioEngine()
let player = AVAudioPlayerNode()

func startSilence() {
    let format = engine.outputNode.inputFormat(forBus: 0)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800) else { return }
    buffer.frameLength = buffer.frameCapacity  // zero-filled: silence
    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: format)
    do {
        try engine.start()
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        player.play()
        log("NowPlaying: playing silence on the default output")
    } catch {
        log("NowPlaying: could not start silence: \(error.localizedDescription)")
    }
}

func watchRemoteCommands() {
    let center = MPRemoteCommandCenter.shared()
    let commands: [(String, MPRemoteCommand)] = [
        ("play", center.playCommand), ("pause", center.pauseCommand),
        ("togglePlayPause", center.togglePlayPauseCommand), ("stop", center.stopCommand),
        ("nextTrack", center.nextTrackCommand), ("previousTrack", center.previousTrackCommand),
        ("skipForward", center.skipForwardCommand), ("skipBackward", center.skipBackwardCommand),
        ("seekForward", center.seekForwardCommand), ("seekBackward", center.seekBackwardCommand),
    ]
    for (name, command) in commands {
        command.isEnabled = true
        command.addTarget { event in
            var detail = ""
            if let seek = event as? MPSeekCommandEvent {
                detail = seek.type == .beginSeeking ? " (begin)" : " (end)"
            }
            log("NowPlaying: \(name)\(detail)")
            return .success
        }
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = [
        MPMediaItemPropertyTitle: "astar HID button probe",
        MPNowPlayingInfoPropertyPlaybackRate: 1.0,
    ]
    MPNowPlayingInfoCenter.default().playbackState = .playing
    log("NowPlaying: listening for remote commands")
}

// MARK: 3. Volume

func defaultOutputDevice() -> AudioObjectID {
    var id = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
    return id
}

func readVolume(_ id: AudioObjectID) -> String {
    var value = Float32(0)
    var size = UInt32(MemoryLayout<Float32>.size)
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else {
        return "n/a"
    }
    return String(format: "%.3f", value)
}

func watchVolume() {
    let device = defaultOutputDevice()
    log("Volume: default output volume \(readVolume(device))")
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    AudioObjectAddPropertyListenerBlock(device, &address, .main) { _, _ in
        log("Volume: changed to \(readVolume(device))")
    }
}

// MARK: Run

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
watchHID()
startSilence()
watchRemoteCommands()
watchVolume()
signal(SIGINT) { _ in
    print("\nstopped")
    exit(0)
}
log("ready: press PTT three times, then each extra key three times, ~5 s apart")
app.run()
