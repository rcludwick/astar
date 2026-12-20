// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AppKit
    import SwiftUI
    import AstarCore

    /// Manages astar's menu-bar status item in AppKit. A **left** click shows/hides
    /// the main window (movable / hideable / closable, hosting the SwiftUI
    /// `MenuPopover` call UI); a **right** click shows a quick menu (status, audio /
    /// VOX toggles, disconnect, quit). The asterisk itself stays as a live TX/RX/
    /// connected indicator. Owns the `NSStatusItem` and the main `NSWindow`.
    @MainActor
    final class StatusItemController: NSObject, NSMenuDelegate, NSWindowDelegate {
        private let session: CallSession
        private let serial: SerialController
        /// The Bluetooth PTT button. Passed through to the window's views as an
        /// environment object; the AppDelegate owns it.
        private let bluetooth: BluetoothPTTController
        /// The M600's extra keys, read by its settings card.
        private let remoteKeys: RemoteKeysController
        private let setups: SetupController
        private let micAnalyzer: MicAnalyzerController
        private let deviceMonitor: AudioDeviceMonitor
        /// Which pane the window shows. Shared with the main menu so ⌘, and the
        /// popover's own footer button drive the same settings pane (astar-1f7d).
        private let navigation: AppNavigation
        /// The cached reflector directory (astar-refl-ui) — the search sheet's
        /// and Settings section's data. Passed through rather than built here:
        /// the AppDelegate owns it, because the dial path subscribes to its
        /// index at launch.
        private let reflectors: ReflectorDirectory
        private let dmrTalkgroups: DmrTalkgroupDirectory
        /// The AllStar node directory, for the same search pane.
        private let allstar: AllStarDirectory
        /// Settings → Hardware's model (vocoder trust). Owned by the AppDelegate,
        /// which wires its changes into the session's station.
        private let vocoders: VocoderSettings
        private let radioID: RadioIDSync
        /// The dial field and its routing, shared with the window's views.
        /// Owned by the AppDelegate, next to the session it dials through.
        private let dialer: Dialer
        /// The setup wizard's state, shared with the window's views.
        private let wizard: SetupWizardModel
        private let statusItem: NSStatusItem
        /// Keeps the asterisk following the call for the controller's lifetime.
        private var iconWatch: WatchToken?
        /// The main window — created on first use; the asterisk toggles its visibility.
        /// Replaces the old transient popover so the UI persists and can be moved.
        private lazy var window: NSWindow = makeWindow()
        /// The SSTV Pictures window, made on first use and kept (closing it
        /// hides it), so a second Show Pictures brings the same one forward.
        private var sstvGalleryWindow: NSWindow?
        /// The gallery window's title, which its content also uses to tell
        /// its own window coming to the front from any other.
        static let sstvGalleryTitle = "SSTV Pictures"

        init(
            session: CallSession, serial: SerialController, bluetooth: BluetoothPTTController,
            remoteKeys: RemoteKeysController, setups: SetupController,
            micAnalyzer: MicAnalyzerController,
            deviceMonitor: AudioDeviceMonitor, navigation: AppNavigation,
            reflectors: ReflectorDirectory, dmrTalkgroups: DmrTalkgroupDirectory,
            allstar: AllStarDirectory, vocoders: VocoderSettings,
            radioID: RadioIDSync, dialer: Dialer, wizard: SetupWizardModel
        ) {
            self.session = session
            self.serial = serial
            self.bluetooth = bluetooth
            self.remoteKeys = remoteKeys
            self.setups = setups
            self.micAnalyzer = micAnalyzer
            self.deviceMonitor = deviceMonitor
            self.navigation = navigation
            self.reflectors = reflectors
            self.dmrTalkgroups = dmrTalkgroups
            self.allstar = allstar
            self.vocoders = vocoders
            self.radioID = radioID
            self.dialer = dialer
            self.wizard = wizard
            self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            super.init()

            if let button = statusItem.button {
                // The brand asterisk, tinted live by call state (see updateIcon /
                // asterisk()); the resting idle state shows the rainbow mark.
                button.image = rainbowAsterisk() ?? asterisk(nil)
                button.toolTip = "astar"
                button.target = self
                button.action = #selector(handleClick(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            }

            // Tint the asterisk by live call state: pale red on TX, green on RX, blue when
            // connected (on a call, nobody talking), default (follows the menu bar)
            // when idle. Driven off the session's observed state so it tracks the
            // call without the popover being open. `receiving` is computed in
            // CallSession (rx-audio activity OR remotePTT); `StatusIcon` holds the
            // rule that "connected" needs an actual dialed call.
            //
            // A recording adds a red dot at the asterisk's bottom-right, over
            // whichever tint the call state picks, so it is visible from any
            // app while the window is closed.
            //
            // Watched: one report a main-actor turn after a change, with the
            // icon as it stands then, as the Combine pipeline delivered it
            // (`receive(on: RunLoop.main)`). Only the latest icon matters, so
            // a change and its undoing inside one turn rightly draw nothing.
            iconWatch = watch {
                [weak session] in
                session.map(StatusIcon.init(session:))
            } onChange: { [weak self] icon in
                guard let icon else { return }
                self?.updateIcon(icon.state, recording: icon.recording)
            }

            // Install the serial PTT source (was done in MenuPopover.onAppear under
            // MenuBarExtra); do it once here now that we own the lifecycle.
            serial.attach(to: session)

            navigation.sstvGalleryOpener = { [weak self] in self?.showSstvGallery() }
        }

        // MARK: - Click routing

        @objc private func handleClick(_ sender: NSStatusBarButton) {
            let event = NSApp.currentEvent
            let isSecondary =
                event?.type == .rightMouseUp
                || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)
            if isSecondary {
                showMenu()
            } else {
                toggleWindow()
            }
        }

        // MARK: - Main window

        /// Build the movable/closable window hosting the SwiftUI call UI. Closing it
        /// hides (we keep the instance); position/size persist via the autosave name.
        private func makeWindow() -> NSWindow {
            let hosting = NSHostingController(
                rootView: MenuPopover()
                    .environment(session)
                    .environment(reflectors)
                    .environment(dmrTalkgroups)
                    .environment(allstar)
                    .environment(serial)
                    .environment(bluetooth)
                    .environment(remoteKeys)
                    .environment(setups)
                    .environment(micAnalyzer)
                    .environment(deviceMonitor)
                    .environment(navigation)
                    .environment(vocoders)
                    .environment(radioID)
                    .environment(dialer)
                    .environment(wizard)
            )
            let w = NSWindow(contentViewController: hosting)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            // One frosted surface from the top edge down: the content (and its
            // VisualEffectView, which ignores the safe area) extends under the
            // title bar, and the title bar draws nothing of its own over it.
            // SwiftUI keeps the actual controls below the title bar via the
            // safe area, so only the material reaches the top.
            w.titlebarAppearsTransparent = true
            // Opt into native full-screen so the green button shows the standard
            // full-screen arrows (⤢) instead of the older "+" zoom glyph.
            w.collectionBehavior.insert(.fullScreenPrimary)
            w.title = "astar"
            w.isReleasedWhenClosed = false  // close just hides it
            w.delegate = self
            w.contentMinSize = NSSize(width: 310, height: 450)
            // The window keeps its stock opaque background. The frosted look is the
            // SwiftUI VisualEffectView behind the content: `.behindWindow` blending
            // blurs the desktop through an opaque window just fine (Finder's sidebar
            // is the same trick). This used to be a non-opaque window with a clear
            // background, which was harmless until macOS 27: a title bar over a
            // clear window background drew nothing at all there, leaving the
            // traffic lights and title floating on the bare desktop.
            // Bumped key so the +10pt larger default takes effect once instead of
            // restoring the old saved frame.
            w.setFrameAutosaveName("astarMainWindow.v2")
            if !w.setFrameUsingName("astarMainWindow.v2") {  // first run: place under the star
                positionUnderStatusItem(w)
            }
            return w
        }

        /// Show and focus the window, never hide it. The Dock-icon reopen path
        /// (astar-7c31) uses this rather than `toggleWindow()`: a second Dock click
        /// hiding the window is behaviour no Mac app has.
        func showWindow() {
            if !window.isVisible { applyWindowLanding() }
            bringWindowForward()
        }

        /// The red close button. Ordering the window out through the status
        /// item goes through `windowWentAway()` directly.
        func windowWillClose(_ notification: Notification) {
            windowWentAway()
        }

        /// The window is gone from the screen but its views are not removed, so
        /// `onDisappear` never fires. Let go of what a pane nobody can see
        /// holds: the wizard's microphone, test tone and typed passwords, the
        /// wizard's 20 Hz poll, and the PTT buttons' "Settings is open" rule
        /// (a hidden window counts as closed).
        private func windowWentAway() {
            if navigation.pane == .setupWizard {
                wizard.windowWentAway()
                let keep = PollPolicy.keepsPolling(
                    onCallPane: false, serialActive: serial.isActive,
                    bluetoothLinked: bluetooth.isLinked, onAir: session.ptt)
                if !keep, session.isPolling { session.stop() }
            }
            session.setupPaneOpen = false
        }

        /// The window is back: a setup pane that was current counts as open
        /// again, and the wizard's poll and, on the Sound step, its level bar
        /// resume.
        private func windowCameBack() {
            session.setupPaneOpen = SetupPaneButtonRule.setupPaneOpen(
                paneIsSetupPane: navigation.pane.isSetupPane, windowVisible: window.isVisible)
            if navigation.pane.keepsPolling, !session.isPolling { session.start() }
            if navigation.pane == .setupWizard, wizard.current == .sound {
                wizard.refreshSoundChecks()
                wizard.holdLevel()  // only when macOS already allows the microphone
            }
        }

        /// Decide where the window opens (`WindowLanding`). Before the wizard
        /// is finished this is the old rule: with no AllStarLink account the
        /// dial field is disabled, so land on Settings (astar-4e8a). After it,
        /// the selected network is kept if it is ready, the first ready one is
        /// selected if not, and Settings is the fallback when none is.
        ///
        /// A dial landing only selects the network. The dial field is left as
        /// it is, and nothing connects. A wizard left open mid-way stays open.
        private func applyWindowLanding() {
            let state = WizardState.load()
            if state.finished { vocoders.refresh() }  // USB listing only; opens nothing
            let facts = NetworkFacts.current(
                session: session, vocoders: vocoders,
                selectedNetwork: Network(rawValue: dialer.networkRaw),
                defaults: ProcessStorage.defaults)
            switch WindowLanding.decide(
                state: state, facts: facts, hasCredentials: session.hasCredentials)
            {
            case .settings:
                if navigation.pane != .setupWizard { navigation.showsSettings = true }
            case .dial(let network):
                wizard.select(network)
            }
        }

        private func bringWindowForward() {
            let wasHidden = !window.isVisible
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            if wasHidden { windowCameBack() }
        }

        /// Show the window on the setup wizard, from its first step. What the
        /// first launch with no account does.
        func showSetupWizard() {
            wizard.open()
            navigation.pane = .setupWizard
            bringWindowForward()
        }

        /// Show the window already switched to Settings — what the main menu's
        /// `Settings…` item (⌘,) does (astar-1f7d). Deliberately routes to the same
        /// pane as the popover's footer button rather than opening a second window:
        /// astar has one settings surface.
        func showSettings() {
            navigation.showsSettings = true
            bringWindowForward()
        }

        /// Bring up the SSTV Pictures window, building it the first time.
        func showSstvGallery() {
            let w = sstvGalleryWindow ?? makeSstvGalleryWindow()
            sstvGalleryWindow = w
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
        }

        private func makeSstvGalleryWindow() -> NSWindow {
            let hosting = NSHostingController(
                rootView: SstvGalleryWindowContent()
                    .environment(session)
            )
            let w = NSWindow(contentViewController: hosting)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.title = Self.sstvGalleryTitle
            w.isReleasedWhenClosed = false  // close just hides it
            w.contentMinSize = NSSize(width: 380, height: 300)
            w.setContentSize(NSSize(width: 640, height: 520))
            w.setFrameAutosaveName("astarSstvGallery")
            if !w.setFrameUsingName("astarSstvGallery") { w.center() }
            return w
        }

        /// Show (and focus) or hide the window. Since astar can be a menu-bar
        /// (accessory) app, showing must also activate so the window comes to the
        /// front.
        private func toggleWindow() {
            if window.isVisible {
                // Leave the analyzer before hiding: ordering the window out does
                // not remove the hosting view, so `MicAnalyzerView.onDisappear`
                // never fires and the capture device would stay open behind an
                // invisible window — with the orange mic indicator lit and no UI
                // that explains it.
                if navigation.pane == .micAnalyzer { navigation.goBack() }
                window.orderOut(nil)
                windowWentAway()
            } else {
                showWindow()
            }
        }

        /// Drop the window just below the status item the first time it opens (before
        /// any saved frame exists).
        private func positionUnderStatusItem(_ w: NSWindow) {
            guard let button = statusItem.button, let btnWindow = button.window else {
                w.center()
                return
            }
            let onScreen = btnWindow.convertToScreen(button.convert(button.bounds, to: nil))
            let origin = NSPoint(
                x: onScreen.midX - w.frame.width / 2,
                y: onScreen.minY - w.frame.height - 4)
            w.setFrameOrigin(origin)
        }

        // MARK: - Icon tint

        /// Tint the asterisk: pale red transmitting, green receiving, blue
        /// connected, and the rainbow brand mark when idle. Every state renders
        /// the SAME asset geometry (`MenuBarRainbow`, solid-filled for the
        /// colored states) — mixing the asset with SF-symbol glyphs made the
        /// item visibly grow/shrink between states (astar-3f57).
        ///
        /// `recording` adds the red recording dot to whichever mark is chosen.
        private func updateIcon(_ state: StatusIconState, recording: Bool) {
            guard let button = statusItem.button else { return }
            let image: NSImage?
            switch state {
            case .idle:
                image = rainbowAsterisk() ?? asterisk(nil)
            case .connected:
                image = tintedAsterisk(.systemBlue) ?? asterisk(.systemBlue)
            case .transmitting:
                let paleRed = NSColor(red: 0.95, green: 0.45, blue: 0.45, alpha: 1)
                image = tintedAsterisk(paleRed) ?? asterisk(paleRed)
            case .receiving:
                image = tintedAsterisk(.systemGreen) ?? asterisk(.systemGreen)
            }
            button.image = recording ? image.map(Self.withRecordingDot) : image
            button.setAccessibilityValue(recording ? "Recording" : nil)
        }

        /// Diameter of the recording dot, in points.
        private static let recordingDotSize: CGFloat = 5

        /// `mark` with a 5 pt red dot at its bottom-right corner, at the same
        /// size so the status item never changes width. A template mark (the
        /// SF Symbol fallback) is drawn in the label colour first, because
        /// the composite cannot be a template without turning the dot grey.
        private static func withRecordingDot(_ mark: NSImage) -> NSImage {
            let size = NSSize(width: markPointSize, height: markPointSize)
            let template = mark.isTemplate
            let img = NSImage(size: size, flipped: false) { rect in
                if template {
                    let tinted = NSImage(size: rect.size, flipped: false) { inner in
                        mark.draw(in: inner)
                        NSColor.labelColor.set()
                        inner.fill(using: .sourceAtop)
                        return true
                    }
                    tinted.draw(in: rect)
                } else {
                    mark.draw(in: rect)
                }
                let d = recordingDotSize
                let dot = NSRect(x: rect.maxX - d, y: rect.minY, width: d, height: d)
                NSColor.systemRed.setFill()
                NSBezierPath(ovalIn: dot).fill()
                return true
            }
            img.isTemplate = false
            return img
        }

        /// Point size of the menu-bar asterisk — noticeably larger than the system
        /// default (~13) so it reads clearly and fills the bar.
        private static let markPointSize: CGFloat = 20

        /// The brand asterisk filled with a solid color: the `MenuBarRainbow`
        /// asset with `color` composited `sourceAtop`, so the colored states share
        /// the idle mark's exact geometry and the menu-bar item never changes
        /// size. Returns nil if the asset can't be loaded (callers fall back to
        /// the SF-symbol asterisk).
        private func tintedAsterisk(_ color: NSColor) -> NSImage? {
            guard let base = NSImage(named: "MenuBarRainbow") else { return nil }
            let size = NSSize(width: Self.markPointSize, height: Self.markPointSize)
            let img = NSImage(size: size, flipped: false) { rect in
                base.draw(in: rect)
                color.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            img.isTemplate = false
            return img
        }

        /// An asterisk glyph at `markPointSize` — the FALLBACK look (SF Symbol)
        /// used only if the brand asset fails to load: template (system-tinted)
        /// when `color` is nil, else rendered in that color.
        private func asterisk(_ color: NSColor?) -> NSImage? {
            let base = NSImage(systemSymbolName: "asterisk", accessibilityDescription: "astar")
            let size = NSImage.SymbolConfiguration(pointSize: Self.markPointSize, weight: .bold)
            guard let color else {
                let img = base?.withSymbolConfiguration(size)
                img?.isTemplate = true
                return img
            }
            let img = base?.withSymbolConfiguration(size.applying(.init(paletteColors: [color])))
            img?.isTemplate = false
            return img
        }

        /// The rainbow brand asterisk (matching the app icon) used for the idle
        /// state — a non-template colour asset. Returns nil if the asset can't be
        /// loaded, so callers fall back to the template glyph (`asterisk(nil)`).
        private func rainbowAsterisk() -> NSImage? {
            guard let img = NSImage(named: "MenuBarRainbow") else { return nil }
            img.isTemplate = false
            img.size = NSSize(width: Self.markPointSize, height: Self.markPointSize)
            return img
        }

        // MARK: - Right-click status menu

        private func showMenu() {
            // Refresh state once so the menu reflects the live call even when the
            // popover (and its poll loop) has been closed.
            session.poll()

            let menu = buildMenu()
            menu.delegate = self
            statusItem.menu = menu  // attach…
            statusItem.button?.performClick(nil)  // …and pop it under the item
        }

        /// Clear the transient menu once it closes, so the next left click opens the
        /// popover again instead of re-showing the menu.
        func menuDidClose(_ menu: NSMenu) {
            statusItem.menu = nil
        }

        private func buildMenu() -> NSMenu {
            let menu = NSMenu()

            let header = NSMenuItem(title: statusLine(), action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)

            // Disable TX (listen-only) right next to the status line.
            menu.addItem(
                toggleItem("Disable TX", session.txDisabled, #selector(toggleListenOnlyAction)))

            // Quick rig switch: a "Setup ▸" submenu with a ✓ on the active one.
            if !setups.setups.isEmpty {
                menu.addItem(setupSubmenuItem())
            }

            if session.status == .answered || session.status == .dialing {
                menu.addItem(.separator())
                menu.addItem(item("Disconnect", #selector(disconnectAction)))
            }

            // Quick audio / VOX settings — reflect + toggle live session state.
            menu.addItem(.separator())
            let audioHeader = NSMenuItem(title: "Audio", action: nil, keyEquivalent: "")
            audioHeader.isEnabled = false
            menu.addItem(audioHeader)
            menu.addItem(
                toggleItem(
                    "Voice compression", session.effectiveCompression,
                    #selector(toggleCompression)))
            menu.addItem(
                toggleItem(
                    "Noise reduction", session.effectiveNoiseReduction,
                    #selector(toggleNoiseReduction)))
            menu.addItem(
                toggleItem("VOX (voice-activated)", session.voxEnabled, #selector(toggleVoxAction)))

            menu.addItem(.separator())
            menu.addItem(
                item(
                    window.isVisible ? "Hide astar Window" : "Show astar Window",
                    #selector(openAction)))
            menu.addItem(
                toggleItem(
                    "Show in Dock", DockPreference().load(), #selector(toggleDockAction)))
            menu.addItem(item("Quit astar", #selector(quitAction), key: "q"))
            return menu
        }

        /// The "Setup ▸" submenu: one item per Setup (subtitled with its hardware),
        /// ✓ on the active one, applying it on click. The submenu's own items target
        /// `self`, so they fire even though the parent item has no action.
        private func setupSubmenuItem() -> NSMenuItem {
            let parent = NSMenuItem(title: "Config", action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            for setup in setups.setups {
                let i = NSMenuItem(
                    title: setup.name, action: #selector(applySetupAction(_:)), keyEquivalent: "")
                i.target = self
                i.representedObject = setup.id
                i.state = (setup.id == setups.selectedID) ? .on : .off
                i.toolTip = setups.hardwareName(for: setup)
                submenu.addItem(i)
            }
            parent.submenu = submenu
            return parent
        }

        private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.target = self
            return i
        }

        /// A checkable menu item reflecting `isOn`.
        private func toggleItem(_ title: String, _ isOn: Bool, _ action: Selector) -> NSMenuItem {
            let i = item(title, action)
            i.state = isOn ? .on : .off
            return i
        }

        /// Live one-line status, gated on `status` so a stale `dialedNode` (which can
        /// outlive a remote hangup) never shows as "connected".
        private func statusLine() -> String {
            switch session.status {
            case .idle: return "Not connected"
            case .hangup: return "Call ended"
            case .dialing:
                return session.dialedNode.map { "Connecting to node \($0)…" } ?? "Connecting…"
            case .answered:
                return session.dialedNode.map { "Connected to node \($0)" } ?? "Connected"
            }
        }

        // MARK: - Actions

        @objc private func disconnectAction() { try? session.disconnect() }

        /// Apply the Setup whose id is carried in the menu item's represented object.
        @objc private func applySetupAction(_ sender: NSMenuItem) {
            guard let id = sender.representedObject as? String else { return }
            setups.apply(id: id)
        }

        @objc private func openAction() { toggleWindow() }

        // Routed through CallSession's context-aware toggles (astar-5d8e) —
        // NOT `setCompression`/`setNoiseReduction` directly, which would
        // clobber a live M17 override and silently persist into the shared
        // AudioSettings once the call ends and the standard chain restores.
        @objc private func toggleCompression() { session.toggleCompression() }
        @objc private func toggleNoiseReduction() { session.toggleNoiseReduction() }
        @objc private func toggleVoxAction() { session.setVoxEnabled(!session.voxEnabled) }
        @objc private func toggleListenOnlyAction() { session.setTxDisabled(!session.txDisabled) }

        /// Flip "Show in Dock" (astar-7c31), then re-apply through `DockPolicy` —
        /// the same path launch uses, so the two cannot drift.
        @objc private func toggleDockAction() {
            let pref = DockPreference()
            pref.save(!pref.load())
            DockPolicy.apply()
        }

        @objc private func quitAction() { NSApp.terminate(nil) }
    }
#endif
