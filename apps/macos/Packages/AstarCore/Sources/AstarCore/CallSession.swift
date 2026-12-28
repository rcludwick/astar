// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import Foundation
import Observation

/// One stop the engine forced on the transmitter. Every source that was
/// holding is latched by it and must release before it can key again; the UI
/// uses this to say why the radio went quiet.
public struct PTTForcedStop: Equatable, Sendable {
    /// The engine's forced-stop sequence number; it only ever increases on a station.
    public let seq: UInt32
    /// The sources that were holding when it fired.
    public let sources: StationPTTSourceSet
    public let reason: StationPTTForcedReason
    /// The time-out in force when it fired, for "Transmit stopped after n minutes".
    public let txTimeoutSeconds: Int
    /// When the session first saw it.
    public let at: Date

    public init(
        seq: UInt32, sources: StationPTTSourceSet, reason: StationPTTForcedReason,
        txTimeoutSeconds: Int, at: Date
    ) {
        self.seq = seq
        self.sources = sources
        self.reason = reason
        self.txTimeoutSeconds = txTimeoutSeconds
        self.at = at
    }
}

/// Observable view-model wrapping a `Station` behind a poll loop. SwiftUI
/// views observe the properties they read (`@Observable`), and `poll()`
/// advances them from one snapshot. Every stored property that is not view
/// state (the station, timers, closures, caches, stores, locks, tokens) is
/// `@ObservationIgnored`, so no view is redrawn for it.
///
/// Poll + snapshot only (no callbacks). Secrets flow in at connect, never stored.
@Observable
public final class CallSession {
    public private(set) var status: IaxStatus = .idle {
        didSet { statusWrites += 1 }
    }
    /// Every write to `status`, equal values included. Observation skips an
    /// equal write on its own, so only this can show that `poll()` still
    /// writes on change alone (astar-3e04). Not observed.
    @ObservationIgnored private(set) var statusWrites = 0
    public private(set) var ptt = false
    /// Which PTT sources the engine's arbiter says are holding the key right
    /// now, from the snapshot. `ptt` above is their OR; this says *who*, so a
    /// press of the on-screen button can act as stop while another source holds.
    public private(set) var pttSources: StationPTTSourceSet = []
    /// The most recent stop the engine forced (transmit time-out or Bluetooth
    /// lease expiry), published once per engine sequence number so a banner
    /// or VoiceOver announcement fires once per event, not once per poll.
    public private(set) var lastForcedStop: PTTForcedStop?
    /// The one app-wide transmit time-out, whole seconds in 60...600. Mirrors
    /// what was last pushed to the station; there is no Off.
    public private(set) var txTimeoutSeconds: Int = AudioSettings.defaultTxTimeoutSeconds
    /// The AllStarLink sign-in method (`AllStarSignIn`), applied to the
    /// station and kept in preferences by `setSignInMethod(_:)`.
    public private(set) var signInMethod: PortalAuth = AllStarSignIn.defaultMethod
    public private(set) var remotePTT = false
    /// Whether the far end is currently talking. Derived from the rx audio level
    /// (gated, with hangover) OR'd with `remotePTT` — most AllStar nodes never
    /// send RADIO_KEY, so `remotePTT` alone misses incoming audio. This is the
    /// reliable "receiving" signal for the RX meter and the menu-bar star.
    public private(set) var receiving = false
    /// High-churn telemetry (VU levels, RTT) lives on its own observable so its
    /// ~20 Hz updates re-render only the meter views, never every view watching
    /// the session (astar-3e04 — the old layout saturated the main thread).
    public let meters = CallMeters()
    /// Negotiated voice codec of the active call, or `nil` while idle / still
    /// negotiating (astar-eb6c). The status card names it via `badge` whenever
    /// set — green-tinted when `.slin16` (wideband) is live (astar-ef35).
    public private(set) var negotiatedFormat: VoiceFormat?
    /// Which mic noise-reduction chain is actually running, as a short line
    /// — `"Neural (48 kHz)"`, `"Filter + gate (device 44.1 kHz)"`, `"Off"`.
    /// Empty when no mic lane is open, so the UI hides the row rather than
    /// telling someone "not capturing".
    ///
    /// Read-only, and reported rather than inferred. The neural stage needs
    /// a 48 kHz capture device; one that cannot offer 48 kHz silently falls
    /// back to the classical chain, which without this line is
    /// indistinguishable from a bug.
    public private(set) var denoiseSummary: String = ""
    /// The live (or predicted) mic noise-reduction chain. UI branches on
    /// this; `denoiseSummary` is for display only. The neural strength mix
    /// exists only on `.neural`, because there is no wet path to mix against
    /// on the classical chain.
    public private(set) var denoiseChain: DenoiseChain = .notCapturing
    /// Digits already sent of the active `sendDTMF(sequence:)` command
    /// (astar-7d21); `0` when no sequence is playing. The dialpad dims the
    /// played prefix from this.
    public private(set) var dtmfPlayed = 0
    /// Total digits of the active `sendDTMF(sequence:)` command; `0` when no
    /// sequence is playing — the falling edge to 0 is the dialpad's
    /// "sequence finished" signal.
    public private(set) var dtmfTotal = 0

    /// Whether the engine can dial M17 (iax-f2b8 Task 8): mirrors the
    /// snapshot's `m17Available` flag — the M17 codec resolved, M17 session support
    /// compiled into the running engine. Gates the M17 network/picker
    /// (`Network.available(m17:)`) until the build actually supports it.
    /// Edge-guarded in `poll()` like the rest of this observed state.
    public private(set) var m17Available = false

    /// Whether the engine can dial D-Star (iax-4c8e): mirrors the snapshot's
    /// `dstarAvailable` flag. Gates the D-Star picker segment
    /// (`Network.available(m17:dstar:)`).
    ///
    /// Unlike `m17Available` this usually reports HARDWARE, not a build: with
    /// the dongle chosen (the default) it is true only while a ThumbDV is
    /// attached. With the software vocoder chosen (`dstarVocoder`), it is true
    /// exactly when the build contains it. The engine memoizes the probe process-wide, so a
    /// dongle plugged in after launch does not appear until the next one.
    public private(set) var dstarAvailable = false

    /// Whether the engine can link System Fusion: mirrors the snapshot's
    /// `ysfAvailable` flag. Gates the YSF picker segment
    /// (`Network.available(m17:dstar:ysf:)`).
    ///
    /// Hardware, not a build — and the SAME hardware `dstarAvailable`
    /// reports, read through the same probe, so the two always agree. YSF
    /// voice is AMBE+2 from the same ThumbDV.
    public private(set) var ysfAvailable = false

    /// The callsign of the most recently heard YSF transmission, or `nil`.
    /// **Last heard, not talking now** — it persists past end-of-transmission
    /// (`ysfReceiving` is what says whether a transmission is in progress).
    /// Cleared when the link ends.
    public private(set) var ysfLastHeard: String?

    /// `true` while a YSF transmission is in progress. Unlike AllStar's
    /// `receiving`, this is not inferred from audio level — the frame header
    /// says so directly.
    public private(set) var ysfReceiving = false

    /// The YSF link's state, or `nil` when no link is live.
    public private(set) var ysfLink: YSFState.Link?

    /// Set when the reflector is sending a mode astar cannot decode — VW
    /// (full-rate voice) or data frames.
    ///
    /// Worth surfacing rather than logging. astar decodes DN only, and a
    /// reflector carrying VW is otherwise indistinguishable from a broken
    /// one: a link that says `linked`, a counter that climbs, and silence.
    /// This is the sentence that explains it.
    public private(set) var ysfUnsupportedMode: YSFState.UnsupportedMode?

    /// Whether the engine can link NXDN: mirrors the snapshot's
    /// `nxdnAvailable` flag. Gates the NXDN picker segment
    /// (`Network.available(m17:dstar:ysf:nxdn:)`).
    ///
    /// Hardware, not a build — and the SAME hardware `dstarAvailable` and
    /// `ysfAvailable` report, read through the same probe, so all three
    /// always agree. NXDN voice is AMBE+2 from the same ThumbDV.
    public private(set) var nxdnAvailable = false

    /// The id of the most recently heard NXDN transmission, or `nil`.
    ///
    /// A NUMBER, not a callsign: an `NXDND` frame carries `srcId` and no
    /// callsign at all. **Last heard, not talking now** — it persists past
    /// end-of-transmission (`nxdnReceiving` is what says whether a
    /// transmission is in progress). Cleared when the link ends.
    public private(set) var nxdnLastHeard: String?

    /// `true` while an NXDN transmission is in progress. Like YSF's and
    /// unlike AllStar's `receiving`, this is not inferred from audio level —
    /// the frame header says so directly.
    public private(set) var nxdnReceiving = false

    /// The NXDN link's state, or `nil` when no link is live.
    public private(set) var nxdnLink: NXDNState.Link?

    /// Whether the engine can link DMR: mirrors the snapshot's
    /// `dmrAvailable` flag. Gates the DMR picker segment
    /// (`Network.available(m17:dstar:ysf:nxdn:dmr:)`).
    ///
    /// Hardware, not a build — and the SAME hardware `dstarAvailable`,
    /// `ysfAvailable` and `nxdnAvailable` report, read through the same
    /// probe, so all four always agree. DMR voice is AMBE+2 from the same
    /// ThumbDV.
    public private(set) var dmrAvailable = false

    /// The id of the most recently heard DMR transmission, or `nil`.
    ///
    /// A NUMBER, not a callsign: a `DMRD` frame carries `srcId` and no
    /// callsign at all, so naming the sender would be a radioid.net lookup
    /// astar does not hold. **Last heard, not talking now** — it persists past
    /// end-of-transmission (`dmrReceiving` is what says whether a transmission
    /// is in progress). Cleared when the link ends.
    ///
    /// **Attacker-controlled**: it is whatever the transmitting station put on
    /// the wire. Render it as text, never as markup.
    public private(set) var dmrLastHeard: String?

    /// `true` while a DMR transmission is in progress. Like NXDN's and YSF's
    /// and unlike AllStar's `receiving`, this is not inferred from audio level
    /// — the frame header says so directly.
    public private(set) var dmrReceiving = false

    /// The DMR link's state, or `nil` when no link is live.
    ///
    /// Longer-lived than the others' link enums: a homebrew login is a
    /// conversation (login, authenticate, configure), and an operator watching
    /// a connect hang is owed which round trip stalled.
    public private(set) var dmrLink: DMRState.Link?

    /// Whether the engine was built with P25: mirrors the snapshot's
    /// `p25Available` flag. Gates the P25 picker segment
    /// (`Network.available(…, p25:)`) and every P25 dial.
    ///
    /// A BUILD fact, not a hardware one, like `m17Available`: P25 Phase 1
    /// voice is IMBE, which astar decodes in software, and no DVSI stick
    /// astar supports can do IMBE at all. When it is `false` the directory
    /// still lists P25 rows, and nothing dials them.
    public private(set) var p25Available = false

    /// The radio ID of the most recently heard P25 transmission, or `nil`.
    ///
    /// **Last heard, not talking now** — it persists past end-of-transmission
    /// (`p25Receiving` says whether one is in progress). Cleared when the
    /// link ends.
    ///
    /// **Attacker-controlled**: it is whatever the transmitting station put
    /// on the wire. Render it as text, never as markup.
    public private(set) var p25LastHeard: String?

    /// `true` while a P25 transmission is in progress, encrypted or not. The
    /// voice records say so directly; this is not inferred from audio level.
    public private(set) var p25Receiving = false

    /// `true` while the over IN PROGRESS is encrypted — the engine's own
    /// flag, which it clears when the over ends. astar never decrypts: an
    /// encrypted over is muted, so while this is set `receiving` stays off
    /// (nothing is playing) and the talker line says why.
    public private(set) var p25Encrypted = false

    /// Whether the most recent P25 over was encrypted — `p25Encrypted`,
    /// latched past the end of the over and released when the next one
    /// starts. What keeps "Encrypted" on the last-heard line after the
    /// engine has cleared its flag, so a silent talker line still says why
    /// nothing was heard. Read only when `lastHeardNote` is worked out, so
    /// no view observes it.
    @ObservationIgnored private var p25LastOverEncrypted = false

    /// The talkgroup the dial named, kept for display only, or `nil` when the
    /// dial named none (a typed `host:port`, or a directory row whose id is
    /// not a number). A P25Reflector relays one talkgroup and nothing astar
    /// sends names it, so this is a LABEL and never reaches the engine.
    public private(set) var p25Talkgroup: UInt32?

    /// The P25 link's state, or `nil` when no link is live.
    public private(set) var p25Link: P25State.Link?

    /// The P25 target whose link was LOST — it timed out with nothing heard,
    /// or a receive error ended it — or `nil`. Set on the poll that sees the
    /// link go `failed`, so the popover can say "P25 link lost" rather than
    /// a bare "Call ended", and offer to dial the same target again. Cleared
    /// by the next dial, on any network.
    public private(set) var p25LostTarget: String?

    // MARK: EchoLink state (the logic is in CallSession+EchoLink.swift)

    /// Whether the engine was built with EchoLink: mirrors the snapshot's
    /// `echolinkAvailable` flag and gates the EchoLink picker segment
    /// (`Network.available(m17:dstar:ysf:nxdn:dmr:echolink:)`). A build fact,
    /// not a hardware one: EchoLink voice is GSM in software.
    public internal(set) var echolinkAvailable = false

    /// Where the EchoLink directory login stands, from the engine's state.
    /// `failed` covers both a final refusal and "no server answered, still
    /// retrying"; ``echolinkLoginRefused`` says which.
    public internal(set) var echolinkLogin: EchoLinkLoginState = .loggedOut

    /// The engine's sentence for a failed login, or `nil`. Never the
    /// password: the engine has no field it could occupy.
    public internal(set) var echolinkLoginError: String?

    /// `true` while the engine is backing off after no directory server
    /// answered and will try again by itself — the state document's
    /// `retrying`. See ``echolinkLoginRefused``.
    public internal(set) var echolinkLoginRetrying = false

    /// One line saying where the login stands: "Logged in as KX7ABC", the
    /// engine's last error, or what is in progress. Empty while logged out
    /// with nothing to say.
    public internal(set) var echolinkStatusLine: String = ""

    /// The directory's station list, refreshed while logged in. Empty
    /// otherwise.
    ///
    /// **Attacker-controlled**: every callsign and description is whatever
    /// that station's operator registered. Render as text, never as markup.
    public internal(set) var echolinkStations: [EchoLinkStationEntry] = []

    /// Where the EchoLink call stands, or `nil` with no call in hand.
    public internal(set) var echolinkLink: EchoLinkLink?

    /// The far station's callsign while a call is in hand. Comes from the far
    /// station: render it as text.
    public internal(set) var echolinkPeer: String?

    /// The far station's information text, or `nil` until it sends one.
    /// Comes from the far station: render it as text.
    public internal(set) var echolinkInfo: String?

    /// The call's text chat, oldest first. Cleared when the call ends.
    /// Comes from the far station: render every line as text.
    public internal(set) var echolinkChat: [EchoLinkChatLine] = []

    /// Why the engine stopped transmitting on its own, a plain sentence:
    /// the 10-minute transmit cap ends an over that runs that long. `nil`
    /// otherwise; the next over clears it, and so does the end of the call.
    public internal(set) var echolinkNotice: String?

    /// Where an on-demand refresh of the station list stands, for the
    /// pane's Refresh control. See ``echolinkRefreshStations()``.
    public internal(set) var echolinkRefresh: EchoLinkRefreshState = .idle

    /// When a fresh station list was last asked for. For 15 s after, the
    /// list is re-read every second rather than every
    /// `echolinkStationsRefreshInterval`, so the new one shows promptly.
    @ObservationIgnored var echolinkRefreshAskedAt: Date?
    /// Bumped by each refresh, so a stale reset of `echolinkRefresh` after
    /// its few seconds on screen leaves a newer one alone.
    @ObservationIgnored var echolinkRefreshToken = 0

    /// The far station, once it has talked on this call — what `lastHeard`
    /// shows on EchoLink. **Last heard, not talking now**, like every other
    /// network's talker field. Cleared when the call ends.
    public internal(set) var echolinkTalker: String?

    /// The callsign to log in to EchoLink as, persisted under
    /// `echolink.callsign`. Prefilled from the operator callsign when nothing
    /// is saved yet. Not a secret.
    public var echolinkCallsign: String = "" {
        didSet {
            guard echolinkCallsign != oldValue else { return }
            prefs.set(echolinkCallsign, forKey: Self.echolinkCallsignKey)
        }
    }

    /// The location text other stations see beside the callsign, persisted
    /// under `echolink.location`. Pushed to the engine on change (off the
    /// main thread) and before every login.
    public var echolinkLocation: String = "" {
        didSet {
            guard echolinkLocation != oldValue else { return }
            prefs.set(echolinkLocation, forKey: Self.echolinkLocationKey)
            pushEchoLinkLocation()
        }
    }

    /// "Log in automatically", persisted under `echolink.autoLogin`, for
    /// ``echolinkCallsign``. **`false` until the operator ticks it**, and
    /// only ever set while that callsign has a password saved: by a login by
    /// hand once its password is saved, or by `setEchoLinkAutoLogin(_:)`.
    /// Forgetting the password clears it. Read-only outside AstarCore for
    /// that reason. Not exported:
    /// `echolink.` is not one of `ConfigArchive`'s settings prefixes, so a
    /// config handed to someone else cannot log them in.
    public internal(set) var echolinkAutoLogin: Bool = false {
        didSet {
            guard echolinkAutoLogin != oldValue else { return }
            prefs.set(echolinkAutoLogin, forKey: Self.echolinkAutoLoginKey)
        }
    }

    /// The form's Keychain sentence — "Couldn’t save to the Keychain." or
    /// "Couldn’t remove it from the Keychain." — or `nil` when the last
    /// Keychain write went through. Never carries the password.
    public internal(set) var echolinkKeychainMessage: String?

    /// The login by hand waiting on its result, or `nil`. See
    /// `EchoLinkPendingLogin`. Main thread only.
    @ObservationIgnored var echolinkPendingLogin: EchoLinkPendingLogin?

    /// Which callsigns have an EchoLink password in the Keychain: keys only,
    /// never a password. Read once by `refreshEchoLinkSavedCallsigns()` and
    /// kept up to date by every save and removal, so asking "is one saved?"
    /// on each keystroke never reaches the Keychain.
    public internal(set) var echolinkSavedCallsigns: Set<String> = []

    /// Counts changes to the node directory (favorites and recents), so views
    /// can follow a store that is not itself observable: a star toggled in
    /// the EchoLink station browser shows on the dial row's star, and the
    /// reverse. Bumped by every directory write that goes through the session.
    public private(set) var directoryChangeCount = 0

    /// Counts logins started, so a login's late answer from the worker can
    /// tell whether a newer one has replaced it. Main thread only.
    @ObservationIgnored var echolinkLoginToken = 0

    /// Where EchoLink passwords are read from at login, or `nil` for a
    /// session that was never given one. A STORE, never a value, for the
    /// reason `dmrPasswords` is one.
    let echolinkPasswords: EchoLinkCredentialStore?

    /// Runs the blocking EchoLink calls (login, logout, chat, location) off
    /// the main thread, in order. A serial queue in production; tests swap in
    /// one that runs inline.
    @ObservationIgnored var echolinkWorker: (@escaping () -> Void) -> Void = { work in
        CallSession.echolinkQueue.async(execute: work)
    }
    static let echolinkQueue = DispatchQueue(label: "astar.echolink", qos: .userInitiated)

    /// How many EchoLink login/logout requests are queued or running. While
    /// one is, `poll()` leaves the login fields alone, so the engine's
    /// not-yet-updated state cannot flip the UI back. Main thread only.
    @ObservationIgnored var echolinkPendingRequests = 0
    /// How many logouts are queued or running. A counter, not a flag, so the
    /// first of two queued logouts finishing does not end "logging out"
    /// while the second is still to run. Main thread only.
    @ObservationIgnored var echolinkLogoutsPending = 0
    /// `true` while any logout is queued or running.
    var echolinkLoggingOut: Bool { echolinkLogoutsPending > 0 }
    /// When the station list was last read, or `nil` to read it on the next
    /// poll. Main thread only.
    @ObservationIgnored var echolinkStationsReadAt: Date?

    /// Whether the operator has opted in to BrandMeister. **Persisted, and
    /// `false` until they say otherwise.**
    ///
    /// BrandMeister is a private network: its operators set the terms, decide
    /// what counts as a violation, and have permanently blocked accounts.
    /// astar is a third-party client and cannot tell an operator whether
    /// connecting this way is within those rules, so it does not put them
    /// there without an explicit, informed tick — see
    /// `docs/design/dmr-networks.md` §"What the gate looks like" for the
    /// wording, and `dmr-brandmeister-position.md` for what BrandMeister's own
    /// material did and did not say when it was checked on 2026-09-07.
    ///
    /// Never pre-ticked, never inferred from anything else (not from a saved
    /// password, not from a dial), and never exported: `dmr.` is not one of
    /// `ConfigArchive`'s settings prefixes, so a config handed to a friend
    /// cannot consent on their behalf.
    public var brandmeisterConsent: Bool = false {
        didSet {
            guard brandmeisterConsent != oldValue else { return }
            prefs.set(brandmeisterConsent, forKey: Self.brandmeisterConsentKey)
        }
    }
    private static let brandmeisterConsentKey = "dmr.brandmeisterConsent"

    /// The MY callsign of the most recently heard D-Star transmission, or
    /// `nil` until one arrives. **Last heard, not talking now** — it persists
    /// past end-of-transmission by design (`receiving` is what says whether
    /// audio is flowing). Cleared when the session ends.
    public private(set) var dstarTalker: String?
    /// The most recent D-Star slow-data free-text message, or `nil` if none
    /// has arrived. Persists like `dstarTalker`.
    ///
    /// **Attacker-controlled**: it is typed by whoever is transmitting on the
    /// reflector. Render it as text, never as markup, and never interpret it.
    public private(set) var dstarSlowText: String?
    /// The DExtra link's own state, or `nil` when no D-Star session is live.
    public private(set) var dstarLink: DStarState.Link?

    /// The callsign of the most recently heard M17 transmission — the LSF
    /// source address of the last stream off the reflector — or `nil` until
    /// one arrives. **Last heard, not talking now**, exactly like
    /// `dstarTalker` and `ysfLastHeard`. Cleared when the session ends.
    public private(set) var m17Talker: String?

    /// The M17 reflector link's own state, or `nil` when no session is live.
    public private(set) var m17Link: M17State.Link?

    /// Who most recently keyed up on the network this call is on, or `nil`.
    ///
    /// ONE property for every digital-voice network: it is `dstarTalker` on
    /// D-Star, `ysfLastHeard` on System Fusion, `m17Talker` on M17, and `nil`
    /// on AllStar, which carries no talker identity in its audio path (a node
    /// number is who you dialled, not who is speaking). A new network feeds
    /// it by adding an arm to `refreshLastHeard()` and returning `true` from
    /// `Network.isDigitalVoice` — nothing in the UI changes.
    ///
    /// **Last heard, not talking now**: every source persists past
    /// end-of-transmission on purpose. `remotePTT`/`ysfReceiving` are what
    /// say whether a transmission is in progress.
    ///
    /// **Attacker-controlled**: it is whatever callsign whoever keyed up put
    /// on the wire. Render it as text, never as markup.
    public private(set) var lastHeard: String?

    /// A short qualifier for `lastHeard`, or `nil`: today only "Encrypted",
    /// when the most recent P25 over was encrypted and so muted. It stays
    /// after that over ends and goes when the next one starts. The popover
    /// appends it to the talker line; it never names a key or an algorithm.
    public private(set) var lastHeardNote: String?

    /// The last few stations heard on the live digital link, newest first.
    ///
    /// The list behind `lastHeard`: same source, same rules, more than one
    /// row. It holds at most ``heardHistoryLimit`` entries, and only rows from
    /// the network `activeCallNetwork` names — a callsign heard on a Fusion
    /// link a minute ago is not part of the M17 link that is up now.
    ///
    /// **Last heard, not talking now**: a row persists past
    /// end-of-transmission, exactly like `lastHeard`. `remotePTT` and the
    /// per-network `*Receiving` flags are what say a transmission is in
    /// progress.
    ///
    /// Ages are rounded down to whole seconds, so the list publishes when the
    /// displayed age changes rather than once per poll.
    ///
    /// **Attacker-controlled**: every callsign is whatever whoever keyed up
    /// put on the wire. Render as text, never as markup, and interpret
    /// nothing.
    public private(set) var heardHistory: [HeardEntry] = []

    /// How many rows ``heardHistory`` keeps. Three is what the popover has
    /// room for without pushing the controls off the bottom.
    public static let heardHistoryLimit = 3

    /// The node most recently dialed (set at `connect`, cleared at `disconnect`).
    /// Surfaces who we're connected to — e.g. the menu-bar right-click menu.
    /// Display should still gate on `status`, since a stale value can outlive a
    /// remote hangup.
    public private(set) var dialedNode: String?

    /// The network the active/most-recent dial went out on (astar-9b3e). Set
    /// at successful dial dispatch, cleared alongside `dialedNode` wherever
    /// that clears — same "can outlive the call" caveat applies.
    public private(set) var activeCallNetwork: Network? {
        didSet { activeCallNetworkWrites += 1 }
    }
    /// Every write to `activeCallNetwork`, equal values included. Observation
    /// reports only a change, and a test must be able to tell "never written"
    /// from "written with the value it already had" (a stale dial's teardown
    /// must not write at all). Not observed: nothing redraws for it.
    @ObservationIgnored private(set) var activeCallNetworkWrites = 0

    /// User-facing message for a dial that went out but was never answered
    /// (astar-9f48). The core reports its give-up as a plain `.hangup` — the
    /// `Failed{reason}` detail doesn't cross the FFI — so `poll()` detects the
    /// edge: `.dialing` observed, then hangup/idle without ever reaching
    /// `.answered`. Cleared on the next dial attempt and on a successful answer;
    /// never set for a user-initiated `disconnect()`.
    public private(set) var lastDialFailure: String?
    /// A speaker or mic whose stream stopped for good, in plain words —
    /// "Speaker stopped: B02PTT-6522" — or `nil` while both are working
    /// (astar-hfpout). The engine rebuilds a stream whose device changes under
    /// it by itself; this is set only once that has failed, so a call is
    /// never silently deaf.
    public private(set) var audioDeviceWarning: String?
    /// What the speaker monitor is doing, refreshed on the poll tick that
    /// drives the level meters (publish-on-change). `.playing` is the
    /// monitor stream's state, not the call's: never read it as "in a call".
    public internal(set) var monitorState: MonitorStatus = .off
    /// Whether the speaker monitor is muted. Live-only: never saved, and the
    /// engine starts unmuted.
    public internal(set) var monitorMuted = false

    /// The USB serials of the vocoder sticks this Mac trusts (Settings →
    /// Vocoders), as last handed to the station: one trust entry each, a
    /// DVstick 33's tagged `=AMBE3003` (``TrustedVocoder/trustEntry``). Read from
    /// `UserDefaultsVocoderTrustStore` over this session's defaults at init;
    /// changed only through `applyVocoderTrust(_:)`. Empty means the engine
    /// opens no vocoder at all, which is what turns "D-Star is unavailable"
    /// into "add a vocoder" in the connect refusal.
    public private(set) var vocoderSerials: [String]

    /// Which trusted stick is tried first (Settings → Hardware), as last
    /// handed to the station: `"auto"` or a serial. Read from
    /// `StickChoiceSettings` at init; changed only through
    /// `applyStickChoice(stick:chips:)`.
    public private(set) var stickChoice: String

    /// Which vocoder D-Star uses (Settings → Vocoders), as last handed to the
    /// station: the dongle unless the operator chose software. Read from
    /// `DStarVocoderPreference` over this session's defaults at init; changed
    /// only through `applyDStarVocoder(_:)`. D-Star only.
    public private(set) var dstarVocoder: DStarVocoder

    /// Which vocoder P25 uses (Settings → Vocoders), as last handed to the
    /// station: OP25's IMBE unless the operator chose vocals. Read from
    /// `P25VocoderPreference` at init; changed only through `applyP25Vocoder(_:)`.
    public private(set) var p25Vocoder: P25Vocoder
    /// M17's Codec 2: astar's own unless the operator chose the reference.
    /// Read from `M17VocoderPreference` at init; changed only through
    /// `applyM17Vocoder(_:)`.
    public private(set) var m17Vocoder: M17Vocoder

    /// The engine's sentence when the chosen P25 vocoder could not be used and
    /// the live link fell back to OP25; `nil` otherwise and with no link.
    public private(set) var p25VocoderNotice: String?

