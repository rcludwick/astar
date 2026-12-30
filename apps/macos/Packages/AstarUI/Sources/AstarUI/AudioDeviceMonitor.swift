// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import Observation
import SwiftUI

/// Reactive, OS-backed source of truth for the available audio device names.
///
/// Replaces the previous pattern where each view enumerated devices
/// synchronously in `onAppear` (`session.inputs()`/`outputs()` → cpal /
/// CoreAudio, several enumerations). That ran on the main thread — most visibly
/// freezing the Quick-settings turnstile reveal ~1s (regression after
/// astar-1f48) — and produced a one-shot snapshot that never updated when a
/// device was plugged in or removed while the UI was open.
///
/// This monitor enumerates once off the main thread on init and republishes
/// whenever CoreAudio reports a device-list change, so views read the published
/// `inputs`/`outputs` (instant, no enumeration on appear) and the pickers stay
/// live on hotplug.
///
/// On the Mac the lists come from CoreAudio's `kAudioHardwarePropertyDevices`
/// listener. A phone has no device pickers (the system routes the audio), so
/// it is built with a `PhoneAudioDeviceSource`, which lists nothing.
@MainActor
@Observable
public final class AudioDeviceMonitor {
    /// Capture (input/mic) device names. Empty until the first enumeration lands.
    private(set) var inputs: [String] = []
    /// Playback (output/speaker) device names.
    private(set) var outputs: [String] = []
    /// Whether the first enumeration has landed. Empty lists alone cannot say:
    /// a Mac mini with no microphone has no inputs for good.
    private(set) var hasListed = false
    /// Whether the SELECTED capture device can be opened right now.
    /// `nil` until the first probe, and while a call is up.
    private(set) var inputReadiness: DeviceReadiness?
    /// The same for the selected playback device.
    private(set) var outputReadiness: DeviceReadiness?

    /// Device names the readiness probe is asking about. Set by the view
    /// that owns the pickers; `nil` means "the system default".
    @ObservationIgnored private var probedInput: String??
    @ObservationIgnored private var probedOutput: String??
    @ObservationIgnored private var readinessTimer: Timer?

    /// How often the readiness probe runs while idle.
    ///
    /// The probe is two CoreAudio property reads per device and opens
    /// nothing, so this is cheap — but a device being unplugged is not an
    /// event anyone watches for, and a few seconds is soon enough to catch
    /// it before someone dials.
    private static let readinessInterval: TimeInterval = 3

    // `nonisolated(unsafe)` because `refresh()` is nonisolated and its
    // closure captures `self`. The enumeration itself now goes through
    // `source` (for the live source, `CoreAudioDeviceSource`, which reads
    // the session's `inputs()`/`outputs()`, plain FFI enumerations safe
    // from any thread); this property is only touched on the main actor.
    // It is a `let`, so there is no write to race with. `CallSession`
    // cannot be `Sendable`, so this is the honest marking.
    nonisolated(unsafe) private let session: CallSession
    /// Where device lists, hotplug news and readiness come from.
    private let source: AudioDeviceSource
    // Enumeration runs here, never on the main thread. The CoreAudio listener
    // block is also delivered on this queue.
    private let queue = DispatchQueue(
        label: "com.astar.audio-device-monitor", qos: .userInitiated)
    /// Stops the hotplug listener when the monitor goes away.
    @ObservationIgnored private var stopWatching: (() -> Void)?

    /// The live monitor: the session's own device lists, CoreAudio's
    /// hotplug listener, and the CoreAudio readiness probe.
    public convenience init(session: CallSession) {
        #if os(macOS)
            self.init(session: session, source: CoreAudioDeviceSource(session: session))
        #else
            self.init(session: session, source: PhoneAudioDeviceSource())
        #endif
    }

    /// Whether this monitor's lists are real devices a person can choose
    /// from. False when it was built with a `PhoneAudioDeviceSource`, so the
    /// views can leave the pickers out instead of showing empty ones.
    public var choosesDevices: Bool { !(source is PhoneAudioDeviceSource) }

