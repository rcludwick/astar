// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import Foundation
import Observation
import os

/// Turns a PTT button's extra keys (the Pryme PTT-M600's + / − and ← →)
/// into astar actions, and gives its PTT key a job when no call is up.
///
/// - **+ / −** step astar's speaker volume by 0.25 within 1…4, and save it.
/// - **The repeater key** picks the next (tap) or previous (hold) starred
///   favorite into the dial field and speaks its label. It does nothing while
///   transmitting, and hangs up a call or a dial in progress first.
/// - **PTT with no call** dials what the dial field holds, or the selected
///   favorite when the field is empty (after a relaunch, say). It never keys:
///   the session answers `.dialed`, which latches the Bluetooth machine until
///   the button is released, so a key held through the answer stays off the
///   air. A dial it started that fails, at once or by never being answered,
///   is spoken.
///
/// The Rust `BLERemoteKeysMachine` decides what each report byte means (tap,
/// hold, repeat); this class only carries out its actions. It creates no HID
/// manager and asks for no permission until `attach` is called with a button
/// that has extra keys.
@MainActor
@Observable
public final class RemoteKeysController {
    /// Speak a repeater's label when the key selects it. On unless set false.
    public static let speakNamesKey = "remote.speakNames"
    /// How often a held key is checked for repeat and hold.
    static let tickMS: UInt32 = 50
    static let volumeStep: Float = 0.25
    static let volumeRange: ClosedRange<Float> = 1...4
    /// While Input Monitoring is not granted, how often it is checked again.
    static let accessPollMS: UInt32 = 2_000
    private static let logger = Logger(subsystem: "com.aj7hr.astar", category: "remote-keys")

    /// The HID half of the button is there (paired and connected).
    public private(set) var devicePresent = false
    /// Input Monitoring, as last checked.
    public private(set) var access: RemoteKeysAccess = .unknown

    private let session: CallSession
    private let dialer: Dialer
    private let cycler: RepeaterCycler
    private let speaker: SpokenPrompt
    private let reader: RemoteKeysReader
    private let ticker: BluetoothPTTTicker
    private let clockMS: () -> UInt64
    private let saveOutputGain: (Float) -> Void
    private let defaults: UserDefaults
    private let accessCheck: () -> RemoteKeysAccess
    private let requestAccess: () -> Void

    @ObservationIgnored private var machine: BLERemoteKeysMachine?
    @ObservationIgnored private var attachedID: String?
    @ObservationIgnored private var namePrefix = ""
    /// What the shared ticker is doing.
    private enum TickerUse { case off, accessPoll, keys }
    @ObservationIgnored private var tickerUse = TickerUse.off
    /// The last report held a key down.
    @ObservationIgnored private var keyHeld = false
    /// The text of a dial the PTT button started, until it is answered or
    /// fails; its failure is spoken. A dial from the popover is not.
    @ObservationIgnored private var buttonDial: String?
    @ObservationIgnored private var sessionWatch: [WatchToken] = []

    public init(
        session: CallSession, dialer: Dialer, cycler: RepeaterCycler, speaker: SpokenPrompt,
        reader: RemoteKeysReader, ticker: BluetoothPTTTicker,
        clockMS: @escaping () -> UInt64, saveOutputGain: @escaping (Float) -> Void,
        defaults: UserDefaults = .standard,
        accessCheck: @escaping () -> RemoteKeysAccess = RemoteKeysAccess.access,
        requestAccess: @escaping () -> Void = { RemoteKeysAccess.requestAccess() }
    ) {
        self.session = session
        self.dialer = dialer
        self.cycler = cycler
        self.speaker = speaker
        self.reader = reader
        self.ticker = ticker
        self.clockMS = clockMS
        self.saveOutputGain = saveOutputGain
        self.defaults = defaults
        self.accessCheck = accessCheck
        self.requestAccess = requestAccess
    }

    private var speakNames: Bool {
        defaults.object(forKey: Self.speakNamesKey) as? Bool ?? true
    }

    // MARK: - Lifecycle

