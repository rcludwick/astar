// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import Foundation

/// The picture going out, or the one that has just ended.
public struct SstvOutgoing: Equatable {
    public enum Phase: Equatable {
        /// The person pressed Send. The engine has not taken the picture yet,
        /// or is in the silent lead-in before its first tone.
        case starting
        case sending(sentSecs: Double, totalSecs: Double)
        case ended(PictureEnd, at: Date)
    }
    /// The mode's name.
    public var mode: String
    /// The whole key-down, lead-in and tail included.
    public var totalSecs: Double
    public var phase: Phase

    public init(mode: String, totalSecs: Double, phase: Phase) {
        self.mode = mode
        self.totalSecs = totalSecs
        self.phase = phase
    }

    /// Starting or sending: it can still be stopped.
    public var inProgress: Bool {
        if case .ended = phase { return false }
        return true
    }

    /// How much of it has gone, 0 to 1, for a progress bar.
    public var fraction: Double {
        switch phase {
        case .starting: return 0
        case .ended: return 1
        case .sending(let sent, let total):
            guard sent.isFinite, total > 0 else { return 0 }
            return min(max(sent / total, 0), 1)
        }
    }
}

/// Whether Send Picture shows, and whether it can be pressed.
public enum SstvSendAvailability: Equatable {
    case hidden
    case available
    /// Shown greyed out, with the reason.
    case blocked(String)
}

/// What came of pressing Send.
public enum SstvSendResult: Equatable {
    /// The send is out of the sheet's hands, and `sstvOutgoing` says how it
    /// goes from here. That includes a picture the person stopped before the
    /// engine had it: the card says "Stopped", and nothing was refused.
    case started
    /// The picture did not go, and this sentence says why.
    case refused(String)
}

/// A press of Send that was refused, for VoiceOver, which has already said
/// "Sending picture" by then.
public struct SstvSendRefusal: Equatable {
    /// Counts refusals, so the same reason twice is two of them.
    public let seq: Int
    public let reason: String
}

/// One press of Send, shared by the main thread and the picture queue.
///
/// The engine can only cancel a picture it has. `sendPicture()` takes a
/// moment (it encodes the whole picture first), and until it returns a cancel
/// finds nothing to stop. So a stop is written down here as well, and the
/// picture queue looks at the note before it sends and again once the engine
/// has the picture. The lock makes the second look and the stop take turns:
/// either the queue sees the stop and cancels, or the stop comes after the
/// engine had the picture, where its own cancel works.
final class PictureSend {
    /// The engine this picture was prepared on. A stop goes there even after
    /// the session has moved to a new one.
    let station: StationDriving
    private let lock = NSLock()
    private var stopped = false
    private var lead: Double?

    /// The dial generation of the call Send was pressed on.
    let generation: Int

    // For when the engine's state cannot be read. Main thread only.

    /// A snapshot has shown this picture holding the key.
    var seenHoldingKey = false
    /// When the reads began to fail; `nil` while they work.
    var unreadableSince: Date?

    init(station: StationDriving, generation: Int) {
        self.station = station
        self.generation = generation
    }

    /// How long the silent lead-in lasts. `nil` until the engine has the
    /// picture, when its state starts to be about this one.
    var leadSecs: Double? { lock.withLock { lead } }

    var isStopped: Bool { lock.withLock { stopped } }

    /// Note that this picture must not be on the air. True when the engine
    /// already had it.
    func stop() -> Bool {
        lock.withLock {
            stopped = true
            return lead != nil
        }
    }

    /// The engine has the picture. False when it was stopped meanwhile, and
    /// must be cancelled now.
    func taken(leadSecs: Double) -> Bool {
        lock.withLock {
            guard !stopped else { return false }
            lead = leadSecs
            return true
        }
    }

    /// Cancel on the engine. A cancel that fails falls back to the universal
    /// stop, because the one thing this must not do is leave the key down.
    func cancelOnStation() {
        do { try station.cancelPicture() } catch { try? station.pttStopAll() }
    }

    enum Outcome {
        case taken
        /// Stopped, or its call went away. It is not on the air.
        case stopped
        case refused(String)
    }

    /// The picture queue's half. `sameCall` is whether the call Send was
    /// pressed on is still the session's.
    func run(sameCall: () -> Bool) -> Outcome {
        let leadSecs = (try? station.pictureModes())?.leadSecs ?? 0
        guard !isStopped, sameCall() else {
            // Sending would have used up the prepared picture; so does this.
            try? station.discardPicture()
            return .stopped
        }
        do {
            try station.sendPicture()
        } catch {
            return isStopped ? .stopped : .refused(refusalText(error))
        }
        guard sameCall(), taken(leadSecs: leadSecs) else {
            cancelOnStation()
            return .stopped
        }
        return .taken
    }