    /// Mic voice compression (dynamics) is engaged. Mirrors the station; toggled
    /// from the dialing page. Persisted via the audio store.
    public private(set) var compression = false
    /// Compression strength (0…1) applied when `compression` is on. Default 0.90
    /// reproduces today's feel. Persisted via the audio store.
    public private(set) var compressionLevel: Float = 0.90
    /// Neural noise-reduction strength (0…1; `1.0` = full, `0.0` = bypass).
    /// RNNoise has no strength parameter of its own, so this drives a
    /// delay-compensated dry/wet mix in the engine — and it does nothing
    /// while the classical filter+gate chain is running, which
    /// `denoiseSummary` names.
    public private(set) var denoiseStrength: Float = 1.0
    /// TX trim (0…4, 1.0 = unity): the always-on final TX gain stage after
    /// compression.
    public private(set) var txTrim: Float = 1.0
    /// Mic noise reduction (denoise) is engaged. Persisted via the audio store.
    public private(set) var noiseReduction = false
    /// RX/output compression (automatic leveling of the received audio,
    /// iax-a4e7) is engaged. Shared across networks — listener-side, not
    /// part of the per-network M17 TX override. Persisted via the audio store.
    public private(set) var rxCompression = false
    /// RX/output compression strength (0…1) applied when `rxCompression` is
    /// on. Default 0.90. Persisted via the audio store.
    public private(set) var rxCompressionLevel: Float = 0.90
    /// RX jitter buffer (iax-rxjb): received AllStarLink audio is played out
    /// of the adaptive buffer that rides out network timing. ON by default —
    /// without it any inter-arrival gap longer than one device callback is an
    /// audible hole. Shared across networks like the RX compressor, though
    /// only the IAX2 path carries the sender clock it schedules against.
    /// Persisted via the audio store.
    public private(set) var rxJitterBuffer = true
    /// Floor of the RX jitter buffer's adaptive depth, ms (Asterisk's
    /// `target_extra`, default 40). Persisted via the audio store.
    public private(set) var rxJitterMinMS = 40
    /// Ceiling of the RX jitter buffer's adaptive depth, ms (Asterisk's
    /// `max_jitterbuf`, default 200). Persisted via the audio store.
    public private(set) var rxJitterMaxMS = 200
    /// Voice-activated PTT: when on, `poll()` keys/unkeys from the mic level
    /// (see `VoxGate`). Persisted via the audio store.
    public private(set) var voxEnabled = false
    /// VOX trigger level (dBFS): mic loudness (the snapshot's 50 ms mean power,
    /// `voxDB`) at/above which VOX keys. Mirrors the `VoxGate` threshold;
    /// adjustable from the quick-settings slider. Persisted (`VoxThreshold`).
    public private(set) var voxThresholdDBFS: Float = VoxThreshold.defaultDBFS
    /// VOX hang time (ms): how long PTT stays keyed after the mic drops below the
    /// threshold, bridging brief speech pauses. Mirrors the `VoxGate` hangover;
    /// adjustable from the quick-settings slider. Persisted.
    public private(set) var voxHangtimeMS: Int = 500
    /// Listen-only (monitor) mode. When set, every transmit path — hold-to-talk,
    /// the Spacebar, VOX, and the serial handset — is hard-muted so the radio
    /// never keys. Useful for monitoring a repeater, especially with VOX on.
    /// Persisted via the audio store.
    public private(set) var txDisabled = false
    /// Full-duplex audio. When false (default, half-duplex), VOX won't key while
    /// `receiving` — preventing speaker bleed (e.g. the parrot's playback) from
    /// feeding back. Enable for headphones. Persisted via the audio store.
    public private(set) var fullDuplex = false
    /// Selected mic-profile id (the live choice); `nil` = the built-in Default
    /// (unfiltered). Mirrors the active config; drives the mic-profile pickers.
    public private(set) var micProfileID: String?
    /// The saved mic-profile library (drives the pickers + the Settings list).
    /// Republished on save/rename/delete.
    public private(set) var micProfiles: [MicProfile] = []

    /// When the current continuous transmission started (the instant `ptt` rose
    /// to true), or `nil` while unkeyed. Set on the key edge and cleared on the
    /// unkey edge in `poll()`, so the talk timer measures *this* over-the-air
    /// hold and resets every unkey — mirroring the repeater's TOT. Observed so
    /// the dot updates as the poll loop advances it.
    public private(set) var keyedSince: Date?

    /// True while a connect attempt is in flight. Lets the UI show progress and
    /// disable the Connect button to prevent double-taps. Mutated on the main
    /// thread only (see `setConnecting`).
    public private(set) var isConnecting = false

    /// What a Bluetooth PTT press does with no call up: start a dial, and say
    /// whether one started. See `BluetoothPTTSink.onIdlePress`. Main thread only.
    @ObservationIgnored public var onIdlePress: (() -> Bool)?

    /// True while Settings or the setup wizard is on screen. The app sets it
    /// from its navigation. See `SetupPaneButtonRule`: with it set, a press with
    /// no call up dials nothing and the repeater keys do nothing.
    @ObservationIgnored public var setupPaneOpen = false

    // MARK: - Recording

    /// A recording is running (or a start has been asked for and not yet
    /// refused). Main thread only.
    public private(set) var recording = false
    /// How long the current recording has run, in whole seconds, as the
    /// engine last reported it.
    public private(set) var recordingElapsedSeconds = 0
    /// Why the last recording could not start, or stopped by itself (disk
    /// low, folder gone). Cleared on the next start.
    public private(set) var recordingError: String?
    /// How and where to record. Saved through the recording store on change.
    public var recordingSettings: RecordingSettings {
        didSet {
            if recordingSettings != oldValue { recordingStore.save(recordingSettings) }
            // A folder or limit change waits for the next press.
            if oldValue.debugMode, !recordingSettings.debugMode {
                stopPacketCapture(callEnded: false)
                clearPacketLogError()
            }
        }
    }
    /// A packet capture is running (or a start has been asked for and not
    /// yet refused). Main thread only.
    public private(set) var packetCapturing = false
    /// Why the capture could not start, or stopped by itself (folder
    /// unusable, disk full, size limit). It outlasts the call it happened on,
    /// and clears on the next start, the next answered call, or Debug mode
    /// going off.
    public private(set) var packetLogError: String?
    /// Bytes the packet logs take up, as the engine last reported it.
    public private(set) var packetLogUsedBytes: Int64 = 0
    @ObservationIgnored private var lastPacketLogStateRead: Date?
    /// Counts starts and cleared errors, so a late answer from a refused
    /// start or a stop can tell it no longer speaks for what is on screen.
    @ObservationIgnored private var packetCaptureToken = 0
    /// Starts dispatched but not yet finished. The engine's state still
    /// describes the moment before them, so it is not read meanwhile.
    @ObservationIgnored private var packetCaptureWorkInFlight = 0

    /// Whether a press of the capture button would do anything: stop the
    /// capture running, or start one because Debug mode is on and a call is
    /// answered and staying. A dial in flight is about to replace that call.
    public var packetCapturePressable: Bool {
        packetCapturing
            || (recordingSettings.debugMode && status == .answered && dialNetworkInFlight == nil)
    }

    /// Capture the answered call's packets, or stop the capture running.
    /// Does nothing when `packetCapturePressable` is false. Main thread (a UI
    /// action).
    public func togglePacketCapture() {
        if packetCapturing {
            stopPacketCapture(callEnded: false)
        } else if packetCapturePressable {
            startPacketCapture()
        }
    }

    /// Ask the engine to start capturing, off the main thread: this starts a
    /// writer thread and can wait on one stopping. `packetCapturing` turns on
    /// at once, so the button answers the click; a refusal turns it back off
    /// with the engine's reason.
    private func startPacketCapture() {
        packetCapturing = true
        clearPacketLogError()
        lastPacketLogStateRead = nil
        let token = packetCaptureToken
        let settings = recordingSettings
        let offset = Int32(clamping: TimeZone.current.secondsFromGMT())
        let station = self.station
        packetCaptureWorkInFlight += 1
        runRecordingWork { [weak self] in
            var failure: String?
            do {
                try station.packetLogConfigure(
                    enabled: true, directory: settings.packetLogFolder,
                    maxBytes: settings.packetLogMaxBytes, utcOffsetSeconds: offset)
            } catch let error as StationError {
                failure = error.message
            } catch {
                failure = String(describing: error)
            }
            Self.onMain {
                guard let self else { return }
                self.packetCaptureWorkInFlight -= 1
                // A refusal speaks only for the latest start: a stop and a
                // fresh start queued behind it must not be undone by it.
                if let failure, token == self.packetCaptureToken {
                    if self.packetCapturing { self.packetCapturing = false }
                    self.packetLogError = failure
                }
            }
        }
    }

    /// Stop the capture, if one runs, off the main thread: this joins the
    /// writer thread. `callEnded` says why, which is what each file's end
    /// line records. The bytes used and any error are read behind the stop,
    /// because the poll reads nothing once the capture is over.
    private func stopPacketCapture(callEnded: Bool) {
        guard packetCapturing else { return }
        packetCapturing = false
        let token = packetCaptureToken
        let settings = recordingSettings
        let station = self.station
        runRecordingWork { [weak self] in
            if callEnded {
                try? station.packetLogCallEnded()
            } else {
                try? station.packetLogConfigure(
                    enabled: false, directory: nil, maxBytes: settings.packetLogMaxBytes,
                    utcOffsetSeconds: 0)
            }
            guard let state = try? station.packetLogState() else { return }
            let used = Int64(clamping: state.usedBytes)
            let error = state.error
            Self.onMain {
                guard let self else { return }
                if self.packetLogUsedBytes != used { self.packetLogUsedBytes = used }
                if let error, token == self.packetCaptureToken, self.packetLogError != error {
                    self.packetLogError = error
                }
            }
        }
    }

    /// Forget the capture's error, and any answer still on its way with one.
    private func clearPacketLogError() {
        packetCaptureToken &+= 1
        if packetLogError != nil { packetLogError = nil }
    }

    /// The call is over, or its station is going, so its capture ends too.
    /// The next call starts with the button off.
    func endPacketCaptureForCall() {
        stopPacketCapture(callEnded: true)
    }

    /// Read the engine's packet log at most every 0.5 s, only during a
    /// capture. A capture the engine stopped by itself ends here, with its
    /// reason if it gave one.
    private func pollPacketLogState() {
        guard packetCapturing, packetCaptureWorkInFlight == 0 else { return }
        let t = now()
        if let last = lastPacketLogStateRead, t.timeIntervalSince(last) < 0.5 { return }
        lastPacketLogStateRead = t
        guard let state = try? station.packetLogState() else { return }
        let used = Int64(clamping: state.usedBytes)
        if packetLogUsedBytes != used { packetLogUsedBytes = used }
        if let error = state.error {
            if packetLogError != error { packetLogError = error }
            stopPacketCapture(callEnded: false)
        } else if !state.capturing {
            packetCapturing = false
        }
    }
    private let recordingStore: RecordingSettingsStore
    /// The clock behind the `recordState()` throttle (F25), injected so a
    /// test can step it.
    let now: () -> Date
    /// Set when a dial to a DIFFERENT network succeeds while recording (F10)
    /// — see `applyRecordingRulesAfterDial` for the exact conditions:
    /// the network and label to start a new file with once that connection
    /// answers.
    /// Every dial overwrites it; also cleared by `disconnect()`,
    /// `toggleRecording()`, and a `.dialing → .hangup/.idle` edge.
    /// `generation` is the dial that armed it: any newer dial attempt
    /// bumps the generation at its claim, which kills the resume at once.
    @ObservationIgnored private var resumeRecordingOnAnswer:
        (network: Network, label: String, generation: Int)?
    /// When `recordState()` was last read; `nil` reads on the next poll.
    @ObservationIgnored private var lastRecordStateRead: Date?
    /// Starts and stops dispatched but not yet finished. The engine's state
    /// is not read while one is pending: it would still describe the moment
    /// before it.
    @ObservationIgnored private var recordingWorkInFlight = 0
    /// Counts starts, so a refused start's late answer can tell whether a
    /// newer start has since replaced it.
    @ObservationIgnored private var recordingStartToken = 0
    /// The network the running recording belongs to (`nil` while none
    /// runs) and the recording epoch: bumped by every start and by every stop
    /// the operator or the engine chose (Stop, hang up, an engine stop with
    /// a reason) — not by the stops a call ending or a dial forces. A dial
    /// compares the epoch at its start with the one at its finish to learn
    /// whether anyone changed their mind meanwhile. Behind a lock because
    /// `claimDial` reads it on the dial's background worker, where a hop to
    /// the main thread could wait on a main thread that waits on the dial.
    private let recordingNetworkLock = NSLock()
    @ObservationIgnored private var _recordingNetwork: Network?
    @ObservationIgnored private var _recordingEpoch = 0
    private var recordingSnapshot: (network: Network?, epoch: Int) {
        recordingNetworkLock.lock()
        defer { recordingNetworkLock.unlock() }
        return (_recordingNetwork, _recordingEpoch)
    }
    private func setRecordingNetwork(_ network: Network?, bumpEpoch: Bool) {
        recordingNetworkLock.lock()
        _recordingNetwork = network
        if bumpEpoch { _recordingEpoch += 1 }
        recordingNetworkLock.unlock()
    }
    /// Consecutive `recordState()` reads that threw; a few in a row is
    /// reported rather than swallowed.
    @ObservationIgnored private var recordStateFailures = 0
    /// Runs a blocking `recordStart`/`recordStop`. A serial background queue
    /// in the app, so the main thread never waits on a file or a join and
    /// the two run in the order asked; tests swap in an inline runner.
    @ObservationIgnored var runRecordingWork: (@escaping () -> Void) -> Void

    /// A runner that sends recording work to its own serial queue.
    static func backgroundRecordingWork() -> (@escaping () -> Void) -> Void {
        let queue = DispatchQueue(label: "astar.recording", qos: .userInitiated)
        return { queue.async(execute: $0) }
    }

    // MARK: - SSTV state (the logic is in CallSession+Sstv.swift)

    /// Whether to decode SSTV pictures, and where to save them. Saved through
    /// the SSTV store on change, and handed to the engine off the main
    /// thread.
    public var sstvSettings: SstvSettings {
        didSet { sstvSettingsChanged(from: oldValue) }
    }
    /// The picture airing now, or the one that ended last, for the call
    /// view's panel. `nil` until a picture starts while decoding is on.
    public internal(set) var sstvLive: SstvLive?
    /// Why decoding could not start, or the last picture could not be saved.
    public internal(set) var sstvError: String?
    /// The picture the operator closed the panel on; the next one reopens it.
    var sstvDismissedSeq: UInt64?
    let sstvStore: SstvSettingsStore
    /// Runs a blocking `sstvConfigure`: its own serial queue in the app, so
    /// a decoder finishing its last picture never holds up a recording;
    /// tests swap in an inline runner.
    @ObservationIgnored var runSstvWork: (@escaping () -> Void) -> Void
    /// When `sstvState()` was last read; `nil` reads on the next poll.
    @ObservationIgnored var lastSstvStateRead: Date?
    /// The finished picture whose pixels are already in `sstvLive`.
    @ObservationIgnored var sstvFetchedSeq: UInt64?
    /// Pictures numbered at or below this ended before decoding (re)started,
    /// so they are not news. `nil` until the first read sets it.
    @ObservationIgnored var sstvBaselineSeq: UInt64?
    /// The connection last told to the engine, so it is told only changes.
    @ObservationIgnored var sstvPushedContext = SstvContext.none
    /// Why the last `sstvConfigure` failed; cleared by one that succeeds.
    @ObservationIgnored var sstvConfigureFailure: String?
    /// Counts configures, so only the latest one's answer is published.
    @ObservationIgnored var sstvConfigureToken = 0
    /// Whether this build's engine can send pictures at all. Tests set it
    /// through the initialiser, because init pushes once before a property
    /// could be assigned.
    @ObservationIgnored public internal(set) var pictureSendingCompiled: Bool
    /// The picture going out, or for a few seconds the one that just ended.
    /// The logic is in CallSession+SstvSend.swift.
    public internal(set) var sstvOutgoing: SstvOutgoing?
    /// The last time Send was pressed and the picture did not go.
    public internal(set) var lastPictureRefusal: SstvSendRefusal?
    /// The send behind `sstvOutgoing`, until it ends.
    @ObservationIgnored var pictureSend: PictureSend?
    /// When `pictureState()` was last read; `nil` reads on the next step.
    @ObservationIgnored var lastPictureStateRead: Date?
    /// Runs what takes a moment with a picture, sending included: its own
    /// serial queue in the app; tests step it by hand.
    @ObservationIgnored var runPictureWork: (@escaping () -> Void) -> Void
    /// Frame reads that threw for the picture now being fetched, so a
    /// transient failure is retried but a broken one is given up on.
    @ObservationIgnored var sstvFrameFailures = 0
    /// Stops the SSTV clock; `nil` while it is not running.
    @ObservationIgnored var sstvClockCancel: (() -> Void)?
    /// Starts a repeating timer and returns what stops it: the main run
    /// loop in the app; tests swap in a manual one.
    @ObservationIgnored var scheduleSstvClock: (TimeInterval, @escaping () -> Void) -> () -> Void =
        CallSession.mainRunLoopRepeating

    /// A repeating timer on the main run loop, in every mode, so it keeps
    /// time while a menu tracks or the popover is closed.
    static func mainRunLoopRepeating(
        _ interval: TimeInterval, _ body: @escaping () -> Void
    ) -> () -> Void {
        let timer = Timer(timeInterval: interval, repeats: true) { _ in body() }
        RunLoop.main.add(timer, forMode: .common)
        return { timer.invalidate() }
    }

    /// A runner that sends SSTV work to its own serial queue.
    static func backgroundSstvWork() -> (@escaping () -> Void) -> Void {
        let queue = DispatchQueue(label: "astar.sstv", qos: .userInitiated)
        return { queue.async(execute: $0) }
    }

    /// A runner that sends picture work to its own serial queue.
    static func backgroundPictureWork() -> (@escaping () -> Void) -> Void {
        let queue = DispatchQueue(label: "astar.picture", qos: .userInitiated)
        return { queue.async(execute: $0) }
    }

    // MARK: - Dial generation + single-flight (astar-dialrace)
    //
    // Fixes the mid-Connecting hang-up wedge: `dispatchConnect` (MainPanel)
    // runs the blocking `connect`/`connectM17` engine call on a background
    // queue with no cancellation, while Hang Up calls `disconnect()`
    // synchronously on the main thread. A disconnect landing before the
    // queued connect reaches the engine used to be a silent no-op — the late
    // connect then established a live session the UI no longer tracked, and
    // every subsequent dial saw `AlreadyConnected` (the engine itself is not
    // at fault: it clears a mid-Connecting session correctly whenever
    // `disconnect()`/`m17_disconnect()` actually run — see
    // `.superpowers/sdd/dial-wedge-report.md`).
    //
    // Two mechanisms, both required — a code-review round after the first
    // pass found the generation counter alone wasn't enough (every
    // post-completion write has to be gated, not just the success path;
    // and the check-then-publish step has to be atomic with `disconnect()`),
    // and that a stale dial's own teardown could in principle clobber a
    // genuinely NEWER live session unless overlapping dials are impossible
    // by construction:
    //
    // 1. `_dialGeneration` is a monotonically increasing counter.
    //    - `disconnect()` bumps it first, before its own teardown.
    //    - `claimDial()` also bumps it, right after a dial's validation
    //      guards pass (so a rejected dial — bad target, no credentials,
    //      already in flight — never invalidates an unrelated one).
    //    - `releaseDial(generation:onCurrent:onStale:)` is the ONLY place a
    //      dial's completion may run `onCurrent` (publish success/failure)
    //      — every exit path (success AND the catch/error path) funnels
    //      through it, so no post-completion write can ever escape the
    //      generation guard. If stale, `onStale` runs instead (best-effort
    //      teardown of the session THIS dial just established) and nothing
    //      is published.
    //    - `releaseDial` performs its generation re-check and the resulting
    //      publish/teardown inside `onMainSync` — the SAME mechanism
    //      `disconnect()` uses for its own bump+teardown. GCD's main queue
    //      is strictly serial, so whichever of the two reaches it first runs
    //      to completion before the other starts: the check and the writes
    //      can never interleave with `disconnect()`'s bump+clear (a plain
    //      lock around the counter alone doesn't protect this, since the
    //      writes below it may need to hop to main asynchronously).
    // 2. `dialSlot` is a single-flight guard, separate from the
    //    generation counter: `claimDial()` throws `ConnectError
    //    .dialInProgress` — touching nothing — if another dial is already
    //    in flight, rather than letting a second engine call start
    //    alongside it. This is what makes the "inverse teardown" hazard (an
    //    older, now-stale dial's completion tearing down a NEWER dial's
    //    just-established live session via `station.disconnect()`)
    //    impossible BY CONSTRUCTION: with only one dial ever in flight per
    //    session, there is never a second, newer live session for a stale
    //    completion to clobber — not merely "unreachable in today's timing"
    //    (latency-based reasoning that a future change could quietly
    //    invalidate), but structurally ruled out. `disconnect()` is exempt
    //    from this guard — hanging up must always be possible mid-dial,
    //    which is the entire point of this fix — it only bumps the
    //    generation; it never claims/releases the single-flight slot.
    //
    // A DMR login test (`testDMRLogin`) holds the same slot, so a dial and a
    // test never overlap. It establishes nothing and publishes nothing, so it
    // has no generation and no completion to gate: `holdDialSlot` takes only
    // the slot. The slot records which of the two holds it, so whoever is
    // refused is told what they are waiting for. Going through `claimDial`/`releaseDial` would bump the
    // generation and run the recording rules, and either one drops a
    // recording that is waiting for a just-dialed call to answer.
    //
    // Touched from both the main thread (`disconnect()`, and any `connect`
    // call made directly on main) and the background queue `dispatchConnect`
    // runs on, so the raw counter and slot are lock-protected
    // rather than observed, main-thread-only properties like `dialedNode`.
    private let dialGenerationLock = NSLock()
    @ObservationIgnored private var _dialGeneration = 0
    /// Who holds the dial slot, `nil` when it is free.
    @ObservationIgnored private var dialSlot: DialSlotHolder?

    private enum DialSlotHolder {
        case dial, test

        /// What to tell whoever finds the slot taken.
        var refusal: ConnectError {
            switch self {
            case .dial: return .dialInProgress
            case .test: return .testInProgress
            }
        }
    }

    /// Bump the generation, invalidating any dial already in flight. Used by
    /// `disconnect()`, which doesn't touch the single-flight slot (see the
    /// block comment above).
    @discardableResult
    private func bumpDialGeneration() -> Int {
        dialGenerationLock.lock()
        defer { dialGenerationLock.unlock() }
        _dialGeneration += 1
        return _dialGeneration
    }

    /// Whether `generation` (captured via `claimDial()` at the start of a
    /// dial attempt) is still the current one. `false` means a
    /// `disconnect()` has since bumped past it — the caller's
    /// just-established session is stale and must be torn down rather than
    /// published.
    func isDialGenerationCurrent(_ generation: Int) -> Bool {
        dialGenerationLock.lock()
        defer { dialGenerationLock.unlock() }
        return _dialGeneration == generation
    }

    /// The generation as it stands, for work that belongs to the call that
    /// is up now and must not outlive it.
    var dialGeneration: Int {
        dialGenerationLock.lock()
        defer { dialGenerationLock.unlock() }
        return _dialGeneration
    }

    /// Claim exclusive dialing rights (astar-dialrace, single-flight): throws
    /// `ConnectError.dialInProgress`, touching nothing, if another dial is
    /// already in flight, or `.testInProgress` if a DMR login test is;
    /// otherwise marks one in flight and returns a fresh generation. Always pair with `releaseDial`.
    private func claimDial(for network: Network) throws -> Int {
        dialGenerationLock.lock()
        defer { dialGenerationLock.unlock() }
        if let dialSlot { throw dialSlot.refusal }
        dialSlot = .dial
        _dialGeneration += 1
        // What was recording as this dial began, read before the dial's own
        // teardown of the previous call can end it.
        recordingAtDialStart = recordingSnapshot
        _dialNetworkInFlight = network
        return _dialGeneration
    }

    /// Keep every dial out while the test `body` runs, and nothing more: see
    /// the block comment above. Without running `body`, throws
    /// `ConnectError.dialInProgress` if a dial has the slot, or
    /// `.testInProgress` if another test does.
    private func holdDialSlot<T>(_ body: () throws -> T) throws -> T {
        try dialGenerationLock.withLock {
            if let dialSlot { throw dialSlot.refusal }
            dialSlot = .test
        }
        defer { dialGenerationLock.withLock { dialSlot = nil } }
        return try body()
    }

    /// The recording running when the in-flight dial claimed its slot
    /// (`nil` network: none). Written by `claimDial`, read by `releaseDial`,
    /// both under `dialGenerationLock`; single-flight means one dial owns it.
    @ObservationIgnored private var recordingAtDialStart: (network: Network?, epoch: Int) = (nil, 0)
    /// The network the in-flight dial is reaching, `nil` with none. An
    /// answer the poll sees before the dial's completion has published
    /// `activeCallNetwork` belongs to this network, so Always record names
    /// the file after it. Under `dialGenerationLock`.
    @ObservationIgnored private var _dialNetworkInFlight: Network?
    private var dialNetworkInFlight: Network? {
        dialGenerationLock.lock()
        defer { dialGenerationLock.unlock() }
        return _dialNetworkInFlight
    }

    /// Release the in-flight claim and — atomically with respect to
    /// `disconnect()` (both run through `onMainSync`) — run `onCurrent()` if
    /// `generation` is still current, or `onStale()` if a disconnect
    /// invalidated it while the engine call was in flight. Every dial
    /// completion (the success path AND the catch/error path) must funnel
    /// through this; see the block comment above for the full contract.
    ///
    /// `dialed` names what a SUCCESSFUL dial reached; failures leave it
    /// `nil`. Either way a current dial applies the recording rules here,
    /// inside the same main-thread critical section as its publish
    /// (`applyRecordingRulesAfterDial`).
    @discardableResult
    private func releaseDial<T>(
        generation: Int, dialed: (network: Network, node: String)? = nil,
        onCurrent: () -> T, onStale: () -> T
    ) -> T {
        onMainSync {
            dialGenerationLock.lock()
            let atStart = recordingAtDialStart
            dialGenerationLock.unlock()
            defer {
                dialGenerationLock.lock()
                dialSlot = nil
                _dialNetworkInFlight = nil
                dialGenerationLock.unlock()
            }
            guard isDialGenerationCurrent(generation) else { return onStale() }
            let result = onCurrent()
            applyRecordingRulesAfterDial(
                dialed: dialed, generation: generation, atStart: atStart)
            return result
        }
    }

    /// Test-only seam (astar-dialrace): if set, invoked on the dial's own
    /// thread the instant its engine call (`connectWT`/`connectM17`)
    /// returns — success or throw — BEFORE `releaseDial`'s generation
    /// re-check runs. Lets a test deterministically interleave a
    /// `disconnect()` in that exact gap to prove the critical section (not
    /// just "usually consistent") handles it. `nil` in production and in
    /// every test that doesn't set it.
    @ObservationIgnored var testPostEngineCallHook: (() -> Void)?

    /// Run `body` on the main thread, synchronously: directly if already
    /// there, `.sync`-dispatched otherwise. This — not the lock above — is
    /// what makes a dial's completion atomic with respect to `disconnect()`:
    /// GCD's main queue is strictly serial, so as long as both this and
    /// `disconnect()` funnel their critical section through here, whichever
    /// reaches the queue first runs to completion before the other starts.
    func onMainSync<T>(_ body: () throws -> T) rethrows -> T {
        if Thread.isMainThread {
            return try body()
        }
        return try DispatchQueue.main.sync(execute: body)
    }

    /// The station this session drives. Internal: `StationDriving` can key
    /// and connect, so nothing outside the session may reach around it.
    @ObservationIgnored var station: StationDriving

    /// Whether the station this session drives is a `T`. A read-only check
    /// for the offscreen picture check, which must prove it is driving its
    /// fake without being handed the station itself.
    public func isDriving<T>(_: T.Type) -> Bool { station is T }
    /// Whether AllStar portal credentials are configured. Required to connect:
    /// when true, `connect` dials via the authenticated WebTransceiver path (on
    /// air through the user's node); when false, `connect` refuses with
    /// `ConnectError.needsAccount` (guest dialing was removed, au-1517).
    /// Observed so the UI can gate the Connect button on having an account.
    public private(set) var hasCredentials: Bool

    /// The user's M17 callsign (astar-c2e5/iax-f2b8 Task 8): required to
    /// `connect(node:network:)` on `.m17` — the engine sends it verbatim in
    /// every M17 frame, so dialing with an empty one is refused before it
    /// reaches the station (`ConnectError.missingCallsign`). Persisted under
    /// `UserDefaults` key `"m17.callsign"` so it survives relaunches; prefilled
    /// once at `init` from the AllStarLink portal user when nothing is saved
    /// yet and it looks like a callsign (`callsignPrefill(from:)`).
    public var m17Callsign: String = "" {
        didSet {
            guard m17Callsign != oldValue else { return }
            prefs.set(m17Callsign, forKey: Self.m17CallsignKey)
            followCallsign(from: oldValue)
        }
    }
    private static let m17CallsignKey = "m17.callsign"

    /// The AllStarLink account's Keychain store, when the app gave one. A
    /// callsign change re-saves the portal user in it (see `followCallsign`).
    @ObservationIgnored let credentialStore: CredentialStore?
    /// Builds the station for an account change. The app uses `makeStation`;
    /// tests hand in a fake so no engine is built.
    @ObservationIgnored let stationBuilder:
        (Credentials?, AudioSettings) -> (station: StationDriving, hasCredentials: Bool)
    /// How long a callsign edit settles before the account follows it, so a
    /// station is rebuilt once the typing stops, not on every keystroke.
    @ObservationIgnored var callsignFollowDelay: Duration = .milliseconds(700)
    @ObservationIgnored private var callsignFollowTask: Task<Void, Never>?

