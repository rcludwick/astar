// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation

#if os(iOS)
    import AVFAudio
#endif

/// What the phone's operating system must be told before the engine opens
/// audio.
///
/// A Mac opens its sound devices whenever it likes. An iPhone reports no
/// microphone at all until the app has asked for the microphone and put the
/// shared audio session into a play-and-record state, and the engine's capture
/// stream then fails to build ("Invalid property value"). `CallSession` calls
/// this seam around a connect: `begin()` before the station opens audio, and
/// `end()` once the call is over, however it ended.
public protocol CallAudioSession: AnyObject {
    /// Whether the user has already let the app use the microphone.
    var hasMicPermission: Bool { get }
    /// Ask for the microphone; `done` gets the answer.
    func requestMicPermission(_ done: @escaping @MainActor (Bool) -> Void)
    /// Get the system's audio ready, before the station opens audio. `false`
    /// means it could not be made ready.
    func begin() -> Bool
    /// Give the system's audio back.
    func end()
}

/// The Mac's answer: nothing to ask, nothing to set up, nothing to give back.
public final class NoCallAudioSession: CallAudioSession {
    public init() {}
    public var hasMicPermission: Bool { true }
    public func requestMicPermission(_ done: @escaping @MainActor (Bool) -> Void) {
        Task { @MainActor in done(true) }
    }
    public func begin() -> Bool { true }
    public func end() {}
}

#if os(iOS)
    /// The iPhone's shared `AVAudioSession`, set to talk and listen at once
    /// (`.playAndRecord`, `.voiceChat`), to the loudspeaker unless something
    /// else is plugged in, and to Bluetooth headsets.
    public final class PhoneCallAudioSession: CallAudioSession {
        public init() {}

        public var hasMicPermission: Bool {
            AVAudioApplication.shared.recordPermission == .granted
        }

        public func requestMicPermission(_ done: @escaping @MainActor (Bool) -> Void) {
            AVAudioApplication.requestRecordPermission { granted in
                Task { @MainActor in done(granted) }
            }
        }

        public func begin() -> Bool {
            let session = AVAudioSession.sharedInstance()
            do {
                try session.setCategory(
                    .playAndRecord, mode: .voiceChat,
                    options: [.defaultToSpeaker, .allowBluetoothHFP])
                try session.setActive(true)
                NSLog(
                    "[astar] audio session active: rate=%.0f in=%ld out=%ld",
                    session.sampleRate, session.inputNumberOfChannels,
                    session.outputNumberOfChannels)
                return true
            } catch {
                NSLog("[astar] audio session setup failed: %@", String(describing: error))
                return false
            }
        }

        public func end() {
            try? AVAudioSession.sharedInstance().setActive(
                false, options: .notifyOthersOnDeactivation)
            NSLog("[astar] audio session released")
        }
    }
#endif