    private func refusalText(_ error: Error) -> String {
        guard let error = error as? StationError, error.code == StationError.pictureRefusedCode
        else { return SstvSendText.refusal(nil) }
        let refused = (try? station.pictureState())?.refused
        let text = SstvSendText.refusal(refused)
        // The other reasons are whole sentences already. A fault inside the
        // engine is named only by its last-error text.
        guard refused == nil || refused == .engine, !error.detail.isEmpty else { return text }
        return "\(text) \(error.detail)"
    }
}

/// Sending SSTV pictures. The engine refuses to send until the app allows it,
/// and `SstvSettings.sendShown` is the only thing that does.
///
/// Everything here runs on the main thread except `PictureSend.run`, which
/// runs on the picture queue.
extension CallSession {
    /// Tell the station whether it may send pictures: `sstvSettings.sendShown`,
    /// and nothing else. Runs on the calling thread, straight to the station,
    /// as `stopAllTransmit()` does: turning the switch off stops a picture on
    /// the air now. A build without the sender is told nothing.
    func pushPictureAllowed() {
        guard pictureSendingCompiled else { return }
        try? station.setPictureSendingAllowed(sstvSettings.sendShown)
    }

    public var sstvSendAvailability: SstvSendAvailability {
        guard pictureSendingCompiled, sstvSettings.sendShown, status == .answered else {
            return .hidden
        }
        let network = activeCallNetwork ?? .allstar
        guard network == .allstar || network == .echolink else {
            return .blocked(SstvSendText.cannotCarry(network.displayName))
        }
        if txDisabled { return .blocked(SstvSendText.listenOnly) }
        if pictureInProgress || ptt { return .blocked(SstvSendText.onAir) }
        if sstvAiring { return .blocked(SstvSendText.receiving) }
        return .available
    }

    /// A picture is starting or going out, as far as the card knows.
    var pictureInProgress: Bool { sstvOutgoing?.inProgress == true }

    // MARK: - Sending

    /// Send the picture the station has prepared, in `mode`. This keys the
    /// transmitter, so only the sheet's Send button may call it. `completion`
    /// runs once, on the main thread.
    func sendPreparedPicture(
        mode: PictureMode, completion: @escaping (SstvSendResult) -> Void
    ) {
        switch sstvSendAvailability {
        case .available:
            break
        case .blocked(let reason):
            refuse(reason, completion)
            return
        case .hidden:
            let allowed = pictureSendingCompiled && sstvSettings.sendShown
            refuse(SstvSendText.refusal(allowed ? .noCall : .notAllowed), completion)
            return
        }
        // A hangup or a new dial moves the generation on, so a picture meant
        // for this call can never go out on the next one.
        let send = PictureSend(station: station, generation: dialGeneration)
        pictureSend = send
        lastPictureStateRead = nil
        sstvOutgoing = SstvOutgoing(mode: mode.name, totalSecs: mode.seconds, phase: .starting)
        updateSstvClock(callUp: true)
        runPictureWork { [weak self] in
            let outcome = send.run {
                self?.isDialGenerationCurrent(send.generation) ?? false
            }
            sstvOnMain {
                self?.pictureSendReturned(send, outcome)
                if case .refused(let reason) = outcome, !send.isStopped {
                    guard let self else { return completion(.refused(reason)) }
                    self.refuse(reason, completion)
                } else {
                    completion(.started)
                }
            }
        }
    }

    private func refuse(_ reason: String, _ completion: (SstvSendResult) -> Void) {
        lastPictureRefusal = SstvSendRefusal(
            seq: (lastPictureRefusal?.seq ?? 0) + 1, reason: reason)
        completion(.refused(reason))
    }

    private func pictureSendReturned(_ send: PictureSend, _ outcome: PictureSend.Outcome) {
        // Already stopped, or replaced by a newer one: the card has moved on.
        guard send === pictureSend else { return }
        switch outcome {
        case .taken:
            break
        case .stopped:
            // Nobody pressed stop, or `pictureSend` would be gone: its call went.
            endPicture(.callEnded)
        case .refused:
            clearPicture()
            updateSstvClock(callUp: status == .answered)
        }
    }

    // MARK: - Stopping

    /// Stop the picture that is starting or going out. One the engine does
    /// not have yet never goes on the air.
    public func stopPicture() { stopPicture(as: .cancelled) }

    /// Stop the picture, and show `end` as how it ended unless the engine
    /// says it had already ended some other way.
    func stopPicture(as end: PictureEnd) {
        guard pictureInProgress, let send = pictureSend else { return }
        // The note first, then the cancel: see `PictureSend`.
        let engineHadIt = send.stop()
        send.cancelOnStation()
        guard engineHadIt else {
            endPicture(end)
            return
        }
        // The engine had it, so the engine says what became of it. If it
        // still says sending, so does the card, with its Stop button.
        switch (try? send.station.pictureState())?.phase {
        case .ended(_, let actual): endPicture(actual == .cancelled ? end : actual)
        case .idle: endPicture(end)
        case .sending: break
        case nil:
            pictureStateUnreadable(send, callUp: end != .callEnded && status == .answered)
        }
    }