    /// A callsign change moves two things with it, with or without Settings on
    /// screen. EchoLink follows at once, but only if it was empty or the same
    /// as the old callsign. The AllStarLink login is your callsign, so the
    /// saved account's user is re-saved with its saved password once the
    /// typing settles, and the station rebuilt.
    private func followCallsign(from old: String) {
        let followed = AccountSaving.echolinkCallsignAfterRename(
            old: old, new: m17Callsign, current: echolinkCallsign)
        if followed != echolinkCallsign { setEchoLinkCallsign(followed) }
        guard credentialStore != nil else { return }
        callsignFollowTask?.cancel()
        let delay = callsignFollowDelay
        callsignFollowTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flushCallsignFollow()
        }
    }

    /// Apply the AllStarLink follow now: cancel the wait and, if an account is
    /// saved under another user, save it under the current callsign and
    /// rebuild the station. Does nothing when there is no account, no
    /// callsign, or nothing differs. The setup wizard calls it when Continue
    /// saves the callsign, so the account follows before the next step.
    public func flushCallsignFollow() {
        callsignFollowTask?.cancel()
        callsignFollowTask = nil
        guard let store = credentialStore, store.load() != nil else { return }
        let callsign = m17Callsign.trimmingCharacters(in: .whitespaces)
        guard !callsign.isEmpty else { return }
        let wrote: Bool
        do {
            wrote = try AccountSaving.saveAllStar(
                password: nil, callsign: callsign, store: store)
        } catch {
            // The status only, never a value.
            NSLog("[astar] callsign follow: portal user save failed: %@", "\(error)")
            return
        }
        if wrote { accountRebuildPending = true }
        rebuildAccountStationWhenIdle()
    }

    /// The networks this build contains, as the engine reports them.
    public var compiledNetworks: CompiledNetworks { station.compiledNetworks }

    /// The DMR networks with a saved password: names only, never a password.
    /// Empty for a session given no password store.
    public func dmrSystemsWithPassword() -> Set<String> {
        dmrPasswords?.systems() ?? []
    }

    /// A rebuilt station would end a call or dial that is up, so the rebuild
    /// waits. `poll()` calls this again on every pass, and the
    /// station is rebuilt once, as soon as nothing is up.
    @ObservationIgnored var accountRebuildPending = false

    func rebuildAccountStationWhenIdle() {
        guard accountRebuildPending, !hasCallOrDial() else { return }
        accountRebuildPending = false
        applyAllStarAccount(credentialStore?.load())
    }

    /// Rebuild the station for `credentials` (nil for none) and swap it in,
    /// keeping the saved audio settings.
    public func applyAllStarAccount(_ credentials: Credentials?) {
        let built = stationBuilder(credentials, audioStore.load())
        reconfigure(station: built.station, hasCredentials: built.hasCredentials)
    }

    /// The operator's own callsign, which is one fact about the operator and
    /// not one per network: M17 sends it in every frame and D-Star puts it in
    /// every header, and it is the same string in both.
    ///
    /// Backed by `m17Callsign` and so by the `m17.callsign` defaults key. The
    /// key keeps its old name deliberately: renaming it would be a config
    /// migration (`ConfigVersion` bump plus a translation in both directions)
    /// bought for nothing, because the VALUE is already exactly this and no
    /// reader would misinterpret it. The name is an implementation detail; the
    /// meaning never changed.
    public var operatorCallsign: String {
        get { m17Callsign }
        set { m17Callsign = newValue }
    }

    /// Whether `network` needs the operator's callsign before it can dial.
    /// Both reflector networks transmit it; AllStar dials as the user's node.
    /// DMR is in the list even though a `DMRD` frame carries no callsign at
    /// all: the homebrew LOGIN carries one, and a master that logs an empty
    /// callsign has been told something false about who is connecting.
    public static func requiresCallsign(_ network: Network) -> Bool {
        network == .m17 || network == .dstar || network == .ysf || network == .nxdn
            || network == .dmr || network == .p25
    }

    /// The operator's DMR radio ID — the numeric half of the identity model.
    ///
    /// DMR does not put a callsign on the air. It addresses radios by a number
    /// registered at radioid.net against a verified licence, which is a
    /// different credential from the callsign with its own registration story
    /// and its own failure mode when absent or wrong. `docs/design/` asks in
    /// three places (DMR, NXDN, P25) that this be settled once rather than
    /// three times differently; the answer is one callsign plus one radio ID,
    /// side by side, neither standing in for the other.
    ///
    /// Stored as digits under `dmr.radioId` — see `RadioID` for why the
    /// validation is deliberately loose. Empty until the operator enters one;
    /// nothing dials DMR yet, so an empty value costs nothing today.
    public var dmrRadioID: String = "" {
        didSet {
            let clean = RadioID.sanitized(dmrRadioID)
            // Re-entrancy guard first: the assignment below re-enters `didSet`,
            // and without the equality check that recurses forever on paste.
            guard clean == dmrRadioID else {
                dmrRadioID = clean
                return
            }
            guard dmrRadioID != oldValue else { return }
            prefs.set(dmrRadioID, forKey: Self.dmrRadioIDKey)
        }
    }
    private static let dmrRadioIDKey = "dmr.radioId"

    /// The operator's NXDN id — a **third** identity field, and deliberately
    /// not the DMR one.
    ///
    /// NXDN addresses stations by a 16-bit number (`NXDNGateway/
    /// NXDNNetwork.cpp` packs `unsigned short srcId, dstId`). A registered
    /// DMR ID is six or seven digits and does not fit, so reusing it would
    /// mean truncating — putting somebody else's number on the air. astar
    /// asks for this one separately instead, and refuses to dial without it.
    ///
    /// Stored as digits under `nxdn.radioId`; `NxdnID` holds the range.
    /// Adding it does not move `ConfigVersion`: an older reader ignores a key
    /// it does not know and a newer one treats it as unset, which is exactly
    /// the tolerance a version bump would spend for nothing.
    public var nxdnRadioID: String = "" {
        didSet {
            let clean = NxdnID.sanitized(nxdnRadioID)
            // Re-entrancy guard first, for the same reason `dmrRadioID` has
            // one: the assignment below re-enters `didSet`.
            guard clean == nxdnRadioID else {
                nxdnRadioID = clean
                return
            }
            guard nxdnRadioID != oldValue else { return }
            prefs.set(nxdnRadioID, forKey: Self.nxdnRadioIDKey)
        }
    }
    private static let nxdnRadioIDKey = "nxdn.radioId"

    /// Backing store for the preferences this session owns outright — the
    /// callsign, the radio ID, the M17 audio overrides. Injected (defaults to
    /// `.standard`) so tests can assert persistence without touching real
    /// defaults.
    private let prefs: UserDefaults

    /// The persisted M17 TX-processing override (astar-5d8e): noise
    /// reduction, compression, compression strength, TX trim, and mic
    /// (input) gain (the last joined at astar-m17defaults), applied to the
    /// station in place of the shared `AudioSettings` values while an M17
    /// call is being dialed/live. `UserDefaults`-backed under the same
    /// `prefs` instance as `m17Callsign` (so tests share one scratch
    /// suite for all of it); mutated only via the `setM17*` setters below,
    /// which publish + persist + (edge-triggered) push live.
    public private(set) var m17Overrides: M17AudioOverrides
    private enum M17OverrideKey {
        static let noiseReduction = "m17.audio.noiseReduction"
        static let compression = "m17.audio.compression"
        static let compressionLevel = "m17.audio.compressionLevel"
        static let txTrim = "m17.audio.txTrim"
        static let inputGain = "m17.audio.inputGain"
    }
    private static func loadM17Overrides(_ defaults: UserDefaults) -> M17AudioOverrides {
        M17AudioOverrides(
            noiseReduction: defaults.bool(forKey: M17OverrideKey.noiseReduction),
            // `compression`'s default flipped to `true` (astar-m17defaults, Rob's
            // field-tested recipe) — unlike `noiseReduction` (default `false`,
            // where `.bool(forKey:)`'s own absent-key fallback already matches),
            // an absent key needs the explicit `true` fallback `.bool(forKey:)`
            // can't express, so this reads like the Float fields below.
            compression: defaults.object(forKey: M17OverrideKey.compression) != nil
                ? defaults.bool(forKey: M17OverrideKey.compression) : true,
            compressionLevel: defaults.object(forKey: M17OverrideKey.compressionLevel) != nil
                ? defaults.float(forKey: M17OverrideKey.compressionLevel) : 0.80,
            txTrim: defaults.object(forKey: M17OverrideKey.txTrim) != nil
                ? defaults.float(forKey: M17OverrideKey.txTrim) : 0.80,
            inputGain: defaults.object(forKey: M17OverrideKey.inputGain) != nil
                ? defaults.float(forKey: M17OverrideKey.inputGain) : 0.25)
    }
    private func saveM17Overrides() {
        prefs.set(m17Overrides.noiseReduction, forKey: M17OverrideKey.noiseReduction)
        prefs.set(m17Overrides.compression, forKey: M17OverrideKey.compression)
        prefs.set(m17Overrides.compressionLevel, forKey: M17OverrideKey.compressionLevel)
        prefs.set(m17Overrides.txTrim, forKey: M17OverrideKey.txTrim)
        prefs.set(m17Overrides.inputGain, forKey: M17OverrideKey.inputGain)
    }

    @ObservationIgnored private var timer: Timer?

    /// Optional PTT source, ticked once per poll. Lets a platform-specific PTT
    /// driver (e.g. the macOS-only serial UCI150 interface) key the call without
    /// `AstarCore` importing that driver — keeping the core multiplatform and
    /// IOKit-free. Called inside `poll()` after the snapshot is read, with the
    /// snapshot's `remotePTT` (false during a muted encrypted P25 over, the
    /// same flag `receiving` reads) + `rxDB`. Return a non-nil `Bool` to press or
    /// release the `.serial` PTT source (true = key, false = unkey); return `nil`
    /// for "no change this tick" so the call's PTT is left untouched. Errors from the underlying
    /// driver are the driver's concern — it should return `nil` (and tear itself
    /// down) on failure.
    @ObservationIgnored public var pttSourceTick: ((_ remoteKeyed: Bool, _ rxDb: Float) -> Bool?)?

    /// Store used to persist mic-processing + VOX prefs from their setters
    /// (read-modify-write so device/gain fields are preserved).
    let audioStore: AudioSettingsStore
    /// Node directory: a successful connect auto-records the dialed node as a
    /// recent (see `poll()`). Injected so tests can use an in-memory store.
    private let directoryStore: NodeDirectoryStore
    /// Resolves a node number to a display name. Seeded with the saved
    /// directory first, then the AllStar directory from hamcall-db.
    private let nameResolver: NameResolver
    private let allstarBox = AllStarIndexBox()
    /// Per-mic characterization profiles, keyed by device name. Injected so
    /// tests can use an in-memory store.
    private let micProfileStore: MicProfileStore
    /// Whether the current call already recorded its recent. Set when status
    /// reaches `.answered`; reset on a fresh dial so each connect records once.
    @ObservationIgnored private var recordedRecentForCall = false
    /// Armed once `poll()` observes `.dialing` for the current dial; dropped on
    /// answer, on the no-answer edge firing, and — crucially — at the top of
    /// `disconnect()` (before the hangup reaches the station) so a user-initiated
    /// hangup can never be misreported as "didn't answer".
    @ObservationIgnored private var dialAwaitingAnswer = false
    /// The app-global spectrum peak-hold decay (dB/s) last pushed to the engine,
    /// so `poll()` can re-assert it on the edge into `.answered` (when the call's
    /// TX/RX analyzers come up at the engine's default and need the configured
    /// value re-applied). Starts at the engine's own default. Updated by
    /// `setSpectrumDecay(_:)`. `internal` so the `CallSession+Devices` passthrough
    /// (a separate file) can record the value.
    @ObservationIgnored var spectrumDecayDbPerSec: Float = 800
    /// Tracks the previous poll's status so we can fire one-shot work on the
    /// edge into `.answered` (re-asserting the spectrum decay onto the freshly
    /// created TX/RX analyzers).
    @ObservationIgnored private var lastPolledStatus: IaxStatus = .idle
    /// VOX gate state; advanced from `poll()`'s `voxDB` while `voxEnabled`.
    /// `internal` (not `private`) so tests can assert the threshold/hangtime
    /// setters reach the gate's config.
    @ObservationIgnored var voxGate = VoxGate(config: CallSession.defaultVoxConfig)
    /// How long the VOX loudness must stay over the threshold before VOX keys:
    /// 120 ms. With the engine's 50 ms loudness window, a click or codec
    /// glitch shorter than about 70 ms can never key the radio, however loud
    /// it is; speech sustains far longer than that. The VOX pre-roll
    /// (`setVoxPreroll`) replays the audio captured during this wait, so the
    /// first syllable is not clipped.
    static let voxAttackMS = 120
    /// VOX pre-roll while VOX is on, ms: the engine's maximum. It covers the
    /// whole wait before VOX keys — up to ~50 ms for the loudness window to
    /// rise, the 120 ms attack, and up to one 50 ms poll — so the syllable
    /// that keyed VOX goes out whole. The engine's pre-roll belongs to the
    /// mic lane, not to a source, so while VOX is on EVERY key-up sends the
    /// look-back: Space, the on-screen button, serial and the Bluetooth
    /// button included. Accepted (review 2026-11-11). 0 while VOX is off,
    /// so those sources go back to sending only what follows the press.
    static let voxPrerollMS: UInt32 = 250
    /// The gate's tuning before any setting is applied.
    static let defaultVoxConfig = VoxConfig(
        thresholdDBFS: VoxThreshold.defaultDBFS, hangoverMS: 500, attackMS: voxAttackMS)
    /// Detects "receiving" from the rx audio level with a hangover so it doesn't
    /// flicker on speech gaps. Same tuning the menu-bar star used previously.
    @ObservationIgnored private var rxActivityGate = VoxGate(
        config: VoxConfig(thresholdDBFS: -50, hangoverMS: 400))
    /// ~250 ms sliding-max smoothers behind `txDBHeld`/`rxDBHeld`.
    @ObservationIgnored private var txPeak = PeakHold(window: 0.25)
    @ObservationIgnored private var rxPeak = PeakHold(window: 0.25)
    /// Last level VOX drove its `.vox` source to, so it is only told on a change (edge).
    @ObservationIgnored private var voxKeyed = false
    /// The last forced-stop sequence number `poll()` published, so a forced
    /// stop is announced once. Reset when the station is rebuilt, because a
    /// new engine counts from zero again.
    @ObservationIgnored private var lastForcedSeq: UInt32 = 0

    /// The user's intended RX (output/speaker) gain multiplier — the value to
    /// restore when half-duplex RX suppression releases. Tracks `setOutputGain`
    /// and `applyAudioSettings`; defaults to unity. `internal` so tests can
    /// assert the suppress/restore drives the right value.
    @ObservationIgnored var desiredOutputGain: Float = 1.0
    /// Whether RX is currently hard-muted for half-duplex (PTT keyed while not
    /// full-duplex). Edge-tracked in `poll()` so we only push a gain change to
    /// the station on the key/unkey transition, not every tick. `internal` for
    /// tests.
    @ObservationIgnored var rxMutedForHalfDuplex = false

    /// What the platform needs before the engine opens audio, and gives back
    /// when the call ends. The Mac's is a no-op; the iPhone's sets up
    /// `AVAudioSession`.
    public let audioSession: CallAudioSession
    /// Whether `audioSession.begin()` has run for a call that has not been
    /// given back yet. The lock matters: dials run on a worker thread while
    /// the poll and the hang-up run on the main one, and `end()` must run once.
    @ObservationIgnored private let audioLock = NSLock()
    @ObservationIgnored private var callAudioActive = false
    @ObservationIgnored private var loggedRoundTrip = false

    public init(
        station: StationDriving, hasCredentials: Bool = false,
        audioStore: AudioSettingsStore = UserDefaultsAudioSettingsStore(),
        directoryStore: NodeDirectoryStore = UserDefaultsNodeDirectoryStore(),
        micProfileStore: MicProfileStore = UserDefaultsMicProfileStore(),
        credentials: Credentials? = nil,
        dmrPasswords: DmrPasswordStore? = nil,
        echolinkPasswords: EchoLinkCredentialStore? = nil,
        userDefaults: UserDefaults = ProcessStorage.defaults,
        credentialStore: CredentialStore? = nil,
        stationBuilder: @escaping (Credentials?, AudioSettings) -> (
            station: StationDriving, hasCredentials: Bool
        ) = { CallSession.makeStation(credentials: $0, audio: $1) },
        recordingStore: RecordingSettingsStore = UserDefaultsRecordingSettingsStore(),
        sstvStore: SstvSettingsStore? = nil,
        pictureSendingCompiled: Bool = PlatformCapabilities.pictureSendingCompiled,
        audioSession: CallAudioSession = NoCallAudioSession(),
        now: @escaping () -> Date = Date.init
    ) {
        self.station = station
        self.audioSession = audioSession
        self.recordingStore = recordingStore
        self.recordingSettings = recordingStore.load()
        let sstvStore = sstvStore ?? UserDefaultsSstvSettingsStore(userDefaults)
        self.sstvStore = sstvStore
        self.sstvSettings = sstvStore.load()
        self.runSstvWork = CallSession.backgroundSstvWork()
        self.runPictureWork = CallSession.backgroundPictureWork()
        self.pictureSendingCompiled = pictureSendingCompiled
        self.now = now
        self.runRecordingWork = CallSession.backgroundRecordingWork()
        self.credentialStore = credentialStore
        self.stationBuilder = stationBuilder
        self.hasCredentials = hasCredentials
        self.dmrPasswords = dmrPasswords
        self.echolinkPasswords = echolinkPasswords
        self.audioStore = audioStore
        self.directoryStore = directoryStore
        // Directory first, then the AllStar directory (hamcall-db), so a user's
        // saved label always wins over a callsign from the downloaded list.
        self.nameResolver = NameResolver(sources: [
            DirectoryNameSource(directoryStore), AllStarNameSource(allstarBox),
        ])
        self.micProfileStore = micProfileStore
        self.micProfileID = audioStore.load().micProfileID
        self.micProfiles = micProfileStore.all()
        self.prefs = userDefaults
        self.signInMethod = AllStarSignIn.load(userDefaults)
        self.m17Overrides = CallSession.loadM17Overrides(userDefaults)
        // Load the saved callsign; when nothing's saved yet, prefill from the
        // portal user if it's shaped like a callsign (astar-c2e5).
        let storedCallsign = userDefaults.string(forKey: Self.m17CallsignKey) ?? ""
        self.m17Callsign =
            storedCallsign.isEmpty
            ? (CallSession.callsignPrefill(from: credentials?.portalUser) ?? "")
            : storedCallsign
        // Sanitised on the way in as well as on the way out: a defaults domain
        // written by hand (or by an older build) is not a trusted source.
        self.dmrRadioID = RadioID.sanitized(
            userDefaults.string(forKey: Self.dmrRadioIDKey) ?? "")
        self.nxdnRadioID = NxdnID.sanitized(
            userDefaults.string(forKey: Self.nxdnRadioIDKey) ?? "")
        // Absent reads as false, which is the only safe direction for a
        // consent: an unstamped domain has never been asked.
        self.brandmeisterConsent = userDefaults.bool(forKey: Self.brandmeisterConsentKey)
        self.vocoderSerials = UserDefaultsVocoderTrustStore(userDefaults).trustEntries()
        self.stickChoice = StickChoiceSettings.load(userDefaults)
        self.dstarVocoder = DStarVocoderPreference.load(userDefaults)
        self.p25Vocoder = P25VocoderPreference.load(userDefaults)
        self.m17Vocoder = M17VocoderPreference.load(userDefaults)
        // EchoLink's own callsign, falling back to the operator's when none is
        // saved yet. Absent `autoLogin` reads false, the only safe direction.
        let storedEchoLinkCallsign = userDefaults.string(forKey: Self.echolinkCallsignKey) ?? ""
        self.echolinkCallsign =
            storedEchoLinkCallsign.isEmpty ? m17Callsign : storedEchoLinkCallsign
        self.echolinkLocation = userDefaults.string(forKey: Self.echolinkLocationKey) ?? ""
        self.echolinkAutoLogin = userDefaults.bool(forKey: Self.echolinkAutoLoginKey)
        // The station is built with the trust list in its config; the D-Star
        // vocoder choice is a setter, so hand it over here.
        try? station.setDStarVocoder(dstarVocoder)
        try? station.setP25Vocoder(p25Vocoder)
        try? station.setM17Vocoder(m17Vocoder)
        pushStickChoice(to: station)
        // SSTV decoding starts at launch, on by default, off the main thread.
        configureSstv()
        pushPictureAllowed()
    }

    /// Hand the station a new vocoder trust list (Settings → Hardware added
    /// or removed a stick). A live session keeps the stick it already opened;
    /// the next connect sees the new list.
    public func applyVocoderTrust(_ serials: [String]) {
        vocoderSerials = serials
        do {
            try station.setVocoderTrust(serials)
        } catch {
            NSLog("[astar] setVocoderTrust failed: %@", String(describing: error))
        }
        // The trust call keeps the old choice, so tell the engine the saved
        // one again, with the chips of whatever is trusted now.
        pushStickChoice(to: station)
    }

    /// Hand the station the stick choice (Settings → Hardware): `"auto"` or a
    /// serial, with each trusted stick's PRODID. A live session keeps the
    /// stick it already opened; the next connect sees the new choice.
    public func applyStickChoice(stick: String, chips: [String: String]) {
        stickChoice = stick
        do {
            try station.setVocoderChoice(stick: stick, chips: chips)
        } catch {
            NSLog("[astar] setVocoderChoice failed: %@", String(describing: error))
        }
    }

    /// The engine's stick list, or `nil` when it cannot say.
    public func vocoderSticks() -> VocoderStickReport? {
        try? station.vocoderSticks()
    }

    /// Tell `station` the saved stick choice and the chips of the sticks in
    /// the saved trust list.
    private func pushStickChoice(to station: StationDriving) {
        let chips = StickChoiceSettings.chips(
            from: UserDefaultsVocoderTrustStore(prefs).load())
        do {
            try station.setVocoderChoice(stick: stickChoice, chips: chips)
        } catch {
            NSLog("[astar] setVocoderChoice failed: %@", String(describing: error))
        }
    }

    /// Hand the station D-Star's vocoder choice (Settings → Vocoders). A live
    /// session keeps the vocoder it opened; the next D-Star connect, and the
    /// next snapshot's `dstarAvailable`, see the new one.
    public func applyDStarVocoder(_ vocoder: DStarVocoder) {
        dstarVocoder = vocoder
        do {
            try station.setDStarVocoder(vocoder)
        } catch {
            NSLog("[astar] setDStarVocoder failed: %@", String(describing: error))
        }
    }

    /// Hand the station P25's vocoder choice (Settings → Vocoders). A live
    /// link keeps the vocoder it opened; the next P25 connect sees the new one.
    public func applyP25Vocoder(_ vocoder: P25Vocoder) {
        p25Vocoder = vocoder
        do {
            try station.setP25Vocoder(vocoder)
        } catch {
            NSLog("[astar] setP25Vocoder failed: %@", String(describing: error))
        }
    }

    /// Hand the station M17's Codec 2 choice (Settings → Vocoders). A live
    /// session keeps the codec it opened; the next M17 connect sees the new one.
    public func applyM17Vocoder(_ vocoder: M17Vocoder) {
        m17Vocoder = vocoder
        do {
            try station.setM17Vocoder(vocoder)
        } catch {
            NSLog("[astar] setM17Vocoder failed: %@", String(describing: error))
        }
    }

    /// Where the DMR master passwords are read from at connect time, or `nil`
    /// for a session that was never given one (previews, most tests).
    ///
    /// A STORE, not a value: the password must be read at the moment of the
    /// dial and handed straight to the engine, so that nothing on this object
    /// ever holds one. `credentials` above is the launch-time prefill for the
    /// callsign and is deliberately not kept either.
    ///
    /// Its own store, separate from `CredentialStore`, and its own Keychain
    /// item — see `DmrPasswordStore` for why the two must not share a record.
    private let dmrPasswords: DmrPasswordStore?

    /// The reflector directory's name lookup, as of the last load or sync.
    ///
    /// A value, not the `@MainActor ReflectorDirectory` itself: dialling runs
    /// on a background thread by contract, so the dial path cannot hold an
    /// actor-isolated object. The app assigns this from
    /// `ReflectorDirectory.index` and re-assigns it whenever a sync replaces
    /// the feed; a session that is never given one keeps `.empty`, and every
    /// name then resolves to `notInDirectory` — which is exactly the
    /// address-only behaviour that existed before the directory did. Nothing
    /// about dialling requires a directory to be present.
    ///
    /// Observed so the resolved-target line under the dial field refreshes
    /// when a sync replaces the feed, not only when the operator next types.
    public var reflectorIndex: ReflectorIndex = .empty

    /// The AllStar node directory, used to name node numbers (callsign and
    /// location) after the saved directory has had its say. `.empty` until the
    /// app hands it the loaded directory. Observed so views showing a number
    /// re-render when a sync lands.
    public var allstarIndex: AllStarIndex = .empty {
        didSet { allstarBox.index = allstarIndex }
    }

    /// Talkgroup lists per DMR system slug, when there are any.
    ///
    /// `DmrTalkgroupDirectory` fills this from hamcall-db when a server is
    /// picked, and from its on-disk copy when offline. `[:]` stays a
    /// first-class state, for a network with no published list: the talkgroup
    /// field is a number the operator types. That is a complete product — it
    /// is how every DMR radio codeplug works — and a list only ever saves the
    /// typing.
    ///
    /// A value rather than a fetcher, exactly like `reflectorIndex`: whatever
    /// loads the lists assigns them here, and dialling never waits on I/O.
    public var dmrTalkgroups: [String: [DmrTalkgroup]] = [:]

    /// The credit line for each system's list (`DmrTalkgroupList.credit`),
    /// keyed like `dmrTalkgroups`. CC BY needs it shown wherever the list is.
    public var dmrTalkgroupCredits: [String: String] = [:]

    /// Interpret dial-field text against the directory, ahead of any address
    /// grammar. The single seam through which "directory first, address
    /// second" is enforced for every caller — see `ReflectorIndex.resolveDial`.
    public func resolveReflector(_ raw: String, network: ReflectorNetwork)
        -> ReflectorDialResolution
    {
        reflectorIndex.resolveDial(raw, network: network)
    }

    /// Why a directory row the feed marks dialable cannot be dialled from
    /// this build, or `nil` when nothing stands in the way.
    ///
    /// Today only P25 answers: a build without it still LISTS every P25
    /// reflector — hiding them would make a growing directory look like a
    /// shrinking one — and refuses to dial them, with the honest reason. The
    /// hardware-gated networks keep their own refusals at dial time, where
    /// the fix (a dongle) is something the operator can act on.
    public func directoryRefusal(for entry: DirectoryEntry) -> String? {
        guard entry.isDialable else { return nil }
        if entry.network == .p25, !p25Available {
            return ConnectError.p25Unavailable.errorDescription
        }
        return nil
    }

    /// Whether the dial field's text is a *complete* target for `network` —
    /// what gates the Connect button, and the same decision `connect` will
    /// make when it runs.
    ///
    /// A resolved reflector still missing its module answers `false` here, and
    /// that is the resolved-but-incomplete state doing its job: the reflector
    /// is known, the room is not, and nothing may be dialled until it is.
    public func canDial(_ raw: String, network: Network) -> Bool {
        // DMR asks its own question first. Its directory rows are MASTERS,
        // not rooms: a row resolves the moment its name is typed, and the
        // talkgroup and slot after it are what make the target complete. The
        // generic `.ready` test below would answer true for a master with no
        // room named, which is a Connect button that dials nothing.
        if network == .dmr { return (try? dmrTarget(raw)) != nil }
        // EchoLink names a station in the directory's list, never a room, so
        // it has its own question too — the same one `connect` asks. A
        // well-shaped target the list does not have keeps Connect off; the
        // dial row says why under the field (`echolinkDialProblem`) and
        // offers a refresh, so the button is never off for no visible reason.
        if network == .echolink { return (try? echolinkTarget(raw)) != nil }
        // P25 is a build fact: in a build without it nothing dials P25, so
        // Connect stays off rather than offering a dial `connect` refuses.
        if network == .p25, !p25Available { return false }
        if let reflectorNetwork = network.reflectorNetwork {
            switch resolveReflector(raw, network: reflectorNetwork) {
            case .ready: return true
            case .needsModule, .notDialable: return false
            // The one way through to an address grammar, here as everywhere.
            case .notInDirectory: break
            }
        }
        switch network {
        case .m17: return M17Dial.parse(raw) != nil
        case .dstar: return DStarDial.parse(raw) != nil
        case .ysf: return YSFDial.parse(raw) != nil
        // The talkgroup is not optional in fact, only in the grammar: an
        // address with none is a target with the room missing, and Connect
        // stays off rather than dialling something that could never link.
        case .nxdn: return NXDNDial.parse(raw)?.talkgroup != nil
        // A bare `host:port` is a whole P25 target: the talkgroup is a label.
        case .p25: return P25Dial.parse(raw) != nil
        // Unreachable — answered above, before the directory is consulted.
        case .dmr, .echolink: return false
        case .allstar, .hamlink: return DialTarget.parse(raw) != nil
        }
    }

    /// Prefill the M17 callsign field from the configured AllStarLink portal
    /// user (astar-c2e5/iax-f2b8 Task 8) — many hams reuse the same handle as
    /// their portal login. Matches only when `user` is shaped like a ham
    /// callsign (`^[A-Za-z]{1,2}[0-9][A-Za-z]{1,3}$`, case-insensitive, e.g.
    /// "AJ7HR" or "W1AW"); returns `nil` for `nil`/empty/non-matching input so
    /// the caller falls back to an empty field. Pure — testable without
    /// constructing a session.
    public static func callsignPrefill(from user: String?) -> String? {
        guard let user, !user.isEmpty else { return nil }
        guard
            user.range(of: "^[A-Za-z]{1,2}[0-9][A-Za-z]{1,3}$", options: .regularExpression)
                != nil
        else { return nil }
        return user.uppercased()
    }

    /// Swap the underlying station + credential availability at runtime (e.g.
    /// after the user saves/clears AllStar credentials, which requires rebuilding
    /// the station). Restarts polling if it was running.
    public func reconfigure(station: StationDriving, hasCredentials: Bool) {
        let wasRunning = timer != nil
        stop()
        // A capture lives in the engine being replaced, so tell that one.
        endPacketCaptureForCall()
        self.station = station
        self.hasCredentials = hasCredentials
        // A rebuilt engine starts at its own 120 s default and counts forced
        // stops from zero: give it the user's time-out and forget the old seq.
        lastForcedSeq = 0
        try? station.setTxTimeout(.seconds(txTimeoutSeconds))
        try? station.setVoxPrerollMs(voxEnabled ? Self.voxPrerollMS : 0)
        // A rebuilt station is a new engine: give it the same trust list, so a
        // credential save can never quietly forget the operator's sticks.
        try? station.setVocoderTrust(vocoderSerials)
        pushStickChoice(to: station)
        try? station.setDStarVocoder(dstarVocoder)
        try? station.setP25Vocoder(p25Vocoder)
        try? station.setM17Vocoder(m17Vocoder)
        try? station.setPortalAuth(signInMethod)
        // And a new engine numbers its pictures from scratch with the
        // decoder off: forget the old one's numbers and context, and
        // configure this one.
        resetSstvForNewEngine()
        if wasRunning { start() }
    }

    /// Begin polling at `interval` (default 20 Hz). Polls once immediately so the
    /// UI shows fresh state without waiting a tick. Idempotent.
    public func start(interval: TimeInterval = 0.05) {
        stop()
        // The level graph's samples are one per tick; ticks from before the
        // stop would sit beside new ones as if no time had passed.
        meters.resetLevels()
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    /// Whether the poll loop is running. The main window asks before it calls
    /// `start()`, because `start()` restarts the loop: one extra poll and a new
    /// timer phase each time. Re-evaluating on every PTT edge would otherwise
    /// poll twice per edge.
    public var isPolling: Bool { timer != nil }

    /// Stop the poll loop.
    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Whether the UI poll loop is running.
    var pollRunning: Bool { timer != nil }

    deinit {
        timer?.invalidate()
        sstvClockCancel?()
    }

    /// Advance observed state from one snapshot, then drain queued lifecycle
    /// events so the station's queue never grows. Called on each poll tick.
    public func poll() {
        if let snap = try? station.readSnapshot() {
            // Write-on-change throughout (astar-3e04): this runs 20×/s, and
            // under the old ObservableObject every write announced a change,
            // changed or not — unconditional assignment kept the whole UI
            // re-rendering forever. Observation now skips a write of an equal
            // value on its own, but the guard stays: it does not depend on
            // that, and it skips the work. Only a real edge may touch an
            // observed property.
            if status != snap.status { status = snap.status }
            // A flag read, until a callsign follow is waiting on the call.
            rebuildAccountStationWhenIdle()
            if ptt != snap.ptt { ptt = snap.ptt }
            if pttSources != snap.pttSources { pttSources = snap.pttSources }
            // A forced stop is announced once per engine sequence number; the
            // seq stays put between events, so equality is the dedupe.
            if snap.pttForcedSeq != 0, snap.pttForcedSeq != lastForcedSeq {
                lastForcedSeq = snap.pttForcedSeq
                if let reason = snap.pttForcedReason {
                    lastForcedStop = PTTForcedStop(
                        seq: snap.pttForcedSeq, sources: snap.pttForcedSources,
                        reason: reason, txTimeoutSeconds: Int(snap.pttTxTimeoutMS / 1000),
                        at: Date())
                }
            }
            // Talk-timer key tracking: stamp the start of a continuous transmit
            // on the rising edge and clear it on the falling edge, so the timer
            // measures *this* hold and resets every unkey (mirrors the repeater
            // TOT). Covers every key source — the snapshot's `ptt` already folds
            // in the PTT button, VOX, and the serial handset.
            if snap.ptt {
                if keyedSince == nil { keyedSince = Date() }
            } else if keyedSince != nil {
                keyedSince = nil
            }
            if remotePTT != snap.remotePTT { remotePTT = snap.remotePTT }
            // The first round-trip reading of an answered call, once, for the log.
            if snap.status != .answered {
                loggedRoundTrip = false
            } else if !loggedRoundTrip, let rtt = snap.rttMS {
                loggedRoundTrip = true
                NSLog("[astar] call answered rtt=%ldms", rtt)
            }
            if negotiatedFormat != snap.negotiatedFormat {
                negotiatedFormat = snap.negotiatedFormat
                if let format = snap.negotiatedFormat {
                    NSLog("[astar] call codec=%@", String(describing: format))
                }
            }
            if denoiseSummary != snap.denoiseSummary {
                denoiseSummary = snap.denoiseSummary
            }
            if denoiseChain != snap.denoiseChain { denoiseChain = snap.denoiseChain }
            if dtmfPlayed != snap.dtmfPlayed { dtmfPlayed = snap.dtmfPlayed }
            if dtmfTotal != snap.dtmfTotal { dtmfTotal = snap.dtmfTotal }
            let warning = Self.audioDeviceWarning(
                speakerStopped: snap.speakerStopped, micStopped: snap.micStopped)
            if audioDeviceWarning != warning { audioDeviceWarning = warning }
            if m17Available != snap.m17Available { m17Available = snap.m17Available }
            if dstarAvailable != snap.dstarAvailable { dstarAvailable = snap.dstarAvailable }
            // D-Star's own fields are NOT in the snapshot — the engine keeps
            // them behind a second call that crosses the ABI with a buffer and
            // parses JSON. So it is asked only while a D-Star session is live,
            // never on the idle path, and never on a poll for another network.
            if snap.dstarActive {
                let state = try? station.dstarState()
                if dstarTalker != state?.talker { dstarTalker = state?.talker }
                if dstarSlowText != state?.slowText { dstarSlowText = state?.slowText }
                if dstarLink != state?.link { dstarLink = state?.link }
            } else if dstarLink != nil || dstarTalker != nil || dstarSlowText != nil {
                clearDStarState()
            }
            // M17's own fields are behind the same second ABI call D-Star's
            // and YSF's are, and cost the same buffer crossing plus JSON
            // parse — so they are asked for only while a session is live.
            // `talker` is the whole reason to ask: PTT, remote PTT and the
            // meters are already in the snapshot above.
            if snap.m17Active {
                let state = try? station.m17State()
                if m17Talker != state?.talker { m17Talker = state?.talker }
                if m17Link != state?.link { m17Link = state?.link }
            } else if m17Link != nil || m17Talker != nil {
                clearM17State()
            }
            if ysfAvailable != snap.ysfAvailable { ysfAvailable = snap.ysfAvailable }
            // Same arrangement as D-Star's above, for the same reason: YSF's
            // own fields cost an ABI crossing and a JSON parse, so they are
            // asked for only while a link is live.
            if snap.ysfActive {
                let state = try? station.ysfState()
                if ysfLastHeard != state?.lastHeard { ysfLastHeard = state?.lastHeard }
                if ysfReceiving != (state?.receiving ?? false) {
                    ysfReceiving = state?.receiving ?? false
                }
                if ysfLink != state?.link { ysfLink = state?.link }
                if ysfUnsupportedMode != state?.unsupportedMode {
                    ysfUnsupportedMode = state?.unsupportedMode
                }
            } else if ysfLink != nil || ysfLastHeard != nil || ysfReceiving
                || ysfUnsupportedMode != nil
            {
                clearYSFState()
            }
            if nxdnAvailable != snap.nxdnAvailable { nxdnAvailable = snap.nxdnAvailable }
            // Same arrangement as YSF's above, for the same reason: NXDN's own
            // fields cost an ABI crossing and a JSON parse, so they are asked
            // for only while a link is live.
            if snap.nxdnActive {
                let state = try? station.nxdnState()
                if nxdnLastHeard != state?.lastHeard { nxdnLastHeard = state?.lastHeard }
                if nxdnReceiving != (state?.receiving ?? false) {
                    nxdnReceiving = state?.receiving ?? false
                }
                if nxdnLink != state?.link { nxdnLink = state?.link }
            } else if nxdnLink != nil || nxdnLastHeard != nil || nxdnReceiving {
                clearNXDNState()
            }
            if p25Available != snap.p25Available { p25Available = snap.p25Available }
            // Same arrangement as NXDN's above, for the same reason: P25's own
            // fields cost an ABI crossing and a JSON parse, so they are asked
            // for only while a link is live.
            if snap.p25Active {
                let state = try? station.p25State()
                if p25LastHeard != state?.lastHeard { p25LastHeard = state?.lastHeard }
                if p25Receiving != (state?.receiving ?? false) {
                    p25Receiving = state?.receiving ?? false
                }
                if p25Encrypted != (state?.encrypted ?? false) {
                    p25Encrypted = state?.encrypted ?? false
                }
                // Latch: set by an encrypted over, released only when a new
                // over is in progress and not (yet) known to be encrypted.
                if p25Encrypted {
                    p25LastOverEncrypted = true
                } else if p25Receiving {
                    p25LastOverEncrypted = false
                }
                if p25Link != state?.link { p25Link = state?.link }
                if p25VocoderNotice != state?.vocoderNotice {
                    p25VocoderNotice = state?.vocoderNotice
                }
            } else if p25Link != nil || p25LastHeard != nil || p25Receiving || p25Encrypted {
                clearP25State()
            }
            if dmrAvailable != snap.dmrAvailable { dmrAvailable = snap.dmrAvailable }
            // Same arrangement as NXDN's above, for the same reason: DMR's own
            // fields cost an ABI crossing and a JSON parse, so they are asked
            // for only while a link is live. Nothing read here is a secret —
            // `DMRState` has no field the master password could occupy.
            if snap.dmrActive {
                let state = try? station.dmrState()
                if dmrLastHeard != state?.lastHeard { dmrLastHeard = state?.lastHeard }
                if dmrReceiving != (state?.receiving ?? false) {
                    dmrReceiving = state?.receiving ?? false
                }
                if dmrLink != state?.link { dmrLink = state?.link }
            } else if dmrLink != nil || dmrLastHeard != nil || dmrReceiving {
                clearDMRState()
            }
            // EchoLink has a login as well as a call, so its state is read
            // while either is in hand — see `refreshEchoLink(snapshot:)`.
            refreshEchoLink(snapshot: snap)
            // Fold the three per-network talkers into the one property the UI
            // reads. Done here, after every source has been advanced, so a
            // single poll can never publish a `lastHeard` from the network
            // that was live a tick ago.
            refreshHeardHistory(snapshot: snap)
            refreshLastHeard()
            // Quarter-second peak-hold for the VU meters (astar-f78a) so they read
            // steadily instead of flickering at the poll rate.
            let meterNow = Date()
            meters.update(
                txDB: snap.txDB, rxDB: snap.rxDB, inputDB: snap.inputDB, voxDB: snap.voxDB,
                txDBHeld: txPeak.push(snap.txDB, now: meterNow),
                rxDBHeld: rxPeak.push(snap.rxDB, now: meterNow),
                rttMS: snap.rttMS)
            // One sample a tick for the level graph: the poll's 20 Hz is the
            // graph's sample rate.
            meters.sampleLevels(keyed: snap.ptt)
            // Receive-path health (iax-rxjb) — the call-quality line's
            // numbers. Written on change through the same leaf the meters
            // use, so a moving jitter estimate redraws one caption and not
            // the popover.
            meters.update(quality: snap.rxQuality)
            // The speaker monitor's state, on the same tick as the meters,
            // so a monitor device that fails mid-call is named under its
            // picker. Publish-on-change, like everything else here.
            refreshMonitorState()

            // Half-duplex RX suppression (astar-eaab). When NOT full-duplex and
            // the local transmit is keyed, hard-mute RX so the operator doesn't
            // hear their own TX returned — a local AllStar node mixes the keyed
            // audio back into the RX stream (the "echo"). Restore the user's
            // configured output gain the instant PTT drops. Driven off the
            // snapshot's `ptt` so it covers every key source (hold-to-talk, VOX,
            // serial UCI150). Full-duplex (headphones) leaves RX untouched so
            // simultaneous TX+RX still works. Edge-only: push a gain change to
            // the station solely on the mute/unmute transition.
            let shouldMuteRX = !fullDuplex && snap.ptt
            if shouldMuteRX != rxMutedForHalfDuplex {
                rxMutedForHalfDuplex = shouldMuteRX
                try? station.setOutputGain(shouldMuteRX ? 0 : desiredOutputGain)
            }

            // On a SUCCESSFUL connect (status reaches .answered), auto-record the
            // dialed node as a recent — once per call (the flag is reset on each
            // fresh dial). Re-dialing the same node updates its lastUsed rather
            // than duplicating (recordRecent upserts by node).
            if snap.status == .answered, !recordedRecentForCall, let node = dialedNode {
                recordedRecentForCall = true
                // Stamp the network the call actually went out on (astar-c2e5)
                // rather than always defaulting to AllStar.
                let network = activeCallNetwork ?? .allstar
                // An EchoLink call is saved under the callsign the station
                // list gives it, whichever of number or callsign was dialled,
                // so the recent and a starred favorite are one entry.
                let target = network == .echolink ? echolinkCanonicalTarget(node) : node
                directoryStore.recordRecent(node: target, label: target, network: network)
                directoryChanged()
            }

            // The complementary edge (astar-9f48): a dial went out (`.dialing`
            // observed) and the status fell back to hangup/idle without ever
            // answering — the core's give-up, reported over the FFI as a plain
            // `.hangup`. Publish the no-answer message. `dialedNode` is nil
            // after a user `disconnect()` (which also drops the latch first),
            // so an intentional hangup can't misfire.
            switch snap.status {
            case .dialing:
                if dialedNode != nil { dialAwaitingAnswer = true }
            case .answered:
                dialAwaitingAnswer = false
                if lastDialFailure != nil { lastDialFailure = nil }
            case .hangup, .idle:
                if dialAwaitingAnswer {
                    dialAwaitingAnswer = false
                    if let node = dialedNode {
                        lastDialFailure = "Node \(DialTarget.spoken(node)) didn’t answer."
                    }
                }
            }

            // Re-assert the configured spectrum decay on the edge into `.answered`
            // (astar-68a6). The engine's `setSpectrumDecay` only touches analyzers
            // that exist when it's called; the call's TX/RX analyzers come up here,
            // at the engine's 800 dB/s default — so push the app-global value again
            // now that they're live. Edge-only (one push per connect) to stay cheap.
            if snap.status == .answered, lastPolledStatus != .answered {
                try? station.setSpectrumDecay(dbPerSecond: spectrumDecayDbPerSec)
            }
            // A call that ended without a hang-up (the node dropped us) gives
            // the platform's audio back; a no-op when `disconnect()` already did.
            // A dial can go idle→hangup between two polls, so a hang-up ends
            // the audio whatever the previous poll saw (`endCallAudio()` is
            // once-only). Idle alone may just be a dial the engine has not
            // yet reported, so it ends the audio only after a live call.
            if snap.status == .hangup
                || (snap.status == .idle
                    && (lastPolledStatus == .answered || lastPolledStatus == .dialing))
            {
                endCallAudio()
            }
            // M17 TX-override teardown on the poll path (astar-5d8e): a call
            // that ends without the user calling `disconnect()` — the remote
            // end/node drops us — never reaches that method, so this edge is
            // the only place that restores the standard TX chain and clears
            // the stale `activeCallNetwork` for that case. `disconnect()`
            // already clears `activeCallNetwork` synchronously before this
            // ever runs again, so a user-initiated hangup can't double-fire
            // this (edge-triggered on the transition, like the spectrum-decay
            // check above).
            if activeCallNetwork == .m17, snap.status == .hangup || snap.status == .idle,
                lastPolledStatus != .hangup, lastPolledStatus != .idle
            {
                restoreStandardTxProcessing()
                setActiveCallNetwork(nil)
                clearM17State()
            }
            // The same edge for D-Star: a link the reflector dropped, or a
            // dongle pulled out of the USB port, never reaches `disconnect()`.
            // There is no TX override to restore — D-Star does not have one —
            // so this only clears the stale network and the last-heard fields,
            // which would otherwise name a talker from a session that ended.
            if activeCallNetwork == .dstar, snap.status == .hangup || snap.status == .idle,
                lastPolledStatus != .hangup, lastPolledStatus != .idle
            {
                setActiveCallNetwork(nil)
                clearDStarState()
            }
            // And the same for YSF — a reflector that dropped the link, or a
            // dongle pulled out mid-listen, never reaches `disconnect()`.
            if activeCallNetwork == .ysf, snap.status == .hangup || snap.status == .idle,
                lastPolledStatus != .hangup, lastPolledStatus != .idle
            {
                setActiveCallNetwork(nil)
                clearYSFState()
            }
            // And the same for NXDN, for the same reasons.
            if activeCallNetwork == .nxdn, snap.status == .hangup || snap.status == .idle,
                lastPolledStatus != .hangup, lastPolledStatus != .idle
            {
                setActiveCallNetwork(nil)
                clearNXDNState()
            }
            // And for P25. A link that FAILED — 120 s with nothing heard, or a
            // receive error — stays in the engine, holding the voice lane,
            // until it is disconnected; nothing else will, so this edge does.
            // It also remembers the target, so the popover can say the link
            // was lost (not merely that a call ended) and offer it again.
            if activeCallNetwork == .p25, snap.status == .hangup || snap.status == .idle,
                lastPolledStatus != .hangup, lastPolledStatus != .idle
            {
                if p25Link == .failed, let target = dialedNode {
                    p25LostTarget = target
                    // The lost link is the message; "didn't answer" would be
                    // wrong for a link that was up, and is no truer for one
                    // that never came up.
                    dialAwaitingAnswer = false
                    lastDialFailure = Self.p25LinkLostMessage
                    try? station.p25Disconnect()
                }
                setActiveCallNetwork(nil)
                clearP25State()
            }
            // And for DMR — a master that dropped the login, or a dongle
            // pulled out mid-listen, never reaches `disconnect()`.
            if activeCallNetwork == .dmr, snap.status == .hangup || snap.status == .idle,
                lastPolledStatus != .hangup, lastPolledStatus != .idle
            {
                setActiveCallNetwork(nil)
                clearDMRState()
            }
            // And for EchoLink — the far station hanging up, or the link
            // timing out, never reaches `disconnect()`. The login stays up.
            if activeCallNetwork == .echolink, snap.status == .hangup || snap.status == .idle,
                lastPolledStatus != .hangup, lastPolledStatus != .idle
            {
                setActiveCallNetwork(nil)
                clearEchoLinkCall()
            }
            advanceRecording(status: snap.status)
            advanceSstv(status: snap.status)
            lastPolledStatus = snap.status
            openWaitingMicMonitor()
            // "Receiving" = far end keyed (when the node reports it) OR live rx
            // audio activity (the reliable signal for most AllStar nodes). The
            // gate runs every tick so its hangover advances.
            // An encrypted P25 over is keyed but muted: nothing plays, so the
            // RX meter and the menu-bar star must not say something is.
            // `p25Encrypted` is mirrored above, in this same poll.
            let farKeyed = snap.remotePTT && !p25Encrypted
            let nowReceiving =
                farKeyed || rxActivityGate.update(level: snap.rxDB, now: Date())
            if receiving != nowReceiving { receiving = nowReceiving }

            // Software VOX: feed the mic level to the gate and press/release the
            // `.vox` source on the edge. The engine ORs it with the button,
            // serial and Bluetooth, so VOX closing never unkeys another holder.
            if voxEnabled && !txDisabled {
                // Half-duplex (default): don't let VOX key while receiving — the
                // far end's audio bleeding from the speaker into the mic would
                // feed back (the parrot loop). Release any held key.
                if !fullDuplex && receiving {
                    if voxKeyed {
                        voxKeyed = false
                        keyStation(false, source: .vox)
                    }
                } else {
                    // Key from the continuous mic loudness (metered even while
                    // unkeyed, iax-5c30) — not txDB, which is floored until we
                    // key, and not the peak `inputDB`, which one click fills.
                    let keyed = voxGate.update(level: snap.voxDB, now: now())
                    if keyed != voxKeyed {
                        voxKeyed = keyed
                        keyStation(keyed, source: .vox)
                    }
                }
            }

            // Drive PTT from the optional source (serial UCI150, software VOX,
            // …) off this same snapshot, on the main thread, satisfying the
            // station's single-thread contract. A non-nil result is a keying
            // edge to forward; `nil` means "leave PTT alone this tick".
            // It gets `farKeyed`, not the raw `remotePTT`: during a muted
            // encrypted P25 over the far end is keyed but nothing plays, and
            // nothing may key or count as receiving off that.
            if let pttSourceTick, let on = pttSourceTick(farKeyed, snap.rxDB) {
                // A press with no call up, made while Settings or the wizard is
                // open, is only detected, never acted on. Letting go always
                // goes through. Idle here also covers dialing and connecting.
                if !on || status == .answered
                    || SetupPaneButtonRule.idlePress(setupPaneOpen: setupPaneOpen)
                {
                    keyStation(on, source: .serial)
                }
            }
        }
        while (try? station.readEvent()) != nil {}
    }

    // MARK: - Commands (pass through to the station)

    /// Why a connect was refused before dialing.
    /// `Equatable` explicitly: the payload-carrying cases below cost the
    /// automatic conformance a payload-free enum gets for free, and the
    /// suites compare these by value.
    public enum ConnectError: Error, Equatable, LocalizedError {
        /// No AllStarLink account is configured. Connections require one — guest
        /// dialing was removed (au-1517) so every call goes on air as the user's
        /// node, never anonymously.
        case needsAccount
        /// The requested network isn't dialable yet (astar-9b3e): the engine
        /// only speaks AllStar today. Defensive-only — the UI never offers a
        /// network outside `Network.available`, so this should be unreachable
        /// from normal use.
        case unsupportedNetwork
        /// The M17 dial field's text doesn't parse as `host[:port]/module`
        /// (astar-c2e5) — see `M17Dial.parse(_:)`.
        case badM17Target
        /// M17 requires a callsign: the engine sends it in every frame, so a
        /// dial with an empty `m17Callsign` is refused before it ever reaches
        /// the station (astar-c2e5).
        case missingCallsign
        /// The text named a reflector in the directory but no module
        /// (astar-refl-ship). Carries the entry's id so the message can name
        /// what *was* understood. Not a parse failure: the reflector resolved,
        /// the room did not, and there is nothing to default it to — on these
        /// networks the module is the room, so a guess would connect the
        /// operator to a conversation they never asked for. The UI keeps
        /// Connect off in this state, so reaching this error means something
        /// dialled anyway (Enter on an incomplete field).
        case needsModule(String)
        /// The text named a reflector the directory lists but astar cannot
        /// dial — no `dial` object, or a `kind` this build has no protocol
        /// for. Refusing is the point of listing it (astar-refl-ship).
        case reflectorNotDialable(String)
        /// Another dial is already in flight (astar-dialrace, single-flight):
        /// refused, touching nothing, rather than let a second engine call
        /// start alongside it. Transient — retry once the in-flight dial's
        /// engine call returns (which it always does; nothing here can hang
        /// forever). This is what makes the "inverse teardown" hazard (a
        /// stale dial's completion tearing down a NEWER dial's live session)
        /// impossible by construction rather than merely unreachable today.
        case dialInProgress
        /// A DMR password test holds the dial slot, so neither a dial nor
        /// another test can start until it returns, within seconds.
        case testInProgress
        /// The platform could not ready its audio for a call (the iPhone's
        /// `AVAudioSession`), so nothing was dialled.
        case audioSessionFailed
        /// A call is up, so a DMR password cannot be tested: the test would
        /// log in beside it, and many networks allow one login per radio ID.
        case callInProgress
        /// The D-Star dial field's text names nothing in the directory and
        /// does not parse as `host[:port]/module` either.
        case badDStarTarget
        /// D-Star was dialled with the dongle chosen and none present. Refused
        /// here rather than at the engine so the message can say what to do
        /// about it. Defensive — the picker does not offer D-Star without a
        /// vocoder — but reachable if the dongle is unplugged between the
        /// picker appearing and Connect being pressed.
        case dstarUnavailable
        /// D-Star was dialled with the software vocoder chosen in a build that
        /// does not contain it. Never answered by quietly using the dongle.
        case dstarSoftwareVocoderMissing
        /// The YSF dial field's text names nothing in the directory and does
        /// not parse as `host[:port]` either.
        case badYSFTarget
        /// YSF was dialled with no vocoder present. Same shape and the same
        /// dongle as ``dstarUnavailable``, and a separate case so the message
        /// can name the network the operator actually chose.
        case ysfUnavailable
        /// The NXDN dial field's text names nothing in the directory and does
        /// not parse as `host[:port]/talkgroup` either — including a bare
        /// address with no talkgroup, which is a target with the room
        /// missing rather than a target astar may guess at.
        case badNXDNTarget
        /// NXDN was dialled with no vocoder present. Same shape and the same
        /// dongle as ``dstarUnavailable``, and a separate case so the message
        /// can name the network the operator actually chose.
        case nxdnUnavailable
        /// NXDN was dialled with no NXDN id configured. Its own case rather
        /// than `missingCallsign` because it is its own credential: NXDN
        /// addresses stations by number and transmits no callsign at all.
        case missingRadioID
        /// The configured NXDN id is not one a station may transmit as —
        /// `0`, or above the `65519` the standard reserves. Refused rather
        /// than clamped: a number nobody registered is somebody else's.
        case radioIDOutOfRange
        /// The DMR dial field's text names no complete target: no talkgroup,
        /// no network, an unparseable address, or a slot that is not 1 or 2.
        /// A DMR target is four things and three of them are not defaultable.
        case badDMRTarget
        /// DMR was dialled with no vocoder present. Same shape and the same
        /// dongle as ``dstarUnavailable``, and a separate case so the message
        /// can name the network the operator actually chose.
        case dmrUnavailable
        /// The P25 dial field's text names nothing in the directory and does
        /// not parse as `host[:port]`, with or without a talkgroup.
        case badP25Target
        /// P25 was dialled in a build without it. A build fact, so the
        /// message says so rather than asking for hardware.
        case p25Unavailable
        /// An AMBE network was dialled while this Mac trusts no vocoder
        /// stick. The engine would refuse too; saying so here lets the popover
        /// offer the way out — Settings → Hardware — instead of telling the
        /// operator to plug in a stick that may well be plugged in already.
        case noTrustedVocoder(Network)
        /// DMR was dialled with no radio ID configured. Its own case rather
        /// than ``missingRadioID`` — which is NXDN's — because the two are
        /// different numbers with different registrations, and a message that
        /// named the wrong one would send the operator to the wrong page.
        case missingDMRRadioID
        /// The configured DMR ID is not one the wire can carry: `0`, or wider
        /// than the 24 bits a `DMRD` source address holds. Unlike NXDN's
        /// 16-bit refusal a registered 7-digit ID FITS here, so this is
        /// reachable only by a number nobody issued.
        case dmrRadioIDOutOfRange
        /// No master password is saved for this DMR network. Every dialable
        /// row in the directory publishes `requires: ["dmr_id", "password"]`,
        /// and refusing here — with a message that says where the network
        /// issues one — beats an `MSTNAK` the operator cannot interpret.
        case missingDMRPassword
        /// BrandMeister was dialled without consent recorded. Not a failure:
        /// the operator has not said they accept BrandMeister's own terms, and
        /// astar does not put anyone on a private network that enforces its
        /// own access rules without that. No control sets the flag today —
        /// this build does not offer BrandMeister at all — so a typed address
        /// is the only way here.
        case brandmeisterNotConsented
        /// EchoLink was dialled with no directory login. A call needs one:
        /// the engine finds the station's address in the directory's list.
        case echolinkNotLoggedIn
        /// The text is not shaped like a node number or callsign at all.
        /// Carries the text.
        case echolinkUnknownStation(String)
        /// The text is a node number or callsign, but the station list in
        /// hand does not have it. The list may be up to ten minutes old, so
        /// a fresh one has been asked for as this was thrown.
        case echolinkNotListedYet(String)

        public var errorDescription: String? {
            switch self {
            case .needsAccount:
                return "Add your AllStarLink account in Settings to connect."
            case .audioSessionFailed:
                return "Couldn't start the iPhone's audio."
            case .unsupportedNetwork:
                return "astar's engine doesn't support Hamlink yet."
            case .badM17Target:
                return
                    "Enter an M17 target as host[:port]/module, "
                    + "e.g. m17-reflector.example:17000/A."
            case .missingCallsign:
                return "Enter your callsign to connect via M17."
            case .needsModule(let name):
                return "\(name) needs a module — try \(name) A."
            case .reflectorNotDialable(let name):
                return "astar can't connect to \(name) yet."
            case .dialInProgress:
                return "Already connecting — try again in a moment."
            case .testInProgress:
                return "A test is still running. Try again in a moment."
            case .callInProgress:
                return DmrTestButton.finishCallFirst
            case .badDStarTarget:
                return
                    "Enter a reflector name and module (XLX836 A), "
                    + "or an address as host[:port]/module."
            case .dstarUnavailable:
                return
                    "D-Star needs a vocoder dongle attached, or the software "
                    + "vocoder chosen in Settings → Vocoders."
            case .dstarSoftwareVocoderMissing:
                return
                    "This build of astar doesn't include the software D-Star "
                    + "vocoder. Choose the dongle in Settings → Vocoders."
            case .badYSFTarget:
                return
                    "Enter a reflector name, or an address as host:port "
                    + "(for example ysf.example:42000)."
            case .ysfUnavailable:
                return
                    "System Fusion needs a ThumbDV vocoder dongle attached — "
                    + "astar has no software AMBE decoder."
            case .badNXDNTarget:
                return
                    "Enter an NXDN talkgroup, or an address as host:port/talkgroup "
                    + "(for example nxdn.example:41400/100)."
            case .nxdnUnavailable:
                return
                    "NXDN needs a ThumbDV vocoder dongle attached — "
                    + "astar has no software AMBE decoder."
            case .missingRadioID:
                return "Enter your NXDN ID in Settings to connect via NXDN."
            case .radioIDOutOfRange:
                return
                    "An NXDN ID is a number from \(NxdnID.minimum) to \(NxdnID.maximum) — "
                    + "it isn’t your DMR radio ID."
            case .badDMRTarget:
                return
                    "A DMR target is a network, a master, a talkgroup and a timeslot — "
                    + "pick a network and enter a talkgroup, or type "
                    + "system:host:port/talkgroup/timeslot."
            case .dmrUnavailable:
                return
                    "DMR needs a ThumbDV vocoder dongle attached — "
                    + "astar has no software AMBE decoder."
            case .badP25Target:
                return
                    "Enter a P25 talkgroup from the directory, or an address as host:port "
                    + "(for example p25.example:41000)."
            case .p25Unavailable:
                return "This build of astar doesn't include P25."
            case .noTrustedVocoder(let network):
                return VocoderSetupPrompt.noTrustedVocoderMessage(for: network)
            case .missingDMRRadioID:
                return "Enter your DMR radio ID in Settings to connect via DMR."
            case .dmrRadioIDOutOfRange:
                return
                    "A DMR radio ID is a number from 1 to \(RadioID.maximum) — "
                    + "check your registration at radioid.net."
            case .missingDMRPassword:
                return
                    "Add this network’s DMR password in Settings — each DMR network "
                    + "issues its own."
            case .brandmeisterNotConsented:
                return
                    "BrandMeister enforces its own access rules, and astar does not "
                    + "connect to it yet."
            case .echolinkNotLoggedIn:
                return "Log in to EchoLink to call a station."
            case .echolinkUnknownStation(let target):
                return "\(target) isn’t in the EchoLink station list."
            case .echolinkNotListedYet:
                return "Not in the station list yet — refreshing…"
            }
        }
    }

    /// Dial a node via the authenticated WebTransceiver path (routes through the
    /// user's node — on air). **Requires an AllStarLink account**: with no
    /// credentials configured this throws `ConnectError.needsAccount` and does
    /// not dial (guest mode was removed in au-1517).
    ///
    /// **Blocking worker** — the WT path mints a portal token over HTTP (~400ms),
    /// so callers must run this OFF the main thread and hop back to the main actor
    /// to publish results. Before dialing it tears down any prior call (a failed
    /// or partial connect leaves the station mid-call, which makes a fresh dial
    /// return IAX -4 "a call is already in progress"). The teardown is best-effort;
    /// its error is ignored.
    public func connect(node: String) throws {
        try connect(node: node, address: nil)
    }

    /// Dial on a specific network (astar-9b3e). `.allstar` is today's dial,
    /// verbatim; `.hamlink` is defensive-only until the engine gains reflector
    /// support (iax-b3d7) — the UI never offers it while unavailable.
    public func connect(node: String, network: Network) throws {
        try withCallAudio { try dial(node: node, network: network) }
    }

    private func dial(node: String, network: Network) throws {
        switch network {
        case .allstar:
            // `publishNetwork: true` makes `connectAllStar` stamp
            // `activeCallNetwork = .allstar` itself, INSIDE its
            // `releaseDial` `onCurrent` closure (astar-dialrace, review
            // round 3) — atomic with the generation re-check, same as
            // `connectM17` does for `.m17`. This used to be a separate
            // `setActiveCallNetwork(.allstar)` call made by this wrapper
            // AFTER `connectAllStar` returned: a disconnect landing in the
            // gap between "connectAllStar's atomic critical section decided
            // success" and "this out-of-band write actually ran" could get
            // clobbered right back to `.allstar` — a smaller instance of the
            // exact bug this whole fix targets, just one layer up.
            try connectAllStar(node: node, address: nil, publishNetwork: true)
        case .hamlink:
            throw ConnectError.unsupportedNetwork
        case .m17:
            try connectM17(target: node)
        case .dstar:
            try connectDStar(target: node)
        case .ysf:
            try connectYSF(target: node)
        case .nxdn:
            try connectNXDN(target: node)
        case .dmr:
            try connectDMR(target: node)
        case .p25:
            try connectP25(target: node)
        case .echolink:
            try connectEchoLink(target: node)
        }
    }

    /// Turn the M17 dial field's text into a host, port and module —
    /// **directory first, address second** (astar-refl-ship).
    ///
    /// `M17-002 A` is a name; `m17.example:17000/A` is an address. Asking the
    /// address parser first would be wrong rather than merely unhelpful: a
    /// reflector name is a well-formed hostname, so the address grammar
    /// accepts one happily and dials whatever DNS says it is. The directory
    /// therefore gets first refusal, and `notInDirectory` — an unknown name,
    /// or a directory that was never loaded at all — is the only way through
    /// to `M17Dial.parse`, which behaves exactly as it did before.
    private func m17Target(_ target: String) throws -> (
        host: String, port: UInt16, module: Character
    ) {
        switch resolveReflector(target, network: .m17) {
        case .ready(let reflector):
            guard let module = reflector.module else {
                // Unreachable for M17 — a module-addressing dial resolves to
                // `needsModule` without one — but stated rather than forced,
                // because the alternative is inventing a letter.
                throw ConnectError.needsModule(reflector.entry.id)
            }
            return (host: reflector.host, port: reflector.port, module: module)
        case .needsModule(let entry):
            throw ConnectError.needsModule(entry.id)
        case .notDialable(let entry):
            throw ConnectError.reflectorNotDialable(entry.id)
        case .notInDirectory:
            guard let parsed = M17Dial.parse(target) else {
                throw ConnectError.badM17Target
            }
            return parsed
        }
    }

    /// The `.m17` arm of `connect(node:network:)` (astar-c2e5/iax-f2b8 Task 8).
    /// Resolves `target` via `m17Target` — directory first, address second —
    /// and requires a non-empty
    /// `m17Callsign` BEFORE touching any state (mirrors the `needsAccount`
    /// guard: a bad dial string or missing callsign must leave the session
    /// untouched). Only then tears down any stale prior call, records the
    /// raw dial string as `dialedNode` (so the status card shows it, same as
    /// the AllStar arm), and dials — `activeCallNetwork` is set only once
    /// `connectM17` itself succeeds, so a failed dial never reports `.m17` as
    /// active.
    private func connectM17(target: String) throws {
        let parsed = try m17Target(target)
        let callsign = m17Callsign.trimmingCharacters(in: .whitespaces)
        guard !callsign.isEmpty else {
            throw ConnectError.missingCallsign
        }
        // Note (astar-5d8e): if the PREVIOUS M17 call already ended engine-side
        // but `poll()`'s teardown edge hasn't ticked over it yet,
        // `activeCallNetwork` is still stale at `.m17` here and the standard
        // chain was never restored — this M17→M17 redial doesn't need that to
        // have happened, though: `pushM17TxOverrides()` below unconditionally
        // re-pushes the (possibly just-edited) M17 set on every successful
        // dial, so the race self-heals rather than leaking anything.
        //
        // Claim exclusive dialing rights (astar-dialrace) now that validation
        // has passed — throws `.dialInProgress`, touching nothing, if
        // another dial is already in flight (single-flight; see
        // `claimDial()`'s doc comment).
        let generation = try claimDial(for: .m17)
        try? station.disconnect()
        setDialedNode(target)
        recordedRecentForCall = false  // new call → allow one recents record on .answered
        dialAwaitingAnswer = false  // fresh dial: latch re-arms when .dialing is observed
        setLastDialFailure(nil)  // and any stale no-answer message clears
        do {
            try station.connectM17(
                host: parsed.host, port: parsed.port, module: parsed.module, callsign: callsign)
        } catch {
            testPostEngineCallHook?()
            // Every post-completion write, success AND failure, is
            // generation-gated (astar-dialrace): a disconnect that landed
            // while `connectM17` was in flight already published whatever
            // the UI should show, so a stale failure here must not clobber
            // it back to "failed" (`dialedNode` was never established at
            // the engine on this path, so there's nothing to tear down).
            releaseDial(
                generation: generation,
                onCurrent: { setDialedNode(nil) },  // failed dial — drop the intent
                onStale: {})
            throw error
        }
        testPostEngineCallHook?()
        // A disconnect bumped the generation past ours while `connectM17`
        // was blocking: the session we just established is stale. Tear it
        // back down (best-effort) and publish nothing — no
        // `activeCallNetwork`, no TX-override push, no recents latch — the
        // superseding disconnect already published whatever the UI should
        // show. Both the check and the writes below run atomically with
        // `disconnect()`'s own bump+teardown (`releaseDial` → `onMainSync`).
        releaseDial(
            generation: generation, dialed: (.m17, target),
            onCurrent: {
                setActiveCallNetwork(.m17)
                // The M17 TX-processing override goes live the instant the
                // dial succeeds (astar-5d8e) — not at answer — mirroring how
                // `activeCallNetwork` itself is set here.
                pushM17TxOverrides()
            },
            onStale: {
                try? station.m17Disconnect()
                try? station.disconnect()
            })
    }

    /// Turn the D-Star dial field's text into a host, port, module and the
    /// destination reflector's callsign — **directory first, address second**,
    /// the same order and for the same reason as `m17Target`.
    ///
    /// The fourth value is what makes this more than a copy. D-Star transmits
    /// the destination in the RF header's RPT1/RPT2, and the engine derives it
    /// from the hostname when told nothing (`xlx836.…` → `XLX836` → `XRF836`
    /// on the DExtra wire). That derivation is right for a reflector reached
    /// by its published hostname and impossible for one reached by a bare IP —
    /// and the directory publishes plenty of the latter (XLX836 itself is
    /// `45.56.69.219`). So a directory dial always passes the callsign the
    /// feed gave us, and only the typed-address path leaves it to the engine.
    private func dstarTarget(_ target: String) throws -> (
        host: String, port: UInt16, module: Character, reflectorCallsign: String?
    ) {
        switch resolveReflector(target, network: .dstar) {
        case .ready(let reflector):
            guard let module = reflector.module else {
                // Unreachable — a module-addressing dial resolves to
                // `needsModule` without one — but stated rather than forced,
                // because the alternative is inventing a letter, and on D-Star
                // the letter is the room.
                throw ConnectError.needsModule(reflector.entry.id)
            }
            return (
                host: reflector.host, port: reflector.port, module: module,
                reflectorCallsign: reflector.callsign
            )
        case .needsModule(let entry):
            throw ConnectError.needsModule(entry.id)
        case .notDialable(let entry):
            throw ConnectError.reflectorNotDialable(entry.id)
        case .notInDirectory:
            guard let parsed = DStarDial.parse(target) else {
                throw ConnectError.badDStarTarget
            }
            // `nil`: let the engine derive RPT1/RPT2 from the hostname. The
            // operator typed an address we know nothing else about, and a
            // guessed reflector callsign would be transmitted on the air.
            return (
                host: parsed.host, port: parsed.port, module: parsed.module,
                reflectorCallsign: nil
            )
        }
    }

    /// The `.dstar` arm of `connect(node:network:)` (iax-4c8e).
    ///
    /// Structured exactly like `connectM17` — validate everything before
    /// touching any state, claim the single-flight dial slot, then dial with
    /// every post-completion write generation-gated — because the races are
    /// the same races (astar-dialrace) and two connect paths that guard them
    /// differently is how one of them ends up not guarding them at all.
    ///
    /// Two things are D-Star's own. The vocoder is checked up front: D-Star is
    /// hardware-only, and "no dongle" deserves a sentence about a dongle
    /// rather than the engine's generic refusal several layers down. And the
    /// engine call BLOCKS for a serial scan plus a per-port dongle init before
    /// it touches the network — around a second, sometimes more on a flaky
    /// dongle — which is why every caller runs this off the main thread.
    private func connectDStar(target: String) throws {
        let parsed = try dstarTarget(target)
        let callsign = operatorCallsign.trimmingCharacters(in: .whitespaces)
        guard !callsign.isEmpty else {
            throw ConnectError.missingCallsign
        }
        guard dstarAvailable else {
            // The software vocoder needs no stick, so "add a vocoder" would be
            // the wrong advice; it is only ever unavailable in a build without it.
            if dstarVocoder == .software { throw ConnectError.dstarSoftwareVocoderMissing }
            if vocoderSerials.isEmpty { throw ConnectError.noTrustedVocoder(.dstar) }
            throw ConnectError.dstarUnavailable
        }
        let generation = try claimDial(for: .dstar)
        try? station.disconnect()
        setDialedNode(target)
        recordedRecentForCall = false
        dialAwaitingAnswer = false
        setLastDialFailure(nil)
        do {
            try station.connectDStar(
                host: parsed.host, port: parsed.port, module: parsed.module,
                callsign: callsign, reflectorCallsign: parsed.reflectorCallsign)
        } catch {
            testPostEngineCallHook?()
            releaseDial(
                generation: generation,
                onCurrent: { setDialedNode(nil) },
                onStale: {})
            throw error
        }
        testPostEngineCallHook?()
        releaseDial(
            generation: generation, dialed: (.dstar, target),
            onCurrent: { setActiveCallNetwork(.dstar) },
            // A disconnect superseded us while the dongle was initialising:
            // the session we just established is nobody's. Tear it down.
            onStale: {
                try? station.dstarDisconnect()
                try? station.disconnect()
            })
    }

    /// Turn the YSF dial field's text into a host and port — **directory
    /// first, address second**, the same order and the same reason as
    /// `m17Target` and `dstarTarget`.
    ///
    /// Simpler than either, because there is no module: a plain YSFReflector
    /// is one room, so `needsModule` cannot arise and there is no destination
    /// callsign to transmit. What is left is the port, which YSF does not
    /// standardise — the directory row carries the real one, and only a typed
    /// address falls back to `YSFDial.defaultPort`.
    private func ysfTarget(_ target: String) throws -> (host: String, port: UInt16) {
        switch resolveReflector(target, network: .ysf) {
        case .ready(let reflector):
            return (host: reflector.host, port: reflector.port)
        case .needsModule(let entry):
            // Unreachable for YSF — `addressesModule` is false for this
            // network, so the resolver never asks for one — but stated rather
            // than silently treated as dialable.
            throw ConnectError.needsModule(entry.id)
        case .notDialable(let entry):
            throw ConnectError.reflectorNotDialable(entry.id)
        case .notInDirectory:
            guard let parsed = YSFDial.parse(target) else {
                throw ConnectError.badYSFTarget
            }
            return (host: parsed.host, port: parsed.port)
        }
    }

    /// The `.ysf` arm of `connect(node:network:)`.
    ///
    /// Structured exactly like `connectDStar` — validate before touching any
    /// state, claim the single-flight dial slot, generation-gate every write
    /// after the engine call — because the races are the same races and two
    /// connect paths guarding them differently is how one ends up not
    /// guarding them at all.
    ///
    /// Receive only: nothing here arms a transmit path, and none exists to
    /// arm. The engine call BLOCKS for a serial scan plus a per-port dongle
    /// init before it touches the network, so every caller runs this off the
    /// main thread.
    private func connectYSF(target: String) throws {
        let parsed = try ysfTarget(target)
        let callsign = operatorCallsign.trimmingCharacters(in: .whitespaces)
        guard !callsign.isEmpty else {
            throw ConnectError.missingCallsign
        }
        guard ysfAvailable else {
            if vocoderSerials.isEmpty { throw ConnectError.noTrustedVocoder(.ysf) }
            throw ConnectError.ysfUnavailable
        }
        let generation = try claimDial(for: .ysf)
        try? station.disconnect()
        setDialedNode(target)
        recordedRecentForCall = false
        dialAwaitingAnswer = false
        setLastDialFailure(nil)
        do {
            try station.connectYSF(
                host: "\(parsed.host):\(parsed.port)", callsign: callsign, options: nil)
        } catch {
            testPostEngineCallHook?()
            releaseDial(
                generation: generation,
                onCurrent: { setDialedNode(nil) },
                onStale: {})
            throw error
        }
        testPostEngineCallHook?()
        releaseDial(
            generation: generation, dialed: (.ysf, target),
            onCurrent: { setActiveCallNetwork(.ysf) },
            // A disconnect superseded us while the dongle was initialising:
            // the link we just made is nobody's. Tear it down.
            onStale: {
                try? station.ysfDisconnect()
                try? station.disconnect()
            })
    }

    /// Turn the NXDN dial field's text into a host, port and talkgroup —
    /// **directory first, address second**, the same order and the same
    /// reason as `m17Target`, `dstarTarget` and `ysfTarget`.
    ///
    /// The talkgroup is what makes this different from `ysfTarget`. An
    /// NXDNReflector registers a client only when the poll names the
    /// reflector's own id and drops every frame addressed elsewhere, so a
    /// target without one could never link — silence with the link light on.
    /// The directory carries it as the row's **id** (the feed's NXDN rows are
    /// talkgroup numbers, "100", not callsigns); a typed address has to spell
    /// it out, and one that does not is refused rather than guessed at.
    private func nxdnTarget(_ target: String) throws -> (
        host: String, port: UInt16, talkgroup: UInt16
    ) {
        switch resolveReflector(target, network: .nxdn) {
        case .ready(let reflector):
            // The id IS the talkgroup for this network. A row whose id is not
            // a number astar can transmit to is a row it cannot dial —
            // `notDialable` is the honest answer, not a guessed number.
            guard let talkgroup = NxdnID.value(reflector.entry.id) else {
                throw ConnectError.reflectorNotDialable(reflector.entry.id)
            }
            return (host: reflector.host, port: reflector.port, talkgroup: talkgroup)
        case .needsModule(let entry):
            // Unreachable for NXDN — `addressesModule` is false for this
            // network, so the resolver never asks for one — but stated rather
            // than silently treated as dialable.
            throw ConnectError.needsModule(entry.id)
        case .notDialable(let entry):
            throw ConnectError.reflectorNotDialable(entry.id)
        case .notInDirectory:
            guard let parsed = NXDNDial.parse(target), let talkgroup = parsed.talkgroup else {
                throw ConnectError.badNXDNTarget
            }
            return (host: parsed.host, port: parsed.port, talkgroup: talkgroup)
        }
    }

    /// The operator's own NXDN id, or the reason astar will not dial without
    /// one.
    ///
    /// NXDN source and destination ids are 16-bit on the wire
    /// (`NXDNGateway/NXDNNetwork.cpp`: `writeData(..., unsigned short srcId,
    /// unsigned short dstId, ...)`), which a registered DMR ID is not — six
    /// or seven digits do not fit in sixteen bits. So this reads its own
    /// field rather than truncating `dmrRadioID` into somebody else's number.
    private func nxdnRadioIDValue() throws -> UInt16 {
        let digits = NxdnID.sanitized(nxdnRadioID)
        guard !digits.isEmpty else { throw ConnectError.missingRadioID }
        guard let value = NxdnID.value(digits) else {
            throw ConnectError.radioIDOutOfRange
        }
        return value
    }

    /// The `.nxdn` arm of `connect(node:network:)`.
    ///
    /// Structured exactly like `connectYSF` — validate before touching any
    /// state, claim the single-flight dial slot, generation-gate every write
    /// after the engine call — because the races are the same races and two
    /// connect paths guarding them differently is how one ends up not
    /// guarding them at all.
    ///
    /// Receive only: nothing here arms a transmit path, and none exists to
    /// arm. The engine call BLOCKS for a serial scan plus a per-port dongle
    /// init before it touches the network, so every caller runs this off the
    /// main thread.
    private func connectNXDN(target: String) throws {
        let parsed = try nxdnTarget(target)
        let callsign = operatorCallsign.trimmingCharacters(in: .whitespaces)
        guard !callsign.isEmpty else {
            throw ConnectError.missingCallsign
        }
        let radioID = try nxdnRadioIDValue()
        guard nxdnAvailable else {
            if vocoderSerials.isEmpty { throw ConnectError.noTrustedVocoder(.nxdn) }
            throw ConnectError.nxdnUnavailable
        }
        let generation = try claimDial(for: .nxdn)
        try? station.disconnect()
        setDialedNode(target)
        recordedRecentForCall = false
        dialAwaitingAnswer = false
        setLastDialFailure(nil)
        do {
            try station.connectNXDN(
                host: "\(parsed.host):\(parsed.port)", callsign: callsign,
                radioID: radioID, talkgroup: parsed.talkgroup)
        } catch {
            testPostEngineCallHook?()
            releaseDial(
                generation: generation,
                onCurrent: { setDialedNode(nil) },
                onStale: {})
            throw error
        }
        testPostEngineCallHook?()
        releaseDial(
            generation: generation, dialed: (.nxdn, target),
            onCurrent: { setActiveCallNetwork(.nxdn) },
            // A disconnect superseded us while the dongle was initialising:
            // the link we just made is nobody's. Tear it down.
            onStale: {
                try? station.nxdnDisconnect()
                try? station.disconnect()
            })
    }

    /// Turn the P25 dial field's text into a host, port and talkgroup label —
    /// **directory first, address second**, the same order and the same
    /// reason as `nxdnTarget`.
    ///
    /// Unlike NXDN's, the talkgroup here is only a LABEL: a P25Reflector
    /// relays one talkgroup and links a client by callsign alone. So a row
    /// whose id is not a number (a parrot, a named reflector) is still
    /// dialable, with no label, and a typed `host:port` needs none.
    private func p25Target(_ target: String) throws -> (
        host: String, port: UInt16, talkgroup: UInt32?
    ) {
        switch resolveReflector(target, network: .p25) {
        case .ready(let reflector):
            return (
                host: reflector.host, port: reflector.port,
                talkgroup: P25Dial.talkgroupLabel(reflector.entry.id)
            )
        case .needsModule(let entry):
            // Unreachable for P25 — `addressesModule` is false for this
            // network — but stated rather than silently treated as dialable.
            throw ConnectError.needsModule(entry.id)
        case .notDialable(let entry):
            throw ConnectError.reflectorNotDialable(entry.id)
        case .notInDirectory:
            guard let parsed = P25Dial.parse(target) else {
                throw ConnectError.badP25Target
            }
            return parsed
        }
    }

    /// The `.p25` arm of `connect(node:network:)`.
    ///
    /// Structured exactly like `connectNXDN` — validate before touching any
    /// state, claim the single-flight dial slot, generation-gate every write
    /// after the engine call — minus the radio ID, which P25's reflector
    /// protocol does not carry. The talkgroup stays on this side: it is
    /// published for the status line and never sent.
    ///
    /// Receive only: nothing here arms a transmit path, and none exists to
    /// arm. The engine call BLOCKS for a name lookup and the link handshake,
    /// so every caller runs this off the main thread.
    private func connectP25(target: String) throws {
        let parsed = try p25Target(target)
        let callsign = operatorCallsign.trimmingCharacters(in: .whitespaces)
        guard !callsign.isEmpty else {
            throw ConnectError.missingCallsign
        }
        guard p25Available else { throw ConnectError.p25Unavailable }
        let generation = try claimDial(for: .p25)
        try? station.disconnect()
        setDialedNode(target)
        recordedRecentForCall = false
        dialAwaitingAnswer = false
        setLastDialFailure(nil)
        do {
            try station.connectP25(host: "\(parsed.host):\(parsed.port)", callsign: callsign)
        } catch {
            testPostEngineCallHook?()
            releaseDial(
                generation: generation,
                onCurrent: { setDialedNode(nil) },
                onStale: {})
            throw error
        }
        testPostEngineCallHook?()
        releaseDial(
            generation: generation, dialed: (.p25, target),
            onCurrent: {
                setP25Talkgroup(parsed.talkgroup)
                setActiveCallNetwork(.p25)
            },
            // A disconnect superseded us while the link was coming up: the
            // link we just made is nobody's. Tear it down.
            onStale: {
                try? station.p25Disconnect()
                try? station.disconnect()
            })
    }

    /// Forget a lost P25 link: the operator has moved to another network.
    /// Clears `p25LostTarget` and, when it is the lost-link line, the dial
    /// failure — never a failure some other dial left.
    public func dismissP25LinkLost() {
        if p25LostTarget != nil { p25LostTarget = nil }
        if lastDialFailure == Self.p25LinkLostMessage { lastDialFailure = nil }
    }

    /// The popover's line for a P25 link that was lost after it was dialled.
    public static let p25LinkLostMessage =
        "P25 link lost — the reflector stopped answering."

    /// Turn the DMR dial field's text into a complete target —
    /// **directory first, address second**, the same order and the same
    /// reason as `m17Target`, `dstarTarget`, `ysfTarget` and `nxdnTarget`.
    ///
    /// DMR needs FOUR things and the directory supplies only two of them. A
    /// row is a MASTER — `freedmr-network-server-freedmr-eu`, one per operator
    /// instance — so it names the network (from its `dial`'s own `system`,
    /// never from its id) and the host and port. The talkgroup and the
    /// timeslot come from what the operator typed after the row's name, which
    /// is why a bare row name is refused rather than dialled: a master with no
    /// room named is not a target, and TG is not a thing to default.
    ///
    /// The address path is the only way to reach a network the directory does
    /// not list — TGIF, astar's first and recommended target, is exactly that
    /// case — and it has to spell the system out, because a login is per
    /// network and there is nothing to infer one from.
    private func dmrTarget(_ target: String) throws -> DmrDial {
        switch resolveReflector(target, network: .dmr) {
        case .ready(let reflector):
            // The system rides on the dial, not the row id: the id is a
            // display key that happens to start with the slug, and reading a
            // network's name out of a string's prefix is how a client logs in
            // to the wrong system under someone's own registration.
            guard case .mmdvm(let system, _, _) = reflector.entry.dial else {
                throw ConnectError.reflectorNotDialable(reflector.entry.id)
            }
            guard let room = ReflectorDialText.split(target)?.module,
                let dial = DmrDial.parse(
                    "\(reflector.host):\(reflector.port)/\(room)", system: system)
            else { throw ConnectError.badDMRTarget }
            return dial
        case .needsModule(let entry):
            // Unreachable for DMR — `addressesModule` is false for an mmdvm
            // dial, so the resolver never asks for one — but stated rather
            // than silently treated as dialable.
            throw ConnectError.needsModule(entry.id)
        case .notDialable(let entry):
            throw ConnectError.reflectorNotDialable(entry.id)
        case .notInDirectory:
            guard let dial = DmrDial.parse(target, system: nil) else {
                throw ConnectError.badDMRTarget
            }
            return dial
        }
    }

    /// The 24-bit source id a DMR master addresses this station by.
    ///
    /// Unlike NXDN's 16-bit id, a registered radioid.net number FITS: 7
    /// digits is at most 9,999,999 and the field holds 16,777,215, and even
    /// the 9-digit multi-device convention (`id × 100 + nn`) fits for ids
    /// below 167,772. So this converts rather than refusing -- and refuses
    /// only the two cases that are not registrations: absent, and too wide.
    static func dmrRadioIDValue(_ text: String) throws -> UInt32 {
        let digits = RadioID.sanitized(text)
        guard !digits.isEmpty else { throw ConnectError.missingDMRRadioID }
        guard let value = UInt32(digits), value > 0, value <= RadioID.maximum else {
            throw ConnectError.dmrRadioIDOutOfRange
        }
        return value
    }

    /// The `.dmr` arm of `connect(node:network:)`.
    ///
    /// Structured exactly like `connectNXDN` — validate before touching any
    /// state, claim the single-flight dial slot, generation-gate every write
    /// after the engine call — because the races are the same races and two
    /// connect paths guarding them differently is how one ends up not
    /// guarding them at all. Two things are added to the prologue: the
    /// consent gate, and the password lookup.
    ///
    /// **The password is fetched here and passed straight through.** It is a
    /// local `let` inside this function, handed to the engine by value and
    /// gone when the function returns: it is never assigned to a property,
    /// never published, and never logged. That is the whole reason
    /// `dmrPasswords` is a store rather than a value held on the session.
    ///
    /// Receive only: nothing here arms a transmit path, and none exists to
    /// arm. The engine call BLOCKS for a serial scan, a per-port dongle init
    /// and then a multi-round-trip login, so every caller runs this off the
    /// main thread.
    private func connectDMR(target: String) throws {
        let dial = try dmrTarget(target)
        let callsign = operatorCallsign.trimmingCharacters(in: .whitespaces)
        guard !callsign.isEmpty else {
            throw ConnectError.missingCallsign
        }
        let radioID = try Self.dmrRadioIDValue(dmrRadioID)
        // The gate, before anything else about this network is looked up: an
        // operator who has not consented should not even have their password
        // read, let alone a socket opened.
        if DmrDial.family(ofSystem: dial.system)?.requiresConsent == true, !brandmeisterConsent {
            throw ConnectError.brandmeisterNotConsented
        }
        guard let password = dmrPasswords?.password(system: dial.system) else {
            throw ConnectError.missingDMRPassword
        }
        guard dmrAvailable else {
            if vocoderSerials.isEmpty { throw ConnectError.noTrustedVocoder(.dmr) }
            throw ConnectError.dmrUnavailable
        }
        let generation = try claimDial(for: .dmr)
        try? station.disconnect()
        setDialedNode(target)
        recordedRecentForCall = false
        dialAwaitingAnswer = false
        setLastDialFailure(nil)
        do {
            try station.connectDMR(
                system: dial.system, host: dial.host, port: dial.port, radioID: radioID,
                callsign: callsign, talkgroup: dial.talkgroup, timeslot: dial.timeslot,
                password: password)
        } catch {
            testPostEngineCallHook?()
            releaseDial(
                generation: generation,
                onCurrent: { setDialedNode(nil) },
                onStale: {})
            throw error
        }
        testPostEngineCallHook?()
        releaseDial(
            generation: generation, dialed: (.dmr, target),
            onCurrent: {
                // Remember the talkgroup for the picker: one defaults write,
                // only once the engine accepted the dial and nothing has
                // superseded it.
                DmrUsedTalkgroups(defaults: prefs).record(dial.talkgroup, system: dial.system)
                setActiveCallNetwork(.dmr)
            },
            // A disconnect superseded us while the dongle was initialising or
            // the login was in flight: the link we just made is nobody's.
            onStale: {
                try? station.dmrDisconnect()
                try? station.disconnect()
            })
    }

    /// Whether a call is up or being dialed on any network, asked of the engine
    /// now. For deciding whether replacing the station would hang one up:
    /// `status` is only as new as the last poll, and polling stops while
    /// Settings is open. Not observed. Main thread only.
    public func hasCallOrDial() -> Bool {
        if isConnecting || dialGenerationLock.withLock({ dialSlot == .dial }) { return true }
        return isCallUpNow()
    }

    /// Whether the engine has a call dialing or answered, or the last poll's
    /// answer if the engine can't be asked.
    private func isCallUpNow() -> Bool {
        let now = (try? station.readSnapshot())?.status ?? status
        return now == .dialing || now == .answered
    }

    /// Test the password saved for the DMR network `system`: log in to its
    /// server as the operator's radio ID, then leave. No link, no audio, no
    /// vocoder, and nothing published.
    ///
    /// Refused during a call or a dial, and no dial can start until it
    /// returns. It never hangs anything up. A call that has ended is no
    /// obstacle, and needs no `station.disconnect()` first, as a dial does:
    /// the engine's own check looks past it, and still refuses for a node
    /// link, which `status` doesn't show. The password is read here and handed
    /// straight to the engine, as `connectDMR` does.
    ///
    /// Blocks for a name lookup and up to 8 seconds more. Run it off the main
    /// thread.
    public func testDMRLogin(system: String, host: String, port: UInt16) throws -> DMRLoginOutcome {
        guard let password = dmrPasswords?.password(system: system) else {
            throw ConnectError.missingDMRPassword
        }
        return try testDMRLogin(system: system, host: host, port: port, password: password)
    }

    /// The setup wizard's DMR Test: log in as `radioID` (the ID in the page's
    /// field, which Continue has not saved yet) with the password just typed,
    /// or, when `typedPassword` is nil or empty, the one saved for `system`.
    /// The typed password is used for this one login and stored nowhere.
    public func testDMRLogin(
        system: String, host: String, port: UInt16, typedPassword: String?, radioID: String
    ) throws -> DMRLoginOutcome {
        let typed = (typedPassword ?? "").isEmpty ? nil : typedPassword
        guard let password = typed ?? dmrPasswords?.password(system: system) else {
            throw ConnectError.missingDMRPassword
        }
        return try testDMRLogin(
            system: system, host: host, port: port, password: password, radioID: radioID)
    }

    /// `testDMRLogin(system:host:port:)` with a password the user just typed,
    /// used for this one login and stored nowhere. The setup wizard tests
    /// this way, so a wrong password never replaces a saved one.
    ///
    /// `radioID` is the ID to log in as, when it is not the saved one: the
    /// wizard's page tests the ID in its field before Continue saves it.
    /// `nil` uses the saved `dmrRadioID`.
    public func testDMRLogin(
        system: String, host: String, port: UInt16, password: String, radioID: String? = nil
    ) throws -> DMRLoginOutcome {
        let radioID = try Self.dmrRadioIDValue(radioID ?? dmrRadioID)
        if DmrDial.family(ofSystem: system)?.requiresConsent == true, !brandmeisterConsent {
            throw ConnectError.brandmeisterNotConsented
        }
        return try holdDialSlot {
            // Asked of the engine, with the slot held: see `hasCallOrDial`.
            guard !isCallUpNow() else { throw ConnectError.callInProgress }
            return try station.testDMRLogin(
                system: system, host: host, port: port, radioID: radioID, password: password)
        }
    }

    /// The `.echolink` arm of `connect(node:network:)`.
    ///
    /// Structured exactly like `connectDMR` — validate before touching any
    /// state, claim the single-flight dial slot, generation-gate every write
    /// after the engine call — because the races are the same races. There is
    /// no password here: the call rides the directory login, which holds the
    /// only one.
    ///
    /// EchoLink transmits, so it uses the standard TX chain the way AllStar
    /// does: a dial leaving an M17 call undoes M17's TX override first, and
    /// the selected mic profile is applied.
    ///
    /// The engine call opens sockets and the output audio device before it
    /// returns, so every caller runs this off the main thread. Calling is
    /// always a person's action: nothing in the app calls this on its own.
    private func connectEchoLink(target raw: String) throws {
        let target: String
        do {
            target = try echolinkTarget(raw)
        } catch ConnectError.echolinkNotListedYet(let missing) {
            // A station that logged in after the list in hand: ask for a
            // fresh one, so the next try can find it.
            requestEchoLinkListRefresh(fromControl: false)
            throw ConnectError.echolinkNotListedYet(missing)
        }
        let generation = try claimDial(for: .echolink)
        let wasM17 = activeCallNetwork == .m17
        if wasM17 {
            restoreStandardTxProcessing()
        }
        try? station.disconnect()
        setDialedNode(target)
        recordedRecentForCall = false
        dialAwaitingAnswer = false
        setLastDialFailure(nil)
        applyMicProfile(id: micProfileID)
        do {
            try station.echolinkConnect(target)
        } catch {
            testPostEngineCallHook?()
            releaseDial(
                generation: generation,
                onCurrent: {
                    if wasM17 { setActiveCallNetwork(nil) }
                    setDialedNode(nil)
                },
                onStale: {})
            throw error
        }
        testPostEngineCallHook?()
        releaseDial(
            generation: generation, dialed: (.echolink, target),
            onCurrent: {
                // A logout that landed while the call was being set up has
                // already taken the call out of the UI, and the engine's
                // logoff hangs it up. Publishing `.echolink` now would leave
                // an active network with no call and no login behind it, so
                // this counts as superseded too. Bumping the generation says
                // so to the recording rules `releaseDial` runs next: any
                // resume they arm for this dial is already stale, so no later
                // answer can start a recording for a call that is gone.
                if echolinkLoggingOut || echolinkLogin != .loggedIn {
                    bumpDialGeneration()
                    if wasM17 { setActiveCallNetwork(nil) }
                    setDialedNode(nil)
                    try? station.echolinkDisconnect()
                    try? station.disconnect()
                } else {
                    setActiveCallNetwork(.echolink)
                }
            },
            // A disconnect superseded us while the call was being set up: the
            // call we just placed is nobody's.
            onStale: {
                try? station.echolinkDisconnect()
                try? station.disconnect()
            })
    }

    /// Dial `node` over the WebTransceiver path, optionally overriding the dialed
    /// address. When `address` is a non-empty "host:port" (IP or hostname), the WT
    /// token is minted exactly as usual but the call dials `address` directly
    /// instead of resolving the node through the registrar — for reaching a node
    /// whose registrar-advertised IP is unroutable from here (Advanced options;
    /// e.g. your own node on localhost). A `nil`/empty `address` is the normal
    /// registrar-resolved dial. Same account requirement and blocking-worker
    /// contract as `connect(node:)`.
    public func connect(node: String, address: String?) throws {
        try withCallAudio { try dialAllStar(node: node, address: address) }
    }

    private func dialAllStar(node: String, address: String?) throws {
        // `publishNetwork: false` preserves this entry point's existing
        // semantics (astar-c7a1 point 6): the Advanced-options manual-address
        // path — and `connect(node:)` below, which also lands here — has
        // never stamped `activeCallNetwork` itself; `poll()`'s recents
        // recording already falls back to `.allstar` when it's `nil`
        // (`activeCallNetwork ?? .allstar`), so nothing regresses. Only
        // `connect(node:network:)`'s `.allstar` arm passes `true`.
        try connectAllStar(node: node, address: address, publishNetwork: false)
    }

    /// Core of the AllStar/WT dial, shared by `connect(node:)` (via
    /// `connect(node:address:)`) and `connect(node:network:)`'s `.allstar`
    /// arm. `publishNetwork` controls whether a successful dial stamps
    /// `activeCallNetwork = .allstar` itself — done, when true, INSIDE
    /// `releaseDial`'s `onCurrent` closure, atomically with the generation
    /// re-check (astar-dialrace, review round 3): a separate out-of-band
    /// write by the caller, made AFTER this function returns, would reopen
    /// a narrower version of the same race — a disconnect landing in the gap
    /// between "this function decided success" and "the caller's write
    /// actually runs" would get clobbered right back to `.allstar`.
    private func connectAllStar(node: String, address: String?, publishNetwork: Bool) throws {
        // No account → refuse before mutating any state or dialing.
        guard hasCredentials else {
            NSLog("[astar] connect refused node=%@: no account", node)
            throw ConnectError.needsAccount
        }
        // Claim exclusive dialing rights (astar-dialrace) — throws
        // `.dialInProgress`, touching nothing, if another dial is already in
        // flight (single-flight; see `claimDial()`'s doc comment). Done
        // before `wasM17`/`restoreStandardTxProcessing()` below so a refused
        // dial never touches TX-processing state either.
        let generation = try claimDial(for: .allstar)
        // An AllStar dial starting undoes a still-live M17 TX override
        // (astar-5d8e) — covers both the network-aware `connect(node:network:)`
        // wrapper (which sets `activeCallNetwork` to `.allstar` only after this
        // returns) and the Advanced-options manual-address path, which calls
        // straight through to here without ever going via that wrapper.
        // `wasM17` is captured now (not re-read below) so the failure path
        // knows whether THIS attempt was the one leaving M17, even though
        // `activeCallNetwork` itself isn't touched again until success. This
        // read-then-immediate-act is NOT subject to the same staleness
        // concern as the writes below: single-flight guarantees no other
        // dial can be running concurrently to make it stale between being
        // read and acted on a statement later.
        let wasM17 = activeCallNetwork == .m17
        if wasM17 {
            restoreStandardTxProcessing()
        }
        try? station.disconnect()
        setDialedNode(node)
        recordedRecentForCall = false  // new call → allow one recents record on .answered
        dialAwaitingAnswer = false  // fresh dial: latch re-arms when .dialing is observed
        setLastDialFailure(nil)  // and any stale no-answer message clears
        applyMicProfile(id: micProfileID)
        // A "node@host[:port]" dial carries both halves itself: the node is
        // the WT destination (`CALLING_NUMBER`, the node selector) and the
        // address is where to send the call. `node` stays the full dial
        // string as `dialedNode` above, so the status label and the recent
        // it records redial the same way.
        let destNode: String
        let dialAddress: String?
        if case .nodeAtAddress(let target, let at) = DialTarget.parse(node) {
            destNode = target
            dialAddress = at
        } else {
            destNode = node
            dialAddress = address
        }
        do {
            if let dialAddress, !dialAddress.isEmpty {
                NSLog(
                    "[astar] connect node=%@ addr=%@ path=WT(account, manual addr)", destNode,
                    dialAddress)
                try station.connectWT(destNode: destNode, address: dialAddress)
            } else {
                NSLog("[astar] connect node=%@ path=WT(account, on-air)", node)
                try station.connectWT(destNode: node)
            }
        } catch {
            testPostEngineCallHook?()
            // Every post-completion write, success AND failure, is
            // generation-gated (astar-dialrace): a disconnect that landed
            // while `connectWT` was in flight already published whatever the
            // UI should show (including undoing a stale M17 TX override via
            // its own `restoreStandardTxProcessing()` call) — a stale
            // failure here must not clobber `activeCallNetwork`/`dialedNode`
            // back on top of that. When still current, this mirrors the
            // original behavior: a dial that started leaving M17 but failed
            // (portal token mint, unreachable address, …) must not leave
            // `activeCallNetwork` stuck at `.m17` — the standard TX chain was
            // already restored above, so the network context has to agree —
            // and the attempted node is dropped from `dialedNode` the same
            // way MainPanel used to (moved here so the drop is
            // generation-gated too; see astar-0217/dialrace).
            releaseDial(
                generation: generation,
                onCurrent: {
                    if wasM17 { setActiveCallNetwork(nil) }
                    setDialedNode(nil)
                },
                onStale: {})
            throw error
        }
        testPostEngineCallHook?()
        // A disconnect bumped the generation past ours while `connectWT` was
        // blocking: the session we just established is stale
        // (astar-dialrace). Tear it back down (best-effort) and publish
        // nothing on top of it. Both the check and the publish/teardown run
        // atomically with `disconnect()`'s own bump+teardown (`releaseDial`
        // → `onMainSync`) — `activeCallNetwork = .allstar` is stamped HERE,
        // inside `onCurrent`, not by the caller afterward (see the doc
        // comment above), so there's no out-of-band write left for a
        // disconnect to race against.
        releaseDial(
            generation: generation, dialed: (.allstar, node),
            onCurrent: {
                if publishNetwork { setActiveCallNetwork(.allstar) }
            },
            onStale: {
                try? station.disconnect()
            })
    }

    /// Run a dial with the platform's audio ready first. The first connect is
    /// where the microphone is asked for; `begin()` runs before the station is
    /// touched, and a dial that fails gives the audio back.
    private func withCallAudio(_ dial: () throws -> Void) throws {
        if !audioSession.hasMicPermission {
            let answered = DispatchSemaphore(value: 0)
            audioSession.requestMicPermission { _ in answered.signal() }
            // A dial runs on a worker thread and can wait for the answer. On
            // the main thread, waiting would block the very prompt.
            if !Thread.isMainThread { answered.wait() }
        }
        guard audioSession.begin() else {
            throw ConnectError.audioSessionFailed
        }
        audioLock.lock()
        callAudioActive = true
        audioLock.unlock()
        do {
            try dial()
        } catch {
            endCallAudio()
            throw error
        }
    }

    /// Give the platform's audio back, once per call.
    private func endCallAudio() {
        audioLock.lock()
        let wasActive = callAudioActive
        callAudioActive = false
        audioLock.unlock()
        if wasActive { audioSession.end() }
    }

    /// Set the in-flight flag. Hops to the main thread because `isConnecting` is
    /// view state; safe to call from any thread (e.g. a background connect task).
    public func setConnecting(_ value: Bool) {
        if Thread.isMainThread {
            isConnecting = value
        } else {
            DispatchQueue.main.async { [weak self] in self?.isConnecting = value }
        }
    }

    /// Whether the live network can transmit at all.
    ///
    /// `false` for NXDN, DMR and P25, all of which astar can hear but not yet
    /// key into. Kept as a computed property over a LIST rather than a
    /// constant because the list is what changes: it held Fusion until
    /// 2026-09-06 and holds these two now. The two places that consult it —
    /// the PTT control and the key choke point — must never disagree, which
    /// is why they read one property instead of each knowing the list.
    public var canTransmit: Bool {
        guard let network = activeCallNetwork else { return true }
        return !Self.receiveOnlyNetworks.contains(network)
    }

    /// The networks astar can hear and not yet key into. A transmit task for
    /// one of them removes it from here and nothing else changes.
    private static let receiveOnlyNetworks: Set<Network> = [.nxdn, .dmr, .p25]

    /// Listen-only is on, or the live network is receive-only: nothing this
    /// session forwards can key the radio. The UI says "won't transmit" from it.
    public var transmitBlocked: Bool { txDisabled || !canTransmit }

    /// True while a source other than `.manual` holds, or a picture is starting
    /// or going out: a press of the on-screen button or Space then stops
    /// instead of keying.
    public var manualPressStops: Bool {
        !pttSources.subtracting(.manual).isEmpty || pictureInProgress
    }

    /// The on-screen button and Space: the `.manual` source. A press made while
    /// any other source holds the key is the universal stop instead — the one
    /// control a stuck wireless or serial source cannot hold down. The holder
    /// set is read fresh from the station (the published one can be a poll
    /// stale), falling back to the published set only if the read fails.
    /// Listen-only and receive-only networks turn a press into a release.
    ///
    /// A press on a picture is the same stop, and is used up by it. The
    /// holder set alone cannot decide that: it does not name a picture the
    /// engine has not taken yet.
    public func setPTT(_ on: Bool) throws {
        guard on else {
            try station.pttSource(.manual, on: false)
            return
        }
        if pressMeetsPicture() {
            stopPicture()
            try station.pttStopAll()
            return
        }
        let holding = (try? station.readSnapshot().pttSources) ?? pttSources
        if !holding.subtracting(.manual).isEmpty {
            try station.pttStopAll()
            return
        }
        try station.pttSource(.manual, on: !txDisabled && canTransmit)
    }

    /// Release every source and latch every one that was holding. Each must
    /// release before it keys again. Best-effort: the engine never refuses it.
    /// A picture the engine does not have yet is stopped here too.
    public func stopAllTransmit() {
        stopPicture()
        try? station.pttStopAll()
    }

    /// Single choke point for the auto/edge keying sources (VOX, serial). Each
    /// drives only its own source, so one closing never unkeys another that
    /// still holds. Forces a release while listen-only. Best-effort.
    private func keyStation(_ on: Bool, source: StationPTTSource) {
        // `canTransmit` matters most HERE, not on the button: VOX and serial
        // PTT key without anyone pressing anything, so a network that cannot
        // transmit has to be refused at the choke point rather than only by
        // hiding a control.
        let press = on && !txDisabled && canTransmit
        // The engine stops a picture it has on a serial press, uses the press
        // up, and ignores VOX. Until it has the picture, the same rules are
        // kept here, because a press it was handed now would key the mic.
        if press, pictureUnknownToEngine {
            if source != .vox { stopPicture() }
            return
        }
        try? station.pttSource(source, on: press)
        if press { readPictureState(callUp: status == .answered) }
    }

    /// The serial PTT source is going away (unplug, disable, config switch).
    /// Release it. Safe to call when it was not holding.
    ///
    /// The driver calls this from its teardown, before it drops
    /// `pttSourceTick`: once the hook is gone no tick can ever forward the
    /// release, and a radio left keyed by a pulled cable stays on air.
    public func releaseSerialSource() {
        // Always, and never refused: releasing a source that does not hold is a
        // no-op in the engine, and it also clears a latch a forced stop left on
        // it. Other sources keep the key. Because the latch is gone, the driver
        // gates the next client with `SerialPTTArming`: a line still held at
        // the re-open never keys until it is released.
        try? station.pttSource(.serial, on: false)
    }

    /// Enable/disable listen-only (monitor) mode. When enabling, stop every
    /// source (Bluetooth and Legacy included, which this session never keyed
    /// itself) so nothing is left on air. Turning it off again never re-keys:
    /// the stop latched whatever was holding, and each holder re-arms only
    /// by releasing. Persisted.
    public func setTxDisabled(_ on: Bool) {
        txDisabled = on
        if on {
            stopAllTransmit()
            // Reset the gate's timing but keep the user's threshold and hang
            // time. `voxKeyed` stays as it was on purpose: the stop latched
            // `.vox`, and VOX must re-arm the way every source does, by
            // releasing. After listen-only goes off, the first quiet sample is
            // a falling edge that releases `.vox` (clearing the latch); a mic
            // that stays loud sends no edge, so it never re-keys by itself.
            voxGate = VoxGate(config: voxGate.config)
        }
        persistAudio { $0.txDisabled = on }
    }

    /// Enable/disable full-duplex audio. Half-duplex (off) keeps VOX from keying
    /// while receiving, so speaker bleed can't feed back. Persisted.
    public func setFullDuplex(_ on: Bool) {
        fullDuplex = on
        // Turning full-duplex ON while RX is suppressed for a keyed half-duplex
        // transmit: restore RX now rather than waiting for the next poll edge,
        // so headphone users hear the far end immediately.
        if on && rxMutedForHalfDuplex {
            rxMutedForHalfDuplex = false
            try? station.setOutputGain(desiredOutputGain)
        }
        persistAudio { $0.fullDuplex = on }
    }

    /// Choose how AllStarLink sign-in works: stored in preferences (so it
    /// travels in an exported config) and applied to the station at once, so
    /// the next dial uses it.
    public func setSignInMethod(_ method: PortalAuth) {
        if signInMethod != method { signInMethod = method }
        AllStarSignIn.save(method, prefs)
        try? station.setPortalAuth(method)
    }

    /// Sign in to AllStarLink by `mode` with the saved account, without placing
    /// a call, and discard the token (astar-2fde). `signInMethod`, which calls
    /// use, is not changed. Blocks on the network: run it off the main thread.
    public func testSignIn(_ mode: PortalAuth) throws -> SignInTestOutcome {
        try station.testSignIn(mode)
    }

    /// `testSignIn(_:)` with a callsign and password the user just typed,
    /// used for this one try and stored nowhere. Blocks on the network: run it
    /// off the main thread.
    public func testSignIn(_ mode: PortalAuth, user: String, password: String) throws
        -> SignInTestOutcome
    {
        try station.testSignIn(mode, user: user, password: password)
    }

    /// Hang up the current call.
    public func disconnect() throws {
        // The entire body runs through `onMainSync` (astar-dialrace): this is
        // what makes it atomic with respect to a dial's own completion
        // (`releaseDial`, which funnels through the same helper) — GCD's
        // main queue is strictly serial, so whichever of the two reaches it
        // first runs to completion before the other starts. Without this, a
        // disconnect landing between a dial's generation re-check and its
        // (possibly main-thread-hopping) publish could recreate a smaller
        // version of the original race.
        try onMainSync {
            // Bump the dial generation FIRST, before anything else here —
            // this invalidates any dial currently in flight so that if it
            // completes later, it tears its own zombie session down instead
            // of silently reviving `dialedNode`/`activeCallNetwork`. See the
            // block comment above `dialGenerationLock` for the full
            // contract. Note: this does NOT touch the single-flight
            // `dialSlot` — hanging up must always be possible
            // mid-dial regardless of whether one is in flight; only the
            // dial that claimed it ever releases it.
            bumpDialGeneration()
            // The platform's audio goes back with the call, even when the
            // hang-up below throws.
            defer { endCallAudio() }
            // A picture ends with its call, the engine's half of it or not.
            stopPicture(as: .callEnded)
            // A hangup finishes the file, and nothing resumes one after it.
            endRecordingForHangup()
            // Pictures from here on belong to no call.
            pushSstvContext(.none)
            // Drop the no-answer latch BEFORE the hangup reaches the station: the
            // poll loop must never see hangup/idle with the latch still armed for a
            // user-initiated disconnect (that would misreport "didn't answer").
            dialAwaitingAnswer = false
            // `Station.disconnect()` already tears down an M17 session engine-side
            // (`ConsoleSession.disconnect`), so this is belt-and-suspenders — but
            // calling `m17Disconnect()` explicitly keeps the M17-specific teardown
            // observable on `NullStation`/`FakeStation` (astar-c2e5) and reads
            // clearly at the call site rather than relying on an implementation
            // detail one layer down. Best-effort: `disconnect()` below still runs
            // (and still propagates) regardless.
            if activeCallNetwork == .m17 {
                try? station.m17Disconnect()
                // The M17 call is ending — undo its TX override (astar-5d8e)
                // before the network is cleared below.
                restoreStandardTxProcessing()
                clearM17State()
            }
            // Same belt-and-suspenders as M17's: `Station.disconnect()`
            // already tears a D-Star session down engine-side, but saying so
            // explicitly keeps the teardown observable on a fake station and
            // reads at the call site rather than one layer down.
            if activeCallNetwork == .dstar {
                try? station.dstarDisconnect()
                clearDStarState()
            }
            if activeCallNetwork == .ysf {
                try? station.ysfDisconnect()
                clearYSFState()
            }
            if activeCallNetwork == .nxdn {
                try? station.nxdnDisconnect()
                clearNXDNState()
            }
            if activeCallNetwork == .dmr {
                try? station.dmrDisconnect()
                clearDMRState()
            }
            if activeCallNetwork == .p25 {
                try? station.p25Disconnect()
                clearP25State()
            }
            // Hanging up EchoLink ends the call and keeps the login.
            if activeCallNetwork == .echolink {
                try? station.echolinkDisconnect()
                clearEchoLinkCall()
            }
            try station.disconnect()
            setDialedNode(nil)
            setActiveCallNetwork(nil)
        }
    }

    // MARK: - Recording

    /// Start recording the answered call, or stop the one running. With
    /// nothing running it also cancels a pending network-change resume, so
    /// Stop always means stop. Does nothing else while no call is answered.
    /// Main thread (a UI action).
    public func toggleRecording() {
        if recording {
            resumeRecordingOnAnswer = nil
            stopRecording(chosen: true)
        } else {
            if resumeRecordingOnAnswer != nil {
                resumeRecordingOnAnswer = nil
                // An in-flight dial must not arm a resume either.
                setRecordingNetwork(nil, bumpEpoch: true)
            }
            if status == .answered { startRecordingCurrentCall() }
        }
    }

    /// Record the answered call, labelled `"AllStar 2000"`: the network and
    /// the node or reflector, as dialed.
    private func startRecordingCurrentCall() {
        let network = dialNetworkInFlight ?? activeCallNetwork ?? .allstar
        startRecording(network: network, label: "\(network.displayName) \(dialedNode ?? "")")
    }

    /// The recording rules for a finished dial, run by `releaseDial` inside
    /// its main-thread critical section, after the dial's own publish.
    ///
    /// Every dial overwrites the resume: it is set only when a recording was
    /// running as the dial began, nobody started or stopped one since (the
    /// epoch is unchanged), the dial succeeded, and it reached a DIFFERENT
    /// network (F10). In that same case the old recording is stopped here —
    /// the dial's teardown of the previous call has already finished its
    /// file engine-side. A recording started after the dial began (Always
    /// record, on an answer that beat this) is a new epoch and is left alone.
    private func applyRecordingRulesAfterDial(
        dialed: (network: Network, node: String)?, generation: Int,
        atStart: (network: Network?, epoch: Int)
    ) {
        // A failed dial may have left the call up. If it took the call down,
        // the poll's answered edge ends the capture.
        if dialed != nil { endPacketCaptureForCall() }
        resumeRecordingOnAnswer = nil
        guard let previous = atStart.network,
            recordingSnapshot.epoch == atStart.epoch
        else { return }
        stopRecording(chosen: false)
        if let dialed, dialed.network != previous {
            resumeRecordingOnAnswer = (
                dialed.network, "\(dialed.network.displayName) \(dialed.node)", generation
            )
        }
    }

    /// The poll's recording step, run after the per-network teardown edges
    /// and before `lastPolledStatus` advances.
    private func advanceRecording(status current: IaxStatus) {
        let previous = lastPolledStatus
        if previous == .answered, current != .answered {
            // The call ended under the recording — the far end hung up, the
            // node dropped us. The engine finishes a file only on its own
            // `disconnect()`, so this edge must stop it: one file per
            // connection.
            stopRecording(chosen: false)
            endRecordingErrorForCall()
            endPacketCaptureForCall()
        } else if previous == .dialing, current == .hangup || current == .idle {
            // A dial that never answered: nothing to resume into.
            resumeRecordingOnAnswer = nil
        } else if current == .answered {
            if previous != .answered { clearPacketLogError() }
            // The resume is used up either way, but only for the call its
            // dial reached: a newer attempt since (or a disconnect, which
            // also bumps) leaves it stale, and the answer then gets the same
            // treatment as any other — Always record or nothing.
            let resume = resumeRecordingOnAnswer
            resumeRecordingOnAnswer = nil
            if let resume, isDialGenerationCurrent(resume.generation) {
                startRecording(network: resume.network, label: resume.label)
            } else if previous != .answered, recordingSettings.alwaysRecord {
                startRecordingCurrentCall()
            }
        }
        pollRecordState()
        pollPacketLogState()
    }

    /// Read the engine's recorder at most every 0.5 s while recording, and
    /// publish only what changed. A recording the engine stopped by itself
    /// ends here, with its reason.
    private func pollRecordState() {
        guard recording, recordingWorkInFlight == 0 else { return }
        let t = now()
        if let last = lastRecordStateRead, t.timeIntervalSince(last) < 0.5 { return }
        lastRecordStateRead = t
        let state: RecordState
        do {
            state = try station.recordState()
        } catch {
            recordStateFailures += 1
            if recordStateFailures == Self.recordStateFailuresReported {
                let reason = (error as? StationError)?.message ?? String(describing: error)
                recordingError = Self.recordStateReadErrorPrefix + reason
            }
            return
        }
        recordStateFailures = 0
        // Reads recovered: the "can't read" error no longer holds.
        if recordingError?.hasPrefix(Self.recordStateReadErrorPrefix) == true {
            recordingError = nil
        }
        if state.recording {
            let seconds = Int(state.elapsedMS / 1000)
            if recordingElapsedSeconds != seconds { recordingElapsedSeconds = seconds }
        } else {
            recording = false
            // A stop with a reason is the engine's choice (disk low, folder
            // gone) and cancels anything pending; one without is the end of
            // the call the engine just tore down.
            setRecordingNetwork(nil, bumpEpoch: state.error != nil)
            if let error = state.error, recordingError != error { recordingError = error }
        }
    }

    /// How many `recordState()` failures in a row before it is reported:
    /// 1.5 s at the read rate, past a single hiccup.
    static let recordStateFailuresReported = 3
    private static let recordStateReadErrorPrefix = "Can’t read the recording’s state: "

    /// Ask the engine to start recording, off the main thread. `recording`
    /// turns on at once, so the button answers the click; a refusal turns it
    /// back off with the engine's reason.
    private func startRecording(network: Network, label: String) {
        guard !recording else { return }
        recording = true
        setRecordingNetwork(network, bumpEpoch: true)
        recordingStartToken &+= 1
        let token = recordingStartToken
        if recordingError != nil { recordingError = nil }
        if recordingElapsedSeconds != 0 { recordingElapsedSeconds = 0 }
        lastRecordStateRead = nil
        recordStateFailures = 0
        let settings = recordingSettings
        let offset = Int32(clamping: TimeZone.current.secondsFromGMT())
        let station = self.station
        recordingWorkInFlight += 1
        runRecordingWork { [weak self] in
            var failure: String?
            do {
                try station.recordStart(
                    directory: settings.folder.path, layout: settings.layout,
                    frames: settings.saveCodecFrames, label: label, utcOffsetSeconds: offset)
            } catch let error as StationError {
                failure = error.message
            } catch {
                failure = String(describing: error)
            }
            Self.onMain {
                guard let self else { return }
                self.recordingWorkInFlight -= 1
                // A refusal speaks only for the latest start: a stop and a
                // fresh start queued behind it must not be undone by it.
                if let failure, token == self.recordingStartToken {
                    if self.recording { self.recording = false }
                    self.setRecordingNetwork(nil, bumpEpoch: true)
                    self.recordingError = failure
                }
            }
        }
    }

    /// Stop the recording, if one runs, off the main thread. `chosen` says
    /// the operator asked for it (Stop, hang up), which bumps the epoch so
    /// an in-flight dial will not resume afterwards.
    /// A hang-up the operator asked for: finish the file and drop any
    /// pending resume, so nothing records after it. `disconnect()` runs this,
    /// and so does an EchoLink logout, which ends the call without one.
    func endRecordingForHangup() {
        resumeRecordingOnAnswer = nil
        stopRecording(chosen: true)
        endRecordingErrorForCall()
        endPacketCaptureForCall()
    }

    private func stopRecording(chosen: Bool) {
        guard recording else { return }
        recording = false
        setRecordingNetwork(nil, bumpEpoch: chosen)
        let station = self.station
        recordingWorkInFlight += 1
        runRecordingWork { [weak self] in
            try? station.recordStop()
            Self.onMain { self?.recordingWorkInFlight -= 1 }
        }
    }

    /// Finish the recording as the app quits, so its FLAC headers are
    /// rewritten with the real length instead of being left as a stream the
    /// next player has to guess at. The stop runs on the recording queue,
    /// behind any start or stop already sent there, and the caller waits at
    /// most `timeout` for it: a wedged recorder must not hold quit hostage.
    ///
    /// Returns `false` only when the wait ran out. Idle with nothing queued,
    /// it returns at once without touching the station.
    @discardableResult
    public func finishRecordingBeforeQuit(timeout: TimeInterval = 3) -> Bool {
        resumeRecordingOnAnswer = nil
        guard recording || recordingWorkInFlight > 0 else { return true }
        if recording {
            recording = false
            setRecordingNetwork(nil, bumpEpoch: true)
        }
        let done = DispatchSemaphore(value: 0)
        let station = self.station
        runRecordingWork {
            try? station.recordStop()
            done.signal()
        }
        return done.wait(timeout: .now() + timeout) == .success
    }

    /// Stop any capture as the app quits, so every open file gets its end
    /// line: the process exits without dropping the station, and a file left
    /// with no end line reads as a crash. Call it after the calls are hung
    /// up, so those files end as hangups.
    ///
    /// The stop runs on the recording queue, behind any work already sent
    /// there, and the caller waits at most `timeout`. Debug mode stays as it
    /// is. With no capture there is nothing to stop, but a stop still queued
    /// is waited for all the same.
    ///
    /// Returns `false` only when the wait ran out.
    @discardableResult
    public func finishPacketLogBeforeQuit(timeout: TimeInterval = 2) -> Bool {
        stopPacketCapture(callEnded: false)
        let done = DispatchSemaphore(value: 0)
        runRecordingWork { done.signal() }
        return done.wait(timeout: .now() + timeout) == .success
    }

    /// The call is over, so its recording caption goes with it: clear
    /// `recordingError`, and retire any start still queued, whose refusal
    /// would otherwise raise the caption after the hang-up. Run on both
    /// call-end paths — `disconnect()` and the poll's answered → ended edge —
    /// for every network, as `clearDStarState` is for D-Star's fields.
    private func endRecordingErrorForCall() {
        recordingStartToken &+= 1
        if recordingError != nil { recordingError = nil }
    }

    /// Run `body` on the main thread: now if already there, else soon.
    private static func onMain(_ body: @escaping () -> Void) {
        if Thread.isMainThread { body() } else { DispatchQueue.main.async(execute: body) }
    }

    /// Drop the last-heard D-Star fields. Called on every path a session can
    /// end by — the explicit hangup, the poll's teardown edge, and a snapshot
    /// that simply stops reporting one — because a talker callsign left on
    /// screen after the link is gone is a claim about the present that is no
    /// longer true.
    private func clearDStarState() {
        dstarTalker = nil
        dstarSlowText = nil
        dstarLink = nil
        if !heardHistory.isEmpty { heardHistory = [] }
        refreshLastHeard()
    }

    /// Drop the last-heard YSF fields, on every path a link can end by — for
    /// the same reason `clearDStarState` exists: a callsign left on screen
    /// after the link is gone is a claim about the present that is no longer
    /// true. `ysfUnsupportedMode` goes with them, because it describes the
    /// reflector that is no longer connected.
    private func clearYSFState() {
        ysfLastHeard = nil
        ysfReceiving = false
        ysfLink = nil
        ysfUnsupportedMode = nil
        if !heardHistory.isEmpty { heardHistory = [] }
        refreshLastHeard()
    }

    /// Drop the last-heard NXDN fields, on every path a link can end by — for
    /// the same reason `clearYSFState` exists: an id left on screen after the
    /// link is gone is a claim about the present that is no longer true.
    private func clearNXDNState() {
        nxdnLastHeard = nil
        nxdnReceiving = false
        nxdnLink = nil
        if !heardHistory.isEmpty { heardHistory = [] }
        refreshLastHeard()
    }

    /// Drop the last-heard P25 fields, on every path a link can end by — for
    /// the same reason `clearNXDNState` exists: an id left on screen after the
    /// link is gone is a claim about the present that is no longer true. The
    /// talkgroup label goes with them; `p25LostTarget` does not, because it
    /// describes how the link ended and outlives it on purpose.
    private func clearP25State() {
        p25LastHeard = nil
        p25Receiving = false
        p25Encrypted = false
        p25LastOverEncrypted = false
        p25Link = nil
        if p25VocoderNotice != nil { p25VocoderNotice = nil }
        if p25Talkgroup != nil { p25Talkgroup = nil }
        if !heardHistory.isEmpty { heardHistory = [] }
        refreshLastHeard()
    }

    /// Main-thread setter for the talkgroup label a dial publishes.
    private func setP25Talkgroup(_ value: UInt32?) {
        if Thread.isMainThread {
            p25Talkgroup = value
        } else {
            DispatchQueue.main.async { [weak self] in self?.p25Talkgroup = value }
        }
    }

    /// Drop the last-heard DMR fields, on every path a link can end by — for
    /// the same reason `clearNXDNState` exists: an id left on screen after the
    /// link is gone is a claim about the present that is no longer true.
    private func clearDMRState() {
        dmrLastHeard = nil
        dmrReceiving = false
        dmrLink = nil
        if !heardHistory.isEmpty { heardHistory = [] }
        refreshLastHeard()
    }

    /// Drop the EchoLink call's fields — the far station, its info text, the
    /// chat and the talker — on every path a call can end by. The login and
    /// the station list are not the call's, and stay. Publish-on-change, as
    /// `poll()` calls it.
    func clearEchoLinkCall() {
        if echolinkLink != nil { echolinkLink = nil }
        if echolinkPeer != nil { echolinkPeer = nil }
        if echolinkInfo != nil { echolinkInfo = nil }
        if !echolinkChat.isEmpty { echolinkChat = [] }
        if echolinkTalker != nil { echolinkTalker = nil }
        if echolinkNotice != nil { echolinkNotice = nil }
        if !heardHistory.isEmpty { heardHistory = [] }
        refreshLastHeard()
    }

    /// Drop the last-heard M17 fields, for the same reason `clearDStarState`
    /// and `clearYSFState` exist: a callsign left on screen after the session
    /// is gone is a claim about the present that is no longer true.
    private func clearM17State() {
        m17Talker = nil
        m17Link = nil
        if !heardHistory.isEmpty { heardHistory = [] }
        refreshLastHeard()
    }

    /// Read the engine's heard log while a digital link is live, keep the
    /// active network's rows, cap them, and publish only when a callsign or a
    /// whole second of age changed.
    ///
    /// The rounding is the publish gate: ages tick at the poll rate, so
    /// storing them to the millisecond would hand the view a new array four
    /// times a second to redraw the same text. With no link, the list goes —
    /// who was heard on a link that no longer exists is a claim about the
    /// present that is no longer true.
    private func refreshHeardHistory(snapshot snap: CallSnapshot) {
        let linkIsLive =
            snap.m17Active || snap.dstarActive || snap.ysfActive || snap.nxdnActive
            || snap.dmrActive || snap.p25Active || snap.echolinkActive
        guard linkIsLive, let network = activeCallNetwork?.rawValue else {
            if !heardHistory.isEmpty { heardHistory = [] }
            return
        }
        let rows = ((try? station.heard()) ?? [])
            .filter { $0.network == network }
            .prefix(Self.heardHistoryLimit)
            .map {
                HeardEntry(
                    callsign: $0.callsign, network: $0.network,
                    ageMs: $0.ageMs / 1_000 * 1_000)
            }
        if heardHistory != rows { heardHistory = rows }
    }

    /// Recompute `lastHeard` from the active network's own talker field.
    ///
    /// The one place that knows which per-network property answers "who keyed
    /// up" — a new digital network adds an arm here and nothing else changes.
    /// AllStar and Hamlink have no talker identity on the wire, so they
    /// answer `nil` rather than leaving a stale callsign from the previous
    /// call on screen.
    ///
    /// Publish-on-change, like everything else `poll()` touches, and
    /// main-thread only: `poll()` runs on the main run loop's timer and the
    /// clear helpers are called from it.
    func refreshLastHeard() {
        let value: String?
        switch activeCallNetwork {
        case .dstar: value = dstarTalker
        case .ysf: value = ysfLastHeard
        case .m17: value = m17Talker
        case .nxdn: value = nxdnLastHeard
        case .dmr: value = dmrLastHeard
        case .p25: value = p25LastHeard
        case .echolink: value = echolinkTalker
        case .allstar, .hamlink, nil: value = nil
        }
        if lastHeard != value { lastHeard = value }
        let note: String? =
            activeCallNetwork == .p25 && p25LastOverEncrypted && value != nil ? "Encrypted" : nil
        if lastHeardNote != note { lastHeardNote = note }
    }

    /// Record (or clear) the dialed node. View state, so hop to the main thread —
    /// `connect` runs on a background worker.
    public func setDialedNode(_ node: String?) {
        // Any new dial, on any network, supersedes a lost P25 link: the
        // popover's "P25 link lost" describes the call that just ended, not
        // whatever is dialled next.
        if Thread.isMainThread {
            dialedNode = node
            if node != nil, p25LostTarget != nil { p25LostTarget = nil }
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.dialedNode = node
                if node != nil, self?.p25LostTarget != nil { self?.p25LostTarget = nil }
            }
        }
    }

    /// Record (or clear) the active call's network. View state, so hop to the
    /// main thread — same reason as `setDialedNode`: `connect` runs on a
    /// background worker, and this mirrors `dialedNode`'s lifecycle exactly
    /// (set at dial dispatch, cleared at `disconnect()`).
    func setActiveCallNetwork(_ network: Network?) {
        if Thread.isMainThread {
            activeCallNetwork = network
            // `lastHeard` is derived from this, so it would otherwise show the
            // PREVIOUS network's talker until the next poll tick.
            refreshLastHeard()
            // Same for the list behind it — the next poll refills it from the
            // new link.
            if !heardHistory.isEmpty { heardHistory = [] }
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.activeCallNetwork = network
                self?.refreshLastHeard()
                // Same for the list behind it — the next poll refills it from
                // the new link.
                if self?.heardHistory.isEmpty == false { self?.heardHistory = [] }
            }
        }
    }

    /// Set (or clear) the no-answer message. View state, so same main-thread
    /// hop as `setDialedNode` — `connect` clears it from a background worker.
    private func setLastDialFailure(_ message: String?) {
        if Thread.isMainThread {
            lastDialFailure = message
        } else {
            DispatchQueue.main.async { [weak self] in self?.lastDialFailure = message }
        }
    }

    /// Toggle mic voice compression: set the published flag, push to the station,
    /// and persist (preserving the other audio prefs).
    public func setCompression(_ on: Bool) {
        compression = on
        try? station.setCompression(on)
        persistAudio { $0.compression = on }
    }

    /// Set the mic compression strength (0…1): publish, push to the station, and
    /// persist (preserving the other audio prefs).
    public func setCompressionLevel(_ level: Float) {
        compressionLevel = level
        try? station.setCompressionLevel(level)
        persistAudio { $0.compressionLevel = level }
    }

    /// Set the neural noise-reduction strength (0…1): publish, push to the
    /// station, and persist (preserving the other audio prefs).
    public func setDenoiseStrength(_ level: Float) {
        denoiseStrength = level
        try? station.setDenoiseStrength(level)
        persistAudio { $0.denoiseStrength = level }
    }

    /// Set the TX trim gain (0…4, 1.0 = unity; the engine clamps): publish, push
    /// to the station, and persist (preserving the other audio prefs).
    public func setTxTrim(_ gain: Float) {
        txTrim = gain
        try? station.setTxTrim(gain)
        persistAudio { $0.txTrim = gain }
    }

    /// Toggle mic noise reduction: flag + station + persist.
    public func setNoiseReduction(_ on: Bool) {
        noiseReduction = on
        try? station.setNoiseReduction(on)
        persistAudio { $0.noiseReduction = on }
    }

    /// Toggle RX/output compression (automatic leveling of the received
    /// audio, iax-a4e7): set the published flag, push to the station, and
    /// persist. Shared across networks — no M17 override, unlike the TX
    /// processing toggles above.
    public func setRxCompression(_ on: Bool) {
        rxCompression = on
        try? station.setRxCompression(on)
        persistAudio { $0.rxCompression = on }
    }

    /// Set the RX/output compression strength (0…1): publish, push to the
    /// station, and persist.
    public func setRxCompressionLevel(_ level: Float) {
        rxCompressionLevel = level
        try? station.setRxCompressionLevel(level)
        persistAudio { $0.rxCompressionLevel = level }
    }

    /// Toggle the RX jitter buffer (iax-rxjb): publish, push to the station,
    /// and persist. Live — switching it off mid-call drains what it holds
    /// into the direct path, switching it on starts a fresh buffer.
    public func setRxJitterBuffer(_ on: Bool) {
        rxJitterBuffer = on
        applyRxJitter(enabled: on, min: rxJitterMinMS, max: rxJitterMaxMS)
    }

    /// Set the jitter buffer's depth FLOOR, ms. A floor pushed past the
    /// ceiling lifts the ceiling with it rather than being refused — the
    /// engine's own repair, applied here so the control never shows a window
    /// the engine would not honour.
    public func setRxJitterMinMS(_ ms: Int) {
        let window = RxJitterBounds.repaired(min: ms, max: rxJitterMaxMS, movingMin: true)
        applyRxJitter(enabled: rxJitterBuffer, min: window.min, max: window.max)
    }

    /// Set the jitter buffer's depth CEILING, ms. A ceiling pulled under the
    /// floor drags the floor down with it.
    public func setRxJitterMaxMS(_ ms: Int) {
        let window = RxJitterBounds.repaired(min: rxJitterMinMS, max: ms, movingMin: false)
        applyRxJitter(enabled: rxJitterBuffer, min: window.min, max: window.max)
    }

    /// One place that publishes the repaired window, pushes the whole
    /// three-part config to the station (the engine has one setter, not
    /// three) and persists it.
    private func applyRxJitter(enabled: Bool, min lo: Int, max hi: Int) {
        if rxJitterMinMS != lo { rxJitterMinMS = lo }
        if rxJitterMaxMS != hi { rxJitterMaxMS = hi }
        try? station.setRxJitter(enabled: enabled, minMs: UInt32(lo), maxMs: UInt32(hi))
        persistAudio {
            $0.rxJitterBuffer = enabled
            $0.rxJitterMinMS = lo
            $0.rxJitterMaxMS = hi
        }
    }

    // MARK: - M17 TX-processing override (astar-5d8e)

    /// Toggle the M17 override's noise reduction: publish, persist, and — if
    /// an M17 call is live right now — push it to the station immediately
    /// (Rob: "people may want to use it though if they find they have a
    /// better result", so editing mid-call must take effect right away, not
    /// just at the next M17 dial).
    public func setM17NoiseReduction(_ on: Bool) {
        m17Overrides.noiseReduction = on
        saveM17Overrides()
        if activeCallNetwork == .m17 {
            try? station.setNoiseReduction(on)
        }
    }

    /// Toggle the M17 override's voice compression: publish, persist, push
    /// live while an M17 call is active (see `setM17NoiseReduction`).
    public func setM17Compression(_ on: Bool) {
        m17Overrides.compression = on
        saveM17Overrides()
        if activeCallNetwork == .m17 {
            try? station.setCompression(on)
        }
    }

    /// Set the M17 override's compression strength (0…1): publish, persist,
    /// push live while an M17 call is active (see `setM17NoiseReduction`).
    public func setM17CompressionLevel(_ level: Float) {
        m17Overrides.compressionLevel = level
        saveM17Overrides()
        if activeCallNetwork == .m17 {
            try? station.setCompressionLevel(level)
        }
    }

    /// Set the M17 override's TX trim (0…4, 1.0 = unity): publish, persist,
    /// push live while an M17 call is active (see `setM17NoiseReduction`).
    public func setM17TxTrim(_ gain: Float) {
        m17Overrides.txTrim = gain
        saveM17Overrides()
        if activeCallNetwork == .m17 {
            try? station.setTxTrim(gain)
        }
    }

    /// Set the M17 override's mic (input) gain (0…4, unity 1.0): publish,
    /// persist, push live while an M17 call is active (see
    /// `setM17NoiseReduction`). Output gain has no M17 counterpart — it
    /// stays whatever the shared `AudioSettings` says for both networks.
    public func setM17InputGain(_ gain: Float) {
        m17Overrides.inputGain = gain
        saveM17Overrides()
        if activeCallNetwork == .m17 {
            try? station.setInputGain(gain)
        }
    }

    /// Whether voice compression is on for whichever profile is in effect
    /// right now (astar-5d8e): the M17 override while an M17 call is active,
    /// otherwise the standard/AllStar setting. Every reader of "the current
    /// compression flag" outside `QuickConfigView` (which has its own local
    /// `m17Context`, folding in the network *picker* too) should read this
    /// rather than `compression` directly, so a menu-bar toggle can't
    /// silently act on the wrong profile.
    public var effectiveCompression: Bool {
        activeCallNetwork == .m17 ? m17Overrides.compression : compression
    }

    /// Whether noise reduction is on for whichever profile is in effect right
    /// now — see `effectiveCompression`.
    public var effectiveNoiseReduction: Bool {
        activeCallNetwork == .m17 ? m17Overrides.noiseReduction : noiseReduction
    }

    /// Flip voice compression for whichever profile is in effect right now
    /// (astar-5d8e): the M17 override while an M17 call is active, otherwise
    /// the standard/AllStar setting. Extracted so every "flip the current
    /// value" entry point (the menu-bar right-click toggle; `QuickConfigView`
    /// binds its own switch instead, since it already knows which profile
    /// it's showing) shares this one routing decision rather than each
    /// re-deriving it — a toggle that always called `setCompression` would
    /// clobber a live M17 override and quietly persist into the shared
    /// `AudioSettings` once the call ends and the standard chain is restored.
    public func toggleCompression() {
        if activeCallNetwork == .m17 {
            setM17Compression(!m17Overrides.compression)
        } else {
            setCompression(!compression)
        }
    }

    /// Flip noise reduction for whichever profile is in effect right now —
    /// see `toggleCompression`.
    public func toggleNoiseReduction() {
        if activeCallNetwork == .m17 {
            setM17NoiseReduction(!m17Overrides.noiseReduction)
        } else {
            setNoiseReduction(!noiseReduction)
        }
    }

    /// Push the M17 TX-processing override onto the station — called once a
    /// `.m17` dial succeeds. Reuses the same five station setters
    /// `applyAudioSettings` pushes, just fed `m17Overrides` instead of the
    /// shared `AudioSettings` (astar-5d8e; `inputGain` joined the rest at
    /// astar-m17defaults). Output gain is deliberately absent — it has no
    /// M17 override, so it's never pushed here; it's already whatever the
    /// shared `AudioSettings` last set it to.
    private func pushM17TxOverrides() {
        try? station.setNoiseReduction(m17Overrides.noiseReduction)
        try? station.setCompression(m17Overrides.compression)
        try? station.setCompressionLevel(m17Overrides.compressionLevel)
        try? station.setTxTrim(m17Overrides.txTrim)
        try? station.setInputGain(m17Overrides.inputGain)
    }

    /// Restore the shared `AudioSettings`' TX-processing fields (plus mic
    /// gain, astar-m17defaults) onto the station and mirror them into
    /// observed state — called when an M17 call ends (`disconnect()`, or
    /// the poll-path edge for a remote hangup) or an AllStar dial starts,
    /// undoing whatever M17 override was live. Mirrors the relevant slice of
    /// `applyAudioSettings`; devices, output gain, and VOX are untouched
    /// here — M17 never overrides those (astar-5d8e).
    private func restoreStandardTxProcessing() {
        let s = audioStore.load()
        try? station.setCompression(s.compression)
        try? station.setCompressionLevel(s.compressionLevel)
        try? station.setTxTrim(s.txTrim)
        try? station.setNoiseReduction(s.noiseReduction)
        try? station.setInputGain(s.inputGain)
        compression = s.compression
        compressionLevel = s.compressionLevel
        txTrim = s.txTrim
        noiseReduction = s.noiseReduction
    }

    /// Enable/disable voice-activated PTT. When turning off, release the VOX
    /// source if it held the line; any other source keeps the key. Persisted.
    public func setVoxEnabled(_ on: Bool) {
        voxEnabled = on
        try? station.setVoxPrerollMs(on ? Self.voxPrerollMS : 0)
        if !on {
            // Reset the timing only; the threshold, hang time and attack stay.
            voxGate = VoxGate(config: voxGate.config)
            if voxKeyed {
                voxKeyed = false
                try? station.pttSource(.vox, on: false)
            }
        }
        persistAudio { $0.voxEnabled = on }
    }

    /// Set the VOX trigger level (dBFS). Updates the live gate and persists.
    public func setVoxThreshold(_ dbfs: Float) {
        voxThresholdDBFS = dbfs
        voxGate.config.thresholdDBFS = dbfs
        persistAudio { $0.voxThresholdDBFS = dbfs }
    }

    /// Set the VOX hang time (ms). Updates the live gate and persists.
    public func setVoxHangtime(_ ms: Int) {
        voxHangtimeMS = ms
        voxGate.config.hangoverMS = ms
        persistAudio { $0.voxHangtimeMS = ms }
    }

    /// Set the one app-wide transmit time-out (whole seconds). Normalised to a
    /// whole minute in 60...600 first, so nothing can turn it off; published,
    /// persisted as `audio.txTimeoutSeconds` and pushed to the station, which
    /// is what enforces it.
    public func setTxTimeoutSeconds(_ seconds: Int) {
        let normalized = AudioSettings.normalizedTxTimeoutSeconds(Double(seconds))
        if txTimeoutSeconds != normalized { txTimeoutSeconds = normalized }
        persistAudio { $0.txTimeoutSeconds = normalized }
        try? station.setTxTimeout(.seconds(normalized))
    }

    // MARK: - Mic characterization

    /// Open the mic lane without a call so a front-end can preview/characterize it
    /// (the engine shares the live path if a call is active).
    public func monitorStart(input: String?) throws {
        // One lane, one record of which device it is on: a direct start moves the
        // lane, so the retain bookkeeping has to learn about it too or a later
        // `monitorRetain` would think the wrong device was already asserted. A
        // FAILED start is recorded as "no device": the engine drops the old
        // monitor before opening the new one, so on the throw path nothing is
        // open and the next retain — even one naming the old device — has to
        // really reopen it.
        do {
            try station.monitorStart(input: input)
            monitorInput = input
        } catch {
            forgetMicMonitor()
            NSLog("[astar] microphone monitor failed: %@", String(describing: error))
            micMonitorError = "Couldn’t open the microphone. Is it busy or unplugged?"
            throw error
        }
        if micMonitorError != nil { micMonitorError = nil }
        // While a call has the microphone, the engine opens nothing and says
        // so only in having no spectrum.
        let pending = (try? station.micSpectrumFramesPerSecond()) == nil
        if micMonitorPending != pending { micMonitorPending = pending }
        // The mic analyzer comes up at the engine's default decay; re-assert the
        // app-global value onto it now that it's live (astar-68a6). Best-effort.
        try? station.setSpectrumDecay(dbPerSecond: spectrumDecayDbPerSec)
    }

    /// Close the monitor mic lane (no-op if a call is using it).
    ///
    /// WARNING: this bypasses the retain count — stopping directly while another
    /// holder still has a retain out desynchronises `monitorRetainCount` from the
    /// lane. No app caller does that today; holders pair `monitorRetain` with
    /// `monitorRelease`.
    public func monitorStop() throws {
        forgetMicMonitor()
        try station.monitorStop()
    }

    /// How many front-ends currently want the monitor mic lane open (the Mic
    /// Analyzer and the VOX calibration meter can both want it at once). The lane
    /// is opened on the 0→1 edge and closed on the 1→0 edge so one consumer
    /// closing doesn't pull the mic out from under the other.
    @ObservationIgnored private var monitorRetainCount = 0

    /// The device the open lane was last started on, so a retain naming another
    /// one is recognised as a device CHANGE rather than a duplicate hold.
    /// `nil` while nothing is held.
    @ObservationIgnored private var monitorInput: String?

    /// Whether someone wants the monitor open and the engine did not open it:
    /// a call has the microphone.
    private(set) var micMonitorPending = false

    /// Whether whoever listens to the microphone has to wait for the call to
    /// end. It then opens by itself, in `poll()`.
    public var micMonitorWaitsForCall: Bool {
        micMonitorPending && (status == .dialing || status == .answered)
    }

    /// Why the microphone last asked for did not open, or `nil`.
    public private(set) var micMonitorError: String?

    /// No microphone is open, waited for or complained about.
    private func forgetMicMonitor() {
        monitorInput = nil
        if micMonitorPending { micMonitorPending = false }
        if micMonitorError != nil { micMonitorError = nil }
    }

    /// The call that had the microphone is over, so open it for whoever still
    /// waits. One that does not open is not tried again on every poll.
    private func openWaitingMicMonitor() {
        guard micMonitorPending, !micMonitorWaitsForCall, monitorRetainCount > 0 else { return }
        try? monitorStart(input: monitorInput)
    }

    /// Reference-counted `monitorStart`: open the mic lane if it isn't already,
    /// and move it if this holder wants a different device. Pair every call with
    /// `monitorRelease()`. Lets independent UI (Mic Analyzer, VOX calibration)
    /// share the live mic without fighting over it.
    public func monitorRetain(input: String?) throws {
        // Open on the cold first retain; on a later retain, re-assert only when
        // the device differs — that is how the analyzer's picker switches mics
        // while the VOX meter is still holding the lane. Naming the same device
        // again piggybacks on the already-open lane.
        let needsStart = monitorRetainCount == 0 || input != monitorInput
        // Count the hold FIRST, and keep it even if the start throws: callers
        // treat a failed retain as held anyway (`try?` + a `holdsMonitor` flag)
        // and will release it later. Dropping the count here would let that
        // release close the lane out from under the other holder.
        monitorRetainCount += 1
        guard needsStart else { return }
        try monitorStart(input: input)
    }

    /// Balance a `monitorRetain()`: close the lane only when the last holder
    /// releases. Over-releasing is clamped (never goes negative).
    public func monitorRelease() throws {
        guard monitorRetainCount > 0 else { return }
        monitorRetainCount -= 1
        if monitorRetainCount == 0 {
            forgetMicMonitor()
            try station.monitorStop()
        }
    }

    /// The live peak-held voice-band spectrum (dBFS bins). Poll only while a
    /// spectrum view is visible (at a `SpectrumPace`).
    public func micSpectrum() throws -> [Float] { try station.micSpectrum() }

    /// The top of the band `micSpectrum()`'s bins cover, in Hz.
    public func micSpectrumTopHz() throws -> Double? { try station.micSpectrumTopHz() }

    /// The live peak-held TX (transmit) voice-band spectrum (dBFS bins), for the
    /// in-call spectrum. Poll only while that is open (at a `SpectrumPace`).
    public func txSpectrum() throws -> [Float] { try station.txSpectrum() }

    /// The live peak-held RX (receive) voice-band spectrum (dBFS bins), for the
    /// in-call spectrum. Poll only while that is open (at a `SpectrumPace`).
    public func rxSpectrum() throws -> [Float] { try station.rxSpectrum() }

    /// The top of the band `txSpectrum()`'s and `rxSpectrum()`'s bins cover, in
    /// Hz; `nil` with no call.
    public func callSpectrumTopHz() throws -> Double? { try station.callSpectrumTopHz() }

    /// Every frame of the microphone's spectrum since the cursor `after`, and
    /// the next cursor (see `StationDriving`). Poll only while a spectrum graph
    /// is open. That is in 2D as well: its history is kept for a switch to 3D.
    public func micSpectrumFrames(after: UInt64) throws -> (frames: [[Float]], next: UInt64) {
        try station.micSpectrumFrames(after: after)
    }

    /// The same for what the call sends.
    public func txSpectrumFrames(after: UInt64) throws -> (frames: [[Float]], next: UInt64) {
        try station.txSpectrumFrames(after: after)
    }

    /// The same for what the call receives.
    public func rxSpectrumFrames(after: UInt64) throws -> (frames: [[Float]], next: UInt64) {
        try station.rxSpectrumFrames(after: after)
    }

    /// How many frames a second `micSpectrumFrames` gets; `nil` while not
    /// monitoring.
    public func micSpectrumFramesPerSecond() throws -> Double? {
        try station.micSpectrumFramesPerSecond()
    }

    /// How many `txSpectrumFrames` and `rxSpectrumFrames` each get; `nil` with
    /// no call.
    public func callSpectrumFramesPerSecond() throws -> Double? {
        try station.callSpectrumFramesPerSecond()
    }

    /// Characterize the monitored mic from buffered silence; returns opaque
    /// `MicProfile` JSON (`""` when not enough silence has been captured).
    /// `peakMarginDb` sets how far above the noise floor a bin must stand to be
    /// notched; `thresholdDbfs` sets an absolute level, in the dBFS the live
    /// spectrum reports, that it must exceed instead — the analyzer's line and
    /// the detector then read the same scale. `nil` keeps the engine default,
    /// and a fussy enough bar either way yields a pass-through profile (no
    /// notches at all).
    public func characterize(harmonicComb: Bool, peakMarginDb: Float?, thresholdDbfs: Float?)
        throws -> String
    {
        try station.characterize(
            harmonicComb: harmonicComb, peakMarginDb: peakMarginDb, thresholdDbfs: thresholdDbfs)
    }

    /// Apply (or clear) a raw profile JSON on the live/next call.
    public func setMicProfile(_ json: String?) throws { try station.setMicProfile(json) }

    /// The saved profile with `id`, or `nil`.
    public func micProfile(id: String?) -> MicProfile? {
        id.flatMap { micProfileStore.profile(id: $0) }
    }

    /// Add/replace a profile in the library (republishes `micProfiles`).
    public func saveMicProfile(_ profile: MicProfile) {
        micProfileStore.save(profile)
        micProfiles = micProfileStore.all()
    }

    /// Rename a saved profile (republishes `micProfiles`).
    public func renameMicProfile(id: String, to name: String) {
        guard var p = micProfileStore.profile(id: id) else { return }
        p.name = name
        micProfileStore.save(p)
        micProfiles = micProfileStore.all()
    }

    /// Delete a profile from the library. If it was the live selection, fall back
    /// to the Default (unfiltered) profile. Republishes `micProfiles`.
    public func deleteMicProfile(id: String) {
        micProfileStore.remove(id: id)
        micProfiles = micProfileStore.all()
        if micProfileID == id { setMicProfileSelection(id: nil) }
    }

    /// Apply the profile with `id` to the live/next call: its characterization
    /// JSON when found, otherwise (incl. `nil` = Default) clear to unfiltered.
    /// Single engine-apply path.
    public func applyMicProfile(id: String?) {
        if let id, let p = micProfileStore.profile(id: id) {
            try? station.setMicProfile(p.characterizationJSON)
        } else {
            try? station.setMicProfile(nil)  // Default — no filtering
        }
    }

    /// Set the live mic-profile selection: publish it, persist it (so call-start
    /// recalls it), and apply it now. `nil` = Default (unfiltered).
    public func setMicProfileSelection(id: String?) {
        micProfileID = id
        persistAudio { $0.micProfileID = id }
        applyMicProfile(id: id)
    }

    // MARK: - Node directory (favorites + recents)

    /// Favorites from every network, sorted by label — for the dial row's
    /// saved-nodes menu and Settings → Favorites.
    public func directoryFavorites() -> [NodeEntry] { directoryStore.favorites }

    /// Recently-connected nodes on every network, newest first (capped) — for
    /// the saved-nodes menu.
    public func directoryRecents() -> [NodeEntry] { directoryStore.recents }

    /// Every directory entry in storage order — favorites AND recents, curated
    /// or not. For config export (astar-b52e); the picker wants the two
    /// filtered accessors above, not this.
    public func directoryAll() -> [NodeEntry] { directoryStore.all() }

    /// Upsert one entry by id. For applying an imported directory, which has
    /// already been merged by `ConfigMerge.directory` — that is where the
    /// network-and-target matching and id rebasing live, deliberately not here.
    public func directoryUpsert(_ entry: NodeEntry) {
        directoryStore.upsert(entry)
        directoryChanged()
    }

    /// Tell observers the directory changed. On the main thread, where every
    /// directory write happens.
    private func directoryChanged() {
        directoryChangeCount &+= 1
    }

    /// Resolve an AllStar node number to a display name (saved
    /// favorite/directory label, else the AllStar directory's callsign and
    /// location), or `nil` when unknown — for showing names wherever a bare
    /// number appears. Backed by a `NameResolver` consulting both in order.
    public func name(forNode node: String) -> String? {
        nameResolver.name(forNode: node)
    }

    /// The saved name for `node` on `network`, or `nil` when unknown. AllStar
    /// goes through the resolver above; every other network asks the
    /// directory for that network's entry only.
    public func name(forNode node: String, network: Network) -> String? {
        if network == .allstar { return name(forNode: node) }
        return DirectoryNameSource(directoryStore, network: network).name(forNode: node)
    }

    /// The display name for a node, falling back to the bare number when unknown.
    public func displayName(forNode node: String) -> String {
        nameResolver.displayName(forNode: node)
    }

    /// The connected-call header text for `node` — the saved name when known
    /// (e.g. "AJ7HR (77777)"), else "node 77777". `node` is whatever
    /// `dialedNode` holds, which for a reflector call is the raw dial string
    /// rather than an AllStar node number. The name is looked up on the
    /// call's own network, so an EchoLink call never borrows an AllStar
    /// favorite's label. Shared by the status card (`MainPanel`) and the
    /// accessibility announcer's "Connected to …" text (astar-b167) so the
    /// two can never format the same call differently.
    public func connectedTargetLabel(for node: String) -> String {
        let network = activeCallNetwork ?? .allstar
        let target = network == .echolink ? echolinkCanonicalTarget(node) : node
        // An EchoLink call dialled by number is named by its listed callsign
        // when no favorite has a label for it.
        let fallback = network == .echolink && target != node ? target : nil
        // A node@address dial borrows the plain node's favorite name.
        let byNodeHalf = network == .allstar ? DialTarget.nodeHalf(node) : nil
        let shown = network == .allstar ? DialTarget.spoken(node) : node
        if let name = name(forNode: target, network: network)
            ?? byNodeHalf.flatMap({ self.name(forNode: $0, network: network) }) ?? fallback
        {
            return "\(name) (\(shown))"
        }
        return "node \(shown)"
    }

    /// The directory entry for `node` on `network`, or `nil` when not saved —
    /// for resolving the per-node talk-timer override, and for the "already
    /// saved" check in Settings.
    public func directoryEntry(forNode node: String, network: Network = .allstar) -> NodeEntry? {
        directoryStore.all().first { $0.matches(target: node, network: network) }
    }

    /// Set (or clear) the per-node talk-timer override on a favorite by id.
    /// Passing `nil` for a field inherits the global default for that aspect.
    /// Bumps `lastUsed`-independent; preserves the rest of the entry. No-op when
    /// the id is unknown.
    public func directorySetTalkTimer(
        id: String, enabled: Bool?, seconds: Int?
    ) {
        guard var entry = directoryStore.all().first(where: { $0.id == id }) else { return }
        entry.talkTimerEnabled = enabled
        entry.talkTimerSeconds = seconds
        directoryStore.upsert(entry)
        directoryChanged()
    }

    /// The live talk-timer phase for the connected node, or `nil` when the dot
    /// should not show: not keyed, no dialed node, or the timer is disabled for
    /// that node. The view reads this each poll and maps it to a color.
    ///
    /// - `defaultEnabled` / `defaultLimitSeconds` come from the app-global
    ///   `@AppStorage` defaults (the view passes them in so the core stays free
    ///   of UI-storage concerns).
    public func talkTimerPhase(
        defaultEnabled: Bool, defaultLimitSeconds: Int, now: Date = Date()
    ) -> TalkTimer.Phase? {
        guard ptt, let keyedSince, let node = dialedNode else { return nil }
        // The per-node override belongs to the favorite for THIS call's
        // network and target: the directory is keyed on both, so an EchoLink
        // node number that happens to match an AllStar favorite never
        // borrows its limit.
        let network = activeCallNetwork ?? .allstar
        let target = network == .echolink ? echolinkCanonicalTarget(node) : node
        // A node@address dial falls back to the plain node's favorite, so its
        // per-node limit still applies. The exact entry wins only when it sets
        // a limit of its own: answering the call records a recent under the
        // full string, and that recent inherits everything.
        let exact = directoryEntry(forNode: target, network: network)
        let exactOverrides = exact.map { $0.talkTimerEnabled != nil || $0.talkTimerSeconds != nil }
        let byNodeHalf =
            network == .allstar
            ? DialTarget.nodeHalf(node).flatMap { directoryEntry(forNode: $0, network: network) }
            : nil
        let entry = exactOverrides == true ? exact : (byNodeHalf ?? exact)
        guard
            let limit = TalkTimer.resolvedLimitSeconds(
                entry: entry, defaultEnabled: defaultEnabled,
                defaultLimitSeconds: defaultLimitSeconds)
        else { return nil }
        let elapsed = now.timeIntervalSince(keyedSince)
        return TalkTimer.phase(elapsed: elapsed, limit: TimeInterval(limit))
    }

    /// Whether Settings → Favorites can add `node` as an AllStar favorite: a
    /// plain node number, or a node at an explicit address
    /// (`55553@192.168.1.50:4569`). Command dials (`*3…`) and bare addresses
    /// are dial-field things, not favorites you type in here.
    public static func isAddableFavoriteNode(_ node: String) -> Bool {
        let trimmed = node.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) { return true }
        if case .nodeAtAddress = DialTarget.parse(trimmed) { return true }
        return false
    }

    /// Add (or update) an AllStar favorite from the Settings manager: a label
    /// + node. Validates the node (`isAddableFavoriteNode`) and dedupes **by node** —
    /// an existing AllStar entry for that number is favorited and relabeled in
    /// place (preserving its id/lastUsed) rather than duplicated. Returns
    /// `true` when saved.
    @discardableResult
    public func directoryAddFavorite(node: String, label: String) -> Bool {
        let trimmedNode = node.trimmingCharacters(in: .whitespaces)
        guard Self.isAddableFavoriteNode(trimmedNode) else { return false }
        addFavorite(node: trimmedNode, label: label, network: .allstar)
        return true
    }

    /// Rename a directory entry by id (preserving node/favorite/lastUsed). Empty
    /// labels are ignored so a row can't lose its name.
    public func directoryRename(id: String, to label: String) {
        let trimmed = label.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
            var entry = directoryStore.all().first(where: { $0.id == id })
        else { return }
        entry.label = trimmed
        directoryStore.upsert(entry)
        directoryChanged()
    }

    /// Whether `target` is shaped like something the dial field could hold
    /// on `network` — the check Settings → Favorites makes before it repoints
    /// a saved entry.
    ///
    /// AllStar (and Hamlink) use `DialTarget.parse`, the SAME validator the
    /// dial field uses, so node numbers, `*`/`#` command dials, and
    /// `host`/`host:port` addresses all pass. Every other network takes any
    /// non-empty text its dial field would admit character by character:
    /// whether a reflector name or EchoLink callsign is real depends on a
    /// directory that may not be loaded, and the dial row still asks that
    /// question before Connect.
    public static func isSavableTarget(_ target: String, network: Network) -> Bool {
        let trimmed = target.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        switch network {
        case .allstar, .hamlink: return DialTarget.parse(trimmed) != nil
        default: return trimmed.allSatisfy(network.admitsDialCharacter)
        }
    }

    /// Change a saved entry's dial target by id, preserving everything else
    /// about it — label, favorite flag, lastUsed, note, per-node talk-timer
    /// override, network, and the entry's own id (astar-6b83). Before this, a
    /// node that changed number could only be deleted and re-added, which
    /// threw away all of that curation.
    ///
    /// Validated with `isSavableTarget` for the entry's own network.
    ///
    /// Returns false (leaving the entry untouched) when the target is empty or
    /// malformed, when `id` is unknown, or when another entry on the same
    /// network already holds that target — two rows for one target would make
    /// `recordRecent`, which upserts BY NETWORK AND TARGET rather than by id,
    /// and `directoryEntry(forNode:network:)` ambiguous. Re-committing an
    /// entry's existing target is a successful no-op, not a collision with
    /// itself.
    @discardableResult
    public func directorySetNode(id: String, to target: String) -> Bool {
        let trimmed = target.trimmingCharacters(in: .whitespaces)
        let entries = directoryStore.all()
        guard var entry = entries.first(where: { $0.id == id }) else { return false }
        guard Self.isSavableTarget(trimmed, network: entry.network) else { return false }
        guard
            !entries.contains(where: {
                $0.id != id && $0.matches(target: trimmed, network: entry.network)
            })
        else { return false }
        guard entry.node != trimmed else { return true }
        entry.node = trimmed
        directoryStore.upsert(entry)
        directoryChanged()
        return true
    }

    /// Remove a directory entry by id — the Settings manager's delete.
    public func directoryRemove(id: String) {
        directoryStore.remove(id: id)
        directoryChanged()
    }

    /// Whether `node` on `network` is currently a favorite.
    public func isFavorite(node: String, network: Network = .allstar) -> Bool {
        directoryStore.all().contains { $0.favorite && $0.matches(target: node, network: network) }
    }

    /// Favorite `node` on `network` with a label (callsign/name). Upserts by
    /// network and target so it merges with an existing recent rather than
    /// duplicating, preserving lastUsed; the same target on another network
    /// is a separate entry. A blank label keeps an existing entry's label, and
    /// names a new one after its target.
    public func addFavorite(node: String, label: String, network: Network = .allstar) {
        let trimmedNode = node.trimmingCharacters(in: .whitespaces)
        guard !trimmedNode.isEmpty else { return }
        let label = label.trimmingCharacters(in: .whitespaces)
        var list = directoryStore.all()
        if let idx = list.firstIndex(where: { $0.matches(target: trimmedNode, network: network) }) {
            list[idx].favorite = true
            if !label.isEmpty { list[idx].label = label }
            directoryStore.upsert(list[idx])
        } else {
            directoryStore.upsert(
                NodeEntry(
                    label: label.isEmpty ? trimmedNode : label,
                    node: trimmedNode, favorite: true, network: network))
        }
        directoryChanged()
    }

    /// Un-favorite `node` on `network` (keeps it as a recent if it has a
    /// `lastUsed`; otherwise removes it entirely so the directory doesn't
    /// accumulate dead entries).
    public func removeFavorite(node: String, network: Network = .allstar) {
        let entries = directoryStore.all().filter { $0.matches(target: node, network: network) }
        for var e in entries {
            if e.lastUsed != nil {
                e.favorite = false
                directoryStore.upsert(e)
            } else {
                directoryStore.remove(id: e.id)
            }
        }
        directoryChanged()
    }

    /// Star `node` on `network`, or take its star off — the one toggle the
    /// dial row's star and the EchoLink station browser's stars both use.
    /// An EchoLink target is first turned into the callsign the station list
    /// gives it (`echolinkCanonicalTarget`), so starring node 9999 and
    /// starring `*ECHOTEST*` are the same favorite. Returns whether the
    /// target is a favorite afterwards.
    @discardableResult
    public func toggleFavorite(node: String, network: Network, label: String = "") -> Bool {
        guard network == .echolink else {
            if isFavorite(node: node, network: network) {
                removeFavorite(node: node, network: network)
                return false
            }
            addFavorite(node: node, label: label, network: network)
            return true
        }
        // EchoLink: the favorite may have been saved under the number, before
        // the list knew the station, or under the callsign. Either one is
        // this star, so taking it off takes off both.
        let canonical = echolinkCanonicalTarget(node)
        if isEchoLinkFavorite(node) {
            for alias in echolinkAliases(node) where isFavorite(node: alias, network: .echolink) {
                removeFavorite(node: alias, network: .echolink)
            }
            return false
        }
        addFavorite(node: canonical, label: label, network: .echolink)
        return true
    }

    /// Read-modify-write the persisted audio prefs so toggling one field doesn't
    /// clobber the devices/gains/other toggles.
    private func persistAudio(_ mutate: (inout AudioSettings) -> Void) {
        var s = audioStore.load()
        mutate(&s)
        audioStore.save(s)
    }

    /// Push persisted audio preferences to the station (called at launch and
    /// whenever the user changes them). Best-effort — errors are ignored. Also
    /// reflects the mic-processing + VOX flags into observed state.
    public func applyAudioSettings(_ settings: AudioSettings) {
        try? station.setDevices(input: settings.input, output: settings.output)
        try? station.setInputGain(settings.inputGain)
        try? station.setMonitorDevice(
            MonitorPickerModel.reconcile(monitor: settings.monitor, newOutput: settings.output))
        try? station.setMonitorGain(settings.monitorGain)
        // Remember the user's intended RX gain (the value to restore after a
        // half-duplex mute). Only push it through now if RX isn't currently
        // suppressed; if it is, keep it muted and let the unkey edge restore it.
        desiredOutputGain = settings.outputGain
        if !rxMutedForHalfDuplex {
            try? station.setOutputGain(settings.outputGain)
        }
        try? station.setCompression(settings.compression)
        try? station.setCompressionLevel(settings.compressionLevel)
        try? station.setTxTrim(settings.txTrim)
        try? station.setNoiseReduction(settings.noiseReduction)
        try? station.setRxCompression(settings.rxCompression)
        try? station.setRxCompressionLevel(settings.rxCompressionLevel)
        // Repair the stored window before it is pushed or published: a
        // hand-edited preferences domain (or an imported `.astarconfig`) can
        // carry a floor above its ceiling, and `movingMin: true` is the
        // engine's own rule — raise the ceiling to meet the floor.
        let jitter = RxJitterBounds.repaired(
            min: settings.rxJitterMinMS, max: settings.rxJitterMaxMS, movingMin: true)
        try? station.setRxJitter(
            enabled: settings.rxJitterBuffer,
            minMs: UInt32(jitter.min), maxMs: UInt32(jitter.max))
        rxJitterBuffer = settings.rxJitterBuffer
        rxJitterMinMS = jitter.min
        rxJitterMaxMS = jitter.max
        compression = settings.compression
        compressionLevel = settings.compressionLevel
        txTrim = settings.txTrim
        noiseReduction = settings.noiseReduction
        rxCompression = settings.rxCompression
        rxCompressionLevel = settings.rxCompressionLevel
        voxEnabled = settings.voxEnabled
        try? station.setVoxPrerollMs(settings.voxEnabled ? Self.voxPrerollMS : 0)
        txDisabled = settings.txDisabled
        fullDuplex = settings.fullDuplex
        voxThresholdDBFS = settings.voxThresholdDBFS
        voxGate.config.thresholdDBFS = settings.voxThresholdDBFS
        voxHangtimeMS = settings.voxHangtimeMS
        voxGate.config.hangoverMS = settings.voxHangtimeMS
        // The transmit time-out is independent of VOX's hang time above. The
        // stored value is normalised again here because an AudioSettings can
        // be built in code with any Int.
        let txTimeout = AudioSettings.normalizedTxTimeoutSeconds(Double(settings.txTimeoutSeconds))
        txTimeoutSeconds = txTimeout
        try? station.setTxTimeout(.seconds(txTimeout))
        micProfileID = settings.micProfileID
        applyMicProfile(id: settings.micProfileID)
    }
}

