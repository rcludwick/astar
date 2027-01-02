// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import AstarStation
import SwiftUI

#if os(macOS)
    import AppKit
#endif

/// The macOS menu-bar popover — astar's primary surface (au-561f shell + au-e00f
/// live state + au-f811 connect/dial). Enter a node number to dial via the
/// WebTransceiver path, watch status / RTT / TX-RX meters, and hang up. State is
/// driven by the live `CallSession`, polled while the popover is open.
public struct MainPanel: View {
    #if DEBUG
        /// How many times the spacebar monitor has been installed, for the test
        /// that checks the panel starts it when it appears.
        static var keyMonitorInstallCount = 0
    #endif

    @Environment(CallSession.self) var session

    #if os(macOS)
        @Environment(SerialController.self) private var serial

        /// What the footer's Update button is drawn from.
        @Environment(UpdateChecker.self) var updates
    #endif

    /// The Bluetooth PTT button. Read here for the poll exemption; the PTT
    /// chip, the forced-stop banner and the PTT settings read it too.
    @Environment(BluetoothPTTController.self) var bluetooth

    /// The cached reflector directory (astar-refl-ui), for the search
    /// pane and the module picker. The *dial* path does not go through
    /// this — it holds the directory's frozen `index` value instead, so
    /// resolution can run off the main thread (see `ReflectorIndex`).
    @Environment(ReflectorDirectory.self) var reflectors

    @Environment(DmrTalkgroupDirectory.self) var dmrTalkgroups

    /// Which pane to show. Shared (not `@State`) so the main menu's `Settings…`
    /// item can open this same pane — see `AppNavigation`.
    @Environment(AppNavigation.self) var navigation

    /// The dial field, the network it dials on, the error line and the
    /// routing behind Connect. Shared with the rest of the app so a dial
    /// can start while this window is closed — see `Dialer`.
    @Environment(Dialer.self) var dialer

    /// This view's own press (pointer or Space), kept only to pair each
    /// press with its release. What the button SHOWS is `session.ptt`, the
    /// radio's state, because the Bluetooth button, serial, VOX or a remote
    /// caller can hold the key too.
    @State var keyed = false

    @State var keyMonitor: Any?  // spacebar hold-to-talk event monitor

    @State var showFavoriteEditor = false  // inline "save favorite" popover

    /// Last module used per reflector, offered pre-selected in the picker.
    /// A recollection, never a default — nothing reads it at dial time.
    let moduleMemory = ReflectorModuleMemory()

    @State var favoriteLabel = ""  // editable label for the favorite

    /// Local mirror of `session.m17Callsign` while the M17 callsign prompt
    /// (astar-c2e5 Task 9) is showing — see `m17CallsignField`. Only
    /// committed into the session on Enter or right before a `.m17` dial,
    /// so the prompt doesn't vanish mid-keystroke (it hides once
    /// `session.m17Callsign` is non-empty).
    @State var callsignDraft = ""

    /// Bumped after favorite edits so the (unobserved) directory UI re-renders.
    @State var directoryRevision = 0

    /// Live device lists, for the duplicate-name warning below the dial
    /// card (astar-9d41). Already in the environment for QuickConfigView.
    @Environment(AudioDeviceMonitor.self) var deviceMonitor

    /// Owns the mic analyzer's model, so the pane keeps its picker + profile
    /// name across a trip back to the call card.
    @Environment(MicAnalyzerController.self) var micAnalyzer

    /// So the settings pane can clear a stranded `focusNewID` on the way
    /// out — see `devicesPane`'s `onDisappear`.
    @Environment(SetupController.self) var setups

    /// Settings → Hardware's model: which AMBE sticks this Mac trusts. The
    /// call card reads it only for the "add your vocoder" hint and the
    /// connect error's way out.
    @Environment(VocoderSettings.self) var vocoders