    /// Whether a push-to-talk press now is a press on a picture. The card can
    /// be half a second behind, so once the engine has the picture it is
    /// asked: a press just after the last line has gone is a press to talk.
    func pressMeetsPicture() -> Bool {
        guard pictureInProgress else { return false }
        if pictureSend?.leadSecs != nil { readPictureState(callUp: status == .answered) }
        return pictureInProgress
    }

    /// A picture is starting and the engine does not have it yet, so the
    /// engine cannot hold a key press against it.
    var pictureUnknownToEngine: Bool { pictureInProgress && pictureSend?.leadSecs == nil }

    /// `reconfigure`'s step: the picture belongs to the engine being
    /// replaced. Stop it there, and forget it.
    func dropPictureForNewEngine() {
        if let send = pictureSend {
            _ = send.stop()
            send.cancelOnStation()
        }
        clearPicture()
    }

    // MARK: - Following

    /// The picture's step, from the UI poll and the SSTV clock alike: read
    /// how far it has got at most every 0.5 s, and take its end off the card
    /// after `pictureEndShownSecs`. Reads nothing while no picture is going
    /// out.
    func followPicture(callUp: Bool) {
        guard let outgoing = sstvOutgoing else { return }
        if case .ended(_, let at) = outgoing.phase {
            // The card remembers the end itself: the engine forgets it as
            // soon as another picture is prepared.
            if now().timeIntervalSince(at) >= Self.pictureEndShownSecs { clearPicture() }
            return
        }
        guard !pictureUnknownToEngine else {
            if !callUp { stopPicture(as: .callEnded) }
            return
        }
        if pttSources.contains(.picture) { pictureSend?.seenHoldingKey = true }
        if let last = lastPictureStateRead, now().timeIntervalSince(last) < 0.5 { return }
        readPictureState(callUp: callUp)
    }

    /// How long the card says how a picture ended.
    static let pictureEndShownSecs: TimeInterval = 5

    /// Read the engine's state for a picture it has, and show it.
    func readPictureState(callUp: Bool) {
        guard pictureInProgress, let send = pictureSend, let lead = send.leadSecs else { return }
        lastPictureStateRead = now()
        guard let state = try? send.station.pictureState() else {
            pictureStateUnreadable(send, callUp: callUp)
            return
        }
        send.unreadableSince = nil
        switch state.phase {
        case .sending(_, let sent, let total):
            let phase: SstvOutgoing.Phase =
                sent < lead ? .starting : .sending(sentSecs: sent, totalSecs: total)
            if sstvOutgoing?.phase != phase { sstvOutgoing?.phase = phase }
        case .ended(_, let end):
            endPicture(end)
        case .idle:
            // It ended and a prepare cleared the end before it was read.
            endPicture(callUp ? .cancelled : .callEnded)
        }
    }

    /// The engine has the picture and its state cannot be read. Without this
    /// the card would say "sending" for good, and every press would be a stop.
    ///
    /// A picture ends with its call. While the call is up, the key says
    /// whether the picture is still going: the engine holds the key for the
    /// whole of it. A snapshot from before the picture took the key looks the
    /// same as one from after it let go, so a key that is up counts only once
    /// the picture has been seen holding it or has been stopped, or the reads
    /// have failed for `pictureUnreadableSecs`. How it ended is not known, so
    /// it is shown as stopped, never as sent.
    private func pictureStateUnreadable(_ send: PictureSend, callUp: Bool) {
        guard callUp, isDialGenerationCurrent(send.generation) else {
            endPicture(.callEnded)
            return
        }
        let since = send.unreadableSince ?? now()
        send.unreadableSince = since
        guard let sources = (try? send.station.readSnapshot())?.pttSources else { return }
        if sources.contains(.picture) {
            send.seenHoldingKey = true
        } else if send.seenHoldingKey || send.isStopped
            || now().timeIntervalSince(since) >= Self.pictureUnreadableSecs
        {
            endPicture(.cancelled)
        }
    }

    /// How long the state must stay unreadable before a key that was never
    /// seen down counts as let go.
    static let pictureUnreadableSecs: TimeInterval = 1

    private func endPicture(_ end: PictureEnd) {
        pictureSend = nil
        sstvOutgoing?.phase = .ended(end, at: now())
    }

    private func clearPicture() {
        pictureSend = nil
        if sstvOutgoing != nil { sstvOutgoing = nil }
    }
}