// MARK: - Connect-failure messages (astar-0217)

/// Turn a connect-time failure into user-facing text for the popover.
///
/// `StationError` is not `LocalizedError`, so its `localizedDescription` is the
/// useless Foundation default ("The operation couldn't be completed…"); the two
/// failures a user can actually act on get plain-language wording, any other
/// `StationError` shows its `description` (which carries the code + the
/// library's generic text), and everything else (e.g. `ConnectError`, which
/// already has good `errorDescription`) keeps `localizedDescription`.
public func connectFailureMessage(for error: Error, node: String) -> String {
    guard let stationError = error as? StationError else {
        return error.localizedDescription
    }
    // Vocoder trust: every AMBE network's refusal carries the same sentence,
    // and it already says what to do. Shown as-is so the popover can pair it
    // with its "Open Settings → Hardware" button (`VocoderSetupPrompt`).
    if VocoderSetupPrompt.offersSettings(for: stationError.detail) {
        if VocoderSetupPrompt.offersSoftwareSwitch(for: stationError.detail) {
            return VocoderSetupPrompt.dstarNoTrustedVocoderMessage + "."
        }
        return Station.noTrustedVocoderMessage + "."
    }
    // Raw codes, not the IAX_ERR_* constants: those live in the CAstarStation C
    // module, which the vendored AstarStation wrapper imports without re-exporting.
    switch stationError.code {
    case -6:  // IAX_ERR_RESOLVE — the lookup found nothing. For a node dial
        // that means no live registration (wording per Rob: short and plain);
        // for an address-shaped dial (astar-427f) the registrar was never
        // asked, so "not registered" would mislead — name the address instead.
        switch DialTarget.parse(node) {
        case .address:
            return "Couldn’t reach \(node)."
        case .nodeAtAddress(_, let address):
            return "Couldn’t reach \(address)."
        case .node, nil:
            break
        }
        return "Node \(node) is not registered in Allstar."
    case -5:  // IAX_ERR_PORTAL — the portal token mint failed; the fix is on
        // the account side, not the node.
        return "Couldn’t sign in to AllStarLink — check your AllStarLink "
            + "account in Settings."
    case -7:  // IAX_ERR_AUDIO — a device problem. One sentence, deliberately
        // (Rob's wording): every cause the engine distinguishes here —
        // missing, busy, unplugged, config refused — has the same two
        // remedies, so naming which one it was buys the operator nothing they
        // can act on. The engine's detail is still carried on
        // `StationError.detail` for anyone debugging.
        return "Couldn’t open audio device, is it busy or unplugged?"
    case -22:  // IAX_ERR_DMR — the login was refused, the network is not one
        // the engine knows, or the dongle is not there. The engine
        // distinguishes these ("your password is wrong" and "your ID is not
        // permitted on this master" are different packets), but
        // `iax_error_text(-22)` is the static string "dmr error", so prefer
        // the engine's own detail when it gave one and name the two likely
        // causes when it did not.
        let why = engineDetail(stationError)
        if !why.isEmpty {
            return "Couldn’t connect to \(node): \(why)."
        }
        return "Couldn’t connect to \(node) — check this network’s DMR password "
            + "and that the ThumbDV is plugged in."
    case -24:  // IAX_ERR_ECHOLINK — not logged in, no listed station matches,
        // or the UDP ports would not open. The engine says which in its
        // detail ("No station 9999 is logged in to EchoLink"), and that
        // sentence is already the whole message.
        let why = engineDetail(stationError)
        if !why.isEmpty {
            return "\(why)."
        }
        return "Couldn’t call \(node) on EchoLink — check that you’re logged in "
            + "and the station is listed."
    case -28:  // IAX_ERR_P25 — a refused callsign, a bad address, or a
        // reflector that would not link. The engine says which in its detail
        // ("callsign longer than 10 characters"), and that is what the
        // operator needs; `iax_error_text(-28)` alone is "p25 error".
        let why = engineDetail(stationError)
        if !why.isEmpty {
            return "Couldn’t connect to \(node): \(why)."
        }
        return "Couldn’t connect to \(node) on P25 — check the address and your callsign."
    case -19:  // IAX_ERR_DSTAR — every D-Star connect failure, and the most
        // likely one by far is the dongle. The engine DOES classify these
        // precisely ("ThumbDV at /dev/cu.usbserial-… is busy — another
        // process has it open", "no dongle", "wrong device"), but that text
        // does not cross the C-ABI: `iax_error_text(-19)` is the static
        // string "dstar error", so `stationError.description` would show
        // "astarstation error -19: dstar error" and tell the operator
        // nothing. Naming the three real causes is more use than that, and
        // more honest than picking one we cannot distinguish from here.
        //
        // The engine-side last-error accessor now exists, so prefer the real
        // reason when the engine gave one and keep naming the three likely
        // causes only when it did not.
        let what = engineDetail(stationError)
        if !what.isEmpty {
            return "Couldn’t connect to \(node): \(what)."
        }
        return "Couldn’t connect to \(node) — check the ThumbDV is plugged in "
            + "and not in use by another app."
    default:
        // `message` rather than `description`: the operator should not be
        // shown "astarstation error -8: iax error".
        return stationError.message
    }
}