    /// The active config's PTT button is `device`. A no-op unless it has
    /// extra keys. By default this is the moment astar asks for Input
    /// Monitoring. The setup wizard passes `requestAccessNow: false` so it can
    /// explain first, then call `askForAccess()`; the controller still checks
    /// access and starts the reader, and `refreshAccess` picks up a later grant.
    public func attach(device: BLEButtonDevice, requestAccessNow: Bool = true) {
        guard device.remoteKeys != nil else { return }
        if attachedID == device.id { return }
        if attachedID != nil { detach() }
        guard let machine = BLERemoteKeysMachine(device: device) else { return }
        self.machine = machine
        attachedID = device.id
        namePrefix = device.namePrefix
        if requestAccessNow, accessCheck() != .granted { requestAccess() }
        access = accessCheck()

        session.onIdlePress = { [weak self] in
            MainActor.assumeIsolated { self?.idlePress() ?? false }
        }
        dialer.onDialFailed = { [weak self] node, message in
            MainActor.assumeIsolated { self?.dialFailed(node: node, message: message) }
        }
        watchSession()
        reader.onReport = { [weak self] byte in
            MainActor.assumeIsolated { self?.report(byte) }
        }
        reader.onPresence = { [weak self] present in
            MainActor.assumeIsolated { self?.presence(present) }
        }
        reader.start(namePrefix: device.namePrefix)
        // The first time, macOS's prompt is still up, so that start cannot
        // seize the device. Keep checking; `refreshAccess` restarts the reader
        // once access is granted, so no relaunch is needed.
        updateTicker()
    }

    /// A button dial ends when the call is answered (nothing to say) or the
    /// session reports it never was (say so). `connect` returning is neither:
    /// an AllStar dial is still ringing then. Any other dial starting takes
    /// over the session, so it ends the button's dial too.
    private func watchSession() {
        // `idlePress` records its own dial after `connect` has called this, so
        // only someone else's dial stays cleared.
        dialer.onDialStarted = { [weak self] in
            MainActor.assumeIsolated { self?.buttonDial = nil }
        }
        sessionWatch = [
            watch { [session] in
                session.status
            } onChange: { [weak self] status in
                if status == .answered { self?.buttonDial = nil }
            },
            watch(initial: false) { [session] in
                session.lastDialFailure
            } onChange: { [weak self] failure in
                guard let self, failure != nil, let node = self.buttonDial else { return }
                self.dialFailed(node: node)
            },
        ]
    }

    /// The PTT choice moved off the button, or astar is quitting: hand the
    /// device back to macOS and put the PTT key's no-call press back to a
    /// plain refusal.
    public func detach() {
        guard attachedID != nil else { return }
        reader.stop()
        reader.onReport = nil
        reader.onPresence = nil
        ticker.stop()
        tickerUse = .off
        keyHeld = false
        machine?.reset()
        machine = nil
        attachedID = nil
        session.onIdlePress = nil
        dialer.onDialStarted = nil
        dialer.onDialFailed = nil
        sessionWatch.removeAll()
        buttonDial = nil
        devicePresent = false
    }

    /// Check Input Monitoring again. The app calls this when it becomes
    /// active (Rob coming back from System Settings), and the ticker calls it
    /// every 2 s while access is missing. When access has just been granted
    /// and the device is not held yet, the reader starts over so it can
    /// seize it now.
    public func refreshAccess() {
        let was = access
        access = accessCheck()
        guard attachedID != nil, access == .granted else { return }
        updateTicker()
        if was != .granted, !devicePresent {
            reader.stop()
            reader.start(namePrefix: namePrefix)
        }
    }

    /// Asks for Input Monitoring now, if it is not granted, and checks again.
    /// For a caller that attached with `requestAccessNow: false`.
    public func askForAccess() {
        if accessCheck() != .granted { requestAccess() }
        refreshAccess()
    }

    /// One ticker, three uses. A held key always gets the key ticker. With
    /// nothing held, the access check runs only while access is missing and
    /// no device is held (a seized device means access is there); otherwise
    /// the ticker stops, so an idle button costs nothing.
    private func updateTicker() {
        let want: TickerUse
        if keyHeld {
            want = .keys
        } else if attachedID != nil, access != .granted, !devicePresent {
            want = .accessPoll
        } else {
            want = .off
        }
        guard want != tickerUse else { return }
        tickerUse = want
        switch want {
        case .keys:
            ticker.start(everyMS: Self.tickMS) { [weak self] in self?.tick() }
        case .accessPoll:
            ticker.start(everyMS: Self.accessPollMS) { [weak self] in self?.refreshAccess() }
        case .off:
            ticker.stop()
        }
    }