    /// The setup wizard's state, kept by the app so the pane survives a
    /// trip away and back, and so the first launch can open it.
    @Environment(SetupWizardModel.self) var wizard
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.dynamicTypeSize) var textSize

    /// The operator dismissed the "a vocoder may be plugged in" hint. A
    /// convenience, remembered so it never nags after a "not now".
    @AppStorage("ui.vocoderHintDismissed") var vocoderHintDismissed = false

    /// The devices this rig is actually using, so the warning below can be
    /// limited to a clash that affects them (astar-9d41). Same keys
    /// `AudioSettings` persists, read-only here.
    @AppStorage("audio.input") var selectedInputDevice: String?

    @AppStorage("audio.output") var selectedOutputDevice: String?

    /// The networks the engine can drive right now (see `Dialer`).
    var availableNetworks: [Network] { dialer.availableNetworks }

    /// The network the next dial goes out on (see `Dialer`).
    var selectedNetwork: Network { dialer.selectedNetwork }

    /// The network picker's binding, and the one place a network change
    /// clears the dial field.
    ///
    /// The three networks do not share an address space: `45192` is an
    /// AllStarLink node number and means nothing to M17 or D-Star, and a
    /// reflector name means nothing to AllStar. Text left behind by a
    /// hand-made switch is never a target on the network now selected —
    /// it just sits there looking dialable, and `admitsDialCharacter`
    /// won't remove it either, because that filter only runs on what is
    /// typed, not on what a switch stranded.
    ///
    /// Scoped to the picker deliberately. Favorites, recents and the
    /// reflector search pane also switch networks, but each sets the
    /// matching dial text in the same breath — they assign `networkRaw`
    /// directly, so they never come through here and never lose the
    /// target they just filled in.
    var networkSelection: Binding<String> {
        Binding(
            get: { dialer.networkRaw },
            set: { raw in
                guard raw != dialer.networkRaw else { return }
                dialer.networkRaw = raw
                dialer.target = ""
                // A lost P25 link is the P25 dial area's news. Moving to
                // another network is the operator moving on: the title,
                // the dot, the line and the Reconnect row go with it.
                if raw != Network.p25.rawValue, session.p25LostTarget != nil {
                    if dialer.errorText == CallSession.p25LinkLostMessage {
                        dialer.clearError()
                    }
                    session.dismissP25LinkLost()
                }
            }
        )
    }

    /// Whether the "Quick settings" box is expanded (remembered across launches).
    @AppStorage("ui.quickSettingsExpanded") var quickSettingsExpanded = false

    /// Global talk-timer default for nodes without a per-node override: the
    /// repeater-courtesy limit (minutes) and whether the timer is on. Spec
    /// default: 2 minutes, enabled. Shared with the Settings → Favorites UI.
    @AppStorage(TalkTimerDefaults.enabledKey) var talkTimerDefaultEnabled =
        TalkTimer.defaultEnabled

    @AppStorage(TalkTimerDefaults.minutesKey) var talkTimerDefaultMinutes = 2

    @State var dmrTalkgroupSearchOpen = false

    /// The server pick whose talkgroup list we are still waiting on.
    @State var dmrPendingPick: DmrTalkgroupPicker.Pick?

    /// Whether the "Dialpad" box is expanded (remembered across launches).
    /// Default collapsed so the main page stays compact (astar-b74d).
    @AppStorage("ui.dtmfExpanded") var dtmfExpanded = false

    /// The DTMF command being composed (connected mode) — editable until
    /// Send plays it as one engine-timed tone sequence (astar-7d21).
    @State var dtmfCommand = ""

    /// The command currently playing out (field locked, played digits dim
    /// from the session's `dtmfPlayed`); `nil` when nothing is playing.
    @State var dtmfPlaying: String?

    /// Commands sent this call, oldest first — the subdued per-call
    /// history line. Reset whenever a fresh call is dialed.
    @State var dtmfHistory: [String] = []

    /// The most recently pressed dialpad key, for the tap-flash animation.
    @State var flash = DialpadFlash()

    /// The DMR picker's groups, cached.
    ///
    /// Grouping walks all 3,415 directory rows and sorts what it keeps,
    /// and this pane re-renders at the 20 Hz poll rate while the meters
    /// are live — so it is recomputed when one of its two inputs changes
    /// (the loaded feed itself, the consent flag) and not on every tick.
    /// Keyed on the feed rather than its row COUNT: a sync that replaces
    /// the directory with a same-sized one is exactly the case a count
    /// would miss.
    @State var dmrGroupsCache: [DmrSystemCatalog.Group] = []

    /// Whether the in-call "Levels & Spectrum" disclosure is expanded (remembered
    /// across launches). Default collapsed so the call card stays compact and the
    /// FFT poll stays off until opened (astar-8b5b).
    @AppStorage("ui.spectrumExpanded") var spectrumExpanded = false

    /// Whether the call spectrum is drawn in 3D, over the last few seconds,
    /// rather than as the 2D graph of the sound right now.
    @AppStorage("ui.spectrum3D") var spectrum3D = false

    /// The 3D view's noise floor, colours and look, from Settings → Spectrum.
    @AppStorage(Spectrum3DFloorPref.key) var spectrum3DFloor = Spectrum3DFloorPref.defaultValue
    @AppStorage(RidgeColors.key) var spectrum3DColors = RidgeColors.signal
    @AppStorage(RidgeLook.key) var spectrum3DLook = RidgeLook.outlines

    /// How often the call spectrum is read and how much of it 3D keeps, from
    /// the same place. Read them through `spectrumPace`.
    @AppStorage(SpectrumPacePref.updatesKey)
    private var spectrumUpdates = SpectrumPace().updatesPerSecond
    @AppStorage(SpectrumPacePref.secondsKey) private var spectrumSeconds = SpectrumPace().seconds
    var spectrumPace: SpectrumPace {
        SpectrumPace(updatesPerSecond: spectrumUpdates, seconds: spectrumSeconds)
    }

    /// Polls the live TX/RX FFT only while the disclosure is open AND connected.
    /// Cheap to build: no timer starts until `start()`, so the spare instances
    /// `@State` builds and discards on re-init cost nothing.
    @State var callSpectrum = CallSpectrum()

    /// Which Settings sections are open (`SettingsSection`), remembered
    /// under `ui.settings.<id>.expanded`.
    @State var settingsDisclosure: SettingsDisclosure

    /// `settingsDisclosure` is the one to use instead of a fresh one read
    /// from the preferences. The app passes none; the offscreen picture
    /// check passes its own, so it can open a section on a live view.
    public init(settingsDisclosure: SettingsDisclosure? = nil) {
        _settingsDisclosure = State(
            initialValue: settingsDisclosure ?? SettingsDisclosure())
    }

    var isInCall: Bool { session.status == .dialing || session.status == .answered }

    /// For a line that is cut short on one row. With large text one row holds
    /// too little to go by, and a phone has no tooltip with the rest, so there
    /// it may go on for a few.
    var shortLineLimit: Int { textSize.stacksRows ? 4 : 1 }

    // Whether the status row's codec/network badge line (astar-cfc1) has
    // anything to show — mirrors the two badges' own gates below so the
    // line doesn't reserve space (or add its VStack spacing) when empty.
    var hasStatusBadges: Bool {
        session.negotiatedFormat != nil
            || (isInCall && session.activeCallNetwork == .m17)
            || (isInCall && availableNetworks.count > 1
                && session.activeCallNetwork != nil)
            || (isInCall && session.activeCallNetwork?.isInTesting == true)
    }

    public var body: some View {
        Group {
            switch navigation.pane {
            case .call: mainPane
            case .settings: devicesPane
            case .reflectors: reflectorsPane
            case .echolinkStations: echolinkStationsPane
            case .micAnalyzer: micAnalyzerPane
            case .setupWizard: SetupWizardView(model: wizard)
            }
        }
        // Flexible sizing so the host window is resizable: a usable minimum, a
        // comfortable default, and free to grow. (Settings and the reflector
        // list both want more room than the dial card, so their ideals are
        // larger — but the user's window size wins.)
        #if os(macOS)
            .frame(
                minWidth: 310, idealWidth: idealPaneWidth, maxWidth: .infinity,
                minHeight: 450, idealHeight: idealPaneHeight, maxHeight: .infinity
            )
        #else
            // A landscape iPhone is 393 points tall: scroll rather than clip.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        #endif
        // Translucent, blurred backing (the host window is non-opaque/clear).
        .panelBackground()
        .onAppear {
            installKeyMonitor()
            applyPollState(for: navigation.pane)
            // USB enumeration only, nothing opened: feeds the call card's
            // "add your vocoder" hint.
            vocoders.refresh()
        }
        // Popover closed → resume the app's baseline poll (AppDelegate keeps the
        // call live for the menu-bar tint / serial PTT). Don't fully stop it.
        .onDisappear {
            removeKeyMonitor()
            session.start()
        }
        // Pause the 20 Hz poll while in Settings — no meters there, and the churn
        // was re-rendering the device pickers every tick (sluggish typing). But
        // keep polling when the serial PTT source is live: the PTT self-test in
        // Settings reads `serial.keyDetected`, which is updated ONLY from the poll
        // loop's `pttSourceTick` — pausing froze the indicator (astar-d00a).
        .onChange(of: navigation.pane) { pane in
            applyPollState(for: pane)
        }
        // Entering/leaving the live serial state while Settings is open flips
        // whether the self-test needs polling, so re-evaluate.
        #if os(macOS)
            .onChange(of: serial.isActive) { _ in
                applyPollState(for: navigation.pane)
            }
        #endif
        // The same goes for a linked Bluetooth PTT button, and for being on
        // air from any source (the red tint and the talk timer must not
        // freeze while Settings is open). See `PollPolicy`.
        .onChange(of: bluetooth.isLinked) { _ in
            applyPollState(for: navigation.pane)
        }
        .onChange(of: session.ptt) { _ in
            applyPollState(for: navigation.pane)
        }
        .onChange(of: session.status) { newStatus in
            // A call starting closes the wizard to the dial card, where
            // its meters and controls are.
            if WizardFlow.paneAfterStatusChange(
                wizardOpen: navigation.pane == .setupWizard, status: newStatus)
                == .leaveForCall
            {
                navigation.pane = .call
            }
            if newStatus != .answered && keyed { setKeyed(false) }  // unkey when the call ends
            // Call over → compose state and history die with it; the
            // engine already cancelled any in-flight sequence on teardown.
            if newStatus != .answered {
                dtmfCommand = ""
                dtmfPlaying = nil
                dtmfHistory = []
            }
        }
        // A fresh dial starts a clean dialpad — compose + history are per-call.
        .onChange(of: session.dialedNode) { _ in
            dtmfCommand = ""
            dtmfPlaying = nil
            dtmfHistory = []
        }
        // Sequence finished (engine progress fell back to 0): move the
        // played command into the history line and unlock the field.
        .onChange(of: session.dtmfTotal) { total in
            if total == 0 { finishDTMFSequence(playedOnly: false) }
        }
        // A dial that never answers comes back as a plain hangup with no
        // error to catch (astar-9f48); the session detects the edge and
        // publishes the message — surface it in the same errorText slot as
        // the connect-time failures. nil (cleared on redial/answer) leaves
        // errorText alone: connect() already resets it per attempt.
        .onChange(of: session.lastDialFailure) { failure in
            if let failure { dialer.showError(failure) }
        }
    }

    /// Drive the 20 Hz poll for the current pane. Off the call card we
    /// normally pause it: there are no meters, and the churn re-renders
    /// whatever list is there (device pickers in Settings, 1,400 reflector
    /// rows) on every tick.
    ///
    /// The poll stays on for:
    /// - a live serial source, whose self-test only advances from `pttSourceTick` (astar-d00a);
    /// - a linked Bluetooth PTT button;
    /// - being on air from any source.
    ///
    /// `PollPolicy` holds the rule. The button's lease renewals do not
    /// depend on any of this: they run on the controller's own ticker.
    ///
    /// It starts or stops only on a real change. This is re-evaluated on
    /// every PTT edge, and `start()` restarts the loop, so an unconditional
    /// `start()` would poll twice per edge and shift the timer's phase. It
    /// asks the session rather than caching the last decision, because
    /// `onDisappear` and `reconfigure` start the loop behind this
    /// function's back.
    private func applyPollState(for pane: AppPane) {
        #if os(macOS)
            let serialActive = serial.isActive
        #else
            let serialActive = false
        #endif
        let keepPolling = PollPolicy.keepsPolling(
            onCallPane: pane.keepsPolling, serialActive: serialActive,
            bluetoothLinked: bluetooth.isLinked, onAir: session.ptt)
        if keepPolling {
            if !session.isPolling { session.start() }
        } else if session.isPolling {
            session.stop()
        }
    }
}

#Preview {
    // The same inert objects the picture check draws with: a station that
    // does nothing, preferences nobody else reads, no Bluetooth, no serial.
    MainPanel().appObjects(ShotEnvironment().objects)
}
