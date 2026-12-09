// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//
// ble-media-keys-probe.swift — a listen-only probe of what a paired Bluetooth
// PTT button's extra keys look like to a Mac app, to decide how astar could
// use them for volume, mic gain or the next starred repeater.
//
// It links nothing from astar and never constructs a Station, so it cannot
// key anything, and it writes nothing to the device. It watches three places
// at once and timestamps everything it sees:
//
//   1. LE: the button service (FFE0) on a unit the system already holds, the
//      same lookup astar's CoreBluetoothCentral makes, plus a scan. It
//      subscribes to FFE1 (the CCCD enable is the only write) and prints the
//      PTT bytes.
//   2. Now Playing: play, pause, toggle, next, previous, skip and seek
//      commands that macOS routes to the "now playing" app. The probe makes
//      itself that app by playing silence and publishing a now-playing title.
//   3. Volume: the default output device's volume and mute, which a headset's
//      volume keys often change directly without telling any app.
//
// Run it by hand only, from Terminal.app, with the button paired in System
// Settings > Bluetooth, never from CI or an agent:
//   IAX_BLE_TESTS=1 swift Tools/ble-media-keys-probe.swift [name-filter]
// The filter is a case-insensitive substring of the LE name (default
// "ptt-m600"). Stop it with Ctrl-C.

import AVFoundation
import AppKit
import CoreAudio
import CoreBluetooth
import Foundation
import MediaPlayer

guard ProcessInfo.processInfo.environment["IAX_BLE_TESTS"] == "1" else {
    FileHandle.standardError.write(
        Data("ble-media-keys-probe: hardware check; set IAX_BLE_TESTS=1 to run it.\n".utf8))
    exit(2)
}

let filter = (CommandLine.arguments.dropFirst().first ?? "ptt-m600").lowercased()
let started = Date()

func log(_ line: String) {
    print(String(format: "%9.3f  ", Date().timeIntervalSince(started)) + line)
    fflush(stdout)
}

func hex(_ data: Data?) -> String {
    guard let data, !data.isEmpty else { return "(empty)" }
    return data.map { String(format: "%02X", $0) }.joined(separator: " ")
}

// MARK: 1. LE

let buttonService = CBUUID(string: "FFE0")
let buttonCharacteristic = CBUUID(string: "FFE1")

final class LEWatch: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?

    func begin() {
        central = CBCentralManager(
            delegate: self, queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        log("LE: adapter state \(central.state.rawValue) (5 is poweredOn)")
        if central.state == .unauthorized {
            log("LE: Bluetooth permission refused; run from Terminal.app or allow it in"
                + " System Settings > Privacy & Security > Bluetooth.")
            return
        }
        guard central.state == .poweredOn else { return }
        let held = central.retrieveConnectedPeripherals(withServices: [buttonService])
        log("LE: units the system already holds with FFE0: "
            + (held.isEmpty ? "none" : held.map { "\($0.name ?? "?")" }.joined(separator: ", ")))
        if let p = held.first(where: { ($0.name ?? "").lowercased().contains(filter) }) {
            log("LE: using the system-held \"\(p.name ?? "?")\"; connecting")
            connect(p)
            return
        }
        central.scanForPeripherals(withServices: nil, options: nil)
        log("LE: scanning for a name containing \"\(filter)\"")
    }

    func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi RSSI: NSNumber
    ) {
        let name = peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String
        guard self.peripheral == nil, let name, name.lowercased().contains(filter) else { return }
        log("LE: advertiser \"\(name)\" RSSI \(RSSI); connecting")
        central.stopScan()
        connect(peripheral)
    }

    private func connect(_ target: CBPeripheral) {
        peripheral = target
        target.delegate = self
        central?.connect(target, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        log("LE: connected; discovering FFE0")
        peripheral.discoverServices([buttonService])
    }

    func centralManager(
        _ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?
    ) {
        log("LE: connect failed: \(error?.localizedDescription ?? "no error")")
        self.peripheral = nil
        central.scanForPeripherals(withServices: nil, options: nil)
    }

    func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        log("LE: disconnected: \(error?.localizedDescription ?? "no error"); reconnecting")
        central.connect(peripheral, options: nil)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for service in peripheral.services ?? [] where service.uuid == buttonService {
            peripheral.discoverCharacteristics([buttonCharacteristic], for: service)
        }
        if peripheral.services?.contains(where: { $0.uuid == buttonService }) != true {
            log("LE: no FFE0 service on this unit")
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        for c in service.characteristics ?? [] where c.uuid == buttonCharacteristic {
            peripheral.setNotifyValue(true, for: c)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?
    ) {
        log("LE: subscribed to FFE1: \(characteristic.isNotifying)"
            + (error.map { ", error \($0.localizedDescription)" } ?? ""))
    }

    func peripheral(
        _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        log("LE: notify FFE1 [\(hex(characteristic.value))]")
    }
}

// MARK: 2. Now Playing

/// Silence on the default output, so macOS treats this process as the app
/// that is playing and routes remote commands to it.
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
        ("play", center.playCommand),
        ("pause", center.pauseCommand),
        ("togglePlayPause", center.togglePlayPauseCommand),
        ("stop", center.stopCommand),
        ("nextTrack", center.nextTrackCommand),
        ("previousTrack", center.previousTrackCommand),
        ("skipForward", center.skipForwardCommand),
        ("skipBackward", center.skipBackwardCommand),
        ("seekForward", center.seekForwardCommand),
        ("seekBackward", center.seekBackwardCommand),
        ("changePlaybackPosition", center.changePlaybackPositionCommand),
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
        MPMediaItemPropertyTitle: "astar media-keys probe",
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

func deviceName(_ id: AudioObjectID) -> String {
    var name: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioObjectPropertyName,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr,
        let name
    else { return "?" }
    return name.takeRetainedValue() as String
}

func readFloat(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Float32? {
    var value = Float32(0)
    var size = UInt32(MemoryLayout<Float32>.size)
    var address = AudioObjectPropertyAddress(
        mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else {
        return nil
    }
    return value
}

func readMute(_ id: AudioObjectID) -> UInt32? {
    var value = UInt32(0)
    var size = UInt32(MemoryLayout<UInt32>.size)
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else {
        return nil
    }
    return value
}

func watchVolume() {
    let device = defaultOutputDevice()
    let volume = kAudioHardwareServiceDeviceProperty_VirtualMainVolume
    let describe = {
        let v = readFloat(device, volume).map { String(format: "%.3f", $0) } ?? "n/a"
        let m = readMute(device).map { $0 == 0 ? "off" : "on" } ?? "n/a"
        return "volume \(v), mute \(m)"
    }
    log("Volume: default output \"\(deviceName(device))\": \(describe())")
    for selector in [volume, kAudioDevicePropertyMute] {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(device, &address, .main) { _, _ in
            log("Volume: changed: \(describe())")
        }
    }
    var defaultAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    AudioObjectAddPropertyListenerBlock(
        AudioObjectID(kAudioObjectSystemObject), &defaultAddress, .main
    ) { _, _ in
        log("Volume: default output changed to \"\(deviceName(defaultOutputDevice()))\""
            + " (volume changes on the new device are not watched; restart the probe)")
    }
}

// MARK: Run

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let le = LEWatch()
le.begin()
startSilence()
watchRemoteCommands()
watchVolume()
signal(SIGINT) { _ in
    print("\nstopped")
    exit(0)
}
log("ready: press PTT three times, then each extra key three times, ~5 s apart")
app.run()
