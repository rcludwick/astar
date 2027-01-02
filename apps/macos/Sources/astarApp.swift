// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import AstarStation
import AstarUI
import Combine
import SwiftUI
import os

/// astar — a native AllStarLink client.
///
/// On macOS, astar is a **menu-bar app**: it lives in the status bar, and by
/// default in the Dock as well (astar-7c31 — `LSUIElement` in project.yml keeps
/// it launching as an accessory, and `DockPolicy.apply()` promotes it). An
/// AppKit `StatusItemController` (via `AppDelegate`) owns the status item; a
/// left click shows/hides the main window (movable / hideable / closable) while
/// a right click shows a quick status + audio/VOX + disconnect menu and the
/// `Show in Dock` toggle. The asterisk stays a live TX/RX/connected indicator.
/// On iOS it is a standard windowed app.
///
/// The app owns a single `CallSession` (au-e00f) — the observable view-model
/// over the AstarStation poll loop — and shares it with the UI. The menu-bar
/// status item uses the `MenuBarRainbow` asset (astar-cdab), tinted per state.
///
/// Not `@main`: `AppEntry` starts it, after checking for the offscreen picture
/// check's arguments.
struct AstarApp: App {
    #if os(macOS)
        @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #else
        @State private var objects = AppObjects.phone()
    #endif

    var body: some Scene {
        #if os(macOS)
            // Menu-bar-only: no SwiftUI window/scene. The AppDelegate's
            // StatusItemController owns the status item + window. An empty
            // Settings scene satisfies the `App` scene requirement without
            // showing a window.
            //
            // It is NOT the app's settings UI, and the menu item it creates is
            // REMOVED below. astar-1f7d assumed `MainMenu.install` made that
            // item unreachable by replacing `NSApp.mainMenu` in
            // `applicationDidFinishLaunching`; it does not. SwiftUI installs
            // its own menu after that runs and wins — the live menu bar carries
            // SwiftUI's View menu, which MainMenu never builds. So the shipped
            // astar → Settings… opened this empty window, exactly the bug
            // astar-1f7d set out to fix.
            //
            // `CommandGroup(replacing: .appSettings)` with no content deletes
            // the item at the source rather than trying to out-race SwiftUI for
            // ownership of the menu bar. Settings stays reachable where it has
            // always actually been: the gear in the popover footer.
            Settings { EmptyView() }
                .commands {
                    CommandGroup(replacing: .appSettings) {}
                }
        #else
            WindowGroup {
                MainPanel()
                    .appObjects(objects)
                    // The baseline poll, started the way the Mac's launch does.
                    .onAppear { objects.session.start() }
            }
        #endif
    }
}