/// The engine's detail with its family labels and trailing full stop removed.
///
/// The engine stacks labels as an error crosses layers: a missing capture
/// device arrives as `"audio error: audio device: no device matched \"x\" for
/// Input"` — `StationError.Audio` adding the first and `ConsoleError.Device`
/// the second. Both repeat what the surrounding sentence already says.
///
/// The rule is deliberately narrow rather than "strip any `label: ` prefix",
/// because that over-trims: `"device not found: KT USB Audio"` would collapse
/// to a bare device name and lose the only word that says what went wrong.
/// So it strips only labels ending in "error", plus the one bare-label case
/// the console layer produces.
private func engineDetail(_ error: StationError) -> String {
    var detail = error.detail
    while let colon = detail.range(of: ": ") {
        let label = detail[..<colon.lowerBound]
        guard label.hasSuffix("error") || label == "audio device" else { break }
        detail = String(detail[colon.upperBound...])
    }
    return
        detail
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .trimmingCharacters(in: CharacterSet(charactersIn: "."))
}

extension CallSession {
    /// The sentence for a stopped speaker and/or mic. One headset that lost
    /// both is named once; two devices each get a line.
    static func audioDeviceWarning(speakerStopped: String?, micStopped: String?) -> String? {
        switch (speakerStopped, micStopped) {
        case (nil, nil):
            return nil
        case (let speaker?, nil):
            return "Speaker stopped: \(speaker)"
        case (nil, let mic?):
            return "Microphone stopped: \(mic)"
        case (let speaker?, let mic?) where speaker == mic:
            return "Speaker and microphone stopped: \(speaker)"
        case (let speaker?, let mic?):
            return "Speaker stopped: \(speaker)\nMicrophone stopped: \(mic)"
        }
    }
}