    init(session: CallSession, source: AudioDeviceSource) {
        self.session = session
        self.source = source
        // Initial population, off-main.
        refresh()
        // Re-enumerate whenever the system device list changes (hotplug).
        stopWatching = source.watchDeviceList(on: queue) { [weak self] in
            self?.refresh()
        }
    }

    deinit {
        readinessTimer?.invalidate()
        stopWatching?()
    }

    /// Tell the monitor which devices to report readiness for, and start
    /// (or restart) the timer. Called by the settings view as it appears
    /// and whenever a picker changes.
    ///
    /// `inCall` stops the probe outright: during a call the engine holds
    /// the devices and the answer is both known and unchanging, so the
    /// work would be pure waste.
    func trackReadiness(input: String?, output: String?, inCall: Bool) {
        probedInput = .some(input)
        probedOutput = .some(output)
        readinessTimer?.invalidate()
        readinessTimer = nil
        guard !inCall else {
            inputReadiness = nil
            outputReadiness = nil
            return
        }
        probeReadiness()
        let timer = Timer.scheduledTimer(
            withTimeInterval: Self.readinessInterval, repeats: true
        ) { [weak self] _ in
            Task { @MainActor in self?.probeReadiness() }
        }
        RunLoop.main.add(timer, forMode: .common)
        readinessTimer = timer
    }

    /// Stop probing — the settings pane went away, or a call started.
    func stopTrackingReadiness() {
        readinessTimer?.invalidate()
        readinessTimer = nil
    }

    /// One probe of both selected devices, off the main thread.
    private func probeReadiness() {
        guard case .some(let wantIn) = probedInput, case .some(let wantOut) = probedOutput
        else { return }
        let ourPID = getpid()
        let source = self.source
        queue.async { [weak self] in
            guard let self else { return }
            let ins = source.readiness(of: wantIn, input: true, ourPID: ourPID)
            let outs = source.readiness(of: wantOut, input: false, ourPID: ourPID)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.inputReadiness != ins { self.inputReadiness = ins }
                if self.outputReadiness != outs { self.outputReadiness = outs }
            }
        }
    }

    /// Re-enumerate devices off the main thread, through `source`, and
    /// publish any change on main. Safe to call from any thread (the
    /// source's hotplug watch delivers on `queue`). `source` is a `let` and
    /// `Sendable`, so reading it on `queue` is safe.
    nonisolated func refresh() {
        queue.async { [weak self] in
            guard let self else { return }
            let (ins, outs) = self.source.devices()
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.hasListed { self.hasListed = true }
                if self.inputs != ins { self.inputs = ins }
                if self.outputs != outs {
                    self.outputs = outs
                    // A monitor device that was missing when chosen stays
                    // unavailable until it is set again, so set it again.
                    self.session.reapplyMonitor()
                    // The pane polling the monitor's state may be paused
                    // (Settings), so refresh it here, where it can change.
                    self.session.refreshMonitorState()
                }
            }
        }
    }
}

/// Where `AudioDeviceMonitor` gets its facts. Every method may be called
/// off the main thread.
protocol AudioDeviceSource: Sendable {
    /// Capture and playback device names, in that order.
    func devices() -> (inputs: [String], outputs: [String])
    /// Call `onChange` on `queue` whenever the device list changes.
    /// Returns what stops the watching.
    func watchDeviceList(on queue: DispatchQueue, _ onChange: @escaping @Sendable () -> Void)
        -> () -> Void
    /// Whether the device named `want` (or the default) can be opened.
    func readiness(of want: String?, input: Bool, ourPID: pid_t) -> DeviceReadiness
}

