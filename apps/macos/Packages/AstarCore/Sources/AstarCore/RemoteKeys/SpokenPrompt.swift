// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation

#if os(macOS)
    import AVFoundation
    import CoreAudio
    import os
#endif

/// Speaks a short phrase, such as the name of the favorite a remote just
/// picked. A new call cuts off the one still playing.
public protocol SpokenPrompt: AnyObject {
    func speak(_ text: String)
}

#if !os(macOS)
    /// The iPhone has no per-device output choice and no remote keys yet, so a
    /// prompt says nothing there. The Mac's speaker, below, picks a device
    /// through CoreAudio's HAL, which iOS lacks.
    public final class OutputDeviceSpeaker: SpokenPrompt {
        public init(outputDeviceUID: @escaping () -> String?) {}
        public func speak(_ text: String) {}
        public static func uid(forOutputNamed name: String?) -> String? { nil }
    }
#endif

#if os(macOS)
    /// Speaks on astar's own output device through a private `AVAudioEngine`.
    ///
    /// This engine is separate from the station's audio: nothing here touches the
    /// transmit path or the receive audio, so a prompt is never sent over the air.
    /// With no device UID (or one that no longer resolves) it uses the system
    /// default output.
    public final class OutputDeviceSpeaker: SpokenPrompt {
        private static let logger = Logger(subsystem: "com.aj7hr.astar", category: "remote-keys")

        private let outputDeviceUID: () -> String?
        private let queue = DispatchQueue(label: "astar.spoken-prompt")
        private let synthesizer = AVSpeechSynthesizer()
        private let engine = AVAudioEngine()
        private let player = AVAudioPlayerNode()
        private var generation = 0
        private var converter: AVAudioConverter?
        private var converterSource: AVAudioFormat?
        private var converterTarget: AVAudioFormat?
        private var appliedDevice: AudioDeviceID?
        private var connectedFormat: AVAudioFormat?

        public init(outputDeviceUID: @escaping () -> String?) {
            self.outputDeviceUID = outputDeviceUID
            engine.attach(player)
        }

        public func speak(_ text: String) {
            queue.async { [weak self] in self?.speakLocked(text) }
        }

        private func speakLocked(_ text: String) {
            generation += 1
            let mine = generation
            synthesizer.stopSpeaking(at: .immediate)
            player.stop()
            converter = nil
            guard !text.isEmpty else { return }

            let utterance = AVSpeechUtterance(string: text)
            synthesizer.write(utterance) { [weak self] buffer in
                guard let self, let pcm = buffer as? AVAudioPCMBuffer else { return }
                self.queue.async { self.play(pcm, generation: mine) }
            }
        }

        /// The synthesizer ends an utterance with an empty buffer; that one drains
        /// the converter so the last syllable is not clipped.
        private func play(_ source: AVAudioPCMBuffer, generation mine: Int) {
            guard mine == generation else { return }
            let isFinal = source.frameLength == 0
            if isFinal && converter == nil { return }
            guard prepare() else { return }
            let outFormat = engine.outputNode.inputFormat(forBus: 0)
            if source.format == outFormat {
                if !isFinal { schedule(source) }
                return
            }
            if let converted = convert(source, to: outFormat, final: isFinal) {
                schedule(converted)
            }
        }

        private func schedule(_ buffer: AVAudioPCMBuffer) {
            player.scheduleBuffer(buffer, completionHandler: nil)
            if !player.isPlaying { player.play() }
        }

        /// Point the engine at the chosen device and start it. A device change
        /// stops the engine first and reconnects the player at the new format.
        private func prepare() -> Bool {
            var wanted: AudioDeviceID?
            if let uid = outputDeviceUID() {
                wanted = Self.deviceID(forUID: uid)
                if wanted == nil {
                    Self.logger.error(
                        "output device \(uid, privacy: .public) not found, using default")
                }
            }
            // No (or unknown) UID means the system default output, applied
            // explicitly so a unit that was on another device returns to it.
            if wanted == nil { wanted = Self.defaultOutputDevice() }
            if wanted != appliedDevice, let unit = engine.outputNode.audioUnit {
                player.stop()
                engine.stop()
                if var device = wanted {
                    let status = AudioUnitSetProperty(
                        unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                        &device, UInt32(MemoryLayout<AudioDeviceID>.size))
                    if status != noErr {
                        Self.logger.error("set output device failed (\(status))")
                        wanted = nil
                    }
                }
                appliedDevice = wanted
                connectedFormat = nil
                converter = nil
            }
            let outFormat = engine.outputNode.inputFormat(forBus: 0)
            if connectedFormat != outFormat {
                player.stop()
                engine.disconnectNodeOutput(player)
                engine.connect(player, to: engine.mainMixerNode, format: outFormat)
                connectedFormat = outFormat
                converter = nil
            }
            if !engine.isRunning {
                do { try engine.start() } catch {
                    Self.logger.error(
                        "engine start failed: \(error.localizedDescription, privacy: .public)")
                    return false
                }
            }
            return true
        }

        private func convert(_ source: AVAudioPCMBuffer, to format: AVAudioFormat, final: Bool)
            -> AVAudioPCMBuffer?
        {
            if converter == nil
                || (!final && (converterSource != source.format || converterTarget != format))
            {
                converter = AVAudioConverter(from: source.format, to: format)
                converterSource = source.format
                converterTarget = format
                if converter == nil {
                    Self.logger.error("cannot convert speech to the output format")
                }
            }
            guard let converter else { return nil }
            let ratio = format.sampleRate / source.format.sampleRate
            let capacity = AVAudioFrameCount(Double(source.frameLength) * ratio) + 1024
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
                return nil
            }
            var supplied = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if final {
                    status.pointee = .endOfStream
                    return nil
                }
                if supplied {
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return source
            }
            if final { self.converter = nil }
            if let error {
                Self.logger.error(
                    "conversion failed: \(error.localizedDescription, privacy: .public)")
                return nil
            }
            return out.frameLength > 0 ? out : nil
        }

        static func defaultOutputDevice() -> AudioDeviceID? {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            var device = AudioDeviceID(kAudioObjectUnknown)
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            let status = AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
            return status == noErr && device != kAudioObjectUnknown ? device : nil
        }

        /// The CoreAudio UID of the first output device named `name`, the same
        /// first-match rule the engine and the readiness probe use. Nil for a nil
        /// name (the system default) or a device that is not there now.
        public static func uid(forOutputNamed name: String?) -> String? {
            guard let name else { return nil }
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            let system = AudioObjectID(kAudioObjectSystemObject)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else {
                return nil
            }
            var ids = [AudioDeviceID](
                repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
            guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else {
                return nil
            }
            guard
                let device = ids.first(where: {
                    stringProperty($0, kAudioObjectPropertyName) == name && hasOutputStreams($0)
                })
            else { return nil }
            return stringProperty(device, kAudioDevicePropertyDeviceUID)
        }

        private static func stringProperty(
            _ id: AudioObjectID, _ selector: AudioObjectPropertySelector
        ) -> String? {
            var address = AudioObjectPropertyAddress(
                mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            // CoreAudio hands back a retained CFString; read it into an
            // `Unmanaged` slot and take the +1 here.
            var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var value: Unmanaged<CFString>?
            guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr,
                let value
            else { return nil }
            return value.takeRetainedValue() as String
        }

        private static func hasOutputStreams(_ id: AudioObjectID) -> Bool {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
        }

        static func deviceID(forUID uid: String) -> AudioDeviceID? {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            var device = AudioDeviceID(kAudioObjectUnknown)
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            var cfUID = uid as CFString
            let status = withUnsafeMutablePointer(to: &cfUID) { qualifier in
                AudioObjectGetPropertyData(
                    AudioObjectID(kAudioObjectSystemObject), &address,
                    UInt32(MemoryLayout<CFString>.size), qualifier, &size, &device)
            }
            return status == noErr && device != kAudioObjectUnknown ? device : nil
        }
    }
#endif
