// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import Foundation

/// Follows a `CallSession` and a `BluetoothPTTController` and hands each
/// VoiceOver announcement they call for to `post` (astar-b167).
///
/// This is the wiring between the models and `AccessibilityAnnouncementPlanner`:
/// which value each channel reads, what else it reads alongside it, and the
/// 1 s talk-timer tick that runs only while keyed. The wording and the edge
/// rules stay in the planner. It lives in AstarCore, not in the app's
/// `AccessibilityAnnouncer`, so tests can drive a real session through a fake
/// station and check the exact strings that come out. The announcer is left
/// with posting them through `NSAccessibility`.
@MainActor
public final class CallAnnouncementFeed {
    /// Starts a repeating tick and returns the function that stops it.
    public typealias Repeat = (
        _ interval: TimeInterval, _ tick: @escaping @MainActor () -> Void
    ) -> () -> Void

    /// The real tick: a `Timer` on the main run loop.
    public nonisolated static func timerRepeat(
        _ interval: TimeInterval, _ tick: @escaping @MainActor () -> Void
    ) -> () -> Void {
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { tick() }
        }
        return { timer.invalidate() }
    }

    private let planner = AccessibilityAnnouncementPlanner()
    private let post: @MainActor ([Announcement]) -> Void
    private let now: () -> Date
    private let repeatEvery: Repeat
    private let talkTimerPhase: @MainActor (CallSession) -> TalkTimer.Phase?
    /// Keeps the nine session watches alive for the feed's lifetime.
    private var sessionWatches: [WatchToken] = []
    /// The Bluetooth controller is `@Observable`; these keep its two
    /// watches alive for the feed's lifetime.
    private var bluetoothForcedStopWatch: WatchToken?
    private var bluetoothLinkDropsWatch: WatchToken?
    /// Stops the talk-timer tick. Set only while keyed
    /// (`session.keyedSince != nil`), so nothing ticks at rest.
    private var stopTalkTimer: (() -> Void)?

    /// - Parameters:
    ///   - now: the clock the PTT bounce window reads.
    ///   - repeatEvery: starts the talk-timer tick.
    ///   - talkTimerPhase: the phase to announce on each tick. The app reads
    ///     the same stored default the talk-timer dot uses, so the two never
    ///     disagree.
    ///   - post: receives every announcement, in order.
    public init(
        session: CallSession, bluetooth: BluetoothPTTController?,
        now: @escaping () -> Date = Date.init,
        repeatEvery: @escaping Repeat = CallAnnouncementFeed.timerRepeat,
        talkTimerPhase: @escaping @MainActor (CallSession) -> TalkTimer.Phase?,
        post: @escaping @MainActor ([Announcement]) -> Void
    ) {
        self.post = post
        self.now = now
        self.repeatEvery = repeatEvery
        self.talkTimerPhase = talkTimerPhase
        observe(session)
        if let bluetooth { observe(bluetooth: bluetooth) }
    }

    deinit {
        stopTalkTimer?()
    }

    private func observe(_ session: CallSession) {
        // Watched, not subscribed: the session is `@Observable`. Each watch
        // reports one main-actor turn after the write, as the Combine sinks
        // did (`receive(on: RunLoop.main)`), with the value as it stands
        // then. None of these channels reads the old value off the session:
        // the planner keeps its own last value for each one. The poll writes
        // each property at most once per tick, and each tick is its own
        // turn, so the coalescing `watch` does inside one turn never merges
        // two edges the planner would speak. The first value (initial: true)
        // primes the planner, as the value Combine replayed on subscribe did.
        //
        // `[weak self, weak session]` throughout: this must never keep the
        // session alive past its own lifetime, and self must never leak via
        // a retained closure (astar-b167 guardrail).
        sessionWatches = [
            watch {
                [weak session] in
                session?.status
            } onChange: { [weak self, weak session] newStatus in
                guard let self, let session, let newStatus else { return }
                // Read at delivery, as the sink did: the dialled node the
                // status card shows at the moment the call answers.
                let target = session.dialedNode.map(session.connectedTargetLabel(for:))
                self.post(self.planner.statusChanged(to: newStatus, connectedTarget: target))
            },
            watch {
                [weak session] in
                session?.ptt
            } onChange: { [weak self] newValue in
                guard let self, let newValue else { return }
                self.post(self.planner.pttChanged(to: newValue, now: self.now()))
            },
            watch {
                [weak session] in
                session?.dtmfTotal
            } onChange: { [weak self] newValue in
                guard let self, let newValue else { return }
                self.post(self.planner.dtmfTotalChanged(to: newValue))
            },
            watch {
                [weak session] in
                session?.txDisabled
            } onChange: { [weak self] newValue in
                guard let self, let newValue else { return }
                self.post(self.planner.txDisabledChanged(to: newValue))
            },
            // Optional twice over: nil when the session has gone, and the
            // property's own nil. The read below keeps the inner one.
            watch {
                [weak session] in
                session.map { $0.lastDialFailure }
            } onChange: { [weak self] newValue in
                guard let self, let newValue else { return }
                self.post(self.planner.dialFailureChanged(to: newValue))
            },
            // Engine forced stops (transmit time-out, lease expiry). The
            // planner swallows the priming value and speaks once per stop.
            watch {
                [weak session] in
                session.map { $0.lastForcedStop }
            } onChange: { [weak self] newValue in
                guard let self, let newValue else { return }
                self.post(self.planner.forcedStopChanged(to: newValue))
            },
            // A picture going out. Its progress moves twice a second; the
            // planner speaks only its start and its end.
            watch {
                [weak session] in
                session.map { $0.sstvOutgoing }
            } onChange: { [weak self] newValue in
                guard let self, let newValue else { return }
                self.post(self.planner.pictureChanged(to: newValue))
            },
            // A press of Send that was refused, after "Sending picture".
            watch {
                [weak session] in
                session.map { $0.lastPictureRefusal }
            } onChange: { [weak self] newValue in
                guard let self, let newValue else { return }
                self.post(self.planner.pictureRefusalChanged(to: newValue))
            },
            // Talk timer: the 1 s tick runs ONLY while keyed. `keyedSince`
            // flips nil<->non-nil on every key/unkey edge (CallSession.poll()),
            // so this value is exactly the "start/stop the timer" signal.
            watch {
                [weak session] in
                session.map { $0.keyedSince }
            } onChange: { [weak self, weak session] keyedSince in
                guard let self, let session, let keyedSince else { return }
                self.keyedSinceChanged(to: keyedSince, session: session)
            },
        ]
    }

    private func keyedSinceChanged(to keyedSince: Date?, session: CallSession) {
        stopTalkTimer?()
        stopTalkTimer = nil
        guard keyedSince != nil else {
            post(planner.talkTimerPhaseChanged(to: nil))
            return
        }
        tickTalkTimer(session: session)
        stopTalkTimer = repeatEvery(1) { [weak self, weak session] in
            guard let self, let session else { return }
            self.tickTalkTimer(session: session)
        }
    }

    private func tickTalkTimer(session: CallSession) {
        post(planner.talkTimerPhaseChanged(to: talkTimerPhase(session)))
    }

    /// Bluetooth PTT announcements: forced releases (adapter off, sleep, a
    /// value the button should never send, a link lost while keyed) and a
    /// link that drops while nothing was on air. The planner decides which
    /// channel owns a drop, so one loss is announced once.
    private func observe(bluetooth: BluetoothPTTController) {
        // Watched, not subscribed: the controller is `@Observable`. Like the
        // Combine sinks before it (`receive(on:)`), `watch` reports one
        // main-actor turn after the write, so neither channel ever spoke
        // synchronously. What `watch` drops is an intermediate value inside
        // one turn. The forced-release channel loses nothing by that: a
        // second forced release needs a second press, a later turn. The drop
        // channel follows a count rather than the status, because a status
        // can move on within the turn (the link drops, then Bluetooth goes
        // off) and the drop would be lost with it. The first value
        // (initial: true) primes the planner, as the replayed Combine value
        // did.
        bluetoothForcedStopWatch = watch {
            [weak bluetooth] in
            bluetooth?.lastForcedStop
        } onChange: { [weak self, weak bluetooth] newValue in
            guard let self else { return }
            self.post(
                self.planner.bluetoothForcedReleaseChanged(
                    to: newValue, shortName: bluetooth?.device?.namePrefix))
        }

        bluetoothLinkDropsWatch = watch {
            [weak bluetooth] in
            bluetooth?.linkDrops
        } onChange: { [weak self, weak bluetooth] linkDrops in
            guard let self, let bluetooth, let linkDrops else { return }
            // Both writes of one machine step (the drop, then the forced
            // release) have landed by the time this runs, so the
            // controller's `lastForcedStop` is current here.
            self.post(
                self.planner.bluetoothLinkDropsChanged(
                    to: linkDrops, lastForcedStop: bluetooth.lastForcedStop, now: self.now()))
        }
    }
}
