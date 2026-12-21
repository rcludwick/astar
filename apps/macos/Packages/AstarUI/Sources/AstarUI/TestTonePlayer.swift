// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AVFoundation
    import AstarCore
    import AudioToolbox
    import CoreAudio
    import Foundation

    /// Plays a short, quiet tone on one output so a person can hear that the
    /// speakers they picked work.
    ///
    /// It plays through the Mac's own audio output only, when a person presses
    /// a button, and never during a call: `isCallActive` is asked on every
    /// press and a live call refuses. It has no connection to the microphone
    /// or the transmit path, since it owns its own `AVAudioEngine`.
    @MainActor
    final class TestTonePlayer {
        /// Whether this platform can play the tone.
        static let canPlay = true

        static let duration: TimeInterval = 0.6
        static let frequency: Double = 440
        static let amplitude: Float = 0.12

        private let isCallActive: () -> Bool
        private var engine: AVAudioEngine?

        init(isCallActive: @escaping () -> Bool) {
            self.isCallActive = isCallActive
        }

        /// Plays the tone on the output named `outputName` (nil or unknown
        /// names play on the system default). Returns false when it refused
        /// (a call is in progress, or `choice` is not one the tone may play
        /// for, see `TestToneGuard`), or the engine would not start, or the
        /// chosen speakers could not be selected.
        @discardableResult
        func play(choice: SoundChoice, outputName: String?) -> Bool {
            guard TestToneGuard.allows(choice: choice, callActive: isCallActive()) else {
                return false
            }
            stop()
            let engine = AVAudioEngine()
            if let outputName, let id = Self.outputDeviceID(named: outputName),
                let unit = engine.outputNode.audioUnit
            {
                var device = id
                let status = AudioUnitSetProperty(
                    unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                    &device, UInt32(MemoryLayout<AudioDeviceID>.size))
                // Never play on the wrong speakers and let the person think
                // their pick works.
                guard status == noErr else {
                    engine.stop()
                    return false
                }
            }
            let format = engine.outputNode.inputFormat(forBus: 0)
            guard format.sampleRate > 0,
                let buffer = Self.toneBuffer(format: format)
            else { return false }
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            do { try engine.start() } catch { return false }
            self.engine = engine
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in
                    if self?.engine === engine { self?.stop() }
                }
            }
            player.play()
            return true
        }

        func stop() {
            engine?.stop()
            engine = nil
        }

        /// A sine with a short fade at each end, so it does not click.
        private static func toneBuffer(format: AVAudioFormat) -> AVAudioPCMBuffer? {
            let frames = AVAudioFrameCount(duration * format.sampleRate)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
                let channels = buffer.floatChannelData
            else { return nil }
            buffer.frameLength = frames
            let fade = Int(0.03 * format.sampleRate)
            for n in 0..<Int(frames) {
                let edge = min(n, Int(frames) - 1 - n)
                let envelope = Float(min(1, Double(edge) / Double(max(fade, 1))))
                let v =
                    amplitude * envelope
                    * Float(sin(2 * .pi * frequency * Double(n) / format.sampleRate))
                for c in 0..<Int(format.channelCount) { channels[c][n] = v }
            }
            return buffer
        }

        private static func outputDeviceID(named want: String) -> AudioDeviceID? {
            var a = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            guard
                AudioObjectGetPropertyDataSize(
                    AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size) == noErr
            else { return nil }
            var ids = [AudioDeviceID](
                repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
            guard
                AudioObjectGetPropertyData(
                    AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids) == noErr
            else { return nil }
            return ids.first { id in
                var n = AudioObjectPropertyAddress(
                    mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain)
                var sz = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
                var cf: Unmanaged<CFString>?
                guard AudioObjectGetPropertyData(id, &n, 0, nil, &sz, &cf) == noErr, let cf
                else { return false }
                guard (cf.takeRetainedValue() as String) == want else { return false }
                var s = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput,
                    mElement: kAudioObjectPropertyElementMain)
                var ssz: UInt32 = 0
                return AudioObjectGetPropertyDataSize(id, &s, 0, nil, &ssz) == noErr && ssz > 0
            }
        }
    }
#else
    import AstarCore
    import Foundation

    /// A phone has no speaker picker, so it has no test tone: the same API,
    /// and `play` does nothing and reports that it did not.
    @MainActor
    final class TestTonePlayer {
        static let canPlay = false

        init(isCallActive: @escaping () -> Bool) {}

        @discardableResult
        func play(choice: SoundChoice, outputName: String?) -> Bool { false }

        func stop() {}
    }
#endif