#if os(macOS)
    /// The one place that maps the stored "Show in Dock" preference onto AppKit's
    /// activation policy (astar-7c31), shared by launch and the menu toggle so the
    /// two cannot drift.
    ///
    /// Static, and deliberately not a method on `AppDelegate`: under
    /// `@NSApplicationDelegateAdaptor`, `NSApp.delegate` is SwiftUI's own
    /// `SwiftUI.AppDelegate` wrapper, *not* our `AppDelegate`. Reaching for it with
    /// `NSApp.delegate as? AppDelegate` silently yields nil, which is how the
    /// toggle came to save the preference and change nothing until relaunch.
    ///
    /// `LSUIElement: YES` stays in the Info.plist on purpose: the app launches as
    /// an accessory and promotes itself here, so someone with the preference off
    /// never sees a Dock icon flash.
    enum DockPolicy {
        static func apply() {
            let presence = DockPresence(showInDock: DockPreference().load())
            NSApp.setActivationPolicy(presence.showsInDock ? .regular : .accessory)
        }
    }

    /// Owns the long-lived `CallSession`, the serial and Bluetooth PTT sources,
    /// and stands up the menu-bar status item once the app finishes launching.
    @MainActor
    final class AppDelegate: NSObject, NSApplicationDelegate {
        let session = CallSession.live()
        /// The dial field and the routing behind Connect, made next to the
        /// session it dials through so a dial can start with the window
        /// closed. The popover binds to this one instance.
        lazy var dialer = Dialer(session: session)
        // The cached reflector directory (astar-refl-ship). Constructed here,
        // on the main actor, because it is `@MainActor` — `CallSession.live()`
        // is not, and the dial path holds the directory's `index` value rather
        // than the directory itself for exactly that reason. The bundled
        // snapshot in `Contents/Resources/reflectors.json` means this is
        // populated on a first launch with no network.
        let reflectors = ReflectorDirectory(storage: FileReflectorDirectoryStorage())
        /// The RadioID user database download (Settings → RadioID database).
        /// Off until the operator turns it on.
        let radioID = RadioIDSync(
            store: LiveRadioIDStore(), settings: UserDefaultsRadioIDSettingsStore())
        /// The AllStar node directory, searched from the same pane.
        let allstar = AllStarDirectory(
            storage: FileReflectorDirectoryStorage(
                feedFileName: "allstar.json", metadataFileName: "allstar-sync.json"))
        /// One talkgroup list per DMR network, fetched when a server is picked.
        let dmrTalkgroups = DmrTalkgroupDirectory()
        /// Keeps `session.reflectorIndex` equal to the directory's, so a sync
        /// that replaces the feed also replaces what the dial field resolves
        /// against. Retained here; the subscription is what does the work.
        private var reflectorIndexWatch: WatchToken?
        /// Same, for `session.allstarIndex`: node names follow the AllStar directory.
        private var allstarIndexWatch: WatchToken?
        // The macOS-only serial PTT source (UCI150). Owns the IOKit-linked
        // SerialClient and installs CallSession's serial-free pttSourceTick hook, so
        // AstarCore stays multiplatform. Re-opens on launch if previously enabled.
        let serial = SerialController()
        // Named hardware Setups ("UCI150 desk" ↔ "Jabra mobile"): one-click rig
        // switching that drives `serial` + the session's device selection together.
        let setups = SetupController()
        // The Bluetooth LE PTT button (Inrico B02PTT). Built at launch but inert:
        // no Bluetooth central exists, so macOS shows no prompt, until the active
        // config's PTT hardware is the button and a unit is confirmed on this
        // Mac, or the user picks the button in the PTT picker. The factory is
        // the only route to CoreBluetooth in the app.
        let bluetooth = BluetoothPTTController(centralFactory: { makeCoreBluetoothCentral() })
        /// System sleep/wake observers for `bluetooth`. Retained here; the
        /// subscriptions are what does the work.
        private var powerSubscriptions = Set<AnyCancellable>()
        /// The extra keys of a button that has them (the Pryme PTT-M600): + / −
        /// volume, the repeater key, and a no-call PTT press that dials. Made
        /// the first time the active config's PTT button has extra keys, so
        /// nobody else gets a HID manager or an Input Monitoring prompt.
        private(set) var remoteKeys: RemoteKeysController?
        /// Follows `bluetooth.spec` to attach and detach `remoteKeys`.
        private var remoteKeysWatch: WatchToken?
        /// Checks Input Monitoring again when astar becomes active.
        private var remoteKeysSubscriptions = Set<AnyCancellable>()
        // Reactive audio-device list backed by a CoreAudio hotplug listener, so the
        // pickers never enumerate on view-appear (which froze the Quick-settings
        // reveal) and stay live when a mic/interface is plugged in or removed.
        lazy var deviceMonitor = AudioDeviceMonitor(session: session)
        lazy var micAnalyzer = MicAnalyzerController(session: session, navigation: navigation)
        // Which pane the main window shows. Owned here because BOTH the popover's
        // gear buttons and the main menu's Settings… item drive it (astar-1f7d).
        let navigation = AppNavigation()
        /// Whether a newer astar has been published, for the footer's Update
        /// button. Asked at launch and when the window appears.
        let updates = UpdateChecker(runningVersion: MainPanel.appVersion)
        /// The setup wizard's state. Built on first use, after the session,
        /// the vocoder list and the dialer it reads.
        lazy var wizard = SetupWizardModel(
            session: session, setups: setups, vocoders: vocoders, bluetooth: bluetooth,
            serial: serial, navigation: navigation, dialer: dialer)
        /// Settings → Hardware (vocoder trust): the AMBE sticks this Mac may
        /// open. A change is handed straight to the session's station, so the
        /// next D-Star/YSF/NXDN/DMR connect sees it; the session read the same
        /// stored list at launch, so the two start out agreeing.
        lazy var vocoders = VocoderSettings(
            onTrustChanged: { [weak self] serials in
                self?.session.applyVocoderTrust(serials)
            },
            // D-Star's vocoder choice goes to the station the same way; the
            // session read the same stored choice at launch.
            onDStarVocoderChanged: { [weak self] vocoder in
                self?.session.applyDStarVocoder(vocoder)
            },
            onP25VocoderChanged: { [weak self] vocoder in
                self?.session.applyP25Vocoder(vocoder)
            },
            // Which stick is tried first (Settings → Hardware), and the
            // engine's list of them.
            onStickChoiceChanged: { [weak self] stick, chips in
                self?.session.applyStickChoice(stick: stick, chips: chips)
            },
            onM17VocoderChanged: { [weak self] vocoder in
                self?.session.applyM17Vocoder(vocoder)
            },
            stickReporter: { [weak self] in self?.session.vocoderSticks() })
        private var statusController: StatusItemController?
        // Posts VoiceOver announcements for call-session events (astar-b167,
        // accessibility-audit F6) — a sibling of `statusController`, not owned
        // by the popover, so it lives whether or not the window is open (same
        // reasoning as `session.start()` below). Retained via this property;
        // its watches are what does the actual work.
        private var announcer: AccessibilityAnnouncer?

        /// Promote the app out of `LSUIElement` accessory mode when "Show in Dock"
        /// is on (astar-7c31). The Info.plist keeps `LSUIElement: YES` on purpose:
        /// the app always *launches* as an accessory and promotes itself here, so
        /// someone with the preference off never sees a Dock icon flash. Removing
        /// LSUIElement and demoting instead would produce exactly that flash.
        ///
        /// One apply path for both launch and the menu toggle, so the two cannot
        /// drift.
        func applicationDidFinishLaunching(_ notification: Notification) {
            // Record which config version wrote this preferences domain, before
            // anything reads it (astar-b52e). A domain that has never been
            // stamped already reads as version 1, so this is not what makes
            // migration possible today — it is what makes the NEXT version able
            // to tell 1 from 2 without guessing from which keys happen to exist.
            ConfigVersion.stamp()
            // Hand the dial path the directory's name lookup, and keep handing
            // it: the watch on `index` follows every load and every sync. With no
            // snapshot and no cache this is `.empty`, and dialling is
            // address-only — which is what it was before the directory
            // existed, not a failure (astar-refl-ship).
            session.reflectorIndex = reflectors.index
            reflectorIndexWatch = watch(initial: false) { [reflectors] in
                reflectors.index
            } onChange: { [weak session] index in
                session?.reflectorIndex = index
            }
            session.allstarIndex = allstar.index
            allstarIndexWatch = watch(initial: false) { [allstar] in
                allstar.index
            } onChange: { [weak session] index in
                session?.allstarIndex = index
            }
            dmrTalkgroups.onChange = { [weak session] slug, list in
                session?.dmrTalkgroups[slug] = list.talkgroups
                session?.dmrTalkgroupCredits[slug] = list.credit
            }
            observeSystemPower()
            // Before `setups.attach`, so a launch onto an M600 config attaches
            // its extra keys too.
            observeRemoteKeys()
            setups.attach(session: session, serial: serial, bluetooth: bluetooth)
            statusController = StatusItemController(
                objects: AppObjects(
                    session: session, reflectors: reflectors, dmrTalkgroups: dmrTalkgroups,
                    allstar: allstar, bluetooth: bluetooth, remoteKeys: makeRemoteKeys(),
                    dialer: dialer, setups: setups, micAnalyzer: micAnalyzer,
                    deviceMonitor: deviceMonitor, navigation: navigation, vocoders: vocoders,
                    radioID: radioID, wizard: wizard, serial: serial, updates: updates))
            // Replace SwiftUI's placeholder menu (whose Settings… item opened the
            // empty `Settings { EmptyView() }` scene) with a real one — astar-1f7d.
            MainMenu.install(target: self)
            announcer = AccessibilityAnnouncer(session: session, bluetooth: bluetooth)
            navigation.onSetupPaneChange = { [weak self] open in
                self?.session.setupPaneOpen = open
            }
            session.setupPaneOpen = navigation.pane.isSetupPane
            // Baseline poll for the whole app lifetime, so the menu-bar tint, serial
            // PTT, and right-click status stay live even when the popover is closed.
            // The popover pauses this only while Settings is open (to avoid the device
            // pickers re-rendering at 20 Hz) — see MainPanel.
            session.start()
            // EchoLink logs in at launch only when the operator logged in by
            // hand once with "Log in automatically" ticked, which also saved
            // the password; otherwise this does nothing. Never a call.
            session.startEchoLinkIfRemembered()
            // Apply the persisted app-global "Spectrum decay" preference at launch
            // (astar-68a6) so the engine + the inactive fade use it before the first
            // spectrum renders. Re-asserted later whenever a new analyzer appears.
            session.setSpectrumDecay(Float(SpectrumDecayPref.current()))
            // Last: the status item is up, so the Dock icon (if enabled) appears
            // together with the menu-bar asterisk rather than ahead of it.
            DockPolicy.apply()
            showWelcomeIfUnconfigured()
            // The unattended directory refresh (astar-refl-ui). Started and
            // forgotten on purpose: it must never delay launch, and it has
            // nothing to report to — a failure lands on
            // `reflectors.lastSyncError`, which the Settings section shows.
            // That is why this sync waited for that section to exist.
            //
            // Cheap in the common case. `.automatic` returns
            // `.skipped(.notDue)` without opening a socket until the feed's own
            // `client_refresh_days` (7) has passed since the last definitive
            // answer — the cadence is the publisher's number, not astar's, so a
            // change upstream takes effect without a release. When it does run
            // it is a conditional GET, and hamcall-db's build is byte-stable,
            // so most weeks it costs a 304.
            Task { @MainActor in try? await reflectors.sync(trigger: .automatic) }
            Task { @MainActor in try? await allstar.sync(trigger: .automatic) }
            // The RadioID database: counts, then the hourly loop, whose first
            // pass is the launch check (a no-op while the switch is off).
            Task { @MainActor in await radioID.refreshStats() }
            radioID.startAutomaticChecks()
            // Is there a newer astar? About once a day, and not at all with
            // Settings → Updates off. A failure shows nothing.
            Task { @MainActor in await updates.checkIfDue() }
        }

        /// First launch with no AllStarLink account: raise the window on the
        /// setup wizard (astar-4e8a). astar is a menu-bar app, so otherwise a new
        /// user sees an asterisk and nothing else, with no hint of what to set
        /// up before the dial field will accept anything.
        ///
        /// Once only — M17 needs no portal login, so running astar without
        /// AllStarLink credentials is legitimate and must not be nagged at.
        /// Someone who saw the old first-run Settings page is not interrupted;
        /// Settings has **Set up astar…** for them.
        private func showWelcomeIfUnconfigured() {
            let welcome = WelcomePreference()
            guard
                FirstRunPresentation.launchWindow(
                    hasCredentials: session.hasCredentials,
                    hasShownWelcome: welcome.hasShownWelcome,
                    wizardFinished: WizardState.load().finished) == .setupWizard
            else { return }
            welcome.markShown()
            statusController?.showSetupWizard()
        }

        /// Finish an open recording before the process goes, so its FLAC
        /// headers carry the real length (a file cut off mid-write still
        /// plays, but reports no duration). The stop itself runs on the
        /// recording queue; this waits for it at most three seconds, so a
        /// wedged recorder cannot hold quit.
        ///
        /// Then hang up any EchoLink call and log off the directory, so the
        /// far station hears a BYE and the listing goes at once rather than
        /// when the directory notices the status refreshes stopped. The
        /// recording goes first so the call it records is still up while its
        /// file is finished. That work also runs off the main thread, and its
        /// wait is capped at 2 s, so a logoff stuck behind a slow directory
        /// never holds the quit either.
        ///
        /// The packet log stops last, so a call hung up above ends its file
        /// as a hangup. The process exits without dropping the station, so
        /// without this every open log would be left with no end line, which
        /// the docs say means a crash. Its wait is capped at 2 s too, which
        /// makes 7 s the most a quit can take.
        ///
        /// Before any of that, quitting while keyed must end unkeyed. The
        /// Bluetooth controller goes first, so its Disable releases the
        /// button's hold and its ticker stops renewing. Then every remaining
        /// source (on-screen button, Space, serial, VOX) is stopped at once,
        /// before the recording, EchoLink and the packet log wind down.
        func applicationWillTerminate(_ notification: Notification) {
            // Hand the M600's keys back to macOS.
            remoteKeys?.detach()
            bluetooth.shutdown()
            session.stopAllTransmit()
            if !session.finishRecordingBeforeQuit(timeout: 3) {
                Self.log.error(
                    "Quit did not wait for the recording to finish: the stop took longer than 3 s, so its files may lack a final length"
                )
            }
            session.echolinkShutdownForQuit(timeout: 2)
            if !session.finishPacketLogBeforeQuit(timeout: 2) {
                Self.log.error(
                    "Quit did not wait for the packet log to finish: the stop took longer than 2 s, so its files may lack an end line"
                )
            }
        }

        private static let log = Logger(subsystem: "astar", category: "recording")

        /// Clicking the Dock icon opens the main window (astar-7c31). AppKit only
        /// calls this when the app is already running; the return value tells AppKit
        /// whether it should do its own default reopen handling, and `false` keeps
        /// it out of the way since we have handled it.
        func applicationShouldHandleReopen(
            _ sender: NSApplication, hasVisibleWindows: Bool
        ) -> Bool {
            if DockPresence.shouldShowWindowOnReopen(hasVisibleWindows: hasVisibleWindows) {
                statusController?.showWindow()
            }
            return false
        }

        /// Release the Bluetooth PTT button around system sleep, and reconnect
        /// on wake. Waking never re-keys: a button held across sleep must be
        /// released and pressed again, and one that was up keys on its next
        /// press.
        ///
        /// NSWorkspace posts both notifications on the main thread, so these
        /// sinks run on the main actor straight away. No `receive(on:)` hop
        /// is wanted: sleep must reach the controller before the Mac sleeps.
        /// If it does not, the engine's 1.5 s lease is still the backstop.
        ///
        /// Both are forwarded for everyone, attached or not. The controller
        /// guards each one, so no central is created for someone who never
        /// chose the button. Gating wake here on `bluetooth.spec` would be
        /// worse: sleep would still mark the controller asleep, and a wake that
        /// never arrived would stop a later attach from connecting.
        private func observeSystemPower() {
            let center = NSWorkspace.shared.notificationCenter
            center.publisher(for: NSWorkspace.willSleepNotification)
                .sink { [weak self] _ in self?.bluetooth.systemWillSleep() }
                .store(in: &powerSubscriptions)
            center.publisher(for: NSWorkspace.didWakeNotification)
                .sink { [weak self] _ in self?.bluetooth.systemDidWake() }
                .store(in: &powerSubscriptions)
        }

        /// Attach the extra keys when the active config's PTT button has them,
        /// and detach them when the choice moves off it. A config
        /// change that ends on the same button reports nothing, so its keys
        /// stay attached throughout.
        private func observeRemoteKeys() {
            remoteKeysWatch = watch { [bluetooth] in
                bluetooth.spec.flatMap { BLEButtonDevices.device(id: $0.deviceID) }
            } onChange: { [weak self] device in
                guard let self else { return }
                if let device, device.remoteKeys != nil {
                    // In the setup wizard the step explains Input Monitoring
                    // first and asks only from its own button.
                    self.makeRemoteKeys().attach(
                        device: device,
                        requestAccessNow: self.navigation.pane != .setupWizard)
                } else {
                    self.remoteKeys?.detach()
                }
            }
            // Coming back from System Settings: Input Monitoring may have changed.
            NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
                .sink { [weak self] _ in self?.remoteKeys?.refreshAccess() }
                .store(in: &remoteKeysSubscriptions)
        }

        private func makeRemoteKeys() -> RemoteKeysController {
            if let remoteKeys { return remoteKeys }
            let session = self.session
            let dialer = self.dialer
            let cycler = RepeaterCycler(
                favorites: { session.directoryFavorites() },
                isAvailable: { dialer.isAvailable($0) })
            // Prompts play on astar's own speaker (the output device the
            // config chose), never the Mac's default unless that is the choice.
            let speaker = OutputDeviceSpeaker(outputDeviceUID: {
                OutputDeviceSpeaker.uid(
                    forOutputNamed: UserDefaultsAudioSettingsStore().load().output)
            })
            let controller = RemoteKeysController(
                session: session, dialer: dialer, cycler: cycler, speaker: speaker,
                reader: IOHIDRemoteKeysReader(), ticker: DispatchBluetoothPTTTicker(),
                clockMS: BluetoothPTTController.monotonicMS,
                saveOutputGain: { gain in
                    // Saved where the Quick settings volume slider saves it.
                    let store = UserDefaultsAudioSettingsStore()
                    var settings = store.load()
                    settings.outputGain = gain
                    store.save(settings)
                })
            remoteKeys = controller
            return controller
        }
    }

    // MARK: - Main menu actions (astar-1f7d)

    extension AppDelegate: MainMenuActions {
        /// The standard About panel. Its contents come from the bundle —
        /// `NSHumanReadableCopyright` for the copyright line, `Credits.html`
        /// for the description and links — so this passes no options.
        ///
        /// That is deliberate. Supplying `.credits` here would override the
        /// bundled file, and the panel would then say something different
        /// depending on which menu opened it — and this menu is currently the
        /// one users do NOT get.
        func showAbout(_ sender: Any?) {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.orderFrontStandardAboutPanel()
        }

        /// ⌘, — open the real settings pane, not the empty placeholder scene.
        func showSettings(_ sender: Any?) {
            statusController?.showSettings()
        }

        func openHome(_ sender: Any?) { NSWorkspace.shared.open(AboutLinks.homePage) }
        func openIssues(_ sender: Any?) { NSWorkspace.shared.open(AboutLinks.issues) }
        func openQRZ(_ sender: Any?) { NSWorkspace.shared.open(AboutLinks.qrz) }

    }
#endif