    // MARK: - The reader

    private func presence(_ present: Bool) {
        // Either way the machine forgets any held key: a device that vanished
        // mid-hold must not keep repeating, and the next press starts clean.
        machine?.reset()
        keyHeld = false
        devicePresent = present
        updateTicker()
    }

    /// Any nonzero byte is a key down; `0x00` is the release.
    private func report(_ byte: UInt8) {
        guard let machine else { return }
        keyHeld = byte != 0
        updateTicker()
        if let action = machine.report(byte, nowMS: clockMS()) { perform(action) }
    }

    private func tick() {
        guard let machine else { return }
        if let action = machine.tick(nowMS: clockMS()) { perform(action) }
    }

    private func perform(_ action: BLERemoteAction) {
        guard SetupPaneButtonRule.remoteKey(action, setupPaneOpen: session.setupPaneOpen) else {
            return
        }
        switch action {
        case .volumeUp: stepVolume(by: Self.volumeStep)
        case .volumeDown: stepVolume(by: -Self.volumeStep)
        case .repeaterNext: selectRepeater(forward: true)
        case .repeaterPrevious: selectRepeater(forward: false)
        }
    }

    // MARK: - Actions

    /// At a bound nothing changes and nothing is saved.
    private func stepVolume(by delta: Float) {
        let current = session.outputGain
        let range = Self.volumeRange
        let target = min(max(current + delta, range.lowerBound), range.upperBound)
        guard delta > 0 ? target > current : target < current else { return }
        do {
            try session.setOutputGain(target)
        } catch {
            Self.logger.error(
                "volume step to \(target) failed: \(String(describing: error), privacy: .public)")
            return
        }
        saveOutputGain(target)
    }

    private func selectRepeater(forward: Bool) {
        // Rob is talking: never cut the transmission.
        guard !session.ptt else { return }
        if session.status == .answered || session.status == .dialing || session.isConnecting {
            // A dial this hangs up was abandoned on purpose: its failure is
            // not news.
            buttonDial = nil
            dialer.disconnect()
        }
        guard let entry = forward ? cycler.next() : cycler.previous() else {
            speaker.speak("No starred repeaters")
            return
        }
        dialer.select(entry)
        if speakNames { speaker.speak(entry.label) }
    }

    /// A PTT press with no call up and no dial in flight. Returns whether a
    /// dial started; the session then answers `.dialed`, never a key.
    private func idlePress() -> Bool {
        // The dial field starts empty every launch, but the repeater key's
        // choice is remembered: an empty field dials that choice.
        if dialer.trimmedTarget.isEmpty, let selected = cycler.selected,
            dialer.isAvailable(selected)
        {
            dialer.select(selected)
        }
        let target = dialer.trimmedTarget
        guard !target.isEmpty else {
            speaker.speak("Nothing to dial")
            return false
        }
        dialer.connect()
        // `connect` refuses text that names nothing; then no dial is in flight.
        guard session.isConnecting else {
            speaker.speak("Couldn't connect to \(spokenName(target))")
            return false
        }
        buttonDial = target
        return true
    }

    /// `message` is what the popover shows. It is too long to speak, except
    /// when a test in Settings held the dial off: that has nothing to do with
    /// the repeater, so the reason is spoken in place of its name.
    private func dialFailed(node: String, message: String? = nil) {
        guard buttonDial != nil else { return }
        buttonDial = nil
        if let message, message == CallSession.ConnectError.testInProgress.errorDescription {
            speaker.speak(message)
            return
        }
        speaker.speak("Couldn't connect to \(spokenName(node))")
    }

    /// The selected favorite's label when it is what was dialled, else the
    /// text itself.
    private func spokenName(_ node: String) -> String {
        if let selected = cycler.selected,
            selected.node.trimmingCharacters(in: .whitespaces) == node
        {
            return selected.label
        }
        return node
    }
}