#if os(macOS)
    import CoreAudio

    /// The real source: the session's enumeration, CoreAudio's hotplug
    /// listener and `CoreAudioProbe`. Opens nothing.
    public final class CoreAudioDeviceSource: AudioDeviceSource, @unchecked Sendable {
        // Read off the main actor; see `AudioDeviceMonitor.session`.
        nonisolated(unsafe) private let session: CallSession

        init(session: CallSession) { self.session = session }

        func devices() -> (inputs: [String], outputs: [String]) {
            (session.inputs(), session.outputs())
        }

        func watchDeviceList(on queue: DispatchQueue, _ onChange: @escaping @Sendable () -> Void)
            -> () -> Void
        {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            let block: AudioObjectPropertyListenerBlock = { _, _ in onChange() }
            AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
            return {
                AudioObjectRemovePropertyListenerBlock(
                    AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
            }
        }

        func readiness(of want: String?, input: Bool, ourPID: pid_t) -> DeviceReadiness {
            CoreAudioProbe.readiness(of: want, input: input, ourPID: ourPID)
        }
    }
#endif

#if os(macOS)
    import AstarCore
    import CoreAudio
    import Foundation

    /// The CoreAudio half of the readiness check: presence, and who holds the
    /// device in hog mode. Opens nothing.
    ///
    /// Deliberately separate from `DeviceReadiness.classify`, which turns these
    /// facts into a verdict and is unit-tested. This part needs real hardware
    /// to exercise and so is kept as thin as it can be.
    enum CoreAudioProbe {
        /// Readiness of the device named `want`, or of the system default for
        /// that direction when `want` is nil.
        static func readiness(of want: String?, input: Bool, ourPID: pid_t) -> DeviceReadiness {
            guard let id = device(named: want, input: input) else {
                return DeviceReadiness.classify(present: false, hogOwner: nil, ourPID: ourPID)
            }
            return DeviceReadiness.classify(
                present: true, hogOwner: hogOwner(id, input: input), ourPID: ourPID)
        }

        /// The name of the Mac's own microphone (`input`) or speakers, or nil
        /// when there is none in that direction, as on a Mac mini without a
        /// microphone. "Own" means the device's transport type is built-in.
        /// Opens nothing.
        static func builtInDeviceName(input: Bool) -> String? {
            var a = addr(kAudioHardwarePropertyDevices)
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
            return ids.first { isBuiltIn($0) && hasStreams($0, input: input) }.map(name(of:))
        }

        private static func isBuiltIn(_ id: AudioDeviceID) -> Bool {
            var a = addr(kAudioDevicePropertyTransportType)
            var transport: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &transport) == noErr
            else { return false }
            return transport == kAudioDeviceTransportTypeBuiltIn
        }

        private static func addr(
            _ selector: AudioObjectPropertySelector,
            _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
        ) -> AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(
                mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        }

        /// The first device named `want` with streams in this direction. Which
        /// one does not matter when two share the name: the engine then opens
        /// neither (astar-9d41), and the views mark the name themselves.
        private static func device(named want: String?, input: Bool) -> AudioDeviceID? {
            guard let want else { return defaultDevice(input: input) }
            var a = addr(kAudioHardwarePropertyDevices)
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
            return ids.first { name(of: $0) == want && hasStreams($0, input: input) }
        }

        private static func defaultDevice(input: Bool) -> AudioDeviceID? {
            var a = addr(
                input
                    ? kAudioHardwarePropertyDefaultInputDevice
                    : kAudioHardwarePropertyDefaultOutputDevice)
            var id = AudioDeviceID(0)
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            guard
                AudioObjectGetPropertyData(
                    AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr,
                id != 0
            else { return nil }
            return id
        }

        private static func name(of id: AudioDeviceID) -> String {
            var a = addr(kAudioObjectPropertyName)
            // CoreAudio hands back a retained CFString. Reading it into an
            // `Unmanaged` slot, not a `CFString?`, keeps Swift from writing
            // raw bytes over a managed reference; the +1 is taken here.
            var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var cf: Unmanaged<CFString>?
            guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &cf) == noErr,
                let cf
            else { return "" }
            return cf.takeRetainedValue() as String
        }

        private static func hasStreams(_ id: AudioDeviceID, input: Bool) -> Bool {
            var a = addr(
                kAudioDevicePropertyStreams,
                input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr else {
                return false
            }
            return size > 0
        }

        /// The pid holding hog mode, `-1` for nobody, or `nil` when the device
        /// refuses the query — aggregate and virtual devices commonly do, and
        /// that must not be reported as busy.
        private static func hogOwner(_ id: AudioDeviceID, input: Bool) -> pid_t? {
            var a = addr(
                kAudioDevicePropertyHogMode,
                input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput)
            var owner: pid_t = -1
            var size = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &owner) == noErr else {
                return nil
            }
            return owner
        }
    }
#endif
